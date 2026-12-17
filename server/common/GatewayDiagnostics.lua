-- 网关协议日志与流量统计诊断模块(阶段A/B修订版, 见GATE_LOGGING_STAGE_B_REVIEW.md)
--
-- 每个 gate/dgate 服务由 new(opts) 创建独立实例, 保存在 context.diag。
-- 设计约束:
--  * 正文输出采用"明确允许清单"(allowlist): 未审核协议只记录安全元数据;
--    登录/鉴权/票据/支付/私聊/聊天/玩家资料等敏感类别永不进入允许清单
--  * 模式: off=只统计 / summary=摘要(INFO级) / full=DEBUG级白名单正文
--  * 容量控制(阶段B修订): 条数与字节预算对**每条输出**生效——
--    包入口保留快速判断, 循环内逐条前置检查, 提交日志函数前精确校验
--    used_bytes + #line <= max_bytes_per_sec; 预算耗尽即停止该包余下的
--    诊断解码与格式化(含大JSON构建前按安全最小长度预筛, 放不下时降级为
--    元数据行); 抑制合计为混合口径, 细分整包跳过数与包内截断行数
--    (status().logs.suppressed_window_pkts/lines); 每窗口至多一条汇总行
--    (不占预算不计printed); RX/TX共享当前窗口; 剩余字节连最短行都放不下
--    时短路本窗口字节额度(入口直接跳过, 避免逐包重复解码与JSON构建,
--    tick滚动/运行时上调限额/reset恢复, logger异常不触发); 计量对象为
--    传给日志函数的字符串(不含Moon附加前缀); 限制只作用于诊断日志,
--    不影响游戏消息收发与计量
--  * summary摘要(修订): 只读协议头(2字节cmd编号), 独立协议帧不做完整
--    PB解码; 仅PBPacketCmd解析外层; 摘要行包含节点/数字协议号/连接标识/
--    已绑定uid或dsid(身份为当前调用的局部值, 由service注入的O(1)查询
--    提供且不跨包共享——未绑定连接/首包/超大包均不继承上一条身份)
--  * 采样(修订): 每个外层包一次决策(含首包log_event, 同包多条登录子
--    消息经sample_once+pre_sampled只推进一次); 未采中只计量
--  * 高频路径只做计数与两次廉价判断; off时零PB解码/零JSON/零格式化
--  * 诊断调用全部隔离(固定函数+带参数pcall, 不分配逐包闭包); logger
--    成功提交后才累计printed与预算; 告警只含固定错误类别, 限频60s
--  * 不持有/保存buffer引用: 所有读取在write/redirect移交之前同步完成
--  * 统计用本地累加器+moon.clock(), 独立1s定时器生成速率快照并滚动
--    预算窗口, 查询只读不清零
--  * 心跳(PBPingCmd/PBPongCmd)在解码子消息之前按msg_type识别并跳过

local moon = require("moon")
local json = require("json")
local buffer = require("buffer")
local CmdCode = require("common.CmdCode")
local Config = require("common.GatewayDiagnosticsConfig")

local M = {}

local buffer_size = buffer.size
local bunpack = buffer.unpack
local pcall = pcall
local strfmt = string.format

-- 日志级别数值(与C层loglevel一致): ERROR=1 WARN=2 INFO=3 DEBUG=4
local LEVEL_INFO <const> = 3
local LEVEL_DEBUG <const> = 4

local MODES = { off = true, summary = true, full = true }

-- 容量配置键(阶段B)
local LIMIT_KEYS = {
    max_records_per_sec = true,
    max_bytes_per_sec = true,
    max_decode_packet_size = true,
    sample_rate = true,
}

-- 心跳命令码: 打开诊断时在解码子消息之前识别并跳过(所有模式正常转发/回复心跳)
local PING_ID <const> = CmdCode.PBPingCmd
local PONG_ID <const> = CmdCode.PBPongCmd

-- 已审核允许输出正文的协议与字段(白名单外一律仅安全元数据)。
-- 登录/鉴权/票据/支付/私聊/聊天/玩家资料等敏感类别禁止加入本表。
local ALLOW_FIELDS = {
    PBBagGetDataReqCmd = { uid = true, bags_name = true },
}

-- 循环内逐条前置筛选的安全最小行长(元数据骨架下限):
-- 剩余字节连最小元数据行都放不下时, 停止余下的解码与格式化
local SUM_MIN_LINE <const> = 48

-- 独立帧心跳名判定(外层直接是Ping/Pong的帧)
local function ping_name(name)
    return name == "PBPingCmd" or name == "PBPongCmd"
end

-- 子消息心跳判定(msg_type为元数据级字段, 不解码)
local function ping_type(msg_type)
    return msg_type == PING_ID or msg_type == PONG_ID
end

-- 预算截断时余下会产生输出行的子消息数(抑制计数单位="被抑制的输出条";
-- 被心跳过滤的子消息无输出槽位不计; 只读元数据字段, 不解码)
local function emittable_after(ctx, messages, from)
    local n = 0
    for j = from, #messages do
        if not (ctx.ping_filter and ping_type(messages[j].msg_type)) then
            n = n + 1
        end
    end
    return n
end

-- 子消息body大小(元数据级, 不解码)
local function body_size(b)
    if type(b) == "string" then
        return #b
    end
    return tonumber(b and b.len) or 0
end

-- 预算检查(整包入口, 保留快速判断): 条数与字节都未超限, 且窗口字节额度未被
-- 短路标记(本窗口曾连最短输出行都放不下, 后续包直接跳过避免逐包重复解码;
-- tick滚动/运行时上调字节限额/reset恢复)
local function budget_ok(ctx)
    local b = ctx.budget
    return not b.bytes_dead
        and b.records < ctx.limits.max_records_per_sec
        and b.bytes < ctx.limits.max_bytes_per_sec
end

-- 抑制统计口径(修订后复核4): 合计suppressed为混合口径, 细分为
-- 整包跳过数(skipped_pkts)与包内截断行数(trunc_lines), 不为统计解包
local function add_skip(ctx)
    local b = ctx.budget
    b.suppressed = b.suppressed + 1
    b.skipped_pkts = b.skipped_pkts + 1
end

local function add_cut(ctx, n)
    if n > 0 then
        local b = ctx.budget
        b.suppressed = b.suppressed + n
        b.trunc_lines = b.trunc_lines + n
    end
end

-- 窗口字节额度短路: 连最小元数据行都放不下时标记, 后续包入口直接跳过;
-- 仅由字节不足触发(logger异常/条数拒绝不触发)
local function mark_bytes_dead(ctx)
    ctx.budget.bytes_dead = true
end

-- 摘要身份: 每次输出前查询当前连接(局部值显式传参, 不跨包共享——修订后
-- 复核2; 未绑定返回空, 不从登录请求推断, 不用fd查net_id_map)
local function current_ident(ctx, peer)
    if not ctx.identity then
        return ""
    end
    local ok, ident = pcall(ctx.identity, peer)
    if ok and type(ident) == "string" then
        return ident
    end
    return ""
end

-- 追踪/摘要身份(阶段C复核修订4): peer_is_uid=true时peer即uid, 直接标注
-- 已知UID(不交给按net_id查询的身份函数, 避免UID与net_id编号重合时误标
-- 到另一玩家); net_id路径仍走identity(核对当前绑定后认定)
local function ident_of(ctx, peer, peer_is_uid)
    if peer_is_uid then
        return " uid:" .. tostring(peer)
    end
    return current_ident(ctx, peer)
end

-- 确定性采样: rate=1全采, N=每N条采1条; 未采中的计入sampled_out
local function sample_hit(ctx)
    local rate = ctx.limits.sample_rate
    if rate <= 1 then
        return true
    end
    ctx.sample_counter = ctx.sample_counter + 1
    if ctx.sample_counter >= rate then
        ctx.sample_counter = 0
        return true
    end
    ctx.stats.sampled_out = ctx.stats.sampled_out + 1
    return false
end

-- 级别检查: full需DEBUG, summary需INFO; level_check抛错按不启用处理
local function level_ok(ctx, mode)
    local ok, lv = pcall(ctx.level_check)
    if not ok then
        return false
    end
    if mode == "full" then
        return lv and lv >= LEVEL_DEBUG
    end
    if mode == "summary" then
        return lv and lv >= LEVEL_INFO
    end
    return false
end

function M.new(opts)
    opts = opts or {}
    local service = opts.service
    assert(service == "gate" or service == "dgate",
        "GatewayDiagnostics: service must be 'gate' or 'dgate'")

    local protocol = opts.protocol or require("common").protocol
    local node = opts.node
    local count_bound = opts.counters and opts.counters.bound
    local count_pending = opts.counters and opts.counters.pending

    local default_cfg = Config.get()

    local ctx = {
        service = service,
        node = node,
        protocol = protocol,
        clock = opts.clock or moon.clock,
        logger = opts.logger or moon.debug,
        infologger = opts.infologger or moon.info,
        warner = opts.warn or moon.warn,
        jsonpretty = opts.jsonpretty or json.pretty_encode,
        mdecode = opts.mdecode or moon.decode,
        allow_fields = {},
        -- 摘要身份提供者(service注入, 打印路径O(1)查询; 首包未绑定返回空)
        identity = opts.identity,
        mode = {
            rx = default_cfg[service].rx,
            tx = default_cfg[service].tx,
        },
        mode_source = { rx = default_cfg.source, tx = default_cfg.source },
        ping_filter = default_cfg.ping_filter,
        limits = {},
        -- 阶段C限时追踪: targets按uid(gate)/dsid(dgate)为键; net_id仅ds追踪
        -- 携带(绑定具体连接实例, 防同房间下一局串线); expire_at为单调时钟秒;
        -- 追踪预算/采样/字节短路与普通诊断完全独立(不共用budget);
        -- count为当前目标数(0时热路径一次整数比较即跳过)
        trace = {
            targets = {},
            count = 0,
            budget = { records = 0, bytes = 0, suppressed = 0, bytes_dead = false },
        },
        trace_limits = {},
        -- 追踪键解析器(service注入O(1)查询): net_id→uid(gate)/net_id→dsid(dgate);
        -- 仅trace.count>0时才被调用, 不新增逐包RPC或在线表遍历;
        -- 须核对当前绑定(顶号/换局后的旧映射不认定, 复核修订4)
        trace_resolve = opts.trace_resolve,
        -- 追踪实例核对器(dgate注入, 阶段C复核修订2): key→当前绑定连接对象;
        -- DS追踪目标存开启时的连接对象, 匹配时核对仍是同一实例——
        -- 同dsid+net_id的编号复用不继承旧追踪(连接对象不进回执与日志)
        trace_current = opts.trace_current,
        -- 追踪运维记录(阶段C复核补齐5): start/refresh/stop/expire/clear,
        -- 固定类别不含凭据; 注入异常安全(pcall)
        audit = opts.audit or moon.info,
        -- 预算窗口计数(1s统计定时器滚动; RX/TX共享; 限制只作用于诊断日志)。
        -- bytes_dead=窗口字节额度短路标记(连最短行都放不下过一次, 入口直接跳过);
        -- 细分抑制口径: skipped_pkts整包跳过/trunc_lines包内截断(修订后复核4)
        budget = { records = 0, bytes = 0, suppressed = 0, skipped_pkts = 0, trunc_lines = 0, bytes_dead = false },
        sample_counter = 0,
        stats = {
            rx_packets = 0, rx_bytes = 0,
            tx_packets = 0, tx_bytes = 0,
            tx_no_target = 0,
            tx_write_failed = 0,
            ping_filtered = 0,
            printed = 0,
            sampled_out = 0,
            suppressed_total = 0,
            skipped_pkts = 0,
            trunc_lines = 0,
            trace_outputs = 0,
            trace_suppressed_total = 0,
            diag_errors = 0,
        },
        snap = { window_sec = 0, rx_pps = 0, rx_bps = 0, tx_pps = 0, tx_bps = 0 },
        last = {
            ts = 0,
            rx_packets = 0, rx_bytes = 0, tx_packets = 0, tx_bytes = 0,
        },
        last_err_warn = -math.huge,
    }
    ctx.last.ts = ctx.clock()

    for k, v in pairs(default_cfg.limits) do
        ctx.limits[k] = v
    end
    for k, v in pairs(default_cfg.trace) do
        ctx.trace_limits[k] = v
    end
    if opts.trace_limits then
        for k, v in pairs(opts.trace_limits) do
            -- 容错(阶段C复核补齐6): 先取tointeger再比较, 数字字符串(如"60")
            -- 可接受, 非法值保持默认, 不阻止网关初始化
            local n = math.tointeger(v)
            if ctx.trace_limits[k] ~= nil and n and n >= 1 then
                ctx.trace_limits[k] = n
            end
        end
    end
    if opts.limits then
        for k, v in pairs(opts.limits) do
            if LIMIT_KEYS[k] then
                ctx.limits[k] = v
            end
        end
    end

    local level_check = opts.level_check
    if not level_check and opts.debug_check then
        level_check = function()
            if opts.debug_check() then
                return LEVEL_DEBUG
            end
            return 1
        end
    end
    ctx.level_check = level_check or moon.loglevel

    for k, v in pairs(ALLOW_FIELDS) do
        ctx.allow_fields[k] = v
    end
    if opts.allow_fields then
        for k, v in pairs(opts.allow_fields) do
            ctx.allow_fields[k] = v
        end
    end

    -- 固定错误类别告警: 不含原始错误内容, 告警自身失败安全返回, 60秒限频
    function ctx.mark_error(ctx)
        ctx.stats.diag_errors = ctx.stats.diag_errors + 1
        local ok, now = pcall(ctx.clock)
        now = (ok and now) or 0
        if now - ctx.last_err_warn > 60 then
            ctx.last_err_warn = now
            pcall(ctx.warner, "GatewayDiagnostics(", ctx.service, ") diagnostic error (see diag_errors counter)")
        end
    end

    -- 行提交(所有输出共用): 提交前精确校验条数与剩余字节, 仅成功提交后
    -- 才累计printed与预算; 拒绝时计入抑制(整包跳过与包内截断由调用方细分);
    -- 字节不足拒绝时标记窗口字节额度短路(本窗口后续包入口直接跳过,
    -- 避免剩余预算不足时逐包重复解码与JSON构建; logger异常不触发)
    -- @return boolean #是否成功提交
    local function submit_line(ctx, line, use_info)
        local b = ctx.budget
        if b.records >= ctx.limits.max_records_per_sec then
            add_cut(ctx, 1)
            return false
        end
        if b.bytes + #line > ctx.limits.max_bytes_per_sec then
            add_cut(ctx, 1)
            mark_bytes_dead(ctx)
            return false
        end
        local fn = use_info and ctx.infologger or ctx.logger
        local ok = pcall(fn, line)
        if ok then
            ctx.stats.printed = ctx.stats.printed + 1
            b.records = b.records + 1
            b.bytes = b.bytes + #line
        else
            ctx.mark_error(ctx)
        end
        return ok
    end

    -- 元数据行(DEBUG级, 阶段A行为保持)
    function ctx.emit_line(ctx, dir, peer, name, size, tag)
        local suffix = (tag == "sensitive" and " [sensitive: content hidden]")
            or (tag == "not_allowed" and " [content not allowed]")
            or (tag == "oversize" and " [oversize: header only]")
            or ""
        local line = strfmt("[gdiag][%s][%s][%s] %s size:%d%s", ctx.service, dir, peer, name, size, suffix)
        return submit_line(ctx, line, false)
    end

    -- 摘要元数据行(INFO级): 含节点/数字协议号/连接标识/当前连接身份(阶段B修订)。
    -- ident为本次调用的局部身份值(未绑定为空串), 不读取跨包共享状态
    function ctx.emit_summary(ctx, dir, peer, name, size, cmd_id, ident)
        local line = strfmt("[gdiag][%s@%s][%s][%s%s] %s cmd:%s size:%d [summary]",
            ctx.service, tostring(ctx.node), dir, peer, ident or "",
            name, tostring(cmd_id or "?"), size)
        return submit_line(ctx, line, true)
    end

    -- 追踪行提交(阶段C): 走追踪独立预算池且用追踪独立限额(trace_limits,
    -- 与普通诊断limits不共用——计划"容量控制应分别限制全局诊断和限时追踪"),
    -- INFO级输出带[trace]标识; 仅成功提交累计trace_outputs
    local function submit_trace_line(ctx, line)
        local b = ctx.trace.budget
        if b.records >= ctx.trace_limits.max_records_per_sec then
            b.suppressed = b.suppressed + 1
            return false
        end
        if b.bytes + #line > ctx.trace_limits.max_bytes_per_sec then
            b.suppressed = b.suppressed + 1
            b.bytes_dead = true
            return false
        end
        local ok = pcall(ctx.infologger, line)
        if ok then
            ctx.stats.trace_outputs = ctx.stats.trace_outputs + 1
            b.records = b.records + 1
            b.bytes = b.bytes + #line
        else
            ctx.mark_error(ctx)
        end
        return ok
    end

    -- 追踪摘要行(阶段C): 与summary同语义(只读协议头, 不解子消息正文,
    -- 不绕过允许列表), 行带[trace]标识与当前连接身份
    function ctx.emit_trace_summary(ctx, dir, peer, name, size, cmd_id, ident)
        local line = strfmt("[gdiag][%s@%s][%s][%s%s] %s cmd:%s size:%d [trace]",
            ctx.service, tostring(ctx.node), dir, peer, ident or "",
            name, tostring(cmd_id or "?"), size)
        return submit_trace_line(ctx, line)
    end

    -- 已审核协议正文(仅full模式): 构建大JSON前按安全最小长度预筛;
    -- 正文放不下降级为元数据行(仍需过精确检查), 仍放不下则抑制
    function ctx.emit_body(ctx, dir, peer, name, body, size)
        local allow = ctx.allow_fields[name]
        if not allow then
            return true
        end
        local b = ctx.budget
        if b.records >= ctx.limits.max_records_per_sec or b.bytes + SUM_MIN_LINE > ctx.limits.max_bytes_per_sec then
            -- 明显放不下: 不构建JSON, 降级为元数据行
            return ctx.emit_line(ctx, dir, peer, name, size, "not_allowed")
        end
        local filtered = {}
        if type(body) == "table" then
            for k, v in pairs(body) do
                if allow[k] then
                    filtered[k] = v
                end
            end
        end
        local ok, text = pcall(ctx.jsonpretty, filtered)
        if not ok then
            ctx.mark_error(ctx)
            return true
        end
        local line = strfmt("[gdiag][%s][%s][%s] %s size:%d\n%s", ctx.service, dir, peer, name, size, text)
        if b.bytes + #line > ctx.limits.max_bytes_per_sec then
            -- 正文放不下: 降级为元数据行
            return ctx.emit_line(ctx, dir, peer, name, size, "not_allowed")
        end
        return submit_line(ctx, line, false)
    end

    -- 模块级固定函数: full路径打印(白名单正文; 循环逐条前置预算检查,
    -- 耗尽即停止余下子消息的解码与格式化, 余下可输出条数计入抑制)
    local function do_print(ctx, dir, peer, buf, size)
        local protocol = ctx.protocol
        local name, req = protocol.decode(buf)
        if not name then
            return
        end
        local b = ctx.budget
        local limit_r = ctx.limits.max_records_per_sec
        local limit_b = ctx.limits.max_bytes_per_sec
        if name == "PBPacketCmd" then
            local messages = req.messages
            if not messages then
                return
            end
            for i, mp in ipairs(messages) do
                local msg_type = mp.msg_type
                if ctx.ping_filter and ping_type(msg_type) then
                    ctx.stats.ping_filtered = ctx.stats.ping_filtered + 1
                else
                    -- 逐条前置: 实际输出槽位处校验, 预算耗尽停止该包余下的
                    -- 诊断解码与格式化, 余下可输出条数计入抑制(不含心跳项)
                    if b.records >= limit_r then
                        add_cut(ctx, emittable_after(ctx, messages, i))
                        return
                    end
                    if b.bytes + SUM_MIN_LINE > limit_b then
                        add_cut(ctx, emittable_after(ctx, messages, i))
                        mark_bytes_dead(ctx)
                        return
                    end
                    if ping_type(msg_type) then
                        if not ctx.emit_line(ctx, dir, peer, protocol.name(msg_type) or strfmt("cmd:%d", msg_type), size, nil) then
                            add_cut(ctx, emittable_after(ctx, messages, i + 1))
                            return
                        end
                    else
                        local subname = protocol.name(msg_type)
                        if subname and ctx.allow_fields[subname] then
                            -- 已审核协议: 解码子消息并按字段白名单过滤输出
                            local ok, _, submsg = pcall(protocol.DecodeMessagePack, mp)
                            if ok then
                                if not ctx.emit_body(ctx, dir, peer, subname, submsg, size) then
                                    add_cut(ctx, emittable_after(ctx, messages, i + 1))
                                    return
                                end
                            else
                                ctx.mark_error(ctx)
                            end
                        else
                            if not ctx.emit_line(ctx, dir, peer, subname or strfmt("cmd:%d", msg_type), size, "not_allowed") then
                                add_cut(ctx, emittable_after(ctx, messages, i + 1))
                                return
                            end
                        end
                    end
                end
            end
        else
            if ping_name(name) then
                if ctx.ping_filter then
                    ctx.stats.ping_filtered = ctx.stats.ping_filtered + 1
                else
                    ctx.emit_line(ctx, dir, peer, name, size, nil)
                end
            elseif ctx.allow_fields[name] then
                ctx.emit_body(ctx, dir, peer, name, req, size)
            else
                ctx.emit_line(ctx, dir, peer, name, size, "not_allowed")
            end
        end
    end

    -- 模块级固定函数: summary摘要打印(阶段B修订)。
    -- 只读协议头(2字节cmd编号): 独立协议帧不做完整PB解码(不解出正文);
    -- 仅PBPacketCmd解析外层(子消息字段为元数据级); 未知编号/短帧只记
    -- 协议号元数据, 不泄露原始字节; 循环逐条前置预算检查(耗尽停止)。
    -- ident为本次调用的局部身份值(由print_mode查询当前连接传入)
    local function do_summary(ctx, dir, peer, buf, size, ident)
        local protocol = ctx.protocol
        local ok_id, id = pcall(bunpack, buf, "<H")
        local cmd_id = ok_id and id or nil
        local name = cmd_id and protocol.name(cmd_id) or nil
        if not name then
            -- 未知编号或短帧: 仅元数据
            ctx.emit_summary(ctx, dir, peer, strfmt("cmd:%s", tostring(cmd_id or "?")), size, cmd_id, ident)
            return
        end
        if name == "PBPacketCmd" then
            -- decode返回(name, msg)两个值, 跳过name取msg
            local ok, _, req = pcall(protocol.decode, buf)
            if not ok then
                ctx.mark_error(ctx)
                return
            end
            if type(req) ~= "table" then
                return
            end
            local messages = req.messages
            if not messages then
                return
            end
            local b = ctx.budget
            local limit_r = ctx.limits.max_records_per_sec
            local limit_b = ctx.limits.max_bytes_per_sec
            for i, mp in ipairs(messages) do
                local msg_type = mp.msg_type
                if ctx.ping_filter and ping_type(msg_type) then
                    ctx.stats.ping_filtered = ctx.stats.ping_filtered + 1
                else
                    -- 逐条前置: 实际输出槽位处校验, 预算耗尽停止余下的
                    -- 诊断解码与格式化(余下可输出条计入抑制, 不含心跳项)
                    if b.records >= limit_r then
                        add_cut(ctx, emittable_after(ctx, messages, i))
                        return
                    end
                    if b.bytes + SUM_MIN_LINE > limit_b then
                        add_cut(ctx, emittable_after(ctx, messages, i))
                        mark_bytes_dead(ctx)
                        return
                    end
                    local subname = protocol.name(msg_type)
                    if not ctx.emit_summary(ctx, dir, peer,
                        strfmt("%s stub:%d sub:%d", subname or strfmt("cmd:%d", msg_type), mp.stub_id or 0,
                            body_size(mp.msg_body)), size, msg_type, ident) then
                        add_cut(ctx, emittable_after(ctx, messages, i + 1))
                        return
                    end
                end
            end
        else
            -- 独立协议帧: 不解码正文, 一行摘要
            if ctx.ping_filter and ping_name(name) then
                ctx.stats.ping_filtered = ctx.stats.ping_filtered + 1
            else
                ctx.emit_summary(ctx, dir, peer, name, size, cmd_id, ident)
            end
        end
    end

    -- 过期目标统一清理(收尾修订2): tick/trace_list/trace_start容量检查共用,
    -- 每个过期目标只删除/计数/记录一次(expire事件)——查询先于定时器不再漏记;
    -- 沿用单调时钟, 不在逐包收发路径调用
    local function purge_expired(ctx)
        local tr = ctx.trace
        if tr.count == 0 then
            return
        end
        local now = ctx.clock()
        for k, t in pairs(tr.targets) do
            if now >= t.expire_at then
                tr.targets[k] = nil
                tr.count = tr.count - 1
                pcall(ctx.audit, strfmt("[trace][%s@%s] expire target:%d reason:ttl",
                    ctx.service, tostring(ctx.node), k))
            end
        end
    end

    -- 追踪匹配(阶段C): peer_is_uid=true时peer即uid(gate的S2C/SBC下行),
    -- 否则peer为net_id经trace_resolve解析为uid/dsid; ds追踪(net_id非nil)
    -- 须绑定具体连接实例(net_id不符不命中, 防同房间下一局串线)。
    -- 实例核对(阶段C复核修订2): DS追踪还核对开启时绑定的连接对象仍是
    -- 当前绑定(同dsid+net_id编号复用不继承旧追踪); 旧连接迟到关闭不清
    -- 除新追踪(dsid_map已被新连接覆盖, 旧对象核对不中但不删除目标)。
    -- 到期即不命中(立即停止输出); count==0时一次整数比较返回
    local function trace_match(ctx, peer, peer_is_uid)
        local tr = ctx.trace
        if tr.count == 0 then
            return nil
        end
        local now = ctx.clock()
        local t
        if peer_is_uid then
            t = tr.targets[peer]
        elseif ctx.trace_resolve then
            local key = ctx.trace_resolve(peer)
            if key ~= nil then
                t = tr.targets[key]
            end
        end
        if t and now < t.expire_at and (t.net_id == nil or t.net_id == peer or peer_is_uid) then
            if t.instance ~= nil then
                local cur = ctx.trace_current and ctx.trace_current(t.key)
                if cur ~= t.instance then
                    return nil
                end
            end
            return t
        end
        return nil
    end

    -- 追踪路径摘要(阶段C): 与summary同语义(只读协议头, 不解子消息正文);
    -- 不过滤心跳(追踪单目标的心跳即连接活性排障信息); 走追踪独立预算
    local function do_trace_summary(ctx, dir, peer, buf, size, ident)
        local protocol = ctx.protocol
        local ok_id, id = pcall(bunpack, buf, "<H")
        local cmd_id = ok_id and id or nil
        local name = cmd_id and protocol.name(cmd_id) or nil
        if not name then
            ctx.emit_trace_summary(ctx, dir, peer, strfmt("cmd:%s", tostring(cmd_id or "?")), size, cmd_id, ident)
            return
        end
        if name == "PBPacketCmd" then
            local ok, _, req = pcall(protocol.decode, buf)
            if not ok then
                ctx.mark_error(ctx)
                return
            end
            if type(req) ~= "table" then
                return
            end
            local messages = req.messages
            if not messages then
                return
            end
            local b = ctx.trace.budget
            local limit_r = ctx.trace_limits.max_records_per_sec
            local limit_b = ctx.trace_limits.max_bytes_per_sec
            for i, mp in ipairs(messages) do
                if b.records >= limit_r then
                    b.suppressed = b.suppressed + (#messages - i + 1)
                    return
                end
                if b.bytes + SUM_MIN_LINE > limit_b then
                    b.suppressed = b.suppressed + (#messages - i + 1)
                    b.bytes_dead = true
                    return
                end
                local subname = protocol.name(mp.msg_type)
                if not ctx.emit_trace_summary(ctx, dir, peer,
                    strfmt("%s stub:%d sub:%d", subname or strfmt("cmd:%d", mp.msg_type), mp.stub_id or 0,
                        body_size(mp.msg_body)), size, mp.msg_type, ident) then
                    b.suppressed = b.suppressed + (#messages - i)
                    return
                end
            end
        else
            ctx.emit_trace_summary(ctx, dir, peer, name, size, cmd_id, ident)
        end
    end

    -- 追踪检查(阶段C): 命中且未到期才输出; 独立于普通诊断模式(off仍生效),
    -- INFO级别以下跳过(不自动修改全局级别); 超大包只留方向/连接/长度。
    -- 身份(复核修订4): peer_is_uid直标已知UID, net_id路径走identity
    local function trace_check(ctx, dir, peer, msg_or_buf, size, use_msg, peer_is_uid)
        local t = trace_match(ctx, peer, peer_is_uid)
        if not t then
            return
        end
        local ok, lv = pcall(ctx.level_check)
        if not ok or not lv or lv < LEVEL_INFO then
            return
        end
        -- 追踪预算入口快判断(独立池+独立限额): 耗尽/短路时按整包+1抑制
        local b = ctx.trace.budget
        if b.bytes_dead or b.records >= ctx.trace_limits.max_records_per_sec
            or b.bytes >= ctx.trace_limits.max_bytes_per_sec then
            b.suppressed = b.suppressed + 1
            return
        end
        -- 超大包降级: 不为追踪解外层包(追踪独立限额)
        if size and size > ctx.trace_limits.max_decode_packet_size then
            ctx.emit_trace_summary(ctx, dir, peer, "oversize", size, nil, ident_of(ctx, peer, peer_is_uid))
            return
        end
        local buf = msg_or_buf
        if use_msg then
            local okm, b2 = pcall(ctx.mdecode, msg_or_buf, "B")
            if not okm then
                ctx.mark_error(ctx)
                return
            end
            buf = b2
        end
        local okp = pcall(do_trace_summary, ctx, dir, peer, buf, size, ident_of(ctx, peer, peer_is_uid))
        if not okp then
            ctx.mark_error(ctx)
        end
    end

    -- 追踪检查安全入口(阶段C复核修订3): 仅在有追踪目标时以固定函数+局部
    -- pcall包裹整个检查链(匹配/时钟/解析器/身份/降级/输出)——诊断异常不得
    -- 中断业务收发(服务先诊断后redirect/write); 异常按已有机制记一次错误
    -- 并限频(mark_error), 继续普通诊断与转发; 无追踪时保持整数比较快跳过
    local function trace_check_safe(ctx, dir, peer, msg_or_buf, size, use_msg, peer_is_uid)
        if ctx.trace.count == 0 then
            return
        end
        local okt = pcall(trace_check, ctx, dir, peer, msg_or_buf, size, use_msg, peer_is_uid)
        if not okt then
            ctx.mark_error(ctx)
        end
    end

    -- 按模式选择打印函数的公共路径: 追踪(独立)→级别→包入口预算→采样→身份→超大降级→解码
    -- no_trace为true时跳过追踪检查(调用方已单独做过, 防重)
    local function print_mode(ctx, dir, peer, msg_or_buf, size, mode, use_msg, peer_is_uid, no_trace)
        -- 限时追踪(阶段C): 独立于普通诊断模式/预算/采样, off下仍生效;
        -- 无追踪目标时一次整数比较即跳过(低开销)
        if not no_trace then
            trace_check_safe(ctx, dir, peer, msg_or_buf, size, use_msg, peer_is_uid)
        end
        if mode == "off" then
            return
        end
        if not level_ok(ctx, mode) then
            return
        end
        -- 包入口快速判断: 整包跳过(不解码, 计入整包跳过抑制口径)
        if not budget_ok(ctx) then
            add_skip(ctx)
            return
        end
        -- 采样: 每个外层包一次决策
        if not sample_hit(ctx) then
            return
        end
        -- 摘要身份: 当前调用的局部值(仅summary模式每包一次O(1)查询; 首包未绑定
        -- 为空, 不跨包共享——修订后复核2; 超大包降级行同用当前连接身份;
        -- peer_is_uid时直标已知UID, 不交给按net_id查询的身份函数——复核修订4)
        local ident = ""
        if mode == "summary" then
            ident = ident_of(ctx, peer, peer_is_uid)
        end
        -- 超大包降级: 只留方向/连接标识/长度, 不为诊断解外层包
        if size and size > ctx.limits.max_decode_packet_size then
            if mode == "summary" then
                ctx.emit_summary(ctx, dir, peer, "oversize", size, nil, ident)
            else
                ctx.emit_line(ctx, dir, peer, "oversize", size, "oversize")
            end
            return
        end
        local buf = msg_or_buf
        if use_msg then
            local ok, b = pcall(ctx.mdecode, msg_or_buf, "B")
            if not ok then
                ctx.mark_error(ctx)
                return
            end
            buf = b
        end
        local okp
        if mode == "summary" then
            okp = pcall(do_summary, ctx, dir, peer, buf, size, ident)
        else
            okp = pcall(do_print, ctx, dir, peer, buf, size)
        end
        if not okp then
            ctx.mark_error(ctx)
        end
    end

    local diag = {}

    ---上行收包计量(不打印): socket message回调入口计一次(含首包/排队期丢弃包)
    function diag.count_rx(peer, msg)
        ctx.stats.rx_packets = ctx.stats.rx_packets + 1
        local ok, buf = pcall(ctx.mdecode, msg, "B")
        if not ok then
            ctx.mark_error(ctx)
            return 0
        end
        local ok2, size = pcall(buffer_size, buf)
        if not ok2 then
            ctx.mark_error(ctx)
            return 0
        end
        ctx.stats.rx_bytes = ctx.stats.rx_bytes + size
        return size
    end

    ---上行诊断打印: off跳过; summary用INFO级摘要; full用DEBUG级白名单正文
    function diag.print_rx(peer, msg, size)
        print_mode(ctx, "Recv", peer, msg, size, ctx.mode.rx, true)
    end

    ---count_rx+print_rx组合(正常上行路径)
    function diag.recv(peer, msg)
        local size = diag.count_rx(peer, msg)
        diag.print_rx(peer, msg, size)
        return size
    end

    ---首包包级一次性决策(收尾复核交接1): 首包子消息循环前由service调用一次,
    ---mode/级别/预算/采样各判断一次——窗口耗尽时按**整包跳过**口径只计一次,
    ---采中放行后循环内因余量变化放不下的子消息由log_event按**包内截断行**
    ---统计(剩余1条+两条登录子消息: 打印1/跳过0/截断1)。off/级别不足返回
    ---false且无副作用; 不改变登录业务处理
    function diag.first_packet_gate()
        local mode = ctx.mode.rx
        if mode == "off" then
            return false
        end
        if not level_ok(ctx, mode) then
            return false
        end
        if not budget_ok(ctx) then
            add_skip(ctx)
            return false
        end
        return sample_hit(ctx)
    end

    ---首包事件元数据: 复用业务解码所得协议名/长度/连接标识;
    ---受诊断rx开关/全局级别/预算/采样控制(与普通包相同的每包一次采样决策);
    ---cmd_id为可选数字协议号(调用点复用业务解码的msg_type, summary摘要行展示);
    ---pre_sampled为可选的包级决策(first_packet_gate结果, 同包多条登录子消息
    ---复用——true时放行逐条输出, 放不下的子消息按截断行统计; false时直接跳过;
    ---不传则逐条独立决策); 首包未绑定只标连接标识, 不查询不猜测身份
    function diag.log_event(dir, peer, name, size, cmd_id, pre_sampled)
        local mode = ctx.mode.rx
        if mode == "off" then
            return
        end
        if not level_ok(ctx, mode) then
            return
        end
        if pre_sampled == nil then
            -- 兼容路径(未做包级决策): 独立判断预算与采样(整包跳过口径)
            if not budget_ok(ctx) then
                add_skip(ctx)
                return
            end
            pre_sampled = sample_hit(ctx)
        end
        if not pre_sampled then
            return
        end
        -- emit拒绝由submit_line统一按截断行计数(本行1条), 此处不再重复计
        if mode == "summary" then
            ctx.emit_summary(ctx, dir, peer, name, size, cmd_id, "")
        else
            ctx.emit_line(ctx, dir, peer, name, size, "sensitive")
        end
    end

    ---下行发包计量: 按实际发往每个有效目标的写入尝试计一次;
    ---peer_is_uid为true时peer即uid(gate的S2C/SBC下行, 追踪直查uid键),
    ---否则peer为net_id(gate的D2C及dgate全部下行, 追踪经trace_resolve解析);
    ---追踪独立于allow_print(阶段C: S2C单发原"仅计量"路径的追踪走INFO摘要行,
    ---不改变其普通正文打印默认关闭的约定), 普通打印仍由allow_print控制
    function diag.send(peer, buf, allow_print, peer_is_uid)
        ctx.stats.tx_packets = ctx.stats.tx_packets + 1
        local ok, size = pcall(buffer_size, buf)
        if ok then
            ctx.stats.tx_bytes = ctx.stats.tx_bytes + size
        else
            size = 0
            ctx.mark_error(ctx)
        end
        if ctx.trace.count > 0 then
            trace_check_safe(ctx, "Send", peer, buf, size, false, peer_is_uid)
        end
        if allow_print ~= false then
            print_mode(ctx, "Send", peer, buf, size, ctx.mode.tx, false, peer_is_uid, true)
        end
        return size
    end

    ---socket.write明确返回false: 另计tx_write_failed(口径不变)
    function diag.write_failed()
        ctx.stats.tx_write_failed = ctx.stats.tx_write_failed + 1
    end

    ---找不到收发目标: 不计发送, 单列计数
    function diag.no_target()
        ctx.stats.tx_no_target = ctx.stats.tx_no_target + 1
    end

    ---独立统计定时器约每秒调用一次: 速率快照+预算窗口滚动+抑制汇总
    function diag.tick(now)
        now = now or ctx.clock()
        local dt = now - ctx.last.ts
        if dt < 0.001 then
            dt = 0.001
        end
        ctx.snap.window_sec = dt
        ctx.snap.rx_pps = (ctx.stats.rx_packets - ctx.last.rx_packets) / dt
        ctx.snap.rx_bps = (ctx.stats.rx_bytes - ctx.last.rx_bytes) / dt
        ctx.snap.tx_pps = (ctx.stats.tx_packets - ctx.last.tx_packets) / dt
        ctx.snap.tx_bps = (ctx.stats.tx_bytes - ctx.last.tx_bytes) / dt
        ctx.last.ts = now
        ctx.last.rx_packets = ctx.stats.rx_packets
        ctx.last.rx_bytes = ctx.stats.rx_bytes
        ctx.last.tx_packets = ctx.stats.tx_packets
        ctx.last.tx_bytes = ctx.stats.tx_bytes

        -- 预算窗口滚动与抑制汇总(每窗口最多一次, 汇总行不占预算不计printed)。
        -- 合计suppressed为混合口径, 汇总行同时细分整包跳过与包内截断(修订后复核4)
        local sup = ctx.budget.suppressed
        if sup > 0 then
            ctx.stats.suppressed_total = ctx.stats.suppressed_total + sup
            ctx.stats.skipped_pkts = ctx.stats.skipped_pkts + ctx.budget.skipped_pkts
            ctx.stats.trunc_lines = ctx.stats.trunc_lines + ctx.budget.trunc_lines
            local line = strfmt(
                "[gdiag][%s][Summary] suppressed=%d in last window (skip %d pkts, cut %d lines; budget %d rec/s, %d B/s, sample 1/%d)",
                ctx.service, sup, ctx.budget.skipped_pkts, ctx.budget.trunc_lines,
                ctx.limits.max_records_per_sec,
                ctx.limits.max_bytes_per_sec, ctx.limits.sample_rate)
            pcall(ctx.infologger, line)
        end
        ctx.budget.suppressed = 0
        ctx.budget.skipped_pkts = 0
        ctx.budget.trunc_lines = 0
        ctx.budget.records = 0
        ctx.budget.bytes = 0
        -- 窗口滚动恢复字节额度(短路标记仅本窗口有效)
        ctx.budget.bytes_dead = false

        -- 追踪独立预算池滚动(阶段C): 与普通诊断池互不影响, 不发汇总行
        local tb = ctx.trace.budget
        if tb.suppressed > 0 then
            ctx.stats.trace_suppressed_total = ctx.stats.trace_suppressed_total + tb.suppressed
        end
        tb.suppressed = 0
        tb.records = 0
        tb.bytes = 0
        tb.bytes_dead = false

        -- 过期追踪目标清理(低频兜底; 输出侧到期即不命中, 立即停止)。
        -- 统一走purge_expired(收尾修订2): expire事件记录与list/容量检查同源
        purge_expired(ctx)
    end

    ---只读状态快照: 不清零, 可连续查询
    function diag.status()
        local st = {
            node = ctx.node,
            service = ctx.service,
            mode = { rx = ctx.mode.rx, tx = ctx.mode.tx, source = { rx = ctx.mode_source.rx, tx = ctx.mode_source.tx } },
            ping_filter = ctx.ping_filter,
            limits = {
                max_records_per_sec = ctx.limits.max_records_per_sec,
                max_bytes_per_sec = ctx.limits.max_bytes_per_sec,
                max_decode_packet_size = ctx.limits.max_decode_packet_size,
                sample_rate = ctx.limits.sample_rate,
            },
            window_sec = strfmt("%.3f", ctx.snap.window_sec),
            rate = {
                rx_packets_per_sec = strfmt("%.1f", ctx.snap.rx_pps),
                rx_bytes_per_sec = strfmt("%.1f", ctx.snap.rx_bps),
                tx_packets_per_sec = strfmt("%.1f", ctx.snap.tx_pps),
                tx_bytes_per_sec = strfmt("%.1f", ctx.snap.tx_bps),
            },
            total = {
                rx_packets = ctx.stats.rx_packets, rx_bytes = ctx.stats.rx_bytes,
                tx_packets = ctx.stats.tx_packets, tx_bytes = ctx.stats.tx_bytes,
                tx_no_target = ctx.stats.tx_no_target,
                tx_write_failed = ctx.stats.tx_write_failed,
            },
            logs = {
                printed = ctx.stats.printed,
                ping_filtered = ctx.stats.ping_filtered,
                sampled_out = ctx.stats.sampled_out,
                suppressed_window = ctx.budget.suppressed,
                -- 抑制细分口径: 整包跳过数与包内截断行数(合计为混合口径)
                suppressed_window_pkts = ctx.budget.skipped_pkts,
                suppressed_window_lines = ctx.budget.trunc_lines,
                suppressed_total = ctx.stats.suppressed_total,
                suppressed_pkts_total = ctx.stats.skipped_pkts,
                suppressed_lines_total = ctx.stats.trunc_lines,
                diag_errors = ctx.stats.diag_errors,
            },
            trace = {
                active = ctx.trace.count,
                outputs = ctx.stats.trace_outputs,
                suppressed_window = ctx.trace.budget.suppressed,
                suppressed_total = ctx.stats.trace_suppressed_total,
                -- 当前级别能否输出追踪(收尾修订2: 启动后调整全局级别也可从状态确认)
                level_ok = (function()
                    local ok, lv = pcall(ctx.level_check)
                    return ok and lv ~= nil and lv >= LEVEL_INFO or false
                end)(),
                limits = {
                    default_sec = ctx.trace_limits.default_sec,
                    max_sec = ctx.trace_limits.max_sec,
                    max_targets = ctx.trace_limits.max_targets,
                    max_records_per_sec = ctx.trace_limits.max_records_per_sec,
                    max_bytes_per_sec = ctx.trace_limits.max_bytes_per_sec,
                    max_decode_packet_size = ctx.trace_limits.max_decode_packet_size,
                },
            },
        }
        if count_bound then
            st.connections = { bound = count_bound(), pending = (count_pending and count_pending()) or 0 }
        end
        return st
    end

    ---设置诊断模式: dir ∈ rx/tx/both, m ∈ off/summary/full
    function diag.set_mode(dir, m)
        if dir ~= "rx" and dir ~= "tx" and dir ~= "both" then
            return false, "invalid dir: " .. tostring(dir)
        end
        if not MODES[m] then
            return false, "invalid mode: " .. tostring(m)
        end
        if dir == "both" then
            ctx.mode.rx = m
            ctx.mode.tx = m
            ctx.mode_source.rx = "runtime"
            ctx.mode_source.tx = "runtime"
        else
            ctx.mode[dir] = m
            ctx.mode_source[dir] = "runtime"
        end
        return true
    end

    ---设置容量配置: key ∈ LIMIT_KEYS, value为正整数。
    ---上调字节限额时恢复被短路的窗口额度(修订后复核3)
    function diag.set_limit(key, value)
        if not LIMIT_KEYS[key] then
            return false, "invalid limit key: " .. tostring(key)
        end
        local v = math.tointeger(value)
        if not v or v < 1 then
            return false, "invalid limit value: " .. tostring(value)
        end
        local old = ctx.limits[key]
        ctx.limits[key] = v
        if key == "max_bytes_per_sec" and old and v > old then
            ctx.budget.bytes_dead = false
        end
        return true
    end

    ---ping过滤开关: true=不打印心跳(默认), false=打印心跳
    function diag.set_ping_filter(on)
        ctx.ping_filter = on and true or false
        return true
    end

    ---开启限时追踪(阶段C): key为目标键(gate=uid/dgate=dsid, 正整数);
    ---seconds缺省取default_sec, 上限max_sec; net_id仅DS追踪携带;
    ---instance为DS追踪的连接对象(阶段C复核修订2, 仅服务内部核对,
    ---不进入RPC回执与日志); 重复开启同一目标刷新有效期并重绑当前
    ---net_id/连接对象; 每服务并发目标数上限max_targets。
    ---回执含level_warning(阶段C复核补齐5): 当前全局级别低于INFO时
    ---明确告知无法输出(不自动修改全局级别)
    function diag.trace_start(key, seconds, net_id, instance)
        local k = math.tointeger(key)
        if not k or k < 1 then
            return false, "invalid target id: " .. tostring(key)
        end
        local sec = math.tointeger(seconds) or ctx.trace_limits.default_sec
        if sec < 1 then
            sec = ctx.trace_limits.default_sec
        end
        if sec > ctx.trace_limits.max_sec then
            sec = ctx.trace_limits.max_sec
        end
        local tr = ctx.trace
        local is_new = tr.targets[k] == nil
        local t = tr.targets[k]
        if not t then
            if tr.count >= ctx.trace_limits.max_targets then
                -- 满额时先清理已到期目标(收尾修订2: 到期后未tick即开启新目标
                -- 的窗口不再误报满)
                purge_expired(ctx)
            end
            if tr.count >= ctx.trace_limits.max_targets then
                return false, strfmt("trace target limit reached (%d)", ctx.trace_limits.max_targets)
            end
            t = { key = k }
            tr.targets[k] = t
            tr.count = tr.count + 1
        else
            t.key = k
        end
        t.start_at = ctx.clock()
        t.expire_at = t.start_at + sec
        t.net_id = net_id
        t.instance = instance
        -- 运维记录(复核补齐5): start/refresh含节点/目标/时长/到期时刻, 无凭据
        pcall(ctx.audit, strfmt("[trace][%s@%s] %s target:%d%s ttl:%ds expire_in:%ds",
            ctx.service, tostring(ctx.node), is_new and "start" or "refresh",
            k, net_id and strfmt(" net_id:%d", net_id) or "", sec, sec))
        -- 级别提示: WARN/ERROR下追踪无法输出(不改全局级别, 由运维自行调整)
        local level_warning
        local ok, lv = pcall(ctx.level_check)
        if not ok or not lv or lv < LEVEL_INFO then
            level_warning = "current global log level below INFO: trace lines will not be output (use S1 loglevel INFO)"
        end
        return true, {
            key = k,
            seconds = sec,
            net_id = net_id,
            started = strfmt("%.3f", t.start_at),
            expire_in = sec,
            level_warning = level_warning,
        }
    end

    ---停止指定目标追踪: 返回该目标启停信息(不记录凭据, 只记时间/节点/目标);
    ---运维记录stop事件(原因:manual)
    function diag.trace_stop(key)
        local k = math.tointeger(key)
        if not k or k < 1 then
            return false, "invalid target id: " .. tostring(key)
        end
        local t = ctx.trace.targets[k]
        if not t then
            return false, "target not traced: " .. tostring(key)
        end
        local info = {
            key = k,
            net_id = t.net_id,
            started = strfmt("%.3f", t.start_at),
            expire_at = strfmt("%.3f", t.expire_at),
        }
        ctx.trace.targets[k] = nil
        ctx.trace.count = ctx.trace.count - 1
        pcall(ctx.audit, strfmt("[trace][%s@%s] stop target:%d reason:manual",
            ctx.service, tostring(ctx.node), k))
        return true, info
    end

    ---列出当前有效追踪(阶段C): 到期目标立即移除(输出侧已不命中)。
    ---统一走purge_expired(收尾修订2): 查询先于定时器时到期事件也被记录,
    ---每个目标只删一次; 按key排序, 含目标/net_id/启动时间/剩余秒数
    function diag.trace_list()
        purge_expired(ctx)
        local now = ctx.clock()
        local out = {}
        for k, t in pairs(ctx.trace.targets) do
            out[#out + 1] = {
                key = k,
                net_id = t.net_id,
                started = strfmt("%.3f", t.start_at),
                expire_in = strfmt("%.3f", t.expire_at - now),
            }
        end
        table.sort(out, function(a, b) return a.key < b.key end)
        return out
    end

    ---清除全部追踪(一键止损): 重置追踪独立预算池, 返回(true, 清除数)。
    ---reason进运维记录(manual/reset/packetlog-off), 不进回执
    function diag.trace_clear(reason)
        local n = ctx.trace.count
        ctx.trace.targets = {}
        ctx.trace.count = 0
        local b = ctx.trace.budget
        ctx.stats.trace_suppressed_total = ctx.stats.trace_suppressed_total + b.suppressed
        b.records = 0
        b.bytes = 0
        b.suppressed = 0
        b.bytes_dead = false
        pcall(ctx.audit, strfmt("[trace][%s@%s] clear count:%d reason:%s",
            ctx.service, tostring(ctx.node), n, tostring(reason or "manual")))
        return true, n
    end

    ---恢复文件默认配置(含limits, 不清除累计统计); 同时恢复窗口字节额度
    ---并清除全部临时追踪(计划: reset恢复配置并清除所有临时追踪)
    function diag.reset()
        local cfg = Config.get()
        ctx.mode.rx = cfg[service].rx
        ctx.mode.tx = cfg[service].tx
        ctx.mode_source.rx = cfg.source
        ctx.mode_source.tx = cfg.source
        ctx.ping_filter = cfg.ping_filter
        for k, v in pairs(cfg.limits) do
            ctx.limits[k] = v
        end
        ctx.budget.bytes_dead = false
        diag.trace_clear("reset")
        return true
    end

    return diag
end

return M

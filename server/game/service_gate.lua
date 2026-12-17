--require("common.LuaPanda").start("127.0.0.1", 8818)

local moon = require("moon")
local seri = require("seri")
local socket = require("moon.socket")
local common = require("common")
local setup = require("common.setup")
local buffer = require("buffer")
local json = require "json"
local protocol = common.protocol
local GameDef = common.GameDef
local CmdCode = common.CmdCode
local wfront = buffer.write_front
local conf = ...

local redirect = moon.redirect

local PTYPE_C2S = GameDef.PTYPE_C2S

---@class gate_context:base_context
---@field scripts gate_scripts
local context = {
    conf = conf,
    uid_map = {},
    fd_map = {},
    net_id_map = {},  --直连到本Gate的所有客户端
    auth_watch = {},
}

-- 网关诊断(阶段A, 见GATE_LOGGING_PLAN.md): 协议日志独立开关/心跳过滤/登录脱敏/
-- 包量字节统计。setup前建立, 计数回调惰性求值; off时高频路径只计数不解码。
local GatewayDiagnostics = require("common.GatewayDiagnostics")
context.diag = GatewayDiagnostics.new({
    service = "gate",
    node = moon.env("NODE"),
    counters = {
        -- 查询时按有效绑定统计(低频管理路径), 排队中(auth_watch)与已绑定分开
        bound = function() return table.size(context.uid_map) end,
        pending = function() return table.size(context.auth_watch) end,
    },
    -- 摘要身份提供者(仅summary打印路径逐包O(1)查询, off不调用; 首包未绑定为空)。
    -- 复核修订4: 核对当前绑定(uid_map[uid]==c)后才认定——顶号后旧连接的
    -- 残留映射不误标身份(只改诊断解析, 不改连接清理与业务路由)
    identity = function(peer)
        local c = context.net_id_map[peer]
        if c and c.uid and context.uid_map[c.uid] == c then
            return " uid:" .. c.uid
        end
        return ""
    end,
    -- 追踪键解析器(阶段C): net_id→uid; 仅trace.count>0时被调用,
    -- 本地表O(1)查询, 不新增逐包RPC或在线表遍历; 同样核对当前绑定
    -- (顶号后旧net_id的迟到包不命中追踪)
    trace_resolve = function(peer)
        local c = context.net_id_map[peer]
        if c and c.uid and context.uid_map[c.uid] == c then
            return c.uid
        end
        return nil
    end,
})

setup(context)

-- 独立统计定时器: 每秒生成一次速率快照(独立协程, 不在收发回调内等待)
moon.async(function()
    while true do
        moon.sleep(1000)
        context.diag.tick()
    end
end)

socket.on("accept", function(fd, msg)
    print("client: accept ", fd, moon.decode(msg, "Z"))
    socket.set_enable_chunked(fd, "w")
    --socket.settimeout(fd, 60)
end)

socket.on("message", function(fd, msg)
    local c = context.fd_map[fd]
    if not c then
        ---first message must be auth message
        -- 首包只计量一次(诊断不做PB解包: 登录元数据行复用业务解码结果,
        -- 统一受诊断rx开关/全局级别/脱敏策略控制)
        local first_size = context.diag.count_rx(fd, msg)
        context.auth_watch[fd] = tostring(msg)
        local name, req = protocol.decode(moon.decode(msg,"B"))
        -- 外层包一次包级决策(整包跳过/采样/放行各判一次, 同包多条登录子
        -- 消息复用; 窗口耗尽整包跳过只计一次, 不改变业务处理)
        local diag_pre = context.diag.first_packet_gate()
        for key, MessagePack in ipairs(req.messages) do
            local reqmsg = {}
            reqmsg.msg_context = {
                net_id = MessagePack.net_id,
                broadcast = MessagePack.broadcast,
                stub_id =    MessagePack.stub_id,
                msg_type =   MessagePack.msg_type
              }
           local subname,submsg = protocol.DecodeMessagePack(MessagePack)
            --先校验协议版本号
            if subname == "PBClientLoginReqCmd" then
                -- 登录事件元数据(替代原直接moon.debug, 避免绕过诊断开关):
                -- 正文含authkey/auth_ticket/password, 只保留安全元数据
                context.diag.log_event("Recv", fd, subname, first_size, MessagePack.msg_type, diag_pre)
                reqmsg.msg = submsg
                reqmsg.sign = context.auth_watch[fd]
                reqmsg.fd = fd
                reqmsg.addr = socket.getaddress(fd)
                reqmsg.pull = false
                reqmsg.isDS = false
                moon.send("lua", context.addr_auth, subname, reqmsg)
            else
                -- 保留必要错误元数据(移除submsg参数: 未审核协议正文不进error日志)
                moon.error("client: message", fd, subname)
            end
        end
    else
        -- 收包入口计量(含登录排队期间被丢弃的重发请求)
        local size = context.diag.count_rx(c.net_id, msg)
        if not c.addr_user then
            -- 登录中连接(BindGnId后BindUser前, 含登录排队等待): 无user服务可转发,
            -- 显式丢弃, 避免redirect(nil)每条消息抛Lua错误刷error日志;
            -- 同连接重发的登录请求也在此丢弃(排队位置由auth定时Sync推送);
            -- 丢弃路径只计量, 丢弃前不做诊断解包打印
            return
        end
        -- 正常上行诊断: full+DEBUG时打印(心跳过滤/白名单/异常隔离)
        context.diag.print_rx(c.net_id, msg, size)
        c.last_ping_time = moon.time()
        redirect(msg, c.addr_user, GameDef.PTYPE_C2S, 0, 0)
    end
end)

socket.on("close", function(fd, msg)
    moon.warn("client: close", fd, msg)
    local data = moon.decode(msg, "Z")
    context.auth_watch[fd] = nil
    local c = context.fd_map[fd]
    if not c then
        print("client: close", fd, data)
        return
    end
     -- 发送消息通知所在的ds
    local DisconnectGateCmd = {
        srcGnId = c.net_id
    }
    if c.ds_net_id then
        context.S2D(c.ds_net_id, CmdCode["dsgatepb.DisconnectGateCmd"], DisconnectGateCmd, 0)
    end
    context.fd_map[fd] = nil
    -- 条件删除: 顶号后旧连接的close不应删掉新登录写入的注册表项
    if c.uid and context.uid_map[c.uid] == c then
        context.uid_map[c.uid] = nil -- body
    end
    if c.net_id and context.net_id_map[c.net_id] == c then
        context.net_id_map[c.net_id] = nil
    end
    -- 透传net_id: Auth侧按连接比对, 旧连接断开不再把新登录顶下线
    moon.send('lua', context.addr_auth, "Auth.Disconnect", c.uid, c.net_id)
    print("client: close", fd, c.uid, data)
end)

moon.raw_dispatch("S2C",function(msg)
    local buf = moon.decode(msg, "L")
    local uid = seri.unpack_one(buf, true)
    if type(uid) == "number" then
        local c = context.uid_map[uid]
        if not c then
            -- 无目标不计发送, 单列计数
            context.diag.no_target()
            return
        end

        -- 注意: socket.write 会接管 buf 的所有权(内部按裸指针构造 shared_ptr),
        -- 调用后 buf 可能已被释放, 因此诊断必须在 write 之前
        -- 单发S2C正文打印保持原有默认关闭(仅计量); 追踪不受allow_print影响
        context.diag.send(uid, buf, false, true)

        if not socket.write(c.fd, buf) then
            -- 写入明确失败另计(计量保持写入尝试口径; 移交后只用返回值, 不读不补发)
            context.diag.write_failed()
        end
    else
        local p = moon.ref_buffer(buf)
        for _, one in ipairs(uid) do
            local c = context.uid_map[one]
            if c then
                -- 按实际发往每个有效目标计量; 打印在write_ref_buffer之前
                -- (S2C列表收件人为uid, 追踪直查uid键)
                context.diag.send(one, buf, true, true)
                socket.write_ref_buffer(c.fd,p)
            end
        end
        moon.unref_buffer(p)
    end
end)

moon.raw_dispatch("SBC",function(msg)
    local buf = moon.decode(msg, "L")
    -- SBC无内部路由前缀, 不新增拆包; 按收件人累计计量, 打印在write之前
    local p = moon.ref_buffer(buf)
    for uid, c in pairs(context.uid_map) do
        -- (SBC收件人为uid, 追踪直查uid键)
        context.diag.send(uid, buf, true, true)
        socket.write_ref_buffer(c.fd,p)
    end
    moon.unref_buffer(p)
end)

moon.raw_dispatch("D2C",function(msg)
    local buf = moon.decode(msg, "L")
    local net_id = seri.unpack_one(buf, true)
    if type(net_id) == "number" then
        local c = context.net_id_map[net_id]
        if not c then
            -- 客户端没有找到,如果是ServerForward可以通知服务器删除客户端
            -- moon.error(string.format("D2C net_id = %d not found", net_id))
            -- moon.error(string.format("context.net_id_map = %s", json.pretty_encode(context.net_id_map)))
            context.diag.no_target()
            return
        end

        -- 注意: socket.write 会接管 buf 的所有权(内部按裸指针构造 shared_ptr),
        -- 调用后 buf 可能已被释放, 因此诊断必须在 write 之前
        context.diag.send(net_id, buf)

        if not socket.write(c.fd, buf) then
            -- 写入明确失败另计(计量保持写入尝试口径; 移交后只用返回值, 不读不补发)
            context.diag.write_failed()
        end
    else
        local p = moon.ref_buffer(msg)
        for _, one in ipairs(net_id) do
            local c = context.GnId_map[one]
            if c then
                context.diag.send(one, buf)
                socket.write_ref_buffer(c.fd,p)
            end
        end
        moon.unref_buffer(p)
    end
end)


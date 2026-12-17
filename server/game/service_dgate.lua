--require("common.LuaPanda").start("127.0.0.1", 8818)
local moon = require("moon")
local seri = require("seri")
local socket = require("moon.socket")
local common = require("common")
local setup = require("common.setup")
local json = require "json"
local protocol = common.protocol
local GameDef = common.GameDef
local CmdCode = common.CmdCode
local conf = ...

local redirect = moon.redirect

local PTYPE_D2S = GameDef.PTYPE_D2S

---@class gate_context:base_context
---@field scripts gate_scripts
local context = {
    conf = conf,
    dsid_map = {},
    net_id_map = {},  --直连到本Gate的所有ds服务器,gateNetId
    fd_map = {},
    auth_watch = {},
   }

-- 网关诊断(阶段A, 见GATE_LOGGING_PLAN.md): 协议日志独立开关/心跳过滤/DS登录脱敏/
-- 包量字节统计。setup前建立, 计数回调惰性求值; off时高频路径只计数不解码。
local GatewayDiagnostics = require("common.GatewayDiagnostics")
context.diag = GatewayDiagnostics.new({
    service = "dgate",
    node = moon.env("NODE"),
    counters = {
        -- 查询时按有效绑定统计(低频管理路径): 仅统计完成DS绑定(addr_dsnode)的连接。
        -- 真实Auth流程先DGate.BindGnId(排队注册, 无addr_dsnode), 待DGate.BindDS
        -- 才完成绑定, 不按整个net_id_map计(否则排队期重复计数), 也不按房间号去重
        bound = function()
            local n = 0
            for _, c in pairs(context.net_id_map) do
                if c.addr_dsnode then
                    n = n + 1
                end
            end
            return n
        end,
        pending = function() return table.size(context.auth_watch) end,
    },
    -- 摘要身份提供者(仅summary打印路径逐包O(1)查询, off不调用; 首包未绑定为空)。
    -- 复核修订4: 核对当前绑定(dsid_map[dsid]==c)后才认定——DS换局/顶绑后
    -- 旧连接的残留映射不误标身份(只改诊断解析)
    identity = function(peer)
        local c = context.net_id_map[peer]
        if c and c.dsid and context.dsid_map[c.dsid] == c then
            return " dsid:" .. c.dsid
        end
        return ""
    end,
    -- 追踪键解析器(阶段C): net_id→dsid; 仅trace.count>0时被调用,
    -- 本地表O(1)查询, 不新增逐包RPC或在线表遍历; 同样核对当前绑定
    -- (换局后旧net_id的迟到包不命中追踪)
    trace_resolve = function(peer)
        local c = context.net_id_map[peer]
        if c and c.dsid and context.dsid_map[c.dsid] == c then
            return c.dsid
        end
        return nil
    end,
    -- 追踪实例核对器(阶段C复核修订2): dsid→当前绑定连接对象;
    -- DS追踪匹配时核对仍是开启时绑定的连接(同dsid+net_id编号复用不继承)
    trace_current = function(dsid)
        return context.dsid_map[dsid]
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
    print("GAME SERVER: dugate accept ", fd, moon.decode(msg, "Z"))
    socket.set_enable_chunked(fd, "w")
    --socket.settimeout(fd, 60)
end)

socket.on("message", function(fd, msg)
    local c = context.fd_map[fd]
    if not c then
        ---first message must be auth message
        -- 首包只计量一次(诊断不做PB解包: DS登录元数据行复用业务解码结果,
        -- 统一受诊断rx开关/全局级别/脱敏策略控制)
        local first_size = context.diag.count_rx(fd, msg)
        context.auth_watch[fd] = tostring(msg)
        local name, req = protocol.decode(moon.decode(msg,"B"))
        -- 外层包一次包级决策(整包跳过/采样/放行各判一次, 同包多条DS登录
        -- 子消息复用; 窗口耗尽整包跳过只计一次, 不改变业务处理)
        local diag_pre = context.diag.first_packet_gate()
        for key, MessagePack in ipairs(req.messages) do
            local reqmsg = {}
            reqmsg.msg_context = {
                net_id = MessagePack.net_id,
                broadcast = MessagePack.broadcast,
                stub_id =    MessagePack.stub_id,
                msg_type =   MessagePack.msg_type
            }
            -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
           local subname,submsg = protocol.DecodeMessagePack(MessagePack)
            --先校验协议版本号
            if subname == "PBDSLoginReqCmd" then
                -- DS登录事件元数据(替代原直接moon.debug, 避免绕过诊断开关):
                -- 正文含authkey/auth_ticket, 只保留安全元数据
                context.diag.log_event("Recv", fd, subname, first_size, MessagePack.msg_type, diag_pre)
               reqmsg.msg = submsg
               reqmsg.sign = context.auth_watch[fd]
               reqmsg.fd = fd
               reqmsg.addr = socket.getaddress(fd)
               reqmsg.pull = false
               reqmsg.isDS = true
               moon.send("lua", context.addr_auth, subname, reqmsg)
            else
               -- 保留必要错误元数据(移除submsg参数: 未审核协议正文不进日志)
               print("ds: message", fd, subname)
            end
        end
    else
        -- 收包入口计量
        local size = context.diag.count_rx(c.net_id, msg)
        -- 正常上行诊断: full+DEBUG时打印(心跳过滤/白名单/异常隔离)
        context.diag.print_rx(c.net_id, msg, size)
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        c.last_ping_time = moon.time()
        redirect(msg, c.addr_dsnode, GameDef.PTYPE_D2S, 0, 0)
    end

end)

socket.on("close", function(fd, msg)
    local data = moon.decode(msg, "Z")
    context.auth_watch[fd] = nil
    local c = context.fd_map[fd]
    if not c then
        print("GAME SERVER: close", fd, data)
        return
    end
    context.fd_map[fd] = nil
    -- dsid_map 是单槽位(dsid=房间号, 同房间每次 DS 登录都会覆盖):
    -- 本连接关闭时槽位可能已指向同房间更新登录的记录, 仅当仍指向本连接时才清除
    if c.dsid and context.dsid_map[c.dsid] == c then
        context.dsid_map[c.dsid] = nil -- body
    end
    if c.net_id then
        context.net_id_map[c.net_id] = nil
    end
    -- 按 net_id(具体哪条连接断开)上报 auth, 不能按 dsid(房间号):
    -- 同一房间上一局的 DS 在新局 DS 登录后才退出时, 按 dsid 上报会让 auth 取到
    -- "最新登录"(当前局的 dsnode)并错杀当前局(DsNode.Exit 补发把进行中的新一局拉回房间态)
    moon.send('lua', context.addr_auth, "Auth.DsDisconnect", c.net_id)
    -- dsid<=10000为主城(citymgr编号), >10000为副本(roommgr编号), 与DsNode.Exit的判定一致;
    -- idle=距ds最后一条上行消息的秒数, 用于区分"活跃中断"与"长时间静默后被网络层掐断"
    local dstype = (c.dsid and c.dsid <= 10000) and "city" or "room"
    local now = moon.time()
    moon.info(string.format(
        "GAME SERVER: close type:%s dsid:%d net_id:%d fd:%d reason:%s uptime:%ds idle:%ds",
        dstype, c.dsid or -1, c.net_id, fd, tostring(data),
        c.connect_time and (now - c.connect_time) or -1,
        c.last_ping_time and (now - c.last_ping_time) or -1))
end)

moon.raw_dispatch("S2D", function(msg)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local buf = moon.decode(msg, "L")
    local net_id = seri.unpack_one(buf, true)
    if type(net_id) == "number" then
        local c = context.net_id_map[net_id]
        if not c then
            -- 无目标不计发送, 单列计数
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
        local p = moon.ref_buffer(buf)
        for _, one in ipairs(net_id) do
            local c = context.net_id_map[one]
            if c then
                -- 按实际发往每个有效目标计量; 打印在write_ref_buffer之前
                context.diag.send(one, buf)
                socket.write_ref_buffer(c.fd, p)
            end
        end
        moon.unref_buffer(p)
    end
end)

moon.raw_dispatch("D2D",function(msg)
    local buf = moon.decode(msg, "L")
    local net_id = seri.unpack_one(buf, true)
    if type(net_id) == "number" then
        local c = context.net_id_map[net_id]
        if not c then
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
        local p = moon.ref_buffer(buf)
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

moon.raw_dispatch("C2D",function(msg)
    local buf = moon.decode(msg, "L")
    local net_id = seri.unpack_one(buf, true)
    if type(net_id) == "number" then
        local c = context.net_id_map[net_id]
        if not c then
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
        local p = moon.ref_buffer(buf)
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

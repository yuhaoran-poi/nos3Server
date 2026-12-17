local moon = require("moon")
local socket = require("moon.socket")
--- send message to target node
--local cluster = require("cluster")

---@type gate_context
local context = ...

local listenfd

---@class DGate
local DGate = {}

function DGate.Init()
    return true
end

function DGate.Start()
    ---开始接收客户端网络链接
    listenfd  = socket.listen(context.conf.host, context.conf.port, moon.PTYPE_SOCKET_MOON)
    assert(listenfd>0,"DGate server listen failed")
    socket.start(listenfd)
    print("DGate GAME Server Start Listen", context.conf.host, context.conf.port)
    
    -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(30000) -- 每30秒检查一次
            -- 遍历所有用户
            local now_ts = moon.time()
            for _, c in pairs(context.dsid_map) do
                -- 60秒超时
                -- if now_ts - c.last_ping_time > 60 and c.dsid > 10000 then
                if now_ts - c.last_ping_time > 60 then
                    local dstype = (c.dsid and c.dsid <= 10000) and "city" or "room"
                    moon.warn("DS_PING_KICK", dstype, c.dsid, c.net_id or -1, c.fd or -1, "ping timeout")
                    socket.close(c.fd)
                end
            end
        end
    end)

    return true
end

function DGate.Shutdown()
    for _, c in pairs(context.net_id_map) do
        socket.close(c.fd)
    end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

function DGate.Kick(net_id, fd, ignore_socket_event)
    print("gate kick", net_id, fd, ignore_socket_event)
    if net_id and net_id >0 then
        local c = context.net_id_map[net_id]
        if c then
            socket.close(c.fd)
        end
        if ignore_socket_event then
            context.fd_map[c.fd] = nil
            context.dsid_map[c.dsid] = nil
            context.net_id_map[net_id] = nil
        end
    end

    if fd and fd>0 then
        socket.close(fd)
    end
    return true
end

function DGate.BindDS(req)
    if context.auth_watch[req.fd] ~= req.sign then
        return false, "client closed before auth done!"
    end
    local old = context.net_id_map[req.net_id]
    if old and old.fd ~= req.fd then
        context.fd_map[old.fd] = nil
        socket.close(old.fd)
        print("kick dsnode", req.net_id, "oldfd", old.fd, "newfd", req.fd)
    end

    local c = {
        dsid = req.dsid,
        net_id = req.net_id,
        fd = req.fd,
        addr_dsnode = req.addr_dsnode,
        last_ping_time = moon.time(),
        connect_time = moon.time(), -- 断开时用于计算连接存活时长
    }

    context.fd_map[req.fd] = c
    context.dsid_map[req.dsid] = c
    context.net_id_map[req.net_id] = c
    context.auth_watch[req.fd] = nil
    print(string.format("BindDS fd:%d net_id:%d serviceid:%08X", req.fd, req.net_id,  req.addr_dsnode))
    --向集群记录net_id-node

    return true
end

function DGate.BindGnId(req)
    local c = {
        fd = req.fd,
        net_id = req.net_id
    }
    context.fd_map[req.fd] = c
    context.net_id_map[req.net_id] = c
    moon.warn(string.format("BindGnId fd:%d net_id:%d ", req.fd, req.net_id))
    return true
end

function DGate.ForwardC2D(GnId,MessagePack)
    context.C2D(GnId,MessagePack)
end
function DGate.ForwardD2D(GnId,MessagePack)
    context.D2D(GnId,MessagePack)
end

-- ===== 网关诊断(阶段A, 见GATE_LOGGING_PLAN.md): 管理命令薄封装 =====
-- 由Console(节点node服务)经moon.call调用, 仅管理请求链路使用

function DGate.DiagStatus()
    return context.diag.status()
end

function DGate.DiagSetMode(dir, mode)
    return context.diag.set_mode(dir, mode)
end

-- 容量配置调整(阶段B): key见GatewayDiagnostics的LIMIT_KEYS
function DGate.DiagSetLimit(key, value)
    return context.diag.set_limit(key, value)
end

-- onoff: "on"=打印心跳(排障), "off"=过滤心跳(默认)
function DGate.DiagSetPingFilter(onoff)
    if onoff ~= "on" and onoff ~= "off" then
        return false, "invalid ping switch: " .. tostring(onoff)
    end
    return context.diag.set_ping_filter(onoff == "off")
end

function DGate.DiagReset()
    return context.diag.reset()
end

-- ===== 限时追踪DS(阶段C, 见GATE_LOGGING_PLAN.md): 管理命令薄封装 =====

-- 按dsid找当前绑定连接开启追踪: 记录dsid+net_id并核对连接实例,
-- 不存在时返回未绑定; 同一房间重开或旧DS迟到关闭不串到下一局
-- (net_id不符不命中; 重复开启刷新有效期并重绑当前连接)。
-- 复核修订2: 同时保存当前绑定连接对象(仅服务内部核对, 不进回执/日志),
-- 同dsid+net_id编号复用的新连接不继承旧追踪
function DGate.TraceDS(dsid, seconds)
    local c = context.dsid_map[dsid]
    if not c or not c.net_id or context.net_id_map[c.net_id] ~= c then
        return false, "dsid not bound on this node: " .. tostring(dsid)
    end
    local ok, info = context.diag.trace_start(dsid, seconds, c.net_id, c)
    if not ok then
        return false, info
    end
    info.kind = "ds"
    info.node = moon.env("NODE")
    return true, info
end

function DGate.TraceDSStop(dsid)
    return context.diag.trace_stop(dsid)
end

function DGate.TraceDSList()
    return { kind = "ds", node = moon.env("NODE"), targets = context.diag.trace_list() }
end

-- 一键止损: 清除本dgate全部追踪(含DS); 统一契约(true, 清除数)——
-- 复核修订1: 失败语义由上层区分, 数量不丢失
function DGate.TraceClear()
    return context.diag.trace_clear("manual")
end

return DGate
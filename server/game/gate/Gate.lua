local moon = require("moon")
local socket = require("moon.socket")
local common = require("common")
local CmdCode = common.CmdCode
---@type gate_context
local context = ...

local listenfd

---@class Gate
local Gate = {}

function Gate.Init()
    return true
end

function Gate.Start()
    ---开始接收客户端网络链接
    listenfd  = socket.listen(context.conf.host, context.conf.port, moon.PTYPE_SOCKET_MOON)
    assert(listenfd>0,"server listen failed")
    socket.start(listenfd)
    print("GAME Server Start Listen", context.conf.host, context.conf.port)
    
    -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(30000) -- 每30秒检查一次
            -- 遍历所有用户
            local now_ts = moon.time()
            for _, c in pairs(context.uid_map) do
                -- 60秒超时
                if now_ts - c.last_ping_time > 60 then
                    moon.warn("user", c.uid, "ping timeout")
                    socket.close(c.fd)
                end
            end
        end
    end)

    return true
end

function Gate.Shutdown()
    for _, c in pairs(context.uid_map) do
        socket.close(c.fd)
    end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

function Gate.Kick(uid, fd, ignore_socket_event)
    print("gate kick", uid, fd, ignore_socket_event)
    if uid and uid >0 then
        local c = context.uid_map[uid]
        if c then
            socket.close(c.fd)

            -- -- 发送消息通知所在的ds
            -- local DisconnectGateCmd = {
            --     srcGnId = c.net_id
            -- }
            -- if c.ds_net_id then
            --     context.S2D(c.ds_net_id, CmdCode["dsgatepb.DisconnectGateCmd"], DisconnectGateCmd, 0)
            -- end
            -- if c.fd then
            --     context.fd_map[c.fd] = nil
            -- end
            -- if c.uid then
            --     context.uid_map[c.uid] = nil -- body
            -- end
            -- if c.net_id then
            --     context.net_id_map[c.net_id] = nil
            -- end

            -- 必须在 if c 内: c 为 nil 时访问 c.fd 必崩;
            -- 条件删除: 只清理仍指向本连接的表项, 防止误删新登录的注册
            if ignore_socket_event then
                if context.fd_map[c.fd] == c then
                    context.fd_map[c.fd] = nil
                end
                if context.uid_map[uid] == c then
                    context.uid_map[uid] = nil
                end
                if context.net_id_map[c.net_id] == c then
                    context.net_id_map[c.net_id] = nil
                end
                moon.error(string.format("Gate.Kick net_id = %d", c.net_id))
            end
        end
    end

    if fd and fd>0 then
        socket.close(fd)
    end
    return true
end

function Gate.BindUser(req)
    if context.auth_watch[req.fd] ~= req.sign then
        return false, "client closed before auth done!"
    end
    local old = context.uid_map[req.uid]
    if old and old.fd ~= req.fd then
        context.fd_map[old.fd] = nil
        socket.close(old.fd)
        print("kick user", req.uid, "oldfd", old.fd, "newfd", req.fd)
    end

    local c = {
        uid = req.uid,
        fd = req.fd,
        net_id = req.net_id,
        addr_user = req.addr_user,
        last_ping_time = moon.time(),
    }

    context.fd_map[req.fd] = c
    context.uid_map[req.uid] = c
    context.net_id_map[req.net_id] = c
    -- moon.warn(string.format("Gate.BindUser net_id = %d, c.net_id = %d", req.net_id, c.net_id))
    context.auth_watch[req.fd] = nil
    moon.info(string.format("BindUser fd:%d uid:%d net_id:%d serviceid:%08X", req.fd, req.uid, req.net_id, req.addr_user))

    moon.send('lua', context.addr_auth, "Auth.BindGateSuccess", c.uid)
    return true
end

function Gate.BindGnId(req)
    -- 与BindUser同模式校验: fd的auth_watch签名不符说明连接已被关闭/替换,
    -- 拒绝其占用net_id映射, 防止伪造请求覆盖gate注册表
    if req.sign and context.auth_watch[req.fd] ~= req.sign then
        return false
    end
    local c = {
        fd = req.fd,
        net_id = req.net_id
    }
    context.fd_map[req.fd] = c
    context.net_id_map[req.net_id] = c
    moon.warn(string.format("BindGnId fd:%d net_id:%d ", req.fd, req.net_id))
    return true
end

-- 连接活性检测(供auth登录队列使用, moon.call调用):
-- fd_map条目在socket close事件中清除, 存在即连接存活
function Gate.CheckFdAlive(fd)
    return context.fd_map[fd] ~= nil
end

-- ===== 网关诊断(阶段A, 见GATE_LOGGING_PLAN.md): 管理命令薄封装 =====
-- 由Console(节点node服务)经moon.call调用, 仅管理请求链路使用

function Gate.DiagStatus()
    return context.diag.status()
end

function Gate.DiagSetMode(dir, mode)
    return context.diag.set_mode(dir, mode)
end

-- 容量配置调整(阶段B): key见GatewayDiagnostics的LIMIT_KEYS
function Gate.DiagSetLimit(key, value)
    return context.diag.set_limit(key, value)
end

-- onoff: "on"=打印心跳(排障), "off"=过滤心跳(默认)
function Gate.DiagSetPingFilter(onoff)
    if onoff ~= "on" and onoff ~= "off" then
        return false, "invalid ping switch: " .. tostring(onoff)
    end
    return context.diag.set_ping_filter(onoff == "off")
end

function Gate.DiagReset()
    return context.diag.reset()
end

-- ===== 限时追踪玩家(阶段C, 见GATE_LOGGING_PLAN.md): 管理命令薄封装 =====

-- 按本节点绑定UID开启追踪: uid键不绑连接实例, 兼容断线重登/顶号(旧连接
-- 迟到关闭不影响新连接命中); 未在线也可开启(等待重连后命中, 到期自动失效);
-- seconds缺省600, 上限1800, 重复开启刷新有效期
function Gate.TraceUser(uid, seconds)
    local ok, info = context.diag.trace_start(uid, seconds, nil)
    if not ok then
        return false, info
    end
    info.kind = "user"
    info.node = moon.env("NODE")
    return true, info
end

function Gate.TraceUserStop(uid)
    return context.diag.trace_stop(uid)
end

function Gate.TraceUserList()
    return { kind = "user", node = moon.env("NODE"), targets = context.diag.trace_list() }
end

-- 一键止损: 清除本gate全部追踪(含玩家); 统一契约(true, 清除数)——
-- 复核修订1: 失败语义由上层区分, 数量不丢失
function Gate.TraceClear()
    return context.diag.trace_clear("manual")
end

function Gate.ForwardD2C(GnId, MessagePack)
    context.D2C(GnId, MessagePack)
end
-- 发送系统消息到本gate所有玩家
function Gate.BroadcastSysChat(channel_msgs)
    moon.info("BroadcastSysChat channel_msgs = ", channel_msgs)
    for uid, c in pairs(context.uid_map) do
        local msg = { infos = {} }
        for _, v in ipairs(channel_msgs) do
            if not v.blacks[uid] then
                table.insert(msg.infos, v.chat_msg)
            end
        end
        if table.size(msg.infos) > 0 then
            context.S2C(c.net_id, CmdCode.PBChatSynCmd, msg, 0)
        end
    end
    -- for net_id, _ in pairs(context.net_id_map) do
    --     local msg = { infos = {} }
    --     for _, v in ipairs(channel_msgs) do
    --         table.insert(msg.infos, v)
    --     end
    --     context.S2C(net_id, CmdCode.PBChatSynCmd, msg, 0)
    -- end
    return true
end

function Gate.SendSystemMail(mail_info, all_user, recv_uids)
    moon.info("SendSystemMail mail_info = ", mail_info.simple_data.mail_id)

    if all_user == 1 then
        for _, c in pairs(context.uid_map) do
            if c and c.addr_user then
                moon.send("lua", c.addr_user, "Mail.RecvSystemMail", mail_info)
            end
        end
    else
        for _, uid in ipairs(recv_uids) do
            local c = context.uid_map[uid]
            if c and c.addr_user then
                moon.send("lua", c.addr_user, "Mail.RecvSystemMail", mail_info)
            end
        end
    end

    return true
end

function Gate.InvalidSystemMail(mail_id)
    moon.info("InvalidSystemMail mail_id = ", mail_id)

    for _, c in pairs(context.uid_map) do
        if c and c.addr_user then
            moon.send("lua", c.addr_user, "Mail.InvalidSystemMail", mail_id)
        end
    end
    return true
end

function Gate.SendSeasonChange(season_id)
    moon.info("SendSeasonChange season_id = ", season_id)

    for _, c in pairs(context.uid_map) do
        if c and c.addr_user then
            moon.send("lua", c.addr_user, "Season.ChangeSeason", season_id)
        end
    end
    return true
end

return Gate
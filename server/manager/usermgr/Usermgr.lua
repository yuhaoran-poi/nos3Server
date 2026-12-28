local moon = require("moon")
local socket = require("moon.socket")
local common = require("common")
local cluster = require("cluster")
local json = require "json"
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
---@type usermgr_context
local context = ...

local listenfd

---@class Usermgr
local Usermgr = {}

function Usermgr.Init()
    return 123
end

function Usermgr.Start()
    ---开始接收客户端网络链接
    -- listenfd  = socket.listen(context.conf.host, context.conf.port, moon.PTYPE_SOCKET_MOON)
    -- assert(listenfd>0,"server listen failed")
    -- socket.start(listenfd)
    -- print("GAME Server Start Listen",context.conf.host, context.conf.port)
    return true
end

function Usermgr.Shutdown()
    for _, n in pairs(context.node_info) do
        socket.close(n.fd)
    end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

function Usermgr.NodeOnline(msg)
    local n = {
        nid = msg.nid,
        -- chost = msg.chost,
        -- cport = msg.cport,
        user_num = 0,
    }
    context.node_info[msg.nid] = n

    print(string.format("Usermgr.NodeOnline nid:%d", msg.nid))
end

function Usermgr.NodeOffline(msg)
    local removed_users = {}  -- 新增：记录被移除的用户ID
    
    -- user_node[uid] 结构为 { nid = <number>, addr_user = <number> }，兼容旧数值形态
    for uid, entry in pairs(context.user_node) do
        local entry_nid = (type(entry) == "table") and entry.nid or entry
        if entry_nid == msg.nid then
            table.insert(removed_users, uid)
        end
    end
    
    -- 批量删除用户节点映射
    for _, uid in ipairs(removed_users) do
        context.user_node[uid] = nil
    end
    
    -- 移除节点信息并打印日志
    context.node_info[msg.nid] = nil
    print(string.format("Usermgr.NodeOffline nid:%d, removed %d users", msg.nid, #removed_users))
end

-- 增强玩家状态管理，分为在线，下线中，离线状态，存储到redis
function Usermgr.ApplyLogin(msg)
    if not context.node_info[msg.nid] then
        return { error = "not node" }
    end

    local old = context.user_node[msg.uid]
    -- old 是 table, 原判断 old ~= msg.nid 是 table 与数字比较恒为 true, 任何残留注册
    -- (如登录失败被杀的服务)都会把该玩家后续登录挡死在 "user already login";
    -- 应比较 old.nid: 仅注册在其他节点(真正在线/顶号保护)时才拒绝, 同节点残留走
    -- 下方覆盖注册, if not old 保证 user_num 不重复计数
    if old and old.nid ~= msg.nid then
        local res = {
            nid = old.nid,
            addr_user = old.addr_user,
        }

        -- local now_node = context.node_info[old]
        -- if now_node then
        --     res.chost = now_node.host
        --     res.cport = now_node.port
        -- end

        return { error = "user already login", res = res }
    end

    context.user_node[msg.uid] = { nid = msg.nid, addr_user = msg.addr_user }
    if not old then
        context.node_info[msg.nid].user_num = context.node_info[msg.nid].user_num + 1
    end

    print(string.format("ApplyLogin uid:%d nid:%d", msg.uid, msg.nid))
    return { error = "success" }
end

function Usermgr.ForceKick(msg)
    if not context.node_info[msg.nid] then
        return { error = "not node" }
    end

    local old = context.user_node[msg.uid]
    if old then
        local node, addr_user = old.nid, old.addr_user
        cluster.send(node, addr_user, "User.ForceLogout")
    end

    print(string.format("Usermgr.ForceKick uid:%d", msg.uid))
    return { error = "success" }
end

function Usermgr.NotifyLogout(msg)
    local old = context.user_node[msg.uid]
    if not old or old.nid ~= msg.nid then
        moon.error(string.format("Usermgr.NotifyLogout msg = %s", json.pretty_encode(msg)))
        moon.error(string.format("Usermgr.NotifyLogout context.user_node = %s", json.pretty_encode(context.user_node)))
        return { error = "failed" }
    end

    -- 同节点新旧user服务nid相同, 仅凭nid无法区分;
    -- 注销方携带addr_user且与当前注册不符时, 说明是旧服务的过期注销, 忽略之
    -- (不带addr_user的旧调用方走原nid校验, 保持兼容)
    if msg.addr_user and old.addr_user and old.addr_user ~= msg.addr_user then
        moon.warn(string.format("Usermgr.NotifyLogout ignore stale logout uid:%d old_addr:%d msg_addr:%d",
            msg.uid, old.addr_user, msg.addr_user))
        return { error = "success" }
    end

    if context.node_info[msg.nid] then
        context.node_info[msg.nid].user_num = context.node_info[msg.nid].user_num - 1
    end
    context.user_node[msg.uid] = nil

    return { error = "success" }
end

--- 获取用户user_addr
---@param uid number 用户ID
---@return number node_id   用户所在节点ID
function Usermgr.getAddrUserByUid(uid)
    return context.user_node[uid]
end

--- 转发消息到指定在线用户（供宗门邀请/审批/踢人/实时同步使用）
---@param uid number 目标用户ID
---@param handler_name string 目标服务方法名
function Usermgr.SendToUser(uid, handler_name, ...)
    local info = context.user_node[uid]
    if not info or not info.nid or not info.addr_user or info.addr_user == 0 then
        return false
    end
    cluster.send(info.nid, info.addr_user, handler_name, ...)
    return true
end

--- 获取在线用户列表
---@param _uids table 用户ID列表，格式为 {uid1, uid2, ...}
---@return table 在线用户列表，格式为 {uid1 = {node_id1,addr_user1}, uid2 = {node_id2,addr_user2}, ...}
function Usermgr.getOnlineUsers(_uids)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local online_users = {}
    for _,uid in ipairs(_uids or {}) do
        local info = context.user_node[uid]
        if info then
            online_users[uid] = info
        end
    end
    return online_users
end

--- 获取不在线用户列表
---@param _uids table 用户ID列表，格式为 {uid1, uid2,...}
---@return table 不在线用户列表，格式为 {uid1, uid2,...}
function Usermgr.getOfflineUsers(_uids)
    local offline_users = {}
    for uid in pairs(_uids or {}) do
        local info = context.user_node[uid]
        if not info then
            table.insert(offline_users, uid)
        end
    end
    return offline_users
end

 

return Usermgr
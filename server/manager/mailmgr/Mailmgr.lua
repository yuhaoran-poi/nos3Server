local moon = require("moon")
local socket = require("moon.socket")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local lock = require("moon.queue")()
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local protocol = require("common.protocol_pb")
local FriendDef = require("common.def.FriendDef")
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local jencode = json.encode
local jdecode = json.decode

---@type mailmgr_context
local context = ...

local listenfd
local maxplayers = 10

---@class Mailmgr
local Mailmgr = {}

function Mailmgr.Init()
    return 123
end

function Mailmgr.Start()
    return true
end

function Mailmgr.GetSystemMailIds(req_data)
    local add_mailids = Database.select_mailids(context.addr_db_game, req_data.uid, req_data.last_system_mail_id,
    req_data.now_ts)
    local del_mailids = Database.select_expire_mailids(context.addr_db_game, req_data.uid, req_data.now_ts)
    if req_data.is_new then
        local cover_new_mailids = Database.select_cover_new_mailids(context.addr_db_game, req_data.uid,
            req_data.last_system_mail_id, req_data.now_ts)
        if cover_new_mailids then
            if not add_mailids then
                add_mailids = {}
            end
            for mail_id, _ in pairs(cover_new_mailids) do
                add_mailids[mail_id] = 1
            end
        end
    end
    local res = {
        add_mailids = add_mailids,
        del_mailids = del_mailids,
    }
    return res
end

function Mailmgr.SetSystemMailDetail(mail_info)
    Database.RedisSetSystemMailsInfo(context.addr_db_redis, mail_info)
end

function Mailmgr.DelSystemMailDetail(mail_id)
    Database.RedisDelSystemMailsInfo(context.addr_db_redis, mail_id)
end

function Mailmgr.AddSystemMail(system_info)
    local ret_id = Database.add_system_mail(context.addr_db_game, system_info.mail_data, system_info.all_user,
        system_info.recv_uids, system_info.cover_new)
    if ret_id <= 0 then
        return {success = false, id = ret_id}
    end

    system_info.mail_data.simple_data.mail_id = ret_id
    Mailmgr.SetSystemMailDetail(system_info.mail_data)

    -- 通知所有Gate
    context.broadcast_gate("Gate.SendSystemMail", system_info.mail_data, system_info.all_user, system_info.recv_uids)

    return { success = true, id = ret_id }
end

function Mailmgr.InvalidSystemMail(mail_id)
    local ret = Database.invalid_system_mail(context.addr_db_game, mail_id)
    if ret <= 0 then
        return false
    end

    Mailmgr.DelSystemMailDetail(mail_id)

    -- 通知所有Gate
    context.broadcast_gate("Gate.InvalidSystemMail", mail_id)

    return true
end

function Mailmgr.SetUserBants(user_id, ban_end_ts)
    Database.setuserbants(context.addr_db_game, user_id, ban_end_ts)
    return true
end

function Mailmgr.SetUserChatBants(user_id, ban_chat_ts)
    user_id = math.tointeger(user_id)
    ban_chat_ts = math.tointeger(ban_chat_ts)
    if not user_id or user_id <= 0 then
        return false, "invalid user_id"
    end
    if not ban_chat_ts or ban_chat_ts < 0 then
        return false, "invalid ban_chat_ts"
    end
    local res, err = Database.setuserchatbants(context.addr_db_game, user_id, ban_chat_ts)
    if not res or res.badresult then
        local errmsg = tostring((res and res.message) or err or "db error")
        moon.error(string.format("Mailmgr.SetUserChatBants db failed: uid=%d ban_chat_ts=%d err=%s",
            user_id, ban_chat_ts, errmsg))
        return false, errmsg
    end
    if res.affected_rows == 0 then
        local check_res = moon.call("lua", context.addr_db_game,
            string.format("SELECT user_id FROM mgame.account WHERE user_id = %d LIMIT 1;", user_id))
        if not check_res or check_res.badresult or #check_res == 0 then
            moon.warn(string.format("Mailmgr.SetUserChatBants user not found: uid=%d", user_id))
            return false, "account not found"
        end
    end
    context.send_user(user_id, "ChatProxy.GMBanChat", ban_chat_ts)
    moon.info(string.format("Mailmgr.SetUserChatBants ok: uid=%d ban_chat_ts=%d", user_id, ban_chat_ts))
    return true
end

function Mailmgr.Shutdown()
    -- for _, n in pairs(context.rooms) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Mailmgr

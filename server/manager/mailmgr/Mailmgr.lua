local moon = require("moon")
local socket = require("moon.socket")
local redisd = require("redisd")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local lock = require("moon.queue")()
local report_lock = require("moon.queue")()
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
    if context.addr_db_game and context.addr_db_game > 0 then
        local rpt_ok, rpt_err = moon.call("lua", context.addr_db_game, [[
            CREATE TABLE IF NOT EXISTS chat_report_log (
                id BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
                reporter_uid BIGINT UNSIGNED NOT NULL COMMENT '举报人UID',
                target_uid BIGINT UNSIGNED NOT NULL COMMENT '被举报人UID',
                channel_type INT NOT NULL DEFAULT 0 COMMENT '聊天频道类型',
                reason_type TINYINT NOT NULL DEFAULT 4 COMMENT '举报原因(1广告刷屏 2辱骂攻击 3诈骗违规 4其他)',
                msg_content VARCHAR(512) NOT NULL DEFAULT '' COMMENT '被举报原话快照',
                msg_send_time BIGINT NOT NULL DEFAULT 0 COMMENT '原话发送时间戳(秒)',
                triggered_ban TINYINT(1) NOT NULL DEFAULT 0 COMMENT '本次是否触发自动禁言',
                ban_duration INT NOT NULL DEFAULT 0 COMMENT '触发的自动禁言时长(秒)',
                create_time TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '举报时间',
                PRIMARY KEY (id),
                INDEX idx_target_time (target_uid, create_time),
                INDEX idx_reporter_time (reporter_uid, create_time)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='聊天举报审计日志表'
        ]])
        if not rpt_ok or rpt_ok.badresult then
            moon.error("Mailmgr.Init ensure chat_report_log failed:", tostring(rpt_ok and rpt_ok.message or rpt_err))
        end
    end
    return 123
end

-- 跨节点同步玩家近期发言标记（兼容 Game 节点与 Mgr 节点连接不同 Redis 实例的部署架构）
function Mailmgr.MarkChatSpoke(uid, ttl_sec)
    if context.addr_db_redis and context.addr_db_redis > 0 and uid then
        Database.RedisMarkChatSpoke(context.addr_db_redis, uid, ttl_sec)
    end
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

local function get_chat_cfg_int(conf_id, default_val)
    if GameCfg and GameCfg.ChatChannelConfig and GameCfg.ChatChannelConfig[conf_id] then
        local v = tonumber(GameCfg.ChatChannelConfig[conf_id].value)
        if v and v > 0 then
            return math.floor(v)
        end
    end
    return default_val
end

-- 跨服单点处理聊天举报：按举报人去重、统计窗口内满阈值自动禁言（不缩短已有更长 GM 禁言）、留存审计日志
function Mailmgr.ReportChatPlayer(data)
    local scope <close> = report_lock()
    if type(data) ~= "table" then
        return { code = ErrorCode.ChatInvalidParam }
    end
    local reporter_uid = math.tointeger(data.reporter_uid) or 0
    local target_uid = math.tointeger(data.target_uid) or 0
    local channel_type = math.tointeger(data.channel_type) or 0
    local reason_type = math.tointeger(data.reason_type) or 4
    local msg_send_time = math.tointeger(data.msg_send_time) or 0
    local msg_content = type(data.msg_content) == "string" and data.msg_content or ""

    if reason_type < 1 or reason_type > 4 then
        reason_type = 4
    end
    if reporter_uid <= 0 or target_uid <= 0 or channel_type == 6 then
        return { code = ErrorCode.ChatInvalidParam }
    end
    if reporter_uid == target_uid then
        return { code = ErrorCode.ChatReportSelf }
    end

    local threshold = get_chat_cfg_int(6, 3)
    local window_sec = get_chat_cfg_int(7, 86400)
    local auto_ban_sec = get_chat_cfg_int(8, 3600)
    local daily_limit = get_chat_cfg_int(9, 10)
    local now_ts = moon.time()
    local day_key = os.date("%Y%m%d", now_ts)

    local daily_cnt = Database.RedisGetChatReportDailyCount(context.addr_db_redis, day_key, reporter_uid)
    if daily_cnt >= daily_limit then
        return { code = ErrorCode.ChatReportDailyLimit }
    end

    local acc_res = Database.getuserchatbants(context.addr_db_game, target_uid)
    if not acc_res or acc_res.badresult or #acc_res == 0 then
        return { code = ErrorCode.ChatReportTargetNotFound }
    end
    local cur_ban_chat_ts = tonumber(acc_res[1].ban_chat_ts) or 0

    -- 自动禁言冷却期提前检查：使用独立去重集合仅留存审计日志，绝不污染正式计数集合 chat:report_uids:<uid>
    local cd_key = "chat:report_autoban_cd:" .. tostring(target_uid)
    local in_cd = false
    local cd_ttl = 0
    if context.addr_db_redis and context.addr_db_redis > 0 then
        local ok_cd, raw_ttl = pcall(redisd.call, context.addr_db_redis, "TTL", cd_key)
        local num_ttl = tonumber(raw_ttl)
        if ok_cd and num_ttl and num_ttl > 0 then
            in_cd = true
            cd_ttl = num_ttl
        end
    end
    if in_cd then
        local is_cd_dup, cd_err = Database.RedisAddChatReportCooldownDedup(
            context.addr_db_redis, target_uid, reporter_uid, cd_ttl)
        if cd_err then
            return { code = ErrorCode.ServerInternalError }
        end
        if is_cd_dup then
            return { code = ErrorCode.ChatReportDuplicate }
        end
        Database.RedisIncrChatReportDailyCount(context.addr_db_redis, day_key, reporter_uid)
        Database.insert_chat_report_log(context.addr_db_game, {
            reporter_uid = reporter_uid,
            target_uid = target_uid,
            channel_type = channel_type,
            reason_type = reason_type,
            msg_content = msg_content,
            msg_send_time = msg_send_time,
            triggered_ban = false,
            ban_duration = 0,
        })
        moon.info(string.format("Mailmgr.ReportChatPlayer cooldown-audited: reporter=%d target=%d ch=%d reason=%d cd_ttl=%d",
            reporter_uid, target_uid, channel_type, reason_type, cd_ttl))
        return {
            code = ErrorCode.None,
            triggered_ban = false,
            count = 0,
            ban_end_ts = cur_ban_chat_ts,
        }
    end

    if not Database.RedisHasChatSpoke(context.addr_db_redis, target_uid) then
        return { code = ErrorCode.ChatReportNoRecentMsg }
    end

    local is_dup, report_cnt, r_err = Database.RedisAddChatReportTarget(
        context.addr_db_redis, target_uid, reporter_uid, window_sec)
    if r_err then
        return { code = ErrorCode.ServerInternalError }
    end
    if is_dup then
        return { code = ErrorCode.ChatReportDuplicate }
    end

    Database.RedisIncrChatReportDailyCount(context.addr_db_redis, day_key, reporter_uid)

    local triggered_ban = false
    local applied_ban_duration = 0
    local target_ban_ts = 0
    if report_cnt >= threshold then
        triggered_ban = true
        applied_ban_duration = auto_ban_sec
        -- 严格取 max，避免自动禁言覆盖/缩短运营手动设置的更长 GM 禁言
        target_ban_ts = math.max(cur_ban_chat_ts, now_ts + auto_ban_sec)
        local ok_ban, ban_err = Mailmgr.SetUserChatBants(target_uid, target_ban_ts)
        if not ok_ban then
            moon.error(string.format("Mailmgr.ReportChatPlayer auto ban failed: target=%d err=%s",
                target_uid, tostring(ban_err)))
            return { code = ErrorCode.ServerInternalError }
        end
        if context.addr_db_redis and context.addr_db_redis > 0 then
            pcall(redisd.send, context.addr_db_redis, "SETEX", cd_key, math.max(60, auto_ban_sec), tostring(now_ts))
        end
        -- 同步清理正式计数集合、旧发言标记与冷却期去重集合，确保解禁后需重新发言才可再次计入
        Database.RedisClearChatReportTarget(context.addr_db_redis, target_uid)
        Database.RedisClearChatSpoke(context.addr_db_redis, target_uid)
        Database.RedisClearChatReportCooldownDedup(context.addr_db_redis, target_uid)
    end

    Database.insert_chat_report_log(context.addr_db_game, {
        reporter_uid = reporter_uid,
        target_uid = target_uid,
        channel_type = channel_type,
        reason_type = reason_type,
        msg_content = msg_content,
        msg_send_time = msg_send_time,
        triggered_ban = triggered_ban,
        ban_duration = applied_ban_duration,
    })

    moon.info(string.format("Mailmgr.ReportChatPlayer ok: reporter=%d target=%d ch=%d reason=%d cnt=%d/%d triggered=%s ban_ts=%d",
        reporter_uid, target_uid, channel_type, reason_type, report_cnt, threshold,
        tostring(triggered_ban), target_ban_ts))
    return {
        code = ErrorCode.None,
        triggered_ban = triggered_ban,
        count = report_cnt,
        ban_end_ts = target_ban_ts,
    }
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

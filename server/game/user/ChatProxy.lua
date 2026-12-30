local moon = require "moon"
local common = require "common"
local cluster = require("cluster")
local json = require("json")
local queue = require("moon.queue")
local ChatEnum = require("common.Enum.ChatEnum")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local CmdEnum = common.CmdEnum
local Database = common.Database
local ChatLogic = require("common.logic.ChatLogic")
---@type user_context
local context = ...
local scripts = context.scripts

local WORLD_CHAT_CD_CONFID = 1
local WORLD_CHAT_MAX_SIZE_CONFID = 2
local CHAT_MIN_CD_CONFID = 3
local CHAT_REPEAT_CONFID = 4
local CHAT_TEMP_BAN_CONFID = 5
local CHAT_REPORT_CHANNEL_TYPE = 99
local CHAT_REPORT_WINDOW_CONFID = 7
local CHAT_REPORT_COOLDOWN_CONFID = 10

local REPEAT_WINDOW_SEC = 60
local STRANGER_BROADCAST_WINDOW_SEC = 60
local STRANGER_SAME_MSG_MAX_TARGETS = 8
local STRANGER_TOTAL_TARGETS_MAX = 15
local MAX_TRACKED_REPEAT_SCOPES = 32
local MAX_CHAT_EMOJIS_PER_MSG = 6
local chat_lock = queue()

-- 转义 ASCII 尖括号防止 UE URichTextBlock 吞字或注入富文本标签；有附件时保留合法 <Item id="N"></>
local function sanitize_rich_text(content, has_attach)
    if not content or content == "" then
        return content
    end
    if not content:find("[<>]") then
        return content
    end
    local saved = {}
    local idx = 0
    local text = content
    if has_attach then
        text = text:gsub('<Item id="%d+"></>', function(tok)
            idx = idx + 1
            saved[idx] = tok
            return string.format("\1ITEM_%d_\1", idx)
        end)
    end
    text = text:gsub("<", "＜"):gsub(">", "＞")
    if idx > 0 then
        text = text:gsub("\1ITEM_(%d+)_\1", function(n)
            return saved[tonumber(n)] or ""
        end)
    end
    return text
end

local function prune_repeat_scopes(scopes, now_ts)
    local count = 0
    local expired = {}
    for k, entry in pairs(scopes) do
        if not entry or not entry.ts or (now_ts - entry.ts) > REPEAT_WINDOW_SEC then
            table.insert(expired, k)
        else
            count = count + 1
        end
    end
    for _, k in ipairs(expired) do
        scopes[k] = nil
    end
    while count >= MAX_TRACKED_REPEAT_SCOPES do
        local oldest_key = nil
        local oldest_ts = nil
        for k, entry in pairs(scopes) do
            if not oldest_ts or entry.ts < oldest_ts then
                oldest_ts = entry.ts
                oldest_key = k
            end
        end
        if not oldest_key then
            break
        end
        scopes[oldest_key] = nil
        count = count - 1
    end
end

---@class ChatProxy
local ChatProxy = {}

function ChatProxy.Init()
    local user_info = scripts.UserModel.MutGet()
    user_info.chat_info = user_info.chat_info or {}
    local DB = scripts.UserModel.Get()
    DB.chat_addrs = {
    }
end

function ChatProxy.Start()
    -- body
    -- -- 创建附近聊天频道
    -- local res = ChatLogic.NewNearbyChannel(1)
    -- if res.code ~= ErrorCode.None then
    --     moon.error(string.format("NewNearbyChannel cityid:%d, code:%d, error:%s", 1, res.code, res.error))
    -- end
    -- -- 加入附近聊天频道
    -- local chat_ret = ChatLogic.JoinNearbyChannel(1, context.uid)
    -- if chat_ret.code ~= ErrorCode.None then
    --     moon.error(string.format("JoinNearbyChannel uid:%d, cityid:%d, code:%d, error:%s", context.uid, 1,
    --         chat_ret.code, chat_ret.error))
    -- end
end

-- 客户端聊天消息请求
function ChatProxy.PBChatReqCmd(req)
    local scope <close> = chat_lock()
    local channel_type = req.msg.channel_type
    if channel_type == CHAT_REPORT_CHANNEL_TYPE then
        return ChatProxy.HandleChatReport(req)
    end
    local msg_content = req.msg.msg_content
    local msg_attach = req.msg.msg_attach
    local to_uid = req.msg.to_uid
    local user_attr = scripts.UserModel.GetUserAttr()
    local DB = scripts.UserModel.Get()
    local now_ts = moon.time()
    -- 优先校验后台禁言(mgame.account.ban_chat_ts，覆盖全部发言频道且无好友豁免)
    local gm_ban_chat_ts = context.gm_ban_chat_ts or 0
    if gm_ban_chat_ts > now_ts then
        if not user_attr.chat_ban or (user_attr.chat_ban_time or 0) < gm_ban_chat_ts then
            scripts.User.SetUserAttr({ chat_ban = true, chat_ban_time = gm_ban_chat_ts }, true)
        end
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSilence }, req)
        return { code = ErrorCode.ChatSilence }
    end
    --是否处于禁言状态
    if user_attr.chat_ban and (user_attr.chat_ban_time or 0) <= now_ts then
        context.re_chat_cnt = 0
        context.chat_repeat_scopes = nil
        context.stranger_pm_history = nil
        scripts.User.SetUserAttr({ chat_ban = false, chat_ban_time = 0 }, false)
        -- proto3 会省略默认零值(false/0)，额外推送非零已过期时间戳 1 清掉客户端残留 ChatBanTime
        if context.net_id and context.net_id ~= 0 then
            context.S2C(context.net_id, CmdCode.PBUserAttrSyncCmd, { attr = { chat_ban_time = 1 } }, 0)
        end
    end
    if user_attr.chat_ban then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSilence }, req)
        return { code = ErrorCode.ChatSilence }
    end
    -- 参数检查：channel_type 必须存在；msg_content 与 msg_attach 至少一个非空
    -- 兼容msg_attach聊天（仅传 msg_attach 的场景）
    if not channel_type then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
        return { code = ErrorCode.ChatInvalidParam }
    end
    -- 防御性：msg_content/msg_attach 可能为 nil、数字、table 等非字符串类型，必须先转 string 才能走 utf8.len
    if type(msg_content) ~= "string" then
        msg_content = msg_content == nil and "" or tostring(msg_content)
    end
    if type(msg_attach) ~= "string" then
        msg_attach = nil
    end
    if msg_content == "" and (not msg_attach or msg_attach == "") then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
        return { code = ErrorCode.ChatInvalidParam }
    end
    -- 检查字符限制
    local ChatWordLimit = 1000 -- todo 配置
    if GameCfg.ChatChannelConfig[WORLD_CHAT_MAX_SIZE_CONFID] then
        ChatWordLimit = GameCfg.ChatChannelConfig[WORLD_CHAT_MAX_SIZE_CONFID].value
    end
    -- msg_attach 为二进制 protobuf 字节流，不走 utf8.len，仅做字节上限保护
    -- msg_content 含非法 UTF-8 序列时直接拒绝，防止 utf8.len 返回 nil 绕过字数限制
    local msg_len = 0
    if msg_content ~= "" then
        msg_len = utf8.len(msg_content)
        if not msg_len then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
            return { code = ErrorCode.ChatInvalidParam }
        end
    end
    if msg_len > ChatWordLimit or #msg_content > ChatWordLimit * 4 or (msg_attach and #msg_attach > 16384) then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatWordLimit }, req)
        return { code = ErrorCode.ChatWordLimit }
    end

    -- 防表情刷屏：单条消息最多允许包含 MAX_CHAT_EMOJIS_PER_MSG 个 {#id} 表情短码
    if msg_content ~= "" then
        local emoji_count = 0
        for _ in msg_content:gmatch("{#[%w_]+}") do
            emoji_count = emoji_count + 1
            if emoji_count > MAX_CHAT_EMOJIS_PER_MSG then
                context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatWordLimit }, req)
                return { code = ErrorCode.ChatWordLimit }
            end
        end
    end

    -- 富文本标签安全转义（必须在长度校验后、组装 PBChatMsgInfo 前执行）
    msg_content = sanitize_rich_text(msg_content, msg_attach ~= nil and msg_attach ~= "")

    -- 检测发送间隔
    local last_chat_time = user_attr.last_chat_time or 0
    local send_interval = 1 -- 发送间隔，单位秒
    if GameCfg.ChatChannelConfig[CHAT_MIN_CD_CONFID] then
        send_interval = GameCfg.ChatChannelConfig[CHAT_MIN_CD_CONFID].value
    end
    if now_ts - last_chat_time < send_interval then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSendInterval }, req)
        return { code = ErrorCode.ChatSendInterval }
    end

    moon.debug(string.format("PBChatReqCmd uid:%d channel:%d to_uid:%s msg_len:%d attach_len:%d",
        context.uid or 0, channel_type or 0, tostring(to_uid), #msg_content, msg_attach and #msg_attach or 0))
    local chat_display_name = user_attr.nick_name or ""
    if (user_attr.guild_id or 0) > 0 and user_attr.guild_badge_char and user_attr.guild_badge_char ~= "" then
        chat_display_name = string.format("[%s] %s", user_attr.guild_badge_char, chat_display_name)
    end
    local PBChatMsgInfo = {
        channel_type = channel_type,
        uid = context.uid,
        name = chat_display_name,
        head_icon = user_attr.head_icon,
        head_frame = user_attr.head_frame,
        title = user_attr.title,
        msg_content = msg_content,
        msg_attach = msg_attach,
        send_time = moon.time(),
        to_uid = to_uid,
        guild_id = user_attr.guild_id or 0,
        guild_name = user_attr.guild_name or "",
        guild_badge_char = user_attr.guild_badge_char or "",
        guild_duty = user_attr.guild_duty or 0,
        guild_badge_frame_id = user_attr.guild_badge_frame_id or 0,
    }
    -- 检查频道类型
    if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_PRIVATE then --私聊
        if not to_uid or to_uid <= 0 or to_uid == context.uid then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
            return { code = ErrorCode.ChatInvalidParam }
        end

        if scripts.Friend.IsBlack(to_uid) then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatBlack }, req)
            return { code = ErrorCode.ChatBlack }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD then --世界
        -- 世界聊天cd
        local world_chat_cd = 30 -- todo 配置
        if GameCfg.ChatChannelConfig[WORLD_CHAT_CD_CONFID] then
            world_chat_cd = GameCfg.ChatChannelConfig[WORLD_CHAT_CD_CONFID].value
        end
        if context.world_chat_last_time
            and now_ts - context.world_chat_last_time < world_chat_cd then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSendInterval }, req)
            return { code = ErrorCode.ChatSendInterval }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_NEARBY then --附近频道
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_GUILD then --公会
        -- 公会是否存在
        if user_attr.guild_id == 0 then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.GuildNotExist }, req)
            return { code = ErrorCode.GuildNotExist }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_TEAM then --队伍
        if not DB.team or DB.team.team_id == 0 then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.TeamNotExist }, req)
            return { code = ErrorCode.TeamNotExist }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_ROOM then --房间
        if not context.roomid then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.RoomMemberNotFound }, req)
            return { code = ErrorCode.RoomMemberNotFound }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then     --招募
        if not context.roomid then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.RoomMemberNotFound }, req)
            return { code = ErrorCode.RoomMemberNotFound }
        end
        if not msg_attach or msg_attach == "" then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
            return { code = ErrorCode.ChatInvalidParam }
        end
        -- 招募聊天cd
        local recruit_chat_cd = 30                                             -- todo 配置
        if GameCfg.ChatChannelConfig[WORLD_CHAT_CD_CONFID] then
            recruit_chat_cd = GameCfg.ChatChannelConfig[WORLD_CHAT_CD_CONFID].value
        end
        if context.world_chat_last_time
            and now_ts - context.world_chat_last_time < recruit_chat_cd then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSendInterval }, req)
            return { code = ErrorCode.ChatSendInterval }
        end
    else
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChannelNotExists }, req)
        return { code = ErrorCode.ChannelNotExists }
    end

    -- 非世界/招募/私聊先校验是否处于目标频道，未在频道时不消耗发送冷却及重复计数
    local channel_addr = nil
    if channel_type ~= ChatEnum.EChannelType.CHANNEL_TYPE_PRIVATE then
        channel_addr = DB.chat_addrs[channel_type]
        if not channel_addr
            and channel_type ~= ChatEnum.EChannelType.CHANNEL_TYPE_WORLD
            and channel_type ~= ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.NotInChannel }, req)
            return { code = ErrorCode.NotInChannel }
        end
    end

    -- 检测重复发送（好友私聊豁免重复检测与禁言；非好友私聊与公共频道按对象/频道隔离 + 60s 时间窗口，触发则临时禁言；投递成功后再落盘状态）
    local repeat_cnt = 3 -- todo 配置
    if GameCfg.ChatChannelConfig[CHAT_REPEAT_CONFID] then
        repeat_cnt = GameCfg.ChatChannelConfig[CHAT_REPEAT_CONFID].value
    end
    local ban_time = 60 -- 禁言时间，单位秒
    if GameCfg.ChatChannelConfig[CHAT_TEMP_BAN_CONFID] then
        ban_time = GameCfg.ChatChannelConfig[CHAT_TEMP_BAN_CONFID].value
    end
    local is_private = (channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_PRIVATE)
    local is_friend = is_private and scripts.Friend.IsFriend(to_uid) or false
    local check_repeat = not (is_private and is_friend)
    local cur_msg_key = msg_content .. "\0" .. (msg_attach or "")
    local scope_key = is_private and ("P:" .. tostring(to_uid)) or ("C:" .. tostring(channel_type))
    local next_re_chat_cnt = 0
    if check_repeat then
        context.chat_repeat_scopes = context.chat_repeat_scopes or {}
        prune_repeat_scopes(context.chat_repeat_scopes, now_ts)
        local scope_entry = context.chat_repeat_scopes[scope_key]
        if scope_entry and scope_entry.msg == cur_msg_key and (now_ts - scope_entry.ts) <= REPEAT_WINDOW_SEC then
            next_re_chat_cnt = (scope_entry.cnt or 0) + 1
            if next_re_chat_cnt > repeat_cnt then
                local temp_end_ts = math.max(context.gm_ban_chat_ts or 0, now_ts + ban_time)
                scripts.User.SetUserAttr({ chat_ban = true, chat_ban_time = temp_end_ts }, true)
                context.chat_repeat_scopes[scope_key] = nil
                context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatRepeat }, req)
                return { code = ErrorCode.ChatRepeat }
            end
        end
    end

    -- 陌生人私聊群发滑动窗口检测（好友完全豁免跨人群发限制）
    if is_private and not is_friend then
        local valid_history = {}
        local same_msg_uids = { [to_uid] = true }
        local all_stranger_uids = { [to_uid] = true }
        local same_msg_target_cnt = 1
        local all_stranger_cnt = 1
        if context.stranger_pm_history then
            for _, item in ipairs(context.stranger_pm_history) do
                if item and item.ts and (now_ts - item.ts) <= STRANGER_BROADCAST_WINDOW_SEC then
                    table.insert(valid_history, item)
                    if item.to_uid and not all_stranger_uids[item.to_uid] then
                        all_stranger_uids[item.to_uid] = true
                        all_stranger_cnt = all_stranger_cnt + 1
                    end
                    if item.key == cur_msg_key and item.to_uid and not same_msg_uids[item.to_uid] then
                        same_msg_uids[item.to_uid] = true
                        same_msg_target_cnt = same_msg_target_cnt + 1
                    end
                end
            end
        end
        context.stranger_pm_history = valid_history
        if same_msg_target_cnt >= STRANGER_SAME_MSG_MAX_TARGETS then
            local temp_end_ts = math.max(context.gm_ban_chat_ts or 0, now_ts + ban_time)
            scripts.User.SetUserAttr({ chat_ban = true, chat_ban_time = temp_end_ts }, true)
            context.stranger_pm_history = nil
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatRepeat }, req)
            return { code = ErrorCode.ChatRepeat }
        end
        if all_stranger_cnt >= STRANGER_TOTAL_TARGETS_MAX then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatSendInterval }, req)
            return { code = ErrorCode.ChatSendInterval }
        end
    end

    -- 发送消息
    if is_private then --私聊
        local msg_array = {}
        local private_msg = {
            chat_msg = PBChatMsgInfo,
        }
        table.insert(msg_array, private_msg)
        local send_success, send_err = context.send_user(to_uid, "ChatProxy.OnChatMsg", msg_array)
        if not send_success then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.UserOffline }, req)
            return { code = ErrorCode.UserOffline }
        end
        if not is_friend then
            context.chat_repeat_scopes[scope_key] = { msg = cur_msg_key, cnt = next_re_chat_cnt, ts = now_ts }
            context.stranger_pm_history = context.stranger_pm_history or {}
            table.insert(context.stranger_pm_history, { ts = now_ts, to_uid = to_uid, key = cur_msg_key })
        end
        user_attr.last_chat_time = now_ts
    else
        context.chat_repeat_scopes[scope_key] = { msg = cur_msg_key, cnt = next_re_chat_cnt, ts = now_ts }
        user_attr.last_chat_time = now_ts
        if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD
            or channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
            context.world_chat_last_time = now_ts
        end
        -- 发送消息到频道 (接收方黑名单在各自Gate/ChatProxy过滤，不再附带发送方黑名单)
        local blacks = {}
        local to_msg = {
            chat_msg = PBChatMsgInfo,
            blacks = blacks,
        }
        if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD then
            ChatLogic.SendMsgToWorld(to_msg)
        elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
            ChatLogic.SendMsgToRecruit(to_msg)
        else
            ChatLogic.SendMsgToChannel(channel_addr, to_msg)
            if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_GUILD and scripts.GuildProxy and scripts.GuildProxy.OnGuildMissionProgress then
                pcall(scripts.GuildProxy.OnGuildMissionProgress, 97, 1)
            end
        end
    end

    -- 标记近期成功发言（供举报真实性校验使用，非阻塞 Redis 写入）
    local report_window = 86400
    if GameCfg.ChatChannelConfig and GameCfg.ChatChannelConfig[CHAT_REPORT_WINDOW_CONFID] then
        report_window = tonumber(GameCfg.ChatChannelConfig[CHAT_REPORT_WINDOW_CONFID].value) or 86400
    end
    if context.addr_db_redis and context.uid then
        Database.RedisMarkChatSpoke(context.addr_db_redis, context.uid, report_window)
        -- 同步写入中心节点 mailmgr Redis，确保多 Redis 分片部署下跨服举报校验一致生效
        pcall(cluster.send, 3999, "mailmgr", "Mailmgr.MarkChatSpoke", context.uid, report_window)
    end

    context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.None }, req)
    return { code = ErrorCode.None }
end

-- 处理聊天举报请求（复用 PBChatReqCmd ChannelType=99，零 proto 改动）
-- msg_content 编码格式: "<source_channel>|<reason_type>|<msg_send_time>|<msg_snapshot>"
function ChatProxy.HandleChatReport(req)
    local now_ts = moon.time()
    local user_attr = scripts.UserModel.GetUserAttr()
    local gm_ban_chat_ts = context.gm_ban_chat_ts or 0
    if gm_ban_chat_ts > now_ts or (user_attr.chat_ban and (user_attr.chat_ban_time or 0) > now_ts) then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatReportBannedReporter }, req)
        return { code = ErrorCode.ChatReportBannedReporter }
    end

    local target_uid = math.tointeger(req.msg.to_uid) or 0
    if target_uid <= 0 then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
        return { code = ErrorCode.ChatInvalidParam }
    end
    if target_uid == context.uid then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatReportSelf }, req)
        return { code = ErrorCode.ChatReportSelf }
    end

    local raw_content = type(req.msg.msg_content) == "string" and req.msg.msg_content or ""
    local src_ch_str, reason_str, send_ts_str, snapshot = string.match(raw_content, "^(%d+)|(%d+)|(%-?%d+)|(.*)$")
    if not src_ch_str then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
        return { code = ErrorCode.ChatInvalidParam }
    end
    local source_channel = tonumber(src_ch_str) or 0
    local reason_type = tonumber(reason_str) or 4
    local msg_send_time = tonumber(send_ts_str) or 0
    if source_channel == ChatEnum.EChannelType.CHANNEL_TYPE_SYSTEM then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatInvalidParam }, req)
        return { code = ErrorCode.ChatInvalidParam }
    end
    if reason_type < 1 or reason_type > 4 then
        reason_type = 4
    end

    local cooldown_sec = 10
    if GameCfg.ChatChannelConfig and GameCfg.ChatChannelConfig[CHAT_REPORT_COOLDOWN_CONFID] then
        cooldown_sec = tonumber(GameCfg.ChatChannelConfig[CHAT_REPORT_COOLDOWN_CONFID].value) or 10
    end
    if context.last_chat_report_ts and (now_ts - context.last_chat_report_ts) < cooldown_sec then
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatReportCooldown }, req)
        return { code = ErrorCode.ChatReportCooldown }
    end

    local res, err = cluster.call(3999, "mailmgr", "Mailmgr.ReportChatPlayer", {
        reporter_uid = context.uid,
        target_uid = target_uid,
        channel_type = source_channel,
        reason_type = reason_type,
        msg_send_time = msg_send_time,
        msg_content = snapshot or "",
    })
    if err or type(res) ~= "table" then
        moon.error(string.format("ChatProxy.HandleChatReport rpc failed: reporter=%s target=%d err=%s",
            tostring(context.uid), target_uid, tostring(err)))
        context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ServerInternalError }, req)
        return { code = ErrorCode.ServerInternalError }
    end
    local code = res.code or ErrorCode.None
    if code == ErrorCode.None then
        context.last_chat_report_ts = now_ts
    end
    context.R2C(CmdCode.PBChatRspCmd, { code = code }, req)
    return res
end

function ChatProxy.OnChatMsg(channel_msgs)
    if not context.chat_online or not context.net_id or context.net_id == 0 then
        return
    end
    moon.debug(string.format("OnChatMsg uid:%d count:%d", context.uid or 0, table.size(channel_msgs)))

    local msg = { infos = {} }
    for _, v in pairs(channel_msgs) do
        local sender_uid = v.chat_msg and v.chat_msg.uid
        if v.chat_msg and (not sender_uid or sender_uid == 0 or not scripts.Friend.IsBlack(sender_uid)) then
            table.insert(msg.infos, v.chat_msg)
        end
    end
    if table.size(msg.infos) > 0 then
        context.S2C(context.net_id, CmdCode.PBChatSynCmd, msg, 0)
    end
end

function ChatProxy.SyncBlacksToGate()
    if not context.uid or not context.addr_gate then
        return
    end
    local blacks = scripts.Friend.GetBlacks()
    moon.send("lua", context.addr_gate, "Gate.SyncUserBlacks", context.uid, blacks, moon.id)
end

function ChatProxy.OnJoinChannel(channel_type, channel_addr)
    local DB = scripts.UserModel.Get()
    DB.chat_addrs = DB.chat_addrs or {}
    DB.chat_addrs[channel_type] = channel_addr
end

function ChatProxy.OnLeaveChannel(channel_type, channel_addr)
    local DB = scripts.UserModel.Get()
    DB.chat_addrs = DB.chat_addrs or {}
    if not channel_addr or DB.chat_addrs[channel_type] == channel_addr then
        DB.chat_addrs[channel_type] = nil
    end
end

function ChatProxy.Online()
    context.chat_online = true
    context.chat_online_seq = (context.chat_online_seq or 0) + 1
    local DB = scripts.UserModel.GetUserAttr()
    if DB.guild_id ~= 0 then
        ChatLogic.JoinGuildChannel(DB.guild_id, context.uid)
    end
    ChatProxy.SyncBlacksToGate()
    -- 登录在线批次的最后推送历史消息: 必须在此处(而非User.InitCheckData)调用——
    -- InitCheckData在Auth.BindUser后立即执行, 早于客户端Login触发Online批次,
    -- 那时chat_online尚未置位, PushHistoryMsgs的开头校验会直接return, 推送永不触发
    ChatProxy.PushHistoryMsgs()
end

function ChatProxy.PushHistoryMsgs()
    local seq = context.chat_online_seq
    local net_id = context.net_id
    local uid = context.uid
    if not context.chat_online or not net_id or net_id == 0 then
        return
    end

    moon.async(function()
        local world_infos = ChatLogic.GetWorldHistoryMsgs(uid)
        local recruit_infos = ChatLogic.GetRecruitHistoryMsgs(uid)
        local system_infos = ChatLogic.GetSystemHistoryMsgs(uid)
        if not context.chat_online or context.chat_online_seq ~= seq or context.net_id ~= net_id then
            return
        end

        local all_infos = {}
        for _, info in ipairs(world_infos) do
            if not info.uid or info.uid == 0 or not scripts.Friend.IsBlack(info.uid) then
                table.insert(all_infos, info)
            end
        end
        for _, info in ipairs(recruit_infos) do
            if not info.uid or info.uid == 0 or not scripts.Friend.IsBlack(info.uid) then
                table.insert(all_infos, info)
            end
        end
        for _, info in ipairs(system_infos) do
            table.insert(all_infos, info)
        end
        if #all_infos > 0 then
            table.sort(all_infos, function(a, b)
                return (a.send_time or 0) < (b.send_time or 0)
            end)
            context.S2C(net_id, CmdCode.PBChatSynCmd, { infos = all_infos }, 0)
        end
    end)
end

function ChatProxy.GMBanChat(ban_chat_ts)
    ban_chat_ts = math.tointeger(ban_chat_ts) or 0
    local now_ts = moon.time()
    context.gm_ban_chat_ts = ban_chat_ts
    if ban_chat_ts > now_ts then
        scripts.User.SetUserAttr({ chat_ban = true, chat_ban_time = ban_chat_ts }, true)
    else
        context.re_chat_cnt = 0
        context.chat_repeat_scopes = nil
        context.stranger_pm_history = nil
        scripts.User.SetUserAttr({ chat_ban = false, chat_ban_time = 0 }, false)
        -- proto3 会省略默认零值(false/0)导致客户端 CombineStruct 跳过覆盖，
        -- 额外推送非零已过期时间戳 1 使客户端 bHasChatBanTime=true 并清掉残留的未来禁言截止时间
        if context.net_id and context.net_id ~= 0 then
            context.S2C(context.net_id, CmdCode.PBUserAttrSyncCmd, { attr = { chat_ban_time = 1 } }, 0)
        end
    end
    moon.info(string.format("ChatProxy.GMBanChat uid=%s ban_chat_ts=%d now=%d",
        tostring(context.uid), ban_chat_ts, now_ts))
    return true
end

function ChatProxy.Offline()
    context.chat_online = false
    context.chat_online_seq = (context.chat_online_seq or 0) + 1
    if context.uid and context.addr_gate then
        moon.send("lua", context.addr_gate, "Gate.ClearUserBlacks", context.uid, moon.id)
    end
    local DB = scripts.UserModel.GetUserAttr()
    if DB.guild_id ~= 0 then
        ChatLogic.LeaveGuildChannel(DB.guild_id, context.uid)
    end
end

return ChatProxy

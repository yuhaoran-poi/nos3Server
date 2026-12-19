local moon = require "moon"
local common = require "common"
local cluster = require("cluster")
local json = require("json")
local ChatEnum = require("common.Enum.ChatEnum")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local CmdEnum = common.CmdEnum
local ChatLogic = require("common.logic.ChatLogic")
---@type user_context
local context = ...
local scripts = context.scripts

local WORLD_CHAT_CD_CONFID = 1
local WORLD_CHAT_MAX_SIZE_CONFID = 2
local CHAT_MIN_CD_CONFID = 3
local CHAT_REPEAT_CONFID = 4
local CHAT_TEMP_BAN_CONFID = 5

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
    local channel_type = req.msg.channel_type
    local msg_content = req.msg.msg_content
    local msg_attach = req.msg.msg_attach
    local to_uid = req.msg.to_uid
    local user_attr = scripts.UserModel.GetUserAttr()
    local DB = scripts.UserModel.Get()
    local now_ts = moon.time()
    --是否处于禁言状态
    if user_attr.chat_ban and user_attr.chat_ban_time <= now_ts then
        user_attr.chat_ban = false
        context.re_chat_cnt = 0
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

    moon.info(string.format("PBChatReqCmd user_attr:%s", json.encode(user_attr)))
    local PBChatMsgInfo = {
        channel_type = channel_type,
        uid = context.uid,
        name = user_attr.nick_name,
        head_icon = user_attr.head_icon,
        head_frame = user_attr.head_frame,
        title = user_attr.title,
        msg_content = msg_content,
        msg_attach = msg_attach,
        send_time = moon.time(),
        to_uid = to_uid,
    }
    moon.info(string.format("PBChatReqCmd PBChatMsgInfo:%s", json.encode(PBChatMsgInfo)))
    -- 检查频道类型
    if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_PRIVATE then --私聊
        if not to_uid or to_uid <= 0 then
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
        if DB.team.team_id == 0 then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.TeamNotExist }, req)
            return { code = ErrorCode.TeamNotExist }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_ROOM then --房间
        if not context.roomid then
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.RoomMemberNotFound }, req)
            return { code = ErrorCode.RoomMemberNotFound }
        end
    elseif channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then     --招募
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

    -- 检测重复发送（先计算，真正投递成功后再落盘状态，避免目标离线等失败误触发 CD）
    local repeat_cnt = 3 -- todo 配置
    if GameCfg.ChatChannelConfig[CHAT_REPEAT_CONFID] then
        repeat_cnt = GameCfg.ChatChannelConfig[CHAT_REPEAT_CONFID].value
    end
    local cur_msg_key = msg_content .. (msg_attach or " ")
    local next_re_chat_cnt = 0
    if context.last_chat_msg and context.last_chat_msg == cur_msg_key then
        next_re_chat_cnt = (context.re_chat_cnt or 0) + 1
        if next_re_chat_cnt > repeat_cnt then
            -- 禁言
            local ban_time = 60 -- 禁言时间，单位秒
            if GameCfg.ChatChannelConfig[CHAT_TEMP_BAN_CONFID] then
                ban_time = GameCfg.ChatChannelConfig[CHAT_TEMP_BAN_CONFID].value
            end
            user_attr.chat_ban = true
            user_attr.chat_ban_time = now_ts + ban_time
            context.re_chat_cnt = 0
            context.last_chat_msg = nil
            context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.ChatRepeat }, req)
            return { code = ErrorCode.ChatRepeat }
        end
    end

    -- 发送消息
    if channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_PRIVATE then --私聊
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
        context.re_chat_cnt = next_re_chat_cnt
        context.last_chat_msg = cur_msg_key
        user_attr.last_chat_time = now_ts
    else
        context.re_chat_cnt = next_re_chat_cnt
        context.last_chat_msg = cur_msg_key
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
        end
    end

    context.R2C(CmdCode.PBChatRspCmd, { code = ErrorCode.None }, req)
    return { code = ErrorCode.None }
end

function ChatProxy.OnChatMsg(channel_msgs)
    moon.info(string.format("OnChatMsg channel_msgs = %s", json.pretty_encode(channel_msgs)))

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

function ChatProxy.OnLeaveChannel(channel_type)
    local DB = scripts.UserModel.Get()
    DB.chat_addrs = DB.chat_addrs or {}
    DB.chat_addrs[channel_type] = nil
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
        if #all_infos > 0 then
            table.sort(all_infos, function(a, b)
                return (a.send_time or 0) < (b.send_time or 0)
            end)
            context.S2C(net_id, CmdCode.PBChatSynCmd, { infos = all_infos }, 0)
        end
    end)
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

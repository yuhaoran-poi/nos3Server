--[[
* @file : ChatChannel.lua
* @type: multi service
* @brief : 聊天频道服务1
* @author : yq
]]

local moon = require "moon"
local common = require "common"
local ChatEnum = require("common.Enum.ChatEnum") --聊天频道类型枚举
local cluster = require("cluster")
local queue = require "moon.queue"
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local lock = queue()
---@type chatchannel_context
local context = ...
local scripts = context.scripts




local BROADCAST_INTERVAL_MS = 200
local WORLD_HISTORY_MAX = 30
local RECRUIT_HISTORY_MAX = 20
local RECRUIT_HISTORY_TTL = 600 -- 10分钟有效期
local SYSTEM_HISTORY_MAX = 15

---@class ChatChannel
local ChatChannel = {}

local function prune_history(now_ts)
    if context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
        local valid_msgs = {}
        for _, v in ipairs(context.history_msgs) do
            local send_time = v.chat_msg and v.chat_msg.send_time
            if not send_time or (now_ts - send_time <= RECRUIT_HISTORY_TTL) then
                table.insert(valid_msgs, v)
            end
        end
        context.history_msgs = valid_msgs
    end

    local max_len = 0
    if context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD then
        max_len = WORLD_HISTORY_MAX
    elseif context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
        max_len = RECRUIT_HISTORY_MAX
    elseif context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_SYSTEM then
        max_len = SYSTEM_HISTORY_MAX
    end

    if max_len > 0 then
        while #context.history_msgs > max_len do
            table.remove(context.history_msgs, 1)
        end
    end
end

function ChatChannel.Init()
    return true
     
end

function ChatChannel.Start()
    
    return true
end
function ChatChannel.InitData(channel_id, channel_type, channel_addr)
    context.channel_id = channel_id
    context.channel_type = channel_type
    context.channel_addr = channel_addr
    context.history_msgs = context.history_msgs or {}
    -- 创建一个协程，定时发送并清空频道消息
    moon.async(function()
        while true do
            moon.sleep(BROADCAST_INTERVAL_MS) -- 缩短广播攒批间隔，降低发送延迟
            local scope <close> = lock()
            if #context.channel_msgs > 0 then
                -- 判断是否系统消息频道
                if context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_SYSTEM
                    or context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD
                    or context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
                    -- 遍历所有游戏节点，发送消息到游戏节点的gate服务
                    for node_id, gate_addr in pairs(context.game_nodes) do
                        cluster.send(node_id, gate_addr, "Gate.BroadcastSysChat", context.channel_msgs)
                    end
                else
                    context.send_users(ChatChannel.GetMembers(), {}, "ChatProxy.OnChatMsg", context.channel_msgs)
                end
                
                context.channel_msgs = {} -- 清空消息列表
            end
        end
    end)
    return {code = ErrorCode.None}
end
function ChatChannel.Shutdown()
    moon.quit()
    return true
end
function ChatChannel.AddPlayer(uid)
    local scope <close> = lock()
    context.memember_uids[uid] = 1
    context.send_user(uid,"ChatProxy.OnJoinChannel",context.channel_type,context.channel_addr)
    moon.info("ChatChannel.AddPlayer uid = ", uid, " channel_id = ", context.channel_id, " channel_type = ", context.channel_type)
    return true
end

function ChatChannel.RemovePlayer(uid)
    local scope <close> = lock()
    context.memember_uids[uid] = nil
    context.send_user(uid, "ChatProxy.OnLeaveChannel", context.channel_type, context.channel_addr)
    moon.info("ChatChannel.RemovePlayer uid = ", uid, " channel_id = ", context.channel_id, " channel_type = ", context.channel_type)
    return true
end
function ChatChannel.GetMembers()
    local member_keys = {}
    for k, _ in pairs(context.memember_uids) do
        table.insert(member_keys, k)
    end
    return member_keys
end
-- 添加频道消息
function ChatChannel.AddMsg(msg)
    local scope <close> = lock()
    table.insert(context.channel_msgs, msg)
    if context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_WORLD
        or context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_RECRUIT then
        table.insert(context.history_msgs, msg)
        prune_history(moon.time())
    elseif context.channel_type == ChatEnum.EChannelType.CHANNEL_TYPE_SYSTEM then
        -- 仅缓存游戏内喜报类系统播报(title==1)，避免 GM 跑马灯公告在玩家重登时重复弹出
        if msg and msg.chat_msg and (msg.chat_msg.title or 0) == 1 then
            table.insert(context.history_msgs, msg)
            prune_history(moon.time())
        end
    end
    moon.debug(string.format("ChatChannel.AddMsg channel_id:%s channel_type:%s uid:%s",
        tostring(context.channel_id), tostring(context.channel_type),
        tostring(msg and msg.chat_msg and msg.chat_msg.uid)))
    return true
end
function ChatChannel.GetHistoryMsgs(uid)
    local scope <close> = lock()
    local now_ts = moon.time()
    prune_history(now_ts)
    local infos = {}
    for _, v in ipairs(context.history_msgs) do
        if v.chat_msg and (not v.blacks or not v.blacks[uid]) then
            table.insert(infos, v.chat_msg)
        end
    end
    return infos
end
function ChatChannel.AddGameNode(node_id,gate_addr)
    local scope <close> = lock()
    local changed = context.game_nodes[node_id] ~= gate_addr
    context.game_nodes[node_id] = gate_addr
    if changed then
        moon.info("ChatChannel.AddGameNode node_id = ", node_id, " gate_addr = ", gate_addr, " channel_id = ", context.channel_id, " channel_type = ", context.channel_type)
    end
    return true
end
function ChatChannel.RemoveGameNode(node_id)
    local scope <close> = lock()
    context.game_nodes[node_id] = nil
    moon.info("ChatChannel.RemoveGameNode node_id = ", node_id, " channel_id = ", context.channel_id, " channel_type = ",
    context.channel_type)
    return true
end

return ChatChannel
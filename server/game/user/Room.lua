local moon = require("moon")
local common = require("common")
local clusterd = require("cluster")
local json = require "json"
local uuid = require("uuid")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg
local Database = common.Database
local protocol = common.protocol
local ErrorCode = common.ErrorCode
local ProtoEnum = require("tools.ProtoEnum")
local RoomDef = require("common.def.RoomDef")
local UserAttrDef = require("common.def.UserAttrDef")
local ChatLogic = require("common.logic.ChatLogic")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ItemDefine = require("common.logic.ItemDefine")
local CommonCfgDef = require("common.def.CommonCfgDef")
local MissionDef = require("common.def.MissionDef")
local Rank = require("game.user.Rank")
local serverconf = require("serverconf")

local MAX_REPORT_SIZE = 6
local MIN_MAINLINE_CHAPTERID = 1
local MAX_MAINLINE_CHAPTERID = 1000
local MIN_FENGTA_CHAPTERID = 3001
local MAX_FENGTA_CHAPTERID = 4000
local MAX_DEMO_GAME_TIME = 60 * 60 * 5 -- 5小时



---@type user_context
local context = ...
local scripts = context.scripts

---@class Room
local Room = {}

local function clear_room_sync_markers()
    context.room_meta_synced_id = nil
    context.room_channel_synced_id = nil
end

local function mark_room_left(left_roomid)
    context.room_leave_seq = (context.room_leave_seq or 0) + 1
    context.last_left_roomid = left_roomid
end

local function sync_room_member_meta(target_roomid, force_refresh)
    if not target_roomid or target_roomid <= 0 or context.roomid ~= target_roomid then
        return
    end
    if not force_refresh and context.room_meta_synced_id == target_roomid then
        return
    end
    context.room_meta_synced_id = target_roomid

    local records = scripts.Season.GetBattleRecord()
    clusterd.send(3999, "roommgr", "Roommgr.UpdatePlayerRecord", {
        roomid = target_roomid,
        uid = context.uid,
        records = records,
    })

    local mode_monster_tags = scripts.Ghost.GetNowModeTags()
    clusterd.send(3999, "roommgr", "Roommgr.UpdatePlayerModeTags", {
        roomid = target_roomid,
        uid = context.uid,
        mode_monster_tags = mode_monster_tags,
    })
end

local function on_entered_room_local(target_roomid)
    if not target_roomid or target_roomid <= 0 or context.roomid ~= target_roomid then
        return
    end
    sync_room_member_meta(target_roomid, false)
    if context.room_channel_synced_id == target_roomid then
        return
    end
    context.room_channel_synced_id = target_roomid

    local chat_ret = ChatLogic.JoinRoomChannel(target_roomid, context.uid)
    if not chat_ret or chat_ret.code ~= ErrorCode.None then
        moon.error(string.format("JoinRoomChannel uid:%d, roomid:%d, code:%s, error:%s", context.uid,
            target_roomid, tostring(chat_ret and chat_ret.code), tostring(chat_ret and chat_ret.error)))
    end
    if context.roomid ~= target_roomid then
        -- JoinRoomChannel 让出期间已被踢出/退房, 补退频道且不再覆盖在线态为 IN_ROOM
        ChatLogic.LeaveRoomChannel(target_roomid, context.uid)
        return
    end
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_ROOM
    scripts.User.SetUserAttr(update_user_attr, true)
    if scripts.Friend and scripts.Friend.InRoom then
        scripts.Friend.InRoom()
    end
end

-- PVPVE 5001 房间准备态下若玩家变更穿戴装备/方案/出战角色，自动取消准备以防换装绕过准入校验
function Room.AutoCancelPvpveReadyOnGearChange()
    if context.pvpve_ready_room_id and context.roomid and context.roomid == context.pvpve_ready_room_id then
        local rid = context.roomid
        context.pvpve_ready_room_id = nil
        clusterd.send(3999, "roommgr", "Roommgr.UpdateReadyStatus", {
            uid = context.uid,
            roomid = rid,
            ready_op = 0,
        })
    end
end

function Room.ForceExitRoom()
    if not context.roomid or not context.uid then
        return
    end

    if context.pvpve_implicit_room then
        clear_room_sync_markers()
        clusterd.send(3999, "roommgr", "Roommgr.AwayRoom", { uid = context.uid, roomid = context.roomid })
        return
    end

    local chat_ret = ChatLogic.LeaveRoomChannel(context.roomid, context.uid)
    if chat_ret.code ~= ErrorCode.None then
        moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%d, code:%d, error:%s", context.uid, context.roomid,
            chat_ret.code, chat_ret.error))
    end

    -- clusterd.send(3999, "roommgr", "Roommgr.ExitRoom", { uid = context.uid, roomid = context.roomid, is_force = true })
    -- context.roomid = nil
    clear_room_sync_markers()
    clusterd.send(3999, "roommgr", "Roommgr.AwayRoom", { uid = context.uid, roomid = context.roomid })
end

function Room.PBCreateRoomReqCmd(req)
    if context.match_id then
        return context.S2C(context.net_id, CmdCode["PBCreateRoomRspCmd"], {
            code = ErrorCode.PvpveAlreadyInQueue,
            error = "你已在 PVPVE 对局中",
        }, req.msg_context.stub_id)
    end
    if context.roomid then
        return context.S2C(context.net_id, CmdCode["PBCreateRoomRspCmd"], {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "你已在房间中房间",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBCreateRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    -- 宗门鬼王讨伐房 (chapter 4001 / GameMode 5) 强校验在宗门内（V11.2 不限次挑战，按当日最高伤补差结算）
    if req.msg and req.msg.chapter == 4001 then
        if not user_attr.guild_id or user_attr.guild_id == 0 then
            return context.S2C(context.net_id, CmdCode.PBCreateRoomRspCmd,
                { code = ErrorCode.GuildNotInGuild, error = "请先加入宗门" }, req.msg_context.stub_id)
        end
        req.msg.guild_id = user_attr.guild_id
    end

    local brief_data = scripts.User.GetUsrRoomBriefData()
    if not brief_data or table.size(brief_data) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBCreateRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "用户不存在",
        }, req.msg_context.stub_id)
    end
    moon.debug(string.format("brief_data err:\n%s", json.pretty_encode(brief_data)))
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.CreateRoom", {
        msg = req.msg,
        self_info = brief_data,
    })
    if err then
        moon.error(string.format("Roommgr.CreateRoom err:\n%s", json.pretty_encode(err)))
        return context.S2C(context.net_id, CmdCode["PBCreateRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if res.code == ErrorCode.None then
        ---@class user_context
        ---@field roomid integer|nil
        context.roomid = res.roomid
        on_entered_room_local(context.roomid)
    end

    return context.S2C(context.net_id, CmdCode["PBCreateRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.PBSearchRoomReqCmd(req)
    local user_attr = scripts.UserModel.GetUserAttr()
    local self_gid = (user_attr and user_attr.guild_id) or 0
    if req.msg.roomid and req.msg.roomid ~= 0 then
        local res, err = clusterd.call(3999, "roommgr", "Roommgr.SearchRooms", {
            roomid = req.msg.roomid,
            guild_id = self_gid,
        })
        --
        if err then
            return context.S2C(context.net_id, CmdCode["PBSearchRoomRspCmd"], {
                code = ErrorCode.ServerInternalError,
                error = "system error",
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode["PBSearchRoomRspCmd"], res, req.msg_context.stub_id)
    else
        local res, err = clusterd.call(3999, "roommgr", "Roommgr.SearchOpenRooms", {
            chapter = req.msg.chapter or 0,
            difficulty = req.msg.difficulty or 0,
            start_idx = req.msg.start_idx or 0,
            page_size = 100,
            guild_id = self_gid,
        })
        if err then
            return context.S2C(context.net_id, CmdCode["PBSearchRoomRspCmd"], {
                code = ErrorCode.ServerInternalError,
                error = "system error",
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode["PBSearchRoomRspCmd"], res, req.msg_context.stub_id)
    end
end

function Room.PBModRoomReqCmd(req)
    if not context.roomid then
        return context.S2C(context.net_id, CmdCode["PBModRoomRspCmd"], {
            code = ErrorCode.RoomNotCreated,
            error = "你还未创建房间",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBModRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.ModRoom", req.msg)
    if err then
        return context.S2C(context.net_id, CmdCode["PBModRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBModRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.OnRoomInfoSync(sync_msg)
    -- moon.error("OnRoomInfoSync")
    -- print_r(sync_msg)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if sync_msg.sync_type == RoomDef.SyncType.PlayerEnter
        and sync_msg.sync_info and sync_msg.sync_info.players then
        if context.roomid and context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnRoomInfoSync stale PlayerEnter uid:%d cur_room:%d sync_room:%s",
                context.uid, context.roomid, tostring(sync_msg.roomid)))
            return
        end
        for _, player_info in pairs(sync_msg.sync_info.players) do
            if player_info.mem_info and player_info.mem_info.uid == context.uid then
                context.roomid = sync_msg.roomid
                moon.info("OnMemberEnter roomid", context.roomid, sync_msg.roomid)
                on_entered_room_local(context.roomid)
            end
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.PlayerExit
        and sync_msg.sync_info and sync_msg.sync_info.players then
        if not context.roomid or context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnRoomInfoSync stale PlayerExit uid:%d cur_room:%s sync_room:%s",
                context.uid, tostring(context.roomid), tostring(sync_msg.roomid)))
            return
        end
        for _, player_info in pairs(sync_msg.sync_info.players) do
            if player_info.mem_info and player_info.mem_info.uid == context.uid then
                local leave_roomid = context.roomid
                context.roomid = nil
                clear_room_sync_markers()
                mark_room_left(leave_roomid)
                moon.info("OnMemberExit roomid", context.roomid, sync_msg.roomid)
                if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                    context.lock_item_role = 0
                end
                if leave_roomid and leave_roomid > 0 then
                    local chat_ret = ChatLogic.LeaveRoomChannel(leave_roomid, context.uid)
                    if not chat_ret or chat_ret.code ~= ErrorCode.None then
                        moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%s, code:%s, error:%s", context.uid,
                            tostring(leave_roomid), tostring(chat_ret and chat_ret.code),
                            tostring(chat_ret and chat_ret.error)))
                    end
                end
                if not context.roomid then
                    local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
                    if not cur_attr or cur_attr.is_online ~= UserAttrDef.ONLINE_STATE.ONLINE then
                        local update_user_attr = {}
                        update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.ONLINE
                        scripts.User.SetUserAttr(update_user_attr, true)
                        if scripts.Friend and scripts.Friend.Online then
                            scripts.Friend.Online()
                        end
                    end
                end
            end
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.PlayerKick
        and sync_msg.sync_info and sync_msg.sync_info.players then
        if not context.roomid or context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnRoomInfoSync stale PlayerKick uid:%d cur_room:%s sync_room:%s",
                context.uid, tostring(context.roomid), tostring(sync_msg.roomid)))
            return
        end
        for _, player_info in pairs(sync_msg.sync_info.players) do
            if player_info.mem_info and player_info.mem_info.uid == context.uid then
                local leave_roomid = context.roomid
                -- 先同步清理本地房间状态再让出退频道, 避免让出期间新房事件被旧 roomid 误拦
                context.roomid = nil
                clear_room_sync_markers()
                mark_room_left(leave_roomid)
                if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                    context.lock_item_role = 0
                end
                -- 退出队伍频道
                if leave_roomid and leave_roomid > 0 then
                    local chat_ret = ChatLogic.LeaveRoomChannel(leave_roomid, context.uid)
                    if not chat_ret or chat_ret.code ~= ErrorCode.None then
                        moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%s, code:%s, error:%s", context.uid,
                            tostring(leave_roomid), tostring(chat_ret and chat_ret.code),
                            tostring(chat_ret and chat_ret.error)))
                    end
                end
                -- 同步退出房间状态(若让出期间已加入新房则不覆盖)
                if not context.roomid then
                    local update_user_attr = {}
                    update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.ONLINE
                    scripts.User.SetUserAttr(update_user_attr, true)
                    if scripts.Friend and scripts.Friend.Online then
                        scripts.Friend.Online()
                    end
                end
                moon.info("OnMemberKick roomid", context.roomid, sync_msg.roomid)
            end
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.SystemAutoKick then
        if not context.roomid or context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnRoomInfoSync stale SystemAutoKick uid:%d cur_room:%s sync_room:%s",
                context.uid, tostring(context.roomid), tostring(sync_msg.roomid)))
            return
        end
        local is_self_kicked = (sync_msg.target_uid == context.uid)
        if not is_self_kicked and sync_msg.sync_info and sync_msg.sync_info.players then
            for _, player_info in pairs(sync_msg.sync_info.players) do
                if player_info.mem_info and player_info.mem_info.uid == context.uid then
                    is_self_kicked = true
                    break
                end
            end
        end
        if is_self_kicked then
            local leave_roomid = context.roomid
            context.roomid = nil
            clear_room_sync_markers()
            mark_room_left(leave_roomid)
            if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                context.lock_item_role = 0
            end
            if leave_roomid and leave_roomid > 0 then
                local chat_ret = ChatLogic.LeaveRoomChannel(leave_roomid, context.uid)
                if not chat_ret or chat_ret.code ~= ErrorCode.None then
                    moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%s, code:%s, error:%s", context.uid,
                        tostring(leave_roomid), tostring(chat_ret and chat_ret.code),
                        tostring(chat_ret and chat_ret.error)))
                end
            end
            if not context.roomid then
                local update_user_attr = {}
                update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.ONLINE
                scripts.User.SetUserAttr(update_user_attr, true)
                if scripts.Friend and scripts.Friend.Online then
                    scripts.Friend.Online()
                end
            end
            moon.info("OnSystemAutoKick roomid", context.roomid, sync_msg.roomid, sync_msg.extra_reason)
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.IdleWarning then
        if not context.roomid or context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnRoomInfoSync stale IdleWarning uid:%d cur_room:%s sync_room:%s",
                context.uid, tostring(context.roomid), tostring(sync_msg.roomid)))
            return
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.GameStart then
        if context.roomid ~= sync_msg.roomid then
            moon.error("OnGameStart ERR uid roomid", context.uid, sync_msg.roomid)
            return
        end
        moon.info("OnGameStart uid roomid", context.uid, sync_msg.roomid)
        context.lock_item_role = 1
        local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
        local was_in_game = cur_attr and cur_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_GAME
        scripts.User.SetUserAttr(update_user_attr, true)
        if not was_in_game and scripts.Friend and scripts.Friend.InGame then
            scripts.Friend.InGame()
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.GameStartFailed then
        if context.roomid ~= sync_msg.roomid then
            moon.error("OnGameStartFailed ERR uid roomid", context.uid, sync_msg.roomid)
            return
        end
        moon.info("OnGameStartFailed uid roomid", context.uid, sync_msg.roomid)
        if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
            context.lock_item_role = 0
        end
        local target_state = context.roomid and UserAttrDef.ONLINE_STATE.IN_ROOM or UserAttrDef.ONLINE_STATE.ONLINE
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.is_online] = target_state
        scripts.User.SetUserAttr(update_user_attr, true)
        if context.roomid then
            if scripts.Friend and scripts.Friend.InRoom then scripts.Friend.InRoom() end
        else
            if scripts.Friend and scripts.Friend.Online then scripts.Friend.Online() end
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.GameEnd then
        if context.roomid ~= sync_msg.roomid then
            moon.error("OnGameEnd ERR uid roomid", context.uid, sync_msg.roomid)
            return
        end
        moon.info("OnGameEnd uid roomid", context.uid, sync_msg.roomid)
        if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
            context.lock_item_role = 0
        end
        local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
        if cur_attr and cur_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME then
            local target_state = context.roomid and UserAttrDef.ONLINE_STATE.IN_ROOM or UserAttrDef.ONLINE_STATE.ONLINE
            local update_user_attr = {}
            update_user_attr[ProtoEnum.UserAttrType.is_online] = target_state
            scripts.User.SetUserAttr(update_user_attr, true)
            if context.roomid then
                if scripts.Friend and scripts.Friend.InRoom then scripts.Friend.InRoom() end
            else
                if scripts.Friend and scripts.Friend.Online then scripts.Friend.Online() end
            end
        end
    elseif sync_msg.sync_type == RoomDef.SyncType.PlayerEarlyRetreat then
        if context.roomid ~= sync_msg.roomid then
            moon.error("OnPlayerEarlyRetreat ERR uid roomid", context.uid, sync_msg.roomid)
            return
        end
        moon.info("OnPlayerEarlyRetreat uid roomid", context.uid, sync_msg.roomid)
    end
    context.S2C(context.net_id, CmdCode["PBRoomSyncCmd"], sync_msg, 0)
end

function Room.PBApplyRoomReqCmd(req)
    if context.match_id then
        return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], {
            code = ErrorCode.PvpveAlreadyInQueue,
            error = "你已在 PVPVE 对局中",
        }, req.msg_context.stub_id)
    end
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], {
            code = ErrorCode.LockItemRole,
            error = "当前正在匹配或锁定中，不可申请房间",
        }, req.msg_context.stub_id)
    end
    if context.roomid and context.roomid > 0 then
        return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "你已在房间中",
            roomid = context.roomid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBApplyRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    --local user_data = scripts.UserModel.Get()
    local brief_data = scripts.User.GetUsrRoomBriefData()
    if not brief_data or table.size(brief_data) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "用户不存在",
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.ApplyToRoom", {
        msg = req.msg,
        apply_info = brief_data,
    })
    if err then
        return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBApplyRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.PBDealApplyRoomReqCmd(req)
    if not context.roomid then
        return context.S2C(context.net_id, CmdCode["PBDealApplyRoomRspCmd"], {
            code = ErrorCode.RoomNotCreated,
            error = "你还未创建房间",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBDealApplyRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.DealApply", {
        roomid = context.roomid,
        master_uid = context.uid,
        deal_uid = req.msg.deal_uid,
        deal_op = req.msg.deal_op
    })
    if err then
        return context.S2C(context.net_id, CmdCode["PBDealApplyRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBDealApplyRoomRspCmd"], {
        code = res.code,
        error = res.error or "",
        deal_uid = req.msg.deal_uid,
        deal_op = req.msg.deal_op
    }, req.msg_context.stub_id)
end

function Room.OnDealApplyRoomSync(sync_msg)
    if sync_msg and sync_msg.deal_op == 1 and sync_msg.roomid and sync_msg.roomid > 0 then
        if context.roomid and context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnDealApplyRoomSync stale uid:%d cur_room:%d sync_room:%s",
                context.uid, context.roomid, tostring(sync_msg.roomid)))
            return
        end
        local enter_seq = context.room_leave_seq or 0
        context.roomid = sync_msg.roomid
        moon.info("OnDealApplyRoomSync enter roomid", context.uid, context.roomid)
        on_entered_room_local(context.roomid)
        local left_during_sync = ((context.room_leave_seq or 0) > enter_seq)
            and (context.last_left_roomid == sync_msg.roomid)
        if left_during_sync or context.roomid ~= sync_msg.roomid then
            moon.warn(string.format("OnDealApplyRoomSync aborted after leave uid:%d sync_room:%s cur_room:%s",
                context.uid, tostring(sync_msg.roomid), tostring(context.roomid)))
            return
        end
    end
    context.S2C(context.net_id, CmdCode["PBDealApplyRoomSyncCmd"], sync_msg, 0)
end

function Room.PBEnterRoomReqCmd(req)
    if context.match_id then
        return context.S2C(context.net_id, CmdCode["PBEnterRoomRspCmd"], {
            code = ErrorCode.PvpveAlreadyInQueue,
            error = "你已在 PVPVE 对局中",
            uid = context.uid,
            roomid = context.roomid or 0,
        }, req.msg_context.stub_id)
    end
    if context.roomid and context.roomid > 0 then
        moon.error("PBEnterRoomReqCmd had room uid,roomid,req.msg.roomid", context.uid, context.roomid, req.msg.roomid)
        return context.S2C(context.net_id, CmdCode["PBEnterRoomRspCmd"], {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "你已在房间中",
            uid = context.uid,
            roomid = context.roomid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBEnterRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    ----local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local brief_data = scripts.User.GetUsrRoomBriefData()
    if not brief_data or table.size(brief_data) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBEnterRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "用户不存在",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local enter_seq = context.room_leave_seq or 0
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.EnterRoom", {
        msg = req.msg,
        mem_info = brief_data,
    })
    if err then
        moon.error(string.format("Roommgr.EnterRoom err:\n%s", json.pretty_encode(err)))
        return context.S2C(context.net_id, CmdCode["PBEnterRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if res.code == ErrorCode.None and res.roomid and res.roomid > 0 then
        local left_during_rpc = ((context.room_leave_seq or 0) > enter_seq)
            and (context.last_left_roomid == res.roomid)
        if not left_during_rpc then
            context.roomid = res.roomid
            on_entered_room_local(context.roomid)
        end
    end

    return context.S2C(context.net_id, CmdCode["PBEnterRoomRspCmd"], res, req.msg_context.stub_id)
end

-- function Room.OnMemberEnter(res)
--     moon.info("OnMemberEnter uid", context.uid, res.member_data.mem_info.uid)
--     --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
--     if res.member_data.mem_info.uid == context.uid then
--         context.roomid = res.roomid
--         moon.info("OnMemberEnter roomid", context.roomid, res.roomid)
--     end
--     context.S2C(context.net_id, CmdCode["PBEnterRoomSyncCmd"], res, 0)
-- end

function Room.PBExitRoomReqCmd(req)
    if not context.roomid then
        return context.S2C(context.net_id, CmdCode["PBExitRoomRspCmd"], {
            code = ErrorCode.RoomMemberNotFound,
            error = "你还未加入房间",
        }, req.msg_context.stub_id)
    end

    local leave_roomid = context.roomid
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.ExitRoom",
        { uid = context.uid, roomid = leave_roomid, is_force = false })
    if err then
        moon.error(string.format("Roommgr.ExitRoom err:\n%s", json.pretty_encode(err)))
        return context.S2C(context.net_id, CmdCode["PBExitRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if res.code == ErrorCode.None
        or res.code == ErrorCode.RoomNotFound
        or res.code == ErrorCode.RoomMemberNotFound then
        if context.roomid == leave_roomid then
            context.roomid = nil
            clear_room_sync_markers()
            mark_room_left(leave_roomid)
            if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                context.lock_item_role = 0
            end
        end
        -- 退出队伍频道
        if leave_roomid and leave_roomid > 0 then
            local chat_ret = ChatLogic.LeaveRoomChannel(leave_roomid, context.uid)
            if not chat_ret or chat_ret.code ~= ErrorCode.None then
                moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%s, code:%s, error:%s", context.uid,
                    tostring(leave_roomid), tostring(chat_ret and chat_ret.code),
                    tostring(chat_ret and chat_ret.error)))
            end
        end
        -- 同步退出房间状态
        if not context.roomid then
            local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
            if not cur_attr or cur_attr.is_online ~= UserAttrDef.ONLINE_STATE.ONLINE then
                local update_user_attr = {}
                update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.ONLINE
                scripts.User.SetUserAttr(update_user_attr, true)
                if scripts.Friend and scripts.Friend.Online then
                    scripts.Friend.Online()
                end
            end
        end
    end

    return context.S2C(context.net_id, CmdCode["PBExitRoomRspCmd"], {
        code = res.code,
        error = res.error or "",
        uid = req.msg.uid,
        roomid = req.msg.roomid
    }, req.msg_context.stub_id)
end

-- function Room.OnMemberExit(res)
--     --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
--     if res.uid == context.uid then
--         context.roomid = nil -- body
--     end
--     context.S2C(context.net_id, CmdCode["PBExitRoomSyncCmd"], res, 0)
-- end

function Room.PBKickRoomReqCmd(req)
    if not context.roomid then
        return context.S2C(context.net_id, CmdCode["PBKickRoomRspCmd"], {
            code = ErrorCode.RoomNotCreated,
            error = "你还未创建房间",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBKickRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    if context.uid == req.msg.kick_uid then
        return context.S2C(context.net_id, CmdCode["PBKickRoomRspCmd"], {
            code = ErrorCode.RoomPermissionDenied,
            error = "不能踢出自己",
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.KickMember", req.msg)
    if err then
        return context.S2C(context.net_id, CmdCode["PBKickRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBKickRoomRspCmd"], {
        code = res.code,
        error = res.error or "",
        self_uid = req.msg.self_uid,
        roomid = req.msg.roomid,
        kick_uid = req.msg.kick_uid
    }, req.msg_context.stub_id)
end

-- function Room.OnMemberKick(res)
--     if res.kick_uid == context.uid then
--         context.roomid = nil -- body
--     end
--     context.S2C(context.net_id, CmdCode["PBKickRoomSyncCmd"], res, 0)
-- end

function Room.PBInviteRoomReqCmd(req)
    if not context.roomid or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode["PBInviteRoomRspCmd"], {
            code = ErrorCode.RoomNotFound,
            error = "不在目标房间内",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBInviteRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.InviteMember", req.msg)
    if err then
        moon.error(string.format("Roommgr.InviteMember err:\n%s", json.pretty_encode(err)))
        return context.S2C(context.net_id, CmdCode["PBInviteRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    -- 检查req.msg传递
    return context.S2C(context.net_id, CmdCode["PBInviteRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.OnInviteRoomSync(res)
    local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    if context.match_id or (cur_attr and cur_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME) then
        moon.info(string.format("OnInviteRoomSync ignored in-game uid=%d roomid=%s",
            context.uid or 0, tostring(res and res.roomid)))
        return
    end
    context.S2C(context.net_id, CmdCode["PBInviteRoomSyncCmd"], res, 0)
end

function Room.PBDealInviteRoomReqCmd(req)
    if req.msg.deal_op == 1 and context.match_id then
        return context.S2C(context.net_id, CmdCode["PBDealInviteRoomRspCmd"], {
            code = ErrorCode.PvpveAlreadyInQueue,
            error = "你已在 PVPVE 对局中",
        }, req.msg_context.stub_id)
    end
    if req.msg.deal_op == 1 and context.roomid then
        return context.S2C(context.net_id, CmdCode["PBDealInviteRoomRspCmd"], {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "你已在房间中",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBDealInviteRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    local brief_data = scripts.User.GetUsrRoomBriefData()
    if not brief_data or table.size(brief_data) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBDealInviteRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "用户不存在",
        }, req.msg_context.stub_id)
    end
    local enter_seq = context.room_leave_seq or 0
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.DealInvite", {
        msg = req.msg,
        invite_info = brief_data,
    })
    if err then
        return context.S2C(context.net_id, CmdCode["PBDealInviteRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if req.msg.deal_op == 1 and res.code == ErrorCode.None and res.roomid and res.roomid > 0 then
        local left_during_rpc = ((context.room_leave_seq or 0) > enter_seq)
            and (context.last_left_roomid == res.roomid)
        if not left_during_rpc then
            context.roomid = res.roomid
            on_entered_room_local(context.roomid)
        end
    end

    return context.S2C(context.net_id, CmdCode["PBDealInviteRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.OnDealInviteRoomSync(res)
    context.S2C(context.net_id, CmdCode["PBDealInviteRoomSyncCmd"], res, 0)
end

function Room.PBReadyRoomReqCmd(req)
    if not context.roomid or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBReadyRoomRspCmd, {
            code = ErrorCode.RoomNotFound,
            error = "不在目标房间内"
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBReadyRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    -- PVPVE 房间点击准备(ready_op == 1)前校验穿戴装备品质与满耐久维修状态（非 5001 房间完全跳过）
    local is_pvpve_room = false
    if scripts.PvpveMatch and scripts.PvpveMatch.ValidateLocalLoadoutForRoom then
        local brief = clusterd.call(3999, "roommgr", "Roommgr.GetRoomModeBrief", req.msg.roomid)
        if brief and brief.found and brief.chapter == 5001 then
            is_pvpve_room = true
            if req.msg.ready_op == 1 then
                local ok_ld, err_code_ld, err_msg_ld = scripts.PvpveMatch.ValidateLocalLoadoutForRoom(brief.chapter, brief.difficulty)
                if not ok_ld then
                    return context.S2C(context.net_id, CmdCode.PBReadyRoomRspCmd, {
                        code = err_code_ld,
                        error = err_msg_ld,
                    }, req.msg_context.stub_id)
                end
            end
        end
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.UpdateReadyStatus", req.msg)
    if err then
        return context.S2C(context.net_id, CmdCode["PBReadyRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if res and res.code == ErrorCode.None and is_pvpve_room then
        context.pvpve_ready_room_id = (req.msg.ready_op == 1) and req.msg.roomid or nil
    end

    return context.S2C(context.net_id, CmdCode["PBReadyRoomRspCmd"], res, req.msg_context.stub_id)
end

function Room.OnReadyStatusUpdate(res)
    -- 更新准备状态并广播同步
    context.S2C(context.net_id, CmdCode["PBReadyRoomSyncCmd"], res, 0)
end

function Room.PBGetRoomInfoReqCmd(req)
    --
    if not context.roomid or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBGetRoomInfoRspCmd, {
            code = ErrorCode.RoomMemberNotFound,
            error = "不在目标房间内"
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.GetRoomInfo", req.msg)
    if err or not res then
        return context.S2C(context.net_id, CmdCode["PBGetRoomInfoRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if res.member_datas and res.member_datas[1] and res.member_datas[1].mem_info then
        if res.member_datas[1].mem_info.guild_id then
            moon.warn(string.format("Roommgr.GetRoomInfo guild_id:%d", res.member_datas[1].mem_info.guild_id))
        else
            moon.warn(string.format("Roommgr.GetRoomInfo not guild_id"))
        end
    end
    --print_r(res)
    --moon.info(string.format("Roommgr.GetRoomInfo res:\n%s", json.pretty_encode(res)))
    -- 返回查询结果
    return context.S2C(context.net_id, CmdCode["PBGetRoomInfoRspCmd"], res, req.msg_context.stub_id)
end

function Room.GameStartCheckCost(cost_data)
    moon.info(string.format("Room.GameStartCheckCost uid=%d cost_data:\n%s", context.uid, json.pretty_encode(cost_data)))
    -- 检查资源是否足够
    if cost_data and cost_data.cost_items and table.size(cost_data.cost_items) > 0 then
        local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_data.cost_items, {})
        if err_code_items ~= ErrorCode.None then
            moon.warn("Room.GameStartCheckCost check items not enough, err_code = ", err_code_items)
            return err_code_items
        end
    end
    if cost_data and cost_data.cost_coins and table.size(cost_data.cost_coins) > 0 then
        local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_data.cost_coins)
        if err_code_coins ~= ErrorCode.None then
            moon.warn("Room.GameStartCheckCost check coins not enough, err_code = ", err_code_coins)
            return err_code_coins
        end
    end

    return ErrorCode.None
end

function Room.GameStartCost(cost_data)
    moon.info(string.format("Room.GameStartCost uid=%d cost_data:\n%s", context.uid, json.pretty_encode(cost_data)))
    -- 扣除消耗
    local change_log = {}
    local err_code_del = ErrorCode.None
    if cost_data and cost_data.cost_items and table.size(cost_data.cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_data.cost_items, {}, change_log)
        if err_code_del ~= ErrorCode.None then
            moon.error("Room.GameStartCost del items failed, err_code = ", err_code_del)
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end
    if cost_data and cost_data.cost_coins and table.size(cost_data.cost_coins) > 0 then
        err_code_del = scripts.Bag.DealCoins(cost_data.cost_coins, change_log)
        if err_code_del ~= ErrorCode.None then
            moon.error("Room.GameStartCost deal coins failed, err_code = ", err_code_del)
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end

    if table.size(change_log) > 0 then
        scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GameStartCost)
    end
    return ErrorCode.None
end

function Room.PBStartGameRoomReqCmd(req)
    if not context.roomid or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.RoomNotFound,
            error = "不在目标房间内"
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    local front_res, front_err = clusterd.call(3999, "roommgr", "Roommgr.GetMasterAndChapter", req.msg.roomid)
    if front_err then
        moon.error(string.format("Roommgr.GetMasterAndChapter err:\n%s", json.pretty_encode(front_err)))
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    if front_res.code ~= ErrorCode.None then
        if front_res.error_uid then
            return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                code = front_res.code,
                error = front_res.error,
                -- 添加错误对应玩家id
                error_uid = front_res.error_uid,
            }, req.msg_context.stub_id)
        end
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = front_res.code,
            error = front_res.error,
        }, req.msg_context.stub_id)
    end
    if front_res.master_id ~= context.uid then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.RoomPermissionDenied,
            error = "你不是房主",
        }, req.msg_context.stub_id)
    end

    local game_chapter_cfg = GameCfg.GameChapter[front_res.conf_idx]
    if not game_chapter_cfg then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.ConfigError,
            error = "game chapter not found",
        }, req.msg_context.stub_id)
    end
    if RoomDef.GetModeIdFromChapterId(game_chapter_cfg.chapterid or 0) == RoomDef.GameMode.PVPVE_MODE then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "PVPVE 请通过匹配入口开局",
        }, req.msg_context.stub_id)
    end
    -- 计算消耗资源
    local all_cost_items = {}
    local all_cost_coins = {}
    if game_chapter_cfg.cost and table.size(game_chapter_cfg.cost) > 0 then
        ItemDefine.GetItemsFromCfg(game_chapter_cfg.cost, 1, true, all_cost_items, all_cost_coins)
    end

    -- 先检查所有人的消耗
    local success_uids = {}
    local mine_node = math.tointeger(moon.env("NODE"))
    local online_uids, call_err
    if front_res.mem_uids and table.size(front_res.mem_uids) > 1
        and table.size(all_cost_items) + table.size(all_cost_coins) > 0 then
        local query_uids = {}
        for _, uid in ipairs(front_res.mem_uids) do
            if uid ~= context.uid then
                table.insert(query_uids, uid)
            end
        end

        --查询在线用户列表
        online_uids, call_err = clusterd.call(3999, "usermgr", "Usermgr.getOnlineUsers", query_uids)
        if not online_uids then
            moon.error(call_err)
            return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                code = ErrorCode.ServerInternalError,
                error = "getOnlineUsers failed",
            }, req.msg_context.stub_id)
        end

        local fail_uid = 0
        for uid, info in pairs(online_uids) do
            local query_node, query_addr_user = info.nid, info.addr_user
            if query_node ~= 0 or query_addr_user ~= 0 then
                if mine_node == query_node then
                    local check_res, check_err = moon.call("lua", query_addr_user, "Room.GameStartCheckCost",
                        { cost_items = all_cost_items, cost_coins = all_cost_coins })
                    if check_res ~= ErrorCode.None then
                        fail_uid = uid
                        break
                    end
                    table.insert(success_uids, uid)
                else
                    local check_res, check_err = clusterd.call(query_node, query_addr_user, "Room.GameStartCheckCost",
                        { cost_items = all_cost_items, cost_coins = all_cost_coins })
                    if check_res ~= ErrorCode.None then
                        fail_uid = uid
                        break
                    end
                    table.insert(success_uids, uid)
                end
            else
                fail_uid = uid
                break
            end
        end
        if table.size(success_uids) < table.size(query_uids) then
            return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                code = ErrorCode.CoinNotEnough,
                error = "消耗模式灵币不足 uid=" .. fail_uid,
            }, req.msg_context.stub_id)
        end
    end
    local cost_code = Room.GameStartCheckCost({ cost_items = all_cost_items, cost_coins = all_cost_coins })
    if cost_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = cost_code,
            error = "消耗模式灵币不足 uid=" .. context.uid,
        }, req.msg_context.stub_id)
    end

    -- 先扣除模式门票
    -- local game_mode_cfgs = GameCfg.GameMode
    -- if not game_mode_cfgs or table.size(game_mode_cfgs) <= 0 then
    --     return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
    --         code = ErrorCode.ServerInternalError,
    --         error = "system error",
    --     }, req.msg_context.stub_id)
    -- end
    local bag_change_log = {}
    -- for _, game_mode_cfg in pairs(game_mode_cfgs) do
    --     if game_mode_cfg.begin_id <= front_res.chapter and game_mode_cfg.end_id >= front_res.chapter then

    
    --     end
    -- end
    local err_code_coins = ErrorCode.None
    local deducted_ticket_coins = nil
    if game_chapter_cfg.cost1 and table.size(game_chapter_cfg.cost1) > 0 then
        local mode_cost_items, mode_cost_coins = {}, {}
        ItemDefine.GetItemsFromCfg(game_chapter_cfg.cost1, 1, true, mode_cost_items, mode_cost_coins)
        err_code_coins = scripts.Bag.CheckCoinsEnough(mode_cost_coins)
        if err_code_coins == ErrorCode.None then
            if table.size(mode_cost_coins) > 0 then
                err_code_coins = scripts.Bag.DealCoins(mode_cost_coins, bag_change_log)
                if err_code_coins ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_change_log)
                    return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                        code = err_code_coins,
                        error = "消耗模式门票不足",
                    }, req.msg_context.stub_id)
                end
                deducted_ticket_coins = mode_cost_coins
            end
        end
    end

    if err_code_coins ~= ErrorCode.None
        and game_chapter_cfg.cost2 and table.size(game_chapter_cfg.cost2) > 0 then
        local mode_cost_items, mode_cost_coins = {}, {}
        ItemDefine.GetItemsFromCfg(game_chapter_cfg.cost2, 1, true, mode_cost_items, mode_cost_coins)
        err_code_coins = scripts.Bag.CheckCoinsEnough(mode_cost_coins)
        if err_code_coins ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                code = err_code_coins,
                error = "消耗模式门票不足",
            }, req.msg_context.stub_id)
        end
        if table.size(mode_cost_coins) > 0 then
            err_code_coins = scripts.Bag.DealCoins(mode_cost_coins, bag_change_log)
            if err_code_coins ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                    code = err_code_coins,
                    error = "消耗模式门票不足",
                }, req.msg_context.stub_id)
            end
            deducted_ticket_coins = mode_cost_coins
        end
    end

    -- 跨 yield 开局失败时按增量退还门票货币，避免 RollBackWithChange 覆盖等待期间到账的并发货币
    local function refund_ticket_coins()
        local coin_logs = bag_change_log[BagDef.BagType.Coins]
        bag_change_log[BagDef.BagType.Coins] = nil
        if table.size(bag_change_log) > 0 then
            scripts.Bag.RollBackWithChange(bag_change_log)
        end
        if not deducted_ticket_coins then
            return
        end
        local changed_coins = {}
        local need_sync = false
        for coin_id, coin in pairs(deducted_ticket_coins) do
            if coin and coin.coin_count and coin.coin_count < 0 then
                local old_snap = coin_logs and coin_logs[coin_id]
                local old_count = old_snap and old_snap.coin_count or nil
                local refund_coins = {
                    [coin_id] = {
                        coin_id = coin_id,
                        coin_count = -coin.coin_count,
                    }
                }
                local refund_err = scripts.Bag.DealCoins(refund_coins, {}, false)
                if refund_err ~= ErrorCode.None then
                    moon.error(string.format("Room.PBStartGameRoomReqCmd refund_ticket_coins err=%s coin_id=%s amount=%s",
                        tostring(refund_err), tostring(coin_id), tostring(-coin.coin_count)))
                else
                    local coinsdata = scripts.UserModel.GetCoinsData and scripts.UserModel.GetCoinsData()
                    local now_coin = coinsdata and coinsdata.coins and coinsdata.coins[coin_id]
                    if old_count ~= nil and now_coin and now_coin.coin_count ~= old_count then
                        changed_coins[coin_id] = now_coin
                        need_sync = true
                    end
                end
            end
        end
        deducted_ticket_coins = nil
        if need_sync then
            if scripts.Bag.SaveCoinsNow then
                scripts.Bag.SaveCoinsNow()
            end
            context.S2C(context.net_id, CmdCode["PBBagUpdateSyncCmd"], {
                change_reason = ItemDef.ChangeReason.GameStartCost,
                update_items = {},
                update_coins = changed_coins,
            }, 0)
        end
    end

    -- [精力] 门票模式: StartGame 前同步扣全员出战角色精力, 实扣结果随 req 传给 roommgr(存房间+传DS), 失败退还
    -- 语义: 足额扣10 → map[uid]=10; 不足扣至0 → map[uid]=实扣值(0~9); 非门票模式/异常 → 无条目(结算放行)
    local energy_paid_map = {}      -- uid -> 实扣精力值
    local energy_cost_records = {}  -- uid -> 实扣值(回滚用)
    local function refund_all_energy()
        if energy_cost_records[context.uid] then
            scripts.Role.RefundEnergyForGame(energy_cost_records[context.uid])
            energy_cost_records[context.uid] = nil
        end
        for uid, cost_e in pairs(energy_cost_records) do
            local info = online_uids and online_uids[uid]
            if info and info.nid ~= 0 and info.addr_user ~= 0 then
                if info.nid == mine_node then
                    moon.send("lua", info.addr_user, "Role.RefundEnergyForGame", cost_e)
                else
                    clusterd.send(info.nid, info.addr_user, "Role.RefundEnergyForGame", cost_e)
                end
            end
        end
        energy_cost_records = {}
    end
    if scripts.Role.GetEnergyCost(front_res.conf_idx) then
        -- 房主本地扣
        local ret = scripts.Role.CostEnergyForGame(front_res.conf_idx)
        if ret then
            energy_paid_map[context.uid] = ret.cost
            energy_cost_records[context.uid] = ret.cost
        end
        -- 队员跨节点扣(moon.call/clusterd.call 同步收结果)
        local mem_uids = front_res.mem_uids or {}
        if table.size(mem_uids) > 1 then
            if not online_uids then
                local query_uids = {}
                for _, uid in ipairs(mem_uids) do
                    if uid ~= context.uid then
                        table.insert(query_uids, uid)
                    end
                end
                online_uids, call_err = clusterd.call(3999, "usermgr", "Usermgr.getOnlineUsers", query_uids)
                if not online_uids then
                    moon.error(call_err)
                end
            end
            if online_uids then
                for _, uid in ipairs(mem_uids) do
                    if uid ~= context.uid then
                        local info = online_uids[uid]
                        if info and info.nid ~= 0 and info.addr_user ~= 0 then
                            local ret2
                            if info.nid == mine_node then
                                ret2 = moon.call("lua", info.addr_user, "Role.CostEnergyForGame", front_res.conf_idx)
                            else
                                ret2 = clusterd.call(info.nid, info.addr_user,
                                    "Role.CostEnergyForGame", front_res.conf_idx)
                            end
                            if ret2 then
                                energy_paid_map[uid] = ret2.cost
                                energy_cost_records[uid] = ret2.cost
                            end
                        end
                    end
                end
            end
        end
        req.msg.energy_paid_full = energy_paid_map
        moon.info(string.format("[energy] PBStartGameRoom pre-cost energy_paid=%s",
            json.encode(energy_paid_map)))
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.StartGame", req.msg)
    if err then
        refund_ticket_coins()
        refund_all_energy()
        moon.error(string.format("Roommgr.StartGame err:\n%s", json.pretty_encode(err)))
        if res and res.code == ErrorCode.RoomNotAllReady and res.error_uid then
            return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
                code = res.code,
                error = res.error,
                -- 添加未准备玩家id
                error_uid = res.error_uid,
            }, req.msg_context.stub_id)
        end
        return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    -- 门票(cost1/cost2)预扣结果: 成功落账 / 失败回滚+退还精力
    -- 注意: 灵币cost的扣款不依赖门票(bag_change_log), 主线低难度无门票但有灵币cost, 必须在成功后独立执行
    local start_ok = (not err) and (res.code == ErrorCode.None)
    if table.size(bag_change_log) > 0 then
        if not start_ok then
            refund_ticket_coins()
            refund_all_energy()
        else
            scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GameStartCost)
        end
    elseif not start_ok then
        refund_all_energy()
    end

    -- 扣除所有人的灵币消耗(cost): 开始成功才扣
    if start_ok and table.size(all_cost_items) + table.size(all_cost_coins) > 0 then
        for _, uid in ipairs(success_uids or {}) do
            local info = online_uids and online_uids[uid]
            if info and info.nid ~= 0 and info.addr_user ~= 0 then
                if mine_node == info.nid then
                    moon.send("lua", info.addr_user, "Room.GameStartCost",
                        { cost_items = all_cost_items, cost_coins = all_cost_coins })
                else
                    clusterd.send(info.nid, info.addr_user,
                        "Room.GameStartCost", { cost_items = all_cost_items, cost_coins = all_cost_coins })
                end
            end
        end
        Room.GameStartCost({ cost_items = all_cost_items, cost_coins = all_cost_coins })
    end

    return context.S2C(context.net_id, CmdCode.PBStartGameRoomRspCmd, res, req.msg_context.stub_id)
end

function Room.OnEnterDs(res, room_res)
    -- 加入DS广播
    moon.warn("OnEnterDs ", context.net_id, context.uid)
    local enter_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    if not (enter_attr and enter_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME) then
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_GAME
        scripts.User.SetUserAttr(update_user_attr, true)
        if scripts.Friend and scripts.Friend.InGame then
            scripts.Friend.InGame()
        end
    end
    context.S2C(context.net_id, CmdCode["PBEnterDsRoomSyncCmd"], res, 0)

    -- 快照本局开局时是否存在真实同宗队友（供结算时聚义堂组队协战与同宗组队差事 94 准确核验，避免中途队友先退房丢失）
    context.last_ds_has_guildmate = false
    local attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    local self_gid = (attr and attr.guild_id) or 0
    local check_roomid = (res and res.roomid) or context.roomid or 0
    if self_gid > 0 and check_roomid > 0 then
        local ok_ri, ri = pcall(clusterd.call, 3999, "roommgr", "Roommgr.GetRoomInfo", {
            uid = context.uid,
            roomid = check_roomid,
        })
        if ok_ri and ri and ri.member_datas then
            for _, md in pairs(ri.member_datas) do
                local muid = md and md.mem_info and md.mem_info.uid or 0
                if muid > 0 and muid ~= context.uid then
                    local mgid = (md.mem_info and md.mem_info.guild_id) or 0
                    if mgid <= 0 then
                        local ok_g, qgid = pcall(clusterd.call, 3999, "guildmgr", "GuildMgr.GetUserGuildId", muid)
                        mgid = (ok_g and tonumber(qgid)) or 0
                    end
                    if mgid == self_gid then
                        context.last_ds_has_guildmate = true
                        break
                    end
                end
            end
        end
    end

    -- 重新随机模式怪物词条
    if room_res and room_res.master_id == context.uid
        and room_res.chapter and room_res.difficulty then
        local mode_id = room_res.chapter * 100 + room_res.difficulty
        local tag_cfg = GameCfg.GameTagPool[mode_id]
        if tag_cfg then
            local tag_code, new_tags = scripts.Ghost.GetNewModeTags(tag_cfg)
            if tag_code == ErrorCode.None then
                scripts.Ghost.SetNewModeTags(mode_id, new_tags)
                scripts.Ghost.SaveGhostsNow()
            end
        end
    end
end

function Room.PBCheckReturnRoomReqCmd(req)
    if not req.msg.uid or req.msg.uid ~= context.uid then
        return context.S2C(context.net_id, CmdCode["PBCheckReturnRoomRspCmd"], {
            code = ErrorCode.ParamInvalid,
            error = "uid is nil",
        }, req.msg_context.stub_id)
    end

    local prev_roomid = context.roomid
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.ReturnRoom", req.msg)
    if err then
        return context.S2C(context.net_id, CmdCode["PBCheckReturnRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end
    -- 客户端已进入主城并主动发起 PBCheckReturnRoomReqCmd：先与 PVPVEMatchMgr 对齐队列/重连状态并按需触发重连
    if scripts.PvpveMatch and scripts.PvpveMatch.OnClientMainCityReady then
        scripts.PvpveMatch.OnClientMainCityReady()
    end

    if res.code == ErrorCode.None then
        if res.is_implicit then
            -- 隐式单排房绝不暴露给客户端 BP_NetTeam，避免加入幽灵语音房或显示假锁定房间
            if not context.match_id and not context.pvpve_in_queue and not context.pvpve_locked then
                clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", {
                    roomid = res.room_data.roomid,
                    reason = "implicit_orphan_cleanup",
                })
                if context.roomid == res.room_data.roomid or context.roomid == prev_roomid then
                    context.roomid = nil
                    context.pvpve_implicit_room = nil
                    clear_room_sync_markers()
                    context.lock_item_role = 0
                end
            else
                context.roomid = res.room_data.roomid
                context.pvpve_implicit_room = true
                context.room_meta_synced_id = context.roomid
                context.room_channel_synced_id = context.roomid
            end
            return context.S2C(context.net_id, CmdCode["PBCheckReturnRoomRspCmd"], {
                code = ErrorCode.RoomNotFound,
                error = "implicit pvpve room",
            }, req.msg_context.stub_id)
        end

        clear_room_sync_markers()
        context.roomid = res.room_data.roomid
        context.room_meta_synced_id = context.roomid
        context.room_channel_synced_id = context.roomid
        if res.room_data.state and (res.room_data.state == 1 or res.room_data.state == 2) then
            local is_pvpve_lobby = (RoomDef.GetModeIdFromChapterId(res.room_data.chapter or 0) == RoomDef.GameMode.PVPVE_MODE)
            if is_pvpve_lobby and (res.room_data.state == 1 or res.room_data.state == 2) and not context.match_id and not context.pvpve_in_queue and not context.pvpve_locked then
                context.lock_item_role = 0
            else
                context.lock_item_role = 1
            end
        else
            if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                context.lock_item_role = 0
            end
        end

        local records = scripts.Season.GetBattleRecord()
        clusterd.send(3999, "roommgr", "Roommgr.UpdatePlayerRecord", {
            roomid = context.roomid,
            uid = context.uid,
            records = records,
        })

        local mode_monster_tags = scripts.Ghost.GetNowModeTags()
        clusterd.send(3999, "roommgr", "Roommgr.UpdatePlayerModeTags", {
            roomid = context.roomid,
            uid = context.uid,
            mode_monster_tags = mode_monster_tags,
        })

        for _, member_data in pairs(res.member_datas) do
            if member_data.mem_info.uid == context.uid then
                member_data.mode_monster_tags = mode_monster_tags
                break
            end
        end

        -- 加入队伍频道（隐式单排房无聊天频道，跳过加入）
        if not res.is_implicit then
            local chat_ret = ChatLogic.JoinRoomChannel(context.roomid, context.uid)
            if chat_ret.code ~= ErrorCode.None then
                moon.error(string.format("JoinRoomChannel uid:%d, roomid:%d, code:%d, error:%s", context.uid,
                    context.roomid, chat_ret.code, chat_ret.error))
            end
        end
    elseif res.code == ErrorCode.RoomNotFound or res.code == ErrorCode.RoomMemberNotFound then
        -- 房间已解散或玩家已被移出时兜底清理残留 roomid 与锁定态（若异步让出期间已加入新房则不覆盖）
        if context.roomid == prev_roomid then
            context.roomid = nil
            clear_room_sync_markers()
            if not context.match_id and not context.pvpve_locked and not context.pvpve_in_queue then
                context.lock_item_role = 0
            end
        end
    end
    return context.S2C(context.net_id, CmdCode["PBCheckReturnRoomRspCmd"], res, req.msg_context.stub_id)
end

-- 纯 Lua 按位与运算
local function band(v1, v2)
    local result = 0
    local multiplier = 1
    for _ = 1, 32 do
        if (v1 % 2 == 1) and (v2 % 2 == 1) then
            result = result + multiplier
        end
        v1 = math.floor(v1 / 2)
        v2 = math.floor(v2 / 2)
        multiplier = multiplier * 2
    end
    return result
end
local function generate_battle_report_id(uid, timestamp)
    local ts_high = math.floor(timestamp * (2 ^ 32))
    local uid_low = band(uid, 0xFFFFFFFF)
    return ts_high + uid_low
end

function Room.GameSettle(settle_info)
    moon.info(string.format("Room.GameSettle settle_info:\n%s", json.pretty_encode(settle_info)))
    -- 游戏结算
    local mail_id_cfg = CommonCfgDef.getConf("DungeonAwardEmailId")
    if not mail_id_cfg then
        moon.error("CommonCfgDef.getConf err")
        return
    end

    local bag_change_log = {}
    -- if settle_info.booty_bag then
    --     -- 获取战利品
    --     local item_list = {}
    --     local booty_item_datas = {}
    --     for pos, itemdata in pairs(settle_info.booty_bag.items) do
    --         local item_id = itemdata.common_info.config_id
    --         if not item_list[item_id] then
    --             item_list[item_id] = {
    --                 id = item_id,
    --                 count = 0,
    --                 pos = 0,
    --             }
    --         end
    --         item_list[item_id].count = item_list[item_id].count + itemdata.common_info.item_count
    --         if itemdata.common_info.uniqid ~= 0 and itemdata.common_info.item_count > 1 then
    --             local uniqid = uuid.next()
    --             booty_item_datas[uniqid] = itemdata
    --         end
    --     end
    --     if table.size(item_list) > 0 then
    --         local stack_items, unstack_items, deal_coins = {}, {}, {}
    --         local ok = ItemDefine.GetItemDataFromIdCount(item_list, {}, stack_items, unstack_items, deal_coins)
    --         if not ok then
    --             moon.error(string.format("GameSettle GetItemDataFromIdCount err:\n%s", json.pretty_encode(item_list)))
    --             return
    --         end

    --         -- 使用ds发回的进行item_data替换
    --         if table.size(booty_item_datas) > 0 then
    --             for uniqid, booty_item_data in pairs(booty_item_datas) do
    --                 for _, item_data in pairs(unstack_items) do
    --                     if item_data.common_info.config_id == booty_item_data.common_info.config_id
    --                         and item_data.common_info.uniqid == 0 then
    --                         item_data.common_info.uniqid = uniqid
    --                         if item_data.special_info.durab_item then
    --                             item_data.special_info.durab_item = table.copy(booty_item_data.special_info.durab_item,
    --                                 true)
    --                         elseif item_data.special_info.diagrams_item then
    --                             item_data.special_info.diagrams_item = table.copy(
    --                                 booty_item_data.special_info.diagrams_item,
    --                                 true)
    --                         elseif item_data.special_info.magic_item then
    --                             item_data.special_info.magic_item = table.copy(booty_item_data.special_info.magic_item,
    --                                 true)
    --                         elseif item_data.special_info.antique_item then
    --                             item_data.special_info.antique_item = table.copy(
    --                                 booty_item_data.special_info.antique_item,
    --                                 true)
    --                         elseif item_data.special_info.space_ring then
    --                             item_data.special_info.space_ring = table.copy(booty_item_data.special_info.space_ring,
    --                                 true)
    --                         else
    --                             moon.error(string.format("GameSettle booty_bag item_data err:\n%s",
    --                                 json.pretty_encode(item_data)))
    --                         end
    --                     end
    --                 end
    --             end
    --         end

    --         -- 从item_list中去除unstack_items中的item
    --         for _, item_data in pairs(unstack_items) do
    --             item_list[item_data.common_info.config_id].count = item_list[item_data.common_info.config_id].count - 1
    --             if item_list[item_data.common_info.config_id].count == 0 then
    --                 item_list[item_data.common_info.config_id] = nil
    --             end
    --         end
    --         local bag_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, item_list, table.size(unstack_items))
    --         if bag_code ~= ErrorCode.None then
    --             -- 仓库已满 发送邮件
    --             local attach_items_simple = {}
    --             for item_id, item in pairs(item_list) do
    --                 local new_simple_item = ItemDef.newItemSimple()
    --                 new_simple_item.config_id = item_id
    --                 new_simple_item.item_count = item.count
    --                 attach_items_simple[item_id] = new_simple_item
    --             end
    --             -- local item_datas = {}
    --             -- for _, item_data in pairs(stack_items) do
    --             --     table.insert(item_datas, item_data)
    --             -- end
    --             -- for _, item_data in pairs(unstack_items) do
    --             --     table.insert(item_datas, item_data)
    --             -- end
    --             -- local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, {}, item_datas, {})
    --             -- local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, item_list, {}, {})
    --             local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, attach_items_simple, unstack_items, {})
    --             if not mail_ret then
    --                 -- moon.error(string.format("GameSettle RecvImmediateMail err:\n%s", json.pretty_encode(item_datas)))
    --                 moon.error(string.format("GameSettle RecvImmediateMail err:\n%s", json.pretty_encode(item_list)))
    --                 return
    --             end
    --         else
    --             -- 添加道具
    --             if table.size(stack_items) + table.size(unstack_items) > 0 then
    --                 bag_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
    --                 if bag_code ~= ErrorCode.None then
    --                     scripts.Bag.RollBackWithChange(bag_change_log)
    --                     moon.error(string.format("GameSettle AddItems stack_items err:\n%s",
    --                         json.pretty_encode(stack_items)))
    --                     moon.error(string.format("GameSettle AddItems unstack_items err:\n%s",
    --                         json.pretty_encode(unstack_items)))
    --                     return
    --                 end
    --             end
    --         end
    --     end
    -- end

    local is_pvpve_settle = (RoomDef.GetModeIdFromChapterId(settle_info.chapter_id or 0) == RoomDef.GameMode.PVPVE_MODE)
    local is_guild_boss_settle = (settle_info.chapter_id == 4001)
    local has_pvpve_safebox_items = is_pvpve_settle and settle_info.safebox_bag and settle_info.safebox_bag.items and table.size(settle_info.safebox_bag.items) > 0
    local mod_params = {}
    if settle_info.booty_items or settle_info.booty_use_items or settle_info.remain_items
        or (settle_info.out_uniq_items and table.size(settle_info.out_uniq_items) > 0)
        or has_pvpve_safebox_items then
        local item_list = {}
        local safebox_uniq_items = {}
        if settle_info.booty_items and table.size(settle_info.booty_items) > 0 then
            for item_id, item_count in pairs(settle_info.booty_items) do
                if not item_list[item_id] then
                    item_list[item_id] = {
                        id = item_id,
                        count = 0,
                        pos = 0,
                    }
                end
                item_list[item_id].count = item_list[item_id].count + item_count
            end
        end
        if has_pvpve_safebox_items then
            -- PVPVE: 乾坤匣物品出对局自动归入仓库（与战利品结算一致，满仓转邮件）
            for _, itemdata in pairs(settle_info.safebox_bag.items) do
                if itemdata and itemdata.common_info and (itemdata.common_info.config_id or 0) > 0 and (itemdata.common_info.item_count or 0) > 0 then
                    if (itemdata.common_info.uniqid or 0) > 0 then
                        table.insert(safebox_uniq_items, itemdata)
                    else
                        local item_id = itemdata.common_info.config_id
                        if not item_list[item_id] then
                            item_list[item_id] = {
                                id = item_id,
                                count = 0,
                                pos = 0,
                            }
                        end
                        item_list[item_id].count = item_list[item_id].count + itemdata.common_info.item_count
                        if itemdata.special_info and itemdata.special_info.durab_item and itemdata.special_info.durab_item.cur_durability ~= nil then
                            if not mod_params[item_id] then
                                mod_params[item_id] = {}
                            end
                            for _ = 1, itemdata.common_info.item_count do
                                table.insert(mod_params[item_id], { cur_durability = itemdata.special_info.durab_item.cur_durability })
                            end
                        end
                    end
                end
            end
        end
        if settle_info.booty_use_items and table.size(settle_info.booty_use_items) > 0 then
            for _, item_info in pairs(settle_info.booty_use_items) do
                if not item_list[item_info.config_id] then
                    item_list[item_info.config_id] = {
                        id = item_info.config_id,
                        count = 0,
                        pos = 0,
                    }
                end
                item_list[item_info.config_id].count = item_list[item_info.config_id].count + item_info.item_count
                if not mod_params[item_info.config_id] then
                    mod_params[item_info.config_id] = {}
                end
                for i = 1, item_info.item_count do
                    table.insert(mod_params[item_info.config_id], {
                        cur_durability = item_info.cur_durability,
                    })
                end
            end
        end

        local stack_items, unstack_items, deal_coins = {}, {}, {}
        if table.size(item_list) > 0 then
            local ok = ItemDefine.GetItemDataFromIdCount(item_list, {}, stack_items, unstack_items, deal_coins,
                mod_params)
            if not ok then
                moon.error(string.format("GameSettle GetItemDataFromIdCount err:\n%s", json.pretty_encode(item_list)))
                if not is_pvpve_settle then
                    return
                end
                item_list = {}
            end

            -- 从item_list中去除unstack_items中的item
            for _, item_data in pairs(unstack_items) do
                local cur_config_id = item_data.common_info.config_id
                if item_list[cur_config_id] then
                    item_list[cur_config_id].count = item_list[cur_config_id].count - item_data.common_info.item_count
                    if item_list[cur_config_id].count <= 0 then
                        item_list[cur_config_id] = nil
                    end
                end
            end
        end

        if settle_info.out_uniq_items and table.size(settle_info.out_uniq_items) > 0 then
            for _, itemdata in pairs(settle_info.out_uniq_items) do
                local itype = ItemDefine.GetItemType(itemdata.common_info.config_id)
                local item_type = 0
                local item_cfg = GameCfg.Item[itemdata.common_info.config_id] or GameCfg.UniqueItem[itemdata.common_info.config_id]
                if item_cfg then
                    item_type = item_cfg.type1 or 0
                end
                local after_check_itemdata = ItemDef.newItemDataFromData(itemdata, itype, item_type)
                -- PVPVE B6: 仅将敌方玩家局外带入的唯一物（extra_param > 0 且 != 自身 UID）转为绑定；局内新产出(0)与自身带入物保持原交易态
                if is_pvpve_settle and after_check_itemdata and after_check_itemdata.common_info then
                    local src_owner_uid = tonumber(itemdata.extra_param) or 0
                    if src_owner_uid > 0 and src_owner_uid ~= context.uid then
                        after_check_itemdata.common_info.trade_cnt = 0
                    end
                end
                table.insert(unstack_items, after_check_itemdata)
            end
        end
        if #safebox_uniq_items > 0 then
            for _, itemdata in pairs(safebox_uniq_items) do
                local itype = ItemDefine.GetItemType(itemdata.common_info.config_id)
                local item_type = 0
                local item_cfg = GameCfg.Item[itemdata.common_info.config_id] or GameCfg.UniqueItem[itemdata.common_info.config_id]
                if item_cfg then
                    item_type = item_cfg.type1 or 0
                end
                local after_check_itemdata = ItemDef.newItemDataFromData(itemdata, itype, item_type)
                if is_pvpve_settle and after_check_itemdata and after_check_itemdata.common_info then
                    local src_owner_uid = tonumber(itemdata.extra_param) or 0
                    if src_owner_uid > 0 and src_owner_uid ~= context.uid then
                        after_check_itemdata.common_info.trade_cnt = 0
                    end
                end
                table.insert(unstack_items, after_check_itemdata)
            end
        end

        local bag_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, item_list, table.size(unstack_items))
        if bag_code ~= ErrorCode.None then
            -- 仓库已满 发送邮件
            local attach_items_simple = {}
            for item_id, item in pairs(item_list) do
                local new_simple_item = ItemDef.newItemSimple()
                new_simple_item.config_id = item_id
                new_simple_item.item_count = item.count
                attach_items_simple[item_id] = new_simple_item
            end
            local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, attach_items_simple, unstack_items, {})
            if not mail_ret then
                moon.error(string.format("GameSettle RecvImmediateMail err:\n%s", json.pretty_encode(item_list)))
                if not is_pvpve_settle then
                    return
                end
            end
        else
            -- 添加道具
            if table.size(stack_items) + table.size(unstack_items) > 0 then
                bag_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
                if bag_code ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_change_log)
                    moon.error(string.format("GameSettle AddItems stack_items err:\n%s",
                        json.pretty_encode(stack_items)))
                    moon.error(string.format("GameSettle AddItems unstack_items err:\n%s",
                        json.pretty_encode(unstack_items)))
                    if not is_pvpve_settle then
                        return
                    end
                    -- PVPVE fallback: never skip wipe/durability/grade penalty on warehouse error, and include stackable booty/SafeBox items!
                    local fallback_simple = {}
                    for item_id, item in pairs(item_list) do
                        local new_simple_item = ItemDef.newItemSimple()
                        new_simple_item.config_id = item_id
                        new_simple_item.item_count = item.count
                        fallback_simple[item_id] = new_simple_item
                    end
                    local fallback_mail = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, fallback_simple, unstack_items, {})
                    if not fallback_mail then
                        moon.error(string.format("GameSettle PVPVE fallback mail err uid=%d", context.uid))
                    end
                    bag_change_log = {}
                elseif is_pvpve_settle and table.size(bag_change_log) > 0 then
                    -- PVPVE: 立即落盘仓库战利品与乾坤匣入库，防止后续 DealCoins/Consume/Tool 同步失败时误回滚已发战利品并清空乾坤匣
                    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.BattleSettle)
                    bag_change_log = {}
                end
            end
        end
    end

    if settle_info.booty_coins then
        local ret_code = scripts.Bag.DealCoins(settle_info.booty_coins, bag_change_log)
        if ret_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("GameSettle DealCoins err:\n%s", json.pretty_encode(settle_info.booty_coins)))
            if not is_pvpve_settle then
                return
            end
            bag_change_log = {}
        end
    end

    if settle_info.consume_bag then
        -- 同步消耗品背包
        local sync_baginfo = {
            capacity = 0,
            items = {}
        }
        local capacitys = scripts.Bag.GetBagCapacity({ BagDef.BagType.Consume })
        if capacitys and capacitys[BagDef.BagType.Consume] then
            sync_baginfo.capacity = capacitys[BagDef.BagType.Consume]
        end
        for pos, itemdata in pairs(settle_info.consume_bag.items or {}) do
            if itemdata and itemdata.common_info and itemdata.common_info.config_id then
                local itype = ItemDefine.GetItemType(itemdata.common_info.config_id)
                local item_type = 0
                local item_cfg = GameCfg.Item[itemdata.common_info.config_id] or GameCfg.UniqueItem[itemdata.common_info.config_id]
                if item_cfg then
                    item_type = item_cfg.type1 or 0
                end
                sync_baginfo.items[pos] = ItemDef.newItemDataFromData(itemdata, itype, item_type)
            end
        end

        local errcode = scripts.Bag.SyncBagInfo(BagDef.BagType.Consume, sync_baginfo, bag_change_log)
        if errcode ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("GameSettle SyncBagInfo err:\n%s", json.pretty_encode(sync_baginfo)))
            if not is_pvpve_settle then
                return
            end
            bag_change_log = {}
        end
    end

    if settle_info.tool_bag then
        -- 同步工具品背包
        local sync_baginfo = {
            capacity = 0,
            items = {}
        }
        local capacitys = scripts.Bag.GetBagCapacity({ BagDef.BagType.Tool })
        if capacitys and capacitys[BagDef.BagType.Tool] then
            sync_baginfo.capacity = capacitys[BagDef.BagType.Tool]
        end
        for pos, itemdata in pairs(settle_info.tool_bag.items or {}) do
            if itemdata and itemdata.common_info and itemdata.common_info.config_id then
                local itype = ItemDefine.GetItemType(itemdata.common_info.config_id)
                local item_type = 0
                local item_cfg = GameCfg.Item[itemdata.common_info.config_id] or GameCfg.UniqueItem[itemdata.common_info.config_id]
                if item_cfg then
                    item_type = item_cfg.type1 or 0
                end
                sync_baginfo.items[pos] = ItemDef.newItemDataFromData(itemdata, itype, item_type)
            end
        end

        local errcode = scripts.Bag.SyncBagInfo(BagDef.BagType.Tool, sync_baginfo, bag_change_log)
        if errcode ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("GameSettle SyncBagInfo err:\n%s", json.pretty_encode(sync_baginfo)))
            if not is_pvpve_settle then
                return
            end
            bag_change_log = {}
        end
    end

    -- PVPVE: 乾坤匣物品已随结算并入仓库/邮件，清空局外匣内残留（防双倍刷物）
    if is_pvpve_settle and scripts.PvpveMatch and scripts.PvpveMatch.ClearSafeBoxBagAfterSettle then
        scripts.PvpveMatch.ClearSafeBoxBagAfterSettle()
    end

    if table.size(bag_change_log) > 0 then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.BattleSettle)
    end

    if not is_guild_boss_settle and settle_info.account_experience and settle_info.account_experience > 0 then
        -- 增加账户经验（宗门鬼王 4001 免票不限次，经验/奖励独立走 OnGuildBossSettle，不重复刷常规经验）
        scripts.User.AddAccountExp(settle_info.account_experience)
    end

    local cur_role_id = 0
    if not is_guild_boss_settle and settle_info.game_role_change and table.size(settle_info.game_role_change) > 0 then
        local change_roles = {}
        local change_image_ids = {}
        for _, role_change in pairs(settle_info.game_role_change) do
            cur_role_id = role_change.roleid
            if role_change.roleid and role_change.roleid > 0 then
                -- 增加角色经验
                if role_change.add_role_exp and role_change.add_role_exp > 0 then
                    local err, new_exp = scripts.Role.GameAddExp(role_change.roleid, role_change.add_role_exp)
                    if err == ErrorCode.None then
                        change_roles[role_change.roleid] = "UpLv"
                    end
                end

                -- 修改装备耐久度
                -- [装备分页] 经SetEquipDurabilityByUniqid: 身上找不到会扫非激活方案
                -- (局结束解锁切页后, 异步结算到达时装备可能已搬进方案)
                local role_info = scripts.Role.GetRoleInfo(role_change.roleid)
                local durability_fields = {
                    role_change.magic_item_durability,
                    role_change.digrams_cards_durability,
                    role_change.space_ring_durability,
                    role_change.ghost_relic_durability,
                }
                for _, durability_map in pairs(durability_fields) do
                    if role_info and durability_map and table.size(durability_map) > 0 then
                        for uniqid, cur_durability in pairs(durability_map) do
                            if scripts.Role.SetEquipDurabilityByUniqid(role_info, uniqid, cur_durability) then
                                if not change_roles[role_change.roleid] then
                                    change_roles[role_change.roleid] = "ModCurDurability"
                                end
                            end
                        end
                    end
                end

                -- 增加装备经验
                if role_info and role_change.magic_item_exp
                    and table.size(role_change.magic_item_exp) > 0 then
                    for config_id, add_exp in pairs(role_change.magic_item_exp) do
                        if add_exp > 0 and scripts.ItemImage.UpExp(config_id, add_exp) == ErrorCode.None then
                            table.insert(change_image_ids, config_id)
                        end
                    end
                end
                if role_info and role_change.digrams_cards_exp
                    and table.size(role_change.digrams_cards_exp) > 0 then
                    for config_id, add_exp in pairs(role_change.digrams_cards_exp) do
                        if add_exp > 0 and scripts.ItemImage.UpExp(config_id, add_exp) == ErrorCode.None then
                            table.insert(change_image_ids, config_id)
                        end
                    end
                end
                if role_info and role_change.space_ring_exp
                    and table.size(role_change.space_ring_exp) > 0 then
                    for config_id, add_exp in pairs(role_change.space_ring_exp) do
                        if add_exp > 0 and scripts.ItemImage.UpExp(config_id, add_exp) == ErrorCode.None then
                            table.insert(change_image_ids, config_id)
                        end
                    end
                end
                if role_info and role_change.ghost_relic_exp
                    and table.size(role_change.ghost_relic_exp) > 0 then
                    for config_id, add_exp in pairs(role_change.ghost_relic_exp) do
                        if add_exp > 0 and scripts.ItemImage.UpExp(config_id, add_exp) == ErrorCode.None then
                            table.insert(change_image_ids, config_id)
                        end
                    end
                end
            end
        end
        if table.size(change_roles) > 0 then
            scripts.Role.SaveAndLog(change_roles)
        end
        if table.size(change_image_ids) > 0 then
            scripts.ItemImage.SaveAndSync(change_image_ids)
        end
    end

    if is_pvpve_settle then
        -- PVPVE 独立段位与 6 榜结算（完全隔离 PVE 段位/摸金榜）
        local delta_score, new_score = scripts.Grade.ChangePvpveScore(settle_info)
        if scripts.Rank and scripts.Rank.OnPvpveSettle then
            scripts.Rank.OnPvpveSettle(settle_info, delta_score, new_score)
        end
    elseif not is_guild_boss_settle and settle_info.grade_id and settle_info.change_score then
        -- 变更段位积分（宗门鬼王 4001 免票不限次，不混入常规 PVE 段位分）
        scripts.Grade.ChangeScore(settle_info.change_score)
    end

    -- [精力] 宝箱是否发放由 DS 按开局注入的实扣结果(PBDsCreateData.energy_paid_full)判定, 服务器不再介入
    if not is_guild_boss_settle and settle_info.reward_boxs and table.size(settle_info.reward_boxs) > 0 then
        -- 按照宝箱处理
        for _, item_simple in pairs(settle_info.reward_boxs) do
            moon.info(string.format("GameSettle AddTreasure uid=%d config_id=%d item_count=%d", context.uid,
                item_simple.config_id, item_simple.item_count))
            scripts.Shop.AddTreasure(item_simple.config_id, item_simple.item_count)
        end

        -- local box_list = {}
        -- for _, item_simple in pairs(settle_info.reward_boxs) do
        --     local item_id = item_simple.config_id
        --     if not box_list[item_id] then
        --         box_list[item_id] = {
        --             id = item_id,
        --             count = 0,
        --             pos = 0,
        --         }
        --     end
        --     box_list[item_id].count = box_list[item_id].count + item_simple.item_count
        -- end
        -- if table.size(box_list) > 0 then
        --     local stack_items, unstack_items, deal_coins = {}, {}, {}
        --     local ok = ItemDefine.GetItemDataFromIdCount(box_list, {}, stack_items, unstack_items, deal_coins)
        --     if not ok then
        --         moon.error(string.format("GameSettle GetItemDataFromIdCount err:\n%s", json.pretty_encode(box_list)))
        --         return
        --     end

        --     local bag_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, box_list, 0)
        --     if bag_code ~= ErrorCode.None then
        --         -- 仓库已满 发送邮件
        --         local item_datas = {}
        --         for _, item_data in pairs(stack_items) do
        --             table.insert(item_datas, item_data)
        --         end
        --         for _, item_data in pairs(unstack_items) do
        --             table.insert(item_datas, item_data)
        --         end
        --         local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, {}, item_datas, {})
        --         if not mail_ret then
        --             moon.error(string.format("GameSettle RecvImmediateMail err:\n%s", json.pretty_encode(item_datas)))
        --             return
        --         end
        --     else
        --         -- 添加道具
        --         if table.size(stack_items) + table.size(unstack_items) > 0 then
        --             bag_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
        --             if bag_code ~= ErrorCode.None then
        --                 scripts.Bag.RollBackWithChange(bag_change_log)
        --                 moon.error(string.format("GameSettle AddItems stack_items err:\n%s",
        --                     json.pretty_encode(stack_items)))
        --                 moon.error(string.format("GameSettle AddItems unstack_items err:\n%s",
        --                     json.pretty_encode(unstack_items)))
        --                 return
        --             end
        --         end
        --     end
        -- end
    end

    -- 记录到赛季数据
    local complete_num = 0
    if settle_info.is_complete and settle_info.is_complete == 1 then
        complete_num = 1
    end
    local battle_type = settle_info.chapter_id * 1000 + settle_info.difficulty
    local kill_monster_cnt = 0
    for _, kill_monster in pairs(settle_info.kill_monsters or {}) do
        kill_monster_cnt = kill_monster_cnt + kill_monster.kill_cnt
    end
    local now_time = moon.time()
    local end_ts = (settle_info.end_game_ts and settle_info.end_game_ts > 0) and settle_info.end_game_ts or now_time
    local safe_game_ts = 0
    if settle_info.start_game_ts and settle_info.start_game_ts > 0 then
        local delta_ts = end_ts - settle_info.start_game_ts
        if delta_ts > 0 and delta_ts < 1000000 then
            safe_game_ts = delta_ts
        end
    end
    scripts.Season.AddBattleNum(battle_type, 1, complete_num, settle_info.booty_value,
        safe_game_ts, kill_monster_cnt, settle_info.chapter_id,
        settle_info.difficulty)

    -- 结算埋点统一收集: 循环与单发均攒入 condition_list, 最后一次性 TriggerConditionList 同步
    local condition_list = {}
    local function add_condition(cond_id, params, change_cnt)
        table.insert(condition_list, { cond_id = cond_id, params = params, change_cnt = change_cnt })
    end

    if settle_info.game_missions and table.size(settle_info.game_missions) > 0 then
        -- 局内完成任务
        local single_task_total = 0
        for mission_id, complete_cnt in pairs(settle_info.game_missions) do
            add_condition(MissionDef.EConditionIds.IN_TASK_CNT, { mission_id }, complete_cnt)
            if complete_cnt and complete_cnt > 0 then
                single_task_total = single_task_total + complete_cnt
            end
        end
        if single_task_total > 0 then
            -- 单局完成局内任务数量(最高值型): 先按总数{0}上报, 再按具体mission_id上报, 避免逐条覆盖
            add_condition(MissionDef.EConditionIds.SINGLE_IN_TASK_CNT, { 0 }, single_task_total)
            for mission_id, complete_cnt in pairs(settle_info.game_missions) do
                if complete_cnt and complete_cnt > 0 then
                    add_condition(MissionDef.EConditionIds.SINGLE_IN_TASK_CNT, { mission_id }, complete_cnt)
                end
            end
        end
    end

    if settle_info.kill_monsters and table.size(settle_info.kill_monsters) > 0 then
        -- 击杀怪物
        local single_kill_total = 0
        local single_kill_by_type = {}
        local single_kill_by_id = {}
        local single_kill_by_type_id = {}
        for _, kill_monster in pairs(settle_info.kill_monsters) do
            local m_type = kill_monster.monster_type or 0
            local m_id = kill_monster.monster_id or 0
            local m_cnt = kill_monster.kill_cnt or 0
            add_condition(MissionDef.EConditionIds.KILL_MONSTER_CNT,
                { m_type, m_id }, m_cnt)
            -- 组队击杀怪物数量(仅队伍人数>=2统计)
            if settle_info.is_team and settle_info.is_team == 1 then
                add_condition(MissionDef.EConditionIds.TEAM_KILL_MONSTER_CNT,
                    { m_type, m_id }, m_cnt)
            end
            if m_cnt > 0 then
                single_kill_total = single_kill_total + m_cnt
                if m_type > 0 then
                    single_kill_by_type[m_type] = (single_kill_by_type[m_type] or 0) + m_cnt
                end
                if m_id > 0 then
                    single_kill_by_id[m_id] = (single_kill_by_id[m_id] or 0) + m_cnt
                end
                if m_type > 0 and m_id > 0 then
                    if not single_kill_by_type_id[m_type] then
                        single_kill_by_type_id[m_type] = {}
                    end
                    single_kill_by_type_id[m_type][m_id] = (single_kill_by_type_id[m_type][m_id] or 0) + m_cnt
                end
            end
        end
        if single_kill_total > 0 then
            -- 单局击杀怪物数量(最高值型): 按 {0,0} / {type,0} / {0,id} / {type,id} 汇总后由粗到细上报, 避免逐怪覆盖
            add_condition(MissionDef.EConditionIds.SINGLE_KILL_MONSTER_CNT, { 0, 0 }, single_kill_total)
            for m_type, cnt in pairs(single_kill_by_type) do
                add_condition(MissionDef.EConditionIds.SINGLE_KILL_MONSTER_CNT, { m_type, 0 }, cnt)
            end
            for m_id, cnt in pairs(single_kill_by_id) do
                add_condition(MissionDef.EConditionIds.SINGLE_KILL_MONSTER_CNT, { 0, m_id }, cnt)
            end
            for m_type, id_map in pairs(single_kill_by_type_id) do
                for m_id, cnt in pairs(id_map) do
                    add_condition(MissionDef.EConditionIds.SINGLE_KILL_MONSTER_CNT, { m_type, m_id }, cnt)
                end
            end
        end
    end

    if settle_info.chapter_id and settle_info.difficulty and settle_info.is_complete == 1 and not is_pvpve_settle then
        -- 周天轮转(门票流转)活动: 通关成功累计活动积分(内部按当周活动/主线章节池/难度分值过滤)
        scripts.WeekRotation.OnSettleSuccess(settle_info.chapter_id, settle_info.difficulty)

        -- 完成章节难度
        add_condition(MissionDef.EConditionIds.BATTLE_CHAPTER_CNT,
            { settle_info.chapter_id, settle_info.difficulty }, 1)

        -- 组队完成章节难度次数(以结算成功为准, 仅队伍人数>=2统计)
        if settle_info.is_team and settle_info.is_team == 1 then
            add_condition(MissionDef.EConditionIds.TEAM_BATTLE_CHAPTER_CNT,
                { settle_info.chapter_id, settle_info.difficulty }, 1)
        end

        -- 检查是否为主线章节
        -- 用时口径: DS回传的结算时刻(局内精确用时, 不含DS上报链路延迟); 缺失或<=0时兜底服务端当前时刻
        local is_ghost_king_eligible = settle_info.chapter_id >= 2001 and settle_info.chapter_id <= 3000
            and settle_info.difficulty >= 5
            and settle_info.ghost_king_kills and table.size(settle_info.ghost_king_kills) > 0
            and settle_info.mode_tags and table.size(settle_info.mode_tags) > 0
        if is_ghost_king_eligible then
            local clear_time = safe_game_ts
            -- (主线榜/封塔榜旧榜上报已删除: 旧14榜下线)
            -- 鬼王竞速榜(新): 地狱难度(5,含)及以上+带词条通关才计入, 服务端权威口径(难度6+随DS回传自动支持)
            -- 鬼王ID来自 DS 结算的 ghost_king_kills; 词条来自 mode_tags(DS带回开局实际生效的词条, 未开词条为空)
            if clear_time > 0 then
                local warn_clear_sec = tonumber(serverconf.WARN_GHOST_KING_CLEAR_SECONDS) or 60
                local min_rank_sec = tonumber(serverconf.MIN_GHOST_KING_RANK_SECONDS) or 15
                if clear_time < warn_clear_sec then
                    moon.warn(string.format(
                        "[AntiCheat][SettleAnomaly] fast_ghost_king_clear uid=%s chapter=%s diff=%s clear_time=%s dmg=%s booty=%s kills=%s",
                        tostring(context.uid), tostring(settle_info.chapter_id), tostring(settle_info.difficulty),
                        tostring(clear_time), tostring(settle_info.damage_value), tostring(settle_info.booty_value),
                        json.encode(settle_info.ghost_king_kills)))
                end
                if clear_time >= min_rank_sec then
                    scripts.Rank.OnGhostKingSettle(settle_info.chapter_id, clear_time,
                        settle_info.ghost_king_kills, settle_info.mode_tags, settle_info.difficulty)
                else
                    moon.warn(string.format(
                        "[AntiCheat][SettleBlocked] skip_rank_ghost_king uid=%s clear_time=%s min_rank_sec=%s",
                        tostring(context.uid), tostring(clear_time), tostring(min_rank_sec)))
                end
            else
                moon.warn(string.format(
                    "[AntiCheat][SettleBlocked] invalid_ghost_king_clear_time uid=%s start_ts=%s end_ts=%s",
                    tostring(context.uid), tostring(settle_info.start_game_ts), tostring(settle_info.end_game_ts)))
            end
        end
    end

    if settle_info.battle_god_ids and table.size(settle_info.battle_god_ids) > 0 then
        -- 参战神明
        for _, god_id in pairs(settle_info.battle_god_ids) do
            add_condition(MissionDef.EConditionIds.GOD_ENTER_BATTLE_CNT, { god_id }, 1)
        end
    end

    if not is_pvpve_settle and settle_info.booty_value and settle_info.booty_value > 0
        and settle_info.chapter_id and settle_info.difficulty then
        -- 增加战利品价值
        add_condition(MissionDef.EConditionIds.GET_BOOTY_VALUE_CNT,
            { settle_info.chapter_id, settle_info.difficulty }, settle_info.booty_value)
        -- 单局从X章节Y难度带出Z价值战利品(覆盖型,取单局值)
        add_condition(MissionDef.EConditionIds.SINGLE_BOOTY_VALUE_CNT,
            { settle_info.chapter_id, settle_info.difficulty }, settle_info.booty_value)
    end

    -- 摸金榜(新): 成功带出(通关或撤离成功)的战利品估值累加, 死亡/撤退失败不计（PVPVE 独立走 1101/1102）
    if not is_pvpve_settle and settle_info.booty_value and settle_info.booty_value > 0
        and ((settle_info.is_complete and settle_info.is_complete == 1)
            or (settle_info.is_retreat and settle_info.is_retreat == 1)) then
        scripts.Rank.OnBootyExtracted(settle_info.booty_value)
    end

    -- 对局完成次数
    add_condition(MissionDef.EConditionIds.BATTLE_FINISH_CNT, {}, 1)

    if settle_info.is_retreat and settle_info.is_retreat == 1 then
        -- 成功撤离次数
        add_condition(MissionDef.EConditionIds.SUCCESS_LEAVE_CNT, {}, 1)

        -- 组队成功撤离次数(仅队伍人数>=2统计)
        if settle_info.is_team and settle_info.is_team == 1 then
            add_condition(MissionDef.EConditionIds.TEAM_SUCCESS_LEAVE_CNT, {}, 1)
        end
    end

    if (not settle_info.is_complete or settle_info.is_complete == 0)
        and (not settle_info.is_retreat or settle_info.is_retreat == 0) then
        -- 累计失败次数(非通关且非撤离的对局计1次)
        add_condition(MissionDef.EConditionIds.TOTAL_FAIL_CNT, {}, 1)
    end

    -- 完美通关次数：主线模式击杀鬼王并完成结算，没有失败也没有撤离计1次（限定主线模式+击杀鬼王）
    if settle_info.chapter_id and settle_info.chapter_id >= MIN_MAINLINE_CHAPTERID
        and settle_info.chapter_id <= MAX_MAINLINE_CHAPTERID
        and settle_info.kill_ghost_king and settle_info.kill_ghost_king == 1
        and settle_info.is_complete and settle_info.is_complete == 1
        and (not settle_info.is_retreat or settle_info.is_retreat == 0) then
        add_condition(MissionDef.EConditionIds.PERFECT_CLEAR_CNT, {}, 1)
    end

    if settle_info.main_task_complete and settle_info.main_task_complete == 1 then
        -- 累计完成主线任务次数（结算时该局完成主线计1次）
        add_condition(MissionDef.EConditionIds.MAIN_TASK_COMPLETE_CNT, {}, 1)
    end

    if settle_info.sub_task_cnt and settle_info.sub_task_cnt > 0 then
        -- 累计完成支线任务次数（结算时累加该局支线任务完成数量）
        add_condition(MissionDef.EConditionIds.SUB_TASK_COMPLETE_CNT, {}, settle_info.sub_task_cnt)
    end

    if not is_pvpve_settle and settle_info.chapter_id and settle_info.kill_monsters and table.size(settle_info.kill_monsters) > 0 then
        -- 通关X章节并击杀Y类型Z怪物次数
        for _, kill_monster in pairs(settle_info.kill_monsters) do
            add_condition(MissionDef.EConditionIds.CLEAR_KILL_CNT,
                { settle_info.chapter_id, kill_monster.monster_type, kill_monster.monster_id }, 1)
        end
    end

    if settle_info.is_team and settle_info.is_team == 1 then
        -- 组队对局完成次数
        add_condition(MissionDef.EConditionIds.TEAM_BATTLE_FINISH_CNT, {}, 1)
    end

    if settle_info.damage_value and settle_info.damage_value > 0 then
        -- 单局伤害总量达到阈值
        add_condition(MissionDef.EConditionIds.SINGLE_DAMAGE_REACH, {}, settle_info.damage_value)
        -- 累计局内伤害总量
        add_condition(MissionDef.EConditionIds.TOTAL_DAMAGE, {}, settle_info.damage_value)
    end

    if settle_info.healing_value and settle_info.healing_value > 0 then
        -- 单局治疗总量达到阈值
        add_condition(MissionDef.EConditionIds.SINGLE_HEAL_REACH, {}, settle_info.healing_value)
        -- 累计局内治疗总量
        add_condition(MissionDef.EConditionIds.TOTAL_HEAL, {}, settle_info.healing_value)
    end

    if settle_info.total_open_cnt and table.size(settle_info.total_open_cnt) > 0 then
        -- 局内开启容器数量
        -- 上报顺序与策划参数同序: params[1]=pot_quality(品质), params[2]=pot_type(类型)
        local single_open_total = 0
        local single_open_by_quality = {}
        local single_open_by_type = {}
        local single_open_by_qt = {}
        for _, container in pairs(settle_info.total_open_cnt) do
            local q = container.pot_quality or 0
            local t = container.pot_type or 0
            local cnt = container.open_cnt or 0
            add_condition(MissionDef.EConditionIds.TOTAL_OPEN_CONTAINER_CNT,
                { q, t }, cnt)
            if cnt > 0 then
                single_open_total = single_open_total + cnt
                if q > 0 then
                    single_open_by_quality[q] = (single_open_by_quality[q] or 0) + cnt
                end
                if t > 0 then
                    single_open_by_type[t] = (single_open_by_type[t] or 0) + cnt
                end
                if q > 0 and t > 0 then
                    if not single_open_by_qt[q] then
                        single_open_by_qt[q] = {}
                    end
                    single_open_by_qt[q][t] = (single_open_by_qt[q][t] or 0) + cnt
                end
            end
        end
        if single_open_total > 0 then
            -- 单局开启容器数量(最高值型): 按 {0,0} / {quality,0} / {0,type} / {quality,type} 汇总后由粗到细上报, 避免逐条覆盖
            add_condition(MissionDef.EConditionIds.OPEN_CONTAINER_CNT, { 0, 0 }, single_open_total)
            for q, cnt in pairs(single_open_by_quality) do
                add_condition(MissionDef.EConditionIds.OPEN_CONTAINER_CNT, { q, 0 }, cnt)
            end
            for t, cnt in pairs(single_open_by_type) do
                add_condition(MissionDef.EConditionIds.OPEN_CONTAINER_CNT, { 0, t }, cnt)
            end
            for q, t_map in pairs(single_open_by_qt) do
                for t, cnt in pairs(t_map) do
                    add_condition(MissionDef.EConditionIds.OPEN_CONTAINER_CNT, { q, t }, cnt)
                end
            end
        end
    end

    if not is_pvpve_settle and settle_info.fall_down_cnt then
        add_condition(MissionDef.EConditionIds.FALL_LIMIT_CNT, {}, settle_info.fall_down_cnt)
    end
    if settle_info.fall_down_cnt and settle_info.fall_down_cnt > 0 then
        add_condition(MissionDef.EConditionIds.TOTAL_FALL_CNT, {}, settle_info.fall_down_cnt)
    end

    if settle_info.pull_up_cnt and settle_info.pull_up_cnt > 0 then
        -- 累计救人次数
        add_condition(MissionDef.EConditionIds.TOTAL_RESCUE_CNT, {}, settle_info.pull_up_cnt)
    end

    local game_time = 0
    if settle_info.start_game_ts and settle_info.start_game_ts > 0
        and settle_info.end_game_ts and settle_info.end_game_ts > 0 then
        local raw_time = settle_info.end_game_ts - settle_info.start_game_ts
        if raw_time > 0 and raw_time < 1000000 then
            game_time = raw_time
            -- 累计游戏时长
            add_condition(MissionDef.EConditionIds.TOTAL_GAME_TIME, {}, game_time)

            -- 成功通关且有章节信息时, 判断通关时长(仅统计成功通关的对局时长)
            if not is_pvpve_settle and settle_info.is_complete and settle_info.is_complete == 1
                and settle_info.chapter_id and settle_info.difficulty then
                -- 是否完美通关(与埋点83 PERFECT_CLEAR_CNT同口径: 主线+击杀鬼王+通关+未撤离)
                local is_perfect = 0
                if settle_info.chapter_id >= MIN_MAINLINE_CHAPTERID
                    and settle_info.chapter_id <= MAX_MAINLINE_CHAPTERID
                    and settle_info.kill_ghost_king and settle_info.kill_ghost_king == 1
                    and (not settle_info.is_retreat or settle_info.is_retreat == 0) then
                    is_perfect = 1
                end
                -- params: {1=本局通关时长秒, 2=是否完美通关, 3=章节id}
                add_condition(MissionDef.EConditionIds.CLEAR_TIME_LIMIT,
                    { game_time, is_perfect, settle_info.chapter_id }, 1)
            end
        end
    end

    -- 带出材料任务埋点(单局/累计): 协议PBGameSettle无bring_out_items字段,
    -- 由局内战利品booty_items换算(item_id → 局外表 type1=类型 / type2=品质)
    if settle_info.booty_items and table.size(settle_info.booty_items) > 0 then
        -- 先按 类型+品质 聚合: 单局条件是覆盖型, 同品质多种材料需合计后再报,
        -- 否则逐事件覆盖会丢失前面的计数
        local bring_agg = {}
        for item_id, item_count in pairs(settle_info.booty_items) do
            local item_type, quality = 0, 0
            local item_cfg = GameCfg.Item[item_id]
            if item_cfg then
                item_type = item_cfg.type1 or 0
                quality = item_cfg.type2 or 0
            else
                local uniq_cfg = GameCfg.UniqueItem[item_id]
                if uniq_cfg then
                    item_type = uniq_cfg.type1 or 0
                    quality = uniq_cfg.type2 or 0
                end
            end
            local agg_key = item_type * 100 + quality
            local agg = bring_agg[agg_key]
            if not agg then
                agg = { item_type = item_type, quality = quality, cnt = 0 }
                bring_agg[agg_key] = agg
            end
            agg.cnt = agg.cnt + item_count
        end
        for _, agg in pairs(bring_agg) do
            -- 单局带出X类型Y品质材料数量(覆盖型,取单局值)
            add_condition(MissionDef.EConditionIds.BRING_OUT_ITEM_CNT,
                { agg.item_type, agg.quality }, agg.cnt)
            -- 累计带出X类型Y品质材料数量
            add_condition(MissionDef.EConditionIds.TOTAL_BRING_OUT_ITEM_CNT,
                { agg.item_type, agg.quality }, agg.cnt)
        end
    end

    if settle_info.game_collect_items and table.size(settle_info.game_collect_items) > 0 then
        -- 累计收集局内指定道具数量(局内id,局外无配置)
        for item_id, item_cnt in pairs(settle_info.game_collect_items) do
            add_condition(MissionDef.EConditionIds.GAME_COLLECT_ITEM_CNT,
                { 0, item_id }, item_cnt)
        end
    end

    if settle_info.booty_items and table.size(settle_info.booty_items) > 0 then
        -- 单局获得道具战利品(覆盖型,取单局值; 类型查局外表type1,查不到为0)
        for item_id, item_count in pairs(settle_info.booty_items) do
            local param1 = 0
            local item_cfg = GameCfg.Item[item_id]
            if item_cfg then
                param1 = item_cfg.type1
            else
                local uniq_cfg = GameCfg.UniqueItem[item_id]
                if uniq_cfg then
                    param1 = uniq_cfg.type1
                end
            end
            add_condition(MissionDef.EConditionIds.SINGLE_GET_ITEM_CNT,
                { 0, param1, item_id }, item_count)
        end
    end

    if settle_info.booty_coins and table.size(settle_info.booty_coins) > 0 then
        -- 单局获得货币战利品(覆盖型,取单局值; 货币无类型,type传0)
        for _, coin in pairs(settle_info.booty_coins) do
            if coin.coin_id and coin.coin_count and coin.coin_count > 0 then
                add_condition(MissionDef.EConditionIds.SINGLE_GET_ITEM_CNT,
                    { 0, 0, coin.coin_id }, coin.coin_count)
            end
        end
    end

    if settle_info.game_consume_items and table.size(settle_info.game_consume_items) > 0 then
        -- 累计消耗局内指定道具数量(局内id,局外无配置)
        for item_id, item_cnt in pairs(settle_info.game_consume_items) do
            add_condition(MissionDef.EConditionIds.GAME_CONSUME_ITEM_CNT,
                { 0, item_id }, item_cnt)
        end
    end

    if settle_info.game_role_change and table.size(settle_info.game_role_change) > 0 then
        -- 指定角色完成对局次数
        for _, role_change in pairs(settle_info.game_role_change) do
            if role_change.roleid and role_change.roleid > 0 then
                add_condition(MissionDef.EConditionIds.SPECIFY_ROLE_BATTLE_CNT, { role_change.roleid }, 1)
            end
        end
    end

    if settle_info.weight_use_rate and settle_info.weight_use_rate > 0 then
        -- 单局负重使用量
        add_condition(MissionDef.EConditionIds.BATTLE_WEIGHT_LOAD, {}, settle_info.weight_use_rate)
    end

    if settle_info.account_experience and settle_info.account_experience > 0 then
        -- 累计获取账户经验
        add_condition(MissionDef.EConditionIds.TOTAL_ACCOUNT_EXP, {}, settle_info.account_experience)
    end

    if settle_info.game_role_change and table.size(settle_info.game_role_change) > 0 then
        -- 累计获取角色经验
        for _, role_change in pairs(settle_info.game_role_change) do
            if role_change.add_role_exp and role_change.add_role_exp > 0 then
                add_condition(MissionDef.EConditionIds.TOTAL_ROLE_EXP, {}, role_change.add_role_exp)
            end
        end
    end

    if not is_pvpve_settle and settle_info.change_score and settle_info.change_score > 0 then
        -- 累计获取段位积分
        add_condition(MissionDef.EConditionIds.TOTAL_GRADE_SCORE, {}, settle_info.change_score)
    end

    -- 一次性触发并同步(单条 PBUpdateMissionSyncCmd + 一次落库)
    if table.size(condition_list) > 0 then
        scripts.Mission.TriggerConditionList(condition_list, nil, true)
    end

    local report_id = 0
    if settle_info.start_game_ts then
        report_id = generate_battle_report_id(context.uid, settle_info.start_game_ts)
    end
    if settle_info.settle_data and report_id > 0 then
        -- 战报归属赛季id(玩家当前赛季)
        local cur_season_id = 0
        local seasons = scripts.UserModel.GetSeasons()
        if seasons and seasons.cur_season_id then
            cur_season_id = seasons.cur_season_id
        end

        local final_report_data = settle_info.settle_data
        local brief_json = ""
        local match_id = math.tointeger(settle_info.battle_match_id) or 0
        local squad_id = math.tointeger(settle_info.battle_squad_id) or 0
        local expected_team_size = math.max(1, math.tointeger(settle_info.battle_expected_team_size) or 1)
        do
            -- 难度分与竞速榜 Rank.lua::OnGhostKingSettle 严格同口径：Σ AllTag[tag_id].tagscore
            local tag_score = 0
            local mode_tags = settle_info.mode_tags or {}
            for _, tid in pairs(mode_tags) do
                local tcfg = GameCfg.AllTag and GameCfg.AllTag[tid]
                if tcfg and tcfg.tagscore then
                    tag_score = tag_score + tcfg.tagscore
                end
            end

            -- 容器归一：8=抽屉（固定白色）合并至 3=柜子 白列（pot_quality=1）
            local open_agg = {}
            local open_list = {}
            for _, c in pairs(settle_info.total_open_cnt or {}) do
                local q = math.tointeger(c.pot_quality) or 0
                local t = math.tointeger(c.pot_type) or 0
                local cnt = math.tointeger(c.open_cnt) or 0
                if t == 8 then
                    t = 3
                    q = 1
                end
                if t >= 1 and t <= 7 and cnt > 0 then
                    local key = t * 100 + q
                    local slot = open_agg[key]
                    if not slot then
                        slot = { pot_type = t, pot_quality = q, open_cnt = cnt }
                        open_agg[key] = slot
                        table.insert(open_list, slot)
                    else
                        slot.open_cnt = slot.open_cnt + cnt
                    end
                end
            end

            local ok_dec, report_tbl = pcall(json.decode, settle_info.settle_data)
            if ok_dec and type(report_tbl) == "table" then
                local ext = {
                    total_open_cnt = open_list,
                    pull_up_cnt = math.tointeger(settle_info.pull_up_cnt) or 0,
                    mode_tags = mode_tags,
                    tag_score = tag_score,
                    ghost_king_kills = settle_info.ghost_king_kills or {},
                    guild_boss_team_dmg = math.tointeger(settle_info.guild_boss_team_dmg) or 0,
                    guild_boss_score = math.tointeger(settle_info.guild_boss_score) or 0,
                    guild_boss_break_cnt = math.tointeger(settle_info.guild_boss_break_cnt) or 0,
                    guild_boss_stay_sec = math.tointeger(settle_info.guild_boss_stay_sec) or 0,
                    pvp_kills = math.tointeger(settle_info.pvp_kills) or 0,
                    pvp_assists = math.tointeger(settle_info.pvp_assists) or 0,
                    pvp_yangqi_breaks = math.tointeger(settle_info.pvp_yangqi_breaks) or 0,
                    loot_value_from_pvp = math.tointeger(settle_info.loot_value_from_pvp) or 0,
                    squad_rank = math.tointeger(settle_info.squad_rank) or 0,
                    durability_capped = math.tointeger(settle_info.durability_capped) or 0,
                    safebox_bag = settle_info.safebox_bag,
                    booty_coins = settle_info.booty_coins or {},
                }
                report_tbl.ext = ext
                local ok_enc, encoded_report = pcall(json.encode, report_tbl)
                if ok_enc and type(encoded_report) == "string" then
                    final_report_data = encoded_report
                end
            else
                report_tbl = {}
            end

            local result_code = math.tointeger(report_tbl.Result or report_tbl.result)
            if result_code == nil then
                if (settle_info.is_complete or 0) == 1 then
                    result_code = 1
                elseif (settle_info.is_retreat or 0) == 1 then
                    result_code = 2
                else
                    result_code = 0
                end
            end

            -- 2.A 汇总 BagItemList_Gained + reward_boxs + booty_coins，按品质 DESC / 数量 DESC 取 Top 4
            local preview_agg = {}
            local function add_preview(raw_id, raw_cnt)
                local iid = math.tointeger(raw_id) or 0
                local icnt = math.tointeger(raw_cnt) or 0
                if iid > 0 and icnt > 0 then
                    local slot = preview_agg[iid]
                    if not slot then
                        local q = 1
                        local icfg = GameCfg.Item and GameCfg.Item[iid]
                        if icfg and icfg.type2 then
                            q = math.tointeger(icfg.type2) or 1
                        else
                            local ucfg = GameCfg.UniqueItem and GameCfg.UniqueItem[iid]
                            if ucfg and ucfg.type2 then
                                q = math.tointeger(ucfg.type2) or 1
                            end
                        end
                        preview_agg[iid] = { id = iid, cnt = icnt, q = q }
                    else
                        slot.cnt = slot.cnt + icnt
                    end
                end
            end
            if type(report_tbl.BagItemList_Gained) == "table" then
                for _, it in ipairs(report_tbl.BagItemList_Gained) do
                    local pb = it.PBItemSimpleData or it
                    add_preview(pb.ConfigId or it.ItemId or it.item_id or it.config_id, pb.ItemCount or it.Count or it.count or it.item_count)
                end
            end
            for _, box in pairs(settle_info.reward_boxs or {}) do
                add_preview(box.config_id or box.ConfigId, box.item_count or box.ItemCount)
            end
            for k, coin in pairs(settle_info.booty_coins or {}) do
                if type(coin) == "table" then
                    add_preview(coin.coin_id or k, coin.coin_count)
                end
            end
            local preview_sorted = {}
            for _, slot in pairs(preview_agg) do
                table.insert(preview_sorted, slot)
            end
            table.sort(preview_sorted, function(a, b)
                if a.q ~= b.q then return a.q > b.q end
                if a.cnt ~= b.cnt then return a.cnt > b.cnt end
                return a.id < b.id
            end)
            local preview_items = {}
            for idx = 1, math.min(4, #preview_sorted) do
                local s = preview_sorted[idx]
                table.insert(preview_items, { s.id, s.cnt })
            end

            -- 精简 brief_data：省略 0 值可选字段与重复 id（父结构已带 report_id/uid/role_id），preview_items 用紧凑二元数组 [[id,cnt],...]
            local brief = {
                result = result_code,
                dur = math.tointeger(safe_game_ts) or 0,
                dmg = math.tointeger(settle_info.damage_value or report_tbl.Damage) or 0,
                booty_val = math.tointeger(settle_info.booty_value or report_tbl.TotalPrice_Booty) or 0,
            }
            local function put_nz(k, v)
                local n = math.tointeger(v) or 0
                if n ~= 0 then brief[k] = n end
            end
            put_nz("report_id", report_id) -- Redis 分队 Hash 读取队友 report_id 用，下发时由 User.lua 剥离去重
            put_nz("role_id", cur_role_id or report_tbl.CharacterID)
            put_nz("boss_dmg", report_tbl.BossTakeDamage)
            put_nz("take_dmg", report_tbl.SelfDamage)
            put_nz("heal", settle_info.healing_value or report_tbl.Heal)
            put_nz("kill", report_tbl.kill or kill_monster_cnt)
            put_nz("down", settle_info.fall_down_cnt or report_tbl.DownCount)
            put_nz("pull", settle_info.pull_up_cnt)
            put_nz("soul", report_tbl.Soul)
            put_nz("pvp_k", settle_info.pvp_kills)
            put_nz("pvp_a", settle_info.pvp_assists)
            put_nz("pvp_brk", settle_info.pvp_yangqi_breaks)
            put_nz("pvp_loot", settle_info.loot_value_from_pvp)
            put_nz("gb_score", settle_info.guild_boss_score)
            put_nz("gb_brk", settle_info.guild_boss_break_cnt)
            put_nz("gb_stay", settle_info.guild_boss_stay_sec)
            put_nz("tag_cnt", #mode_tags)
            put_nz("tag_score", tag_score)
            if #preview_items > 0 then
                brief.preview_items = preview_items
            end
            brief_json = json.encode(brief)
            if #brief_json > 512 then
                brief.preview_items = nil
                brief_json = json.encode(brief)
            end
        end

        -- 保存详细战报（含新增 4 窄列与 Redis 分队缓存并行写入）
        clusterd.send(3999, "battlereportmgr", "BattleReportmgr.SaveDetailReport", context.uid, report_id,
            settle_info.start_game_ts, final_report_data, cur_role_id, settle_info.fall_down_cnt or 0,
            settle_info.chapter_id or 0, settle_info.difficulty or 0, cur_season_id,
            match_id, squad_id, expected_team_size, brief_json)
    end
    if settle_info.settle_simple_data and report_id > 0 then
        local get_fields = {}
        table.insert(get_fields, ProtoEnum.UserAttrType.battle_report_ids)
        table.insert(get_fields, ProtoEnum.UserAttrType.sum_online_time)

        local user_attr = scripts.User.GetOnlineUserAttr(get_fields)
        if not user_attr[ProtoEnum.UserAttrType.battle_report_ids]
            or table.size(user_attr[ProtoEnum.UserAttrType.battle_report_ids]) == 0 then
            user_attr[ProtoEnum.UserAttrType.battle_report_ids] = {}
            table.insert(user_attr[ProtoEnum.UserAttrType.battle_report_ids], report_id)
        else
            if table.size(user_attr[ProtoEnum.UserAttrType.battle_report_ids]) >= MAX_REPORT_SIZE then
                -- 删除最早的简略战报
                local first_report_id = user_attr[ProtoEnum.UserAttrType.battle_report_ids][1]
                clusterd.send(3999, "battlereportmgr", "BattleReportmgr.DeleteSimpleReport", first_report_id)
                table.remove(user_attr[ProtoEnum.UserAttrType.battle_report_ids], 1)
            end
            table.insert(user_attr[ProtoEnum.UserAttrType.battle_report_ids], report_id)
        end

        local now_sum_ts = user_attr[ProtoEnum.UserAttrType.sum_online_time] or 0
        now_sum_ts = now_sum_ts + game_time
        if now_sum_ts < 0 then
            now_sum_ts = 0
        end
        user_attr[ProtoEnum.UserAttrType.sum_online_time] = now_sum_ts

        scripts.User.SetUserAttr(user_attr, false)
        -- 保存简略战报
        clusterd.send(3999, "battlereportmgr", "BattleReportmgr.SaveSimpleReport", report_id,
            settle_info.settle_simple_data)
    end

    -- 宗门鬼王讨伐结算 (chapter 4001) 与同宗组队差事/聚义堂协战 (condition 94；排除 PVPVE 避免跨模式混发)
    local snapshot_has_guildmate = (context.last_ds_has_guildmate == true)
    context.last_ds_has_guildmate = nil
    if settle_info and scripts.GuildProxy then
        if settle_info.chapter_id == 4001 then
            if context.with_econ_lock then
                context.with_econ_lock(function()
                    pcall(scripts.GuildProxy.OnGuildBossSettle, settle_info)
                end)
            else
                pcall(scripts.GuildProxy.OnGuildBossSettle, settle_info)
            end
        end
        local valid_match_clear = (settle_info.chapter_id == 4001 and (settle_info.guild_boss_stay_sec or 0) >= 60)
            or (settle_info.chapter_id ~= 4001 and (settle_info.is_complete or 0) == 1)
        if valid_match_clear and scripts.GuildProxy.OnMatchClearedForDivination then
            pcall(scripts.GuildProxy.OnMatchClearedForDivination)
        end
        local valid_team_clear = valid_match_clear
        if settle_info.is_team == 1 and settle_info.chapter_id ~= 5001 and valid_team_clear then
            local attr = scripts.UserModel.GetUserAttr()
            if attr and attr.guild_id and attr.guild_id > 0 then
                -- 校验本局存在真实同宗队友后，才计入同宗差事与聚义堂协战领取次数
                local has_guildmate = snapshot_has_guildmate or (settle_info.chapter_id == 4001)
                if not has_guildmate and context.roomid and context.roomid > 0 then
                    local ok_ri, ri = pcall(clusterd.call, 3999, "roommgr", "Roommgr.GetRoomInfo", {
                        uid = context.uid,
                        roomid = context.roomid,
                    })
                    if ok_ri and ri and ri.member_datas then
                        for _, md in pairs(ri.member_datas) do
                            local puid = md and md.mem_info and md.mem_info.uid or 0
                            if puid > 0 and puid ~= context.uid then
                                local ok_g, other_gid = pcall(clusterd.call, 3999, "guildmgr", "GuildMgr.GetUserGuildId", puid)
                                if ok_g and other_gid == attr.guild_id then
                                    has_guildmate = true
                                    break
                                end
                            end
                        end
                    end
                end
                if has_guildmate then
                    pcall(scripts.GuildProxy.OnGuildMissionProgress, 94, 1)
                    if scripts.GuildProxy.OnTeamAssistMatchCleared then
                        pcall(scripts.GuildProxy.OnTeamAssistMatchCleared)
                    end
                end
            end
        end
    end

    -- 临时增加战报整体记录
    moon.info("SaveTotalSettleInfo report_id ", report_id)
    clusterd.send(3999, "battlereportmgr", "BattleReportmgr.SaveTotalSettleInfo", context.uid, report_id,
        settle_info.start_game_ts,
        settle_info)
end

function Room.GameReturnItems(return_info)
    local mail_id_cfg = CommonCfgDef.getConf("ItemReturnMail")
    if not mail_id_cfg then
        moon.error("GameReturnItems err: ItemReturnMail cfg missing")
        return false
    end

    -- 发送邮件
    local item_datas = {}
    local items_simple = {}
    for _, item_data in pairs(return_info) do
        local itype = ItemDefine.GetItemType(item_data.common_info.config_id)
        local item_type = 0
        local item_cfg = GameCfg.Item[item_data.common_info.config_id]
        local has_durab_info = item_data.special_info
            and item_data.special_info.durab_item
            and next(item_data.special_info.durab_item) ~= nil
        if item_cfg and not has_durab_info then
            local item_simple = items_simple[item_cfg.id]
            if not item_simple then
                item_simple = ItemDef.newItemSimple()
                item_simple.config_id = item_cfg.id
                items_simple[item_cfg.id] = item_simple
            end
            item_simple.item_count = item_simple.item_count + item_data.common_info.item_count
        else
            local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
            if uniqitem_cfg or (item_cfg and has_durab_info) then
                local resolved_cfg = item_cfg or uniqitem_cfg
                if resolved_cfg and resolved_cfg.type1 then
                    item_type = resolved_cfg.type1
                end
                local new_item_data = ItemDef.newItemDataFromData(item_data, itype, item_type)
                table.insert(item_datas, new_item_data)
            else
                moon.error(string.format("GameReturnItems err: item_cfg not found, config_id: %d", item_data.common_info.config_id))
                return false
            end
        end
    end

    local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, items_simple, item_datas, {})
    if not mail_ret then
        moon.error(string.format("GameReturnItems mail_ret err:\n%s", json.pretty_encode(item_datas)))
        return false
    end
    return true
end

function Room.SyncRoleInfo(role_info)
    if context.roomid then
        clusterd.send(3999, "roommgr", "Roommgr.MemberChangeRoleInfo",
            { roomid = context.roomid, uid = context.uid, role_info = role_info })
    end
end

function Room.SyncAccountExp(account_exp)
    if context.roomid then
        clusterd.send(3999, "roommgr", "Roommgr.MemberChangeAccountExp",
            { roomid = context.roomid, uid = context.uid, account_exp = account_exp })
    end
end

function Room.PBModMasterReqCmd(req)
    if not req.msg.uid or req.msg.uid ~= context.uid
        or not req.msg.roomid or not req.msg.mod_master_id then
        return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "uid or roomid or mod_master_id is nil",
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd,
            { code = ErrorCode.DemoGameTimeOver, error = "试玩时间已超时" }, req.msg_context.stub_id)
    end

    if not context.roomid
        or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd, {
            code = ErrorCode.RoomNotFound,
            error = "roomid not found",
        }, req.msg_context.stub_id)
    end

    if context.uid == req.msg.mod_master_id then
        return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd, {
            code = ErrorCode.RoomPermissionDenied,
            error = "mod_master_id is self",
        }, req.msg_context.stub_id)
    end

    local res_code, err = clusterd.call(3999, "roommgr", "Roommgr.ModMaster", req.msg.uid, req.msg.roomid,
        req.msg.mod_master_id)
    if err then
        return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = err,
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode.PBModMasterRspCmd, {
        code = res_code,
        error = "",
        roomid = req.msg.roomid,
        mod_master_id = req.msg.mod_master_id,
    }, req.msg_context.stub_id)
end

function Room.PBChangeNeedUseTagsReqCmd(req)
    if not context.roomid then
        return context.S2C(context.net_id, CmdCode["PBChangeNeedUseTagsRspCmd"], {
            code = ErrorCode.RoomNotCreated,
            error = "你还未创建房间",
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.ChangeNeedUseTags", req.msg)
    if err then
        return context.S2C(context.net_id, CmdCode["PBChangeNeedUseTagsRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBChangeNeedUseTagsRspCmd"], res, req.msg_context.stub_id)
end

function Room.PBRoomKeepAliveReqCmd(req)
    if not context.roomid or context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode["PBRoomKeepAliveRspCmd"], {
            code = ErrorCode.RoomNotFound,
            error = "不在该房间中",
            remain_renew_cnt = 0,
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "roommgr", "Roommgr.KeepAlive", {
        uid = context.uid,
        roomid = req.msg.roomid,
    })
    if err then
        return context.S2C(context.net_id, CmdCode["PBRoomKeepAliveRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
            remain_renew_cnt = 0,
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBRoomKeepAliveRspCmd"], res, req.msg_context.stub_id)
end

function Room.PBQuickJoinRoomReqCmd(req)
    if context.match_id then
        return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], {
            code = ErrorCode.PvpveAlreadyInQueue,
            error = "你已在 PVPVE 对局中",
            uid = context.uid,
            roomid = context.roomid or 0,
        }, req.msg_context.stub_id)
    end
    if context.roomid and context.roomid > 0 then
        return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "你已在房间中",
            uid = context.uid,
            roomid = context.roomid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if user_attr.is_demo and user_attr.is_demo == 1 and user_attr.sum_online_time > MAX_DEMO_GAME_TIME then
        return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], {
            code = ErrorCode.DemoGameTimeOver,
            error = "试玩时间已超时",
            uid = context.uid,
            roomid = 0,
        }, req.msg_context.stub_id)
    end

    local brief_data = scripts.User.GetUsrRoomBriefData()
    if not brief_data or table.size(brief_data) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "用户不存在",
            uid = context.uid,
            roomid = 0,
        }, req.msg_context.stub_id)
    end

    local enter_seq = context.room_leave_seq or 0
    local records = scripts.Season.GetBattleRecord()
    local res, err = clusterd.call(3999, "roommgr", "Roommgr.QuickJoinRoom", {
        uid = context.uid,
        chapter = req.msg.chapter or 0,
        difficulty = req.msg.difficulty or 0,
        mem_info = brief_data,
        records = records,
    })
    if err then
        return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], {
            code = ErrorCode.ServerInternalError,
            error = "system error",
            uid = context.uid,
            roomid = 0,
        }, req.msg_context.stub_id)
    end

    if res.code == ErrorCode.None and res.roomid and res.roomid > 0 then
        local left_during_rpc = ((context.room_leave_seq or 0) > enter_seq)
            and (context.last_left_roomid == res.roomid)
        if not left_during_rpc then
            context.roomid = res.roomid
            on_entered_room_local(context.roomid)
        end
    end

    return context.S2C(context.net_id, CmdCode["PBQuickJoinRoomRspCmd"], res, req.msg_context.stub_id)
end

return Room

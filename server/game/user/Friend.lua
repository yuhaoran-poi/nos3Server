local moon = require "moon"
local common = require "common"
local clusterd = require("cluster")
local json = require("json")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrDef = require("common.def.UserAttrDef")
local FriendDef = require("common.def.FriendDef")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local UserAttrLogic = require("common.logic.UserAttrLogic")

---@type user_context
local context = ...
local scripts = context.scripts

local apply_fields = {
    ProtoEnum.UserAttrType.uid,
    ProtoEnum.UserAttrType.nick_name,
    ProtoEnum.UserAttrType.head_icon,
    ProtoEnum.UserAttrType.head_frame,
    ProtoEnum.UserAttrType.account_level,
    ProtoEnum.UserAttrType.guild_id,
    ProtoEnum.UserAttrType.guild_name,
    ProtoEnum.UserAttrType.title,
}

---@class Friend
local Friend = {}

function Friend.Init()
    --加载好友数据
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local friends_data = Friend.LoadFriends()
    if friends_data then
        scripts.UserModel.SetFriends(friends_data)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        friends = FriendDef.newUserFriendDatas()
        local friend_group = FriendDef.newFriendGroupData()
        friend_group.group_id = FriendDef.DefaultGroupId
        friend_group.group_name = FriendDef.DefaultGroupName
        friends.friend_groups[friend_group.group_id] = friend_group
        scripts.UserModel.SetFriends(friends)
    end
end

function Friend.Start()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return false
    end

    Friend.DealRelations()
    Friend.SaveFriendsNow()
end

function Friend.Online()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    local user_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    local cur_state = user_attr and user_attr.is_online
    if context.match_id or cur_state == UserAttrDef.ONLINE_STATE.IN_GAME then
        clusterd.send(3999, "friendmgr", "Friendmgr.FriendInGame", context.uid)
        return
    end
    if context.roomid and cur_state == UserAttrDef.ONLINE_STATE.IN_ROOM then
        clusterd.send(3999, "friendmgr", "Friendmgr.FriendInRoom", context.uid)
        return
    end

    clusterd.send(3999, "friendmgr", "Friendmgr.FriendOnline", context.uid)
end

function Friend.Offline()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    clusterd.send(3999, "friendmgr", "Friendmgr.FriendOffline", context.uid)
end

function Friend.InRoom()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    clusterd.send(3999, "friendmgr", "Friendmgr.FriendInRoom", context.uid)
end

function Friend.InGame()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    clusterd.send(3999, "friendmgr", "Friendmgr.FriendInGame", context.uid)
end

function Friend.OtherOnline(uid)
    context.S2C(context.net_id, CmdCode["PBFriendOnlineSyncCmd"], { change_uid = uid, is_online = UserAttrDef.ONLINE_STATE.ONLINE}, 0)
end

function Friend.OtherOffline(uid)
    context.S2C(context.net_id, CmdCode["PBFriendOnlineSyncCmd"], {change_uid = uid, is_online = UserAttrDef.ONLINE_STATE.OFFLINE}, 0)
end

function Friend.OtherInRoom(uid)
    context.S2C(context.net_id, CmdCode["PBFriendOnlineSyncCmd"],
        { change_uid = uid, is_online = UserAttrDef.ONLINE_STATE.IN_ROOM }, 0)
end

function Friend.OtherInGame(uid)
    context.S2C(context.net_id, CmdCode["PBFriendOnlineSyncCmd"],
        { change_uid = uid, is_online = UserAttrDef.ONLINE_STATE.IN_GAME }, 0)
end

function Friend.DealRelations()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    local relations, err = clusterd.call(3999, "friendmgr", "Friendmgr.GetRelations", context.uid)
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if err then
        moon.error("Friend.DealOfflineMsg Friendmgr.GetRelations err:%s", err)
    end

    if relations then
        for group_id, group_data in pairs(friends.friend_groups) do
            local del_friends = {}
            for friend_uid, _ in pairs(group_data.group_friends) do
                if not relations[friend_uid]
                    or relations[friend_uid] < FriendDef.FriendRelationValue.FriendStart
                    or relations[friend_uid] > FriendDef.FriendRelationValue.FriendEnd then
                    table.insert(del_friends, friend_uid)
                else
                    relations[friend_uid] = nil
                end
            end
            for _, friend_uid in pairs(del_friends) do
                group_data.group_friends[friend_uid] = nil
            end
        end

        local del_applys = {}
        for apply_uid, _ in pairs(friends.apply_friends) do
            if not relations[apply_uid]
                or relations[apply_uid] ~= FriendDef.FriendRelationValue.Apply then
                table.insert(del_applys, apply_uid)
            else
                relations[apply_uid] = nil
            end
        end
        for _, apply_uid in pairs(del_applys) do
            friends.apply_friends[apply_uid] = nil
        end

        local del_blacks = {}
        for black_uid, _ in pairs(friends.black_list) do
            if not relations[black_uid]
                or relations[black_uid] ~= FriendDef.FriendRelationValue.Black then
                table.insert(del_blacks, black_uid)
            else
                relations[black_uid] = nil
            end
        end
        for _, black_uid in pairs(del_blacks) do
            friends.black_list[black_uid] = nil
        end

        for rela_uid, relation_value in pairs(relations) do
            if relation_value >= FriendDef.FriendRelationValue.FriendStart
                and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
                local newfriend = FriendDef.newFriendData()
                newfriend.uid = rela_uid
                newfriend.notes = ""
                friends.friend_groups[FriendDef.DefaultGroupId].group_friends[rela_uid] = newfriend
            elseif relation_value == FriendDef.FriendRelationValue.Apply then
                local user_attr = UserAttrLogic.QueryOtherUserAttr(context, rela_uid, apply_fields)
                if user_attr then
                    local apply_friend = FriendDef.newApplyFriendData()
                    apply_friend.uid = user_attr.uid
                    apply_friend.head_icon = user_attr.head_icon
                    apply_friend.nick_name = user_attr.nick_name
                    apply_friend.account_level = user_attr.account_level
                    apply_friend.head_frame = user_attr.head_frame
                    apply_friend.title = user_attr.title
                    apply_friend.guild_id = user_attr.guild_id
                    apply_friend.guild_name = user_attr.guild_name
                    friends.apply_friends[rela_uid] = apply_friend
                end
            elseif relation_value == FriendDef.FriendRelationValue.Black then
                local newfriend = FriendDef.newFriendData()
                newfriend.uid = rela_uid
                newfriend.notes = ""
                friends.black_list[rela_uid] = newfriend
            end
        end
    end

    Friend.SaveRelations(friends)
end

function Friend.SaveRelations(friends)
    if not friends then
        return
    end

    local new_relations = {}
    for group_id, group_data in pairs(friends.friend_groups) do
        for friend_uid, _ in pairs(group_data.group_friends) do
            new_relations[friend_uid] = group_id
        end
    end
    for apply_uid, _ in pairs(friends.apply_friends) do
        new_relations[apply_uid] = FriendDef.FriendRelationValue.Apply
    end
    for black_uid, _ in pairs(friends.black_list) do
        new_relations[black_uid] = FriendDef.FriendRelationValue.Black
    end
    local user_relations = {}
    user_relations[context.uid] = new_relations
    clusterd.send(3999, "friendmgr", "Friendmgr.SetRelations", user_relations)
end

function Friend.SaveFriendsNow()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return false
    end

    local success = Database.savefriends(context.addr_db_user, context.uid, friends)
    scripts.UserModel.RemoveDirtyModule("Friend")
    return success
end

function Friend.TimingSave()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return false
    end

    local success = Database.savefriends(context.addr_db_user, context.uid, friends)
    return success
end

function Friend.LoadFriends()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local friends_data, db_err = Database.loadfriends(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return friends_data
end

local function build_friends_payload_with_intimacy(friends)
    local snap, err = clusterd.call(3999, "friendmgr", "Friendmgr.GetUserIntimacySnapshot", context.uid)
    if err or type(snap) ~= "table" then
        return friends
    end

    local pairs_map = snap.pairs or {}
    local out_groups = {}
    for group_id, group_data in pairs(friends.friend_groups or {}) do
        local out_gf = {}
        for fuid, fdata in pairs(group_data.group_friends or {}) do
            local p = pairs_map[fuid]
            out_gf[fuid] = {
                uid = fdata.uid or fuid,
                notes = fdata.notes or "",
                intimacy = p and p.intimacy or 0,
                week_intimacy = p and p.week_intimacy or 0,
                relation_type = p and p.relation_type or 0,
                relation_level = p and p.relation_level or 0,
                relation_create_time = p and p.relation_create_time or 0,
                unbind_expire_time = p and p.unbind_expire_time or 0,
                unbind_requester_uid = p and p.unbind_requester_uid or 0,
                gifted_today = p and p.gifted_today or false,
                show_on_card = p and p.show_on_card or false,
            }
        end
        out_groups[group_id] = {
            group_id = group_data.group_id or group_id,
            group_name = group_data.group_name or "",
            group_friends = out_gf,
        }
    end

    return {
        friend_groups = out_groups,
        apply_friends = friends.apply_friends or {},
        black_list = friends.black_list or {},
        relation_applies = snap.relation_applies or {},
        recent_players = snap.recent_players or {},
        relation_privacy = snap.relation_privacy or 0,
    }
end

function Friend.SyncFriends(friends, sync_friend, sync_apply, sync_black, update_uids)
    if not friends then
        return
    end

    local enriched = sync_friend and build_friends_payload_with_intimacy(friends) or nil
    local update_msg = {
        friend_datas = {},
        friends_simple_attr = {},
    }

    if sync_friend and enriched then
        update_msg.friend_datas.friend_groups = enriched.friend_groups
        update_msg.friend_datas.relation_applies = enriched.relation_applies
        update_msg.friend_datas.recent_players = enriched.recent_players
        update_msg.friend_datas.relation_privacy = enriched.relation_privacy
        if table.size(update_uids) > 0 then
            local users_attr = UserAttrLogic.QueryOtherUsersSimpleAttr(context, update_uids)
            if users_attr then
                moon.warn(string.format("PBGetFriendInfoReqCmd users_attr = %s", json.pretty_encode(users_attr)))
                update_msg.friends_simple_attr = users_attr
            end
        end
    end

    if sync_apply then
        update_msg.friend_datas.apply_friends = friends.apply_friends
    end

    if sync_black then
        update_msg.friend_datas.black_list = friends.black_list
    end

    context.S2C(context.net_id, CmdCode["PBFriendSyncCmd"], update_msg, 0)
end

function Friend.OnIntimacyChanged(sync_data)
    if type(sync_data) ~= "table" then
        return
    end
    -- 先推送权威全量/局部好友状态，再发轻量亲密变更事件，确保客户端回调广播时已持有最新数据
    local friends = scripts.UserModel.GetFriends()
    if friends then
        Friend.SyncFriends(friends, true, false, false, {})
    end
    context.S2C(context.net_id, CmdCode["PBFriendIntimacyChangeSyncCmd"], sync_data, 0)
end

function Friend.DelFriend(friends, del_uid)
    local del_success = false
    local cur_group_id = 0
    for group_id, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends and group_data.group_friends[del_uid] then
            del_success = true
            cur_group_id = group_id
        end
    end
    if not del_success then
        return ErrorCode.FriendNotExist
    end

    local del_data = {
        from_uid = context.uid,
        del_uid = del_uid,
    }
    clusterd.send(3999, "friendmgr", "Friendmgr.DelFriend", del_data)

    friends.friend_groups[cur_group_id].group_friends[del_uid] = nil

    return ErrorCode.None
end

function Friend.OtherDelFriend(friend_uid)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    local del_success = false
    for group_id, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends and group_data.group_friends[friend_uid] then
            group_data.group_friends[friend_uid] = nil
            del_success = true
        end
    end
    if not del_success then
        return
    end

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, true, false, false, {})
end

function Friend.AgreeApply(friends, apply_uid)
    -- 删除好友申请
    Friend.DelFriendApply(friends, apply_uid)

    if friends.black_list[apply_uid] then
        return ErrorCode.FriendInBlackList
    end

    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return ErrorCode.ConfigError
    end

    local total_cnt = 0
    for group_id, group_data in pairs(friends.friend_groups) do
        total_cnt = total_cnt + table.size(group_data.group_friends)
        if group_data.group_friends[apply_uid] then
            return ErrorCode.FriendInFriendList
        end
    end
    if total_cnt >= friend_cfg.Friend_limit then
        return ErrorCode.FriendLimit
    end

    local agree_data = {
        from_uid = context.uid,
        apply_uid = apply_uid,
    }
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.AgreeApply", agree_data)
    if err or not res then
        moon.error("Friendmgr.AgreeApply err:%s", err)
        return ErrorCode.FriendAddErr
    end
    if res ~= ErrorCode.None then
        -- 同意添加失败则拒绝申请
        local refuse_data = {
            from_uid = context.uid,
            apply_uid = apply_uid,
        }
        clusterd.send(3999, "friendmgr", "Friendmgr.RefuseApply", refuse_data)

        return res
    end

    local newfriend = FriendDef.newFriendData()
    newfriend.uid = apply_uid
    newfriend.notes = ""
    friends.friend_groups[FriendDef.DefaultGroupId].group_friends[apply_uid] = newfriend

    return ErrorCode.None
end

function Friend.OtherAddFriend(add_uid)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    for group_id, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends[add_uid] then
            return
        end
    end

    local newfriend = FriendDef.newFriendData()
    newfriend.uid = add_uid
    newfriend.notes = ""
    friends.friend_groups[FriendDef.DefaultGroupId].group_friends[add_uid] = newfriend

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, true, false, false, { add_uid })
end

function Friend.RefuseApply(friends, apply_uid)
    -- 删除好友申请
    Friend.DelFriendApply(friends, apply_uid)

    local refuse_data = {
        from_uid = context.uid,
        apply_uid = apply_uid,
    }
    clusterd.send(3999, "friendmgr", "Friendmgr.RefuseApply", refuse_data)
end

function Friend.OtherRefuseFriend(refuse_uid)
    context.S2C(context.net_id, CmdCode["PBFriendOtherRefuseSyncCmd"], { refuse_uid = refuse_uid }, 0)
end

function Friend.DelFriendApply(friends, apply_uid)
    friends.apply_friends[apply_uid] = nil
end

function Friend.OtherApplyFriend(apply_data)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return
    end

    local apply_friend = FriendDef.newApplyFriendData()
    apply_friend.uid = apply_data.uid
    apply_friend.head_icon = apply_data.head_icon
    apply_friend.nick_name = apply_data.nick_name
    apply_friend.account_level = apply_data.account_level
    apply_friend.head_frame = apply_data.head_frame
    apply_friend.title = apply_data.title
    apply_friend.guild_id = apply_data.guild_id
    apply_friend.guild_name = apply_data.guild_name
    friends.apply_friends[apply_data.uid] = apply_friend

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, false, true, false, {})
end

function Friend.AddBlack(friends, black_uid)
    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return ErrorCode.ConfigError
    end

    if table.size(friends.black_list) >= friend_cfg.Blacklist_limit then
        return ErrorCode.FriendLimit
    end

    if friends.black_list[black_uid] then
        return ErrorCode.FriendInBlackList
    end

    local was_friend = false
    for _, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends[black_uid] then
            was_friend = true
            break
        end
    end

    local query_field = {
        ProtoEnum.UserAttrType.uid,
    }
    local user_attr = UserAttrLogic.QueryOtherUserAttr(context, black_uid, query_field)
    if not user_attr or user_attr[ProtoEnum.UserAttrType.uid] ~= black_uid then
        return ErrorCode.UserNotExist, false
    end

    if was_friend then
        local del_err = Friend.DelFriend(friends, black_uid)
        if del_err ~= ErrorCode.None then
            return del_err, false
        end
    end

    local newblack = FriendDef.newFriendData()
    newblack.uid = black_uid
    newblack.notes = ""
    friends.black_list[black_uid] = newblack

    local black_data = {
        from_uid = context.uid,
        black_uid = black_uid,
    }
    clusterd.send(3999, "friendmgr", "Friendmgr.AddBlack", black_data)
    if scripts.ChatProxy and scripts.ChatProxy.SyncBlacksToGate then
        scripts.ChatProxy.SyncBlacksToGate()
    end

    return ErrorCode.None, was_friend
end

function Friend.DelBlack(friends, black_uid)
    if not friends.black_list[black_uid] then
        return ErrorCode.FriendNotInBlackList
    end
    friends.black_list[black_uid] = nil

    local black_data = {
        from_uid = context.uid,
        black_uid = black_uid,
    }
    clusterd.send(3999, "friendmgr", "Friendmgr.DelBlack", black_data)
    if scripts.ChatProxy and scripts.ChatProxy.SyncBlacksToGate then
        scripts.ChatProxy.SyncBlacksToGate()
    end

    return ErrorCode.None
end

function Friend.IsBlack(other_uid)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return false
    end

    if friends.black_list[other_uid] then
        return true
    end

    return false
end

function Friend.IsFriend(other_uid)
    if not other_uid or other_uid <= 0 then
        return false
    end
    local friends = scripts.UserModel.GetFriends()
    if not friends or not friends.friend_groups then
        return false
    end
    for _, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends and group_data.group_friends[other_uid] then
            return true
        end
    end
    return false
end

function Friend.GetBlacks()
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return {}
    end

    local ret = {}
    for black_uid, _ in pairs(friends.black_list) do
        ret[black_uid] = 1
    end

    return ret
end

function Friend.SetNotes(friends, target_uid, notes)
    local success_code = 0
    for _, group_data in pairs(friends.friend_groups) do
        if group_data.group_friends[target_uid] then
            group_data.group_friends[target_uid].notes = notes
            success_code = 1
            break
        end
    end

    if success_code == 0 then
        if friends.black_list[target_uid] then
            success_code = 2
            friends.black_list[target_uid].notes = notes
        end
    end

    return success_code
end

function Friend.PBGetFriendInfoReqCmd(req)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBGetFriendInfoRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local enriched = build_friends_payload_with_intimacy(friends)
    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        friend_datas = enriched,
    }
    local friend_uids = {}
    for group_id, group_data in pairs(friends.friend_groups) do
        if table.size(group_data.group_friends) > 0 then
            for uid, friend_data in pairs(group_data.group_friends) do
                table.insert(friend_uids, uid)
            end
        end
    end
    for black_uid, _ in pairs(friends.black_list) do
        table.insert(friend_uids, black_uid)
    end
    if table.size(friend_uids) > 0 then
        local users_attr = UserAttrLogic.QueryOtherUsersSimpleAttr(context, friend_uids)
        if users_attr then
            moon.warn(string.format("PBGetFriendInfoReqCmd users_attr = %s", json.pretty_encode(users_attr)))
            rsp_msg.friends_simple_attr = users_attr
        end
    end

    return context.S2C(context.net_id, CmdCode["PBGetFriendInfoRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Friend.PBApplyFriendReqCmd(req)
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = ErrorCode.ConfigError, error = "no friend_cfg" }, req.msg_context.stub_id)
    end

    if friends.black_list[req.msg.target_uid] then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = ErrorCode.FriendInBlackList, error = "好友已在黑名单" }, req.msg_context.stub_id)
    end

    local total_cnt = 0
    for group_id, group_data in pairs(friends.friend_groups) do
        total_cnt = total_cnt + table.size(group_data.group_friends)
        if group_data.group_friends[req.msg.target_uid] then
            return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
                { code = ErrorCode.FriendInFriendList, error = "好友已在好友列表" }, req.msg_context.stub_id)
        end
    end
    if total_cnt >= friend_cfg.Friend_limit then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = ErrorCode.FriendLimit, error = "好友数量已达上限" }, req.msg_context.stub_id)
    end

    local query_res = scripts.User.QueryUserAttr(apply_fields)
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if query_res.code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = query_res.code, error = query_res.error }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.AddApply", {
        target_uid = req.msg.target_uid,
        apply_data = query_res.user_attr,
    })
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if err or not res then
        return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
            { code = ErrorCode.FriendApplyErr, error = "申请好友错误" }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode["PBApplyFriendRspCmd"],
        { code = res, error = "", uid = req.msg.uid, target_uid = req.msg.target_uid }, req.msg_context.stub_id)
end

function Friend.PBFriendDealApplyReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.quest_uid == 0
        or req.msg.deal_type == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendDealApplyRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendDealApplyRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        quest_uid = req.msg.quest_uid or 0,
    }
    local apply_friend = friends.apply_friends[req.msg.quest_uid]
    if not apply_friend then
        rsp_msg.code = ErrorCode.FriendApplyNotExist
        rsp_msg.error = "好友申请不存在"
        return context.S2C(context.net_id, CmdCode["PBFriendDealApplyRspCmd"], rsp_msg, req.msg_context.stub_id)
    end

    if req.msg.deal_type == 1 then
        -- 同意添加好友
        local ret_code = Friend.AgreeApply(friends, req.msg.quest_uid)
        rsp_msg.code = ret_code

        -- Friend.SaveFriendsNow()
        scripts.UserModel.AddDirtyModule("Friend")
        if ret_code == ErrorCode.None then
            Friend.SyncFriends(friends, true, true, false, { req.msg.quest_uid })
        else
            Friend.SyncFriends(friends, false, true, false, {})
        end

        return context.S2C(context.net_id, CmdCode["PBFriendDealApplyRspCmd"], rsp_msg, req.msg_context.stub_id)
    elseif req.msg.deal_type == 2 then
        -- 拒绝好友申请
        Friend.RefuseApply(friends, req.msg.quest_uid)

        -- Friend.SaveFriendsNow()
        scripts.UserModel.AddDirtyModule("Friend")
        Friend.SyncFriends(friends, false, true, false, {})

        return context.S2C(context.net_id, CmdCode["PBFriendDealApplyRspCmd"], rsp_msg, req.msg_context.stub_id)
    else
        rsp_msg.code = ErrorCode.ParamInvalid
        rsp_msg.error = "无效请求参数"
        return context.S2C(context.net_id, CmdCode["PBFriendDealApplyRspCmd"], rsp_msg, req.msg_context.stub_id)
    end
end

function Friend.PBFriendDelReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.del_uid == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendDelRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            del_uid = req.msg.del_uid or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendDelRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        del_uid = req.msg.del_uid or 0,
    }
    local ret_code = Friend.DelFriend(friends, req.msg.del_uid)
    if ret_code ~= ErrorCode.None then
        rsp_msg.code = ret_code
        rsp_msg.error = "删除好友失败"
        return context.S2C(context.net_id, CmdCode["PBFriendDelRspCmd"], rsp_msg, req.msg_context.stub_id)
    end

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, true, false, false, {})

    return context.S2C(context.net_id, CmdCode["PBFriendDelRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Friend.PBFriendAddBlackReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.black_uid == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendAddBlackRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            black_uid = req.msg.black_uid or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendAddBlackRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        black_uid = req.msg.black_uid or 0,
    }
    local ret_code, was_friend = Friend.AddBlack(friends, req.msg.black_uid)
    if ret_code ~= ErrorCode.None then
        rsp_msg.code = ret_code
        rsp_msg.error = "添加黑名单失败"
        return context.S2C(context.net_id, CmdCode["PBFriendAddBlackRspCmd"], rsp_msg, req.msg_context.stub_id)
    end

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, was_friend == true, false, true, {})

    return context.S2C(context.net_id, CmdCode["PBFriendAddBlackRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Friend.PBFriendDelBlackReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.black_uid == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendDelBlackRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            black_uid = req.msg.black_uid or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendDelBlackRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        black_uid = req.msg.black_uid or 0,
    }
    local ret_code = Friend.DelBlack(friends, req.msg.black_uid)
    if ret_code ~= ErrorCode.None then
        rsp_msg.code = ret_code
        rsp_msg.error = "删除黑名单失败"
        return context.S2C(context.net_id, CmdCode["PBFriendDelBlackRspCmd"], rsp_msg, req.msg_context.stub_id)
    end

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, false, false, true, {})

    return context.S2C(context.net_id, CmdCode["PBFriendDelBlackRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Friend.PBFriendSetNotesReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.target_uid == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendSetNotesRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            target_uid = req.msg.target_uid or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendSetNotesRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local success_code = Friend.SetNotes(friends, req.msg.target_uid, req.msg.notes)
    if success_code == 0 then
        return context.S2C(context.net_id, CmdCode["PBFriendSetNotesRspCmd"],
            { code = ErrorCode.FriendNotExist, error = "好友不存在", uid = context.uid, target_uid = req.msg.target_uid or 0 },
            req.msg_context.stub_id)
    end

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    if success_code == 1 then
        Friend.SyncFriends(friends, true, false, false, {})
    else
        Friend.SyncFriends(friends, false, false, true, {})
    end

    return context.S2C(context.net_id, CmdCode["PBFriendSetNotesRspCmd"],
        { code = ErrorCode.None, error = "", uid = context.uid, target_uid = req.msg.target_uid or 0 },
        req.msg_context.stub_id)
end

function Friend.PBFriendCreateGroupReqCmd(req)
    if context.uid ~= req.msg.uid then
        return context.S2C(context.net_id, CmdCode.PBFriendCreateGroupRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            group_name = req.msg.group_name or "",
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendCreateGroupRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return context.S2C(context.net_id, CmdCode["PBFriendCreateGroupRspCmd"],
            { code = ErrorCode.ConfigError, error = "配置加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    if table.size(friends.friend_groups) >= friend_cfg.Group_limit then
        return context.S2C(context.net_id, CmdCode["PBFriendCreateGroupRspCmd"],
            { code = ErrorCode.ParamInvalid, error = "超出最大分组数量", uid = context.uid }, req.msg_context.stub_id)
    end

    for group_id, group_name in pairs(friends.friend_groups) do
        if group_name == req.msg.group_name then
            return context.S2C(context.net_id, CmdCode["PBFriendCreateGroupRspCmd"],
                { code = ErrorCode.ParamInvalid, error = "分组名称重复", uid = context.uid }, req.msg_context.stub_id)
        end
    end

    local new_group_id = 0
    for i = 1, friend_cfg.Group_limit do
        if not friends.friend_groups[i] then
            new_group_id = i
            local new_friend_group = FriendDef.newFriendGroupData()
            new_friend_group.group_id = i
            new_friend_group.group_name = req.msg.group_name or ""
            friends.friend_groups[new_friend_group.group_id] = new_friend_group

            break
        end
    end
    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")

    return context.S2C(context.net_id, CmdCode["PBFriendCreateGroupRspCmd"],
        { code = ErrorCode.None, error = "", uid = context.uid, group_id = new_group_id, group_name = req.msg.group_name or
        "" }, req.msg_context.stub_id)
end

function Friend.PBFriendDeleteGroupReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.group_id == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendDeleteGroupRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            group_id = req.msg.group_id or 0,
        }, req.msg_context.stub_id)
    end
    
    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode["PBFriendDeleteGroupRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if req.msg.group_id == FriendDef.DefaultGroupId then
        return context.S2C(context.net_id, CmdCode.PBFriendDeleteGroupRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "默认分组不能删除",
            uid = context.uid,
            group_id = req.msg.group_id or 0,
        }, req.msg_context.stub_id)
    end

    if not friends.friend_groups[req.msg.group_id] then
        return context.S2C(context.net_id, CmdCode["PBFriendDeleteGroupRspCmd"],
            { code = ErrorCode.ParamInvalid, error = "分组不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local friend_list = friends.friend_groups[req.msg.group_id].group_friends
    for friend_uid, friend_data in pairs(friend_list) do
        friends.friend_groups[FriendDef.DefaultGroupId].group_friends[friend_uid] = friend_data
    end
    friends.friend_groups[req.msg.group_id] = nil

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SaveRelations(friends)
    Friend.SyncFriends(friends, true, false, false, {})

    return context.S2C(context.net_id, CmdCode["PBFriendDeleteGroupRspCmd"],
        { code = ErrorCode.None, error = "", uid = context.uid, group_id = req.msg.group_id or 0 },
        req.msg_context.stub_id)
end

function Friend.PBFriendMoveReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.target_uid == 0
        or req.msg.old_group_id == 0
        or req.msg.new_group_id == 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendMoveRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            target_uid = req.msg.target_uid or 0,
            old_group_id = req.msg.old_group_id or 0,
            new_group_id = req.msg.new_group_id or 0,
        }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode.PBFriendMoveRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if not friends.friend_groups[req.msg.old_group_id]
        or not friends.friend_groups[req.msg.old_group_id].group_friends[req.msg.target_uid] then
        return context.S2C(context.net_id, CmdCode.PBFriendMoveRspCmd,
            { code = ErrorCode.ParamInvalid, error = "旧分组不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    if not friends.friend_groups[req.msg.new_group_id] then
        return context.S2C(context.net_id, CmdCode.PBFriendMoveRspCmd,
            { code = ErrorCode.ParamInvalid, error = "新分组不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local friend_data = friends.friend_groups[req.msg.old_group_id].group_friends[req.msg.target_uid]
    friends.friend_groups[req.msg.new_group_id].group_friends[req.msg.target_uid] = friend_data
    friends.friend_groups[req.msg.old_group_id].group_friends[req.msg.target_uid] = nil

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SaveRelations(friends)
    Friend.SyncFriends(friends, true, false, false, {})

    return context.S2C(context.net_id, CmdCode.PBFriendMoveRspCmd,
        { code = ErrorCode.None, error = "", uid = context.uid, target_uid = req.msg.target_uid or 0,
            old_group_id = req.msg.old_group_id or 0, new_group_id = req.msg.new_group_id or 0 },
        req.msg_context.stub_id)
end

function Friend.PBFriendSetGroupNameReqCmd(req)
    if context.uid ~= req.msg.uid
        or req.msg.group_id == 0
        or req.msg.group_name == "" then
        return context.S2C(context.net_id, CmdCode.PBFriendSetGroupNameRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            group_id = req.msg.group_id or 0,
            group_name = req.msg.group_name or "",
        }, req.msg_context.stub_id)
    end

    if req.msg.group_id == FriendDef.DefaultGroupId then
        return context.S2C(context.net_id, CmdCode.PBFriendSetGroupNameRspCmd,
            { code = ErrorCode.ParamInvalid, error = "默认分组不能改名", uid = context.uid }, req.msg_context.stub_id)
    end

    local friends = scripts.UserModel.GetFriends()
    if not friends then
        return context.S2C(context.net_id, CmdCode.PBFriendSetGroupNameRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if not friends.friend_groups[req.msg.group_id] then
        return context.S2C(context.net_id, CmdCode.PBFriendSetGroupNameRspCmd,
            { code = ErrorCode.ParamInvalid, error = "分组不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    friends.friend_groups[req.msg.group_id].group_name = req.msg.group_name

    -- Friend.SaveFriendsNow()
    scripts.UserModel.AddDirtyModule("Friend")
    Friend.SyncFriends(friends, true, false, false, {})

    return context.S2C(context.net_id, CmdCode.PBFriendSetGroupNameRspCmd,
        { code = ErrorCode.None, error = "", uid = context.uid, group_id = req.msg.group_id or 0,
            group_name = req.msg.group_name or "" }, req.msg_context.stub_id)
end

-- 每日免费一键互赠香火(+2亲密)
function Friend.PBFriendDailyGiftReqCmd(req)
    local target_uid = req.msg.target_uid or 0
    if context.uid ~= req.msg.uid or target_uid <= 0 or target_uid == context.uid then
        return context.S2C(context.net_id, CmdCode.PBFriendDailyGiftRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid, target_uid = target_uid },
            req.msg_context.stub_id)
    end
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.DailyGift", {
        uid = context.uid,
        target_uid = target_uid,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendDailyGiftRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", uid = context.uid, target_uid = target_uid },
            req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBFriendDailyGiftRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        uid = context.uid,
        target_uid = target_uid,
        add_intimacy = res.add_intimacy or 0,
        new_intimacy = res.new_intimacy or 0,
    }, req.msg_context.stub_id)
end

local sending_gift_locks = {}

-- 赠送亲密道具
function Friend.PBFriendSendGiftReqCmd(req)
    local target_uid = math.tointeger(req.msg.target_uid) or 0
    local item_id = math.tointeger(req.msg.item_id) or 0
    local count = math.tointeger(req.msg.count) or 0
    if context.uid ~= req.msg.uid or target_uid <= 0 or target_uid == context.uid or item_id <= 0 or count <= 0 or count > 9999 then
        return context.S2C(context.net_id, CmdCode.PBFriendSendGiftRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid, target_uid = target_uid, item_id = item_id, count = count },
            req.msg_context.stub_id)
    end
    if not Friend.IsFriend(target_uid) then
        return context.S2C(context.net_id, CmdCode.PBFriendSendGiftRspCmd,
            { code = ErrorCode.ParamInvalid, error = "对方不是您的好友", uid = context.uid, target_uid = target_uid, item_id = item_id, count = count },
            req.msg_context.stub_id)
    end

    local unit_val = FriendDef.DefaultGiftIntimacy[item_id] or 0
    local item_cfg = GameCfg.Item and GameCfg.Item[item_id]
    if unit_val <= 0 and item_cfg and item_cfg.intimacy_value and item_cfg.intimacy_value > 0 then
        unit_val = item_cfg.intimacy_value
    end
    if unit_val <= 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendSendGiftRspCmd,
            { code = ErrorCode.ParamInvalid, error = "该道具不是亲密礼物", uid = context.uid, target_uid = target_uid, item_id = item_id, count = count },
            req.msg_context.stub_id)
    end

    local lock_uid = context.uid
    if sending_gift_locks[lock_uid] then
        return context.S2C(context.net_id, CmdCode.PBFriendSendGiftRspCmd,
            { code = ErrorCode.ParamInvalid, error = "操作过于频繁，请稍后重试", uid = lock_uid, target_uid = target_uid, item_id = item_id, count = count },
            req.msg_context.stub_id)
    end
    sending_gift_locks[lock_uid] = true

    local rsp_payload
    local ok, pcall_err = pcall(function()
        local bag_change_log = {}
        local cost_items = { [item_id] = count }
        local err_check = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if err_check ~= ErrorCode.None then
            rsp_payload = { code = err_check, error = "亲密礼物道具不足", uid = lock_uid, target_uid = target_uid, item_id = item_id, count = count }
            return
        end
        local err_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
        if err_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            rsp_payload = { code = err_del, error = "扣除亲密礼物失败", uid = lock_uid, target_uid = target_uid, item_id = item_id, count = count }
            return
        end

        local add_intimacy = unit_val * count
        local res, rpc_err = clusterd.call(3999, "friendmgr", "Friendmgr.SendItemGift", {
            uid = lock_uid,
            target_uid = target_uid,
            add_intimacy = add_intimacy,
        })
        if rpc_err or not res or (res.code and res.code ~= ErrorCode.None) then
            scripts.Bag.RollBackWithChange(bag_change_log)
            rsp_payload = { code = (res and res.code) or ErrorCode.ServerInternalError, error = (res and res.error) or "服务异常", uid = lock_uid, target_uid = target_uid, item_id = item_id, count = count }
            return
        end
        scripts.Bag.SaveAndLog(bag_change_log, (ItemDef.ChangeReason and ItemDef.ChangeReason.UseItem) or 0, target_uid)
        rsp_payload = {
            code = res.code or ErrorCode.None,
            error = res.error or "",
            uid = lock_uid,
            target_uid = target_uid,
            item_id = item_id,
            count = count,
            add_intimacy = res.add_intimacy or 0,
            new_intimacy = res.new_intimacy or 0,
        }
    end)
    sending_gift_locks[lock_uid] = nil

    if not ok then
        moon.error(string.format("Friend.PBFriendSendGiftReqCmd err uid=%s target=%s err=%s", tostring(lock_uid), tostring(target_uid), tostring(pcall_err)))
        rsp_payload = { code = ErrorCode.ServerInternalError, error = "服务异常", uid = lock_uid, target_uid = target_uid, item_id = item_id, count = count }
    end
    return context.S2C(context.net_id, CmdCode.PBFriendSendGiftRspCmd, rsp_payload, req.msg_context.stub_id)
end

-- 申请建立亲密关系
function Friend.PBFriendApplyRelationReqCmd(req)
    local target_uid = req.msg.target_uid or 0
    local rel_type = req.msg.relation_type or 0
    if context.uid ~= req.msg.uid or target_uid <= 0 or target_uid == context.uid or not FriendDef.IsValidRelationType(rel_type) then
        return context.S2C(context.net_id, CmdCode.PBFriendApplyRelationRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid, target_uid = target_uid, relation_type = rel_type },
            req.msg_context.stub_id)
    end
    local user_attr = scripts.UserModel.GetUserAttr() or {}
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.ApplyRelation", {
        uid = context.uid,
        target_uid = target_uid,
        relation_type = rel_type,
        nick_name = user_attr.nick_name or "",
        head_icon = user_attr.head_icon or 0,
        head_frame = user_attr.head_frame or 0,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendApplyRelationRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", uid = context.uid, target_uid = target_uid, relation_type = rel_type },
            req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBFriendApplyRelationRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        uid = context.uid,
        target_uid = target_uid,
        relation_type = rel_type,
    }, req.msg_context.stub_id)
end

-- 处理亲密关系申请
function Friend.PBFriendDealRelationApplyReqCmd(req)
    local quest_uid = req.msg.quest_uid or 0
    local deal_type = req.msg.deal_type or 0
    if context.uid ~= req.msg.uid or quest_uid <= 0 or (deal_type ~= 1 and deal_type ~= 2) then
        return context.S2C(context.net_id, CmdCode.PBFriendDealRelationApplyRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid, quest_uid = quest_uid, deal_type = deal_type },
            req.msg_context.stub_id)
    end
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.DealRelationApply", {
        uid = context.uid,
        quest_uid = quest_uid,
        deal_type = deal_type,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendDealRelationApplyRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", uid = context.uid, quest_uid = quest_uid, deal_type = deal_type },
            req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBFriendDealRelationApplyRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        uid = context.uid,
        quest_uid = quest_uid,
        deal_type = deal_type,
        relation_type = res.relation_type or 0,
    }, req.msg_context.stub_id)
end

-- 解除/撤销亲密关系
function Friend.PBFriendUnbindRelationReqCmd(req)
    local target_uid = req.msg.target_uid or 0
    local op_type = req.msg.op_type or 1
    if context.uid ~= req.msg.uid or target_uid <= 0 or (op_type ~= 1 and op_type ~= 2) then
        return context.S2C(context.net_id, CmdCode.PBFriendUnbindRelationRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid, target_uid = target_uid, op_type = op_type },
            req.msg_context.stub_id)
    end
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.UnbindRelation", {
        uid = context.uid,
        target_uid = target_uid,
        op_type = op_type,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendUnbindRelationRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", uid = context.uid, target_uid = target_uid, op_type = op_type },
            req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBFriendUnbindRelationRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        uid = context.uid,
        target_uid = target_uid,
        op_type = op_type,
        unbind_expire_time = res.unbind_expire_time or 0,
    }, req.msg_context.stub_id)
end

-- 设置亲密关系隐私或名片展示
function Friend.PBFriendSetRelationShowReqCmd(req)
    if context.uid ~= req.msg.uid then
        return context.S2C(context.net_id, CmdCode.PBFriendSetRelationShowRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = context.uid }, req.msg_context.stub_id)
    end
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.SetRelationShow", {
        uid = context.uid,
        set_type = req.msg.set_type or 0,
        relation_privacy = req.msg.relation_privacy or 0,
        target_uid = req.msg.target_uid or 0,
        show_on_card = req.msg.show_on_card == true,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendSetRelationShowRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", uid = context.uid }, req.msg_context.stub_id)
    end
    local friends = scripts.UserModel.GetFriends()
    if friends and res.code == ErrorCode.None then
        -- 权威隐私与名片展示状态存于 Friendmgr，SyncFriends 内通过 GetUserIntimacySnapshot 自动拼装最新状态，无需写入不存在的 friends_simple
        Friend.SyncFriends(friends, true, false, false, (res.target_uid or 0) > 0 and { res.target_uid } or {})
    end
    return context.S2C(context.net_id, CmdCode.PBFriendSetRelationShowRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        uid = context.uid,
        relation_privacy = res.relation_privacy or 0,
        target_uid = res.target_uid or 0,
        show_on_card = res.show_on_card == true,
    }, req.msg_context.stub_id)
end

-- 查询自己或他人的个人资料「亲密关系」页签
function Friend.PBFriendGetRelationProfileReqCmd(req)
    local target_uid = req.msg.target_uid or 0
    if context.uid ~= req.msg.uid or target_uid <= 0 then
        return context.S2C(context.net_id, CmdCode.PBFriendGetRelationProfileRspCmd,
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", target_uid = target_uid }, req.msg_context.stub_id)
    end
    local res, err = clusterd.call(3999, "friendmgr", "Friendmgr.GetRelationProfile", {
        uid = context.uid,
        target_uid = target_uid,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBFriendGetRelationProfileRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务异常", target_uid = target_uid }, req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBFriendGetRelationProfileRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        target_uid = res.target_uid or target_uid,
        relation_privacy = res.relation_privacy or 0,
        relations = res.relations or {},
    }, req.msg_context.stub_id)
end

return Friend
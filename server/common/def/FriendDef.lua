local LuaExt = require "common.LuaExt"

local FriendDef = {
    DefaultGroupId = 1,
    DefaultGroupName = "我的好友",
    FriendRelationValue = {
        FriendStart = 1,
        FriendEnd = 100,
        Apply = 101,
        Black = 102,
    },
    RelationType = {
        None   = 0,
        DaoLv  = 1, -- 道侣 (上限1)
        JinLan = 2, -- 金兰 (上限5)
        ZhiYou = 3, -- 挚友 (上限5)
    },
    IntimacyReason = {
        PVE            = 1,
        PVPVE          = 2,
        DailyGift      = 3,
        ItemGift       = 4,
        RelationChange = 5,
    },
    -- 亲密道具ID -> 单件亲密度加成（34911=红绳结+10, 34912=桂花酿+52, 34913=同心锁+100）
    DefaultGiftIntimacy = {
        [34911] = 10,
        [34912] = 52,
        [34913] = 100,
    },
}

local defaultPBFriendData = {
    uid = 0,
    notes = "",    --备注
    intimacy = 0,
    week_intimacy = 0,
    relation_type = 0,
    relation_level = 0,
    relation_create_time = 0,
    unbind_expire_time = 0,
    unbind_requester_uid = 0,
    gifted_today = false,
    show_on_card = false,
}

local defaultPBApplyFriendData = {
    uid = 0,
    head_icon = 0,
    nick_name = "",
    account_level = 0,
    head_frame = 0,
    title = 0,
    guild_id = 0,
    guild_name = "",
}

local defaultPBFriendGroupData = {
    group_id = 0,    --分组id
    group_name = "", --分组名称
    group_friends = {}, --分组内的好友
}

local defaultPBUserFriendDatas = {
    friend_groups = {},    --好友分组
    apply_friends = {}, --申请好友
    black_list = {}, --黑名单
    relation_applies = {}, --待处理亲密关系申请
    recent_players = {}, --最近同玩列表
    relation_privacy = 0, --0=公开 1=隐藏
}

function FriendDef.MakePairKey(uid1, uid2)
    local a = tonumber(uid1) or 0
    local b = tonumber(uid2) or 0
    if a <= b then
        return string.format("%d_%d", a, b), a, b
    end
    return string.format("%d_%d", b, a), b, a
end

function FriendDef.GetDayId(ts)
    local t = (tonumber(ts) or os.time()) + 8 * 3600
    return math.floor(t / 86400)
end

function FriendDef.GetWeekId(ts)
    -- 按北京时间周一 05:00 切周（1970-01-05 为周一，偏移 4 天 + 5 小时）
    local t = (tonumber(ts) or os.time()) + 8 * 3600 - 5 * 3600 - 4 * 86400
    return math.floor(t / (7 * 86400))
end

function FriendDef.CalcRelationLevel(intimacy, cfg)
    local v = tonumber(intimacy) or 0
    local lv4 = (cfg and cfg.intimacy_lv4_need) or 2000
    local lv3 = (cfg and cfg.intimacy_lv3_need) or 1200
    local lv2 = (cfg and cfg.intimacy_lv2_need) or 600
    local lv1 = (cfg and cfg.intimacy_lv1_need) or 100
    if v >= lv4 then return 4 end
    if v >= lv3 then return 3 end
    if v >= lv2 then return 2 end
    if v >= lv1 then return 1 end
    return 0
end

function FriendDef.GetRelationLimit(rel_type, cfg)
    if rel_type == FriendDef.RelationType.DaoLv then
        return (cfg and cfg.relation_daolv_limit) or 1
    elseif rel_type == FriendDef.RelationType.JinLan then
        return (cfg and cfg.relation_jinlan_limit) or 5
    elseif rel_type == FriendDef.RelationType.ZhiYou then
        return (cfg and cfg.relation_zhiyou_limit) or 5
    end
    return 0
end

function FriendDef.IsValidRelationType(rel_type)
    return rel_type == FriendDef.RelationType.DaoLv
        or rel_type == FriendDef.RelationType.JinLan
        or rel_type == FriendDef.RelationType.ZhiYou
end

---@return PBFriendData
function FriendDef.newFriendData()
    return LuaExt.const(table.copy(defaultPBFriendData))
end

---@return PBApplyFriendData
function FriendDef.newApplyFriendData()
    return LuaExt.const(table.copy(defaultPBApplyFriendData))
end

---@return PBFriendGroupData
function FriendDef.newFriendGroupData()
    return LuaExt.const(table.copy(defaultPBFriendGroupData))
end

---@return PBUserFriendDatas
function FriendDef.newUserFriendDatas()
    return LuaExt.const(table.copy(defaultPBUserFriendDatas))
end

return FriendDef

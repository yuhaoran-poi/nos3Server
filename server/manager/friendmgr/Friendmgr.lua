local moon = require("moon")
local socket = require("moon.socket")
local redisd = require("redisd")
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
local UserAttrDef = require("common.def.UserAttrDef")
local FriendDef = require("common.def.FriendDef")
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local jencode = json.encode
local jdecode = json.decode

---@type friendmgr_context
local context = ...

local listenfd
local maxplayers = 10

---@class Friendmgr
local Friendmgr = {}

function Friendmgr.Init()
    return 123
end

function Friendmgr.Start()
    context.user_relations = {}
    context.pair_cache = {}
    context.rel_applies_cache = {}
    context.recent_cache = {}
    context.privacy_cache = {}

    return true
end

local PAIR_KEY_PREFIX = "friend:pair:"
local REL_APPLY_KEY_PREFIX = "friend:rel_apply:"
local RECENT_KEY_PREFIX = "friend:recent:"
local PRIVACY_KEY_PREFIX = "friend:privacy:"

local function redis_call(...)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return nil, "no_redis_service"
    end
    local ok, res, err = pcall(redisd.call, context.addr_db_redis, ...)
    if not ok then
        moon.error("[Friendmgr] redis_call pcall err:", res)
        return nil, tostring(res)
    end
    if res == false then
        moon.error("[Friendmgr] redis_call err:", err)
        return nil, tostring(err or "redis_error")
    end
    return res, nil
end

local function get_friend_cfg()
    return GameCfg.FriendConfig and GameCfg.FriendConfig[1] or {}
end

local function is_friend_pair(uid1, uid2)
    local r1 = Friendmgr.GetRelations(uid1)
    if not r1 then return false end
    local v1 = r1[uid2]
    return v1 ~= nil
        and v1 >= FriendDef.FriendRelationValue.FriendStart
        and v1 <= FriendDef.FriendRelationValue.FriendEnd
end

local function load_pair(uid1, uid2)
    local pkey, uid_a, uid_b = FriendDef.MakePairKey(uid1, uid2)
    local pair = context.pair_cache[pkey]
    local transient_err = false
    if not pair then
        local raw, r_err = redis_call("GET", PAIR_KEY_PREFIX .. pkey)
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                pair = decoded
            end
        elseif r_err then
            transient_err = true
        end
        if not pair then
            pair = {
                uid_a = uid_a,
                uid_b = uid_b,
                intimacy = 0,
                week_id = FriendDef.GetWeekId(moon.time()),
                week_intimacy = 0,
                relation_type = 0,
                relation_create_time = 0,
                unbind_expire_time = 0,
                unbind_requester_uid = 0,
                daily_gift_day_a = 0,
                daily_gift_day_b = 0,
            }
        end
        -- Redis 瞬时抖动时不写入缓存与回写空表，防止覆盖玩家真实亲密度与道侣关系
        if not transient_err then
            context.pair_cache[pkey] = pair
        end
    end

    -- 懒刷新自然周计数与已到期24h解除
    local now = moon.time()
    local cur_week = FriendDef.GetWeekId(now)
    local dirty = false
    if (pair.week_id or 0) ~= cur_week then
        pair.week_id = cur_week
        pair.week_intimacy = 0
        dirty = true
    end
    if (pair.relation_type or 0) > 0
        and (pair.unbind_expire_time or 0) > 0
        and now >= pair.unbind_expire_time then
        pair.relation_type = 0
        pair.relation_create_time = 0
        pair.unbind_expire_time = 0
        pair.unbind_requester_uid = 0
        dirty = true
    end
    if dirty and not transient_err then
        redis_call("SET", PAIR_KEY_PREFIX .. pkey, jencode(pair))
    end
    return pair, pkey, transient_err
end

local function save_pair(pkey, pair)
    context.pair_cache[pkey] = pair
    redis_call("SET", PAIR_KEY_PREFIX .. pkey, jencode(pair))
end

local function load_rel_applies(uid)
    local applies = context.rel_applies_cache[uid]
    if not applies then
        applies = {}
        local raw, r_err = redis_call("GET", REL_APPLY_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                for k, v in pairs(decoded) do
                    local nk = tonumber(k)
                    if nk and type(v) == "table" then
                        applies[nk] = v
                    end
                end
            end
        end
        if not r_err then
            context.rel_applies_cache[uid] = applies
        end
        return applies, r_err ~= nil
    end
    return applies, false
end

local function save_rel_applies(uid, applies)
    context.rel_applies_cache[uid] = applies
    local out = {}
    for k, v in pairs(applies) do
        out[tostring(k)] = v
    end
    redis_call("SET", REL_APPLY_KEY_PREFIX .. tostring(uid), jencode(out))
end

local function load_recent(uid)
    local list = context.recent_cache[uid]
    if not list then
        list = {}
        local raw, r_err = redis_call("GET", RECENT_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                list = decoded
            end
        end
        if not r_err then
            context.recent_cache[uid] = list
        end
        return list, r_err ~= nil
    end
    return list, false
end

local function save_recent(uid, list)
    context.recent_cache[uid] = list
    redis_call("SET", RECENT_KEY_PREFIX .. tostring(uid), jencode(list))
end

local function load_privacy(uid)
    local p = context.privacy_cache[uid]
    if not p then
        p = { relation_privacy = 0, card_shows = {} }
        local raw, r_err = redis_call("GET", PRIVACY_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                p.relation_privacy = tonumber(decoded.relation_privacy) or 0
                p.card_shows = type(decoded.card_shows) == "table" and decoded.card_shows or {}
            end
        end
        if not r_err then
            context.privacy_cache[uid] = p
        end
        return p, r_err ~= nil
    end
    return p, false
end

local function save_privacy(uid, p)
    context.privacy_cache[uid] = p
    redis_call("SET", PRIVACY_KEY_PREFIX .. tostring(uid), jencode(p))
end

local function count_user_relation_slots(uid, rel_type)
    local relations = Friendmgr.GetRelations(uid)
    if not relations then return 0 end
    local cnt = 0
    for fuid, rval in pairs(relations) do
        if rval >= FriendDef.FriendRelationValue.FriendStart
            and rval <= FriendDef.FriendRelationValue.FriendEnd then
            local pair = load_pair(uid, fuid)
            if (pair.relation_type or 0) == rel_type then
                cnt = cnt + 1
            end
        end
    end
    return cnt
end

local function clear_pair_relation_on_break(uid1, uid2)
    local pair, pkey = load_pair(uid1, uid2)
    if (pair.relation_type or 0) > 0 or (pair.unbind_expire_time or 0) > 0 then
        pair.relation_type = 0
        pair.relation_create_time = 0
        pair.unbind_expire_time = 0
        pair.unbind_requester_uid = 0
        save_pair(pkey, pair)
    end
    local ap1 = load_rel_applies(uid1)
    if ap1[uid2] then
        ap1[uid2] = nil
        save_rel_applies(uid1, ap1)
    end
    local ap2 = load_rel_applies(uid2)
    if ap2[uid1] then
        ap2[uid1] = nil
        save_rel_applies(uid2, ap2)
    end
end

local function notify_intimacy_change(uid, target_uid, add_val, pair, reason)
    local cfg = get_friend_cfg()
    local rel_type = pair.relation_type or 0
    local rel_lv = rel_type > 0 and FriendDef.CalcRelationLevel(pair.intimacy, cfg) or 0
    context.send_users({ uid }, {}, "Friend.OnIntimacyChanged", {
        target_uid = target_uid,
        add_intimacy = add_val or 0,
        new_intimacy = pair.intimacy or 0,
        relation_type = rel_type,
        relation_level = rel_lv,
        reason = reason or FriendDef.IntimacyReason.RelationChange,
    })
end

function Friendmgr.GetFriendRelation(uids)
    local res = Database.RedisGetFriendRelation(context.addr_db_redis, uids)
    if table.size(res) > 0 then
        for uid, relations in pairs(res) do
            context.user_relations[uid] = relations
        end
    end
end

function Friendmgr.SetFriendRelation(user_relations)
    local need_save = {}
    for uid, relations in pairs(user_relations) do
        context.user_relations[uid] = relations
        need_save[uid] = relations
    end
    if table.size(need_save) > 0 then
        Database.RedisSetFriendRelation(context.addr_db_redis, need_save)
    end
end

function Friendmgr.FriendOnline(uid)
    local relations = Friendmgr.GetRelations(uid)
    if not relations then
        return
    end

    local notify_uids = {}
    for friend_uid, relation_value in pairs(relations) do
        if relation_value >= FriendDef.FriendRelationValue.FriendStart
            and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
            table.insert(notify_uids, friend_uid)
        elseif relation_value == FriendDef.FriendRelationValue.Black then
            table.insert(notify_uids, friend_uid)
        end
    end
    context.send_users(notify_uids, {}, "Friend.OtherOnline", uid)
end

function Friendmgr.FriendOffline(uid)
    local relations = Friendmgr.GetRelations(uid)
    if not relations then
        return
    end

    local notify_uids = {}
    for friend_uid, relation_value in pairs(relations) do
        if relation_value >= FriendDef.FriendRelationValue.FriendStart
            and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
            table.insert(notify_uids, friend_uid)
        elseif relation_value == FriendDef.FriendRelationValue.Black then
            table.insert(notify_uids, friend_uid)
        end
    end
    context.send_users(notify_uids, {}, "Friend.OtherOffline", uid)
end

function Friendmgr.FriendInGame(uid)
    local relations = Friendmgr.GetRelations(uid)
    if not relations then
        return
    end

    local notify_uids = {}
    for friend_uid, relation_value in pairs(relations) do
        if relation_value >= FriendDef.FriendRelationValue.FriendStart
            and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
            table.insert(notify_uids, friend_uid)
        elseif relation_value == FriendDef.FriendRelationValue.Black then
            table.insert(notify_uids, friend_uid)
        end
    end
    context.send_users(notify_uids, {}, "Friend.OtherInGame", uid)
end

function Friendmgr.GetRelations(uid)
    if not context.user_relations[uid] then
        Friendmgr.GetFriendRelation({ uid })
    end
    if not context.user_relations[uid] then
        return nil
    else
        return context.user_relations[uid]
    end
end

function Friendmgr.SetRelations(user_relations)
    Friendmgr.SetFriendRelation(user_relations)
end

function Friendmgr.AddApply(data)
    local relations = Friendmgr.GetRelations(data.target_uid)
    if not relations then
        relations = {}
    end

    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return ErrorCode.ConfigError
    end

    local relation_value = relations[data.apply_data.uid]
    if relation_value then
        if relation_value >= FriendDef.FriendRelationValue.FriendStart
            and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
            return ErrorCode.FriendInFriendList
        elseif relation_value == FriendDef.FriendRelationValue.Black then
            return ErrorCode.FriendInBlackList
        else
            return ErrorCode.None
        end
    end

    local friend_num = 0
    local apply_num = 0
    for _, value in pairs(relations) do
        if value >= FriendDef.FriendRelationValue.FriendStart
            and value <= FriendDef.FriendRelationValue.FriendEnd then
            friend_num = friend_num + 1
        elseif value == FriendDef.FriendRelationValue.Apply then
            apply_num = apply_num + 1
        end
    end
    if friend_num >= friend_cfg.Friend_limit then
        return ErrorCode.FriendLimit
    end
    if apply_num >= friend_cfg.apply_limit then
        return ErrorCode.FriendApplyLimit
    end

    local query_field = {
        ProtoEnum.UserAttrType.is_online,
    }
    local user_attr = UserAttrLogic.QueryOtherUserAttr(context, data.target_uid, query_field)
    if not user_attr or not user_attr[ProtoEnum.UserAttrType.is_online] then
        return ErrorCode.UserNotExist
    end
    if user_attr[ProtoEnum.UserAttrType.is_online] ~= UserAttrDef.ONLINE_STATE.OFFLINE then
        context.send_user(data.target_uid, "Friend.OtherApplyFriend", data.apply_data)
    end

    relations[data.apply_data.uid] = FriendDef.FriendRelationValue.Apply

    local save_relastions = {}
    save_relastions[data.target_uid] = relations
    Friendmgr.SetRelations(save_relastions)

    return ErrorCode.None
end

function Friendmgr.AgreeApply(data)
    local relations_apply = Friendmgr.GetRelations(data.apply_uid)
    if not relations_apply then
        relations_apply = {}
    end

    local friend_cfg = GameCfg.FriendConfig[1]
    if not friend_cfg then
        return ErrorCode.ConfigError
    end

    local relation_value = relations_apply[data.from_uid]
    if relation_value then
        if relation_value >= FriendDef.FriendRelationValue.FriendStart
            and relation_value <= FriendDef.FriendRelationValue.FriendEnd then
            return ErrorCode.None
        elseif relation_value == FriendDef.FriendRelationValue.Black then
            return ErrorCode.FriendInBlackList
        end
    end

    local friend_num = 0
    for _, value in pairs(relations_apply) do
        if value >= FriendDef.FriendRelationValue.FriendStart
            and value <= FriendDef.FriendRelationValue.FriendEnd then
            friend_num = friend_num + 1
        end
    end
    if friend_num >= friend_cfg.Friend_limit then
        return ErrorCode.FriendLimit
    end

    local query_field = {
        ProtoEnum.UserAttrType.is_online,
    }
    local user_attr = UserAttrLogic.QueryOtherUserAttr(context, data.apply_uid, query_field)
    if not user_attr or not user_attr[ProtoEnum.UserAttrType.is_online] then
        return ErrorCode.UserNotExist
    end
    if user_attr[ProtoEnum.UserAttrType.is_online] ~= UserAttrDef.ONLINE_STATE.OFFLINE then
        context.send_user(data.apply_uid, "Friend.OtherAddFriend", data.from_uid)
    end

    local save_relastions = {}
    relations_apply[data.from_uid] = FriendDef.FriendRelationValue.FriendStart
    save_relastions[data.apply_uid] = relations_apply

    local relations_from = Friendmgr.GetRelations(data.from_uid)
    if not relations_from then
        relations_from = {}
    end
    relations_from[data.apply_uid] = FriendDef.FriendRelationValue.FriendStart
    save_relastions[data.from_uid] = relations_from

    Friendmgr.SetRelations(save_relastions)
    return ErrorCode.None
end

function Friendmgr.RefuseApply(data)
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local relations_from = Friendmgr.GetRelations(data.from_uid)
    if not relations_from then
        relations_from = {}
    end

    if not relations_from[data.apply_uid]
        or relations_from[data.apply_uid] ~= FriendDef.FriendRelationValue.Apply then
        return
    end

    local query_field = {
        ProtoEnum.UserAttrType.is_online,
    }
    local user_attr = UserAttrLogic.QueryOtherUserAttr(context, data.apply_uid, query_field)
    if user_attr and user_attr[ProtoEnum.UserAttrType.is_online] ~= UserAttrDef.ONLINE_STATE.OFFLINE then
        context.send_user(data.apply_uid, "Friend.OtherRefuseFriend", data.from_uid)
    end

    local save_relastions = {}
    relations_from[data.apply_uid] = nil
    save_relastions[data.from_uid] = relations_from

    Friendmgr.SetRelations(save_relastions)
end

function Friendmgr.DelFriend(data)
    local need_notify_del = false
    do
        local scope <close> = lock()
        local relations_from = Friendmgr.GetRelations(data.from_uid) or {}
        if relations_from[data.del_uid]
            and relations_from[data.del_uid] >= FriendDef.FriendRelationValue.FriendStart
            and relations_from[data.del_uid] <= FriendDef.FriendRelationValue.FriendEnd then
            relations_from[data.del_uid] = nil
        end
        local relations_del = Friendmgr.GetRelations(data.del_uid) or {}
        if relations_del[data.from_uid]
            and relations_del[data.from_uid] >= FriendDef.FriendRelationValue.FriendStart
            and relations_del[data.from_uid] <= FriendDef.FriendRelationValue.FriendEnd then
            relations_del[data.from_uid] = nil
            need_notify_del = true
        end

        local save_relastions = {}
        save_relastions[data.from_uid] = relations_from
        save_relastions[data.del_uid] = relations_del
        Friendmgr.SetRelations(save_relastions)
        clear_pair_relation_on_break(data.from_uid, data.del_uid)
    end
    if need_notify_del then
        local query_field = {
            ProtoEnum.UserAttrType.is_online,
        }
        local user_attr = UserAttrLogic.QueryOtherUserAttr(context, data.del_uid, query_field)
        if user_attr and user_attr[ProtoEnum.UserAttrType.is_online] ~= UserAttrDef.ONLINE_STATE.OFFLINE then
            context.send_user(data.del_uid, "Friend.OtherDelFriend", data.from_uid)
        end
    end
end

function Friendmgr.AddBlack(data)
    local scope <close> = lock()
    local relations_from = Friendmgr.GetRelations(data.from_uid)
    if not relations_from then
        relations_from = {}
    end
    relations_from[data.black_uid] = FriendDef.FriendRelationValue.Black

    local save_relastions = {}
    save_relastions[data.from_uid] = relations_from
    Friendmgr.SetRelations(save_relastions)
    clear_pair_relation_on_break(data.from_uid, data.black_uid)
end

function Friendmgr.DelBlack(data)
    local scope <close> = lock()
    local relations_from = Friendmgr.GetRelations(data.from_uid)
    if not relations_from then
        relations_from = {}
    end
    relations_from[data.black_uid] = nil

    local save_relastions = {}
    save_relastions[data.from_uid] = relations_from
    Friendmgr.SetRelations(save_relastions)
end

function Friendmgr.GetUserIntimacySnapshot(uid)
    local scope <close> = lock()
    local cfg = get_friend_cfg()
    local today = FriendDef.GetDayId(moon.time())
    local privacy = load_privacy(uid)
    local relations = Friendmgr.GetRelations(uid) or {}
    local pairs_map = {}

    for fuid, rval in pairs(relations) do
        if rval >= FriendDef.FriendRelationValue.FriendStart
            and rval <= FriendDef.FriendRelationValue.FriendEnd then
            local pair = load_pair(uid, fuid)
            local is_a = (uid == pair.uid_a)
            local gifted_day = is_a and (pair.daily_gift_day_a or 0) or (pair.daily_gift_day_b or 0)
            local rel_type = pair.relation_type or 0
            pairs_map[fuid] = {
                intimacy = pair.intimacy or 0,
                week_intimacy = pair.week_intimacy or 0,
                relation_type = rel_type,
                relation_level = rel_type > 0 and FriendDef.CalcRelationLevel(pair.intimacy, cfg) or 0,
                relation_create_time = pair.relation_create_time or 0,
                unbind_expire_time = pair.unbind_expire_time or 0,
                unbind_requester_uid = pair.unbind_requester_uid or 0,
                gifted_today = (gifted_day == today),
                show_on_card = privacy.card_shows[tostring(fuid)] == true,
            }
        end
    end

    local applies = load_rel_applies(uid)
    local recent = load_recent(uid)
    return {
        pairs = pairs_map,
        relation_applies = applies,
        recent_players = recent,
        relation_privacy = privacy.relation_privacy or 0,
    }
end

function Friendmgr.DailyGift(data)
    local scope <close> = lock()
    local uid = data.uid
    local target_uid = data.target_uid
    if not uid or not target_uid or uid == target_uid then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    if not is_friend_pair(uid, target_uid) then
        return { code = ErrorCode.ParamInvalid, error = "对方不是您的好友" }
    end
    local cfg = get_friend_cfg()
    local add_val = cfg.intimacy_daily_gift_add or 2
    local today = FriendDef.GetDayId(moon.time())
    local pair, pkey, r_err = load_pair(uid, target_uid)
    if r_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    local is_a = (uid == pair.uid_a)
    if is_a then
        if (pair.daily_gift_day_a or 0) == today then
            return { code = ErrorCode.ParamInvalid, error = "今日已向该好友赠送过香火" }
        end
        pair.daily_gift_day_a = today
    else
        if (pair.daily_gift_day_b or 0) == today then
            return { code = ErrorCode.ParamInvalid, error = "今日已向该好友赠送过香火" }
        end
        pair.daily_gift_day_b = today
    end
    pair.intimacy = (pair.intimacy or 0) + add_val
    save_pair(pkey, pair)

    notify_intimacy_change(uid, target_uid, add_val, pair, FriendDef.IntimacyReason.DailyGift)
    notify_intimacy_change(target_uid, uid, add_val, pair, FriendDef.IntimacyReason.DailyGift)
    return { code = ErrorCode.None, add_intimacy = add_val, new_intimacy = pair.intimacy }
end

function Friendmgr.SendItemGift(data)
    local scope <close> = lock()
    local uid = data.uid
    local target_uid = data.target_uid
    local add_val = tonumber(data.add_intimacy) or 0
    if not uid or not target_uid or uid == target_uid or add_val <= 0 then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    if not is_friend_pair(uid, target_uid) then
        return { code = ErrorCode.ParamInvalid, error = "对方不是您的好友" }
    end
    -- 亲密道具不占对局周上限
    local pair, pkey, r_err = load_pair(uid, target_uid)
    if r_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    pair.intimacy = (pair.intimacy or 0) + add_val
    save_pair(pkey, pair)

    notify_intimacy_change(uid, target_uid, add_val, pair, FriendDef.IntimacyReason.ItemGift)
    notify_intimacy_change(target_uid, uid, add_val, pair, FriendDef.IntimacyReason.ItemGift)
    return { code = ErrorCode.None, add_intimacy = add_val, new_intimacy = pair.intimacy }
end

function Friendmgr.ApplyRelation(data)
    local scope <close> = lock()
    local uid = data.uid
    local target_uid = data.target_uid
    local rel_type = tonumber(data.relation_type) or 0
    if not uid or not target_uid or uid == target_uid or not FriendDef.IsValidRelationType(rel_type) then
        return { code = ErrorCode.ParamInvalid, error = "关系类型无效" }
    end
    if not is_friend_pair(uid, target_uid) then
        return { code = ErrorCode.ParamInvalid, error = "双方不是好友" }
    end
    local cfg = get_friend_cfg()
    local min_need = cfg.intimacy_min_build or 100
    local pair, _, r_err = load_pair(uid, target_uid)
    if r_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if (pair.intimacy or 0) < min_need then
        return { code = ErrorCode.ParamInvalid, error = string.format("亲密度需达到%d才可建立关系", min_need) }
    end
    if (pair.relation_type or 0) > 0 then
        return { code = ErrorCode.ParamInvalid, error = "双方已建立亲密关系" }
    end
    local limit = FriendDef.GetRelationLimit(rel_type, cfg)
    if count_user_relation_slots(uid, rel_type) >= limit then
        return { code = ErrorCode.ParamInvalid, error = "您的该关系槽位已满" }
    end
    if count_user_relation_slots(target_uid, rel_type) >= limit then
        return { code = ErrorCode.ParamInvalid, error = "对方的该关系槽位已满" }
    end

    local applies = load_rel_applies(target_uid)
    applies[uid] = {
        uid = uid,
        relation_type = rel_type,
        apply_time = moon.time(),
        nick_name = data.nick_name or "",
        head_icon = data.head_icon or 0,
        head_frame = data.head_frame or 0,
    }
    save_rel_applies(target_uid, applies)
    notify_intimacy_change(target_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
    return { code = ErrorCode.None }
end

function Friendmgr.DealRelationApply(data)
    local scope <close> = lock()
    local uid = data.uid
    local quest_uid = data.quest_uid
    local deal_type = tonumber(data.deal_type) or 0
    if not uid or not quest_uid or (deal_type ~= 1 and deal_type ~= 2) then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    local applies, ap_err = load_rel_applies(uid)
    if ap_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    local req_entry = applies[quest_uid]
    if not req_entry then
        return { code = ErrorCode.ParamInvalid, error = "亲密关系申请不存在或已过期" }
    end
    local rel_type = req_entry.relation_type or 0
    applies[quest_uid] = nil
    save_rel_applies(uid, applies)

    if deal_type == 2 then
        return { code = ErrorCode.None, relation_type = 0 }
    end

    if not is_friend_pair(uid, quest_uid) then
        return { code = ErrorCode.ParamInvalid, error = "双方已不是好友" }
    end
    local cfg = get_friend_cfg()
    local limit = FriendDef.GetRelationLimit(rel_type, cfg)
    if count_user_relation_slots(uid, rel_type) >= limit then
        return { code = ErrorCode.ParamInvalid, error = "您的该关系槽位已满" }
    end
    if count_user_relation_slots(quest_uid, rel_type) >= limit then
        return { code = ErrorCode.ParamInvalid, error = "对方的该关系槽位已满" }
    end

    local pair, pkey, r_err = load_pair(uid, quest_uid)
    if r_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if (pair.relation_type or 0) > 0 then
        return { code = ErrorCode.ParamInvalid, error = "双方已存在亲密关系" }
    end
    pair.relation_type = rel_type
    pair.relation_create_time = moon.time()
    pair.unbind_expire_time = 0
    pair.unbind_requester_uid = 0
    save_pair(pkey, pair)

    -- 若为道侣，默认开启双方名片展示
    if rel_type == FriendDef.RelationType.DaoLv then
        local p1 = load_privacy(uid)
        p1.card_shows[tostring(quest_uid)] = true
        save_privacy(uid, p1)
        local p2 = load_privacy(quest_uid)
        p2.card_shows[tostring(uid)] = true
        save_privacy(quest_uid, p2)
    end

    notify_intimacy_change(uid, quest_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
    notify_intimacy_change(quest_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
    return { code = ErrorCode.None, relation_type = rel_type }
end

function Friendmgr.UnbindRelation(data)
    local scope <close> = lock()
    local uid = data.uid
    local target_uid = data.target_uid
    local op_type = tonumber(data.op_type) or 1
    if not uid or not target_uid or uid == target_uid then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    local pair, pkey, r_err = load_pair(uid, target_uid)
    if r_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if (pair.relation_type or 0) == 0 then
        return { code = ErrorCode.ParamInvalid, error = "双方当前无亲密关系" }
    end

    if op_type == 2 then
        -- 撤销己方发起的解除申请
        if (pair.unbind_requester_uid or 0) ~= uid then
            return { code = ErrorCode.ParamInvalid, error = "无权撤销对方发起的解除申请" }
        end
        pair.unbind_expire_time = 0
        pair.unbind_requester_uid = 0
        save_pair(pkey, pair)
        notify_intimacy_change(uid, target_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        notify_intimacy_change(target_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        return { code = ErrorCode.None, unbind_expire_time = 0 }
    end

    -- op_type == 1：若对方已发起解除则双方确认立即解除；否则进入24h等待自动解除（保留亲密度）
    if (pair.unbind_requester_uid or 0) == target_uid then
        pair.relation_type = 0
        pair.relation_create_time = 0
        pair.unbind_expire_time = 0
        pair.unbind_requester_uid = 0
        save_pair(pkey, pair)
        notify_intimacy_change(uid, target_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        notify_intimacy_change(target_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        return { code = ErrorCode.None, unbind_expire_time = 0 }
    end

    local cfg = get_friend_cfg()
    local wait_sec = cfg.relation_unbind_wait_sec or 86400
    pair.unbind_requester_uid = uid
    pair.unbind_expire_time = moon.time() + wait_sec
    save_pair(pkey, pair)
    notify_intimacy_change(uid, target_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
    notify_intimacy_change(target_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
    return { code = ErrorCode.None, unbind_expire_time = pair.unbind_expire_time }
end

function Friendmgr.SetRelationShow(data)
    local scope <close> = lock()
    local uid = data.uid
    local set_type = tonumber(data.set_type) or 0
    if not uid then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    local p, p_err = load_privacy(uid)
    if p_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if set_type == 1 then
        p.relation_privacy = (tonumber(data.relation_privacy) or 0) == 1 and 1 or 0
        save_privacy(uid, p)
        return { code = ErrorCode.None, relation_privacy = p.relation_privacy, target_uid = 0, show_on_card = false }
    elseif set_type == 2 then
        local target_uid = tonumber(data.target_uid) or 0
        if target_uid <= 0 then
            return { code = ErrorCode.ParamInvalid, error = "目标玩家无效" }
        end
        p.card_shows[tostring(target_uid)] = (data.show_on_card == true)
        save_privacy(uid, p)
        return { code = ErrorCode.None, relation_privacy = p.relation_privacy, target_uid = target_uid, show_on_card = (data.show_on_card == true) }
    end
    return { code = ErrorCode.ParamInvalid, error = "设置类型无效" }
end

function Friendmgr.GetRelationProfile(data)
    local requester_uid = data.uid
    local target_uid = data.target_uid
    if not target_uid or target_uid <= 0 then
        return { code = ErrorCode.ParamInvalid, error = "参数无效" }
    end
    local list = {}
    local query_uids = {}
    local rel_priv = 0
    do
        local scope <close> = lock()
        local privacy = load_privacy(target_uid)
        rel_priv = privacy.relation_privacy or 0
        local is_self = (requester_uid == target_uid)
        if not is_self and rel_priv == 1 then
            return { code = ErrorCode.None, target_uid = target_uid, relation_privacy = 1, relations = {} }
        end

        local cfg = get_friend_cfg()
        local rel_map = Friendmgr.GetRelations(target_uid) or {}
        for fuid, rval in pairs(rel_map) do
            if rval >= FriendDef.FriendRelationValue.FriendStart
                and rval <= FriendDef.FriendRelationValue.FriendEnd then
                local pair = load_pair(target_uid, fuid)
                if (pair.relation_type or 0) > 0 then
                    table.insert(query_uids, fuid)
                    table.insert(list, {
                        uid = fuid,
                        nick_name = "",
                        head_icon = 0,
                        head_frame = 0,
                        relation_type = pair.relation_type,
                        relation_level = FriendDef.CalcRelationLevel(pair.intimacy, cfg),
                        intimacy = pair.intimacy or 0,
                        show_on_card = privacy.card_shows[tostring(fuid)] == true,
                    })
                end
            end
        end
    end
    if #query_uids > 0 then
        local attrs = UserAttrLogic.QueryOtherUsersSimpleAttr(context, query_uids)
        if attrs then
            for _, item in ipairs(list) do
                local attr = attrs[item.uid]
                if attr then
                    item.nick_name = attr.nick_name or ""
                    item.head_icon = attr.head_icon or 0
                    item.head_frame = attr.head_frame or 0
                end
            end
        end
    end
    return {
        code = ErrorCode.None,
        target_uid = target_uid,
        relation_privacy = rel_priv,
        relations = list,
    }
end

-- PVE同房 / PVPVE同squad_id 完局回调：记录最近同玩 + 同队好友结算亲密度
function Friendmgr.OnMatchFinished(data)
    if type(data) ~= "table" or type(data.squads) ~= "table" then
        return
    end
    local cfg = get_friend_cfg()
    local is_pvpve = (data.is_pvpve == true)
    local duration_sec = tonumber(data.duration_sec) or 0
    local min_pve_sec = cfg.pve_min_settle_sec or 180
    local min_pvpve_sec = cfg.pvpve_min_settle_sec or 90
    local week_limit = cfg.intimacy_week_limit or 2000
    local recent_limit = cfg.recent_player_limit or 20
    local now = moon.time()

    -- 收集所有参与玩家的基础信息用于写入最近同玩(在加锁前查询外部属性，避免持锁跨服务等待)
    local all_uids_set = {}
    local all_uids = {}
    for _, sq in ipairs(data.squads) do
        for _, m in ipairs(sq.members or {}) do
            local u = tonumber(m.uid) or 0
            if u > 0 and not all_uids_set[u] then
                all_uids_set[u] = true
                table.insert(all_uids, u)
            end
        end
    end
    local simple_attrs = #all_uids > 0 and UserAttrLogic.QueryOtherUsersSimpleAttr(context, all_uids) or {}

    local scope <close> = lock()
    for _, sq in ipairs(data.squads) do
        local members = sq.members or {}
        if #members >= 2 then
            -- 1) 写入同队「最近同玩」（绝不跨小队）
            for i = 1, #members do
                local uid_i = tonumber(members[i].uid) or 0
                if uid_i > 0 then
                    local rec, rec_err = load_recent(uid_i)
                    if not rec_err then
                        for j = 1, #members do
                            local uid_j = tonumber(members[j].uid) or 0
                            if uid_j > 0 and uid_j ~= uid_i then
                                -- 去重后插到队首
                                for idx = #rec, 1, -1 do
                                    if rec[idx].uid == uid_j then
                                        table.remove(rec, idx)
                                    end
                                end
                                local attr_j = simple_attrs and simple_attrs[uid_j] or nil
                                table.insert(rec, 1, {
                                    uid = uid_j,
                                    nick_name = (attr_j and attr_j.nick_name) or "",
                                    head_icon = (attr_j and attr_j.head_icon) or 0,
                                    head_frame = (attr_j and attr_j.head_frame) or 0,
                                    account_level = (attr_j and attr_j.account_level) or 0,
                                    guild_name = (attr_j and attr_j.guild_name) or "",
                                    game_mode = tonumber(data.game_mode) or 0,
                                    chapter = tonumber(data.chapter) or 0,
                                    difficulty = tonumber(data.difficulty) or 0,
                                    play_time = now,
                                })
                            end
                        end
                        while #rec > recent_limit do
                            table.remove(rec)
                        end
                        save_recent(uid_i, rec)
                    end
                end
            end

            -- 2) 同队好友两两结算亲密度（严格仅限同队且满足最短有效对局时长或真实成功撤离，防开局秒退/自杀刷分）
            local any_evacuated = false
            if is_pvpve then
                for _, m in ipairs(members) do
                    if m.evacuated == true then
                        any_evacuated = true
                        break
                    end
                end
            end
            local allow_intimacy = is_pvpve and (any_evacuated or duration_sec >= min_pvpve_sec) or (not is_pvpve and duration_sec >= min_pve_sec)
            if allow_intimacy then
                for i = 1, #members - 1 do
                    for j = i + 1, #members do
                        local mi, mj = members[i], members[j]
                        local uid_i, uid_j = tonumber(mi.uid) or 0, tonumber(mj.uid) or 0
                        if uid_i > 0 and uid_j > 0 and is_friend_pair(uid_i, uid_j) then
                            local base_add = is_pvpve and (cfg.intimacy_pvpve_add or 8) or (cfg.intimacy_pve_add or 6)
                            if is_pvpve and mi.evacuated == true and mj.evacuated == true then
                                base_add = base_add + (cfg.intimacy_pvpve_evac_bonus or 4)
                            end
                            local pair, pkey, r_err = load_pair(uid_i, uid_j)
                            if not r_err then
                                local remain = math.max(0, week_limit - (pair.week_intimacy or 0))
                                local real_add = math.min(base_add, remain)
                                if real_add > 0 then
                                    pair.intimacy = (pair.intimacy or 0) + real_add
                                    pair.week_intimacy = (pair.week_intimacy or 0) + real_add
                                    save_pair(pkey, pair)
                                    local reason = is_pvpve and FriendDef.IntimacyReason.PVPVE or FriendDef.IntimacyReason.PVE
                                    notify_intimacy_change(uid_i, uid_j, real_add, pair, reason)
                                    notify_intimacy_change(uid_j, uid_i, real_add, pair, reason)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

function Friendmgr.Shutdown()
    -- for _, n in pairs(context.rooms) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Friendmgr

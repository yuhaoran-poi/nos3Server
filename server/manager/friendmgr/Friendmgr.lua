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
    if context.addr_db_game and context.addr_db_game > 0 then
        local ddls = {
            [[
                CREATE TABLE IF NOT EXISTS friend_intimacy_pairs (
                    pair_key VARCHAR(48) NOT NULL,
                    uid_a BIGINT NOT NULL DEFAULT 0,
                    uid_b BIGINT NOT NULL DEFAULT 0,
                    intimacy INT NOT NULL DEFAULT 0,
                    week_id INT NOT NULL DEFAULT 0,
                    week_intimacy INT NOT NULL DEFAULT 0,
                    relation_type TINYINT NOT NULL DEFAULT 0,
                    relation_create_time BIGINT NOT NULL DEFAULT 0,
                    unbind_expire_time BIGINT NOT NULL DEFAULT 0,
                    unbind_requester_uid BIGINT NOT NULL DEFAULT 0,
                    daily_gift_day_a INT NOT NULL DEFAULT 0,
                    daily_gift_day_b INT NOT NULL DEFAULT 0,
                    update_time TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
                    PRIMARY KEY (pair_key),
                    INDEX idx_uid_a (uid_a),
                    INDEX idx_uid_b (uid_b)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ]],
            [[
                CREATE TABLE IF NOT EXISTS friend_relation_applies (
                    target_uid BIGINT NOT NULL,
                    applies_json LONGTEXT,
                    update_time TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
                    PRIMARY KEY (target_uid)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ]],
            [[
                CREATE TABLE IF NOT EXISTS friend_relation_privacy (
                    uid BIGINT NOT NULL,
                    relation_privacy TINYINT NOT NULL DEFAULT 0,
                    card_shows_json LONGTEXT,
                    update_time TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
                    PRIMARY KEY (uid)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ]],
            [[
                CREATE TABLE IF NOT EXISTS friend_recent_players (
                    uid BIGINT NOT NULL,
                    recent_json LONGTEXT,
                    update_time TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
                    PRIMARY KEY (uid)
                ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
            ]],
        }
        for idx, ddl in ipairs(ddls) do
            local r = moon.call("lua", context.addr_db_game, ddl)
            if not r or r.badresult then
                moon.error(string.format("[Friendmgr] ensure table #%d failed: %s", idx, tostring(r and r.message)))
            end
        end
    end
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

local function sql_escape(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("%z", ""))
end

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

local function db_query(sql)
    if not context.addr_db_game or context.addr_db_game == 0 then
        return nil, "no_db_game"
    end
    local ok, res, err = pcall(moon.call, "lua", context.addr_db_game, sql)
    if not ok or not res or res.badresult then
        moon.error("[Friendmgr] db_query err:", ok and (res and res.message or err) or res)
        return nil, tostring(ok and (res and res.message or err) or res)
    end
    return res, nil
end

local function db_exec_async(sql)
    if not context.addr_db_game or context.addr_db_game == 0 then
        return
    end
    moon.async(function()
        local ok, res, err = pcall(moon.call, "lua", context.addr_db_game, sql)
        if not ok or not res or res.badresult then
            moon.error("[Friendmgr] db_exec_async err:", ok and (res and res.message or err) or res)
        end
    end)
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

local save_pair, load_privacy, save_privacy, notify_intimacy_change

local function clear_card_shows_between(uid1, uid2)
    local p1, err1 = load_privacy(uid1)
    if not err1 and p1 and p1.card_shows and p1.card_shows[tostring(uid2)] ~= nil then
        p1.card_shows[tostring(uid2)] = nil
        save_privacy(uid1, p1)
    end
    local p2, err2 = load_privacy(uid2)
    if not err2 and p2 and p2.card_shows and p2.card_shows[tostring(uid1)] ~= nil then
        p2.card_shows[tostring(uid1)] = nil
        save_privacy(uid2, p2)
    end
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
        end
        if not pair then
            local rows, db_err = db_query(string.format(
                "SELECT uid_a, uid_b, intimacy, week_id, week_intimacy, relation_type, relation_create_time, unbind_expire_time, unbind_requester_uid, daily_gift_day_a, daily_gift_day_b FROM friend_intimacy_pairs WHERE pair_key = '%s' LIMIT 1;",
                sql_escape(pkey)))
            if rows and #rows > 0 then
                local r = rows[1]
                pair = {
                    uid_a = tonumber(r.uid_a) or uid_a,
                    uid_b = tonumber(r.uid_b) or uid_b,
                    intimacy = tonumber(r.intimacy) or 0,
                    week_id = tonumber(r.week_id) or FriendDef.GetWeekId(moon.time()),
                    week_intimacy = tonumber(r.week_intimacy) or 0,
                    relation_type = tonumber(r.relation_type) or 0,
                    relation_create_time = tonumber(r.relation_create_time) or 0,
                    unbind_expire_time = tonumber(r.unbind_expire_time) or 0,
                    unbind_requester_uid = tonumber(r.unbind_requester_uid) or 0,
                    daily_gift_day_a = tonumber(r.daily_gift_day_a) or 0,
                    daily_gift_day_b = tonumber(r.daily_gift_day_b) or 0,
                }
                if not r_err then
                    redis_call("SET", PAIR_KEY_PREFIX .. pkey, jencode(pair))
                end
            elseif r_err and db_err then
                transient_err = true
            end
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
        if not transient_err then
            context.pair_cache[pkey] = pair
        end
    end

    -- 懒刷新自然周计数与已到期24h解除
    local now = moon.time()
    local cur_week = FriendDef.GetWeekId(now)
    local dirty = false
    local expired_unbind = false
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
        expired_unbind = true
    end
    if dirty and not transient_err then
        save_pair(pkey, pair)
        if expired_unbind then
            clear_card_shows_between(pair.uid_a or uid_a, pair.uid_b or uid_b)
            notify_intimacy_change(pair.uid_a or uid_a, pair.uid_b or uid_b, 0, pair, FriendDef.IntimacyReason.RelationChange)
            notify_intimacy_change(pair.uid_b or uid_b, pair.uid_a or uid_a, 0, pair, FriendDef.IntimacyReason.RelationChange)
        end
    end
    return pair, pkey, transient_err
end

save_pair = function(pkey, pair)
    context.pair_cache[pkey] = pair
    redis_call("SET", PAIR_KEY_PREFIX .. pkey, jencode(pair))
    db_exec_async(string.format([[
        INSERT INTO friend_intimacy_pairs (
            pair_key, uid_a, uid_b, intimacy, week_id, week_intimacy,
            relation_type, relation_create_time, unbind_expire_time, unbind_requester_uid,
            daily_gift_day_a, daily_gift_day_b
        ) VALUES ('%s', %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d)
        ON DUPLICATE KEY UPDATE
            intimacy = VALUES(intimacy),
            week_id = VALUES(week_id),
            week_intimacy = VALUES(week_intimacy),
            relation_type = VALUES(relation_type),
            relation_create_time = VALUES(relation_create_time),
            unbind_expire_time = VALUES(unbind_expire_time),
            unbind_requester_uid = VALUES(unbind_requester_uid),
            daily_gift_day_a = VALUES(daily_gift_day_a),
            daily_gift_day_b = VALUES(daily_gift_day_b);
    ]],
        sql_escape(pkey),
        tonumber(pair.uid_a) or 0,
        tonumber(pair.uid_b) or 0,
        tonumber(pair.intimacy) or 0,
        tonumber(pair.week_id) or 0,
        tonumber(pair.week_intimacy) or 0,
        tonumber(pair.relation_type) or 0,
        tonumber(pair.relation_create_time) or 0,
        tonumber(pair.unbind_expire_time) or 0,
        tonumber(pair.unbind_requester_uid) or 0,
        tonumber(pair.daily_gift_day_a) or 0,
        tonumber(pair.daily_gift_day_b) or 0))
end

local function load_rel_applies(uid)
    local applies = context.rel_applies_cache[uid]
    if not applies then
        applies = {}
        local loaded = false
        local raw, r_err = redis_call("GET", REL_APPLY_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                loaded = true
                for k, v in pairs(decoded) do
                    local nk = tonumber(k)
                    if nk and type(v) == "table" then
                        applies[nk] = v
                    end
                end
            end
        end
        if not loaded then
            local rows, db_err = db_query(string.format(
                "SELECT applies_json FROM friend_relation_applies WHERE target_uid = %d LIMIT 1;",
                tonumber(uid) or 0))
            if rows and #rows > 0 and type(rows[1].applies_json) == "string" and rows[1].applies_json ~= "" then
                local ok, decoded = pcall(jdecode, rows[1].applies_json)
                if ok and type(decoded) == "table" then
                    loaded = true
                    for k, v in pairs(decoded) do
                        local nk = tonumber(k)
                        if nk and type(v) == "table" then
                            applies[nk] = v
                        end
                    end
                    if not r_err then
                        redis_call("SET", REL_APPLY_KEY_PREFIX .. tostring(uid), rows[1].applies_json)
                    end
                end
            elseif r_err and db_err then
                return applies, true
            end
        end
        context.rel_applies_cache[uid] = applies
        return applies, false
    end
    return applies, false
end

local function save_rel_applies(uid, applies)
    context.rel_applies_cache[uid] = applies
    local out = {}
    for k, v in pairs(applies) do
        out[tostring(k)] = v
    end
    local encoded = jencode(out)
    redis_call("SET", REL_APPLY_KEY_PREFIX .. tostring(uid), encoded)
    db_exec_async(string.format([[
        INSERT INTO friend_relation_applies (target_uid, applies_json)
        VALUES (%d, '%s')
        ON DUPLICATE KEY UPDATE applies_json = VALUES(applies_json);
    ]], tonumber(uid) or 0, sql_escape(encoded)))
end

local function load_recent(uid)
    local list = context.recent_cache[uid]
    if not list then
        list = {}
        local loaded = false
        local raw, r_err = redis_call("GET", RECENT_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                loaded = true
                list = decoded
            end
        end
        if not loaded then
            local rows, db_err = db_query(string.format(
                "SELECT recent_json FROM friend_recent_players WHERE uid = %d LIMIT 1;",
                tonumber(uid) or 0))
            if rows and #rows > 0 and type(rows[1].recent_json) == "string" and rows[1].recent_json ~= "" then
                local ok, decoded = pcall(jdecode, rows[1].recent_json)
                if ok and type(decoded) == "table" then
                    loaded = true
                    list = decoded
                    if not r_err then
                        redis_call("SET", RECENT_KEY_PREFIX .. tostring(uid), rows[1].recent_json)
                    end
                end
            elseif r_err and db_err then
                return list, true
            end
        end
        context.recent_cache[uid] = list
        return list, false
    end
    return list, false
end

local function save_recent(uid, list)
    context.recent_cache[uid] = list
    local encoded = jencode(list)
    redis_call("SET", RECENT_KEY_PREFIX .. tostring(uid), encoded)
    db_exec_async(string.format([[
        INSERT INTO friend_recent_players (uid, recent_json)
        VALUES (%d, '%s')
        ON DUPLICATE KEY UPDATE recent_json = VALUES(recent_json);
    ]], tonumber(uid) or 0, sql_escape(encoded)))
end

load_privacy = function(uid)
    local p = context.privacy_cache[uid]
    if not p then
        p = { relation_privacy = 0, card_shows = {} }
        local loaded = false
        local raw, r_err = redis_call("GET", PRIVACY_KEY_PREFIX .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, decoded = pcall(jdecode, raw)
            if ok and type(decoded) == "table" then
                loaded = true
                p.relation_privacy = tonumber(decoded.relation_privacy) or 0
                p.card_shows = type(decoded.card_shows) == "table" and decoded.card_shows or {}
            end
        end
        if not loaded then
            local rows, db_err = db_query(string.format(
                "SELECT relation_privacy, card_shows_json FROM friend_relation_privacy WHERE uid = %d LIMIT 1;",
                tonumber(uid) or 0))
            if rows and #rows > 0 then
                loaded = true
                p.relation_privacy = tonumber(rows[1].relation_privacy) or 0
                if type(rows[1].card_shows_json) == "string" and rows[1].card_shows_json ~= "" then
                    local ok, cs = pcall(jdecode, rows[1].card_shows_json)
                    if ok and type(cs) == "table" then
                        p.card_shows = cs
                    end
                end
                if not r_err then
                    redis_call("SET", PRIVACY_KEY_PREFIX .. tostring(uid), jencode(p))
                end
            elseif r_err and db_err then
                return p, true
            end
        end
        context.privacy_cache[uid] = p
        return p, false
    end
    return p, false
end

save_privacy = function(uid, p)
    context.privacy_cache[uid] = p
    redis_call("SET", PRIVACY_KEY_PREFIX .. tostring(uid), jencode(p))
    db_exec_async(string.format([[
        INSERT INTO friend_relation_privacy (uid, relation_privacy, card_shows_json)
        VALUES (%d, %d, '%s')
        ON DUPLICATE KEY UPDATE
            relation_privacy = VALUES(relation_privacy),
            card_shows_json = VALUES(card_shows_json);
    ]],
        tonumber(uid) or 0,
        tonumber(p.relation_privacy) or 0,
        sql_escape(jencode(p.card_shows or {}))))
end

local function count_user_relation_slots(uid, rel_type)
    local candidate_uids = {}
    local seen_uids = {}
    local relations = Friendmgr.GetRelations(uid)
    if relations and next(relations) ~= nil then
        for fuid, rval in pairs(relations) do
            if rval >= FriendDef.FriendRelationValue.FriendStart
                and rval <= FriendDef.FriendRelationValue.FriendEnd then
                seen_uids[fuid] = true
                table.insert(candidate_uids, fuid)
            end
        end
    else
        -- Redis 冷启动且目标玩家尚未上线时，从 MySQL friend_intimacy_pairs 回源候选关系对并经 load_pair 懒清理过期解除
        local num_uid = tonumber(uid) or 0
        local rows = db_query(string.format(
            "SELECT uid_a, uid_b FROM friend_intimacy_pairs WHERE (uid_a = %d OR uid_b = %d) AND relation_type = %d;",
            num_uid, num_uid, tonumber(rel_type) or 0))
        if rows then
            for _, r in ipairs(rows) do
                local ua = tonumber(r.uid_a) or 0
                local ub = tonumber(r.uid_b) or 0
                local fuid = (ua == num_uid) and ub or ua
                if fuid > 0 and not seen_uids[fuid] then
                    seen_uids[fuid] = true
                    table.insert(candidate_uids, fuid)
                end
            end
        end
    end

    local cnt = 0
    for _, fuid in ipairs(candidate_uids) do
        local pair = load_pair(uid, fuid)
        if (pair.relation_type or 0) == rel_type then
            cnt = cnt + 1
        end
    end
    return cnt
end

local function clear_pair_relation_on_break(uid1, uid2)
    local pair, pkey = load_pair(uid1, uid2)
    local had_rel_or_unbind = ((pair.relation_type or 0) > 0 or (pair.unbind_expire_time or 0) > 0)
    if had_rel_or_unbind then
        pair.relation_type = 0
        pair.relation_create_time = 0
        pair.unbind_expire_time = 0
        pair.unbind_requester_uid = 0
        save_pair(pkey, pair)
    end
    clear_card_shows_between(uid1, uid2)
    local ap1 = load_rel_applies(uid1)
    local had_ap1 = ap1[uid2] ~= nil
    if had_ap1 then
        ap1[uid2] = nil
        save_rel_applies(uid1, ap1)
    end
    local ap2 = load_rel_applies(uid2)
    local had_ap2 = ap2[uid1] ~= nil
    if had_ap2 then
        ap2[uid1] = nil
        save_rel_applies(uid2, ap2)
    end
    if had_rel_or_unbind or had_ap1 or had_ap2 then
        notify_intimacy_change(uid1, uid2, 0, pair, FriendDef.IntimacyReason.RelationChange)
        notify_intimacy_change(uid2, uid1, 0, pair, FriendDef.IntimacyReason.RelationChange)
    end
end

notify_intimacy_change = function(uid, target_uid, add_val, pair, reason)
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

function Friendmgr.FriendInRoom(uid)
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
    context.send_users(notify_uids, {}, "Friend.OtherInRoom", uid)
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

    local my_applies, my_ap_err = load_rel_applies(uid)
    if my_ap_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if my_applies[target_uid] then
        return { code = ErrorCode.ParamInvalid, error = "对方已向您发送结缘申请，请前往【收到的申请】处理" }
    end

    local applies, ap_err = load_rel_applies(target_uid)
    if ap_err then
        return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
    end
    if applies[uid] then
        return { code = ErrorCode.ParamInvalid, error = "已向该好友发送过结缘申请，请等待对方处理" }
    end
    local ap_cnt = 0
    for _ in pairs(applies) do
        ap_cnt = ap_cnt + 1
    end
    if ap_cnt >= 50 then
        return { code = ErrorCode.ParamInvalid, error = "对方待处理的结缘申请已满，请稍后再试" }
    end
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

    if deal_type == 2 then
        applies[quest_uid] = nil
        save_rel_applies(uid, applies)
        local pair = load_pair(uid, quest_uid)
        if pair then
            notify_intimacy_change(uid, quest_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        end
        return { code = ErrorCode.None, relation_type = 0 }
    end

    if not is_friend_pair(uid, quest_uid) then
        applies[quest_uid] = nil
        save_rel_applies(uid, applies)
        local stale_pair = load_pair(uid, quest_uid) or { intimacy = 0, relation_type = 0 }
        notify_intimacy_change(uid, quest_uid, 0, stale_pair, FriendDef.IntimacyReason.RelationChange)
        return { code = ErrorCode.ParamInvalid, error = "双方已不是好友，已自动清除失效申请" }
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
        applies[quest_uid] = nil
        save_rel_applies(uid, applies)
        notify_intimacy_change(uid, quest_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        return { code = ErrorCode.ParamInvalid, error = "双方已存在亲密关系，已自动清除重复申请" }
    end
    applies[quest_uid] = nil
    save_rel_applies(uid, applies)
    pair.relation_type = rel_type
    pair.relation_create_time = moon.time()
    pair.unbind_expire_time = 0
    pair.unbind_requester_uid = 0
    save_pair(pkey, pair)

    -- 同意任意合法关系（道侣/金兰/挚友）后，默认开启双方名片展示
    if FriendDef.IsValidRelationType(rel_type) then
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
        clear_card_shows_between(uid, target_uid)
        notify_intimacy_change(uid, target_uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        notify_intimacy_change(target_uid, uid, 0, pair, FriendDef.IntimacyReason.RelationChange)
        return { code = ErrorCode.None, unbind_expire_time = 0 }
    end

    if (pair.unbind_requester_uid or 0) == uid and (pair.unbind_expire_time or 0) > moon.time() then
        return { code = ErrorCode.ParamInvalid, error = "已发起解除申请，正在冷静期内" }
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
        if target_uid <= 0 or target_uid == uid then
            return { code = ErrorCode.ParamInvalid, error = "目标玩家无效" }
        end
        if not is_friend_pair(uid, target_uid) then
            return { code = ErrorCode.ParamInvalid, error = "对方不是您的好友" }
        end
        local pair, _, r_err = load_pair(uid, target_uid)
        if r_err then
            return { code = ErrorCode.ServerInternalError, error = "存储服务繁忙，请稍后重试" }
        end
        if (pair.relation_type or 0) <= 0 then
            return { code = ErrorCode.ParamInvalid, error = "双方当前无亲密关系" }
        end
        local show_flag = (data.show_on_card == true)
        p.card_shows[tostring(target_uid)] = show_flag and true or nil
        save_privacy(uid, p)
        return { code = ErrorCode.None, relation_privacy = p.relation_privacy, target_uid = target_uid, show_on_card = show_flag }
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
        local rel_map = Friendmgr.GetRelations(target_uid)
        local candidate_uids = {}
        local seen_uids = {}
        if rel_map and next(rel_map) ~= nil then
            for fuid, rval in pairs(rel_map) do
                if rval >= FriendDef.FriendRelationValue.FriendStart
                    and rval <= FriendDef.FriendRelationValue.FriendEnd then
                    seen_uids[fuid] = true
                    table.insert(candidate_uids, fuid)
                end
            end
        else
            -- Redis 冷启动且目标玩家尚未上线时，从 MySQL friend_intimacy_pairs 回源候选关系对
            local rows = db_query(string.format(
                "SELECT uid_a, uid_b FROM friend_intimacy_pairs WHERE (uid_a = %d OR uid_b = %d) AND relation_type > 0;",
                tonumber(target_uid) or 0, tonumber(target_uid) or 0))
            if rows then
                for _, r in ipairs(rows) do
                    local ua = tonumber(r.uid_a) or 0
                    local ub = tonumber(r.uid_b) or 0
                    local fuid = (ua == target_uid) and ub or ua
                    if fuid > 0 and not seen_uids[fuid] then
                        seen_uids[fuid] = true
                        table.insert(candidate_uids, fuid)
                    end
                end
            end
        end

        for _, fuid in ipairs(candidate_uids) do
            local pair = load_pair(target_uid, fuid)
            local is_shown = (privacy.card_shows[tostring(fuid)] == true)
            if (pair.relation_type or 0) > 0 and (is_self or is_shown) then
                table.insert(query_uids, fuid)
                table.insert(list, {
                    uid = fuid,
                    nick_name = "",
                    head_icon = 0,
                    head_frame = 0,
                    relation_type = pair.relation_type,
                    relation_level = FriendDef.CalcRelationLevel(pair.intimacy, cfg),
                    intimacy = pair.intimacy or 0,
                    show_on_card = is_shown,
                })
            end
        end
        table.sort(list, function(a, b)
            if (a.relation_type or 0) ~= (b.relation_type or 0) then
                return (a.relation_type or 99) < (b.relation_type or 99)
            end
            return (a.intimacy or 0) > (b.intimacy or 0)
        end)
    end
    if #query_uids > 0 then
        local attrs = UserAttrLogic.QueryOtherUsersSimpleAttr(context, query_uids) or {}
        for _, item in ipairs(list) do
            local attr = attrs[item.uid]
            if not attr then
                attr = UserAttrLogic.QueryOtherUserAttr(context, item.uid, {
                    ProtoEnum.UserAttrType.nick_name,
                    ProtoEnum.UserAttrType.head_icon,
                    ProtoEnum.UserAttrType.head_frame,
                })
            end
            if attr then
                item.nick_name = attr.nick_name or ""
                item.head_icon = attr.head_icon or 0
                item.head_frame = attr.head_frame or 0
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

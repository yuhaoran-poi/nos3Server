--[[
邀友同行(InviteFriend) 中心管理服务 (节点 3999: invitemgr)
规则闭环:
- 邀请码直接复用角色 UID; 仅账号等级 <= new_player_max_level (9, 即 <10级) 新玩家可填写绑定
- 每名新玩家终生仅可绑定 1 次(即使被邀请人移除, status=2, 仍不可再次绑定其他邀请人, 彻底防刷)
- 活跃列表最多 5 席, 邀请人随时可移除腾位; 历史总邀请人数与满档(40级)累计次数永久保留不倒扣
- 极简数据: 仅存 uid / nick_name / max_level, 无头像与在线状态广播开销
]]

local moon = require("moon")
local redisd = require("redisd")
local common = require("common")
local json = require("json")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local lock = require("moon.queue")()

local jencode = json.encode
local jdecode = json.decode

---@type invitemgr_context
local context = ...

---@class Invitemgr
local Invitemgr = {}

local STATUS_ACTIVE  = 1
local STATUS_REMOVED = 2

local KEY_REL   = "invite:rel:"
local KEY_LIST  = "invite:list:"
local KEY_STATE = "invite:state:"

function Invitemgr.Init()
    if context.addr_db_game and context.addr_db_game > 0 then
        local r1 = moon.call("lua", context.addr_db_game, [[
            CREATE TABLE IF NOT EXISTS invite_relations (
                invitee_uid BIGINT NOT NULL,
                inviter_uid BIGINT NOT NULL,
                invitee_name VARCHAR(64) NOT NULL DEFAULT '',
                inviter_name VARCHAR(64) NOT NULL DEFAULT '',
                invitee_max_level INT NOT NULL DEFAULT 1,
                status TINYINT NOT NULL DEFAULT 1,
                full_counted TINYINT NOT NULL DEFAULT 0,
                bind_time BIGINT NOT NULL DEFAULT 0,
                remove_time BIGINT NOT NULL DEFAULT 0,
                PRIMARY KEY (invitee_uid),
                INDEX idx_inviter_status (inviter_uid, status)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
        ]])
        if not r1 or r1.badresult then
            moon.error("[Invitemgr] ensure invite_relations failed:", r1 and r1.message)
        end
        local r2 = moon.call("lua", context.addr_db_game, [[
            CREATE TABLE IF NOT EXISTS invite_player_state (
                uid BIGINT NOT NULL,
                total_bound_history INT NOT NULL DEFAULT 0,
                full_achieved_history INT NOT NULL DEFAULT 0,
                cycle_score INT NOT NULL DEFAULT 0,
                cycle_boxes_opened INT NOT NULL DEFAULT 0,
                weekly_cycle_used INT NOT NULL DEFAULT 0,
                weekly_reset_key INT NOT NULL DEFAULT 0,
                claimed_json LONGTEXT,
                PRIMARY KEY (uid)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4
        ]])
        if not r2 or r2.badresult then
            moon.error("[Invitemgr] ensure invite_player_state failed:", r2 and r2.message)
        end
    end
    return true
end

function Invitemgr.Start()
    context.rel_cache = {}
    context.list_cache = {}
    context.state_cache = {}
    return true
end

local function sql_escape(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("%z", ""))
end

local function get_cfg()
    local cfg = GameCfg.InviteConfig and GameCfg.InviteConfig[1]
    if cfg then
        return cfg
    end
    return {
        new_player_max_level = 9,
        new_player_max_reg_days = 7,
        max_active_slots = 5,
        weekly_cycle_limit = 30,
        cycle_box_cost = 100,
        full_tier_level = 40,
        cycle_box_rewards = { [354019] = 2, [354045] = 1 },
    }
end

-- 单调递增自然周序号(东八区周一00:00为锚点，彻底避免跨年周五如2027-01-01被二次重置)
local function get_week_key(ts)
    local now = ts or moon.time()
    -- 1970-01-01 00:00 UTC 为周四；东八区 +8h，再 -4天 对齐周一 00:00 (+197000 偏移避免与旧 YYYYWW 键冲突)
    return 197000 + math.floor((now + 8 * 3600 - 4 * 86400) / 604800)
end

local function redis_call(...)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return nil, "no_redis_service"
    end
    local ok, res, err = pcall(redisd.call, context.addr_db_redis, ...)
    if not ok then
        moon.error("[Invitemgr] redis_call pcall err:", res)
        return nil, tostring(res)
    end
    if res == false then
        moon.error("[Invitemgr] redis_call err:", err)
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
        moon.error("[Invitemgr] db_query err:", ok and (res and res.message or err) or res)
        return nil, tostring(ok and (res and res.message or err) or res)
    end
    return res, nil
end

local function db_exec_async(sql)
    if not context.addr_db_game or context.addr_db_game == 0 then
        return
    end
    context.pending_db_writes = (context.pending_db_writes or 0) + 1
    moon.async(function()
        local ok, res, err = pcall(moon.call, "lua", context.addr_db_game, sql)
        if not ok or not res or res.badresult then
            moon.error("[Invitemgr] db_exec_async err:", ok and (res and res.message or err) or res)
        end
        context.pending_db_writes = math.max(0, (context.pending_db_writes or 1) - 1)
    end)
end

local function load_rel(invitee_uid)
    local cached = context.rel_cache[invitee_uid]
    if cached ~= nil then
        return cached ~= false and cached or nil, nil
    end
    local raw, r_err = redis_call("GET", KEY_REL .. tostring(invitee_uid))
    if type(raw) == "string" and raw ~= "" then
        local ok, dec = pcall(jdecode, raw)
        if ok and type(dec) == "table" then
            context.rel_cache[invitee_uid] = dec
            return dec, nil
        end
    end
    -- Redis 未命中或抖动时回退 MySQL 权威表(防 Redis 故障/驱逐导致终生唯一绑定被绕过)
    local rows, db_err = db_query(string.format(
        "SELECT invitee_uid, inviter_uid, invitee_name, inviter_name, invitee_max_level, status, full_counted, bind_time, remove_time FROM invite_relations WHERE invitee_uid = %d LIMIT 1;",
        tonumber(invitee_uid) or 0))
    if rows and #rows > 0 then
        local r = rows[1]
        local rel = {
            invitee_uid = tonumber(r.invitee_uid) or invitee_uid,
            inviter_uid = tonumber(r.inviter_uid) or 0,
            invitee_name = r.invitee_name or "",
            inviter_name = r.inviter_name or "",
            invitee_max_level = tonumber(r.invitee_max_level) or 1,
            status = tonumber(r.status) or STATUS_ACTIVE,
            full_counted = tonumber(r.full_counted) or 0,
            bind_time = tonumber(r.bind_time) or 0,
            remove_time = tonumber(r.remove_time) or 0,
        }
        context.rel_cache[invitee_uid] = rel
        if not r_err then
            redis_call("SET", KEY_REL .. tostring(invitee_uid), jencode(rel))
        end
        return rel, nil
    end
    if r_err and db_err then
        return nil, r_err
    end
    context.rel_cache[invitee_uid] = false
    return nil, nil
end

local function save_rel(rel)
    context.rel_cache[rel.invitee_uid] = rel
    redis_call("SET", KEY_REL .. tostring(rel.invitee_uid), jencode(rel))
    db_exec_async(string.format([[
        INSERT INTO invite_relations (invitee_uid, inviter_uid, invitee_name, inviter_name, invitee_max_level, status, full_counted, bind_time, remove_time)
        VALUES (%d, %d, '%s', '%s', %d, %d, %d, %d, %d)
        ON DUPLICATE KEY UPDATE
            inviter_uid = VALUES(inviter_uid),
            invitee_name = VALUES(invitee_name),
            inviter_name = VALUES(inviter_name),
            invitee_max_level = VALUES(invitee_max_level),
            status = VALUES(status),
            full_counted = VALUES(full_counted),
            bind_time = VALUES(bind_time),
            remove_time = VALUES(remove_time);
    ]],
        tonumber(rel.invitee_uid) or 0,
        tonumber(rel.inviter_uid) or 0,
        sql_escape(rel.invitee_name or ""),
        sql_escape(rel.inviter_name or ""),
        tonumber(rel.invitee_max_level) or 1,
        tonumber(rel.status) or STATUS_ACTIVE,
        tonumber(rel.full_counted) or 0,
        tonumber(rel.bind_time) or 0,
        tonumber(rel.remove_time) or 0))
end

local function load_active_list(inviter_uid)
    local cached = context.list_cache[inviter_uid]
    if cached then
        return cached, nil
    end
    local list = {}
    local raw, r_err = redis_call("GET", KEY_LIST .. tostring(inviter_uid))
    local loaded = false
    if type(raw) == "string" and raw ~= "" then
        local ok, dec = pcall(jdecode, raw)
        if ok and type(dec) == "table" then
            loaded = true
            for _, uid in ipairs(dec) do
                local n = tonumber(uid)
                if n then
                    list[n] = true
                end
            end
        end
    end
    if not loaded then
        local rows, db_err = db_query(string.format(
            "SELECT invitee_uid FROM invite_relations WHERE inviter_uid = %d AND status = %d;",
            tonumber(inviter_uid) or 0, STATUS_ACTIVE))
        if rows then
            loaded = true
            for _, r in ipairs(rows) do
                local n = tonumber(r.invitee_uid)
                if n then
                    list[n] = true
                end
            end
            if not r_err and next(list) ~= nil then
                local arr = {}
                for u, _ in pairs(list) do table.insert(arr, u) end
                table.sort(arr)
                redis_call("SET", KEY_LIST .. tostring(inviter_uid), jencode(arr))
            end
        elseif r_err and db_err then
            return nil, r_err
        end
    end
    context.list_cache[inviter_uid] = list
    return list, nil
end

local function save_active_list(inviter_uid, list)
    context.list_cache[inviter_uid] = list
    local arr = {}
    for uid, _ in pairs(list) do
        table.insert(arr, uid)
    end
    table.sort(arr)
    redis_call("SET", KEY_LIST .. tostring(inviter_uid), jencode(arr))
end

local function persist_state_mysql(st)
    db_exec_async(string.format([[
        INSERT INTO invite_player_state (uid, total_bound_history, full_achieved_history, cycle_score, cycle_boxes_opened, weekly_cycle_used, weekly_reset_key, claimed_json)
        VALUES (%d, %d, %d, %d, %d, %d, %d, '%s')
        ON DUPLICATE KEY UPDATE
            total_bound_history = VALUES(total_bound_history),
            full_achieved_history = VALUES(full_achieved_history),
            cycle_score = VALUES(cycle_score),
            cycle_boxes_opened = VALUES(cycle_boxes_opened),
            weekly_cycle_used = VALUES(weekly_cycle_used),
            weekly_reset_key = VALUES(weekly_reset_key),
            claimed_json = VALUES(claimed_json);
    ]],
        tonumber(st.uid) or 0,
        tonumber(st.total_bound_history) or 0,
        tonumber(st.full_achieved_history) or 0,
        tonumber(st.cycle_score) or 0,
        tonumber(st.cycle_boxes_opened) or 0,
        tonumber(st.weekly_cycle_used) or 0,
        tonumber(st.weekly_reset_key) or 0,
        sql_escape(jencode(st.claimed or {}))))
end

local function load_state(uid)
    local st = context.state_cache[uid]
    if not st then
        local raw, r_err = redis_call("GET", KEY_STATE .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, dec = pcall(jdecode, raw)
            if ok and type(dec) == "table" then
                st = dec
            end
        end
        if not st then
            local rows, db_err = db_query(string.format(
                "SELECT uid, total_bound_history, full_achieved_history, cycle_score, cycle_boxes_opened, weekly_cycle_used, weekly_reset_key, claimed_json FROM invite_player_state WHERE uid = %d LIMIT 1;",
                tonumber(uid) or 0))
            if rows and #rows > 0 then
                local r = rows[1]
                local claimed_tbl = {}
                if type(r.claimed_json) == "string" and r.claimed_json ~= "" then
                    local ok_c, dec_c = pcall(jdecode, r.claimed_json)
                    if ok_c and type(dec_c) == "table" then
                        claimed_tbl = dec_c
                    end
                end
                st = {
                    uid = tonumber(r.uid) or uid,
                    total_bound_history = tonumber(r.total_bound_history) or 0,
                    full_achieved_history = tonumber(r.full_achieved_history) or 0,
                    cycle_score = tonumber(r.cycle_score) or 0,
                    cycle_boxes_opened = tonumber(r.cycle_boxes_opened) or 0,
                    weekly_cycle_used = tonumber(r.weekly_cycle_used) or 0,
                    weekly_reset_key = tonumber(r.weekly_reset_key) or get_week_key(),
                    claimed = claimed_tbl,
                }
                if not r_err then
                    redis_call("SET", KEY_STATE .. tostring(uid), jencode(st))
                end
            elseif r_err and db_err then
                return nil, r_err
            end
        end
        if not st then
            st = {
                uid = uid,
                total_bound_history = 0,
                full_achieved_history = 0,
                cycle_score = 0,
                cycle_boxes_opened = 0,
                weekly_cycle_used = 0,
                weekly_reset_key = get_week_key(),
                claimed = {}, -- ["reward_id_target_uid"] = 1
            }
        end
        context.state_cache[uid] = st
    end
    -- 跨周自动重置每周循环次数
    local wk = get_week_key()
    if (st.weekly_reset_key or 0) ~= wk then
        st.weekly_reset_key = wk
        st.weekly_cycle_used = 0
        redis_call("SET", KEY_STATE .. tostring(uid), jencode(st))
        persist_state_mysql(st)
    end
    st.claimed = st.claimed or {}
    return st, nil
end

local function save_state(st)
    context.state_cache[st.uid] = st
    redis_call("SET", KEY_STATE .. tostring(st.uid), jencode(st))
    persist_state_mysql(st)
end

local function build_view(uid)
    local st, st_err = load_state(uid)
    if not st then
        return nil, st_err
    end
    local my_rel, rel_err = load_rel(uid)
    if rel_err then
        return nil, rel_err
    end
    local active_list, list_err = load_active_list(uid)
    if not active_list then
        return nil, list_err
    end

    local invitees = {}
    for invitee_uid, _ in pairs(active_list) do
        local rel = load_rel(invitee_uid)
        if rel and rel.status == STATUS_ACTIVE then
            table.insert(invitees, {
                uid = rel.invitee_uid,
                nick_name = rel.invitee_name or "",
                max_level = rel.invitee_max_level or 1,
            })
        end
    end
    table.sort(invitees, function(a, b)
        if a.max_level ~= b.max_level then
            return a.max_level > b.max_level
        end
        return a.uid < b.uid
    end)

    local claimed_records = {}
    for k, _ in pairs(st.claimed) do
        local rid, tuid = string.match(k, "^(%d+)_(%d+)$")
        if rid and tuid then
            table.insert(claimed_records, {
                reward_id = tonumber(rid),
                target_uid = tonumber(tuid),
            })
        end
    end

    return {
        uid = uid,
        inviter_uid = my_rel and my_rel.inviter_uid or 0,
        inviter_name = my_rel and my_rel.inviter_name or "",
        total_bound_history = st.total_bound_history or 0,
        full_achieved_history = st.full_achieved_history or 0,
        weekly_cycle_used = st.weekly_cycle_used or 0,
        cycle_score = st.cycle_score or 0,
        cycle_boxes_opened = st.cycle_boxes_opened or 0,
        invitees = invitees,
        claimed_records = claimed_records,
    }
end

local function notify_online_user(target_uid, view)
    if not target_uid or target_uid <= 0 or not view then
        return
    end
    local addr_usermgr = moon.queryservice("usermgr")
    if addr_usermgr and addr_usermgr > 0 then
        moon.send("lua", addr_usermgr, "Usermgr.SendToUser", target_uid, "InviteFriend.OnInviteStatePush", view)
    end
end

function Invitemgr.GetPlayerInviteView(uid)
    local scope <close> = lock()
    return build_view(uid)
end

function Invitemgr.BindInviter(invitee_uid, invitee_name, invitee_level, invitee_reg_ts, inviter_uid, inviter_name)
    local scope <close> = lock()
    local cfg = get_cfg()

    if not invitee_uid or not inviter_uid or inviter_uid <= 0 then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvInvalidCode", nil
    end
    if invitee_uid == inviter_uid then
        return ErrorCode.ParamInvalid, "__ERR__:ErrBindSelf", nil
    end
    if (invitee_level or 1) > (cfg.new_player_max_level or 9) then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvLevelTooHigh", nil
    end
    local max_days = cfg.new_player_max_reg_days or 0
    if max_days > 0 and (invitee_reg_ts or 0) > 0 then
        if moon.time() - invitee_reg_ts > max_days * 86400 then
            return ErrorCode.ParamInvalid, "__ERR__:ErrSrvRegExpired", nil
        end
    end

    -- 终生唯一绑定(含曾经被移除的记录)
    local exist, rel_err = load_rel(invitee_uid)
    if rel_err then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    if exist then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvAlreadyBound", nil
    end

    -- 防互邀闭环
    local inviter_rel, inv_rel_err = load_rel(inviter_uid)
    if inv_rel_err then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    if inviter_rel and inviter_rel.inviter_uid == invitee_uid then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvMutualBind", nil
    end

    -- 检查邀请方活跃席位上限(最多5席)
    local active_list, list_err = load_active_list(inviter_uid)
    if not active_list then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    local active_cnt = 0
    for _ in pairs(active_list) do
        active_cnt = active_cnt + 1
    end
    local max_slots = cfg.max_active_slots or 5
    if active_cnt >= max_slots then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvInviterFull", nil
    end

    -- 先加载邀请方状态, 确保任意存储异常都在任何落盘之前失败返回(避免半写入)
    local inviter_st, st_err = load_state(inviter_uid)
    if not inviter_st then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end

    local full_lv = cfg.full_tier_level or 40
    local is_full = (invitee_level or 1) >= full_lv and 1 or 0
    local rel = {
        invitee_uid = invitee_uid,
        inviter_uid = inviter_uid,
        invitee_name = invitee_name or "",
        inviter_name = inviter_name or "",
        invitee_max_level = invitee_level or 1,
        status = STATUS_ACTIVE,
        full_counted = is_full,
        bind_time = moon.time(),
        remove_time = 0,
    }
    save_rel(rel)

    active_list[invitee_uid] = true
    save_active_list(inviter_uid, active_list)

    inviter_st.total_bound_history = (inviter_st.total_bound_history or 0) + 1
    if is_full == 1 then
        inviter_st.full_achieved_history = (inviter_st.full_achieved_history or 0) + 1
    end
    save_state(inviter_st)

    moon.info(string.format("[Invitemgr] bind ok inviter=%d invitee=%d lv=%d", inviter_uid, invitee_uid, invitee_level or 1))

    local inviter_view = build_view(inviter_uid)
    notify_online_user(inviter_uid, inviter_view)

    return ErrorCode.None, "", build_view(invitee_uid)
end

function Invitemgr.RemoveInvitee(inviter_uid, invitee_uid)
    local scope <close> = lock()
    local active_list, list_err = load_active_list(inviter_uid)
    if not active_list then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    if not active_list[invitee_uid] then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvNotInList", nil
    end

    local st, st_err = load_state(inviter_uid)
    if not st then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    local today_key = os.date("!%Y%m%d", moon.time() + 8 * 3600)
    local DAILY_REMOVE_LIMIT = 5
    local rm_cnt = (st.claimed["_meta_rm_day"] == today_key) and (tonumber(st.claimed["_meta_rm_cnt"]) or 0) or 0
    if rm_cnt >= DAILY_REMOVE_LIMIT then
        return ErrorCode.ParamInvalid, "__ERR__:ErrSrvDailyRemoveLimit", nil
    end

    local rel, rel_err = load_rel(invitee_uid)
    if rel_err then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    if rel and rel.inviter_uid == inviter_uid then
        rel.status = STATUS_REMOVED
        rel.remove_time = moon.time()
        save_rel(rel)
    end

    active_list[invitee_uid] = nil
    save_active_list(inviter_uid, active_list)

    st.claimed["_meta_rm_day"] = today_key
    st.claimed["_meta_rm_cnt"] = rm_cnt + 1
    save_state(st)

    moon.info(string.format("[Invitemgr] remove ok inviter=%d invitee=%d daily_cnt=%d", inviter_uid, invitee_uid, rm_cnt + 1))
    return ErrorCode.None, "", build_view(inviter_uid)
end

function Invitemgr.OnPlayerLevelUp(invitee_uid, new_level, nick_name)
    local scope <close> = lock()
    local rel = load_rel(invitee_uid)
    if not rel then
        return false
    end

    local is_active = (rel.status == STATUS_ACTIVE)
    local level_increased = (new_level or 1) > (rel.invitee_max_level or 1)
    local changed = false
    if nick_name and nick_name ~= "" and rel.invitee_name ~= nick_name then
        rel.invitee_name = nick_name
        changed = true
    end
    if level_increased then
        rel.invitee_max_level = new_level
        changed = true
    end

    if is_active then
        local cfg = get_cfg()
        local full_lv = cfg.full_tier_level or 40
        if (rel.full_counted or 0) == 0 and (rel.invitee_max_level or 1) >= full_lv then
            local inviter_st = load_state(rel.inviter_uid)
            if inviter_st then
                rel.full_counted = 1
                inviter_st.full_achieved_history = (inviter_st.full_achieved_history or 0) + 1
                save_state(inviter_st)
                changed = true
            end
        end
    end

    if changed then
        save_rel(rel)
        if is_active then
            notify_online_user(rel.inviter_uid, build_view(rel.inviter_uid))
        end
        if level_increased then
            -- 同步推送受邀人自身, 确保受邀人升级达到10/20/30级成长档时红点与界面即时刷新
            notify_online_user(invitee_uid, build_view(invitee_uid))
        end
    end
    return true
end

function Invitemgr.OnPlayerNameChanged(uid, new_name)
    local scope <close> = lock()
    if not uid or not new_name or new_name == "" then
        return false
    end

    -- 1. 若本人是受邀人, 更新 invitee_name 并通知在线邀请人
    local my_rel = load_rel(uid)
    if my_rel and my_rel.invitee_name ~= new_name then
        my_rel.invitee_name = new_name
        save_rel(my_rel)
        if my_rel.status == STATUS_ACTIVE and my_rel.inviter_uid and my_rel.inviter_uid > 0 then
            notify_online_user(my_rel.inviter_uid, build_view(my_rel.inviter_uid))
        end
    end

    -- 2. 若本人是邀请人, 更新旗下所有活跃受邀人的 inviter_name
    local active_list = load_active_list(uid)
    if active_list then
        for invitee_uid, _ in pairs(active_list) do
            local rel = load_rel(invitee_uid)
            if rel and rel.inviter_uid == uid and rel.inviter_name ~= new_name then
                rel.inviter_name = new_name
                save_rel(rel)
            end
        end
    end
    return true
end

local function merge_item_map(dst, src)
    if not src then return end
    for item_id, cnt in pairs(src) do
        local id = tonumber(item_id)
        local n = tonumber(cnt) or 0
        if id and n > 0 then
            dst[id] = (dst[id] or 0) + n
        end
    end
end

-- 单次原子 RPC: 校验 + 汇总应发道具 + 扣减/提交领奖(大幅缩短 econ_lock 跨节点等待时间)
-- 支持 claim_all_tiers=1 同时一键领取好友等级档(type=2)与满档重磅大奖(type=4)
function Invitemgr.TryClaimReward(uid, my_level, msg)
    local scope <close> = lock()
    local cfg = get_cfg()
    local st, st_err = load_state(uid)
    if not st then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    local my_rel, rel_err = load_rel(uid)
    if rel_err then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end
    local active_list, list_err = load_active_list(uid)
    if not active_list then
        return ErrorCode.ServerInternalError, "__ERR__:ErrSrvStorageBusy", nil
    end

    local normal_rewards = {}
    local unique_rewards = {}
    local ops = { keys = {}, add_score = 0, cost_score = 0, add_weekly = 0, add_box_cnt = 0 }
    msg = msg or {}

    local function is_claimed(rid, tuid)
        return st.claimed[tostring(rid) .. "_" .. tostring(tuid or 0)] ~= nil
    end

    -- 1. 开启循环古董礼盒
    if msg.open_cycle_box == 1 then
        local cost = cfg.cycle_box_cost or 100
        if (st.cycle_score or 0) < cost then
            return ErrorCode.ParamInvalid, "__ERR__:ErrSrvScoreNotEnough", nil
        end
        merge_item_map(normal_rewards, cfg.cycle_box_rewards)
        if next(normal_rewards) == nil then
            return ErrorCode.ConfigError, "__ERR__:ErrSrvBoxCfgMissing", nil
        end
        ops.cost_score = cost
        ops.add_box_cnt = 1

    -- 2. 一键领取(按配置顺序与受邀人UID确定性排序，涵盖全部 4 类奖励：满档4 / 累计1 / 成长3 / 好友等级达标2)
    elseif msg.claim_all_tiers == 1 then
        local grand_cfgs, count_cfgs, growth_cfgs, tier_cfgs = {}, {}, {}, {}
        for rid, rcfg in pairs(GameCfg.InviteRewardConfig or {}) do
            if rcfg.reward_type == 4 then
                table.insert(grand_cfgs, { id = rid, cfg = rcfg })
            elseif rcfg.reward_type == 1 then
                table.insert(count_cfgs, { id = rid, cfg = rcfg })
            elseif rcfg.reward_type == 3 then
                table.insert(growth_cfgs, { id = rid, cfg = rcfg })
            elseif rcfg.reward_type == 2 then
                table.insert(tier_cfgs, { id = rid, cfg = rcfg })
            end
        end
        local function sort_by_order(a, b)
            local sa = a.cfg.sort_order or a.id
            local sb = b.cfg.sort_order or b.id
            if sa ~= sb then return sa < sb end
            return a.id < b.id
        end
        table.sort(grand_cfgs, sort_by_order)
        table.sort(count_cfgs, sort_by_order)
        table.sort(growth_cfgs, sort_by_order)
        table.sort(tier_cfgs, sort_by_order)

        -- 2a. 满档大奖(type=4)
        for _, entry in ipairs(grand_cfgs) do
            local rid, rcfg = entry.id, entry.cfg
            if (st.full_achieved_history or 0) >= (rcfg.target_value or 0) and not is_claimed(rid, 0) then
                table.insert(ops.keys, { reward_id = rid, target_uid = 0 })
                merge_item_map(normal_rewards, rcfg.rewards)
                merge_item_map(unique_rewards, rcfg.unique_rewards)
            end
        end
        -- 2b. 累计邀请人数(type=1)
        for _, entry in ipairs(count_cfgs) do
            local rid, rcfg = entry.id, entry.cfg
            if (st.total_bound_history or 0) >= (rcfg.target_value or 0) and not is_claimed(rid, 0) then
                table.insert(ops.keys, { reward_id = rid, target_uid = 0 })
                merge_item_map(normal_rewards, rcfg.rewards)
                merge_item_map(unique_rewards, rcfg.unique_rewards)
            end
        end
        -- 2c. 受邀新玩家成长档(type=3)
        if my_rel and (my_rel.inviter_uid or 0) > 0 then
            for _, entry in ipairs(growth_cfgs) do
                local rid, rcfg = entry.id, entry.cfg
                if (my_level or 1) >= (rcfg.target_value or 0) and not is_claimed(rid, 0) then
                    table.insert(ops.keys, { reward_id = rid, target_uid = 0 })
                    merge_item_map(normal_rewards, rcfg.rewards)
                    merge_item_map(unique_rewards, rcfg.unique_rewards)
                end
            end
        end
        -- 2d. 好友等级达标(type=2)
        local sorted_invitees = {}
        for invitee_uid, _ in pairs(active_list) do
            table.insert(sorted_invitees, invitee_uid)
        end
        table.sort(sorted_invitees)

        local weekly_limit = cfg.weekly_cycle_limit or 30
        local rem = (weekly_limit > 0) and math.max(0, weekly_limit - (st.weekly_cycle_used or 0)) or 999
        for _, invitee_uid in ipairs(sorted_invitees) do
            local rel = load_rel(invitee_uid)
            if rel and rel.status == STATUS_ACTIVE then
                for _, entry in ipairs(tier_cfgs) do
                    local rid, rcfg = entry.id, entry.cfg
                    if rem > 0 and (rel.invitee_max_level or 1) >= (rcfg.target_value or 0) and not is_claimed(rid, invitee_uid) then
                        table.insert(ops.keys, { reward_id = rid, target_uid = invitee_uid })
                        ops.add_weekly = ops.add_weekly + 1
                        ops.add_score = ops.add_score + (rcfg.cycle_score or 0)
                        merge_item_map(normal_rewards, rcfg.rewards)
                        merge_item_map(unique_rewards, rcfg.unique_rewards)
                        rem = rem - 1
                    end
                end
            end
        end
        if #ops.keys == 0 then
            return ErrorCode.ParamInvalid, "__ERR__:ErrSrvNothingToClaim", nil
        end

    -- 3. 单项领取(type 1 / 2 / 3 / 4)
    else
        local rid = tonumber(msg.reward_id) or 0
        local tuid = tonumber(msg.target_uid) or 0
        local rcfg = GameCfg.InviteRewardConfig and GameCfg.InviteRewardConfig[rid] or nil
        if not rcfg then
            return ErrorCode.ConfigError, "__ERR__:ErrSrvRewardCfgMissing", nil
        end

        if rcfg.reward_type == 1 then
            tuid = 0
            if (st.total_bound_history or 0) < (rcfg.target_value or 0) then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvCountNotMet", nil
            end
        elseif rcfg.reward_type == 4 then
            tuid = 0
            if (st.full_achieved_history or 0) < (rcfg.target_value or 0) then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvFullNotMet", nil
            end
        elseif rcfg.reward_type == 3 then
            tuid = 0
            if not my_rel or (my_rel.inviter_uid or 0) <= 0 then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvBindRequired", nil
            end
            if (my_level or 1) < (rcfg.target_value or 0) then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvAccountLvNotMet", nil
            end
        elseif rcfg.reward_type == 2 then
            local rel = active_list[tuid] and load_rel(tuid) or nil
            if not rel or rel.status ~= STATUS_ACTIVE or (rel.invitee_max_level or 1) < (rcfg.target_value or 0) then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvFriendLvNotMet", nil
            end
            local weekly_limit = cfg.weekly_cycle_limit or 30
            if weekly_limit > 0 and (st.weekly_cycle_used or 0) >= weekly_limit then
                return ErrorCode.ParamInvalid, "__ERR__:ErrSrvWeeklyLimit", nil
            end
            ops.add_weekly = 1
            ops.add_score = rcfg.cycle_score or 0
        else
            return ErrorCode.ConfigError, "__ERR__:ErrSrvUnknownRewardType", nil
        end

        if is_claimed(rid, tuid) then
            return ErrorCode.ParamInvalid, "__ERR__:ErrSrvAlreadyClaimed", { already_claimed = true, view = build_view(uid) }
        end

        table.insert(ops.keys, { reward_id = rid, target_uid = tuid })
        merge_item_map(normal_rewards, rcfg.rewards)
        merge_item_map(unique_rewards, rcfg.unique_rewards)
    end

    -- 原子落盘提交
    for _, item in ipairs(ops.keys) do
        st.claimed[tostring(item.reward_id) .. "_" .. tostring(item.target_uid or 0)] = 1
    end
    st.weekly_cycle_used = (st.weekly_cycle_used or 0) + ops.add_weekly
    st.cycle_score = (st.cycle_score or 0) - ops.cost_score + ops.add_score
    st.cycle_boxes_opened = (st.cycle_boxes_opened or 0) + ops.add_box_cnt
    save_state(st)

    return ErrorCode.None, "", {
        already_claimed = false,
        ops = ops,
        normal_rewards = normal_rewards,
        unique_rewards = unique_rewards,
        view = build_view(uid),
    }
end

-- 仓库满或发放失败时的原子回滚补偿(防止扣分/标记已领后玩家未拿到奖励)
function Invitemgr.RollbackClaim(uid, ops)
    local scope <close> = lock()
    local st = load_state(uid)
    if not st or type(ops) ~= "table" then
        return st and build_view(uid) or nil
    end
    for _, item in ipairs(ops.keys or {}) do
        local k = tostring(item.reward_id) .. "_" .. tostring(item.target_uid or 0)
        st.claimed[k] = nil
    end
    st.weekly_cycle_used = math.max(0, (st.weekly_cycle_used or 0) - (ops.add_weekly or 0))
    st.cycle_score = math.max(0, (st.cycle_score or 0) + (ops.cost_score or 0) - (ops.add_score or 0))
    st.cycle_boxes_opened = math.max(0, (st.cycle_boxes_opened or 0) - (ops.add_box_cnt or 0))
    save_state(st)
    return build_view(uid)
end

return Invitemgr

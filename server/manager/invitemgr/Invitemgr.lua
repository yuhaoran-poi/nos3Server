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
local clusterd = require("cluster")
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
    return true
end

function Invitemgr.Start()
    context.rel_cache = {}
    context.list_cache = {}
    context.state_cache = {}
    return true
end

local function get_cfg()
    local cfg = GameCfg.InviteConfig and GameCfg.InviteConfig[1]
    if cfg then
        return cfg
    end
    return {
        new_player_max_level = 9,
        new_player_max_reg_days = 0,
        max_active_slots = 5,
        weekly_cycle_limit = 30,
        cycle_box_cost = 100,
        full_tier_level = 40,
        cycle_box_rewards = { [354019] = 2, [354045] = 1 },
    }
end

local function get_week_key(ts)
    local t = os.date("*t", ts or moon.time())
    -- 周一为每周起点 (YYYY * 100 + ISO周序号近似)
    local yday = t.yday or 1
    local wday = (t.wday == 1) and 7 or (t.wday - 1)
    local week_no = math.floor((yday - wday + 10) / 7)
    return (t.year or 2026) * 100 + week_no
end

local function redis_call(...)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return nil
    end
    local ok, res, err = pcall(redisd.call, context.addr_db_redis, ...)
    if not ok or res == false then
        moon.error("[Invitemgr] redis_call err:", res, err)
        return nil
    end
    return res
end

local function load_rel(invitee_uid)
    local cached = context.rel_cache[invitee_uid]
    if cached ~= nil then
        return cached ~= false and cached or nil
    end
    local raw = redis_call("GET", KEY_REL .. tostring(invitee_uid))
    if type(raw) == "string" and raw ~= "" then
        local ok, dec = pcall(jdecode, raw)
        if ok and type(dec) == "table" then
            context.rel_cache[invitee_uid] = dec
            return dec
        end
    end
    context.rel_cache[invitee_uid] = false
    return nil
end

local function save_rel(rel)
    context.rel_cache[rel.invitee_uid] = rel
    redis_call("SET", KEY_REL .. tostring(rel.invitee_uid), jencode(rel))
end

local function load_active_list(inviter_uid)
    local cached = context.list_cache[inviter_uid]
    if cached then
        return cached
    end
    local list = {}
    local raw = redis_call("GET", KEY_LIST .. tostring(inviter_uid))
    if type(raw) == "string" and raw ~= "" then
        local ok, dec = pcall(jdecode, raw)
        if ok and type(dec) == "table" then
            for _, uid in ipairs(dec) do
                local n = tonumber(uid)
                if n then
                    list[n] = true
                end
            end
        end
    end
    context.list_cache[inviter_uid] = list
    return list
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

local function load_state(uid)
    local st = context.state_cache[uid]
    if not st then
        local raw = redis_call("GET", KEY_STATE .. tostring(uid))
        if type(raw) == "string" and raw ~= "" then
            local ok, dec = pcall(jdecode, raw)
            if ok and type(dec) == "table" then
                st = dec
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
    end
    st.claimed = st.claimed or {}
    return st
end

local function save_state(st)
    context.state_cache[st.uid] = st
    redis_call("SET", KEY_STATE .. tostring(st.uid), jencode(st))
end

local function build_view(uid)
    local st = load_state(uid)
    local my_rel = load_rel(uid)
    local active_list = load_active_list(uid)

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
    local ok, online = pcall(clusterd.call, 3999, "usermgr", "Usermgr.GetUserOnlineInfo", target_uid)
    if ok and type(online) == "table" and online.nid and online.addr_user and online.addr_user > 0 then
        clusterd.send(online.nid, online.addr_user, "InviteFriend.OnInviteStatePush", view)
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
        return ErrorCode.ParamInvalid, "无效的邀请码", nil
    end
    if invitee_uid == inviter_uid then
        return ErrorCode.ParamInvalid, "不能绑定自己的邀请码", nil
    end
    if (invitee_level or 1) > (cfg.new_player_max_level or 9) then
        return ErrorCode.ParamInvalid, "仅限10级以下新玩家绑定邀请码", nil
    end
    local max_days = cfg.new_player_max_reg_days or 0
    if max_days > 0 and (invitee_reg_ts or 0) > 0 then
        if moon.time() - invitee_reg_ts > max_days * 86400 then
            return ErrorCode.ParamInvalid, "账号注册时间已超出新玩家期限", nil
        end
    end

    -- 终生唯一绑定(含曾经被移除的记录)
    local exist = load_rel(invitee_uid)
    if exist then
        return ErrorCode.ParamInvalid, "您已绑定过邀请人，不可重复绑定", nil
    end

    -- 防互邀闭环
    local inviter_rel = load_rel(inviter_uid)
    if inviter_rel and inviter_rel.inviter_uid == invitee_uid then
        return ErrorCode.ParamInvalid, "不可互相绑定邀请关系", nil
    end

    -- 检查邀请方活跃席位上限(最多5席)
    local active_list = load_active_list(inviter_uid)
    local active_cnt = 0
    for _ in pairs(active_list) do
        active_cnt = active_cnt + 1
    end
    local max_slots = cfg.max_active_slots or 5
    if active_cnt >= max_slots then
        return ErrorCode.ParamInvalid, "对方邀请列表已满", nil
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

    local inviter_st = load_state(inviter_uid)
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
    local active_list = load_active_list(inviter_uid)
    if not active_list[invitee_uid] then
        return ErrorCode.ParamInvalid, "该好友不在您的邀请列表中", nil
    end

    local rel = load_rel(invitee_uid)
    if rel and rel.inviter_uid == inviter_uid then
        rel.status = STATUS_REMOVED
        rel.remove_time = moon.time()
        save_rel(rel)
    end

    active_list[invitee_uid] = nil
    save_active_list(inviter_uid, active_list)

    moon.info(string.format("[Invitemgr] remove ok inviter=%d invitee=%d", inviter_uid, invitee_uid))
    return ErrorCode.None, "", build_view(inviter_uid)
end

function Invitemgr.OnPlayerLevelUp(invitee_uid, new_level, nick_name)
    local scope <close> = lock()
    local rel = load_rel(invitee_uid)
    if not rel or rel.status ~= STATUS_ACTIVE then
        return false
    end

    local changed = false
    if nick_name and nick_name ~= "" and rel.invitee_name ~= nick_name then
        rel.invitee_name = nick_name
        changed = true
    end
    if (new_level or 1) > (rel.invitee_max_level or 1) then
        rel.invitee_max_level = new_level
        changed = true
    end

    local cfg = get_cfg()
    local full_lv = cfg.full_tier_level or 40
    if (rel.full_counted or 0) == 0 and (rel.invitee_max_level or 1) >= full_lv then
        rel.full_counted = 1
        local inviter_st = load_state(rel.inviter_uid)
        inviter_st.full_achieved_history = (inviter_st.full_achieved_history or 0) + 1
        save_state(inviter_st)
        changed = true
    end

    if changed then
        save_rel(rel)
        local inviter_view = build_view(rel.inviter_uid)
        notify_online_user(rel.inviter_uid, inviter_view)
    end
    return true
end

-- 原子校验并扣减/记录领奖(由 user/InviteFriend.lua 调用)
-- ops: { keys = { {reward_id, target_uid}, ... }, add_score = 0, cost_score = 0, add_weekly = 0, add_box_cnt = 0 }
function Invitemgr.CommitClaim(uid, ops)
    local scope <close> = lock()
    local cfg = get_cfg()
    local st = load_state(uid)

    local add_weekly = ops.add_weekly or 0
    local weekly_limit = cfg.weekly_cycle_limit or 30
    if add_weekly > 0 and weekly_limit > 0 and (st.weekly_cycle_used or 0) + add_weekly > weekly_limit then
        return ErrorCode.ParamInvalid, "已达本周循环领奖上限", nil
    end

    local cost_score = ops.cost_score or 0
    if cost_score > 0 and (st.cycle_score or 0) < cost_score then
        return ErrorCode.ParamInvalid, "循环积分不足", nil
    end

    for _, item in ipairs(ops.keys or {}) do
        local k = tostring(item.reward_id) .. "_" .. tostring(item.target_uid or 0)
        if st.claimed[k] then
            return ErrorCode.ParamInvalid, "奖励已领取", nil
        end
    end

    for _, item in ipairs(ops.keys or {}) do
        local k = tostring(item.reward_id) .. "_" .. tostring(item.target_uid or 0)
        st.claimed[k] = 1
    end
    st.weekly_cycle_used = (st.weekly_cycle_used or 0) + add_weekly
    st.cycle_score = (st.cycle_score or 0) - cost_score + (ops.add_score or 0)
    st.cycle_boxes_opened = (st.cycle_boxes_opened or 0) + (ops.add_box_cnt or 0)
    save_state(st)

    return ErrorCode.None, "", build_view(uid)
end

return Invitemgr

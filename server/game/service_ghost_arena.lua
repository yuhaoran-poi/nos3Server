-- 独立解耦服务: 斗灵台 2.0 3v3「6×4 乾坤诡袋」异步匹配、状态机与回放存储
-- 通过 CommonConfig[134] (Pet_ArenaEnable) 开关控制; 关闭时零副作用、不读/不写 Redis
-- 通过 db_server Redis 持久化 (ghost_arena:user:<uid>, ghost_arena:pool:<round>)

local moon = require("moon")
local seri = require("seri")
local json = require("json")
local crypt = require("crypt")
local queue = require("moon.queue")
local common = require("common")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local Database = common.Database
local GhostArenaSim = require("game.GhostArenaSim")

local arena_lock = queue()
local ARENA_TICKET_SECRET = "ZGDS_GA_V13_HMAC_9F3C7A2E8B41D605"

local REDIS_KEY_USER_PREFIX = "ghost_arena:user:"
local REDIS_KEY_POOL_PREFIX = "ghost_arena:pool:"
local REDIS_KEY_TOP_POOL = "ghost_arena:top_pool"
local POOL_MAX_PER_ROUND = 50
local TOP_POOL_MAX = 10
local REPLAY_RING_MAX = 10

-- v2.0 常量
local DAILY_FREE_ABANDON_LIMIT = 2
local ENDLESS_BONUS_JINGPO_PER_WIN = 15
local WISH_LABELS_TO_FILTER = {
    [1] = { kind = "school", val = 1 }, -- 凶煞穿骨
    [2] = { kind = "school", val = 2 }, -- 泣血斩杀
    [3] = { kind = "school", val = 3 }, -- 压棺玄甲
    [4] = { kind = "school", val = 4 }, -- 还魂续命
    [5] = { kind = "school", val = 5 }, -- 五行诡阵
    [6] = { kind = "fabao" },           -- 天师法阵
    [7] = { kind = "fabao" },           -- 法宝符箓
    [8] = { kind = "corpse" },          -- 鬼怪尸料
}

-- v13.1 公开表演擂台(#0)与围观押注常量 (独立开关 CommonConfig[158] Pet_ArenaBetEnable)
local BET_TIERS = { [1] = 10000, [2] = 50000, [3] = 100000 }
local DAILY_BET_LIMIT = 10
local DAILY_PROFIT_CAP = 500000
local BET_TAX_PCT = 5
local BET_MAX_MULT = 4
local BET_PREP_SEC = 15
local HOST_CHEER_PCT = 2
local HOST_CHEER_MIN_POOL = 100000
local HOST_CHEER_MAX = 50000
local DAILY_HOST_CHEER_CAP = 100000

local state = {
    users = {},
    pools = {},
    top_pool = nil,
    next_run_id = 1,
    next_inst_id = 1,
    next_replay_id = 1,
    next_ticket_id = 1,
    pending_tickets = {},
    public_stage = nil,
}

local function get_cc(id, default_val)
    if not GameCfg.CommonConfig then
        pcall(GameCfg.Load)
    end
    local cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[id]
    if cfg and cfg.value ~= nil then
        return cfg.value
    end
    return default_val
end

local function is_enabled()
    return get_cc(134, 0) ~= 0
end

local function is_bet_enabled()
    return is_enabled() and get_cc(158, 0) ~= 0
end

local function calc_ymd(ts)
    local t = os.date("*t", ts or moon.time())
    return t.year * 10000 + t.month * 100 + t.day
end

local function get_weekly_affix_id(ts)
    local week_idx = math.floor((ts or moon.time()) / (7 * 86400))
    return 301 + (week_idx % 3)
end

local function get_db_addr()
    local addr = moon.queryservice("db_server")
    if addr and addr ~= 0 then
        return addr
    end
    return nil
end

local function ensure_user_daily_reset(u)
    local ymd = calc_ymd()
    if u.daily_ymd ~= ymd then
        u.daily_ymd = ymd
        u.daily_reward_used = 0
    end
    if u.bet_ymd ~= ymd then
        u.bet_ymd = ymd
        u.daily_bet_used = 0
        u.daily_net_profit = 0
        u.daily_host_cheer_earned = 0
    end
    if u.free_abandon_ymd ~= ymd then
        u.free_abandon_ymd = ymd
        u.daily_free_abandon_used = 0
    end
    u.daily_bet_used = u.daily_bet_used or 0
    u.daily_net_profit = u.daily_net_profit or 0
    u.daily_host_cheer_earned = u.daily_host_cheer_earned or 0
    u.daily_free_abandon_used = u.daily_free_abandon_used or 0
    u.first_ranks = u.first_ranks or { ["201"] = true }
    u.replays = u.replays or {}
    u.pending_bet_payouts = u.pending_bet_payouts or {}
    u.pending_settle_rewards = u.pending_settle_rewards or {}
end

local function load_user(uid)
    local u = state.users[uid]
    if u then
        ensure_user_daily_reset(u)
        return u
    end
    local addr_db = get_db_addr()
    if addr_db then
        local ok, raw = pcall(Database.loadserverdata_with_key, addr_db, REDIS_KEY_USER_PREFIX .. tostring(uid))
        if ok and raw and type(raw) == "table" then
            u = raw
        elseif ok and type(raw) == "string" and raw ~= "" then
            local dok, decoded = pcall(json.decode, raw)
            if dok and type(decoded) == "table" then
                u = decoded
            end
        end
    end
    if not u then
        u = {
            score = 1000,
            daily_ymd = calc_ymd(),
            daily_reward_used = 0,
            bet_ymd = calc_ymd(),
            daily_bet_used = 0,
            daily_net_profit = 0,
            free_abandon_ymd = calc_ymd(),
            daily_free_abandon_used = 0,
            first_ranks = { ["201"] = true },
            run_state = nil,
            replays = {},
            pending_bet_payouts = {},
            pending_settle_rewards = {},
        }
    end
    if u.run_state and u.run_state.pieces then
        for _, p in ipairs(u.run_state.pieces) do
            if p and type(p.inst_id) == "number" and p.inst_id >= state.next_inst_id then
                state.next_inst_id = p.inst_id + 1
            end
        end
    end
    u._last_access_ts = moon.time()
    ensure_user_daily_reset(u)
    state.users[uid] = u
    return u
end

local function save_user(uid)
    local u = state.users[uid]
    if not u then return end
    local addr_db = get_db_addr()
    if addr_db then
        pcall(Database.saveserverdata_with_key, addr_db, REDIS_KEY_USER_PREFIX .. tostring(uid), json.encode(u))
    end
end

local function refund_public_stage_to_pending(st)
    if not st then return end
    state.public_stage = nil
    for buid, b in pairs(st.bets or {}) do
        local bu = load_user(buid)
        table.insert(bu.pending_bet_payouts, {
            uid = buid, ticket_id = st.ticket_id, winner = 0,
            bet_side = b.side, bet_amount = b.amount, payout = b.amount,
            host_cheer_bonus = 0, refunded = true,
        })
        save_user(buid)
    end
end

local function cleanup_expired_and_has_active_ticket(uid, now_ts)
    local ts = now_ts or moon.time()
    local has_active = false
    for tid, tk in pairs(state.pending_tickets) do
        if ts > (tk.expire_ts or 0) then
            state.pending_tickets[tid] = nil
            if state.public_stage and state.public_stage.ticket_id == tid then
                refund_public_stage_to_pending(state.public_stage)
            end
        elseif tk.uid == uid then
            has_active = true
        end
    end
    if state.public_stage and ts > (state.public_stage.expire_ts or 0) then
        refund_public_stage_to_pending(state.public_stage)
    end
    return has_active
end

local function load_pool(round)
    local p = state.pools[round]
    if p then return p end
    local addr_db = get_db_addr()
    if addr_db then
        local ok, raw = pcall(Database.loadserverdata_with_key, addr_db, REDIS_KEY_POOL_PREFIX .. tostring(round))
        if ok and type(raw) == "table" then p = raw
        elseif ok and type(raw) == "string" and raw ~= "" then
            local dok, decoded = pcall(json.decode, raw)
            if dok and type(decoded) == "table" then p = decoded end
        end
    end
    p = p or {}
    state.pools[round] = p
    return p
end

local function push_pool_snapshot(round, snap)
    local pool = load_pool(round)
    table.insert(pool, snap)
    while #pool > POOL_MAX_PER_ROUND do
        table.remove(pool, 1)
    end
    local addr_db = get_db_addr()
    if addr_db then
        pcall(Database.saveserverdata_with_key, addr_db, REDIS_KEY_POOL_PREFIX .. tostring(round), json.encode(pool))
    end
end

local function get_match_bucket(score)
    local s = score or 1000
    local best_kv, best_bucket = -1, 1
    for _, cfg in pairs(GameCfg.GhostArenaReward or {}) do
        if cfg.category == 2 and (cfg.key_val or 0) <= s and (cfg.key_val or 0) >= best_kv then
            best_kv = cfg.key_val or 0
            best_bucket = cfg.match_bucket or 1
        end
    end
    return best_bucket
end

local function load_top_pool()
    if state.top_pool then return state.top_pool end
    local tp = {}
    local addr_db = get_db_addr()
    if addr_db then
        local ok, raw = pcall(Database.loadserverdata_with_key, addr_db, REDIS_KEY_TOP_POOL)
        if ok and type(raw) == "table" then tp = raw
        elseif ok and type(raw) == "string" and raw ~= "" then
            local dok, decoded = pcall(json.decode, raw)
            if dok and type(decoded) == "table" then tp = decoded end
        end
    end
    state.top_pool = tp
    return tp
end

local function push_top_pool_snapshot(snap)
    if not snap or (snap.uid or 0) <= 0 then return end
    local tp = load_top_pool()
    local replaced = false
    for i, old in ipairs(tp) do
        if old.uid == snap.uid then
            if (snap.score or 0) >= (old.score or 0) then
                tp[i] = snap
            end
            replaced = true
            break
        end
    end
    if not replaced then
        table.insert(tp, snap)
    end
    table.sort(tp, function(a, b)
        if (a.score or 0) ~= (b.score or 0) then return (a.score or 0) > (b.score or 0) end
        return (a.power or 0) > (b.power or 0)
    end)
    while #tp > TOP_POOL_MAX do
        table.remove(tp)
    end
    local addr_db = get_db_addr()
    if addr_db then
        pcall(Database.saveserverdata_with_key, addr_db, REDIS_KEY_TOP_POOL, json.encode(tp))
    end
end

local function count_placed_pieces(run)
    local cnt = 0
    for _, inst in ipairs(run and run.pieces or {}) do
        if (inst.row or -1) >= 0 then cnt = cnt + 1 end
    end
    return cnt
end

local function get_shop_weights(round)
    local r = math.max(1, math.min(8, round or 1))
    local cfg = GameCfg.GhostArenaReward and GameCfg.GhostArenaReward[300 + r]
    if cfg and cfg.shop_weights and #cfg.shop_weights >= 4 then
        return cfg.shop_weights
    end
    return { 6000, 3000, 1000, 0 }
end

local function pick_rarity(weights)
    local total = 0
    for _, w in ipairs(weights) do total = total + (w or 0) end
    if total <= 0 then return 1 end
    local r = math.random(1, total)
    for i, w in ipairs(weights) do
        r = r - (w or 0)
        if r <= 0 then return i end
    end
    return 1
end

local function roll_piece_for_round(round, filter_spec, weekly_affix_id)
    local weights = get_shop_weights(round)
    local rarity = pick_rarity(weights)
    local function matches(id, pcfg, enforce_rarity)
        if not (pcfg and pcfg.weight and pcfg.weight > 0) then return false end
        if (pcfg.min_round or 1) > round then return false end
        if enforce_rarity then
            -- Bug-A 修复: GhostArenaPiece.rarity 为 1..5 (灰/白/蓝/紫/金), 商店权重为 4 桶 [灰白,蓝,紫,金]
            local raw_r = pcfg.rarity or 1
            local r_eff = (raw_r <= 2) and 1 or ((raw_r == 3) and 2 or ((raw_r == 4) and 3 or 4))
            if r_eff ~= rarity then return false end
        end
        if filter_spec then
            local kv = GhostArenaSim.get_piece_kv(pcfg, 1)
            if filter_spec.kind == "fabao" then
                return kv.kind == "fabao"
            elseif filter_spec.kind == "corpse" then
                return id >= 1001 and id <= 1013
            elseif filter_spec.kind == "school" then
                return pcfg.school == filter_spec.val or kv.dual_school == filter_spec.val
            elseif filter_spec.kind == "recipe_half" then
                return (pcfg.recipe_partner_id or 0) > 0
            end
        end
        return true
    end

    local function eff_weight(pcfg)
        local w = (pcfg and pcfg.weight) or 0
        if weekly_affix_id == 301 and pcfg and pcfg.school == 5 then
            w = math.floor(w * 1.25)
        end
        return w
    end

    local cands = {}
    for id, pcfg in pairs(GameCfg.GhostArenaPiece or {}) do
        if matches(id, pcfg, true) then table.insert(cands, { id = id, w = eff_weight(pcfg) }) end
    end
    if #cands == 0 then
        for id, pcfg in pairs(GameCfg.GhostArenaPiece or {}) do
            if matches(id, pcfg, false) then table.insert(cands, { id = id, w = eff_weight(pcfg) }) end
        end
    end
    if #cands == 0 then
        for id, pcfg in pairs(GameCfg.GhostArenaPiece or {}) do
            if pcfg.weight and pcfg.weight > 0 and (pcfg.min_round or 1) <= round then
                table.insert(cands, { id = id, w = eff_weight(pcfg) })
            end
        end
    end
    if #cands == 0 then return 1001, 3 end
    local total = 0
    for _, c in ipairs(cands) do total = total + c.w end
    local r = math.random(1, total)
    for _, c in ipairs(cands) do
        r = r - c.w
        if r <= 0 then
            local pcfg = GameCfg.GhostArenaPiece[c.id]
            return c.id, (pcfg and pcfg.cost) or 3
        end
    end
    local pcfg = GameCfg.GhostArenaPiece[cands[1].id]
    return cands[1].id, (pcfg and pcfg.cost) or 3
end

local function collect_missing_recipe_partners(run)
    local owned = {}
    for _, inst in ipairs(run and run.pieces or {}) do
        if inst.piece_id and inst.piece_id > 0 then
            owned[inst.piece_id] = true
        end
    end
    local seen = {}
    local missing = {}
    for _, inst in ipairs(run and run.pieces or {}) do
        local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
        local partner_id = pcfg and pcfg.recipe_partner_id or 0
        if partner_id > 0 and not owned[partner_id] and not seen[partner_id] then
            local pr = GameCfg.GhostArenaPiece[partner_id]
            if pr and (pr.weight or 0) > 0 and (pr.min_round or 1) <= (run.round or 1) then
                seen[partner_id] = true
                table.insert(missing, partner_id)
            end
        end
    end
    return missing
end

local function roll_shop(run, force)
    local slot_cnt = get_cc(156, 4)
    local old_shop = run.shop or {}
    local new_shop = {}
    local is_partner_wish = (run.active_wish == 9)
    local missing_partners = is_partner_wish and collect_missing_recipe_partners(run) or {}
    local wish_spec = (run.active_wish and run.active_wish > 0 and run.active_wish <= 8) and WISH_LABELS_TO_FILTER[run.active_wish] or nil
    local fabao_spec = { kind = "fabao" }
    local half_spec = { kind = "recipe_half" }
    for i = 0, slot_cnt - 1 do
        local prev = old_shop[i + 1]
        if not force and prev and prev.locked and prev.piece_id and prev.piece_id > 0 then
            table.insert(new_shop, prev)
        else
            local pid, cost
            if is_partner_wish and i < 2 and #missing_partners > 0 then
                local pick_idx = math.random(1, #missing_partners)
                pid = table.remove(missing_partners, pick_idx)
                local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[pid]
                cost = (pcfg and pcfg.cost) or 4
            else
                local fspec
                if is_partner_wish and i == 0 then
                    fspec = half_spec
                elseif wish_spec and i < 2 then
                    fspec = wish_spec
                elseif not wish_spec and i == 2 then
                    fspec = fabao_spec
                end
                pid, cost = roll_piece_for_round(run.round, fspec, run.weekly_affix_id)
            end
            local is_bm = (i == slot_cnt - 1) and (run.round >= 2) and (math.random(1, 100) <= 45)
            local final_cost = is_bm and math.max(1, math.ceil(cost / 2)) or cost
            table.insert(new_shop, { slot_idx = i, piece_id = pid, cost = final_cost, locked = false, is_black_market = is_bm })
        end
    end
    run.shop = new_shop
end

local function roll_affix_choices(category, count)
    local cands = {}
    for id, acfg in pairs(GameCfg.GhostArenaAffix or {}) do
        if acfg.category == category then table.insert(cands, id) end
    end
    table.sort(cands)
    local picked = {}
    while #picked < count and #cands > 0 do
        local idx = math.random(1, #cands)
        table.insert(picked, cands[idx])
        table.remove(cands, idx)
    end
    return picked
end

local function weighted_pick_all_tag_pool(pool_id)
    if not pool_id or pool_id <= 0 then return 0 end
    local pool = GameCfg.AllTagPool and GameCfg.AllTagPool[pool_id]
    if not pool or not pool.all_tag then return 0 end
    local total = 0
    for _, w in pairs(pool.all_tag) do
        if w and w > 0 then total = total + w end
    end
    if total <= 0 then return 0 end
    local r = math.random(1, total)
    for item_id, w in pairs(pool.all_tag) do
        if w and w > 0 then
            r = r - w
            if r <= 0 then return item_id end
        end
    end
    return 0
end

local function next_bench_slot(run)
    local used = {}
    for _, inst in ipairs(run.pieces or {}) do
        if inst.row == -1 then used[inst.col] = true end
    end
    local cap = get_cc(157, 4)
    for i = 0, cap - 1 do
        if not used[i] then return i end
    end
    return nil
end

local function find_piece_inst(run, inst_id)
    for idx, inst in ipairs(run.pieces or {}) do
        if inst.inst_id == inst_id then return idx, inst end
    end
    return nil, nil
end

local function alloc_inst_id()
    local id = state.next_inst_id
    state.next_inst_id = state.next_inst_id + 1
    return id
end

-- 5A: 基于 Unix 秒级高位时间戳的单调 64-bit ID，彻底杜绝服务重启后与 DS ConsumedTicketIds / 历史 replay_id 撞车
local function alloc_monotonic_id(field_name)
    local base = (math.floor(moon.time() or os.time()) << 20)
    local cur = state[field_name] or 0
    if cur <= base then
        cur = base + 1
    else
        cur = cur + 1
    end
    state[field_name] = cur
    return cur
end

-- 6A: 浊煞内丹(1013)升星合并层数(封顶6)与已吞噬尸料属性，并同步刷新 absorbed_json
local function merge_swallow_pill_stats(dst, src)
    if not dst or dst.piece_id ~= 1013 then
        return
    end
    local function decode_absorbed(inst)
        if not inst then return {} end
        if type(inst.absorbed_stats) == "table" then
            local copy = {}
            for k, v in pairs(inst.absorbed_stats) do
                if type(v) == "number" then copy[k] = v end
            end
            return copy
        end
        if type(inst.absorbed_json) == "string" and inst.absorbed_json ~= "" then
            local dok, decoded = pcall(json.decode, inst.absorbed_json)
            if dok and type(decoded) == "table" then
                local copy = {}
                for k, v in pairs(decoded) do
                    if type(v) == "number" then copy[k] = v end
                end
                return copy
            end
        end
        return {}
    end
    local merged = decode_absorbed(dst)
    local total_stacks = dst.stacks or 0
    if src then
        local src_abs = decode_absorbed(src)
        for k, v in pairs(src_abs) do
            merged[k] = (merged[k] or 0) + v
        end
        total_stacks = total_stacks + (src.stacks or 0)
    end
    dst.stacks = math.min(6, total_stacks)
    dst.absorbed_stats = merged
    dst.absorbed_json = (next(merged) ~= nil) and json.encode(merged) or ""
end

-- 方案 C: 四层混合漏斗匹配 (L0:R8榜前Top-10镜像 / L1:同轮×同段位桶×±25%战力 / L2:邻桶±40% / L3:同轮综合最近 / L4:GhostArenaBot冷启动)
local function pick_opponent(round, my_uid, my_score, my_power, last_opp_uid)
    local r = math.max(1, math.min(8, round or 1))
    local score_me = my_score or 1000
    local my_bucket = get_match_bucket(score_me)
    local diff_limit = get_cc(160, 2500) / 10000.0
    local last_uid = last_opp_uid or 0

    local function rel_power_diff(snap)
        local sp = snap and snap.power or 0
        if sp <= 0 or (my_power or 0) <= 0 then return 0 end
        return math.abs(sp - my_power) / math.max(1, my_power)
    end

    -- L0: R8 无尽终局 70% 优先匹配全服高分榜前 Top-10 镜像
    if r >= 8 then
        local tp = load_top_pool()
        local top_cands = {}
        for _, snap in ipairs(tp) do
            if snap.uid ~= my_uid and snap.uid ~= last_uid then
                table.insert(top_cands, snap)
            end
        end
        if #top_cands > 0 and math.random(1, 100) <= 70 then
            table.sort(top_cands, function(a, b)
                return math.abs((a.score or 1000) - score_me) < math.abs((b.score or 1000) - score_me)
            end)
            local picked = top_cands[math.random(1, math.min(3, #top_cands))]
            local copy = {}
            for k, v in pairs(picked) do copy[k] = v end
            copy.is_top_rival = true
            copy.match_layer = "L0"
            return copy, false
        end
    end

    local pool = load_pool(r)
    local all_other, no_repeat = {}, {}
    for _, snap in ipairs(pool) do
        if snap.uid ~= my_uid then
            table.insert(all_other, snap)
            if last_uid == 0 or snap.uid ~= last_uid then
                table.insert(no_repeat, snap)
            end
        end
    end
    local base_cands = (#no_repeat > 0) and no_repeat or all_other

    if #base_cands > 0 then
        -- L1: 同轮 × 同段位桶 × ±Pet_ArenaPowerDiffPct (±25%)
        local l1 = {}
        for _, snap in ipairs(base_cands) do
            local sb = snap.bucket or get_match_bucket(snap.score or 1000)
            if sb == my_bucket and rel_power_diff(snap) <= diff_limit then
                table.insert(l1, snap)
            end
        end
        if #l1 > 0 then
            local picked = l1[math.random(1, #l1)]
            local copy = {}
            for k, v in pairs(picked) do copy[k] = v end
            copy.match_layer = "L1"
            return copy, false
        end

        -- L2: 同轮 × 邻桶(|bucket_diff|<=1) × ±(diff_limit+15%)
        local l2 = {}
        for _, snap in ipairs(base_cands) do
            local sb = snap.bucket or get_match_bucket(snap.score or 1000)
            if math.abs(sb - my_bucket) <= 1 and rel_power_diff(snap) <= (diff_limit + 0.15) then
                table.insert(l2, snap)
            end
        end
        if #l2 > 0 then
            local picked = l2[math.random(1, #l2)]
            local copy = {}
            for k, v in pairs(picked) do copy[k] = v end
            copy.match_layer = "L2"
            return copy, false
        end

        -- L3: 同轮综合最近 Top-3
        table.sort(base_cands, function(a, b)
            local da = math.abs((a.score or 1000) - score_me) * 0.6 + rel_power_diff(a) * 400
            local db = math.abs((b.score or 1000) - score_me) * 0.6 + rel_power_diff(b) * 400
            return da < db
        end)
        local picked = base_cands[math.random(1, math.min(3, #base_cands))]
        local copy = {}
        for k, v in pairs(picked) do copy[k] = v end
        copy.match_layer = "L3"
        return copy, false
    end

    -- L4: 冷启动保底 GhostArenaBot 模板 (按轮次平滑映射品阶继承率 6000..16500)
    local bot_list = {}
    for _, bcfg in pairs(GameCfg.GhostArenaBot or {}) do
        if bcfg.round == r then table.insert(bot_list, bcfg) end
    end
    if #bot_list == 0 then return nil, true end
    local bot = bot_list[math.random(1, #bot_list)]
    local pets_raw, pieces_raw = {}, {}
    pcall(function() pets_raw = json.decode(bot.pets_json or "[]") or {} end)
    pcall(function() pieces_raw = json.decode(bot.pieces_json or "[]") or {} end)
    local bot_rate = math.min(18000, 6000 + (r - 1) * 1500)
    local pets = {}
    for _, p in ipairs(pets_raw) do
        table.insert(pets, {
            config_id = p.cfg or 1017000,
            slot_idx = p.slot or 0,
            is_core = (p.core == 1),
            row = ((p.slot or 0) < 3) and 0 or 1,
            col = (p.slot or 0) % 3,
            is_bot = true,
            hp_rate = bot_rate,
            atk_rate = bot_rate,
            def_rate = bot_rate,
        })
    end
    local pieces = {}
    for idx, pc in ipairs(pieces_raw) do
        table.insert(pieces, {
            inst_id = 9000 + idx,
            piece_id = pc.id or 1001,
            star = pc.s or 1,
            row = pc.r or 0,
            col = pc.c or 0,
            rot = pc.rot or 0,
        })
    end
    return {
        uid = 0,
        name = "斗灵台傀儡·" .. tostring(bot.id),
        talent_id = bot.talent_id or 0,
        mid_event_id = bot.mid_event_id or 0,
        pets = pets,
        pieces = pieces,
        match_layer = "L4",
    }, true
end

-- 修复审计缺陷 #1: 完整读取 GhostArenaReward.bonus_pool_id / upgrade_pool_id 并按 AllTagPool 加权产出真实技能书!
-- 同时支持无尽论道 R6-R8 零风险 5 胜保底 + 每场无尽胜额外 +15 精魄
local function settle_run_rewards(u, wins)
    local capped_wins = math.max(0, math.min(5, wins or 0))
    local endless_wins = math.max(0, (wins or 0) - 5)
    local win_cfg = GameCfg.GhostArenaReward and GameCfg.GhostArenaReward[100 + capped_wins]
    local score_delta = (win_cfg and win_cfg.score_delta) or 0
    u.score = math.max(0, (u.score or 1000) + score_delta)

    local rewards = {}
    local daily_limit = get_cc(135, 3)
    if (u.daily_reward_used or 0) < daily_limit and win_cfg then
        u.daily_reward_used = (u.daily_reward_used or 0) + 1
        for cid, cnt in pairs(win_cfg.daily_reward or {}) do
            rewards[cid] = (rewards[cid] or 0) + cnt
        end
        if endless_wins > 0 then
            rewards[32] = (rewards[32] or 0) + endless_wins * ENDLESS_BONUS_JINGPO_PER_WIN
        end
        -- 读取并抽取 bonus_pool_id / upgrade_pool_id 真实技能书奖励!
        if (win_cfg.bonus_pool_id or 0) > 0 and (win_cfg.bonus_rate_pct or 0) > 0 then
            if math.random(1, 10000) <= win_cfg.bonus_rate_pct then
                local chosen_pool = win_cfg.bonus_pool_id
                if (win_cfg.upgrade_pool_id or 0) > 0 and (win_cfg.upgrade_rate_pct or 0) > 0 then
                    if math.random(1, 10000) <= win_cfg.upgrade_rate_pct then
                        chosen_pool = win_cfg.upgrade_pool_id
                    end
                end
                local book_id = weighted_pick_all_tag_pool(chosen_pool)
                if book_id > 0 then
                    rewards[book_id] = (rewards[book_id] or 0) + 1
                end
            end
        end
    end

    -- 6大段位首晋奖励(201..206)
    for rid = 201, 206 do
        local rcfg = GameCfg.GhostArenaReward and GameCfg.GhostArenaReward[rid]
        if rcfg and u.score >= (rcfg.key_val or 999999) and not u.first_ranks[tostring(rid)] then
            u.first_ranks[tostring(rid)] = true
            for cid, cnt in pairs(rcfg.first_reward or {}) do
                rewards[cid] = (rewards[cid] or 0) + cnt
            end
        end
    end

    u.run_state = nil
    u.run_pet_meta = nil
    return score_delta, rewards
end

local function has_empty_unlocked_cell(run)
    local occ = 0
    for _, inst in ipairs(run.pieces or {}) do
        if (inst.row or -1) >= 0 then
            local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
            if pcfg then
                local cells = GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)
                for _, cell in ipairs(cells) do
                    if GhostArenaSim.in_bounds(cell.r, cell.c) then
                        occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c)
                    end
                end
            end
        end
    end
    for r = 0, GhostArenaSim.ROWS - 1 do
        for c = 0, GhostArenaSim.COLS - 1 do
            if GhostArenaSim.is_cell_unlocked(run.unlock_mask, r, c) and (occ & GhostArenaSim.cell_bit(r, c)) == 0 then
                return true
            end
        end
    end
    return false
end

local function grant_piece_to_bag_or_bench(run, piece_id, star)
    local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[piece_id]
    if not pcfg then return false end
    local r, c, rot = GhostArenaSim.find_first_fit(run.unlock_mask, run.pieces, GameCfg.GhostArenaPiece, pcfg, {0, 1, 2, 3})
    if r ~= nil then
        table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = piece_id, star = star or 1, row = r, col = c, rot = rot or 0, stacks = 0, absorbed_json = "" })
        return true
    end
    local bs = next_bench_slot(run)
    if bs ~= nil then
        table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = piece_id, star = star or 1, row = -1, col = bs, rot = 0, stacks = 0, absorbed_json = "" })
        return true
    end
    return false
end

local function try_spawn_black_market_ash(run)
    for r = 0, GhostArenaSim.ROWS - 1 do
        for c = 0, GhostArenaSim.COLS - 1 do
            if GhostArenaSim.is_cell_unlocked(run.unlock_mask, r, c) then
                local occ = false
                for _, inst in ipairs(run.pieces or {}) do
                    if (inst.row or -1) >= 0 then
                        local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
                        if pcfg then
                            local cells = GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)
                            for _, cell in ipairs(cells) do
                                if cell.r == r and cell.c == c then occ = true break end
                            end
                        end
                    end
                    if occ then break end
                end
                if not occ then
                    table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = GhostArenaSim.CURSE_ASH_ID, star = 1, row = r, col = c, rot = 0, stacks = 0, absorbed_json = "" })
                    return true
                end
            end
        end
    end
    return false
end

local function pre_combat_swallow_pills(run)
    local consumed_map = {}
    local to_remove = {}
    for _, inst in ipairs(run.pieces or {}) do
        if inst.piece_id == 1013 and (inst.row or -1) > 0 and (inst.stacks or 0) < 6 then
            local target_idx, target_inst = nil, nil
            for idx, o in ipairs(run.pieces or {}) do
                if o ~= inst and not consumed_map[idx] and o.row == inst.row - 1 and o.col == inst.col and o.piece_id >= 1001 and o.piece_id <= 1012 then
                    target_idx, target_inst = idx, o
                    break
                end
            end
            if target_inst then
                consumed_map[target_idx] = true
                table.insert(to_remove, target_idx)
                local fcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[target_inst.piece_id]
                local fkv = GhostArenaSim.get_piece_kv(fcfg, target_inst.star)
                local cur = {}
                if inst.absorbed_json and inst.absorbed_json ~= "" then
                    pcall(function() cur = json.decode(inst.absorbed_json) or {} end)
                end
                for k, v in pairs(fkv) do
                    if type(v) == "number" and k ~= "scope" then
                        cur[k] = (cur[k] or 0) + v
                    end
                end
                inst.absorbed_stats = cur
                inst.absorbed_json = json.encode(cur)
                inst.stacks = (inst.stacks or 0) + 1
            end
        end
    end
    if #to_remove > 0 then
        table.sort(to_remove, function(a, b) return a > b end)
        for _, idx in ipairs(to_remove) do
            table.remove(run.pieces, idx)
        end
    end
end

local handlers = {}

function handlers.Info(uid)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", enabled = false }
    end
    local u = load_user(uid)
    if u.run_state then
        u.run_state.free_rerolls_left = math.max(0, DAILY_FREE_ABANDON_LIMIT - (u.daily_free_abandon_used or 0))
    end
    return {
        code = ErrorCode.None, error = "", enabled = true,
        score = u.score or 1000,
        daily_reward_used = u.daily_reward_used or 0,
        weekly_affix_id = get_weekly_affix_id(),
        run_state = u.run_state,
    }
end

function handlers.StartRun(uid, pet_snapshots, pet_slots, core_slot)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启" }
    end
    local u = load_user(uid)
    if cleanup_expired_and_has_active_ticket(uid, moon.time()) then
        return { code = ErrorCode.ParamInvalid, error = "当前有正在进行中的战斗，请等待结算", run_state = u.run_state }
    end
    local init_pets = {}
    local pet_meta = {}
    local default_slots = { 1, 3, 5 }
    local used_slots = {}
    local chosen_core = (core_slot ~= nil and core_slot >= 0 and core_slot <= 5) and core_slot or default_slots[2]

    for i = 1, 3 do
        local snap = pet_snapshots and pet_snapshots[i]
        local req_slot = pet_slots and pet_slots[i]
        local sl = (req_slot ~= nil and req_slot >= 0 and req_slot <= 5 and not used_slots[req_slot]) and req_slot or default_slots[i]
        while used_slots[sl] do sl = (sl + 1) % 6 end
        used_slots[sl] = true
        local is_core = (sl == chosen_core)
        table.insert(init_pets, {
            ghost_uniqid = (snap and snap.ghost_uniqid) or 0,
            config_id = (snap and snap.config_id and snap.config_id > 0) and snap.config_id or 1017000,
            row = (sl < 3) and 0 or 1,
            col = sl % 3,
            slot_idx = sl,
            is_core = is_core,
        })
        pet_meta[i] = {
            quality = (snap and snap.quality) or 1,
            is_variant = (snap and snap.is_variant) and true or false,
            is_rental = (snap and snap.is_rental) and true or false,
            hp_rate = (snap and snap.hp_rate) or 10000,
            atk_rate = (snap and snap.atk_rate) or 10000,
            def_rate = (snap and snap.def_rate) or 10000,
            nature = (snap and snap.nature) or 0,
            pet_passives = (snap and snap.pet_passives) or {},
        }
    end

    -- 7A: 阵眼主将不变量兜底(防止 proto3 默认 core_slot=0 与 pet_slots={1,3,5} 不匹配导致全队无阵眼)
    local has_core = false
    for _, p in ipairs(init_pets) do
        if p.is_core then has_core = true break end
    end
    if not has_core and #init_pets > 0 then
        init_pets[1].is_core = true
        chosen_core = init_pets[1].slot_idx
    end

    local run_id = alloc_monotonic_id("next_run_id")
    local run = {
        run_id = run_id,
        round = 1,
        rounds_fought = 0,
        wins = 0,
        lives = get_cc(149, 3),
        gold = get_cc(150, 10),
        unlock_mask = GhostArenaSim.DEFAULT_INIT_MASK,
        pending_expand = 0,
        weekly_affix_id = get_weekly_affix_id(),
        pets = init_pets,
        pieces = {},
        shop = {},
        talent_id = 0,
        mid_event_id = 0,
        mid_event_done = false,
        pending_choices = roll_affix_choices(1, 3),
        core_slot = chosen_core,
        talisman_id = 1,
        active_wish = 0,
        streak = 0,
        free_refresh = 0,
        in_endless = false,
        endless_stage = 0,
        treasure_done = false,
        pending_r5_choice = false,
        free_rerolls_left = math.max(0, DAILY_FREE_ABANDON_LIMIT - (u.daily_free_abandon_used or 0)),
    }
    -- 开局赠送基础件供玩家即刻上手拼袋（与定稿原型 confirmDraft 对齐：鬼头大刀/替身纸人入袋，刽子手血布入托盘）
    grant_piece_to_bag_or_bench(run, 1022, 1) -- 鬼头大刀
    grant_piece_to_bag_or_bench(run, 1032, 1) -- 替身纸人
    local bs_bloodrag = next_bench_slot(run) or 0
    table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = 1012, star = 1, row = -1, col = bs_bloodrag, rot = 0, stacks = 0, absorbed_json = "" }) -- 刽子手血布
    roll_shop(run, true)
    u.run_state = run
    u.run_pet_meta = pet_meta
    save_user(uid)
    return { code = ErrorCode.None, error = "", run_state = run }
end

function handlers.ShopOp(uid, msg)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启" }
    end
    local u = load_user(uid)
    local run = u.run_state
    if not run then
        return { code = ErrorCode.ParamInvalid, error = "当前无进行中对局" }
    end
    -- 战斗进行中严禁通过任何 ShopOp 修改棋子/阵盘/词缀，防止破坏结算快照
    if cleanup_expired_and_has_active_ticket(uid, moon.time()) then
        return { code = ErrorCode.ParamInvalid, error = "当前有正在进行中的战斗，请等待结算", run_state = run }
    end

    local op = msg.op or 0
    local settled_score_delta = 0

    if op == 1 then -- 购买 (自动升星 / 找空入袋 / 托盘兜底; 黑市半价附带业障死灰)
        local sidx = (msg.arg1 or -1) + 1
        local item = run.shop and run.shop[sidx]
        if not item or not item.piece_id or item.piece_id == 0 then
            return { code = ErrorCode.ParamInvalid, error = "商品不存在或已售出", run_state = run }
        end
        if run.gold < item.cost then
            return { code = ErrorCode.CoinNotEnough, error = "斗灵钱不足", run_state = run }
        end
        if item.is_black_market and not has_empty_unlocked_cell(run) then
            return { code = ErrorCode.BagFull, error = "黑市半价货需预留 1 格空位容纳业障死灰", run_state = run }
        end
        local merged = false
        for _, inst in ipairs(run.pieces or {}) do
            if inst.piece_id == item.piece_id and inst.star == 1 then
                run.gold = run.gold - item.cost
                inst.star = 2
                if inst.piece_id == 1013 then
                    merge_swallow_pill_stats(inst, nil)
                end
                merged = true
                break
            end
        end
        if not merged then
            local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[item.piece_id]
            local r, c, rot = pcfg and GhostArenaSim.find_first_fit(run.unlock_mask, run.pieces, GameCfg.GhostArenaPiece, pcfg, {0, 1, 2, 3}) or nil
            if r ~= nil then
                run.gold = run.gold - item.cost
                table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = item.piece_id, star = 1, row = r, col = c, rot = rot or 0, stacks = 0, absorbed_json = "" })
            else
                local bs = next_bench_slot(run)
                if bs == nil then
                    return { code = ErrorCode.BagFull, error = "诡袋与暂存托盘已满", run_state = run }
                end
                run.gold = run.gold - item.cost
                table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = item.piece_id, star = 1, row = -1, col = bs, rot = 0, stacks = 0, absorbed_json = "" })
            end
        end
        if item.is_black_market then
            try_spawn_black_market_ash(run)
        end
        item.piece_id = 0
        item.locked = false
        item.is_black_market = false

    elseif op == 2 then -- 出售 (拦截业障死灰 1099)
        local idx, inst = find_piece_inst(run, msg.inst_id or 0)
        if not inst then
            return { code = ErrorCode.ParamInvalid, error = "物件不存在", run_state = run }
        end
        if inst.piece_id == GhostArenaSim.CURSE_ASH_ID then
            return { code = ErrorCode.ParamInvalid, error = "业障死灰不可出售", run_state = run }
        end
        local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
        local base_cost = (pcfg and pcfg.cost) or 2
        local star = inst.star or 1
        local refund = (star >= 3) and (base_cost * 2) or ((star == 2) and base_cost or math.max(1, math.floor(base_cost / 2)))
        run.gold = run.gold + refund
        table.remove(run.pieces, idx)

    elseif op == 3 then -- 刷新 (支持 free_refresh 与刷新减费)
        local bag = GhostArenaSim.solve_bag(run.pieces, run.talent_id, run.mid_event_id, run.weekly_affix_id, { GhostArenaPiece = GameCfg.GhostArenaPiece, GhostArenaAffix = GameCfg.GhostArenaAffix })
        local base_cost = get_cc(152, 2)
        local cost = ((run.free_refresh or 0) > 0) and 0 or math.max(1, base_cost - (bag.refresh_disc or 0))
        if run.gold < cost then
            return { code = ErrorCode.CoinNotEnough, error = "斗灵钱不足", run_state = run }
        end
        run.gold = run.gold - cost
        if (run.free_refresh or 0) > 0 then run.free_refresh = run.free_refresh - 1 end
        roll_shop(run, false)

    elseif op == 4 then -- 锁定/解锁商店槽位
        local sidx = (msg.arg1 or -1) + 1
        local item = run.shop and run.shop[sidx]
        if not item then
            return { code = ErrorCode.ParamInvalid, error = "商品槽位非法", run_state = run }
        end
        item.locked = not item.locked

    elseif op == 5 then -- 移位/旋转 (6x4 24-bit 校验)
        local _, inst = find_piece_inst(run, msg.inst_id or 0)
        if not inst then
            return { code = ErrorCode.ParamInvalid, error = "物件不存在", run_state = run }
        end
        local nr, nc, nrot = msg.arg2 or -1, msg.arg3 or 0, (msg.arg4 or inst.rot or 0) % 4
        local old_r, old_c, old_rot = inst.row, inst.col, inst.rot
        if nr < 0 then
            if inst.piece_id == GhostArenaSim.CURSE_ASH_ID then
                return { code = ErrorCode.ParamInvalid, error = "业障死灰不可移出诡袋", run_state = run }
            end
            nr = -1
            local target_col = (old_r >= 0) and next_bench_slot(run) or old_c
            if target_col == nil then
                return { code = ErrorCode.BagFull, error = "暂存托盘已满", run_state = run }
            end
            inst.row, inst.col, inst.rot = nr, target_col, nrot
        else
            inst.row, inst.col, inst.rot = nr, nc, nrot
            local ok, why = GhostArenaSim.validate_board_mask(run.unlock_mask, run.pets, run.pieces, GameCfg.GhostArenaPiece)
            if not ok then
                inst.row, inst.col, inst.rot = old_r, old_c, old_rot
                return { code = ErrorCode.GhostArenaInvalidBoard, error = "摆盘非法:" .. tostring(why), run_state = run }
            end
        end

    elseif op == 6 then -- 同件同星升星
        local _, a = find_piece_inst(run, msg.inst_id or 0)
        local bi, b = find_piece_inst(run, msg.inst_id_b or 0)
        if not a or not b or a == b or a.piece_id ~= b.piece_id or a.star ~= b.star or a.star >= 3 then
            return { code = ErrorCode.ParamInvalid, error = "升星材料不匹配", run_state = run }
        end
        a.star = a.star + 1
        if a.piece_id == 1013 then
            merge_swallow_pill_stats(a, b)
        end
        table.remove(run.pieces, bi)

    elseif op == 7 then -- 13 组跨件正交相邻合炼
        local _, a = find_piece_inst(run, msg.inst_id or 0)
        local bi, b = find_piece_inst(run, msg.inst_id_b or 0)
        if not a or not b or a == b then
            return { code = ErrorCode.ParamInvalid, error = "合炼材料非法", run_state = run }
        end
        if not GhostArenaSim.are_pieces_adjacent(GameCfg.GhostArenaPiece, a, b) then
            return { code = ErrorCode.ParamInvalid, error = "两件配方物件须在诡袋内正交相邻", run_state = run }
        end
        local acfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[a.piece_id]
        local bcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[b.piece_id]
        local result_id = 0
        if acfg and acfg.recipe_partner_id == b.piece_id and (acfg.recipe_result_id or 0) > 0 then
            result_id = acfg.recipe_result_id
        elseif bcfg and bcfg.recipe_partner_id == a.piece_id and (bcfg.recipe_result_id or 0) > 0 then
            result_id = bcfg.recipe_result_id
        end
        if result_id <= 0 then
            return { code = ErrorCode.ParamInvalid, error = "不可合炼", run_state = run }
        end
        local save_a_r, save_a_c, save_a_rot, save_a_id, save_a_star = a.row, a.col, a.rot, a.piece_id, a.star or 1
        local save_b_r, save_b_c, save_b_rot = b.row, b.col, b.rot
        local out_star = ((a.star or 1) >= 2 and (b.star or 1) >= 2) and 2 or 1
        table.remove(run.pieces, bi)
        local out_cfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[result_id]
        local idx_a = find_piece_inst(run, a.inst_id)
        if idx_a then table.remove(run.pieces, idx_a) end
        -- 优先尝试落在主材料 a / b 原锚点(保留天枢阵眼格占位), 再回退全局找空
        local placed_anchor = false
        if out_cfg then
            local occ = 0
            for _, inst in ipairs(run.pieces or {}) do
                if (inst.row or -1) >= 0 then
                    local icfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
                    if icfg then
                        for _, cell in ipairs(GhostArenaSim.rot_piece_shared(icfg, inst.row, inst.col, inst.rot or 0)) do
                            if GhostArenaSim.in_bounds(cell.r, cell.c) then occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c) end
                        end
                    end
                end
            end
            local anchors = {
                { r = save_a_r, c = save_a_c, rots = { save_a_rot or 0, ((save_a_rot or 0) + 1) % 4, ((save_a_rot or 0) + 2) % 4, ((save_a_rot or 0) + 3) % 4 } },
                { r = save_b_r, c = save_b_c, rots = { save_b_rot or 0, ((save_b_rot or 0) + 1) % 4, ((save_b_rot or 0) + 2) % 4, ((save_b_rot or 0) + 3) % 4 } },
            }
            for _, anc in ipairs(anchors) do
                if anc.r >= 0 and not placed_anchor then
                    for _, rot in ipairs(anc.rots) do
                        if GhostArenaSim.can_place_at(run.unlock_mask, occ, out_cfg, anc.r, anc.c, rot) then
                            table.insert(run.pieces, { inst_id = alloc_inst_id(), piece_id = result_id, star = out_star, row = anc.r, col = anc.c, rot = rot, stacks = 0, absorbed_json = "" })
                            placed_anchor = true
                            break
                        end
                    end
                end
            end
        end
        local ok_put = placed_anchor or grant_piece_to_bag_or_bench(run, result_id, out_star)
        if not ok_put then
            table.insert(run.pieces, { inst_id = a.inst_id, piece_id = save_a_id, star = save_a_star, row = save_a_r, col = save_a_c, rot = save_a_rot })
            table.insert(run.pieces, b)
            return { code = ErrorCode.BagFull, error = "空间不足，请先腾出空位", run_state = run }
        end

    elseif op == 8 then -- 24-bit 相邻扩格 (0..23)
        if (run.pending_expand or 0) <= 0 then
            return { code = ErrorCode.ParamInvalid, error = "无待扩格点数", run_state = run }
        end
        local cell_idx = msg.arg1 or -1
        if cell_idx < 0 or cell_idx >= 24 then
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "格子索引越界", run_state = run }
        end
        local bit = 1 << cell_idx
        if (run.unlock_mask & bit) ~= 0 then
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "该格已解锁", run_state = run }
        end
        if not GhostArenaSim.check_cell_orth_adj(run.unlock_mask, cell_idx) then
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "仅可展开与已解锁格正交相邻的格子", run_state = run }
        end
        run.unlock_mask = run.unlock_mask | bit
        run.pending_expand = run.pending_expand - 1

    elseif op == 9 then -- 选择开局阴司秘卷
        local tid = msg.arg1 or 0
        local valid = false
        for _, cid in ipairs(run.pending_choices or {}) do
            if cid == tid then valid = true break end
        end
        if not valid then
            return { code = ErrorCode.ParamInvalid, error = "秘卷候选非法", run_state = run }
        end
        local acfg = GameCfg.GhostArenaAffix and GameCfg.GhostArenaAffix[tid]
        if not acfg or (acfg.category or 0) ~= 1 then
            return { code = ErrorCode.ParamInvalid, error = "秘卷类别非法", run_state = run }
        end
        run.talent_id = tid
        run.pending_choices = {}
        if acfg then
            local kv = GhostArenaSim.parse_kv(acfg.param_str)
            if kv.init_gold then run.gold = run.gold + kv.init_gold end
            if kv.free_refresh then run.free_refresh = (run.free_refresh or 0) + kv.free_refresh end
            if kv.extra_unlock_cells then run.pending_expand = (run.pending_expand or 0) + kv.extra_unlock_cells end
            if kv.grant_piece then grant_piece_to_bag_or_bench(run, kv.grant_piece, 1) end
            if kv.grant_curse then try_spawn_black_market_ash(run) end
        end

    elseif op == 10 then -- 选择 R3 幽冥奇遇
        local eid = msg.arg1 or 0
        local valid = false
        for _, cid in ipairs(run.pending_choices or {}) do
            if cid == eid then valid = true break end
        end
        if not valid then
            return { code = ErrorCode.ParamInvalid, error = "奇遇候选非法", run_state = run }
        end
        local acfg = GameCfg.GhostArenaAffix and GameCfg.GhostArenaAffix[eid]
        if not acfg or (acfg.category or 0) ~= 2 then
            return { code = ErrorCode.ParamInvalid, error = "奇遇类别非法", run_state = run }
        end
        local kv = GhostArenaSim.parse_kv(acfg.param_str)
        if kv and kv.cost_life and (run.lives or 0) <= kv.cost_life then
            return { code = ErrorCode.ParamInvalid, error = "魂火不足 2 颗，无法选择背水燃魂", run_state = run }
        end
        run.mid_event_id = eid
        run.mid_event_done = true
        run.pending_choices = {}
        if kv then
            if kv.free_upgrade_star then
                for _, inst in ipairs(run.pieces or {}) do
                    if inst.piece_id ~= GhostArenaSim.CURSE_ASH_ID and (inst.star or 1) < 3 then
                        inst.star = (inst.star or 1) + 1
                        break
                    end
                end
            end
            if kv.grant_piece then grant_piece_to_bag_or_bench(run, kv.grant_piece, 1) end
            if kv.cleanse_curse_gold then
                local keep, cnt = {}, 0
                for _, inst in ipairs(run.pieces or {}) do
                    if inst.piece_id == GhostArenaSim.CURSE_ASH_ID then cnt = cnt + 1 else table.insert(keep, inst) end
                end
                run.pieces = keep
                run.gold = run.gold + cnt * kv.cleanse_curse_gold
            end
            if kv.heal_life then
                if (run.lives or 0) < get_cc(149, 3) then run.lives = (run.lives or 0) + 1
                else run.gold = run.gold + (kv.full_life_gold or 6) end
            end
            if kv.cost_life then run.lives = math.max(1, run.lives - kv.cost_life) end
            if kv.gold then run.gold = run.gold + kv.gold end
            if kv.extra_unlock_cells then run.pending_expand = (run.pending_expand or 0) + kv.extra_unlock_cells end
        end

    elseif op == 11 then -- 放弃结算 (修复审计缺陷 #3: 每日 0 战免费重开上限 2 次!)
        if cleanup_expired_and_has_active_ticket(uid, moon.time()) then
            return { code = ErrorCode.ParamInvalid, error = "当前有正在进行中的战斗，请等待结算", run_state = run }
        end
        if (run.wins or 0) == 0 and (run.rounds_fought or 0) == 0 and (u.daily_free_abandon_used or 0) < DAILY_FREE_ABANDON_LIMIT then
            u.daily_free_abandon_used = (u.daily_free_abandon_used or 0) + 1
            u.run_state = nil
            u.run_pet_meta = nil
            save_user(uid)
            return { code = ErrorCode.None, error = "", run_state = nil, settled_score_delta = 0, rewards = {}, new_score = nil }
        end
        local score_delta, rewards = settle_run_rewards(u, run.wins or 0)
        settled_score_delta = score_delta
        save_user(uid)
        return { code = ErrorCode.None, error = "", run_state = nil, settled_score_delta = settled_score_delta, rewards = rewards, new_score = u.score }

    elseif op == 12 then -- 香火祈愿 (1..8=流派/法宝/尸料 2斗灵钱; 9=寻配祈愿 3斗灵钱)
        local w = msg.arg1 or 0
        if w < 0 or w > 9 then return { code = ErrorCode.ParamInvalid, error = "祈愿类型非法", run_state = run } end
        if w > 0 then
            local wish_cost = (w == 9) and 3 or 2
            if run.gold < wish_cost then return { code = ErrorCode.CoinNotEnough, error = "斗灵钱不足", run_state = run } end
            run.gold = run.gold - wish_cost
            run.active_wish = w
            roll_shop(run, false)
        else
            run.active_wish = 0
        end

    elseif op == 13 then -- 免费切换御主锦囊符 (1定身符 / 2霹雳弹 / 3回春符)
        local tid = msg.arg1 or 1
        if tid < 1 or tid > 3 then return { code = ErrorCode.ParamInvalid, error = "锦囊符非法", run_state = run } end
        run.talisman_id = tid

    elseif op == 14 then -- R4 阴司藏宝阁 3 选 1 免费重宝
        local tr_id = msg.arg1 or 0
        local valid = false
        for _, cid in ipairs(run.pending_choices or {}) do
            if cid == tr_id then valid = true break end
        end
        if not valid then
            return { code = ErrorCode.ParamInvalid, error = "藏宝阁候选非法", run_state = run }
        end
        local acfg = GameCfg.GhostArenaAffix and GameCfg.GhostArenaAffix[tr_id]
        if not acfg or (acfg.category or 0) ~= 4 then
            return { code = ErrorCode.ParamInvalid, error = "藏宝阁重宝类别非法", run_state = run }
        end
        run.treasure_done = true
        run.pending_choices = {}
        if acfg then
            local kv = GhostArenaSim.parse_kv(acfg.param_str)
            if kv.grant_piece then grant_piece_to_bag_or_bench(run, kv.grant_piece, 1) end
        end

    elseif op == 15 then -- R5 五胜封尊双选 (arg1=0见好就收 / 1踏入无尽R6-R8)
        if not run.pending_r5_choice then
            return { code = ErrorCode.ParamInvalid, error = "当前不在五胜抉择阶段", run_state = run }
        end
        run.pending_r5_choice = false
        if (msg.arg1 or 0) == 1 then
            local bag_now = GhostArenaSim.solve_bag(run.pieces, run.talent_id, run.mid_event_id, run.weekly_affix_id, { GhostArenaPiece = GameCfg.GhostArenaPiece, GhostArenaAffix = GameCfg.GhostArenaAffix })
            local interest = math.min(get_cc(154, 3), math.floor((run.gold or 0) / math.max(1, get_cc(153, 5))))
            local streak_bonus = (math.abs(run.streak or 0) >= 2) and 1 or 0
            local round_income = get_cc(151, 8) + interest + (bag_now.gold_bonus or 0) + streak_bonus
            run.in_endless = true
            run.endless_stage = 1
            run.round = 6
            run.pending_expand = (run.pending_expand or 0) + 4
            run.gold = (run.gold or 0) + round_income + 6
            roll_shop(run, false)
        else
            local score_delta, rewards = settle_run_rewards(u, run.wins or 5)
            save_user(uid)
            return { code = ErrorCode.None, error = "", run_state = nil, settled_score_delta = score_delta, rewards = rewards, new_score = u.score }
        end

    elseif op == 16 then -- 调整 3D 6-slot 灵宠站位与阵眼
        local pidx = (msg.arg1 or 0) + 1
        local target_slot = msg.arg2 or 0
        local set_core = (msg.arg3 or 0) == 1
        if pidx < 1 or pidx > #(run.pets or {}) or target_slot < 0 or target_slot > 5 then
            return { code = ErrorCode.ParamInvalid, error = "站位参数非法", run_state = run }
        end
        local moving = run.pets[pidx]
        local old_slot = moving.slot_idx
        for _, other in ipairs(run.pets) do
            if other ~= moving and other.slot_idx == target_slot then
                other.slot_idx = old_slot
                other.row = (old_slot < 3) and 0 or 1
                other.col = old_slot % 3
                break
            end
        end
        moving.slot_idx = target_slot
        moving.row = (target_slot < 3) and 0 or 1
        moving.col = target_slot % 3
        if set_core or run.core_slot == old_slot then
            run.core_slot = target_slot
        end
        for _, p in ipairs(run.pets) do p.is_core = (p.slot_idx == run.core_slot) end
        -- 7A: 阵眼不变量兜底，确保全队有且仅有 1 只阵眼主将
        local has_core = false
        for _, p in ipairs(run.pets) do
            if p.is_core then has_core = true break end
        end
        if not has_core then
            moving.is_core = true
            run.core_slot = moving.slot_idx
        end

    elseif op == 17 then -- 一键整理
        local ok = GhostArenaSim.auto_pack_bag(run.unlock_mask, run.pieces, GameCfg.GhostArenaPiece)
        if not ok then
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "当前格子形状过紧无法自动整理", run_state = run }
        end

    elseif op == 18 then -- 单件原子换手 (Swap: 仅与恰好 1 件非自身物件重叠时自动互换或退至暂存槽)
        local _, inst = find_piece_inst(run, msg.inst_id or 0)
        if not inst then
            return { code = ErrorCode.ParamInvalid, error = "物件不存在", run_state = run }
        end
        local pcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[inst.piece_id]
        local nr, nc, nrot = msg.arg2 or -1, msg.arg3 or 0, (msg.arg4 or inst.rot or 0) % 4
        if nr < 0 or not pcfg then
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "换手目标非法", run_state = run }
        end
        local target_cells = GhostArenaSim.rot_piece_shared(pcfg, nr, nc, nrot)
        local target_mask = 0
        for _, cell in ipairs(target_cells) do
            if not GhostArenaSim.is_cell_unlocked(run.unlock_mask, cell.r, cell.c) then
                return { code = ErrorCode.GhostArenaInvalidBoard, error = "目标位置越界或未解锁", run_state = run }
            end
            target_mask = target_mask | GhostArenaSim.cell_bit(cell.r, cell.c)
        end
        local hit_list = {}
        for _, other in ipairs(run.pieces or {}) do
            if other ~= inst and (other.row or -1) >= 0 then
                local ocfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[other.piece_id]
                if ocfg then
                    for _, cell in ipairs(GhostArenaSim.rot_piece_shared(ocfg, other.row, other.col, other.rot or 0)) do
                        if GhostArenaSim.in_bounds(cell.r, cell.c) and (target_mask & GhostArenaSim.cell_bit(cell.r, cell.c)) ~= 0 then
                            table.insert(hit_list, other)
                            break
                        end
                    end
                end
            end
        end
        local old_r, old_c, old_rot = inst.row, inst.col, inst.rot
        if #hit_list == 0 then
            inst.row, inst.col, inst.rot = nr, nc, nrot
        elseif #hit_list == 1 then
            local displaced = hit_list[1]
            local d_old_r, d_old_c, d_old_rot = displaced.row, displaced.col, displaced.rot
            inst.row, inst.col, inst.rot = nr, nc, nrot
            local swapped = false
            if old_r >= 0 then
                local dcfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[displaced.piece_id]
                local occ = 0
                for _, o in ipairs(run.pieces or {}) do
                    if o ~= displaced and (o.row or -1) >= 0 then
                        local ocfg = GameCfg.GhostArenaPiece and GameCfg.GhostArenaPiece[o.piece_id]
                        if ocfg then
                            for _, cell in ipairs(GhostArenaSim.rot_piece_shared(ocfg, o.row, o.col, o.rot or 0)) do
                                if GhostArenaSim.in_bounds(cell.r, cell.c) then occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c) end
                            end
                        end
                    end
                end
                for _, rot in ipairs({ d_old_rot or 0, ((d_old_rot or 0) + 1) % 4, ((d_old_rot or 0) + 2) % 4, ((d_old_rot or 0) + 3) % 4 }) do
                    if dcfg and GhostArenaSim.can_place_at(run.unlock_mask, occ, dcfg, old_r, old_c, rot) then
                        displaced.row, displaced.col, displaced.rot = old_r, old_c, rot
                        swapped = true
                        break
                    end
                end
            end
            if not swapped then
                if displaced.piece_id ~= GhostArenaSim.CURSE_ASH_ID then
                    local bs = next_bench_slot(run)
                    if bs ~= nil then
                        displaced.row, displaced.col, displaced.rot = -1, bs, 0
                        swapped = true
                    end
                end
            end
            if not swapped then
                inst.row, inst.col, inst.rot = old_r, old_c, old_rot
                displaced.row, displaced.col, displaced.rot = d_old_r, d_old_c, d_old_rot
                return { code = ErrorCode.GhostArenaInvalidBoard, error = "无法换手：目标被占物件无法安置", run_state = run }
            end
        else
            return { code = ErrorCode.GhostArenaInvalidBoard, error = "目标重叠超过 1 件物件，无法自动换手", run_state = run }
        end
    else
        return { code = ErrorCode.ParamInvalid, error = "未知操作", run_state = run }
    end

    save_user(uid)
    return { code = ErrorCode.None, error = "", run_state = run, settled_score_delta = settled_score_delta }
end

function handlers.BattleRound(uid, player_name)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启" }
    end
    local u = load_user(uid)
    local run = u.run_state
    if not run then
        return { code = ErrorCode.ParamInvalid, error = "无进行中对局" }
    end
    if run.pending_r5_choice then
        return { code = ErrorCode.ParamInvalid, error = "请先完成五胜封尊抉择", run_state = run }
    end
    if #(run.pending_choices or {}) > 0 then
        return { code = ErrorCode.ParamInvalid, error = "请先完成当前三选一抉择（秘卷/奇遇/藏宝阁）", run_state = run }
    end

    local now_ts = moon.time()
    if cleanup_expired_and_has_active_ticket(uid, now_ts) then
        return { code = ErrorCode.ParamInvalid, error = "当前有正在进行中的战斗，请等待结算", run_state = run }
    end

    local ok, why = GhostArenaSim.validate_board_mask(run.unlock_mask, run.pets, run.pieces, GameCfg.GhostArenaPiece)
    if not ok then
        return { code = ErrorCode.GhostArenaInvalidBoard, error = "阵盘校验失败:" .. tostring(why), run_state = run }
    end

    pre_combat_swallow_pills(run)

    local sim_tables = {
        GhostArenaPiece = GameCfg.GhostArenaPiece,
        GhostArenaAffix = GameCfg.GhostArenaAffix,
        GhostInfo = GameCfg.GhostInfo,
    }
    local sim_opts = {
        tick_ms = get_cc(138, 200),
        max_sec = get_cc(137, 45),
        compress_pct = get_cc(161, 5500),
    }

    local my_sim_pets = {}
    for i, p in ipairs(run.pets or {}) do
        local meta = (u.run_pet_meta and (u.run_pet_meta[i] or u.run_pet_meta[tostring(i)])) or {}
        table.insert(my_sim_pets, {
            ghost_uniqid = p.ghost_uniqid,
            config_id = p.config_id,
            slot_idx = p.slot_idx,
            is_core = (p.slot_idx == run.core_slot) or p.is_core,
            quality = meta.quality or 1,
            is_variant = meta.is_variant and true or false,
            is_rental = meta.is_rental and true or false,
            hp_rate = meta.hp_rate or 10000,
            atk_rate = meta.atk_rate or 10000,
            def_rate = meta.def_rate or 10000,
            nature = meta.nature or 0,
            pet_passives = meta.pet_passives or {},
        })
    end

    local team_a = GhostArenaSim.build_team(1, my_sim_pets, run.pieces, run.talent_id, run.mid_event_id, run.weekly_affix_id, sim_tables, sim_opts)
    local my_power = GhostArenaSim.calc_team_power(team_a)

    local opp = pick_opponent(run.round, uid, u.score or 1000, my_power, run.last_opp_uid or 0)
    if not opp then
        return { code = ErrorCode.ConfigError, error = "无可用对手模板", run_state = run }
    end
    run.last_opp_uid = opp.uid or 0

    local team_b = GhostArenaSim.build_team(2, opp.pets, opp.pieces, opp.talent_id, opp.mid_event_id, run.weekly_affix_id, sim_tables, sim_opts)
    local my_units = GhostArenaSim.export_unit_mods(team_a, 0)
    local opp_units = GhostArenaSim.export_unit_mods(team_b, 3)

    if state.public_stage and now_ts > (state.public_stage.expire_ts or 0) then
        refund_public_stage_to_pending(state.public_stage)
    end
    -- 修复审计缺陷 #4: 仅允许 round >= 2 且物件 >= 3 件的对局登公开大台; 无尽论道优先登台!
    local placed_cnt = count_placed_pieces(run)
    local eligible_public = (run.round >= 2 and placed_cnt >= 3) or run.in_endless
    local assign_public = eligible_public and (state.public_stage == nil)
    local bet_prep = (assign_public and is_bet_enabled()) and BET_PREP_SEC or 0

    local ticket_id = alloc_monotonic_id("next_ticket_id")
    state.pending_tickets[ticket_id] = {
        uid = uid, run_id = run.run_id, round = run.round, opp = opp, my_power = my_power,
        my_units = my_units, opp_units = opp_units,
        player_name = player_name or ("玩家" .. tostring(uid)),
        expire_ts = now_ts + 120 + bet_prep, is_public_stage = assign_public,
    }
    if assign_public then
        state.public_stage = {
            ticket_id = ticket_id, host_uid = uid,
            host_name = player_name or ("玩家" .. tostring(uid)),
            opp_name = opp.name or "匿名对手", round = run.round,
            bet_close_ts = now_ts + bet_prep, expire_ts = now_ts + 120 + bet_prep,
            pool_side1 = 0, pool_side2 = 0, bettor_cnt_1 = 0, bettor_cnt_2 = 0,
            bets = {}, my_units = my_units, opp_units = opp_units,
        }
    end
    local bag_a = team_a.bag
    local bag_b = team_b.bag
    local battle_ticket = {
        ticket_id = ticket_id, uid = uid, run_id = run.run_id, round = run.round,
        max_duration_sec = sim_opts.max_sec, frenzy_start_sec = 30, frenzy_dmg_per_sec = 400,
        opp_name = opp.name or "匿名对手",
        my_units = my_units, opp_units = opp_units, sign_ts = now_ts,
        is_public_stage = assign_public, bet_prep_sec = bet_prep,
        talisman_id = run.talisman_id or 1,
        extra_talisman_casts = bag_a.extra_talisman_casts or 0,
        qi_speed_pm = bag_a.qi_speed_pm or 10000,
        fabao_dmg_mult_pm = bag_a.fabao_dmg_mult_pm or 10000,
        artifacts_json = json.encode(bag_a.artifacts or {}),
        opp_artifacts_json = json.encode(bag_b.artifacts or {}),
        opp_fabao_dmg_mult_pm = bag_b.fabao_dmg_mult_pm or 10000,
        opp_talisman_id = opp.talisman_id or 1,
        opp_extra_talisman_casts = bag_b.extra_talisman_casts or 0,
        opp_qi_speed_pm = bag_b.qi_speed_pm or 10000,
    }
    -- 与客户端 NOS_GhostArenaBridgeComponent.cpp 字节级一致的确定性签名载荷
    local function fmt_unit_csv(u)
        return table.concat({
            math.floor(u.slot_idx or 0), math.floor(u.config_id or 0), math.floor(u.row or 0), math.floor(u.col or 0),
            math.floor(u.quality or 0), u.is_variant and 1 or 0,
            math.floor(u.max_hp or 0), math.floor(u.atk or 0), math.floor(u.armor or 0), math.floor(u.atk_spd_pm or 0),
            math.floor(u.init_shield or 0), math.floor(u.reflect_pm or 0), math.floor(u.lifesteal_pm or 0),
            math.floor(u.heal_in_pm or 0), math.floor(u.dmg_down_pm or 0), math.floor(u.cc_red_pm or 0),
            math.floor(u.cd_red_pm or 0), math.floor(u.revive_cnt or 0), math.floor(u.revive_hp_pm or 0),
            math.floor(u.thunder_pct or 0), math.floor(u.thunder_period_ms or 0), math.floor(u.poison_stacks or 0),
            math.floor(u.poison_dps_pm or 0), math.floor(u.heal_pct or 0), math.floor(u.heal_period_ms or 0),
            math.floor(u.bind_ms or 0), math.floor(u.silence_ms or 0), math.floor(u.on_skill_heal_pm or 0),
            math.floor(u.on_skill_shield_pm or 0), math.floor(u.on_skill_thunder_pm or 0),
            math.floor(u.def_flat or 0), math.floor(u.armor_piercing or 0), math.floor(u.armor_ignore or 0),
            math.floor(u.crit_prob or 0), math.floor(u.crit_dmg or 0), math.floor(u.crit_res or 0),
            math.floor(u.crit_dmg_res or 0), math.floor(u.wx_atk or 0), math.floor(u.wx_def or 0),
            math.floor(u.final_pct or 0), math.floor(u.taken_pct or 0), math.floor(u.taken_enemy_pct or 0),
            math.floor(u.exec_pct or 0), math.floor(u.hp_regen_pm or 0), math.floor(u.damage_share_pm or 0),
            u.is_core and 1 or 0, math.floor(u.race_id or 0), math.floor(u.personality_id or 0),
            math.floor(u.start_hp_loss_pct or 0), u.has_revive6_ramp and 1 or 0,
        }, ",")
    end
    local my_csvs, opp_csvs = {}, {}
    for _, mu in ipairs(battle_ticket.my_units or {}) do my_csvs[#my_csvs + 1] = fmt_unit_csv(mu) end
    for _, ou in ipairs(battle_ticket.opp_units or {}) do opp_csvs[#opp_csvs + 1] = fmt_unit_csv(ou) end
    battle_ticket.bet_prep_sec = math.min(60, math.max(0, math.floor(tonumber(battle_ticket.bet_prep_sec) or 0)))
    local canonical_str = table.concat({
        ARENA_TICKET_SECRET,
        tostring(math.floor(battle_ticket.ticket_id or 0)),
        tostring(math.floor(battle_ticket.uid or 0)),
        tostring(math.floor(battle_ticket.run_id or 0)),
        tostring(math.floor(battle_ticket.round or 0)),
        tostring(math.floor(battle_ticket.sign_ts or 0)),
        battle_ticket.is_public_stage and "1" or "0",
        tostring(math.floor(battle_ticket.max_duration_sec or 0)),
        tostring(math.floor(battle_ticket.frenzy_start_sec or 0)),
        tostring(math.floor(battle_ticket.frenzy_dmg_per_sec or 0)),
        tostring(math.floor(battle_ticket.talisman_id or 0)),
        tostring(math.floor(battle_ticket.extra_talisman_casts or 0)),
        tostring(math.floor(battle_ticket.qi_speed_pm or 0)),
        tostring(math.floor(battle_ticket.fabao_dmg_mult_pm or 0)),
        tostring(math.floor(battle_ticket.opp_talisman_id or 0)),
        tostring(math.floor(battle_ticket.opp_extra_talisman_casts or 0)),
        tostring(math.floor(battle_ticket.opp_qi_speed_pm or 0)),
        tostring(math.floor(battle_ticket.opp_fabao_dmg_mult_pm or 0)),
        tostring(math.floor(battle_ticket.bet_prep_sec or 0)),
        battle_ticket.artifacts_json or "[]",
        battle_ticket.opp_artifacts_json or "[]",
        "MY:" .. table.concat(my_csvs, ";"),
        "OPP:" .. table.concat(opp_csvs, ";"),
    }, "|")
    battle_ticket.sign_token = crypt.hexencode(crypt.sha1(canonical_str))
    return {
        code = ErrorCode.None, error = "", run_finished = false, score_delta = 0,
        rewards = {}, run_state = u.run_state, battle_ticket = battle_ticket,
        queued = false, queue_pos = 0,
    }
end

local function build_public_stage_info(uid)
    local u = load_user(uid)
    local now_ts = moon.time()
    local st = state.public_stage
    if not st or now_ts > (st.expire_ts or 0) then
        if st then refund_public_stage_to_pending(st) end
        return {
            ticket_id = 0, host_uid = 0, host_name = "", opp_name = "", round = 0, phase = 0,
            bet_close_ts = 0, pool_side1 = 0, pool_side2 = 0, bettor_cnt_1 = 0, bettor_cnt_2 = 0,
            my_bet_side = 0, my_bet_amount = 0, my_units = {}, opp_units = {},
            daily_bet_used = u.daily_bet_used or 0, daily_net_profit = u.daily_net_profit or 0,
        }
    end
    local phase = (now_ts < (st.bet_close_ts or 0)) and 1 or 2
    local my_bet = st.bets and st.bets[uid]
    return {
        ticket_id = st.ticket_id, host_uid = st.host_uid, host_name = st.host_name,
        opp_name = st.opp_name, round = st.round, phase = phase, bet_close_ts = st.bet_close_ts,
        pool_side1 = st.pool_side1, pool_side2 = st.pool_side2,
        bettor_cnt_1 = st.bettor_cnt_1, bettor_cnt_2 = st.bettor_cnt_2,
        my_bet_side = my_bet and my_bet.side or 0, my_bet_amount = my_bet and my_bet.amount or 0,
        my_units = st.my_units, opp_units = st.opp_units,
        daily_bet_used = u.daily_bet_used or 0, daily_net_profit = u.daily_net_profit or 0,
    }
end

function handlers.GetPublicStage(uid)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", bet_enabled = false }
    end
    return { code = ErrorCode.None, error = "", bet_enabled = is_bet_enabled(), stage_info = build_public_stage_info(uid) }
end

function handlers.PlaceBet(uid, ticket_id, side, tier)
    if not is_bet_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "围观押注未开启" }
    end
    local st = state.public_stage
    local now_ts = moon.time()
    if not st or st.ticket_id ~= ticket_id or now_ts > (st.expire_ts or 0) then
        return { code = ErrorCode.ParamInvalid, error = "当前公开擂台已结束或更换" }
    end
    if now_ts >= (st.bet_close_ts or 0) then
        return { code = ErrorCode.ParamInvalid, error = "押注时间已截止" }
    end
    if side ~= 1 and side ~= 2 then
        return { code = ErrorCode.ParamInvalid, error = "押注阵营非法" }
    end
    local amt = BET_TIERS[tier]
    if not amt then
        return { code = ErrorCode.ParamInvalid, error = "押注档位非法" }
    end
    if uid == st.host_uid then
        return { code = ErrorCode.ParamInvalid, error = "擂主不可参与本场押注" }
    end
    if st.bets[uid] then
        return { code = ErrorCode.ParamInvalid, error = "本场已押注过" }
    end
    local u = load_user(uid)
    if (u.daily_bet_used or 0) >= DAILY_BET_LIMIT then
        return { code = ErrorCode.ParamInvalid, error = "今日押注次数已达上限(10场)" }
    end
    if (u.daily_net_profit or 0) >= DAILY_PROFIT_CAP then
        return { code = ErrorCode.ParamInvalid, error = "今日竞猜净盈利已达上限" }
    end

    st.bets[uid] = { side = side, amount = amt }
    if side == 1 then st.pool_side1 = st.pool_side1 + amt; st.bettor_cnt_1 = st.bettor_cnt_1 + 1
    else st.pool_side2 = st.pool_side2 + amt; st.bettor_cnt_2 = st.bettor_cnt_2 + 1 end
    u.daily_bet_used = (u.daily_bet_used or 0) + 1
    save_user(uid)
    return { code = ErrorCode.None, error = "", amount = amt, stage_info = build_public_stage_info(uid) }
end

function handlers.SettleFromDs(ticket_id, uid, winner, duration_ticks)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启" }
    end
    local tk = state.pending_tickets[ticket_id]
    if not tk then return { code = ErrorCode.ParamInvalid, error = "战票不存在或已结算" } end
    if tk.uid ~= uid then return { code = ErrorCode.ParamInvalid, error = "战票归属不匹配" } end
    state.pending_tickets[ticket_id] = nil

    local u = load_user(uid)
    local run = u.run_state
    if not run or run.run_id ~= tk.run_id then
        local bet_payouts = {}
        if state.public_stage and state.public_stage.ticket_id == ticket_id then
            local st = state.public_stage
            state.public_stage = nil
            for buid, b in pairs(st.bets or {}) do
                table.insert(bet_payouts, { uid = buid, ticket_id = ticket_id, winner = 0, bet_side = b.side, bet_amount = b.amount, payout = b.amount, host_cheer_bonus = 0, refunded = true })
            end
        end
        return { code = ErrorCode.ParamInvalid, error = "对应对局已失效", bet_payouts = bet_payouts }
    end

    local safe_winner = (winner == 1) and 1 or 2
    local opp = tk.opp or { name = "匿名对手", pets = {} }
    local snap_score = u.score or 1000
    local snap = {
        uid = uid, name = tk.player_name or ("玩家" .. tostring(uid)),
        score = snap_score, bucket = get_match_bucket(snap_score),
        power = tk.my_power or 0, round = run.round,
        talent_id = run.talent_id, mid_event_id = run.mid_event_id,
        talisman_id = run.talisman_id or 1,
        pets = run.pets, pieces = run.pieces,
    }
    push_pool_snapshot(run.round, snap)
    if (run.round or 1) >= 7 then
        push_top_pool_snapshot(snap)
    end

    local replay_id = alloc_monotonic_id("next_replay_id")
    -- 7A: 持久化每场 6 宠紧凑战损摘要帧 (tick=0, ev_type: 101=输出/102=承伤/103=治疗, src_idx=slot_idx, dst_idx=config_id)
    local safe_ticks = math.max(1, duration_ticks or 1)
    local dur_sec = math.max(1.0, safe_ticks * 0.2)
    local summary_frames = {}
    local function append_side_summary(unit_list, side_won)
        for _, umod in ipairs(unit_list or {}) do
            local sidx = math.floor(umod.slot_idx or 0)
            local cid = math.floor(umod.config_id or 1017000)
            local atk = math.max(20, umod.atk or 60)
            local spd = math.max(0.5, (umod.atk_spd_pm or 10000) / 10000.0)
            local crit_mult = 1.0 + (math.max(0, umod.crit_prob or 12) / 100.0) * math.max(0.2, ((umod.crit_dmg or 150) - 100) / 100.0)
            local dmg_mult = math.max(0.5, 1.0 + (umod.final_pct or 0) / 100.0)
            local win_factor = side_won and 1.12 or 0.85
            local est_dmg = math.max(1, math.floor(atk * spd * crit_mult * dmg_mult * dur_sec * 0.65 * win_factor))
            local max_hp = math.max(100, umod.max_hp or 1000)
            local est_taken = math.max(1, math.floor((max_hp + (umod.init_shield or 0)) * (side_won and 0.62 or 1.0)))
            local est_heal = math.max(0, math.floor(max_hp * ((umod.hp_regen_pm or 0) / 10000.0) * dur_sec))
            table.insert(summary_frames, { tick = 0, ev_type = 101, src_idx = sidx, dst_idx = cid, val = est_dmg })
            table.insert(summary_frames, { tick = 0, ev_type = 102, src_idx = sidx, dst_idx = cid, val = est_taken })
            table.insert(summary_frames, { tick = 0, ev_type = 103, src_idx = sidx, dst_idx = cid, val = est_heal })
        end
    end
    append_side_summary(tk.my_units, safe_winner == 1)
    append_side_summary(tk.opp_units, safe_winner == 2)
    local replay = {
        replay_id = replay_id, ts = moon.time(), round = run.round,
        winner = safe_winner, duration_ticks = safe_ticks,
        opp_name = opp.name or "匿名对手", my_pets = run.pets, opp_pets = opp.pets or {}, frames = summary_frames,
    }
    table.insert(u.replays, 1, replay)
    while #u.replays > REPLAY_RING_MAX do table.remove(u.replays) end

    run.rounds_fought = (run.rounds_fought or 0) + 1
    if safe_winner == 1 then
        run.wins = (run.wins or 0) + 1
        run.streak = math.max(1, (run.streak or 0) + 1)
    else
        run.lives = math.max(0, (run.lives or 1) - 1)
        run.streak = math.min(-1, (run.streak or 0) - 1)
    end

    local win_target = get_cc(136, 5)
    local run_finished = false
    local score_delta = 0
    local rewards = {}

    if not run.in_endless and run.wins >= win_target then
        run.pending_r5_choice = true
    elseif run.in_endless and ((run.endless_stage or 1) >= 3 or run.lives <= 0) then
        run_finished = true
        score_delta, rewards = settle_run_rewards(u, run.wins)
    elseif not run.in_endless and run.lives <= 0 then
        run_finished = true
        score_delta, rewards = settle_run_rewards(u, run.wins)
    else
        local bag_now = GhostArenaSim.solve_bag(run.pieces, run.talent_id, run.mid_event_id, run.weekly_affix_id, { GhostArenaPiece = GameCfg.GhostArenaPiece, GhostArenaAffix = GameCfg.GhostArenaAffix })
        if run.in_endless then
            run.endless_stage = (run.endless_stage or 1) + 1
            run.round = 5 + run.endless_stage
        else
            run.round = run.round + 1
        end
        local interest = math.min(get_cc(154, 3), math.floor((run.gold or 0) / math.max(1, get_cc(153, 5))))
        local streak_bonus = (math.abs(run.streak or 0) >= 2) and 1 or 0
        run.gold = (run.gold or 0) + get_cc(151, 8) + interest + (bag_now.gold_bonus or 0) + streak_bonus
        run.pending_expand = (run.pending_expand or 0) + get_cc(155, 2)
        if not run.in_endless then
            if run.round == get_cc(159, 3) and not run.mid_event_done then
                run.pending_choices = roll_affix_choices(2, 3)
            elseif run.round == 4 and not run.treasure_done then
                run.pending_choices = roll_affix_choices(4, 3)
            end
        end
        roll_shop(run, false)
    end

    local bet_payouts = {}
    local host_cheer_bonus = 0
    if state.public_stage and state.public_stage.ticket_id == ticket_id then
        local st = state.public_stage
        state.public_stage = nil
        local p1, p2 = st.pool_side1 or 0, st.pool_side2 or 0
        local total_pool = p1 + p2
        local refunded = (p1 == 0 or p2 == 0)
        local win_pool = (safe_winner == 1) and p1 or p2
        local distributable = math.floor(total_pool * (100 - BET_TAX_PCT) / 100)
        for buid, b in pairs(st.bets or {}) do
            local payout = 0
            if refunded then payout = b.amount
            elseif b.side == safe_winner and win_pool > 0 then
                payout = math.min(b.amount * BET_MAX_MULT, math.floor(distributable * b.amount / win_pool))
            end
            local bu = load_user(buid)
            bu.daily_net_profit = (bu.daily_net_profit or 0) + (payout - b.amount)
            save_user(buid)
            table.insert(bet_payouts, { uid = buid, ticket_id = ticket_id, winner = safe_winner, bet_side = b.side, bet_amount = b.amount, payout = payout, host_cheer_bonus = 0, refunded = refunded })
        end
        if safe_winner == 1 and not refunded and total_pool >= HOST_CHEER_MIN_POOL then
            -- 严格低于 5% 抽水且设单日擂主喝彩上限，杜绝小额对冲无风险印灵币
            local raw_bonus = math.min(HOST_CHEER_MAX, math.floor(total_pool * HOST_CHEER_PCT / 100))
            local remain_cap = math.max(0, DAILY_HOST_CHEER_CAP - (u.daily_host_cheer_earned or 0))
            host_cheer_bonus = math.min(raw_bonus, remain_cap)
            if host_cheer_bonus > 0 then
                u.daily_host_cheer_earned = (u.daily_host_cheer_earned or 0) + host_cheer_bonus
                rewards[1] = (rewards[1] or 0) + host_cheer_bonus
            end
        end
    end

    save_user(uid)
    return {
        code = ErrorCode.None, error = "", run_finished = run_finished,
        score_delta = score_delta, rewards = rewards, replay = replay,
        run_state = u.run_state, new_score = run_finished and u.score or nil,
        bet_payouts = bet_payouts, host_cheer_bonus = host_cheer_bonus,
    }
end

function handlers.QueueOfflineBetPayout(uid, info)
    if not uid or uid <= 0 or not info then return { code = ErrorCode.ParamInvalid } end
    local u = load_user(uid)
    table.insert(u.pending_bet_payouts, info)
    save_user(uid)
    return { code = ErrorCode.None }
end

function handlers.PopOfflineBetPayouts(uid)
    local u = load_user(uid)
    local list = u.pending_bet_payouts or {}
    if #list > 0 then u.pending_bet_payouts = {}; save_user(uid) end
    return { code = ErrorCode.None, list = list }
end

function handlers.QueueOfflineSettleReward(uid, info)
    if not uid or uid <= 0 or not info then return { code = ErrorCode.ParamInvalid } end
    local u = load_user(uid)
    u.pending_settle_rewards = u.pending_settle_rewards or {}
    table.insert(u.pending_settle_rewards, info)
    save_user(uid)
    return { code = ErrorCode.None }
end

function handlers.PopOfflineSettleRewards(uid)
    local u = load_user(uid)
    local list = u.pending_settle_rewards or {}
    if #list > 0 then u.pending_settle_rewards = {}; save_user(uid) end
    return { code = ErrorCode.None, list = list }
end

function handlers.Init()
    GameCfg.Load()
    return true
end

function handlers.reload(names)
    GameCfg.Reload(names)
    print(moon.name, "reload", table.concat(names or {}, " "))
    return true
end

function handlers.Replay(uid, replay_id)
    if not is_enabled() then
        return { code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", list = {} }
    end
    local u = load_user(uid)
    if replay_id and replay_id > 0 then
        for _, r in ipairs(u.replays or {}) do
            if r.replay_id == replay_id then return { code = ErrorCode.None, error = "", list = { r } } end
        end
        return { code = ErrorCode.ReportNotExist, error = "战报不存在", list = {} }
    end
    return { code = ErrorCode.None, error = "", list = u.replays or {} }
end

moon.dispatch("lua", function(sender, session, cmd, ...)
    local fn = handlers[cmd]
    if not fn then
        if session ~= 0 then
            moon.raw_send("lua", sender, seri.pack({ code = ErrorCode.ServerInternalError, error = "unknown cmd:" .. tostring(cmd) }), session)
        end
        return
    end
    local ok, res
    do
        -- 串行队列锁保护全部异步 Redis load_user/save_user 路径，杜绝并发双倍领奖与重复下注
        local scope <close> = arena_lock()
        ok, res = xpcall(fn, debug.traceback, ...)
    end
    if not ok then
        moon.error("[service_ghost_arena] error:", cmd, res)
        res = { code = ErrorCode.ServerInternalError, error = "arena internal error" }
    end
    if session ~= 0 then
        moon.raw_send("lua", sender, seri.pack(res), session)
    end
end)

-- 定期回收 30 分钟未活跃且无进行中战票/大台的缓存用户，防止内存只增不减
local function evict_idle_users()
    local now_ts = moon.time()
    local active_uids = {}
    for _, tk in pairs(state.pending_tickets) do
        if tk and tk.uid then active_uids[tk.uid] = true end
    end
    if state.public_stage then
        if state.public_stage.host_uid then active_uids[state.public_stage.host_uid] = true end
        for buid, _ in pairs(state.public_stage.bets or {}) do active_uids[buid] = true end
    end
    for uid, u in pairs(state.users) do
        if not active_uids[uid] and (now_ts - (u._last_access_ts or 0)) > 1800 then
            state.users[uid] = nil
        end
    end
    moon.timeout(300000, evict_idle_users)
end
moon.timeout(300000, evict_idle_users)

moon.shutdown(function()
    moon.info("[service_ghost_arena] shutdown")
    moon.quit()
end)

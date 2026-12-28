--- 九州灵脉三宗战场 (10v10v10 = 30人) 周末独立调度管理器
--- 完全镜像 Citymgr 的 Agones 分配模型，与一期 roommgr (5人上限) 零耦合
local moon = require("moon")
local json = require("json")
local common = require("common")
local cluster = require("cluster")
local ErrorCode = common.ErrorCode or require("common.ErrorCode")
local CmdEnum = common.CmdEnum
local Database = common.Database
local GuildDef = require("common.def.GuildDef")
local MailLogic = require("common.logic.MailLogic")
local GameCfg = common.GameCfg
local GuildWarScaleConfig = require("static.table.GuildWarScaleConfig")

local M = {}

local DEFAULT_SCALE_ID = 1
local CURRENT_SEASON_ID = 1
local CAMP_NUMS = { 101, 102, 103 } -- 乾元 / 离火 / 坎水
local BACKFILL_LOCK_SEC = 300       -- 阶段4 / 倒计时 <5min 锁死补位
local MATCH_DURATION_SEC = 1200     -- 20 分钟
local WEEKLY_REWARD_LIMIT = 2       -- 每周计奖场次上限
local AFK_PENALTY_SEC = 600         -- 120s 挂机被踢罚 600s 再排 CD
local MIN_REWARD_CHIPS = 150        -- Q24-A: 最低战后领奖灵筹

-- DB 服务地址与赛季持久化缓存
local addr_db_game = 0
local addr_db_log = 0
local guild_season_state = {} -- guild_id -> { season_id, guild_id, tier, points, win_cnt, match_cnt, updated_ts }

-- 内存运行态
local signup_queue = {}       -- tier -> array of { guild_id, guild_name, badge_char, squad_group_id, tier, altar_lv, member_uids, signup_ts }
local queued_guilds = {}      -- guild_id -> true (防重复报名)
local active_matches = {}     -- match_id -> match_info
local guild_to_matches = {}   -- guild_id -> { [match_id] = true }
local uid_to_match = {}       -- uid -> match_id
local uid_to_guild = {}       -- uid -> guild_id (重连查询 camp_num 与周奖励计数)
local recent_opponents = {}   -- guild_id -> { [opp_gid] = count_remaining } (连 2 场回避同对手 Q19-A)
local uid_afk_penalty = {}    -- uid -> unlock_ts
local guild_weekly_reward = {} -- "week_id:guild_id" -> used_cnt (0..2)
local settled_matches = {}    -- match_id -> true (幂等防重发)
local next_match_seq = 1

local function calc_tier(points)
    local p = tonumber(points) or 0
    if p >= 1000 then return 4 end -- 天阶
    if p >= 500 then return 3 end  -- 紫金
    if p >= 200 then return 2 end  -- 玄铁
    return 1                       -- 青铜
end

local function get_base_int(name, default_val)
    if GuildDef and GuildDef.GetBaseConst then
        return tonumber(GuildDef.GetBaseConst(name, default_val)) or default_val
    end
    return default_val
end

local function get_scale_cfg(scale_id)
    local cfg = GuildWarScaleConfig and GuildWarScaleConfig[scale_id or DEFAULT_SCALE_ID]
    if cfg then
        return cfg
    end
    return {
        id = 1,
        team_size = 10,
        total_players = 30,
        min_week_active = 10,
        init_respawn_pool = 40,
        sect_weekly_fund_cap = 2,
        fund_rank1 = 25000,
        fund_rank2 = 15000,
        fund_rank3 = 10000,
        merit_rank1 = 350,
        merit_rank2 = 220,
        merit_rank3 = 130,
    }
end

local function get_week_id(now_ts)
    local ts = (now_ts or moon.time()) + 8 * 3600
    -- 周一 06:00 UTC+8 切周
    local shifted = ts - 6 * 3600
    return math.floor((shifted - 345600) / 604800)
end

--- UTC+8 周六/周日 20:00–21:30 开放窗口校验
function M.IsInWeekendWindow(now_ts)
    local ts = (now_ts or moon.time()) + 8 * 3600
    local dt = os.date("!*t", ts)
    -- Lua wday: 1=Sun, 7=Sat
    local is_weekend = (dt.wday == 1 or dt.wday == 7)
    local mins = dt.hour * 60 + dt.min
    local in_window = (mins >= 20 * 60) and (mins < 21 * 60 + 30)
    if is_weekend and in_window then
        local day_start = ts - (dt.hour * 3600 + dt.min * 60 + dt.sec)
        local window_end_utc = day_start + (21 * 3600 + 30 * 60) - 8 * 3600
        return true, window_end_utc
    end
    return false, 0
end

local function can_match_avoid_recent(g1, g2)
    local r1 = recent_opponents[g1]
    if r1 and (r1[g2] or 0) > 0 then return false end
    return true
end

local function mark_recent_opponents(gids)
    for _, g in ipairs(gids) do
        recent_opponents[g] = recent_opponents[g] or {}
        for k, v in pairs(recent_opponents[g]) do
            if v <= 1 then recent_opponents[g][k] = nil else recent_opponents[g][k] = v - 1 end
        end
        for _, other in ipairs(gids) do
            if other ~= g then
                recent_opponents[g][other] = 2
            end
        end
    end
end

local function allocate_war_ds(match_id)
    -- 对齐 Citymgr Agones 分配契约；本地开发态返回占位地址供端到端联调
    return "127.0.0.1", 17777 + (match_id % 100), string.format("gw_ds_%d", match_id)
end

local function refresh_queued_guild_flag(q, gid)
    for _, item in ipairs(q) do
        if item.guild_id == gid then
            queued_guilds[gid] = true
            return
        end
    end
    queued_guilds[gid] = nil
end

local function pop_triad_from_queue(tier)
    local q = signup_queue[tier]
    if not q or #q < 3 then return nil end
    -- 优先选互相未在近 2 场回避表中的 3 支不同宗门
    for i = 1, #q - 2 do
        for j = i + 1, #q - 1 do
            if q[j].guild_id ~= q[i].guild_id and can_match_avoid_recent(q[i].guild_id, q[j].guild_id) then
                for k = j + 1, #q do
                    if q[k].guild_id ~= q[i].guild_id and q[k].guild_id ~= q[j].guild_id
                        and can_match_avoid_recent(q[i].guild_id, q[k].guild_id)
                        and can_match_avoid_recent(q[j].guild_id, q[k].guild_id) then
                        local triad = { q[i], q[j], q[k] }
                        table.remove(q, k); table.remove(q, j); table.remove(q, i)
                        for _, t in ipairs(triad) do
                            refresh_queued_guild_flag(q, t.guild_id)
                        end
                        return triad
                    end
                end
            end
        end
    end
    -- 兜底撮合：严格要求 3 支不同的 guild_id，严禁同宗内战
    local picked_idx = { 1 }
    local picked_gids = { [q[1].guild_id] = true }
    for idx = 2, #q do
        if not picked_gids[q[idx].guild_id] then
            table.insert(picked_idx, idx)
            picked_gids[q[idx].guild_id] = true
            if #picked_idx == 3 then
                break
            end
        end
    end
    if #picked_idx < 3 then
        return nil
    end
    local triad = { q[picked_idx[1]], q[picked_idx[2]], q[picked_idx[3]] }
    table.remove(q, picked_idx[3]); table.remove(q, picked_idx[2]); table.remove(q, picked_idx[1])
    for _, t in ipairs(triad) do
        refresh_queued_guild_flag(q, t.guild_id)
    end
    return triad
end

local function push_match_state_to_uids(uids, base_state)
    if not uids or #uids == 0 then return end
    moon.async(function()
        for _, muid in ipairs(uids) do
            local ok_u, ures = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "usermgr", "Usermgr.getAddrUserByUid", muid)
            if ok_u and ures and ures.node and ures.addr_user and ures.addr_user > 0 then
                pcall(cluster.send, ures.node, ures.addr_user, "GuildWarProxy.OnGuildWarMatchStatePush", base_state)
            end
        end
    end)
end

local function create_match_from_triad(triad, scale_id)
    local sc = get_scale_cfg(scale_id)
    local match_id = moon.time() * 1000 + (next_match_seq % 1000)
    next_match_seq = next_match_seq + 1
    local ds_ip, ds_port, ds_id = allocate_war_ds(match_id)
    local now = moon.time()
    local factions = {}
    local gids = {}
    local kicked = {}

    for idx, entry in ipairs(triad) do
        local camp = CAMP_NUMS[idx]
        table.insert(gids, entry.guild_id)
        factions[entry.guild_id] = {
            camp_num = camp,
            guild_id = entry.guild_id,
            guild_name = entry.guild_name or "",
            badge_char = entry.badge_char or "",
            altar_lv = entry.altar_lv or 1,
            squad_group_id = entry.squad_group_id or 1,
            member_uids = entry.member_uids or {},
            respawn_pool = sc.init_respawn_pool or 40,
            control_score = 0,
        }
        guild_to_matches[entry.guild_id] = guild_to_matches[entry.guild_id] or {}
        guild_to_matches[entry.guild_id][match_id] = true
        for _, muid in ipairs(entry.member_uids or {}) do
            uid_to_match[muid] = match_id
            uid_to_guild[muid] = entry.guild_id
        end
        local wk_key = string.format("%d:%d", get_week_id(now), entry.guild_id)
        push_match_state_to_uids(entry.member_uids, {
            state = 2,
            match_id = match_id,
            scale_id = sc.id,
            camp_num = camp,
            reward_used = guild_weekly_reward[wk_key] or 0,
        })
    end

    mark_recent_opponents(gids)
    active_matches[match_id] = {
        match_id = match_id,
        scale_id = sc.id,
        start_ts = now,
        end_ts = now + MATCH_DURATION_SEC,
        ds_ip = ds_ip,
        ds_port = ds_port,
        ds_id = ds_id,
        state = 2, -- 2 = 开战可入场
        factions = factions,
        kicked_uids = kicked,
    }
    return active_matches[match_id]
end

function M.Init()
    BACKFILL_LOCK_SEC = get_base_int("GuildWarBackfillLockSec", 300)
    MATCH_DURATION_SEC = get_base_int("GuildWarDurationSec", 1200)
    WEEKLY_REWARD_LIMIT = get_base_int("GuildWarWeeklyRewardLimit", 2)
    MIN_REWARD_CHIPS = get_base_int("GuildWarMinRewardChips", 150)
    CURRENT_SEASON_ID = get_base_int("GuildWarCurrentSeasonId", 1)

    addr_db_game = moon.queryservice("db_game") or 0
    addr_db_log = moon.queryservice("db_log") or 0
    if addr_db_game > 0 and Database then
        if Database.ensure_guild_war_tables then
            local ok_e, err_e = pcall(Database.ensure_guild_war_tables, addr_db_game, addr_db_log)
            if not ok_e then
                moon.warn("GuildWarMgr.Init ensure_guild_war_tables err:", tostring(err_e))
            end
        end
        if Database.load_guild_war_season then
            local ok_l, loaded = pcall(Database.load_guild_war_season, addr_db_game, CURRENT_SEASON_ID)
            if ok_l and type(loaded) == "table" then
                guild_season_state = loaded
            end
        end
    end
    return true
end

local function cleanup_match_mappings(m, mid)
    if not m then return end
    for gid, fac in pairs(m.factions or {}) do
        if guild_to_matches[gid] then
            guild_to_matches[gid][mid] = nil
        end
        for _, muid in ipairs(fac.member_uids or {}) do
            if uid_to_match[muid] == mid then
                uid_to_match[muid] = nil
                uid_to_guild[muid] = nil
            end
        end
    end
end

function M.Start()
    moon.async(function()
        while true do
            moon.sleep(10000)
            local now = moon.time()
            -- 定期清理超时未结算的异常战局，防止 DS 崩溃导致内存泄漏或宗门永久锁死解散
            for mid, m in pairs(active_matches) do
                if now > (m.end_ts + 300) then
                    cleanup_match_mappings(m, mid)
                    active_matches[mid] = nil
                    moon.warn(string.format("GuildWarMgr swept expired match mid=%d", mid))
                end
            end
            if M.IsInWeekendWindow(now) then
                for tier, _ in pairs(signup_queue) do
                    local triad = pop_triad_from_queue(tier)
                    while triad do
                        create_match_from_triad(triad, DEFAULT_SCALE_ID)
                        triad = pop_triad_from_queue(tier)
                    end
                end
            else
                -- 窗口关闭 (21:30 后) 自动清空未成局排队，避免宗门锁死 queued_guilds
                local flushed_any = false
                for tier, q in pairs(signup_queue) do
                    if q and #q > 0 then
                        flushed_any = true
                        for _, entry in ipairs(q) do
                            queued_guilds[entry.guild_id] = nil
                            push_match_state_to_uids(entry.member_uids, {
                                state = 0,
                                match_id = 0,
                                scale_id = DEFAULT_SCALE_ID,
                                camp_num = 0,
                                reward_used = 0,
                            })
                        end
                        signup_queue[tier] = {}
                    end
                end
                if flushed_any then
                    queued_guilds = {}
                    moon.info("GuildWarMgr flushed leftover signup_queue after weekend window closed")
                end
            end
        end
    end)
    return true
end

function M.Signup(guild_id, uid, tier, active_cnt, altar_lv, member_uids, guild_name, badge_char)
    local now = moon.time()
    local ok_win, win_end = M.IsInWeekendWindow(now)
    if not ok_win then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "九州灵脉战场仅在周末 20:00-21:30 开放" }
    end
    local penalty_until = uid_afk_penalty[uid] or 0
    if penalty_until > now then
        return { code = ErrorCode.GuildWarNotOpenTime, error = string.format("挂机处罚冷却中，剩余 %d 秒", penalty_until - now) }
    end
    local sc = get_scale_cfg(DEFAULT_SCALE_ID)
    if (active_cnt or 0) < (sc.min_week_active or 10) then
        return { code = ErrorCode.GuildWarActiveNotEnough, error = "宗门本周活跃人数不足（最低需10人）" }
    end

    if queued_guilds[guild_id] or M.IsGuildInActiveWar(guild_id) then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "宗门已在匹配队列或战场中" }
    end

    local persisted = guild_season_state[guild_id]
    tier = (persisted and persisted.tier) or tier or 1
    signup_queue[tier] = signup_queue[tier] or {}
    local team_sz = sc.team_size or 10
    local mlist = member_uids or { uid }
    -- 超 10 人自动拆分一团/二团并发报名 (squad_group_id)
    local group_idx = 1
    for s = 1, #mlist, team_sz do
        local chunk = {}
        for i = s, math.min(#mlist, s + team_sz - 1) do
            table.insert(chunk, mlist[i])
        end
        table.insert(signup_queue[tier], {
            guild_id = guild_id,
            guild_name = guild_name or "",
            badge_char = badge_char or "",
            squad_group_id = group_idx,
            tier = tier,
            altar_lv = altar_lv or 1,
            member_uids = chunk,
            signup_ts = now,
        })
        group_idx = group_idx + 1
    end
    queued_guilds[guild_id] = true

    return {
        code = 0,
        error = "",
        scale_id = sc.id,
        window_end_ts = win_end,
    }
end

function M.JoinBattle(match_id, uid, guild_id)
    local m = active_matches[match_id]
    if not m then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "战局不存在或已结束" }
    end
    if m.kicked_uids[uid] then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "您因挂机被移出本场战局，无法返回" }
    end
    local remain = m.end_ts - moon.time()
    local is_reconnect = (uid_to_match[uid] == match_id)
    -- 阶段 4 / 倒计时 < 300s 锁死新补位，仅允掉线重连
    if remain < BACKFILL_LOCK_SEC and not is_reconnect then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "战局进入终局阶段，已锁死新补位" }
    end
    local fac = m.factions[guild_id]
    if not fac then
        return { code = ErrorCode.GuildWarNotOpenTime, error = "所属宗门未在本场战局中" }
    end
    uid_to_match[uid] = match_id
    uid_to_guild[uid] = guild_id
    local token = string.format("%d:%d:%d:%d:%d", match_id, uid, guild_id, fac.camp_num, fac.altar_lv)
    return {
        code = 0,
        error = "",
        ds_ip = m.ds_ip,
        ds_port = m.ds_port,
        join_token = token,
    }
end

function M.QueryActiveMatchByUid(uid)
    local mid = uid_to_match[uid]
    if not mid then return nil end
    local m = active_matches[mid]
    if not m or m.kicked_uids[uid] or m.end_ts <= moon.time() then
        uid_to_match[uid] = nil
        uid_to_guild[uid] = nil
        return nil
    end
    local state = m.state
    if (m.end_ts - moon.time()) < BACKFILL_LOCK_SEC then
        state = 4 -- 已锁补位 (仅允许重连)
    end
    local gid = uid_to_guild[uid]
    local fac = gid and m.factions[gid]
    local reward_used = 0
    if gid then
        local wk_key = string.format("%d:%d", get_week_id(), gid)
        reward_used = guild_weekly_reward[wk_key] or 0
    end
    return {
        state = state,
        match_id = m.match_id,
        scale_id = m.scale_id,
        camp_num = (fac and fac.camp_num) or 0,
        reward_used = reward_used,
    }
end

function M.IsGuildInActiveWar(guild_id)
    local ms = guild_to_matches[guild_id]
    if not ms then return false end
    local now = moon.time()
    for mid, _ in pairs(ms) do
        local m = active_matches[mid]
        if m and m.end_ts > now then
            return true
        end
        ms[mid] = nil
    end
    return false
end

--- Q8-A 背水补强校验：少人方 < 最大宗门人数 80%（gap >= 20%）触发 +20% 灵筹加成
function M.ShouldGrantUnderdogBonus(camp_counts)
    local max_cnt = 0
    for _, c in pairs(camp_counts or {}) do
        if c > max_cnt then max_cnt = c end
    end
    local out = {}
    for camp, c in pairs(camp_counts or {}) do
        out[camp] = (max_cnt > 0 and (max_cnt - c) * 10000 >= max_cnt * 2000)
    end
    return out
end

--- DS -> GuildWarMgr 幂等战局结算上报
function M.OnDsMatchSettle(settle)
    if not settle or not settle.match_id then
        return { code = 1, error = "invalid settle payload" }
    end
    local mid = settle.match_id
    if settled_matches[mid] then
        return { code = 0, error = "already settled" }
    end
    local m = active_matches[mid]
    if not m then
        moon.warn(string.format("GuildWarMgr.OnDsMatchSettle rejected unknown match_id=%s", tostring(mid)))
        return { code = ErrorCode.ParamInvalid or 1, error = "unknown or inactive match_id" }
    end
    settled_matches[mid] = moon.time()
    -- 定时裁剪已结算记录，防止内存无限增长
    if table.size(settled_matches) > 5000 then
        local cutoff = moon.time() - 86400
        for smid, sts in pairs(settled_matches) do
            if type(sts) ~= "number" or sts < cutoff then
                settled_matches[smid] = nil
            end
        end
    end

    local sc = get_scale_cfg(settle.scale_id or DEFAULT_SCALE_ID)
    local week_id = get_week_id(settle.end_ts or moon.time())
    local rank_funds = { sc.fund_rank1 or 25000, sc.fund_rank2 or 15000, sc.fund_rank3 or 10000 }
    local rank_merits = { sc.merit_rank1 or 350, sc.merit_rank2 or 220, sc.merit_rank3 or 130 }
    local rank_pts = { 30, 15, 5 }

    -- 掌控度排序定 1..3 名
    local sorted_facs = {}
    for _, f in ipairs(settle.factions or {}) do
        table.insert(sorted_facs, f)
    end
    table.sort(sorted_facs, function(a, b)
        if (a.control_score or 0) ~= (b.control_score or 0) then
            return (a.control_score or 0) > (b.control_score or 0)
        end
        return (a.respawn_pool or 0) > (b.respawn_pool or 0)
    end)

    local guild_rank = {}
    local guild_granted_fund = {}
    local guild_granted_pts = {}
    local settle_ts = moon.time()
    for r, f in ipairs(sorted_facs) do
        local target_gid = f.guild_id
        local cached_fac = m and m.factions and m.factions[target_gid]
        local real_name = (f.guild_name and f.guild_name ~= "") and f.guild_name or (cached_fac and cached_fac.guild_name) or ""
        local real_badge = (f.badge_char and f.badge_char ~= "") and f.badge_char or (cached_fac and cached_fac.badge_char) or ""
        f.guild_name = real_name
        f.badge_char = real_badge

        guild_rank[target_gid] = r
        guild_granted_fund[target_gid] = 0
        guild_granted_pts[target_gid] = 0
        local wk_key = string.format("%d:%d", week_id, target_gid)
        local used = guild_weekly_reward[wk_key] or 0
        if used < (sc.sect_weekly_fund_cap or WEEKLY_REWARD_LIMIT) then
            guild_weekly_reward[wk_key] = used + 1
            local add_fund = rank_funds[r] or 0
            local add_pts = rank_pts[r] or 0
            guild_granted_fund[target_gid] = add_fund
            guild_granted_pts[target_gid] = add_pts

            local st = guild_season_state[target_gid] or {
                season_id = CURRENT_SEASON_ID,
                guild_id = target_gid,
                tier = 1,
                points = 0,
                win_cnt = 0,
                match_cnt = 0,
                updated_ts = settle_ts,
            }
            st.points = (st.points or 0) + add_pts
            st.win_cnt = (st.win_cnt or 0) + ((r == 1) and 1 or 0)
            st.match_cnt = (st.match_cnt or 0) + 1
            st.tier = calc_tier(st.points)
            st.updated_ts = settle_ts
            guild_season_state[target_gid] = st

            moon.info(string.format("GuildWar settle gid=%d rank=%d fund+%d pts+%d tier=%d", target_gid, r, add_fund, add_pts, st.tier))
            moon.async(function()
                if addr_db_game > 0 and Database and Database.upsert_guild_war_season then
                    pcall(Database.upsert_guild_war_season, addr_db_game, CURRENT_SEASON_ID,
                        target_gid, st.tier, st.points, st.win_cnt, st.match_cnt, settle_ts)
                end
                local ok_addr, res_addr = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", target_gid)
                if ok_addr and res_addr and res_addr.code == ErrorCode.None and res_addr.addr_guild and res_addr.addr_guild > 0 then
                    pcall(cluster.send, res_addr.guild_node, res_addr.addr_guild, "Guild.ApplyWarSettleFund", add_fund, add_pts)
                end
                -- 同步更新 RankBoard 901 三宗战场赛季榜
                pcall(cluster.send, 3004, "rank", "RankMgr.UpdateGuildWarRank", {
                    guild_id = target_gid,
                    name = real_name,
                    badge_char = real_badge,
                    delta_pts = add_pts,
                    is_win = (r == 1),
                })
            end)
        end
        if guild_to_matches[target_gid] then
            guild_to_matches[target_gid][mid] = nil
        end
    end

    -- 玩家惩罚与奖励过滤 (Q24-A: <150 灵筹不发战后奖励; 挂机被踢罚 600s; 在线直发, 离线走邮件 2000035)
    local now = settle_ts
    for _, pr in ipairs(settle.players or {}) do
        uid_to_match[pr.uid] = nil
        uid_to_guild[pr.uid] = nil
        if pr.kicked_afk == 1 then
            uid_afk_penalty[pr.uid] = now + AFK_PENALTY_SEC
            if m then m.kicked_uids[pr.uid] = true end
        elseif (pr.earned_chips or 0) >= MIN_REWARD_CHIPS then
            local r = guild_rank[pr.guild_id] or 3
            local merit = rank_merits[r] or 130
            local contrib = (r == 1 and 80) or (r == 2 and 50) or 30
            local add_fund_snap = guild_granted_fund[pr.guild_id] or 0
            local delta_pts_snap = guild_granted_pts[pr.guild_id] or 0
            local puid = pr.uid
            local settle_sync = {
                match_id = mid,
                rank = r,
                add_merit = merit,
                add_contrib = contrib,
                add_guild_fund = add_fund_snap,
                delta_season_pts = delta_pts_snap,
                mvps = settle.mvps or {},
            }
            moon.info(string.format("GuildWar player reward uid=%d merit+%d contrib+%d", puid, merit, contrib))
            moon.async(function()
                local delivered = false
                local ok_u, ures = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "usermgr", "Usermgr.getAddrUserByUid", puid)
                if ok_u and ures and ures.node and ures.addr_user and ures.addr_user > 0 then
                    local ok_d, ret_d = pcall(cluster.call, ures.node, ures.addr_user, "GuildWarProxy.OnGuildWarSettleReward", settle_sync)
                    delivered = ok_d and (ret_d == true)
                end
                if not delivered then
                    local tpl = GameCfg.ImmediatelyEmailTemplateConfig and GameCfg.ImmediatelyEmailTemplateConfig[2000035]
                    if tpl then
                        local now_ts = os.time()
                        local payload = {
                            uids = { puid },
                            beg_ts = now_ts,
                            end_ts = now_ts + (tpl.validity_period or 604800),
                            mail_title_id = tpl.title or 2035,
                            mail_content_id = tpl.content or 5035,
                            mail_icon_id = 1,
                            sign = tostring(tpl.signature or 9000),
                            attachments = {
                                { config_id = 26, item_count = contrib },
                            },
                        }
                        if merit > 0 then
                            payload.attachments[#payload.attachments + 1] = { config_id = 43, item_count = merit }
                        end
                        local ok_mail, mail_info = MailLogic.DealSystemMail(json.encode(payload))
                        if ok_mail and mail_info then
                            pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "mailmgr", "Mailmgr.AddSystemMail", mail_info)
                        else
                            moon.warn("GuildWarMgr mail build failed: " .. tostring(mail_info))
                        end
                    else
                        moon.warn("GuildWarMgr missing ImmediatelyEmailTemplateConfig[2000035]")
                    end
                end
            end)
        end
    end

    -- 清理掉线未出现在 settle.players 的参战成员映射，防止残留在 uid_to_match 中
    local start_ts_snap = (m and m.start_ts) or (settle.start_ts or settle_ts)
    local end_ts_snap = settle.end_ts or settle_ts
    cleanup_match_mappings(m, mid)
    active_matches[mid] = nil
    local _log_factions = json.encode(sorted_facs)
    local _log_mvps = json.encode(settle.mvps or {})
    local target_log = (addr_db_log > 0) and addr_db_log or addr_db_game
    if target_log > 0 and Database and Database.insert_guild_war_match_log then
        local scale_snap = settle.scale_id or DEFAULT_SCALE_ID
        moon.async(function()
            pcall(Database.insert_guild_war_match_log, target_log, mid, scale_snap, start_ts_snap, end_ts_snap, _log_factions, _log_mvps)
        end)
    end
    moon.info(string.format("GuildWar match_log mid=%d factions=%s mvps=%s", mid, _log_factions, _log_mvps))
    return { code = 0, error = "" }
end

return M

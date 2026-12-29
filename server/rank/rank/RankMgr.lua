local moon = require("moon")
local json = require("json")
local common = require("common")
local ErrorCode = common.ErrorCode
local Database = common.Database

local RankLogic = require("common.logic.RankLogic")
local RankDef = require("common.def.RankDef")
local GuildDef = require("common.def.GuildDef")
local CmdEnum = common.CmdEnum
local redisd = require("redisd")
local GameCfg = common.GameCfg

---@type rank_context
local context = ...

---@class RankMgr
local RankMgr = {}

-- 榜实例清单由配置表驱动(static/table/RankBoard.lua), 旧14榜已屏蔽不再刷新
-- window: 1=周榜(周一刷新) 2=总榜(赛季结束刷新)
-- 注意: 必须定义在所有使用它的函数(RankMgr.TestRefreshRanks/RefreshSeasonRanks/setupRefreshTasks)之前
local function getBoardRankTypes(window)
    local list = {}
    if GameCfg.RankBoard then
        for rank_type, cfg in pairs(GameCfg.RankBoard) do
            if cfg.window == window then
                table.insert(list, rank_type)
            end
        end
    end
    table.sort(list)
    return list
end

-- 记录上次刷新时间(启动时从Redis恢复, 避免跨周重启后漏刷)
local lastRefreshWeek
local lastRefreshDay = moon.time()

-- 周/月刷新标记在Redis中的持久化key
local RANK_REFRESH_MARK_KEY = "rank:refresh_mark"
-- 宗门鬼王讨伐周榜 (RankBoard 801, 周一 06:00 UTC+8)
local GUILD_BOSS_RANK_ZSET_KEY = "rank:guild_boss_week"
local GUILD_BOSS_RANK_META_KEY = "rank:guild_boss_week_meta"
local GUILD_BOSS_REFRESH_MARK_KEY = "rank:guild_refresh_mark"

local GUILD_WAR_RANK_ZSET_KEY = "rank:guild_war_season"
local GUILD_WAR_RANK_META_KEY = "rank:guild_war_season_meta"
local guild_war_board = {} -- [guild_id] = { guild_id, name, badge_char, points, win_cnt, match_cnt, updated_ts }

local guild_boss_board = {} -- [guild_id] = { guild_id, show_uid, name, badge_char, total_score, join_num, reach_ts }
local lastGuildBossWeekId = 0

local function sortGuildBossBoard()
    local arr = {}
    for _, item in pairs(guild_boss_board) do
        arr[#arr + 1] = item
    end
    table.sort(arr, function(a, b)
        if (a.total_score or 0) ~= (b.total_score or 0) then
            return (a.total_score or 0) > (b.total_score or 0)
        end
        if (a.join_num or 0) ~= (b.join_num or 0) then
            return (a.join_num or 0) > (b.join_num or 0)
        end
        if (a.reach_ts or 0) ~= (b.reach_ts or 0) then
            return (a.reach_ts or 0) < (b.reach_ts or 0)
        end
        return (a.guild_id or 0) < (b.guild_id or 0)
    end)
    for i, item in ipairs(arr) do
        item.rank = i
    end
    return arr
end

local function loadGuildBossState()
    guild_boss_board = {}
    local addr_db = moon.queryservice("db_server")
    if addr_db and addr_db > 0 then
        local ok, mark_str = pcall(Database.loadserverdata_with_key, addr_db, GUILD_BOSS_REFRESH_MARK_KEY)
        if ok and mark_str and mark_str ~= "" then
            lastGuildBossWeekId = tonumber(mark_str) or GuildDef.GetWeekId()
        else
            lastGuildBossWeekId = GuildDef.GetWeekId()
            pcall(Database.saveserverdata_with_key, addr_db, GUILD_BOSS_REFRESH_MARK_KEY, tostring(lastGuildBossWeekId))
        end
    else
        lastGuildBossWeekId = GuildDef.GetWeekId()
    end

    if context.addr_db_redis and context.addr_db_redis > 0 then
        local ok, raw = pcall(redisd.call, context.addr_db_redis, "HGETALL", GUILD_BOSS_RANK_META_KEY)
        if ok and type(raw) == "table" then
            for i = 1, #raw, 2 do
                local gid = tonumber(raw[i])
                local dec_ok, item = pcall(json.decode, raw[i + 1])
                if gid and dec_ok and type(item) == "table" then
                    guild_boss_board[gid] = item
                end
            end
        end
    end
end

local function saveGuildBossRefreshMark(week_id)
    local addr_db = moon.queryservice("db_server")
    if addr_db and addr_db > 0 then
        pcall(Database.saveserverdata_with_key, addr_db, GUILD_BOSS_REFRESH_MARK_KEY, tostring(week_id))
    end
end

local GUILD_BOSS_VALID_DENOM_MIN_SCORE = 100000

local function getGuildBossRewardTier(rank, valid_total_count, total_score)
    local pool = GameCfg.RankingListRewardPool
    local score = tonumber(total_score) or 0
    -- GDD §4.2: 周总伤害 < 10万伤的僵尸宗门不计入百分比分母，仅按 >60% 参与保底档结算
    if score < GUILD_BOSS_VALID_DENOM_MIN_SCORE then
        local row15 = pool and pool[15]
        local base_c = (row15 and row15.reward and row15.reward[26]) and math.max(50, math.floor(row15.reward[26] * 0.5)) or 80
        return {
            reward_contribute = base_c,
            reward_lingbi = 0,
            box_cnt = 0,
            grant_frame_id = 0,
            pool_id = 15,
        }
    end
    local total = math.max(1, tonumber(valid_total_count) or 1)
    local pct = (rank / total) * 100.0
    local idx, box_cnt, grant_frame_id, fallback_c
    -- V11.2 / GDD §4.2: 宗门讨伐周榜(RankBoard 1701)按有效活跃宗门百分比档位结算
    -- 前1%: 354054×6 + 7天限时框101 | 前5%: ×4 + 限时框102 | 前15%: ×3 | 前30%: ×2 | 前60%: ×1 | >60%: ×0 + 贡献
    if rank == 1 or pct <= 1.0 then
        idx, box_cnt, grant_frame_id, fallback_c = 11, 6, 101, 600
    elseif pct <= 5.0 then
        idx, box_cnt, grant_frame_id, fallback_c = 12, 4, 102, 450
    elseif pct <= 15.0 then
        idx, box_cnt, grant_frame_id, fallback_c = 13, 3, 0, 320
    elseif pct <= 30.0 then
        idx, box_cnt, grant_frame_id, fallback_c = 14, 2, 0, 220
    elseif pct <= 60.0 then
        idx, box_cnt, grant_frame_id, fallback_c = 15, 1, 0, 140
    else
        idx, box_cnt, grant_frame_id, fallback_c = 15, 0, 0, 80
    end
    local row = pool and pool[idx]
    local rew_c = (row and row.reward and row.reward[26]) or fallback_c
    if pct > 60.0 then
        rew_c = math.min(rew_c, 80)
    end
    return {
        reward_contribute = rew_c,
        reward_lingbi = (row and row.reward and row.reward[1]) or 0,
        box_cnt = box_cnt,
        grant_frame_id = grant_frame_id,
        pool_id = idx,
    }
end

function RankMgr.SettleGuildBossWeekRank()
    local cur_week = GuildDef.GetWeekId()
    if lastGuildBossWeekId == 0 then
        lastGuildBossWeekId = cur_week
        saveGuildBossRefreshMark(cur_week)
        return
    end
    if cur_week <= lastGuildBossWeekId then
        return
    end

    local sorted = sortGuildBossBoard()
    local valid_denom = 0
    for _, entry in ipairs(sorted) do
        if (tonumber(entry.total_score) or 0) >= GUILD_BOSS_VALID_DENOM_MIN_SCORE then
            valid_denom = valid_denom + 1
        end
    end
    moon.info(string.format("[RankMgr] SettleGuildBossWeekRank old_week=%d new_week=%d count=%d valid_denom=%d",
        lastGuildBossWeekId, cur_week, #sorted, valid_denom))

    -- 先更新周哨兵再异步分批发奖与清榜，防重启重复发奖
    lastGuildBossWeekId = cur_week
    saveGuildBossRefreshMark(cur_week)
    guild_boss_board = {}

    if context.addr_db_redis and context.addr_db_redis > 0 then
        pcall(redisd.send, context.addr_db_redis, "DEL", GUILD_BOSS_RANK_ZSET_KEY)
        pcall(redisd.send, context.addr_db_redis, "DEL", GUILD_BOSS_RANK_META_KEY)
    end

    if #sorted > 0 then
        local cluster = require("cluster")
        moon.async(function()
            local batch_size = 200
            for i = 1, #sorted, batch_size do
                for j = i, math.min(#sorted, i + batch_size - 1) do
                    local entry = sorted[j]
                    local tier = getGuildBossRewardTier(entry.rank or j, valid_denom, entry.total_score or 0)
                    if tier and entry.guild_id and entry.guild_id > 0 then
                        pcall(cluster.send, CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.OnBossWeekRankSettled", {
                            guild_id = entry.guild_id,
                            rank = entry.rank or j,
                            reward_contribute = tier.reward_contribute or 0,
                            reward_lingbi = tier.reward_lingbi or 0,
                            box_cnt = tier.box_cnt or 0,
                            grant_frame_id = tier.grant_frame_id or 0,
                            template_id = 2000030,
                        })
                    end
                end
                if i + batch_size <= #sorted then
                    moon.sleep(50)
                end
            end
        end)
    end
end

function RankMgr.UpdateGuildBossRank(msg)
    if type(msg) ~= "table" or not msg.guild_id or msg.guild_id <= 0 then
        return { code = ErrorCode.None }
    end
    RankMgr.SettleGuildBossWeekRank()

    local gid = msg.guild_id
    local old = guild_boss_board[gid]
    local new_score = msg.total_score or 0
    local entry = {
        guild_id = gid,
        show_uid = msg.show_uid or (old and old.show_uid) or 0,
        name = msg.name or (old and old.name) or "",
        badge_char = msg.badge_char or (old and old.badge_char) or "",
        badge_frame_id = msg.badge_frame_id or (old and old.badge_frame_id) or 1,
        leader_name = msg.leader_name or (old and old.leader_name) or "",
        total_score = math.max((old and old.total_score) or 0, new_score),
        join_num = math.max((old and old.join_num) or 0, msg.join_num or 0),
        reach_ts = (not old or new_score > (old.total_score or 0)) and (msg.reach_ts or moon.time()) or (old.reach_ts or moon.time()),
    }
    guild_boss_board[gid] = entry

    if context.addr_db_redis and context.addr_db_redis > 0 then
        pcall(redisd.send, context.addr_db_redis, "ZADD", GUILD_BOSS_RANK_ZSET_KEY, tostring(entry.total_score), tostring(gid))
        pcall(redisd.send, context.addr_db_redis, "HSET", GUILD_BOSS_RANK_META_KEY, tostring(gid), json.encode(entry))
    end
    return { code = ErrorCode.None }
end

function RankMgr.GetGuildBossRank(guild_id)
    RankMgr.SettleGuildBossWeekRank()
    local sorted = sortGuildBossBoard()
    local top3 = {}
    local self_item = nil
    for i = 1, #sorted do
        local e = sorted[i]
        local item = {
            rank = i,
            guild_id = e.guild_id or 0,
            show_uid = e.show_uid or 0,
            name = e.name or "",
            badge_char = e.badge_char or "",
            total_score = e.total_score or 0,
            join_num = e.join_num or 0,
            reach_ts = e.reach_ts or 0,
        }
        if i <= 3 then
            top3[#top3 + 1] = item
        end
        if guild_id and guild_id > 0 and e.guild_id == guild_id then
            self_item = item
        end
    end
    return { code = ErrorCode.None, top3 = top3, self_item = self_item }
end

-- ============================================================================
-- 二期 RankBoard 901: 九州灵脉三宗战场赛季榜
-- ============================================================================
function RankMgr.UpdateGuildWarRank(msg)
    if type(msg) ~= "table" or not msg.guild_id or msg.guild_id <= 0 then
        return { code = ErrorCode.None }
    end
    local gid = msg.guild_id
    local old = guild_war_board[gid]
    local delta_pts = tonumber(msg.delta_pts) or 0
    local entry = {
        guild_id = gid,
        name = (msg.name and msg.name ~= "") and msg.name or (old and old.name) or "",
        badge_char = (msg.badge_char and msg.badge_char ~= "") and msg.badge_char or (old and old.badge_char) or "",
        points = ((old and old.points) or 0) + delta_pts,
        win_cnt = ((old and old.win_cnt) or 0) + (msg.is_win and 1 or 0),
        match_cnt = ((old and old.match_cnt) or 0) + 1,
        updated_ts = moon.time(),
    }
    guild_war_board[gid] = entry
    if context.addr_db_redis and context.addr_db_redis > 0 then
        pcall(redisd.send, context.addr_db_redis, "ZADD", GUILD_WAR_RANK_ZSET_KEY, tostring(entry.points), tostring(gid))
        pcall(redisd.send, context.addr_db_redis, "HSET", GUILD_WAR_RANK_META_KEY, tostring(gid), json.encode(entry))
    end
    return { code = ErrorCode.None }
end

function RankMgr.GetGuildWarRank(guild_id)
    local list = {}
    for _, item in pairs(guild_war_board) do
        list[#list + 1] = item
    end
    table.sort(list, function(a, b)
        if (a.points or 0) ~= (b.points or 0) then
            return (a.points or 0) > (b.points or 0)
        end
        if (a.win_cnt or 0) ~= (b.win_cnt or 0) then
            return (a.win_cnt or 0) > (b.win_cnt or 0)
        end
        return (a.guild_id or 0) < (b.guild_id or 0)
    end)
    local top10 = {}
    local self_item = nil
    for i = 1, #list do
        local e = list[i]
        local row = {
            rank = i,
            guild_id = e.guild_id or 0,
            name = e.name or "",
            badge_char = e.badge_char or "",
            points = e.points or 0,
            win_cnt = e.win_cnt or 0,
            match_cnt = e.match_cnt or 0,
        }
        if i <= 10 then
            top10[#top10 + 1] = row
        end
        if guild_id and guild_id > 0 and e.guild_id == guild_id then
            self_item = row
        end
    end
    return { code = ErrorCode.None, list = top10, self_item = self_item }
end

local function loadGuildWarState()
    guild_war_board = {}
    if context.addr_db_redis and context.addr_db_redis > 0 then
        local ok, raw = pcall(redisd.call, context.addr_db_redis, "HGETALL", GUILD_WAR_RANK_META_KEY)
        if ok and type(raw) == "table" then
            for i = 1, #raw, 2 do
                local gid = tonumber(raw[i])
                local dec_ok, item = pcall(json.decode, raw[i + 1])
                if gid and dec_ok and type(item) == "table" then
                    guild_war_board[gid] = item
                end
            end
        end
    end
end

-- 从Redis恢复周/月刷新标记
local function loadRefreshMark()
    local addr_db = moon.queryservice("db_server")
    if not addr_db or addr_db == 0 then
        return nil
    end

    local res, mark_json = pcall(Database.loadserverdata_with_key, addr_db, RANK_REFRESH_MARK_KEY)
    if not res or not mark_json or mark_json == "" then
        return nil
    end

    local ok, mark = pcall(json.decode, mark_json)
    if not ok or type(mark) ~= "table" then
        moon.error("[RankMgr] Failed to decode rank refresh mark")
        return nil
    end
    return mark
end

-- 周期刷新完成后持久化刷新标记
local function saveRefreshMark()
    local addr_db = moon.queryservice("db_server")
    if not addr_db or addr_db == 0 then
        return
    end

    local mark = { week = lastRefreshWeek }
    local res, err = pcall(Database.saveserverdata_with_key, addr_db, RANK_REFRESH_MARK_KEY, json.encode(mark))
    if not res then
        moon.error("[RankMgr] Save rank refresh mark failed:", err)
    end
end

function RankMgr.Init()
    context.addr_db_server = moon.queryservice("db_server")
    context.addr_db_user = moon.queryservice("db_user")
    context.addr_db_redis = moon.queryservice("db_redis")
    context.addr_db_log = moon.queryservice("db_log")

    RankLogic.Init(context)
    RankLogic.StartQueueProcessor()

    -- 恢复刷新标记: 若停服跨越了周边界, 重启后30秒内即可补刷, 不会整周漏刷
    local mark = loadRefreshMark()
    lastRefreshWeek = tonumber(mark and mark.week) or moon.time()
    moon.info(string.format("[RankMgr] Refresh mark restored: week=%s",
        tostring(lastRefreshWeek)))

    loadGuildBossState()
    loadGuildWarState()
    -- 延迟 15s 执行周榜结算检查，确保 social/guildmgr 已完成宗门加载，避免启动竞态永久丢奖
    moon.timeout(15000, function()
        local ok_s, err_s = pcall(RankMgr.SettleGuildBossWeekRank)
        if not ok_s then
            moon.error("[RankMgr] deferred SettleGuildBossWeekRank err:", tostring(err_s))
        end
    end)

    RankMgr.setupRefreshTasks()
    RankMgr.setupSyncTasks()
    moon.info("RankMgr initialized")
    return true
end

function RankMgr.handlePlayerRankUpdate(msg)
    --moon.debug("handlePlayerRankUpdate received:", json.encode(msg))
    local rank_type = msg.rank_type
    local uid = msg.uid
    local player_data = msg.player_data
    local force = msg.force
    return RankLogic.UpdatePlayerRank(rank_type, uid, player_data, force)
end

function RankMgr.GetAllRankTypes()
    return RankLogic.GetAllRankTypes()
end

function RankMgr.GetRankInfo(msg)
    local rank_type = msg.rank_type
    local rank_id = msg.rank_id
    local uid = msg.uid
    local rank_start = msg.start_rank or 0
    local rank_end = msg.end_rank or 0
    if rank_type == 801 or rank_type == 1701 then
        RankMgr.SettleGuildBossWeekRank()
        if rank_start < 1 or rank_end < rank_start then
            rank_start = 1
            rank_end = 100
        end
        local sorted = sortGuildBossBoard()
        local query_gid = tonumber(msg.guild_id) or 0
        local items = {}
        local self_added = false
        local self_entry, self_rank = nil, 0
        local function to_rank_item(e, rk)
            local gid = tonumber(e.guild_id) or 0
            local gid32 = (gid >= -2147483648 and gid <= 2147483647) and gid or 0
            return {
                id = gid,
                name = e.name or "",
                guild_id = gid32,
                guild_id64 = gid,
                guild_name = e.name or "",
                guild_leader = e.leader_name or "",
                guild_badge_char = e.badge_char or "",
                guild_badge_frame_id = tonumber(e.badge_frame_id) or 1,
                value = tonumber(e.total_score) or 0,
                rank = rk,
                update_time = tonumber(e.reach_ts) or 0,
                extra_data = {
                    show_uid = tostring(e.show_uid or 0),
                    join_num = tostring(e.join_num or 0),
                },
            }
        end
        for i = 1, #sorted do
            local e = sorted[i]
            if query_gid > 0 and e.guild_id == query_gid then
                self_entry, self_rank = e, i
            end
            if i >= rank_start and i <= rank_end then
                items[#items + 1] = to_rank_item(e, i)
                if query_gid > 0 and e.guild_id == query_gid then
                    self_added = true
                end
            end
        end
        if self_entry and not self_added then
            items[#items + 1] = to_rank_item(self_entry, self_rank)
        end
        local now_ts = moon.time()
        return ErrorCode.None, {
            {
                rank_id = 1,
                rank_type = rank_type,
                is_flow = false,
                rank_items = items,
                create_time = now_ts,
                last_refresh_time = now_ts,
            }
        }
    end
    return RankLogic.GetRankInfo(rank_type, rank_id, uid, rank_start, rank_end)
end

-- (旧单榜领奖与邮件转发 GetRankReward/ConfirmRankReward/CancelRankRewardClaim/
--  GetUnclaimedRewards/CheckAndSendUnclaimedRewards/SendRankRewardMail 已删除,
--  新三榜统一走 GetBoardReward/ConfirmBoardReward/CancelBoardRewardClaim, 见下方)

-- 新三榜: 按一级标签聚合领奖(两段式第一段, 取该标签下全部子榜最优名次档位)
function RankMgr.GetBoardReward(msg)
    return RankLogic.GetBoardReward(msg.category, msg.uid, msg.window)
end

-- 新三榜: 确认领取(从该标签下全部子榜快照移除玩家)
function RankMgr.ConfirmBoardReward(msg)
    return RankLogic.ConfirmBoardReward(msg.category, msg.uid, msg.window)
end

-- 新三榜: 取消领取(两段式回滚)
function RankMgr.CancelBoardRewardClaim(msg)
    return RankLogic.CancelBoardRewardClaim(msg.category, msg.uid, msg.window)
end

-- 新三榜: 查询上期锁榜排名(领奖弹窗展示)
function RankMgr.GetBoardHistory(msg)
    return RankLogic.GetBoardHistory(msg.category, msg.uid)
end

-- 测试命令: 触发指定窗口全部榜实例刷新(快照+清空, 等价锁榜), 测试环境用
function RankMgr.TestRefreshRanks(msg)
    local window = tonumber(msg.window) or 1
    moon.info(string.format("[RankMgr] TestRefreshRanks: window=%d", window))
    for _, rank_type in ipairs(getBoardRankTypes(window)) do
        RankLogic.RefreshRankData(rank_type)
    end
    return ErrorCode.None
end

-- 测试命令: 清空全部榜实例数据与Redis键(测试幂等用)
function RankMgr.TestClearBoards(msg)
    moon.info("[RankMgr] TestClearBoards")
    local boards = GameCfg.RankBoard
    if not boards then
        return ErrorCode.None
    end
    for rank_type, _ in pairs(boards) do
        RankLogic.ClearBoard(rank_type)
    end
    return ErrorCode.None
end

function RankMgr.UpdatePlayerInfo(msg)
    local uid = msg.uid
    local info = msg.info
    return RankLogic.EnqueuePlayerInfoUpdate(uid, info)
end

-- 判断是否是新的刷新分钟（用于测试）
local function isNewRefreshTime(lastTime)
    local currentTime = moon.time()
    -- 如果当前时间比上次刷新时间晚5分钟以上，返回true
    if currentTime - lastTime >= 300 then  -- 300秒 = 5分钟
        return true
    end
    return false
end

-- 判断是否是新的一周（周一0点后）
-- 修复(2026-12): 原实现的"wday回退=跨周"在周日(wday=1, Lua星期起点)恒比周内任何一天小,
-- 导致每个周日凌晨误判跨周提前刷新(玩家周日凌晨即可领上期奖励, 且周一会再刷一次,
-- 周日成绩进不了任何可领期)。改为按"所在自然周的周一0点时间戳"比较, 只有真正跨周(周一0点后)才触发。
local function isNewWeek(lastTime)
    -- 按 UTC+8 自然周周一 00:00 计算，确保 UTC Linux 容器也在北京时间周一零点刷新
    local TZ_OFFSET = 8 * 3600
    local function weekStart(ts)
        local t = os.date("!*t", ts + TZ_OFFSET)
        local daysSinceMonday = (t.wday - 2 + 7) % 7 -- 周一=0, ..., 周日=6
        t.day = t.day - daysSinceMonday
        t.hour, t.min, t.sec = 0, 0, 0
        return os.time(t)
    end
    return weekStart(moon.time()) > weekStart(lastTime)
end

-- 判断是否是新的一月（1号0点后）
local function isNewMonth(lastTime)
    local t1 = os.date("*t", lastTime)
    local t2 = os.date("*t", moon.time())

    if t2.year > t1.year then return true end
    if t2.year < t1.year then return false end
    if t2.month > t1.month then return true end
    if t2.month < t1.month then return false end

    -- 同一年同一月，看是否跨了1号
    return t2.day ~= t1.day and t2.day == 1
end

-- 判断是否是新的一天（0点后）
local function isNewDay(lastTime)
    local t1 = os.date("*t", lastTime)
    local t2 = os.date("*t", moon.time())

    if t2.year > t1.year then return true end
    if t2.year < t1.year then return false end
    if t2.month > t1.month then return true end
    if t2.month < t1.month then return false end

    return t2.day ~= t1.day
end

-- (getBoardRankTypes 已上移至文件头部: TestRefreshRanks 等前部函数需要引用,
--  local 定义晚于调用函数时为nil全局, 曾导致刷新抛错不生效)

function RankMgr.setupRefreshTasks()
    -- 周榜刷新(周一0点后, 30秒轮询检测; 快照即锁榜结果, 保留一期)
    moon.async(function()
        while true do
            moon.sleep(30000) -- 30秒检测一次
            if isNewWeek(lastRefreshWeek) then
                moon.info(string.format("[RankMgr] Weekly rank refresh triggered"))
                for _, rank_type in ipairs(getBoardRankTypes(1)) do
                    RankLogic.RefreshRankData(rank_type)
                end
                moon.info(string.format("[RankMgr] Weekly rank refresh completed"))
                lastRefreshWeek = moon.time()
                saveRefreshMark()
            end
            RankMgr.SettleGuildBossWeekRank()
        end
    end)
end

function RankMgr.setupSyncTasks()
    moon.async(function()
        while true do
            moon.sleep(60000)
            RankLogic.SaveAllRankDataToRedis()
        end
    end)
end

-- 刷新赛季总榜(Seasonmgr赛季结束时触发; 榜单=RankBoard中window=2的榜实例)
function RankMgr.RefreshSeasonRanks()
    moon.info("[RankMgr] RefreshSeasonRanks triggered")

    for _, rank_type in ipairs(getBoardRankTypes(2)) do
        moon.info(string.format("[RankMgr] Refreshing season rank: %d", rank_type))
        RankLogic.RefreshRankData(rank_type)
    end

    moon.info("[RankMgr] Season ranks refresh completed")
    return true
end

function RankMgr.Start()
    moon.info("RankMgr started")
    return true
end

return RankMgr
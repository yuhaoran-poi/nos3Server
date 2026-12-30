--require("common.LuaPanda").start("127.0.0.1", 8818)
local moon = require "moon"
local common = require "common"
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local Database = common.Database
local RankDef = require "common.def.RankDef"
local redisd = require "redisd"
local redis_call = redisd.call
local json = require "json"

local RankLogic = {}

--=============================== 新三榜(RankBoard) ===============================
-- 榜实例由 static/table/RankBoard.lua 配置注册(id=rank_type, 101+), 全部为流动榜(1000人/卷)
-- 未注册的榜(旧14种RankType)全部屏蔽: 更新静默丢弃, 不再初始化/刷新/列举, 上游调用点无需改动

local function get_board_cfg(rank_type)
    local boards = GameCfg.RankBoard
    return boards and boards[rank_type] or nil
end

local function is_ghost_arena_enabled()
    local cc = GameCfg.CommonConfig and GameCfg.CommonConfig[134]
    return cc ~= nil and (cc.value or 0) ~= 0
end

local function is_board_enabled(rank_type)
    local cfg = get_board_cfg(rank_type)
    if not cfg then
        return false
    end
    if cfg.category == RankDef.Category.GHOST_ARENA and not is_ghost_arena_enabled() then
        return false
    end
    if cfg.category == RankDef.Category.GUILD_WAR then
        return false -- 二期三宗战场赛季榜一期关闭
    end
    return true
end

-- [2026-12 修复]Redis JSON恢复的键类型归一: JSON object键必为字符串, decode后"5"/"33891"与
-- 运行期数字键(刷新写入的period/上报写入的uid)混合→ps[数字uid]取不到条目、json.encode抛错、
-- 数字比较抛错(见LoadRankDataFromRedis恢复处注释)。只转"可tonumber的字符串键", 其余原样保留。
-- 返回新表(遍历中不可原地改键, 调用方以返回值替换引用)。
local function normalize_numeric_keys(t)
    if type(t) ~= "table" then
        return t
    end
    local has_str_num_key = false
    for k in pairs(t) do
        if type(k) == "string" and tonumber(k) ~= nil then
            has_str_num_key = true
            break
        end
    end
    if not has_str_num_key then
        return t
    end
    local new_t = {}
    for k, v in pairs(t) do
        if type(k) == "string" and tonumber(k) ~= nil then
            new_t[tonumber(k)] = v
        else
            new_t[k] = v
        end
    end
    return new_t
end

-- 排行榜数据
local rank_data = {}

-- 排行榜奖励数据（用于保存刷新前的排名数据，支持多期）
-- 结构: {rank_type = {period = reward_data, ...}}
local rank_reward_data = {}

-- 领奖进行中标记(两段式领奖防重复): claiming_rewards[rank_type.."_"..uid] = 标记时间
local claiming_rewards = {}
-- 领奖标记超时时间(秒): 游戏侧异常中断未确认/未取消时, 超时后允许玩家重新领取
local CLAIM_PENDING_TIMEOUT = 60

-- 排行榜更新队列（待处理的更新请求）
local rank_update_queue = {}

-- 批量处理间隔（秒）
local BATCH_PROCESS_INTERVAL = 10

-- 是否正在处理队列
local is_processing_queue = false

-- 玩家信息更新队列（专门处理头像、头像框、昵称等非排名数据）
local player_info_update_queue = {}
local is_processing_info_queue = false

-- 玩家信息更新配置
local INFO_UPDATE_DELAY = 300   -- 延迟5分钟（秒）后同步
local INFO_UPDATE_BATCH_SIZE = 100  -- 每批处理100个玩家
local INFO_UPDATE_INTERVAL = 5   -- 批量处理间隔（秒）

-- 初始化排行榜
function RankLogic.Init()
    rank_data = {}
    -- 从Redis加载数据(仅新三榜; 旧14榜已下线, 残留键顺带清理)
    local _, loaded_rank_types = RankLogic.LoadRankDataFromRedis()
    -- 初始化未加载的榜实例(全部为流动榜)
    local boards = GameCfg.RankBoard
    if boards then
        for rank_type, _ in pairs(boards) do
            if not loaded_rank_types[rank_type] then
                rank_data[rank_type] = rank_data[rank_type] or {}
                local initial_rank = RankDef.newRankData()
                initial_rank.rid = 1
                initial_rank.rt = rank_type
                initial_rank.flow = true
                initial_rank.ct = moon.time()
                initial_rank.lrt = moon.time()
                table.insert(rank_data[rank_type], initial_rank)
            end
        end
    end
    -- 编码口径迁移: 修正公式演进遗留的旧编码value(幂等, 无修正零IO)
    RankLogic.MigrateRankValues()
end

-- 编码口径迁移(2026-12): 竞速榜value编码公式历经演进(加难度项→系数缩10倍),
-- 旧编码数据缺难度基数天然沉底(旧值<5e9<新值, 例老公式ts×1e7+1e7-ct的数据, 即使难度分更高也排在
-- 任何新编码数据之后)。启动加载后用ed原始字段(df/ts/ct)按现行公式重算, 修正后重排名次并回写Redis。
-- 幂等: 重算值与现值一致即跳过, 第二遍纯内存比对零IO, 留作公式再演进时的安全网;
-- 摸金/古董榜value是原始数值(非编码), 不参与; ed缺失的条目保留原值兜底(不崩, 只是该条继续沉底)。
function RankLogic.MigrateRankValues()
    local t0 = moon.clock()
    local total_checked, total_fixed, dirty_cnt = 0, 0, 0
    for rank_type, ranks in pairs(rank_data) do
        local cfg = get_board_cfg(rank_type)
        if cfg and cfg.category == RankDef.Category.SPEED then
            local type_checked, type_fixed = 0, 0
            for _, rank in ipairs(ranks) do
                local changed = false
                for uid, data in pairs(rank.ps or {}) do
                    type_checked = type_checked + 1
                    local ed = data.ed
                    local df = ed and ed.df
                    local ts = ed and ed.ts
                    local ct = ed and ed.ct
                    if df and df > 0 and ts and ct and ct > 0 then
                        -- 与OnGhostKingSettle上报公式一字不差: df×1e9 + ts×1e6 + (1e6-ct)
                        local new_value = df * 1000000000 + ts * 1000000 + (1000000 - ct)
                        local old_value = data.value
                        if old_value ~= new_value then
                            data.value = new_value
                            type_fixed = type_fixed + 1
                            changed = true
                            moon.info(string.format(
                                "[RankLogic] MigrateValues: type=%d uid=%s old=%s new=%s (df=%s ts=%s ct=%s)",
                                rank_type, tostring(uid), tostring(old_value), tostring(new_value),
                                tostring(df), tostring(ts), tostring(ct)))
                        end
                    end
                end
                if changed then
                    RankLogic.SortRank(rank)
                end
            end
            total_checked = total_checked + type_checked
            total_fixed = total_fixed + type_fixed
            if type_fixed > 0 then
                dirty_cnt = dirty_cnt + 1
                moon.info(string.format("[RankLogic] MigrateValues: rank_type=%d checked=%d fixed=%d, rewritten to redis",
                    rank_type, type_checked, type_fixed))
                RankLogic.SaveRankDataToRedis(rank_type)
            end
        end
    end
    moon.info(string.format(
        "[RankLogic] MigrateValues done: dirty_types=%d checked=%d fixed=%d elapsed=%dms (0 fixed = clean, nothing written)",
        dirty_cnt, total_checked, total_fixed, math.floor((moon.clock() - t0) * 1000)))
end

-- 获取玩家/宗门所在的流动榜
function RankLogic.GetPlayerFlowRank(rank_type, id)
    if not rank_data[rank_type] then
        return nil
    end

    for _, rank in ipairs(rank_data[rank_type]) do
        if rank.flow and rank.ps[id] then
            return rank
        end
    end

    return nil
end

-- 分配玩家/宗门到流动榜
-- read_only: 只读预判模式(不写入)——查找玩家将进的卷但不创建新卷, 用于GetRankInfo对未上榜玩家的卷预览;
--   全部卷满时返回最后一卷供预览(真实上报时才开新卷), 不污染卷容量/不产生占位条目
function RankLogic.AssignPlayerToFlowRank(rank_type, id, read_only)
    if not rank_data[rank_type] then
        return nil
    end

    local existing_rank = RankLogic.GetPlayerFlowRank(rank_type, id)
    if existing_rank then
        return existing_rank
    end

    for _, rank in ipairs(rank_data[rank_type]) do
        if rank.flow and table.size(rank.ps) < RankDef.FLOW_RANK_MAX_PLAYERS then
            return rank
        end
    end

    if read_only then
        -- 只读模式不建新卷: 返回最后一卷(预览用), 玩家真实上报时会新开一卷成为卷首
        return rank_data[rank_type][#rank_data[rank_type]]
    end

    local new_rank = RankDef.newRankData()
    new_rank.rid = #rank_data[rank_type] + 1
    new_rank.rt = rank_type
    new_rank.flow = true
    new_rank.ct = moon.time()
    new_rank.lrt = moon.time()
    table.insert(rank_data[rank_type], new_rank)

    return new_rank
end

-- 更新玩家排行数据（放入队列，批量处理）
-- force: true=强制更新（即使分数降低）, false=初始化模式（不覆盖已有非零分数）
function RankLogic.UpdatePlayerRank(rank_type, uid, player_data, force)
    -- 默认force=true，允许分数降低时更新排名
    -- 正确处理 false 值：只有当 force 显式为 false 时才为 false
    if force == nil then
        force = true
    end
    return RankLogic.EnqueueRankUpdate(rank_type, uid, player_data, force)
end

-- 对榜单进行排序
function RankLogic.SortRank(rank)
    local players = {}
    for uid, data in pairs(rank.ps) do
        table.insert(players, data)
    end

    -- 排序规则：先按value降序，再按update_time升序
    table.sort(players, function(a, b)
        local val_a = a.value or 0
        local val_b = b.value or 0
        local ut_a = a.ut or 0
        local ut_b = b.ut or 0

        if val_a ~= val_b then
            return val_a > val_b
        else
            return ut_a < ut_b
        end
    end)

    -- 更新排名: value完全相同 → 并列同名次, 并列后名次紧接顺延不跳号(1,1,2 密集名次, 策划案1.4"下一位就是第2名");
    -- 同分内部按ut升序保证顺序确定(仅显示顺序, 不影响名次值);
    -- 密集名次保证并列组永不跨档位边界被拆档(同名次同档)
    local rank_no, prev_val = 0, nil
    for _i, data in ipairs(players) do
        local val = data.value or 0
        if prev_val == nil or val ~= prev_val then
            rank_no = rank_no + 1
        end
        data.rank = rank_no
        prev_val = val
        local key = data.id or data.uid
        if key then
            rank.ps[key] = data
        end
    end
end

-- 检查是否为流动榜
function RankLogic.IsFlowRank(rank_type)
    -- 仅新三榜存在, 全部为流动榜(1000人/卷)
    return get_board_cfg(rank_type) ~= nil
end

-- 周期类型常量
local PERIOD_TYPE = {
    WEEKLY = 1,      -- 周周期
    MONTHLY = 2,     -- 月周期
    SEASON = 3       -- 赛季周期（3个月）
}

-- 获取排行榜的周期类型
local function getPeriodType(rank_type)
    -- 新三榜: window决定周期(1周榜 2赛季)
    local board_cfg = get_board_cfg(rank_type)
    if board_cfg and board_cfg.window == RankDef.WindowType.SEASON then
        return PERIOD_TYPE.SEASON
    end
    return PERIOD_TYPE.WEEKLY
end

-- 获取当前期数（支持多种周期类型）
local function getCurrentPeriod(rank_type)
    local now = moon.time()
    local period_type = getPeriodType(rank_type)

    -- 从2026年1月1日0点开始计算期数
    local start_time = os.time({year=2026, month=1, day=1, hour=0, min=0, sec=0})
    local diff_days = math.floor((now - start_time) / 86400)

    if period_type == PERIOD_TYPE.WEEKLY then
        return math.floor(diff_days / 7) + 1  -- 每周一期
    elseif period_type == PERIOD_TYPE.MONTHLY then
        -- 每月一期（按30天计算）
        return math.floor(diff_days / 30) + 1
    elseif period_type == PERIOD_TYPE.SEASON then
        -- 每赛季一期（按90天计算，约3个月）
        return math.floor(diff_days / 90) + 1
    else
        return math.floor(diff_days / 7) + 1  -- 默认每周一期
    end
end

-- 获取最大保留期数
local function getMaxRetainPeriods(rank_type)
    -- 新三榜: 快照只保留一期(本周只能领上周锁榜奖励, 下次刷新时上上期作废)
    return 1
end

-- 刷新排行榜数据
function RankLogic.RefreshRankData(rank_type)
    if not rank_data[rank_type] then
        moon.info(string.format("[RankLogic] RefreshRankData SKIP: rank_data[%s] is nil", tostring(rank_type)))
        return ErrorCode.ConfigError
    end

    -- 先落盘本榜待处理队列，避免跨周前10秒内结算的成绩在清榜后被误写入新周期
    for key, update_req in pairs(rank_update_queue) do
        if update_req.rank_type == rank_type then
            local ret = RankLogic.UpdatePlayerRankInternal(update_req.rank_type, update_req.uid, update_req.player_data, update_req.force)
            if ret == ErrorCode.None then
                rank_update_queue[key] = nil
            end
        end
    end

    -- 获取当前期数（根据排行榜类型选择周期）
    local current_period = getCurrentPeriod(rank_type)

    -- 保存刷新前的排名数据，用于奖励领取
    local reward_data = RankDef.newRankRewardData()
    reward_data.rt = rank_type
    reward_data.rt_ref = moon.time()
    reward_data.sr = {}
    reward_data.period = current_period

    for _, rank in ipairs(rank_data[rank_type]) do
        -- 创建子榜奖励数据
        local sub_rank_reward = RankDef.newSubRankRewardData()
        sub_rank_reward.rid = rank.rid
        sub_rank_reward.ps = {}

        -- 保存该子榜下所有玩家的排名数据
        for uid, player_data in pairs(rank.ps) do
            sub_rank_reward.ps[uid] = table.copy(player_data)
        end

        reward_data.sr[rank.rid] = sub_rank_reward
    end

    -- 初始化多期奖励数据结构
    if not rank_reward_data[rank_type] then
        rank_reward_data[rank_type] = {}
    end

    -- 保存到当前期数
    rank_reward_data[rank_type][current_period] = reward_data

    -- 清理过期的期数数据
    RankLogic.CleanExpiredPeriods(rank_type)

    -- 清空排行榜数据并回收多余空子卷
    local fresh = RankDef.newRankData()
    fresh.rid = 1
    fresh.rt = rank_type
    fresh.flow = true
    fresh.ct = moon.time()
    fresh.lrt = moon.time()
    rank_data[rank_type] = { fresh }

    RankLogic.SaveRankDataToRedis(rank_type)
    RankLogic.SaveRankRewardToRedis(rank_type)

    -- moon.async(function()
    --     RankLogic.NotifyOnlinePlayersCheckRewards(rank_type, current_period)
    -- end)

    return ErrorCode.None
end

-- 清理过期的期数数据
function RankLogic.CleanExpiredPeriods(rank_type)
    if not rank_reward_data[rank_type] then
        return
    end

    -- 使用动态的最大保留期数
    local current_period = getCurrentPeriod(rank_type)
    local max_retain_periods = getMaxRetainPeriods(rank_type)
    local min_valid_period = current_period - max_retain_periods + 1

    for period, _ in pairs(rank_reward_data[rank_type]) do
        if period < min_valid_period then
            rank_reward_data[rank_type][period] = nil
        end
    end
end

-- (邮件发奖链路已删除: 新三榜奖励为点领直入背包, 不走邮件)

-- 根据排名获取奖励ID
function RankLogic.GetRewardIdByRank(rank_reward_cfg, player_rank)
    local ranking_range = rank_reward_cfg.ranking_range
    local reward_ids = rank_reward_cfg.reward_id

    local sorted_min_ranks = {}
    for min_rank, _ in pairs(ranking_range) do
        table.insert(sorted_min_ranks, min_rank)
    end
    table.sort(sorted_min_ranks)

    for i, min_rank in ipairs(sorted_min_ranks) do
        local max_rank = ranking_range[min_rank]
        if player_rank >= min_rank and player_rank <= max_rank then
            return reward_ids[i]
        end
    end
    return nil
end

-- 全局奖励档位匹配(新结构: RankingListReward 为全局区间模板 id=1~4, 所有榜共用同一套奖励,
-- 不再按榜实例配行; 注意各行区间不要重叠, 重叠时匹配顺序不定)
function RankLogic.GetBoardRewardIdByRank(player_rank)
    for _, cfg in pairs(GameCfg.RankingListReward) do
        local rid = RankLogic.GetRewardIdByRank(cfg, player_rank)
        if rid then
            return rid
        end
    end
    return nil
end

-- 榜玩家条目构建(原始player_data→协议结构), convertPlayersToArray与"补自己条目"共用
local function build_player_item(player_data, fallback_id)
    local gid = player_data.gid or 0
    local gid32 = (gid >= -2147483648 and gid <= 2147483647) and gid or 0
    return {
        id = player_data.id or player_data.uid or fallback_id or 0,
        name = player_data.name or "",
        avatar = player_data.avatar or 0,
        avatar_frame = player_data.af or 0,
        guild_name = player_data.gn or "",
        guild_id = gid32,
        guild_id64 = gid,
        guild_badge_char = player_data.gbc or "",
        guild_badge_frame_id = player_data.gbf or 0,
        value = player_data.value or 0,
        extra_data = {},
        rank = player_data.rank or 0,
        update_time = player_data.ut or 0,
        character_id = player_data.chr or 0,
        character_skins = type(player_data.chs) == "table" and player_data.chs or (player_data.chs and {player_data.chs} or {}),
        ghost_id = player_data.gho or 0,
        ghost_skin = player_data.ghs or 0,
    }
end

local function convertPlayersToArray(rank, rank_type, rank_start, rank_end)
    if not rank or not rank.ps then
        return rank
    end

    local new_rank = {
        rank_id = rank.rid or rank.id or 1,
        rank_type = rank.rt or rank.rank_type or 0,
        is_flow = rank.flow or rank.is_flow or false,
        rank_items = {},
        create_time = rank.ct or rank.create_time or 0,
        last_refresh_time = rank.lrt or rank.last_refresh_time or 0,
    }

    -- 名次范围过滤(start_rank>0时生效): 构建协议结构与排序前先过滤, 避免流动榜千人全量拷贝与排序
    local filter_range = (rank_start and rank_start > 0)
    for id, player_data in pairs(rank.ps) do
        local r = player_data.rank or 0
        if not filter_range or (r >= rank_start and (rank_end == nil or rank_end <= 0 or r <= rank_end)) then
            local new_player_data = build_player_item(player_data, id)
            if player_data.ed then
                for k, v in pairs(player_data.ed) do
                    new_player_data.extra_data[k] = type(v) == "table" and v or tostring(v)
                end
            end

            table.insert(new_rank.rank_items, new_player_data)
        end
    end

    table.sort(new_rank.rank_items, function(a, b)
        local ra = a.rank or 0
        local rb = b.rank or 0
        if ra ~= rb then
            return ra < rb
        end
        local uta = a.update_time or 0
        local utb = b.update_time or 0
        if uta ~= utb then
            return uta < utb
        end
        return (a.id or 0) < (b.id or 0)
    end)

    return new_rank
end

-- (旧接口 GetRankData(枚举字符串兼容查询) 已删除, 无调用方)

-- 获取所有可用的排行榜类型和子榜信息
-- 新三榜: 只列举 RankBoard 配置表注册的榜实例(旧14榜已屏蔽不下发)
function RankLogic.GetAllRankTypes()
    local result = {}
    local boards = GameCfg.RankBoard
    if boards then
        for rank_type, cfg in pairs(boards) do
            if (cfg.category == RankDef.Category.GHOST_ARENA and not is_ghost_arena_enabled())
                or cfg.category == RankDef.Category.GUILD_WAR then
                goto continue_rank_type
            end
            local rank_info = {
                rank_type = rank_type,
                name = "",
                is_flow = true,
                category = cfg.category,
                sub_id = cfg.sub_id,
                window = cfg.window,
                sub_ranks = {}
            }
            if (rank_type == 801 or rank_type == 1701) then
                table.insert(rank_info.sub_ranks, {
                    rank_id = 1,
                    create_time = moon.time(),
                    last_refresh_time = moon.time(),
                })
            elseif rank_data[rank_type] then
                for _, rank in ipairs(rank_data[rank_type]) do
                    table.insert(rank_info.sub_ranks, {
                        rank_id = rank.rid,
                        create_time = rank.ct,
                        last_refresh_time = rank.lrt
                    })
                end
            end
            table.insert(result, rank_info)
            ::continue_rank_type::
        end
    end
    table.sort(result, function(a, b)
        return a.rank_type < b.rank_type
    end)
    return ErrorCode.None, result
end

-- 获取玩家/宗门在排行榜中的信息或整个排行榜数据
function RankLogic.GetRankInfo(rank_type, rank_id, query_id, rank_start, rank_end)
    -- 名次段参数归一化: 仅当 start>=1 且 end>=start(两者都带且区间合法)才按[start,end]过滤;
    -- 其余一切情况(缺省/只带一个/end<start区间倒置)一律默认[1,100], 带uid时被查询者不在段内补一条
    -- (全量调试: start=1, end=999999)
    if (not rank_start) or rank_start < 1 or (not rank_end) or rank_end < rank_start then
        rank_start = 1
        rank_end = 100
    end
    moon.info(string.format("[RankLogic] GetRankInfo called: rank_type=%d, rank_id=%s, query_id=%s, rank=[%s,%s]",
        rank_type, tostring(rank_id), tostring(query_id), tostring(rank_start), tostring(rank_end)))

    if not rank_type or not rank_data[rank_type] then
        moon.info(string.format("[RankLogic] GetRankInfo: no rank data for type %d", rank_type))
        return ErrorCode.ConfigError, nil
    end

    moon.info(string.format("[RankLogic] GetRankInfo: rank_data[%d] has %d sub ranks", rank_type, #rank_data[rank_type]))
    if rank_data[rank_type][1] then
        moon.info(string.format("[RankLogic] GetRankInfo: first rank - rid=%s, rt=%s, ps_count=%d",
            tostring(rank_data[rank_type][1].rid), tostring(rank_data[rank_type][1].rt),
            table.size(rank_data[rank_type][1].ps or {})))
    end

    if query_id and query_id > 0 then
        -- [2026-12]带uid语义: 返回"查询者所在子榜"的数据(而非全type所有子榜/而非仅自己一条)
        --   rank_id=0(未指定子榜): 只返回玩家有成绩的子榜(打开自己所在页签, 响应最小)
        --   rank_id>0(指定子榜): 返回该子榜(玩家切页看别人, 不论自己在不在榜)
        --   rank_start>0: 子榜内按名次段[rank_start, rank_end]过滤(客户端翻页按需拉取)
        --   带uid且自己名次不在返回范围内时, 在其子榜rank_items尾部补一条自己(客户端展示"我的名次")
        local results = {}
        for _, rank in ipairs(rank_data[rank_type]) do
            local rid_match = not (rank_id and rank_id > 0 and rank.rid ~= rank_id)
            local self_data = rank.ps and rank.ps[query_id]
            if rid_match and ((rank_id and rank_id > 0) or self_data) then
                local sub_result = convertPlayersToArray(rank, rank_type, rank_start, rank_end)
                if self_data then
                    local self_rank = self_data.rank or 0
                    local in_range = (rank_start == nil or rank_start <= 0 or self_rank >= rank_start)
                        and (rank_end == nil or rank_end <= 0 or self_rank <= rank_end)
                    if not in_range then
                        local self_item = build_player_item(self_data)
                        if self_data.ed then
                            for k, v in pairs(self_data.ed) do
                                self_item.extra_data[k] = type(v) == "table" and v or tostring(v)
                            end
                        end
                        table.insert(sub_result.rank_items, self_item)
                    end
                end
                table.insert(results, sub_result)
            end
        end

        if #results > 0 then
            -- 恒返回数组: pb的repeated字段对"单对象"encode为空(ipairs无数组键), 勿折叠成单对象
            return ErrorCode.None, results
        end

        -- [2026-12]未指定子榜(rank_id=0)且玩家无成绩: 只读预判其首次上报将进的卷(第一个未满卷),
        -- 返回该卷名次段数据(无玩家自己条目)——未上榜玩家也直接拿到榜数据, 客户端无需降级二次请求;
        -- 只读不写ps: 不占卷容量/不产生占位条目, 真实上报时的卷分配规则不变
        if not (rank_id and rank_id > 0) then
            local preview_rank = RankLogic.AssignPlayerToFlowRank(rank_type, query_id, true)
            if preview_rank then
                return ErrorCode.None, { convertPlayersToArray(preview_rank, rank_type, rank_start, rank_end) }
            end
        end

        -- 指定子榜不存在/无数据: 正常返回空
        return ErrorCode.None, nil
    end

    -- 否则获取整个排行榜数据(uid=0: 只剩rank_id>0的指定子榜路径; user入口已禁用uid=0+rank_id=0,
    -- 全子榜分支仅保留给内部调用, 协议层不可达)
    local result = {}
    for _, rank in ipairs(rank_data[rank_type]) do
        if not (rank_id and rank_id > 0 and rank.rid ~= rank_id) then
            table.insert(result, convertPlayersToArray(rank, rank_type, rank_start, rank_end))
        end
    end

    moon.info(string.format("[RankLogic] GetRankInfo: loaded %d sub ranks for type %d", #result, rank_type))
    return ErrorCode.None, result
end

-- 保存排行榜数据到Redis
function RankLogic.SaveRankDataToRedis(rank_type)
    --moon.info(string.format("[RankLogic] SaveRankDataToRedis called: rank_type=%d", rank_type))
    if not rank_data[rank_type] then
        moon.info(string.format("[RankLogic] SaveRankDataToRedis: no data for rank_type=%d", rank_type))
        return ErrorCode.ConfigError
    end

    local addr_db = moon.queryservice("db_server")
    if not addr_db or addr_db == 0 then
        moon.info(string.format("[RankLogic] SaveRankDataToRedis: db_server not found"))
        return ErrorCode.ServerInternalError
    end

    -- 保存排行榜数据
    -- [2026-12 修复]encode包pcall: 混合键/异常数据时抛错曾直接炸掉调用链(如领奖confirm)
    local rank_key = string.format("rank:%d", rank_type)
    local ok_json, rank_json = pcall(json.encode, rank_data[rank_type])
    if not ok_json then
        moon.error(string.format("[RankLogic] SaveRankDataToRedis encode failed: rank_type=%d, err=%s", rank_type, rank_json))
        return ErrorCode.ServerInternalError
    end
    local res, err = pcall(Database.saveserverdata_with_key, addr_db, rank_key, rank_json)
    if not res then
        moon.error(string.format("[RankLogic] SaveRankDataToRedis failed: rank_type=%d, err=%s", rank_type, err))
        return ErrorCode.ServerInternalError
    end
    --moon.info(string.format("[RankLogic] SaveRankDataToRedis success: rank_type=%d, key=%s", rank_type, rank_key))
    return ErrorCode.None
end

-- 保存奖励数据到Redis
function RankLogic.SaveRankRewardToRedis(rank_type)
    local addr_db = moon.queryservice("db_server")
    if not addr_db or addr_db == 0 then
        return ErrorCode.ServerInternalError
    end

    local reward_key = string.format("rank_reward:%d", rank_type)
    if rank_reward_data[rank_type] then
        -- [2026-12 修复]encode包pcall: 曾在此抛错炸掉ConfirmBoardReward, 后续子榜没打claimed标
        -- (打标已在内存完成, 保存失败仅影响重启后的Redis状态, 返回错误由调用方记日志继续)
        local ok_json, reward_json = pcall(json.encode, rank_reward_data[rank_type])
        if not ok_json then
            moon.error(string.format("[RankLogic] SaveRankRewardToRedis encode failed: rank_type=%d, err=%s", rank_type, reward_json))
            return ErrorCode.ServerInternalError
        end
        local res, err = pcall(Database.saveserverdata_with_key, addr_db, reward_key, reward_json)
        if not res then
            moon.error("Save rank reward data to redis failed:", err)
            return ErrorCode.ServerInternalError
        end
    else
        -- 如果没有奖励数据，删除对应的键
        local res, err = pcall(redis_call, addr_db, "del", reward_key)
        if not res then
            moon.error("Delete rank reward key failed:", err)
        end
    end

    return ErrorCode.None
end

-- 保存所有排行榜数据到Redis
function RankLogic.SaveAllRankDataToRedis()
    -- 按内存中实际存在的榜遍历(含新三榜动态ID 101+, RankType枚举不含它们)
    for rank_type in pairs(rank_data) do
        RankLogic.SaveRankDataToRedis(rank_type)
    end
end

-- 从Redis加载排行榜数据(仅新三榜; 旧14榜已下线, 残留键启动时清理)
function RankLogic.LoadRankDataFromRedis()
    local addr_db = moon.queryservice("db_server")
    if not addr_db or addr_db == 0 then
        moon.error("LoadRankDataFromRedis: db_server not found")
        return ErrorCode.ServerInternalError, {}
    end

    local loaded_rank_types = {}
    local loaded_count = 0

    -- 清理旧榜残留键(rank:1~14 / rank_reward:1~14), 一次性; 旧榜已下线
    for legacy_type = 1, 14 do
        pcall(redis_call, addr_db, "del", string.format("rank:%d", legacy_type))
        pcall(redis_call, addr_db, "del", string.format("rank_reward:%d", legacy_type))
    end

    -- 仅加载新三榜(RankBoard配置注册)
    local boards = GameCfg.RankBoard
    if not boards then
        return ErrorCode.None, loaded_rank_types
    end

    for rank_type, _ in pairs(boards) do
        local rank_key = string.format("rank:%d", rank_type)
        local res, rank_json = pcall(Database.loadserverdata_with_key, addr_db, rank_key)
        if res and rank_json and rank_json ~= nil and rank_json ~= "" then
            local ok, decoded = pcall(json.decode, rank_json)
            if ok then
                for i, rank in ipairs(decoded) do
                    rank.rid = rank.rid or rank.id or i
                    rank.rt = rank.rt or rank.rank_type or rank_type
                    rank.flow = rank.flow or rank.is_flow or false
                    rank.ct = rank.ct or rank.create_time or moon.time()
                    rank.lrt = rank.lrt or rank.last_refresh_time or moon.time()
                    rank.ps = rank.ps or rank.rank_items or {}

                    for uid, player_data in pairs(rank.ps) do
                        if player_data.uid and not player_data.id then
                            player_data.id = player_data.uid
                        end
                    end
                end
                rank_data[rank_type] = decoded
                loaded_rank_types[rank_type] = true
                loaded_count = loaded_count + 1
                moon.info(string.format("[RankLogic] Loaded rank data for type %d", rank_type))
            else
                moon.error(string.format("[RankLogic] Failed to decode rank data for type %d: %s", rank_type, decoded))
            end
        else
            moon.info(string.format("[RankLogic] No rank data found for type %d", rank_type))
        end

        -- [2026-12 修复]恢复数据键类型归一: JSON object的key必为字符串, Redis恢复后
        -- period键/ps玩家键全变字符串, 与运行期数字键混合会造成三类问题:
        -- ①ps[数字uid]取不到字符串键条目(聚合领奖/打标取不到→防重失效, 同标签可重复领取)
        -- ②json.encode混合键表抛错→ConfirmBoardReward保存中断, 后面的子榜没打claimed标
        -- ③CleanExpiredPeriods的period数字比较遇字符串键直接抛错
        -- 恢复后统一把可数字化的字符串键转回数字键
        if rank_data[rank_type] then
            for _, rank in ipairs(rank_data[rank_type]) do
                rank.ps = normalize_numeric_keys(rank.ps)
            end
        end

        -- 加载奖励数据
        local reward_key = string.format("rank_reward:%d", rank_type)
        local res_ex, reward_json = pcall(Database.loadserverdata_with_key, addr_db, reward_key)
        if res_ex and reward_json and reward_json ~= nil and reward_json ~= "" then
            local ok, decoded = pcall(json.decode, reward_json)
            if ok then
                -- [2026-12 修复]键归一: 期数键(period)+各子榜ps玩家键
                decoded = normalize_numeric_keys(decoded)
                for _, rd in pairs(decoded) do
                    if rd and rd.sr then
                        for _, sub_rank in pairs(rd.sr) do
                            if sub_rank and sub_rank.ps then
                                sub_rank.ps = normalize_numeric_keys(sub_rank.ps)
                            end
                        end
                    end
                end
                rank_reward_data[rank_type] = decoded
            else
                moon.error(string.format("[RankLogic] Failed to decode reward data for type %d", rank_type))
            end
        end
    end

    moon.info(string.format("[RankLogic] Loaded %d rank types from Redis", loaded_count))
    return ErrorCode.None, loaded_rank_types
end

-- (旧单榜领奖 GetRankReward/ConfirmRankReward/CancelRankRewardClaim 已删除:
--  新三榜按一级标签聚合领奖, 见 GetBoardReward/ConfirmBoardReward/CancelBoardRewardClaim)

-- 将排行榜更新请求放入队列（不立即处理）
-- force: 是否强制更新（true=强制更新，即使分数降低；false=初始化时使用，不覆盖已有分数）
function RankLogic.EnqueueRankUpdate(rank_type, uid, player_data, force)
    if not is_board_enabled(rank_type) then
        return ErrorCode.None -- 未注册榜(旧14榜)静默屏蔽, 上游调用点无需改动
    end
    local key = rank_type .. "_" .. uid
    -- 同玩家10秒窗口内多次上报先就地合并, 避免队列按key去重丢数据:
    -- SUM(摸金): 增量相加; MAX(竞速/古董): 保留更高值(否则低值后到会覆盖高值, 破坏取最高语义)
    local board_cfg = get_board_cfg(rank_type)
    local pending = rank_update_queue[key]
    if pending and board_cfg then
        if board_cfg.merge == RankDef.MergeType.SUM then
            player_data = table.copy(player_data)
            player_data.value = (player_data.value or 0) + (pending.player_data.value or 0)
        elseif board_cfg.merge == RankDef.MergeType.MAX then
            if (pending.player_data.value or 0) > (player_data.value or 0) then
                player_data = pending.player_data
            end
        end
    end
    rank_update_queue[key] = {
        rank_type = rank_type,
        uid = uid,
        player_data = player_data,
        force = force or false,
        enqueue_time = moon.time()
    }
    --moon.info(string.format("[RankLogic] EnqueueRankUpdate: rank_type=%d, uid=%d, queue_size=%d", rank_type, uid, table.size(rank_update_queue)))
    return ErrorCode.None
end

-- 批量处理更新队列
function RankLogic.ProcessRankUpdateQueue()
    if is_processing_queue then
        return
    end

    is_processing_queue = true

    local count = 0
    for key, update_req in pairs(rank_update_queue) do
        -- 直接更新内存数据（传递force参数）
        local ret = RankLogic.UpdatePlayerRankInternal(update_req.rank_type, update_req.uid, update_req.player_data, update_req.force)
        if ret == ErrorCode.None then
            rank_update_queue[key] = nil
            count = count + 1
        end
    end

    is_processing_queue = false

    if count > 0 then
        moon.info(string.format("[RankLogic] Processed %d rank updates from queue", count))
    end
end

-- 内部更新方法（不放入队列，直接更新）
-- force: true=强制更新（即使分数降低）, false=初始化模式（不覆盖已有非零分数）
function RankLogic.UpdatePlayerRankInternal(rank_type, uid, player_data, force)
    local rank_key = player_data.id or uid
    local rank
    if RankLogic.IsFlowRank(rank_type) then
        rank = RankLogic.AssignPlayerToFlowRank(rank_type, rank_key)
    else
        rank = rank_data[rank_type][1]
    end

    if not rank then
        return ErrorCode.ConfigError
    end

    local existing_data = rank.ps[rank_key]

    -- 新三榜: 按配置的合并方式处理
    -- MAX(竞速/古董): 取最高, 不涨只更新出战信息(同款多件古董取最高一件天然成立)
    -- SUM(摸金): 上报值为增量, 榜值=旧值+增量
    local board_cfg = get_board_cfg(rank_type)
    if board_cfg then
        if board_cfg.merge == RankDef.MergeType.SUM then
            if existing_data then
                player_data = table.copy(player_data)
                player_data.value = (existing_data.value or 0) + (player_data.value or 0)
            end
            if rank_type == 1501 then
                if (player_data.value or 0) <= 0 then
                    if existing_data then
                        rank.ps[rank_key] = nil
                        RankLogic.SortRank(rank)
                    end
                    return ErrorCode.None
                end
            end
            if player_data.ed and type(player_data.ed) == "table" then
                player_data.ed = table.copy(player_data.ed)
                player_data.ed.v = player_data.value
            end
        elseif existing_data and (player_data.value or 0) <= (existing_data.value or 0) then
            if player_data.name ~= nil then existing_data.name = player_data.name end
            if player_data.avatar ~= nil then existing_data.avatar = player_data.avatar end
            if player_data.af ~= nil then existing_data.af = player_data.af end
            if player_data.gn ~= nil then existing_data.gn = player_data.gn end
            if player_data.gid ~= nil then existing_data.gid = player_data.gid end
            if player_data.gbc ~= nil then existing_data.gbc = player_data.gbc end
            if player_data.gbf ~= nil then existing_data.gbf = player_data.gbf end
            if player_data.chr then existing_data.chr = player_data.chr end
            if player_data.chs then existing_data.chs = player_data.chs end
            if player_data.gho then existing_data.gho = player_data.gho end
            if player_data.ghs then existing_data.ghs = player_data.ghs end
            return ErrorCode.None
        end
        rank.ps[rank_key] = player_data
        player_data.ut = moon.time()
        RankLogic.SortRank(rank)
        return ErrorCode.None
    end

    rank.ps[rank_key] = player_data
    player_data.ut = moon.time()

    RankLogic.SortRank(rank)

    return ErrorCode.None
end

-- 启动队列处理器（定时批量处理）
function RankLogic.StartQueueProcessor()
    moon.info(string.format("[RankLogic] StartQueueProcessor: BATCH_PROCESS_INTERVAL=%ds", BATCH_PROCESS_INTERVAL))
    moon.async(function()
        while true do
            moon.sleep(BATCH_PROCESS_INTERVAL * 1000)
            if table.size(rank_update_queue) > 0 then
                -- 处理队列中的更新请求
                moon.info(string.format("[RankLogic] ProcessRankUpdateQueue triggered, queue_size=%d", table.size(rank_update_queue)))
                RankLogic.ProcessRankUpdateQueue()
            end
        end
    end)

    -- 启动玩家信息更新队列处理器
    moon.async(function()
        while true do
            moon.sleep(INFO_UPDATE_INTERVAL * 1000)
            RankLogic.ProcessPlayerInfoUpdateQueue()
        end
    end)
end

-- 加入玩家信息更新队列（延迟同步）
-- info: {name, avatar, avatar_frame, ...}
function RankLogic.EnqueuePlayerInfoUpdate(uid, info)
    if not uid or not info then
        return ErrorCode.ParamInvalid
    end

    -- 更新或创建队列条目
    local entry = player_info_update_queue[uid] or {
        uid = uid,
        update_time = moon.time(),
        info = {}
    }

    -- 合并更新信息（只更新非nil字段，允许0和空字符串）
    if info.name ~= nil then entry.info.name = info.name end
    if info.avatar ~= nil then entry.info.avatar = info.avatar end
    if info.avatar_frame ~= nil then entry.info.avatar_frame = info.avatar_frame end
    if info.guild_id ~= nil then entry.info.guild_id = info.guild_id end
    if info.guild_name ~= nil then entry.info.guild_name = info.guild_name end
    if info.guild_badge_char ~= nil then entry.info.guild_badge_char = info.guild_badge_char end
    if info.guild_badge_frame_id ~= nil then entry.info.guild_badge_frame_id = info.guild_badge_frame_id end

    -- 更新下次处理时间
    entry.update_time = moon.time()
    player_info_update_queue[uid] = entry

    moon.info(string.format("[RankLogic] EnqueuePlayerInfoUpdate: uid=%d, info=%s", uid, json.encode(info)))
    return ErrorCode.None
end

-- 处理玩家信息更新队列
function RankLogic.ProcessPlayerInfoUpdateQueue()
    if is_processing_info_queue then
        return
    end

    -- 立即设置处理标志，防止并发
    is_processing_info_queue = true

    local now = moon.time()
    local tasks_to_process = {}

    -- 收集已到延迟时间的更新任务
    for uid, entry in pairs(player_info_update_queue) do
        if now - entry.update_time >= INFO_UPDATE_DELAY then
            table.insert(tasks_to_process, entry)
        end
    end

    if #tasks_to_process == 0 then
        is_processing_info_queue = false
        return
    end

    moon.info(string.format("[RankLogic] Processing %d player info updates", #tasks_to_process))

    -- 分批处理
    for i = 1, #tasks_to_process, INFO_UPDATE_BATCH_SIZE do
        local batch_end = math.min(i + INFO_UPDATE_BATCH_SIZE - 1, #tasks_to_process)

        for j = i, batch_end do
            local entry = tasks_to_process[j]
            RankLogic.UpdatePlayerInfoInternal(entry.uid, entry.info)
            player_info_update_queue[entry.uid] = nil
        end

        -- 批次间隔
        if batch_end < #tasks_to_process then
            moon.sleep(100)
        end
    end

    is_processing_info_queue = false

    moon.info(string.format("[RankLogic] Player info updates completed"))
end

-- 内部：更新玩家信息（不影响排名）
function RankLogic.UpdatePlayerInfoInternal(uid, info)
    -- 遍历所有排行榜类型，更新玩家信息
    for rank_type, ranks in pairs(rank_data) do
        for _, rank in ipairs(ranks) do
            if rank.ps[uid] then
                local player_data = rank.ps[uid]
                local updated = false
                
                if info.name ~= nil then
                    player_data.name = info.name
                    updated = true
                end
                if info.avatar ~= nil then
                    player_data.avatar = info.avatar
                    updated = true
                end
                if info.avatar_frame ~= nil then
                    player_data.af = info.avatar_frame
                    updated = true
                end
                if info.guild_id ~= nil then
                    player_data.gid = info.guild_id
                    updated = true
                end
                if info.guild_name ~= nil then
                    player_data.gn = info.guild_name
                    updated = true
                end
                if info.guild_badge_char ~= nil then
                    player_data.gbc = info.guild_badge_char
                    updated = true
                end
                if info.guild_badge_frame_id ~= nil then
                    player_data.gbf = info.guild_badge_frame_id
                    updated = true
                end

                if updated then
                    moon.info(string.format("[RankLogic] Updated player info: uid=%d, rank_type=%d, info=%s",
                        uid, rank_type, json.encode(info)))
                end
            end
        end
    end
end

-- 立即更新玩家信息（用于特殊场景）
function RankLogic.UpdatePlayerInfoImmediately(uid, info)
    return RankLogic.UpdatePlayerInfoInternal(uid, info)
end

-- 清空指定榜实例(内存+Redis, 榜/奖励快照全部重置) 测试环境用
function RankLogic.ClearBoard(rank_type)
    if not get_board_cfg(rank_type) then
        return ErrorCode.ConfigError
    end
    -- 重建空榜(置nil会导致后续上报AssignPlayerToFlowRank拿不到榜)
    local fresh = RankDef.newRankData()
    fresh.rid = 1
    fresh.rt = rank_type
    fresh.flow = true
    fresh.ct = moon.time()
    fresh.lrt = moon.time()
    rank_data[rank_type] = { fresh }
    rank_reward_data[rank_type] = nil
    claiming_rewards = {} -- 顺带清领取标记
    local addr_db = moon.queryservice("db_server")
    if addr_db and addr_db ~= 0 then
        pcall(redis_call, addr_db, "del", string.format("rank:%d", rank_type))
        pcall(redis_call, addr_db, "del", string.format("rank_reward:%d", rank_type))
    end
    moon.info(string.format("[RankLogic] ClearBoard: rank_type=%d", rank_type))
    return ErrorCode.None
end

--=============================== 新三榜: 聚合领奖与历史查询 ===============================

local function make_board_claim_key(category, uid, window)
    return "cat_" .. category .. "_" .. tostring(window or 0) .. "_" .. uid
end

-- 检查同 category+uid 是否存在未超时的冲突领奖锁:
-- 旧客户端(window=nil)覆盖全窗口, 与所有子窗口锁互斥;
-- 新客户端(具体窗口)仅与自身窗口锁及旧客户端全窗口锁(window=0)互斥, 不同子窗口(WEEKLY/SEASON)间仍可并行
local function has_conflicting_board_claim(category, uid, window, now)
    local function is_pending(key)
        local pending_time = claiming_rewards[key]
        return pending_time ~= nil and (now - pending_time) < CLAIM_PENDING_TIMEOUT
    end

    if is_pending(make_board_claim_key(category, uid, window)) then
        return true
    end

    if not window then
        for _, w in pairs(RankDef.WindowType) do
            if is_pending(make_board_claim_key(category, uid, w)) then
                return true
            end
        end
    else
        if is_pending(make_board_claim_key(category, uid, nil)) then
            return true
        end
    end
    return false
end

-- 按一级标签聚合领奖(两段式第一段: 预取)
-- 遍历该标签下全部子榜的全部期快照, 取该玩家最优名次(名次值最小), 按该名次匹配奖励档位;
-- 同标签下多子榜都上榜只发最高档一次, 三个标签各领一次互不占用
-- 返回: code, reward({[item_id]=count}), best_info{rank, rank_type, period}
function RankLogic.GetBoardReward(category, uid, window)
    if not category or category <= 0 then
        return ErrorCode.ParamInvalid
    end

    -- 上一次领取请求仍在进行中(且未超时), 拒绝重复领取(兼容旧客户端 window=nil 与新客户端 window=1/2 互斥)
    local now = moon.time()
    local claim_key = make_board_claim_key(category, uid, window)
    if has_conflicting_board_claim(category, uid, window, now) then
        return ErrorCode.RankRewardClaiming
    end

    -- 找最优名次
    local best = nil -- {rank_type, period, sub_rank_id, player_data}
    local boards = GameCfg.RankBoard
    if boards then
        for rank_type, cfg in pairs(boards) do
            if cfg.category == category and (not window or cfg.window == window) then
                for period, rd in pairs(rank_reward_data[rank_type] or {}) do
                    if rd and rd.sr then
                        for _, sub_rank in pairs(rd.sr) do
                            local pd = sub_rank.ps[uid]
                            -- 已领取(claimed标记)的条目不再参与聚合, 防重复领奖
                            if pd and pd.rank and pd.rank > 0 and not pd.claimed then
                                if not best or pd.rank < best.player_data.rank then
                                    best = {
                                        rank_type = rank_type,
                                        period = period,
                                        sub_rank_id = sub_rank.rid or 0,
                                        player_data = pd,
                                    }
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    if not best then
        return ErrorCode.RankRewardNotExist -- 未上榜或已领取(claimed标记)
    end

    -- 按最优名次匹配奖励档位(全局统一区间模板; 斗灵台独立映射至奖励池6..10)
    local reward_id = RankLogic.GetBoardRewardIdByRank(best.player_data.rank)
    if not reward_id then
        return ErrorCode.RankRewardNotExist
    end
    if category == RankDef.Category.GHOST_ARENA then
        reward_id = reward_id + 5
    elseif category == RankDef.Category.GUILD_BOSS then
        reward_id = reward_id + 10
    elseif category == RankDef.Category.PVPVE_BOOTY
        or category == RankDef.Category.PVPVE_KILL
        or category == RankDef.Category.PVPVE_GRADE then
        local best_board = best.rank_type and GameCfg.RankBoard and GameCfg.RankBoard[best.rank_type]
        if window == RankDef.WindowType.SEASON or (not window and best_board and best_board.window == RankDef.WindowType.SEASON) then
            reward_id = reward_id + 20
        else
            reward_id = reward_id + 15
        end
    end
    local reward_pool_cfg = GameCfg.RankingListRewardPool[reward_id]
    if not reward_pool_cfg then
        return ErrorCode.RankRewardNotExist
    end

    -- 只打领取标记, 不移除快照; 待游戏侧入包成功后由 ConfirmBoardReward 确认移除
    claiming_rewards[claim_key] = now

    local best_info = {
        rank = best.player_data.rank,
        rank_type = best.rank_type,
        period = best.period,
        sub_rank_id = best.sub_rank_id,
    }
    return ErrorCode.None, reward_pool_cfg.reward, best_info
end

-- 确认领取(两段式第二段): 从该标签下全部子榜全部期快照移除玩家并落库
function RankLogic.ConfirmBoardReward(category, uid, window)
    claiming_rewards[make_board_claim_key(category, uid, window)] = nil

    local boards = GameCfg.RankBoard
    if boards then
        for rank_type, cfg in pairs(boards) do
            if cfg.category == category and (not window or cfg.window == window) and rank_reward_data[rank_type] then
                local changed = false
                for _, rd in pairs(rank_reward_data[rank_type]) do
                    if rd and rd.sr then
                        for _, sub_rank in pairs(rd.sr) do
                            local pd = sub_rank.ps[uid]
                            -- 领取改为打claimed标记而非删除: 保留上期名次供客户端展示"已领取"状态
                            -- (防重复领奖由GetBoardReward聚合时过滤claimed条目保证)
                            if pd and not pd.claimed then
                                pd.claimed = true
                                changed = true
                            end
                        end
                    end
                end
                if changed then
                    -- [2026-12 修复]保存失败只记日志继续下一个榜: 打标已在内存生效(防重立即有效),
                    -- 保存失败仅影响重启后的Redis状态; 曾因encode抛错在此中断, 后面的子榜全部漏打标→可重复领奖
                    local save_err = RankLogic.SaveRankRewardToRedis(rank_type)
                    if save_err ~= ErrorCode.None then
                        moon.error(string.format("[RankLogic] ConfirmBoardReward save failed: rank_type=%d uid=%s err=%d (claimed标记已在内存生效)",
                            rank_type, tostring(uid), save_err))
                    end
                end
            end
        end
    end
    return ErrorCode.None
end

-- 取消领取(两段式回滚): 清除领取标记允许重试
function RankLogic.CancelBoardRewardClaim(category, uid, window)
    claiming_rewards[make_board_claim_key(category, uid, window)] = nil
    return ErrorCode.None
end

-- 查询上期锁榜排名(领奖弹窗展示"上周排名"): 返回该标签下各子榜最新一期快照中玩家的名次
-- 已领取的条目带claimed=true(客户端展示"已领取"灰态), 未上榜才返回空列表
function RankLogic.GetBoardHistory(category, uid)
    if not category or category <= 0 then
        return ErrorCode.ParamInvalid
    end

    local result = {}
    local boards = GameCfg.RankBoard
    if boards then
        for rank_type, cfg in pairs(boards) do
            if cfg.category == category then
                local periods = rank_reward_data[rank_type]
                if periods then
                    -- 取最新一期
                    local latest_period, latest = nil, nil
                    for period, rd in pairs(periods) do
                        if not latest_period or period > latest_period then
                            latest_period, latest = period, rd
                        end
                    end
                    if latest and latest.sr then
                        for _, sub_rank in pairs(latest.sr) do
                            local pd = sub_rank.ps[uid]
                            if pd then
                                table.insert(result, {
                                    rank_type = rank_type,
                                    sub_id = cfg.sub_id,
                                    window = cfg.window,
                                    sub_rank_id = sub_rank.rid or 0,
                                    rank = pd.rank or 0,
                                    value = pd.value or 0,
                                    period = latest_period or 0,
                                    claimed = pd.claimed or false,
                                })
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(result, function(a, b)
        return a.rank_type < b.rank_type
    end)
    return ErrorCode.None, result
end

return RankLogic
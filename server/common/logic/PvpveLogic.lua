-- PVPVE 搜打撤纯逻辑模块（无副作用，供 Game/Mgr 服务与离线单测共同复用）
-- 章节ID分段: 5001~6000 (GameMode = 6, 避开宗门讨伐占用的 4001~5000 / GameMode = 5)
-- DS MatchID分段: 100000001..2000000000 (int32 安全区间，避开主城 1..10000 与 PVE Room 10001..99999999)

local PvpveLogic = {}

PvpveLogic.CHAPTER_ID = 5001
PvpveLogic.GAME_MODE_ID = 6
PvpveLogic.DS_ID_MIN = 100000001
PvpveLogic.DS_ID_MAX = 2000000000

-- 0价异常商城道具兜底表（飞剑 500027 及部分未填 sell_value 的局内消耗符/灯）
PvpveLogic.FALLBACK_ENTRY_VALUE = {
    [500027] = { value = 8000000, quality = 5 }, -- 飞剑按金品 800万 估值
    [40006]  = { value = 50000,   quality = 2 }, -- 五雷符
    [40506]  = { value = 50000,   quality = 2 }, -- 五雷符(变体)
    [40020]  = { value = 50000,   quality = 2 }, -- 保鲜膜
    [40520]  = { value = 50000,   quality = 2 }, -- 保鲜膜(变体)
    [40025]  = { value = 80000,   quality = 3 }, -- 七星灯
    [40525]  = { value = 80000,   quality = 3 }, -- 七星灯(变体)
}

-- 规则配置（优先通过 LoadFromGameCfg 从 GameChapter / CommonConfig / SafeBoxExpansion 动态加载；此处仅作离线单测默认兜底）
PvpveLogic.RULE_CFG = {
    ["5001_1"] = {
        mode_id = "5001_1",
        chapter = 5001,
        difficulty = 1,
        entry_fee = 1000000,        -- 100万灵币/人
        player_lv_exp = 24061,      -- 首测Lv.30（正式35445/Lv.40）
        equip_val_min = 0,
        equip_val_max = 0,
        equip_min_quality = 2,      -- type2>=2 (白，仅允许白/蓝/紫)
        equip_max_quality = 4,      -- type2<=4 (紫)
        bag_val_min = 0,
        bag_val_max = 0,
        bag_max_quality = 7,        -- 道具栏不卡品质
        min_durability_pct = 0,     -- 0=无需满耐久，但强制禁止 0 耐久入场
        score_mult = 1.0,
        kill_rank_weight = 1.0,
        heaven_soft_cap = 35,       -- 天阶及以上普通场单局加分软封顶 +35（不倒扣，鼓励冲榜去高级场 1.4x）
        booty_t1 = 3000000,
        booty_t2 = 6000000,
        newbie_enabled = true,
        newbie_max_matches = 5,     -- PVPVE 对局 <5 局即进新手保护软池（不受共用总段位分影响）
        gear_soft_split = 0,
        reborn_count = 2,
    },
    ["5001_2"] = {
        mode_id = "5001_2",
        chapter = 5001,
        difficulty = 2,
        entry_fee = 5000000,        -- 500万灵币/人
        player_lv_exp = 108323,     -- Lv.70
        equip_val_min = 0,
        equip_val_max = 0,          -- 0=上限不限
        equip_min_quality = 5,      -- type2>=5 (金，仅允许金/红/粉)
        equip_max_quality = 7,      -- type2<=7 (粉)
        bag_val_min = 0,
        bag_val_max = 0,            -- 0=上限不限
        bag_max_quality = 7,
        min_durability_pct = 0,     -- 0=无需满耐久，但强制禁止 0 耐久入场
        score_mult = 1.4,
        kill_rank_weight = 1.5,
        heaven_soft_cap = 0,
        booty_t1 = 15000000,
        booty_t2 = 30000000,
        newbie_enabled = false,
        newbie_max_matches = 0,
        gear_soft_split = 50000000, -- 高级场前15s战备软分层：5000万
        reborn_count = 1,
    },
}

-- 乾坤匣默认档位兜底（与 SafeBoxExpansion.xlsx 完全一致：10 / 25 / 45 斤）
PvpveLogic.SAFEBOX_TIERS_DEFAULT = {
    [0] = { id = 1, tier = 0, tier_name = "基础乾坤匣", max_weight = 100000, unlock_type = 0, duration_days = 0,  cost = {},          icon_id = 1120001 },
    [1] = { id = 2, tier = 1, tier_name = "典藏乾坤匣", max_weight = 250000, unlock_type = 1, duration_days = 30, cost = { [2] = 300 }, icon_id = 1120002 },
    [2] = { id = 3, tier = 2, tier_name = "镇魂乾坤匣", max_weight = 450000, unlock_type = 2, duration_days = 90, cost = { [2] = 680 }, icon_id = 1120003 },
}

-- 开放窗口：每日 19:00~23:00，22:50 停止新入池，22:53 优雅结束队列（可由 CommonConfig 覆盖）
PvpveLogic.OPEN_HOUR = 19
PvpveLogic.CLOSE_HOUR = 23
PvpveLogic.STOP_ENQUEUE_MIN = 22 * 60 + 50
PvpveLogic.GRACE_CLOSE_MIN = 22 * 60 + 53

local _loaded_from_cfg = false
PvpveLogic.SAFEBOX_TIERS = PvpveLogic.SAFEBOX_TIERS_DEFAULT

-- 从 CommonConfig / GameChapter / SafeBoxExpansion 动态同步配置（单一数据源）
function PvpveLogic.LoadFromGameCfg(game_cfg)
    if not game_cfg then return false end
    local cc_by_name = {}
    for _, row in pairs(game_cfg.CommonConfig or {}) do
        if row and row.name then
            cc_by_name[row.name] = row
        end
    end
    local function cc_val(name, default_val)
        local r = cc_by_name[name]
        if r and r.value ~= nil then return tonumber(r.value) or default_val end
        return default_val
    end

    PvpveLogic.OPEN_HOUR = cc_val("PVPVE_OpenHour", PvpveLogic.OPEN_HOUR)
    PvpveLogic.CLOSE_HOUR = cc_val("PVPVE_CloseHour", PvpveLogic.CLOSE_HOUR)
    PvpveLogic.STOP_ENQUEUE_MIN = cc_val("PVPVE_StopEnqueueMin", PvpveLogic.STOP_ENQUEUE_MIN)
    PvpveLogic.GRACE_CLOSE_MIN = cc_val("PVPVE_GraceCloseMin", PvpveLogic.GRACE_CLOSE_MIN)

    -- 读取 0 价异常道具兜底估值与品质
    local fb_val_row = cc_by_name["PVPVE_FallbackEntryValue"]
    local fb_qual_row = cc_by_name["PVPVE_FallbackEntryQuality"]
    if fb_val_row and type(fb_val_row.items) == "table" then
        local qmap = (fb_qual_row and type(fb_qual_row.items) == "table") and fb_qual_row.items or {}
        for item_id, val in pairs(fb_val_row.items) do
            PvpveLogic.FALLBACK_ENTRY_VALUE[item_id] = {
                value = tonumber(val) or 0,
                quality = tonumber(qmap[item_id]) or (PvpveLogic.FALLBACK_ENTRY_VALUE[item_id] and PvpveLogic.FALLBACK_ENTRY_VALUE[item_id].quality) or 0,
            }
        end
    end

    local min_dur = cc_val("PVPVE_MinDurabilityPct", 0)
    local newbie_max = cc_val("PVPVE_NewbieMaxMatches", 5)
    local adv_split = cc_val("PVPVE_AdvGearSoftSplit", 50000000)

    -- 从 GameChapter 同步门票、等级限制
    for _, row in pairs(game_cfg.GameChapter or {}) do
        if row and row.chapterid == PvpveLogic.CHAPTER_ID and (row.difficulty == 1 or row.difficulty == 2) then
            local key = string.format("%d_%d", PvpveLogic.CHAPTER_ID, row.difficulty)
            local cfg = PvpveLogic.RULE_CFG[key]
            if cfg then
                if type(row.cost) == "table" and row.cost[1] then
                    cfg.entry_fee = tonumber(row.cost[1]) or cfg.entry_fee
                end
                if row.playerlvlimits ~= nil then
                    cfg.player_lv_exp = tonumber(row.playerlvlimits) or cfg.player_lv_exp
                end
            end
        end
    end

    for diff = 1, 2 do
        local key = string.format("%d_%d", PvpveLogic.CHAPTER_ID, diff)
        local cfg = PvpveLogic.RULE_CFG[key]
        if cfg then
            cfg.equip_val_min = cc_val("PVPVE_EquipValMin_" .. diff, cfg.equip_val_min)
            cfg.equip_val_max = cc_val("PVPVE_EquipValMax_" .. diff, cfg.equip_val_max)
            cfg.equip_min_quality = cc_val("PVPVE_EquipMinQuality_" .. diff, cfg.equip_min_quality)
            cfg.equip_max_quality = cc_val("PVPVE_EquipMaxQuality_" .. diff, cfg.equip_max_quality)
            cfg.bag_val_min = cc_val("PVPVE_BagValMin_" .. diff, cfg.bag_val_min)
            cfg.bag_val_max = cc_val("PVPVE_BagValMax_" .. diff, cfg.bag_val_max)
            cfg.bag_max_quality = cc_val("PVPVE_BagMaxQuality_" .. diff, cfg.bag_max_quality)
            cfg.min_durability_pct = min_dur
            cfg.score_mult = cc_val("PVPVE_ScoreMultPct_" .. diff, math.floor(cfg.score_mult * 100 + 0.5)) / 100.0
            cfg.booty_t1 = cc_val("PVPVE_BootyT1_" .. diff, cfg.booty_t1)
            cfg.booty_t2 = cc_val("PVPVE_BootyT2_" .. diff, cfg.booty_t2)
            cfg.reborn_count = cc_val("PVPVE_RebornCount_" .. diff, cfg.reborn_count)
            if diff == 1 then
                cfg.heaven_soft_cap = cc_val("PVPVE_HeavenSoftCap_1", cfg.heaven_soft_cap)
                cfg.newbie_max_matches = newbie_max
            else
                cfg.gear_soft_split = adv_split
            end
        end
    end

    -- 从 SafeBoxExpansion 同步 3 档负重/解锁/定价（表 id=1/2/3 映射 tier=0/1/2）
    if game_cfg.SafeBoxExpansion and next(game_cfg.SafeBoxExpansion) ~= nil then
        local loaded = {}
        for _, row in pairs(game_cfg.SafeBoxExpansion) do
            if row and row.id then
                local tier = (tonumber(row.id) or 1) - 1
                loaded[tier] = {
                    id = row.id,
                    tier = tier,
                    tier_name = row.tier_name or "",
                    max_weight = tonumber(row.max_weight) or 100000,
                    unlock_type = tonumber(row.unlock_type) or 0,
                    duration_days = tonumber(row.duration_days) or 0,
                    cost = type(row.cost) == "table" and row.cost or {},
                    icon_id = tonumber(row.icon_id) or 1120001,
                }
            end
        end
        if loaded[0] then
            PvpveLogic.SAFEBOX_TIERS = loaded
        end
    end

    _loaded_from_cfg = true
    return true
end

function PvpveLogic.GetSafeBoxTierCfg(tier)
    local t = math.tointeger(tier) or 0
    return (PvpveLogic.SAFEBOX_TIERS and PvpveLogic.SAFEBOX_TIERS[t])
        or (PvpveLogic.SAFEBOX_TIERS and PvpveLogic.SAFEBOX_TIERS[0])
        or PvpveLogic.SAFEBOX_TIERS_DEFAULT[0]
end

-- 统一主段位大阶起始分与失败基础扣分（取消入场扣分，成功撤离永不倒扣；对齐 RankLevel.lua）
PvpveLogic.GRADE_TIERS = {
    { rank = 1, min_score = 0,     fail_base = 0   }, -- 黄阶
    { rank = 2, min_score = 3700,  fail_base = -10 }, -- 玄阶
    { rank = 3, min_score = 7300,  fail_base = -18 }, -- 地阶
    { rank = 4, min_score = 11800, fail_base = -25 }, -- 天阶
    { rank = 5, min_score = 16300, fail_base = -32 }, -- 洪荒阶
    { rank = 6, min_score = 21700, fail_base = -40 }, -- 宇宙阶
}

function PvpveLogic.GetRuleCfg(chapter, difficulty)
    if not chapter or not difficulty then
        return nil
    end
    local key = string.format("%d_%d", math.tointeger(chapter) or 0, math.tointeger(difficulty) or 0)
    return PvpveLogic.RULE_CFG[key]
end

function PvpveLogic.IsPvpveDsId(dsid)
    local id = tonumber(dsid) or 0
    return id >= PvpveLogic.DS_ID_MIN and id <= PvpveLogic.DS_ID_MAX
end

-- 判断当前时间（北京时间本地时间表或 unix 秒）是否处于开放窗口
-- 返回: is_open, allow_enqueue, allow_grace, next_open_ts, stop_match_ts
function PvpveLogic.IsInOpenWindow(now_ts, ignore_window)
    -- Explicit UTC+8 (Beijing time) regardless of host OS timezone
    local utc8_ts = (now_ts or os.time()) + 8 * 3600
    local t = os.date("!*t", utc8_ts)
    local cur_min = t.hour * 60 + t.min
    local day_start = utc8_ts - (t.hour * 3600 + t.min * 60 + t.sec) - 8 * 3600
    local open_min = PvpveLogic.OPEN_HOUR * 60
    local close_min = PvpveLogic.CLOSE_HOUR * 60
    local stop_match_ts = day_start + PvpveLogic.STOP_ENQUEUE_MIN * 60
    local next_open_ts = (cur_min < open_min) and (day_start + open_min * 60) or (day_start + (24 * 60 + open_min) * 60)

    if ignore_window then
        return true, true, true, day_start + open_min * 60, stop_match_ts
    end

    local is_open = (cur_min >= open_min and cur_min < close_min)
    local allow_enqueue = (cur_min >= open_min and cur_min < PvpveLogic.STOP_ENQUEUE_MIN)
    local allow_grace = (cur_min >= open_min and cur_min < PvpveLogic.GRACE_CLOSE_MIN)
    return is_open, allow_enqueue, allow_grace, next_open_ts, stop_match_ts
end

local function read_sell_value(cfg)
    if not cfg then return 0 end
    if cfg.pvp_entry_value and cfg.pvp_entry_value > 0 then
        return cfg.pvp_entry_value
    end
    if type(cfg.sell_value) == "table" then
        return cfg.sell_value[1] or 0
    elseif type(cfg.sell_value) == "number" then
        return cfg.sell_value
    end
    return 0
end

-- 单件物品估值与耐久检测（现行规则：纯品质分池 + 严禁 0 耐久入场，不卡战备价值与 50% 耐久）
function PvpveLogic.CalcItemEntryValue(item_data, item_cfg, uniq_cfg, is_equipped)
    local common = (item_data and rawget(item_data, "common_info")) or item_data or {}
    local config_id = rawget(common, "config_id") or 0
    local count = rawget(common, "item_count") or 1
    if count <= 0 then count = 1 end

    local cfg = uniq_cfg or item_cfg
    local quality = (cfg and cfg.type2) or 0
    local base_val = read_sell_value(cfg)

    -- 0价商城道具兜底（如飞剑 500027）
    local fb = PvpveLogic.FALLBACK_ENTRY_VALUE[config_id]
    if base_val <= 0 and fb then
        base_val = fb.value
        if quality <= 0 then quality = fb.quality end
    end

    local special = item_data and item_data.special_info or nil
    local max_dur = (uniq_cfg and uniq_cfg.durability) or (item_cfg and item_cfg.Durability) or 0
    local cur_dur = max_dur
    local dur_pct = 100

    if special then
        if special.durab_item and special.durab_item.cur_durability ~= nil then
            cur_dur = special.durab_item.cur_durability
        elseif special.diagrams_item and special.diagrams_item.cur_durability ~= nil then
            cur_dur = special.diagrams_item.cur_durability
        elseif special.magic_item and special.magic_item.cur_durability ~= nil then
            cur_dur = special.magic_item.cur_durability
        elseif special.space_ring and special.space_ring.cur_durability ~= nil then
            cur_dur = special.space_ring.cur_durability
        elseif special.ghost_relic and special.ghost_relic.cur_durability ~= nil then
            cur_dur = special.ghost_relic.cur_durability
        end
    end

    if max_dur > 0 then
        if cur_dur < 0 then cur_dur = 0 end
        if cur_dur > max_dur then cur_dur = max_dur end
        dur_pct = (cur_dur / max_dur) * 100.0
    end

    local is_damaged = (max_dur > 0 and cur_dur < max_dur)
    local is_zero_dur = (max_dur > 0 and cur_dur <= 0)

    if is_equipped then
        return base_val * count, quality, dur_pct, false, is_damaged, is_zero_dur
    end

    -- 道具栏耐久法宝（DurabItem）按剩余耐久百分比折算价值
    local is_durab = (special and special.durab_item ~= nil) or (item_cfg and (item_cfg.Durability or 0) > 0)
    if is_durab and max_dur > 0 then
        local scaled = math.floor(base_val * (cur_dur / max_dur))
        return scaled * count, quality, dur_pct, true, is_damaged, is_zero_dur
    end

    return base_val * count, quality, dur_pct, false, is_damaged, is_zero_dur
end

-- 双栏独立战备校验
-- 返回: ok, err_key, err_msg, equip_val, bag_val
function PvpveLogic.ValidateLoadout(equip_items, bag_items, rule_cfg, game_cfg)
    local item_tbl = (game_cfg and game_cfg.Item) or {}
    local uniq_tbl = (game_cfg and game_cfg.UniqueItem) or {}

    local min_q = rule_cfg.equip_min_quality or 2
    local max_q = rule_cfg.equip_max_quality or 7
    local min_dur_pct = rule_cfg.min_durability_pct or 0
    local equip_count = 0
    local equip_val = 0
    for _, item_data in pairs(equip_items or {}) do
        local cinfo = rawget(item_data, "common_info")
        local cid = (cinfo and rawget(cinfo, "config_id")) or rawget(item_data, "config_id") or 0
        if cid > 0 then
            equip_count = equip_count + 1
            local val, quality, dur_pct, _, is_damaged, is_zero_dur = PvpveLogic.CalcItemEntryValue(item_data, item_tbl[cid], uniq_tbl[cid], true)
            if quality < min_q or quality > max_q then
                local tip = (min_q == 2 and max_q == 4)
                    and "普通场仅允许穿戴白/蓝/紫品质装备"
                    or ((min_q == 5 and max_q == 7)
                        and "高级场仅允许穿戴金/红/粉品质装备"
                        or string.format("穿戴装备品质不符合要求(%d不在%d~%d内)", quality, min_q, max_q))
                return false, "PvpveEquipQualityInvalid", tip, equip_val, 0
            end
            if is_zero_dur then
                return false, "PvpveEquipDurabilityLow", "穿戴装备耐久已耗尽，请先维修后再准备入场", equip_val, 0
            end
            if min_dur_pct >= 100 and is_damaged then
                return false, "PvpveEquipDurabilityLow", "穿戴装备耐久未满，请先维修后再准备入场", equip_val, 0
            elseif min_dur_pct > 0 and dur_pct < min_dur_pct then
                return false, "PvpveEquipDurabilityLow", string.format("穿戴装备耐久低于%d%%(当前%.0f%%)", min_dur_pct, dur_pct), equip_val, 0
            end
            equip_val = equip_val + val
        end
    end

    if equip_count == 0 then
        local tip = (min_q == 5) and "高级场请先穿戴金/红/粉品质装备" or "请先穿戴符合场次品质要求的装备"
        return false, "PvpveEquipQualityInvalid", tip, equip_val, 0
    end

    if (rule_cfg.equip_val_min or 0) > 0 and equip_val < rule_cfg.equip_val_min then
        return false, "PvpveEquipValueInvalid", "穿戴装备总价值不足门槛", equip_val, 0
    end
    if (rule_cfg.equip_val_max or 0) > 0 and equip_val > rule_cfg.equip_val_max then
        return false, "PvpveEquipValueInvalid", "穿戴装备总价值超出上限", equip_val, 0
    end

    local bag_val = 0
    for _, item_data in pairs(bag_items or {}) do
        local cinfo = rawget(item_data, "common_info")
        local cid = (cinfo and rawget(cinfo, "config_id")) or rawget(item_data, "config_id") or 0
        if cid > 0 then
            local val, quality = PvpveLogic.CalcItemEntryValue(item_data, item_tbl[cid], uniq_tbl[cid], false)
            if quality > (rule_cfg.bag_max_quality or 7) then
                return false, "PvpveBagQualityInvalid", string.format("道具栏物品品质超出上限(%d>%d)", quality, rule_cfg.bag_max_quality), equip_val, bag_val
            end
            bag_val = bag_val + val
        end
    end

    if (rule_cfg.bag_val_min or 0) > 0 and bag_val < rule_cfg.bag_val_min then
        return false, "PvpveBagValueInvalid", "道具栏总价值不足门槛", equip_val, bag_val
    end
    if (rule_cfg.bag_val_max or 0) > 0 and bag_val > rule_cfg.bag_val_max then
        return false, "PvpveBagValueInvalid", "道具栏总价值超出上限", equip_val, bag_val
    end

    return true, "None", "", equip_val, bag_val
end

-- 防炸鱼小队 MMR: 0.65 * max + 0.35 * avg
function PvpveLogic.CalcSquadMMR(scores)
    if not scores or #scores == 0 then return 0 end
    local mx, sum = -math.huge, 0
    for _, s in ipairs(scores) do
        local v = tonumber(s) or 0
        if v > mx then mx = v end
        sum = sum + v
    end
    local avg = sum / #scores
    return math.floor(0.65 * mx + 0.35 * avg + 0.5)
end

-- 5种票据分类
function PvpveLogic.ClassifyTicketKind(size, allow_fill)
    if size >= 3 then return "Full3" end
    if size == 2 then return allow_fill and "Fill2" or "Solo2" end
    return allow_fill and "Fill1" or "Solo1"
end

function PvpveLogic.GetGradeTierByScore(score)
    local s = tonumber(score) or 0
    local best = PvpveLogic.GRADE_TIERS[1]
    for _, tier in ipairs(PvpveLogic.GRADE_TIERS) do
        if s >= tier.min_score then
            best = tier
        end
    end
    return best
end

-- 计算两支票据之间是否存在反 PY 碰撞（好友 / 同宗门 / 近3局同局 / 同IP）
function PvpveLogic.CheckPairAntiPY(t1, t2)
    local reasons = {}
    local p1_list = t1.players or {}
    local p2_list = t2.players or {}
    for _, a in ipairs(p1_list) do
        for _, b in ipairs(p2_list) do
            if a.uid ~= b.uid then
                if a.friend_set and a.friend_set[b.uid] then
                    reasons.friend = true
                end
                if a.guild_id and a.guild_id > 0 and a.guild_id == b.guild_id then
                    reasons.guild = true
                end
                if a.recent_set and a.recent_set[b.uid] then
                    reasons.recent = true
                end
                if a.ip and a.ip ~= "" and a.ip == b.ip then
                    reasons.ip = true
                end
            end
        end
    end
    local hit = (reasons.friend or reasons.guild or reasons.recent or reasons.ip) and true or false
    return hit, reasons
end

-- 判断组合出来的所有逻辑小队之间两两反 PY 约束
function PvpveLogic.CheckAllPairsAntiPY(squads, strict_anti_py)
    local audit_hits = {}
    for i = 1, #squads do
        for j = i + 1, #squads do
            for _, t1 in ipairs(squads[i].tickets) do
                for _, t2 in ipairs(squads[j].tickets) do
                    local hit, reasons = PvpveLogic.CheckPairAntiPY(t1, t2)
                    if hit then
                        if strict_anti_py then
                            return false, {}
                        end
                        table.insert(audit_hits, { t1 = t1.id, t2 = t2.id, reasons = reasons })
                    end
                end
            end
        end
    end
    return true, audit_hits
end

function PvpveLogic.CalcMatchCost(anchor, cand, anti_py_hit)
    local mmr_term = math.abs((anchor.mmr or 0) - (cand.mmr or 0)) / 1000.0
    local gear_term = 0.6 * math.abs((anchor.gear or 0) - (cand.gear or 0)) / 20000000.0
    local size_term = 0.4 * math.abs((anchor.size or 1) - (cand.size or 1))
    local py_pen = anti_py_hit and 100.0 or 0.0
    return mmr_term + gear_term + size_term + py_pen
end

-- 原子拼槽核心算法（v3.7 定版）
-- 返回: squads (array of { tickets = {...}, size = n, is_partial = bool, is_solo_entry = bool }) | nil, total_players, audit_hits
function PvpveLogic.TryFormOneMatch(tickets, used, anchor, now_ts, pool_mode)
    if used[anchor.id] then
        return nil, 0, nil
    end
    local wait_sec = math.max(0, now_ts - (anchor.enqueue_ts or now_ts))
    local mmr_win = (wait_sec < 15) and 400
        or (wait_sec < 35) and 900
        or (wait_sec < 60) and 1800
        or math.huge
    -- 生产环境按标准 6 -> 5 -> 4 -> 3 队降档；测试服(TEST_MODE 或 PVPVE_ALLOW_2P_TEST)放宽至 2 队（>=2 人，最长 120s 兜底）
    local serverconf_ok, serverconf_tbl = pcall(require, "serverconf")
    local allow_2p_test = serverconf_ok and type(serverconf_tbl) == "table"
        and (serverconf_tbl.PVPVE_ALLOW_2P_TEST == true
            or (serverconf_tbl.TEST_MODE == true and serverconf_tbl.PVPVE_ALLOW_2P_TEST ~= false))
    local target_teams = (allow_2p_test and wait_sec >= 90) and 2
        or (wait_sec >= 80) and 3
        or (wait_sec >= 60) and 4
        or (wait_sec >= 30) and 5
        or 6
    local min_players = (target_teams == 6) and 12
        or (target_teams == 5) and 10
        or (target_teams == 4) and 8
        or (target_teams == 3) and 6
        or 2
    local strict_newbie = (pool_mode == "5001_1") and (anchor.is_newbie_pool == true) and (wait_sec <= 60)
    local strict_anti_py = (wait_sec < 60)
    local adv_gear_split = (pool_mode == "5001_2") and (wait_sec < 15)
    local max_partial_slots = (target_teams >= 5) and 3 or 2

    -- 1. 筛选候选并按综合代价排序
    local cands = {}
    for _, tk in ipairs(tickets) do
        if tk.id ~= anchor.id and not used[tk.id] then
            local ok = true
            -- 普通场新手软池：前60s严格隔离
            if strict_newbie and not tk.is_newbie_pool then
                ok = false
            end
            -- 普通场老手前60s也不去撞仍在新手保护期的新手票据
            if ok and pool_mode == "5001_1" and not anchor.is_newbie_pool and tk.is_newbie_pool and (now_ts - (tk.enqueue_ts or now_ts)) <= 60 then
                ok = false
            end
            -- 段位滑窗
            if ok and mmr_win < math.huge and math.abs((anchor.mmr or 0) - (tk.mmr or 0)) > mmr_win then
                ok = false
            end
            -- 高级场前15s战备软分层（优先读 CommonConfig.PVPVE_AdvGearSoftSplit）
            if ok and adv_gear_split then
                local split = (PvpveLogic.RULE_CFG[pool_mode] and PvpveLogic.RULE_CFG[pool_mode].gear_soft_split) or 50000000
                if split > 0 then
                    local a_hi = (anchor.gear or 0) >= split
                    local c_hi = (tk.gear or 0) >= split
                    if a_hi ~= c_hi then
                        ok = false
                    end
                end
            end
            if ok then
                local py_hit = PvpveLogic.CheckPairAntiPY(anchor, tk)
                if not (strict_anti_py and py_hit) then
                    table.insert(cands, { tk = tk, cost = PvpveLogic.CalcMatchCost(anchor, tk, py_hit) })
                end
            end
        end
    end
    table.sort(cands, function(a, b)
        if a.cost ~= b.cost then return a.cost < b.cost end
        return (a.tk.enqueue_ts or 0) < (b.tk.enqueue_ts or 0)
    end)

    -- 按票据类型分桶（均已按 Cost 升序）
    local by_kind = { Full3 = {}, Fill2 = {}, Fill1 = {}, Solo2 = {}, Solo1 = {} }
    local function push_tk(tk)
        local k = tk.kind or PvpveLogic.ClassifyTicketKind(tk.size or #tk.players, tk.allow_fill)
        table.insert(by_kind[k], tk)
    end
    push_tk(anchor)
    for _, c in ipairs(cands) do
        push_tk(c.tk)
    end

    local picked = {}
    local squads = {}
    local function can_add_with_anti_py(tk)
        if not strict_anti_py then
            return true
        end
        for _, sq in ipairs(squads) do
            for _, existing_tk in ipairs(sq.tickets) do
                if PvpveLogic.CheckPairAntiPY(existing_tk, tk) then
                    return false
                end
            end
        end
        return true
    end
    local function take_first(kind, enforce_py)
        local list = by_kind[kind]
        for idx, tk in ipairs(list) do
            if not picked[tk.id] and (not enforce_py or can_add_with_anti_py(tk)) then
                table.remove(list, idx)
                picked[tk.id] = true
                return tk
            end
        end
        return nil
    end

    -- 2. 原子拼出目标个 MatchSquad 槽位（锚点必须优先被放入）
    local partial_used = 0
    local function add_squad(tk_list, is_solo_entry)
        local sz = 0
        for _, tk in ipairs(tk_list) do sz = sz + (tk.size or #tk.players) end
        local is_partial = (sz < 3)
        if is_partial then partial_used = partial_used + 1 end
        table.insert(squads, {
            tickets = tk_list,
            size = sz,
            is_partial = is_partial,
            is_solo_entry = is_solo_entry == true,
        })
    end

    -- 先安置锚点，确保最老等待票据不饿死
    -- [TEMP TEST] 2 队兜底档必须至少为第 2 支敌对小队保留 1 张候选票据（防止 2/3 名 Fill1 单排全部合并进锚点 1 队而无法开局）
    local reserve_for_other_squads = (target_teams == 2) and 1 or 0
    local max_anchor_extra = math.max(0, #cands - reserve_for_other_squads)
    local ak = anchor.kind or PvpveLogic.ClassifyTicketKind(anchor.size or #anchor.players, anchor.allow_fill)
    take_first(ak)
    if ak == "Full3" then
        add_squad({ anchor }, false)
    elseif ak == "Fill2" then
        local f1 = (max_anchor_extra >= 1) and take_first("Fill1") or nil
        if f1 then add_squad({ anchor, f1 }, false) else add_squad({ anchor }, false) end
    elseif ak == "Fill1" then
        if max_anchor_extra <= 0 then
            add_squad({ anchor }, true)
        else
            local f2 = take_first("Fill2")
            if f2 then
                add_squad({ anchor, f2 }, false)
            else
                local b = take_first("Fill1")
                local c = (b and max_anchor_extra >= 2) and take_first("Fill1") or nil
                if b and c then
                    add_squad({ anchor, b, c }, false)
                elseif b then
                    add_squad({ anchor, b }, false)
                else
                    add_squad({ anchor }, false)
                end
            end
        end
    elseif ak == "Solo2" then
        add_squad({ anchor }, false)
    else
        add_squad({ anchor }, true)
    end

    -- 填充剩余槽位：优先 Full3 -> Fill2+Fill1 -> Fill1*3 -> 限量非满编（校验已选队间 Anti-PY，避免贪心误abort）
    while #squads < target_teams do
        local f3 = take_first("Full3", true)
        if f3 then
            add_squad({ f3 }, false)
        else
            local f2_cand = nil
            local f1_cand = nil
            if #by_kind.Fill2 > 0 and #by_kind.Fill1 > 0 then
                f2_cand = take_first("Fill2", true)
                if f2_cand then
                    f1_cand = take_first("Fill1", true)
                    if not f1_cand then
                        picked[f2_cand.id] = nil
                        table.insert(by_kind.Fill2, 1, f2_cand)
                        f2_cand = nil
                    end
                end
            end
            if f2_cand and f1_cand then
                add_squad({ f2_cand, f1_cand }, false)
            elseif #by_kind.Fill1 >= 3 then
                local a = take_first("Fill1", true)
                local b = a and take_first("Fill1", true) or nil
                local c = b and take_first("Fill1", true) or nil
                if a and b and c then
                    add_squad({ a, b, c }, false)
                else
                    -- Explicit nil guards (avoid Lua ipairs nil-hole truncation!)
                    if c then
                        picked[c.id] = nil
                        table.insert(by_kind.Fill1, 1, c)
                    end
                    if b then
                        picked[b.id] = nil
                        table.insert(by_kind.Fill1, 1, b)
                    end
                    if a then
                        picked[a.id] = nil
                        table.insert(by_kind.Fill1, 1, a)
                    end
                    if partial_used < max_partial_slots then
                        local pick = nil
                        if #by_kind.Fill2 > 0 then
                            pick = take_first("Fill2", true)
                            if pick then add_squad({ pick }, false) end
                        end
                        if not pick and #by_kind.Solo2 > 0 then
                            pick = take_first("Solo2", true)
                            if pick then add_squad({ pick }, false) end
                        end
                        if not pick and #by_kind.Fill1 >= 2 then
                            local fa = take_first("Fill1", true)
                            local fb = fa and take_first("Fill1", true) or nil
                            if fa and fb then
                                add_squad({ fa, fb }, false)
                                pick = fa
                            elseif fa then
                                picked[fa.id] = nil
                                table.insert(by_kind.Fill1, 1, fa)
                            end
                        end
                        if not pick and #by_kind.Solo1 > 0 then
                            pick = take_first("Solo1", true)
                            if pick then add_squad({ pick }, true) end
                        end
                        if not pick and #by_kind.Fill1 > 0 then
                            pick = take_first("Fill1", true)
                            if pick then add_squad({ pick }, true) end
                        end
                        if not pick then
                            break
                        end
                    else
                        break
                    end
                end
            elseif partial_used < max_partial_slots then
                local pick = nil
                if #by_kind.Fill2 > 0 then
                    pick = take_first("Fill2", true)
                    if pick then add_squad({ pick }, false) end
                end
                if not pick and #by_kind.Solo2 > 0 then
                    pick = take_first("Solo2", true)
                    if pick then add_squad({ pick }, false) end
                end
                if not pick and #by_kind.Fill1 >= 2 then
                    local a = take_first("Fill1", true)
                    local b = a and take_first("Fill1", true) or nil
                    if a and b then
                        add_squad({ a, b }, false)
                        pick = a
                    elseif a then
                        picked[a.id] = nil
                        table.insert(by_kind.Fill1, 1, a)
                    end
                end
                if not pick and #by_kind.Solo1 > 0 then
                    pick = take_first("Solo1", true)
                    if pick then add_squad({ pick }, true) end
                end
                if not pick and #by_kind.Fill1 > 0 then
                    pick = take_first("Fill1", true)
                    if pick then add_squad({ pick }, true) end
                end
                if not pick then
                    break
                end
            else
                break
            end
        end
    end

    if #squads < target_teams then
        return nil, 0, nil
    end

    local total_players = 0
    for _, sq in ipairs(squads) do
        total_players = total_players + sq.size
    end
    if total_players < min_players then
        return nil, 0, nil
    end

    local py_ok, audit_hits = PvpveLogic.CheckAllPairsAntiPY(squads, strict_anti_py)
    if not py_ok then
        return nil, 0, nil
    end

    return squads, total_players, audit_hits
end

-- v4.0 统一主段位单局结算公式（与 PVE 共用段位无倒挂：撤离保底 >=+10 永不倒扣，阵亡温和阶梯扣分且战果可抵扣）
-- 返回: delta_score, new_score
function PvpveLogic.ComputeGradeDelta(cur_score, settle_info, rank_level_cfgs)
    local old_score = math.max(0, tonumber(cur_score) or 0)
    local rule_cfg = PvpveLogic.GetRuleCfg(settle_info.chapter_id or 5001, settle_info.difficulty or 1)
        or PvpveLogic.RULE_CFG["5001_1"]
    local tier = PvpveLogic.GetGradeTierByScore(old_score)

    local extracted = (settle_info.is_retreat == 1) or (settle_info.is_complete == 1)
    local is_adv = (rule_cfg.difficulty == 2)

    local kills = math.max(0, tonumber(settle_info.pvp_kills) or 0)
    local assists = math.max(0, tonumber(settle_info.pvp_assists) or 0)
    local breaks = math.max(0, tonumber(settle_info.pvp_yangqi_breaks) or 0)
    local kill_pts = math.min(48, kills * 12)
    local assist_pts = math.min(20, assists * 5)
    local break_pts = math.min(10, breaks * 2)

    -- Use pvp_net_booty_value exclusively (never fall back to gross booty_value)
    local net_booty = math.max(0, tonumber(settle_info.pvp_net_booty_value) or 0)
    local booty_pts = 0
    if extracted then
        if net_booty >= rule_cfg.booty_t2 then
            booty_pts = is_adv and 30 or 24
        elseif net_booty >= rule_cfg.booty_t1 then
            booty_pts = 12
        end
    end

    local boss_pts = 0
    if settle_info.kill_ghost_king == 1 then
        boss_pts = extracted and 25 or 10
    end

    local raw_delta = 0
    if extracted then
        local raw_inner = 30 + kill_pts + assist_pts + break_pts + booty_pts + boss_pts
        -- 纯独狼孤勇补偿（F1）：正分额外 ×1.15
        if settle_info.is_solo_entry == 1 and raw_inner > 0 then
            raw_inner = raw_inner * 1.15
        end
        raw_delta = math.max(10, math.floor(raw_inner * rule_cfg.score_mult + 0.5))
        -- 天阶及以上普通场单局加分软封顶 +35（不倒扣，鼓励冲高段位去高级场拿 1.4x）
        local soft_cap = (rule_cfg.heaven_soft_cap and rule_cfg.heaven_soft_cap > 0) and rule_cfg.heaven_soft_cap or 35
        if not is_adv and tier.rank >= 4 and raw_delta > soft_cap then
            raw_delta = soft_cap
        end
    else
        -- 仅撤离失败/阵亡扣分：普通场 0.8x 减负，高级场 1.0x；局内击杀/助攻/破阳/鬼王战果可抵扣（净变动上限 +15 防送死刷分）
        local fail_penalty = math.floor((tier.fail_base or 0) * (is_adv and 1.0 or 0.8))
        local combat_offset = kill_pts + assist_pts + break_pts + boss_pts
        raw_delta = math.min(15, fail_penalty + combat_offset)
    end

    local new_score = old_score + raw_delta
    if new_score < 0 then new_score = 0 end

    -- 大段保护锁（优先读取配置表 lock=1，缺省回退内置大阶起始分）
    if raw_delta < 0 then
        if rank_level_cfgs then
            for _, cfg in pairs(rank_level_cfgs) do
                if cfg.lock == 1 and cfg.exp and cfg.exp <= old_score and cfg.exp > new_score then
                    new_score = cfg.exp
                end
            end
        elseif new_score < tier.min_score then
            new_score = tier.min_score
        end
    end

    return new_score - old_score, new_score
end

-- 乾坤匣（安全箱）三档负重判定（优先读 SafeBoxExpansion.xlsx：10 / 25 / 45 斤）
function PvpveLogic.ResolveSafeBoxMaxWeight(attr_override, active_tier_or_paid, grade_score)
    local ov = tonumber(attr_override) or 0
    if ov > 0 then
        return math.floor(ov)
    end
    local val = tonumber(active_tier_or_paid) or 0
    local cfg = PvpveLogic.GetSafeBoxTierCfg(val)
    if cfg and cfg.max_weight then
        return math.floor(cfg.max_weight)
    end
    return 100000
end

return PvpveLogic

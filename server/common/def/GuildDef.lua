local LuaExt = require "common.LuaExt"
local GameCfg = require "common.GameCfg"
local CommonCfgDef = require "common.def.CommonCfgDef"

local GuildDef = {}

-- 固定纪元: 2026-01-05 06:00:00 UTC+8 (周一)
GuildDef.EPOCH_MONDAY_06 = 1767564000
GuildDef.UTC8_OFFSET = 8 * 3600
GuildDef.DAY_SECONDS = 86400
GuildDef.WEEK_SECONDS = 7 * 86400
GuildDef.RESET_HOUR = 6

-- 默认基础常量（优先读取 CommonConfig.xlsx 中 Guild_* 条目，此处仅作兜底）
GuildDef.DEFAULT_CONST = {
    CreateAccountLv           = 10,
    CreateCostCoinId          = 3,
    CreateCostNum             = 10000,
    RenameCostNum             = 3000,
    BadgeModifyCostNum        = 1000,
    NameMinLen                = 2,
    NameMaxLen                = 8,
    ApplyExpireSec            = 259200,
    MaxSelfApplyCnt           = 5,
    MaxGuildApplyCnt          = 50,
    InviteExpireSec           = 604800,
    InviteInboxMax            = 50,
    TransferExpireSec         = 604800,
    TransferWeeklyLimit       = 1,
    TransferTargetActiveDays  = 7,
    JoinCooldownSec           = 86400,
    ViceMaxLv49               = 1,
    ViceMaxLv50               = 2,
    ViceDailyExpelLimit       = 5,
    DailyExpContribCap        = 1500,
    MaxElderCount             = 3,
    ElderDailyExpelLimit      = 3,
    OfflineAutoTransferDays   = 7,
    OfflineSuccessorActiveDays= 3,
    DailyResetHour            = 6,
    WeeklyResetWeekday        = 1,
    WeeklyResetHour           = 6,
    DailyDonateMatLimit       = 5,
    DailyDonateCoinLimit      = 5,
    BuildAssistCutBp          = 500,
    BuildAssistMaxCnt         = 20,
    GuildBossDurationSec      = 300,
    GuildBossMaxTeamMembers   = 5,
    ExpOverflowMaxBp          = 1000,
    DailyMissionFreeReroll    = 1,
    BossDailyMaxAttempts      = 0,  -- V11.2: 0=不限次挑战(仅增量计总伤,档位每日各领1次)
    BossMinStaySec            = 60,
    BossConsolationContrib    = 5,
    ReserveNamePrefix         = "违规宗门",
    GuildWarOpenWindow        = "20:00-21:30",
}

-- 兼容旧键名映射 -> CommonConfig Guild_*
local LEGACY_KEY_ALIAS = {
    GuildBossDurationSec        = "Guild_BossDurationSec",
    GuildBossMaxTeamMembers     = "Guild_BossMaxTeamMembers",
    GuildBossDailyMaxAttempts   = "Guild_BossDailyMaxAttempts",
    GuildBossMinStaySec         = "Guild_BossMinStaySec",
    GuildBossConsolationContrib = "Guild_BossConsolationContrib",
    GuildWarDurationSec         = "Guild_WarDurationSec",
    GuildWarWeeklyRewardLimit   = "Guild_WarWeeklyRewardLimit",
    GuildWarUnderdogGapBp       = "Guild_WarUnderdogGapBp",
    GuildWarUnderdogChipBonusBp = "Guild_WarUnderdogChipBonusBp",
    GuildWarInitChips           = "Guild_WarInitChips",
    GuildWarExecuteChannelMs    = "Guild_WarExecuteChannelMs",
    GuildWarKillRepeatCdSec     = "Guild_WarKillRepeatCdSec",
    GuildWarBackfillLockSec     = "Guild_WarBackfillLockSec",
    GuildWarCampAfkWarnSec      = "Guild_WarCampAfkWarnSec",
    GuildWarCampAfkKickSec      = "Guild_WarCampAfkKickSec",
    GuildWarMinRewardChips      = "Guild_WarMinRewardChips",
    GuildWarOrderMirrorBp       = "Guild_WarOrderMirrorBp",
    BossTeamShieldStepBp        = "Guild_BossTeamShieldStepBp",
}

local function lookup_common_cfg(name)
    local key = LEGACY_KEY_ALIAS[name] or ("Guild_" .. name)
    if CommonCfgDef and CommonCfgDef.getConf then
        local row = CommonCfgDef.getConf(key)
        if row then
            return row
        end
    end
    local tbl = GameCfg and GameCfg.CommonConfig
    if tbl then
        for _, row in pairs(tbl) do
            if type(row) == "table" and row.name == key then
                return row
            end
        end
    end
    return nil
end

---@param name string
---@param default_val? integer
---@return integer
function GuildDef.GetBaseConst(name, default_val)
    local row = lookup_common_cfg(name)
    if row and row.value ~= nil then
        return row.value
    end
    if default_val ~= nil then
        return default_val
    end
    return GuildDef.DEFAULT_CONST[name] or 0
end

---@param name string
---@return table|nil
function GuildDef.GetBaseMapConst(name)
    local row = lookup_common_cfg(name)
    if row and type(row.items) == "table" then
        return row.items
    end
    return nil
end

---@param name string
---@param default_str? string
---@return string
function GuildDef.GetBaseStrConst(name, default_str)
    if default_str ~= nil then
        return default_str
    end
    return tostring(GuildDef.DEFAULT_CONST[name] or "")
end

--- 获取以 UTC+8 每日 06:00 为界线的 day_id (YYYYMMDD)
---@param ts? integer
---@return integer
function GuildDef.GetDayId(ts)
    local t = (ts or os.time()) + GuildDef.UTC8_OFFSET - GuildDef.RESET_HOUR * 3600
    local dt = os.date("!*t", t)
    return dt.year * 10000 + dt.month * 100 + dt.day
end

--- 获取以 UTC+8 每周一 06:00 为界线的 week_id (周一 06:00 UTC+8 的 unix 时间戳)
---@param ts? integer
---@return integer
function GuildDef.GetWeekId(ts)
    local now = ts or os.time()
    local shifted = now + GuildDef.UTC8_OFFSET - GuildDef.RESET_HOUR * 3600
    local dt = os.date("!*t", shifted)
    local days_since_mon = (dt.wday + 5) % 7
    local mon_shifted = shifted - days_since_mon * GuildDef.DAY_SECONDS
        - dt.hour * 3600 - dt.min * 60 - dt.sec
    return mon_shifted - GuildDef.UTC8_OFFSET + GuildDef.RESET_HOUR * 3600
end

--- 获取从固定纪元起的周序号
---@param ts? integer
---@return integer
function GuildDef.GetWeekSeq(ts)
    local week_id = GuildDef.GetWeekId(ts)
    return math.floor((week_id - GuildDef.EPOCH_MONDAY_06) / GuildDef.WEEK_SECONDS)
end

--- 兼容旧接口：按周序号返回 1..6 品类组；正式逻辑使用单宗每日轮换 daily_donate_cat_id
---@param ts? integer
---@return integer
function GuildDef.GetDonateRotationGroup(ts)
    local seq = GuildDef.GetWeekSeq(ts)
    return (seq % 6) + 1
end

--- 获取当周宗门讨伐双词条 ID (elem: 101..106, combo: 201..204)
---@param ts? integer
---@return integer, integer, integer
function GuildDef.GetBossWeekAffixes(ts)
    local week_id = GuildDef.GetWeekId(ts)
    local seq = GuildDef.GetWeekSeq(ts)
    local elem_rows = {}
    local combo_rows = {}
    local tbl = GameCfg and GameCfg.GuildBossAffixConfig
    if tbl then
        for _, row in pairs(tbl) do
            if type(row) == "table" and row.id then
                if row.affix_type == 1 then
                    elem_rows[#elem_rows + 1] = row
                elseif row.affix_type == 2 then
                    combo_rows[#combo_rows + 1] = row
                end
            end
        end
    end
    local elem_id = 101 + (seq % 6)
    if #elem_rows > 0 then
        local target_mod = seq % #elem_rows
        table.sort(elem_rows, function(a, b)
            return (a.week_mod or 0) < (b.week_mod or 0)
        end)
        for _, r in ipairs(elem_rows) do
            if r.week_mod == target_mod then
                elem_id = r.id
                break
            end
        end
    end
    local combo_id = 201 + (seq % 4)
    if #combo_rows > 0 then
        local target_mod = seq % #combo_rows
        table.sort(combo_rows, function(a, b)
            return (a.week_mod or 0) < (b.week_mod or 0)
        end)
        for _, r in ipairs(combo_rows) do
            if r.week_mod == target_mod then
                combo_id = r.id
                break
            end
        end
    end
    return week_id, elem_id, combo_id
end

--- V11.2: 获取当日轮换鬼王配置 (select_box_id = 354055..354060)
---@param ts? integer
---@return table|nil
function GuildDef.GetTodayBossRotation(ts)
    local tbl = GameCfg and GameCfg.GuildBossRotationConfig
    if not tbl then
        return nil
    end
    local enabled_list = {}
    for _, row in pairs(tbl) do
        if type(row) == "table" and (row.enabled or 0) == 1 then
            enabled_list[#enabled_list + 1] = row
        end
    end
    if #enabled_list == 0 then
        return nil
    end
    table.sort(enabled_list, function(a, b)
        return (a.rotation_idx or a.id or 0) < (b.rotation_idx or b.id or 0)
    end)
    local now = ts or os.time()
    local shifted = now + GuildDef.UTC8_OFFSET - GuildDef.RESET_HOUR * 3600
    local epoch_shifted = GuildDef.EPOCH_MONDAY_06 + GuildDef.UTC8_OFFSET - GuildDef.RESET_HOUR * 3600
    local day_seq = math.max(0, math.floor((shifted - epoch_shifted) / GuildDef.DAY_SECONDS))
    return enabled_list[(day_seq % #enabled_list) + 1]
end

--- 获取建筑配置行 (id = building_id * 1000 + level)
---@param building_id integer
---@param lv integer
---@return table|nil
function GuildDef.GetBuildingCfg(building_id, lv)
    local tbl = GameCfg.GuildBuildingConfig
    if not tbl then
        return nil
    end
    return tbl[building_id * 1000 + lv]
end

--- V11.2: 取消所有建筑建造倒计时（满额即刻生效）
---@param building_id integer
---@param lv integer
---@return integer
function GuildDef.GetBuildingDurationSec(building_id, lv)
    return 0
end

--- V11.2: 获取宗门等级升级所需经验 (贡献 1:1 转化, Lv.1~20 累计 ~178万)
---@param guild_lv integer
---@return integer
function GuildDef.GetGuildExpNeed(guild_lv)
    local lv = math.max(1, math.min(20, guild_lv or 1))
    return math.floor(7500 * (1.22 ^ (lv - 1)) + 0.5)
end

--- 获取山门大殿对应人数上限 (V11.2: Lv.1~20, 30~200人)
---@param main_lv integer
---@return integer
function GuildDef.GetMainHallMaxMembers(main_lv)
    local lv = math.max(1, math.min(20, main_lv or 1))
    local cfg = GuildDef.GetBuildingCfg(1, lv)
    if cfg and cfg.param1 and cfg.param1 > 0 then
        return cfg.param1
    end
    return math.floor(30 + (lv - 1) * 170 / 19 + 0.5)
end

--- V11.2: 获取副宗主人数上限 (山门大殿 Lv.1~9=1人, Lv.10~20=2人)
---@param main_lv integer
---@return integer
function GuildDef.GetMaxViceCount(main_lv)
    local lv = math.max(1, math.min(20, main_lv or 1))
    local cfg = GuildDef.GetBuildingCfg(1, lv)
    if cfg and cfg.param2 and cfg.param2 > 0 then
        return cfg.param2
    end
    if lv >= 10 then
        return GuildDef.GetBaseConst("ViceMaxLv50", 2)
    end
    return GuildDef.GetBaseConst("ViceMaxLv49", 1)
end

--- V11.2: 获取长老人数上限 (读取山门大殿 GuildBuildingConfig[1001..1020].param3: 2~10人)
---@param main_lv integer
---@return integer
function GuildDef.GetMaxElderCount(main_lv)
    local lv = math.max(1, math.min(20, main_lv or 1))
    local cfg = GuildDef.GetBuildingCfg(1, lv)
    if cfg and cfg.param3 and cfg.param3 > 0 then
        return cfg.param3
    end
    return GuildDef.GetBaseConst("MaxElderCount", 3)
end

--- V11.2: 获取鉴宝斋个人在架槽位上限 (随鉴宝斋等级扩容 3 -> 6 格)
---@param app_lv integer
---@return integer
function GuildDef.GetAppraiseShelfCap(app_lv)
    local lv = math.max(1, math.min(20, app_lv or 1))
    if lv >= 20 then
        return 6
    elseif lv >= 10 then
        return 5
    elseif lv >= 5 then
        return 4
    end
    return 3
end

--- V11.2: 获取鉴宝斋每日帮同门掌眼基础次数上限 (读取 GuildBuildingConfig[4001..4020].param3: 3~10次)
---@param app_lv integer
---@return integer
function GuildDef.GetAppraiseHelpCap(app_lv)
    local lv = math.max(1, math.min(20, app_lv or 1))
    local cfg = GuildDef.GetBuildingCfg(4, lv)
    if cfg and cfg.param3 and cfg.param3 > 0 then
        return cfg.param3
    end
    return 3
end

--- 强社交每日差事集合（每日刷出/重随最多允许同时存在 1 条，保障独狼体验）
GuildDef.HARD_SOCIAL_MISSIONS = {
    [30010] = true,
    [30013] = true,
    [30015] = true,
}

---@param mission_id integer
---@return boolean
function GuildDef.IsHardSocialMission(mission_id)
    return GuildDef.HARD_SOCIAL_MISSIONS[mission_id or 0] == true
end

--- 12 款宗印边框定义与解锁规则:
--- 1..3 基础默认解锁; 4..9 按宗门等级永久解锁; 101/102 周榜前1%/前5%限时7天; 201 赛季荣誉
GuildDef.ALL_BADGE_FRAMES = { 1, 2, 3, 4, 5, 6, 7, 8, 9, 101, 102, 201 }
GuildDef.BADGE_FRAME_REQ_GUILD_LV = {
    [1] = 1,
    [2] = 1,
    [3] = 1,
    [4] = 3,
    [5] = 5,
    [6] = 10,
    [7] = 12,
    [8] = 15,
    [9] = 20,
}

--- 同步并校准宗门已解锁宗印边框列表（补齐默认1~3框、等级达标4~9框，并清理已过期的限时框101/102）
---@param info table
---@param now_ts? integer
---@return boolean changed
function GuildDef.SyncUnlockedBadgeFrames(info, now_ts)
    if not info then
        return false
    end
    local now = now_ts or os.time()
    local glv = math.max(1, info.level or 1)
    info.unlocked_badge_frames = info.unlocked_badge_frames or {}
    info.badge_frame_expire = info.badge_frame_expire or {}

    local old_set = {}
    for _, fid in ipairs(info.unlocked_badge_frames) do
        old_set[fid] = true
    end

    local new_set = {}
    for fid, req_lv in pairs(GuildDef.BADGE_FRAME_REQ_GUILD_LV) do
        if glv >= req_lv then
            new_set[fid] = true
        end
    end
    -- 保留永久荣誉框 201（一旦解锁永久保留，若带过期时间则按过期校验）
    if old_set[201] then
        local exp201 = info.badge_frame_expire[201]
        if not exp201 or exp201 == 0 or exp201 > now then
            new_set[201] = true
        end
    end
    -- 校验周榜 7 天限时框 101 / 102
    for _, tfid in ipairs({ 101, 102 }) do
        local exp_ts = info.badge_frame_expire[tfid] or 0
        if exp_ts > now then
            new_set[tfid] = true
        elseif exp_ts > 0 and exp_ts <= now then
            info.badge_frame_expire[tfid] = nil
        end
    end

    local new_list = {}
    for _, fid in ipairs(GuildDef.ALL_BADGE_FRAMES) do
        if new_set[fid] then
            new_list[#new_list + 1] = fid
        end
    end

    local changed = (#new_list ~= #info.unlocked_badge_frames)
    if not changed then
        for i, fid in ipairs(new_list) do
            if info.unlocked_badge_frames[i] ~= fid then
                changed = true
                break
            end
        end
    end
    info.unlocked_badge_frames = new_list

    local cur_fid = info.badge_frame_id or 0
    if cur_fid == 0 or (cur_fid > 0 and not new_set[cur_fid]) then
        info.badge_frame_id = 1
        changed = true
    end
    return changed
end

---@param info table
---@param frame_id integer
---@param now_ts? integer
---@return boolean
function GuildDef.IsBadgeFrameUnlocked(info, frame_id, now_ts)
    if not info then
        return false
    end
    local fid = tonumber(frame_id) or 0
    if fid == 0 then
        return true
    end
    GuildDef.SyncUnlockedBadgeFrames(info, now_ts)
    for _, ufid in ipairs(info.unlocked_badge_frames or {}) do
        if ufid == fid then
            return true
        end
    end
    return false
end

--- 灵签阁卦象互补配对表（用于同门「结缘合卦」判定）
local COMPLEMENT_FORTUNE_PAIRS = {
    [1] = 2, [2] = 1,   -- 聚义生财 <-> 点石成金
    [3] = 6, [6] = 3,   -- 百宝惠民 <-> 妙手掌眼
    [4] = 5, [5] = 4,   -- 香火鼎盛 <-> 福泽绵长
    [7] = 8, [8] = 7,   -- 平安顺遂 <-> 小有进账
    [9] = 11, [11] = 9, -- 破财引福 <-> 紫气东来
}

---@param f1 integer
---@param f2 integer
---@return boolean
function GuildDef.AreFortunesComplementary(f1, f2)
    if not f1 or not f2 or f1 <= 0 or f2 <= 0 then
        return false
    end
    return COMPLEMENT_FORTUNE_PAIRS[f1] == f2
end

--- 获取建筑等级上限 (V11.2: 五座殿宇统一 Lv.1~20)
---@param building_id integer
---@return integer
function GuildDef.GetBuildingMaxLevel(building_id)
    return 20
end

--- V9.0: 判断成员是否拥有指定权限位 (支持副宗主=4 默认全开6位，长老=2 按掩码)
---@param member table|nil
---@param right_bit integer
---@return boolean
function GuildDef.HasRight(member, right_bit)
    if not member then
        return false
    end
    if member.duty_id == 1 then -- eGD_President
        return true
    end
    if member.duty_id == 4 then -- eGD_VicePresident (默认全6位 63)
        local mask = member.duty_rights
        if mask == nil then mask = 63 end
        return (mask & right_bit) ~= 0
    end
    if member.duty_id == 2 then -- eGD_Elder
        return ((member.duty_rights or 0) & right_bit) ~= 0
    end
    return false
end

--- 宗门成员信息默认结构
local defaultPBGuildMemberData = {
    uid = 0,
    nickname = "",
    account_level = 1,
    duty_id = 3,
    duty_rights = 0,
    duty_appoint_ts = 0,
    join_ts = 0,
    last_login_ts = 0,
    online = false,
    week_contribute = 0,
    daily_expel_used = 0,
    daily_expel_reset = 0,
    total_contribute = 0,
    head_icon = 0,
    head_frame = 0,
    boss_day_id = 0,
    boss_best_score_today = 0,
    boss_attempts_today = 0,
    boss_tier1_this_week = false,
    supply_score_today = 0,
    supply_score_day_id = 0,
    yesterday_supply_score = 0,
    yesterday_supply_grade = 0,
    pending_supply_days = {},
}

--- 宗门主体数据默认结构
local defaultPBGuildInfoDB = {
    guild_id = 0,
    show_uid = 0,
    name = "",
    badge_char = "",
    level = 1,
    exp = 0,
    fund = 0,
    president_uid = 0,
    build_ts = 0,
    status = 1, -- eGS_Normal
    week_id = 0,
    week_activeness = 0,
    week_active_uids = {},
    members = {},
    apply_list = {},
    restore_list = {},
    last_badge_modify_day = 0,
    last_transfer_week_id = 0,
    pending_transfer = {},
    exp_overflow = 0,
    notice = "",
    recruit_notice = "",
    supply_stipend_tier = 0,
    divination_day_id = 0,
    divination_resonance_pts = 0,
    war_tier = 0,
    appraise_shelf = {},
    buildings = { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 },
    boss_week = {
        week_id = 0,
        elem_affix_id = 101,
        combo_affix_id = 201,
        guild_week_breaks = 0,
        guild_week_score = 0,
        week_join_uids = {},
    },
    priority_building_id = 1,
    member_max_num = 30,
    join_mode = 0,
    min_level = 10,
    badge_frame_id = 1,
    unlocked_badge_frames = { 1, 2, 3 },
    upgrading_building_id = 0,
    upgrade_end_ts = 0,
    upgrade_total_sec = 0,
    upgrade_assist_uids = {},
    daily_donate_cat_id = 1,
    daily_donate_day_id = 0,
    donate_cycle_order = {},
    appraise_help_day = 0,
    appraise_help_cnt = {},
    divination_board = {},
    divination_interacts = {},
    stipend_settle_day_id = 0,
    badge_frame_expire = {},
}

local defaultPBGuildShopDB = {
    guild_id = 0,
    last_refresh_time = 0,
}

local defaultPBGuildBagDB = {
    guild_id = 0,
    bag_item_list = {},
}

local defaultPBGuildRecordInfo = {
    record_type = 0,
    op_uid = 0,
    op_name = "",
    target_uid = 0,
    target_name = "",
    param1 = 0,
    param2 = 0,
    detail = "",
    record_time = 0,
}

local defaultPBGuildRecordDB = {
    guild_id = 0,
    record_list = {},
}

local defaultPBUserGuildExtDB = {
    uid = 0,
    skill_data = { skill_levels = {} },
    last_daily_reset_ts = 0,
    donate_mat_cnt = 0,
    donate_coin_cnt = 0,
    boss_entered_today = 0,
    boss_best_score_today = 0,
    join_cooldown_until = 0,
    week_bind_id = 0,
    week_bind_guild_id = 0,
    invites = {},
    daily_missions = {},
    daily_reroll_used = 0,
    boss_milestone_mask = 0,
    last_weekly_reset_ts = 0,
    shop_daily_buy = {},
    shop_weekly_buy = {},
    shop_forever_buy = {},
    boss_attempts_today = 0,
    boss_claimed_tier_today = 0,
    boss_best_breaks_today = 0,
    boss_joined_this_week = false,
    week_personal_active = 0,
    week_chest_mask = 0,
    daily_exp_contrib_used = 0,
    team_assist_cnt_today = 0,
    team_assist_earned_today = 0,
    divination_free_used = 0,
    divination_paid_used = 0,
    divination_resonance_mask = 0,
    supply_claimed_today = false,
    create_cooldown_until = 0,
    divination_fortune_id = 0,
    divination_locked = false,
    divination_free_reroll_used = 0,
    divination_instant_claimed = false,
    divination_reverse_week_id = 0,
    divination_lucky_gift_claimed = false,
    divination_talisman_active = false,
}

---@return PBGuildInfoDB
function GuildDef.newPBGuildInfoDB()
    return LuaExt.const(table.copy(defaultPBGuildInfoDB, true))
end

---@return PBGuildShopDB
function GuildDef.newPBGuildShopDB()
    return LuaExt.const(table.copy(defaultPBGuildShopDB, true))
end

---@return PBGuildBagDB
function GuildDef.newPBGuildBagDB()
    return LuaExt.const(table.copy(defaultPBGuildBagDB, true))
end

---@return PBGuildRecordInfo
function GuildDef.newPBGuildRecordInfo()
    return LuaExt.const(table.copy(defaultPBGuildRecordInfo, true))
end

---@return PBGuildRecordDB
function GuildDef.newPBGuildRecordDB()
    return LuaExt.const(table.copy(defaultPBGuildRecordDB, true))
end

---@return PBGuildMemberData
function GuildDef.newPBGuildMemberData()
    return LuaExt.const(table.copy(defaultPBGuildMemberData, true))
end

---@param uid? integer
---@return PBUserGuildExtDB
function GuildDef.newPBUserGuildExtDB(uid)
    local ext = LuaExt.const(table.copy(defaultPBUserGuildExtDB, true))
    if uid then
        ext.uid = uid
    end
    return ext
end

--- 确保从旧 DB 加载的 PBGuildInfoDB 补全 V9.0 新增字段
---@param info table
---@param now_ts? integer
function GuildDef.EnsureGuildInfoDefaults(info, now_ts)
    local now = now_ts or os.time()
    info.buildings = info.buildings or {}
    for b = 1, 5 do
        if not info.buildings[b] or info.buildings[b] < 1 then
            info.buildings[b] = (b == 1 and info.level and info.level >= 1) and info.level or 1
        end
    end
    info.level = math.max(1, info.level or info.buildings[1] or 1)
    if not info.member_max_num or info.member_max_num < 30 then
        info.member_max_num = GuildDef.GetMainHallMaxMembers(info.level)
    end
    info.exp = info.exp or 0
    info.exp_overflow = info.exp_overflow or 0
    info.fund = info.fund or 0
    info.notice = info.notice or ""
    info.members = info.members or {}
    for _, m in pairs(info.members) do
        m.total_contribute = m.total_contribute or m.week_contribute or 0
        m.head_icon = m.head_icon or 0
        m.head_frame = m.head_frame or 0
        m.boss_day_id = m.boss_day_id or 0
        m.boss_best_score_today = m.boss_best_score_today or 0
        m.boss_attempts_today = m.boss_attempts_today or 0
        m.boss_tier1_this_week = m.boss_tier1_this_week and true or false
        m.supply_score_today = m.supply_score_today or 0
        m.supply_score_day_id = m.supply_score_day_id or 0
        m.yesterday_supply_score = m.yesterday_supply_score or 0
        m.yesterday_supply_grade = m.yesterday_supply_grade or 0
        m.pending_supply_days = m.pending_supply_days or {}
    end
    info.apply_list = info.apply_list or {}
    info.restore_list = info.restore_list or {}
    info.week_active_uids = info.week_active_uids or {}
    info.week_activeness = info.week_activeness or 0
    info.week_id = info.week_id or GuildDef.GetWeekId(now)
    -- V9.0/V12.0 字段补全
    info.join_mode = info.join_mode or 0
    info.min_level = info.min_level or GuildDef.GetBaseConst("CreateAccountLv", 10)
    info.badge_frame_id = info.badge_frame_id or 1
    info.unlocked_badge_frames = info.unlocked_badge_frames or {}
    info.badge_frame_expire = info.badge_frame_expire or {}
    GuildDef.SyncUnlockedBadgeFrames(info, now)
    info.upgrading_building_id = info.upgrading_building_id or 0
    info.upgrade_end_ts = info.upgrade_end_ts or 0
    info.upgrade_total_sec = info.upgrade_total_sec or 0
    info.upgrade_assist_uids = info.upgrade_assist_uids or {}
    info.daily_donate_cat_id = info.daily_donate_cat_id or 1
    info.daily_donate_day_id = info.daily_donate_day_id or 0
    info.donate_cycle_order = info.donate_cycle_order or {}
    info.appraise_shelf = info.appraise_shelf or {}
    info.appraise_help_day = info.appraise_help_day or 0
    info.appraise_help_cnt = info.appraise_help_cnt or {}
    info.divination_board = info.divination_board or {}
    info.divination_interacts = info.divination_interacts or {}
    info.stipend_settle_day_id = info.stipend_settle_day_id or 0

    local cur_week_id, elem_id, combo_id = GuildDef.GetBossWeekAffixes(now)
    if not info.boss_week then
        info.boss_week = {
            week_id = cur_week_id,
            elem_affix_id = elem_id,
            combo_affix_id = combo_id,
            guild_week_breaks = 0,
            guild_week_score = 0,
            week_join_uids = {},
        }
    else
        info.boss_week.week_join_uids = info.boss_week.week_join_uids or {}
        if info.boss_week.week_id ~= cur_week_id then
            info.boss_week.week_id = cur_week_id
            info.boss_week.elem_affix_id = elem_id
            info.boss_week.combo_affix_id = combo_id
            info.boss_week.guild_week_breaks = 0
            info.boss_week.guild_week_score = 0
            info.boss_week.week_join_uids = {}
        end
    end
    return info
end

return GuildDef

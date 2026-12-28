local moon = require "moon"
local queue = require "moon.queue"
local cluster = require("cluster")
local common = require "common"
local Database = common.Database
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local CmdEnum = common.CmdEnum
local GameCfg = common.GameCfg
local GuildEnum = require("common.Enum.GuildEnum")
local GuildDef = require("common.def.GuildDef")
local ChatLogic = require("common.logic.ChatLogic")
local MailLogic = require("common.logic.MailLogic")
local WordFilter = require("common.logic.WordFilter")
local json = require("json")

---@type guild_context
local context = ...
local scripts = context.scripts
local lock = queue()

local EGuildStatus = GuildEnum.EGuildStatus
local EGuildDuty = GuildEnum.EGuildDuty
local EGuildRightBit = GuildEnum.EGuildRightBit
local EGuildBuildingType = GuildEnum.EGuildBuildingType
local EGuildRecordType = GuildEnum.EGuildRecordType

local DEFAULT_ELDER_RIGHTS = EGuildRightBit.eGR_Approve + EGuildRightBit.eGR_Invite + EGuildRightBit.eGR_Expel
local ALL_RIGHTS_MASK = 63 -- Bit0..Bit5

---@class Guild
local Guild = {}

function Guild.Init()
    return true
end

function Guild.Start()
    return true
end

function Guild.Shutdown()
    pcall(scripts.GuildModel.Save, true)
    moon.quit()
    return true
end

-- ============================================================================
-- 内部工具函数
-- ============================================================================

local function get_user_nickname(uid)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return ""
    end
    local ok, name = pcall(Database.GetUserSimpleF, context.addr_db_redis, uid, "nickname")
    if ok and name then
        return tostring(name)
    end
    return ""
end

local function get_user_account_lv(uid)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return 1
    end
    local ok, lv = pcall(Database.GetUserSimpleF, context.addr_db_redis, uid, "account_level")
    if ok and lv then
        return tonumber(lv) or 1
    end
    return 1
end

local function get_online_uids(guild_info)
    local uids = {}
    if not guild_info or not guild_info.members then
        return uids
    end
    for uid, m in pairs(guild_info.members) do
        if m.online then
            uids[#uids + 1] = uid
        end
    end
    return uids
end

local function get_all_member_uids(guild_info)
    local uids = {}
    if not guild_info or not guild_info.members then
        return uids
    end
    for uid, _ in pairs(guild_info.members) do
        uids[#uids + 1] = uid
    end
    return uids
end

local function count_members(guild_info)
    if not guild_info or not guild_info.members then
        return 0
    end
    local c = 0
    for _ in pairs(guild_info.members) do
        c = c + 1
    end
    return c
end

local function count_online_members(guild_info)
    if not guild_info or not guild_info.members then
        return 0
    end
    local c = 0
    for _, m in pairs(guild_info.members) do
        if m.online then
            c = c + 1
        end
    end
    return c
end

local function count_elders(guild_info)
    local c = 0
    for _, m in pairs(guild_info.members or {}) do
        if m.duty_id == EGuildDuty.eGD_Elder then
            c = c + 1
        end
    end
    return c
end

local function count_vice_presidents(guild_info)
    local c = 0
    for _, m in pairs(guild_info.members or {}) do
        if m.duty_id == EGuildDuty.eGD_VicePresident then
            c = c + 1
        end
    end
    return c
end

local function send_mail_template(uids, template_id, _params_str, attachments)
    if not uids or #uids == 0 then
        return
    end
    local tpl = GameCfg.ImmediatelyEmailTemplateConfig and GameCfg.ImmediatelyEmailTemplateConfig[template_id]
    if not tpl then
        moon.warn("Guild send_mail_template missing template_id=" .. tostring(template_id))
        return
    end
    local now_ts = os.time()
    moon.async(function()
        local batch_size = 200
        for i = 1, #uids, batch_size do
            local batch = {}
            for j = i, math.min(#uids, i + batch_size - 1) do
                batch[#batch + 1] = uids[j]
            end
            local payload = {
                uids = batch,
                beg_ts = now_ts,
                end_ts = now_ts + (tpl.validity_period or 604800),
                mail_title_id = tpl.title or 2030,
                mail_content_id = tpl.content or 5030,
                mail_icon_id = 1,
                sign = tostring(tpl.signature or 9000),
                attachments = attachments,
            }
            local ok_build, mail_info = MailLogic.DealSystemMail(json.encode(payload))
            if ok_build and mail_info then
                local ok_call, res = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "mailmgr", "Mailmgr.AddSystemMail", mail_info)
                if not ok_call then
                    moon.warn("Guild AddSystemMail failed: " .. tostring(res))
                end
            else
                moon.warn("Guild DealSystemMail failed: " .. tostring(mail_info))
            end
            if i + batch_size <= #uids then
                moon.sleep(50)
            end
        end
    end)
end

local function push_to_users(uids, cmd_name, payload)
    if not uids or #uids == 0 then
        return
    end
    moon.async(function()
        for _, uid in ipairs(uids) do
            pcall(cluster.send, CmdEnum.FixedNodeId.MANAGER, "usermgr", "Usermgr.SendToUser",
                uid, "GuildProxy.OnGuildServerPush", cmd_name, payload)
        end
    end)
end

local function push_apply_count(info)
    if not info or not info.members then
        return
    end
    local notify_uids = {}
    for m_uid, m in pairs(info.members) do
        if m.online and GuildDef.HasRight(m, EGuildRightBit.eGR_Approve) then
            notify_uids[#notify_uids + 1] = m_uid
        end
    end
    push_to_users(notify_uids, "PBGuildApplyNotifySyncCmd", { pending_count = #(info.apply_list or {}) })
end

local function notify_user_event(uid, handler_name, ...)
    local args = { ... }
    moon.async(function()
        pcall(cluster.send, CmdEnum.FixedNodeId.MANAGER, "usermgr", "Usermgr.SendToUser",
            uid, handler_name, table.unpack(args))
    end)
end

local function report_boss_rank(guild_info)
    local bw = guild_info.boss_week
    if not bw then
        return
    end
    local join_num = 0
    for _ in pairs(bw.week_join_uids or {}) do
        join_num = join_num + 1
    end
    moon.async(function()
        pcall(cluster.send, 3004, "rank", "RankMgr.UpdateGuildBossRank", {
            rank_type = 801,
            guild_id = guild_info.guild_id,
            show_uid = guild_info.show_uid,
            name = guild_info.name,
            badge_char = guild_info.badge_char,
            total_score = bw.guild_week_score or 0,
            join_num = join_num,
            reach_ts = os.time(),
        })
    end)
end

local function is_all_buildings_max(guild_info)
    local b = guild_info.buildings or {}
    for id = 1, 5 do
        if (b[id] or 1) < 20 then
            return false
        end
    end
    return true
end

local function build_simple_info(info)
    local president = info.members and info.members[info.president_uid]
    local active_num = 0
    for _ in pairs(info.week_active_uids or {}) do
        active_num = active_num + 1
    end
    local main_hall_lv = (info.buildings and info.buildings[1]) or 1
    return {
        guild_id = info.guild_id,
        show_uid = info.show_uid or 0,
        name = info.name or "",
        badge_char = info.badge_char or "",
        level = info.level or 1,
        member_count = count_members(info),
        member_max_count = info.member_max_num or GuildDef.GetMainHallMaxMembers(main_hall_lv),
        online_count = count_online_members(info),
        week_activeness = info.week_activeness or 0,
        week_active_num = active_num,
        president_name = (president and president.nickname) or "",
        status = info.status or EGuildStatus.eGS_Normal,
        notice = info.notice or "",
        join_mode = info.join_mode or 0,
        min_level = info.min_level or GuildDef.GetBaseConst("CreateAccountLv", 10),
        badge_frame_id = info.badge_frame_id or 0,
        recruit_notice = info.recruit_notice or "",
    }
end

local sync_summary_to_mgr

local function complete_building_upgrade(info, op_name)
    local bid = info.upgrading_building_id or 0
    if bid < 1 or bid > 5 then
        info.upgrading_building_id = 0
        info.upgrade_end_ts = 0
        info.upgrade_total_sec = 0
        info.upgrade_assist_uids = {}
        return false
    end
    info.buildings = info.buildings or { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }
    local cur_lv = info.buildings[bid] or 1
    local max_lv = GuildDef.GetBuildingMaxLevel(bid)
    local new_lv = math.min(max_lv, cur_lv + 1)
    info.buildings[bid] = new_lv

    -- V11.2: 山门大殿(building[1])与宗门等级(info.level)完全解耦；升级大殿仅扩人数上限，不动宗门等级与经验
    if bid == 1 then
        info.member_max_num = GuildDef.GetMainHallMaxMembers(new_lv)
    end

    info.upgrading_building_id = 0
    info.upgrade_end_ts = 0
    info.upgrade_total_sec = 0
    info.upgrade_assist_uids = {}

    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_BuildingUpgrade, 0, op_name or "", 0, "", bid, new_lv)
    sync_summary_to_mgr(info)
    push_to_users(get_online_uids(info), "PBGuildBuildingUpgradeSyncCmd", {
        building_id = bid,
        new_level = new_lv,
        op_name = op_name or "",
        remain_fund = info.fund or 0,
        new_max_members = info.member_max_num or 30,
        upgrade_end_ts = 0,
        upgrade_total_sec = 0,
        assist_cnt = 0,
    })
    return true, bid, new_lv
end

local function check_finish_building_upgrade(info, now_ts)
    local bid = info.upgrading_building_id or 0
    local end_ts = info.upgrade_end_ts or 0
    if bid >= 1 and bid <= 5 and end_ts > 0 and (now_ts or os.time()) >= end_ts then
        local done, fbid, fnew_lv = complete_building_upgrade(info, "")
        return done, fbid, fnew_lv
    end
    return false
end

local function sync_summary_to_mgr_impl(info)
    local summary = build_simple_info(info)
    moon.async(function()
        pcall(cluster.send, CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.UpdateGuildSummary", summary)
    end)
    return summary
end

sync_summary_to_mgr = sync_summary_to_mgr_impl

local function check_roll_week(info, now_ts)
    local cur_week_id, elem_id, combo_id = GuildDef.GetBossWeekAffixes(now_ts)
    local changed = false
    if info.week_id ~= cur_week_id then
        info.week_id = cur_week_id
        info.week_activeness = 0
        info.week_active_uids = {}
        for _, m in pairs(info.members or {}) do
            m.week_contribute = 0
        end
        changed = true
    end
    if not info.boss_week or info.boss_week.week_id ~= cur_week_id then
        info.boss_week = {
            week_id = cur_week_id,
            elem_affix_id = elem_id,
            combo_affix_id = combo_id,
            guild_week_breaks = 0,
            guild_week_score = 0,
            week_join_uids = {},
        }
        changed = true
    end
    return changed
end

local function prune_lists(info, now_ts)
    local changed = false
    if info.apply_list then
        local keep = {}
        for _, item in ipairs(info.apply_list) do
            if (item.expire_ts or 0) > now_ts then
                keep[#keep + 1] = item
            else
                changed = true
            end
        end
        info.apply_list = keep
    end
    if info.restore_list then
        local keep = {}
        for _, item in ipairs(info.restore_list) do
            if (item.expire_ts or 0) > now_ts then
                keep[#keep + 1] = item
            else
                changed = true
            end
        end
        info.restore_list = keep
    end
    if info.pending_transfer and (info.pending_transfer.target_uid or 0) > 0 and (info.pending_transfer.expire_ts or 0) <= now_ts then
        info.pending_transfer = {}
        changed = true
    end
    return changed
end

local function add_member_internal(info, uid, nickname, account_lv, duty_id, duty_rights)
    local now = os.time()
    info.members[uid] = {
        uid = uid,
        nickname = nickname or get_user_nickname(uid),
        account_level = account_lv or get_user_account_lv(uid),
        duty_id = duty_id or EGuildDuty.eGD_Disciple,
        duty_rights = duty_rights or 0,
        duty_appoint_ts = (duty_id == EGuildDuty.eGD_Elder) and now or 0,
        join_ts = now,
        last_login_ts = now,
        online = true,
        week_contribute = 0,
        daily_expel_used = 0,
        daily_expel_reset = GuildDef.GetDayId(now),
    }
    pcall(ChatLogic.JoinGuildChannel, context.guild_id, uid)
end

local function start_maintenance_loop()
    moon.async(function()
        while true do
            moon.sleep(600000) -- 每 10 分钟巡检一次跨周、过期清理与 7 天离线自动移交
            local ok, err = xpcall(function()
                Guild.CheckOfflineAutoTransfer()
            end, debug.traceback)
            if not ok then
                moon.error("Guild maintenance loop error:", err)
            end
        end
    end)
end

-- ============================================================================
-- 生命周期: Create / Load
-- ============================================================================

---@param guild_id integer
---@param show_uid integer
---@param guild_name string
---@param badge_char string
---@param creator_uid integer
---@return table
function Guild.Create(guild_id, show_uid, guild_name, badge_char, creator_uid)
    local scope <close> = lock()
    context.guild_id = guild_id
    local now = os.time()
    local cur_week_id, elem_id, combo_id = GuildDef.GetBossWeekAffixes(now)

    local info = GuildDef.newPBGuildInfoDB()
    info.guild_id = guild_id
    info.show_uid = show_uid
    info.name = guild_name
    info.badge_char = badge_char
    info.level = 1
    info.exp = 0
    info.exp_overflow = 0
    info.fund = 0
    info.reserve_fund = 0
    info.president_uid = creator_uid
    info.build_ts = now
    info.status = EGuildStatus.eGS_Normal
    info.week_id = cur_week_id
    info.notice = ""
    info.buildings = { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }
    info.priority_building_id = 1
    info.member_max_num = GuildDef.GetMainHallMaxMembers(1)
    info.boss_week = {
        week_id = cur_week_id,
        elem_affix_id = elem_id,
        combo_affix_id = combo_id,
        guild_week_breaks = 0,
        guild_week_score = 0,
        week_join_uids = {},
    }

    local shop = GuildDef.newPBGuildShopDB()
    shop.guild_id = guild_id
    local bag = GuildDef.newPBGuildBagDB()
    bag.guild_id = guild_id
    local rec = GuildDef.newPBGuildRecordDB()
    rec.guild_id = guild_id

    scripts.GuildModel.Create({
        GuildInfo = info,
        GuildShop = shop,
        GuildBag = bag,
        GuildRecord = rec,
    })

    -- 创建宗门聊天频道（容错：聊天节点未启动时不阻断建宗）
    pcall(ChatLogic.newGuildChannel, guild_id)

    local creator_name = get_user_nickname(creator_uid)
    local creator_lv = get_user_account_lv(creator_uid)
    add_member_internal(info, creator_uid, creator_name, creator_lv, EGuildDuty.eGD_President, ALL_RIGHTS_MASK)
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Create, creator_uid, creator_name, 0, "", show_uid, 0, guild_name)

    -- 建宗属低频高危操作，强制立即同步落盘
    local ok, err = xpcall(function()
        scripts.GuildModel.Save(false)
    end, debug.traceback)
    if not ok then
        moon.error("Guild.Create immediate save failed:", err)
        return { code = ErrorCode.CreateGuildDataSaveErr, error = tostring(err) }
    end

    start_maintenance_loop()
    local summary = sync_summary_to_mgr(info)
    return { code = ErrorCode.None, summary = summary }
end

---@param guild_id integer
---@param addr_guild integer
function Guild.Load(guild_id, addr_guild)
    local scope <close> = lock()
    context.guild_id = guild_id
    if scripts.GuildModel.Get() then
        return scripts.GuildModel.Get()
    end

    local data = {
        GuildInfo = Database.load_guildinfo(context.addr_db_game, guild_id),
        GuildShop = Database.load_guildshop(context.addr_db_game, guild_id) or GuildDef.newPBGuildShopDB(),
        GuildBag = Database.load_guildbag(context.addr_db_game, guild_id) or GuildDef.newPBGuildBagDB(),
        GuildRecord = Database.load_guildrecord(context.addr_db_game, guild_id) or GuildDef.newPBGuildRecordDB(),
    }
    if not data.GuildInfo then
        moon.error("Guild.Load failed: GuildInfo not found, guild_id:", guild_id)
        return nil, ErrorCode.GuildDataCorrupted
    end
    data.GuildShop.guild_id = guild_id
    data.GuildBag.guild_id = guild_id
    data.GuildRecord.guild_id = guild_id
    GuildDef.EnsureGuildInfoDefaults(data.GuildInfo, os.time())

    scripts.GuildModel.Create(data)
    context.batch_invoke_throw("Init")
    context.batch_invoke_throw("Start")

    if data.GuildInfo.status == EGuildStatus.eGS_Normal then
        pcall(ChatLogic.newGuildChannel, guild_id)
        start_maintenance_loop()
    end

    local summary = build_simple_info(data.GuildInfo)
    local member_uids = (data.GuildInfo.status == EGuildStatus.eGS_Normal) and get_all_member_uids(data.GuildInfo) or {}
    cluster.send(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.GuildLoad", guild_id, addr_guild, summary, member_uids)
    return data
end

-- ============================================================================
-- 查询接口
-- ============================================================================

function Guild.GetSimpleInfo()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info then return nil end
    return build_simple_info(info)
end

function Guild.GetBuildingLevels()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info then return { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 } end
    return table.copy(info.buildings or { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 })
end

function Guild.GetShopMeta()
    return scripts.GuildShop.GetShopMeta()
end

function Guild.GetBossBuffInfo()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info then
        return { code = ErrorCode.GuildNotExist }
    end
    check_roll_week(info, os.time())
    local b = info.buildings or {}
    local tower_lv = b[EGuildBuildingType.eGB_DemonTower] or 1
    local altar_lv = b[EGuildBuildingType.eGB_SpiritAltar] or 1
    local tower_cfg = GuildDef.GetBuildingCfg(EGuildBuildingType.eGB_DemonTower, tower_lv)
    local altar_cfg = GuildDef.GetBuildingCfg(EGuildBuildingType.eGB_SpiritAltar, altar_lv)
    return {
        code = ErrorCode.None,
        guild_id = info.guild_id,
        week_id = info.boss_week.week_id,
        elem_affix_id = info.boss_week.elem_affix_id,
        combo_affix_id = info.boss_week.combo_affix_id,
        demon_tower_lv = tower_lv,
        spirit_altar_lv = altar_lv,
        break_bonus_bp = (tower_cfg and tower_cfg.param1) or (tower_lv * 100),
        revive_speedup_ms = (altar_cfg and altar_cfg.param1) or (altar_lv * 200),
    }
end

function Guild.GetBossMilestoneContext()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info then
        return { code = ErrorCode.GuildNotExist }
    end
    check_roll_week(info, os.time())
    local b = info.buildings or {}
    return {
        code = ErrorCode.None,
        week_id = info.boss_week.week_id,
        demon_tower_lv = b[EGuildBuildingType.eGB_DemonTower] or 1,
        max_members = info.member_max_num or GuildDef.GetMainHallMaxMembers((b[1] or 1)),
        guild_week_breaks = info.boss_week.guild_week_breaks or 0,
        guild_week_score = info.boss_week.guild_week_score or 0,
    }
end

function Guild.GetDetail(uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if check_roll_week(info, os.time()) or prune_lists(info, os.time()) then
        scripts.GuildModel.MutGetGuildInfoDB()
    end
    local now_ts = os.time()
    local b_changed = check_finish_building_upgrade(info, now_ts)
    local daily_cat, cat_changed = scripts.GuildTreasury.EnsureDailyDonateCategory(info, now_ts)
    if b_changed or cat_changed then
        scripts.GuildModel.MutGetGuildInfoDB()
    end
    local member = info.members[uid]
    if not member then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local self_assisted = false
    for _, auid in ipairs(info.upgrade_assist_uids or {}) do
        if auid == uid then
            self_assisted = true
            break
        end
    end
    -- V11.2: 同步当前宗门鉴宝架在架列表（按 shelf_id 倒序，最多 50 条）
    local shelves_out = {}
    local shelf_map = ensure_appraise_state(info)
    if shelf_map then
        for _, srow in pairs(shelf_map) do
            shelves_out[#shelves_out + 1] = srow
        end
        table.sort(shelves_out, function(a, b) return (a.shelf_id or 0) > (b.shelf_id or 0) end)
        while #shelves_out > 50 do
            shelves_out[#shelves_out] = nil
        end
    end

    -- V11.2: 同步今日同门卦榜（按热度倒序，最多 30 条）
    local board_out = {}
    local cur_day = GuildDef.GetDayId(now_ts)
    if (info.divination_day_id or 0) == cur_day and context.divination_board then
        local my_interacts = context.divination_interacts and context.divination_interacts[uid]
        local my_targets = my_interacts and my_interacts.targets or nil
        for _, brow in pairs(context.divination_board) do
            board_out[#board_out + 1] = {
                uid = brow.uid or 0,
                name = brow.name or "",
                fortune_id = brow.fortune_id or 1,
                incense_likes = brow.incense_likes or 0,
                peace_incense_cnt = brow.peace_incense_cnt or 0,
                acted = (my_targets and my_targets[brow.uid]) and true or false,
                linked = false,
            }
        end
        table.sort(board_out, function(a, b)
            local ha = (a.incense_likes or 0) + (a.peace_incense_cnt or 0)
            local hb = (b.incense_likes or 0) + (b.peace_incense_cnt or 0)
            if ha ~= hb then return ha > hb end
            return (a.uid or 0) < (b.uid or 0)
        end)
        while #board_out > 30 do
            board_out[#board_out] = nil
        end
    end

    return {
        code = ErrorCode.None,
        info = build_simple_info(info),
        exp = info.exp or 0,
        exp_overflow = info.exp_overflow or 0,
        fund = info.fund or 0,
        reserve_fund = info.reserve_fund or 0,
        buildings = table.copy(info.buildings or { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }),
        priority_building_id = info.priority_building_id or 1,
        boss_week = {
            week_id = info.boss_week.week_id,
            elem_affix_id = info.boss_week.elem_affix_id,
            combo_affix_id = info.boss_week.combo_affix_id,
            guild_week_breaks = info.boss_week.guild_week_breaks or 0,
            guild_week_score = info.boss_week.guild_week_score or 0,
        },
        my_duty = member.duty_id,
        my_rights = (member.duty_id == EGuildDuty.eGD_President) and ALL_RIGHTS_MASK or (member.duty_rights or 0),
        week_boss_score = info.boss_week.guild_week_score or 0,
        pending_transfer = (info.pending_transfer and (info.pending_transfer.target_uid or 0) > 0) and info.pending_transfer or nil,
        upgrading_building_id = info.upgrading_building_id or 0,
        upgrade_end_ts = info.upgrade_end_ts or 0,
        upgrade_total_sec = info.upgrade_total_sec or 0,
        upgrade_assist_cnt = #(info.upgrade_assist_uids or {}),
        self_assisted_upgrade = self_assisted,
        daily_donate_cat_id = daily_cat or 1,
        unlocked_badge_frames = info.unlocked_badge_frames or {},
        recruit_notice = info.recruit_notice or "",
        supply_stipend_tier = info.supply_stipend_tier or 0,
        divination_resonance_pts = info.divination_resonance_pts or 0,
        appraise_shelves = shelves_out,
        divination_board = board_out,
    }
end

function Guild.GetDailyDonateCategory()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local cat_id, changed = scripts.GuildTreasury.EnsureDailyDonateCategory(info, os.time())
    if changed then
        scripts.GuildModel.MutGetGuildInfoDB()
    end
    return { code = ErrorCode.None, cat_id = cat_id }
end

function Guild.GetMembers(page, page_size, sort_by)
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    page = math.max(1, tonumber(page) or 1)
    page_size = math.max(1, math.min(50, tonumber(page_size) or 30))
    local arr = {}
    for _, m in pairs(info.members or {}) do
        arr[#arr + 1] = m
    end
    table.sort(arr, function(a, b)
        if sort_by == 1 and a.week_contribute ~= b.week_contribute then
            return (a.week_contribute or 0) > (b.week_contribute or 0)
        end
        if a.duty_id ~= b.duty_id then
            return (a.duty_id or 3) < (b.duty_id or 3)
        end
        if a.online ~= b.online then
            return a.online and not b.online
        end
        return (a.week_contribute or 0) > (b.week_contribute or 0)
    end)
    local total = #arr
    local start_idx = (page - 1) * page_size + 1
    local out = {}
    for i = start_idx, math.min(total, start_idx + page_size - 1) do
        out[#out + 1] = arr[i]
    end
    return { code = ErrorCode.None, list = out, total = total }
end

function Guild.GetApplyList(uid)
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local member = info.members[uid]
    if not GuildDef.HasRight(member, EGuildRightBit.eGR_Approve) then
        return { code = ErrorCode.GuildNoPermission }
    end
    prune_lists(info, os.time())
    return { code = ErrorCode.None, list = info.apply_list or {} }
end

function Guild.GetRecords(page, page_size)
    local list, total = scripts.GuildRecord.GetRecords(page, page_size)
    return { code = ErrorCode.None, list = list, total = total }
end

function Guild.MemberOnline(uid, online, nickname, account_lv)
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or not info.members[uid] then
        return
    end
    local now = os.time()
    local m = info.members[uid]
    m.online = online and true or false
    m.last_login_ts = now
    if nickname and nickname ~= "" then
        m.nickname = nickname
    end
    if account_lv and account_lv > 0 then
        m.account_level = account_lv
    end
    if m.online then
        check_roll_week(info, now)
        info.week_active_uids = info.week_active_uids or {}
        info.week_active_uids[uid] = true
        if GuildDef.HasRight(m, EGuildRightBit.eGR_Approve) and #(info.apply_list or {}) > 0 then
            push_to_users({ uid }, "PBGuildApplyNotifySyncCmd", { pending_count = #info.apply_list })
        end
    end
    scripts.GuildModel.MutGetGuildInfoDB()
end

-- ============================================================================
-- 入宗申请 / 审批 / 邀请
-- ============================================================================

function Guild.ApplyJoin(uid, nickname, account_lv)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if info.members[uid] then
        return { code = ErrorCode.GuildAlreadyInGuild }
    end
    local join_mode = info.join_mode or 0
    if join_mode == 2 then -- 关闭招新
        return { code = ErrorCode.OperationNotPermit }
    end
    local lv = account_lv or get_user_account_lv(uid)
    local min_lv = info.min_level or GuildDef.GetBaseConst("CreateAccountLv", 10)
    if lv < min_lv then
        return { code = ErrorCode.OperationNotPermit }
    end
    local now = os.time()
    prune_lists(info, now)
    -- 自由加入模式直接通过
    if join_mode == 1 then
        if count_members(info) >= (info.member_max_num or 30) then
            return { code = ErrorCode.GuildFull }
        end
        local cas_res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.TryBindUserGuild", uid, context.guild_id)
        if not cas_res or cas_res.code ~= ErrorCode.None then
            return { code = (cas_res and cas_res.code) or ErrorCode.GuildAlreadyInGuild }
        end
        local final_name = nickname or get_user_nickname(uid)
        add_member_internal(info, uid, final_name, lv, EGuildDuty.eGD_Disciple, 0)
        scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Join, uid, final_name, uid, final_name)
        sync_summary_to_mgr(info)
        notify_user_event(uid, "GuildProxy.OnGuildJoined",
            info.guild_id, info.name, info.badge_char, info.show_uid, EGuildDuty.eGD_Disciple, info.badge_frame_id or 0)
        return { code = ErrorCode.None, auto_joined = true }
    end
    info.apply_list = info.apply_list or {}
    for _, item in ipairs(info.apply_list) do
        if item.uid == uid then
            return { code = ErrorCode.None } -- 幂等
        end
    end
    local max_q = GuildDef.GetBaseConst("MaxGuildApplyCnt", 50)
    if #info.apply_list >= max_q then
        return { code = ErrorCode.GuildFull }
    end
    local expire_sec = GuildDef.GetBaseConst("ApplyExpireSec", 259200)
    info.apply_list[#info.apply_list + 1] = {
        uid = uid,
        nickname = nickname or get_user_nickname(uid),
        account_level = lv,
        apply_ts = now,
        expire_ts = now + expire_sec,
    }
    -- 推送申请红点给在线有审批权的宗主/副宗主/长老
    push_apply_count(info)
    return { code = ErrorCode.None }
end

function Guild.BatchAnswerApply(op_uid, agree)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not GuildDef.HasRight(op, EGuildRightBit.eGR_Approve) then
        return { code = ErrorCode.GuildNoPermission }
    end
    prune_lists(info, os.time())
    local list = info.apply_list or {}
    if not agree then
        local cnt = #list
        info.apply_list = {}
        push_apply_count(info)
        return { code = ErrorCode.None, processed_cnt = cnt }
    end
    local processed = 0
    local remaining = {}
    for _, entry in ipairs(list) do
        if count_members(info) >= (info.member_max_num or 30) then
            remaining[#remaining + 1] = entry
        else
            local cas_res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.TryBindUserGuild", entry.uid, context.guild_id)
            if cas_res and cas_res.code == ErrorCode.None then
                add_member_internal(info, entry.uid, entry.nickname, entry.account_level, EGuildDuty.eGD_Disciple, 0)
                scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Join, op_uid, op.nickname, entry.uid, entry.nickname)
                notify_user_event(entry.uid, "GuildProxy.OnGuildJoined",
                    info.guild_id, info.name, info.badge_char, info.show_uid, EGuildDuty.eGD_Disciple, info.badge_frame_id or 0)
                processed = processed + 1
            end
        end
    end
    info.apply_list = remaining
    push_apply_count(info)
    if processed > 0 then
        sync_summary_to_mgr(info)
    end
    return { code = ErrorCode.None, processed_cnt = processed }
end

function Guild.AnswerApply(op_uid, target_uid, agree)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not GuildDef.HasRight(op, EGuildRightBit.eGR_Approve) then
        return { code = ErrorCode.GuildNoPermission }
    end
    local now = os.time()
    prune_lists(info, now)

    local idx, entry = nil, nil
    for i, item in ipairs(info.apply_list or {}) do
        if item.uid == target_uid then
            idx, entry = i, item
            break
        end
    end
    if not idx or not entry then
        return { code = ErrorCode.GuildApplyNotFound }
    end
    if not agree then
        table.remove(info.apply_list, idx)
        push_apply_count(info)
        return { code = ErrorCode.None }
    end
    if count_members(info) >= (info.member_max_num or 30) then
        return { code = ErrorCode.GuildFull }
    end

    -- 原子 CAS 防止多宗同时审批通过
    local cas_res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.TryBindUserGuild", target_uid, context.guild_id)
    if not cas_res or cas_res.code ~= ErrorCode.None then
        table.remove(info.apply_list, idx)
        push_apply_count(info)
        return { code = (cas_res and cas_res.code) or ErrorCode.GuildAlreadyInGuild }
    end

    table.remove(info.apply_list, idx)
    push_apply_count(info)
    add_member_internal(info, target_uid, entry.nickname, entry.account_level, EGuildDuty.eGD_Disciple, 0)
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Join, op_uid, op.nickname, target_uid, entry.nickname)
    sync_summary_to_mgr(info)
    notify_user_event(target_uid, "GuildProxy.OnGuildJoined",
        info.guild_id, info.name, info.badge_char, info.show_uid, EGuildDuty.eGD_Disciple, info.badge_frame_id or 0)
    return { code = ErrorCode.None }
end

function Guild.Invite(op_uid, target_uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not GuildDef.HasRight(op, EGuildRightBit.eGR_Invite) then
        return { code = ErrorCode.GuildNoPermission }
    end
    if info.members[target_uid] then
        return { code = ErrorCode.GuildAlreadyInGuild }
    end
    local now = os.time()
    local expire_sec = GuildDef.GetBaseConst("InviteExpireSec", 604800)
    return {
        code = ErrorCode.None,
        invite = {
            guild_id = info.guild_id,
            show_uid = info.show_uid or 0,
            guild_name = info.name or "",
            badge_char = info.badge_char or "",
            guild_level = info.level or 1,
            inviter_uid = op_uid,
            inviter_name = op.nickname or "",
            invite_ts = now,
            expire_ts = now + expire_sec,
        },
    }
end

function Guild.AcceptInvite(uid, nickname, account_lv)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if info.members[uid] then
        return { code = ErrorCode.GuildAlreadyInGuild }
    end
    if count_members(info) >= (info.member_max_num or 30) then
        return { code = ErrorCode.GuildFull }
    end
    local cas_res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.TryBindUserGuild", uid, context.guild_id)
    if not cas_res or cas_res.code ~= ErrorCode.None then
        return { code = (cas_res and cas_res.code) or ErrorCode.GuildAlreadyInGuild }
    end
    add_member_internal(info, uid, nickname, account_lv, EGuildDuty.eGD_Disciple, 0)
    scripts.GuildRecord.MemberJoin(uid, nickname)
    sync_summary_to_mgr(info)
    return {
        code = ErrorCode.None,
        guild_id = info.guild_id,
        guild_name = info.name,
        badge_char = info.badge_char,
        show_uid = info.show_uid,
        duty_id = EGuildDuty.eGD_Disciple,
        badge_frame_id = info.badge_frame_id or 0,
    }
end

-- ============================================================================
-- 职务 / 权限 / 公告 / 徽字 / 改名 / 转让 / 踢人 / 误踢恢复 / 退宗 / 解散
-- ============================================================================

function Guild.SetElder(op_uid, target_uid, appoint)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local target = info.members[target_uid]
    if not target or target_uid == op_uid then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local now = os.time()
    if appoint then
        if target.duty_id == EGuildDuty.eGD_Elder then
            return { code = ErrorCode.None }
        end
        local max_elders = GuildDef.GetBaseConst("MaxElderCount", 3)
        if count_elders(info) >= max_elders then
            return { code = ErrorCode.GuildElderLimitReached }
        end
        target.duty_id = EGuildDuty.eGD_Elder
        target.duty_rights = DEFAULT_ELDER_RIGHTS
        target.duty_appoint_ts = now
    else
        target.duty_id = EGuildDuty.eGD_Disciple
        target.duty_rights = 0
        target.duty_appoint_ts = 0
    end
    local op = info.members[op_uid]
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_DutyChange, op_uid, op and op.nickname or "",
        target_uid, target.nickname, target.duty_id, 0)
    notify_user_event(target_uid, "GuildProxy.OnGuildDutyChanged", target.duty_id)
    push_to_users(get_online_uids(info), "PBGuildMemberChangeSyncCmd", { op = 2, member = target })
    return { code = ErrorCode.None }
end

function Guild.SetVicePresident(op_uid, target_uid, appoint)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local target = info.members[target_uid]
    if not target or target_uid == op_uid then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local now = os.time()
    if appoint then
        if target.duty_id == EGuildDuty.eGD_VicePresident then
            return { code = ErrorCode.None }
        end
        local max_vice = GuildDef.GetMaxViceCount(info.level or 1)
        if count_vice_presidents(info) >= max_vice then
            return { code = ErrorCode.GuildElderLimitReached }
        end
        target.duty_id = EGuildDuty.eGD_VicePresident
        target.duty_rights = ALL_RIGHTS_MASK
        target.duty_appoint_ts = now
    else
        target.duty_id = EGuildDuty.eGD_Disciple
        target.duty_rights = 0
        target.duty_appoint_ts = 0
    end
    local op = info.members[op_uid]
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_DutyChange, op_uid, op and op.nickname or "",
        target_uid, target.nickname, target.duty_id, 0)
    notify_user_event(target_uid, "GuildProxy.OnGuildDutyChanged", target.duty_id)
    push_to_users(get_online_uids(info), "PBGuildMemberChangeSyncCmd", { op = 2, member = target })
    return { code = ErrorCode.None }
end

function Guild.ModifyJoinSetting(op_uid, join_mode, min_level, recruit_notice)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not op or (op_uid ~= info.president_uid and op.duty_id ~= EGuildDuty.eGD_VicePresident) then
        return { code = ErrorCode.GuildNoPermission }
    end
    local jm = tonumber(join_mode) or 0
    if jm < 0 or jm > 2 then
        jm = 0
    end
    local ml = math.max(1, math.min(200, tonumber(min_level) or 10))
    if recruit_notice ~= nil then
        local rn = tostring(recruit_notice)
        local ok, reason = WordFilter.ValidateNotice(rn, 40)
        if not ok then
            return { code = ErrorCode.GuildNoticeSensitive, error = reason }
        end
        info.recruit_notice = rn
    end
    info.join_mode = jm
    info.min_level = ml
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_JoinSettingChange, op_uid, op.nickname or "", 0, "", jm, ml)
    sync_summary_to_mgr(info)
    return { code = ErrorCode.None, join_mode = jm, min_level = ml, recruit_notice = info.recruit_notice or "" }
end

function Guild.SetRights(op_uid, target_uid, rights_mask)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local target = info.members[target_uid]
    if not target or (target.duty_id ~= EGuildDuty.eGD_Elder and target.duty_id ~= EGuildDuty.eGD_VicePresident) then
        return { code = ErrorCode.GuildNoPermission }
    end
    target.duty_rights = (tonumber(rights_mask) or 0) & ALL_RIGHTS_MASK
    push_to_users(get_online_uids(info), "PBGuildMemberChangeSyncCmd", { op = 2, member = target })
    return { code = ErrorCode.None }
end

function Guild.ModifyNotice(op_uid, notice)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    local op = info and info.members[op_uid]
    if not GuildDef.HasRight(op, EGuildRightBit.eGR_Notice) then
        return { code = ErrorCode.GuildNoPermission }
    end
    local ok, reason = WordFilter.ValidateNotice(notice or "", 60)
    if not ok then
        return { code = ErrorCode.GuildNoticeSensitive, error = reason }
    end
    info.notice = notice or ""
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_NoticeChange, op_uid, op.nickname, 0, "", 0, 0, info.notice)
    sync_summary_to_mgr(info)
    return { code = ErrorCode.None, notice = info.notice }
end

function Guild.ModifyBadge(op_uid, new_badge_char, badge_frame_id)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local ok, reason = WordFilter.ValidateBadgeChar(new_badge_char)
    if not ok then
        return { code = (reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid }
    end
    local fid = tonumber(badge_frame_id) or 0
    if fid ~= 0 then
        local unlocked = false
        for _, ufid in ipairs(info.unlocked_badge_frames or {}) do
            if ufid == fid then
                unlocked = true
                break
            end
        end
        if not unlocked then
            return { code = ErrorCode.OperationNotPermit }
        end
    end
    info.badge_char = new_badge_char
    info.badge_frame_id = fid
    local op = info.members[op_uid]
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_ChangeBadge, op_uid, op and op.nickname or "", 0, "", fid, 0, new_badge_char)
    scripts.GuildModel.Save(false)
    local summary = sync_summary_to_mgr(info)
    for uid in pairs(info.members) do
        notify_user_event(uid, "GuildProxy.OnGuildMetaUpdated", info.name, info.badge_char, info.badge_frame_id)
    end
    push_to_users(get_online_uids(info), "PBGuildInfoSyncCmd", {
        info = summary, exp = info.exp, exp_overflow = info.exp_overflow, fund = info.fund, reserve_fund = info.reserve_fund,
    })
    return { code = ErrorCode.None }
end

function Guild.ModifyName(op_uid, new_name)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local addr_namemgr = moon.queryservice("guildnamemgr")
    if not addr_namemgr or addr_namemgr == 0 then
        -- manager 节点的 guildnamemgr 需跨集群调用
        local res, err = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildnamemgr", "GuildNameMgr.Rename", context.guild_id, new_name)
        if not res or res.code ~= ErrorCode.None then
            return { code = (res and res.code) or ErrorCode.ServerInternalError, error = err or (res and res.error) }
        end
    else
        local res = moon.call("lua", addr_namemgr, "GuildNameMgr.Rename", context.guild_id, new_name)
        if not res or res.code ~= ErrorCode.None then
            return { code = (res and res.code) or ErrorCode.ServerInternalError }
        end
    end
    info.name = new_name
    local op = info.members[op_uid]
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Rename, op_uid, op and op.nickname or "", 0, "", 0, 0, new_name)
    scripts.GuildModel.Save(false) -- 低频高危立即同步落盘
    local summary = sync_summary_to_mgr(info)
    for uid in pairs(info.members) do
        notify_user_event(uid, "GuildProxy.OnGuildMetaUpdated", info.name, info.badge_char, info.badge_frame_id)
    end
    push_to_users(get_online_uids(info), "PBGuildInfoSyncCmd", {
        info = summary, exp = info.exp, exp_overflow = info.exp_overflow, fund = info.fund, reserve_fund = info.reserve_fund,
    })
    return { code = ErrorCode.None, new_name = new_name }
end

function Guild.ForceRename()
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildnamemgr", "GuildNameMgr.ForceRename", context.guild_id)
    if not res or res.code ~= ErrorCode.None then
        return { code = (res and res.code) or ErrorCode.ServerInternalError }
    end
    info.name = res.new_name
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_ForceRename, 0, "SYSTEM", info.president_uid, "", 0, 0, res.new_name)
    scripts.GuildModel.Save(false)
    sync_summary_to_mgr(info)
    send_mail_template({ info.president_uid }, 2000034, res.new_name)
    for uid in pairs(info.members) do
        notify_user_event(uid, "GuildProxy.OnGuildMetaUpdated", info.name, info.badge_char, info.badge_frame_id)
    end
    return { code = ErrorCode.None, new_name = res.new_name }
end

function Guild.Expel(op_uid, target_uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    local target = info.members[target_uid]
    if not op then
        return { code = ErrorCode.GuildNoPermission }
    end
    if not target then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    if target_uid == info.president_uid or target_uid == op_uid then
        return { code = ErrorCode.GuildCannotExpelPresident }
    end
    local now = os.time()
    local day_id = GuildDef.GetDayId(now)
    if op_uid ~= info.president_uid then
        if not GuildDef.HasRight(op, EGuildRightBit.eGR_Expel) then
            return { code = ErrorCode.GuildNoPermission }
        end
        if target.duty_id ~= EGuildDuty.eGD_Disciple then
            return { code = ErrorCode.GuildNoPermission }
        end
        if op.daily_expel_reset ~= day_id then
            op.daily_expel_reset = day_id
            op.daily_expel_used = 0
        end
        local limit = (op.duty_id == EGuildDuty.eGD_VicePresident)
            and GuildDef.GetBaseConst("ViceDailyExpelLimit", 5)
            or GuildDef.GetBaseConst("ElderDailyExpelLimit", 3)
        if (op.daily_expel_used or 0) >= limit then
            return { code = ErrorCode.GuildExpelDailyLimit }
        end
        op.daily_expel_used = (op.daily_expel_used or 0) + 1
    end

    local target_nick = target.nickname or ""
    if info.pending_transfer and (info.pending_transfer.target_uid or 0) == target_uid then
        info.pending_transfer = {}
    end
    local unlocked_uniqids = {}
    if info.appraise_shelf then
        local refund_fee = 0
        for sid, row in pairs(info.appraise_shelf) do
            if row and row.owner_uid == target_uid then
                if (row.item_uniq_id or 0) > 0 then
                    unlocked_uniqids[#unlocked_uniqids + 1] = row.item_uniq_id
                end
                if row.status == 0 and (row.prepaid_fee or 0) > 0 then
                    refund_fee = refund_fee + row.prepaid_fee
                end
                info.appraise_shelf[sid] = nil
            end
        end
        if refund_fee > 0 then
            send_mail_template({ target_uid }, 2000033, info.name or "", { { config_id = 1, item_count = refund_fee } })
        end
    end
    info.members[target_uid] = nil
    cluster.send(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.UnbindUserGuild", target_uid, context.guild_id)
    pcall(ChatLogic.LeaveGuildChannel, context.guild_id, target_uid)
    scripts.GuildRecord.ExpelQuit(op_uid, target_uid, op.nickname, target_nick)
    sync_summary_to_mgr(info)

    local cooldown_until = now + GuildDef.GetBaseConst("JoinCooldownSec", 86400)
    send_mail_template({ target_uid }, 2000032, info.name)
    notify_user_event(target_uid, "GuildProxy.OnGuildKicked", info.name, cooldown_until, unlocked_uniqids)
    return { code = ErrorCode.None }
end

function Guild.Restore(_op_uid, _target_uid)
    -- V9.0: 24h 误踢恢复功能已废弃，保留接口兼容协议返回过期/不可用
    return { code = ErrorCode.GuildRestoreExpired }
end

function Guild.Quit(uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if info.president_uid == uid then
        return { code = ErrorCode.GuildPresidentCannotQuit }
    end
    local m = info.members[uid]
    if not m then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    if info.pending_transfer and (info.pending_transfer.target_uid or 0) == uid then
        info.pending_transfer = {}
    end
    local unlocked_uniqids = {}
    if info.appraise_shelf then
        local refund_fee = 0
        for sid, row in pairs(info.appraise_shelf) do
            if row and row.owner_uid == uid then
                if (row.item_uniq_id or 0) > 0 then
                    unlocked_uniqids[#unlocked_uniqids + 1] = row.item_uniq_id
                end
                if row.status == 0 and (row.prepaid_fee or 0) > 0 then
                    refund_fee = refund_fee + row.prepaid_fee
                end
                info.appraise_shelf[sid] = nil
            end
        end
        if refund_fee > 0 then
            send_mail_template({ uid }, 2000033, info.name or "", { { config_id = 1, item_count = refund_fee } })
        end
    end
    info.members[uid] = nil
    cluster.send(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.UnbindUserGuild", uid, context.guild_id)
    pcall(ChatLogic.LeaveGuildChannel, context.guild_id, uid)
    scripts.GuildRecord.MemberQuit(uid, m.nickname)
    sync_summary_to_mgr(info)
    return { code = ErrorCode.None, unlocked_uniqids = unlocked_uniqids }
end

function Guild.Dismiss(op_uid, confirm_name)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    if confirm_name ~= info.name then
        return { code = ErrorCode.GuildDismissNameMismatch }
    end
    -- 二期战场保护：若处于战场匹配/开战中返 1067
    if context.in_guild_war then
        return { code = ErrorCode.GuildDismissBlockedInWar }
    end
    local ok_war, in_active_war = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "guildwarmgr", "IsGuildInActiveWar", context.guild_id)
    if ok_war and in_active_war then
        return { code = ErrorCode.GuildDismissBlockedInWar }
    end

    local member_uids = get_all_member_uids(info)
    local guild_name = info.name
    info.status = EGuildStatus.eGS_Destroy
    info.members = {}
    info.apply_list = {}
    info.restore_list = {}
    local refunded_shelves = {}
    local user_unlocks = {}
    if info.appraise_shelf then
        for _, row in pairs(info.appraise_shelf) do
            if row and (row.owner_uid or 0) > 0 then
                if (row.item_uniq_id or 0) > 0 then
                    user_unlocks[row.owner_uid] = user_unlocks[row.owner_uid] or {}
                    table.insert(user_unlocks[row.owner_uid], row.item_uniq_id)
                end
                if row.status == 0 and (row.prepaid_fee or 0) > 0 then
                    refunded_shelves[#refunded_shelves + 1] = { uid = row.owner_uid, fee = row.prepaid_fee, uniq = row.item_uniq_id or 0 }
                end
            end
        end
        info.appraise_shelf = {}
    end
    info.pending_transfer = {}
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Dismiss, op_uid, "", 0, "", 0, 0, guild_name)
    scripts.GuildModel.Save(false) -- 低频高危立即同步落盘

    pcall(ChatLogic.RemoveGuildChannel, context.guild_id)
    cluster.send(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.OnGuildDismissed", context.guild_id, member_uids)
    send_mail_template(member_uids, 2000033, guild_name)
    for _, rf in ipairs(refunded_shelves) do
        send_mail_template({ rf.uid }, 2000033, guild_name, { { config_id = 1, item_count = rf.fee } })
    end
    for _, uid in ipairs(member_uids) do
        notify_user_event(uid, "GuildProxy.OnGuildDismissed", guild_name, user_unlocks[uid])
    end
    moon.timeout(1500, function()
        moon.quit()
    end)
    return { code = ErrorCode.None }
end

function Guild.Transfer(op_uid, target_uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.president_uid ~= op_uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    local target = info.members[target_uid]
    if not target or target_uid == op_uid then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local now = os.time()
    local week_id = GuildDef.GetWeekId(now)
    if info.last_transfer_week_id == week_id then
        return { code = ErrorCode.GuildTransferWeeklyLimit }
    end
    local active_days = GuildDef.GetBaseConst("TransferTargetActiveDays", 7)
    if (now - (target.last_login_ts or 0)) > active_days * 86400 and not target.online then
        return { code = ErrorCode.GuildTransferTargetInactive }
    end
    local expire_sec = GuildDef.GetBaseConst("TransferExpireSec", 604800)
    info.pending_transfer = {
        target_uid = target_uid,
        start_ts = now,
        expire_ts = now + expire_sec,
    }
    return { code = ErrorCode.None }
end

function Guild.AnswerTransfer(uid, accept)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local now = os.time()
    prune_lists(info, now)
    local pt = info.pending_transfer
    if not pt or pt.target_uid ~= uid then
        return { code = ErrorCode.GuildNoPermission }
    end
    if not accept then
        info.pending_transfer = {}
        return { code = ErrorCode.None }
    end
    local old_leader_uid = info.president_uid
    local old_leader = info.members[old_leader_uid]
    local new_leader = info.members[uid]
    if not new_leader then
        info.pending_transfer = {}
        return { code = ErrorCode.GuildMemberNotExist }
    end
    if old_leader then
        old_leader.duty_id = EGuildDuty.eGD_Disciple
        old_leader.duty_rights = 0
    end
    new_leader.duty_id = EGuildDuty.eGD_President
    new_leader.duty_rights = ALL_RIGHTS_MASK
    info.president_uid = uid
    info.last_transfer_week_id = GuildDef.GetWeekId(now)
    info.pending_transfer = {}
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Transfer, old_leader_uid,
        old_leader and old_leader.nickname or "", uid, new_leader.nickname)
    scripts.GuildModel.Save(false) -- 低频高危立即同步落盘
    sync_summary_to_mgr(info)
    if old_leader then
        notify_user_event(old_leader_uid, "GuildProxy.OnGuildDutyChanged", EGuildDuty.eGD_Disciple)
    end
    notify_user_event(uid, "GuildProxy.OnGuildDutyChanged", EGuildDuty.eGD_President)
    return { code = ErrorCode.None }
end

function Guild.CheckOfflineAutoTransfer()
    local scope <close> = lock()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return
    end
    local now = os.time()
    local changed = check_roll_week(info, now) or prune_lists(info, now)
    if check_finish_building_upgrade(info, now) then
        changed = true
    end
    local leader = info.members[info.president_uid]
    if not leader then
        return
    end
    local offline_days = GuildDef.GetBaseConst("OfflineAutoTransferDays", 7)
    if leader.online or (now - (leader.last_login_ts or 0)) < offline_days * 86400 then
        if changed then scripts.GuildModel.MutGetGuildInfoDB() end
        return
    end

    -- V9.0 离线 >= 7 天自动移交顺位: 副宗主 > 长老 > 弟子
    local succ_active_sec = GuildDef.GetBaseConst("OfflineSuccessorActiveDays", 3) * 86400
    local best_vice, best_elder, best_disciple = nil, nil, nil
    for uid, m in pairs(info.members) do
        if uid ~= info.president_uid then
            local is_active = m.online or ((now - (m.last_login_ts or 0)) <= succ_active_sec)
            if is_active then
                local function better_than(cur)
                    return (not cur)
                        or (m.week_contribute or 0) > (cur.week_contribute or 0)
                        or ((m.week_contribute or 0) == (cur.week_contribute or 0) and (m.join_ts or 0) < (cur.join_ts or 0))
                end
                if m.duty_id == EGuildDuty.eGD_VicePresident then
                    if better_than(best_vice) then best_vice = m end
                elseif m.duty_id == EGuildDuty.eGD_Elder then
                    if better_than(best_elder) then best_elder = m end
                else
                    if better_than(best_disciple) then best_disciple = m end
                end
            end
        end
    end
    local successor = best_vice or best_elder or best_disciple
    if not successor then
        if changed then scripts.GuildModel.MutGetGuildInfoDB() end
        return
    end

    scripts.GuildModel.MutGetGuildInfoDB()
    info.pending_transfer = {}
    local old_uid = info.president_uid
    leader.duty_id = EGuildDuty.eGD_Disciple
    leader.duty_rights = 0
    successor.duty_id = EGuildDuty.eGD_President
    successor.duty_rights = ALL_RIGHTS_MASK
    info.president_uid = successor.uid
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_AutoTransfer, old_uid, leader.nickname, successor.uid, successor.nickname)
    scripts.GuildModel.Save(false) -- 低频高危立即同步落盘
    sync_summary_to_mgr(info)
    send_mail_template({ old_uid, successor.uid }, 2000031, successor.nickname)
    notify_user_event(old_uid, "GuildProxy.OnGuildDutyChanged", EGuildDuty.eGD_Disciple)
    notify_user_event(successor.uid, "GuildProxy.OnGuildDutyChanged", EGuildDuty.eGD_President)
end

-- ============================================================================
-- V11.2: 贡献1:1自动转经验 / 双轨捐献均产资金 / 五殿独立耗资秒升
-- ============================================================================

function Guild.AddExpFromContribute(uid, exp_delta)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local delta = math.max(0, math.floor(tonumber(exp_delta) or 0))
    if delta <= 0 then
        return { code = ErrorCode.None, level = info.level or 1, exp = info.exp or 0 }
    end
    local lv = info.level or 1
    if lv < 20 then
        info.exp = (info.exp or 0) + delta
        local leveled_up = false
        while lv < 20 do
            local need = GuildDef.GetGuildExpNeed(lv)
            if need <= 0 or (info.exp or 0) < need then
                break
            end
            info.exp = (info.exp or 0) - need
            lv = lv + 1
            info.level = lv
            leveled_up = true
            scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_LevelUp, 0, "SYSTEM", 0, "", lv, 0)
        end
        if lv >= 20 then
            info.exp = 0
            info.exp_overflow = 0
        end
        if leveled_up then
            sync_summary_to_mgr(info)
        end
    end
    return { code = ErrorCode.None, level = info.level or 1, exp = info.exp or 0 }
end

function Guild.AddWeekActiveness(uid, delta)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    check_roll_week(info, os.time())
    local add_v = math.max(0, math.floor(tonumber(delta) or 0))
    if add_v > 0 then
        info.week_activeness = (info.week_activeness or 0) + add_v
        info.week_active_uids = info.week_active_uids or {}
        if uid and uid > 0 then
            info.week_active_uids[uid] = true
        end
    end
    return { code = ErrorCode.None, week_activeness = info.week_activeness or 0 }
end

function Guild.Donate(uid, donate_type, add_contrib, _add_exp, add_fund)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local member = info.members[uid]
    if not member then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    check_roll_week(info, os.time())

    -- V11.2: 材料与灵币捐献均直接入公库资金(1资金=10,000灵币)，宗门经验改由成员贡献1:1自动转化
    if add_fund and add_fund > 0 then
        info.fund = (info.fund or 0) + add_fund
    end

    member.week_contribute = (member.week_contribute or 0) + (add_contrib or 0)
    member.total_contribute = (member.total_contribute or 0) + (add_contrib or 0)
    info.week_active_uids = info.week_active_uids or {}
    info.week_active_uids[uid] = true

    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_Donate, uid, member.nickname, 0, "", donate_type, add_contrib or 0)
    sync_summary_to_mgr(info)
    return {
        code = ErrorCode.None,
        new_exp = info.exp or 0,
        new_exp_overflow = 0,
        new_fund = info.fund or 0,
        new_reserve_fund = info.reserve_fund or 0,
    }
end

function Guild.AddMissionFund(uid, base_fund, add_contrib)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local member = info.members[uid]
    if not member then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    check_roll_week(info, os.time())

    -- V11.2: 每日差事固定产出 base_fund(10资金) 直接入公库
    local final_fund = math.max(0, math.floor(tonumber(base_fund) or 0))
    if final_fund > 0 then
        info.fund = (info.fund or 0) + final_fund
    end

    member.week_contribute = (member.week_contribute or 0) + (add_contrib or 0)
    member.total_contribute = (member.total_contribute or 0) + (add_contrib or 0)
    info.week_active_uids = info.week_active_uids or {}
    info.week_active_uids[uid] = true
    return {
        code = ErrorCode.None,
        final_fund = final_fund,
        new_fund = info.fund or 0,
        new_reserve_fund = info.reserve_fund or 0,
    }
end

--- 后台 GM 只读查询宗门详情（不要求 uid 在成员表中）
function Guild.AdminGetDetail()
    local scope <close> = lock()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    return {
        code = ErrorCode.None,
        info = build_simple_info(info),
        president_uid = info.president_uid or 0,
        exp = info.exp or 0,
        exp_overflow = info.exp_overflow or 0,
        fund = info.fund or 0,
        reserve_fund = info.reserve_fund or 0,
        buildings = table.copy(info.buildings or { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }),
    }
end

--- 后台 GM 增减宗门公库资金（支持正负调整并立即落盘）
function Guild.AdminAddFund(amount)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local delta = math.floor(tonumber(amount) or 0)
    info.fund = math.max(0, (info.fund or 0) + delta)
    scripts.GuildModel.Save(false)
    sync_summary_to_mgr(info)
    return {
        code = ErrorCode.None,
        new_fund = info.fund or 0,
        new_reserve_fund = info.reserve_fund or 0,
    }
end

--- 查询玩家当前在宗门鉴宝架上的全部唯一物品 ID（供玩家登录对账解锁残留鉴宝锁）
function Guild.GetUserAppraiseUniqIds(uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.GetGuildInfoDB()
    local res = {}
    if info and info.status == EGuildStatus.eGS_Normal and info.appraise_shelf then
        for _, row in pairs(info.appraise_shelf) do
            if row and row.owner_uid == uid and (row.item_uniq_id or 0) > 0 then
                res[#res + 1] = row.item_uniq_id
            end
        end
    end
    return res
end

function Guild.UpgradeBuilding(op_uid, building_id)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not op then
        return { code = ErrorCode.GuildBuildingNoRight }
    end
    if not building_id or building_id < 1 or building_id > 5 then
        return { code = ErrorCode.GuildBuildingNeedMainLv }
    end
    local now = os.time()
    check_finish_building_upgrade(info, now)

    if op_uid ~= info.president_uid and not GuildDef.HasRight(op, EGuildRightBit.eGR_UpgradeBuilding) then
        return { code = ErrorCode.GuildBuildingNoRight }
    end

    info.buildings = info.buildings or { [1] = 1, [2] = 1, [3] = 1, [4] = 1, [5] = 1 }
    local cur_lv = info.buildings[building_id] or 1
    local max_lv = GuildDef.GetBuildingMaxLevel(building_id)
    if cur_lv >= max_lv then
        return { code = ErrorCode.GuildBuildingMaxLevel }
    end

    local cur_cfg = GuildDef.GetBuildingCfg(building_id, cur_lv)
    local next_cfg = GuildDef.GetBuildingCfg(building_id, cur_lv + 1)
    if not cur_cfg or not next_cfg then
        return { code = ErrorCode.GuildBuildingMaxLevel }
    end

    -- V11.2: 全部五殿(含山门大殿)均以宗门等级 info.level 为上限，统一仅消耗宗门资金秒升
    local guild_lv = info.level or 1
    if cur_lv >= guild_lv or guild_lv < (next_cfg.unlock_main_lv or (cur_lv + 1)) then
        return { code = ErrorCode.GuildBuildingNeedMainLv }
    end

    local need_fund = cur_cfg.need_fund or 0
    if (info.fund or 0) < need_fund then
        return { code = ErrorCode.GuildFundNotEnough }
    end

    info.fund = (info.fund or 0) - need_fund
    info.upgrading_building_id = building_id
    local _, _, new_lv = complete_building_upgrade(info, op.nickname or "")
    scripts.GuildModel.Save(false)
    return {
        code = ErrorCode.None,
        building_id = building_id,
        new_level = new_lv,
        new_exp = info.exp or 0,
        new_exp_overflow = 0,
        remain_fund = info.fund or 0,
        upgrade_end_ts = 0,
        upgrade_total_sec = 0,
    }
end

function Guild.AssistUpgrade(op_uid)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not op then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local now = os.time()
    local already_done, _, done_lv = check_finish_building_upgrade(info, now)
    if already_done then
        return { code = ErrorCode.None, finished = true, new_level = done_lv, new_upgrade_end_ts = 0, assist_cnt = 0 }
    end
    if (info.upgrading_building_id or 0) == 0 then
        return { code = ErrorCode.OperationNotPermit }
    end
    info.upgrade_assist_uids = info.upgrade_assist_uids or {}
    for _, auid in ipairs(info.upgrade_assist_uids) do
        if auid == op_uid then
            return { code = ErrorCode.OperationNotPermit }
        end
    end
    local max_assist = GuildDef.GetBaseConst("BuildAssistMaxCnt", 20)
    if #info.upgrade_assist_uids >= max_assist then
        return { code = ErrorCode.OperationNotPermit }
    end

    info.upgrade_assist_uids[#info.upgrade_assist_uids + 1] = op_uid
    local cut_bp = GuildDef.GetBaseConst("BuildAssistCutBp", 500)
    local cut_sec = math.max(1, math.floor((info.upgrade_total_sec or 1800) * cut_bp / 10000))
    info.upgrade_end_ts = (info.upgrade_end_ts or now) - cut_sec
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_AssistUpgrade, op_uid, op.nickname or "", 0, "", info.upgrading_building_id, cut_sec)

    if info.upgrade_end_ts <= now then
        local _, _, new_lv = complete_building_upgrade(info, op.nickname or "")
        scripts.GuildModel.Save(false)
        return {
            code = ErrorCode.None,
            new_upgrade_end_ts = 0,
            assist_cnt = 0,
            finished = true,
            new_level = new_lv,
        }
    end
    push_to_users(get_online_uids(info), "PBGuildBuildingUpgradeSyncCmd", {
        building_id = info.upgrading_building_id,
        new_level = (info.buildings and info.buildings[info.upgrading_building_id]) or 1,
        op_name = op.nickname or "",
        remain_fund = info.fund or 0,
        new_max_members = info.member_max_num or 30,
        upgrade_end_ts = info.upgrade_end_ts,
        upgrade_total_sec = info.upgrade_total_sec or 0,
        assist_cnt = #info.upgrade_assist_uids,
    })
    return {
        code = ErrorCode.None,
        new_upgrade_end_ts = info.upgrade_end_ts,
        assist_cnt = #info.upgrade_assist_uids,
        finished = false,
        new_level = (info.buildings and info.buildings[info.upgrading_building_id]) or 1,
    }
end

function Guild.ReportBossProgress(uid, delta_breaks, delta_score)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if not info.members[uid] then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    check_roll_week(info, os.time())
    info.week_active_uids = info.week_active_uids or {}
    info.week_active_uids[uid] = true
    info.boss_week.week_join_uids = info.boss_week.week_join_uids or {}
    info.boss_week.week_join_uids[uid] = true
    if (delta_breaks or 0) > 0 then
        info.boss_week.guild_week_breaks = (info.boss_week.guild_week_breaks or 0) + delta_breaks
    end
    if (delta_score or 0) > 0 then
        info.boss_week.guild_week_score = (info.boss_week.guild_week_score or 0) + delta_score
        report_boss_rank(info)
    end
    return {
        code = ErrorCode.None,
        guild_week_breaks = info.boss_week.guild_week_breaks or 0,
        guild_week_score = info.boss_week.guild_week_score or 0,
    }
end

--- 周榜结算发奖（按镇妖台倍率放大，仅投递本周参与过的成员，200人/50ms分批）
function Guild.DispatchBossRankMail(rank, base_contrib, base_lingbi, template_id)
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return
    end
    local tower_lv = (info.buildings and info.buildings[EGuildBuildingType.eGB_DemonTower]) or 1
    local tower_cfg = GuildDef.GetBuildingCfg(EGuildBuildingType.eGB_DemonTower, tower_lv)
    local mult_bp = (tower_cfg and tower_cfg.param2) or (math.floor(tower_lv / 4) * 500)
    local final_contrib = math.floor((base_contrib or 0) * (10000 + mult_bp) / 10000)
    local final_lingbi = math.floor((base_lingbi or 0) * (10000 + mult_bp) / 10000)

    local join_uids = {}
    for uid, joined in pairs((info.boss_week and info.boss_week.week_join_uids) or {}) do
        if joined and info.members[uid] then
            join_uids[#join_uids + 1] = uid
        end
    end
    if #join_uids > 0 then
        local params = string.format("%d,%d,%d", rank or 0, final_contrib, final_lingbi)
        local attachments = {}
        if final_contrib > 0 then
            attachments[#attachments + 1] = { config_id = 26, item_count = final_contrib }
        end
        if final_lingbi > 0 then
            attachments[#attachments + 1] = { config_id = 1, item_count = final_lingbi }
        end
        send_mail_template(join_uids, template_id or 2000030, params, attachments)
    end
end

--- 二期三宗战场报名快照（供 GuildWarProxy / GuildWarMgr 校验活跃人数、祭坛等级与 Bit5 指挥权）
function Guild.GetWarSignupInfo(uid)
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return nil
    end
    check_roll_week(info, os.time())
    local altar_lv = (info.buildings and info.buildings[EGuildBuildingType.eGB_SpiritAltar]) or 1
    local member = info.members and info.members[uid]
    local has_cmd = (info.president_uid == uid) or (member and ((member.duty_rights or 0) & 32) ~= 0)

    local online_uids = {}
    local offline_uids = {}
    local active_cnt = 0
    local week_start = info.week_id or 0
    local active_map = info.week_active_uids or {}
    for muid, m in pairs(info.members or {}) do
        if m.online then
            online_uids[#online_uids + 1] = muid
        else
            offline_uids[#offline_uids + 1] = muid
        end
        if active_map[muid] or m.online or ((m.last_login_ts or 0) >= week_start) then
            active_cnt = active_cnt + 1
        end
    end
    local m_uids = {}
    for _, muid in ipairs(online_uids) do m_uids[#m_uids + 1] = muid end
    for _, muid in ipairs(offline_uids) do m_uids[#m_uids + 1] = muid end

    return {
        guild_id = context.guild_id,
        guild_name = info.name or "",
        badge_char = info.badge_char or "",
        tier = info.war_tier or 1,
        altar_lv = altar_lv,
        active_cnt = active_cnt,
        has_command_bit = has_cmd and true or false,
        member_uids = m_uids,
    }
end

--- 二期三宗战场结算资金补贴入库（仅周内前 2 场计入，由 GuildWarMgr 严格限频）
function Guild.ApplyWarSettleFund(add_fund, delta_season_pts)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if is_all_buildings_max(info) then
        info.reserve_fund = (info.reserve_fund or 0) + (add_fund or 0)
    else
        info.fund = (info.fund or 0) + (add_fund or 0)
    end
    scripts.GuildModel.Save(false)
    sync_summary_to_mgr(info)
    return { code = ErrorCode.None, fund = info.fund or 0, reserve_fund = info.reserve_fund or 0, delta_season_pts = delta_season_pts or 0 }
end

-- ============================================================================
-- V11.2: 每日供奉公库加饷 / 鉴宝斋同宗掌眼 / 灵签阁占卜与天机卦榜
-- ============================================================================

local STIPEND_TIERS = {
    [0] = { fund_cost = 0,   extra_lingbi = 0,      extra_boxes = 0 },
    [1] = { fund_cost = 30,  extra_lingbi = 100000, extra_boxes = 0 },
    [2] = { fund_cost = 80,  extra_lingbi = 240000, extra_boxes = 1 },
    [3] = { fund_cost = 180, extra_lingbi = 520000, extra_boxes = 2 },
}

function Guild.SetSupplyStipend(op_uid, stipend_tier)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local op = info.members[op_uid]
    if not op or (op_uid ~= info.president_uid and op.duty_id ~= EGuildDuty.eGD_VicePresident) then
        return { code = ErrorCode.GuildNoPermission }
    end
    local tier = math.max(0, math.min(3, math.floor(tonumber(stipend_tier) or 0)))
    info.supply_stipend_tier = tier
    scripts.GuildRecord.AddRecord(EGuildRecordType.eRT_ReserveDistribute, op_uid, op.nickname or "", 0, "", tier, 0)
    return { code = ErrorCode.None, stipend_tier = tier }
end

function Guild.ClaimSupply(uid, pending_days)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local member = info.members[uid]
    if not member then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local days = math.max(1, math.min(3, math.floor(tonumber(pending_days) or 1)))
    local now = os.time()
    local joined_sec = now - (member.join_ts or now)
    local can_stipend = joined_sec >= 86400
    local cfg_tier = math.max(0, math.min(3, info.supply_stipend_tier or 0))

    -- 基础供奉(0资金保底): 按宗门等级阶梯 5w~15w 灵币 + 1随机古董礼包
    local glv = info.level or 1
    local base_lingbi = 50000 + math.min(10, math.floor((glv - 1) / 2)) * 10000
    local base_boxes = 1

    local total_lingbi = 0
    local total_boxes = 0
    local total_fund_deducted = 0
    for _ = 1, days do
        local day_lingbi = base_lingbi
        local day_boxes = base_boxes
        if can_stipend and cfg_tier > 0 then
            -- 余额不足平滑降档 (3 -> 2 -> 1 -> 0)
            local chosen = 0
            for t = cfg_tier, 1, -1 do
                if (info.fund or 0) >= STIPEND_TIERS[t].fund_cost then
                    chosen = t
                    break
                end
            end
            if chosen > 0 then
                local st = STIPEND_TIERS[chosen]
                info.fund = (info.fund or 0) - st.fund_cost
                total_fund_deducted = total_fund_deducted + st.fund_cost
                day_lingbi = day_lingbi + st.extra_lingbi
                day_boxes = day_boxes + st.extra_boxes
            end
        end
        total_lingbi = total_lingbi + day_lingbi
        total_boxes = total_boxes + day_boxes
    end
    if total_fund_deducted > 0 then
        sync_summary_to_mgr(info)
    end
    return {
        code = ErrorCode.None,
        claimed_days = days,
        total_lingbi = total_lingbi,
        total_boxes = total_boxes,
        remain_fund = info.fund or 0,
    }
end

local function ensure_appraise_state(info)
    info = info or scripts.GuildModel.MutGetGuildInfoDB()
    context.appraise_seq = context.appraise_seq or 1000
    if info then
        info.appraise_shelf = info.appraise_shelf or {}
        for sid, _ in pairs(info.appraise_shelf) do
            if type(sid) == "number" and sid > context.appraise_seq then
                context.appraise_seq = sid
            end
        end
    end
    local cur_day = GuildDef.GetDayId(os.time())
    if context.appraise_help_day ~= cur_day then
        context.appraise_help_day = cur_day
        context.appraise_help_cnt = {}
    end
    context.appraise_help_cnt = context.appraise_help_cnt or {}
    return (info and info.appraise_shelf) or {}
end

function Guild.AppraisePut(uid, owner_name, item_cfg_id, item_uniq_id, prepaid_fee)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if not info.members[uid] then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    if (item_cfg_id or 0) <= 0 or (item_uniq_id or 0) <= 0 then
        return { code = ErrorCode.ParamInvalid }
    end
    local shelf = ensure_appraise_state(info)
    local total_cnt = 0
    local my_cnt = 0
    for _, existing_row in pairs(shelf) do
        total_cnt = total_cnt + 1
        if existing_row.owner_uid == uid then
            my_cnt = my_cnt + 1
        end
        if (existing_row.item_uniq_id or 0) == item_uniq_id then
            return { code = ErrorCode.OperationNotPermit }
        end
    end
    if my_cnt >= 3 or total_cnt >= 100 then
        return { code = ErrorCode.OperationNotPermit }
    end
    context.appraise_seq = context.appraise_seq + 1
    local sid = context.appraise_seq
    local row = {
        shelf_id = sid,
        owner_uid = uid,
        owner_name = owner_name or (info.members[uid].nickname or ""),
        item_cfg_id = item_cfg_id,
        item_uniq_id = item_uniq_id,
        remain_num = 1,
        prepaid_fee = math.max(0, prepaid_fee or 0),
        status = 0,
        is_fake = false,
        helper_name = "",
        final_price = 0,
        fake_cut_pct = 0,
    }
    shelf[sid] = row
    scripts.GuildModel.Save(false)
    return { code = ErrorCode.None, item = row }
end

function Guild.AppraiseHelp(uid, helper_name, shelf_id)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if not info.members[uid] then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local shelf = ensure_appraise_state(info)
    local row = shelf[shelf_id]
    if not row or row.status ~= 0 then
        return { code = ErrorCode.OperationNotPermit }
    end
    if row.owner_uid == uid then
        return { code = ErrorCode.OperationNotPermit }
    end
    -- 防小号互刷贡献：每人每日最多帮宗门同门掌眼 10 次
    local used_helps = context.appraise_help_cnt[uid] or 0
    if used_helps >= 10 then
        return { code = ErrorCode.OperationNotPermit }
    end
    context.appraise_help_cnt[uid] = used_helps + 1
    -- CAS 状态锁 0 -> 1；记录鉴宝斋(building[4])降低赝品率百分比，真实鉴定在玩家取回时按配置表结算
    row.status = 1
    row.helper_name = helper_name or (info.members[uid].nickname or "")
    local app_lv = (info.buildings and info.buildings[4]) or 1
    local app_cfg = GuildDef.GetBuildingCfg(4, app_lv)
    row.fake_cut_pct = math.max(0, math.min(50, (app_cfg and app_cfg.param1) or 0))
    row.is_fake = false
    row.final_price = 0
    scripts.GuildModel.Save(false)
    return { code = ErrorCode.None, item = row, add_contrib = 20, owner_uid = row.owner_uid }
end

function Guild.AppraiseTake(uid, shelf_id, withdraw)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    local shelf = ensure_appraise_state(info)
    local row = shelf[shelf_id]
    if not row or row.owner_uid ~= uid then
        return { code = ErrorCode.OperationNotPermit }
    end
    if withdraw and row.status ~= 0 then
        return { code = ErrorCode.OperationNotPermit }
    end
    if (not withdraw) and row.status ~= 1 then
        return { code = ErrorCode.OperationNotPermit }
    end
    local refund_fee = withdraw and (row.prepaid_fee or 0) or 0
    local fake_cut_pct = row.fake_cut_pct or 0
    local item_cfg_id = row.item_cfg_id
    local item_uniq_id = row.item_uniq_id or 0
    shelf[shelf_id] = nil
    scripts.GuildModel.Save(false)
    return {
        code = ErrorCode.None,
        refund_fee = refund_fee,
        item_cfg_id = item_cfg_id,
        item_uniq_id = item_uniq_id,
        fake_cut_pct = fake_cut_pct,
        is_fake = row.is_fake,
        final_price = row.final_price or 0,
    }
end

local function ensure_divination_day(info, now_ts)
    local cur_day = GuildDef.GetDayId(now_ts)
    if (info.divination_day_id or 0) ~= cur_day then
        info.divination_day_id = cur_day
        info.divination_resonance_pts = 0
        context.divination_board = {}
        context.divination_interacts = {}
    end
    context.divination_board = context.divination_board or {}
    context.divination_interacts = context.divination_interacts or {}
    return context.divination_board
end

function Guild.DivinationDraw(uid, name, is_reroll)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if not info.members[uid] then
        return { code = ErrorCode.GuildMemberNotExist }
    end
    local board = ensure_divination_day(info, os.time())
    local div_lv = (info.buildings and info.buildings[5]) or 1
    local tbl = GameCfg.GuildDivinationConfig
    local tier_weights = { [1] = 8 + div_lv * 2, [2] = 22, [3] = 34, [4] = 22, [5] = 14 }
    local pool = {}
    local total_w = 0
    for id, row in pairs(tbl or {}) do
        if type(row) == "table" and (row.is_hidden or 0) == 0 and div_lv >= (row.req_building_lv or 1) then
            local w = tier_weights[row.tier or 3] or 10
            if w > 0 then
                pool[#pool + 1] = { id = id, w = w }
                total_w = total_w + w
            end
        end
    end
    local chosen_id = 7 -- 默认中签兜底 (pingan_ss, req_building_lv=1)
    if total_w > 0 then
        local r = math.random(1, total_w)
        local acc = 0
        for _, p in ipairs(pool) do
            acc = acc + p.w
            if r <= acc then
                chosen_id = p.id
                break
            end
        end
    end
    local existing = board[uid]
    if not existing then
        info.divination_resonance_pts = (info.divination_resonance_pts or 0) + 10
    end
    board[uid] = {
        uid = uid,
        name = name or (info.members[uid].nickname or ""),
        fortune_id = chosen_id,
        incense_likes = (existing and existing.incense_likes) or 0,
        peace_incense_cnt = (existing and existing.peace_incense_cnt) or 0,
    }
    return {
        code = ErrorCode.None,
        fortune_id = chosen_id,
        resonance_pts = info.divination_resonance_pts or 0,
    }
end

function Guild.DivinationInteract(uid, target_uid, op)
    local scope <close> = lock()
    local info = scripts.GuildModel.MutGetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    if not info.members[uid] or uid == target_uid then
        return { code = ErrorCode.OperationNotPermit }
    end
    local board = ensure_divination_day(info, os.time())
    local target = board[target_uid]
    if not target then
        return { code = ErrorCode.OperationNotPermit }
    end
    -- 防无限刷币/刷贡献：每人每日最多互动 5 次，且对同一同门每日仅限 1 次
    local user_interacts = context.divination_interacts[uid]
    if not user_interacts then
        user_interacts = { count = 0, targets = {} }
        context.divination_interacts[uid] = user_interacts
    end
    if user_interacts.count >= 5 or user_interacts.targets[target_uid] then
        return { code = ErrorCode.OperationNotPermit }
    end
    local add_contrib = 10
    local add_lingbi = 10000
    if op == 1 then
        target.incense_likes = (target.incense_likes or 0) + 1
    elseif op == 2 then
        target.peace_incense_cnt = (target.peace_incense_cnt or 0) + 1
        add_contrib = 15
    elseif op == 3 then
        add_contrib = 15
        add_lingbi = 15000
    else
        return { code = ErrorCode.OperationNotPermit }
    end
    user_interacts.count = user_interacts.count + 1
    user_interacts.targets[target_uid] = true
    info.divination_resonance_pts = (info.divination_resonance_pts or 0) + 5
    return {
        code = ErrorCode.None,
        add_contrib = add_contrib,
        add_lingbi = add_lingbi,
        target_incense = (op == 2) and target.peace_incense_cnt or target.incense_likes,
        resonance_pts = info.divination_resonance_pts or 0,
    }
end

function Guild.GetDivinationResonance()
    local info = scripts.GuildModel.GetGuildInfoDB()
    if not info or info.status ~= EGuildStatus.eGS_Normal then
        return { code = ErrorCode.GuildNotExist }
    end
    ensure_divination_day(info, os.time())
    return { code = ErrorCode.None, resonance_pts = info.divination_resonance_pts or 0 }
end

return Guild

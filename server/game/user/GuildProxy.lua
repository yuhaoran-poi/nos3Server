local moon = require "moon"
local common = require "common"
local cluster = require("cluster")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local CmdEnum = common.CmdEnum
local Database = common.Database
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local MissionDef = require("common.def.MissionDef")
local ItemDefine = require("common.logic.ItemDefine")
local ChatLogic = require("common.logic.ChatLogic")
local CommonCfgDef = require("common.def.CommonCfgDef")
local GuildDef = require("common.def.GuildDef")
local GuildEnum = require("common.Enum.GuildEnum")
local WordFilter = require("common.logic.WordFilter")

---@type user_context
local context = ...
local scripts = context.scripts

local EGuildDuty = GuildEnum.EGuildDuty
local EGuildDonateType = GuildEnum.EGuildDonateType

local COIN_LINGBI = 1
local COIN_CONTRIB = 26
local COIN_STONE = 3
local COIN_ENHANCE = 36
local COIN_BAGUA_ENHANCE = 37

---@type PBUserGuildExtDB|nil
local guild_ext = nil

---@class GuildProxy
local GuildProxy = {}

-- ============================================================================
-- 内部工具函数
-- ============================================================================

local user_op_locks = {}

--- V12.6 (1.A): 用户级协程防重入互斥锁（杜绝 call_guild 挂起期间并发穿透领奖/抽签/捐献/上架/购买）
local function with_guild_op_lock(op_key, rsp_name, req, fn)
    local uid = context.uid or 0
    local lock_key = tostring(uid) .. ":" .. tostring(op_key)
    if user_op_locks[lock_key] then
        return r2c(rsp_name, { code = ErrorCode.ServerBusy or ErrorCode.OperationNotPermit }, req)
    end
    user_op_locks[lock_key] = true
    local ok, ret = xpcall(fn, debug.traceback)
    user_op_locks[lock_key] = nil
    if not ok then
        moon.error(string.format("[GuildProxy] lock=%s error: %s", lock_key, tostring(ret)))
        return r2c(rsp_name, { code = ErrorCode.ServerInternalError }, req)
    end
    return ret
end

local function get_user_attr()
    return scripts.UserModel.GetUserAttr()
end

local function mut_user_attr()
    return scripts.UserModel.MutGetUserAttr()
end

local function mark_ext_dirty()
    scripts.UserModel.AddDirtyModule("GuildProxy")
end

local function get_guild_addr(guild_id)
    if not guild_id or guild_id == 0 then
        return nil, nil
    end
    if context.guild_id == guild_id and context.guild_node and context.guild_node > 0 and context.addr_guild and context.addr_guild > 0 then
        return context.guild_node, context.addr_guild
    end
    local res, err = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if not res or res.code ~= ErrorCode.None or not res.addr_guild or res.addr_guild == 0 then
        return nil, nil, (res and res.code) or ErrorCode.GuildNotExist, err
    end
    context.guild_id = guild_id
    context.guild_node = res.guild_node
    context.addr_guild = res.addr_guild
    return res.guild_node, res.addr_guild
end

local function call_guild(func_name, ...)
    local attr = get_user_attr()
    local gid = (attr and attr.guild_id) or 0
    if gid == 0 then
        return { code = ErrorCode.GuildNotInGuild }
    end
    local gnode, gaddr, err_code = get_guild_addr(gid)
    if not gnode then
        return { code = err_code or ErrorCode.GuildNotExist }
    end
    local res, err = cluster.call(gnode, gaddr, func_name, ...)
    if not res then
        -- 缓存失效重试一次
        context.guild_node = 0
        context.addr_guild = 0
        gnode, gaddr, err_code = get_guild_addr(gid)
        if not gnode then
            return { code = err_code or ErrorCode.ServerInternalError, error = tostring(err) }
        end
        res, err = cluster.call(gnode, gaddr, func_name, ...)
        if not res then
            return { code = ErrorCode.ServerInternalError, error = tostring(err) }
        end
    end
    return res
end

local function notify_rank_guild_info(guild_id, guild_name, badge_char, badge_frame_id)
    local uid = context.uid
    local attr = get_user_attr()
    local gid = guild_id or 0
    local gbc = badge_char
    local gbf = badge_frame_id
    if gid > 0 then
        if gbc == nil then gbc = (attr and attr.guild_badge_char) or "" end
        if gbf == nil then gbf = (attr and attr.guild_badge_frame_id) or 0 end
    else
        gbc = ""
        gbf = 0
    end
    moon.async(function()
        pcall(cluster.call, 3004, "rank", "RankMgr.UpdatePlayerInfo", {
            uid = uid,
            info = {
                guild_id = gid,
                guild_name = guild_name or "",
                guild_badge_char = gbc,
                guild_badge_frame_id = gbf,
            },
        })
    end)
end

local function sync_user_attr_to_client()
    local attr = get_user_attr()
    if context.net_id and context.net_id > 0 and attr then
        context.S2C(context.net_id, CmdCode.PBUserAttrSyncCmd, { attr = attr })
    end
end

local function r2c(cmd_name, payload, req)
    if not req or not context.net_id or context.net_id == 0 then
        return
    end
    local stub_id = (req.msg_context and req.msg_context.stub_id) or 0
    context.S2C(context.net_id, CmdCode[cmd_name], payload, stub_id)
end

local function get_effective_coin_count(coin_id)
    local total = (scripts.Bag and scripts.Bag.GetCoinCount and scripts.Bag.GetCoinCount(coin_id)) or 0
    local cfg = GameCfg.Coin and GameCfg.Coin[coin_id]
    if cfg and cfg.coin_bound and cfg.coin_bound ~= 0 and cfg.coin_bound ~= coin_id then
        total = total + ((scripts.Bag and scripts.Bag.GetCoinCount and scripts.Bag.GetCoinCount(cfg.coin_bound)) or 0)
    end
    return total
end

local function add_coins(coin_map, reason)
    local change_log = {}
    local coins = {}
    for cid, cnt in pairs(coin_map) do
        if cnt ~= 0 then
            coins[cid] = { coin_id = cid, coin_count = cnt }
        end
    end
    if not next(coins) then
        return ErrorCode.None, change_log
    end
    local code = scripts.Bag.DealCoins(coins, change_log, true)
    if code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_log)
        return code, change_log
    end
    scripts.Bag.SaveAndLog(change_log, tonumber(reason) or ItemDef.ChangeReason.GuildGeneral, false)
    return ErrorCode.None, change_log
end

--- 安全发放宗门物品奖励（使用 ItemDefine 构建合法绑定物品，绝不写非法 is_bound 字段；满仓自动转邮件补发）
local function grant_guild_rewards_or_mail(item_list, coin_list, reason)
    local norm_coins = {}
    for _, c in ipairs(coin_list or {}) do
        if type(c) == "table" then
            local cid = c.coin_id or c.id
            local ccnt = c.coin_count or c.count or 0
            if cid and ccnt > 0 then
                norm_coins[#norm_coins + 1] = { coin_id = cid, coin_count = ccnt }
            end
        end
    end
    local si, ui, sc = {}, {}, {}
    local ok_build, err_build = ItemDefine.GetItemDataFromIdCount(item_list or {}, norm_coins, si, ui, sc)
    if ok_build == false then
        moon.error("[GuildProxy] GetItemDataFromIdCount failed uid=", context.uid, "reason=", tostring(reason), "err=", tostring(err_build))
        return false
    end
    local bag_log = {}
    local ok = true
    if table.size(si) + table.size(ui) > 0 then
        local add_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, bag_log)
        if add_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            bag_log = {}
            ok = false
        end
    end
    if ok and table.size(sc) > 0 then
        local coin_code = scripts.Bag.DealCoins(sc, bag_log, false)
        if coin_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            bag_log = {}
            ok = false
        end
    end
    if ok then
        if table.size(bag_log) > 0 then
            scripts.Bag.SaveAndLog(bag_log, tonumber(reason) or ItemDef.ChangeReason.GuildReward, false)
        end
        return true
    end
    local mail_simple = {}
    for cid, item_data in pairs(si) do
        local ci = item_data and item_data.common_info
        local cnt = ci and ci.item_count or item_data.item_count or 0
        if cnt > 0 then
            mail_simple[cid] = {
                config_id = (ci and ci.config_id) or cid,
                item_count = cnt,
            }
        end
    end
    local mail_cfg = CommonCfgDef.getConf("DungeonAwardEmailId")
    local mail_cfg_id = (mail_cfg and mail_cfg.value) or 2000001
    if scripts.Mail and scripts.Mail.RecvImmediateMail then
        scripts.Mail.RecvImmediateMail(mail_cfg_id, mail_simple, ui, sc, nil, true)
        moon.info("[GuildProxy] bag full, sent rewards via mail uid=", context.uid, "reason=", tostring(reason))
        return true
    end
    moon.error("[GuildProxy] bag full AND mail fallback missing uid=", context.uid, "reason=", tostring(reason))
    return false
end

local function get_today_fortune_id()
    if not guild_ext then
        return 0
    end
    return guild_ext.divination_fortune_id or 0
end

local function lock_divination_if_active()
    if guild_ext and (guild_ext.divination_fortune_id or 0) > 0 and not guild_ext.divination_locked then
        guild_ext.divination_locked = true
        mark_ext_dirty()
    end
end

--- V11.2: 统一贡献点发放入口 (同步按 1:1 转化为宗门经验，单人每日上限 1500；并同步计入明日供奉积分)
local function add_guild_contribute(amount, reason, skip_bag_grant)
    local amt = math.max(0, math.floor(tonumber(amount) or 0))
    if amt <= 0 then
        return ErrorCode.None
    end
    if not skip_bag_grant then
        local code = add_coins({ [COIN_CONTRIB] = amt }, tonumber(reason) or ItemDef.ChangeReason.GuildReward)
        if code ~= ErrorCode.None then
            return code
        end
    end
    local attr = get_user_attr()
    local gnode, gaddr = nil, nil
    if attr and (attr.guild_id or 0) > 0 then
        gnode, gaddr = get_guild_addr(attr.guild_id)
    end
    local cap = GuildDef.GetBaseConst("DailyExpContribCap", 1500)
    local used = (guild_ext and guild_ext.daily_exp_contrib_used) or 0
    local exp_gain = math.max(0, math.min(amt, cap - used))
    if exp_gain > 0 then
        if guild_ext then
            guild_ext.daily_exp_contrib_used = used + exp_gain
            mark_ext_dirty()
        end
        if gnode and gaddr then
            cluster.send(gnode, gaddr, "Guild.AddExpFromContribute", context.uid, exp_gain)
        end
    end
    -- 同步计入今日供奉贡献积分（签运 #5 福泽绵长：计入明日供奉积分 ×1.3 并触发定签）
    if gnode and gaddr then
        local supply_pts = amt
        if get_today_fortune_id() == 5 then
            supply_pts = math.floor(amt * 1.3 + 0.5)
            lock_divination_if_active()
        end
        cluster.send(gnode, gaddr, "Guild.RecordMemberSupplyScore", context.uid, supply_pts)
    end
    return ErrorCode.None
end

local function add_week_active(delta)
    local d = math.max(0, math.floor(tonumber(delta) or 0))
    if d <= 0 then return end
    if guild_ext then
        guild_ext.week_personal_active = (guild_ext.week_personal_active or 0) + d
        mark_ext_dirty()
    end
    local attr = get_user_attr()
    if attr and (attr.guild_id or 0) > 0 then
        local gnode, gaddr = get_guild_addr(attr.guild_id)
        if gnode and gaddr then
            cluster.send(gnode, gaddr, "Guild.AddWeekActiveness", context.uid, d)
        end
    end
end

local function draw_one_mission(exclude_ids, acc_lv, forbid_hard_social)
    local tbl = GameCfg.GuildDailyMissionConfig
    if not tbl then
        return nil
    end
    local pool = {}
    local total_w = 0
    for id, row in pairs(tbl) do
        if type(row) == "table"
            and not exclude_ids[id]
            and (acc_lv >= (row.unlock_level or 1))
            and (not forbid_hard_social or not GuildDef.IsHardSocialMission(id)) then
            local w = row.weight or 100
            if w > 0 then
                pool[#pool + 1] = { row = row, w = w }
                total_w = total_w + w
            end
        end
    end
    if total_w <= 0 or #pool == 0 then
        return nil
    end
    local r = math.random(1, total_w)
    local acc = 0
    for _, p in ipairs(pool) do
        acc = acc + p.w
        if r <= acc then
            return p.row
        end
    end
    return pool[#pool].row
end

local function check_resets(now_ts)
    if not guild_ext then
        return
    end
    local now = now_ts or os.time()
    local cur_day = GuildDef.GetDayId(now)
    local last_day = (guild_ext.last_daily_reset_ts and guild_ext.last_daily_reset_ts > 0)
        and GuildDef.GetDayId(guild_ext.last_daily_reset_ts) or 0
    local dirty = false

    if last_day ~= cur_day then
        guild_ext.last_daily_reset_ts = now
        guild_ext.donate_mat_cnt = 0
        guild_ext.donate_coin_cnt = 0
        guild_ext.daily_reroll_used = 0
        guild_ext.boss_entered_today = 0
        guild_ext.boss_attempts_today = 0
        guild_ext.boss_claimed_tier_today = 0
        guild_ext.boss_best_score_today = 0
        guild_ext.boss_best_breaks_today = 0
        guild_ext.shop_daily_buy = {}
        guild_ext.daily_exp_contrib_used = 0
        guild_ext.team_assist_cnt_today = 0
        guild_ext.team_assist_earned_today = 0
        guild_ext.divination_free_used = 0
        guild_ext.divination_paid_used = 0
        guild_ext.divination_resonance_mask = 0
        guild_ext.supply_claimed_today = false
        guild_ext.divination_fortune_id = 0
        guild_ext.divination_locked = false
        guild_ext.divination_free_reroll_used = 0
        guild_ext.divination_instant_claimed = false
        guild_ext.divination_lucky_gift_claimed = false
        guild_ext.divination_talisman_active = false

        local attr = get_user_attr()
        local acc_lv = (attr and attr.account_level) or 1
        local exclude = {}
        local missions = {}
        local has_hard_social = false
        for _ = 1, 3 do
            local row = draw_one_mission(exclude, acc_lv, has_hard_social)
            if not row then break end
            exclude[row.id] = true
            if GuildDef.IsHardSocialMission(row.id) then
                has_hard_social = true
            end
            missions[#missions + 1] = {
                mission_id = row.id,
                cur_value = 0,
                target_val = row.target1_data or 1,
                state = 0,
            }
        end
        guild_ext.daily_missions = missions
        dirty = true
    end

    local cur_week = GuildDef.GetWeekId(now)
    local last_week = (guild_ext.last_weekly_reset_ts and guild_ext.last_weekly_reset_ts > 0)
        and GuildDef.GetWeekId(guild_ext.last_weekly_reset_ts) or 0
    if last_week ~= cur_week or guild_ext.week_bind_id ~= cur_week then
        guild_ext.last_weekly_reset_ts = now
        guild_ext.week_bind_id = cur_week
        local attr = get_user_attr()
        guild_ext.week_bind_guild_id = (attr and attr.guild_id) or 0
        guild_ext.boss_milestone_mask = 0
        guild_ext.boss_joined_this_week = false
        guild_ext.week_personal_active = 0
        guild_ext.week_chest_mask = 0
        guild_ext.shop_weekly_buy = {}
        dirty = true
    end

    if guild_ext.invites then
        local keep = {}
        for _, inv in ipairs(guild_ext.invites) do
            if (inv.expire_ts or 0) > now then
                keep[#keep + 1] = inv
            else
                dirty = true
            end
        end
        guild_ext.invites = keep
    end

    if dirty then
        mark_ext_dirty()
    end
end

local function ensure_ext_tables()
    if not guild_ext then
        guild_ext = GuildDef.newPBUserGuildExtDB(context.uid)
    end
    guild_ext.invites = guild_ext.invites or {}
    guild_ext.daily_missions = guild_ext.daily_missions or {}
    guild_ext.shop_daily_buy = guild_ext.shop_daily_buy or {}
    guild_ext.shop_weekly_buy = guild_ext.shop_weekly_buy or {}
    guild_ext.shop_forever_buy = guild_ext.shop_forever_buy or {}
end

local function clear_appraise_locks(target_uniqids, active_keep_set)
    local bagdata = scripts.UserModel and scripts.UserModel.MutGetBagData and scripts.UserModel.MutGetBagData()
    local cangku = bagdata and bagdata[BagDef.BagType.Cangku]
    if not cangku or not cangku.uniq_item_lock then
        return
    end
    local changed = false
    if target_uniqids then
        for _, uq in ipairs(target_uniqids) do
            if uq and uq > 0 and cangku.uniq_item_lock[uq] == 2 then
                cangku.uniq_item_lock[uq] = nil
                changed = true
            end
        end
    else
        for uq, lv in pairs(cangku.uniq_item_lock) do
            if lv == 2 and (not active_keep_set or not active_keep_set[uq]) then
                cangku.uniq_item_lock[uq] = nil
                changed = true
            end
        end
    end
    if changed and scripts.Bag and scripts.Bag.SaveAndLog then
        scripts.Bag.SaveAndLog({}, ItemDef.ChangeReason.GuildAppraiseLock, false)
    end
end

local function apply_guild_joined(gid, gname, badge_char, show_uid, duty_id, badge_frame_id)
    local attr = mut_user_attr()
    attr.guild_id = gid or 0
    attr.guild_name = gname or ""
    attr.guild_badge_char = badge_char or ""
    attr.guild_badge_frame_id = badge_frame_id or 0
    attr.guild_show_uid = show_uid or 0
    attr.guild_duty = duty_id or EGuildDuty.eGD_Disciple
    context.guild_id = attr.guild_id
    context.guild_node = 0
    context.addr_guild = 0
    if guild_ext then
        check_resets()
        if (guild_ext.week_bind_guild_id or 0) == 0 and attr.guild_id > 0 then
            guild_ext.week_bind_guild_id = attr.guild_id
            mark_ext_dirty()
        end
    end
    notify_rank_guild_info(attr.guild_id, attr.guild_name, attr.guild_badge_char, attr.guild_badge_frame_id)
    sync_user_attr_to_client()
end

local function apply_guild_left(set_cooldown)
    local attr = mut_user_attr()
    attr.guild_id = 0
    attr.guild_name = ""
    attr.guild_badge_char = ""
    attr.guild_badge_frame_id = 0
    attr.guild_show_uid = 0
    attr.guild_duty = 0
    context.guild_id = 0
    context.guild_node = 0
    context.addr_guild = 0
    if set_cooldown and guild_ext then
        local cd = GuildDef.GetBaseConst("JoinCooldownSec", 86400)
        guild_ext.join_cooldown_until = os.time() + cd
        mark_ext_dirty()
    end
    notify_rank_guild_info(0, "", "", 0)
    sync_user_attr_to_client()
end

-- ============================================================================
-- 生命周期: Init / Start / Online / Offline / TimingSave / SaveExtNow
-- ============================================================================

function GuildProxy.Init()
    local loaded, err = Database.load_user_guild_ext(context.addr_db_user, context.uid)
    if err then
        moon.error("GuildProxy.Init load_user_guild_ext err:", context.uid, tostring(err))
        context.db_init_failed = err
        -- 仍初始化内存空兜底结构防止后续访问 nil 上值崩溃，TimingSave 因 db_init_failed 不会回写覆盖 DB
        guild_ext = GuildDef.newPBUserGuildExtDB(context.uid)
        ensure_ext_tables()
        return
    end
    guild_ext = loaded or GuildDef.newPBUserGuildExtDB(context.uid)
    guild_ext.uid = context.uid
    ensure_ext_tables()
    check_resets()
end

function GuildProxy.Start()
    local attr = get_user_attr()
    local cur_gid = (attr and attr.guild_id) or 0
    -- 登录强一致对账：修复离线被踢、宗门解散或离线审批通过导致的 guild_id 永久死锁
    local ok_mgr, real_gid = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.GetUserGuildId", context.uid)
    if ok_mgr and type(real_gid) == "number" then
        if real_gid == 0 and cur_gid > 0 then
            moon.info("[GuildProxy] reconcile offline leave/kick uid=", context.uid, "stale_gid=", cur_gid)
            apply_guild_left(false)
            cur_gid = 0
        elseif real_gid > 0 and real_gid ~= cur_gid then
            moon.info("[GuildProxy] reconcile offline join uid=", context.uid, "old_gid=", cur_gid, "real_gid=", real_gid)
            local gnode, gaddr = get_guild_addr(real_gid)
            if gnode and gaddr then
                local ok_info, ginfo = pcall(cluster.call, gnode, gaddr, "Guild.GetDetail", context.uid)
                if ok_info and ginfo and ginfo.code == ErrorCode.None and ginfo.info then
                    apply_guild_joined(real_gid, ginfo.info.name, ginfo.info.badge_char, ginfo.info.show_uid, ginfo.my_duty or EGuildDuty.eGD_Disciple, ginfo.info.badge_frame_id or 0)
                else
                    apply_guild_joined(real_gid, "", "", 0, EGuildDuty.eGD_Disciple, 0)
                end
            else
                apply_guild_joined(real_gid, "", "", 0, EGuildDuty.eGD_Disciple, 0)
            end
            cur_gid = real_gid
        end
    end
    if cur_gid > 0 then
        local gnode, gaddr = get_guild_addr(cur_gid)
        if gnode and gaddr then
            cluster.send(gnode, gaddr, "Guild.MemberOnline", context.uid, true, attr.nick_name, attr.account_level)
            local ok_s, active_uqs = pcall(cluster.call, gnode, gaddr, "Guild.GetUserAppraiseUniqIds", context.uid)
            if ok_s and type(active_uqs) == "table" then
                local keep_set = {}
                for _, uq in ipairs(active_uqs) do
                    keep_set[uq] = true
                end
                clear_appraise_locks(nil, keep_set)
            end
        end
    else
        clear_appraise_locks(nil, nil)
    end
end

function GuildProxy.Offline()
    local attr = get_user_attr()
    if attr and attr.guild_id and attr.guild_id > 0 then
        local gnode, gaddr = get_guild_addr(attr.guild_id)
        if gnode and gaddr then
            cluster.send(gnode, gaddr, "Guild.MemberOnline", context.uid, false, attr.nick_name, attr.account_level)
        end
    end
    GuildProxy.SaveExtNow()
end

function GuildProxy.TimingSave()
    if not guild_ext or context.db_init_failed then return end
    local ok, err = pcall(Database.save_user_guild_ext, context.addr_db_user, context.uid, guild_ext)
    if not ok then
        moon.error("GuildProxy.TimingSave failed:", context.uid, tostring(err))
    end
end

function GuildProxy.SaveExtNow()
    GuildProxy.TimingSave()
end

-- ============================================================================
-- 服务端推送回调 (由 Guild.lua 通过 Usermgr.SendToUser 触发)
-- ============================================================================

function GuildProxy.OnGuildServerPush(cmd_name, payload)
    if context.net_id and context.net_id > 0 and CmdCode[cmd_name] then
        context.S2C(context.net_id, CmdCode[cmd_name], payload)
    end
end

function GuildProxy.OnGuildJoined(gid, gname, badge_char, show_uid, duty_id, badge_frame_id)
    apply_guild_joined(gid, gname, badge_char, show_uid, duty_id, badge_frame_id)
end

function GuildProxy.OnGuildDutyChanged(new_duty)
    local attr = mut_user_attr()
    attr.guild_duty = new_duty or 0
    sync_user_attr_to_client()
end

function GuildProxy.OnGuildMetaUpdated(new_name, new_badge_char, new_badge_frame_id)
    local attr = mut_user_attr()
    attr.guild_name = new_name or attr.guild_name
    attr.guild_badge_char = new_badge_char or attr.guild_badge_char
    if new_badge_frame_id ~= nil then
        attr.guild_badge_frame_id = new_badge_frame_id
    end
    notify_rank_guild_info(attr.guild_id, attr.guild_name, attr.guild_badge_char, attr.guild_badge_frame_id)
    sync_user_attr_to_client()
end

function GuildProxy.OnGuildKicked(guild_name, cooldown_until, unlocked_uniqids)
    if unlocked_uniqids and #unlocked_uniqids > 0 then
        clear_appraise_locks(unlocked_uniqids, nil)
    else
        clear_appraise_locks(nil, nil)
    end
    apply_guild_left(true)
    if guild_ext and cooldown_until then
        guild_ext.join_cooldown_until = cooldown_until
        mark_ext_dirty()
    end
    GuildProxy.OnGuildServerPush("PBGuildKickedSyncCmd", {
        guild_name = guild_name or "",
        cooldown_until = cooldown_until or 0,
    })
end

function GuildProxy.OnGuildDismissed(guild_name, unlocked_uniqids, is_president)
    if unlocked_uniqids and #unlocked_uniqids > 0 then
        clear_appraise_locks(unlocked_uniqids, nil)
    else
        clear_appraise_locks(nil, nil)
    end
    apply_guild_left(is_president and true or false)
    if is_president and guild_ext then
        local cd = GuildDef.GetBaseConst("JoinCooldownSec", 86400)
        guild_ext.create_cooldown_until = os.time() + cd
        mark_ext_dirty()
    end
    GuildProxy.OnGuildServerPush("PBGuildDismissedSyncCmd", {
        guild_name = guild_name or "",
    })
end

function GuildProxy.OnAppraiseShelfExpired(uniq_id)
    if uniq_id and uniq_id > 0 then
        clear_appraise_locks({ uniq_id }, nil)
    end
end

function GuildProxy.OnDivinationTalismanReady()
    check_resets()
    if guild_ext and not guild_ext.divination_talisman_active then
        guild_ext.divination_talisman_active = true
        mark_ext_dirty()
    end
end

--- 由 Room.GameSettle 在任意对局通关/撤离成功时触发：若今日签运为 #10 大凶·诸事不宜，自动否极泰来反转为 #11 紫气东来
function GuildProxy.OnMatchClearedForDivination()
    check_resets()
    local attr = get_user_attr()
    local gid = (attr and attr.guild_id) or 0
    if gid == 0 or not guild_ext then
        return
    end
    if (guild_ext.divination_fortune_id or 0) ~= 10 then
        return
    end
    local res = call_guild("Guild.DivinationReverseFate", context.uid, attr.nick_name or "")
    if not res or res.code ~= ErrorCode.None then
        return
    end
    guild_ext.divination_fortune_id = 11
    guild_ext.divination_locked = true
    local cur_week = GuildDef.GetWeekId(os.time())
    if (guild_ext.divination_reverse_week_id or 0) ~= cur_week then
        guild_ext.divination_reverse_week_id = cur_week
        grant_guild_rewards_or_mail({ { id = 354019, count = 1 } }, {}, ItemDef.ChangeReason.GuildDivination)
        add_guild_contribute(80, "guild_divination_reverse", false)
    end
    mark_ext_dirty()
    local nick = (attr.nick_name or "同门"):gsub("|", " "):gsub("<", "＜"):gsub(">", "＞")
    pcall(ChatLogic.SendMsgToGuild, gid,
        string.format("【否极泰来】%s 劫后破局撤离成功，今日【大凶·诸事不宜】逆天改命反转为隐藏签【紫气东来】！", nick),
        nil, { name = "灵签阁" })
end

function GuildProxy.OnGuildInviteReceived(invite)
    if not invite or not guild_ext then return end
    ensure_ext_tables()
    local max_inbox = GuildDef.GetBaseConst("InviteInboxMax", 50)
    -- 去重同宗旧邀请
    for i = #guild_ext.invites, 1, -1 do
        if guild_ext.invites[i].guild_id == invite.guild_id then
            table.remove(guild_ext.invites, i)
        end
    end
    if #guild_ext.invites >= max_inbox then
        table.remove(guild_ext.invites, 1)
    end
    guild_ext.invites[#guild_ext.invites + 1] = invite
    mark_ext_dirty()
    GuildProxy.OnGuildServerPush("PBGuildInviteNotifySyncCmd", { invite = invite })
end

-- ============================================================================
-- C2S: 组织与管理
-- ============================================================================

function GuildProxy.PBGuildCreateGuildReqCmd(req)
    return with_guild_op_lock("create_guild", "PBGuildCreateGuildRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) ~= 0 then
        return r2c("PBGuildCreateGuildRspCmd", { code = ErrorCode.GuildAlreadyInGuild }, req)
    end
    local now_ts = os.time()
    if guild_ext and (now_ts < (guild_ext.create_cooldown_until or 0) or now_ts < (guild_ext.join_cooldown_until or 0)) then
        return r2c("PBGuildCreateGuildRspCmd", { code = ErrorCode.GuildJoinCooldown }, req)
    end
    local min_lv = GuildDef.GetBaseConst("CreateAccountLv", 10)
    if (attr.account_level or 1) < min_lv then
        return r2c("PBGuildCreateGuildRspCmd", { code = ErrorCode.GuildAccountLvTooLow }, req)
    end
    -- 先校验宗门名与宗印单字，避免先扣灵石再回滚
    local min_len = GuildDef.GetBaseConst("NameMinLen", 2)
    local max_len = GuildDef.GetBaseConst("NameMaxLen", 8)
    local prefix = GuildDef.GetBaseStrConst("ReserveNamePrefix", "违规宗门")
    local name_ok, name_reason = WordFilter.ValidateGuildName(req.msg.name or "", min_len, max_len, prefix)
    if not name_ok then
        return r2c("PBGuildCreateGuildRspCmd", {
            code = (name_reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid,
            error = name_reason,
        }, req)
    end
    local badge_ok, badge_reason = WordFilter.ValidateBadgeChar(req.msg.badge_char or "")
    if not badge_ok then
        return r2c("PBGuildCreateGuildRspCmd", {
            code = (badge_reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid,
            error = badge_reason,
        }, req)
    end
    local cost_coin = GuildDef.GetBaseConst("CreateCostCoinId", COIN_STONE)
    local cost_num = GuildDef.GetBaseConst("CreateCostNum", 10000)
    if get_effective_coin_count(cost_coin) < cost_num then
        return r2c("PBGuildCreateGuildRspCmd", { code = ErrorCode.CoinNotEnough }, req)
    end

    -- 先扣灵石 (Coin 3)，创建失败原子回滚，杜绝先建宗后扣费失败导致的白嫖宗门
    local pay_code, pay_log = add_coins({ [cost_coin] = -cost_num }, ItemDef.ChangeReason.GuildCreate)
    if pay_code ~= ErrorCode.None then
        return r2c("PBGuildCreateGuildRspCmd", { code = pay_code }, req)
    end

    local create_opts = {
        badge_frame_id = req.msg.badge_frame_id,
        join_mode = req.msg.join_mode,
        min_level = req.msg.min_level,
        recruit_notice = req.msg.recruit_notice,
    }
    local res, err = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.CreateGuild",
        context.uid, req.msg.name or "", req.msg.badge_char or "", create_opts)
    if not res or res.code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(pay_log)
        scripts.Bag.SaveAndLog(pay_log, ItemDef.ChangeReason.GuildCreate, false)
        return r2c("PBGuildCreateGuildRspCmd", {
            code = (res and res.code) or ErrorCode.GuildCreateFailed,
            error = (res and res.error) or tostring(err),
        }, req)
    end

    if guild_ext then
        guild_ext.create_cooldown_until = now_ts + GuildDef.GetBaseConst("JoinCooldownSec", 86400)
        mark_ext_dirty()
    end
    apply_guild_joined(res.guild_id, res.guild_name, res.badge_char, res.show_uid, EGuildDuty.eGD_President, (res.info and res.info.badge_frame_id) or 1)
    context.guild_node = res.guild_node
    context.addr_guild = res.addr_guild
    return r2c("PBGuildCreateGuildRspCmd", { code = ErrorCode.None, info = res.info }, req)
    end)
end

function GuildProxy.PBGuildSearchReqCmd(req)
    local res = cluster.call(CmdEnum.FixedNodeId.MANAGER, "guildmgr", "GuildMgr.SearchGuilds",
        req.msg.keyword or "", req.msg.page or 1, req.msg.page_size or 20, req.msg.sort_by, req.msg.join_mode_filter)
    if not res then
        return r2c("PBGuildSearchRspCmd", { code = ErrorCode.ServerInternalError }, req)
    end
    return r2c("PBGuildSearchRspCmd", {
        code = res.code or ErrorCode.None,
        list = res.list or {},
        total = res.total or 0,
    }, req)
end

local function calc_appraise_coin_fee(real_cfg_id, app_lv, fortune_id)
    local a_cfg = GameCfg.AntiqueItem and GameCfg.AntiqueItem[real_cfg_id]
    local base_fee = 5000
    if a_cfg and type(a_cfg.identifycost) == "table" then
        for cid, cnt in pairs(a_cfg.identifycost) do
            if cid == COIN_LINGBI and cnt and cnt > 0 then
                base_fee = cnt
                break
            end
        end
    end
    local app_cfg = GuildDef.GetBuildingCfg(4, app_lv or 1)
    local bldg_cut_pct = math.max(0, math.min(50, (app_cfg and app_cfg.param2) or 5))
    local fee = math.floor(base_fee * (100 - bldg_cut_pct) / 100)
    if fortune_id == 2 then
        -- 点石成金: 鉴宝费再 -30%
        fee = math.floor(fee * 0.70)
    elseif fortune_id == 9 then
        -- 破财引福: 鉴宝费 +10%
        fee = math.floor(fee * 1.10)
    end
    return math.max(100, fee)
end

local function collect_bag_antiques_for_appraise(app_lv, fortune_id)
    local out = {}
    local bagdata = scripts.UserModel and scripts.UserModel.GetBagData and scripts.UserModel.GetBagData()
    local cangku = bagdata and bagdata[BagDef.BagType.Cangku]
    if not cangku or not cangku.items then
        return out
    end
    local locks = cangku.uniq_item_lock or {}
    for pos, it in pairs(cangku.items) do
        local ci = it and it.common_info
        local cid = ci and ci.config_id or 0
        if cid >= ItemDefine.Antique.start and cid <= ItemDefine.Antique.End then
            local ant = it.special_info and it.special_info.antique_item
            local uq = ci.uniqid or 0
            local a_cfg = GameCfg.AntiqueItem and GameCfg.AntiqueItem[cid]
            if ant and a_cfg and (ant.remain_identify_num or 0) > 0 and (ant.is_fake or 0) ~= 1 and uq > 0 and not locks[uq] then
                out[#out + 1] = {
                    item_cfg_id = cid,
                    item_uniq_id = uq,
                    bag_pos = pos,
                    real_antique_id = cid,
                    quality = ant.quality or a_cfg.quality or 3,
                    remain_num = ant.remain_identify_num or 1,
                    est_price = (ant.price and ant.price.coin_count) or 0,
                    base_fee = calc_appraise_coin_fee(cid, app_lv, fortune_id),
                }
            end
        elseif cid >= ItemDefine.StackAntique.start and cid <= ItemDefine.StackAntique.End and (ci.item_count or 0) > 0 then
            local lc = GameCfg.LightConvert and GameCfg.LightConvert[cid]
            local real_cid = lc and lc.getid or 0
            local a_cfg = (real_cid > 0 and GameCfg.AntiqueItem) and GameCfg.AntiqueItem[real_cid] or nil
            if a_cfg and (a_cfg.identifynum or 0) > 0 then
                local init_p = 0
                for _, pcnt in pairs(a_cfg.initprice or {}) do
                    init_p = pcnt
                    break
                end
                out[#out + 1] = {
                    item_cfg_id = cid,
                    item_uniq_id = 0,
                    bag_pos = pos,
                    real_antique_id = real_cid,
                    quality = a_cfg.quality or 3,
                    remain_num = ci.item_count or 1,
                    est_price = init_p,
                    base_fee = calc_appraise_coin_fee(real_cid, app_lv, fortune_id),
                }
            end
        end
    end
    table.sort(out, function(a, b)
        if (a.quality or 0) ~= (b.quality or 0) then
            return (a.quality or 0) > (b.quality or 0)
        end
        if (a.item_uniq_id > 0) ~= (b.item_uniq_id > 0) then
            return a.item_uniq_id > 0
        end
        return (a.bag_pos or 0) < (b.bag_pos or 0)
    end)
    while #out > 40 do
        out[#out] = nil
    end
    return out
end

local function collect_donate_mat_counts(daily_cat_id)
    local counts = {}
    if scripts.Bag and scripts.Bag.GetCoinCount then
        -- 复用小于 1000 的货币键下发玩家实时宗门贡献(26)/灵币(1)/灵石(3)余额，供客户端百宝阁与捐献界面即时展示
        counts[COIN_CONTRIB] = scripts.Bag.GetCoinCount(COIN_CONTRIB) or 0
        counts[COIN_LINGBI] = scripts.Bag.GetCoinCount(COIN_LINGBI) or 0
        counts[COIN_STONE] = scripts.Bag.GetCoinCount(COIN_STONE) or 0
    end
    if not GameCfg.GuildDonateConfig or not scripts.Bag or not scripts.Bag.GetItemCount then
        return counts
    end
    for _, row in pairs(GameCfg.GuildDonateConfig) do
        if type(row) == "table" and row.donate_type == EGuildDonateType.eDonate_Material and row.rotation_group == (daily_cat_id or 1) then
            for item_id, _ in pairs(row.item_recipe or {}) do
                if counts[item_id] == nil then
                    local total = scripts.Bag.GetItemCount(item_id, BagDef.BagType.Cangku) or 0
                    local icfg = GameCfg.Item and GameCfg.Item[item_id]
                    if icfg and (icfg.bound_id or 0) ~= 0 then
                        total = total + (scripts.Bag.GetItemCount(icfg.bound_id, BagDef.BagType.Cangku) or 0)
                    end
                    counts[item_id] = total
                end
            end
        end
    end
    return counts
end

function GuildProxy.PBGuildGetDetailReqCmd(req)
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        local get_coin = scripts.Bag and scripts.Bag.GetCoinCount
        local lingbi = (get_coin and get_coin(COIN_LINGBI)) or 0
        local bound_stone = (get_coin and get_coin(COIN_STONE)) or 0
        local unbound_stone = (get_coin and get_coin(2)) or 0
        return r2c("PBGuildGetDetailRspCmd", {
            code = ErrorCode.GuildNotInGuild,
            self_ext = guild_ext,
            donate_mat_counts = {
                [COIN_LINGBI] = lingbi,
                [2] = unbound_stone,
                [COIN_STONE] = bound_stone,
            },
        }, req)
    end
    local res = call_guild("Guild.GetDetail", context.uid)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildGetDetailRspCmd", {
            code = (res and res.code) or ErrorCode.GuildNotExist,
            self_ext = guild_ext,
        }, req)
    end
    -- 对账本人今日卦榜签运与 3 香护道符状态（防止离线期间获满 3 香未同步）
    if res.divination_board and guild_ext then
        for _, brow in ipairs(res.divination_board) do
            if brow.uid == context.uid then
                if (guild_ext.divination_fortune_id or 0) == 0 and (brow.fortune_id or 0) > 0 then
                    guild_ext.divination_fortune_id = brow.fortune_id
                    mark_ext_dirty()
                end
                if (brow.peace_incense_cnt or 0) >= 3 and not guild_ext.divination_talisman_active then
                    guild_ext.divination_talisman_active = true
                    mark_ext_dirty()
                end
                break
            end
        end
    end
    local app_lv = (res.buildings and res.buildings[4]) or 1
    res.bag_antiques = collect_bag_antiques_for_appraise(app_lv, get_today_fortune_id())
    res.donate_mat_counts = collect_donate_mat_counts(res.daily_donate_cat_id or 1)
    res.self_ext = guild_ext
    return r2c("PBGuildGetDetailRspCmd", res, req)
end

function GuildProxy.PBGuildGetMembersReqCmd(req)
    local res = call_guild("Guild.GetMembers", req.msg.page or 1, req.msg.page_size or 30, req.msg.sort_by or 0)
    return r2c("PBGuildGetMembersRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
end

function GuildProxy.PBGuildGetApplyListReqCmd(req)
    local res = call_guild("Guild.GetApplyList", context.uid)
    return r2c("PBGuildGetApplyListRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
end

function GuildProxy.PBGuildGetRecordsReqCmd(req)
    local res = call_guild("Guild.GetRecords", req.msg.page or 1, req.msg.page_size or 20)
    return r2c("PBGuildGetRecordsRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
end

function GuildProxy.PBGuildApplyJoinReqCmd(req)
    return with_guild_op_lock("apply_join", "PBGuildApplyJoinRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) ~= 0 then
        return r2c("PBGuildApplyJoinRspCmd", { code = ErrorCode.GuildAlreadyInGuild }, req)
    end
    if os.time() < (guild_ext.join_cooldown_until or 0) then
        return r2c("PBGuildApplyJoinRspCmd", { code = ErrorCode.GuildJoinCooldown }, req)
    end
    local gnode, gaddr, err_code = get_guild_addr(req.msg.guild_id)
    if not gnode then
        return r2c("PBGuildApplyJoinRspCmd", { code = err_code or ErrorCode.GuildNotExist }, req)
    end
    context.guild_node = 0
    context.addr_guild = 0
    context.guild_id = 0
    local res = cluster.call(gnode, gaddr, "Guild.ApplyJoin", context.uid, attr.nick_name, attr.account_level)
    return r2c("PBGuildApplyJoinRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildAnswerApplyReqCmd(req)
    return with_guild_op_lock("answer_apply", "PBGuildAnswerApplyRspCmd", req, function()
    local res = call_guild("Guild.AnswerApply", context.uid, req.msg.target_uid, req.msg.agree)
    return r2c("PBGuildAnswerApplyRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildInviteReqCmd(req)
    return with_guild_op_lock("invite_member", "PBGuildInviteRspCmd", req, function()
    local target_uid = req.msg.target_uid
    local res = call_guild("Guild.Invite", context.uid, target_uid)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildInviteRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    pcall(cluster.send, CmdEnum.FixedNodeId.MANAGER, "usermgr", "Usermgr.SendToUser",
        target_uid, "GuildProxy.OnGuildInviteReceived", res.invite)
    return r2c("PBGuildInviteRspCmd", { code = ErrorCode.None }, req)
    end)
end

function GuildProxy.PBGuildAnswerInviteReqCmd(req)
    return with_guild_op_lock("answer_invite", "PBGuildAnswerInviteRspCmd", req, function()
    check_resets()
    local target_gid = req.msg.guild_id
    local found_idx = nil
    for i, inv in ipairs(guild_ext.invites or {}) do
        if inv.guild_id == target_gid then
            found_idx = i
            break
        end
    end
    if not found_idx then
        return r2c("PBGuildAnswerInviteRspCmd", { code = ErrorCode.GuildApplyNotFound }, req)
    end
    if not req.msg.accept then
        table.remove(guild_ext.invites, found_idx)
        mark_ext_dirty()
        return r2c("PBGuildAnswerInviteRspCmd", { code = ErrorCode.None }, req)
    end
    local attr = get_user_attr()
    if (attr.guild_id or 0) ~= 0 then
        return r2c("PBGuildAnswerInviteRspCmd", { code = ErrorCode.GuildAlreadyInGuild }, req)
    end
    if os.time() < (guild_ext.join_cooldown_until or 0) then
        return r2c("PBGuildAnswerInviteRspCmd", { code = ErrorCode.GuildJoinCooldown }, req)
    end
    local gnode, gaddr, err_code = get_guild_addr(target_gid)
    if not gnode then
        return r2c("PBGuildAnswerInviteRspCmd", { code = err_code or ErrorCode.GuildNotExist }, req)
    end
    local res = cluster.call(gnode, gaddr, "Guild.AcceptInvite", context.uid, attr.nick_name, attr.account_level)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildAnswerInviteRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    table.remove(guild_ext.invites, found_idx)
    mark_ext_dirty()
    apply_guild_joined(res.guild_id, res.guild_name, res.badge_char, res.show_uid, res.duty_id, res.badge_frame_id or 0)
    return r2c("PBGuildAnswerInviteRspCmd", { code = ErrorCode.None }, req)
    end)
end

function GuildProxy.PBGuildSetElderReqCmd(req)
    return with_guild_op_lock("set_elder", "PBGuildSetElderRspCmd", req, function()
    local res = call_guild("Guild.SetElder", context.uid, req.msg.target_uid, req.msg.appoint)
    return r2c("PBGuildSetElderRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildTransferReqCmd(req)
    return with_guild_op_lock("transfer_guild", "PBGuildTransferRspCmd", req, function()
    local res = call_guild("Guild.Transfer", context.uid, req.msg.target_uid)
    return r2c("PBGuildTransferRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildAnswerTransferReqCmd(req)
    return with_guild_op_lock("answer_transfer", "PBGuildAnswerTransferRspCmd", req, function()
    local res = call_guild("Guild.AnswerTransfer", context.uid, req.msg.accept)
    return r2c("PBGuildAnswerTransferRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildExpelReqCmd(req)
    return with_guild_op_lock("expel_member", "PBGuildExpelRspCmd", req, function()
    local res = call_guild("Guild.Expel", context.uid, req.msg.target_uid)
    return r2c("PBGuildExpelRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildSetDutyRightsReqCmd(req)
    return with_guild_op_lock("set_duty_rights", "PBGuildSetDutyRightsRspCmd", req, function()
    local res = call_guild("Guild.SetDutyRights", context.uid, req.msg.duty_id, req.msg.rights_mask)
    return r2c("PBGuildSetDutyRightsRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildQuitReqCmd(req)
    return with_guild_op_lock("quit_guild", "PBGuildQuitRspCmd", req, function()
    local res = call_guild("Guild.Quit", context.uid)
    if res and res.code == ErrorCode.None then
        if res.unlocked_uniqids and #res.unlocked_uniqids > 0 then
            clear_appraise_locks(res.unlocked_uniqids, nil)
        else
            clear_appraise_locks(nil, nil)
        end
        apply_guild_left(true)
    end
    return r2c("PBGuildQuitRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildDismissReqCmd(req)
    return with_guild_op_lock("dismiss_guild", "PBGuildDismissRspCmd", req, function()
    local res = call_guild("Guild.Dismiss", context.uid, req.msg.confirm_name or "")
    return r2c("PBGuildDismissRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildModifyNameReqCmd(req)
    return with_guild_op_lock("modify_name", "PBGuildModifyNameRspCmd", req, function()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildModifyNameRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    -- 先校验新宗门名，避免先扣灵石再回滚
    local min_len = GuildDef.GetBaseConst("NameMinLen", 2)
    local max_len = GuildDef.GetBaseConst("NameMaxLen", 8)
    local prefix = GuildDef.GetBaseStrConst("ReserveNamePrefix", "违规宗门")
    local name_ok, name_reason = WordFilter.ValidateGuildName(req.msg.new_name or "", min_len, max_len, prefix)
    if not name_ok then
        return r2c("PBGuildModifyNameRspCmd", {
            code = (name_reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid,
            error = name_reason,
        }, req)
    end
    local cost_coin = GuildDef.GetBaseConst("CreateCostCoinId", COIN_STONE)
    local cost_num = GuildDef.GetBaseConst("RenameCostNum", 3000)
    -- V12.6 (7.A): 违规宗门名（以 ReserveNamePrefix 开头）首次改名免费
    local cur_gname = attr.guild_name or ""
    if prefix ~= "" and cur_gname:sub(1, #prefix) == prefix then
        cost_num = 0
    end
    if cost_num > 0 and get_effective_coin_count(cost_coin) < cost_num then
        return r2c("PBGuildModifyNameRspCmd", { code = ErrorCode.CoinNotEnough }, req)
    end
    local change_log = nil
    if cost_num > 0 then
        local pay_code
        pay_code, change_log = add_coins({ [cost_coin] = -cost_num }, ItemDef.ChangeReason.GuildRename)
        if pay_code ~= ErrorCode.None then
            return r2c("PBGuildModifyNameRspCmd", { code = pay_code }, req)
        end
    end
    local res = call_guild("Guild.ModifyName", context.uid, req.msg.new_name or "")
    if not res or res.code ~= ErrorCode.None then
        if change_log then
            scripts.Bag.RollBackWithChange(change_log)
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildRename, false)
        end
        return r2c("PBGuildModifyNameRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    return r2c("PBGuildModifyNameRspCmd", { code = ErrorCode.None }, req)
    end)
end

function GuildProxy.PBGuildModifyBadgeReqCmd(req)
    return with_guild_op_lock("modify_badge", "PBGuildModifyBadgeRspCmd", req, function()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildModifyBadgeRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    -- 先校验宗印单字，避免先扣灵石再回滚
    local badge_ok, badge_reason = WordFilter.ValidateBadgeChar(req.msg.new_badge_char or "")
    if not badge_ok then
        return r2c("PBGuildModifyBadgeRspCmd", {
            code = (badge_reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid,
            error = badge_reason,
        }, req)
    end
    local cost_coin = GuildDef.GetBaseConst("CreateCostCoinId", COIN_STONE)
    local cost_num = GuildDef.GetBaseConst("BadgeModifyCostNum", 1000)
    -- V12.6 (1.A): 仅切换已解锁宗印边框且未更改单字时免费
    local cur_badge = attr.guild_badge_char or ""
    if (req.msg.new_badge_char or "") == cur_badge then
        cost_num = 0
    end
    if cost_num > 0 and get_effective_coin_count(cost_coin) < cost_num then
        return r2c("PBGuildModifyBadgeRspCmd", { code = ErrorCode.CoinNotEnough }, req)
    end
    local change_log = nil
    if cost_num > 0 then
        local pay_code
        pay_code, change_log = add_coins({ [cost_coin] = -cost_num }, ItemDef.ChangeReason.GuildModifyBadge)
        if pay_code ~= ErrorCode.None then
            return r2c("PBGuildModifyBadgeRspCmd", { code = pay_code }, req)
        end
    end
    local res = call_guild("Guild.ModifyBadge", context.uid, req.msg.new_badge_char or "", req.msg.badge_frame_id or 0)
    if not res or res.code ~= ErrorCode.None then
        if change_log then
            scripts.Bag.RollBackWithChange(change_log)
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildModifyBadge, false)
        end
        return r2c("PBGuildModifyBadgeRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    return r2c("PBGuildModifyBadgeRspCmd", { code = ErrorCode.None }, req)
    end)
end

function GuildProxy.PBGuildSetVicePresidentReqCmd(req)
    return with_guild_op_lock("set_vice_president", "PBGuildSetVicePresidentRspCmd", req, function()
    local res = call_guild("Guild.SetVicePresident", context.uid, req.msg.target_uid, req.msg.appoint)
    return r2c("PBGuildSetVicePresidentRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildModifyJoinSettingReqCmd(req)
    return with_guild_op_lock("modify_join_setting", "PBGuildModifyJoinSettingRspCmd", req, function()
    local res = call_guild("Guild.ModifyJoinSetting", context.uid, req.msg.join_mode or 0, req.msg.min_level or 10, req.msg.recruit_notice)
    return r2c("PBGuildModifyJoinSettingRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildBatchAnswerApplyReqCmd(req)
    return with_guild_op_lock("batch_answer_apply", "PBGuildBatchAnswerApplyRspCmd", req, function()
    local res = call_guild("Guild.BatchAnswerApply", context.uid, req.msg.agree)
    return r2c("PBGuildBatchAnswerApplyRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildClaimWeekChestReqCmd(req)
    return with_guild_op_lock("claim_week_chest", "PBGuildClaimWeekChestRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildClaimWeekChestRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local award_id = req.msg.award_id or 0
    local cfg = GameCfg.PeriodAward and GameCfg.PeriodAward[award_id]
    if not cfg or cfg.type ~= 3 then
        return r2c("PBGuildClaimWeekChestRspCmd", { code = ErrorCode.ParamInvalid or ErrorCode.OperationNotPermit }, req)
    end
    -- 按 type==3 顺序计算 bit_idx (0..3)
    local chests = {}
    for _, row in pairs(GameCfg.PeriodAward) do
        if type(row) == "table" and row.type == 3 then
            chests[#chests + 1] = row
        end
    end
    table.sort(chests, function(a, b) return (a.award_target or 0) < (b.award_target or 0) end)
    local bit_idx = nil
    for i, r in ipairs(chests) do
        if r.id == award_id then
            bit_idx = i - 1
            break
        end
    end
    if bit_idx == nil then
        return r2c("PBGuildClaimWeekChestRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local bit = 1 << bit_idx
    if ((guild_ext.week_chest_mask or 0) & bit) ~= 0 then
        return r2c("PBGuildClaimWeekChestRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    if (guild_ext.week_personal_active or 0) < (cfg.award_target or 0) then
        return r2c("PBGuildClaimWeekChestRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    -- 先置位防重入，再发奖励（复用 PeriodAward award map<int32,int32>）
    guild_ext.week_chest_mask = (guild_ext.week_chest_mask or 0) | bit
    mark_ext_dirty()
    local item_list = {}
    local coin_list = {}
    for rid, rcnt in pairs(cfg.award or {}) do
        if rcnt and rcnt > 0 then
            if GameCfg.Coin and GameCfg.Coin[rid] then
                coin_list[#coin_list + 1] = { coin_id = rid, coin_count = rcnt }
            else
                item_list[#item_list + 1] = { id = rid, count = rcnt }
            end
        end
    end
    grant_guild_rewards_or_mail(item_list, coin_list, ItemDef.ChangeReason.GuildReward)
    return r2c("PBGuildClaimWeekChestRspCmd", {
        code = ErrorCode.None,
        new_mask = guild_ext.week_chest_mask,
    }, req)
    end)
end

function GuildProxy.PBGuildModifyNoticeReqCmd(req)
    return with_guild_op_lock("modify_notice", "PBGuildModifyNoticeRspCmd", req, function()
    local res = call_guild("Guild.ModifyNotice", context.uid, req.msg.notice or "")
    return r2c("PBGuildModifyNoticeRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildUpgradeBuildingReqCmd(req)
    return with_guild_op_lock("upgrade_building", "PBGuildUpgradeBuildingRspCmd", req, function()
    local res = call_guild("Guild.UpgradeBuilding", context.uid, req.msg.building_id)
    return r2c("PBGuildUpgradeBuildingRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

-- ============================================================================
-- C2S: 双轨捐献 (0/A/B/C 自由混选 + 两阶段回滚 + 10% 溢出缓冲 + 两段式满级)
-- ============================================================================

function GuildProxy.PBGuildDonateReqCmd(req)
    return with_guild_op_lock("donate", "PBGuildDonateRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildDonateRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end

    local donate_type = req.msg.donate_type
    local tier = req.msg.tier
    local cfg_id = req.msg.cfg_id or 0
    local daily_cat = nil
    if donate_type == EGuildDonateType.eDonate_Material or (cfg_id > 0 and GameCfg.GuildDonateConfig and GameCfg.GuildDonateConfig[cfg_id] and GameCfg.GuildDonateConfig[cfg_id].donate_type == EGuildDonateType.eDonate_Material) then
        local cat_res = call_guild("Guild.GetDailyDonateCategory")
        if cat_res and cat_res.code == ErrorCode.None and cat_res.cat_id then
            daily_cat = cat_res.cat_id
        else
            daily_cat = GuildDef.GetDonateRotationGroup()
        end
    end
    local cfg = nil
    if cfg_id > 0 then
        cfg = GameCfg.GuildDonateConfig and GameCfg.GuildDonateConfig[cfg_id]
    elseif GameCfg.GuildDonateConfig then
        local rot_group = (donate_type == EGuildDonateType.eDonate_Material) and (daily_cat or 1) or 0
        for _, row in pairs(GameCfg.GuildDonateConfig) do
            if row.donate_type == donate_type and row.tier == tier and row.rotation_group == rot_group then
                cfg = row
                break
            end
        end
    end
    if not cfg then
        return r2c("PBGuildDonateRspCmd", { code = ErrorCode.ParamInvalid or ErrorCode.OperationNotPermit }, req)
    end

    if cfg.donate_type == EGuildDonateType.eDonate_Material then
        if cfg.rotation_group ~= daily_cat then
            return r2c("PBGuildDonateRspCmd", { code = ErrorCode.OperationNotPermit }, req)
        end
        local limit = GuildDef.GetBaseConst("DailyDonateMatLimit", 5)
        if (guild_ext.donate_mat_cnt or 0) >= limit then
            return r2c("PBGuildDonateRspCmd", { code = ErrorCode.GuildDonateDailyLimit }, req)
        end
    elseif cfg.donate_type == EGuildDonateType.eDonate_Coin then
        local limit = GuildDef.GetBaseConst("DailyDonateCoinLimit", 5)
        if (guild_ext.donate_coin_cnt or 0) >= limit then
            return r2c("PBGuildDonateRspCmd", { code = ErrorCode.GuildDonateDailyLimit }, req)
        end
    else
        return r2c("PBGuildDonateRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end

    local fortune_id = get_today_fortune_id()
    local fortune_used = false
    local coin_cost = cfg.coin_cost or 0
    if cfg.donate_type == EGuildDonateType.eDonate_Coin and fortune_id == 9 then
        -- 破财引福: 灵币捐献费用 +10%
        coin_cost = math.floor(coin_cost * 1.10 + 0.5)
        fortune_used = true
    end

    local final_contrib = cfg.add_contribute or 0
    if fortune_id == 4 then
        -- 香火鼎盛: 捐献贡献 +30%
        final_contrib = math.floor(final_contrib * 1.30 + 0.5)
        fortune_used = true
    elseif fortune_id == 9 then
        -- 破财引福: 捐献贡献 +40%
        final_contrib = math.floor(final_contrib * 1.40 + 0.5)
        fortune_used = true
    elseif fortune_id == 10 then
        -- 大凶·诸事不宜: 捐献贡献 -10%（集满 3 香同门护道符可豁免）
        if not guild_ext.divination_talisman_active then
            local div_state = call_guild("Guild.GetDivinationResonance", context.uid)
            if div_state and (div_state.self_peace_incense_cnt or 0) >= 3 then
                guild_ext.divination_talisman_active = true
            end
        end
        if not guild_ext.divination_talisman_active then
            final_contrib = math.max(1, math.floor(final_contrib * 0.90 + 0.5))
        end
    end

    local change_log = {}
    if cfg.donate_type == EGuildDonateType.eDonate_Material then
        -- P0 修复: Bag.CheckItemsEnough / DelItems 要求 count < 0 且 pos = 0，并返回整数 ErrorCode (0 == None)
        -- 传入绑材规范 ID (43xxx) 由 Bag 原生实现「绑材优先扣除，不足自动补非绑(41xxx)」
        local del_items = {}
        for item_id, cnt in pairs(cfg.item_recipe or {}) do
            del_items[item_id] = { id = item_id, count = -math.abs(cnt), pos = 0 }
        end
        local check_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, del_items, {})
        if check_code ~= ErrorCode.None then
            return r2c("PBGuildDonateRspCmd", { code = check_code }, req)
        end
        local del_code = scripts.Bag.DelItems(BagDef.BagType.Cangku, del_items, {}, change_log)
        if del_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildDonateRspCmd", { code = del_code }, req)
        end
    else
        if scripts.Bag.GetCoinCount(COIN_LINGBI) < coin_cost then
            return r2c("PBGuildDonateRspCmd", { code = ErrorCode.CoinNotEnough }, req)
        end
        local coin_code = scripts.Bag.DealCoins({ [COIN_LINGBI] = { coin_id = COIN_LINGBI, coin_count = -coin_cost } }, change_log, false)
        if coin_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildDonateRspCmd", { code = coin_code }, req)
        end
    end

    local res = call_guild("Guild.Donate", context.uid, cfg.donate_type, final_contrib, cfg.add_guild_exp or 0, cfg.add_guild_fund or 0)
    if not res or res.code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_log)
        return r2c("PBGuildDonateRspCmd", { code = (res and res.code) or ErrorCode.ServerInternalError }, req)
    end

    if fortune_used then
        lock_divination_if_active()
    end

    -- 发放个人贡献点
    local used_cnt = 0
    if cfg.donate_type == EGuildDonateType.eDonate_Material then
        guild_ext.donate_mat_cnt = (guild_ext.donate_mat_cnt or 0) + 1
        used_cnt = guild_ext.donate_mat_cnt
    else
        guild_ext.donate_coin_cnt = (guild_ext.donate_coin_cnt or 0) + 1
        used_cnt = guild_ext.donate_coin_cnt
    end
    scripts.Bag.DealCoins({ [COIN_CONTRIB] = { coin_id = COIN_CONTRIB, coin_count = final_contrib } }, change_log, false)
    scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildDonate, false)
    add_guild_contribute(final_contrib, "guild_donate", true)
    add_week_active(10)
    mark_ext_dirty()
    GuildProxy.OnGuildMissionProgress(95, 1)

    return r2c("PBGuildDonateRspCmd", {
        code = ErrorCode.None,
        add_contrib = final_contrib,
        new_exp = res.new_exp or 0,
        new_exp_overflow = res.new_exp_overflow or 0,
        new_fund = res.new_fund or 0,
        new_reserve_fund = 0,
        used_cnt = used_cnt,
    }, req)
    end)
end

-- ============================================================================
-- C2S: 每日差事 (3条/日 + 1次免费重随)
-- ============================================================================

local function mission_arr_matches_params(target_arr, params)
    if not target_arr or #target_arr == 0 or target_arr[1] == 0 or params == nil then
        return true
    end
    local allow = {}
    for _, v in ipairs(target_arr) do
        allow[v] = true
    end
    if type(params) == "number" then
        return allow[params] == true
    end
    if type(params) == "table" then
        local keys = { "chapter", "chapter_id", "id", 1 }
        for _, k in ipairs(keys) do
            local val = params[k]
            if type(val) == "number" and allow[val] then
                return true
            end
        end
        for _, val in pairs(params) do
            if type(val) == "number" and allow[val] then
                return true
            end
        end
        return false
    end
    return true
end

function GuildProxy.OnGuildMissionProgress(cond_id, add_val, params)
    if not guild_ext or not cond_id or not add_val or add_val <= 0 then
        return
    end
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return
    end
    check_resets()
    local tbl = GameCfg.GuildDailyMissionConfig
    if not tbl then return end
    local changed = false
    for _, m in ipairs(guild_ext.daily_missions or {}) do
        if m.state == 0 then
            local row = tbl[m.mission_id]
            if row and row.target1 == cond_id and mission_arr_matches_params(row.target1_arr, params) then
                m.cur_value = math.min(m.target_val or 1, (m.cur_value or 0) + add_val)
                if m.cur_value >= (m.target_val or 1) then
                    m.state = 1
                end
                changed = true
            end
        end
    end
    if changed then
        mark_ext_dirty()
    end
end

function GuildProxy.PBGuildRerollMissionReqCmd(req)
    return with_guild_op_lock("reroll_mission", "PBGuildRerollMissionRspCmd", req, function()
    check_resets()
    local slot_idx = (req.msg.slot_index or 0) + 1 -- proto 0..2 -> lua 1..3
    local free_limit = GuildDef.GetBaseConst("DailyMissionFreeReroll", 1)
    if (guild_ext.daily_reroll_used or 0) >= free_limit then
        return r2c("PBGuildRerollMissionRspCmd", { code = ErrorCode.GuildMissionRerollLimit }, req)
    end
    local cur = guild_ext.daily_missions and guild_ext.daily_missions[slot_idx]
    if not cur or cur.state ~= 0 then
        return r2c("PBGuildRerollMissionRspCmd", { code = ErrorCode.GuildMissionRerollInvalid }, req)
    end
    local exclude = {}
    local other_has_hard_social = false
    for idx, m in ipairs(guild_ext.daily_missions) do
        exclude[m.mission_id] = true
        if idx ~= slot_idx and GuildDef.IsHardSocialMission(m.mission_id) then
            other_has_hard_social = true
        end
    end
    local attr = get_user_attr()
    local row = draw_one_mission(exclude, (attr and attr.account_level) or 1, other_has_hard_social)
    if not row then
        return r2c("PBGuildRerollMissionRspCmd", { code = ErrorCode.GuildMissionRerollInvalid }, req)
    end
    local new_item = {
        mission_id = row.id,
        cur_value = 0,
        target_val = row.target1_data or 1,
        state = 0,
    }
    guild_ext.daily_missions[slot_idx] = new_item
    guild_ext.daily_reroll_used = (guild_ext.daily_reroll_used or 0) + 1
    mark_ext_dirty()
    return r2c("PBGuildRerollMissionRspCmd", {
        code = ErrorCode.None,
        new_item = new_item,
        used_reroll = guild_ext.daily_reroll_used,
    }, req)
    end)
end

function GuildProxy.PBGuildClaimMissionReqCmd(req)
    return with_guild_op_lock("mission_claim", "PBGuildClaimMissionRspCmd", req, function()
    check_resets()
    local mission_id = req.msg.mission_id
    local target_m = nil
    for _, m in ipairs(guild_ext.daily_missions or {}) do
        if m.mission_id == mission_id then
            target_m = m
            break
        end
    end
    if not target_m or target_m.state ~= 1 then
        return r2c("PBGuildClaimMissionRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local row = GameCfg.GuildDailyMissionConfig and GameCfg.GuildDailyMissionConfig[mission_id]
    if not row then
        return r2c("PBGuildClaimMissionRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local final_contrib = row.reward_contribute or 0
    local fortune_used = false
    if get_today_fortune_id() == 4 then
        -- 香火鼎盛: 每日差事贡献 +30%
        final_contrib = math.floor(final_contrib * 1.30 + 0.5)
        fortune_used = true
    end
    local res = call_guild("Guild.AddMissionFund", context.uid, row.reward_guild_fund or 0, final_contrib)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildClaimMissionRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    if fortune_used then
        lock_divination_if_active()
    end
    target_m.state = 2
    add_week_active(25)
    mark_ext_dirty()
    add_guild_contribute(final_contrib, "guild_daily_mission", false)
    return r2c("PBGuildClaimMissionRspCmd", {
        code = ErrorCode.None,
        add_contrib = final_contrib,
        new_fund = res.new_fund or 0,
        new_reserve_fund = 0,
    }, req)
    end)
end

-- ============================================================================
-- C2S: 5-D 功勋商店 (强绑定 + 隔离可回捐道具 + 个人限购换宗不重置)
-- ============================================================================

local function get_shop_quota_table_and_max(row, quota_tier)
    local qt = row.quota_type
    local tbl = guild_ext.shop_weekly_buy
    if qt == 2 then
        tbl = guild_ext.shop_forever_buy
    elseif qt == 3 then
        tbl = guild_ext.shop_daily_buy
    end
    local bonus = 0
    if quota_tier >= 2 then
        bonus = row.lv20_bonus_quota or 0
    elseif quota_tier >= 1 then
        bonus = row.lv10_bonus_quota or 0
    end
    return tbl, (row.quota_num or 0) + bonus
end

function GuildProxy.PBGuildShopGetListReqCmd(req)
    check_resets()
    local shelf_type = req.msg.shelf_type or 1
    local meta = call_guild("Guild.GetShopMeta")
    local treasure_lv = (meta and meta.treasure_lv) or 1
    local discount_bp = math.max(0, math.min(5000, (meta and meta.discount_bp) or 0))
    if get_today_fortune_id() == 3 then
        -- 百宝惠民: 百宝阁可折商品享 85 折 (-1500 bp)
        discount_bp = math.max(0, math.min(5000, discount_bp + 1500))
    end
    local quota_tier = (meta and meta.quota_tier) or 0
    if meta and meta.code and meta.code ~= ErrorCode.None then
        return r2c("PBGuildShopGetListRspCmd", { code = meta.code }, req)
    end

    local items = {}
    for id, row in pairs(GameCfg.GuildShopConfig or {}) do
        if type(row) == "table" and row.shelf_type == shelf_type then
            local tbl, max_quota = get_shop_quota_table_and_max(row, quota_tier)
            local real_price = (row.allow_discount == 1)
                and math.max(1, math.floor((row.default_price or 0) * (10000 - discount_bp) / 10000))
                or (row.default_price or 0)
            items[#items + 1] = {
                cfg_id = id,
                real_price = real_price,
                bought_cnt = tbl[id] or 0,
                max_quota = max_quota,
                unlocked = (row.enabled == 1) and (treasure_lv >= (row.unlock_building_lv or 1)),
            }
        end
    end
    table.sort(items, function(a, b) return a.cfg_id < b.cfg_id end)
    return r2c("PBGuildShopGetListRspCmd", {
        code = ErrorCode.None,
        treasure_lv = treasure_lv,
        discount_bp = discount_bp,
        items = items,
    }, req)
end

function GuildProxy.PBGuildShopBuyReqCmd(req)
    return with_guild_op_lock("shop_buy", "PBGuildShopBuyRspCmd", req, function()
    check_resets()
    local cfg_id = req.msg.cfg_id
    local raw_cnt = tonumber(req.msg.count)
    if not raw_cnt or raw_cnt ~= raw_cnt or raw_cnt <= 0 then
        return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.ParamInvalid }, req)
    end
    local count = math.min(999, math.floor(raw_cnt))
    local row = GameCfg.GuildShopConfig and GameCfg.GuildShopConfig[cfg_id]
    if not row or row.enabled ~= 1 then
        return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopNotEnabled }, req)
    end
    local meta = call_guild("Guild.GetShopMeta")
    if meta and meta.code and meta.code ~= ErrorCode.None then
        return r2c("PBGuildShopBuyRspCmd", { code = meta.code }, req)
    end
    local treasure_lv = (meta and meta.treasure_lv) or 1
    local discount_bp = math.max(0, math.min(5000, (meta and meta.discount_bp) or 0))
    local fortune_discounted = false
    if get_today_fortune_id() == 3 and row.allow_discount == 1 then
        discount_bp = math.max(0, math.min(5000, discount_bp + 1500))
        fortune_discounted = true
    end
    local quota_tier = (meta and meta.quota_tier) or 0
    if treasure_lv < (row.unlock_building_lv or 1) then
        return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopBuildingLocked }, req)
    end

    local quota_tbl, max_quota = get_shop_quota_table_and_max(row, quota_tier)
    local bought = quota_tbl[cfg_id] or 0
    if max_quota > 0 and bought + count > max_quota then
        return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopQuotaExceeded }, req)
    end

    -- 货币/绑定门票上限拦截 (Q5-A: 防超 Coin.max_num 如 7/7)
    if row.reward_type == 1 then
        local r_coin_cfg = GameCfg.Coin and GameCfg.Coin[row.reward_id]
        local cur_num = scripts.Bag.GetCoinCount(row.reward_id)
        local add_num = (row.reward_num or 1) * count
        if r_coin_cfg and r_coin_cfg.max_num and cur_num + add_num > r_coin_cfg.max_num then
            return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopCoinCapReached }, req)
        end
    end

    local unit_price = (row.allow_discount == 1)
        and math.max(1, math.floor((row.default_price or 0) * (10000 - discount_bp) / 10000))
        or (row.default_price or 0)
    local total_cost = unit_price * count
    local cost_coin_id = row.cost_coin_id or COIN_CONTRIB
    if scripts.Bag.GetCoinCount(cost_coin_id) < total_cost then
        return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopCoinNotEnough }, req)
    end

    local change_log = {}
    local pay_code = scripts.Bag.DealCoins({ [cost_coin_id] = { coin_id = cost_coin_id, coin_count = -total_cost } }, change_log, false)
    if pay_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_log)
        return r2c("PBGuildShopBuyRspCmd", { code = pay_code }, req)
    end

    -- 发放强制绑定奖励（永久称号/头像框外观商品直接解锁至玩家图鉴，避免道具卡沉底无法直接穿戴）
    local direct_skin_cfg = (row.reward_type == 2) and (GameCfg.Item and GameCfg.Item[row.reward_id]) or nil
    if row.reward_type == 1 then
        local add_code = scripts.Bag.DealCoins({
            [row.reward_id] = { coin_id = row.reward_id, coin_count = (row.reward_num or 1) * count },
        }, change_log, true)
        if add_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopCoinCapReached }, req)
        end
    elseif row.quota_type == 2 and direct_skin_cfg and direct_skin_cfg.use_type == 1 and (direct_skin_cfg.use_skin or 0) > 0
        and scripts.ItemImage and scripts.ItemImage.AddItemImage then
        if scripts.ItemImage.CheckImageValid and scripts.ItemImage.CheckImageValid(direct_skin_cfg.use_skin) then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.GuildShopQuotaExceeded }, req)
        end
        local change_image_ids = {}
        local unlock_code = scripts.ItemImage.AddItemImage(direct_skin_cfg.use_skin, change_image_ids, true)
        if unlock_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildShopBuyRspCmd", { code = unlock_code }, req)
        end
        if scripts.ItemImage.SaveAndSync and #change_image_ids > 0 then
            scripts.ItemImage.SaveAndSync(change_image_ids)
        end
    else
        local si, ui, sc = {}, {}, {}
        local ok_build = ItemDefine.GetItemDataFromIdCount({ { id = row.reward_id, count = (row.reward_num or 1) * count } }, {}, si, ui, sc)
        if ok_build == false or (table.size(si) + table.size(ui) + table.size(sc)) == 0 then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildShopBuyRspCmd", { code = ErrorCode.ConfigError or ErrorCode.ServerInternalError }, req)
        end
        local add_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, change_log)
        if add_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildShopBuyRspCmd", { code = add_code }, req)
        end
    end

    quota_tbl[cfg_id] = bought + count
    if fortune_discounted then
        lock_divination_if_active()
    end
    mark_ext_dirty()
    scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildShopBuy, false)
    return r2c("PBGuildShopBuyRspCmd", {
        code = ErrorCode.None,
        cfg_id = cfg_id,
        new_bought_cnt = quota_tbl[cfg_id],
        remain_coin = scripts.Bag.GetCoinCount(cost_coin_id),
    }, req)
    end)
end

-- ============================================================================
-- C2S & 结算: 3-A 每日宗门鬼王讨伐
-- ============================================================================

function GuildProxy.PBGuildBossGetRankReqCmd(req)
    local attr = get_user_attr()
    local res, err = cluster.call(3004, "rank", "RankMgr.GetGuildBossRank", (attr and attr.guild_id) or 0)
    if not res then
        return r2c("PBGuildBossGetRankRspCmd", { code = ErrorCode.None, top3 = {}, error = tostring(err or "") }, req)
    end
    return r2c("PBGuildBossGetRankRspCmd", {
        code = res.code or ErrorCode.None,
        top3 = res.top3 or {},
        self_item = res.self_item,
    }, req)
end

--- 由 Room.GameSettle 在 chapter_id == 4001 时调用
---@param settle_info table
function GuildProxy.OnGuildBossSettle(settle_info)
    check_resets()
    local attr = get_user_attr()
    local gid = (attr and attr.guild_id) or 0
    if gid == 0 or not settle_info then
        return
    end
    -- V11.2: 每日不限次挑战（仅按当日单场最高伤害补差发奖与累加全宗总伤害，仅首场发周活跃）
    guild_ext.boss_attempts_today = (guild_ext.boss_attempts_today or 0) + 1
    guild_ext.boss_entered_today = 1

    local acc_lv = (attr and attr.account_level) or 1
    local raw_score = settle_info.guild_boss_score or 0
    local break_cnt = settle_info.guild_boss_break_cnt or 0
    local stay_sec = settle_info.guild_boss_stay_sec or 0
    -- State.NoDie 锁血至 1.1 后常规面板扣血量 damage_value 可能为 0，须结合个人实测得分 raw_score 判定有效输出
    local direct_dmg = math.max(tonumber(settle_info.damage_value) or 0, raw_score)

    -- 按账户等级段匹配四档与服务端反作弊硬帽
    local tier_rows = {}
    local hard_cap = 1500000
    for _, row in pairs(GameCfg.GuildBossStageConfig or {}) do
        if acc_lv >= (row.acc_lv_min or 1) and acc_lv <= (row.acc_lv_max or 999) then
            tier_rows[row.tier] = row
            hard_cap = row.score_hard_cap or hard_cap
        end
    end
    local score = math.min(raw_score, hard_cap)
    local reached_tier = 0
    for t = 1, 4 do
        if tier_rows[t] and score >= (tier_rows[t].score_threshold or 0) then
            reached_tier = t
        end
    end

    local min_stay = GuildDef.GetBaseConst("GuildBossMinStaySec", 60)
    local consolation = GuildDef.GetBaseConst("GuildBossConsolationContrib", 5)
    local prev_tier = guild_ext.boss_claimed_tier_today or 0
    local add_contrib = 0
    local add_lingbi = 0
    local add_boss_boxes = 0

    if reached_tier > prev_tier then
        if stay_sec >= min_stay then
            local prev_c = (prev_tier > 0 and tier_rows[prev_tier] and tier_rows[prev_tier].reward_contribute) or 0
            local prev_l = (prev_tier > 0 and tier_rows[prev_tier] and tier_rows[prev_tier].reward_lingbi) or 0
            local new_c = (tier_rows[reached_tier] and tier_rows[reached_tier].reward_contribute) or 0
            local new_l = (tier_rows[reached_tier] and tier_rows[reached_tier].reward_lingbi) or 0
            add_contrib = math.max(0, new_c - prev_c)
            -- Q22-A: 灵币与当日鬼王皮肤碎片自选礼包仅在参战 >= 60s 且达第 1 档起按新增档位补差发放至仓库
            if reached_tier >= 1 then
                add_lingbi = math.max(0, new_l - prev_l)
                add_boss_boxes = math.max(0, reached_tier - prev_tier)
            end
            guild_ext.boss_claimed_tier_today = reached_tier
        elseif prev_tier == 0 and (guild_ext.boss_attempts_today or 0) == 1 and direct_dmg > 0 then
            -- 早退 (<60s) 不锁定当日档位，避免误掉线导致后续正常讨伐无法领灵币；仅首次发安慰贡献点
            add_contrib = consolation
        end
    elseif reached_tier == 0 and prev_tier == 0 and (guild_ext.boss_attempts_today or 0) == 1 and direct_dmg > 0 then
        -- 未达第 1 档但伤害 > 0：仅当日首次发 5 贡献点安慰奖（0 灵币），防刷
        add_contrib = consolation
    end

    if add_contrib > 0 or add_lingbi > 0 then
        if add_lingbi > 0 then
            add_coins({ [COIN_LINGBI] = add_lingbi }, ItemDef.ChangeReason.GuildReward)
        end
        if add_contrib > 0 then
            add_guild_contribute(add_contrib, "guild_boss_settle", false)
        end
    end
    if add_boss_boxes > 0 then
        local rot_cfg = GuildDef.GetTodayBossRotation and GuildDef.GetTodayBossRotation() or nil
        local select_box_id = (rot_cfg and rot_cfg.select_box_id) or 354055
        grant_guild_rewards_or_mail({ { id = select_box_id, count = add_boss_boxes } }, {}, ItemDef.ChangeReason.GuildReward)
    end

    -- 正差值增量更新周榜与里程碑 (Q21-A)
    local delta_score = math.max(0, score - (guild_ext.boss_best_score_today or 0))
    local delta_breaks = math.max(0, break_cnt - (guild_ext.boss_best_breaks_today or 0))
    if score > (guild_ext.boss_best_score_today or 0) then
        guild_ext.boss_best_score_today = score
    end
    if break_cnt > (guild_ext.boss_best_breaks_today or 0) then
        guild_ext.boss_best_breaks_today = break_cnt
    end
    if direct_dmg > 0 then
        guild_ext.boss_joined_this_week = true
        if (guild_ext.week_bind_guild_id or 0) == 0 then
            guild_ext.week_bind_guild_id = gid
        end
        local qualified_tier1 = ((guild_ext.boss_claimed_tier_today or 0) >= 1)
        call_guild("Guild.ReportBossProgress", context.uid, delta_breaks, delta_score,
            guild_ext.boss_best_score_today or 0, guild_ext.boss_attempts_today or 0, qualified_tier1)
    end

    -- V11.2 修复无限刷周活跃漏洞: 仅每日首次有效讨伐发放 +15 周活跃
    if (guild_ext.boss_attempts_today or 0) == 1 then
        add_week_active(15)
    end
    mark_ext_dirty()
    GuildProxy.OnGuildMissionProgress(96, 1)
end

-- ============================================================================
-- V11.2 C2S: 每日供奉公库加饷 / 聚义堂协战 / 鉴宝斋掌眼 / 灵签阁占卜
-- ============================================================================

function GuildProxy.PBGuildSetSupplyStipendReqCmd(req)
    return with_guild_op_lock("set_supply_stipend", "PBGuildSetSupplyStipendRspCmd", req, function()
    local res = call_guild("Guild.SetSupplyStipend", context.uid, req.msg.stipend_tier or 0)
    return r2c("PBGuildSetSupplyStipendRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end)
end

function GuildProxy.PBGuildClaimSupplyReqCmd(req)
    return with_guild_op_lock("supply_claim", "PBGuildClaimSupplyRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildClaimSupplyRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    if guild_ext.supply_claimed_today then
        return r2c("PBGuildClaimSupplyRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local res = call_guild("Guild.ClaimSupply", context.uid)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildClaimSupplyRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    guild_ext.supply_claimed_today = true
    mark_ext_dirty()
    local item_list = {}
    local coin_list = {}
    if (res.total_lingbi or 0) > 0 then
        coin_list[#coin_list + 1] = { coin_id = COIN_LINGBI, coin_count = res.total_lingbi }
    end
    if (res.total_boxes or 0) > 0 then
        item_list[#item_list + 1] = { id = 354019, count = res.total_boxes }
    end
    grant_guild_rewards_or_mail(item_list, coin_list, ItemDef.ChangeReason.GuildReward)
    return r2c("PBGuildClaimSupplyRspCmd", {
        code = ErrorCode.None,
        claimed_days = res.claimed_days or 1,
        total_lingbi = res.total_lingbi or 0,
        total_boxes = res.total_boxes or 0,
    }, req)
    end)
end

--- 由 Room.GameSettle 在确认同宗组队通关后调用，累计真实可用的协战领奖次数
function GuildProxy.OnTeamAssistMatchCleared()
    check_resets()
    local attr = get_user_attr()
    if (attr and attr.guild_id or 0) == 0 then
        return
    end
    guild_ext.team_assist_earned_today = math.min(20, (guild_ext.team_assist_earned_today or 0) + 1)
    mark_ext_dirty()
end

function GuildProxy.PBGuildClaimTeamAssistReqCmd(req)
    return with_guild_op_lock("team_assist", "PBGuildClaimTeamAssistRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildClaimTeamAssistRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local used = guild_ext.team_assist_cnt_today or 0
    local earned = guild_ext.team_assist_earned_today or 0
    -- 严防零校验白嫖：必须实际完成过同宗组队对局后方可领取
    if used >= earned then
        return r2c("PBGuildClaimTeamAssistRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local buildings = call_guild("Guild.GetBuildingLevels")
    local juyi_lv = (buildings and buildings[3]) or 1
    local juyi_cfg = GuildDef.GetBuildingCfg(3, juyi_lv)
    local daily_limit = (juyi_cfg and juyi_cfg.param1) or 3
    local stones_each = (juyi_cfg and juyi_cfg.param2) or 2000
    local contrib_each = (juyi_cfg and juyi_cfg.param3) or 30
    if used >= daily_limit then
        return r2c("PBGuildClaimTeamAssistRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end

    local fortune_id = get_today_fortune_id()
    local fortune_used = false
    if fortune_id == 1 then
        -- 聚义生财: 聚义堂双强化石 ×2
        stones_each = stones_each * 2
        fortune_used = true
    elseif fortune_id == 9 then
        -- 破财引福: 聚义堂双强化石 +50%
        stones_each = math.floor(stones_each * 1.50 + 0.5)
        fortune_used = true
    elseif fortune_id == 11 then
        -- 紫气东来: 聚义堂双强化石 ×2，贡献 +20%
        stones_each = stones_each * 2
        contrib_each = math.floor(contrib_each * 1.20 + 0.5)
        fortune_used = true
    end

    guild_ext.team_assist_cnt_today = used + 1
    if fortune_used then
        lock_divination_if_active()
    end
    mark_ext_dirty()
    -- 同时发放等额法器强化石 (Coin 36) 与八卦强化石 (Coin 37)
    add_coins({
        [COIN_ENHANCE] = stones_each,
        [COIN_BAGUA_ENHANCE] = stones_each,
    }, ItemDef.ChangeReason.GuildReward)
    add_guild_contribute(contrib_each, "guild_team_assist", false)
    return r2c("PBGuildClaimTeamAssistRspCmd", {
        code = ErrorCode.None,
        claimed_cnt = guild_ext.team_assist_cnt_today,
        add_stones = stones_each,
        add_contrib = contrib_each,
    }, req)
    end)
end

local function find_cangku_antique(target_cfg_id, target_uniq_id)
    local bagdata = scripts.UserModel and scripts.UserModel.GetBagData and scripts.UserModel.GetBagData()
    local cangku = bagdata and bagdata[BagDef.BagType.Cangku]
    if not cangku or not cangku.items then
        return nil, nil, nil, false, nil
    end
    local locks = cangku.uniq_item_lock or {}
    -- 1) 优先匹配未锁定、非赝品且剩余可鉴定次数 > 0 的唯一古董 (625000..629999)
    for pos, it in pairs(cangku.items) do
        local ci = it and it.common_info
        local ant = it and it.special_info and it.special_info.antique_item
        local cid = ci and ci.config_id or 0
        local uid = ci and ci.uniqid or 0
        if cid >= ItemDefine.Antique.start and cid <= ItemDefine.Antique.End
            and ant and (ant.remain_identify_num or 0) > 0 and (ant.is_fake or 0) ~= 1
            and uid > 0 and not locks[uid]
            and GameCfg.AntiqueItem and GameCfg.AntiqueItem[cid] then
            if target_uniq_id > 0 then
                if uid == target_uniq_id and (target_cfg_id <= 0 or cid == target_cfg_id) then
                    return pos, cid, uid, false, cid
                end
            elseif target_cfg_id > 0 then
                if cid == target_cfg_id then
                    return pos, cid, uid, false, cid
                end
            else
                return pos, cid, uid, false, cid
            end
        end
    end
    -- 2) 兼容未开光堆叠古董 (77000..82000)，通过 LightConvert 映射真实古董 ID
    if target_uniq_id <= 0 then
        for pos, it in pairs(cangku.items) do
            local ci = it and it.common_info
            local cid = ci and ci.config_id or 0
            local cnt = ci and ci.item_count or 0
            if cid >= ItemDefine.StackAntique.start and cid <= ItemDefine.StackAntique.End and cnt > 0 then
                if target_cfg_id <= 0 or cid == target_cfg_id then
                    local lc = GameCfg.LightConvert and GameCfg.LightConvert[cid]
                    local real_cid = lc and lc.getid or 0
                    if real_cid > 0 and GameCfg.AntiqueItem and GameCfg.AntiqueItem[real_cid] then
                        return pos, cid, 0, true, real_cid
                    end
                end
            end
        end
    end
    return nil, nil, nil, false, nil
end

local function set_cangku_uniq_lock(uniq_id, locked)
    if not uniq_id or uniq_id <= 0 then
        return
    end
    local bagdata = scripts.UserModel and scripts.UserModel.MutGetBagData and scripts.UserModel.MutGetBagData()
    local cangku = bagdata and bagdata[BagDef.BagType.Cangku]
    if not cangku then
        return
    end
    cangku.uniq_item_lock = cangku.uniq_item_lock or {}
    -- 使用值 2 标记宗门鉴宝架托管锁，与玩家手动锁(1)区分，阻止客户端通过 PBBagItemLockReqCmd 提前解锁套利
    cangku.uniq_item_lock[uniq_id] = locked and 2 or nil
    if scripts.Bag and scripts.Bag.SaveAndLog then
        scripts.Bag.SaveAndLog({}, ItemDef.ChangeReason.GuildAppraiseLock, false)
    end
end

function GuildProxy.PBGuildAppraisePutReqCmd(req)
    return with_guild_op_lock("appraise", "PBGuildAppraisePutRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildAppraisePutRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local req_cfg_id = math.floor(tonumber(req.msg.item_cfg_id) or 0)
    local req_uniq_id = math.floor(tonumber(req.msg.item_uniq_id) or 0)
    local pos, found_cfg_id, item_uniq_id, is_stack, real_cfg_id = find_cangku_antique(req_cfg_id, req_uniq_id)
    if not pos or not found_cfg_id or not real_cfg_id then
        return r2c("PBGuildAppraisePutRspCmd", { code = ErrorCode.ItemNotEnough or ErrorCode.OperationNotPermit }, req)
    end

    local buildings = call_guild("Guild.GetBuildingLevels")
    local app_lv = (buildings and buildings[4]) or 1
    local fortune_id = get_today_fortune_id()
    local prepaid_fee = calc_appraise_coin_fee(real_cfg_id, app_lv, fortune_id)
    local owner_fake_cut_bonus = (fortune_id == 2) and 10 or 0

    -- 先校验古董额外鉴定材料与灵币余额，避免堆叠古董转换后因余额不足无法无损回退
    local a_cfg = GameCfg.AntiqueItem and GameCfg.AntiqueItem[real_cfg_id]
    local cost_items = {}
    local raw_coins = {}
    if a_cfg and a_cfg.identifycost then
        ItemDefine.GetItemsFromCfg(a_cfg.identifycost, 1, true, cost_items, raw_coins)
    end
    if table.size(cost_items) > 0 then
        local ic = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if ic ~= ErrorCode.None then
            return r2c("PBGuildAppraisePutRspCmd", { code = ic }, req)
        end
    end
    if scripts.Bag.GetCoinCount(COIN_LINGBI) < prepaid_fee then
        return r2c("PBGuildAppraisePutRspCmd", { code = ErrorCode.CoinNotEnough }, req)
    end

    -- 若玩家选择的是未开光堆叠古董，先在仓库内原子拆分转化为 1 件唯一古董再上锁寄放
    local item_cfg_id = real_cfg_id
    if is_stack then
        local conv_err, conv_log = scripts.Bag.GetSpecialItemFromCommonItem(BagDef.BagType.Cangku, pos, found_cfg_id)
        if conv_err ~= ErrorCode.None then
            return r2c("PBGuildAppraisePutRspCmd", { code = conv_err }, req)
        end
        local new_pos = nil
        if conv_log and conv_log[BagDef.BagType.Cangku] then
            for lpos, old_it in pairs(conv_log[BagDef.BagType.Cangku]) do
                if table.size(old_it) == 0 then
                    new_pos = lpos
                    break
                end
            end
        end
        if conv_log and table.size(conv_log) > 0 then
            scripts.Bag.SaveAndLog(conv_log, ItemDef.ChangeReason.GuildAppraisePut, false)
        end
        local m_err, new_item = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, new_pos or pos)
        if m_err ~= ErrorCode.None or not new_item or not new_item.common_info or (new_item.common_info.uniqid or 0) <= 0 then
            return r2c("PBGuildAppraisePutRspCmd", { code = ErrorCode.ServerInternalError }, req)
        end
        item_cfg_id = new_item.common_info.config_id
        item_uniq_id = new_item.common_info.uniqid
    end

    local change_log = {}
    if table.size(cost_items) > 0 then
        local del_c = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_log)
        if del_c ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return r2c("PBGuildAppraisePutRspCmd", { code = del_c }, req)
        end
    end
    local pay_code = scripts.Bag.DealCoins({ [COIN_LINGBI] = { coin_id = COIN_LINGBI, coin_count = -prepaid_fee } }, change_log, false)
    if pay_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_log)
        return r2c("PBGuildAppraisePutRspCmd", { code = pay_code }, req)
    end
    scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildAppraisePut, false)

    set_cangku_uniq_lock(item_uniq_id, true)
    local res = call_guild("Guild.AppraisePut", context.uid, attr.nick_name or "", item_cfg_id, item_uniq_id, prepaid_fee, owner_fake_cut_bonus)
    if not res or res.code ~= ErrorCode.None then
        set_cangku_uniq_lock(item_uniq_id, false)
        scripts.Bag.RollBackWithChange(change_log)
        scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildAppraisePut, false)
        return r2c("PBGuildAppraisePutRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    if fortune_id == 2 or fortune_id == 9 then
        lock_divination_if_active()
    end
    return r2c("PBGuildAppraisePutRspCmd", { code = ErrorCode.None, item = res.item }, req)
    end)
end

function GuildProxy.PBGuildAppraiseHelpReqCmd(req)
    return with_guild_op_lock("appraise", "PBGuildAppraiseHelpRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildAppraiseHelpRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local fortune_id = get_today_fortune_id()
    local extra_help_cap = (fortune_id == 6) and 2 or 0
    local res = call_guild("Guild.AppraiseHelp", context.uid, attr.nick_name or "", req.msg.shelf_id or 0, extra_help_cap)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildAppraiseHelpRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    local add_c = res.add_contrib or 0
    if fortune_id == 6 then
        -- 妙手掌眼: 帮鉴贡献 ×2 (同物主日限前 3 次有效)，帮鉴上限 +2 次
        if add_c > 0 then
            add_c = add_c * 2
        end
        lock_divination_if_active()
    end
    if add_c > 0 then
        add_guild_contribute(add_c, "guild_appraise_help", false)
    end
    GuildProxy.OnGuildMissionProgress(99, 1)
    return r2c("PBGuildAppraiseHelpRspCmd", {
        code = ErrorCode.None,
        item = res.item,
        add_contrib = add_c,
    }, req)
    end)
end

function GuildProxy.PBGuildAppraiseTakeReqCmd(req)
    return with_guild_op_lock("appraise", "PBGuildAppraiseTakeRspCmd", req, function()
    check_resets()
    local is_withdraw = req.msg.withdraw and true or false
    local res = call_guild("Guild.AppraiseTake", context.uid, req.msg.shelf_id or 0, is_withdraw)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildAppraiseTakeRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    set_cangku_uniq_lock(res.item_uniq_id or 0, false)
    local rsp_is_fake = false
    local rsp_final_price = 0
    local rsp_real_id = res.item_cfg_id or 0
    if (res.refund_fee or 0) > 0 then
        add_coins({ [COIN_LINGBI] = res.refund_fee }, ItemDef.ChangeReason.GuildAppraiseTake)
    elseif not is_withdraw then
        -- 鉴定完成取出：按项目真实古董配置表 AntiqueItem / AntiquePriceTagChangeRate 结算并完整落盘同步
        local bagdata = scripts.UserModel and scripts.UserModel.GetBagData and scripts.UserModel.GetBagData()
        local cangku = bagdata and bagdata[BagDef.BagType.Cangku]
        local target_pos = nil
        if cangku and cangku.items and (res.item_uniq_id or 0) > 0 then
            for pos, it in pairs(cangku.items) do
                if it and it.common_info and it.common_info.uniqid == res.item_uniq_id then
                    target_pos = pos
                    break
                end
            end
        end
        if target_pos then
            local err_c, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, target_pos)
            local ant = (err_c == ErrorCode.None and item_data and item_data.special_info) and item_data.special_info.antique_item or nil
            local a_cfg = GameCfg.AntiqueItem and GameCfg.AntiqueItem[res.item_cfg_id] or nil
            if ant and a_cfg and (ant.remain_identify_num or 0) > 0 and (ant.is_fake or 0) ~= 1 then
                local old_copy = table.copy(item_data, true) or item_data
                ant.remain_identify_num = math.max(0, ant.remain_identify_num - 1)
                -- 鉴宝斋掌眼降低赝品率 (真品率按 fake_cut_pct 比例提升，封顶 9800/10000)
                local base_true = tonumber(a_cfg.trueprobability) or 7000
                local fake_cut_pct = math.max(0, math.min(60, res.fake_cut_pct or 0))
                local boosted_true = math.min(9800, base_true + math.floor((10000 - base_true) * fake_cut_pct / 100))
                local _, is_succ = scripts.Bag.RandomSucc(boosted_true)
                local cur_price = (ant.price and ant.price.coin_count) or 0
                if is_succ == 0 then
                    ant.is_fake = 1
                    local _, fake_rate = scripts.Bag.RandomValue(70, 90)
                    fake_rate = fake_rate or 80
                    if ant.price then
                        ant.price.coin_count = math.floor(cur_price * (100 - fake_rate) / 100)
                    end
                else
                    ant.is_fake = 0
                    local random_pool = {}
                    for pid, w in pairs(a_cfg.priceprobability or {}) do
                        random_pool[pid] = w
                    end
                    local g_err, pid = scripts.Bag.RandomWeightedIndex(random_pool)
                    local matched_rcfg = nil
                    if g_err == ErrorCode.None and pid and GameCfg.AntiquePriceTagChangeRate then
                        for _, rcfg in pairs(GameCfg.AntiquePriceTagChangeRate) do
                            if rcfg.type == ant.quality and rcfg.pricechange == pid then
                                matched_rcfg = rcfg
                                local rv_err, rate_val = scripts.Bag.RandomValue(rcfg.lowlimit, rcfg.upperlimit)
                                if rv_err == ErrorCode.None and rate_val and ant.price then
                                    ant.price.coin_count = math.max(0, math.floor(cur_price * (100 + rate_val) / 100))
                                end
                                break
                            end
                        end
                    end
                    -- 补齐鉴宝斋掌眼真品词条抽取与历史记录(与个人鉴定 AntiqueShowcase 逻辑严格一致)
                    ant.tags = ant.tags or {}
                    ant.identify_histroy = ant.identify_histroy or {}
                    if matched_rcfg and matched_rcfg.pooltype and next(matched_rcfg.pooltype) ~= nil then
                        local existing_tag_ids = {}
                        for _, t in ipairs(ant.tags) do
                            if t.tag_id then
                                existing_tag_ids[t.tag_id] = true
                            end
                        end
                        local p_err, tagpool_id = scripts.Bag.RandomWeightedIndex(matched_rcfg.pooltype)
                        local pool_cfg = (p_err == ErrorCode.None and tagpool_id and GameCfg.AllTagPool) and GameCfg.AllTagPool[tagpool_id] or nil
                        if pool_cfg and pool_cfg.all_tag then
                            local tag_weight_map = {}
                            for tag_id, weight in pairs(pool_cfg.all_tag) do
                                local is_excluded = existing_tag_ids[tag_id]
                                if not is_excluded then
                                    local tag_cfg = GameCfg.AllTag and GameCfg.AllTag[tag_id]
                                    if tag_cfg and tag_cfg.exclusion then
                                        for _, ex_tag_id in pairs(tag_cfg.exclusion) do
                                            if existing_tag_ids[ex_tag_id] then
                                                is_excluded = true
                                                break
                                            end
                                        end
                                    end
                                end
                                if not is_excluded then
                                    tag_weight_map[tag_id] = weight
                                end
                            end
                            if next(tag_weight_map) ~= nil then
                                local tw_err, new_tag_id = scripts.Bag.RandomWeightedIndex(tag_weight_map)
                                local new_tag_cfg = (tw_err == ErrorCode.None and new_tag_id and GameCfg.AllTag) and GameCfg.AllTag[new_tag_id] or nil
                                if new_tag_cfg then
                                    local tv_err, new_tag_val = scripts.Bag.RandomValue(new_tag_cfg.min, new_tag_cfg.max)
                                    if tv_err == ErrorCode.None and new_tag_val then
                                        table.insert(ant.tags, { tag_id = new_tag_id, val = new_tag_val })
                                    end
                                end
                            end
                        end
                    end
                    if pid then
                        table.insert(ant.identify_histroy, pid)
                    end
                end
                local change_log = { [BagDef.BagType.Cangku] = { [target_pos] = old_copy } }
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildAppraiseTake, false)
                -- 同步推进鉴定任务计数(与个人鉴定保持一致)
                if scripts.Mission and scripts.Mission.TriggerConditionList and MissionDef and MissionDef.EConditionIds then
                    local conds = {
                        { cond_id = MissionDef.EConditionIds.APPRAISE_ANTIQUE_CNT, params = { a_cfg.quality }, change_cnt = 1 },
                    }
                    if (ant.remain_identify_num or 0) <= 0 and (ant.is_fake or 0) ~= 1 then
                        table.insert(conds, {
                            cond_id = MissionDef.EConditionIds.APPRAISE_SUCCESS_CNT,
                            params = { a_cfg.quality },
                            change_cnt = 1,
                        })
                    end
                    pcall(scripts.Mission.TriggerConditionList, conds, nil, true)
                end
                local final_price = (ant.price and ant.price.coin_count) or 0
                rsp_is_fake = ((ant.is_fake or 0) == 1)
                rsp_final_price = final_price
                rsp_real_id = item_data.common_info.config_id or rsp_real_id

                -- 成品取回（或鉴出真伪结果）自动向 [宗门] 频道发送可点击查看的藏品卡片广播
                local attr = get_user_attr()
                local gid = (attr and attr.guild_id) or 0
                if gid > 0 then
                    local owner_nick = ((attr and attr.nick_name) or "同门"):gsub("|", " "):gsub("<", "＜"):gsub(">", "＞")
                    local helper_nick = (res.helper_name or "同门"):gsub("|", " "):gsub("<", "＜"):gsub(">", "＞")
                    local msg_attach = ChatLogic.EncodeChatItemAttach(item_data)
                    local result_txt
                    if rsp_is_fake then
                        result_txt = string.format("【鉴宝斋】经 %s 掌眼，%s 的藏品 <Item id=\"0\"></> 惜为赝品（残值 %d 灵币）。",
                            helper_nick, owner_nick, final_price)
                    elseif (ant.remain_identify_num or 0) <= 0 then
                        result_txt = string.format("【鉴宝斋】紫气盈斋！经 %s 慧眼掌鉴，%s 的成品真品 <Item id=\"0\"></> 估值达 %d 灵币！",
                            helper_nick, owner_nick, final_price)
                    else
                        result_txt = string.format("【鉴宝斋】经 %s 掌眼，%s 的藏品 <Item id=\"0\"></> 鉴为真迹（当前估值 %d 灵币）。",
                            helper_nick, owner_nick, final_price)
                    end
                    pcall(ChatLogic.SendMsgToGuild, gid, result_txt, msg_attach, {
                        uid = context.uid,
                        name = attr.nick_name or "鉴宝斋",
                        head_icon = attr.head_icon or 0,
                        head_frame = attr.head_frame or 0,
                    })
                end

                -- 红古董(quality=5)鉴定完成且为真品时，同步计入古董排行榜并触发全服系统频道喜报
                if (ant.is_fake or 0) ~= 1 and (ant.remain_identify_num or 0) <= 0 and a_cfg.quality == 5 and final_price > 0 then
                    if scripts.Rank and scripts.Rank.OnAntiqueAppraised then
                        pcall(scripts.Rank.OnAntiqueAppraised, res.item_cfg_id, final_price)
                    end
                    if scripts.AntiqueShowcase and scripts.AntiqueShowcase.BroadcastRedAntiqueAppraised then
                        pcall(scripts.AntiqueShowcase.BroadcastRedAntiqueAppraised, item_data, "guild_appraise")
                    end
                end
            end
        end
    end
    return r2c("PBGuildAppraiseTakeRspCmd", {
        code = ErrorCode.None,
        refund_fee = res.refund_fee or 0,
        is_fake = rsp_is_fake,
        final_price = rsp_final_price,
        real_antique_id = rsp_real_id,
    }, req)
    end)
end

function GuildProxy.PBGuildDivinationDrawReqCmd(req)
    return with_guild_op_lock("div_draw", "PBGuildDivinationDrawRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildDivinationDrawRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local is_reroll = req.msg.is_reroll and true or false
    local free_used = guild_ext.divination_free_used or 0
    local free_reroll_used = guild_ext.divination_free_reroll_used or 0
    local paid_used = guild_ext.divination_paid_used or 0
    local use_free_reroll = false
    local change_log = nil
    if not is_reroll then
        if free_used >= 1 then
            return r2c("PBGuildDivinationDrawRspCmd", { code = ErrorCode.OperationNotPermit }, req)
        end
    else
        -- 触发任意签运收益后今日定签锁定，严禁重卜套利
        if free_used < 1 or guild_ext.divination_locked then
            return r2c("PBGuildDivinationDrawRspCmd", { code = ErrorCode.OperationNotPermit }, req)
        end
        local buildings = call_guild("Guild.GetBuildingLevels")
        local div_lv = (buildings and buildings[5]) or 1
        local div_cfg = GuildDef.GetBuildingCfg(5, div_lv)
        -- 建筑 param2 提供每日免费改命次数 (Lv.1~4=0, Lv.5~9=1, Lv.10~19=2, Lv.20=3)，独立于每日 3 次付费焚香重卜
        local free_reroll_cap = math.max(0, (div_cfg and div_cfg.param2) or 0)
        local paid_reroll_cap = 3
        if free_reroll_used < free_reroll_cap then
            use_free_reroll = true
        elseif paid_used < paid_reroll_cap then
            local reroll_cost = 50
            if scripts.Bag.GetCoinCount(COIN_CONTRIB) < reroll_cost then
                return r2c("PBGuildDivinationDrawRspCmd", { code = ErrorCode.CoinNotEnough }, req)
            end
            local pay_code
            pay_code, change_log = add_coins({ [COIN_CONTRIB] = -reroll_cost }, ItemDef.ChangeReason.GuildDivination)
            if pay_code ~= ErrorCode.None then
                return r2c("PBGuildDivinationDrawRspCmd", { code = pay_code }, req)
            end
        else
            return r2c("PBGuildDivinationDrawRspCmd", { code = ErrorCode.OperationNotPermit }, req)
        end
    end
    local prev_fid = guild_ext.divination_fortune_id or 0
    local res = call_guild("Guild.DivinationDraw", context.uid, attr.nick_name or "", is_reroll, prev_fid)
    if not res or res.code ~= ErrorCode.None then
        if change_log then
            scripts.Bag.RollBackWithChange(change_log)
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildDivination, false)
        end
        return r2c("PBGuildDivinationDrawRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    if not is_reroll then
        guild_ext.divination_free_used = free_used + 1
        GuildProxy.OnGuildMissionProgress(98, 1)
    elseif use_free_reroll then
        guild_ext.divination_free_reroll_used = free_reroll_used + 1
    else
        guild_ext.divination_paid_used = paid_used + 1
    end

    local fid = res.fortune_id or 1
    guild_ext.divination_fortune_id = fid
    -- 中签即时签礼 (#7 平安顺遂 -> 354023×3 + 50贡; #8 小有进账 -> 354021×3 + 50贡)，日限 1 次并立即定签锁定
    if (fid == 7 or fid == 8) and not guild_ext.divination_instant_claimed then
        guild_ext.divination_instant_claimed = true
        guild_ext.divination_locked = true
        local dcfg = GameCfg.GuildDivinationConfig and GameCfg.GuildDivinationConfig[fid]
        local gift_id = (dcfg and dcfg.param1) or ((fid == 7) and 354023 or 354021)
        local gift_cnt = (dcfg and dcfg.param2) or 3
        grant_guild_rewards_or_mail({ { id = gift_id, count = gift_cnt } }, {}, ItemDef.ChangeReason.GuildDivination)
        add_guild_contribute(50, "guild_divination_instant", false)
    end
    mark_ext_dirty()
    return r2c("PBGuildDivinationDrawRspCmd", {
        code = ErrorCode.None,
        fortune_id = fid,
        locked = guild_ext.divination_locked and true or false,
        free_used = guild_ext.divination_free_used or 0,
        paid_used = guild_ext.divination_paid_used or 0,
        resonance_pts = res.resonance_pts or 0,
    }, req)
    end)
end

function GuildProxy.PBGuildDivinationInteractReqCmd(req)
    return with_guild_op_lock("div_interact", "PBGuildDivinationInteractRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildDivinationInteractRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local res = call_guild("Guild.DivinationInteract", context.uid, req.msg.target_uid or 0, req.msg.op or 1)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildDivinationInteractRspCmd", res or { code = ErrorCode.ServerInternalError }, req)
    end
    if (res.add_lingbi or 0) > 0 then
        add_coins({ [COIN_LINGBI] = res.add_lingbi }, ItemDef.ChangeReason.GuildDivination)
    end
    if (res.add_contrib or 0) > 0 then
        add_guild_contribute(res.add_contrib, "guild_divination_interact", false)
    end
    GuildProxy.OnGuildMissionProgress(97, 1)
    return r2c("PBGuildDivinationInteractRspCmd", {
        code = ErrorCode.None,
        add_contrib = res.add_contrib or 0,
        add_lingbi = res.add_lingbi or 0,
        target_incense = res.target_incense or 0,
    }, req)
    end)
end

function GuildProxy.PBGuildDivinationClaimResonanceReqCmd(req)
    return with_guild_op_lock("div_resonance", "PBGuildDivinationClaimResonanceRspCmd", req, function()
    check_resets()
    local attr = get_user_attr()
    if (attr.guild_id or 0) == 0 then
        return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.GuildNotInGuild }, req)
    end
    local idx = math.floor(tonumber(req.msg.milestone_idx) or 0)
    -- idx 0..2: 全宗气运共鸣三档 (15/35/60); idx 3: 本人获满 3 炷香「福星散财礼」(+40贡献)
    if idx < 0 or idx > 3 then
        return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local bit = 1 << idx
    local mask = guild_ext.divination_resonance_mask or 0
    if (mask & bit) ~= 0 then
        return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    local res = call_guild("Guild.GetDivinationResonance", context.uid)
    if not res or res.code ~= ErrorCode.None then
        return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end

    if idx == 3 then
        if guild_ext.divination_lucky_gift_claimed or (res.self_incense_likes or 0) < 3 then
            return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.OperationNotPermit }, req)
        end
        guild_ext.divination_lucky_gift_claimed = true
        guild_ext.divination_resonance_mask = mask | bit
        mark_ext_dirty()
        add_guild_contribute(40, "guild_divination_lucky_gift", false)
        return r2c("PBGuildDivinationClaimResonanceRspCmd", {
            code = ErrorCode.None,
            new_mask = guild_ext.divination_resonance_mask,
        }, req)
    end

    -- 对齐 GDD §3.3.1: 15分 -> +30贡献 | 35分 -> 双强化石各1000 | 60分 -> 随机古董礼包354019×1
    local need_pts = ({ [0] = 15, [1] = 35, [2] = 60 })[idx] or 15
    if (res.resonance_pts or 0) < need_pts then
        return r2c("PBGuildDivinationClaimResonanceRspCmd", { code = ErrorCode.OperationNotPermit }, req)
    end
    guild_ext.divination_resonance_mask = mask | bit
    mark_ext_dirty()
    if idx == 0 then
        add_guild_contribute(30, "guild_divination_resonance", false)
    elseif idx == 1 then
        add_coins({
            [COIN_ENHANCE] = 1000,
            [COIN_BAGUA_ENHANCE] = 1000,
        }, ItemDef.ChangeReason.GuildDivination)
    elseif idx == 2 then
        grant_guild_rewards_or_mail({ { id = 354019, count = 1 } }, {}, ItemDef.ChangeReason.GuildDivination)
    end
    return r2c("PBGuildDivinationClaimResonanceRspCmd", {
        code = ErrorCode.None,
        new_mask = guild_ext.divination_resonance_mask,
    }, req)
    end)
end

return GuildProxy

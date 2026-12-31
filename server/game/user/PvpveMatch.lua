-- PVPVE 玩家侧匹配、托管扣票/退票与 DS 入场衔接模块
-- 由 common.setup 自动扫描 server/game/user/*.lua 加载（*Cmd 注册为 C2S 协议）

local moon = require("moon")
local clusterd = require("cluster")
local json = require("json")
local redisd = require("redisd")
local common = require("common")
local serverconf = require("serverconf")
local CmdCode = common.CmdCode
local ErrorCode = common.ErrorCode
local GameCfg = common.GameCfg
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local UserAttrDef = require("common.def.UserAttrDef")
local ProtoEnum = require("tools.ProtoEnum")
local PvpveLogic = require("common.logic.PvpveLogic")

---@type user_context
local context = ...
local scripts = context.scripts

---@class PvpveMatch
local PvpveMatch = {}

function PvpveMatch.Init()
    PvpveLogic.LoadFromGameCfg(GameCfg)
end

function PvpveMatch.Start()
end

-- 收集玩家当前穿戴装备与道具栏物品供纯品质池/非0耐久校验（读取真实 Role.lua / UserModel.GetRoles 字段）
local function collect_loadout_items()
    local equip_items = {}
    local bag_items = {}

    local roles = scripts.UserModel and scripts.UserModel.GetRoles and scripts.UserModel.GetRoles()
    local battle_role_id = roles and roles.battle_role_id or 0
    local role_info = roles and roles.role_list and roles.role_list[battle_role_id]
    if role_info then
        if role_info.magic_item and role_info.magic_item.common_info and (role_info.magic_item.common_info.config_id or 0) > 0 then
            table.insert(equip_items, role_info.magic_item)
        end
        if role_info.space_ring and role_info.space_ring.common_info and (role_info.space_ring.common_info.config_id or 0) > 0 then
            table.insert(equip_items, role_info.space_ring)
        end
        if role_info.digrams_cards then
            for _, card in pairs(role_info.digrams_cards) do
                if card and card.common_info and (card.common_info.config_id or 0) > 0 then
                    table.insert(equip_items, card)
                end
            end
        end
        if scripts.Role and scripts.Role.GetActiveGhostRelic then
            local relic = scripts.Role.GetActiveGhostRelic(role_info)
            if relic and relic.common_info and (relic.common_info.config_id or 0) > 0 then
                table.insert(equip_items, relic)
            end
        end
    end

    if scripts.Bag and scripts.Bag.GetBagdata then
        local bres = scripts.Bag.GetBagdata({ BagDef.BagType.Consume, BagDef.BagType.Tool })
        if bres and bres.bag_datas then
            for _, bname in ipairs({ BagDef.BagType.Consume, BagDef.BagType.Tool }) do
                local b = bres.bag_datas[bname]
                if b and b.items then
                    for _, it in pairs(b.items) do
                        table.insert(bag_items, it)
                    end
                end
            end
        end
    end

    return equip_items, bag_items
end

local function collect_friend_set()
    local set = {}
    local friends = scripts.UserModel and scripts.UserModel.GetFriends and scripts.UserModel.GetFriends()
    if friends and friends.friend_groups then
        for _, grp in pairs(friends.friend_groups) do
            if grp and grp.group_friends then
                for fuid, _ in pairs(grp.group_friends) do
                    local id = tonumber(fuid) or 0
                    if id > 0 then
                        set[id] = true
                    end
                end
            end
        end
    end
    return set
end

local function ensure_safebox_attr()
    local attr = scripts.UserModel and scripts.UserModel.MutGetUserAttr and scripts.UserModel.MutGetUserAttr()
        or (scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr())
    if not attr then return nil end
    if attr.safebox_active_tier == nil then
        attr.safebox_active_tier = 0
    end
    if not attr.safebox_expire_ts then
        attr.safebox_expire_ts = {}
    end
    if not attr.safebox_bag then
        attr.safebox_bag = { bag_item_type = 0, capacity = 999, grid_id = 0, items = {}, item_lock = {}, uniq_item_lock = {} }
    elseif not attr.safebox_bag.items then
        attr.safebox_bag.items = {}
    end
    return attr
end

local function mark_user_attr_dirty()
    -- UserModel.MutGetUserAttr() 已标记 UserModel.dirty=true，不存在独立的 UserAttr 模块，严禁 AddDirtyModule("UserAttr") 导致 UserModel.Save() 崩溃丢档
    if scripts.UserModel and scripts.UserModel.MutGetUserAttr then
        scripts.UserModel.MutGetUserAttr()
    end
end

local function resolve_safebox_state(now_ts)
    local now = now_ts or moon.time()
    local attr = ensure_safebox_attr()
    if not attr then
        return 0, 100000, 0, false, {}, {}, nil
    end

    local dirty = false
    local expire_map = attr.safebox_expire_ts or {}
    local active_tier = math.tointeger(attr.safebox_active_tier) or 0
    if active_tier < 0 or active_tier > 2 then
        active_tier = 0
        attr.safebox_active_tier = 0
        dirty = true
    end
    -- 自动校验到期：若当前激活档位已过期，按 2->1->0 顺序回退至最高未过期档位（局外乾坤匣出局即清空，无超重残留）
    if active_tier > 0 then
        local exp = tonumber(expire_map[active_tier]) or 0
        if exp <= now then
            local fallback_tier = 0
            for t = 2, 1, -1 do
                if (tonumber(expire_map[t]) or 0) > now then
                    fallback_tier = t
                    break
                end
            end
            active_tier = fallback_tier
            attr.safebox_active_tier = fallback_tier
            dirty = true
        end
    end
    if dirty then
        mark_user_attr_dirty()
    end

    local tiers = {}
    for t = 0, 2 do
        local tcfg = PvpveLogic.GetSafeBoxTierCfg(t)
        local exp = (t == 0) and 0 or (tonumber(expire_map[t]) or 0)
        local unlocked = (t == 0) or (exp > now)
        table.insert(tiers, {
            tier_id = t,
            max_weight = (tcfg and tcfg.max_weight) or 100000,
            unlocked = unlocked and 1 or 0,
            expire_ts = math.floor(exp),
        })
    end

    local active_cfg = PvpveLogic.GetSafeBoxTierCfg(active_tier)
    local max_w = (active_cfg and active_cfg.max_weight) or 100000
    -- 局外乾坤匣为纯档位管理（物品仅限局内放入，出局自动并入仓库/邮件），对齐 proto 契约固定返回空 items / 0 负重
    return active_tier, max_w, 0, false, tiers, {}, attr
end

local function get_safebox_max_weight()
    local _, max_w = resolve_safebox_state(moon.time())
    return max_w
end

function PvpveMatch.ClearSafeBoxBagAfterSettle()
    local attr = ensure_safebox_attr()
    if not attr then
        return false
    end
    attr.safebox_bag.items = {}
    attr.safebox_bag.capacity = 999
    mark_user_attr_dirty()
    return true
end

-- GM: 设置玩家 PVPVE 乾坤匣档位与有效期(tier: 0/1/2, days 默认 30)
function PvpveMatch.GMSetSafeboxTier(tier, days)
    tier = math.tointeger(tier) or 0
    days = math.tointeger(days) or 30
    if tier < 0 or tier > 2 then
        return { ok = false, error = "tier must be 0, 1 or 2" }
    end
    if days <= 0 then
        days = 30
    end
    local attr = ensure_safebox_attr()
    if not attr then
        return { ok = false, error = "user attr unavailable" }
    end
    local now_ts = moon.time()
    attr.safebox_expire_ts = attr.safebox_expire_ts or {}
    local expire_ts = 0
    if tier == 0 then
        attr.safebox_active_tier = 0
        attr.safebox_expire_ts[1] = 0
        attr.safebox_expire_ts[2] = 0
    else
        expire_ts = now_ts + days * 86400
        attr.safebox_active_tier = tier
        attr.safebox_expire_ts[tier] = expire_ts
    end
    if scripts.User and scripts.User.SetUserAttr then
        scripts.User.SetUserAttr({
            safebox_active_tier = attr.safebox_active_tier,
            safebox_expire_ts = attr.safebox_expire_ts,
        }, true)
    end
    mark_user_attr_dirty()
    moon.info(string.format("GMSetSafeboxTier uid=%d tier=%d days=%d expire_ts=%d",
        context.uid, tier, days, expire_ts))
    return { ok = true, tier = tier, expire_ts = expire_ts }
end

local function get_coin1_balance()
    if scripts.Bag and scripts.Bag.GetCoinCount then
        return scripts.Bag.GetCoinCount(1) or 0
    end
    return 0
end

local function log_loadout_diag(tag, rule_cfg, equip_items, bag_items, ok, err_key, err_msg)
    local parts = {}
    for _, it in ipairs(equip_items or {}) do
        local c = rawget(it, "common_info")
        local cid = (c and rawget(c, "config_id")) or 0
        local ucfg = (GameCfg.UniqueItem and GameCfg.UniqueItem[cid]) or (GameCfg.Item and GameCfg.Item[cid])
        local q = (ucfg and ucfg.type2) or 0
        table.insert(parts, string.format("%d:q%d", cid, q))
    end
    local roles = scripts.UserModel and scripts.UserModel.GetRoles and scripts.UserModel.GetRoles()
    local bid = roles and roles.battle_role_id or 0
    moon.info(string.format("[PVPVE][LOADOUT] tag=%s uid=%d mode=%s diff=%s minQ=%s maxQ=%s bagMaxQ=%s role=%s equips=%d[%s] bags=%d ok=%s err=%s msg=%s",
        tostring(tag), context.uid or 0, tostring(rule_cfg and rule_cfg.mode_id), tostring(rule_cfg and rule_cfg.difficulty),
        tostring(rule_cfg and rule_cfg.equip_min_quality), tostring(rule_cfg and rule_cfg.equip_max_quality),
        tostring(rule_cfg and rule_cfg.bag_max_quality), tostring(bid),
        #(equip_items or {}), table.concat(parts, ","), #(bag_items or {}),
        tostring(ok), tostring(err_key), tostring(err_msg)))
end

function PvpveMatch.ValidateLocalLoadoutForRoom(chapter, difficulty)
    if chapter ~= PvpveLogic.CHAPTER_ID then
        return true, ErrorCode.None, ""
    end
    local rule_cfg = PvpveLogic.GetRuleCfg(chapter, difficulty)
    if not rule_cfg then
        return true, ErrorCode.None, ""
    end
    local equip_items, bag_items = collect_loadout_items()
    local ok, err_key, err_msg = PvpveLogic.ValidateLoadout(equip_items, bag_items, rule_cfg, GameCfg)
    log_loadout_diag("ready", rule_cfg, equip_items, bag_items, ok, err_key, err_msg)
    if not ok then
        return false, ErrorCode[err_key] or ErrorCode.ParamInvalid, err_msg
    end
    return true, ErrorCode.None, ""
end

local function validate_local_entry(rule_cfg)
    local user_attr = (scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr()) or {}
    if (user_attr.account_exp or 0) < (rule_cfg.player_lv_exp or 0) then
        return false, ErrorCode.PvpveLevelNotEnough, "账户等级未达到当前场次要求", 0, user_attr
    end
    if get_coin1_balance() < rule_cfg.entry_fee then
        return false, ErrorCode.PvpveTicketNotEnough, "门票灵币不足", 0, user_attr
    end
    local equip_items, bag_items = collect_loadout_items()
    local ok, err_key, err_msg, equip_val = PvpveLogic.ValidateLoadout(equip_items, bag_items, rule_cfg, GameCfg)
    log_loadout_diag("entry", rule_cfg, equip_items, bag_items, ok, err_key, err_msg)
    if not ok then
        return false, ErrorCode[err_key] or ErrorCode.ParamInvalid, err_msg, 0, user_attr
    end
    return true, ErrorCode.None, "", equip_val, user_attr
end

local function build_local_player_entry(equip_val, user_attr)
    local grade_score = (scripts.Grade and scripts.Grade.GetCurPvpveScore and scripts.Grade.GetCurPvpveScore()) or 0
    local matches_played = (scripts.Grade and scripts.Grade.GetPvpveMatchesPlayed and scripts.Grade.GetPvpveMatchesPlayed()) or 0
    return {
        uid = context.uid,
        grade_score = grade_score,
        matches_played = matches_played,
        gear_value = equip_val or 0,
        guild_id = (user_attr and user_attr.guild_id) or 0,
        ip = rawget(context, "client_ip") or "",
        friend_set = collect_friend_set(),
        safebox_max_weight = get_safebox_max_weight(),
    }
end

-- ==================== 小队成员校验与解锁 RPC（非房主） ====================

local function call_user_node(info, method, ...)
    local mine_node = math.tointeger(moon.env("NODE"))
    if mine_node == info.nid then
        return moon.call("lua", info.addr_user, method, ...)
    end
    return clusterd.call(info.nid, info.addr_user, method, ...)
end

local function send_user_node(info, method, ...)
    local mine_node = math.tointeger(moon.env("NODE"))
    if mine_node == info.nid then
        moon.send("lua", info.addr_user, method, ...)
    else
        clusterd.send(info.nid, info.addr_user, method, ...)
    end
end

local function run_with_econ_lock(fn)
    if context.with_econ_lock then
        return context.with_econ_lock(fn)
    end
    local ok, res = pcall(fn)
    return ok, res
end

function PvpveMatch.PrepareSquadMember(req)
    if context.exiting then
        return { code = ErrorCode.ServerInternalError, error = "exiting" }
    end
    if context.match_id then
        return { code = ErrorCode.PvpveAlreadyInQueue, error = "队员已在 PVPVE 对局中" }
    end
    if context.lock_item_role == 1 or context.pvpve_starting_match or context.pvpve_member_preparing then
        return { code = ErrorCode.LockItemRole, error = "队员装备已锁定" }
    end
    context.pvpve_member_preparing = true
    context.pvpve_member_preparing_ts = moon.time()
    context.pvpve_offline_cancelled = nil
    local gw_ok, gw_active = pcall(clusterd.call, 3999, "guildwarmgr", "QueryActiveMatchByUid", context.uid)
    if context.exiting or context.pvpve_offline_cancelled then
        context.pvpve_member_preparing = nil
        context.pvpve_member_preparing_ts = nil
        return { code = ErrorCode.ServerInternalError, error = "exiting" }
    end
    if gw_ok and gw_active and (gw_active.match_id or 0) > 0 then
        context.pvpve_member_preparing = nil
        context.pvpve_member_preparing_ts = nil
        return { code = ErrorCode.PvpveAlreadyInQueue, error = "队员正在宗门战中" }
    end
    local rule_cfg = PvpveLogic.GetRuleCfg(req.chapter or PvpveLogic.CHAPTER_ID, req.difficulty or 1)
    if not rule_cfg then
        context.pvpve_member_preparing = nil
        context.pvpve_member_preparing_ts = nil
        return { code = ErrorCode.ParamInvalid, error = "无效的 PVPVE 场次参数" }
    end
    local locked_ok, inner_res = run_with_econ_lock(function()
        if context.exiting or context.pvpve_offline_cancelled then
            return { code = ErrorCode.ServerInternalError, error = "exiting" }
        end
        if context.match_id then
            return { code = ErrorCode.PvpveAlreadyInQueue, error = "队员已在 PVPVE 对局中" }
        end
        if context.lock_item_role == 1 or context.pvpve_starting_match then
            return { code = ErrorCode.LockItemRole, error = "队员装备已锁定" }
        end
        local ok, err_code, err_msg, equip_val, user_attr = validate_local_entry(rule_cfg)
        if not ok then
            return { code = err_code, error = err_msg }
        end
        context.lock_item_role = 1
        context.pvpve_locked = true
        context.pvpve_in_queue = true
        context.pvpve_member_preparing_ts = moon.time()
        return {
            code = ErrorCode.None,
            error = "",
            player = build_local_player_entry(equip_val, user_attr),
        }
    end)
    if not locked_ok or (inner_res and inner_res.code ~= ErrorCode.None) then
        context.pvpve_member_preparing = nil
        context.pvpve_member_preparing_ts = nil
    end
    if not locked_ok then
        return { code = ErrorCode.ServerInternalError, error = "队员正在操作背包，请稍后重试" }
    end
    return inner_res
end

function PvpveMatch.UnlockSquadMember()
    context.pvpve_member_preparing = nil
    context.pvpve_member_preparing_ts = nil
    if not context.match_id then
        context.lock_item_role = 0
        context.pvpve_locked = nil
        context.pvpve_in_queue = nil
    end
    return { code = ErrorCode.None }
end

local function unlock_members(member_uids, was_implicit)
    local other_uids = {}
    for _, mu in ipairs(member_uids or {}) do
        if mu == context.uid then
            if not context.match_id then
                context.lock_item_role = 0
                context.pvpve_locked = nil
                context.pvpve_in_queue = nil
            end
            if was_implicit then
                context.roomid = nil
                context.pvpve_implicit_room = nil
            end
        else
            table.insert(other_uids, mu)
        end
    end
    if #other_uids == 0 then
        return
    end
    local ok, online_map = pcall(clusterd.call, 3999, "usermgr", "Usermgr.getOnlineUsers", other_uids)
    if ok and online_map then
        for _, mu in ipairs(other_uids) do
            local info = online_map[mu]
            if info and info.nid and info.nid ~= 0 and info.addr_user and info.addr_user ~= 0 then
                send_user_node(info, "PvpveMatch.UnlockSquadMember")
            end
        end
    end
end

function PvpveMatch.PBPvpveStartMatchReqCmd(req)
    local msg = req.msg or {}
    local chapter = msg.chapter or PvpveLogic.CHAPTER_ID
    local difficulty = msg.difficulty or 1
    local allow_fill = msg.allow_fill or 0

    local rule_cfg = PvpveLogic.GetRuleCfg(chapter, difficulty)
    if not rule_cfg then
        return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
            code = ErrorCode.ParamInvalid, error = "无效的 PVPVE 场次参数",
        }, req.msg_context.stub_id)
    end

    if context.match_id then
        return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
            code = ErrorCode.PvpveAlreadyInQueue, error = "你已在 PVPVE 对局中",
        }, req.msg_context.stub_id)
    end
    if context.pvpve_starting_match or context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
            code = ErrorCode.LockItemRole, error = "当前处于锁定状态，不可重复匹配",
        }, req.msg_context.stub_id)
    end
    context.pvpve_starting_match = true
    context.pvpve_offline_cancelled = nil

    local function finish_start_fail(code, err_str, release_lock)
        if release_lock then
            context.lock_item_role = 0
            context.pvpve_locked = nil
            context.pvpve_in_queue = nil
        end
        context.pvpve_starting_match = nil
        return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
            code = code, error = err_str,
        }, req.msg_context.stub_id)
    end

    local gw_ok, gw_active = pcall(clusterd.call, 3999, "guildwarmgr", "QueryActiveMatchByUid", context.uid)
    if context.exiting or context.pvpve_offline_cancelled then
        context.pvpve_offline_cancelled = nil
        context.pvpve_starting_match = nil
        return
    end
    if gw_ok and gw_active and (gw_active.match_id or 0) > 0 then
        return finish_start_fail(ErrorCode.PvpveAlreadyInQueue, "当前正在宗门战中，不可发起 PVPVE 匹配", false)
    end

    local _, allow_enqueue = PvpveLogic.IsInOpenWindow(moon.time(), serverconf.TEST_MODE == true)
    if not allow_enqueue then
        return finish_start_fail(ErrorCode.PvpveNotInOpenWindow, "不在开放匹配时段（" .. PvpveLogic.FormatOpenWindowText() .. "）", false)
    end

    -- 原子校验战备并立刻锁装，防止 roommgr yield 期间偷换装备/0耐久装备绕过
    local lock_ok, val_res = run_with_econ_lock(function()
        if context.match_id or context.lock_item_role == 1 then
            return { ok = false, err_code = ErrorCode.LockItemRole, err_msg = "当前处于锁定状态，不可重复匹配" }
        end
        local vok, verr_code, verr_msg, vequip_val, vuser_attr = validate_local_entry(rule_cfg)
        if not vok then
            return { ok = false, err_code = verr_code, err_msg = verr_msg }
        end
        context.lock_item_role = 1
        context.pvpve_locked = true
        context.pvpve_in_queue = true
        return { ok = true, equip_val = vequip_val, user_attr = vuser_attr }
    end)
    if not lock_ok or not val_res or not val_res.ok then
        return finish_start_fail(
            (val_res and val_res.err_code) or ErrorCode.ServerInternalError,
            (val_res and val_res.err_msg) or "战备校验失败",
            false
        )
    end
    local equip_val = val_res.equip_val
    local user_attr = val_res.user_attr

    -- 锁定大厅 Room（未建房时由 Roommgr 创建 1 人隐式私有房）；在 yield 前先行登记 pending_start 防途中掉线漏解锁
    local brief_data = scripts.User.GetUsrRoomBriefData and scripts.User.GetUsrRoomBriefData() or nil
    local pre_roomid = context.roomid or msg.roomid or 0
    context.pvpve_pending_start = { roomid = pre_roomid, was_implicit = false, locked_members = { context.uid } }
    local lock_res, lock_err = clusterd.call(3999, "roommgr", "Roommgr.PvpveLockRoomForMatch", {
        uid = context.uid,
        roomid = pre_roomid,
        chapter = chapter,
        difficulty = difficulty,
        self_info = brief_data,
    })
    if context.exiting or context.pvpve_offline_cancelled then
        local lock_ok_mid = (not lock_err and lock_res and lock_res.code == ErrorCode.None)
        local cancel_roomid = (lock_ok_mid and lock_res.roomid) or pre_roomid
        local cancel_implicit = (lock_ok_mid and lock_res.is_implicit == true) or false
        context.pvpve_pending_start = nil
        context.pvpve_offline_cancelled = nil
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        context.pvpve_starting_match = nil
        unlock_members({ context.uid }, cancel_implicit)
        if lock_ok_mid and cancel_roomid and cancel_roomid > 0 then
            clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = cancel_roomid, reason = "master_disconnect_mid_lock" })
        end
        return
    end
    if lock_err or not lock_res or lock_res.code ~= ErrorCode.None then
        context.pvpve_pending_start = nil
        moon.error(string.format("[PVPVE] PvpveLockRoomForMatch failed uid=%d err=%s code=%s msg=%s",
            context.uid, tostring(lock_err), tostring(lock_res and lock_res.code), tostring(lock_res and lock_res.error)))
        return finish_start_fail(
            (lock_res and lock_res.code) or ErrorCode.ServerInternalError,
            (lock_res and lock_res.error) or "锁定小队房间失败",
            true
        )
    end

    local roomid = lock_res.roomid
    local was_implicit = (lock_res.is_implicit == true)
    local member_uids = lock_res.member_uids or { context.uid }
    context.roomid = roomid
    context.pvpve_implicit_room = was_implicit

    -- 对所有非房主队员执行完整战备/门票/等级/锁装/好友集校验；登记 pending_start 以防房主途中掉线遗留锁死
    local players = {}
    local locked_members = { context.uid }
    context.pvpve_pending_start = { roomid = roomid, was_implicit = was_implicit, locked_members = locked_members }
    local other_uids = {}
    for _, mu in ipairs(member_uids) do
        if mu == context.uid then
            table.insert(players, build_local_player_entry(equip_val, user_attr))
        else
            table.insert(other_uids, mu)
        end
    end

    if #other_uids > 0 then
        local uok, online_map = pcall(clusterd.call, 3999, "usermgr", "Usermgr.getOnlineUsers", other_uids)
        if context.exiting or context.pvpve_offline_cancelled then
            context.pvpve_pending_start = nil
            context.pvpve_offline_cancelled = nil
            context.pvpve_in_queue = nil
            context.pvpve_locked = nil
            context.pvpve_starting_match = nil
            unlock_members(locked_members, was_implicit)
            clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "master_disconnect_mid_prepare" })
            return
        end
        for _, mu in ipairs(other_uids) do
            local info = uok and online_map and online_map[mu] or nil
            if not info or not info.nid or info.nid == 0 or not info.addr_user or info.addr_user == 0 then
                context.pvpve_pending_start = nil
                unlock_members(locked_members, was_implicit)
                context.pvpve_locked = nil
                context.pvpve_starting_match = nil
                clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "member_offline" })
                return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
                    code = ErrorCode.ServerInternalError, error = "队员不在线，无法匹配",
                }, req.msg_context.stub_id)
            end
            local mres, merr = call_user_node(info, "PvpveMatch.PrepareSquadMember", {
                chapter = chapter, difficulty = difficulty,
            })
            if context.exiting or context.pvpve_offline_cancelled then
                if not merr and mres and mres.code == ErrorCode.None then
                    table.insert(locked_members, mu)
                end
                context.pvpve_pending_start = nil
                context.pvpve_offline_cancelled = nil
                context.pvpve_in_queue = nil
                context.pvpve_locked = nil
                context.pvpve_starting_match = nil
                unlock_members(locked_members, was_implicit)
                clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "master_disconnect_mid_prepare" })
                return
            end
            if merr or not mres or mres.code ~= ErrorCode.None or not mres.player then
                moon.error(string.format("[PVPVE] PrepareSquadMember failed master=%d member=%d err=%s code=%s msg=%s",
                    context.uid, mu, tostring(merr), tostring(mres and mres.code), tostring(mres and mres.error)))
                context.pvpve_pending_start = nil
                unlock_members(locked_members, was_implicit)
                context.pvpve_locked = nil
                context.pvpve_starting_match = nil
                clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "member_validate_fail" })
                return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
                    code = (mres and mres.code) or ErrorCode.ParamInvalid,
                    error = (mres and mres.error) or "队员战备校验未通过",
                }, req.msg_context.stub_id)
            end
            table.insert(locked_members, mu)
            table.insert(players, mres.player)
        end
    end

    local enq_res, enq_err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.EnqueueTicket", {
        pool_id = rule_cfg.mode_id,
        roomid = roomid,
        master_uid = context.uid,
        allow_fill = allow_fill,
        players = players,
    })
    context.pvpve_pending_start = nil
    if context.exiting or context.pvpve_offline_cancelled then
        context.pvpve_offline_cancelled = nil
        if enq_res and enq_res.code == ErrorCode.None then
            pcall(clusterd.send, 3999, "pvpvematchmgr", "PVPVEMatchMgr.CancelTicket", {
                uid = context.uid,
                roomid = roomid,
            })
        end
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        context.pvpve_starting_match = nil
        unlock_members(locked_members, was_implicit)
        clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "master_disconnect_mid_enqueue" })
        return
    end
    if enq_err or not enq_res or enq_res.code ~= ErrorCode.None then
        moon.error(string.format("[PVPVE] EnqueueTicket failed uid=%d roomid=%d err=%s code=%s msg=%s",
            context.uid, roomid, tostring(enq_err), tostring(enq_res and enq_res.code), tostring(enq_res and enq_res.error)))
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        context.pvpve_starting_match = nil
        unlock_members(locked_members, was_implicit)
        clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = roomid, reason = "enqueue_failed" })
        return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
            code = (enq_res and enq_res.code) or ErrorCode.ServerInternalError,
            error = (enq_res and enq_res.error) or "入队失败",
        }, req.msg_context.stub_id)
    end

    context.pvpve_in_queue = true
    context.pvpve_starting_match = nil
    return context.S2C(context.net_id, CmdCode.PBPvpveStartMatchRspCmd, {
        code = ErrorCode.None,
        error = "",
        ticket_id = enq_res.ticket_id,
        pool_id = enq_res.pool_id,
        is_newbie_pool = enq_res.is_newbie_pool,
        roomid = roomid,
    }, req.msg_context.stub_id)
end

function PvpveMatch.PBPvpveCancelMatchReqCmd(req)
    local member_prep_active = context.pvpve_member_preparing_ts and (moon.time() - context.pvpve_member_preparing_ts) < 15
    if context.pvpve_starting_match or context.pvpve_pending_start or member_prep_active then
        return context.S2C(context.net_id, CmdCode.PBPvpveCancelMatchRspCmd, {
            code = ErrorCode.LockItemRole, error = "正在校验战备并入队，请稍后再试",
        }, req.msg_context.stub_id)
    end
    local msg = req.msg or {}
    local req_roomid = (msg.roomid and msg.roomid > 0) and msg.roomid or (context.roomid or 0)
    local res, err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.CancelTicket", {
        uid = context.uid,
        roomid = req_roomid,
    })
    if err or not res then
        return context.S2C(context.net_id, CmdCode.PBPvpveCancelMatchRspCmd, {
            code = ErrorCode.ServerInternalError, error = "取消匹配失败",
        }, req.msg_context.stub_id)
    end
    if res.code == ErrorCode.None
        or (res.code == ErrorCode.PvpveNotInQueue
            and not context.match_id
            and not context.pvpve_starting_match
            and not context.pvpve_pending_start
            and (context.pvpve_locked or context.pvpve_in_queue)) then
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        context.lock_item_role = 0
        if context.pvpve_implicit_room then
            context.pvpve_implicit_room = nil
            context.roomid = nil
        end
        if res.code == ErrorCode.PvpveNotInQueue then
            res.code = ErrorCode.None
            res.error = ""
        end
    end
    return context.S2C(context.net_id, CmdCode.PBPvpveCancelMatchRspCmd, {
        code = res.code, error = res.error or "",
    }, req.msg_context.stub_id)
end

function PvpveMatch.PBPvpveGetMatchInfoReqCmd(req)
    local res = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.GetMatchInfo", { uid = context.uid })
    local score = (scripts.Grade and scripts.Grade.GetCurPvpveScore and scripts.Grade.GetCurPvpveScore()) or 0
    local played = (scripts.Grade and scripts.Grade.GetPvpveMatchesPlayed and scripts.Grade.GetPvpveMatchesPlayed()) or 0
    if not res then
        return context.S2C(context.net_id, CmdCode.PBPvpveGetMatchInfoRspCmd, {
            code = ErrorCode.PvpveClosed,
            error = "匹配服务暂不可用",
            is_open = 0,
            next_open_ts = 0,
            stop_match_ts = 0,
            cur_state = 0,
            pool_id = "",
            match_id = 0,
            pvpve_grade_score = score,
            pvpve_matches_played = played,
        }, req.msg_context.stub_id)
    end
    return context.S2C(context.net_id, CmdCode.PBPvpveGetMatchInfoRspCmd, {
        code = res.code or ErrorCode.None,
        error = "",
        is_open = res.is_open or 0,
        next_open_ts = res.next_open_ts or 0,
        stop_match_ts = res.stop_match_ts or 0,
        cur_state = res.cur_state or 0,
        pool_id = res.pool_id or "",
        match_id = res.match_id or 0,
        pvpve_grade_score = score,
        pvpve_matches_played = played,
    }, req.msg_context.stub_id)
end

-- ==================== 离线退票领取与掉线清理 ====================

function PvpveMatch.RestoreSessionState()
    local ok, res = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.GetMatchInfo", { uid = context.uid })
    if not ok or not res then
        return
    end
    local st = res.cur_state or 0
    if st == 0 then
        -- 自愈清理过期残留的对局与锁装状态（如 Mgr 重启或对局已结束但回包丢失）
        if context.match_id or context.pvpve_locked or context.pvpve_in_queue then
            context.match_id = nil
            context.pvpve_squad_id = nil
            context.pvpve_in_queue = nil
            context.pvpve_locked = nil
            context.pvpve_implicit_room = nil
            context.lock_item_role = 0
        end
    elseif st == 1 or st == 2 or st == 3 or st == 4 then
        context.lock_item_role = 1
        context.pvpve_locked = true
    end
    context.pvpve_in_queue = (st == 1 or st == 2) or nil
    if (st == 3 or st == 4) and (res.match_id or 0) > 0 then
        context.match_id = res.match_id
        if res.squad_id and res.squad_id > 0 then
            context.pvpve_squad_id = res.squad_id
        end
    end
    -- 注意：此处在 Auth.BindUser 阶段执行，客户端尚在 Login 场景且未注册主城推送监听，
    -- 严禁过早下发 PBEnterDsRoomSyncCmd；实际推送与重连延后到客户端进入 MainCity 请求 PBCheckReturnRoomReqCmd 时由 OnClientMainCityReady() 触发。
end

function PvpveMatch.OnClientMainCityReady()
    local ok, res = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.GetMatchInfo", { uid = context.uid })
    if not ok or not res then
        return false
    end
    local st = res.cur_state or 0
    if st == 0 then
        if context.match_id or context.pvpve_locked or context.pvpve_in_queue then
            context.match_id = nil
            context.pvpve_squad_id = nil
            context.pvpve_in_queue = nil
            context.pvpve_locked = nil
            context.pvpve_implicit_room = nil
            context.lock_item_role = 0
        end
        return false
    elseif st == 1 or st == 2 or st == 3 or st == 4 then
        context.lock_item_role = 1
        context.pvpve_locked = true
    end
    context.pvpve_in_queue = (st == 1 or st == 2) or nil
    if (st == 3 or st == 4) and (res.match_id or 0) > 0 then
        context.match_id = res.match_id
        if res.squad_id and res.squad_id > 0 then
            context.pvpve_squad_id = res.squad_id
        end
    end
    if st == 1 or st == 2 or st == 3 then
        PvpveMatch.OnPvpveMatchStateSync({
            state = st,
            pool_id = res.pool_id or "",
            wait_sec = res.wait_sec or 0,
            countdown_sec = 0,
            match_id = res.match_id or 0,
            squad_id = res.squad_id or 0,
            reason = "reconnect",
            queue_hint = "",
        })
        return true
    elseif st == 4 and (res.match_id or 0) > 0 and res.ds_address and res.ds_address ~= "" then
        local recon_mid = res.match_id
        local recon_sq = res.squad_id or 0
        local recon_addr = res.ds_address
        local recon_ip = res.ds_ip or ""
        local recon_diff = res.difficulty or 1
        PvpveMatch.OnPvpveMatchStateSync({
            state = 4,
            pool_id = res.pool_id or "",
            wait_sec = 0,
            countdown_sec = 0,
            match_id = recon_mid,
            squad_id = recon_sq,
            reason = "reconnect",
            queue_hint = "",
        })
        moon.async(function()
            moon.sleep(200)
            if context.match_id == recon_mid then
                PvpveMatch.OnPvpveEnterDs({
                    roomid = recon_mid,
                    ds_address = recon_addr,
                    ds_ip = recon_ip,
                    chapter = PvpveLogic.CHAPTER_ID,
                    difficulty = recon_diff,
                }, recon_mid, recon_sq)
            end
        end)
        return true
    end
    return false
end

function PvpveMatch.ClaimPendingRefunds()
    local ok, res = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.ClaimPendingRefunds", context.uid)
    if not ok or not res or not res.records then
        return
    end
    for _, rec in ipairs(res.records) do
        if rec and (rec.fee or 0) > 0 then
            local r = PvpveMatch.EscrowRefundTicket(rec.match_id or 0, rec.fee, rec.reason or "pending_refund_claim")
            if not r or not r.ok then
                pcall(clusterd.send, 3999, "pvpvematchmgr", "PVPVEMatchMgr.RequeuePendingRefund", context.uid, rec)
            end
        end
    end
end

function PvpveMatch.Offline()
    -- 房主在 PBPvpveStartMatchReqCmd 途中掉线（含首段 QueryActiveMatchByUid yield 或已锁房/预锁队员），立即兜底解锁与释放房间
    if context.pvpve_pending_start or context.pvpve_starting_match or context.pvpve_member_preparing then
        local ps = context.pvpve_pending_start
        context.pvpve_pending_start = nil
        context.pvpve_starting_match = nil
        context.pvpve_member_preparing = nil
        context.pvpve_member_preparing_ts = nil
        context.pvpve_offline_cancelled = true
        if ps then
            if ps.roomid and ps.roomid > 0 then
                pcall(clusterd.send, 3999, "pvpvematchmgr", "PVPVEMatchMgr.CancelTicket", {
                    uid = context.uid,
                    roomid = ps.roomid,
                    force = true,
                })
                clusterd.send(3999, "roommgr", "Roommgr.PvpveReleaseRoom", { roomid = ps.roomid, reason = "master_disconnect_mid_start" })
            end
            unlock_members(ps.locked_members or { context.uid }, ps.was_implicit)
        end
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        context.lock_item_role = 0
        return
    end
    if context.match_id then
        return
    end
    -- 非 PVPVE 队列/锁定状态（如主线 PVE / 宗门战玩家）绝不可调用 CancelTicket 或误解锁 lock_item_role！
    if not context.pvpve_in_queue and not context.pvpve_locked and not context.pvpve_implicit_room then
        return
    end
    local ok, res = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.CancelTicket", {
        uid = context.uid,
        roomid = context.roomid or 0,
        force = true,
    })
    -- 仅当成功撤队/不在队列中才解锁；倒计时锁定或 DS 分配中保持 lock_item_role=1 防重登换装绕过！
    if ok and res and (res.code == ErrorCode.None or (res.code == ErrorCode.PvpveNotInQueue and context.pvpve_locked)) then
        context.pvpve_in_queue = nil
        context.pvpve_locked = nil
        if context.pvpve_implicit_room then
            context.pvpve_implicit_room = nil
            context.roomid = nil
        end
        context.lock_item_role = 0
    end
end

-- ==================== Mgr 托管回调 ====================

function PvpveMatch.EscrowDeductTicket(match_id, fee)
    if context.exiting then
        return { ok = false, error = "exiting" }
    end
    if fee <= 0 then
        return { ok = true }
    end
    local locked_ok, inner_res = run_with_econ_lock(function()
        local bal = get_coin1_balance()
        if bal < fee then
            return { ok = false, error = "coin1_not_enough" }
        end
        local bag_change_log = {}
        local deal_coins = { [1] = { coin_id = 1, coin_count = -fee } }
        local err = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if err ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return { ok = false, error = "deduct_failed" }
        end
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.PvpveEntryFee or 98)
        return { ok = true }
    end)
    if not locked_ok then
        return { ok = false, error = tostring(inner_res) }
    end
    return inner_res
end

function PvpveMatch.EscrowRefundTicket(match_id, fee, reason)
    if context.exiting then
        return { ok = false, error = "exiting" }
    end
    if fee <= 0 then
        return { ok = true }
    end
    local locked_ok, inner_res = run_with_econ_lock(function()
        local mid_key = math.tointeger(match_id) or 0
        if mid_key > 0 then
            context.pvpve_refunded_matches = context.pvpve_refunded_matches or {}
            if context.pvpve_refunded_matches[mid_key] then
                moon.warn(string.format("[PVPVE] EscrowRefundTicket skipped duplicate (mem) uid=%d match=%d reason=%s",
                    context.uid, mid_key, tostring(reason)))
                return { ok = true, duplicate = true }
            end
            if context.addr_db_redis and context.addr_db_redis ~= 0 then
                local rkey = string.format("pvpve:refunded:%d:%d", context.uid, mid_key)
                local r_ok, r_res = pcall(redisd.call, context.addr_db_redis, "SET", rkey, "1", "NX", "EX", 604800)
                if r_ok and r_res == nil then
                    context.pvpve_refunded_matches[mid_key] = true
                    moon.warn(string.format("[PVPVE] EscrowRefundTicket skipped duplicate (redis) uid=%d match=%d reason=%s",
                        context.uid, mid_key, tostring(reason)))
                    return { ok = true, duplicate = true }
                end
            end
        end
        local bag_change_log = {}
        local deal_coins = { [1] = { coin_id = 1, coin_count = fee } }
        local err = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if err ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            if mid_key > 0 and context.addr_db_redis and context.addr_db_redis ~= 0 then
                pcall(redisd.call, context.addr_db_redis, "DEL", string.format("pvpve:refunded:%d:%d", context.uid, mid_key))
            end
            moon.error(string.format("[PVPVE] EscrowRefundTicket fail uid=%d match=%d fee=%d reason=%s",
                context.uid, match_id, fee, tostring(reason)))
            return { ok = false }
        end
        if mid_key > 0 then
            context.pvpve_refunded_matches[mid_key] = true
        end
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.PvpveRefund or 99)
        moon.warn(string.format("[PVPVE] EscrowRefundTicket ok uid=%d match=%d fee=%d reason=%s",
            context.uid, match_id, fee, tostring(reason)))
        return { ok = true }
    end)
    if not locked_ok then
        return { ok = false, error = tostring(inner_res) }
    end
    return inner_res
end

function PvpveMatch.OnPvpveMatchStateSync(sync_msg)
    if sync_msg then
        local sync_mid = sync_msg.match_id or 0
        if sync_msg.state == 1 or sync_msg.state == 2 then
            context.pvpve_member_preparing = nil
            context.pvpve_member_preparing_ts = nil
            context.pvpve_in_queue = true
            context.lock_item_role = 1
            context.pvpve_locked = true
        elseif (sync_msg.state == 3 or sync_msg.state == 4) and sync_mid > 0 then
            -- Bind context.match_id early during DS allocation/entering so AGONES_ALLOC_FAIL / DS_CONNECT_TIMEOUT cleanly unlock!
            context.pvpve_member_preparing = nil
            context.pvpve_member_preparing_ts = nil
            context.match_id = sync_mid
            context.pvpve_in_queue = nil
            context.lock_item_role = 1
            context.pvpve_locked = true
            if sync_msg.squad_id and sync_msg.squad_id > 0 then
                context.pvpve_squad_id = sync_msg.squad_id
            end
        elseif sync_msg.state == 0 or sync_msg.state == 5 then
            -- Never let a stale match_id > 0 sync clear a newly started queue (where context.match_id is nil and state wasn't locked).
            local is_matching_end = (sync_mid > 0 and context.match_id == sync_mid)
                or (sync_mid == 0 and not context.match_id)
            if not is_matching_end and sync_mid > 0 and context.match_id ~= sync_mid then
                moon.warn(string.format("[PVPVE] Ignored stale match state sync uid=%d sync_mid=%d cur_mid=%s in_queue=%s",
                    context.uid, sync_mid, tostring(context.match_id), tostring(context.pvpve_in_queue)))
                return
            end
            if is_matching_end then
                context.pvpve_member_preparing = nil
                context.pvpve_member_preparing_ts = nil
                local was_in_match = (context.match_id ~= nil)
                context.match_id = nil
                context.pvpve_in_queue = nil
                context.pvpve_locked = nil
                context.pvpve_squad_id = nil
                context.lock_item_role = 0
                if context.pvpve_implicit_room then
                    context.pvpve_implicit_room = nil
                    context.roomid = nil
                end
                if was_in_match then
                    scripts.User.ExitPlayDs()
                    local update_user_attr = {}
                    update_user_attr[ProtoEnum.UserAttrType.is_online] = context.roomid and UserAttrDef.ONLINE_STATE.IN_ROOM or UserAttrDef.ONLINE_STATE.ONLINE
                    scripts.User.SetUserAttr(update_user_attr, true)
                    if context.roomid then
                        scripts.Friend.InRoom()
                    else
                        scripts.Friend.Online()
                    end
                end
            end
        end
    end
    context.S2C(context.net_id, CmdCode.PBPvpveMatchStateSyncCmd, sync_msg, 0)
end

-- 复用客户端原生 PBEnterDsRoomSyncCmd 无缝直连 DS
function PvpveMatch.OnPvpveEnterDs(enter_res, match_id, squad_id)
    context.pvpve_in_queue = nil
    context.match_id = match_id
    context.pvpve_squad_id = squad_id
    context.lock_item_role = 1
    context.pvpve_locked = true
    local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    local was_in_game = cur_attr and cur_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_GAME
    scripts.User.SetUserAttr(update_user_attr, true)
    if not was_in_game and scripts.Friend and scripts.Friend.InGame then
        scripts.Friend.InGame()
    end
    if scripts.Room and scripts.Room.OnEnterDs then
        scripts.Room.OnEnterDs(enter_res, nil)
    else
        context.S2C(context.net_id, CmdCode.PBEnterDsRoomSyncCmd, enter_res, 0)
    end
end

-- ==================== 局外乾坤匣（SafeBox）查询与操作协议 ====================

function PvpveMatch.PBPvpveSafeBoxInfoReqCmd(req)
    local active_tier, max_w, used_w, is_readonly, tiers, items = resolve_safebox_state(moon.time())
    return context.S2C(context.net_id, CmdCode.PBPvpveSafeBoxInfoRspCmd, {
        code = ErrorCode.None,
        error = "",
        active_tier = active_tier,
        max_weight = max_w,
        used_weight = used_w,
        is_overweight_readonly = is_readonly and 1 or 0,
        tiers = tiers,
        items = items,
    }, req.msg_context.stub_id)
end

local function reply_safebox_op(req, code, err_msg, op_type)
    local active_tier, max_w, used_w, is_readonly, tiers, items = resolve_safebox_state(moon.time())
    return context.S2C(context.net_id, CmdCode.PBPvpveSafeBoxOpRspCmd, {
        code = code,
        error = err_msg or "",
        op_type = op_type or 0,
        active_tier = active_tier,
        max_weight = max_w,
        used_weight = used_w,
        is_overweight_readonly = is_readonly and 1 or 0,
        tiers = tiers,
        items = items,
    }, req.msg_context.stub_id)
end

function PvpveMatch.PBPvpveSafeBoxOpReqCmd(req)
    local msg = req.msg or {}
    local op_type = math.tointeger(msg.op_type) or 0
    if context.match_id or context.lock_item_role == 1 then
        return reply_safebox_op(req, ErrorCode.LockItemRole, "匹配或对局中不可操作局外乾坤匣", op_type)
    end

    local now = moon.time()
    local locked_ok, op_res = run_with_econ_lock(function()
        if context.match_id or context.lock_item_role == 1 then
            return { code = ErrorCode.LockItemRole, msg = "匹配或对局中不可操作局外乾坤匣" }
        end
        local active_tier, max_w, _, _, _, _, attr = resolve_safebox_state(now)
        if not attr then
            return { code = ErrorCode.ServerInternalError, msg = "乾坤匣数据未初始化" }
        end

        if op_type == 1 or op_type == 2 or op_type == 3 then
            -- [DEPRECATED] 局外乾坤匣已改为纯档位管理（物品仅限局内放入，出局自动并入仓库/邮件）
            return { code = ErrorCode.ParamInvalid, msg = "局外乾坤匣不支持存取操作（仅限局内放入，出局自动归入仓库）" }

        elseif op_type == 4 then
            -- 切换启用档位（校验解锁状态）
            local target = math.tointeger(msg.target_tier) or 0
            if target < 0 or target > 2 then
                return { code = ErrorCode.ParamInvalid, msg = "无效的乾坤匣档位" }
            end
            if target > 0 then
                local exp = tonumber((attr.safebox_expire_ts or {})[target]) or 0
                if exp <= now then
                    return { code = ErrorCode.ParamInvalid, msg = "该档位尚未解锁或已过期" }
                end
            end
            attr.safebox_active_tier = target
            mark_user_attr_dirty()
            return { code = ErrorCode.None, msg = "" }

        elseif op_type == 5 then
            -- 购买 / 续费解锁档位（读 SafeBoxExpansion.xlsx）
            local target = math.tointeger(msg.target_tier) or 0
            if target ~= 1 and target ~= 2 then
                return { code = ErrorCode.ParamInvalid, msg = "仅典藏/镇魂档位需要解锁购买" }
            end
            local tcfg = PvpveLogic.GetSafeBoxTierCfg(target)
            if not tcfg or not tcfg.cost then
                return { code = ErrorCode.ParamInvalid, msg = "档位配置缺失" }
            end
            local deal_coins = {}
            for coin_id, coin_cost in pairs(tcfg.cost) do
                if (tonumber(coin_cost) or 0) > 0 then
                    local bal = scripts.Bag.GetCoinCount(coin_id) or 0
                    if bal < coin_cost then
                        return { code = ErrorCode.ParamInvalid, msg = "货币不足，无法解锁该档位" }
                    end
                    deal_coins[coin_id] = { coin_id = coin_id, coin_count = -coin_cost }
                end
            end
            local bag_change_log = {}
            if next(deal_coins) ~= nil then
                local derr = scripts.Bag.DealCoins(deal_coins, bag_change_log)
                if derr ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_change_log)
                    return { code = derr, msg = "扣费失败" }
                end
                scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.PvpveSafeBoxBuy or 101)
            end
            local days = tonumber(tcfg.duration_days) or 30
            local old_exp = tonumber((attr.safebox_expire_ts or {})[target]) or 0
            attr.safebox_expire_ts[target] = math.max(now, old_exp) + days * 86400
            local cur_active = math.tointeger(attr.safebox_active_tier) or 0
            local cur_exp = (cur_active > 0) and (tonumber((attr.safebox_expire_ts or {})[cur_active]) or 0) or 0
            if target > cur_active or (cur_active > 0 and cur_exp <= now) then
                attr.safebox_active_tier = target
            end
            mark_user_attr_dirty()
            if scripts.UserModel and scripts.UserModel.Save then
                scripts.UserModel.Save(true)
            end
            return { code = ErrorCode.None, msg = "" }
        end
        return { code = ErrorCode.ParamInvalid, msg = "未知乾坤匣操作类型" }
    end)

    if not locked_ok or type(op_res) ~= "table" then
        return reply_safebox_op(req, ErrorCode.ServerInternalError, "乾坤匣操作冲突，请稍后重试", op_type)
    end
    return reply_safebox_op(req, op_res.code or ErrorCode.None, op_res.msg or "", op_type)
end

-- 道具使用：乾坤匣体验卡（use_type=10，buff_type=目标档位1/2，buff_count=单张天数）
function PvpveMatch.GrantSafeBoxTrialDays(target_tier, days)
    local target = math.tointeger(target_tier) or 0
    local add_days = math.tointeger(days) or 0
    if (target ~= 1 and target ~= 2) or add_days <= 0 then
        return ErrorCode.ParamInvalid
    end
    local attr = ensure_safebox_attr()
    if not attr then
        return ErrorCode.ServerInternalError
    end
    local now = moon.time()
    attr.safebox_expire_ts = attr.safebox_expire_ts or {}
    local old_exp = tonumber(attr.safebox_expire_ts[target]) or 0
    attr.safebox_expire_ts[target] = math.max(now, old_exp) + add_days * 86400
    local cur_active = math.tointeger(attr.safebox_active_tier) or 0
    if target > cur_active then
        attr.safebox_active_tier = target
    end
    mark_user_attr_dirty()
    return ErrorCode.None
end

return PvpveMatch

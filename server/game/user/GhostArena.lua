-- 斗灵台玩家侧薄代理(零业务逻辑耦合, 全部计算委托独立服务 service_ghost_arena)
-- 首行强制检测 CommonConfig[134] (Pet_ArenaEnable) 开关

local moon = require("moon")
local common = require("common")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ItemDefine = require("common.logic.ItemDefine")

local CommonCfgDef = require("common.def.CommonCfgDef")

---@type user_context
local context = ...
local scripts = context.scripts

local GhostArena = {}

local function is_arena_enabled()
    local cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[134]
    return cfg ~= nil and (cfg.value or 0) ~= 0
end

local function query_arena_addr()
    local addr = moon.queryservice("ghost_arena")
    if addr and addr ~= 0 then
        return addr
    end
    return nil
end

local function flush_offline_bet_payouts(addr)
    if not addr then
        return
    end
    local ok, res = pcall(moon.call, "lua", addr, "PopOfflineBetPayouts", context.uid)
    if ok and res and res.list then
        for _, info in ipairs(res.list) do
            if info then
                GhostArena.OnBetSettled(info)
            end
        end
    end
end

local function flush_offline_settle_rewards(addr)
    if not addr then
        return
    end
    local ok, res = pcall(moon.call, "lua", addr, "PopOfflineSettleRewards", context.uid)
    if ok and res and res.list then
        for _, info in ipairs(res.list) do
            if info then
                GhostArena.OnDsBattleSettled(info)
            end
        end
    end
end

local function grant_arena_rewards_inner(rewards)
    if not rewards or next(rewards) == nil then
        return
    end
    local add_list = {}
    for cid, cnt in pairs(rewards) do
        if cnt and cnt > 0 then
            table.insert(add_list, { id = cid, count = cnt })
        end
    end
    if #add_list == 0 then
        return
    end
    local si, ui, sc = {}, {}, {}
    ItemDefine.GetItemDataFromIdCount(add_list, {}, si, ui, sc)
    local bag_log = {}
    local ok = true
    if table.size(si) + table.size(ui) > 0 then
        local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, bag_log)
        if err_a ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            ok = false
        end
    end
    if ok and table.size(sc) > 0 then
        local err_c = scripts.Bag.DealCoins(sc, bag_log)
        if err_c ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            ok = false
        end
    end
    if ok and table.size(bag_log) > 0 then
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostArenaReward)
    elseif not ok then
        -- 修复审计缺陷 #2: 满仓时自动走系统邮件补发, 杜绝静默丢奖!
        -- Mail.RecvImmediateMail 要求 items_simple 为 map<int32, PBItemSimple> ({config_id, item_count})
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
            local sent = scripts.Mail.RecvImmediateMail(mail_cfg_id, mail_simple, ui, sc, nil, true)
            if sent then
                moon.info("[GhostArena] bag full, rewards sent via mail uid=", context.uid, "mail_cfg=", mail_cfg_id)
            else
                moon.error("[GhostArena] bag full AND mail fallback failed, uid=", context.uid)
            end
        else
            moon.error("[GhostArena] bag full and Mail service missing, uid=", context.uid)
        end
    end
end

local function grant_arena_rewards(rewards)
    if not rewards or next(rewards) == nil then
        return
    end
    if context.with_econ_lock then
        return context.with_econ_lock(function()
            grant_arena_rewards_inner(rewards)
        end)
    end
    return grant_arena_rewards_inner(rewards)
end

function GhostArena.PBGhostArenaInfoReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaInfoRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", enabled = false,
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaInfoRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动", enabled = false,
        }, stub_id)
    end
    flush_offline_bet_payouts(addr)
    flush_offline_settle_rewards(addr)
    local res = moon.call("lua", addr, "Info", context.uid)
    return context.S2C(context.net_id, CmdCode.PBGhostArenaInfoRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败", enabled = false,
    }, stub_id)
end

function GhostArena.PBGhostArenaStartRunReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.match_id or context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaStartRunRspCmd, {
            code = ErrorCode.PvpveAlreadyInQueue or ErrorCode.LockItemRole, error = "当前正在 PVPVE 匹配或对局中",
        }, stub_id)
    end
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaStartRunRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启",
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaStartRunRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动",
        }, stub_id)
    end
    flush_offline_bet_payouts(addr)
    flush_offline_settle_rewards(addr)
    -- 只读快照玩家最多3只灵宠(空位补0=体验游魂, 不锁定背包/不扣阴寿; 修复审计缺陷 #5: 透传 nature 性格与 pet_passives 被动符卷!)
    local ghosts = scripts.UserModel.GetGhosts()
    local snaps = {}
    local ids = req.msg.pet_uniqids or {}
    local pet_slots = req.msg.pet_slots or {}
    local core_slot = req.msg.core_slot
    local seen_gids = {}
    for i = 1, 3 do
        local gid = ids[i] or 0
        if gid > 0 then
            if seen_gids[gid] then
                return context.S2C(context.net_id, CmdCode.PBGhostArenaStartRunRspCmd, {
                    code = ErrorCode.ParamInvalid, error = "不可重复上阵同一只灵宠",
                }, stub_id)
            end
            seen_gids[gid] = true
        end
        local g = (gid > 0 and ghosts and ghosts.ghost_list) and ghosts.ghost_list[gid] or nil
        if g then
            local passives = {}
            for _, pv in ipairs(g.pet_passives or {}) do
                table.insert(passives, {
                    book_item_id = pv.book_item_id or 0,
                    attr_group = pv.attr_group or 0,
                    tier = pv.tier or 1,
                })
            end
            table.insert(snaps, {
                ghost_uniqid = g.uniqid,
                config_id = g.config_id,
                quality = g.quality or 1,
                is_variant = g.is_variant and true or false,
                hp_rate = (g.inherit_rates and g.inherit_rates.health_rate) or 10000,
                atk_rate = (g.inherit_rates and g.inherit_rates.atk_rate) or 10000,
                def_rate = (g.inherit_rates and g.inherit_rates.def_rate) or 10000,
                nature = g.nature or 0,
                pet_passives = passives,
            })
        else
            table.insert(snaps, {
                ghost_uniqid = 0, config_id = 1017000, is_rental = true,
                quality = 0, hp_rate = 0, atk_rate = 0, def_rate = 0,
                nature = 0, pet_passives = {},
            })
        end
    end
    local res = moon.call("lua", addr, "StartRun", context.uid, snaps, pet_slots, core_slot)
    return context.S2C(context.net_id, CmdCode.PBGhostArenaStartRunRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败",
    }, stub_id)
end

function GhostArena.PBGhostArenaShopOpReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaShopOpRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启",
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaShopOpRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动",
        }, stub_id)
    end
    local res = moon.call("lua", addr, "ShopOp", context.uid, req.msg)
    if res and res.code == ErrorCode.None and (req.msg.op == 11 or req.msg.op == 15) then
        if res.rewards then
            grant_arena_rewards(res.rewards)
        end
        if res.new_score and scripts.Rank and scripts.Rank.OnGhostArenaSettled then
            scripts.Rank.OnGhostArenaSettled(res.new_score)
        end
    end
    if res then
        res.rewards = nil
        res.new_score = nil
    end
    return context.S2C(context.net_id, CmdCode.PBGhostArenaShopOpRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败",
    }, stub_id)
end

function GhostArena.PBGhostArenaBattleRoundReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.match_id or context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaBattleRoundRspCmd, {
            code = ErrorCode.PvpveAlreadyInQueue or ErrorCode.LockItemRole, error = "当前正在 PVPVE 匹配或对局中",
        }, stub_id)
    end
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaBattleRoundRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启",
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaBattleRoundRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动",
        }, stub_id)
    end
    local attr = scripts.UserModel.GetUserAttr()
    local player_name = (attr and attr.nick_name) or ("玩家" .. tostring(context.uid))
    local res = moon.call("lua", addr, "BattleRound", context.uid, player_name)
    if res and res.code == ErrorCode.None and res.run_finished then
        if res.rewards then
            grant_arena_rewards(res.rewards)
        end
        if res.new_score and scripts.Rank and scripts.Rank.OnGhostArenaSettled then
            scripts.Rank.OnGhostArenaSettled(res.new_score)
        end
    end
    if res then
        res.new_score = nil
    end
    return context.S2C(context.net_id, CmdCode.PBGhostArenaBattleRoundRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败",
    }, stub_id)
end

function GhostArena.PBGhostArenaReplayReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaReplayRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", list = {},
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaReplayRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动", list = {},
        }, stub_id)
    end
    local res = moon.call("lua", addr, "Replay", context.uid, req.msg.replay_id or 0)
    return context.S2C(context.net_id, CmdCode.PBGhostArenaReplayRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败", list = {},
    }, stub_id)
end

-- v13: 主城 DS 权威结算回调(经 DsNode 转发至玩家服务)
function GhostArena.OnDsBattleSettled(res)
    if not res or res.code ~= ErrorCode.None then
        return false
    end
    if res.run_finished then
        if res.rewards then
            grant_arena_rewards(res.rewards)
        end
        if res.new_score and scripts.Rank and scripts.Rank.OnGhostArenaSettled then
            scripts.Rank.OnGhostArenaSettled(res.new_score)
        end
    elseif res.host_cheer_bonus and res.host_cheer_bonus > 0 then
        -- 大台获胜喝彩赏(即便本局Run未结束也即时发放到账)
        grant_arena_rewards({ [1] = res.host_cheer_bonus })
    end
    context.S2C(context.net_id, CmdCode.PBGhostArenaSettleSyncCmd, {
        code = res.code,
        run_finished = res.run_finished and true or false,
        score_delta = res.score_delta or 0,
        rewards = res.rewards or {},
        replay = res.replay,
        run_state = res.run_state,
    }, 0)
    return true
end

local function is_bet_enabled()
    local cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[158]
    return is_arena_enabled() and cfg ~= nil and (cfg.value or 0) ~= 0
end

local BET_TIER_AMOUNT = { [1] = 10000, [2] = 50000, [3] = 100000 }

-- v13.1: 查询主城中心公开大台(#0)信息与彩池
function GhostArena.PBGhostArenaPublicStageReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if not is_arena_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPublicStageRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "斗灵台未开启", bet_enabled = false,
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPublicStageRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动", bet_enabled = false,
        }, stub_id)
    end
    flush_offline_bet_payouts(addr)
    local res = moon.call("lua", addr, "GetPublicStage", context.uid)
    return context.S2C(context.net_id, CmdCode.PBGhostArenaPublicStageRspCmd, res or {
        code = ErrorCode.ServerInternalError, error = "调用失败", bet_enabled = false,
    }, stub_id)
end

-- v13.1: 围观押注 (Coin 1 灵币; 1=10000 / 2=50000 / 3=100000; 原子扣款失败回滚)
function GhostArena.PBGhostArenaPlaceBetReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, {
            code = ErrorCode.LockItemRole, error = "变更操作被锁定",
        }, stub_id)
    end
    if not is_bet_enabled() then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, {
            code = ErrorCode.GhostArenaClosed, error = "围观押注未开启",
        }, stub_id)
    end
    local tier = req.msg.tier or 0
    local amt = BET_TIER_AMOUNT[tier]
    if not amt then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, {
            code = ErrorCode.ParamInvalid, error = "押注档位非法",
        }, stub_id)
    end
    local addr = query_arena_addr()
    if not addr then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, {
            code = ErrorCode.ServerInternalError, error = "斗灵台服务未启动",
        }, stub_id)
    end
    if context._arena_bet_inflight then
        return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, {
            code = ErrorCode.ParamInvalid, error = "押注请求处理中，请稍候",
        }, stub_id)
    end
    local function do_place_bet()
        local cost_coins = { [1] = { coin_id = 1, coin_count = -amt } }
        local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_c ~= ErrorCode.None then
            return {
                code = err_c, error = "灵币不足",
            }
        end
        local bag_log = {}
        local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return {
                code = err_dc, error = "扣款失败",
            }
        end
        local ok_call, res = pcall(moon.call, "lua", addr, "PlaceBet", context.uid, req.msg.ticket_id or 0, req.msg.side or 0, tier)
        if not ok_call or not res or res.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return (ok_call and res) or {
                code = ErrorCode.ServerInternalError, error = "押注失败",
            }
        end
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostArenaReward)
        return res
    end
    context._arena_bet_inflight = true
    local ok_exec, bet_res
    if context.with_econ_lock then
        ok_exec, bet_res = pcall(context.with_econ_lock, do_place_bet)
    else
        ok_exec, bet_res = pcall(do_place_bet)
    end
    context._arena_bet_inflight = nil
    if not ok_exec then
        moon.error("[GhostArena] PlaceBet error uid=", context.uid, "err=", bet_res)
        bet_res = { code = ErrorCode.ServerInternalError, error = "押注异常" }
    end
    return context.S2C(context.net_id, CmdCode.PBGhostArenaPlaceBetRspCmd, bet_res, stub_id)
end

-- v13.1: 押注派奖回调
function GhostArena.OnBetSettled(info)
    if not info then
        return false
    end
    if info.payout and info.payout > 0 then
        grant_arena_rewards({ [1] = info.payout })
    end
    context.S2C(context.net_id, CmdCode.PBGhostArenaBetSettleSyncCmd, {
        ticket_id = info.ticket_id or 0,
        winner = info.winner or 0,
        bet_side = info.bet_side or 0,
        bet_amount = info.bet_amount or 0,
        payout = info.payout or 0,
        host_cheer_bonus = info.host_cheer_bonus or 0,
        refunded = info.refunded and true or false,
    }, 0)
    return true
end

return GhostArena

--- 客户端 <-> GuildWarMgr 代理模块 (二期三宗战场 10v10v10)
local moon = require("moon")
local common = require("common")
local cluster = require("cluster")
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local CmdEnum = common.CmdEnum
local ItemDef = require("common.def.ItemDef")
local GuildWarDeployConfig = require("static.table.GuildWarDeployConfig")

---@type user_context
local context = ...
local scripts = context.scripts

local COIN_CONTRIB = 26
local COIN_MERIT = 43

---@class GuildWarProxy
local GuildWarProxy = {}

-- ============================================================================
-- 内部工具函数
-- ============================================================================

local function get_user_attr()
    return scripts.UserModel.GetUserAttr()
end

local function r2c(cmd_name, payload, req)
    if not req or not context.net_id or context.net_id == 0 then
        return
    end
    local stub_id = (req.msg_context and req.msg_context.stub_id) or 0
    context.S2C(context.net_id, CmdCode[cmd_name], payload, stub_id)
end

local function with_war_op_lock(op_key, rsp_name, req, fn)
    context.guild_war_op_locks = context.guild_war_op_locks or {}
    local uid = context.uid or 0
    local lock_key = tostring(uid) .. ":" .. tostring(op_key)
    if context.guild_war_op_locks[lock_key] then
        return r2c(rsp_name, {
            code = ErrorCode.ServerBusy or ErrorCode.OperationNotPermit,
            error = "操作过于频繁，请稍后再试",
            remain_chips = 0,
        }, req)
    end
    context.guild_war_op_locks[lock_key] = true
    local ok, ret = xpcall(fn, debug.traceback)
    context.guild_war_op_locks[lock_key] = nil
    if not ok then
        moon.error(string.format("[GuildWarProxy] lock=%s error: %s", lock_key, tostring(ret)))
        return r2c(rsp_name, {
            code = ErrorCode.ServerInternalError,
            error = "服务异常",
            remain_chips = 0,
        }, req)
    end
    return ret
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

local function call_guild_war_signup_info(guild_id)
    local gnode, gaddr = get_guild_addr(guild_id)
    if not gnode or not gaddr then
        return nil
    end
    local ok, snap = pcall(cluster.call, gnode, gaddr, "Guild.GetWarSignupInfo", context.uid)
    if not ok or not snap then
        return nil
    end
    return snap
end

-- ============================================================================
-- 生命周期钩子 (与 GuildProxy.lua 一致)
-- ============================================================================

function GuildWarProxy.Start()
    moon.async(function()
        if not context.uid or context.uid <= 0 then
            return
        end
        local ok, state = pcall(cluster.call, CmdEnum.FixedNodeId.MANAGER, "guildwarmgr", "QueryActiveMatchByUid", context.uid)
        if ok and state and state.match_id and state.match_id > 0 and context.net_id and context.net_id > 0 then
            context.S2C(context.net_id, CmdCode.PBGuildWarMatchStateSyncCmd, state)
        end
    end)
end

-- ============================================================================
-- 服务端内部推送 & 发奖回调 (由 GuildWarMgr 异步调用)
-- ============================================================================

function GuildWarProxy.OnGuildWarMatchStatePush(state)
    if state and context.net_id and context.net_id > 0 then
        context.S2C(context.net_id, CmdCode.PBGuildWarMatchStateSyncCmd, state)
        return true
    end
    return false
end

function GuildWarProxy.OnGuildWarSettleReward(payload)
    if type(payload) ~= "table" then
        return false
    end
    local add_merit = math.max(0, tonumber(payload.add_merit) or 0)
    local add_contrib = math.max(0, tonumber(payload.add_contrib) or 0)
    if add_merit > 0 or add_contrib > 0 then
        local function do_grant()
            local coins = {}
            if add_merit > 0 then
                coins[COIN_MERIT] = { coin_id = COIN_MERIT, coin_count = add_merit }
            end
            if add_contrib > 0 then
                coins[COIN_CONTRIB] = { coin_id = COIN_CONTRIB, coin_count = add_contrib }
            end
            local change_log = {}
            local code = scripts.Bag.DealCoins(coins, change_log, true)
            if code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(change_log)
                moon.error(string.format("GuildWarProxy.OnGuildWarSettleReward failed uid=%s code=%s", tostring(context.uid), tostring(code)))
                return false
            end
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GuildWarSettle, false)
            return true
        end
        if context.with_econ_lock then
            local ok_lock, granted = context.with_econ_lock(do_grant)
            if not ok_lock or not granted then
                return false
            end
        else
            if not do_grant() then
                return false
            end
        end
    end
    if context.net_id and context.net_id > 0 then
        context.S2C(context.net_id, CmdCode.PBGuildWarSettleSyncCmd, payload)
    end
    return true
end

-- ============================================================================
-- C2S 请求处理 (service_user.lua 单参数 req = { msg_context, msg })
-- ============================================================================

function GuildWarProxy.PBGuildWarSignupReqCmd(req)
    if context.match_id or context.lock_item_role == 1 then
        return r2c("PBGuildWarSignupRspCmd", {
            code = ErrorCode.PvpveAlreadyInQueue or ErrorCode.LockItemRole,
            error = "当前正在 PVPVE 匹配或对局中",
        }, req)
    end
    local attr = get_user_attr()
    local guild_id = (attr and attr.guild_id) or 0
    if guild_id <= 0 then
        return r2c("PBGuildWarSignupRspCmd", {
            code = ErrorCode.GuildWarActiveNotEnough,
            error = "请先加入宗门后再报名",
        }, req)
    end

    local snap = call_guild_war_signup_info(guild_id)
    if not snap then
        return r2c("PBGuildWarSignupRspCmd", {
            code = ErrorCode.GuildNotExist,
            error = "未获取到宗门信息，请稍后重试",
        }, req)
    end
    if not snap.has_command_bit then
        return r2c("PBGuildWarSignupRspCmd", {
            code = ErrorCode.GuildNoPermission,
            error = "仅宗主或拥有战场指挥权(Bit5)的长老可报名",
        }, req)
    end
    local tier = snap.tier or 1
    local active_cnt = snap.active_cnt or 0
    local altar_lv = snap.altar_lv or 1
    local member_uids = snap.member_uids or { context.uid }
    local guild_name = snap.guild_name or (attr and attr.guild_name) or ""
    local badge_char = snap.badge_char or (attr and attr.guild_badge_char) or ""

    local ok, rsp = pcall(
        cluster.call,
        CmdEnum.FixedNodeId.MANAGER,
        "guildwarmgr",
        "Signup",
        guild_id,
        context.uid,
        tier,
        active_cnt,
        altar_lv,
        member_uids,
        guild_name,
        badge_char
    )
    if not ok or not rsp then
        return r2c("PBGuildWarSignupRspCmd", {
            code = ErrorCode.GuildWarNotOpenTime,
            error = "报名服务异常",
        }, req)
    end
    return r2c("PBGuildWarSignupRspCmd", rsp, req)
end

function GuildWarProxy.PBGuildWarJoinBattleReqCmd(req)
    if context.match_id or context.lock_item_role == 1 then
        return r2c("PBGuildWarJoinBattleRspCmd", {
            code = ErrorCode.PvpveAlreadyInQueue or ErrorCode.LockItemRole,
            error = "当前正在 PVPVE 匹配或对局中",
        }, req)
    end
    if context.roomid then
        return r2c("PBGuildWarJoinBattleRspCmd", {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "请先退出当前房间再进入三宗战场",
        }, req)
    end
    local attr = get_user_attr()
    local guild_id = (attr and attr.guild_id) or 0
    local match_id = (req.msg and req.msg.match_id) or 0

    local ok, rsp = pcall(
        cluster.call,
        CmdEnum.FixedNodeId.MANAGER,
        "guildwarmgr",
        "JoinBattle",
        match_id,
        context.uid,
        guild_id
    )
    if not ok or not rsp then
        return r2c("PBGuildWarJoinBattleRspCmd", {
            code = ErrorCode.GuildWarNotOpenTime,
            error = "入场校验失败",
        }, req)
    end
    return r2c("PBGuildWarJoinBattleRspCmd", rsp, req)
end

function GuildWarProxy.PBGuildWarBuyDeployReqCmd(req)
    return with_war_op_lock("buy_deploy", "PBGuildWarBuyDeployRspCmd", req, function()
        local deploy_id = (req.msg and req.msg.deploy_id) or 0
        local cfg = GuildWarDeployConfig and GuildWarDeployConfig[deploy_id]
        if not cfg then
            return r2c("PBGuildWarBuyDeployRspCmd", {
                code = 1,
                error = "无效的部署物 ID",
                remain_chips = 0,
            }, req)
        end
        -- 实际战斗内扣减灵筹与校验灵脉祭坛/Bit5由 ANOS_GM_GuildWar 权威执行
        return r2c("PBGuildWarBuyDeployRspCmd", {
            code = ErrorCode.None,
            error = "",
            remain_chips = 0,
        }, req)
    end)
end

function GuildWarProxy.PBGuildWarCommandPingReqCmd(req)
    return r2c("PBGuildWarCommandPingRspCmd", {
        code = ErrorCode.None,
        error = "",
    }, req)
end

return GuildWarProxy

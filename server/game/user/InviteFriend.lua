--[[
邀友同行(InviteFriend) 玩家侧协议模块
对应协议: protocol/activity.proto (PBGetInviteInfoReqCmd / PBBindInviterReqCmd / PBRemoveInviteeReqCmd / PBClaimInviteRewardReqCmd / PBInviteInfoSyncCmd)
对应配置: InviteConfig / InviteRewardConfig
]]

local moon = require("moon")
local clusterd = require("cluster")
local common = require("common")
local json = require("json")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local ItemDefine = require("common.logic.ItemDefine")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")

---@type user_context
local context = ...
local scripts = context.scripts

---@class InviteFriend
local InviteFriend = {}

local REWARD_TYPE_COUNT  = 1 -- 累计邀请人数(基础档)
local REWARD_TYPE_TIER   = 2 -- 好友等级达标(按人头循环)
local REWARD_TYPE_GROWTH = 3 -- 受邀新玩家成长档
local REWARD_TYPE_GRAND  = 4 -- 好友满档(40级)累计重磅大奖(飞剑坐骑500027)

local function get_cfg()
    return (GameCfg.InviteConfig and GameCfg.InviteConfig[1]) or {
        new_player_max_level = 9,
        new_player_max_reg_days = 0,
        max_active_slots = 5,
        weekly_cycle_limit = 30,
        cycle_box_cost = 100,
        full_tier_level = 40,
        cycle_box_rewards = { [354019] = 2, [354045] = 1 },
    }
end

local function get_reward_cfg(rid)
    return GameCfg.InviteRewardConfig and GameCfg.InviteRewardConfig[rid] or nil
end

local function query_self_basic()
    local q = {
        ProtoEnum.UserAttrType.nick_name,
        ProtoEnum.UserAttrType.account_level,
        ProtoEnum.UserAttrType.account_create_time,
    }
    local res = scripts.User.QueryUserAttr(q)
    local attr = (res and res.user_attr) or {}
    return attr[ProtoEnum.UserAttrType.nick_name] or "",
        attr[ProtoEnum.UserAttrType.account_level] or 1,
        attr[ProtoEnum.UserAttrType.account_create_time] or 0
end

local function has_claimed(view, reward_id, target_uid)
    for _, rec in ipairs(view.claimed_records or {}) do
        if rec.reward_id == reward_id and rec.target_uid == (target_uid or 0) then
            return true
        end
    end
    return false
end

local function merge_items(dst, src)
    if not src then return end
    for item_id, cnt in pairs(src) do
        local id = tonumber(item_id)
        local n = tonumber(cnt) or 0
        if id and n > 0 then
            dst[id] = (dst[id] or 0) + n
        end
    end
end

-- 预构造并校验奖励物品与仓库空间(兼容货币、常规道具与 UniqueItem 飞剑坐骑 500027)
local function prepare_invite_rewards(normal_map, unique_map)
    local all_items = {}
    merge_items(all_items, normal_map)
    merge_items(all_items, unique_map)

    if next(all_items) == nil then
        return ErrorCode.None, {}, {}, {}, false
    end

    local cfg_items = {}
    local cfg_coins = {}
    ItemDefine.GetItemsFromCfg(all_items, 1, false, cfg_items, cfg_coins)

    local stack_items, unstack_items, deal_coins = {}, {}, {}
    if next(cfg_items) ~= nil then
        local ok = ItemDefine.GetItemDataFromIdCount(cfg_items, {}, stack_items, unstack_items, deal_coins)
        if not ok then
            moon.error(string.format("[InviteFriend] GetItemDataFromIdCount err uid=%s items=%s",
                tostring(context.uid), json.encode(all_items)))
            return ErrorCode.ServerInternalError, nil, nil, nil, false
        end
        local check_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, cfg_items, 0)
        if check_code ~= ErrorCode.None then
            return check_code, nil, nil, nil, false
        end
    end
    for cid, cobj in pairs(cfg_coins) do
        if deal_coins[cid] then
            deal_coins[cid].coin_count = (deal_coins[cid].coin_count or 0) + (cobj.coin_count or 0)
        else
            deal_coins[cid] = cobj
        end
    end

    local has_unique = (unique_map ~= nil and next(unique_map) ~= nil)
    return ErrorCode.None, stack_items, unstack_items, deal_coins, has_unique
end

local function grant_prepared_rewards(stack_items, unstack_items, deal_coins, flush_immediately)
    local has_items = (next(stack_items) ~= nil or next(unstack_items) ~= nil)
    local has_coins = (deal_coins ~= nil and next(deal_coins) ~= nil)
    if not has_items and not has_coins then
        return ErrorCode.None
    end
    local bag_change_log = {}
    if has_items then
        local add_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
        if add_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return add_code
        end
    end
    if has_coins then
        local coin_code = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if coin_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return coin_code
        end
    end
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.ActivityReward or ItemDef.ChangeReason.WeekRotationReward)
    if flush_immediately and scripts.Bag.SaveBagsNow then
        pcall(scripts.Bag.SaveBagsNow)
    end
    return ErrorCode.None
end

function InviteFriend.Online()
    -- 登录时异步同步最新邀友数据，绝不阻塞主登录协程
    local uid = context.uid
    moon.async(function()
        local ok, view = pcall(clusterd.call, 3999, "invitemgr", "Invitemgr.GetPlayerInviteView", uid)
        if context.exiting or not context.net_id or context.net_id == 0 then
            return
        end
        if ok and view and rawget(CmdCode, "PBInviteInfoSyncCmd") then
            context.S2C(context.net_id, CmdCode.PBInviteInfoSyncCmd, { uid = uid, info = view }, 0)
        end
    end)
end

function InviteFriend.OnInviteStatePush(view)
    if view and rawget(CmdCode, "PBInviteInfoSyncCmd") then
        context.S2C(context.net_id, CmdCode.PBInviteInfoSyncCmd, { uid = context.uid, info = view }, 0)
    end
end

function InviteFriend.OnAccountLevelUp(new_level)
    local nick_name = query_self_basic()
    clusterd.send(3999, "invitemgr", "Invitemgr.OnPlayerLevelUp", context.uid, new_level, nick_name)
end

-- 拉取邀友同行完整信息
function InviteFriend.PBGetInviteInfoReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid }
    local ok, view = pcall(clusterd.call, 3999, "invitemgr", "Invitemgr.GetPlayerInviteView", context.uid)
    if not ok or not view then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "邀友服务暂不可用"
        return context.S2C(context.net_id, CmdCode.PBGetInviteInfoRspCmd, rsp, req.msg_context.stub_id)
    end
    rsp.info = view
    return context.S2C(context.net_id, CmdCode.PBGetInviteInfoRspCmd, rsp, req.msg_context.stub_id)
end

-- 10级以下新玩家填写邀请方UID进行1步绑定
function InviteFriend.PBBindInviterReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid }
    local inviter_uid = req.msg and req.msg.inviter_uid or 0
    if inviter_uid <= 0 or inviter_uid == context.uid then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "无效的邀请码"
        return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
    end

    local my_name, my_level, my_reg_ts = query_self_basic()

    -- 查询目标邀请人是否存在并获取其昵称(使用工程标准 UserAttrLogic.QueryOtherUserAttr)
    local target_attr = UserAttrLogic.QueryOtherUserAttr(context, inviter_uid, {
        ProtoEnum.UserAttrType.uid,
        ProtoEnum.UserAttrType.nick_name,
    })
    if not target_attr or not target_attr.uid or target_attr.uid == 0 then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "该邀请码对应的玩家不存在"
        return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
    end
    local inviter_name = target_attr.nick_name or ""

    local ok, code, err_msg, view = pcall(
        clusterd.call, 3999, "invitemgr", "Invitemgr.BindInviter",
        context.uid, my_name, my_level, my_reg_ts, inviter_uid, inviter_name
    )
    if not ok then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "绑定失败，请稍后重试"
        return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
    end

    rsp.code = code
    rsp.error = err_msg or ""
    rsp.info = view
    return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
end

-- 邀请人随时移除列表中的受邀好友以释放席位
function InviteFriend.PBRemoveInviteeReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid, removed_uid = 0 }
    local invitee_uid = req.msg and req.msg.invitee_uid or 0
    if invitee_uid <= 0 then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "参数错误"
        return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
    end

    local ok, code, err_msg, view = pcall(
        clusterd.call, 3999, "invitemgr", "Invitemgr.RemoveInvitee",
        context.uid, invitee_uid
    )
    if not ok then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "移除失败"
        return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
    end

    rsp.code = code
    rsp.error = err_msg or ""
    rsp.removed_uid = (code == ErrorCode.None) and invitee_uid or 0
    rsp.info = view
    return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
end

-- 领奖统一入口(单领 / 一键领取全部好友达标 / 开启循环古董礼盒)
function InviteFriend.PBClaimInviteRewardReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid, granted_score = 0, sent_by_mail = 0 }
    local cfg = get_cfg()
    local ok_v, view = pcall(clusterd.call, 3999, "invitemgr", "Invitemgr.GetPlayerInviteView", context.uid)
    if not ok_v or not view then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "服务暂不可用"
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    local msg = req.msg or {}
    local normal_rewards = {}
    local unique_rewards = {}
    local ops = { keys = {}, add_score = 0, cost_score = 0, add_weekly = 0, add_box_cnt = 0 }

    -- 1. 开启循环古董礼盒
    if msg.open_cycle_box == 1 then
        local cost = cfg.cycle_box_cost or 100
        if (view.cycle_score or 0) < cost then
            rsp.code = ErrorCode.ParamInvalid
            rsp.error = "循环积分不足"
            return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
        end
        ops.cost_score = cost
        ops.add_box_cnt = 1
        merge_items(normal_rewards, cfg.cycle_box_rewards)

    -- 2. 一键领取全部可领好友等级达标奖励
    elseif msg.claim_all_tiers == 1 then
        local weekly_limit = cfg.weekly_cycle_limit or 30
        local rem = (weekly_limit > 0) and math.max(0, weekly_limit - (view.weekly_cycle_used or 0)) or 999
        for _, fr in ipairs(view.invitees or {}) do
            for rid, rcfg in pairs(GameCfg.InviteRewardConfig or {}) do
                if rcfg.reward_type == REWARD_TYPE_TIER and rem > 0 then
                    if (fr.max_level or 1) >= (rcfg.target_value or 0) and not has_claimed(view, rid, fr.uid) then
                        table.insert(ops.keys, { reward_id = rid, target_uid = fr.uid })
                        ops.add_weekly = ops.add_weekly + 1
                        ops.add_score = ops.add_score + (rcfg.cycle_score or 0)
                        merge_items(normal_rewards, rcfg.rewards)
                        merge_items(unique_rewards, rcfg.unique_rewards)
                        rem = rem - 1
                    end
                end
            end
        end
        if #ops.keys == 0 then
            rsp.code = ErrorCode.ParamInvalid
            rsp.error = "暂无可领取的好友达标奖励"
            return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
        end

    -- 3. 单项领取(type 1 / 2 / 3 / 4)
    else
        local rid = msg.reward_id or 0
        local tuid = msg.target_uid or 0
        local rcfg = get_reward_cfg(rid)
        if not rcfg then
            rsp.code = ErrorCode.ConfigError
            rsp.error = "奖励配置不存在"
            return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
        end

        if rcfg.reward_type == REWARD_TYPE_COUNT then
            tuid = 0
            if (view.total_bound_history or 0) < (rcfg.target_value or 0) then
                rsp.code = ErrorCode.ParamInvalid
                rsp.error = "累计邀请人数未达标"
                return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
            end
        elseif rcfg.reward_type == REWARD_TYPE_GRAND then
            tuid = 0
            if (view.full_achieved_history or 0) < (rcfg.target_value or 0) then
                rsp.code = ErrorCode.ParamInvalid
                rsp.error = "满档好友人数未达标"
                return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
            end
        elseif rcfg.reward_type == REWARD_TYPE_GROWTH then
            tuid = 0
            if (view.inviter_uid or 0) <= 0 then
                rsp.code = ErrorCode.ParamInvalid
                rsp.error = "绑定邀请码后方可领取"
                return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
            end
            local _, my_lv = query_self_basic()
            if my_lv < (rcfg.target_value or 0) then
                rsp.code = ErrorCode.ParamInvalid
                rsp.error = "账号等级未达标"
                return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
            end
        elseif rcfg.reward_type == REWARD_TYPE_TIER then
            local found_fr = nil
            for _, fr in ipairs(view.invitees or {}) do
                if fr.uid == tuid then
                    found_fr = fr
                    break
                end
            end
            if not found_fr or (found_fr.max_level or 1) < (rcfg.target_value or 0) then
                rsp.code = ErrorCode.ParamInvalid
                rsp.error = "受邀好友等级未达标"
                return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
            end
            ops.add_weekly = 1
            ops.add_score = rcfg.cycle_score or 0
        else
            rsp.code = ErrorCode.ConfigError
            rsp.error = "未知奖励类型"
            return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
        end

        if has_claimed(view, rid, tuid) then
            rsp.info = view
            return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
        end

        table.insert(ops.keys, { reward_id = rid, target_uid = tuid })
        merge_items(normal_rewards, rcfg.rewards)
        merge_items(unique_rewards, rcfg.unique_rewards)
    end

    -- 1) 先预构造物品并校验仓库空间(仓库满则直接拒绝, 不扣减进度、不吞飞剑坐骑)
    local prep_code, stack_items, unstack_items, deal_coins, has_unique = prepare_invite_rewards(normal_rewards, unique_rewards)
    if prep_code ~= ErrorCode.None then
        rsp.code = prep_code
        rsp.error = (prep_code == ErrorCode.ServerInternalError) and "奖励发放异常" or "仓库空间不足，请清理后再领取"
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    -- 2) 在中心节点原子提交已领记录, 防止并发重领
    local ok_c, code, err_msg, new_view = pcall(clusterd.call, 3999, "invitemgr", "Invitemgr.CommitClaim", context.uid, ops)
    if not ok_c or code ~= ErrorCode.None then
        rsp.code = ok_c and code or ErrorCode.ServerInternalError
        rsp.error = err_msg or "领取失败"
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    -- 3) 正式发奖入库(含货币、常规道具与 UniqueItem 飞剑坐骑 500027)；若入包异常则原子回滚中心领奖状态防丢奖
    local grant_code = grant_prepared_rewards(stack_items, unstack_items, deal_coins, has_unique)
    if grant_code ~= ErrorCode.None then
        moon.error(string.format("[InviteFriend] grant failed after commit, rolling back uid=%s code=%s", tostring(context.uid), tostring(grant_code)))
        local ok_rb, rb_view = pcall(clusterd.call, 3999, "invitemgr", "Invitemgr.RollbackClaim", context.uid, ops)
        rsp.code = grant_code
        rsp.error = "仓库空间不足，请清理后再领取"
        rsp.info = (ok_rb and rb_view) or new_view
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    rsp.granted_score = ops.add_score or 0
    rsp.sent_by_mail = 0
    rsp.info = new_view
    return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
end

return InviteFriend

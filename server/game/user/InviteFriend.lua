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
local CmdEnum = require("common.Enum.CmdEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local ItemDefine = require("common.logic.ItemDefine")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local CommonCfgDef = require("common.def.CommonCfgDef")

local MANAGER_NODE = CmdEnum.FixedNodeId.MANAGER

---@type user_context
local context = ...
local scripts = context.scripts

---@class InviteFriend
local InviteFriend = {}

-- 缓存当前玩家是否已绑定邀请人及上次上报等级，避免未绑定老玩家每次登录发无效 RPC
local cached_has_inviter = nil
local last_reported_level = 0

local function update_inviter_cache(view)
    if view then
        cached_has_inviter = ((view.inviter_uid or 0) > 0)
    end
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

-- 预构造并校验奖励物品与仓库空间(兼容货币、常规道具与 UniqueItem 飞剑坐骑 500027; 满仓标记 need_mail 转邮件兜底)
local function prepare_invite_rewards(normal_map, unique_map)
    local all_items = {}
    merge_items(all_items, normal_map)
    merge_items(all_items, unique_map)

    if next(all_items) == nil then
        return ErrorCode.None, {}, {}, {}, false, false
    end

    local cfg_items = {}
    local cfg_coins = {}
    ItemDefine.GetItemsFromCfg(all_items, 1, false, cfg_items, cfg_coins)

    local stack_items, unstack_items, deal_coins = {}, {}, {}
    local need_mail = false
    if next(cfg_items) ~= nil then
        local ok = ItemDefine.GetItemDataFromIdCount(cfg_items, {}, stack_items, unstack_items, deal_coins)
        if not ok then
            moon.error(string.format("[InviteFriend] GetItemDataFromIdCount err uid=%s items=%s",
                tostring(context.uid), json.encode(all_items)))
            return ErrorCode.ServerInternalError, nil, nil, nil, false, false
        end
        local check_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, cfg_items, 0)
        if check_code ~= ErrorCode.None then
            need_mail = true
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
    return ErrorCode.None, stack_items, unstack_items, deal_coins, has_unique, need_mail
end

-- 仓库空间不足或发奖失败时，走系统即时邮件兜底发放，避免整批失败或丢奖
local function send_rewards_by_mail(stack_items, unstack_items, deal_coins)
    local mail_simple = {}
    for cid, item_data in pairs(stack_items or {}) do
        local ci = item_data and item_data.common_info
        local cnt = ci and ci.item_count or item_data.item_count or 0
        if cnt > 0 then
            mail_simple[cid] = {
                config_id = (ci and ci.config_id) or cid,
                item_count = cnt,
            }
        end
    end
    local mail_cfg = CommonCfgDef.getConf("ActivityExpireMail") or CommonCfgDef.getConf("ItemReturnMail")
    local mail_cfg_id = (mail_cfg and mail_cfg.value) or 2000023
    if scripts.Mail and scripts.Mail.RecvImmediateMail then
        local sent = scripts.Mail.RecvImmediateMail(mail_cfg_id, mail_simple, unstack_items or {}, deal_coins or {}, nil, true)
        if sent then
            moon.info("[InviteFriend] rewards sent via mail uid=", context.uid, "mail_cfg=", mail_cfg_id)
            return true
        end
        moon.error("[InviteFriend] mail fallback failed uid=", context.uid, "mail_cfg=", mail_cfg_id)
        return false
    end
    moon.error("[InviteFriend] Mail service missing uid=", context.uid)
    return false
end

local function rollback_with_retry(uid, ops)
    for attempt = 1, 3 do
        local ok_rb, rb_view = pcall(clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.RollbackClaim", uid, ops)
        if ok_rb and rb_view then
            return true, rb_view
        end
        moon.error(string.format("[InviteFriend] RollbackClaim retry %d/3 failed uid=%s ops=%s",
            attempt, tostring(uid), json.encode(ops or {})))
        if attempt < 3 then
            moon.sleep(100 * attempt)
        end
    end
    moon.error(string.format("[InviteFriend] CRITICAL RollbackClaim EXHAUSTED uid=%s ops=%s",
        tostring(uid), json.encode(ops or {})))
    return false, nil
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
        local ok, view = pcall(clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.GetPlayerInviteView", uid)
        if context.exiting or not context.net_id or context.net_id == 0 then
            return
        end
        if ok and view then
            update_inviter_cache(view)
            if rawget(CmdCode, "PBInviteInfoSyncCmd") then
                context.S2C(context.net_id, CmdCode.PBInviteInfoSyncCmd, { uid = uid, info = view }, 0)
            end
            -- 登录校准等级(兼容离线补偿/GM调级未经过 AddAccountExp 的情况；内部按 last_reported_level 去重)
            if (view.inviter_uid or 0) > 0 then
                local _, my_lv = query_self_basic()
                if (my_lv or 0) > 0 then
                    InviteFriend.OnAccountLevelUp(my_lv)
                end
            end
        end
    end)
end

function InviteFriend.OnInviteStatePush(view)
    if view then
        update_inviter_cache(view)
        if rawget(CmdCode, "PBInviteInfoSyncCmd") then
            context.S2C(context.net_id, CmdCode.PBInviteInfoSyncCmd, { uid = context.uid, info = view }, 0)
        end
    end
end

function InviteFriend.OnAccountLevelUp(new_level)
    local lv = tonumber(new_level) or 0
    if cached_has_inviter == false then
        return
    end
    if last_reported_level > 0 and lv <= last_reported_level then
        return
    end
    last_reported_level = lv
    local nick_name = query_self_basic()
    clusterd.send(MANAGER_NODE, "invitemgr", "Invitemgr.OnPlayerLevelUp", context.uid, lv, nick_name)
end

function InviteFriend.OnNickNameChanged(new_name)
    if new_name and new_name ~= "" then
        clusterd.send(MANAGER_NODE, "invitemgr", "Invitemgr.OnPlayerNameChanged", context.uid, new_name)
    end
end

-- 拉取邀友同行完整信息
function InviteFriend.PBGetInviteInfoReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid }
    local ok, view = pcall(clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.GetPlayerInviteView", context.uid)
    if not ok or not view then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "__ERR__:ErrSrvUnavailable"
        return context.S2C(context.net_id, CmdCode.PBGetInviteInfoRspCmd, rsp, req.msg_context.stub_id)
    end
    update_inviter_cache(view)
    rsp.info = view
    return context.S2C(context.net_id, CmdCode.PBGetInviteInfoRspCmd, rsp, req.msg_context.stub_id)
end

-- 10级以下新玩家填写邀请方UID进行1步绑定
function InviteFriend.PBBindInviterReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid }
    local inviter_uid = req.msg and req.msg.inviter_uid or 0
    if inviter_uid <= 0 or inviter_uid == context.uid then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "__ERR__:ErrSrvInvalidCode"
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
        rsp.error = "__ERR__:ErrSrvInviterNotFound"
        return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
    end
    local inviter_name = target_attr.nick_name or ""

    local ok, code, err_msg, view = pcall(
        clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.BindInviter",
        context.uid, my_name, my_level, my_reg_ts, inviter_uid, inviter_name
    )
    if not ok then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "__ERR__:ErrSrvBindFailed"
        return context.S2C(context.net_id, CmdCode.PBBindInviterRspCmd, rsp, req.msg_context.stub_id)
    end

    update_inviter_cache(view)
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
        rsp.error = "__ERR__:ErrSrvParamInvalid"
        return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
    end

    local ok, code, err_msg, view = pcall(
        clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.RemoveInvitee",
        context.uid, invitee_uid
    )
    if not ok then
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "__ERR__:ErrSrvRemoveFailed"
        return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
    end

    rsp.code = code
    rsp.error = err_msg or ""
    rsp.removed_uid = (code == ErrorCode.None) and invitee_uid or 0
    rsp.info = view
    return context.S2C(context.net_id, CmdCode.PBRemoveInviteeRspCmd, rsp, req.msg_context.stub_id)
end

-- 领奖统一入口(单次原子跨节点 RPC 缩短 econ_lock 持有时间; 满仓/发奖失败优先转邮件兜底，双失败原子重试回滚)
function InviteFriend.PBClaimInviteRewardReqCmd(req)
    local rsp = { code = ErrorCode.None, error = "", uid = context.uid, granted_score = 0, sent_by_mail = 0 }
    local _, my_lv = query_self_basic()

    local ok_c, code, err_msg, res = pcall(
        clusterd.call, MANAGER_NODE, "invitemgr", "Invitemgr.TryClaimReward",
        context.uid, my_lv, req.msg or {}
    )
    if not ok_c or code ~= ErrorCode.None or not res then
        rsp.code = ok_c and code or ErrorCode.ServerInternalError
        rsp.error = err_msg or "__ERR__:ErrSrvClaimFailed"
        if ok_c and type(res) == "table" and res.view then
            rsp.info = res.view
        end
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    local prep_code, stack_items, unstack_items, deal_coins, has_unique, need_mail = prepare_invite_rewards(res.normal_rewards, res.unique_rewards)
    if prep_code ~= ErrorCode.None then
        local _, rb_view = rollback_with_retry(context.uid, res.ops)
        rsp.code = prep_code
        rsp.error = "__ERR__:ErrSrvGrantFailed"
        rsp.info = rb_view or res.view
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    local sent_by_mail = 0
    local granted_ok = false
    if not need_mail then
        local grant_code = grant_prepared_rewards(stack_items, unstack_items, deal_coins, has_unique)
        if grant_code == ErrorCode.None then
            granted_ok = true
        else
            moon.error(string.format("[InviteFriend] grant failed, attempting mail fallback uid=%s code=%s", tostring(context.uid), tostring(grant_code)))
        end
    end

    if not granted_ok then
        if send_rewards_by_mail(stack_items, unstack_items, deal_coins) then
            sent_by_mail = 1
            granted_ok = true
        end
    end

    if not granted_ok then
        local _, rb_view = rollback_with_retry(context.uid, res.ops)
        rsp.code = ErrorCode.ServerInternalError
        rsp.error = "__ERR__:ErrSrvBagAndMailFull"
        rsp.info = rb_view or res.view
        return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
    end

    rsp.granted_score = (res.ops and res.ops.add_score) or 0
    rsp.sent_by_mail = sent_by_mail
    rsp.info = res.view
    return context.S2C(context.net_id, CmdCode.PBClaimInviteRewardRspCmd, rsp, req.msg_context.stub_id)
end

return InviteFriend

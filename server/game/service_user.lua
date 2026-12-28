-- require("common.LuaPanda").start("127.0.0.1", 8818)

local moon = require("moon")
local seri = require("seri")
local buffer = require("buffer")
local common = require("common")
local setup = require("common.setup")
local json = require "json"
local queue = require("moon.queue")
local protocol = common.protocol
local CmdCode = common.CmdCode
local GameDef = common.GameDef

local bunpack = buffer.unpack
local wfront = buffer.write_front

local mdecode = protocol.decode

local fwd_addr = CmdCode.forward

local id_to_name = protocol.name

local redirect = moon.redirect

local PTYPE_C2S = GameDef.PTYPE_C2S

---@class user_context:base_context
---@field scripts user_scripts
local context = {
    uid = 0,
    match_id = nil,
    play_ds_node = {},
    lock_item_role = 0,
    last_send_sale_mail_ts = 0,
    db_init_failed = nil,
---@diagnostic disable-next-line: missing-fields
    scripts = {},
    ---other service address
    net_id = 0,
 
    guild_node = 0,
    addr_guild = 0,
}

local command = setup(context, "user")

local function forward(subname, reqmsg)
    local address
    local v = fwd_addr[subname]
    if v ~= "addr_auth" then
        address = context[v]
    end

    if not address then
        moon.error("recv unknown message", subname)
        return
    end

    moon.send("lua", address, subname, reqmsg)
    --redirect(msg, address, PTYPE_C2S)
end

local econ_lock = queue()
local econ_active = 0

--- 在内部 Lua RPC（如 PVPVE EscrowDeductTicket/Refund/PrepareSquadMember）中复用真实资产队列锁
---@param fn fun(): any
---@return boolean ok, any res
function context.with_econ_lock(fn)
    if context.exiting then
        return false, "exiting"
    end
    local scope <close> = econ_lock()
    econ_active = econ_active + 1
    local ok, res = pcall(fn)
    econ_active = econ_active - 1
    if not ok then
        moon.error("[service_user] with_econ_lock err:", res)
        return false, res
    end
    return true, res
end

--- 在 User.Exit 落盘销毁服务前调用：拒绝新的写资产 C2S 请求，并等待当前在途的
--- econ_lock 协程执行完毕（最多等待 timeout_ms，避免外部超时请求永久挂死退服流程）
---@param timeout_ms integer?
---@return boolean drained
function context.drain_econ_lock(timeout_ms)
    context.exiting = true
    if econ_active == 0 and econ_lock(true) == 0 then
        return true
    end

    local max_wait = timeout_ms or 5000
    local drained = false
    local done = false
    local exit_co = coroutine.running()
    local timer_id = nil

    moon.async(function()
        local scope <close> = econ_lock()
        drained = true
        if not done then
            done = true
            if timer_id then
                moon.remove_timer(timer_id)
                timer_id = nil
            end
            moon.wakeup(exit_co)
        end
    end)

    if not done then
        timer_id = moon.timeout(max_wait, function()
            if not done then
                done = true
                timer_id = nil
                moon.wakeup(exit_co)
            end
        end)
        coroutine.yield()
    end
    return drained
end

local STATE_MUTATE_ECON_CMDS = {
    PBDecomposeReqCmd = true,
    PBBagOperateItemReqCmd = true,
    PBBagAddCapacityReqCmd = true,
    PBBagSortOutReqCmd = true,
    PBAntiqueIdentifyReqCmd = true,
    PBAntiqueShowReqCmd = true,
    PBAntiquePresetUnlockReqCmd = true,
    PBAntiquePresetUseReqCmd = true,
    PBAntiquePresetRemoveReqCmd = true,
    PBItemSellNpcReqCmd = true,
    PBBagSortOutRangeReqCmd = true,
    PBBagItemLockReqCmd = true,
    PBShopAddBuyCarReqCmd = true,
    PBShopDelBuyCarReqCmd = true,
    PBShopBuyReqCmd = true,
    PBTradeSaleReqCmd = true,
    PBTradeBuyReqCmd = true,
    PBTradeBuyComplexReqCmd = true,
    PBTradeTakeOffProductReqCmd = true,
    PBAuctionSaleReqCmd = true,
    PBAuctionBuyReqCmd = true,
    PBAuctionTakeOffProductReqCmd = true,
    PBHeavenlyRewardCoinClaimReqCmd = true,
    PBApplyBillOrderReqCmd = true,
    PBCheckBillOrderReqCmd = true,
    PBGetRewardReqCmd = true,
    PBDelMailReqCmd = true,
    PBGetMissionRewardReqCmd = true,
    PBGetVitalityAwardReqCmd = true,
    PBRrefreshMissionReqCmd = true,
    PBGetGradeRewardReqCmd = true,
    PBRoleWearEquipReqCmd = true,
    PBRoleTakeOffEquipReqCmd = true,
    PBRoleUnlockEquipSchemeReqCmd = true,
    PBRoleSwitchEquipSchemeReqCmd = true,
    PBRoleWearSkinReqCmd = true,
    PBRoleChangeEmojiReqCmd = true,
    PBChangeBattleRoleReqCmd = true,
    PBRoleSkillUpStarReqCmd = true,
    PBRoleGetUpLvRewardReqCmd = true,
    PBRoleStudyBookReqCmd = true,
    PBRoleSkillCompositeReqCmd = true,
    PBRoleSkillSwitchReqCmd = true,
    PBRoleEquipmentRepairReqCmd = true,
    PBRoleEquipmentStrongRepairReqCmd = true,
    PBRoleEquipmentBatchStrongRepairReqCmd = true,
    PBOpenChosenTreasureChestReqCmd = true,
    PBBuyChosenTreasureChestTicketReqCmd = true,
    PBGetChosenTreasureChestGiftReqCmd = true,
    PBAweItemUpLvReqCmd = true,
    PBGodsUnlockReqCmd = true,
    PBGodsUpLvReqCmd = true,
    PBGodsBlockUnlockReqCmd = true,
    PBGodsWearOrTakeoffReqCmd = true,
    PBGodsBurnIncenseReqCmd = true,
    PBUnlockSeasonPassReqCmd = true,
    PBGetSeasonPassRewardReqCmd = true,
    -- 补全剩余写背包/货币/装备/奖励/房间门票类 C2S 协议（含跨服/Redis yield 的写操作）
    PBRankGetRewardReqCmd = true,
    PBSkinTradeSaleReqCmd = true,
    PBSkinTradeBuyReqCmd = true,
    PBSkinTradeTakeOffProductReqCmd = true,
    PBStartGameRoomReqCmd = true,
    PBModNickNameReqCmd = true,
    PBOpenTreasureReqCmd = true,
    PBSureCompositeReqCmd = true,
    PBRandomCompositeReqCmd = true,
    PBClientItemUpLvReqCmd = true,
    PBUseItemUpLvReqCmd = true,
    PBClientItemUpStarReqCmd = true,
    PBClientItemRepairReqCmd = true,
    PBClientStrongRepairReqCmd = true,
    PBClientLightReqCmd = true,
    PBInlayTabooWordReqCmd = true,
    PBUseItemReqCmd = true,
    PBUseUniqItemReqCmd = true,
    PBImageUnLockReqCmd = true,
    PBFormulaUnLockReqCmd = true,
    PBGhostWearEquipReqCmd = true,
    PBGhostTakeOffEquipReqCmd = true,
    PBGhostWearSkinReqCmd = true,
    PBRefreshMonsterTagsReqCmd = true,
    PBGhostSetBattleReqCmd = true,
    PBGhostFeedQualityReqCmd = true,
    PBGhostFuseReqCmd = true,
    PBGhostLearnSkillBookReqCmd = true,
    PBGhostRestoreLifeReqCmd = true,
    PBGhostDecomposeReqCmd = true,
    PBGhostLockOrRenameReqCmd = true,
    PBGhostExpandBagReqCmd = true,
    PBGhostGalleryOpReqCmd = true,
    PBGhostSealToUrnReqCmd = true,
    PBGhostActiveSkillSwitchReqCmd = true,
    PBGhostMergeBookReqCmd = true,
    PBGhostArenaStartRunReqCmd = true,
    PBGhostArenaShopOpReqCmd = true,
    PBGhostArenaBattleRoundReqCmd = true,
    PBGhostArenaPlaceBetReqCmd = true,
    -- 宗门系统 V9.0 经济写操作 (持 econ_lock 串行防双花)
    PBGuildCreateGuildReqCmd = true,
    PBGuildModifyNameReqCmd = true,
    PBGuildModifyBadgeReqCmd = true,
    PBGuildDonateReqCmd = true,
    PBGuildClaimMissionReqCmd = true,
    PBGuildClaimWeekChestReqCmd = true,
    PBGuildShopBuyReqCmd = true,
    PBGuildBossClaimMilestoneReqCmd = true,
    PBGuildBossEnterSoloReqCmd = true,
    PBGuildWarSignupReqCmd = true,
    -- 好友亲密礼物与邀友同行领奖写背包/货币操作 (持 econ_lock 串行防跨协程回滚错乱与双花)
    PBFriendSendGiftReqCmd = true,
    PBClaimInviteRewardReqCmd = true,
    PBGuildWarJoinBattleReqCmd = true,
    -- 宗门系统 V11.2 经济写操作 (持 econ_lock 串行防双花)
    PBGuildSetSupplyStipendReqCmd = true,
    PBGuildClaimSupplyReqCmd = true,
    PBGuildClaimTeamAssistReqCmd = true,
    PBGuildAppraisePutReqCmd = true,
    PBGuildAppraiseHelpReqCmd = true,
    PBGuildAppraiseTakeReqCmd = true,
    PBGuildDivinationDrawReqCmd = true,
    PBGuildDivinationInteractReqCmd = true,
    PBGuildDivinationClaimResonanceReqCmd = true,
    PBGuildAssistUpgradeReqCmd = true,
    PBGuildAnswerInviteReqCmd = true,
    PBClaimWeekRotationTierReqCmd = true,
    PBClaimInviteRewardReqCmd = true,
    -- PVPVE 匹配写操作（持 econ_lock 串行防双花/并发换装）
    PBPvpveStartMatchReqCmd = true,
    PBPvpveCancelMatchReqCmd = true,
}

moon.raw_dispatch("C2S", function(msg)
    local name, req = protocol.decode(moon.decode(msg, "B"))
    for key, MessagePack in ipairs(req.messages) do
        local reqmsg = {}
        reqmsg.msg_context = {
            uid = context.uid,
            net_id = context.net_id,
            broadcast = MessagePack.broadcast,
            stub_id = MessagePack.stub_id,
            msg_type = MessagePack.msg_type
        }
        --local subname, submsg = protocol.DecodeMessagePack(MessagePack)
        local msg_name = id_to_name(MessagePack.msg_type)
        if not command[msg_name] then
            reqmsg.msg = MessagePack.msg_body
            forward(msg_name, reqmsg)
        else
            local subname, submsg = protocol.DecodeMessagePack(MessagePack)
            -- moon.debug(string.format("recv Message:\n%s", json.pretty_encode(submsg)))
            reqmsg.msg = submsg

            local fn = command[subname]
            local need_econ_lock = STATE_MUTATE_ECON_CMDS[subname]
            if need_econ_lock and context.exiting then
                return
            end
            moon.async(function()
                local scope <close> = need_econ_lock and econ_lock() or nil
                if need_econ_lock then
                    if context.exiting then
                        return
                    end
                    econ_active = econ_active + 1
                end
                local ok, res = xpcall(fn, debug.traceback, reqmsg)
                if need_econ_lock then
                    econ_active = econ_active - 1
                end
                --
                if not ok then
                    moon.error(string.format("err res:\n%s", json.pretty_encode(res)))
                    --context.S2C(CmdCode.S2CErrorCode, { code = 1 }) --server internal error
                elseif res then
                    moon.info(res)
                    --context.S2C(CmdCode.S2CErrorCode, { code = res })
                end
            end)
        end
    end
end)

context.addr_gate = moon.queryservice("gate")
context.addr_db_redis = moon.queryservice("db_user")
if moon.queryservice("db_game") > 0 then
    context.addr_db_user = moon.queryservice("db_game")
end
context.addr_db_server = moon.queryservice("db_server")
context.addr_center = moon.queryservice("center")
context.addr_auth = moon.queryservice("auth")

-- context.S2C = function(cmd_code, mtable, stubId)
--     moon.raw_send('S2C', context.addr_gate, protocol.encodeMessagePacket(context.net_id, cmd_code, mtable, stubId or 0))
-- end

-- context.S2C = function(net_id, cmd_code, mtable, stubId)
--     forwardD2C(context, net_id, protocol.encodeMessagePacket(net_id, cmd_code, mtable, stubId or 0))
--     --moon.raw_send('S2C', context.addr_gate, protocol.encodePacket(uid, cmd_code, mtable,mc))
-- end

moon.shutdown(function()
    print("user %d shutdown", context.uid)
end)

---垃圾收集器间歇率控制着收集器需要在开启新的循环前要等待多久。 
---增大这个值会减少收集器的积极性。
---当这个值比 100 小的时候，收集器在开启新的循环前不会有等待。 
---设置这个值为 200 就会让收集器等到总内存使用量达到 之前的两倍时才开始新的循环。
---params: 垃圾收集器间歇率, 垃圾收集器步进倍率, 垃圾收集器单次运行步长“大小”
collectgarbage("incremental",120)

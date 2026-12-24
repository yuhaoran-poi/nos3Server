local moon = require("moon")
local datetime = require("moon.datetime")
local common = require("common")
local clusterd = require("cluster")
local json = require "json"
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg
local Database = common.Database
local protocol = common.protocol
local ErrorCode = common.ErrorCode
local httpc = require("moon.http.client")
local BillDef = require("common.def.BillDef")
local ItemDef = require("common.def.ItemDef")
local ProtoEnum = require("tools.ProtoEnum")
local serverconf = require("serverconf")
local MissionDef = require("common.def.MissionDef")
local Rank = require("game.user.Rank")

---@type user_context
local context = ...
local scripts = context.scripts

-- 默认兼容兜底邮件模板 ID(仅当 serverconf.STEAM_CONF.dlc_list 未配置或某项未填 mail_id 时使用)
-- 多 DLC 各自独立的邮件模板 ID 请在 server/serverconf.lua 的 STEAM_CONF.dlc_list 中配置
local DLC_MAIL_ID = 1000003
local dlc_checking = false

local function escape(s)
    return (string.gsub(s, "([^A-Za-z0-9_])", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end

local function days_from_civil(y, m, d)
    if m <= 2 then
        y = y - 1
    end
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local mp  = (m + 9) % 12 -- 3月=0, 4月=1, ..., 2月=11
    local doy = math.floor((153 * mp + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

-- 将 Steam 返回的 UTC 时间字符串转成 Unix 时间戳（秒）
-- 输入示例: "2026-10-13T13:47:20Z"
local function parse_steam_time_to_unix(iso_str)
    local y, m, d, h, mi, s = iso_str:match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)Z")
    if not y then return nil end
    y, m, d, h, mi, s = tonumber(y), tonumber(m), tonumber(d),
        tonumber(h), tonumber(mi), tonumber(s)

    local days = days_from_civil(y, m, d)
    return days * 86400 + h * 3600 + mi * 60 + s
end

---@class Bill
local Bill = {}

-- 在途订单对账窗口: 登录对账回看7天内的WAIT/PAID单
local RECONCILE_WINDOW_SEC = 7 * 24 * 3600

-- 模块级 in-memory cache, 用于避免 PBCheckBillOrderReqCmd 等场景下重复
-- Database.loadbillorder 的 RPC 调用. 因为 service_user 是 per-user 多协程
-- 模型, 跨协程访问需通过下列 helper 走 CAS 通道, 不可直接读/写.

---@param expected_orderid? integer 若提供, 则只在 on_order_info.orderid 匹配时返回
---@return table|nil 当前订单引用或 nil
function Bill.GetCurrentOrder(expected_orderid)
    local cur = Bill.on_order_info
    if not cur then return nil end
    if expected_orderid ~= nil and cur.orderid ~= expected_orderid then
        return nil
    end
    return cur
end

---@param order_info table|nil 要写入的订单引用, nil 表示清空
---@param expected_orderid? integer 若提供, 仅在当前 on_order_info.orderid 匹配时覆盖
---@return boolean 是否成功写入
function Bill.SetCurrentOrder(order_info, expected_orderid)
    if expected_orderid ~= nil then
        local cur = Bill.on_order_info
        if not cur or cur.orderid ~= expected_orderid then
            return false   -- 已被其他协程改动, 拒绝覆盖
        end
    end
    Bill.on_order_info = order_info
    return true
end

function Bill.Init()
    --加载充值数据
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local bills_data = Bill.LoadBills()
    if bills_data then
        scripts.UserModel.SetBills(bills_data)
    end

    local bills = scripts.UserModel.GetBills()
    if not bills then
        bills = BillDef.newBillData()
        bills.update_ts = moon.time()
        scripts.UserModel.SetBills(bills)
    end
end

function Bill.Start()
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return false
    end

    Bill.DealOnOrder()
    Bill.ReconcileBillAmount() -- 登录对账自愈: 补齐历史漏账(2026-12, 见函数注释)

    return true
end

-- 登录对账自愈(2026-12): 以订单表DONE订单总和为权威源, 账本total_bill_amount单向补齐
-- 背景: 历史bug——查单handler开头持有的bills旧引用, 在顶号/重连触发UserModel重载后脱钩,
--       AddBillAmount的累加落在旧表上, 而尾部SaveBillsNow落库取UserModel新表→累充增量丢失
--       (发货走Bag模块流水不受影响, 仅账本漏加; 实测uid34801漏4笔共166400分)
-- 口径: 只补不退——账本大于订单总和是合法状态(退款单state=5不在SUM内, 现有口径退款不追回累充)
-- 时序: 在Start阶段调用(全部模块Init完成后, Mission可安全补触发); 对账查询失败容错跳过, 不阻断登录
function Bill.ReconcileBillAmount()
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return
    end
    local order_total = Database.sumdonebillorderamount(context.addr_db_user, context.uid)
    if not order_total then
        return -- 对账查询失败: 跳过, 下次登录再对
    end
    local book_total = bills.total_bill_amount or 0
    if order_total > book_total then
        bills.total_bill_amount = order_total
        -- 累充任务进度同步补齐(累计型条件以总额为准, 与AddBillAmount同口径)
        scripts.Mission.TriggerConditionList({
            { cond_id = MissionDef.EConditionIds.TOTAL_RECHARGE_CNT, params = {}, change_cnt = order_total },
        }, nil, true)
        -- 立即落库(不等脏模块周期)
        Database.savebillinfo(context.addr_db_user, context.uid, bills)
        moon.info(string.format("[Bill] ReconcileBillAmount fix uid=%d book=%d order=%d fixed=+%d",
            context.uid, book_total, order_total, order_total - book_total))
    end
end

function Bill.SaveBillsNow()
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return false
    end

    -- 发电榜更新已删除(旧14榜下线)
    local success = Database.savebillinfo(context.addr_db_user, context.uid, bills)
    return success
end

function Bill.LoadBills()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local bills_data, db_err = Database.loadbillinfo(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return bills_data
end

function Bill.GetTotalAmount()
    local bills = scripts.UserModel.GetBills()
    if not bills or not bills.total_bill_amount then
        return 0
    end

    return bills.total_bill_amount
end

-- 单笔在途订单对账: 以Steam实时状态推进. 发货唯一入口是Bill.BillDeliver,
-- 其内部的DB条件UPDATE(WHERE state=旧值)保证同一订单只有一个赢家, 不会重复发货
local function ReconcileOrder(bills, order_info)
    local json_success, rsp_data = Bill.QueryOrder(order_info.orderid, order_info.transid, order_info.bill_demo)
    if not json_success then
        moon.error("uid ReconcileOrder 查询订单失败: ", order_info.uid, order_info.orderid, tostring(rsp_data))
        return
    end
    if not rsp_data or not rsp_data.response or rsp_data.response.result ~= 'OK' then
        return
    end
    local status = rsp_data.response.params and rsp_data.response.params.status

    if status == 'Init' then
        -- 未支付: 重新挂回billmgr轮询(AddBill丢失/重启清名单的在此补上)
        clusterd.send(3999, "billmgr", "Billmgr.AddBill", order_info)

    elseif status == 'Approved' then
        Bill.FinalizeOrder(order_info.orderid, order_info.bill_demo)
        -- finalize后由billmgr轮询收尾(下轮查到Succeeded即发货)
        clusterd.send(3999, "billmgr", "Billmgr.AddBill", order_info)

    elseif status == 'Succeeded' then
        clusterd.send(3999, "billmgr", "Billmgr.DelBill", order_info.orderid)
        local bill_cfg = GameCfg.RechargeStoreConfig[order_info.bill_id]
        if not bill_cfg then
            moon.error("uid ReconcileOrder 未知充值配置: ", order_info.uid, order_info.bill_id)
            if bills.on_order_id == order_info.orderid then
                bills.on_order_id = 0
                Bill.SetCurrentOrder(nil, order_info.orderid)
                Bill.SaveBillsNow()
            end
            return
        end
        local ret_status = Bill.BillDeliver(order_info, bill_cfg)
        if ret_status == BillDef.orderStatus.DONE then
            Bill.AddBillAmount(bills, order_info, bill_cfg)
        end
        if bills.on_order_id == order_info.orderid then
            bills.on_order_id = 0
            Bill.SetCurrentOrder(nil, order_info.orderid)
            Bill.SaveBillsNow()
        end

    elseif status == 'Failed' then
        clusterd.send(3999, "billmgr", "Billmgr.DelBill", order_info.orderid)
        Bill.BillFailed(order_info)
        if bills.on_order_id == order_info.orderid then
            bills.on_order_id = 0
            Bill.SetCurrentOrder(nil, order_info.orderid)
            Bill.SaveBillsNow()
        end

    elseif status == 'Refunded'
        or status == 'PartialRefund'
        or status == 'Chargedback'
        or status == 'RefundedSuspectedFraud'
        or status == 'RefundedFriendlyFraud' then
        clusterd.send(3999, "billmgr", "Billmgr.DelBill", order_info.orderid)
        Bill.BillRefund(order_info)
        if bills.on_order_id == order_info.orderid then
            bills.on_order_id = 0
            Bill.SetCurrentOrder(nil, order_info.orderid)
            Bill.SaveBillsNow()
        end
    end
end

-- 登录对账: 直接扫DB取本uid全部在途(WAIT/PAID)订单逐笔对账,
-- 不依赖bills.on_order_id指针与任何进程内存——指针丢失/名单丢失/重启清空
-- 造成的孤儿订单(已付款未发货)在此自动补发货
function Bill.DealOnOrder()
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return
    end

    local order_infos = Database.loadprocessingbillorders(context.addr_db_user, context.uid,
        moon.time() - RECONCILE_WINDOW_SEC)
    if not order_infos then
        return -- DB查询失败, 保留现状, 下次登录再试
    end

    if #order_infos == 0 then
        if bills.on_order_id ~= 0 then
            -- DB已无在途单而指针非0: 悬空指针校正
            bills.on_order_id = 0
            Bill.SetCurrentOrder(nil, nil)
            Bill.SaveBillsNow()
        end
        return
    end

    for _, order_info in ipairs(order_infos) do
        ReconcileOrder(bills, order_info)
    end

    -- 对账后按DB剩余在途单重置指针(期间并发新下的单也会被这次查询覆盖到)
    local remains = Database.loadprocessingbillorders(context.addr_db_user, context.uid,
        moon.time() - RECONCILE_WINDOW_SEC)
    if remains and #remains > 0 then
        local latest = remains[#remains]
        bills.on_order_id = latest.orderid
        Bill.SetCurrentOrder(latest, nil)
    else
        bills.on_order_id = 0
        Bill.SetCurrentOrder(nil, nil)
    end
    Bill.SaveBillsNow()
end

function Bill.CheckBillAmount(bills)
    local is_change = false
    local now_ts = moon.time()
    if not datetime.is_same_day(bills.update_ts, now_ts) then
        bills.day_bill_amount = 0
        is_change = true
    end
    if not datetime.is_same_week(bills.update_ts, now_ts) then
        bills.week_bill_amount = 0
        is_change = true
    end
    if not datetime.is_same_month(bills.update_ts, now_ts) then
        bills.month_bill_amount = 0
        is_change = true
    end
    -- if not datetime.is_same_year(bills.update_ts, now_ts) then
    --     bills.year_bill_amount = 0
    --     is_change = true
    -- end
    if is_change then
        bills.update_ts = now_ts
        Bill.SaveBillsNow()
    end
end

function Bill.AddBillAmount(bills, order_info, bill_cfg)
    -- 根因修复(2026-12): 忽略调用方传入的bills引用, 以UserModel当前表为准
    -- (历史bug: handler开头取的旧引用在顶号/重连重载UserModel表后脱钩, 累加落在旧表,
    --  尾部统一落库取新表→增量丢失; 发货流水不受影响, 仅账本漏加)
    bills = scripts.UserModel.GetBills() or bills
    Bill.CheckBillAmount(bills)
    -- 增加累充
    local amount_record = bill_cfg.price_record * order_info.bill_num
    local now_ts = moon.time()
    if datetime.is_same_day(order_info.create_ts, now_ts) then
        bills.day_bill_amount = bills.day_bill_amount + amount_record
    end
    if datetime.is_same_week(order_info.create_ts, now_ts) then
        bills.week_bill_amount = bills.week_bill_amount + amount_record
    end
    if datetime.is_same_month(order_info.create_ts, now_ts) then
        bills.month_bill_amount = bills.month_bill_amount + amount_record
    end
    -- if datetime.is_same_year(order_info.create_ts, now_ts) then
    --     bills.year_bill_amount = bills.year_bill_amount + amount_record
    -- end
    bills.total_bill_amount = bills.total_bill_amount + amount_record
    -- 触发充值任务(攒批触发, 仅一次任务同步)
    scripts.Mission.TriggerConditionList({
        { cond_id = MissionDef.EConditionIds.RECHARGE_CNT, params = {}, change_cnt = amount_record },
        { cond_id = MissionDef.EConditionIds.TOTAL_RECHARGE_CNT, params = {}, change_cnt = bills.total_bill_amount },
    }, nil, true)
    -- 根因修复(2026-12): 累加后立即落库, 不等handler尾部统一Save, 缩小"改+落"竞态窗口
    Bill.SaveBillsNow()

    context.S2C(context.net_id, CmdCode.PBBillDoneSyncCmd, {
        bill_id = order_info.bill_id,
        bill_num = order_info.bill_num,
        bill_amount = amount_record,
    }, 0)
end

function Bill.OnBillPaid(order_info)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return false
    end

    local bill_cfg = GameCfg.RechargeStoreConfig[order_info.bill_id]
    if not bill_cfg then
        return false
    end

    -- 单次调用 GetCurrentOrder, 走 CAS 通道, 拿到稳定引用
    local cur_order_info = Bill.GetCurrentOrder(order_info.orderid)
    if not cur_order_info
        or cur_order_info.state ~= BillDef.orderStatus.WAIT then
        return false
    end

    -- cur_order_info 与 Bill.on_order_info 是同一张表 (lua 引用语义).
    -- 此处修改 state 也等价于修改 Bill.on_order_info.state, 因此 SetCurrentOrder
    -- 不需要重新设引用. 后续 Bill.BillDeliver 内部 yield 期间, 其他协程
    -- 也只能通过 helper 改 Bill.on_order_info (CAS 校验 orderid), 不会
    -- 污染我们的状态语义.
    cur_order_info.state = BillDef.orderStatus.PAID
    local ret = Bill.BillDeliver(cur_order_info, bill_cfg)
    if ret == BillDef.orderStatus.DONE then
        Bill.AddBillAmount(bills, cur_order_info, bill_cfg)
        bills.on_order_id = 0
        -- CAS 清: 只在还是我的时候才清
        Bill.SetCurrentOrder(nil, order_info.orderid)
    end
    -- 失败分支: 不需要 else 恢复, 因为 cur_order_info.state 已经被
    -- Bill.BillDeliver 写成 WAIT/原 state, 下次 OnBillFailed/Paid 还会
    -- 通过 helper 看到 (CAS 校验 orderid 仍匹配).
end

function Bill.BillDeliver(order_info, bill_cfg)
    local old_state = order_info.state
    if order_info.state ~= BillDef.orderStatus.WAIT
        and order_info.state ~= BillDef.orderStatus.PAID then
        return order_info.state
    end

    local ret = Database.updatebillorderstate(context.addr_db_user, order_info.orderid, order_info.state,
        BillDef.orderStatus.DONE, true)
    if ret <= 0 then
        return order_info.state
    end
    order_info.state = BillDef.orderStatus.DONE

    -- 发送充值道具到客户端
    local bag_change_log = {}
    local bill_coins = {}
    for coin_id, coin_count in pairs(bill_cfg.prop) do
        bill_coins[coin_id] = {
            coin_id = coin_id,
            coin_count = coin_count * order_info.bill_num,
        }
    end
    local err_code_add = scripts.Bag.DealCoins(bill_coins, bag_change_log)
    if err_code_add ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        moon.error("Bill.BillDeliver err_code_add = " .. err_code_add)

        Database.updatebillorderstate(context.addr_db_user, order_info.orderid, order_info.state, old_state, true)
        order_info.state = old_state
        return order_info.state
    end
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.Bill)

    return order_info.state
end

function Bill.OnBillFailed(order_info)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return false
    end

    local cur_order_info = Bill.GetCurrentOrder(order_info.orderid)
    if not cur_order_info then
        return false
    end

    cur_order_info.state = BillDef.orderStatus.FAIL
    bills.on_order_id = 0
    Bill.SetCurrentOrder(nil, order_info.orderid)
    Bill.SaveBillsNow()
end

function Bill.BillFailed(order_info)
    if order_info.state ~= BillDef.orderStatus.WAIT
        and order_info.state ~= BillDef.orderStatus.PAID then
        return order_info.state
    end

    local ret = Database.updatebillorderstate(context.addr_db_user, order_info.orderid, order_info.state,
        BillDef.orderStatus.FAIL, true)
    if ret <= 0 then
        return order_info.state
    end
    order_info.state = BillDef.orderStatus.FAIL

    return order_info.state
end

function Bill.OnBillRefund(order_info)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return false
    end

    local cur_order_info = Bill.GetCurrentOrder(order_info.orderid)
    if not cur_order_info then
        return false
    end

    cur_order_info.state = BillDef.orderStatus.REFUND
    bills.on_order_id = 0
    Bill.SetCurrentOrder(nil, order_info.orderid)
    Bill.SaveBillsNow()
end

function Bill.BillRefund(order_info)
    local ret = Database.updatebillorderstate(context.addr_db_user, order_info.orderid, order_info.state,
        BillDef.orderStatus.REFUND, true)
    if ret <= 0 then
        return order_info.state
    end
    order_info.state = BillDef.orderStatus.REFUND

    return order_info.state
end

function Bill.QueryOrder(orderid, transid, bill_demo)
    local order_form = {
        key = serverconf.STEAM_CONF.order_key,
        appid = serverconf.STEAM_CONF.appId,
        orderid = orderid,
        transid = transid,
    }
    if bill_demo and bill_demo == 1 then
        order_form.appid = serverconf.DEMO_APP_ID
    end
    local param_tbl = {}
    for k, v in pairs(order_form) do
        table.insert(param_tbl, string.format("%s=%s", escape(k), escape(v)))
    end
    local param_str = table.concat(param_tbl, "&")
    local use_url = serverconf.STEAM_CONF.query_order_url
    if serverconf.STEAM_CONF.is_sandbox and serverconf.STEAM_CONF.is_sandbox == 1 then
        use_url = serverconf.STEAM_CONF.sandbox_query_order_url
    end
    local get_url = use_url .. "?" .. param_str
    local ok, response = pcall(httpc.get, get_url)
    if not ok or not response then
        moon.error(string.format("Bill query_order http failed: %s", tostring(response)))
        return false, nil
    end
    -- print_r(response)
    moon.info("Bill query_order response: ", response)
    local json_success, rsp_data = pcall(json.decode, response.body or "")
    return json_success, rsp_data
end

function Bill.FinalizeOrder(orderid, bill_demo)
    local order_form = {
        key = serverconf.STEAM_CONF.order_key,
        orderid = orderid,
        appid = serverconf.STEAM_CONF.appId,
    }
    if bill_demo and bill_demo == 1 then
        order_form.appid = serverconf.DEMO_APP_ID
    end
    local use_url = serverconf.STEAM_CONF.finish_order_url
    if serverconf.STEAM_CONF.is_sandbox and serverconf.STEAM_CONF.is_sandbox == 1 then
        use_url = serverconf.STEAM_CONF.sandbox_finish_order_url
    end
    local response_ok, response = pcall(httpc.post_form, use_url, order_form)
    if not response_ok or not response then
        moon.error(string.format("Bill FinalizeOrder http failed: %s", tostring(response)))
        return false
    end
    -- print_r(response)
    moon.info("Bill FinalizeOrder response: ", response)
    local json_success, rsp_data = pcall(json.decode, response.body or "")
    if not json_success then
        moon.error(string.format("Bill FinalizeOrder json decode failed: %s", tostring(rsp_data)))
        return false
    end

    if rsp_data.response.result == 'OK' then
        return true
    end
end

function Bill.PBGetBillsReqCmd(req)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return context.S2C(context.net_id, CmdCode.PBGetBillsRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    Bill.CheckBillAmount(bills)

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        bills_data = bills,
    }
    return context.S2C(context.net_id, CmdCode.PBGetBillsRspCmd, rsp_msg, req.msg_context.stub_id)
end

--===========================================================================
-- 天赏币(HeavenlyRewardCoin): 累充产出与一键领取(设计案2.x)
-- 口径: 每100元(=10000分, price_record单位为分)返1币, 仅统计真实支付成功的订单
--   (total_bill_amount只由订单回调AddBillAmount累加, 绑定灵石赠送等途径天然不计入)
-- 可领 = ⌊累计充值分 ÷ 10000⌋ − 已领; 不足百元尾数不清零, 留作下一枚进度
-- 纯计算模型: 不建待领池/不存物品实例/无服务器推送, 结算只发生在玩家点击时
-- 幂等: 领取即claimed += n, 重复请求第二次可领=0; 多端并发同理(同一玩家数据单点)
-- 欠币(本期不回退累充, 与现有退款"只置状态不追回"口径一致):
--   若后续接入退款回退累充, 可领为负即欠币状态, 不扣已有余额, 后续充值先填坑
--===========================================================================
local HEAVENLY_REWARD_COIN_ID = 42   -- GameCfg.Coin 天赏币(勿超max_num, 超出部分DealCoins封顶丢弃)
local HEAVENLY_REWARD_COIN_RATE = 10000  -- 分/币(=100元)
local HEAVENLY_REWARD_COIN_LOG_KEEP = 5  -- 最近领取记录保留条数

-- @return can_claim(欠币时为负, 由调用侧决定是否压0), progress(分0~9999), claimed, total(分)
local function heavenly_reward_coin_calc(bills)
    local total = bills.total_bill_amount or 0
    local claimed = bills.heavenly_reward_coin_claimed or 0
    local can = math.floor(total / HEAVENLY_REWARD_COIN_RATE) - claimed
    local progress = total % HEAVENLY_REWARD_COIN_RATE
    return can, progress, claimed, total
end

-- 复制领取记录(消费侧整体替换: 默认表heavenly_reward_coin_logs经table.copy浅拷贝共享引用, 勿直接insert)
local function heavenly_reward_coin_logs_copy(bills)
    local logs = {}
    for _, log in ipairs(bills.heavenly_reward_coin_logs or {}) do
        table.insert(logs, { ts = log.ts, coins = log.coins })
    end
    return logs
end

-- 查询天赏币累充进度(进页面/充值返回/断线重连时拉取, 红点以此数据绘制)
function Bill.PBHeavenlyRewardCoinInfoReqCmd(req)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinInfoRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local can, progress, claimed, total = heavenly_reward_coin_calc(bills)
    return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinInfoRspCmd, {
        code = ErrorCode.None,
        error = "",
        total_bill_amount = total,
        heavenly_reward_coin_claimed = claimed,
        can_claim = can > 0 and can or 0,  -- 欠币状态对客户端显示0, 不暴露负数
        progress = progress,
        logs = heavenly_reward_coin_logs_copy(bills),
        uid = context.uid,   -- DBUG协议日志按此定位归属玩家
    }, req.msg_context.stub_id)
end

-- 一键领取: 可领>0时全额一次领完, 不设单次上限
function Bill.PBHeavenlyRewardCoinClaimReqCmd(req)
    local bills = scripts.UserModel.GetBills()
    if not bills then
        return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinClaimRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local can, progress, claimed, total = heavenly_reward_coin_calc(bills)
    if can <= 0 then
        return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinClaimRspCmd, {
            code = ErrorCode.None,
            error = "暂无可领取的天赏币",
            can_claim = 0,
            heavenly_reward_coin_claimed = claimed,
            total_bill_amount = total,
            progress = progress,
            logs = heavenly_reward_coin_logs_copy(bills),
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    -- 发币(走货币流水, 失败整体回滚不动claimed)
    local bag_change_log = {}
    local coins = {
        [HEAVENLY_REWARD_COIN_ID] = {
            coin_id = HEAVENLY_REWARD_COIN_ID,
            coin_count = can,
        },
    }
    local err_code = scripts.Bag.DealCoins(coins, bag_change_log)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinClaimRspCmd, {
            code = err_code,
            error = "天赏币发放失败",
            can_claim = can > 0 and can or 0,
            heavenly_reward_coin_claimed = claimed,
            total_bill_amount = total,
            progress = progress,
            logs = heavenly_reward_coin_logs_copy(bills),
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    bills.heavenly_reward_coin_claimed = claimed + can

    -- 记录最近N次领取(整体替换)
    local logs = heavenly_reward_coin_logs_copy(bills)
    table.insert(logs, { ts = moon.time(), coins = can })
    while #logs > HEAVENLY_REWARD_COIN_LOG_KEEP do
        table.remove(logs, 1)
    end
    bills.heavenly_reward_coin_logs = logs
    bills.update_ts = moon.time()

    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.HeavenlyRewardCoinClaim)
    Bill.SaveBillsNow()

    moon.info(string.format("HeavenlyRewardCoinClaim - uid=%d, total=%d分, claimed=%d, 本次领取=%d币, 进度=%d分",
        context.uid, total, bills.heavenly_reward_coin_claimed, can, progress))

    local new_can, new_progress = heavenly_reward_coin_calc(bills)
    return context.S2C(context.net_id, CmdCode.PBHeavenlyRewardCoinClaimRspCmd, {
        code = ErrorCode.None,
        error = "",
        claim_coins = can,
        can_claim = new_can > 0 and new_can or 0,
        heavenly_reward_coin_claimed = bills.heavenly_reward_coin_claimed,
        total_bill_amount = total,
        progress = new_progress,
        logs = logs,
        uid = context.uid,   -- DBUG协议日志按此定位归属玩家
    }, req.msg_context.stub_id)
end

-- GM造累充数据(测试后门: 直接累加total_bill_amount, 不触发任务/同步, 上线前删除)
function Bill.GMAddBillAmount(amount)
    local bills = scripts.UserModel.GetBills()
    if not bills or not amount or amount <= 0 then
        return false
    end
    bills.total_bill_amount = (bills.total_bill_amount or 0) + amount
    bills.update_ts = moon.time()
    -- 异步落库(moon.send, 返回值非DB执行结果, 勿作成功判据); 查询/领取走内存同源数据
    Bill.SaveBillsNow()
    return true
end

function Bill.PBApplyBillOrderReqCmd(req)
    -- 暂时屏蔽充值请求
    -- return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
    --     code = ErrorCode.None,
    --     error = "",
    --     uid = context.uid,
    -- }, req.msg_context.stub_id)
    -- -- 参数验证
    if not req.msg.bill_id
        or not req.msg.bill_num
        or req.msg.bill_num <= 0 then
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local bills = scripts.UserModel.GetBills()
    if not bills then
        return context.S2C(context.net_id, CmdCode.PBGetBillsRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local bill_cfg = GameCfg.RechargeStoreConfig[req.msg.bill_id]
    if not bill_cfg then
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.BillIdInvalid,
            error = "充值ID错误",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if bills.on_order_id > 0 then
        local cur_order_info = Bill.GetCurrentOrder(req.msg.on_order_id)
        if not cur_order_info then
            bills.on_order_id = 0
        end

        if bills.on_order_id > 0 and cur_order_info then
            -- local ret_status = cur_order_info.state
            local json_success, rsp_data = Bill.QueryOrder(bills.on_order_id, cur_order_info.transid, cur_order_info.bill_demo)
            if not json_success or not rsp_data then
                return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
                    code = ErrorCode.OrderParsingFailed,
                    error = "解析订单响应失败",
                    uid = context.uid,
                    on_order_id = bills.on_order_id,
                }, req.msg_context.stub_id)
            else
                if rsp_data.response.result == 'OK' then
                    if rsp_data.response.params.status == 'Init' then
                        if rsp_data.response.params.timecreated then
                            local created_ts = parse_steam_time_to_unix(rsp_data.response.params.timecreated)
                            -- created_ts可能为nil(畸形时间串), 不判空会让整个处理器算术崩溃
                            if created_ts and moon.time() - created_ts > 600 then
                                -- 超时10分钟: 释放指针让玩家可下新单.
                                -- 必须同时从billmgr名单摘除, 否则老单随后Succeeded时
                                -- OnBillPaid会因指针已指向新单而miss, 玩家付了钱当场不到账
                                bills.on_order_id = 0
                                Bill.SetCurrentOrder(nil, cur_order_info.orderid)
                                clusterd.send(3999, "billmgr", "Billmgr.DelBill", cur_order_info.orderid)
                            end
                        end
                        cur_order_info.state = BillDef.orderStatus.WAIT
                    elseif rsp_data.response.params.status == 'Approved' then
                        Bill.FinalizeOrder(cur_order_info.orderid, cur_order_info.bill_demo)

                        cur_order_info.state = BillDef.orderStatus.WAIT
                    elseif rsp_data.response.params.status == 'Succeeded' then
                        clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                        -- 发货必须按订单自己的商品配置取, 不能用本次请求的bill_cfg:
                        -- 玩家卡着的Succeeded老单是A商品时, 本次申请B商品会把B的道具发给A的付款
                        local order_cfg = GameCfg.RechargeStoreConfig[cur_order_info.bill_id]
                        if not order_cfg then
                            return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
                                code = ErrorCode.BillIdInvalid,
                                error = "充值ID错误",
                                uid = context.uid,
                                on_order_id = bills.on_order_id,
                            }, req.msg_context.stub_id)
                        end
                        Bill.BillDeliver(cur_order_info, order_cfg) -- 充值成功,发货
                        if cur_order_info.state == BillDef.orderStatus.DONE then
                            Bill.AddBillAmount(bills, cur_order_info, order_cfg)
                        end
                    elseif rsp_data.response.params.status == 'Failed' then
                        clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                        Bill.BillFailed(cur_order_info) -- 充值失败,记录失败
                    elseif rsp_data.response.params.status == 'Refunded'
                        or rsp_data.response.params.status == 'PartialRefund'
                        or rsp_data.response.params.status == 'Chargedback'
                        or rsp_data.response.params.status == 'RefundedSuspectedFraud'
                        or rsp_data.response.params.status == 'RefundedFriendlyFraud' then
                        -- 订单已退款
                        -- 购物车中的一个或多个物品已退款
                        -- 订单存在欺诈或争议
                        -- 因涉嫌欺诈,该订单已被 Valve 退款
                        -- 因被认定为友好欺诈,该订单已被 Valve 退款
                        clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                        Bill.BillRefund(cur_order_info) -- 充值退款,记录退款
                    else
                        moon.error("PBCheckBillOrderReqCmd 未知订单状态: " .. rsp_data.response.params.status)
                    end
                end
            end

            if cur_order_info.state == BillDef.orderStatus.DONE
                or cur_order_info.state == BillDef.orderStatus.FAIL
                or cur_order_info.state == BillDef.orderStatus.CLOSE
                or cur_order_info.state == BillDef.orderStatus.REFUND then
                bills.on_order_id = 0
                -- CAS 清: 只在 on_order_info 还指向本订单时才清
                Bill.SetCurrentOrder(nil, cur_order_info.orderid)
                Bill.SaveBillsNow()
            end
        end

        if bills.on_order_id > 0 then
            return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
                code = ErrorCode.OnOrder,
                error = "当前有订单中",
                uid = context.uid,
                on_order_id = bills.on_order_id,
            }, req.msg_context.stub_id)
        end
    end

    local res, err = clusterd.call(3999, "billmgr", "Billmgr.GetNowOrderId")
    if err or res <= 0 then
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.GetOrderIdFailed,
            error = "获取订单ID失败",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local query_user_attr = {}
    table.insert(query_user_attr, ProtoEnum.UserAttrType.plateform_id)
    local query_res = scripts.User.QueryUserAttr(query_user_attr)
    if not query_res.user_attr or not query_res.user_attr[ProtoEnum.UserAttrType.plateform_id] then
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.GetSteamIdFailed,
            error = "获取用户steamid失败",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    local steamid = tonumber(query_res.user_attr[ProtoEnum.UserAttrType.plateform_id])
    local amount = req.msg.bill_num * bill_cfg.price

    local order_form = {
        key = serverconf.STEAM_CONF.order_key,
        orderid = res,
        steamid = steamid,
        appid = serverconf.STEAM_CONF.appId,
        itemcount = req.msg.bill_num,
        language = serverconf.STEAM_CONF.language,
        currency = serverconf.STEAM_CONF.currency,
        ['itemid[0]'] = req.msg.bill_id,
        ['qty[0]'] = req.msg.bill_num,
        ['amount[0]'] = amount,
        ['description[0]'] = bill_cfg.description or "test bill",
    }
    if req.msg.bill_demo and req.msg.bill_demo == 1 then
        order_form.appid = serverconf.DEMO_APP_ID
    end
    local use_url = serverconf.STEAM_CONF.create_order_url
    if serverconf.STEAM_CONF.is_sandbox and serverconf.STEAM_CONF.is_sandbox == 1 then
        use_url = serverconf.STEAM_CONF.sandbox_create_order_url
    end
    local response_ok, response = pcall(httpc.post_form, use_url, order_form)
    if not response_ok or not response then
        moon.error(string.format("Bill create_order http failed: %s", tostring(response)))
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.OrderCreateFailed,
            error = "支付服务暂时不可用,请稍后重试",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    -- print_r(response)
    moon.info("Bill create_order response: ", response)
    local json_success, rsp_data = pcall(json.decode, response.body or "")
    if not json_success then
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.OrderParsingFailed,
            error = "解析订单响应失败",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    if rsp_data.response.result == 'OK' then
        local order_info = {
            orderid = tonumber(rsp_data.response.params.orderid),
            transid = tonumber(rsp_data.response.params.transid),
            steamid = steamid,
            uid = context.uid,
            bill_id = req.msg.bill_id,
            bill_num = req.msg.bill_num,
            bill_amount = amount,
            create_ts = moon.time(),
            is_sanbox = serverconf.STEAM_CONF.is_sandbox or 0,
            state = BillDef.orderStatus.WAIT,
            bill_demo = req.msg.bill_demo or 0,
        }
        local ret_rows = Database.addbillorder(context.addr_db_user, order_info)
        if ret_rows <= 0 then
            return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
                code = ErrorCode.AddOrderFailed,
                error = "添加订单失败",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        bills.on_order_id = order_info.orderid
        Bill.SetCurrentOrder(order_info, nil)   -- 首次写入, 无需 CAS
        clusterd.send(3999, "billmgr", "Billmgr.AddBill", order_info)
        Bill.SaveBillsNow()

        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.None,
            error = "",
            uid = context.uid,
            on_order_id = order_info.orderid,
        }, req.msg_context.stub_id)
    else
        return context.S2C(context.net_id, CmdCode.PBApplyBillOrderRspCmd, {
            code = ErrorCode.CreateOrderFailed,
            error = "创建订单失败",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
end

function Bill.PBCheckBillOrderReqCmd(req)
    -- 参数验证
    if not req.msg.on_order_id then
        return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local bills = scripts.UserModel.GetBills()
    if not bills then
        return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local cur_order_info = Bill.GetCurrentOrder(req.msg.on_order_id)
    if not cur_order_info
        or bills.on_order_id ~= req.msg.on_order_id then
        -- on_order_info 与 bills.on_order_id 不一致时, 尝试同步回 bills
        if cur_order_info and cur_order_info.orderid ~= bills.on_order_id then
            bills.on_order_id = cur_order_info.orderid
            Bill.SaveBillsNow()
        end
        return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd, {
            code = ErrorCode.OrderNotFound,
            error = "订单不存在",
            uid = context.uid,
            on_order_id = req.msg.on_order_id,
        }, req.msg_context.stub_id)
    end

    local ret_status = cur_order_info.state
    local json_success, rsp_data = Bill.QueryOrder(bills.on_order_id, cur_order_info.transid, cur_order_info.bill_demo)
    if not json_success or not rsp_data then
        return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd, {
            code = ErrorCode.OrderParsingFailed,
            error = "解析订单响应失败",
            uid = context.uid,
            on_order_id = req.msg.on_order_id,
        }, req.msg_context.stub_id)
    else
        if rsp_data.response.result == 'OK' then
            if rsp_data.response.params.status == 'Init' then
                cur_order_info.state = BillDef.orderStatus.WAIT
                ret_status = cur_order_info.state
            elseif rsp_data.response.params.status == 'Approved' then
                Bill.FinalizeOrder(cur_order_info.orderid, cur_order_info.bill_demo)

                cur_order_info.state = BillDef.orderStatus.WAIT
                ret_status = cur_order_info.state
            elseif rsp_data.response.params.status == 'Succeeded' then
                clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                local bill_cfg = GameCfg.RechargeStoreConfig[cur_order_info.bill_id]
                if not bill_cfg then
                    return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd, {
                        code = ErrorCode.BillIdInvalid,
                        error = "充值ID错误",
                        uid = context.uid,
                        on_order_id = req.msg.on_order_id,
                        order_state = ret_status,
                    }, req.msg_context.stub_id)
                end
                ret_status = Bill.BillDeliver(cur_order_info, bill_cfg) -- 充值成功,发货
                if cur_order_info.state == BillDef.orderStatus.DONE then
                    Bill.AddBillAmount(bills, cur_order_info, bill_cfg)
                end
            elseif rsp_data.response.params.status == 'Failed' then
                clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                ret_status = Bill.BillFailed(cur_order_info) -- 充值失败,记录失败
            elseif rsp_data.response.params.status == 'Refunded'
                or rsp_data.response.params.status == 'PartialRefund'
                or rsp_data.response.params.status == 'Chargedback'
                or rsp_data.response.params.status == 'RefundedSuspectedFraud'
                or rsp_data.response.params.status == 'RefundedFriendlyFraud' then
                -- 订单已退款
                -- 购物车中的一个或多个物品已退款
                -- 订单存在欺诈或争议
                -- 因涉嫌欺诈,该订单已被 Valve 退款
                -- 因被认定为友好欺诈,该订单已被 Valve 退款
                clusterd.send(3999, "billmgr", "Billmgr.DelBill", bills.on_order_id)
                ret_status = Bill.BillRefund(cur_order_info) -- 充值退款,记录退款
            else
                moon.error("PBCheckBillOrderReqCmd 未知订单状态: " .. rsp_data.response.params.status)
            end
        end
    end

    if cur_order_info.state == BillDef.orderStatus.DONE
        or cur_order_info.state == BillDef.orderStatus.FAIL
        or cur_order_info.state == BillDef.orderStatus.CLOSE
        or cur_order_info.state == BillDef.orderStatus.REFUND then
        bills.on_order_id = 0
        -- CAS 清: 只在 on_order_info 还指向本订单时才清
        Bill.SetCurrentOrder(nil, cur_order_info.orderid)
        Bill.SaveBillsNow()
    else
        -- CAS 恢复: 只在还没被其他协程改写时才写回
        Bill.SetCurrentOrder(cur_order_info, cur_order_info.orderid)
    end

    return context.S2C(context.net_id, CmdCode.PBCheckBillOrderRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        on_order_id = req.msg.on_order_id,
        order_state = ret_status,
    }, req.msg_context.stub_id)
end

local function get_dlc_configs()
    local steam_conf = serverconf and serverconf.STEAM_CONF
    if not steam_conf then
        return {}
    end

    local result = {}
    local seen = {}
    local raw_list = steam_conf.dlc_list
    if type(raw_list) == "table" and #raw_list > 0 then
        for _, cfg in ipairs(raw_list) do
            if type(cfg) == "table" then
                local appid = tonumber(cfg.appid)
                local mail_id = tonumber(cfg.mail_id) or DLC_MAIL_ID
                if appid and appid > 0 and not seen[appid] then
                    seen[appid] = true
                    table.insert(result, { appid = appid, mail_id = mail_id })
                end
            end
        end
    else
        local legacy_appid = tonumber(steam_conf.dlc_appid)
        if legacy_appid and legacy_appid > 0 then
            table.insert(result, { appid = legacy_appid, mail_id = DLC_MAIL_ID })
        end
    end
    return result
end

local function check_dlc_impl()
    local steam_conf = serverconf and serverconf.STEAM_CONF
    if not steam_conf or not steam_conf.dlc_url or steam_conf.dlc_url == "" or not steam_conf.order_key then
        return
    end

    local dlc_configs = get_dlc_configs()
    if #dlc_configs == 0 then
        return
    end

    local query_user_attr = { ProtoEnum.UserAttrType.plateform_id }
    local query_res = scripts.User.QueryUserAttr(query_user_attr)
    if not query_res or not query_res.user_attr or not query_res.user_attr[ProtoEnum.UserAttrType.plateform_id] then
        moon.error(string.format("Bill CheckDLC 获取用户steamid失败: %d", context.uid))
        return
    end
    local steamid = tonumber(query_res.user_attr[ProtoEnum.UserAttrType.plateform_id])
    if not steamid or steamid <= 0 then
        -- 测试/robot 等非 Steam 账号直接跳过，避免无效外网请求
        return
    end

    -- 一次查库拿到该玩家已领取过的全部 DLC，查询失败直接中止以防误判重复发奖
    local owned_dlcs, db_err = Database.getsteamdlcs(context.addr_db_user, context.uid)
    if db_err or not owned_dlcs then
        return
    end

    -- 仅筛选尚未领取且对应触发邮件模板有效并激活的 DLC
    local pending_dlcs = {}
    for _, dlc in ipairs(dlc_configs) do
        if not owned_dlcs[dlc.appid] then
            local mail_cfg = GameCfg.TriggerEmailTemplateConfig and GameCfg.TriggerEmailTemplateConfig[dlc.mail_id]
            if not mail_cfg or mail_cfg.is_active == 0 then
                moon.warn(string.format("Bill CheckDLC skip inactive/missing mail cfg: uid=%d appid=%d mail_id=%s",
                    context.uid, dlc.appid, tostring(dlc.mail_id)))
            else
                table.insert(pending_dlcs, dlc)
            end
        end
    end

    if #pending_dlcs == 0 then
        return
    end

    local use_url = steam_conf.dlc_url
    for _, dlc in ipairs(pending_dlcs) do
        local order_form = {
            key = steam_conf.order_key,
            appid = dlc.appid,
            steamid = steamid,
        }
        local param_tbl = {}
        for k, v in pairs(order_form) do
            table.insert(param_tbl, string.format("%s=%s", escape(tostring(k)), escape(tostring(v))))
        end
        local get_url = use_url .. "?" .. table.concat(param_tbl, "&")

        local ok, response = pcall(httpc.get, get_url)
        if not ok or not response then
            moon.error(string.format("Bill CheckDLC http failed: uid=%d appid=%d err=%s",
                context.uid, dlc.appid, tostring(response)))
        elseif response.status_code and response.status_code ~= 200 then
            moon.error(string.format("Bill CheckDLC http status error: uid=%d appid=%d status=%s",
                context.uid, dlc.appid, tostring(response.status_code)))
        else
            moon.info(string.format("Bill CheckDLC response: uid=%d appid=%d body=%s",
                context.uid, dlc.appid, response.body or ""))
            local json_success, rsp_data = pcall(json.decode, response.body or "")
            local add_dlc = false
            if json_success
                and type(rsp_data) == "table"
                and type(rsp_data.appownership) == "table"
                and rsp_data.appownership.ownsapp == true then
                add_dlc = true
            end

            if add_dlc then
                -- 先同步 INSERT IGNORE 占坑(联合主键 (uid, dlc_appid) 保证幂等)，占坑成功再发邮件
                local inserted = Database.addsteamdlc(context.addr_db_user, context.uid, dlc.appid, steamid)
                if inserted == 1 then
                    local send_success = scripts.Mail.RecvTriggerMail(dlc.mail_id)
                    if not send_success then
                        moon.error(string.format("Bill CheckDLC 发送邮件失败，回滚占坑: uid=%d appid=%d mail_id=%d",
                            context.uid, dlc.appid, dlc.mail_id))
                        Database.delsteamdlc(context.addr_db_user, context.uid, dlc.appid)
                    else
                        owned_dlcs[dlc.appid] = true
                        moon.info(string.format("Bill CheckDLC granted: uid=%d appid=%d mail_id=%d",
                            context.uid, dlc.appid, dlc.mail_id))
                    end
                elseif inserted == 0 then
                    owned_dlcs[dlc.appid] = true
                    moon.info(string.format("Bill CheckDLC already claimed (concurrent/dup): uid=%d appid=%d",
                        context.uid, dlc.appid))
                else
                    moon.error(string.format("Bill CheckDLC addsteamdlc db failed: uid=%d appid=%d",
                        context.uid, dlc.appid))
                end
            end
        end
    end
end

function Bill.CheckDLC()
    if dlc_checking then
        return
    end
    dlc_checking = true
    local ok, err = xpcall(check_dlc_impl, debug.traceback)
    dlc_checking = false
    if not ok then
        moon.error(string.format("Bill CheckDLC unexpected error: uid=%d err=%s", context.uid, tostring(err)))
    end
end

return Bill

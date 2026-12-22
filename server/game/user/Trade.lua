local moon = require "moon"
local common = require "common"
local clusterd = require("cluster")
local datetime = require("moon.datetime")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local json = require "json"
local TradeDef = require("common.def.TradeDef")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ItemDefine = require("common.logic.ItemDefine")
local MissionDef = require("common.def.MissionDef")

---@type user_context
local context = ...
local scripts = context.scripts

local MAX_SEARCH_IDS_COUNT = 100
local MAX_SEARCH_CONFIG_IDS_COUNT = 500
local TRADE_LOG_MAX_COUNT = 100
local MAX_TRADE_PRICE = 1000000000
local MAX_TRADE_NUM = 1000000
local AVG_PRICE_BURST_WINDOW_MS = 2000
local AVG_PRICE_BURST_MAX_REQ = 5
local avg_price_req_ts_window = {}

local function check_avg_price_rate_limit()
    local now = moon.now()
    local cutoff = now - AVG_PRICE_BURST_WINDOW_MS
    local write_idx = 1
    for read_idx = 1, #avg_price_req_ts_window do
        local ts = avg_price_req_ts_window[read_idx]
        if ts > cutoff then
            avg_price_req_ts_window[write_idx] = ts
            write_idx = write_idx + 1
        end
    end
    for i = write_idx, #avg_price_req_ts_window do
        avg_price_req_ts_window[i] = nil
    end
    if #avg_price_req_ts_window >= AVG_PRICE_BURST_MAX_REQ then
        return false
    end
    table.insert(avg_price_req_ts_window, now)
    return true
end

---@class Trade
local Trade = {}

function Trade.Init()
    local trade_info = Trade.LoadTradeInfo()
    if trade_info then
        local trade_data = TradeDef.newSelfTradeData()
        trade_data.simple_info = trade_info
        scripts.UserModel.SetTradeData(trade_data)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        player_trade_data = TradeDef.newSelfTradeData()
        local trade_cfg = GameCfg.TransactionConfig[1]
        if trade_cfg and trade_cfg.order_num and trade_cfg.account_market then
            player_trade_data.simple_info.box_capacity = trade_cfg.order_num
            player_trade_data.simple_info.can_onsale_cnt = trade_cfg.account_market
            player_trade_data.simple_info.update_ts = moon.time()
        end
        scripts.UserModel.SetTradeData(player_trade_data)
    end
end

function Trade.Start()
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return
    end

    Trade.CheckData()
    if not TradeDef.GM_UID[context.uid] then
        Trade.DealOfflineTradeLogSale()
        Trade.DealOfflineTradeTakeDown()
    end
    Trade.CheckGmRecycleReturn()  -- GM低价回收补偿: 待返还道具通过邮件寄回

    Trade.SaveTradeInfoNow()
end

-- GM回收补偿: 查询玩家(卖家)名下gm_return_sign=1(待返还)的回收成交日志, 聚合道具发返还邮件
-- 标记由Trademgr.GmSetRecycleReturnFlag设置(配置错误导致GM低价回收玩家商品的场景)
-- 邮件发送失败不置已返还, 下次登录自动重试; 返还口径同下架返还(config_id+数量, 不含词条)
function Trade.CheckGmRecycleReturn()
    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.unsell_email then
        moon.error(string.format("CheckGmRecycleReturn trade_cfg not found = %s", trade_cfg))
        return
    end

    local logs = Database.gettradelog_recycle_need_deal(context.addr_db_user, context.uid)
    if not logs then
        return
    end

    -- 聚合待返还道具
    local attach_items_simple = {}
    for _, log in pairs(logs) do
        if log.log_id and log.config_id and log.deal_num and log.deal_num > 0 then
            local item_simple = attach_items_simple[log.config_id]
            if not item_simple then
                item_simple = ItemDef.newItemSimple()
                item_simple.config_id = log.config_id
                attach_items_simple[log.config_id] = item_simple
            end
            item_simple.item_count = item_simple.item_count + log.deal_num
        end
    end

    local log_ids = {}
    for _, log in pairs(logs) do
        if log.log_id then
            table.insert(log_ids, log.log_id)
        end
    end

    -- 使用下架邮件返还道具
    local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.unsell_email, attach_items_simple, {}, {})
    if not mail_ret then
        moon.error(string.format("CheckGmRecycleReturn mail_ret false uid=%d attach:\n%s",
            context.uid, json.pretty_encode(attach_items_simple)))
        return
    end

    Database.updatetradelog_recycle_sign(context.addr_db_user, log_ids, 1, 2)
    moon.info("CheckGmRecycleReturn", "uid", context.uid, "returned_count", #log_ids)
end

function Trade.CheckData()
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return false
    end

    -- 登录对账: mgr内存为权威在售校验, 不再盲信Redis缓存(Redis的HDEL是fire-and-forget,
    -- 丢失会产生state=1的过期孤儿快照, 曾导致已售出/下架商品一直挂在玩家"我的上架"里)
    -- 成功: 以mgr返回的存活商品重建trade_ids/product_list, 残留(售出/下架/到期孤儿)
    --       从玩家列表移除+清掉Redis孤儿field(自愈)
    -- 失败(mgr重启窗口/网络异常): 保留旧列表不动, 等下次登录再对账
    -- 已知缺口(有意取舍): mgr有而玩家列表无的商品(上架RPC成功但game侧未记录)不会被补录,
    --       如出现"商品在售但玩家看不到"的反馈, 需升级为mgr侧seller_uid反向索引方案
    if player_trade_data.simple_info.trade_ids and table.size(player_trade_data.simple_info.trade_ids) > 0 then
        local ok, res = pcall(clusterd.call, 3999, "trademgr", "Trademgr.GetOnSaleProductsByIds",
            player_trade_data.simple_info.trade_ids)
        if ok and type(res) == "table" then
            local onsale_map = {}
            local new_trade_ids = {}
            for _, product_data in pairs(res) do
                onsale_map[product_data.trade_id] = true
                player_trade_data.product_list[product_data.trade_id] = product_data
                table.insert(new_trade_ids, product_data.trade_id)
            end
            local del_product_ids = {}
            for _, old_trade_id in ipairs(player_trade_data.simple_info.trade_ids) do
                if not onsale_map[old_trade_id] then
                    table.insert(del_product_ids, old_trade_id)
                end
            end
            for _, trade_id in ipairs(del_product_ids) do
                player_trade_data.product_list[trade_id] = nil
            end
            player_trade_data.simple_info.trade_ids = new_trade_ids
            if #del_product_ids > 0 then
                moon.info("CheckData clean stale trade_ids", "uid", context.uid, "count", #del_product_ids)
                Database.RedisDelProductData(context.addr_db_redis, del_product_ids)
            end
        else
            moon.warn("CheckData GetUserOnSaleProducts failed, keep old trade_ids uid=", context.uid)
        end
    end

    local trade_logs = Database.loadplayertradelog(context.addr_db_user, context.uid)
    if not trade_logs then
        return false
    end
    player_trade_data.log_list = trade_logs

    return true
end

function Trade.SaveTradeInfoNow()
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return false
    end

    local success = Database.savetradeinfo(context.addr_db_user, context.uid, player_trade_data.simple_info)
    scripts.UserModel.RemoveDirtyModule("Trade")
    return success
end

function Trade.TimingSave()
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return false
    end

    local success = Database.savetradeinfo(context.addr_db_user, context.uid, player_trade_data.simple_info)
    return success
end

function Trade.LoadTradeInfo()
    local trade_info, db_err = Database.loadtradeinfo(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return trade_info
end

function Trade.SearchTradeRecordWitchConditions(condition1, condition2, condition3, condition4, condition5, sort_type,
                                                start_idx)
    if not TradeDef.SortDescribe[sort_type] then
        return ErrorCode.SearchProductTypeErr
    end

    local trade_records = Database.gettraderecordswithconditions(context.addr_db_user, condition1, condition2,
        condition3, condition4, condition5, TradeDef.SortDescribe[sort_type], start_idx, MAX_SEARCH_IDS_COUNT)
    if not trade_records then
        return ErrorCode.SearchProductFailed
    end
    if table.size(trade_records) == 0 then
        return ErrorCode.SearchProductNone
    end

    return ErrorCode.None, trade_records
end

function Trade.SearchTradeRecordOnSale(condition1, condition2, condition3, condition4, condition5, sort_type, start_idx)
    if not TradeDef.SortDescribe[sort_type] then
        return ErrorCode.SearchProductTypeErr
    end

    local trade_records = Database.gettraderecordsonsale(context.addr_db_user, condition1, condition2,
        condition3, condition4, condition5, TradeDef.SortDescribe[sort_type], start_idx, MAX_SEARCH_IDS_COUNT)
    if not trade_records then
        return ErrorCode.SearchProductFailed
    end
    if table.size(trade_records) == 0 then
        return ErrorCode.SearchProductNone
    end

    return ErrorCode.None, trade_records
end

function Trade.SearchTradeRecordWithIds(ids, sort_type, start_idx)
    if not TradeDef.SortDescribe[sort_type] then
        return ErrorCode.SearchProductTypeErr
    end
    if start_idx < 0 then
        return ErrorCode.SearchProductStartErr
    end

    local trade_records = Database.gettraderecordwithids(context.addr_db_user, ids, TradeDef.SortDescribe[sort_type])
    if not trade_records then
        return ErrorCode.SearchProductFailed
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Trade.SearchTradeRecordWithIds", "sort_type", sort_type,
            "start_idx", start_idx, "count", type(trade_records) == "table" and #trade_records or 0)
    end
    if table.size(trade_records) == 0 then
        return ErrorCode.SearchProductNone
    end

    return ErrorCode.None, trade_records
end

function Trade.OnTradeTakeDownMail(trade_product, now_state, positive)
    -- 身份闸门: 寄回邮件只发给卖家本人, 防错投
    if not trade_product or trade_product.seller_uid ~= context.uid then
        return
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.unsell_email or not trade_cfg.expire_email then
        moon.error(string.format("OnTradeTakeDownMail trade_cfg not found = %s", trade_product))
        return
    end

    if TradeDef.GM_UID[context.uid] then
        -- GM不用处理下架
        return
    end

    local ret = Database.updatetradeproduct(context.addr_db_user, trade_product.trade_id,
        { state = now_state }, { state = TradeDef.StateType.TAKE_DOWNED }, true)
    if ret ~= 1 then
        moon.error(string.format("OnTradeTakeDownMail err = %s", json.pretty_encode(trade_product)))
        return
    end

    -- 发送邮件
    local item_simple_data = ItemDef.newItemSimple()
    item_simple_data.config_id = trade_product.config_id
    item_simple_data.item_count = trade_product.trade_data.now_num
    local attach_items_simple = {}
    attach_items_simple[trade_product.config_id] = item_simple_data
    
    if positive then
        -- 主动下架
        local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.unsell_email, attach_items_simple, {}, {})
        if not mail_ret then
            moon.error(string.format("OnTradeTakeDownMail mail_ret false trade_product = %s",
                json.pretty_encode(trade_product)))
            return
        end
    else
        -- 过期下架
        local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.expire_email, attach_items_simple, {}, {})
        if not mail_ret then
            moon.error(string.format("OnTradeTakeDownMail mail_ret false trade_product = %s",
                json.pretty_encode(trade_product)))
            return
        end
    end

    -- 清理玩家内存中的在售列表与槽位占用（在线过期下架）
    local player_trade_data = scripts.UserModel.GetTradeData()
    if player_trade_data and player_trade_data.product_list[trade_product.trade_id] then
        player_trade_data.product_list[trade_product.trade_id] = nil
        for idx, trade_id in ipairs(player_trade_data.simple_info.trade_ids) do
            if trade_id == trade_product.trade_id then
                table.remove(player_trade_data.simple_info.trade_ids, idx)
                break
            end
        end
        scripts.UserModel.AddDirtyModule("Trade")
    end
end

function Trade.OnTradeLogSaleMail(trade_log, need_save)
    -- 身份闸门: 卖家收钱邮件只发给卖家本人, 防错投
    if not trade_log or trade_log.seller_uid ~= context.uid then
        return
    end

    if trade_log.send_mail ~= 0 then
        moon.error(string.format("OnTradeLogSaleMail trade_log.send_mail not 0 trade_log = %s",
            json.pretty_encode(trade_log)))
        return
    end

    if TradeDef.GM_UID[trade_log.seller_uid] then
        -- GM不用发送邮件
        return
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.sell_email or not trade_cfg.order_currency then
        moon.error("OnTradeLogSaleMail trade_cfg.sell_email or trade_cfg.order_currency not found = %s")
        return
    end
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        moon.error("OnTradeLogSaleMail not found player_trade_data")
        return
    end

    local add_coins = {}
    add_coins[trade_cfg.order_currency] = {
        coin_id = trade_cfg.order_currency,
        coin_count = trade_log.deal_price * trade_log.deal_num - trade_log.trade_tax,
    }
    -- 发送邮件
    local content_params = {}
    table.insert(content_params, tostring(trade_log.config_id))
    table.insert(content_params, tostring(trade_log.deal_num))
    table.insert(content_params, tostring(trade_log.deal_price))
    local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.sell_email, {}, {}, add_coins, content_params)
    if not mail_ret then
        moon.error(string.format("OnTradeLogSaleMail mail_ret false trade_log = %s", json.pretty_encode(trade_log)))
        return
    end
    trade_log.send_mail = 1
    -- 通知Trademgr更改邮件发送记录
    clusterd.send(3999, "trademgr", "Trademgr.UserDealTradeLog", trade_log.log_id)

    -- 修改player_trade_data
    if need_save then
        if player_trade_data.product_list[trade_log.trade_id] then
            if not player_trade_data.product_list[trade_log.trade_id].trade_data then
                moon.error(string.format("OnTradeLogSaleMail trade_log.trade_id not found trade_log = %s",
                    json.pretty_encode(trade_log)))
                moon.error(string.format("OnTradeLogSaleMail trade_log.trade_id not found player_trade_data = %s",
                    json.pretty_encode(player_trade_data)))
                return
            end
            local now_num = player_trade_data.product_list[trade_log.trade_id].trade_data.now_num
            if now_num - trade_log.deal_num <= 0 then
                player_trade_data.product_list[trade_log.trade_id] = nil
                for idx, trade_id in pairs(player_trade_data.simple_info.trade_ids) do
                    if trade_id == trade_log.trade_id then
                        table.remove(player_trade_data.simple_info.trade_ids, idx)
                        break
                    end
                end
            else
                player_trade_data.product_list[trade_log.trade_id].trade_data.now_num = now_num - trade_log.deal_num
            end
        end
        table.insert(player_trade_data.log_list, trade_log)
        if table.size(player_trade_data.log_list) > TRADE_LOG_MAX_COUNT then
            table.remove(player_trade_data.log_list, 1)
        end
        -- Trade.SaveTradeInfoNow()
        scripts.UserModel.AddDirtyModule("Trade")
    end
end

function Trade.OnTradeLogListSaleMail(trade_log_list, need_save)
    if TradeDef.GM_UID[context.uid] then
        -- GM不用发送邮件
        return
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.sell_email or not trade_cfg.order_currency then
        moon.error("OnTradeLogListSaleMail trade_cfg.sell_email or trade_cfg.order_currency not found = %s")
        return
    end
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        moon.error("OnTradeLogListSaleMail not found player_trade_data")
        return
    end

    local now_ts = moon.time()
    if now_ts - context.last_send_sale_mail_ts < 10 then
        moon.error("OnTradeLogListSaleMail last_send_sale_mail_ts < 10, uid=", context.uid)
        return
    end
    context.last_send_sale_mail_ts = now_ts

    local id_price_map = {}
    for _, trade_log in pairs(trade_log_list) do
        if trade_log.send_mail == 0 then
            if id_price_map[trade_log.config_id] == nil then
                id_price_map[trade_log.config_id] = {}
            end
            if id_price_map[trade_log.config_id][trade_log.deal_price] == nil then
                id_price_map[trade_log.config_id][trade_log.deal_price] = {}
            end
            id_price_map[trade_log.config_id][trade_log.deal_price][trade_log.log_id] = trade_log
        end
    end

    -- 防御性处理:deal_num/deal_price/trade_tax 任一为 nil 都会让整个循环崩溃
    -- 这里收集每条 trade_log 缺失的字段并打详细日志,同时把缺失记录也加入 notify 列表,
    -- 这样 Trademgr 会把它们标记为已处理,避免下次再发回来形成死循环
    local function missing_fields(t)
        local missing = {}
        if t.deal_num == nil then table.insert(missing, "deal_num") end
        if t.deal_price == nil then table.insert(missing, "deal_price") end
        if t.trade_tax == nil then table.insert(missing, "trade_tax") end
        return missing
    end

    local total_skip_count = 0
    local total_process_count = 0

    local add_coins = {}
    local content_params = {}
    local notify_log_ids = {}
    local total_deal_num = 0
    local total_deal_price = 0
    for config_id, price_map in pairs(id_price_map) do
        for price, trade_logs in pairs(price_map) do
            local skip_log_ids = {}
            local per_deal_num = 0
            local per_deal_price = 0
            local per_content_param = {
                itemId = config_id,
                num = 0,
                price = price,
            }

            for log_id, trade_log in pairs(trade_logs) do
                local missing = missing_fields(trade_log)
                if #missing > 0 then
                    -- 字段缺失,记录并跳过，同时加入 notify 列表标记已处理，避免下次登录死循环卡死正常收款
                    table.insert(skip_log_ids, log_id)
                    table.insert(notify_log_ids, log_id)
                    total_skip_count = total_skip_count + 1
                    moon.warn(string.format(
                        "OnTradeLogListSaleMail skip trade_log due to missing fields: " ..
                        "uid=%d, log_id=%d, config_id=%d, deal_price=%d, missing=[%s], trade_log=%s",
                        context.uid, log_id, trade_log.config_id, price, table.concat(missing, ","),
                        json.pretty_encode(trade_log)))
                else
                    per_deal_num = per_deal_num + trade_log.deal_num
                    per_deal_price = per_deal_price + trade_log.deal_price * trade_log.deal_num
                    per_deal_price = per_deal_price - trade_log.trade_tax
                    total_process_count = total_process_count + 1
                    table.insert(notify_log_ids, log_id)
                end
            end

            -- 该 config_id 处理完成,打一条汇总(便于核对账目)
            if #skip_log_ids > 0 then
                moon.warn(string.format(
                    "OnTradeLogListSaleMail config_id=%s summary: skip=%d, skip_log_ids=[%s]",
                    tostring(config_id), #skip_log_ids,
                    table.concat(skip_log_ids, ",")))
            end

            if per_deal_num > 0 then
                per_content_param.num = per_deal_num
                per_content_param.price = per_deal_price
                local per_content_param_str = json.encode(per_content_param)
                table.insert(content_params, per_content_param_str)

                total_deal_num = total_deal_num + per_deal_num
                total_deal_price = total_deal_price + per_deal_price
            end
        end
    end

    if #content_params > 0 or total_deal_price > 0 then
        add_coins[trade_cfg.order_currency] = {
            coin_id = trade_cfg.order_currency,
            coin_count = total_deal_price,
        }
        local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.sell_email, {}, {}, add_coins, content_params)
        if not mail_ret then
            moon.error(string.format("OnTradeLogListSaleMail mail_ret false id_price_map = %s",
                json.pretty_encode(id_price_map)))
            return
        end

        -- 交易行收益金额(批量汇总的净收益,邮件发送成功后计)
        if total_deal_price > 0 then
            scripts.Mission.TriggerCondition(MissionDef.EConditionIds.TRADE_HOUSE_EARN, {}, total_deal_price)
        end
    end

    -- 通知Trademgr更改邮件发送记录
    if #notify_log_ids > 0 then
        clusterd.send(3999, "trademgr", "Trademgr.UserDealTradeLogList", notify_log_ids)
    end

    if need_save then
        for _, trade_log in pairs(trade_log_list) do
            if player_trade_data.product_list[trade_log.trade_id] then
                if not player_trade_data.product_list[trade_log.trade_id].trade_data then
                    moon.error(string.format(
                        "OnTradeLogListSaleMail trade_log.trade_id not found trade_log = %s",
                        json.pretty_encode(trade_log)))
                    moon.error(string.format(
                        "OnTradeLogListSaleMail trade_log.trade_id not found player_trade_data = %s",
                        json.pretty_encode(player_trade_data)))
                    return
                end
                local now_num = player_trade_data.product_list[trade_log.trade_id].trade_data.now_num
                if trade_log.deal_num ~= nil then
                    if now_num - trade_log.deal_num <= 0 then
                        player_trade_data.product_list[trade_log.trade_id] = nil
                        for idx, trade_id in pairs(player_trade_data.simple_info.trade_ids) do
                            if trade_id == trade_log.trade_id then
                                table.remove(player_trade_data.simple_info.trade_ids, idx)
                                break
                            end
                        end
                    else
                        player_trade_data.product_list[trade_log.trade_id].trade_data.now_num = now_num -
                            trade_log.deal_num
                    end
                end
            end
            table.insert(player_trade_data.log_list, trade_log)
            if table.size(player_trade_data.log_list) > TRADE_LOG_MAX_COUNT then
                table.remove(player_trade_data.log_list, 1)
            end
        end

        -- Trade.SaveTradeInfoNow()
        scripts.UserModel.AddDirtyModule("Trade")
    end
end

function Trade.OnTradeAddLog(trade_log)
    -- 身份闸门: 买家日志只写给买家本人, 防错投
    if not trade_log or trade_log.buyer_uid ~= context.uid then
        return
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return
    end

    -- 修改player_trade_data
    table.insert(player_trade_data.log_list, trade_log)
    if table.size(player_trade_data.log_list) > TRADE_LOG_MAX_COUNT then
        table.remove(player_trade_data.log_list, 1)
    end
    -- Trade.SaveTradeInfoNow()
    scripts.UserModel.AddDirtyModule("Trade")
end

function Trade.DealOfflineTradeLogSale()
    local trade_logs = Database.gettradelognomail(context.addr_db_user, context.uid)
    if not trade_logs or table.size(trade_logs) == 0 then
        return
    end

    clusterd.send(3999, "trademgr", "Trademgr.NotifyAlreadySendSaleMail", context.uid)
    -- for _, trade_log in pairs(trade_logs) do
    --     moon.warn(string.format("DealOfflineTradeLogSale trade_log = %s", json.pretty_encode(trade_log)))
    --     Trade.OnTradeLogSaleMail(trade_log, false)
    -- end
    Trade.OnTradeLogListSaleMail(trade_logs, false)
end

function Trade.OnNotifySaleMail()
    local trade_logs = Database.gettradelognomail(context.addr_db_user, context.uid)
    if not trade_logs or table.size(trade_logs) == 0 then
        return
    end

    Trade.OnTradeLogListSaleMail(trade_logs, true)
end

function Trade.DealOfflineTradeTakeDown()
    local where_data = {
        seller_uid = context.uid,
        state = TradeDef.StateType.TAKE_DOWNING,
    }
    local trade_products = Database.gettradeproduct(context.addr_db_user, where_data, MAX_SEARCH_IDS_COUNT)
    if not trade_products then
        return
    end
    if table.size(trade_products) == 0 then
        return
    end

    for _, trade_product in pairs(trade_products) do
        moon.warn(string.format("DealOfflineTradeTakeDown trade_product = %s", json.pretty_encode(trade_product)))
        Trade.OnTradeTakeDownMail(trade_product, TradeDef.StateType.TAKE_DOWNING, false)
    end
end

function Trade.CheckOnSaleCnt(player_trade_data)
    local now_ts = moon.time()
    local trade_cfg = GameCfg.TransactionConfig[1]
    if trade_cfg and trade_cfg.account_market and trade_cfg.refresh_time then
        if not datetime.is_same_day(player_trade_data.simple_info.update_ts, now_ts - trade_cfg.refresh_time) then
            local onsale_buff_cnt = 0
            if scripts.AweItem and scripts.AweItem.GetOnSaleCntBuff then
                onsale_buff_cnt = scripts.AweItem.GetOnSaleCntBuff()
            end
            player_trade_data.simple_info.can_onsale_cnt = trade_cfg.account_market + onsale_buff_cnt
            player_trade_data.simple_info.update_ts = moon.time()
            -- Trade.SaveTradeInfoNow()
            scripts.UserModel.AddDirtyModule("Trade")
        end
    end

    -- 基线单向校准: 配置上调 order_num 后, 老玩家的容量快照低于新基线时自动抬升.
    -- 只增不减(<判断), 不会覆盖镇山之宝等渠道加出的容量; 上架校验读玩家 box_capacity,
    -- 不校准的话改配置只对新号生效, 老玩家永远是初始化时的快照值
    if trade_cfg and trade_cfg.order_num
        and player_trade_data.simple_info.box_capacity < trade_cfg.order_num then
        player_trade_data.simple_info.box_capacity = trade_cfg.order_num
        scripts.UserModel.AddDirtyModule("Trade")
    end
end

function Trade.AddCapacity(add_num)
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return
    end
    player_trade_data.simple_info.box_capacity = player_trade_data.simple_info.box_capacity + add_num
    scripts.UserModel.AddDirtyModule("Trade")
end

function Trade.AddOnSaleCnt(add_num)
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return
    end
    player_trade_data.simple_info.can_onsale_cnt = player_trade_data.simple_info.can_onsale_cnt + add_num
    scripts.UserModel.AddDirtyModule("Trade")
end

function Trade.PBGetTradeInfoReqCmd(req)
    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode["PBGetTradeInfoRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid, now_sys_ts = moon.time() },
            req.msg_context.stub_id)
    end
    Trade.CheckOnSaleCnt(player_trade_data)

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        self_trade_info = player_trade_data,
        now_sys_ts = moon.time(),
    }
    return context.S2C(context.net_id, CmdCode["PBGetTradeInfoRspCmd"], rsp, req.msg_context.stub_id)
end

function Trade.PBTradeSaleReqCmd(req)
    -- 参数验证
    if not req.msg.config_id
        or not req.msg.pos
        or not req.msg.sale_num
        or req.msg.sale_num <= 0
        or req.msg.sale_num > MAX_TRADE_NUM
        or not req.msg.single_price
        or req.msg.single_price <= 0
        or req.msg.single_price > MAX_TRADE_PRICE
        or not req.msg.sale_ts then
        return context.S2C(context.net_id, CmdCode.PBTradeSaleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_trade_ts and user_attr.ban_trade_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBTradeSaleRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode.PBTradeSaleRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    Trade.CheckOnSaleCnt(player_trade_data)

    local is_gm = false
    if TradeDef.GM_UID[context.uid] then
        is_gm = true
    end

    local item_conf = GameCfg.Item[req.msg.config_id]
    if not item_conf then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.ConfigError, error = "物品配置不存在", uid = context.uid }, req.msg_context.stub_id)
    end
    if not item_conf.could_sell or item_conf.could_sell ~= 1 then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.TradeItemNotAllowed, error = "物品不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg
        or not trade_cfg.service_charge_type
        -- or not trade_cfg.order_percentage
        or not trade_cfg.order_time
        or not trade_cfg.order_time[req.msg.sale_ts] then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.ConfigError, error = "交易上架费用配置不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    if table.size(player_trade_data.simple_info.trade_ids) + 1 > player_trade_data.simple_info.box_capacity
        and not is_gm then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.TradeCapacityNotEnough, error = "交易容量不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if player_trade_data.simple_info.can_onsale_cnt <= 0
        and not is_gm then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    end

    local errcode, item_data = scripts.Bag.GetOneItemData(BagDef.BagType.Cangku, req.msg.pos)
    if errcode ~= ErrorCode.None
        or not item_data
        or item_data.common_info.config_id ~= req.msg.config_id then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.ItemNotExist, error = "物品不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    if item_data.common_info.item_count < req.msg.sale_num
        and not is_gm then
        moon.error(string.format("Trade.PBTradeSaleRspCmd item_data:%s", json.pretty_encode(item_data)))
        moon.error(string.format("Trade.PBTradeSaleRspCmd req.msg:%s", json.pretty_encode(req.msg)))
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.ItemNotEnough, error = "物品数量不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if item_data.common_info.trade_cnt == 0
        and not is_gm then
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    end

    local bag_change_log = {}
    local trade_cost_items = {}
    trade_cost_items[req.msg.pos] = {
        config_id = item_data.common_info.config_id,
        uniqid = 0,
        item_count = -req.msg.sale_num,
    }
    -- 扣除上架费用
    local trade_cost_coins = {}
    trade_cost_coins[trade_cfg.service_charge_type] = {
        coin_id = trade_cfg.service_charge_type,
        coin_count = 0,
    }
    -- 向上取整trade_rate_coin_count
    local trade_rate = trade_cfg.order_time[req.msg.sale_ts]
    local trade_rate_coin_count = math.ceil((trade_rate * req.msg.sale_num * req.msg.single_price) / 10000)
    trade_cost_coins[trade_cfg.service_charge_type].coin_count = -trade_rate_coin_count
    -- local trade_rate_coin_count = math.ceil((trade_cfg.order_percentage * req.msg.sale_num * req.msg.single_price) /
    --     10000)
    -- trade_cost_coins[trade_cfg.service_charge_type].coin_count = trade_cost_coins[trade_cfg.service_charge_type]
    --     .coin_count - trade_rate_coin_count
    
    local err_code = ErrorCode.None
    if not is_gm then
        err_code = scripts.Bag.CheckItemsEnoughPos(BagDef.BagType.Cangku, trade_cost_items)
        if err_code ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
                { code = err_code, error = "物品数量不足", uid = context.uid }, req.msg_context.stub_id)
        end
        err_code = scripts.Bag.CheckCoinsEnough(trade_cost_coins)
        if err_code ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
                { code = err_code, error = "上架费用不足", uid = context.uid }, req.msg_context.stub_id)
        end

        err_code = scripts.Bag.DelItemsPos(BagDef.BagType.Cangku, trade_cost_items, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
                { code = err_code, error = "物品数量不足", uid = context.uid }, req.msg_context.stub_id)
        end
        err_code = scripts.Bag.DealCoins(trade_cost_coins, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
                { code = err_code, error = "上架费用不足", uid = context.uid }, req.msg_context.stub_id)
        end
    end

    -- item_data.common_info.item_count = req.msg.sale_num
    local product_data = TradeDef.newTradeProductBaseData()
    product_data.trade_id = 1
    product_data.seller_uid = context.uid
    product_data.config_id = item_data.common_info.config_id
    product_data.total_num = req.msg.sale_num
    product_data.beg_ts = moon.time()
    product_data.end_ts = moon.time() + req.msg.sale_ts
    product_data.state = TradeDef.StateType.ON_SALE
    product_data.trade_data.single_price = req.msg.single_price
    product_data.trade_data.sale_num = 0
    product_data.trade_data.now_num = req.msg.sale_num

    local sale_data = {
        uid = context.uid,
        product_data = product_data,
        condition1 = 0,
        condition2 = 0,
        condition3 = 0,
        condition4 = 0,
        condition5 = 0,
    }
    if table.size(item_conf.market) >= 1 then
        sale_data.condition1 = item_conf.market[1]
    end
    if table.size(item_conf.market) >= 2 then
        sale_data.condition2 = item_conf.market[2]
    end
    if table.size(item_conf.market) >= 3 then
        sale_data.condition3 = item_conf.market[3]
    end
    if table.size(item_conf.market) >= 4 then
        sale_data.condition4 = item_conf.market[4]
    end
    if table.size(item_conf.market) >= 5 then
        sale_data.condition5 = item_conf.market[5]
    end
    -- 按增量退还预扣货币，避免 RollBackWithChange 覆盖等待 RPC 期间到账的并发货币变更
    -- 若等待期间有并发货币变更已触发落盘/同步，则同步刷新库与客户端（不重记流水/不重复触发获得任务）
    local function refund_locked_coins_sale(coin_id, refund_amount, coin_logs)
        if not coin_id or not refund_amount or refund_amount <= 0 then
            return ErrorCode.None
        end
        local old_coin_snap = coin_logs and coin_logs[coin_id]
        local old_count = old_coin_snap and old_coin_snap.coin_count or nil
        local refund_coins = {
            [coin_id] = {
                coin_id = coin_id,
                coin_count = refund_amount,
            }
        }
        local refund_log = {}
        local err_code = scripts.Bag.DealCoins(refund_coins, refund_log, false)
        if err_code ~= ErrorCode.None then
            moon.error(string.format("Trade.PBTradeSaleReqCmd refund_locked_coins err=%s coin_id=%s amount=%s",
                tostring(err_code), tostring(coin_id), tostring(refund_amount)))
            return err_code
        end
        local coinsdata = scripts.UserModel.GetCoinsData and scripts.UserModel.GetCoinsData()
        local now_coin = coinsdata and coinsdata.coins and coinsdata.coins[coin_id]
        if old_count ~= nil and now_coin and now_coin.coin_count ~= old_count then
            if scripts.Bag.SaveCoinsNow then
                scripts.Bag.SaveCoinsNow()
            end
            context.S2C(context.net_id, CmdCode["PBBagUpdateSyncCmd"], {
                change_reason = ItemDef.ChangeReason.TradeSale,
                update_items = {},
                update_coins = { [coin_id] = now_coin },
            }, 0)
        end
        return ErrorCode.None
    end

    local function rollback_trade_sale_after_yield()
        local coin_logs = bag_change_log[BagDef.BagType.Coins]
        bag_change_log[BagDef.BagType.Coins] = nil
        scripts.Bag.RollBackWithChange(bag_change_log)
        if coin_logs and trade_cost_coins then
            for coin_id, coin in pairs(trade_cost_coins) do
                if coin and coin.coin_count and coin.coin_count < 0 then
                    refund_locked_coins_sale(coin_id, -coin.coin_count, coin_logs)
                end
            end
        end
    end

    local res, err = clusterd.call(3999, "trademgr", "Trademgr.AddTradeProduct", sale_data)
    if err then
        moon.error("Trade.PBTradeSaleReqCmd Trademgr.AddTradeProduct err:%s", err)
        if not is_gm then
            rollback_trade_sale_after_yield()
        end
        return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
            { code = ErrorCode.SaleProductErr, error = "寄售商品出错", uid = context.uid }, req.msg_context.stub_id)
    else
        if res <= 0 then
            if not is_gm then
                rollback_trade_sale_after_yield()
            end
            return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
                { code = ErrorCode.SaleProductErr, error = "寄售商品出错", uid = context.uid }, req.msg_context.stub_id)
        end

        product_data.trade_id = res
        player_trade_data.product_list[product_data.trade_id] = product_data
        player_trade_data.simple_info.can_onsale_cnt = player_trade_data.simple_info.can_onsale_cnt - 1
        table.insert(player_trade_data.simple_info.trade_ids, product_data.trade_id)
    end

    if not is_gm then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.TradeSale)
    end
    Trade.SaveTradeInfoNow()

    -- 交易行上架数量
    scripts.Mission.TriggerCondition(MissionDef.EConditionIds.TRADE_HOUSE_SHELF_CNT, {}, 1)

    return context.S2C(context.net_id, CmdCode["PBTradeSaleRspCmd"],
        { code = ErrorCode.None, error = "寄售商品成功", uid = context.uid, trade_id = product_data.trade_id },
        req.msg_context.stub_id)
end

function Trade.PBSearchTradeProductReqCmd(req)
    -- 参数验证
    if not req.msg.sort_type
        or not req.msg.start_idx
        or req.msg.start_idx < 0 then
        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode["PBSearchTradeProductRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if req.msg.config_ids and table.size(req.msg.config_ids) > 0 then
        local trade_cfg = GameCfg.TransactionConfig[1]
        local max_search_num = MAX_SEARCH_CONFIG_IDS_COUNT
        if trade_cfg and trade_cfg.collection_num and trade_cfg.collection_num > max_search_num then
            max_search_num = trade_cfg.collection_num
        end
        if table.size(req.msg.config_ids) > max_search_num then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
                code = ErrorCode.SearchIdsOverflow,
                error = "搜索商品数量超过最大数量",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, trade_records = Trade.SearchTradeRecordWithIds(req.msg.config_ids, req.msg.sort_type,
            req.msg.start_idx)
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = trade_records,
        }, req.msg_context.stub_id)
    else
        if not req.msg.condition1 and not req.msg.condition2 and not req.msg.condition3
            and not req.msg.condition4 and not req.msg.condition5 then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
                code = ErrorCode.SearchParamsInvalid,
                error = "无效请求参数",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, trade_records = Trade.SearchTradeRecordWitchConditions(req.msg.condition1, req.msg.condition2,
            req.msg.condition3, req.msg.condition4, req.msg.condition5, req.msg.sort_type, req.msg.start_idx)
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end


        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = trade_records,
        }, req.msg_context.stub_id)
    end
end

function Trade.PBGetSingleTradeRecordReqCmd(req)
    -- 参数验证
    if not req.msg.config_id then
        return context.S2C(context.net_id, CmdCode.PBGetSingleTradeRecordRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "trademgr", "Trademgr.GetTradeRecordInfo", req.msg.config_id)
    if err then
        moon.error(string.format("Trade.PBGetSingleTradeRecordReqCmd Trademgr.GetTradeRecordInfo err:%s", err))
        return context.S2C(context.net_id, CmdCode.PBGetSingleTradeRecordRspCmd, {
            code = ErrorCode.SearchProductFailed,
            error = "搜索商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    if not res then
        return context.S2C(context.net_id, CmdCode.PBGetSingleTradeRecordRspCmd, {
            code = ErrorCode.SearchProductFailed,
            error = "搜索商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    -- local record = {
    --     trade_sim_data = TradeDef.newTradeSearchSimpleData(),
    --     price_to_num = {},
    -- }
    -- record.trade_sim_data.config_id = res.trade_config_id
    -- record.trade_sim_data.min_price = res.min_price
    -- record.trade_sim_data.last_deal_price = res.last_deal_price
    -- record.trade_sim_data.yes_average_price = res.yes_average_price
    -- record.trade_sim_data.min_price_num = res.min_price_num
    -- if res.price_to_num and table.size(res.price_to_num) > 0 then
    --     for price, price_num_data in pairs(res.price_to_num) do
    --         local price_and_num = {
    --             price = price,
    --             now_num = price_num_data.now_num,
    --         }
    --         record.price_to_num[price] = price_and_num
    --     end
    -- end

    return context.S2C(context.net_id, CmdCode.PBGetSingleTradeRecordRspCmd, {
        code = ErrorCode.None,
        error = "搜索商品成功",
        uid = context.uid,
        trade_record = res,
    }, req.msg_context.stub_id)
end

function Trade.PBTradeBuyReqCmd(req)
    -- 参数验证
    if not req.msg.config_id
        or not req.msg.buy_num
        or req.msg.buy_num <= 0
        or req.msg.buy_num > MAX_TRADE_NUM
        or not req.msg.buy_max_price
        or req.msg.buy_max_price <= 0
        or req.msg.buy_max_price > MAX_TRADE_PRICE then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_trade_ts and user_attr.ban_trade_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.shipments_email then
        moon.error("PBTradeBuyReqCmd trade_cfg.shipments_email not found")
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = ErrorCode.MailConfigError,
            error = "邮件参数错误",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if not trade_cfg.order_currency then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    -- 校验玩家身上货币是否足够
    local coin_count = scripts.Bag.GetCoinCount(trade_cfg.order_currency)
    if coin_count <= 0 then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    local lock_coin_count = math.min(coin_count, req.msg.buy_num * req.msg.buy_max_price)

    local cost_coins = {}
    cost_coins[trade_cfg.order_currency] = {
        coin_id = trade_cfg.order_currency,
        coin_count = -lock_coin_count,
    }
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    local bag_change_logs = {}
    err_code_coins = scripts.Bag.DealCoins(cost_coins, bag_change_logs)
    if err_code_coins ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_logs)
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    -- 按增量退还预扣货币，避免 RollBackWithChange 覆盖等待 RPC 期间到账的并发货币变更
    local function refund_locked_coins_buy(coin_id, refund_amount)
        if not coin_id or not refund_amount or refund_amount <= 0 then
            return ErrorCode.None
        end
        local old_coin_snap = bag_change_logs[BagDef.BagType.Coins]
            and bag_change_logs[BagDef.BagType.Coins][coin_id]
        local old_count = old_coin_snap and old_coin_snap.coin_count or nil
        local refund_coins = {
            [coin_id] = {
                coin_id = coin_id,
                coin_count = refund_amount,
            }
        }
        local refund_log = {}
        local err_code = scripts.Bag.DealCoins(refund_coins, refund_log, false)
        if err_code ~= ErrorCode.None then
            moon.error(string.format("Trade.PBTradeBuyReqCmd refund_locked_coins err=%s coin_id=%s amount=%s",
                tostring(err_code), tostring(coin_id), tostring(refund_amount)))
            return err_code
        end
        local coinsdata = scripts.UserModel.GetCoinsData and scripts.UserModel.GetCoinsData()
        local now_coin = coinsdata and coinsdata.coins and coinsdata.coins[coin_id]
        if old_count ~= nil and now_coin and now_coin.coin_count ~= old_count then
            if scripts.Bag.SaveCoinsNow then
                scripts.Bag.SaveCoinsNow()
            end
            context.S2C(context.net_id, CmdCode["PBBagUpdateSyncCmd"], {
                change_reason = ItemDef.ChangeReason.TradeBuy,
                update_items = {},
                update_coins = { [coin_id] = now_coin },
            }, 0)
        end
        return ErrorCode.None
    end

    local function rollback_buy_delivery_fail(spent_coin)
        local coin_logs = bag_change_logs[BagDef.BagType.Coins]
        bag_change_logs[BagDef.BagType.Coins] = nil
        scripts.Bag.RollBackWithChange(bag_change_logs)
        bag_change_logs[BagDef.BagType.Coins] = coin_logs
        if spent_coin and spent_coin > 0 then
            refund_locked_coins_buy(trade_cfg.order_currency, spent_coin)
        end
    end

    local res, err = clusterd.call(3999, "trademgr", "Trademgr.BuyTradeProduct", context.uid, req.msg.config_id,
        req.msg.buy_num, req.msg.buy_max_price, lock_coin_count)
    if err or not res then
        moon.error(string.format("Trade.PBTradeBuyReqCmd Trademgr.BuyTradeProduct err:%s", err))
        refund_locked_coins_buy(trade_cfg.order_currency, lock_coin_count)
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = ErrorCode.TradeBuyError,
            error = "购买商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    if res.code ~= ErrorCode.None then
        if moon.DEBUG and moon.DEBUG() then
            moon.debug("Trade.PBTradeBuyReqCmd failed", "config_id", req.msg.config_id, "code", res.code)
        end
        refund_locked_coins_buy(trade_cfg.order_currency, lock_coin_count)
        return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
            code = res.code,
            error = "购买商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local remain_refunded = 0
    if res.data.remain_coin and res.data.remain_coin > 0 then
        -- 按差额退款，避免 RollBackWithChange 覆盖等待期间到账的并发货币变更
        local refund_coins = {}
        refund_coins[trade_cfg.order_currency] = {
            coin_id = trade_cfg.order_currency,
            coin_count = res.data.remain_coin,
        }
        err_code_coins = scripts.Bag.DealCoins(refund_coins, bag_change_logs, false)
        if err_code_coins ~= ErrorCode.None then
            -- 订单已在 trademgr 扣库存落账，禁止 RollBackWithChange 覆盖并发货币
            moon.error(string.format(
                "Trade.PBTradeBuyReqCmd refund DealCoins err=%s uid=%s config_id=%s remain_coin=%s",
                tostring(err_code_coins), tostring(context.uid), tostring(req.msg.config_id),
                tostring(res.data.remain_coin)))
        else
            remain_refunded = res.data.remain_coin
        end
    end
    local actual_spent_coin = math.max(0, lock_coin_count - remain_refunded)

    local is_gm = false
    if TradeDef.GM_UID[context.uid] then
        is_gm = true
    end

    if not is_gm then
        local get_itemid = req.msg.config_id
        if GameCfg.TradeItemBindConfig then
            local bind_cfg = GameCfg.TradeItemBindConfig[get_itemid]
            if bind_cfg and bind_cfg.id_bind and bind_cfg.id_bind > 0 then
                get_itemid = bind_cfg.id_bind
            end
        end

        local add_list = {}
        add_list[get_itemid] = {
            id = get_itemid,
            count = res.data.total_real_buy_num,
            pos = 0,
        }
        local bag_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, add_list, 0)
        if bag_code == ErrorCode.None then
            local stack_items, unstack_items = {}, {}
            local ok = ItemDefine.GetItemDataFromIdCount(add_list, {}, stack_items, unstack_items, cost_coins)
            if not ok then
                rollback_buy_delivery_fail(actual_spent_coin)
                moon.error(string.format("PBTradeBuyReqCmd GetItemDataFromIdCount err (trademgr committed, manual reconcile may be needed):\n%s", json.pretty_encode(add_list)))
                return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
                    code = ErrorCode.ConfigError,
                    error = "配置错误",
                    uid = context.uid,
                }, req.msg_context.stub_id)
            end

            -- 添加道具前先扣除花费
            -- err_code_coins = scripts.Bag.DealCoins(cost_coins, bag_change_logs)
            -- if err_code_coins ~= ErrorCode.None then
            --     moon.error("Trade.PBTradeBuyReqCmd DealCoins err", err_code_coins)
            --     scripts.Bag.RollBackWithChange(bag_change_logs)
            --     return err_code_coins
            -- end

            -- 添加道具
            if table.size(stack_items) + table.size(unstack_items) > 0 then
                bag_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_logs)
                if bag_code ~= ErrorCode.None then
                    rollback_buy_delivery_fail(actual_spent_coin)
                    moon.error(string.format("PBTradeBuyReqCmd AddItems stack_items err (trademgr committed):\n%s",
                        json.pretty_encode(stack_items)))
                    moon.error(string.format("PBTradeBuyReqCmd AddItems unstack_items err:\n%s",
                        json.pretty_encode(unstack_items)))
                    return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
                        code = bag_code,
                        error = "添加道具失败",
                        uid = context.uid,
                    }, req.msg_context.stub_id)
                end
            end

            scripts.Bag.SaveAndLog(bag_change_logs, ItemDef.ChangeReason.TradeBuy)
        else
            -- 计算获得资源发送邮件(同样使用转绑定后的道具id)
            local item_simple_data = ItemDef.newItemSimple()
            item_simple_data.config_id = get_itemid
            item_simple_data.item_count = res.data.total_real_buy_num
            local attach_items_simple = {}
            attach_items_simple[get_itemid] = item_simple_data

            local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.shipments_email, attach_items_simple, {}, {})
            if not mail_ret then
                moon.error("Trade.PBTradeBuyReqCmd RecvImmediateMail err (trademgr committed)")
                rollback_buy_delivery_fail(actual_spent_coin)
                return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, {
                    code = ErrorCode.MailConfigError,
                    error = "购买商品邮件出错",
                    uid = context.uid,
                }, req.msg_context.stub_id)
            end

            -- 扣除花费
            -- err_code_coins = scripts.Bag.DealCoins(cost_coins, bag_change_logs)
            -- if err_code_coins ~= ErrorCode.None then
            --     moon.error("Trade.PBTradeBuyReqCmd DealCoins err", err_code_coins)
            --     scripts.Bag.RollBackWithChange(bag_change_logs)
            --     return err_code_coins
            -- end
            scripts.Bag.SaveAndLog(bag_change_logs, ItemDef.ChangeReason.TradeBuy)
        end
    end

    local msg_ret = {
        code = ErrorCode.None,
        error = "购买商品成功",
        uid = context.uid,
        buy_num = res.data.total_real_buy_num,
        buy_total_price = lock_coin_count - res.data.remain_coin,
    }
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Trade.PBTradeBuyReqCmd", "config_id", req.msg.config_id,
            "code", msg_ret.code, "buy_num", msg_ret.buy_num,
            "buy_total_price", msg_ret.buy_total_price)
    end
    return context.S2C(context.net_id, CmdCode.PBTradeBuyRspCmd, msg_ret, req.msg_context.stub_id)
end

function Trade.PBTradeTakeOffProductReqCmd(req)
    -- 参数验证
    if not req.msg.trade_id then
        return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_trade_ts and user_attr.ban_trade_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    if not player_trade_data.product_list[req.msg.trade_id] then
        return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd, {
            code = ErrorCode.TradeProductNotExist,
            error = "商品不存在",
            uid = context.uid,
            trade_id = req.msg.trade_id,
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "trademgr", "Trademgr.TakeOffProduct", context.uid, req.msg.trade_id)
    if err or res ~= ErrorCode.None then
        moon.error(string.format("Trade.PBTradeTakeOffProductReqCmd Trademgr.TakeOffProduct err:%s res:%s",
            tostring(err), tostring(res)))
        if not err and res == ErrorCode.TradeProductNotExist then
            player_trade_data.product_list[req.msg.trade_id] = nil
            for idx, trade_id in ipairs(player_trade_data.simple_info.trade_ids) do
                if trade_id == req.msg.trade_id then
                    table.remove(player_trade_data.simple_info.trade_ids, idx)
                    break
                end
            end
            Trade.SaveTradeInfoNow()
        end
        return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd, {
            code = ErrorCode.TradeTakeOffError,
            error = "下架商品出错",
            uid = context.uid,
            trade_id = req.msg.trade_id,
        }, req.msg_context.stub_id)
    end

    player_trade_data.product_list[req.msg.trade_id] = nil
    for idx, trade_id in ipairs(player_trade_data.simple_info.trade_ids) do
        if trade_id == req.msg.trade_id then
            table.remove(player_trade_data.simple_info.trade_ids, idx)
            break
        end
    end
    Trade.SaveTradeInfoNow()

    return context.S2C(context.net_id, CmdCode.PBTradeTakeOffProductRspCmd, {
        code = res,
        error = "",
        uid = context.uid,
        trade_id = req.msg.trade_id,
    }, req.msg_context.stub_id)
end

function Trade.PBTradeChangeFocusIdReqCmd(req)
    -- 参数验证
    if not req.msg.focus_op
        or not req.msg.focus_id then
        return context.S2C(context.net_id, CmdCode.PBTradeChangeFocusIdRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_trade_ts and user_attr.ban_trade_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBTradeChangeFocusIdRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode.PBTradeChangeFocusIdRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if req.msg.focus_op == 0 then
        player_trade_data.simple_info.focus_id_ts[req.msg.focus_id] = nil
    else
        local max_focus_num = 0
        local trade_cfg = GameCfg.TransactionConfig[1]
        if trade_cfg and trade_cfg.collection_num and trade_cfg.collection_num > max_focus_num then
            max_focus_num = trade_cfg.collection_num
        end
        if table.size(player_trade_data.simple_info.focus_id_ts) >= max_focus_num then
            return context.S2C(context.net_id, CmdCode.PBTradeChangeFocusIdRspCmd, {
                code = ErrorCode.FocusIdOverflow,
                error = "关注商品数量超过最大数量",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end
        player_trade_data.simple_info.focus_id_ts[req.msg.focus_id] = moon.time()
    end
    -- Trade.SaveTradeInfoNow()
    scripts.UserModel.AddDirtyModule("Trade")

    return context.S2C(context.net_id, CmdCode.PBTradeChangeFocusIdRspCmd, {
        code = ErrorCode.None,
        error = "更改关注商品",
        uid = context.uid,
        focus_id_ts = player_trade_data.simple_info.focus_id_ts,
    }, req.msg_context.stub_id)
end

function Trade.PBTradeGetAllYesAveragePriceReqCmd(req)
    -- 参数验证
    if not req.msg.uid then
        return context.S2C(context.net_id, CmdCode.PBTradeGetAllYesAveragePriceRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if not check_avg_price_rate_limit() then
        return context.S2C(context.net_id, CmdCode.PBTradeGetAllYesAveragePriceRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "请求过于频繁，请稍后再试",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local hit, cached_prices = Database.RedisGetTradeYesAvgPriceCache(context.addr_db_redis)
    local id_price_list
    if hit then
        id_price_list = cached_prices
    else
        local start_config_id = 0
        id_price_list = {}
        local db_ok = true
        while true do
            local records = Database.gettraderecordaveragepriceseq(context.addr_db_user, start_config_id, 1000)
            if not records then
                moon.error("Trade.PBTradeGetAllYesAveragePriceReqCmd gettraderecordaveragepriceseq failed",
                    start_config_id, 1000)
                db_ok = false
                break
            end
            local count = table.size(records)
            if count <= 0 then
                break
            end
            for id, price in pairs(records) do
                if id > start_config_id then
                    start_config_id = id
                end
                id_price_list[id] = price
            end

            if count < 1000 then
                break
            end
        end
        if db_ok then
            Database.RedisSetTradeYesAvgPriceCache(context.addr_db_redis, id_price_list)
        end
    end

    return context.S2C(context.net_id, CmdCode.PBTradeGetAllYesAveragePriceRspCmd, {
        code = ErrorCode.None,
        error = "获取所有商品平均价格成功",
        uid = context.uid,
        yes_average_price = id_price_list,
    }, req.msg_context.stub_id)
end

function Trade.PBTradeBuyComplexReqCmd(req)
    -- 参数验证
    if not req.msg.uid
        or not req.msg.buy_prods
        or table.size(req.msg.buy_prods) == 0
        or table.size(req.msg.buy_prods) > 100 then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    for config_id, buy_prod in pairs(req.msg.buy_prods) do
        if not buy_prod.buy_num
            or buy_prod.buy_num <= 0
            or buy_prod.buy_num > MAX_TRADE_NUM
            or not buy_prod.buy_max_price
            or buy_prod.buy_max_price <= 0
            or buy_prod.buy_max_price > MAX_TRADE_PRICE then
            return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
                code = ErrorCode.ParamInvalid,
                error = "无效请求参数",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_trade_ts and user_attr.ban_trade_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local trade_cfg = GameCfg.TransactionConfig[1]
    if not trade_cfg or not trade_cfg.shipments_email then
        moon.error("PBTradeBuyComplexReqCmd trade_cfg.shipments_email not found")
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = ErrorCode.MailConfigError,
            error = "邮件参数错误",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if not trade_cfg.order_currency then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    -- 校验玩家身上货币是否足够
    local lock_coin_count = 0
    for config_id, buy_prod in pairs(req.msg.buy_prods) do
        lock_coin_count = lock_coin_count + buy_prod.buy_num * buy_prod.buy_max_price
    end
    local coin_count = scripts.Bag.GetCoinCount(trade_cfg.order_currency)
    if coin_count < lock_coin_count then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local cost_coins = {}
    cost_coins[trade_cfg.order_currency] = {
        coin_id = trade_cfg.order_currency,
        coin_count = -lock_coin_count,
    }
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    local bag_change_logs = {}
    err_code_coins = scripts.Bag.DealCoins(cost_coins, bag_change_logs)
    if err_code_coins ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_logs)
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    -- 开始购买
    local init_lock_coin_count = lock_coin_count
    -- 按增量退还预扣货币，避免 RollBackWithChange 覆盖等待 RPC 期间到账的并发货币变更
    local function refund_locked_coins_complex(coin_id, refund_amount)
        if not coin_id or not refund_amount or refund_amount <= 0 then
            return ErrorCode.None
        end
        local old_coin_snap = bag_change_logs[BagDef.BagType.Coins]
            and bag_change_logs[BagDef.BagType.Coins][coin_id]
        local old_count = old_coin_snap and old_coin_snap.coin_count or nil
        local refund_coins = {
            [coin_id] = {
                coin_id = coin_id,
                coin_count = refund_amount,
            }
        }
        local refund_log = {}
        local err_code = scripts.Bag.DealCoins(refund_coins, refund_log, false)
        if err_code ~= ErrorCode.None then
            moon.error(string.format("Trade.PBTradeBuyComplexReqCmd refund_locked_coins err=%s coin_id=%s amount=%s",
                tostring(err_code), tostring(coin_id), tostring(refund_amount)))
            return err_code
        end
        local coinsdata = scripts.UserModel.GetCoinsData and scripts.UserModel.GetCoinsData()
        local now_coin = coinsdata and coinsdata.coins and coinsdata.coins[coin_id]
        if old_count ~= nil and now_coin and now_coin.coin_count ~= old_count then
            if scripts.Bag.SaveCoinsNow then
                scripts.Bag.SaveCoinsNow()
            end
            context.S2C(context.net_id, CmdCode["PBBagUpdateSyncCmd"], {
                change_reason = ItemDef.ChangeReason.TradeBuy,
                update_items = {},
                update_coins = { [coin_id] = now_coin },
            }, 0)
        end
        return ErrorCode.None
    end

    local function rollback_complex_delivery_fail(spent_coin)
        local coin_logs = bag_change_logs[BagDef.BagType.Coins]
        bag_change_logs[BagDef.BagType.Coins] = nil
        scripts.Bag.RollBackWithChange(bag_change_logs)
        bag_change_logs[BagDef.BagType.Coins] = coin_logs
        if spent_coin and spent_coin > 0 then
            refund_locked_coins_complex(trade_cfg.order_currency, spent_coin)
        end
    end

    local is_gm = false
    if TradeDef.GM_UID[context.uid] then
        is_gm = true
    end

    local add_list = {}
    local buy_id_num_ret = {} -- 按购买请求的原始道具id记录成交数量, 用于响应
    local mgr_err_code = ErrorCode.None
    for config_id, buy_prod in pairs(req.msg.buy_prods) do
        local res, err = clusterd.call(3999, "trademgr", "Trademgr.BuyTradeProduct", context.uid, config_id,
            buy_prod.buy_num, buy_prod.buy_max_price, lock_coin_count)
        if err or not res then
            if table.size(add_list) == 0 then
                moon.error(string.format("Trade.PBTradeBuyComplexReqCmd Trademgr.BuyTradeProduct err:%s", err))
                refund_locked_coins_complex(trade_cfg.order_currency, init_lock_coin_count)
                return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
                    code = ErrorCode.TradeBuyError,
                    error = "购买商品出错",
                    uid = context.uid,
                }, req.msg_context.stub_id)
            else
                break
            end
        end

        mgr_err_code = res.code
        if mgr_err_code ~= ErrorCode.None then
            break
        end
        if res.data.total_real_buy_num > 0 then
            -- 购买到手转为绑定道具发货(GM豁免), 与PBTradeBuyReqCmd一致
            local get_itemid = config_id
            if not is_gm and GameCfg.TradeItemBindConfig then
                local bind_cfg = GameCfg.TradeItemBindConfig[get_itemid]
                if bind_cfg and bind_cfg.id_bind and bind_cfg.id_bind > 0 then
                    get_itemid = bind_cfg.id_bind
                end
            end
            if add_list[get_itemid] then
                add_list[get_itemid].count = add_list[get_itemid].count + res.data.total_real_buy_num
            else
                add_list[get_itemid] = {
                    id = get_itemid,
                    count = res.data.total_real_buy_num,
                    pos = 0,
                }
            end
            buy_id_num_ret[config_id] = res.data.total_real_buy_num
        end

        lock_coin_count = res.data.remain_coin
        if lock_coin_count <= 0 then
            if lock_coin_count < 0 then
                moon.error(string.format("Trade.PBTradeBuyComplexReqCmd remain_coin<0 add_list:%s",
                    json.pretty_encode(add_list)))
            end
            break
        end
    end

    if table.size(add_list) == 0 then
        moon.error(string.format("Trade.PBTradeBuyComplexReqCmd add_list is empty"))
        refund_locked_coins_complex(trade_cfg.order_currency, init_lock_coin_count)
        return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
            code = mgr_err_code,
            error = "购买商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local remain_refunded = 0
    if lock_coin_count > 0 then
        cost_coins[trade_cfg.order_currency].coin_count = cost_coins[trade_cfg.order_currency].coin_count +
            lock_coin_count

        -- 按差额退款，避免 RollBackWithChange 覆盖等待期间到账的并发货币变更
        local refund_coins = {}
        refund_coins[trade_cfg.order_currency] = {
            coin_id = trade_cfg.order_currency,
            coin_count = lock_coin_count,
        }
        err_code_coins = scripts.Bag.DealCoins(refund_coins, bag_change_logs, false)
        if err_code_coins ~= ErrorCode.None then
            -- 订单已在 trademgr 扣库存落账，禁止 RollBackWithChange 覆盖并发货币
            moon.error(string.format(
                "Trade.PBTradeBuyComplexReqCmd refund DealCoins err=%s uid=%s remain_coin=%s",
                tostring(err_code_coins), tostring(context.uid), tostring(lock_coin_count)))
        else
            remain_refunded = lock_coin_count
        end
    end
    local actual_spent_coin = math.max(0, init_lock_coin_count - remain_refunded)

    local use_mail = false
    local bag_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, add_list, 0)
    if bag_code == ErrorCode.None then
        local stack_items, unstack_items = {}, {}
        local ok = ItemDefine.GetItemDataFromIdCount(add_list, {}, stack_items, unstack_items, cost_coins)
        if not ok then
            rollback_complex_delivery_fail(actual_spent_coin)
            moon.error(string.format("PBTradeBuyComplexReqCmd GetItemDataFromIdCount err (trademgr committed):%s",
                json.pretty_encode(add_list)))
            return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
                code = ErrorCode.ConfigError,
                error = "配置错误",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        -- 添加道具
        if table.size(stack_items) + table.size(unstack_items) > 0 then
            bag_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_logs)
            if bag_code ~= ErrorCode.None then
                rollback_complex_delivery_fail(actual_spent_coin)
                moon.error(string.format("PBTradeBuyReqCmd AddItems stack_items err (trademgr committed):\n%s",
                    json.pretty_encode(stack_items)))
                moon.error(string.format("PBTradeBuyReqCmd AddItems unstack_items err:\n%s",
                    json.pretty_encode(unstack_items)))
                return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
                    code = bag_code,
                    error = "添加道具失败",
                    uid = context.uid,
                }, req.msg_context.stub_id)
            end
        end

        scripts.Bag.SaveAndLog(bag_change_logs, ItemDef.ChangeReason.TradeBuy)
    else
        -- 计算获得资源发送邮件
        local attach_items_simple = {}
        for config_id, add_value in pairs(add_list) do
            local item_simple_data = ItemDef.newItemSimple()
            item_simple_data.config_id = config_id
            item_simple_data.item_count = add_value.count
            attach_items_simple[config_id] = item_simple_data
        end
        local mail_ret = scripts.Mail.RecvImmediateMail(trade_cfg.shipments_email, attach_items_simple, {}, {})
        if not mail_ret then
            moon.error("Trade.PBTradeBuyComplexReqCmd RecvImmediateMail err (trademgr committed)")
            rollback_complex_delivery_fail(actual_spent_coin)
            return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, {
                code = ErrorCode.MailConfigError,
                error = "购买商品邮件出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        scripts.Bag.SaveAndLog(bag_change_logs, ItemDef.ChangeReason.TradeBuy)
        use_mail = true
    end

    local msg_ret = {
        code = ErrorCode.None,
        error = "购买商品成功",
        uid = context.uid,
        buy_id_num = {},
        buy_total_price = -cost_coins[trade_cfg.order_currency].coin_count,
    }
    if use_mail then
        msg_ret.code = ErrorCode.TradeMailSend
    end
    for config_id, buy_cnt in pairs(buy_id_num_ret) do
        msg_ret.buy_id_num[config_id] = buy_cnt
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Trade.PBTradeBuyComplexReqCmd", "code", msg_ret.code,
            "buy_total_price", msg_ret.buy_total_price)
    end
    return context.S2C(context.net_id, CmdCode.PBTradeBuyComplexRspCmd, msg_ret, req.msg_context.stub_id)
end

function Trade.PBSearchTradeProductOnSaleReqCmd(req)
    -- 参数验证
    if not req.msg.sort_type
        or not req.msg.start_idx
        or req.msg.start_idx < 0 then
        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local player_trade_data = scripts.UserModel.GetTradeData()
    if not player_trade_data then
        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    if req.msg.config_ids and table.size(req.msg.config_ids) > 0 then
        local trade_cfg = GameCfg.TransactionConfig[1]
        local max_search_num = MAX_SEARCH_CONFIG_IDS_COUNT
        if trade_cfg and trade_cfg.collection_num and trade_cfg.collection_num > max_search_num then
            max_search_num = trade_cfg.collection_num
        end
        if table.size(req.msg.config_ids) > max_search_num then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
                code = ErrorCode.SearchIdsOverflow,
                error = "搜索商品数量超过最大数量",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, trade_records = Trade.SearchTradeRecordWithIds(req.msg.config_ids, req.msg.sort_type,
            req.msg.start_idx)
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = trade_records,
        }, req.msg_context.stub_id)
    else
        if not req.msg.condition1 and not req.msg.condition2 and not req.msg.condition3
            and not req.msg.condition4 and not req.msg.condition5 then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
                code = ErrorCode.SearchParamsInvalid,
                error = "无效请求参数",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, trade_records = Trade.SearchTradeRecordOnSale(req.msg.condition1, req.msg.condition2,
            req.msg.condition3, req.msg.condition4, req.msg.condition5, req.msg.sort_type, req.msg.start_idx)
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode.PBSearchTradeProductOnSaleRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = trade_records,
        }, req.msg_context.stub_id)
    end
end

function Trade.GMBanTrade(ban_trade_ts)
    local now_attr = scripts.UserModel.MutGetUserAttr()
    now_attr.ban_trade_ts = ban_trade_ts
end

return Trade
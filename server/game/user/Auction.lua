local moon = require "moon"
local common = require "common"
local clusterd = require("cluster")
local datetime = require("moon.datetime")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local json = require "json"
local AuctionDef = require("common.def.AuctionDef")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ItemDefine = require("common.logic.ItemDefine")

---@type user_context
local context = ...
local scripts = context.scripts

local MAX_SEARCH_IDS_COUNT = 10
local MAX_SEARCH_CONFIG_IDS_COUNT = 200
local MAX_SEARCH_RETURN_NUM = 100
local SEARCH_BURST_WINDOW_MS = 2000
local SEARCH_BURST_MAX_REQ = 10
local TRADE_LOG_MAX_COUNT = 100
local MAX_AUCTION_PRICE = 1000000000

local search_req_ts_window = {}

local function check_search_rate_limit()
    local now = moon.now()
    local cutoff = now - SEARCH_BURST_WINDOW_MS
    local write_idx = 1
    for read_idx = 1, #search_req_ts_window do
        local ts = search_req_ts_window[read_idx]
        if ts > cutoff then
            search_req_ts_window[write_idx] = ts
            write_idx = write_idx + 1
        end
    end
    for i = write_idx, #search_req_ts_window do
        search_req_ts_window[i] = nil
    end
    if #search_req_ts_window >= SEARCH_BURST_MAX_REQ then
        return false
    end
    table.insert(search_req_ts_window, now)
    return true
end

---@class Auction
local Auction = {}

function Auction.Init()
    local auction_info = Auction.LoadAuctionInfo()
    if auction_info then
        local auction_data = AuctionDef.newSelfAuctionData()
        auction_data.simple_info = auction_info
        scripts.UserModel.SetAuctionData(auction_data)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        player_auction_data = AuctionDef.newSelfAuctionData()
        local auction_cfg = GameCfg.TransactionConfig[2]
        if auction_cfg and auction_cfg.order_num and auction_cfg.account_market then
            player_auction_data.simple_info.box_capacity = auction_cfg.order_num
            player_auction_data.simple_info.can_onsale_cnt = auction_cfg.account_market
            player_auction_data.simple_info.update_ts = moon.time()
        end
        scripts.UserModel.SetAuctionData(player_auction_data)
    end

    if not player_auction_data.simple_info.ever_buy_auction_uid then
        player_auction_data.simple_info.ever_buy_auction_uid = {}
    end
end

function Auction.Start()
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return
    end

    Auction.CheckData()
    Auction.DealOfflineAuctionLog()
    Auction.DealOfflineAuctionTakeDown()
    Auction.DealOfflineAuctionFailMail()

    Auction.SaveAuctionInfoNow()
end

function Auction.CheckData()
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return false
    end

    -- 以MySQL为权威按卖家全量重建在售列表(不再依赖内存列表回查Redis缓存):
    -- 上架是跨进程两段操作(auctionmgr写auction_product表+Redis, game侧登记玩家auction_ids),
    -- 任一段中断(如call挂起期间玩家掉线/user服务退出)都会造成"商品在售但玩家列表无记录"(线上479);
    -- 玩家列表是覆盖式保存, 丢失后无自愈路径, 这里每次登录重建, 半程状态自动找回
    local products = Database.getauctionproductbyseller(context.addr_db_user, AuctionDef.StateType.ON_SALE,
        context.uid)
    if products then
        player_auction_data.simple_info.auction_ids = {}
        for _, product_data in pairs(products) do
            player_auction_data.product_list[product_data.auction_id] = product_data
            table.insert(player_auction_data.simple_info.auction_ids, product_data.auction_id)
        end
    end

    local auction_logs = Database.loadplayerauctionlog(context.addr_db_user, context.uid)
    if not auction_logs then
        return false
    end
    player_auction_data.log_list = {}
    for _, auction_log in pairs(auction_logs) do
        table.insert(player_auction_data.log_list, auction_log)
    end

    return true
end

function Auction.SaveAuctionInfoNow()
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return false
    end

    local success = Database.saveauctioninfo(context.addr_db_user, context.uid, player_auction_data.simple_info)
    return success
end

function Auction.LoadAuctionInfo()
    local auction_info, db_err = Database.loadauctioninfo(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return auction_info
end

function Auction.SearchAuctionWitchConditions(state_type, condition1, condition2, condition3, condition4, condition5,
                                              custome_conditions1, custome_condition2, sort_type, start_idx, select_num)
    if not AuctionDef.SortDescribe[sort_type] then
        return ErrorCode.SearchProductTypeErr
    end
    if start_idx < 0 then
        return ErrorCode.SearchProductStartErr
    end

    local auction_products = Database.getauctionwithconditions(context.addr_db_user, state_type, condition1, condition2,
        condition3, condition4, condition5, custome_conditions1, custome_condition2, AuctionDef.SortDescribe[sort_type],
        start_idx, select_num)
    if not auction_products then
        return ErrorCode.SearchProductFailed
    end
    if table.size(auction_products) == 0 then
        return ErrorCode.SearchProductNone
    end

    return ErrorCode.None, auction_products
end

function Auction.SearchAuctionWithIds(state_type, ids, sort_type, start_idx, select_num)
    if not AuctionDef.SortDescribe[sort_type] then
        return ErrorCode.SearchProductTypeErr
    end
    if start_idx < 0 then
        return ErrorCode.SearchProductStartErr
    end

    local auction_products = Database.getauctionwithids(context.addr_db_user, state_type, ids,
        AuctionDef.SortDescribe[sort_type], start_idx, select_num)
    if not auction_products then
        return ErrorCode.SearchProductFailed
    end
    if table.size(auction_products) == 0 then
        return ErrorCode.SearchProductNone
    end

    return ErrorCode.None, auction_products
end

function Auction.SearchAuctionSummaryWithIds(state_type, ids)
    local seen = {}
    local sorted_ids = {}
    if type(ids) == "table" then
        for _, v in ipairs(ids) do
            local n = math.tointeger(tonumber(v))
            if n and n > 0 and not seen[n] then
                seen[n] = true
                table.insert(sorted_ids, n)
            end
        end
    end
    if #sorted_ids == 0 then
        return ErrorCode.SearchParamsInvalid
    end
    table.sort(sorted_ids)

    local cache_suffix = "ids:" .. tostring(state_type) .. ":" .. table.concat(sorted_ids, ",")
    local hit, cached_products, full_key = Database.RedisGetAuctionSummaryCache(
        context.addr_db_redis, cache_suffix, state_type)
    local auction_products
    if hit then
        auction_products = cached_products
    else
        local compact_rows = Database.getauctionsummarywithids(context.addr_db_user, state_type, sorted_ids)
        if not compact_rows then
            return ErrorCode.SearchProductFailed
        end
        Database.RedisSetAuctionSummaryCache(context.addr_db_redis, full_key, compact_rows)
        auction_products = Database.BuildAuctionSummaryProducts(compact_rows, state_type)
    end

    if not auction_products or table.size(auction_products) == 0 then
        return ErrorCode.SearchProductNone
    end
    return ErrorCode.None, auction_products
end

function Auction.SearchAuctionSummaryWithConditions(state_type, condition1, condition2, condition3, condition4,
                                                      condition5, custome_conditions1, custome_condition2)
    local c1 = math.tointeger(tonumber(condition1)) or 0
    local c2 = math.tointeger(tonumber(condition2)) or 0
    local c3 = math.tointeger(tonumber(condition3)) or 0
    local c4 = math.tointeger(tonumber(condition4)) or 0
    local c5 = math.tointeger(tonumber(condition5)) or 0
    local c2_custom = math.tointeger(tonumber(custome_condition2)) or 0
    local custom1_sorted = {}
    if type(custome_conditions1) == "table" then
        local seen = {}
        for _, v in ipairs(custome_conditions1) do
            local n = math.tointeger(tonumber(v))
            if n and n > 0 and not seen[n] then
                seen[n] = true
                table.insert(custom1_sorted, n)
            end
        end
        table.sort(custom1_sorted)
    end
    local custom1_str = table.concat(custom1_sorted, ",")
    local cache_suffix = string.format("cond:%d:%d:%d:%d:%d:%d:%s:%d",
        state_type, c1, c2, c3, c4, c5, custom1_str, c2_custom)

    local hit, cached_products, full_key = Database.RedisGetAuctionSummaryCache(
        context.addr_db_redis, cache_suffix, state_type)
    local auction_products
    if hit then
        auction_products = cached_products
    else
        local compact_rows = Database.getauctionsummarywithconditions(context.addr_db_user, state_type,
            c1, c2, c3, c4, c5, custom1_sorted, c2_custom)
        if not compact_rows then
            return ErrorCode.SearchProductFailed
        end
        Database.RedisSetAuctionSummaryCache(context.addr_db_redis, full_key, compact_rows)
        auction_products = Database.BuildAuctionSummaryProducts(compact_rows, state_type)
    end

    if not auction_products or table.size(auction_products) == 0 then
        return ErrorCode.SearchProductNone
    end
    return ErrorCode.None, auction_products
end

function Auction.OnAuctionFailMail(wait_data)
    -- 身份闸门: send_user按uid投递, 若usermgr映射残留(stale)+地址复用会错投到别的玩家服务,
    -- RecvImmediateMail发给"当前服务玩家", 不校验会把退款错发(线上已发生)
    if wait_data.uid ~= context.uid then
        return
    end

    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or not auction_cfg.failed_email then
        moon.error("OnAuctionFailMail auction_cfg.failed_email not found")
        return
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return
    end

    local del_cnt = Database.RedisDelAuctionWaitMailSync(context.addr_db_redis, context.uid, wait_data.auction_id,
        wait_data.price)
    if del_cnt <= 0 then
        return
    end

    local add_coins = {}
    add_coins[auction_cfg.order_currency] = {
        coin_id = auction_cfg.order_currency,
        coin_count = wait_data.price
    }
    local content_params = {}
    table.insert(content_params, tostring(wait_data.config_id))
    local mail_ret = scripts.Mail.RecvImmediateMail(auction_cfg.failed_email, {}, {}, add_coins, content_params)
    if not mail_ret then
        moon.error(string.format("OnAuctionFailMail mail_ret false wait_data = %s", json.pretty_encode(wait_data)))
        Database.RedisSetAuctionWaitMail(context.addr_db_redis, wait_data)
        return
    end

    -- 发送提示消息
    if wait_data.win_uid and wait_data.win_uid == 0 then
        player_auction_data.simple_info.ever_buy_auction_uid[wait_data.auction_id] = nil
    else
        player_auction_data.simple_info.ever_buy_auction_uid[wait_data.auction_id] = wait_data.win_uid or 0
    end
    context.S2C(context.net_id, CmdCode.PBAuctionFailSyncCmd, {
        ever_buy_auction_uid = player_auction_data.simple_info.ever_buy_auction_uid,
    }, 0)

    Auction.SaveAuctionInfoNow()
end

function Auction.OnAuctionTakeDownMail(auction_product, now_state, positive)
    -- 身份闸门: 寄回邮件只发给卖家本人, 防错投(见OnAuctionFailMail注释)
    if auction_product.seller_uid ~= context.uid then
        return
    end

    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or not auction_cfg.unsell_email or not auction_cfg.expire_email then
        moon.error(string.format("OnAuctionTakeDownMail auction_cfg not found = %s", auction_product))
        return
    end

    local ret = Database.updateauctionproduct(context.addr_db_user, auction_product.auction_id,
        { state = now_state }, { state = AuctionDef.StateType.TAKE_DOWNED }, true)
    if ret ~= 1 then
        moon.error(string.format("OnAuctionTakeDownMail err = %s", json.pretty_encode(auction_product)))
        return
    end

    -- 发送邮件
    local items_data = {}
    table.insert(items_data, auction_product.item_data)
    
    if positive then
        -- 主动下架
        local mail_ret = scripts.Mail.RecvImmediateMail(auction_cfg.unsell_email, {}, items_data, {})
        if not mail_ret then
            moon.error(string.format("OnAuctionTakeDownMail mail_ret false auction_product = %s",
                json.pretty_encode(auction_product)))
            return
        end
    else
        -- 过期下架
        local mail_ret = scripts.Mail.RecvImmediateMail(auction_cfg.expire_email, {}, items_data, {})
        if not mail_ret then
            moon.error(string.format("OnAuctionTakeDownMail mail_ret false auction_product = %s",
                json.pretty_encode(auction_product)))
            return
        end
    end

    -- 清理玩家内存中的在售列表与槽位占用（在线过期下架）
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if player_auction_data and player_auction_data.product_list[auction_product.auction_id] then
        player_auction_data.product_list[auction_product.auction_id] = nil
        for idx, auction_id in ipairs(player_auction_data.simple_info.auction_ids) do
            if auction_id == auction_product.auction_id then
                table.remove(player_auction_data.simple_info.auction_ids, idx)
                break
            end
        end
        Auction.SaveAuctionInfoNow()
    end
end

-- 当前用户服务生命周期内的成交邮件已投递集合(仅存 [log_id] = auction_id，两角色独立，随服务销毁自动释放)
-- 仅在 Mail.RecvImmediateMail 明确返回 true 后登记，不跨服务/跨重登共享
local sent_sale_log_aids = {}
local sent_buy_log_aids = {}

local function parse_positive_int(v)
    if type(v) ~= "number" and type(v) ~= "string" then
        return nil
    end
    local n = math.tointeger(v)
    if not n or n <= 0 then
        return nil
    end
    return n
end

local function has_log_id_in_list(log_list, target_log_id)
    if not log_list then
        return false
    end
    for _, item in ipairs(log_list) do
        if item and parse_positive_int(item.log_id) == target_log_id then
            return true
        end
    end
    return false
end

-- 卖家本地状态收尾(与发信分离): 清理在售映射/ID列表、不重复追加log_list、仅状态变化时落库
local function finalize_seller_local_state(player_auction_data, auction_log, log_id, auction_id, replay)
    local changed = false
    if player_auction_data.product_list and player_auction_data.product_list[auction_id] then
        player_auction_data.product_list[auction_id] = nil
        changed = true
    end
    local auction_ids = player_auction_data.simple_info and player_auction_data.simple_info.auction_ids
    if auction_ids then
        for idx, aid in ipairs(auction_ids) do
            if aid == auction_id then
                table.remove(auction_ids, idx)
                changed = true
                break
            end
        end
    end
    -- 迟到通知只在仍有在售状态需要清理时补做收尾，避免挤掉较新的历史记录。
    if replay and not changed then
        return
    end
    if not has_log_id_in_list(player_auction_data.log_list, log_id) then
        auction_log.send_seller_mail = 1
        table.insert(player_auction_data.log_list, auction_log)
        if table.size(player_auction_data.log_list) > TRADE_LOG_MAX_COUNT then
            table.remove(player_auction_data.log_list, 1)
        end
        changed = true
    end
    if changed then
        Auction.SaveAuctionInfoNow()
    end
end

function Auction.OnAuctionLogSaleMail(auction_log, need_save)
    if type(auction_log) ~= "table" then
        return
    end
    -- 身份闸门: 卖家收钱邮件只发给卖家本人, 防错投(见OnAuctionFailMail注释)
    if auction_log.seller_uid ~= context.uid then
        return
    end

    if auction_log.send_seller_mail ~= 0 then
        return
    end

    local log_id = parse_positive_int(auction_log.log_id)
    local auction_id = parse_positive_int(auction_log.auction_id)
    if not log_id or not auction_id then
        moon.error(string.format("[Auction.OnAuctionLogSaleMail] invalid_id uid=%d", context.uid))
        return
    end

    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or not auction_cfg.sell_email or not auction_cfg.sell_currency then
        moon.error("OnAuctionLogSaleMail auction_cfg.sell_email or auction_cfg.sell_currency not found = %s")
        return
    end
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return
    end

    local prev_aid = sent_sale_log_aids[log_id]
    if prev_aid ~= nil then
        if prev_aid ~= auction_id then
            moon.error(string.format(
                "[Auction.OnAuctionLogSaleMail] log_id_auction_mismatch uid=%d log_id=%d prev_auction_id=%d auction_id=%d",
                context.uid, log_id, prev_aid, auction_id))
            return
        end
        -- 同服务内已成功入箱: 不再发信、不重复通知Auctionmgr，但若在线通知后到(need_save=true)仍补做必要的本地清理
        if need_save then
            finalize_seller_local_state(player_auction_data, auction_log, log_id, auction_id, true)
        end
        return
    end

    local add_coins = {}
    add_coins[auction_cfg.sell_currency] = {
        coin_id = auction_cfg.sell_currency,
        coin_count = auction_log.deal_price - auction_log.auction_tax,
    }
    -- 发送邮件(核实 Mail.RecvImmediateMail 至返回之间无 yield)
    local mail_ret = scripts.Mail.RecvImmediateMail(auction_cfg.sell_email, {}, {}, add_coins)
    if mail_ret ~= true then
        moon.error(string.format("OnAuctionLogSaleMail mail_ret false auction_log = %s", json.pretty_encode(auction_log)))
        return
    end
    -- 明确返回 true 后立即登记，早于后续 clusterd.send、历史记录与保存
    sent_sale_log_aids[log_id] = auction_id
    auction_log.send_seller_mail = 1
    -- 通知Auctionmgr更改邮件发送记录
    clusterd.send(3999, "auctionmgr", "Auctionmgr.SellerDealAuctionLog", auction_log.log_id)

    -- 修改player_auction_data
    if need_save then
        finalize_seller_local_state(player_auction_data, auction_log, log_id, auction_id)
    end
end

function Auction.OnAuctionLogBuyMail(auction_log)
    if type(auction_log) ~= "table" then
        return
    end
    -- 身份闸门: 买家收货邮件只发给买家本人, 防错投(见OnAuctionFailMail注释)
    if auction_log.buyer_uid ~= context.uid then
        return
    end

    if auction_log.send_buyer_mail ~= 0 then
        return
    end

    local log_id = parse_positive_int(auction_log.log_id)
    local auction_id = parse_positive_int(auction_log.auction_id)
    if not log_id or not auction_id then
        moon.error(string.format("[Auction.OnAuctionLogBuyMail] invalid_id uid=%d", context.uid))
        return
    end

    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or not auction_cfg.shipments_email then
        moon.error(string.format("OnAuctionLogBuyMail auction_cfg.shipments_email not found = %s", auction_log))
        return
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return
    end

    local prev_aid = sent_buy_log_aids[log_id]
    if prev_aid ~= nil then
        if prev_aid ~= auction_id then
            moon.error(string.format(
                "[Auction.OnAuctionLogBuyMail] log_id_auction_mismatch uid=%d log_id=%d prev_auction_id=%d auction_id=%d",
                context.uid, log_id, prev_aid, auction_id))
        end
        return
    end

    -- 扣减道具的可交易次数(明确发信失败时恢复原值，避免同一对象重试额外扣减)
    local item = auction_log.item_data
    local info = type(item) == "table" and item.common_info
    if type(info) ~= "table" or type(info.trade_cnt) ~= "number"
        or type(info.config_id) ~= "number" or info.config_id <= 0
        or type(info.uniqid) ~= "number" or info.uniqid == 0 then
        moon.error(string.format("[Auction.OnAuctionLogBuyMail] invalid_item auction_id=%d log_id=%d",
            auction_id, log_id))
        return
    end
    local orig_trade_cnt = info.trade_cnt
    local sealed_snap = type(item.special_info) == "table" and item.special_info.sealed_ghost
    local orig_sealed_trade_cnt = type(sealed_snap) == "table" and sealed_snap.trade_cnt or nil
    if orig_trade_cnt > 0 then
        info.trade_cnt = orig_trade_cnt - 1
    end
    if type(sealed_snap) == "table" then
        sealed_snap.trade_cnt = info.trade_cnt
    end

    local items_data = {}
    table.insert(items_data, auction_log.item_data)
    -- 发送邮件(核实 Mail.RecvImmediateMail 至返回之间无 yield)
    local mail_ret = scripts.Mail.RecvImmediateMail(auction_cfg.shipments_email, {}, items_data, {})
    if mail_ret ~= true then
        info.trade_cnt = orig_trade_cnt
        if type(sealed_snap) == "table" and orig_sealed_trade_cnt ~= nil then
            sealed_snap.trade_cnt = orig_sealed_trade_cnt
        end
        moon.error(string.format("OnAuctionLogBuyMail mail_ret false auction_log = %s", json.pretty_encode(auction_log)))
        return
    end
    -- 明确返回 true 后立即登记，早于后续 clusterd.send、历史记录与保存
    sent_buy_log_aids[log_id] = auction_id
    auction_log.send_buyer_mail = 1
    -- 通知Auctionmgr更改邮件发送记录
    clusterd.send(3999, "auctionmgr", "Auctionmgr.BuyerDealAuctionLog", auction_log.log_id)

    -- 修改player_auction_data
    -- 登录 CheckData 可能已载入该条历史，历史是否存在不参与发信判断。
    if not has_log_id_in_list(player_auction_data.log_list, log_id) then
        table.insert(player_auction_data.log_list, auction_log)
        if table.size(player_auction_data.log_list) > TRADE_LOG_MAX_COUNT then
            table.remove(player_auction_data.log_list, 1)
        end
    end
    Auction.SaveAuctionInfoNow()
end

function Auction.DealOfflineAuctionLog()
    local auction_logs = Database.getgetauctionlognomail(context.addr_db_user, context.uid)
    if not auction_logs or table.size(auction_logs) == 0 then
        return
    end
    for _, auction_log in pairs(auction_logs) do
        -- 身份过滤: getgetauctionlognomail是OR查询, 同一条日志可能双侧标记都未发;
        -- 不区分身份会把"对方侧"的钱/货也发给当前玩家(线上已发生: 卖家登录兜底吞了买家的货),
        -- 各侧只由本人补发, 对方侧标记保持0等其登录兜底
        if auction_log.send_seller_mail == 0 and auction_log.seller_uid == context.uid then
            Auction.OnAuctionLogSaleMail(auction_log, false)
        end
        if auction_log.send_buyer_mail == 0 and auction_log.buyer_uid == context.uid then
            Auction.OnAuctionLogBuyMail(auction_log)
        end
    end
end

function Auction.DealOfflineAuctionTakeDown()
    local where_data = {
        seller_uid = context.uid,
        state = AuctionDef.StateType.TAKE_DOWNING,
    }
    local auction_products = Database.getauctionproduct(context.addr_db_user, where_data, MAX_SEARCH_IDS_COUNT)
    if not auction_products then
        return
    end
    if table.size(auction_products) == 0 then
        return
    end

    for _, auction_product in pairs(auction_products) do
        Auction.OnAuctionTakeDownMail(auction_product, AuctionDef.StateType.TAKE_DOWNING, false)
    end
end

function Auction.DealOfflineAuctionFailMail()
    local fail_mails = Database.RedisGetAllAuctionWaitMails(context.addr_db_redis, context.uid)
    for key_str, wait_data in pairs(fail_mails) do
        Auction.OnAuctionFailMail(wait_data)
    end
end

function Auction.CheckOnSaleCnt(player_auction_data)
    local now_ts = moon.time()
    local auction_cfg = GameCfg.TransactionConfig[2]
    if auction_cfg and auction_cfg.account_market and auction_cfg.refresh_time then
        if not datetime.is_same_day(player_auction_data.simple_info.update_ts, now_ts - auction_cfg.refresh_time) then
            player_auction_data.simple_info.can_onsale_cnt = auction_cfg.account_market
            player_auction_data.simple_info.update_ts = moon.time()
            Auction.SaveAuctionInfoNow()
        end
    end

    -- 基线单向校准: 与 Trade.CheckOnSaleCnt 同步, 配置上调 order_num 后
    -- 老玩家容量快照低于新基线时自动抬升(只增不减)
    if auction_cfg and auction_cfg.order_num
        and player_auction_data.simple_info.box_capacity < auction_cfg.order_num then
        player_auction_data.simple_info.box_capacity = auction_cfg.order_num
        Auction.SaveAuctionInfoNow()
    end
end

function Auction.PBGetAuctionInfoReqCmd(req)
    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode["PBGetAuctionInfoRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid, now_sys_ts = moon.time() }, req.msg_context.stub_id)
    end
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBGetAuctionInfoRspCmd,
            { code = ErrorCode.TradeLevelNotEnough, error = "等级不足", uid = context.uid, now_sys_ts = moon.time() },
            req.msg_context.stub_id)
    end
    Auction.CheckOnSaleCnt(player_auction_data)

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        self_auction_info = player_auction_data,
        now_sys_ts = moon.time(),
    }
    return context.S2C(context.net_id, CmdCode["PBGetAuctionInfoRspCmd"], rsp, req.msg_context.stub_id)
end

function Auction.PBAuctionSaleReqCmd(req)
    -- 参数验证
    if not req.msg.config_id
        or not req.msg.uniqid
        or not req.msg.pos
        or not req.msg.start_price
        or req.msg.start_price <= 0
        or req.msg.start_price > MAX_AUCTION_PRICE
        or not req.msg.buyout_price
        or req.msg.buyout_price <= 0
        or req.msg.buyout_price > MAX_AUCTION_PRICE
        or req.msg.start_price > req.msg.buyout_price
        or not req.msg.sale_ts then
        return context.S2C(context.net_id, CmdCode.PBAuctionSaleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_auction_ts and user_attr.ban_auction_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBAuctionSaleRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBAuctionSaleRspCmd,
            { code = ErrorCode.TradeLevelNotEnough, error = "等级不足", uid = context.uid }, req.msg_context.stub_id)
    end
    Auction.CheckOnSaleCnt(player_auction_data)

    local uniqitem_conf = GameCfg.UniqueItem[req.msg.config_id]
    if not uniqitem_conf then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.ConfigError, error = "物品配置不存在", uid = context.uid }, req.msg_context.stub_id)
    end
    if not uniqitem_conf.could_sell or uniqitem_conf.could_sell ~= 1 then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.TradeItemNotAllowed, error = "物品不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end
    if uniqitem_conf.buyout_price
        and uniqitem_conf.buyout_price > 0
        and uniqitem_conf.buyout_price > req.msg.buyout_price then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.BuyOutTooLow, error = "一口价过低", uid = context.uid }, req.msg_context.stub_id)
    end

    if not auction_cfg
        or not auction_cfg.service_charge_type
        -- or not auction_cfg.order_percentage
        or not auction_cfg.order_time
        or not auction_cfg.order_time[req.msg.sale_ts] then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.ConfigError, error = "交易上架费用配置不存在", uid = context.uid }, req.msg_context.stub_id)
    end


    if table.size(player_auction_data.simple_info.auction_ids) + 1 > player_auction_data.simple_info.box_capacity then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.TradeCapacityNotEnough, error = "交易容量不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if player_auction_data.simple_info.can_onsale_cnt <= 0 then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    end

    -- if item_type == ItemDefine.EItemSmallType.SkinCard then
    --     local errcode, item_data = scripts.Bag.GetOneItemData(BagDef.BagType.Cangku, req.msg.pos)
    --     if errcode ~= ErrorCode.None
    --         or not item_data
    --         or item_data.common_info.config_id ~= req.msg.config_id
    --         or item_data.common_info.item_count < 1
    --         or req.msg.uniqid ~= 0 then
    --         return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
    --             { code = ErrorCode.ItemNotExist, error = "物品不存在", uid = context.uid }, req.msg_context.stub_id)
    --     end

    --     if item_data.common_info.trade_cnt == 0 then
    --         return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
    --             { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    --     end
    -- else
    --     local errcode, pos, item_data = scripts.Bag.GetUniqItemData(BagDef.BagType.Cangku, req.msg.uniqid)
    --     if errcode ~= ErrorCode.None
    --         or pos ~= req.msg.pos
    --         or not item_data
    --         or item_data.common_info.config_id ~= req.msg.config_id then
    --         return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
    --             { code = ErrorCode.ItemNotExist, error = "物品不存在", uid = context.uid }, req.msg_context.stub_id)
    --     end

    --     if item_data.common_info.trade_cnt == 0 then
    --         return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
    --             { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    --     end
    -- end

    local errcode, item_data = scripts.Bag.GetOneItemData(BagDef.BagType.Cangku, req.msg.pos)
    if errcode ~= ErrorCode.None
        or not item_data
        or item_data.common_info.config_id ~= req.msg.config_id
        or item_data.common_info.uniqid ~= req.msg.uniqid
        or item_data.common_info.item_count < 1 then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.ItemNotExist, error = "物品不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    if item_data.common_info.trade_cnt == 0 then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.TradeCntNotEnough, error = "交易次数不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if item_data.special_info
        and item_data.special_info.sealed_ghost
        and item_data.special_info.sealed_ghost.is_locked then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.GhostLocked, error = "封灵魂瓮已锁定", uid = context.uid }, req.msg_context.stub_id)
    end

    local bag_change_log = {}
    local auction_cost_items = {}
    auction_cost_items[req.msg.pos] = {
        config_id = item_data.common_info.config_id,
        uniqid = item_data.common_info.uniqid,
        item_count = -1,
    }
    -- 扣除上架费用
    local auction_cost_coins = {}
    auction_cost_coins[auction_cfg.service_charge_type] = {
        coin_id = auction_cfg.service_charge_type,
        -- coin_count = -auction_cfg.order_time[req.msg.sale_ts],
        coin_count = 0,
    }
    -- 向上取整auction_rate_coin_count
    local auction_rate = auction_cfg.order_time[req.msg.sale_ts]
    local auction_rate_coin_count = math.ceil((auction_rate * req.msg.buyout_price) / 10000)
    auction_cost_coins[auction_cfg.service_charge_type].coin_count = -auction_rate_coin_count
    -- local auction_rate_coin_count = math.ceil((auction_cfg.order_percentage * req.msg.buyout_price) / 10000)
    -- auction_cost_coins[auction_cfg.service_charge_type].coin_count = auction_cost_coins[auction_cfg.service_charge_type]
    --     .coin_count - auction_rate_coin_count
    
    local err_code = scripts.Bag.CheckItemsEnoughPos(BagDef.BagType.Cangku, auction_cost_items)
    if err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.ItemNotEnough, error = "物品数量不足", uid = context.uid }, req.msg_context.stub_id)
    end
    err_code = scripts.Bag.CheckCoinsEnough(auction_cost_coins)
    if err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = err_code, error = "上架费用不足", uid = context.uid }, req.msg_context.stub_id)
    end

    err_code = scripts.Bag.DelItemsPos(BagDef.BagType.Cangku, auction_cost_items, bag_change_log)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = err_code, error = "物品数量不足", uid = context.uid }, req.msg_context.stub_id)
    end
    err_code = scripts.Bag.DealCoins(auction_cost_coins, bag_change_log)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = err_code, error = "上架费用不足", uid = context.uid }, req.msg_context.stub_id)
    end

    -- item_data.common_info.item_count = req.msg.sale_num
    local product_data = AuctionDef.newAuctionProductBaseData()
    product_data.auction_id = 1
    product_data.seller_uid = context.uid
    product_data.config_id = item_data.common_info.config_id
    product_data.uniqid = item_data.common_info.uniqid
    product_data.item_data = item_data
    product_data.beg_ts = moon.time()
    product_data.end_ts = moon.time() + req.msg.sale_ts
    product_data.state = AuctionDef.StateType.ON_SALE
    product_data.auction_data.start_price = req.msg.start_price
    product_data.auction_data.buyout_price = req.msg.buyout_price
    product_data.auction_data.cur_price = req.msg.start_price

    local sale_data = {
        uid = context.uid,
        product_data = product_data,
        condition1 = 0,
        condition2 = 0,
        condition3 = 0,
        condition4 = 0,
        condition5 = 0,
        custom_conditions1 = {},
        custom_condition2 = 0,
    }
    if table.size(uniqitem_conf.market) >= 1 then
        sale_data.condition1 = uniqitem_conf.market[1]
    end
    if table.size(uniqitem_conf.market) >= 2 then
        sale_data.condition2 = uniqitem_conf.market[2]
    end
    if table.size(uniqitem_conf.market) >= 3 then
        sale_data.condition3 = uniqitem_conf.market[3]
    end
    if table.size(uniqitem_conf.market) >= 4 then
        sale_data.condition4 = uniqitem_conf.market[4]
    end
    if table.size(uniqitem_conf.market) >= 5 then
        sale_data.condition5 = uniqitem_conf.market[5]
    end
    
    local item_type = ItemDefine.GetItemType(req.msg.config_id)
    if item_type ~= ItemDefine.EItemSmallType.SkinCard
        and item_type ~= ItemDefine.EItemSmallType.UniqueGift
        and item_data.special_info then
        if item_data.special_info.magic_item then
            if table.size(item_data.special_info.magic_item.tags) > 0 then
                for _, tag in pairs(item_data.special_info.magic_item.tags) do
                    table.insert(sale_data.custom_conditions1, tag.tag_id)
                end
            end
            if table.size(item_data.special_info.magic_item.ability_tag) > 0 then
                sale_data.custom_condition2 = item_data.special_info.magic_item.ability_tag[1].tag_id
            end
        elseif item_data.special_info.diagrams_item then
            if table.size(item_data.special_info.diagrams_item.tags) > 0 then
                for _, tag in pairs(item_data.special_info.diagrams_item.tags) do
                    table.insert(sale_data.custom_conditions1, tag.tag_id)
                end
            end
            if table.size(item_data.special_info.diagrams_item.ability_tag) > 0 then
                sale_data.custom_condition2 = item_data.special_info.diagrams_item.ability_tag[1].tag_id
            end
        elseif item_data.special_info.space_ring then
            if table.size(item_data.special_info.space_ring.tags) > 0 then
                for _, tag in pairs(item_data.special_info.space_ring.tags) do
                    table.insert(sale_data.custom_conditions1, tag.tag_id)
                end
            end
            if table.size(item_data.special_info.space_ring.ability_tag) > 0 then
                sale_data.custom_condition2 = item_data.special_info.space_ring.ability_tag[1].tag_id
            end
        elseif item_data.special_info.ghost_relic then
            if table.size(item_data.special_info.ghost_relic.tags) > 0 then
                for _, tag in pairs(item_data.special_info.ghost_relic.tags) do
                    table.insert(sale_data.custom_conditions1, tag.tag_id)
                end
            end
            if table.size(item_data.special_info.ghost_relic.ability_tag) > 0 then
                sale_data.custom_condition2 = item_data.special_info.ghost_relic.ability_tag[1].tag_id
            end
        elseif item_data.special_info.sealed_ghost then
            local snap = item_data.special_info.sealed_ghost
            if snap.pet_passives and table.size(snap.pet_passives) > 0 then
                for _, sk in pairs(snap.pet_passives) do
                    if sk.book_item_id and sk.book_item_id > 0 then
                        table.insert(sale_data.custom_conditions1, sk.book_item_id)
                    end
                end
            end
            sale_data.custom_condition2 = snap.quality or 0
        end
    end
    
    -- 按增量退还预扣货币，避免 RollBackWithChange 覆盖等待 RPC 期间到账的并发货币变更
    -- 若等待期间有并发货币变更已触发落盘/同步，则同步刷新库与客户端（不重记流水/不重复触发获得任务）
    local function refund_locked_coins(coin_id, refund_amount, change_logs, change_reason)
        if not coin_id or not refund_amount or refund_amount <= 0 then
            return ErrorCode.None
        end
        local old_coin_snap = change_logs
            and change_logs[BagDef.BagType.Coins]
            and change_logs[BagDef.BagType.Coins][coin_id]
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
            moon.error(string.format("Auction refund_locked_coins failed coin_id=%s amount=%s err=%s",
                tostring(coin_id), tostring(refund_amount), tostring(err_code)))
            return err_code
        end

        local coinsdata = scripts.UserModel.GetCoinsData and scripts.UserModel.GetCoinsData()
        local now_coin = coinsdata and coinsdata.coins and coinsdata.coins[coin_id]
        if old_count ~= nil and now_coin and now_coin.coin_count ~= old_count then
            if scripts.Bag.SaveCoinsNow then
                scripts.Bag.SaveCoinsNow()
            end
            context.S2C(context.net_id, CmdCode["PBBagUpdateSyncCmd"], {
                change_reason = change_reason,
                update_items = {},
                update_coins = { [coin_id] = now_coin },
            }, 0)
        end
        return ErrorCode.None
    end

    local function rollback_sale_after_yield(cost_coins, change_log)
        local coin_logs = change_log[BagDef.BagType.Coins]
        change_log[BagDef.BagType.Coins] = nil
        scripts.Bag.RollBackWithChange(change_log)
        if coin_logs and cost_coins then
            local coin_only_logs = { [BagDef.BagType.Coins] = coin_logs }
            for coin_id, coin in pairs(cost_coins) do
                if coin and coin.coin_count and coin.coin_count < 0 then
                    refund_locked_coins(coin_id, -coin.coin_count, coin_only_logs, ItemDef.ChangeReason.AuctionSale)
                end
            end
        end
    end

    local res, err = clusterd.call(3999, "auctionmgr", "Auctionmgr.AddAuctionProduct", sale_data)
    if err then
        moon.error("Auction.PBAuctionSaleReqCmd Auctionmgr.AddAuctionProduct err:%s", err)
        rollback_sale_after_yield(auction_cost_coins, bag_change_log)
        return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
            { code = ErrorCode.SaleProductErr, error = "寄售商品出错", uid = context.uid }, req.msg_context.stub_id)
    else
        if res <= 0 then
            rollback_sale_after_yield(auction_cost_coins, bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
                { code = ErrorCode.SaleProductErr, error = "寄售商品出错", uid = context.uid }, req.msg_context.stub_id)
        end

        product_data.auction_id = res
        player_auction_data.product_list[product_data.auction_id] = product_data
        player_auction_data.simple_info.can_onsale_cnt = math.max(0, player_auction_data.simple_info.can_onsale_cnt - 1)
        table.insert(player_auction_data.simple_info.auction_ids, product_data.auction_id)
    end

    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.AuctionSale)
    Auction.SaveAuctionInfoNow()

    return context.S2C(context.net_id, CmdCode["PBAuctionSaleRspCmd"],
        { code = ErrorCode.None, error = "寄售商品成功", uid = context.uid, auction_id = product_data.auction_id },
        req.msg_context.stub_id)
end

function Auction.PBSearchAuctionProductReqCmd(req)
    -- 参数验证
    if not req.msg.sort_type
        or not req.msg.start_idx then
        return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode["PBSearchAuctionProductRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd,
            { code = ErrorCode.TradeLevelNotEnough, error = "等级不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if not check_search_rate_limit() then
        return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "搜索过于频繁，请稍后再试",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local is_summary = (req.msg.sort_type == AuctionDef.SortType.SUMMARY)

    if req.msg.config_ids and table.size(req.msg.config_ids) > 0 then
        local max_search_num = MAX_SEARCH_CONFIG_IDS_COUNT
        if auction_cfg and auction_cfg.collection_num and auction_cfg.collection_num > max_search_num then
            max_search_num = auction_cfg.collection_num
        end
        if table.size(req.msg.config_ids) > max_search_num then
            return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
                code = ErrorCode.SearchIdsOverflow,
                error = "搜索商品数量超过最大数量",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, auction_products
        if is_summary then
            errcode, auction_products = Auction.SearchAuctionSummaryWithIds(
                AuctionDef.StateType.ON_SALE, req.msg.config_ids)
        else
            errcode, auction_products = Auction.SearchAuctionWithIds(
                AuctionDef.StateType.ON_SALE, req.msg.config_ids,
                req.msg.sort_type, req.msg.start_idx, MAX_SEARCH_RETURN_NUM)
        end
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = auction_products,
        }, req.msg_context.stub_id)
    else
        if not req.msg.condition1 and not req.msg.condition2 and not req.msg.condition3
            and not req.msg.condition4 and not req.msg.condition5 then
            return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
                code = ErrorCode.SearchParamsInvalid,
                error = "无效请求参数",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end

        local errcode, auction_products
        if is_summary then
            errcode, auction_products = Auction.SearchAuctionSummaryWithConditions(
                AuctionDef.StateType.ON_SALE,
                req.msg.condition1, req.msg.condition2, req.msg.condition3, req.msg.condition4, req.msg.condition5,
                req.msg.custom_conditions1, req.msg.custom_condition2)
        else
            errcode, auction_products = Auction.SearchAuctionWitchConditions(
                AuctionDef.StateType.ON_SALE,
                req.msg.condition1, req.msg.condition2, req.msg.condition3, req.msg.condition4, req.msg.condition5,
                req.msg.custom_conditions1, req.msg.custom_condition2,
                req.msg.sort_type, req.msg.start_idx, MAX_SEARCH_RETURN_NUM)
        end
        if errcode ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
                code = errcode,
                error = "搜索商品出错",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end


        return context.S2C(context.net_id, CmdCode.PBSearchAuctionProductRspCmd, {
            code = ErrorCode.None,
            error = "搜索商品成功",
            uid = context.uid,
            search_products = auction_products,
        }, req.msg_context.stub_id)
    end
end

function Auction.PBAuctionBuyReqCmd(req)
    -- 参数验证
    if not req.msg.auction_id
        or not req.msg.uniqid
        or not req.msg.buy_price
        or req.msg.buy_price <= 0
        or req.msg.buy_price > MAX_AUCTION_PRICE then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_auction_ts and user_attr.ban_auction_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or not auction_cfg.shipments_email then
        moon.error("PBAuctionBuyReqCmd auction_cfg.shipments_email not found")
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.MailConfigError,
            error = "邮件参数错误",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.TradeLevelNotEnough,
            error = "等级不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if not auction_cfg.order_currency then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    -- 校验玩家身上货币是否足够
    local coin_count = scripts.Bag.GetCoinCount(auction_cfg.order_currency)
    if coin_count < req.msg.buy_price then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.CoinNotEnough,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local cost_coins = {}
    cost_coins[auction_cfg.order_currency] = {
        coin_id = auction_cfg.order_currency,
        coin_count = -req.msg.buy_price,
    }
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    local bag_change_logs = {}
    err_code_coins = scripts.Bag.DealCoins(cost_coins, bag_change_logs)
    if err_code_coins ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_logs)
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = err_code_coins,
            error = "货币不足",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    -- 按增量退还预扣货币，避免 RollBackWithChange 覆盖等待 RPC 期间到账的并发货币变更
    local function refund_locked_coins(coin_id, refund_amount)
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
            moon.error(string.format("Auction.PBAuctionBuyReqCmd refund_locked_coins err=%s coin_id=%s amount=%s",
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
                change_reason = ItemDef.ChangeReason.AuctionBuy,
                update_items = {},
                update_coins = { [coin_id] = now_coin },
            }, 0)
        end
        return ErrorCode.None
    end

    local res, err = clusterd.call(3999, "auctionmgr", "Auctionmgr.BuyAuctionProduct", context.uid, req.msg.auction_id,
        req.msg.uniqid, req.msg.buy_price)
    if err or not res then
        moon.error(string.format("Auction.PBAuctionBuyReqCmd Auctionmgr.BuyAuctionProduct err:%s", err))
        refund_locked_coins(auction_cfg.order_currency, req.msg.buy_price)
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = ErrorCode.TradeBuyError,
            error = "购买商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end
    if res.code ~= ErrorCode.None then
        refund_locked_coins(auction_cfg.order_currency, req.msg.buy_price)
        return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
            code = res.code,
            error = "购买商品出错",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    if res.real_buy_price < req.msg.buy_price then
        -- 按差额退款，避免 RollBackWithChange 覆盖等待期间到账的并发货币变更
        local refund_coins = {}
        refund_coins[auction_cfg.order_currency] = {
            coin_id = auction_cfg.order_currency,
            coin_count = req.msg.buy_price - res.real_buy_price,
        }
        err_code_coins = scripts.Bag.DealCoins(refund_coins, bag_change_logs, false)
        if err_code_coins ~= ErrorCode.None then
            -- 竞拍已在 auctionmgr 落账，禁止 RollBackWithChange 全额回退或覆盖并发货币
            moon.error(string.format(
                "Auction.PBAuctionBuyReqCmd partial refund DealCoins err=%s uid=%s auction_id=%s buy_price=%s real_buy_price=%s",
                tostring(err_code_coins), tostring(context.uid), tostring(req.msg.auction_id),
                tostring(req.msg.buy_price), tostring(res.real_buy_price)))
        end
    end

    -- 记录购买商品的uid
    if res.state and res.state == AuctionDef.StateType.ON_SALE then
        player_auction_data.simple_info.ever_buy_auction_uid[req.msg.auction_id] = context.uid
    else
        player_auction_data.simple_info.ever_buy_auction_uid[req.msg.auction_id] = nil
    end

    scripts.Bag.SaveAndLog(bag_change_logs, ItemDef.ChangeReason.AuctionBuy)
    Auction.SaveAuctionInfoNow()

    return context.S2C(context.net_id, CmdCode.PBAuctionBuyRspCmd, {
        code = ErrorCode.None,
        error = "购买商品成功",
        uid = context.uid,
        real_buy_price = res.real_buy_price,
        auction_id = req.msg.auction_id,
    }, req.msg_context.stub_id)
end

function Auction.PBAuctionTakeOffProductReqCmd(req)
    -- 参数验证
    if not req.msg.auction_id then
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_auction_ts and user_attr.ban_auction_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd,
            { code = ErrorCode.TradeLevelNotEnough, error = "等级不足", uid = context.uid }, req.msg_context.stub_id)
    end
    if not player_auction_data.product_list[req.msg.auction_id] then
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd, {
            code = ErrorCode.TradeProductNotExist,
            error = "商品不存在",
            uid = context.uid,
            auction_id = req.msg.auction_id,
        }, req.msg_context.stub_id)
    end

    local res, err = clusterd.call(3999, "auctionmgr", "Auctionmgr.TakeOffProduct", context.uid, req.msg.auction_id)
    if err or res ~= ErrorCode.None then
        moon.error(string.format("Auction.PBAuctionTakeOffProductReqCmd Auctionmgr.TakeOffProduct err:%s res:%s",
            tostring(err), tostring(res)))
        if not err and res == ErrorCode.TradeProductNotExist then
            player_auction_data.product_list[req.msg.auction_id] = nil
            for idx, auction_id in ipairs(player_auction_data.simple_info.auction_ids) do
                if auction_id == req.msg.auction_id then
                    table.remove(player_auction_data.simple_info.auction_ids, idx)
                    break
                end
            end
            Auction.SaveAuctionInfoNow()
        end
        return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd, {
            code = ErrorCode.TradeTakeOffError,
            error = "下架商品出错",
            uid = context.uid,
            auction_id = req.msg.auction_id,
        }, req.msg_context.stub_id)
    end

    player_auction_data.product_list[req.msg.auction_id] = nil
    for idx, auction_id in pairs(player_auction_data.simple_info.auction_ids) do
        if auction_id == req.msg.auction_id then
            table.remove(player_auction_data.simple_info.auction_ids, idx)
            break
        end
    end
    Auction.SaveAuctionInfoNow()

    return context.S2C(context.net_id, CmdCode.PBAuctionTakeOffProductRspCmd, {
        code = res,
        error = "",
        uid = context.uid,
        auction_id = req.msg.auction_id,
    }, req.msg_context.stub_id)
end

function Auction.PBAuctionChangeFocusIdReqCmd(req)
    -- 参数验证
    if not req.msg.focus_op
        or not req.msg.focus_id then
        return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local user_attr = scripts.UserModel.GetUserAttr()
    if (user_attr and user_attr.is_demo and user_attr.is_demo == 1)
        or (user_attr and user_attr.ban_auction_ts and user_attr.ban_auction_ts > moon.time()) then
        return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd,
            { code = ErrorCode.TradeItemNotAllowed, error = "账号不允许交易", uid = context.uid }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg or (auction_cfg.unlock_lv and scripts.User.GetNowExp() < auction_cfg.unlock_lv) then
        return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd,
            { code = ErrorCode.TradeLevelNotEnough, error = "等级不足", uid = context.uid }, req.msg_context.stub_id)
    end

    if req.msg.focus_op == 0 then
        player_auction_data.simple_info.focus_auctionid_ts[req.msg.focus_id] = nil
    else
        local max_focus_num = 0
        if auction_cfg and auction_cfg.collection_num and auction_cfg.collection_num > max_focus_num then
            max_focus_num = auction_cfg.collection_num
        end
        if table.size(player_auction_data.simple_info.focus_auctionid_ts) >= max_focus_num then
            return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd, {
                code = ErrorCode.FocusIdOverflow,
                error = "关注商品数量超过最大数量",
                uid = context.uid,
            }, req.msg_context.stub_id)
        end
        player_auction_data.simple_info.focus_auctionid_ts[req.msg.focus_id] = moon.time()
    end
    Auction.SaveAuctionInfoNow()

    return context.S2C(context.net_id, CmdCode.PBAuctionChangeFocusIdRspCmd, {
        code = ErrorCode.None,
        error = "更改关注商品",
        uid = context.uid,
        focus_id_ts = player_auction_data.simple_info.focus_auctionid_ts,
    }, req.msg_context.stub_id)
end

function Auction.PBAuctionGetNowInfoReqCmd(req)
    -- 参数验证
    if not req.msg.uid
        or not req.msg.auction_ids
        or table.size(req.msg.auction_ids) == 0 then
        return context.S2C(context.net_id, CmdCode.PBAuctionGetNowInfoRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local player_auction_data = scripts.UserModel.GetAuctionData()
    if not player_auction_data then
        return context.S2C(context.net_id, CmdCode.PBAuctionGetNowInfoRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local get_auction_ids = {}
    for _, auction_id in pairs(req.msg.auction_ids) do
        get_auction_ids[auction_id] = true
    end
    for auction_id, buyer_uid in pairs(player_auction_data.simple_info.ever_buy_auction_uid) do
        get_auction_ids[auction_id] = true
    end

    local res, err = clusterd.call(3999, "auctionmgr", "Auctionmgr.GetAuctionNowInfos", get_auction_ids)
    if err then
        moon.error("Auction.PBAuctionGetNowInfoReqCmd Auctionmgr.GetAuctionNowInfos err:", err)
        return context.S2C(context.net_id, CmdCode.PBAuctionGetNowInfoRspCmd,
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    else
        local now_auction_infos = {}
        for _, auction_id in pairs(req.msg.auction_ids) do
            local product_data = res[auction_id]
            if product_data then
                now_auction_infos[auction_id] = product_data
            end
        end

        local is_change = false
        local now_auction_uids = {}
        for auction_id, buyer_uid in pairs(player_auction_data.simple_info.ever_buy_auction_uid) do
            local product_data = res[auction_id]
            if product_data then
                now_auction_uids[auction_id] = product_data.auction_data.buyer_uid
                if now_auction_uids[auction_id] ~= buyer_uid then
                    is_change = true
                end
            else
                is_change = true
            end
        end
        player_auction_data.simple_info.ever_buy_auction_uid = now_auction_uids
        if is_change then
            Auction.SaveAuctionInfoNow()
        end

        return context.S2C(context.net_id, CmdCode.PBAuctionGetNowInfoRspCmd, {
            code = ErrorCode.None,
            error = "获取商品信息成功",
            uid = context.uid,
            now_auction_infos = now_auction_infos,
        }, req.msg_context.stub_id)
    end
end

function Auction.GMBanAuction(ban_auction_ts)
    local now_attr = scripts.UserModel.MutGetUserAttr()
    now_attr.ban_auction_ts = ban_auction_ts
end

return Auction
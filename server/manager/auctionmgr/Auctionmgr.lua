local moon = require("moon")
local datetime = require("moon.datetime")
local socket = require("moon.socket")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local lock_auction_data = require("moon.queue")()
local lock_auction_log = require("moon.queue")()
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local protocol = require("common.protocol_pb")
local AuctionDef = require("common.def.AuctionDef")
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local jencode = json.encode
local jdecode = json.decode

---@type auctionmgr_context
local context = ...

local listenfd
local MAX_SEARCH_NUM = 1000

---@class Auctionmgr
local Auctionmgr = {
    load_finish = false,
    now_auction_id = 0,
    now_log_id = 0,
    product_list = {},          -- 交易行商品简要信息
    product_endts = {},       -- 商品id-过期时间
    min_endts = 0,             -- 最近过期时间
    take_down_auction_ids = {}, -- 交易行下架商品id
    add_auction_logs = {},     -- 交易行商品日志添加
}

function Auctionmgr.Init()
    -- -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(3000) -- 每3秒检查一次
            if Auctionmgr.load_finish then
                -- 错误隔离: 轮询协程一次抛错即被coresume关闭且不会重启(moon.lua:108-116),
                -- 到期下架会整体停摆(全部商品变僵尸), 必须保证异常后下一拍继续
                local ok, err = xpcall(function()
                    Auctionmgr.CheckEndts()
                    Auctionmgr.TakeDownProduct()
                end, debug.traceback)
                if not ok then
                    moon.error("Auctionmgr.CheckEndts polling error:\n", err)
                end
            end
        end
    end)

    moon.async(function()
        while true do
            moon.sleep(1000) -- 每1秒检查一次
            if Auctionmgr.load_finish then
                -- 同上: 成交日志停发=在线买卖双方都收不到钱货
                local ok, err = xpcall(function()
                    Auctionmgr.AddAuctionLog()
                end, debug.traceback)
                if not ok then
                    moon.error("Auctionmgr.AddAuctionLog polling error:\n", err)
                end
            end
        end
    end)

    return true
end

function Auctionmgr.Start()
    Auctionmgr.now_auction_id = Database.getmaxauctionid(context.addr_db_game)
    if Auctionmgr.now_auction_id < 0 then
        moon.error("Auctionmgr.Start getmaxauctionid failed")
        return
    end
    if Auctionmgr.now_auction_id == 0 then
        Auctionmgr.now_auction_id = 1
    else
        Auctionmgr.now_auction_id = Auctionmgr.now_auction_id + 1
    end
    Auctionmgr.now_log_id = Database.getmaxauctionlogid(context.addr_db_game)
    if Auctionmgr.now_log_id < 0 then
        moon.error("Auctionmgr.Start getmaxauctionlogid failed")
        return
    end
    if Auctionmgr.now_log_id == 0 then
        Auctionmgr.now_log_id = 1
    else
        Auctionmgr.now_log_id = Auctionmgr.now_log_id + 1
    end

    local now_ts = moon.time()

    local start_auction_id = 0
    while true do
        local auction_products, raw_count, max_id = Database.getauctionproductwithnum(context.addr_db_game,
            start_auction_id, AuctionDef.StateType.ON_SALE, MAX_SEARCH_NUM)
        if not auction_products then
            moon.error("Auctionmgr.Start getauctionproductwithnum failed", start_auction_id, MAX_SEARCH_NUM)
            break
        end
        local page_rows = raw_count or table.size(auction_products)
        if page_rows <= 0 then
            break
        end

        for i = 1, table.size(auction_products) do
            local auction_product = auction_products[i]
            if auction_product.auction_id > start_auction_id then
                start_auction_id = auction_product.auction_id
            end

            if now_ts >= auction_product.end_ts then
                -- 已过期: 有真实买家按当前价成交, 否则下架
                if auction_product.auction_data.buyer_uid > 0 then
                    -- 到期成交, Redis商品表在下方统一删除
                    if not Auctionmgr.DealExpireAuctionProduct(auction_product) then
                        -- 购买结算失败,依旧下架
                        auction_product.state = AuctionDef.StateType.TAKE_DOWNING
                        Auctionmgr.take_down_auction_ids[auction_product.auction_id] = auction_product
                    end
                else
                    auction_product.state = AuctionDef.StateType.TAKE_DOWNING
                    Auctionmgr.take_down_auction_ids[auction_product.auction_id] = auction_product
                end
                -- 删除从redis商品表
                Database.RedisDelAuctionProductData(context.addr_db_redis, { auction_product.auction_id })
            else
                Auctionmgr.product_endts[auction_product.auction_id] = auction_product.end_ts
                if Auctionmgr.min_endts == 0 or Auctionmgr.min_endts > auction_product.end_ts then
                    Auctionmgr.min_endts = auction_product.end_ts
                end
                Auctionmgr.product_list[auction_product.auction_id] = auction_product
            end
        end

        -- 即使本页存在被跳过的坏 PB 行, 也按原始行 max_id 与 raw_count 推进分页, 防止提前截断漏载后续在售品
        if max_id and max_id > start_auction_id then
            start_auction_id = max_id
        end
        if page_rows < MAX_SEARCH_NUM then
            break
        end
    end

    Auctionmgr.load_finish = true
    return true
end

-- 到期成交: 有真实买家(buyer_uid>0)的到期商品按当前价cur_price成交, 行为对齐BuyAuctionProduct的买断分支
-- (DB CAS置CLOSE(3) + 成交日志入队), 成交日志由AddAuctionLog轮询落库并通知买卖双方
-- (卖家收cur_price-税, 买家收物品)。买家的钱在出价时已被game侧全额扣除, 此处不退款, 资金经成交日志闭环。
-- 返回false表示DB状态已非在售(异常路径), 调用方按原下架路径处理(其CAS同样失配并留痕, 不会重复发放钱货)
function Auctionmgr.DealExpireAuctionProduct(product_data)
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg then
        moon.error("Auctionmgr.DealExpireAuctionProduct auction_cfg not found")
        return false
    end

    product_data.state = AuctionDef.StateType.CLOSE
    local ret = Database.updateauctionproduct(context.addr_db_game, product_data.auction_id,
        { state = AuctionDef.StateType.ON_SALE }, { state = AuctionDef.StateType.CLOSE }, true)
    if ret ~= 1 then
        moon.error(string.format("Auctionmgr.DealExpireAuctionProduct CAS err = %s", json.pretty_encode(product_data)))
        return false
    end

    local short_scope <close> = lock_auction_log()

    local now_ts = moon.time()
    local auction_log = AuctionDef.newAuctionLogData()
    auction_log.auction_id = product_data.auction_id
    auction_log.config_id = product_data.config_id
    auction_log.uniqid = product_data.uniqid
    auction_log.item_data = product_data.item_data
    auction_log.deal_price = product_data.auction_data.cur_price
    auction_log.seller_uid = product_data.seller_uid
    auction_log.buyer_uid = product_data.auction_data.buyer_uid
    auction_log.auction_ts = now_ts
    if auction_cfg.service_charge then
        -- 向上取整
        auction_log.auction_tax = math.ceil(product_data.auction_data.cur_price * auction_cfg.service_charge /
            10000)
    end
    table.insert(Auctionmgr.add_auction_logs, auction_log)
    return true
end

function Auctionmgr.CheckEndts()
    local now_ts = moon.time()

    local scope <close> = lock_auction_data()

    if now_ts >= Auctionmgr.min_endts then
        local remove_auction_ids = {}
        for auction_id, end_ts in pairs(Auctionmgr.product_endts) do
            if now_ts >= end_ts then
                if Auctionmgr.product_list[auction_id] then
                    local product_data = Auctionmgr.product_list[auction_id]
                    if product_data.auction_data.buyer_uid > 0 then
                        -- 到期有真实买家: 按当前价成交, 不走下架退款
                        if not Auctionmgr.DealExpireAuctionProduct(product_data) then
                            -- 购买结算失败,依旧下架
                            product_data.state = AuctionDef.StateType.TAKE_DOWNING
                            Auctionmgr.take_down_auction_ids[auction_id] = product_data
                        end
                    else
                        product_data.state = AuctionDef.StateType.TAKE_DOWNING
                        Auctionmgr.take_down_auction_ids[auction_id] = product_data
                    end
                    table.insert(remove_auction_ids, auction_id)
                end
            else
                if Auctionmgr.min_endts < now_ts or Auctionmgr.min_endts > end_ts then
                    Auctionmgr.min_endts = end_ts
                end
            end
        end
        if table.size(remove_auction_ids) > 0 then
            -- 先摘除内存态，避免 Redis 清理异常时过期商品滞留导致每 3 秒重复结算/报错死循环
            for _, auction_id in pairs(remove_auction_ids) do
                Auctionmgr.product_list[auction_id] = nil
                Auctionmgr.product_endts[auction_id] = nil
            end
            -- 从 redis 商品表批量删除
            local ok, err = pcall(Database.RedisDelAuctionProductData, context.addr_db_redis, remove_auction_ids)
            if not ok then
                moon.error("Auctionmgr.CheckEndts RedisDelAuctionProductData failed:", tostring(err))
            end
        end
    end
end

function Auctionmgr.TakeDownProduct()
    if table.size(Auctionmgr.take_down_auction_ids) <= 0 then
        return
    end

    local now_ts = moon.time()
    for auction_id, product_data in pairs(Auctionmgr.take_down_auction_ids) do
        local ret = Database.updateauctionproduct(context.addr_db_game, auction_id,
            { state = AuctionDef.StateType.ON_SALE }, { state = AuctionDef.StateType.TAKE_DOWNING }, true)
        if ret ~= 1 then
            moon.error(string.format("Auctionmgr.TakeDownProduct err = %s", json.pretty_encode(product_data)))
        else
            -- 到期成交分流后此处商品必然无买家(buyer_uid=0), >0判断兜底防止给uid=0发退款垃圾
            if product_data.auction_data.buyer_uid > 0 then
                -- 给失败的买家退回邮件
                local wait_data = {
                    uid = product_data.auction_data.buyer_uid,
                    auction_id = product_data.auction_id,
                    config_id = product_data.config_id,
                    uniqid = product_data.uniqid,
                    price = product_data.auction_data.cur_price,
                    send_ts = now_ts,
                    win_uid = 0,
                }
                Database.RedisSetAuctionWaitMail(context.addr_db_redis, wait_data)
                context.send_user(product_data.auction_data.buyer_uid, "Auction.OnAuctionFailMail", wait_data)
            end

            -- 通知卖家商品已下架
            context.send_user(product_data.seller_uid, "Auction.OnAuctionTakeDownMail", product_data,
                AuctionDef.StateType.TAKE_DOWNING, false)
        end
    end
    Auctionmgr.take_down_auction_ids = {}
end

-- 通知异常按角色限频日志(不打印异常文本/整条日志/附件/SQL, 写日志失败亦不中断通知循环)
local NOTIFY_ERR_WINDOW_SEC = 10
local NOTIFY_ERR_MAX_PER_WINDOW = 5
local notify_err_rate = {
    seller = { win_ts = 0, count = 0, suppressed = 0 },
    buyer = { win_ts = 0, count = 0, suppressed = 0 },
}

local function log_notify_exception(role, auction_id, log_id)
    local ok_ts, now_ts = pcall(moon.time)
    if not ok_ts or type(now_ts) ~= "number" then
        now_ts = 0
    end
    local bucket = notify_err_rate[role]
    if not bucket then
        bucket = { win_ts = 0, count = 0, suppressed = 0 }
        notify_err_rate[role] = bucket
    end
    local suppressed_prev = 0
    if now_ts - bucket.win_ts >= NOTIFY_ERR_WINDOW_SEC then
        suppressed_prev = bucket.suppressed
        bucket.win_ts = now_ts
        bucket.count = 0
        bucket.suppressed = 0
    end
    if bucket.count < NOTIFY_ERR_MAX_PER_WINDOW then
        bucket.count = bucket.count + 1
        pcall(moon.error, string.format(
            "[Auctionmgr.AddAuctionLog] notify_exception role=%s auction_id=%s log_id=%s suppressed=%d",
            tostring(role), tostring(auction_id), tostring(log_id), suppressed_prev))
    else
        bucket.suppressed = bucket.suppressed + 1
    end
end

local function notify_auction_log_user(role, uid, cmd, trade_log, ...)
    local ok, sent = pcall(context.send_user, uid, cmd, trade_log, ...)
    if ok then
        -- sent == false/nil 沿用玩家离线等既有语义，不刷错误、不重试
        return
    end
    log_notify_exception(role, trade_log and trade_log.auction_id, trade_log and trade_log.log_id)
end

function Auctionmgr.AddAuctionLog()
    local short_scope <close> = lock_auction_log()

    if table.size(Auctionmgr.add_auction_logs) == 0 then
        return
    end

    for _, auction_log in pairs(Auctionmgr.add_auction_logs) do
        auction_log.log_id = Auctionmgr.now_log_id
        Database.addauctionlog(context.addr_db_game, auction_log)
        Auctionmgr.now_log_id = Auctionmgr.now_log_id + 1
    end
    for _, trade_log in pairs(Auctionmgr.add_auction_logs) do
        notify_auction_log_user("seller", trade_log.seller_uid, "Auction.OnAuctionLogSaleMail", trade_log, true)
        notify_auction_log_user("buyer", trade_log.buyer_uid, "Auction.OnAuctionLogBuyMail", trade_log)
    end
    Auctionmgr.add_auction_logs = {}
end

function Auctionmgr.AddAuctionProduct(req_data)
    if not Auctionmgr.load_finish or Auctionmgr.now_auction_id <= 0 then
        return 0
    end
    local product_data = req_data.product_data
    -- 先分配 auction_id 再落库: Database.addauctionproduct 内部是 moon.call, 会让出协程,
    -- 若把自增放在调用之后, 并发上架会分配相同 auction_id 触发主键冲突(mysql errno 1062)
    product_data.auction_id = Auctionmgr.now_auction_id
    Auctionmgr.now_auction_id = Auctionmgr.now_auction_id + 1
    -- 添加到交易行商品表
    local ret_rows = Database.addauctionproduct(context.addr_db_game, product_data, req_data.condition1,
        req_data.condition2, req_data.condition3, req_data.condition4, req_data.condition5, req_data.custom_conditions1,
        req_data.custom_condition2)
    if ret_rows <= 0 then
        return 0
    end

    local scope <close> = lock_auction_data()

    Auctionmgr.product_endts[product_data.auction_id] = product_data.end_ts
    if Auctionmgr.min_endts == 0 or Auctionmgr.min_endts > product_data.end_ts then
        Auctionmgr.min_endts = product_data.end_ts
    end
    Auctionmgr.product_list[product_data.auction_id] = product_data

    -- 添加到redis商品表
    Database.RedisSetAuctionProductData(context.addr_db_redis, product_data)

    return product_data.auction_id
end

-- 持久化待退款邮件记录(重试一次), 避免 Redis 瞬时抖动导致后续 OnAuctionFailMail 原子 HDEL 返回 0 造成永久漏退
local function persist_auction_wait_mail(wait_data)
    local ok = Database.RedisSetAuctionWaitMail(context.addr_db_redis, wait_data)
    if not ok then
        ok = Database.RedisSetAuctionWaitMail(context.addr_db_redis, wait_data)
    end
    if not ok then
        moon.error(string.format(
            "Auctionmgr persist_auction_wait_mail failed after retry uid=%s auction_id=%s price=%s win_uid=%s",
            tostring(wait_data.uid), tostring(wait_data.auction_id),
            tostring(wait_data.price), tostring(wait_data.win_uid)))
    end
    return ok
end

function Auctionmgr.BuyAuctionProduct(buyer_uid, auction_id, uniqid, buy_price)
    if not Auctionmgr.load_finish then
        return { code = ErrorCode.TradeProductNotExist }
    end
    
    local auction_cfg = GameCfg.TransactionConfig[2]
    if not auction_cfg then
        return { code = ErrorCode.TradeProductNotExist }
    end

    local scope <close> = lock_auction_data()

    if not Auctionmgr.product_list[auction_id] then
        return {code = ErrorCode.TradeProductNotExist}
    end
    local product_data = Auctionmgr.product_list[auction_id]
    local now_ts = moon.time()
    if now_ts >= product_data.end_ts then
        return { code = ErrorCode.TradeProductNotExist }
    end
    if product_data.uniqid ~= uniqid then
        return { code = ErrorCode.TradeProductNotExist }
    end
    if product_data.seller_uid == buyer_uid then
        return { code = ErrorCode.TradeBuyError }
    end
    if product_data.auction_data.buyer_uid == buyer_uid then
        return { code = ErrorCode.TradeBuyError }
    end
    -- 判断价格是否允许,最低价,向上取整
    -- 无人出价时允许按起拍价出价，已有出价者时按 cur_price * bid_percentage 计算最低加价
    local floor_price = product_data.auction_data.start_price
    if product_data.auction_data.buyer_uid > 0 and product_data.auction_data.cur_price > 0 then
        floor_price = math.ceil(product_data.auction_data.cur_price * auction_cfg.bid_percentage / 10000)
    end
    if floor_price > product_data.auction_data.buyout_price then
        floor_price = product_data.auction_data.buyout_price
    end
    if buy_price < floor_price then
        return { code = ErrorCode.BuyPriceTooLow }
    end
    local real_buy_price = buy_price
    if real_buy_price >= product_data.auction_data.buyout_price then
        real_buy_price = product_data.auction_data.buyout_price
    end

    -- 记录旧拍卖者,准备退回
    local old_buy_price = product_data.auction_data.cur_price
    local old_buyer_uid = product_data.auction_data.buyer_uid
    -- 更新拍卖数据
    product_data.auction_data.cur_price = real_buy_price
    product_data.auction_data.buyer_uid = buyer_uid
    if real_buy_price == product_data.auction_data.buyout_price then
        product_data.state = AuctionDef.StateType.CLOSE
    end
    if product_data.state == AuctionDef.StateType.ON_SALE
        and product_data.end_ts - now_ts < auction_cfg.auction_deadline
        and product_data.delay_cnt < auction_cfg.auction_postpone_maxtime then
        product_data.end_ts = product_data.end_ts + auction_cfg.postpone_extratime
        product_data.delay_cnt = product_data.delay_cnt + 1
        -- 同步到期检查表: CheckEndts按product_endts判定, 不同步会按原end_ts提前终止拍卖
        Auctionmgr.product_endts[product_data.auction_id] = product_data.end_ts
    end

    local function change_auction_record_log()
        local short_scope <close> = lock_auction_log()

        -- 添加交易日志到Auctionmgr.auction_logs
        if product_data.state == AuctionDef.StateType.CLOSE then
            local auction_log = AuctionDef.newAuctionLogData()
            auction_log.auction_id = product_data.auction_id
            auction_log.config_id = product_data.config_id
            auction_log.uniqid = product_data.uniqid
            auction_log.item_data = product_data.item_data
            auction_log.deal_price = product_data.auction_data.cur_price
            auction_log.seller_uid = product_data.seller_uid
            auction_log.buyer_uid = product_data.auction_data.buyer_uid
            auction_log.auction_ts = now_ts
            if auction_cfg.service_charge then
                -- 向上取整
                auction_log.auction_tax = math.ceil(product_data.auction_data.cur_price * auction_cfg.service_charge /
                    10000)
            end
            table.insert(Auctionmgr.add_auction_logs, auction_log)
        end
    end
    change_auction_record_log()

    local update_data = {
        end_ts = product_data.end_ts,
        delay_cnt = product_data.delay_cnt,
        cur_price = product_data.auction_data.cur_price,
        buyer_uid = product_data.auction_data.buyer_uid,
        state = product_data.state,
    }
    Database.updateauctionproduct(context.addr_db_game, product_data.auction_id, nil, update_data, false)
    if product_data.state == AuctionDef.StateType.CLOSE then
        Auctionmgr.product_endts[product_data.auction_id] = nil
        Auctionmgr.product_list[product_data.auction_id] = nil
        -- 删除从redis商品表
        Database.RedisDelAuctionProductData(context.addr_db_redis, { product_data.auction_id })
    else
        -- 修改到redis商品表
        Database.RedisSetAuctionProductData(context.addr_db_redis, product_data)
    end

    -- 给失败的买家退回邮件
    if old_buyer_uid > 0 then
        local wait_data = {
            uid = old_buyer_uid,
            auction_id = product_data.auction_id,
            config_id = product_data.config_id,
            uniqid = product_data.uniqid,
            price = old_buy_price,
            send_ts = now_ts,
            win_uid = buyer_uid,
        }
        persist_auction_wait_mail(wait_data)
        context.send_user(old_buyer_uid, "Auction.OnAuctionFailMail", wait_data)
    end

    return { code = ErrorCode.None, real_buy_price = real_buy_price, state = product_data.state }
end

function Auctionmgr.SellerDealAuctionLog(log_id)
    Database.updateauctionlog(context.addr_db_game, log_id, 1, nil)
end

function Auctionmgr.BuyerDealAuctionLog(log_id)
    Database.updateauctionlog(context.addr_db_game, log_id, nil, 1)
end

function Auctionmgr.TakeOffProduct(uid, auction_id)
    local scope <close> = lock_auction_data()

    if Auctionmgr.product_list[auction_id] then
        local product_data = Auctionmgr.product_list[auction_id]
        if product_data.seller_uid ~= uid then
            return ErrorCode.TradeProductNotSeller
        end

        -- 先同步执行 MySQL CAS 将 ON_SALE(1) 置为 TAKE_DOWNING(2)，防异步消息丢失导致永久僵尸商品
        local ret = Database.updateauctionproduct(context.addr_db_game, auction_id,
            { state = AuctionDef.StateType.ON_SALE }, { state = AuctionDef.StateType.TAKE_DOWNING }, true)
        if ret ~= 1 then
            moon.error(string.format("Auctionmgr.TakeOffProduct CAS err auction_id=%d uid=%d ret=%s",
                auction_id, uid, tostring(ret)))
            return ErrorCode.TradeTakeOffError
        end

        product_data.state = AuctionDef.StateType.TAKE_DOWNING

        if product_data.auction_data.buyer_uid > 0 then
            local now_ts = moon.time()
            -- 给失败的买家退回邮件
            local wait_data = {
                uid = product_data.auction_data.buyer_uid,
                auction_id = product_data.auction_id,
                config_id = product_data.config_id,
                uniqid = product_data.uniqid,
                price = product_data.auction_data.cur_price,
                send_ts = now_ts,
                win_uid = 0,
            }
            persist_auction_wait_mail(wait_data)
            context.send_user(product_data.auction_data.buyer_uid, "Auction.OnAuctionFailMail", wait_data)
        end

        context.send_user(product_data.seller_uid, "Auction.OnAuctionTakeDownMail", product_data,
            AuctionDef.StateType.TAKE_DOWNING, true)

        Auctionmgr.product_list[auction_id] = nil
        Auctionmgr.product_endts[auction_id] = nil
        -- 删除从redis商品表
        Database.RedisDelAuctionProductData(context.addr_db_redis, { auction_id })

        return ErrorCode.None
    end

    return ErrorCode.TradeProductNotExist
end

function Auctionmgr.GetAuctionNowInfos(auction_ids)
    local res = {}
    for auction_id, _ in pairs(auction_ids) do
        local product_data = Auctionmgr.product_list[auction_id]
        if product_data then
            res[auction_id] = product_data
        end
    end
    return res
end

function Auctionmgr.GMAuctionSetBan(uid, ban_end_ts)
    Database.setuserauctionbants(context.addr_db_game, uid, ban_end_ts)
    context.send_user(uid, "Auction.GMBanAuction", ban_end_ts)
    return true
end

function Auctionmgr.Shutdown()
    -- for _, n in pairs(context.rooms) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Auctionmgr

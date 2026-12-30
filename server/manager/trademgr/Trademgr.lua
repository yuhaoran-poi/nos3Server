local moon = require("moon")
local datetime = require("moon.datetime")
local socket = require("moon.socket")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local lock_trade_data = require("moon.queue")()
local lock_trade_log = require("moon.queue")()
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local protocol = require("common.protocol_pb")
local TradeDef = require("common.def.TradeDef")
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local jencode = json.encode
local jdecode = json.decode

---@type trademgr_context
local context = ...

local listenfd
local MAX_SEARCH_NUM = 1000
local GM_UID = 100
local DELAY_SALE_MAIL_TIME = 60 * 5 -- 5分钟后发送销售邮件
local DELAY_RECYCLE_TIME = 60 * 5 -- 5分钟后回收商品

---@class Trademgr
local Trademgr = {
    load_finish = false,
    now_trade_id = 0,
    now_log_id = 0,
    product_list = {},          -- 交易行商品简要信息
    trade_record_infos = {},  -- 交易行商品记录
    change_record_ids = {},   -- 交易行商品记录变更
    product_endts = {},       -- 商品id-过期时间
    min_endts = 0,             -- 最近过期时间
    take_down_trade_ids = {}, -- 交易行下架商品id
    change_product_num_state = {}, -- 交易行商品数量状态变更
    add_trade_logs = {},           -- 交易行商品日志添加
    wait_sale_mail_uids = {},      -- 等待发送销售邮件的uid列表
    wait_recycle_trades = {}, -- 等待回收商品id列表
}

local function is_valid_market(market)
    if type(market) ~= "table" or table.size(market) < 5 then
        return false
    end
    for i = 1, 5 do
        local v = market[i]
        if type(v) ~= "number" or math.tointeger(v) == nil then
            return false
        end
    end
    return true
end

local function collect_trade_records(id_set, tag)
    local record_list = {}
    local conditions_list = {}
    local attempted_ids = {}
    local missing_record, missing_conf, invalid_market = 0, 0, 0
    for config_id, _ in pairs(id_set) do
        local item_conf = GameCfg.Item[config_id]
        local record_data = Trademgr.trade_record_infos[config_id]
        if not record_data then
            missing_record = missing_record + 1
        elseif not item_conf then
            missing_conf = missing_conf + 1
        elseif not is_valid_market(item_conf.market) then
            invalid_market = invalid_market + 1
        else
            table.insert(record_list, record_data)
            table.insert(conditions_list, {
                math.tointeger(item_conf.market[1]),
                math.tointeger(item_conf.market[2]),
                math.tointeger(item_conf.market[3]),
                math.tointeger(item_conf.market[4]),
                math.tointeger(item_conf.market[5]),
            })
            attempted_ids[config_id] = 1
        end
    end
    if missing_record > 0 or missing_conf > 0 or invalid_market > 0 then
        moon.warn(string.format(
            "%s dropped invalid trade_record ids: missing_record=%d missing_conf=%d invalid_market=%d",
            tag, missing_record, missing_conf, invalid_market))
    end
    return record_list, conditions_list, attempted_ids
end

local function requeue_trade_record_ids(src_ids)
    local count = 0
    for config_id, _ in pairs(src_ids) do
        Trademgr.change_record_ids[config_id] = 1
        count = count + 1
    end
    return count
end

function Trademgr.Init()
    -- -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(3000) -- 每3秒检查一次
            if Trademgr.load_finish then
                local ok, err = xpcall(function()
                    Trademgr.CheckEndts()
                    Trademgr.UpdateChangeTradeRecords()
                    Trademgr.TakeDownProduct()
                    Trademgr.RecycleProduct()
                end, debug.traceback)
                if not ok then
                    moon.error("Trademgr.CheckEndts polling error:\n", err)
                end
            end
        end
    end)

    moon.async(function()
        while true do
            moon.sleep(1000) -- 每1秒检查一次
            if Trademgr.load_finish then
                local ok, err = xpcall(function()
                    Trademgr.UpdateProductNumState()
                    Trademgr.AddTradeLog()
                end, debug.traceback)
                if not ok then
                    moon.error("Trademgr.AddTradeLog polling error:\n", err)
                end
            end
        end
    end)

    -- GM回收补偿占位调用: (1, 2)为空时间窗口, 查不到任何回收记录, 不会打标记
    -- 事故补偿时改为真实成交时间区间(例: GmSetRecycleReturnFlag(1790000000, 1790100000))后重启mgr生效
    Trademgr.GmSetRecycleReturnFlag(1796337480, 1796378400)

    return true
end

function Trademgr.Start()
    Trademgr.now_trade_id = Database.getmaxtradeid(context.addr_db_game)
    if Trademgr.now_trade_id < 0 then
        moon.error("Trademgr.Start getmaxtradeid failed")
        return
    end
    if Trademgr.now_trade_id == 0 then
        Trademgr.now_trade_id = 1
    else
        Trademgr.now_trade_id = Trademgr.now_trade_id + 1
    end
    Trademgr.now_log_id = Database.getmaxtradelogid(context.addr_db_game)
    if Trademgr.now_log_id < 0 then
        moon.error("Trademgr.Start getmaxtradelogid failed")
        return
    end
    if Trademgr.now_log_id == 0 then
        Trademgr.now_log_id = 1
    else
        Trademgr.now_log_id = Trademgr.now_log_id + 1
    end

    local now_ts = moon.time()
    -- 从trade_record表中加载trade_record_infos
    local need_mod_record = {}
    local old_total_num_map = {}
    local start_config_id = 0
    while true do
        local trade_records = Database.gettraderecordseq(context.addr_db_game, start_config_id, MAX_SEARCH_NUM)
        if not trade_records or table.size(trade_records) <= 0 then
            moon.error("Trademgr.Start gettraderecordseq failed", start_config_id, MAX_SEARCH_NUM)
            break
        end
        for i = 1, table.size(trade_records) do
            local trade_record = trade_records[i]
            if trade_record.trade_config_id > start_config_id then
                start_config_id = trade_record.trade_config_id
            end

            old_total_num_map[trade_record.trade_config_id] = trade_record.now_total_num

            local new_record_data = TradeDef.newTradeRecordInfo()
            new_record_data.trade_config_id = trade_record.trade_config_id
            new_record_data.sale_num = trade_record.sale_num
            new_record_data.sale_total_price = trade_record.sale_total_price
            new_record_data.last_deal_price = trade_record.last_deal_price
            new_record_data.update_ts = trade_record.update_ts
            new_record_data.yes_sale_num = trade_record.yes_sale_num
            new_record_data.yes_sale_total_price = trade_record.yes_sale_total_price
            new_record_data.yes_average_price = trade_record.yes_average_price
            new_record_data.min_price = trade_record.min_price
            new_record_data.min_price_num = trade_record.min_price_num
            Trademgr.trade_record_infos[new_record_data.trade_config_id] = new_record_data

            local item_conf = GameCfg.Item[new_record_data.trade_config_id]
            if item_conf
                and is_valid_market(item_conf.market)
                and (trade_record.condition1 ~= item_conf.market[1]
                    or trade_record.condition2 ~= item_conf.market[2]
                    or trade_record.condition3 ~= item_conf.market[3]
                    or trade_record.condition4 ~= item_conf.market[4]
                    or trade_record.condition5 ~= item_conf.market[5]) then
                need_mod_record[new_record_data.trade_config_id] = 1
            end
        end

        if table.size(trade_records) < MAX_SEARCH_NUM then
            break
        end
    end

    -- 从trade_product表中加载trade_record_infos中的price_to_num
    local sold_out_trade_ids = {}
    local start_trade_id = 0
    while true do
        local trade_products = Database.gettradeproductwithnum(context.addr_db_game, start_trade_id,
            TradeDef.StateType.ON_SALE, MAX_SEARCH_NUM)
        if not trade_products or table.size(trade_products) <= 0 then
            moon.error("Trademgr.Start gettradeproductwithnum failed", start_trade_id, MAX_SEARCH_NUM)
            break
        end
        for i = 1, table.size(trade_products) do
            local trade_product = trade_products[i]
            if trade_product.trade_id > start_trade_id then
                start_trade_id = trade_product.trade_id
            end

            if trade_product.trade_data.now_num == 0 then
                -- 数量为0，认为是已售罄
                sold_out_trade_ids[trade_product.trade_id] = {
                    sale_num = trade_product.trade_data.sale_num,
                    now_num = trade_product.trade_data.now_num,
                    state = TradeDef.StateType.CLOSE,
                }
            else
                local need_recycle = false
                local item_conf = GameCfg.Item[trade_product.config_id]
                if item_conf
                    and item_conf.recycle
                    and item_conf.recycle >= trade_product.trade_data.single_price then
                    need_recycle = true
                end
                if now_ts >= trade_product.end_ts then
                    -- 已过期，应该下架
                    Trademgr.take_down_trade_ids[trade_product.trade_id] = {
                        config_id = trade_product.config_id,
                        state = TradeDef.StateType.TAKE_DOWNING,
                    }
                -- elseif need_recycle then
                --     Trademgr.wait_recycle_trades[trade_product.trade_id] = {
                --         trade_id = trade_product.trade_id,
                --         config_id = trade_product.config_id,
                --         total_num = trade_product.total_num,
                --         seller_uid = trade_product.seller_uid,
                --         end_ts = trade_product.end_ts,
                --         trade_data = {
                --             single_price = trade_product.trade_data.single_price,
                --             sale_num = trade_product.trade_data.sale_num,
                --             now_num = trade_product.trade_data.now_num,
                --         },
                --         state = TradeDef.StateType.ON_SALE,
                --     }
                else
                    if not Trademgr.trade_record_infos[trade_product.config_id] then
                        local new_record_data = TradeDef.newTradeRecordInfo()
                        new_record_data.trade_config_id = trade_product.config_id
                        new_record_data.update_ts = now_ts
                        Trademgr.trade_record_infos[trade_product.config_id] = new_record_data
                    end
                    local record_data = Trademgr.trade_record_infos[trade_product.config_id]
                    if not record_data.price_to_num[trade_product.trade_data.single_price] then
                        local new_price_data = TradeDef.newPriceAndNum()
                        new_price_data.price = trade_product.trade_data.single_price
                        new_price_data.now_num = 0
                        record_data.price_to_num[new_price_data.price] = new_price_data
                    end
                    local price_data = record_data.price_to_num[trade_product.trade_data.single_price]
                    price_data.now_num = price_data.now_num + trade_product.trade_data.now_num
                    table.insert(price_data.trade_id_list, trade_product.trade_id)
                    if price_data.price < record_data.min_price then
                        -- 更新最低价
                        record_data.min_price = price_data.price
                        need_mod_record[record_data.trade_config_id] = 1
                    end
                    Trademgr.product_endts[trade_product.trade_id] = trade_product.end_ts
                    if Trademgr.min_endts == 0 or Trademgr.min_endts > trade_product.end_ts then
                        Trademgr.min_endts = trade_product.end_ts
                    end
                    Trademgr.product_list[trade_product.trade_id] = {
                        trade_id = trade_product.trade_id,
                        config_id = trade_product.config_id,
                        total_num = trade_product.total_num,
                        seller_uid = trade_product.seller_uid,
                        end_ts = trade_product.end_ts,
                        trade_data = {
                            single_price = trade_product.trade_data.single_price,
                            sale_num = trade_product.trade_data.sale_num,
                            now_num = trade_product.trade_data.now_num,
                        },
                        state = TradeDef.StateType.ON_SALE,
                    }

                    if need_recycle then
                        Trademgr.wait_recycle_trades[trade_product.trade_id] = now_ts + DELAY_RECYCLE_TIME
                    end
                end
            end
        end

        if table.size(trade_products) < MAX_SEARCH_NUM then
            break
        end
    end

    -- moon.info(string.format("1 trade_record_infos=%s", json.pretty_encode(Trademgr.trade_record_infos)))
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local del_product_ids = {}
    for trade_id, sold_out_data in pairs(sold_out_trade_ids) do
        Database.updatetradeproduct(context.addr_db_game, trade_id, nil, sold_out_data, false)
        table.insert(del_product_ids, trade_id)
    end
    if table.size(del_product_ids) > 0 then
        Database.RedisDelProductData(context.addr_db_redis, del_product_ids)
    end

    for config_id, record_data in pairs(Trademgr.trade_record_infos) do
        local min_price_data = record_data.price_to_num[record_data.min_price]
        -- 最低价档位不存在、或该档位已无库存,都要重算:
        -- 否则 min_price 会一直停留在零库存档位上,出现 min_price 有值但 min_price_num=0 的错数据
        if not min_price_data or min_price_data.now_num <= 0 then
            record_data.min_price = 0
            record_data.min_price_num = 0

            for price, price_data in pairs(record_data.price_to_num) do
                -- 零库存档位不参与最低价竞争
                if price_data.now_num > 0
                    and (record_data.min_price == 0 or price < record_data.min_price) then
                    record_data.min_price = price
                    record_data.min_price_num = price_data.now_num
                end
            end
            -- 重算结果需落库，否则内存虽已修正，DB 仍停留在旧的 min_price/min_price_num
            need_mod_record[config_id] = 1
        else
            if record_data.min_price_num ~= min_price_data.now_num then
                record_data.min_price_num = min_price_data.now_num
                need_mod_record[config_id] = 1
            end
        end
        if not datetime.is_same_day(record_data.update_ts, now_ts) then
            Trademgr.UpdateSaleNum(record_data, now_ts)
            need_mod_record[config_id] = 1
        end

        -- 修复now_total_num
        local mod_num = 0
        if not need_mod_record[config_id] then
            if record_data.price_to_num
                and table.size(record_data.price_to_num) > 0 then
                for price, price_data in pairs(record_data.price_to_num) do
                    mod_num = mod_num + price_data.now_num
                end
                if not old_total_num_map[config_id] or mod_num ~= old_total_num_map[config_id] then
                    need_mod_record[config_id] = 1
                end
            else
                if old_total_num_map[config_id] and old_total_num_map[config_id] > 0 then
                    need_mod_record[config_id] = 1
                end
            end
        end
    end
    local record_list, conditions_list, attempted_ids = collect_trade_records(need_mod_record, "Trademgr.Start")
    if #record_list > 0 then
        if moon.DEBUG and moon.DEBUG() then
            moon.debug("Trademgr.Start updatetraderecordlist", "pending_count", #record_list)
        end
        local ok_call, ok_write, failed_ids = pcall(
            Database.updatetraderecordlist, context.addr_db_game, record_list, conditions_list)
        if not ok_call then
            local requeued = requeue_trade_record_ids(attempted_ids)
            moon.error(string.format(
                "Trademgr.Start updatetraderecordlist exception: attempted=%d requeued=%d",
                #record_list, requeued))
        elseif not ok_write then
            local to_requeue = (type(failed_ids) == "table" and next(failed_ids) ~= nil)
                and failed_ids or attempted_ids
            local requeued = requeue_trade_record_ids(to_requeue)
            moon.warn(string.format(
                "Trademgr.Start updatetraderecordlist failed: attempted=%d requeued=%d",
                #record_list, requeued))
        end
    end

    Trademgr.load_finish = true
    -- moon.info(string.format("2 trade_record_infos=%s", json.pretty_encode(Trademgr.trade_record_infos)))
    return true
end

-- GM回收补偿: 给时间段内被回收账号(GM_UID)低价回收的玩家商品打待返还标记(gm_return_sign: 0→1),
-- 玩家登录时由Trade.CheckGmRecycleReturn按seller_uid查标记并发返还邮件
-- 只更新gm_return_sign=0的记录, 重复执行幂等; (start_ts, end_ts)为事故成交时间区间
function Trademgr.GmSetRecycleReturnFlag(start_ts, end_ts)
    if not start_ts or not end_ts or start_ts <= 0 or end_ts <= start_ts then
        moon.error("param error: need <start_ts> <end_ts> (start<end, unix seconds)")
        return
    end
    local trade_log_ids = Database.gettradelogid_recycle(context.addr_db_game, GM_UID, start_ts, end_ts)
    if not trade_log_ids or #trade_log_ids == 0 then
        moon.info("GmSetRecycleReturnFlag no trade_log found", start_ts, end_ts)
        return
    end
    moon.info(string.format("GmSetRecycleReturnFlag range=%d~%d marked=%d", start_ts, end_ts, #trade_log_ids))
    -- 分批打标记(每批100条防单条SQL过长), 循环后必须补发不足100的余量, 否则漏标记录永远无法返还
    local write_log_ids = {}
    for _, trade_log_id in pairs(trade_log_ids) do
        table.insert(write_log_ids, trade_log_id)
        if #write_log_ids >= 100 then
            Database.updatetradelog_recycle_sign(context.addr_db_game, write_log_ids, 0, 1)
            write_log_ids = {}
        end
    end
    if #write_log_ids > 0 then
        Database.updatetradelog_recycle_sign(context.addr_db_game, write_log_ids, 0, 1)
    end
end

function Trademgr.UpdateSaleNum(record_data, now_ts)
    -- 设置昨日售价和销量,清空今日售价和销量
    record_data.yes_sale_num = 0
    record_data.yes_sale_total_price = 0
    record_data.yes_average_price = 0
    if datetime.past_day(record_data.update_ts, now_ts) == 1 then
        record_data.yes_sale_num = record_data.sale_num
        record_data.yes_sale_total_price = record_data.sale_total_price
        if record_data.sale_num > 0 then
            record_data.yes_average_price = record_data.sale_total_price / record_data.sale_num
        end
    end
    record_data.sale_num = 0
    record_data.sale_total_price = 0
    record_data.update_ts = now_ts
end

function Trademgr.ChangeTradeRecord(product_simple_data, defer_total_mark)
    if not Trademgr.trade_record_infos[product_simple_data.config_id] then
        return false
    end
    local record_data = Trademgr.trade_record_infos[product_simple_data.config_id]
    if not record_data.price_to_num[product_simple_data.trade_data.single_price] then
        moon.error(string.format("Trademgr.ChangeTradeRecord price not exist product_simple_data=%s",
            json.pretty_encode(product_simple_data)))
        moon.error(string.format("Trademgr.ChangeTradeRecord price not exist record_data.price_to_num=%s",
            json.pretty_encode(record_data.price_to_num)))
        return false
    end
    local price_data = record_data.price_to_num[product_simple_data.trade_data.single_price]
    local removed_positive = false
    for idx, cur_trade_id in pairs(price_data.trade_id_list) do
        if cur_trade_id == product_simple_data.trade_id then
            local remove_num = product_simple_data.trade_data.now_num
            price_data.now_num = price_data.now_num - remove_num
            table.remove(price_data.trade_id_list, idx)
            if remove_num > 0 then
                removed_positive = true
                if not defer_total_mark then
                    Trademgr.change_record_ids[record_data.trade_config_id] = 1
                end
            end
            break
        end
    end
    -- 该档位数量归零则立即从 price_to_num 移除，
    -- 否则零库存档位会残留在字典里，后续重算时被选为最低价，
    -- 产生 min_price 有值但 min_price_num=0 的错数据。
    if price_data.now_num <= 0 then
        record_data.price_to_num[product_simple_data.trade_data.single_price] = nil
    end
    if record_data.min_price == price_data.price then
        record_data.min_price_num = price_data.now_num
        Trademgr.change_record_ids[record_data.trade_config_id] = 1
    end
    if record_data.min_price_num <= 0 then
        record_data.min_price = 0
        record_data.price_to_num[product_simple_data.trade_data.single_price] = nil
        for price, value in pairs(record_data.price_to_num) do
            -- 零库存档位不参与最低价竞争
            if value.now_num > 0 and (record_data.min_price == 0 or record_data.min_price > price) then
                record_data.min_price = price
                record_data.min_price_num = value.now_num
            end
        end
        Trademgr.change_record_ids[record_data.trade_config_id] = 1
    end
    return removed_positive
end

function Trademgr.CheckEndts()
    local now_ts = moon.time()

    local scope <close> = lock_trade_data()

    if now_ts >= Trademgr.min_endts then
        -- local function change_trade_record(product_simple_data)
        --     if not Trademgr.trade_record_infos[product_simple_data.config_id] then
        --         return
        --     end
        --     local record_data = Trademgr.trade_record_infos[product_simple_data.config_id]
        --     if not record_data.price_to_num[product_simple_data.single_price] then
        --         return
        --     end
        --     local price_data = record_data.price_to_num[product_simple_data.single_price]
        --     for idx, cur_trade_id in pairs(price_data.trade_id_list) do
        --         if cur_trade_id == product_simple_data.trade_id then
        --             price_data.now_num = price_data.now_num - product_simple_data.now_num
        --             table.remove(price_data.trade_id_list, idx)
        --             break
        --         end
        --     end
        --     if record_data.min_price == price_data.price then
        --         record_data.min_price_num = price_data.now_num
        --         Trademgr.change_record_ids[record_data.trade_config_id] = 1
        --     end
        --     if record_data.min_price_num <= 0 then
        --         record_data.price_to_num[product_simple_data.single_price] = nil
        --         for price, value in pairs(record_data.price_to_num) do
        --             if record_data.min_price == 0 or record_data.min_price > price then
        --                 record_data.min_price = price
        --                 record_data.min_price_num = value.now_num
        --             end
        --         end
        --         Trademgr.change_record_ids[record_data.trade_config_id] = 1
        --     end
        -- end

        local remove_trade_ids = {}
        for trade_id, end_ts in pairs(Trademgr.product_endts) do
            if now_ts >= end_ts then
                local product_simple_data = Trademgr.product_list[trade_id]
                if product_simple_data then
                    Trademgr.take_down_trade_ids[trade_id] = {
                        config_id = product_simple_data.config_id,
                        state = TradeDef.StateType.TAKE_DOWNING,
                    }
                    Trademgr.ChangeTradeRecord(product_simple_data)
                    Trademgr.product_list[trade_id] = nil
                    Trademgr.wait_recycle_trades[trade_id] = nil
                else
                    moon.warn("CheckEndts orphan product_endts cleaned", "trade_id", trade_id)
                end
                table.insert(remove_trade_ids, trade_id)
            else
                if Trademgr.min_endts < now_ts or Trademgr.min_endts > end_ts then
                    Trademgr.min_endts = end_ts
                end
            end
        end
        if table.size(remove_trade_ids) > 0 then
            -- 先摘除内存态，避免 Redis 清理异常时过期记录滞留导致反复重试
            for _, trade_id in pairs(remove_trade_ids) do
                Trademgr.product_endts[trade_id] = nil
            end
            -- 从 redis 中批量删除商品
            local ok, err = pcall(Database.RedisDelProductData, context.addr_db_redis, remove_trade_ids)
            if not ok then
                moon.error("Trademgr.CheckEndts RedisDelProductData failed:", tostring(err))
            end
        end
    end
end

function Trademgr.UpdateChangeTradeRecords()
    local scope <close> = lock_trade_data()

    if next(Trademgr.change_record_ids) == nil then
        return
    end

    -- 先在原集合上完整收集，避免收集阶段抛错提前丢失标记；
    -- 仅在准备调用数据库前切换集合，确保写库挂起期间新产生的脏标不被清空。
    local record_list, conditions_list, attempted_ids = collect_trade_records(
        Trademgr.change_record_ids, "Trademgr.UpdateChangeTradeRecords")
    if #record_list == 0 then
        Trademgr.change_record_ids = {}
        return
    end

    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Trademgr.UpdateChangeTradeRecords updatetraderecordlist", "pending_count", #record_list)
    end

    Trademgr.change_record_ids = {}

    local ok_call, ok_write, failed_ids = pcall(
        Database.updatetraderecordlist, context.addr_db_game, record_list, conditions_list)
    if ok_call and ok_write then
        return
    end

    local to_requeue
    local fail_kind
    if not ok_call then
        to_requeue = attempted_ids
        fail_kind = "flush_exception"
    else
        to_requeue = (type(failed_ids) == "table" and next(failed_ids) ~= nil)
            and failed_ids or attempted_ids
        fail_kind = "batch_write_failed"
    end
    local requeued = requeue_trade_record_ids(to_requeue)
    moon.warn(string.format(
        "Trademgr.UpdateChangeTradeRecords %s: attempted=%d requeued=%d",
        fail_kind, #record_list, requeued))
end

function Trademgr.TakeDownProduct()
    if table.size(Trademgr.take_down_trade_ids) <= 0 then
        return
    end

    local select_num = 0
    local select_trade_ids = {}
    for trade_id, _ in pairs(Trademgr.take_down_trade_ids) do
        table.insert(select_trade_ids, trade_id)
        select_num = select_num + 1
        if select_num > 100 then
            break
        end
    end
    if select_num > 0 then
        -- 同步刷入本次待下架商品的待落库数量/状态变更(need_ret=true),
        -- 避免 db_game 连接池(poolsize=5)下异步 UPDATE 与后续 SELECT 落到不同连接并发执行导致读到旧 now_num
        local pending_updates = {}
        do
            local short_scope <close> = lock_trade_log()
            for _, trade_id in ipairs(select_trade_ids) do
                if Trademgr.change_product_num_state[trade_id] then
                    pending_updates[trade_id] = Trademgr.change_product_num_state[trade_id]
                    Trademgr.change_product_num_state[trade_id] = nil
                end
            end
        end
        for trade_id, change_data in pairs(pending_updates) do
            Database.updatetradeproduct(context.addr_db_game, trade_id, nil, change_data, true)
        end
        local trade_products = Database.gettradeproductwithids(context.addr_db_game, select_trade_ids)
        if trade_products and table.size(trade_products) > 0 then
            local close_trade_ids = {}
            local take_down_ids = {}
            local take_down_products = {}
            for _, trade_product in pairs(trade_products) do
                if trade_product.trade_data.now_num == 0 then
                    -- 数量为0，认为是已售罄
                    table.insert(close_trade_ids, trade_product.trade_id)
                else
                    -- 数量不为0，认为是未售罄, 剩余商品返还给卖家
                    table.insert(take_down_ids, trade_product.trade_id)
                    table.insert(take_down_products, trade_product)
                end
            end
            if table.size(close_trade_ids) > 0 then
                Database.updatetradeproductwithids(context.addr_db_game, close_trade_ids,
                    { state = TradeDef.StateType.ON_SALE }, { state = TradeDef.StateType.CLOSE }
                )
            end
            if table.size(take_down_ids) > 0 then
                Database.updatetradeproductwithids(context.addr_db_game, take_down_ids,
                    { state = TradeDef.StateType.ON_SALE }, { state = TradeDef.StateType.TAKE_DOWNING }
                )
            end
            for _, trade_id in ipairs(select_trade_ids) do
                Trademgr.take_down_trade_ids[trade_id] = nil
            end
            for _, trade_product in pairs(take_down_products) do
                -- 通知卖家商品已下架
                if trade_product.seller_uid ~= GM_UID then
                    context.send_user(trade_product.seller_uid, "Trade.OnTradeTakeDownMail", trade_product,
                        TradeDef.StateType.TAKE_DOWNING, false)
                end
            end
        elseif trade_products ~= nil then
            -- 查询成功但无在售记录（可能已售罄/已下架），清理 take_down_trade_ids 避免永久重试
            for _, trade_id in ipairs(select_trade_ids) do
                Trademgr.take_down_trade_ids[trade_id] = nil
            end
        end
    end
end

-- 延迟回收: wait_recycle_trades[trade_id]=回收时刻(上架时now+DELAY_RECYCLE_TIME)
-- 延迟期间商品正常在售(可被购买/可主动下架/可到期下架), 到期时剩余数量按上架单价卖给GM_UID
-- 商品已不在product_list(买完/下架/到期)则跳过, 由对应链路自行收尾
function Trademgr.RecycleProduct()
    if table.size(Trademgr.wait_recycle_trades) <= 0 then
        return
    end

    local scope <close> = lock_trade_data()
    local short_scope <close> = lock_trade_log()

    local now_ts = moon.time()
    -- 收集回收时刻已到的商品id(先收集再处理, 避免遍历时修改wait_recycle_trades)
    local now_recycle_trade_ids = {}
    for trade_id, recycle_ts in pairs(Trademgr.wait_recycle_trades) do
        if recycle_ts <= now_ts then
            table.insert(now_recycle_trade_ids, trade_id)
        end
    end

    local del_redis_ids = {}
    for _, trade_id in pairs(now_recycle_trade_ids) do
        Trademgr.wait_recycle_trades[trade_id] = nil

        local product_simple_data = Trademgr.product_list[trade_id]
        if product_simple_data and product_simple_data.trade_data.now_num > 0 then
            local recycle_num = product_simple_data.trade_data.now_num

            -- 剩余数量全部归零并CLOSE(由UpdateProductNumState落库)
            Trademgr.change_product_num_state[trade_id] = {
                sale_num = product_simple_data.trade_data.sale_num + recycle_num,
                now_num = 0,
                state = TradeDef.StateType.CLOSE,
            }

            -- GM按上架单价回收剩余数量的成交日志(由AddTradeLog落库)
            -- 卖家非GM_UID, 会走wait_sale_mail_uids销售收款邮件链路收到货款
            local trade_log = TradeDef.newTradeLogData()
            trade_log.trade_id = trade_id
            trade_log.config_id = product_simple_data.config_id
            trade_log.deal_num = recycle_num
            trade_log.deal_price = product_simple_data.trade_data.single_price
            trade_log.seller_uid = product_simple_data.seller_uid
            trade_log.buyer_uid = GM_UID
            trade_log.trade_ts = now_ts
            -- 计算税费
            local trade_cfg = GameCfg.TransactionConfig[1]
            if trade_cfg and trade_cfg.service_charge then
                -- 向上取整
                trade_log.trade_tax = math.ceil(trade_log.deal_price * trade_log.deal_num * trade_cfg.service_charge / 10000)
            end
            table.insert(Trademgr.add_trade_logs, trade_log)

            -- 摘除内存并扣价格档统计, 与CheckEndts到期摘除同一口径
            Trademgr.ChangeTradeRecord(product_simple_data)
            Trademgr.product_endts[trade_id] = nil
            Trademgr.product_list[trade_id] = nil
            table.insert(del_redis_ids, trade_id)
        end
    end

    if #del_redis_ids > 0 then
        -- 从redis中删除商品
        Database.RedisDelProductData(context.addr_db_redis, del_redis_ids)
        moon.info("RecycleProduct", "recycled", #del_redis_ids)
    end

    -- for trade_id, trade_product in pairs(Trademgr.wait_recycle_trades) do
    --     Trademgr.change_product_num_state[trade_id] = {
    --         sale_num = trade_product.trade_data.sale_num + trade_product.trade_data.now_num,
    --         now_num = 0,
    --         state = TradeDef.StateType.CLOSE,
    --     }

    --     -- 添加交易日志到Trademgr.trade_logs
    --     local trade_log = TradeDef.newTradeLogData()
    --     trade_log.trade_id = trade_product.trade_id
    --     trade_log.config_id = trade_product.config_id
    --     trade_log.deal_num = trade_product.trade_data.now_num
    --     trade_log.deal_price = trade_product.trade_data.single_price
    --     trade_log.seller_uid = trade_product.seller_uid
    --     trade_log.buyer_uid = GM_UID
    --     trade_log.trade_ts = now_ts
    --     -- 计算税费
    --     local trade_cfg = GameCfg.TransactionConfig[1]
    --     if trade_cfg and trade_cfg.service_charge then
    --         -- 向上取整
    --         trade_log.trade_tax = math.ceil(trade_log.deal_price * trade_log.deal_num * trade_cfg.service_charge / 10000)
    --     end
    --     table.insert(Trademgr.add_trade_logs, trade_log)
    -- end

    -- Trademgr.wait_recycle_trades = {}
end

function Trademgr.UpdateProductNumState()
    local short_scope <close> = lock_trade_log()

    if table.size(Trademgr.change_product_num_state) == 0 then
        return
    end

    for trade_id, change_data in pairs(Trademgr.change_product_num_state) do
        Database.updatetradeproduct(context.addr_db_game, trade_id, nil, change_data, false)
    end
    Trademgr.change_product_num_state = {}
end

function Trademgr.AddTradeLog()
    local short_scope <close> = lock_trade_log()

    if table.size(Trademgr.add_trade_logs) == 0 and table.size(Trademgr.wait_sale_mail_uids) == 0 then
        return
    end

    local now_ts = moon.time()
    for _, trade_log in pairs(Trademgr.add_trade_logs) do
        trade_log.log_id = Trademgr.now_log_id
        Database.addtradelog(context.addr_db_game, trade_log)
        Trademgr.now_log_id = Trademgr.now_log_id + 1
    end
    for _, trade_log in pairs(Trademgr.add_trade_logs) do
        if trade_log.seller_uid ~= GM_UID then
            -- context.send_user(trade_log.seller_uid, "Trade.OnTradeLogSaleMail", trade_log, true)
            if not Trademgr.wait_sale_mail_uids[trade_log.seller_uid] then
                Trademgr.wait_sale_mail_uids[trade_log.seller_uid] = now_ts
            end
        end
        context.send_user(trade_log.buyer_uid, "Trade.OnTradeAddLog", trade_log)
    end
    Trademgr.add_trade_logs = {}

    -- 通知已经等待了DELAY_SALE_MAIL_TIME秒的卖家发送销售邮件
    local already_send_uids = {}
    for uid, wait_ts in pairs(Trademgr.wait_sale_mail_uids) do
        if now_ts - wait_ts >= DELAY_SALE_MAIL_TIME then
            context.send_user(uid, "Trade.OnNotifySaleMail")
            table.insert(already_send_uids, uid)
        end
    end
    for _, uid in ipairs(already_send_uids) do
        Trademgr.wait_sale_mail_uids[uid] = nil
    end
end

function Trademgr.GmAddTradeProduct(req_data)
    local item_conf = GameCfg.Item[req_data.product_data.config_id]
    if not item_conf then
        return 0
    end

    req_data.uid = GM_UID
    req_data.product_data.seller_uid = GM_UID
    if table.size(item_conf.market) >= 1 then
        req_data.condition1 = item_conf.market[1]
    end
    if table.size(item_conf.market) >= 2 then
        req_data.condition2 = item_conf.market[2]
    end
    if table.size(item_conf.market) >= 3 then
        req_data.condition3 = item_conf.market[3]
    end
    if table.size(item_conf.market) >= 4 then
        req_data.condition4 = item_conf.market[4]
    end
    if table.size(item_conf.market) >= 5 then
        req_data.condition5 = item_conf.market[5]
    end

    return Trademgr.AddTradeProduct(req_data)
end

function Trademgr.AddTradeProduct(req_data)
    if not Trademgr.load_finish or Trademgr.now_trade_id <= 0 then
        return 0
    end
    local product_data = req_data.product_data
    -- 先分配 trade_id 再落库: Database.addtradeproduct 内部是 moon.call, 会让出协程。
    -- 若把自增放在调用之后, 并发寄售的两个请求会读到同一个 trade_id,
    -- 第二条 INSERT 触发主键冲突(mysql errno 1062 Duplicate entry)
    product_data.trade_id = Trademgr.now_trade_id
    Trademgr.now_trade_id = Trademgr.now_trade_id + 1
    -- 添加到交易行商品表
    local ret_rows = Database.addtradeproduct(context.addr_db_game, product_data, req_data.condition1, req_data.condition2,
        req_data.condition3, req_data.condition4, req_data.condition5)
    if ret_rows <= 0 then
        return 0
    end

    local scope <close> = lock_trade_data()

    local now_ts = moon.time()

    local need_recycle = false
    local item_conf = GameCfg.Item[product_data.config_id]
    if item_conf
        and item_conf.recycle
        and item_conf.recycle >= product_data.trade_data.single_price then
        need_recycle = true
    end
    if need_recycle then
        -- Trademgr.wait_recycle_trades[product_data.trade_id] = {
        --     trade_id = product_data.trade_id,
        --     config_id = product_data.config_id,
        --     total_num = product_data.total_num,
        --     seller_uid = product_data.seller_uid,
        --     end_ts = product_data.end_ts,
        --     trade_data = {
        --         single_price = product_data.trade_data.single_price,
        --         sale_num = product_data.trade_data.sale_num,
        --         now_num = product_data.trade_data.now_num,
        --     },
        --     state = TradeDef.StateType.ON_SALE,
        -- }
        -- return product_data.trade_id
        Trademgr.wait_recycle_trades[product_data.trade_id] = now_ts + DELAY_RECYCLE_TIME
    end

    Trademgr.product_endts[product_data.trade_id] = product_data.end_ts
    if Trademgr.min_endts == 0 or Trademgr.min_endts > product_data.end_ts then
        Trademgr.min_endts = product_data.end_ts
    end
    Trademgr.product_list[product_data.trade_id] = {
        trade_id = product_data.trade_id,
        config_id = product_data.config_id,
        total_num = product_data.total_num,
        seller_uid = product_data.seller_uid,
        end_ts = product_data.end_ts,
        trade_data = {
            single_price = product_data.trade_data.single_price,
            sale_num = product_data.trade_data.sale_num,
            now_num = product_data.trade_data.now_num,
        },
        state = TradeDef.StateType.ON_SALE,
    }

    if not Trademgr.trade_record_infos[product_data.config_id] then
        local new_record_data = TradeDef.newTradeRecordInfo()
        new_record_data.trade_config_id = product_data.config_id
        new_record_data.update_ts = now_ts
        Trademgr.trade_record_infos[product_data.config_id] = new_record_data
    end
    local record_data = Trademgr.trade_record_infos[product_data.config_id]
    if not datetime.is_same_day(record_data.update_ts, now_ts) then
        -- 设置昨日售价和销量,清空今日售价和销量
        Trademgr.UpdateSaleNum(record_data, now_ts)
    end

    if not record_data.price_to_num[product_data.trade_data.single_price] then
        local new_price_data = TradeDef.newPriceAndNum()
        new_price_data.price = product_data.trade_data.single_price
        new_price_data.now_num = 0
        record_data.price_to_num[new_price_data.price] = new_price_data
    end
    local price_data = record_data.price_to_num[product_data.trade_data.single_price]
    price_data.now_num = price_data.now_num + product_data.total_num
    table.insert(price_data.trade_id_list, product_data.trade_id)
    if record_data.min_price == 0 or record_data.min_price > price_data.price then
        record_data.min_price = price_data.price
    end
    if record_data.price_to_num[record_data.min_price] then
        record_data.min_price_num = record_data.price_to_num[record_data.min_price].now_num
    else
        moon.error("AddTradeProduct min_price not found", record_data.min_price)
        moon.error(string.format("AddTradeProduct record_data=%s", json.pretty_encode(record_data)))
    end

    -- 添加到交易行商品分类表
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Trademgr.AddTradeProduct", "trade_id", product_data.trade_id,
            "config_id", product_data.config_id,
            "min_price", record_data.min_price,
            "min_price_num", record_data.min_price_num)
    end
    Database.updatetraderecord(context.addr_db_game, record_data, req_data.condition1, req_data.condition2,
        req_data.condition3, req_data.condition4, req_data.condition5)
    -- 添加到redis商品表
    Database.RedisSetProductData(context.addr_db_redis, product_data)

    return product_data.trade_id
end

function Trademgr.GetTradeRecordInfo(config_id)
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("GetTradeRecordInfo", "config_id", config_id)
    end
    if not Trademgr.load_finish then
        return nil
    end

    local scope <close> = lock_trade_data()

    if not Trademgr.trade_record_infos[config_id] then
        return nil
    end
    return Trademgr.trade_record_infos[config_id]
end

-- 按trade_id批量校验在售商品(mgr内存为权威, 供game侧登录对账CheckData使用)
-- 只返回入参中仍在售的商品数据(逐个哈希查找O(1), 不遍历全量product_list)
-- 已知缺口(有意取舍): mgr有而玩家列表无的商品(上架RPC成功但game侧未记录/进程崩溃丢快照)不会被补录,
-- 出现该类问题时需升级为seller_uid反向索引方案
function Trademgr.GetOnSaleProductsByIds(trade_ids)
    if not Trademgr.load_finish then
        return nil
    end
    -- 防御: 入参nil/非表(跨节点序列化异常等)返回空表, 不让ipairs(nil)炸掉mgr协程
    if type(trade_ids) ~= "table" then
        return {}
    end

    local scope <close> = lock_trade_data()

    local product_datas = {}
    for _, trade_id in ipairs(trade_ids) do
        local product_data = Trademgr.product_list[trade_id]
        if product_data then
            table.insert(product_datas, product_data)
        end
    end
    return product_datas
end

function Trademgr.BuyTradeProduct(buyer_uid, config_id, buy_num, buy_max_price, lock_coin_num)
    if not Trademgr.load_finish then
        return {code = ErrorCode.TradeProductNotExist}
    end

    local scope <close> = lock_trade_data()

    if not Trademgr.trade_record_infos[config_id] then
        return { code = ErrorCode.TradeProductNotExist }
    end
    local record_info = Trademgr.trade_record_infos[config_id]
    if record_info.min_price > buy_max_price then
        return { code = ErrorCode.TradePriceTooHigh }
    end
    if next(record_info.price_to_num) == nil then
        return {code = ErrorCode.TradeProductNumZero}
    end
    -- 仅收集不高于 buy_max_price 的价格档位再升序排序（保留原空表/全超限早退语义）
    local price_list = {}
    local price_n = 0
    for price, _ in pairs(record_info.price_to_num) do
        if price <= buy_max_price then
            price_n = price_n + 1
            price_list[price_n] = price
        end
    end
    if price_n > 1 then
        table.sort(price_list)
    end

    -- 从低到高遍历价格, 凑足buy_num数量, 单价不高于buy_max_price, 总价不高于lock_coin_num
    local now_ts = moon.time()
    local remain_coin = lock_coin_num
    local total_real_buy_num = 0
    local buy_list = {}
    for _, price in ipairs(price_list) do
        if price > buy_max_price or total_real_buy_num >= buy_num then
            break
        end
        local price_data = record_info.price_to_num[price]
        if price_data.now_num > 0 then
            local can_buy_num = math.min(price_data.now_num, math.floor(remain_coin / price))
            can_buy_num = math.min(can_buy_num, buy_num - total_real_buy_num)
            if can_buy_num > 0 then
                for _, trade_id in pairs(price_data.trade_id_list) do
                    local product_data = Trademgr.product_list[trade_id]
                    if product_data and product_data.trade_data.now_num > 0 and product_data.end_ts > now_ts then
                        local cur_num = math.min(can_buy_num, product_data.trade_data.now_num)
                        table.insert(buy_list, {
                            trade_id = trade_id,
                            seller_uid = product_data.seller_uid,
                            buyer_uid = buyer_uid,
                            price = price,
                            num = cur_num,
                        })
                        total_real_buy_num = total_real_buy_num + cur_num
                        remain_coin = remain_coin - price * cur_num
                        can_buy_num = can_buy_num - cur_num
                    end
                    if can_buy_num <= 0 then
                        break
                    end
                end
            else
                break
            end
        end
    end

    if remain_coin < 0 or total_real_buy_num > buy_num or table.size(buy_list) <= 0 then
        return {code = ErrorCode.TradeBuyError}
    end

    local function change_trade_record_log(product_data, buy_data, now_ts)
        local short_scope <close> = lock_trade_log()

        -- 添加交易变更数据到Trademgr.change_product_num_state
        local change_data = {
            sale_num = product_data.trade_data.sale_num,
            now_num = product_data.trade_data.now_num,
        }
        if product_data.state == TradeDef.StateType.CLOSE then
            change_data.state = TradeDef.StateType.CLOSE
        end
        Trademgr.change_product_num_state[product_data.trade_id] = change_data

        -- 添加交易日志到Trademgr.trade_logs
        local trade_log = TradeDef.newTradeLogData()
        trade_log.trade_id = product_data.trade_id
        trade_log.config_id = product_data.config_id
        trade_log.deal_num = buy_data.num
        trade_log.deal_price = buy_data.price
        trade_log.seller_uid = product_data.seller_uid
        trade_log.buyer_uid = buyer_uid
        trade_log.trade_ts = now_ts
        -- 计算税费
        local trade_cfg = GameCfg.TransactionConfig[1]
        if trade_cfg and trade_cfg.service_charge then
            -- 向上取整
            trade_log.trade_tax = math.ceil(trade_log.deal_price * trade_log.deal_num * trade_cfg.service_charge / 10000)
        end
        table.insert(Trademgr.add_trade_logs, trade_log)
    end
    -- 根据buy_list修改Trademgr.product_list, Trademgr.product_list和record_info数据
    local is_min_price_sold_out = false
    if not datetime.is_same_day(record_info.update_ts, now_ts) then
        Trademgr.UpdateSaleNum(record_info, now_ts)
    end
    for _, buy_data in ipairs(buy_list) do
        local product_data = Trademgr.product_list[buy_data.trade_id]
        if product_data then
            product_data.trade_data.sale_num = product_data.trade_data.sale_num + buy_data.num
            product_data.trade_data.now_num = product_data.trade_data.now_num - buy_data.num
            if product_data.trade_data.now_num <= 0 then
                product_data.state = TradeDef.StateType.CLOSE
            end

            change_trade_record_log(product_data, buy_data, now_ts)

            record_info.sale_num = record_info.sale_num + buy_data.num
            record_info.sale_total_price = record_info.sale_total_price + buy_data.price * buy_data.num
            record_info.last_deal_price = buy_data.price
            local price_data = record_info.price_to_num[buy_data.price]
            if price_data then
                price_data.now_num = price_data.now_num - buy_data.num
                if price_data.now_num <= 0 then
                    is_min_price_sold_out = true
                    record_info.min_price = 0
                    record_info.min_price_num = 0
                    record_info.price_to_num[buy_data.price] = nil
                else
                    is_min_price_sold_out = false
                    record_info.min_price = price_data.price
                    record_info.min_price_num = price_data.now_num
                    if product_data.state == TradeDef.StateType.CLOSE then
                        for idx, trade_id in pairs(price_data.trade_id_list) do
                            if trade_id == buy_data.trade_id then
                                table.remove(price_data.trade_id_list, idx)
                                break
                            end
                        end
                    end
                end
            end

            if product_data.state == TradeDef.StateType.CLOSE then
                Trademgr.product_endts[buy_data.trade_id] = nil
                Trademgr.product_list[buy_data.trade_id] = nil
                Trademgr.wait_recycle_trades[buy_data.trade_id] = nil
                -- 从redis中删除商品
                Database.RedisDelProductData(context.addr_db_redis, { buy_data.trade_id })
            else
                -- 修改redis中的商品，转换为嵌套格式
                -- local redis_product_data = {
                --     trade_id = product_data.trade_id,
                --     config_id = product_data.config_id,
                --     total_num = product_data.total_num,
                --     seller_uid = product_data.seller_uid,
                --     end_ts = product_data.end_ts,
                --     trade_data = {
                --         single_price = product_data.trade_data.single_price,
                --         sale_num = product_data.trade_data.sale_num,
                --         now_num = product_data.trade_data.now_num,
                --     },
                --     state = product_data.state,
                -- }
                -- Database.RedisSetProductData(context.addr_db_redis, redis_product_data)
                Database.RedisSetProductData(context.addr_db_redis, product_data)
            end
        end
    end
    -- 修改交易行商品分类表
    if is_min_price_sold_out then
        for price, price_data in pairs(record_info.price_to_num) do
            -- 零库存档位不参与最低价竞争
            if price_data.now_num > 0 and (record_info.min_price == 0 or record_info.min_price > price) then
                record_info.min_price = price
                record_info.min_price_num = price_data.now_num
            end
        end
    end
    local item_conf = GameCfg.Item[config_id]
    if item_conf and table.size(item_conf.market) >= 5
        and item_conf.market[1] and item_conf.market[2] and item_conf.market[3]
        and item_conf.market[4] and item_conf.market[5] then
        if moon.DEBUG and moon.DEBUG() then
            moon.debug("Trademgr.BuyTradeProduct", "config_id", config_id,
                "buy_num", buy_num, "total_real_buy_num", total_real_buy_num,
                "min_price", record_info.min_price, "min_price_num", record_info.min_price_num)
        end
        Database.updatetraderecord(context.addr_db_game, record_info, item_conf.market[1], item_conf.market[2],
            item_conf.market[3], item_conf.market[4], item_conf.market[5])
    end

    local res = {
        total_real_buy_num = total_real_buy_num,
        remain_coin = remain_coin,
        buy_list = buy_list,
    }
    return {code = ErrorCode.None, data = res}
end

function Trademgr.UserDealTradeLog(log_id)
    Database.updatetradelog(context.addr_db_game, log_id, 1)
end

function Trademgr.UserDealTradeLogList(log_ids)
    if log_ids and #log_ids > 0 then
        moon.info("UserDealTradeLogList", "count", #log_ids)
        Database.updatetradeloglist(context.addr_db_game, log_ids, 1)
    end
end

function Trademgr.NotifyAlreadySendSaleMail(seller_uid)
    local short_scope <close> = lock_trade_log()

    moon.info("NotifyAlreadySendSaleMail seller_uid", seller_uid)
    Trademgr.wait_sale_mail_uids[seller_uid] = nil
end

function Trademgr.GmTakeOffProduct(trade_id)
    local scope <close> = lock_trade_data()

    if Trademgr.product_list[trade_id] then
        local product_simple_data = Trademgr.product_list[trade_id]
        if product_simple_data.seller_uid ~= GM_UID then
            return ErrorCode.TradeProductNotSeller
        end
        local removed_positive = Trademgr.ChangeTradeRecord(product_simple_data, true)
        Trademgr.product_list[trade_id] = nil
        Trademgr.product_endts[trade_id] = nil
        -- 从redis中删除商品
        Database.RedisDelProductData(context.addr_db_redis, { trade_id })

        local trade_products = Database.gettradeproductwithids(context.addr_db_game, { trade_id })
        if trade_products and #trade_products == 1 then
            local trade_product = trade_products[1]
            -- GM_UID主动下架
            local ret = Database.updatetradeproduct(context.addr_db_game, trade_product.trade_id,
                { state = TradeDef.StateType.ON_SALE }, { state = TradeDef.StateType.TAKE_DOWNED }, true)
            if ret ~= 1 then
                moon.error(string.format("GmTakeOffProduct err = %s", json.pretty_encode(trade_product)))
                return ErrorCode.TradeProductNotExist
            end
            if removed_positive then
                Trademgr.change_record_ids[product_simple_data.config_id] = 1
            end
            return ErrorCode.None
        end
    end

    return ErrorCode.TradeProductNotExist
end

function Trademgr.TakeOffProduct(uid, trade_id)
    local scope <close> = lock_trade_data()

    local product_simple_data = Trademgr.product_list[trade_id]
    if not product_simple_data then
        return ErrorCode.TradeProductNotExist
    end
    if product_simple_data.seller_uid ~= uid then
        return ErrorCode.TradeProductNotSeller
    end
    if not product_simple_data.trade_data or product_simple_data.trade_data.now_num <= 0 then
        return ErrorCode.TradeProductNotExist
    end

    moon.debug(string.format("TakeOffProduct trade_id=%d now_num=%d sale_num=%d",
        trade_id, product_simple_data.trade_data.now_num, product_simple_data.trade_data.sale_num))

    -- 先摘除该商品的待异步写库记录，防旧状态覆盖 CAS 结果（严格锁序：lock_trade_data -> lock_trade_log）
    local pending_change = nil
    do
        local short_scope <close> = lock_trade_log()
        pending_change = Trademgr.change_product_num_state[trade_id]
        Trademgr.change_product_num_state[trade_id] = nil
    end

    -- 同步执行 MySQL CAS 将 ON_SALE(1) 置为 TAKE_DOWNING(2) 并写入权威 sale_num/now_num，防刷道具和僵尸商品
    local ret = Database.updatetradeproduct(context.addr_db_game, trade_id,
        { state = TradeDef.StateType.ON_SALE },
        {
            state = TradeDef.StateType.TAKE_DOWNING,
            sale_num = product_simple_data.trade_data.sale_num,
            now_num = product_simple_data.trade_data.now_num,
        }, true)
    if ret ~= 1 then
        -- CAS 失败时恢复刚才摘除的待写记录(避免丢失尚未落库的部分成交 sale_num/now_num)
        if pending_change then
            local short_scope <close> = lock_trade_log()
            if not Trademgr.change_product_num_state[trade_id] then
                Trademgr.change_product_num_state[trade_id] = pending_change
            end
        end
        moon.error(string.format("Trademgr.TakeOffProduct CAS err trade_id=%d uid=%d ret=%s",
            trade_id, uid, tostring(ret)))
        return ErrorCode.TradeTakeOffError
    end

    Trademgr.ChangeTradeRecord(product_simple_data)
    Trademgr.product_list[trade_id] = nil
    Trademgr.product_endts[trade_id] = nil
    Trademgr.wait_recycle_trades[trade_id] = nil
    -- 从redis中删除商品
    Database.RedisDelProductData(context.addr_db_redis, { trade_id })

    local trade_product = {
        trade_id = product_simple_data.trade_id,
        config_id = product_simple_data.config_id,
        total_num = product_simple_data.total_num,
        seller_uid = product_simple_data.seller_uid,
        end_ts = product_simple_data.end_ts,
        state = TradeDef.StateType.TAKE_DOWNING,
        trade_data = {
            single_price = product_simple_data.trade_data.single_price,
            sale_num = product_simple_data.trade_data.sale_num,
            now_num = product_simple_data.trade_data.now_num,
        },
    }
    -- GM_UID不会主动下架
    context.send_user(product_simple_data.seller_uid, "Trade.OnTradeTakeDownMail", trade_product,
        TradeDef.StateType.TAKE_DOWNING, true)
    return ErrorCode.None
end

-- function Trademgr.AddAuctionProduct(req_data)
--     if Trademgr.now_trade_id <= 0 then
--         return 0
--     end
--     local product_data = req_data.product_data
--     product_data.trade_id = Trademgr.now_trade_id

--     -- 添加到拍卖行商品表
--     local ret_id = Database.addauctionproduct(context.addr_db_game, product_data, req_data.condition1, req_data.condition2,
--         req_data.condition3, req_data.condition4, req_data.condition5, req_data.custome_condition)
--     if ret_id <= 0 then
--         return 0
--     end

--     Trademgr.now_trade_id = Trademgr.now_trade_id + 1
--     Trademgr.product_endts[ret_id] = product_data.end_ts

--     -- 添加到redis商品表
--     Database.RedisSetProductData(context.addr_db_redis, product_data)

--     return product_data.trade_id
-- end

-- function Trademgr.SetSystemTradeDetail(trade_info)
--     Database.RedisSetSystemTradesInfo(context.addr_db_redis, trade_info)
-- end

-- function Trademgr.DelSystemTradeDetail(trade_id)
--     Database.RedisDelSystemTradesInfo(context.addr_db_redis, trade_id)
-- end

-- function Trademgr.AddSystemTrade(system_info)
--     local ret_id = Database.add_system_trade(context.addr_db_game, system_info.trade_data, system_info.all_user,
--     system_info.recv_uids)
--     if ret_id <= 0 then
--         return {success = false, id = ret_id}
--     end

--     system_info.trade_data.simple_data.trade_id = ret_id
--     Trademgr.SetSystemTradeDetail(system_info.trade_data)

--     -- 通知所有Gate
--     context.broadcast_gate("Gate.SendSystemTrade", system_info.trade_data)

--     return { success = true, id = ret_id }
-- end

-- function Trademgr.InvalidSystemTrade(trade_id)
--     local ret = Database.invalid_system_trade(context.addr_db_game, trade_id)
--     if ret <= 0 then
--         return false
--     end

--     Trademgr.DelSystemTradeDetail(trade_id)

--     -- 通知所有Gate
--     context.broadcast_gate("Gate.InvalidSystemTrade", trade_id)

--     return true
-- end

function Trademgr.GMTradeSetBan(uid, ban_trade_ts)
    Database.setusertradebants(context.addr_db_game, uid, ban_trade_ts)
    context.send_user(uid, "Trade.GMBanTrade", ban_trade_ts)
    return true
end

function Trademgr.Shutdown()
    -- for _, n in pairs(context.rooms) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Trademgr

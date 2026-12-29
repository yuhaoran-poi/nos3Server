---__init__
-- 海外三服合一执行引擎（Moon/Lua）
-- 用法（在 server/ 目录下执行）:
--   Linux:   ./moon/moon tools/merge/run_merge.lua tools/merge/merge_config.lua
--   Windows: .\moon\moon.exe tools/merge/run_merge.lua tools/merge/merge_config.lua
if _G["__init__"] then
    return {
        thread = 2,
        enable_stdout = true,
        loglevel = "INFO",
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "../../?.lua",
            "../../?/init.lua",
            "../../moon/lualib/?.lua",
            "../../moon/service/?.lua",
            "moon/lualib/?.lua",
            "moon/service/?.lua",
        }, ";")
    }
end

local moon = require("moon")
local fs = require("fs")
local json = require("json")
local crypt = require("crypt")
local pb = require("pb")
local mysql = require("moon.db.mysql")
local redis = require("moon.db.redis")
local merge_core = require("tools.merge.merge_core")

local arg = moon.args()
local config_path = arg[1] or "tools/merge/merge_config.lua"

--------------------------------------------------------------------------------
-- 工具函数
--------------------------------------------------------------------------------
local function log_info(fmt, ...)
    print(string.format("[MERGE][INFO] " .. fmt, ...))
end

local function log_warn(fmt, ...)
    print(string.format("[MERGE][WARN] " .. fmt, ...))
end

local function log_err(fmt, ...)
    print(string.format("[MERGE][ERROR] " .. fmt, ...))
end

local function resolve_path(rel)
    local f = io.open(rel, "rb")
    if f then f:close(); return rel end
    local up = "../../" .. rel
    local f2 = io.open(up, "rb")
    if f2 then f2:close(); return up end
    return rel
end

local function load_pb_file(file)
    local p = resolve_path(file)
    local f = assert(io.open(p, "rb"), "cannot open proto file: " .. p)
    local content = f:read("*a")
    f:close()
    assert(pb.load(content), "pb.load failed: " .. p)
end

local function sql_val(v)
    if v == nil or v == json.null then
        return "NULL"
    end
    local t = type(v)
    if t == "number" then
        if math.type(v) == "integer" then
            return tostring(v)
        end
        return string.format("%.6f", v)
    elseif t == "boolean" then
        return v and "1" or "0"
    else
        return mysql.quote_sql_str(tostring(v))
    end
end

local function must_query(conn, sql, tag)
    local res = conn:query(sql)
    if not res or res.badresult then
        local msg = res and (res.message or res.err or json.encode(res)) or "nil response"
        error(string.format("MySQL query failed [%s]: %s\nSQL(head): %s",
            tostring(tag or "?"), tostring(msg), tostring(sql):sub(1, 300)))
    end
    return res
end

local function connect_mysql(opts, label)
    local conn, err = mysql.connect(opts)
    if not conn or conn.badresult then
        error(string.format("connect MySQL [%s] failed: %s", label, tostring(err or (conn and conn.message))))
    end
    must_query(conn, "SET NAMES utf8mb4;", label .. ":set_names")
    return conn
end

local function connect_redis(opts, label)
    local conn, err = redis.connect(opts)
    if not conn then
        error(string.format("connect Redis [%s] failed: %s", label, tostring(err)))
    end
    return conn
end

local function pb_decode_b64(msg_name, b64_str)
    if not b64_str or b64_str == "" then
        return nil
    end
    local raw = crypt.base64decode(b64_str)
    local ok, decoded = pcall(pb.decode, msg_name, raw)
    if not ok then
        error(string.format("pb.decode(%s) failed: %s", msg_name, tostring(decoded)))
    end
    return decoded
end

local function pb_encode_b64(msg_name, tbl)
    local ok, raw = pcall(pb.encode, msg_name, tbl)
    if not ok then
        error(string.format("pb.encode(%s) failed: %s", msg_name, tostring(raw)))
    end
    return crypt.base64encode(raw)
end

local function csv_escape(v)
    local s = tostring(v == nil and "" or v)
    if s:find('[,"\r\n]') then
        return '"' .. s:gsub('"', '""') .. '"'
    end
    return s
end

local function write_csv(filepath, headers, rows)
    local f = assert(io.open(filepath, "wb"), "cannot open csv: " .. filepath)
    local hline = {}
    for i, h in ipairs(headers) do hline[i] = csv_escape(h) end
    f:write(table.concat(hline, ",") .. "\n")
    for _, row in ipairs(rows) do
        local vals = {}
        for i, h in ipairs(headers) do
            vals[i] = csv_escape(row[h])
        end
        f:write(table.concat(vals, ",") .. "\n")
    end
    f:close()
end

local function parse_mysql_ts(ts_str)
    if type(ts_str) == "number" then return ts_str end
    if type(ts_str) ~= "string" or ts_str == "" then return 0 end
    local y, mo, d, h, mi, s = ts_str:match("^(%d+)-(%d+)-(%d+) (%d+):(%d+):(%d+)")
    if not y then return 0 end
    return os.time({
        year = tonumber(y), month = tonumber(mo), day = tonumber(d),
        hour = tonumber(h), min = tonumber(mi), sec = tonumber(s),
    }) or 0
end

local function table_exists(conn, db_name, tbl_name)
    local res = must_query(conn, string.format([[
        SELECT COUNT(*) AS cnt FROM information_schema.tables
        WHERE table_schema = %s AND table_name = %s;
    ]], sql_val(db_name), sql_val(tbl_name)), "table_exists:" .. tbl_name)
    return (tonumber(res[1] and res[1].cnt) or 0) > 0
end

local function get_table_columns(conn, db_name, tbl_name)
    local res = must_query(conn, string.format([[
        SELECT column_name FROM information_schema.columns
        WHERE table_schema = %s AND table_name = %s
        ORDER BY ordinal_position ASC;
    ]], sql_val(db_name), sql_val(tbl_name)), "get_cols:" .. tbl_name)
    local cols = {}
    for _, r in ipairs(res) do
        cols[#cols + 1] = r.column_name or r.COLUMN_NAME
    end
    return cols
end

local MAX_SQL_PACKET_BYTES = 2 * 1024 * 1024 -- 2MB 安全上限（远低于 MySQL 单包 16MB / 3字节长度上限）

local function batch_insert_rows(tgt_conn, tbl_name, cols, rows, batch_size)
    if #rows == 0 then return 0 end
    local col_sql = {}
    for i, c in ipairs(cols) do col_sql[i] = "`" .. c .. "`" end
    local prefix = string.format("INSERT INTO `%s` (%s) VALUES ", tbl_name, table.concat(col_sql, ","))
    local inserted = 0
    local tuples = {}
    local cur_bytes = #prefix

    local function flush()
        if #tuples == 0 then return end
        must_query(tgt_conn, prefix .. table.concat(tuples, ",") .. ";", "batch_insert:" .. tbl_name)
        inserted = inserted + #tuples
        tuples = {}
        cur_bytes = #prefix
    end

    for i = 1, #rows do
        local r = rows[i]
        local vals = {}
        for k, c in ipairs(cols) do
            vals[k] = sql_val(r[c])
        end
        local tup = "(" .. table.concat(vals, ",") .. ")"
        -- 触发条件：达到行数上限 或 追加本行将超过 2MB（单行本身超 2MB 时单独发包）
        if #tuples > 0 and (#tuples >= batch_size or (cur_bytes + #tup + 1) > MAX_SQL_PACKET_BYTES) then
            flush()
        end
        tuples[#tuples + 1] = tup
        cur_bytes = cur_bytes + #tup + 1
    end
    flush()
    return inserted
end

local function redis_exec(rconn, cmd, ...)
    local res, err = rconn[cmd](rconn, ...)
    if res == false or res == redis.socket_error then
        error(string.format("Redis %s failed: %s", tostring(cmd), tostring(err)))
    end
    return res
end

local function redis_pipeline_flush(rconn, ops)
    if #ops == 0 then return end
    local resp = {}
    local res, err = rconn:pipeline(ops, resp)
    if res == false or res == redis.socket_error then
        error("Redis pipeline failed: " .. tostring(err))
    end
    for i, item in ipairs(resp) do
        if item.ok ~= true then
            error(string.format("Redis pipeline cmd #%d (%s) failed: %s",
                i, tostring(ops[i] and ops[i][1]), tostring(item.out)))
        end
    end
end

local function has_col(cols, name)
    for _, c in ipairs(cols) do
        if c == name then return true end
    end
    return false
end

--- 加载 static/table/RankBoard.lua 获取全部活跃榜 rank_type 列表
local function load_active_rank_types()
    local ok, boards = pcall(dofile, resolve_path("static/table/RankBoard.lua"))
    local list = {}
    if ok and type(boards) == "table" then
        for rt, cfg in pairs(boards) do
            if type(rt) == "number" then
                list[#list + 1] = { rank_type = rt, cfg = cfg }
            end
        end
        table.sort(list, function(a, b) return a.rank_type < b.rank_type end)
    end
    return list
end

--------------------------------------------------------------------------------
-- 主合并流程
--------------------------------------------------------------------------------
local function main()
    local start_ts = os.time()
    local resolved_cfg = resolve_path(config_path)
    log_info("加载配置文件: %s", resolved_cfg)
    local cfg = assert(dofile(resolved_cfg), "failed to load config: " .. resolved_cfg)
    assert(type(cfg.sources) == "table" and #cfg.sources >= 2, "sources must contain >= 2 servers")

    local batch_size = cfg.batch_size or 500
    local id_offset_gap = cfg.id_offset_gap or 1000000
    local uid_auto_inc_gap = cfg.uid_auto_inc_gap or 10000
    local export_dir = cfg.export_dir or "output"
    fs.mkdir(export_dir)

    log_info("加载 Protobuf 定义: protocol/proto.pb")
    load_pb_file("protocol/proto.pb")

    -- 1. 建立连接
    local src_conns = {}
    for idx, s in ipairs(cfg.sources) do
        log_info("连接源服 [%s] MySQL=%s:%d/%s Redis=%s:%d/db%d",
            s.tag, s.mysql.host, s.mysql.port, s.mysql.database,
            s.redis.host, s.redis.port, s.redis.db or 0)
        src_conns[idx] = {
            id = s.id,
            tag = s.tag,
            cfg = s,
            mysql = connect_mysql(s.mysql, s.tag .. "_mysql"),
            redis = connect_redis(s.redis, s.tag .. "_redis"),
        }
    end

    local tgt_mysql, tgt_redis
    if not cfg.dry_run then
        -- 保护：先连接到无库实例确保目标库与审计库存在
        local base_opts = {}
        for k, v in pairs(cfg.target.mysql) do base_opts[k] = v end
        base_opts.database = nil
        local admin_conn = connect_mysql(base_opts, "target_admin")
        must_query(admin_conn, string.format(
            "CREATE DATABASE IF NOT EXISTS `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;",
            cfg.target.mysql.database), "create_target_db")
        if cfg.meta_database and cfg.meta_database ~= "" then
            must_query(admin_conn, string.format(
                "CREATE DATABASE IF NOT EXISTS `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;",
                cfg.meta_database), "create_meta_db")
        end
        admin_conn:disconnect()

        tgt_mysql = connect_mysql(cfg.target.mysql, "target_mysql")
        tgt_redis = connect_redis(cfg.target.redis, "target_redis")

        if cfg.require_empty_target ~= false then
            if table_exists(tgt_mysql, cfg.target.mysql.database, "account") then
                local cnt_res = must_query(tgt_mysql, "SELECT COUNT(*) AS cnt FROM `account`;", "check_target_empty")
                local cnt = tonumber(cnt_res[1] and cnt_res[1].cnt) or 0
                assert(cnt == 0, string.format(
                    "安全拦截：目标 MySQL (%s.account) 已有 %d 行数据！严禁覆盖非空目标库！",
                    cfg.target.mysql.database, cnt))
            end
            local dbsize = tonumber(redis_exec(tgt_redis, "dbsize")) or 0
            assert(dbsize == 0, string.format(
                "安全拦截：目标 Redis (db%d) 已有 %d 个 Key！严禁覆盖非空目标 Redis！",
                cfg.target.redis.db or 0, dbsize))
        end
    end

    ----------------------------------------------------------------------------
    -- 2. 硬性前置闸门校验（在途订单 / UID 碰撞 / bill_order 碰撞 / 赛季一致）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 1] 前置硬闸门校验 ====")
    local global_uid_seen = {}
    local global_bill_oid_seen = {}
    local max_uid_all = 0
    local season_ids = {}
    local max_sysmail_all = 0

    local src_max_ids = {}
    for idx, sc in ipairs(src_conns) do
        -- 2.1 在途充值单必须为 0
        if table_exists(sc.mysql, sc.cfg.mysql.database, "bill_order") then
            local inf = must_query(sc.mysql, "SELECT COUNT(*) AS cnt FROM bill_order WHERE state IN (0, 1);", sc.tag .. ":inflight_bill")
            local inf_cnt = tonumber(inf[1] and inf[1].cnt) or 0
            assert(inf_cnt == 0, string.format("[%s] 存在 %d 条在途支付订单(state IN 0,1)，必须先结清后再合服！", sc.tag, inf_cnt))

            local oids = must_query(sc.mysql, "SELECT orderid FROM bill_order;", sc.tag .. ":bill_oids")
            for _, r in ipairs(oids) do
                local oid = tonumber(r.orderid)
                if oid then
                    assert(not global_bill_oid_seen[oid], string.format("发现跨服重复 bill_order.orderid=%d (在 %s 与 %s)", oid, tostring(global_bill_oid_seen[oid]), sc.tag))
                    global_bill_oid_seen[oid] = sc.tag
                end
            end
        end

        -- 2.2 赛季校验
        if table_exists(sc.mysql, sc.cfg.mysql.database, "season_server_data") then
            local sr = must_query(sc.mysql, "SELECT COALESCE(MAX(season_id), 0) AS sid FROM season_server_data;", sc.tag .. ":season")
            season_ids[idx] = tonumber(sr[1] and sr[1].sid) or 0
        else
            season_ids[idx] = 0
        end

        -- 2.3 记录市场与系统邮件最大 ID，用于计算严格无重叠偏移量
        local function qmax(tbl, col)
            if not table_exists(sc.mysql, sc.cfg.mysql.database, tbl) then return 0 end
            local r = must_query(sc.mysql, string.format("SELECT COALESCE(MAX(`%s`), 0) AS m FROM `%s`;", col, tbl), sc.tag .. ":max:" .. tbl)
            return tonumber(r[1] and r[1].m) or 0
        end

        src_max_ids[idx] = {
            trade_id = qmax("trade_product", "trade_id"),
            trade_log_id = qmax("trade_log", "log_id"),
            auction_id = qmax("auction_product", "auction_id"),
            auction_log_id = qmax("auction_log", "log_id"),
            skin_trade_id = qmax("skin_trade_product", "skin_trade_id"),
            skin_trade_log_id = qmax("skin_trade_log", "log_id"),
            system_mail_id = qmax("system_mail", "mail_id"),
        }
        if src_max_ids[idx].system_mail_id > max_sysmail_all then
            max_sysmail_all = src_max_ids[idx].system_mail_id
        end
    end

    for idx = 2, #season_ids do
        if season_ids[idx] ~= season_ids[1] then
            log_warn("源服赛季不一致: S1=%d vs S%d=%d（将采用 S1 的 season_server_data，请确认是否符合预期！）",
                season_ids[1], idx, season_ids[idx])
        end
    end

    -- 计算各源服互不重叠的偏移量（S1 偏移为 0，S2/S3 顺次偏移）
    local offsets = {}
    local acc = { trade_id = 0, trade_log_id = 0, auction_id = 0, auction_log_id = 0, skin_trade_id = 0, skin_trade_log_id = 0 }
    for idx, sc in ipairs(src_conns) do
        offsets[idx] = {
            trade_id = acc.trade_id,
            trade_log_id = acc.trade_log_id,
            auction_id = acc.auction_id,
            auction_log_id = acc.auction_log_id,
            skin_trade_id = acc.skin_trade_id,
            skin_trade_log_id = acc.skin_trade_log_id,
        }
        acc.trade_id = acc.trade_id + src_max_ids[idx].trade_id + id_offset_gap
        acc.trade_log_id = acc.trade_log_id + src_max_ids[idx].trade_log_id + id_offset_gap
        acc.auction_id = acc.auction_id + src_max_ids[idx].auction_id + id_offset_gap
        acc.auction_log_id = acc.auction_log_id + src_max_ids[idx].auction_log_id + id_offset_gap
        acc.skin_trade_id = acc.skin_trade_id + src_max_ids[idx].skin_trade_id + id_offset_gap
        acc.skin_trade_log_id = acc.skin_trade_log_id + src_max_ids[idx].skin_trade_log_id + id_offset_gap
        log_info("[%s] 偏移量分配: trade=%d, trade_log=%d, auction=%d, auction_log=%d, skin=%d, skin_log=%d",
            sc.tag, offsets[idx].trade_id, offsets[idx].trade_log_id,
            offsets[idx].auction_id, offsets[idx].auction_log_id,
            offsets[idx].skin_trade_id, offsets[idx].skin_trade_log_id)
    end

    -- 系统邮件新基线：必须严格 < 1000000（避免碰撞 MailDef.last_trigger_mail_id = 1000000）
    local sysmail_n_base = max_sysmail_all + 1000
    assert(sysmail_n_base < 900000, string.format("system_mail 最大 ID 过高(%d)，接近 trigger_mail_id=1000000 边界！", sysmail_n_base))
    log_info("系统邮件统一对齐基线 N_base = %d (AUTO_INCREMENT 将设为 %d)", sysmail_n_base, sysmail_n_base + 1)

    ----------------------------------------------------------------------------
    -- 3. 全量读取 account + user_attr(PB) + bill_order(DONE) 生成仲裁决策
    ----------------------------------------------------------------------------
    log_info("==== [Phase 2] 读取三服账号与 PBUserAttr(account_exp) 进行仲裁 ====")
    local candidates = {}
    local src_account_raw = {} -- [uid] = raw account row
    local src_user_attr_pb = {} -- [uid] = decoded PBUserAttr

    for idx, sc in ipairs(src_conns) do
        -- 统计每 uid 的已支付金额 (state = 2 DONE)
        local bill_sum = {}
        if table_exists(sc.mysql, sc.cfg.mysql.database, "bill_order") then
            local bres = must_query(sc.mysql, "SELECT uid, COALESCE(SUM(bill_amount), 0) AS amt FROM bill_order WHERE state = 2 GROUP BY uid;", sc.tag .. ":bill_sum")
            for _, r in ipairs(bres) do
                bill_sum[tonumber(r.uid)] = tonumber(r.amt) or 0
            end
        end

        -- 分页读取 account + user_attr.value（动态兼容老库缺少 ban_chat_ts/is_demo 等列）
        local src_acc_cols = get_table_columns(sc.mysql, sc.cfg.mysql.database, "account")
        local sel_is_demo = has_col(src_acc_cols, "is_demo") and "a.is_demo" or "1 AS is_demo"
        local sel_ban_end = has_col(src_acc_cols, "ban_end_ts") and "a.ban_end_ts" or "0 AS ban_end_ts"
        local sel_ban_trade = has_col(src_acc_cols, "ban_trade_ts") and "a.ban_trade_ts" or "0 AS ban_trade_ts"
        local sel_ban_auction = has_col(src_acc_cols, "ban_auction_ts") and "a.ban_auction_ts" or "0 AS ban_auction_ts"
        local sel_ban_chat = has_col(src_acc_cols, "ban_chat_ts") and "a.ban_chat_ts" or "0 AS ban_chat_ts"

        local last_uid = 0
        local src_cnt = 0
        while true do
            local rows = must_query(sc.mysql, string.format([[
                SELECT a.user_id, a.authkey, a.username, a.password_hash, %s,
                       %s, %s, %s, %s,
                       a.create_time, a.last_login,
                       u.value AS attr_pb_b64
                FROM account a
                LEFT JOIN user_attr u ON u.uid = a.user_id
                WHERE a.user_id > %d
                ORDER BY a.user_id ASC
                LIMIT 2000;
            ]], sel_is_demo, sel_ban_end, sel_ban_trade, sel_ban_auction, sel_ban_chat, last_uid), sc.tag .. ":scan_accounts")
            if #rows == 0 then break end

            for _, r in ipairs(rows) do
                local uid = tonumber(r.user_id)
                last_uid = uid
                if uid > max_uid_all then max_uid_all = uid end
                assert(not global_uid_seen[uid], string.format("发现跨服重复 UID=%d (%s 与 %s)，违反 UID 分段前提！",
                    uid, tostring(global_uid_seen[uid]), sc.tag))
                global_uid_seen[uid] = sc.tag
                assert(uid <= 4294967295, string.format("UID=%d 超过 2^32-1，battle_report_id 低 32 位可能碰撞！", uid))

                local ak = tostring(r.authkey or "")
                local is_robot = (ak:sub(1, 5) == "robot")
                if not (cfg.skip_robot_accounts and is_robot) then
                    local attr_pb = nil
                    if r.attr_pb_b64 and r.attr_pb_b64 ~= "" then
                        attr_pb = pb_decode_b64("PBUserAttr", r.attr_pb_b64)
                    end
                    src_account_raw[uid] = r
                    if attr_pb then
                        src_user_attr_pb[uid] = attr_pb
                    end
                    candidates[#candidates + 1] = {
                        src_server = idx,
                        uid = uid,
                        authkey = ak,
                        account_exp = attr_pb and (tonumber(attr_pb.account_exp) or 0) or 0,
                        done_bill_amt = bill_sum[uid] or 0,
                        sum_online_time = attr_pb and (tonumber(attr_pb.sum_online_time) or 0) or 0,
                        last_login_ts = parse_mysql_ts(r.last_login),
                        create_time_ts = parse_mysql_ts(r.create_time),
                        nick_name = attr_pb and tostring(attr_pb.nick_name or "") or "",
                        guild_id = attr_pb and (tonumber(attr_pb.guild_id) or 0) or 0,
                        is_demo = tonumber(r.is_demo) or 1,
                        ban_end_ts = tonumber(r.ban_end_ts) or 0,
                        ban_trade_ts = tonumber(r.ban_trade_ts) or 0,
                        ban_auction_ts = tonumber(r.ban_auction_ts) or 0,
                        ban_chat_ts = tonumber(r.ban_chat_ts) or 0,
                    }
                    src_cnt = src_cnt + 1
                end
            end
        end
        log_info("[%s] 读取账号完成: %d 个", sc.tag, src_cnt)
    end

    local decision = merge_core.decide_accounts(candidates)
    local keep_map = decision.keep_map
    local drop_map = decision.drop_map
    local renamed_map = merge_core.resolve_nicknames(keep_map)

    local keep_cnt, drop_cnt, rename_cnt = 0, 0, 0
    for _ in pairs(keep_map) do keep_cnt = keep_cnt + 1 end
    for _ in pairs(drop_map) do drop_cnt = drop_cnt + 1 end
    for _ in pairs(renamed_map) do rename_cnt = rename_cnt + 1 end
    log_info("仲裁完成: 总账号=%d, 保留=%d, 淘汰=%d, 冲突SteamID=%d, 重名改名=%d",
        #candidates, keep_cnt, drop_cnt, decision.conflict_count, rename_cnt)

    ----------------------------------------------------------------------------
    -- 4. 导出审计 CSV（被淘汰 UID 的实付订单明细 + 重名改名清单）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 3] 导出淘汰号付费订单明细 & 改名清单 ====")
    local dropped_paid_rows = {}
    for idx, sc in ipairs(src_conns) do
        if table_exists(sc.mysql, sc.cfg.mysql.database, "bill_order") then
            local bres = must_query(sc.mysql, [[
                SELECT orderid, transid, steamid, uid, bill_id, bill_num, bill_amount, create_ts, bill_demo
                FROM bill_order WHERE state = 2 ORDER BY orderid ASC;
            ]], sc.tag .. ":export_paid")
            for _, r in ipairs(bres) do
                local uid = tonumber(r.uid)
                local d = drop_map[uid]
                if d then
                    dropped_paid_rows[#dropped_paid_rows + 1] = {
                        steamid = d.authkey,
                        drop_server = sc.tag,
                        drop_uid = uid,
                        drop_account_exp = d.account_exp,
                        keep_server = cfg.sources[d.winner_server].tag,
                        keep_uid = d.winner_uid,
                        keep_account_exp = keep_map[d.winner_uid].account_exp,
                        orderid = r.orderid,
                        transid = r.transid,
                        bill_id = r.bill_id,
                        bill_num = r.bill_num,
                        bill_amount = r.bill_amount,
                        create_ts = r.create_ts,
                        bill_demo = r.bill_demo,
                    }
                end
            end
        end
    end

    local paid_csv_path = export_dir .. "/dropped_paid_orders.csv"
    write_csv(paid_csv_path, {
        "steamid", "drop_server", "drop_uid", "drop_account_exp",
        "keep_server", "keep_uid", "keep_account_exp",
        "orderid", "transid", "bill_id", "bill_num", "bill_amount", "create_ts", "bill_demo"
    }, dropped_paid_rows)
    log_info("已导出被淘汰号实付订单明细: %s (%d 条)", paid_csv_path, #dropped_paid_rows)

    local rename_rows = {}
    for uid, info in pairs(renamed_map) do
        rename_rows[#rename_rows + 1] = {
            uid = uid,
            steamid = info.authkey,
            src_server = cfg.sources[info.src_server].tag,
            old_nick = info.old_nick,
            new_nick = info.new_nick,
        }
    end
    table.sort(rename_rows, function(a, b) return a.uid < b.uid end)
    local rename_csv_path = export_dir .. "/renamed_players.csv"
    write_csv(rename_csv_path, { "uid", "steamid", "src_server", "old_nick", "new_nick" }, rename_rows)
    log_info("已导出重名改名清单: %s (%d 人)", rename_csv_path, #rename_rows)

    if cfg.dry_run then
        log_info("[DRY_RUN] 演练模式结束，未对目标 MySQL/Redis 做任何写入。")
        return
    end

    ----------------------------------------------------------------------------
    -- 5. 从 S1 克隆全量表结构到目标库 mgame_merged，并写入审计决策表
    ----------------------------------------------------------------------------
    log_info("==== [Phase 4] 克隆表结构到目标库 %s ====", cfg.target.mysql.database)
    local s1_tables = must_query(src_conns[1].mysql, string.format([[
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = %s AND table_type = 'BASE TABLE'
        ORDER BY table_name ASC;
    ]], sql_val(cfg.sources[1].mysql.database)), "list_s1_tables")

    must_query(tgt_mysql, "SET FOREIGN_KEY_CHECKS = 0;", "disable_fk")
    for _, tr in ipairs(s1_tables) do
        local tname = tr.table_name or tr.TABLE_NAME
        local ddl_res = must_query(src_conns[1].mysql, string.format("SHOW CREATE TABLE `%s`;", tname), "show_create:" .. tname)
        local create_sql = ddl_res[1]["Create Table"] or ddl_res[1]["CREATE TABLE"]
        -- 移除原表 AUTO_INCREMENT 值，后续显式重置
        create_sql = create_sql:gsub("AUTO_INCREMENT=%d+", "AUTO_INCREMENT=1")
        must_query(tgt_mysql, string.format("DROP TABLE IF EXISTS `%s`;", tname), "drop_tgt:" .. tname)
        must_query(tgt_mysql, create_sql .. ";", "create_tgt:" .. tname)
    end
    must_query(tgt_mysql, "SET FOREIGN_KEY_CHECKS = 1;", "enable_fk")
    log_info("已克隆 %d 张表结构到目标库。", #s1_tables)

    -- 写入 merge_meta.uid_decision 便于审计与校验脚本消费
    if cfg.meta_database and cfg.meta_database ~= "" then
        local mdb = cfg.meta_database
        must_query(tgt_mysql, string.format("DROP TABLE IF EXISTS `%s`.uid_decision;", mdb), "drop_meta")
        must_query(tgt_mysql, string.format([[
            CREATE TABLE `%s`.uid_decision (
                src_server TINYINT NOT NULL,
                uid BIGINT UNSIGNED NOT NULL,
                authkey VARCHAR(64) NOT NULL,
                account_exp BIGINT NOT NULL DEFAULT 0,
                done_bill_amt BIGINT NOT NULL DEFAULT 0,
                sum_online_time BIGINT NOT NULL DEFAULT 0,
                rk INT NOT NULL DEFAULT 0,
                keep_flag TINYINT NOT NULL DEFAULT 0,
                winner_uid BIGINT UNSIGNED NOT NULL,
                nick_name VARCHAR(64) NOT NULL DEFAULT '',
                final_nick_name VARCHAR(64) NOT NULL DEFAULT '',
                need_rename TINYINT NOT NULL DEFAULT 0,
                PRIMARY KEY (uid),
                KEY idx_authkey (authkey),
                KEY idx_keep_src (keep_flag, src_server, uid)
            ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
        ]], mdb), "create_meta")

        local meta_cols = {
            "src_server", "uid", "authkey", "account_exp", "done_bill_amt",
            "sum_online_time", "rk", "keep_flag", "winner_uid",
            "nick_name", "final_nick_name", "need_rename"
        }
        batch_insert_rows(tgt_mysql, mdb .. "`.`uid_decision", meta_cols, decision.all_decisions, batch_size)
        log_info("已写入审计表 %s.uid_decision (%d 行)", mdb, #decision.all_decisions)
    end

    ----------------------------------------------------------------------------
    -- 6. 合并公会表（先做公会清洗与重名，以便同步刷新玩家 user_attr.guild_id/guild_name）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 5] 合并公会 (c_guild / bag / record / shop) ====")
    local kept_guild_info = {} -- [guildId] = { name = ..., src_server = ... }
    local dissolved_guilds = {}
    local renamed_guild_rows = {}
    local guild_name_occupied = {}
    local guild_candidates = {}

    for idx, sc in ipairs(src_conns) do
        if table_exists(sc.mysql, sc.cfg.mysql.database, "c_guild") then
            local grows = must_query(sc.mysql, "SELECT guildId, value FROM c_guild ORDER BY guildId ASC;", sc.tag .. ":load_guilds")
            for _, r in ipairs(grows) do
                local gid = tonumber(r.guildId)
                assert(not guild_candidates[gid], string.format("发现跨服重复 guildId=%d！", gid))
                local gpb = pb_decode_b64("PBGuildInfoDB", r.value)
                local cleaned, dissolved, removed_cnt, new_pres = merge_core.clean_guild(gpb, keep_map, renamed_map)
                if dissolved then
                    dissolved_guilds[gid] = true
                    log_info("[%s] 公会 %d (%s) 成员全部被淘汰，已自动解散", sc.tag, gid, tostring(gpb and gpb.name))
                else
                    guild_candidates[gid] = {
                        src_idx = idx,
                        guild_id = gid,
                        pb = cleaned,
                        build_time = tonumber(cleaned.build_ts) or tonumber(cleaned.build_time) or 0,
                        removed_cnt = removed_cnt,
                        new_pres = new_pres,
                    }
                end
            end
        end
    end

    -- 公会重名处理（按创建时间最早优先保留原名）
    local glist = {}
    for _, g in pairs(guild_candidates) do glist[#glist + 1] = g end
    table.sort(glist, function(a, b)
        if a.build_time ~= b.build_time then return a.build_time < b.build_time end
        return a.guild_id < b.guild_id
    end)

    for _, g in ipairs(glist) do
        local gname = tostring(g.pb.name or "")
        if gname ~= "" and guild_name_occupied[gname] then
            local seq = 1
            local new_gname
            repeat
                new_gname = merge_core.utf8_sub(gname, 8) .. "_" .. tostring(seq)
                seq = seq + 1
            until not guild_name_occupied[new_gname]
            renamed_guild_rows[#renamed_guild_rows + 1] = {
                guild_id = g.guild_id,
                src_server = cfg.sources[g.src_idx].tag,
                old_name = gname,
                new_name = new_gname,
                president_id = g.pb.president_uid or g.pb.president_id or 0,
            }
            g.pb.name = new_gname
            gname = new_gname
        end
        if gname ~= "" then guild_name_occupied[gname] = true end
        kept_guild_info[g.guild_id] = { name = gname, src_idx = g.src_idx }

        -- 写入 c_guild（PB base64 + 明文 JSON，与 Database.save_guildinfo 一致）
        local pb_b64 = pb_encode_b64("PBGuildInfoDB", g.pb)
        local json_str = json.encode(g.pb)
        must_query(tgt_mysql, string.format(
            "INSERT INTO c_guild (guildId, value, json) VALUES (%d, %s, %s);",
            g.guild_id, sql_val(pb_b64), sql_val(json_str)), "insert_guild")

        -- 同步原样拷贝 c_guild_bag / c_guild_record / c_guild_shop
        local sc = src_conns[g.src_idx]
        for _, sub_tbl in ipairs({ "c_guild_bag", "c_guild_record", "c_guild_shop" }) do
            if table_exists(sc.mysql, sc.cfg.mysql.database, sub_tbl) then
                local srows = must_query(sc.mysql, string.format(
                    "SELECT guildId, value, json FROM `%s` WHERE guildId = %d;", sub_tbl, g.guild_id), "load_" .. sub_tbl)
                if #srows > 0 then
                    batch_insert_rows(tgt_mysql, sub_tbl, { "guildId", "value", "json" }, srows, batch_size)
                end
            end
        end
    end
    write_csv(export_dir .. "/renamed_guilds.csv",
        { "guild_id", "src_server", "old_name", "new_name", "president_id" }, renamed_guild_rows)
    log_info("公会合并完成: 保留=%d, 解散=%d, 重名改名=%d", #glist, (function() local c=0; for _ in pairs(dissolved_guilds) do c=c+1 end return c end)(), #renamed_guild_rows)

    ----------------------------------------------------------------------------
    -- 7. 写入 account & user_attr（PB+JSON 双编码）+ 构建 Redis 昵称/属性映射
    ----------------------------------------------------------------------------
    log_info("==== [Phase 6] 写入 account & user_attr 并准备用户 Redis 缓存 ====")
    local account_cols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "account")
    local account_batch = {}
    local attr_batch = {}
    local redis_user_ops = {}
    local kept_battle_report_ids = {} -- [report_id] = src_idx

    local function flush_redis_user_ops()
        if #redis_user_ops >= 1000 then
            redis_pipeline_flush(tgt_redis, redis_user_ops)
            redis_user_ops = {}
        end
    end

    for uid, dec in pairs(keep_map) do
        local raw_acc = src_account_raw[uid]
        local acc_row = {}
        for _, c in ipairs(account_cols) do acc_row[c] = raw_acc[c] end
        acc_row.is_demo = dec.agg_is_demo
        acc_row.ban_end_ts = dec.agg_ban_end_ts
        acc_row.ban_trade_ts = dec.agg_ban_trade_ts
        acc_row.ban_auction_ts = dec.agg_ban_auction_ts
        acc_row.ban_chat_ts = dec.agg_ban_chat_ts
        if dec.final_nick_name ~= "" then
            acc_row.username = dec.final_nick_name
        end
        account_batch[#account_batch + 1] = acc_row

        local attr_pb = src_user_attr_pb[uid]
        if attr_pb then
            attr_pb.nick_name = dec.final_nick_name
            attr_pb.is_demo = dec.agg_is_demo
            attr_pb.ban_trade_ts = dec.agg_ban_trade_ts
            attr_pb.ban_auction_ts = dec.agg_ban_auction_ts
            attr_pb.is_online = 0

            -- 同步公会解散/改名
            local gid = tonumber(attr_pb.guild_id) or 0
            if gid > 0 then
                if dissolved_guilds[gid] or not kept_guild_info[gid] then
                    attr_pb.guild_id = 0
                    attr_pb.guild_name = ""
                else
                    attr_pb.guild_name = kept_guild_info[gid].name
                end
            end

            -- 收集战报简略卡片引用
            if type(attr_pb.battle_report_ids) == "table" then
                for _, rid in ipairs(attr_pb.battle_report_ids) do
                    local nrid = tonumber(rid)
                    if nrid and nrid > 0 then
                        kept_battle_report_ids[nrid] = dec.src_server
                    end
                end
            end

            -- user_attr: value=base64(PB), json=base64(JSON)（严格对齐 Database.saveuser_attr）
            local pb_b64 = pb_encode_b64("PBUserAttr", attr_pb)
            local json_b64 = crypt.base64encode(json.encode(attr_pb))
            attr_batch[#attr_batch + 1] = { uid = uid, value = pb_b64, json = json_b64 }

            -- Redis: nickname:uid<nick>, user_simple_attr, user_attr_<uid>
            if attr_pb.nick_name and attr_pb.nick_name ~= "" then
                redis_user_ops[#redis_user_ops + 1] = { "SET", "nickname:uid" .. attr_pb.nick_name, tostring(uid) }
            end
            local simple = merge_core.build_user_simple_attr(attr_pb)
            redis_user_ops[#redis_user_ops + 1] = { "HSET", "user_simple_attr", tostring(uid), json.encode(simple) }

            local hmset_cmd = { "HSET", "user_attr_" .. tostring(uid) }
            for k, v in pairs(attr_pb) do
                hmset_cmd[#hmset_cmd + 1] = tostring(k)
                hmset_cmd[#hmset_cmd + 1] = json.encode(v)
            end
            if #hmset_cmd > 2 then
                redis_user_ops[#redis_user_ops + 1] = hmset_cmd
            end
            flush_redis_user_ops()
        end

        if #account_batch >= batch_size then
            batch_insert_rows(tgt_mysql, "account", account_cols, account_batch, batch_size)
            account_batch = {}
        end
        if #attr_batch >= batch_size then
            batch_insert_rows(tgt_mysql, "user_attr", { "uid", "value", "json" }, attr_batch, batch_size)
            attr_batch = {}
        end
    end
    batch_insert_rows(tgt_mysql, "account", account_cols, account_batch, batch_size)
    batch_insert_rows(tgt_mysql, "user_attr", { "uid", "value", "json" }, attr_batch, batch_size)
    redis_pipeline_flush(tgt_redis, redis_user_ops)

    -- 重置 account AUTO_INCREMENT 防止新注册撞号
    local new_uid_autoinc = max_uid_all + uid_auto_inc_gap
    must_query(tgt_mysql, string.format("ALTER TABLE account AUTO_INCREMENT = %d;", new_uid_autoinc), "set_account_autoinc")
    log_info("account & user_attr 写入完成，account AUTO_INCREMENT = %d", new_uid_autoinc)

    ----------------------------------------------------------------------------
    -- 8. 批量拷贝纯按 uid 过滤的 A/B 类表（零修改、保持所有列完全一致）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 7] 批量拷贝纯按 UID 过滤的 A/B 类玩家表 ====")
    local direct_uid_tables = {
        { tbl = "userbag", uid_col = "uid", chunk = 50 },
        { tbl = "coins", uid_col = "uid", chunk = 200 },
        { tbl = "roles", uid_col = "uid", chunk = 100 },
        { tbl = "ghosts", uid_col = "uid", chunk = 100 },
        { tbl = "itemimages_copy1", uid_col = "uid", chunk = 50 },
        { tbl = "weekrotations", uid_col = "uid", chunk = 200 },
        { tbl = "chosentreasurechests", uid_col = "uid", chunk = 200 },
        { tbl = "gods", uid_col = "uid", chunk = 200 },
        { tbl = "antiqueshowcase", uid_col = "uid", chunk = 200 },
        { tbl = "grades", uid_col = "uid", chunk = 200 },
        { tbl = "missions", uid_col = "uid", chunk = 20 },
        { tbl = "aweitems", uid_col = "uid", chunk = 200 },
        { tbl = "seasonpass", uid_col = "uid", chunk = 200 },
        { tbl = "seasons", uid_col = "uid", chunk = 200 },
        { tbl = "shops", uid_col = "uid", chunk = 100 },
        { tbl = "bills", uid_col = "uid", chunk = 200 },
        { tbl = "steamdlc", uid_col = "uid", chunk = 500 },
        { tbl = "battle_report", uid_col = "uid", chunk = 100 },
        { tbl = "battle_settle_info", uid_col = "uid", chunk = 100 },
        { tbl = "shop_buy_log", uid_col = "buyer_uid", chunk = 200, omit_cols = { log_id = true } },
        { tbl = "user_achievements", uid_col = "uid", chunk = 200, omit_cols = { id = true } },
    }

    -- 按源服分组 keep_uids 列表，便于用 IN (...) 分块批量读取
    local keep_uids_by_src = {}
    for idx = 1, #src_conns do keep_uids_by_src[idx] = {} end
    for uid, dec in pairs(keep_map) do
        local list = keep_uids_by_src[dec.src_server]
        list[#list + 1] = uid
    end
    for idx = 1, #src_conns do table.sort(keep_uids_by_src[idx]) end

    for _, spec in ipairs(direct_uid_tables) do
        local tname = spec.tbl
        local ucol = spec.uid_col
        local read_chunk = math.min(spec.chunk or batch_size, batch_size)
        if table_exists(tgt_mysql, cfg.target.mysql.database, tname) then
            local all_cols = get_table_columns(tgt_mysql, cfg.target.mysql.database, tname)
            local cols = {}
            for _, c in ipairs(all_cols) do
                if not (spec.omit_cols and spec.omit_cols[c]) then
                    cols[#cols + 1] = c
                end
            end
            local col_select = {}
            for i, c in ipairs(cols) do col_select[i] = "`" .. c .. "`" end
            local select_cols_str = table.concat(col_select, ",")
            local total_copied = 0

            for idx, sc in ipairs(src_conns) do
                if table_exists(sc.mysql, sc.cfg.mysql.database, tname) then
                    local uids = keep_uids_by_src[idx]
                    for i = 1, #uids, read_chunk do
                        local last = math.min(i + read_chunk - 1, #uids)
                        local id_strs = {}
                        for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                        local rows = must_query(sc.mysql, string.format(
                            "SELECT %s FROM `%s` WHERE `%s` IN (%s);",
                            select_cols_str, tname, ucol, table.concat(id_strs, ",")), sc.tag .. ":copy:" .. tname)
                        total_copied = total_copied + batch_insert_rows(tgt_mysql, tname, cols, rows, batch_size)
                    end
                end
            end
            collectgarbage("collect")
            log_info("  [拷贝] %-24s -> %d 行", tname, total_copied)
        end
    end

    -- 自动巡检：检查 3 个源库中是否存在“未被合服脚本显式覆盖的非空表”（防线上新增表漏迁！）
    local handled_tables = {
        account = true, user_attr = true, friends = true, mails = true, system_mail = true,
        c_guild = true, c_guild_bag = true, c_guild_record = true, c_guild_shop = true,
        trades = true, trade_product = true, trade_log = true, trade_record = true,
        auctions = true, auction_product = true, auction_log = true,
        skintrades = true, skin_trade_product = true, skin_trade_log = true, skin_trade_record = true,
        bill_order = true, season_server_data = true, achievements_def = true, shop_server_sale = true,
        itemimages = true, userdata = true, -- 废弃旧表
    }
    for _, spec in ipairs(direct_uid_tables) do handled_tables[spec.tbl] = true end
    local unhandled_nonempty = {}
    for _, tr in ipairs(s1_tables) do
        local tname = tr.table_name or tr.TABLE_NAME
        if not handled_tables[tname] then
            local sum_rows = 0
            for _, sc in ipairs(src_conns) do
                if table_exists(sc.mysql, sc.cfg.mysql.database, tname) then
                    local cr = must_query(sc.mysql, string.format("SELECT COUNT(*) AS c FROM `%s`;", tname), "audit_extra:" .. tname)
                    sum_rows = sum_rows + (tonumber(cr[1] and cr[1].c) or 0)
                end
            end
            if sum_rows > 0 then
                unhandled_nonempty[tname] = sum_rows
                log_warn("发现未在脚本清单中的非空表: %s (三服合计 %d 行)，请确认是否需要加入迁移！", tname, sum_rows)
            else
                log_info("  [跳过空表] %s (0 行)", tname)
            end
        end
    end

    -- bill_order 全量合并（保留 3 服全部历史终态底账，确保 getmaxorderid() 严格大于所有发往 Steam 的历史单号）
    if table_exists(tgt_mysql, cfg.target.mysql.database, "bill_order") then
        local bcols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "bill_order")
        local bsel = {}
        for i, c in ipairs(bcols) do bsel[i] = "`" .. c .. "`" end
        local bsel_str = table.concat(bsel, ",")
        local total_bills = 0
        for idx, sc in ipairs(src_conns) do
            if table_exists(sc.mysql, sc.cfg.mysql.database, "bill_order") then
                local last_oid = 0
                while true do
                    local rows = must_query(sc.mysql, string.format(
                        "SELECT %s FROM bill_order WHERE orderid > %d ORDER BY orderid ASC LIMIT %d;",
                        bsel_str, last_oid, batch_size), sc.tag .. ":copy_bill_order")
                    if #rows == 0 then break end
                    last_oid = tonumber(rows[#rows].orderid)
                    total_bills = total_bills + batch_insert_rows(tgt_mysql, "bill_order", bcols, rows, batch_size)
                end
            end
        end
        log_info("  [全量底账] bill_order             -> %d 行", total_bills)
    end

    -- season_server_data / achievements_def 沿用 S1
    for _, cfg_tbl in ipairs({ "season_server_data", "achievements_def" }) do
        if table_exists(tgt_mysql, cfg.target.mysql.database, cfg_tbl)
            and table_exists(src_conns[1].mysql, cfg.sources[1].mysql.database, cfg_tbl) then
            local scols = get_table_columns(tgt_mysql, cfg.target.mysql.database, cfg_tbl)
            local srows = must_query(src_conns[1].mysql, string.format("SELECT * FROM `%s`;", cfg_tbl), "copy_" .. cfg_tbl)
            batch_insert_rows(tgt_mysql, cfg_tbl, scols, srows, batch_size)
            log_info("  [主服沿用] %-22s -> %d 行", cfg_tbl, #srows)
        end
    end

    -- shop_server_sale 已确认直接重置清空
    log_info("  [已重置]   shop_server_sale       -> 0 行 (按确认口径清空)")

    ----------------------------------------------------------------------------
    -- 9. 清洗好友 (mgame.friends) 并强制全量重建 Redis friend_relation
    ----------------------------------------------------------------------------
    log_info("==== [Phase 8] 清洗好友 & 全量重建 Redis friend_relation ====")
    local friend_total, friend_cleaned = 0, 0
    local redis_friend_ops = {}
    for idx, sc in ipairs(src_conns) do
        if table_exists(sc.mysql, sc.cfg.mysql.database, "friends") then
            local uids = keep_uids_by_src[idx]
            for i = 1, #uids, batch_size do
                local last = math.min(i + batch_size - 1, #uids)
                local id_strs = {}
                for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                local rows = must_query(sc.mysql, string.format(
                    "SELECT uid, value FROM friends WHERE uid IN (%s);", table.concat(id_strs, ",")), sc.tag .. ":load_friends")
                local ins = {}
                for _, r in ipairs(rows) do
                    local uid = tonumber(r.uid)
                    local fpb = pb_decode_b64("PBUserFriendDatas", r.value)
                    local cleaned_pb, relations, modified = merge_core.clean_friends_and_build_relations(fpb, keep_map)
                    if modified then friend_cleaned = friend_cleaned + 1 end
                    local pb_b64 = pb_encode_b64("PBUserFriendDatas", cleaned_pb)
                    local json_b64 = crypt.base64encode(json.encode(cleaned_pb))
                    ins[#ins + 1] = { uid = uid, value = pb_b64, json = json_b64 }

                    -- 必须将键转为字符串写 JSON，对齐 Friend.SaveRelations / RedisSetFriendRelation
                    local rel_json = json.encode(relations)
                    redis_friend_ops[#redis_friend_ops + 1] = { "HSET", "friend_relation", tostring(uid), rel_json }
                    if #redis_friend_ops >= 1000 then
                        redis_pipeline_flush(tgt_redis, redis_friend_ops)
                        redis_friend_ops = {}
                    end
                end
                friend_total = friend_total + batch_insert_rows(tgt_mysql, "friends", { "uid", "value", "json" }, ins, batch_size)
            end
        end
    end
    redis_pipeline_flush(tgt_redis, redis_friend_ops)
    log_info("好友合并完成: %d 人 (其中 %d 人剔除了被淘汰好友)，Redis friend_relation 已全量重建", friend_total, friend_cleaned)

    ----------------------------------------------------------------------------
    -- 10. 邮件对齐 (mgame.mails + 实体化未领有效 system_mail + 设置新基线)
    ----------------------------------------------------------------------------
    log_info("==== [Phase 9] 合并玩家邮箱并实体化未领有效系统邮件 ====")
    local now_ts = os.time()
    local mail_total, materialized_total = 0, 0
    for idx, sc in ipairs(src_conns) do
        -- 读取本源服全部仍在有效期内的有效系统邮件
        local active_sys_mails = {}
        if table_exists(sc.mysql, sc.cfg.mysql.database, "system_mail") then
            local sm_rows = must_query(sc.mysql, string.format([[
                SELECT mail_id, all_user, recv_uids, mail_data
                FROM system_mail
                WHERE valid = 1 AND end_ts > %d
                ORDER BY mail_id ASC;
            ]], now_ts), sc.tag .. ":active_sysmail")
            for _, sm in ipairs(sm_rows) do
                local mdata = pb_decode_b64("PBMailData", sm.mail_data)
                local recv_set = nil
                if (tonumber(sm.all_user) or 0) == 0 then
                    recv_set = {}
                    if sm.recv_uids and sm.recv_uids ~= "" then
                        local ok_j, arr = pcall(json.decode, sm.recv_uids)
                        if ok_j and type(arr) == "table" then
                            for _, ruid in ipairs(arr) do
                                recv_set[tonumber(ruid)] = true
                            end
                        end
                    end
                end
                active_sys_mails[#active_sys_mails + 1] = {
                    orig_mail_id = tonumber(sm.mail_id),
                    all_user = (tonumber(sm.all_user) or 0) == 1,
                    recv_set = recv_set,
                    mail_data = mdata,
                }
            end
        end

        if table_exists(sc.mysql, sc.cfg.mysql.database, "mails") then
            local uids = keep_uids_by_src[idx]
            for i = 1, #uids, batch_size do
                local last = math.min(i + batch_size - 1, #uids)
                local id_strs = {}
                for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                local rows = must_query(sc.mysql, string.format(
                    "SELECT uid, value FROM mails WHERE uid IN (%s);", table.concat(id_strs, ",")), sc.tag .. ":load_mails")
                local ins = {}
                for _, r in ipairs(rows) do
                    local uid = tonumber(r.uid)
                    local mpb = pb_decode_b64("PBUserMailBox", r.value)
                    local unreceived = {}
                    for _, sm in ipairs(active_sys_mails) do
                        if sm.all_user or (sm.recv_set and sm.recv_set[uid]) then
                            unreceived[#unreceived + 1] = { orig_mail_id = sm.orig_mail_id, mail_data = sm.mail_data }
                        end
                    end
                    local new_mpb, added = merge_core.materialize_system_mails(mpb, unreceived, sysmail_n_base)
                    materialized_total = materialized_total + added
                    local pb_b64 = pb_encode_b64("PBUserMailBox", new_mpb)
                    local json_b64 = crypt.base64encode(json.encode(new_mpb))
                    ins[#ins + 1] = { uid = uid, value = pb_b64, json = json_b64 }
                end
                mail_total = mail_total + batch_insert_rows(tgt_mysql, "mails", { "uid", "value", "json" }, ins, batch_size)
            end
        end
    end
    if table_exists(tgt_mysql, cfg.target.mysql.database, "system_mail") then
        must_query(tgt_mysql, string.format("ALTER TABLE system_mail AUTO_INCREMENT = %d;", sysmail_n_base + 1), "set_sysmail_autoinc")
    end
    log_info("邮箱合并完成: %d 人, 实体化未领有效系统邮件 %d 封, system_mail AUTO_INCREMENT = %d",
        mail_total, materialized_total, sysmail_n_base + 1)

    ----------------------------------------------------------------------------
    -- 11. 交易行合并（保留卖家原样继续在售 + 官方 GM_UID=100 按策略保留 + ID 偏移 + 重建 trades PB & Redis trade_product_data）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 10] 合并交易行 (trade_product / trade_log / trade_record / trades + Redis) ====")
    local MARKET_GM_UIDS = { [100] = true }
    local gm_market_mode = cfg.gm_market_mode or "s1_only" -- "s1_only"(默认仅保留主服S1官方挂单) | "all" | "drop"
    local function allow_gm_market_seller(suid, src_idx)
        if not MARKET_GM_UIDS[suid] then return false end
        if gm_market_mode == "all" then return true end
        if gm_market_mode == "s1_only" and src_idx == 1 then return true end
        return false
    end

    local seller_onsale_trade_ids = {} -- [uid] = { new_trade_id, ... }
    local redis_trade_ops = {}
    local trade_onsale_cnt, trade_gm_onsale_cnt, trade_takedown_cnt, trade_log_cnt = 0, 0, 0, 0
    local all_trade_records = {}

    for idx, sc in ipairs(src_conns) do
        local t_off = offsets[idx].trade_id
        local tl_off = offsets[idx].trade_log_id

        -- 11.1 trade_product
        if table_exists(sc.mysql, sc.cfg.mysql.database, "trade_product") then
            local tcols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "trade_product")
            local last_id = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM trade_product WHERE trade_id > %d AND state IN (1, 2) ORDER BY trade_id ASC LIMIT %d;",
                    last_id, batch_size), sc.tag .. ":trade_product")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_id = tonumber(r.trade_id)
                    local suid = tonumber(r.seller_uid)
                    local is_player = keep_map[suid] ~= nil
                    local is_gm = (not is_player) and allow_gm_market_seller(suid, idx)
                        and (tonumber(r.state) == merge_core.TRADE_STATE.ON_SALE)
                    if is_player or is_gm then
                        local new_tid = last_id + t_off
                        r.trade_id = new_tid
                        ins[#ins + 1] = r
                        if tonumber(r.state) == merge_core.TRADE_STATE.ON_SALE then
                            trade_onsale_cnt = trade_onsale_cnt + 1
                            if is_gm then
                                trade_gm_onsale_cnt = trade_gm_onsale_cnt + 1
                            else
                                local list = seller_onsale_trade_ids[suid]
                                if not list then list = {}; seller_onsale_trade_ids[suid] = list end
                                list[#list + 1] = new_tid
                            end

                            -- 重建 Redis trade_product_data（对齐 Database.gettradeproductwithnum 结构）
                            local pdata = {
                                trade_id = new_tid,
                                seller_uid = suid,
                                config_id = tonumber(r.config_id) or 0,
                                total_num = tonumber(r.total_num) or 0,
                                beg_ts = tonumber(r.beg_ts) or 0,
                                end_ts = tonumber(r.end_ts) or 0,
                                state = merge_core.TRADE_STATE.ON_SALE,
                                trade_data = {
                                    single_price = tonumber(r.single_price) or 0,
                                    sale_num = tonumber(r.sale_num) or 0,
                                    now_num = tonumber(r.now_num) or 0,
                                },
                            }
                            redis_trade_ops[#redis_trade_ops + 1] = { "HSET", "trade_product_data", tostring(new_tid), json.encode(pdata) }
                            if #redis_trade_ops >= 1000 then
                                redis_pipeline_flush(tgt_redis, redis_trade_ops)
                                redis_trade_ops = {}
                            end
                        else
                            trade_takedown_cnt = trade_takedown_cnt + 1
                        end
                    end
                end
                batch_insert_rows(tgt_mysql, "trade_product", tcols, ins, batch_size)
            end
        end

        -- 11.2 trade_log（偏移 log_id & trade_id，跳过淘汰卖家的待发款标记）
        if table_exists(sc.mysql, sc.cfg.mysql.database, "trade_log") then
            local lcols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "trade_log")
            local last_lid = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM trade_log WHERE log_id > %d ORDER BY log_id ASC LIMIT %d;", last_lid, batch_size), sc.tag .. ":trade_log")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_lid = tonumber(r.log_id)
                    local suid, buid = tonumber(r.seller_uid), tonumber(r.buyer_uid)
                    if keep_map[suid] or keep_map[buid] then
                        r.log_id = last_lid + tl_off
                        r.trade_id = (tonumber(r.trade_id) or 0) + t_off
                        if not keep_map[suid] then
                            r.send_mail = 1
                            if r.gm_return_sign ~= nil then r.gm_return_sign = 0 end
                        end
                        ins[#ins + 1] = r
                    end
                end
                trade_log_cnt = trade_log_cnt + batch_insert_rows(tgt_mysql, "trade_log", lcols, ins, batch_size)
            end
        end

        -- 11.3 trade_record
        if table_exists(sc.mysql, sc.cfg.mysql.database, "trade_record") then
            local rrows = must_query(sc.mysql, "SELECT * FROM trade_record;", sc.tag .. ":trade_record")
            for _, r in ipairs(rrows) do all_trade_records[#all_trade_records + 1] = r end
        end

        -- 11.4 玩家 trades 表（重建 trade_ids 对齐偏移后的在售商品，偏移 log_ids）
        if table_exists(sc.mysql, sc.cfg.mysql.database, "trades") then
            local uids = keep_uids_by_src[idx]
            for i = 1, #uids, batch_size do
                local last = math.min(i + batch_size - 1, #uids)
                local id_strs = {}
                for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                local rows = must_query(sc.mysql, string.format(
                    "SELECT uid, value FROM trades WHERE uid IN (%s);", table.concat(id_strs, ",")), sc.tag .. ":load_trades")
                local ins = {}
                for _, r in ipairs(rows) do
                    local uid = tonumber(r.uid)
                    local tpb = pb_decode_b64("PBSelfTradeInfo", r.value)
                    tpb.trade_ids = seller_onsale_trade_ids[uid] or {}
                    if type(tpb.log_ids) == "table" then
                        for k, lid in ipairs(tpb.log_ids) do
                            tpb.log_ids[k] = (tonumber(lid) or 0) + tl_off
                        end
                    end
                    local pb_b64 = pb_encode_b64("PBSelfTradeInfo", tpb)
                    ins[#ins + 1] = { uid = uid, value = pb_b64, json = json.encode(tpb) }
                end
                batch_insert_rows(tgt_mysql, "trades", { "uid", "value", "json" }, ins, batch_size)
            end
        end
    end
    redis_pipeline_flush(tgt_redis, redis_trade_ops)

    if table_exists(tgt_mysql, cfg.target.mysql.database, "trade_record") and #all_trade_records > 0 then
        local merged_tr = merge_core.merge_market_records(all_trade_records, "trade_config_id")
        local tr_cols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "trade_record")
        batch_insert_rows(tgt_mysql, "trade_record", tr_cols, merged_tr, batch_size)
    end
    log_info("交易行合并完成: 继续在售=%d(其中GM官方=%d, 策略=%s), 待退货=%d, 交易日志=%d, Redis trade_product_data 已重建",
        trade_onsale_cnt, trade_gm_onsale_cnt, gm_market_mode, trade_takedown_cnt, trade_log_cnt)

    ----------------------------------------------------------------------------
    -- 12. 皮肤交易行合并（保留卖家原样继续在售 + 官方 GM_UID=100 按策略保留 + ID 偏移 + 重建 skintrades & Redis skin_trade_product_data）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 11] 合并皮肤交易行 (skin_trade_* / skintrades + Redis) ====")
    local seller_onsale_skin_ids = {}
    local redis_skin_ops = {}
    local skin_onsale_cnt, skin_gm_onsale_cnt, skin_takedown_cnt, skin_log_cnt = 0, 0, 0, 0
    local all_skin_records = {}

    for idx, sc in ipairs(src_conns) do
        local s_off = offsets[idx].skin_trade_id
        local sl_off = offsets[idx].skin_trade_log_id

        if table_exists(sc.mysql, sc.cfg.mysql.database, "skin_trade_product") then
            local scols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "skin_trade_product")
            local last_id = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM skin_trade_product WHERE skin_trade_id > %d AND state IN (1, 2) ORDER BY skin_trade_id ASC LIMIT %d;",
                    last_id, batch_size), sc.tag .. ":skin_trade_product")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_id = tonumber(r.skin_trade_id)
                    local suid = tonumber(r.seller_uid)
                    local is_player = keep_map[suid] ~= nil
                    local is_gm = (not is_player) and allow_gm_market_seller(suid, idx)
                        and (tonumber(r.state) == merge_core.TRADE_STATE.ON_SALE)
                    if is_player or is_gm then
                        local new_sid = last_id + s_off
                        r.skin_trade_id = new_sid
                        ins[#ins + 1] = r
                        if tonumber(r.state) == merge_core.TRADE_STATE.ON_SALE then
                            skin_onsale_cnt = skin_onsale_cnt + 1
                            if is_gm then
                                skin_gm_onsale_cnt = skin_gm_onsale_cnt + 1
                            else
                                local list = seller_onsale_skin_ids[suid]
                                if not list then list = {}; seller_onsale_skin_ids[suid] = list end
                                list[#list + 1] = new_sid
                            end

                            local pdata = {
                                skin_trade_id = new_sid,
                                seller_uid = suid,
                                config_id = tonumber(r.config_id) or 0,
                                total_num = tonumber(r.total_num) or 0,
                                beg_ts = tonumber(r.beg_ts) or 0,
                                end_ts = tonumber(r.end_ts) or 0,
                                state = merge_core.TRADE_STATE.ON_SALE,
                                uniqid = tonumber(r.uniqid) or 0,
                                skin_trade_data = {
                                    single_price = tonumber(r.single_price) or 0,
                                    sale_num = tonumber(r.sale_num) or 0,
                                    now_num = tonumber(r.now_num) or 0,
                                },
                            }
                            redis_skin_ops[#redis_skin_ops + 1] = { "HSET", "skin_trade_product_data", tostring(new_sid), json.encode(pdata) }
                            if #redis_skin_ops >= 1000 then
                                redis_pipeline_flush(tgt_redis, redis_skin_ops)
                                redis_skin_ops = {}
                            end
                        else
                            skin_takedown_cnt = skin_takedown_cnt + 1
                        end
                    end
                end
                batch_insert_rows(tgt_mysql, "skin_trade_product", scols, ins, batch_size)
            end
        end

        if table_exists(sc.mysql, sc.cfg.mysql.database, "skin_trade_log") then
            local lcols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "skin_trade_log")
            local last_lid = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM skin_trade_log WHERE log_id > %d ORDER BY log_id ASC LIMIT %d;", last_lid, batch_size), sc.tag .. ":skin_trade_log")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_lid = tonumber(r.log_id)
                    local suid, buid = tonumber(r.seller_uid), tonumber(r.buyer_uid)
                    if keep_map[suid] or keep_map[buid] then
                        r.log_id = last_lid + sl_off
                        r.skin_trade_id = (tonumber(r.skin_trade_id) or 0) + s_off
                        if not keep_map[suid] then r.send_mail = 1 end
                        ins[#ins + 1] = r
                    end
                end
                skin_log_cnt = skin_log_cnt + batch_insert_rows(tgt_mysql, "skin_trade_log", lcols, ins, batch_size)
            end
        end

        if table_exists(sc.mysql, sc.cfg.mysql.database, "skin_trade_record") then
            local rrows = must_query(sc.mysql, "SELECT * FROM skin_trade_record;", sc.tag .. ":skin_trade_record")
            for _, r in ipairs(rrows) do all_skin_records[#all_skin_records + 1] = r end
        end

        if table_exists(sc.mysql, sc.cfg.mysql.database, "skintrades") then
            local uids = keep_uids_by_src[idx]
            for i = 1, #uids, batch_size do
                local last = math.min(i + batch_size - 1, #uids)
                local id_strs = {}
                for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                local rows = must_query(sc.mysql, string.format(
                    "SELECT uid, value FROM skintrades WHERE uid IN (%s);", table.concat(id_strs, ",")), sc.tag .. ":load_skintrades")
                local ins = {}
                for _, r in ipairs(rows) do
                    local uid = tonumber(r.uid)
                    local spb = pb_decode_b64("PBSelfSkinTradeInfo", r.value)
                    spb.skin_trade_ids = seller_onsale_skin_ids[uid] or {}
                    if type(spb.log_ids) == "table" then
                        for k, lid in ipairs(spb.log_ids) do
                            spb.log_ids[k] = (tonumber(lid) or 0) + sl_off
                        end
                    end
                    local pb_b64 = pb_encode_b64("PBSelfSkinTradeInfo", spb)
                    ins[#ins + 1] = { uid = uid, value = pb_b64, json = json.encode(spb) }
                end
                batch_insert_rows(tgt_mysql, "skintrades", { "uid", "value", "json" }, ins, batch_size)
            end
        end
    end
    redis_pipeline_flush(tgt_redis, redis_skin_ops)

    if table_exists(tgt_mysql, cfg.target.mysql.database, "skin_trade_record") and #all_skin_records > 0 then
        local merged_sr = merge_core.merge_market_records(all_skin_records, "skin_trade_config_id")
        local sr_cols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "skin_trade_record")
        batch_insert_rows(tgt_mysql, "skin_trade_record", sr_cols, merged_sr, batch_size)
    end
    log_info("皮肤交易行合并完成: 继续在售=%d, 待退货=%d, 日志=%d, Redis skin_trade_product_data 已重建",
        skin_onsale_cnt, skin_takedown_cnt, skin_log_cnt)

    ----------------------------------------------------------------------------
    -- 13. 拍卖行合并（四象限精准分流 + 退货防洗钱 + 退币写 auction_wait_mail + 重建 Redis）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 12] 合并拍卖行 (auction_product / auction_log / auctions + Redis) ====")
    local seller_onsale_auction_ids = {}
    local kept_onsale_auction_set = {}
    local redis_auc_ops = {}
    local auc_keep_cnt, auc_return_seller_cnt, auc_refund_buyer_cnt, auc_drop_cnt, auc_log_cnt = 0, 0, 0, 0, 0
    local auc_wait_migrated_cnt = 0

    for idx, sc in ipairs(src_conns) do
        local a_off = offsets[idx].auction_id
        local al_off = offsets[idx].auction_log_id

        -- 13.1 auction_product
        if table_exists(sc.mysql, sc.cfg.mysql.database, "auction_product") then
            local acols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "auction_product")
            local last_id = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM auction_product WHERE auction_id > %d AND state IN (1, 2) ORDER BY auction_id ASC LIMIT %d;",
                    last_id, batch_size), sc.tag .. ":auction_product")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_id = tonumber(r.auction_id)
                    local action, mod_row, refund_wait = merge_core.route_auction_product(r, a_off, keep_map, now_ts)
                    if action == "keep_onsale" then
                        auc_keep_cnt = auc_keep_cnt + 1
                        local new_aid = mod_row.new_auction_id
                        r.auction_id = new_aid
                        r.state = mod_row.new_state
                        r.buyer_uid = mod_row.new_buyer_uid
                        ins[#ins + 1] = r

                        kept_onsale_auction_set[new_aid] = true
                        local suid = tonumber(r.seller_uid)
                        local list = seller_onsale_auction_ids[suid]
                        if not list then list = {}; seller_onsale_auction_ids[suid] = list end
                        list[#list + 1] = new_aid

                        local item_tbl = {}
                        if r.item_data and r.item_data ~= "" then
                            item_tbl = pb_decode_b64("PBItemData", r.item_data) or {}
                        end
                        local pdata = {
                            auction_id = new_aid,
                            seller_uid = suid,
                            config_id = tonumber(r.config_id) or 0,
                            uniqid = tonumber(r.uniqid) or 0,
                            item_data = item_tbl,
                            beg_ts = tonumber(r.beg_ts) or 0,
                            end_ts = tonumber(r.end_ts) or 0,
                            delay_cnt = tonumber(r.delay_cnt) or 0,
                            state = merge_core.TRADE_STATE.ON_SALE,
                            auction_data = {
                                start_price = tonumber(r.start_price) or 0,
                                buyout_price = tonumber(r.buyout_price) or 0,
                                cur_price = tonumber(r.cur_price) or 0,
                                buyer_uid = tonumber(r.buyer_uid) or 0,
                            },
                        }
                        redis_auc_ops[#redis_auc_ops + 1] = { "HSET", "auction_product_data", tostring(new_aid), json.encode(pdata) }
                    elseif action == "return_to_seller" then
                        -- 卖家保留 + 买家淘汰（或原本就是 TAKE_DOWNING）-> 置 TAKE_DOWNING 退回商品给卖家防洗钱
                        auc_return_seller_cnt = auc_return_seller_cnt + 1
                        r.auction_id = mod_row.new_auction_id
                        r.state = mod_row.new_state
                        r.buyer_uid = mod_row.new_buyer_uid
                        ins[#ins + 1] = r
                    elseif action == "refund_buyer" then
                        -- 卖家淘汰 + 买家保留 -> 取消拍品并写入目标 Redis auction_wait_mail<buyer_uid> 全额退币
                        auc_refund_buyer_cnt = auc_refund_buyer_cnt + 1
                        local field_key = tostring(refund_wait.auction_id) .. "_" .. tostring(refund_wait.price)
                        redis_auc_ops[#redis_auc_ops + 1] = {
                            "HSET", "auction_wait_mail" .. tostring(refund_wait.uid), field_key, json.encode(refund_wait)
                        }
                    else
                        auc_drop_cnt = auc_drop_cnt + 1
                    end

                    if #redis_auc_ops >= 1000 then
                        redis_pipeline_flush(tgt_redis, redis_auc_ops)
                        redis_auc_ops = {}
                    end
                end
                batch_insert_rows(tgt_mysql, "auction_product", acols, ins, batch_size)
            end
        end

        -- 13.2 auction_log
        if table_exists(sc.mysql, sc.cfg.mysql.database, "auction_log") then
            local lcols = get_table_columns(tgt_mysql, cfg.target.mysql.database, "auction_log")
            local last_lid = 0
            while true do
                local rows = must_query(sc.mysql, string.format(
                    "SELECT * FROM auction_log WHERE log_id > %d ORDER BY log_id ASC LIMIT %d;", last_lid, batch_size), sc.tag .. ":auction_log")
                if #rows == 0 then break end
                local ins = {}
                for _, r in ipairs(rows) do
                    last_lid = tonumber(r.log_id)
                    local suid, buid = tonumber(r.seller_uid), tonumber(r.buyer_uid)
                    if keep_map[suid] or keep_map[buid] then
                        r.log_id = last_lid + al_off
                        r.auction_id = (tonumber(r.auction_id) or 0) + a_off
                        if not keep_map[suid] then r.send_seller_mail = 1 end
                        if not keep_map[buid] then r.send_buyer_mail = 1 end
                        ins[#ins + 1] = r
                    end
                end
                auc_log_cnt = auc_log_cnt + batch_insert_rows(tgt_mysql, "auction_log", lcols, ins, batch_size)
            end
        end

        -- 13.3 迁移原源服 Redis 中保留玩家的 auction_wait_mail<uid>（带 auction_id 偏移）
        for _, uid in ipairs(keep_uids_by_src[idx]) do
            local hres = redis_exec(sc.redis, "hgetall", "auction_wait_mail" .. tostring(uid))
            if type(hres) == "table" and #hres > 0 then
                for k = 1, #hres, 2 do
                    local raw_val = hres[k + 1]
                    if type(raw_val) == "string" and #raw_val > 0 then
                        local ok_j, wdata = pcall(json.decode, raw_val)
                        if ok_j and type(wdata) == "table" then
                            wdata.auction_id = (tonumber(wdata.auction_id) or 0) + a_off
                            local new_field = tostring(wdata.auction_id) .. "_" .. tostring(wdata.price)
                            redis_auc_ops[#redis_auc_ops + 1] = {
                                "HSET", "auction_wait_mail" .. tostring(uid), new_field, json.encode(wdata)
                            }
                            auc_wait_migrated_cnt = auc_wait_migrated_cnt + 1
                            if #redis_auc_ops >= 1000 then
                                redis_pipeline_flush(tgt_redis, redis_auc_ops)
                                redis_auc_ops = {}
                            end
                        end
                    end
                end
            end
        end

        -- 13.4 玩家 auctions 表（同步偏移 auction_ids / log_ids / focus_auctionid_ts / ever_buy_auction_uid）
        if table_exists(sc.mysql, sc.cfg.mysql.database, "auctions") then
            local uids = keep_uids_by_src[idx]
            for i = 1, #uids, batch_size do
                local last = math.min(i + batch_size - 1, #uids)
                local id_strs = {}
                for j = i, last do id_strs[#id_strs + 1] = tostring(uids[j]) end
                local rows = must_query(sc.mysql, string.format(
                    "SELECT uid, value FROM auctions WHERE uid IN (%s);", table.concat(id_strs, ",")), sc.tag .. ":load_auctions")
                local ins = {}
                for _, r in ipairs(rows) do
                    local uid = tonumber(r.uid)
                    local apb = pb_decode_b64("PBSelfAuctionInfo", r.value)
                    apb.auction_ids = seller_onsale_auction_ids[uid] or {}
                    if type(apb.log_ids) == "table" then
                        for k, lid in ipairs(apb.log_ids) do
                            apb.log_ids[k] = (tonumber(lid) or 0) + al_off
                        end
                    end
                    if type(apb.focus_auctionid_ts) == "table" then
                        local new_focus = {}
                        for old_aid, ts in pairs(apb.focus_auctionid_ts) do
                            local naid = (tonumber(old_aid) or 0) + a_off
                            if kept_onsale_auction_set[naid] then
                                new_focus[naid] = ts
                            end
                        end
                        apb.focus_auctionid_ts = new_focus
                    end
                    if type(apb.ever_buy_auction_uid) == "table" then
                        local new_ever = {}
                        for old_aid, win_uid in pairs(apb.ever_buy_auction_uid) do
                            local naid = (tonumber(old_aid) or 0) + a_off
                            new_ever[naid] = win_uid
                        end
                        apb.ever_buy_auction_uid = new_ever
                    end
                    local pb_b64 = pb_encode_b64("PBSelfAuctionInfo", apb)
                    ins[#ins + 1] = { uid = uid, value = pb_b64, json = json.encode(apb) }
                end
                batch_insert_rows(tgt_mysql, "auctions", { "uid", "value", "json" }, ins, batch_size)
            end
        end
    end
    redis_pipeline_flush(tgt_redis, redis_auc_ops)
    log_info("拍卖行合并完成: 继续在售=%d, 退货给保留卖家=%d, 退币给保留买家=%d, 丢弃=%d, 日志=%d, 迁移原待退币=%d",
        auc_keep_cnt, auc_return_seller_cnt, auc_refund_buyer_cnt, auc_drop_cnt, auc_log_cnt, auc_wait_migrated_cnt)

    ----------------------------------------------------------------------------
    -- 14. 迁移剩余 Redis 业务数据（battle_settle / battle_return / battle_report_simple / 排行榜）
    ----------------------------------------------------------------------------
    log_info("==== [Phase 13] 迁移 Redis 战报/结算队列 & 合并重排周榜/总榜 ====")
    local redis_misc_ops = {}
    local settle_migrated, return_migrated, report_simple_migrated = 0, 0, 0

    for idx, sc in ipairs(src_conns) do
        -- 14.1 battle_settle_<uid> & battle_return_<uid>（若停服前仍有极少量未消费离线结算）
        for _, uid in ipairs(keep_uids_by_src[idx]) do
            local s_items = redis_exec(sc.redis, "lrange", "battle_settle_" .. tostring(uid), 0, -1)
            if type(s_items) == "table" and #s_items > 0 then
                for _, v in ipairs(s_items) do
                    redis_misc_ops[#redis_misc_ops + 1] = { "RPUSH", "battle_settle_" .. tostring(uid), v }
                    settle_migrated = settle_migrated + 1
                end
            end
            local r_items = redis_exec(sc.redis, "lrange", "battle_return_" .. tostring(uid), 0, -1)
            if type(r_items) == "table" and #r_items > 0 then
                for _, v in ipairs(r_items) do
                    redis_misc_ops[#redis_misc_ops + 1] = { "RPUSH", "battle_return_" .. tostring(uid), v }
                    return_migrated = return_migrated + 1
                end
            end
            if #redis_misc_ops >= 1000 then
                redis_pipeline_flush(tgt_redis, redis_misc_ops)
                redis_misc_ops = {}
            end
        end
    end

    -- 14.2 battle_report_simple（按 kept_battle_report_ids 按源服批量 HMGET 迁移）
    local rids_by_src = {}
    for idx = 1, #src_conns do rids_by_src[idx] = {} end
    for rid, sidx in pairs(kept_battle_report_ids) do
        local list = rids_by_src[sidx]
        list[#list + 1] = tostring(rid)
    end
    for idx, sc in ipairs(src_conns) do
        local rlist = rids_by_src[idx]
        for i = 1, #rlist, 200 do
            local last = math.min(i + 199, #rlist)
            local batch_args = { "battle_report_simple" }
            for j = i, last do batch_args[#batch_args + 1] = rlist[j] end
            local vals = redis_exec(sc.redis, "hmget", batch_args)
            if type(vals) == "table" then
                for j = i, last do
                    local raw = vals[j - i + 1]
                    if type(raw) == "string" and #raw > 0 then
                        redis_misc_ops[#redis_misc_ops + 1] = { "HSET", "battle_report_simple", rlist[j], raw }
                        report_simple_migrated = report_simple_migrated + 1
                    end
                end
            end
            if #redis_misc_ops >= 1000 then
                redis_pipeline_flush(tgt_redis, redis_misc_ops)
                redis_misc_ops = {}
            end
        end
    end
    redis_pipeline_flush(tgt_redis, redis_misc_ops)
    log_info("战报/结算 Redis 迁移完成: battle_settle=%d, battle_return=%d, battle_report_simple=%d",
        settle_migrated, return_migrated, report_simple_migrated)

    -- 14.3 排行榜合并重排（自动合并 static/table/RankBoard.lua 与 3 源服 Redis 中实际存在的所有 rank:<id> / rank_reward:<id>，完全兼容海外线上任意榜单版本）
    local rank_type_set = {}
    for _, b in ipairs(load_active_rank_types()) do
        rank_type_set[b.rank_type] = true
    end
    for _, sc in ipairs(src_conns) do
        for _, pat in ipairs({ "rank:*", "rank_reward:*" }) do
            local keys = redis_exec(sc.redis, "keys", pat)
            if type(keys) == "table" then
                for _, k in ipairs(keys) do
                    local num_str = tostring(k):match("^rank:(%d+)$") or tostring(k):match("^rank_reward:(%d+)$")
                    local rt = num_str and tonumber(num_str) or nil
                    if rt then rank_type_set[rt] = true end
                end
            end
        end
    end
    local active_rank_ids = {}
    for rt, _ in pairs(rank_type_set) do active_rank_ids[#active_rank_ids + 1] = rt end
    table.sort(active_rank_ids)
    log_info("发现待合并排行榜总数 (配置+源Redis并集): %d", #active_rank_ids)
    local rank_summary = {}

    for _, rt in ipairs(active_rank_ids) do
        local src_boards = {}
        local src_rewards = {}
        for idx, sc in ipairs(src_conns) do
            local raw_b = redis_exec(sc.redis, "get", "rank:" .. tostring(rt))
            if type(raw_b) == "string" and #raw_b > 0 then
                local ok_j, dec_b = pcall(json.decode, raw_b)
                if ok_j and type(dec_b) == "table" then
                    src_boards[#src_boards + 1] = dec_b
                end
            end
            local raw_rw = redis_exec(sc.redis, "get", "rank_reward:" .. tostring(rt))
            if type(raw_rw) == "string" and #raw_rw > 0 then
                local ok_j, dec_rw = pcall(json.decode, raw_rw)
                if ok_j and type(dec_rw) == "table" then
                    src_rewards[#src_rewards + 1] = dec_rw
                end
            end
        end

        if #src_boards > 0 then
            local merged_vols, player_cnt = merge_core.merge_rank_boards(rt, src_boards, keep_map, renamed_map, kept_guild_info, now_ts)
            redis_exec(tgt_redis, "set", "rank:" .. tostring(rt), json.encode(merged_vols))
            rank_summary[tostring(rt)] = { players = player_cnt, volumes = #merged_vols, unclaimed_rewards = 0 }
        end

        local merged_rw, rw_cnt = merge_core.merge_rank_rewards(rt, src_rewards, keep_map)
        if next(merged_rw) ~= nil then
            redis_exec(tgt_redis, "set", "rank_reward:" .. tostring(rt), json.encode(merged_rw))
            rank_summary[tostring(rt)] = rank_summary[tostring(rt)] or { players = 0, volumes = 0, unclaimed_rewards = 0 }
            rank_summary[tostring(rt)].unclaimed_rewards = rw_cnt
        end
    end

    -- rank:refresh_mark 取三服最新 week
    local max_week_mark = 0
    for _, sc in ipairs(src_conns) do
        local raw_m = redis_exec(sc.redis, "get", "rank:refresh_mark")
        if type(raw_m) == "string" and #raw_m > 0 then
            local ok_j, m = pcall(json.decode, raw_m)
            if ok_j and type(m) == "table" and (tonumber(m.week) or 0) > max_week_mark then
                max_week_mark = tonumber(m.week)
            end
        end
    end
    if max_week_mark > 0 then
        redis_exec(tgt_redis, "set", "rank:refresh_mark", json.encode({ week = max_week_mark }))
    end
    log_info("排行榜合并重排完成 (rank:refresh_mark week=%d)", max_week_mark)

    ----------------------------------------------------------------------------
    -- 15. 输出合服总结报告 & 清理连接
    ----------------------------------------------------------------------------
    local elapsed = os.time() - start_ts
    local report = {
        elapsed_sec = elapsed,
        total_input_accounts = #candidates,
        kept_accounts = keep_cnt,
        dropped_accounts = drop_cnt,
        conflict_steamids = decision.conflict_count,
        renamed_players = rename_cnt,
        dropped_paid_order_rows = #dropped_paid_rows,
        account_auto_increment = new_uid_autoinc,
        system_mail_n_base = sysmail_n_base,
        materialized_sysmails = materialized_total,
        trade = { onsale = trade_onsale_cnt, gm_onsale = trade_gm_onsale_cnt, gm_market_mode = gm_market_mode, takedown = trade_takedown_cnt, logs = trade_log_cnt },
        skin_trade = { onsale = skin_onsale_cnt, gm_onsale = skin_gm_onsale_cnt, gm_market_mode = gm_market_mode, takedown = skin_takedown_cnt, logs = skin_log_cnt },
        auction = {
            onsale = auc_keep_cnt,
            return_to_seller = auc_return_seller_cnt,
            refund_to_buyer = auc_refund_buyer_cnt,
            dropped = auc_drop_cnt,
            logs = auc_log_cnt,
            migrated_wait_mails = auc_wait_migrated_cnt,
        },
        redis_misc = {
            battle_settle = settle_migrated,
            battle_return = return_migrated,
            battle_report_simple = report_simple_migrated,
        },
        ranks = rank_summary,
        unhandled_nonempty_tables = unhandled_nonempty,
        offsets = offsets,
    }

    local rpath = export_dir .. "/merge_report.json"
    local rf = assert(io.open(rpath, "wb"))
    rf:write(json.pretty_encode(report))
    rf:close()

    for _, sc in ipairs(src_conns) do
        pcall(function() sc.mysql:disconnect() end)
    end
    if tgt_mysql then pcall(function() tgt_mysql:disconnect() end) end

    log_info("==================================================================")
    log_info("海外三服合一执行成功！耗时 %d 秒，报告已写入: %s", elapsed, rpath)
    log_info("下一步：请立即运行 verify_merge.lua 进行全量自动核对！")
    log_info("==================================================================")
end

moon.async(function()
    local ok, err = xpcall(main, debug.traceback)
    if not ok then
        log_err("合服执行失败:\n%s", tostring(err))
        os.exit(1)
    end
    moon.exit(0)
end)

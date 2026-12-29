---__init__
-- 海外三服合一全链路真实 MySQL + Redis 集成自测脚本
-- 完全隔离运行于临时测试库 (merge_test_s1/s2/s3/merged/meta) 与 Redis (db 11~14)，绝不触碰线上/本地 mgame 与 db 0！
-- 模式：
--   .\moon\moon.exe tools/merge/test_merge_e2e.lua setup
--   .\moon\moon.exe tools/merge/test_merge_e2e.lua assert
--   .\moon\moon.exe tools/merge/test_merge_e2e.lua cleanup
if _G["__init__"] then
    return {
        thread = 1,
        enable_stdout = true,
        loglevel = "INFO",
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "../../?.lua",
            "../../?/init.lua",
            "../../moon/lualib/?.lua",
            "../../moon/service/?.lua",
        }, ";")
    }
end

local moon = require("moon")
local pb = require("pb")
local crypt = require("crypt")
local json = require("json")
local mysql = require("moon.db.mysql")
local redis = require("moon.db.redis")

local arg = moon.args()
local mode = arg[1] or "setup"

local MYSQL_BASE = {
    host = "127.0.0.1",
    port = 3306,
    user = "root",
    password = "root",
    auth_plugin = "mysql_native_password",
    timeout = 10000,
    max_packet_size = 64 * 1024 * 1024,
}

local TEST_DBS = {
    s1 = "merge_test_s1",
    s2 = "merge_test_s2",
    s3 = "merge_test_s3",
    merged = "merge_test_merged",
    meta = "merge_test_meta",
}

local REDIS_DBS = { s1 = 11, s2 = 12, s3 = 13, merged = 14 }

local function load_pb(file)
    local f = io.open(file, "rb") or io.open("../../" .. file, "rb")
    assert(f, "cannot open proto: " .. file)
    local c = f:read("*a")
    f:close()
    assert(pb.load(c))
end

local function connect_mysql(db_name)
    local opts = {}
    for k, v in pairs(MYSQL_BASE) do opts[k] = v end
    opts.database = db_name
    local conn = assert(mysql.connect(opts))
    assert(not conn.badresult, tostring(conn.message))
    conn:query("SET NAMES utf8mb4;")
    return conn
end

local function q(conn, sql, tag)
    local res = conn:query(sql)
    if not res or res.badresult then
        error(string.format("SQL[%s] failed: %s\n%s", tostring(tag), tostring(res and (res.message or res.err)), sql:sub(1, 300)))
    end
    return res
end

local function sq(s)
    return mysql.quote_sql_str(tostring(s))
end

local function pb_b64(name, tbl)
    return crypt.base64encode(pb.encode(name, tbl))
end

local function pb_dec_b64(name, b64)
    return pb.decode(name, crypt.base64decode(b64))
end

local function rconn(db_idx)
    return assert(redis.connect({ host = "127.0.0.1", port = 6379, db = db_idx, timeout = 5000 }))
end

local function rexec(rc, cmd, ...)
    local res, err = rc[cmd](rc, ...)
    if res == false or res == redis.socket_error then
        error("Redis " .. cmd .. " failed: " .. tostring(err))
    end
    return res
end

local function clone_mgame_schema(admin_conn, target_db)
    q(admin_conn, string.format("DROP DATABASE IF EXISTS `%s`;", target_db), "drop:" .. target_db)
    q(admin_conn, string.format("CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;", target_db), "create:" .. target_db)
    local src = connect_mysql("mgame")
    local dst = connect_mysql(target_db)
    q(dst, "SET FOREIGN_KEY_CHECKS = 0;", "fk0")
    local tbls = q(src, "SELECT table_name FROM information_schema.tables WHERE table_schema='mgame' AND table_type='BASE TABLE';", "list")
    for _, r in ipairs(tbls) do
        local tn = r.table_name or r.TABLE_NAME
        local ddl = q(src, string.format("SHOW CREATE TABLE `%s`;", tn), "ddl:" .. tn)
        local sql = (ddl[1]["Create Table"] or ddl[1]["CREATE TABLE"]):gsub("AUTO_INCREMENT=%d+", "AUTO_INCREMENT=1")
        q(dst, sql .. ";", "mk:" .. tn)
    end
    q(dst, "SET FOREIGN_KEY_CHECKS = 1;", "fk1")
    src:disconnect()
    dst:disconnect()
end

local function has_col(conn, db, tbl, col)
    local r = q(conn, string.format(
        "SELECT COUNT(*) AS cnt FROM information_schema.columns WHERE table_schema=%s AND table_name=%s AND column_name=%s;",
        sq(db), sq(tbl), sq(col)), "has_col")
    return (tonumber(r[1].cnt) or 0) > 0
end

local function insert_account(conn, db, a)
    local has_chat = has_col(conn, db, "account", "ban_chat_ts")
    if has_chat then
        q(conn, string.format([[
            INSERT INTO account (user_id, authkey, username, password_hash, is_demo, ban_end_ts, ban_trade_ts, ban_auction_ts, ban_chat_ts, create_time, last_login)
            VALUES (%d, %s, %s, '', %d, %d, %d, %d, %d, %s, %s);
        ]], a.uid, sq(a.ak), sq(a.nick), a.is_demo or 1, a.ban_end or 0, a.ban_trade or 0, a.ban_auc or 0, a.ban_chat or 0,
            sq(a.ctime or "2026-01-01 00:00:00"), sq(a.ltime or "2026-12-01 00:00:00")), "ins_acc")
    else
        q(conn, string.format([[
            INSERT INTO account (user_id, authkey, username, password_hash, is_demo, ban_end_ts, ban_trade_ts, ban_auction_ts, create_time, last_login)
            VALUES (%d, %s, %s, '', %d, %d, %d, %d, %s, %s);
        ]], a.uid, sq(a.ak), sq(a.nick), a.is_demo or 1, a.ban_end or 0, a.ban_trade or 0, a.ban_auc or 0,
            sq(a.ctime or "2026-01-01 00:00:00"), sq(a.ltime or "2026-12-01 00:00:00")), "ins_acc")
    end

    local attr = {
        uid = a.uid,
        plateform_id = a.ak,
        nick_name = a.nick,
        account_exp = a.exp or 0,
        sum_online_time = a.online or 0,
        guild_id = a.gid or 0,
        guild_name = a.gname or "",
        is_demo = a.is_demo or 1,
        battle_report_ids = a.rids or {},
    }
    q(conn, string.format("INSERT INTO user_attr (uid, value, json) VALUES (%d, %s, %s);",
        a.uid, sq(pb_b64("PBUserAttr", attr)), sq(crypt.base64encode(json.encode(attr)))), "ins_attr")

    -- 同步写入 coins / roles 验证 A 类纯拷贝表
    local coins = { coins_info = { [1001] = { coin_id = 1001, coin_count = a.uid } } }
    q(conn, string.format("INSERT INTO coins (uid, value, json, data_version) VALUES (%d, %s, %s, 1);",
        a.uid, sq(pb_b64("PBUserCoins", coins)), sq(json.encode(coins))), "ins_coins")
end

--------------------------------------------------------------------------------
-- SETUP: 构造 3 个仿真海外服
--------------------------------------------------------------------------------
local function do_setup()
    load_pb("protocol/proto.pb")
    local now_ts = os.time()
    local future_ts = now_ts + 86400 * 7

    -- 清空测试专用 Redis DB 11..14
    for _, db_idx in pairs(REDIS_DBS) do
        local rc = rconn(db_idx)
        rexec(rc, "flushdb")
    end

    -- 克隆真实 mgame 结构到 3 个源库，创建空的 merged & meta 库
    local admin = connect_mysql(nil)
    clone_mgame_schema(admin, TEST_DBS.s1)
    clone_mgame_schema(admin, TEST_DBS.s2)
    clone_mgame_schema(admin, TEST_DBS.s3)
    q(admin, string.format("DROP DATABASE IF EXISTS `%s`;", TEST_DBS.merged), "drop_merged")
    q(admin, string.format("CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;", TEST_DBS.merged), "mk_merged")
    q(admin, string.format("DROP DATABASE IF EXISTS `%s`;", TEST_DBS.meta), "drop_meta")
    q(admin, string.format("CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;", TEST_DBS.meta), "mk_meta")
    admin:disconnect()

    local c1, c2, c3 = connect_mysql(TEST_DBS.s1), connect_mysql(TEST_DBS.s2), connect_mysql(TEST_DBS.s3)
    local r1, r2, r3 = rconn(REDIS_DBS.s1), rconn(REDIS_DBS.s2), rconn(REDIS_DBS.s3)

    -- 账号设计（UID 分段：S1=100001+, S2=200001+, S3=300001+）：
    -- Steam1 (76561198000000001): S1(100001, exp=500, 付费600 -> 淘汰并导出!), S2(200001, exp=2500 -> 胜出!), S3(300001, exp=1000, ban_trade=888888, is_demo=0 -> 淘汰但聚合风控/正版!)
    -- Steam2 (76561198000000002): S1(100002, exp=0, 付费0 -> 淘汰), S3(300002, exp=0, 付费1200 -> 平局按充值胜出!)
    -- Steam3 (76561198000000003): S1(100003, exp=900, 昵称="一二三四五六七八九十", 保留)
    -- Steam4 (76561198000000004): S3(300003, exp=300, 昵称="一二三四五六七八九十" -> 10字中文重名截断改名!)
    -- Steam5 (76561198000000005): S2(200002, exp=400, 昵称="Hero", 保留)
    -- Steam6 (76561198000000006): S1(100004, exp=100, 昵称="Hero" -> 英文重名改名!)
    -- S1
    insert_account(c1, TEST_DBS.s1, { uid = 100001, ak = "76561198000000001", nick = "AlphaS1", exp = 500, gid = 90001, gname = "Dragon" })
    insert_account(c1, TEST_DBS.s1, { uid = 100002, ak = "76561198000000002", nick = "TieLow", exp = 0, gid = 90003, gname = "DeadGuild" })
    insert_account(c1, TEST_DBS.s1, { uid = 100003, ak = "76561198000000003", nick = "一二三四五六七八九十", exp = 900, gid = 90001, gname = "Dragon", rids = { 1700000000 * 4294967296 + 100003 } })
    insert_account(c1, TEST_DBS.s1, { uid = 100004, ak = "76561198000000006", nick = "Hero", exp = 100 })
    -- S2
    insert_account(c2, TEST_DBS.s2, { uid = 200001, ak = "76561198000000001", nick = "AlphaWin", exp = 2500, is_demo = 1, gid = 90002, gname = "Dragon" })
    insert_account(c2, TEST_DBS.s2, { uid = 200002, ak = "76561198000000005", nick = "Hero", exp = 400, gid = 90002, gname = "Dragon" })
    -- S3
    insert_account(c3, TEST_DBS.s3, { uid = 300001, ak = "76561198000000001", nick = "AlphaS3", exp = 1000, is_demo = 0, ban_trade = 888888, ban_end = 777777 })
    insert_account(c3, TEST_DBS.s3, { uid = 300002, ak = "76561198000000002", nick = "TieWin", exp = 0, is_demo = 0 })
    insert_account(c3, TEST_DBS.s3, { uid = 300003, ak = "76561198000000004", nick = "一二三四五六七八九十", exp = 300 })

    -- 公会：
    -- S1 guild 90001 ("Dragon", build_time=100): 会长 100001(淘汰!), 成员 100003(保留) -> 会长顺延给 100003!
    -- S1 guild 90003 ("DeadGuild"): 唯一成员 100002(淘汰) -> 应自动解散!
    -- S2 guild 90002 ("Dragon", build_time=200): 与 S1 重名! 会长 200001(保留), 成员 200002(保留) -> 应改名为 Dragon_1!
    local function ins_guild(conn, gpb)
        q(conn, string.format("INSERT INTO c_guild (guildId, value, json) VALUES (%d, %s, %s);",
            gpb.guild_id, sq(pb_b64("PBGuildInfoDB", gpb)), sq(json.encode(gpb))), "ins_guild")
    end
    ins_guild(c1, {
        guild_id = 90001, name = "Dragon", president_uid = 100001, build_ts = 100,
        members = {
            [100001] = { uid = 100001, nickname = "AlphaS1", duty_id = 1, join_ts = 10 },
            [100003] = { uid = 100003, nickname = "一二三四五六七八九十", duty_id = 2, join_ts = 20 },
        },
        apply_list = { { uid = 100002, nickname = "TieLow" }, { uid = 100004, nickname = "Hero" } },
    })
    ins_guild(c1, {
        guild_id = 90003, name = "DeadGuild", president_uid = 100002, build_ts = 150,
        members = { [100002] = { uid = 100002, nickname = "TieLow", duty_id = 1, join_ts = 10 } },
    })
    ins_guild(c2, {
        guild_id = 90002, name = "Dragon", president_uid = 200001, build_ts = 200,
        members = {
            [200001] = { uid = 200001, nickname = "AlphaWin", duty_id = 1, join_ts = 10 },
            [200002] = { uid = 200002, nickname = "Hero", duty_id = 2, join_ts = 20 },
        },
    })

    -- 好友（S1 100003 有保留好友 100004 + 淘汰好友 100001 + 淘汰申请 100002）
    local f_100003 = {
        friend_groups = {
            [1] = {
                group_id = 1, group_name = "我的好友",
                group_friends = {
                    [100004] = { uid = 100004, notes = "keep" },
                    [100001] = { uid = 100001, notes = "drop" },
                }
            }
        },
        apply_friends = { [100002] = { uid = 100002, nick_name = "TieLow" } },
        black_list = {},
    }
    q(c1, string.format("INSERT INTO friends (uid, value, json) VALUES (100003, %s, %s);",
        sq(pb_b64("PBUserFriendDatas", f_100003)), sq(crypt.base64encode(json.encode(f_100003)))), "ins_friends")

    -- 系统邮件 + 玩家邮箱（S1 有 mail_id=10 未领全服邮件, S2 有 mail_id=50 过期邮件与 mail_id=55 未领定向邮件）
    local sm1 = { simple_data = { mail_id = 10, mail_type = 1, beg_ts = now_ts - 60, end_ts = future_ts, mail_title = "S1Sys10" }, mail_content = "HelloS1" }
    q(c1, string.format([[
        INSERT INTO system_mail (mail_id, mail_type, beg_ts, end_ts, mail_title_id, mail_title, mail_icon_id, mail_content_id, mail_content, sign, items_simple, item_datas, coins, mail_data, all_user, recv_uids, valid, cover_new)
        VALUES (10, 1, %d, %d, 0, 'S1Sys10', 0, 0, 'HelloS1', 'GM', '{}', '{}', '{}', %s, 1, '[]', 1, 0);
    ]], now_ts - 60, future_ts, sq(pb_b64("PBMailData", sm1))), "ins_sm1")

    local sm2 = { simple_data = { mail_id = 55, mail_type = 1, beg_ts = now_ts - 60, end_ts = future_ts, mail_title = "S2Target55" }, mail_content = "For200001" }
    q(c2, string.format([[
        INSERT INTO system_mail (mail_id, mail_type, beg_ts, end_ts, mail_title_id, mail_title, mail_icon_id, mail_content_id, mail_content, sign, items_simple, item_datas, coins, mail_data, all_user, recv_uids, valid, cover_new)
        VALUES (55, 1, %d, %d, 0, 'S2Target55', 0, 0, 'For200001', 'GM', '{}', '{}', '{}', %s, 0, '[200001]', 1, 0);
    ]], now_ts - 60, future_ts, sq(pb_b64("PBMailData", sm2))), "ins_sm2")

    local mb_100003 = { last_system_mail_id = 5, last_trigger_mail_id = 1000000, last_immediate_mail_id = 2000000, mails_info = {} }
    q(c1, string.format("INSERT INTO mails (uid, value, json) VALUES (100003, %s, %s);",
        sq(pb_b64("PBUserMailBox", mb_100003)), sq(crypt.base64encode(json.encode(mb_100003)))), "ins_mb1")
    local mb_200001 = { last_system_mail_id = 50, last_trigger_mail_id = 1000000, last_immediate_mail_id = 2000010, mails_info = {} }
    q(c2, string.format("INSERT INTO mails (uid, value, json) VALUES (200001, %s, %s);",
        sq(pb_b64("PBUserMailBox", mb_200001)), sq(crypt.base64encode(json.encode(mb_200001)))), "ins_mb2")

    -- 支付订单 bill_order（各服分段：S1=1000001+, S2=2000001+, S3=3000001+）
    -- 故意让全服最大 orderid=3000999 落在淘汰号 300001 上，验证全量底账保底防 Steam 撞单！
    -- 同时让淘汰号 100001 有 state=2 金额 600，验证导出 dropped_paid_orders.csv！
    q(c1, string.format("INSERT INTO bill_order VALUES (1000001, 9100001, 76561198000000001, 100001, 101, 1, 600, %d, 0, 2, %d, 0);", now_ts, now_ts), "ins_bo1")
    q(c2, string.format("INSERT INTO bill_order VALUES (2000001, 9200001, 76561198000000005, 200002, 102, 1, 300, %d, 0, 2, %d, 0);", now_ts, now_ts), "ins_bo2")
    q(c3, string.format("INSERT INTO bill_order VALUES (3000001, 9300001, 76561198000000002, 300002, 103, 1, 1200, %d, 0, 2, %d, 0);", now_ts, now_ts), "ins_bo3")
    q(c3, string.format("INSERT INTO bill_order VALUES (3000999, 9300999, 76561198000000001, 300001, 101, 1, 100, %d, 0, 2, %d, 0);", now_ts, now_ts), "ins_bo4")

    -- 交易行 trade_product（S1/S2/S3 都有 trade_id=1 碰撞！）
    q(c1, string.format("INSERT INTO trade_product VALUES (1, 50001, 10, 100003, %d, %d, 100, 0, 10, 1,0,0,0,0, 1);", now_ts, future_ts), "ins_tp1")
    q(c1, string.format("INSERT INTO trade_product VALUES (2, 50001, 5, 100001, %d, %d, 100, 0, 5, 1,0,0,0,0, 1);", now_ts, future_ts), "ins_tp1_drop")
    q(c2, string.format("INSERT INTO trade_product VALUES (1, 50001, 20, 200001, %d, %d, 120, 0, 20, 1,0,0,0,0, 1);", now_ts, future_ts), "ins_tp2")
    local tr_s2 = { box_capacity = 10, can_onsale_cnt = 10, update_ts = now_ts, trade_ids = { 1 }, log_ids = {}, focus_id_ts = {} }
    q(c2, string.format("INSERT INTO trades (uid, value, json) VALUES (200001, %s, %s);",
        sq(pb_b64("PBSelfTradeInfo", tr_s2)), sq(json.encode(tr_s2))), "ins_trades_s2")
    q(c1, "INSERT INTO trade_record VALUES (50001, 10, 1000, 100, 1000, 10, 1000, 100.0, 100, 10, 15, 1,0,0,0,0);", "ins_trec1")
    q(c2, "INSERT INTO trade_record VALUES (50001, 20, 4000, 200, 2000, 20, 4000, 200.0, 120, 20, 20, 1,0,0,0,0);", "ins_trec2")

    -- 皮肤交易行 skin_trade_product（S1/S3 碰撞 skin_trade_id=1）
    q(c1, string.format("INSERT INTO skin_trade_product VALUES (1, 60001, 1, 100003, %d, %d, 500, 0, 1, 1,0,0,0,0, 1, 99001);", now_ts, future_ts), "ins_stp1")
    q(c3, string.format("INSERT INTO skin_trade_product VALUES (1, 60002, 1, 300002, %d, %d, 800, 0, 1, 1,0,0,0,0, 1, 99002);", now_ts, future_ts), "ins_stp3")

    -- 拍卖行四象限测试（全部碰撞 auction_id=1！）
    local item_pb = { common_info = { config_id = 70001, item_count = 1, uniqid = 88001 } }
    local item_b64 = pb_b64("PBItemData", item_pb)
    local item_js = json.encode(item_pb)
    -- 象限 1 (S1 aid=1): 卖家保留 100003 + 买家保留 100004 -> 原样保留在售
    q(c1, string.format("INSERT INTO auction_product VALUES (1, 70001, 88001, 100003, %d, %d, 0, %s, %s, 100, 1000, 300, 100004, 1,0,0,0,0, '{}', 0, 1);",
        now_ts, future_ts, sq(item_b64), sq(item_js)), "ins_auc_q1")
    -- 象限 2 (S1 aid=2): 卖家保留 100003 + 买家淘汰 100001 -> 退货给卖家 (state=2, buyer_uid=0) 防洗钱！
    q(c1, string.format("INSERT INTO auction_product VALUES (2, 70002, 88002, 100003, %d, %d, 0, %s, %s, 100, 1000, 99999, 100001, 1,0,0,0,0, '{}', 0, 1);",
        now_ts, future_ts, sq(item_b64), sq(item_js)), "ins_auc_q2")
    -- 象限 3 (S3 aid=1): 卖家淘汰 300001 + 买家保留 300002 (cur_price=7777) -> 取消拍品，写目标 Redis auction_wait_mail300002 全额退币！
    q(c3, string.format("INSERT INTO auction_product VALUES (1, 70003, 88003, 300001, %d, %d, 0, %s, %s, 500, 9000, 7777, 300002, 1,0,0,0,0, '{}', 0, 1);",
        now_ts, future_ts, sq(item_b64), sq(item_js)), "ins_auc_q3")
    -- 象限 4 (S1 aid=3): 卖家淘汰 100001 + 买家淘汰 100002 -> 直接丢弃
    q(c1, string.format("INSERT INTO auction_product VALUES (3, 70004, 88004, 100001, %d, %d, 0, %s, %s, 100, 1000, 200, 100002, 1,0,0,0,0, '{}', 0, 1);",
        now_ts, future_ts, sq(item_b64), sq(item_js)), "ins_auc_q4")

    -- S2 源 Redis 已有原待退币邮件（验证带偏移迁移）
    rexec(r2, "hset", "auction_wait_mail200001", "5_450", json.encode({
        uid = 200001, auction_id = 5, config_id = 70009, uniqid = 88009, price = 450, send_ts = now_ts, win_uid = 0
    }))

    -- 全服限购 shop_server_sale（合服后应被重置为 0 行）& season_server_data
    q(c1, "INSERT INTO shop_server_sale VALUES (1001, 50);", "ins_sss1")
    q(c2, "INSERT INTO shop_server_sale VALUES (1001, 80);", "ins_sss2")
    q(c1, string.format("INSERT INTO season_server_data VALUES (3, %d, 0);", now_ts - 86400), "ins_sea1")
    q(c2, string.format("INSERT INTO season_server_data VALUES (3, %d, 0);", now_ts - 86400), "ins_sea2")
    q(c3, string.format("INSERT INTO season_server_data VALUES (3, %d, 0);", now_ts - 86400), "ins_sea3")

    -- 战报 Redis & 排行榜 Redis
    local rep_id = tostring(1700000000 * 4294967296 + 100003)
    rexec(r1, "hset", "battle_report_simple", rep_id, '{"chapter_id":2001,"win":1}')
    rexec(r2, "rpush", "battle_settle_200001", "BASE64_SETTLE_PAYLOAD")

    rexec(r1, "set", "rank:301", json.encode({
        { rid = 1, rt = 301, flow = true, ct = now_ts, lrt = now_ts, ps = {
            ["100003"] = { id = 100003, name = "一二三四五六七八九十", value = 500, ut = 20, gid = 90001, gn = "Dragon" },
            ["100001"] = { id = 100001, name = "AlphaS1", value = 99999, ut = 1, gid = 90001, gn = "Dragon" }, -- 淘汰
        } }
    }))
    rexec(r2, "set", "rank:301", json.encode({
        { rid = 1, rt = 301, flow = true, ct = now_ts, lrt = now_ts, ps = {
            ["200001"] = { id = 200001, name = "AlphaWin", value = 500, ut = 10, gid = 90002, gn = "Dragon" }, -- 与 100003 同分并列第1，且公会改名 Dragon_1
        } }
    }))
    rexec(r3, "set", "rank:301", json.encode({
        { rid = 1, rt = 301, flow = true, ct = now_ts, lrt = now_ts, ps = {
            ["300003"] = { id = 300003, name = "一二三四五六七八九十", value = 300, ut = 5 }, -- 重名被改名
        } }
    }))
    rexec(r1, "set", "rank_reward:301", json.encode({
        ["202652"] = { rt = 301, period = 202652, rt_ref = now_ts, sr = { ["1"] = { rid = 1, ps = { ["100003"] = { id = 100003, rank = 2 }, ["100001"] = { id = 100001, rank = 1 } } } } }
    }))
    rexec(r2, "set", "rank_reward:301", json.encode({
        ["202652"] = { rt = 301, period = 202652, rt_ref = now_ts, sr = { ["1"] = { rid = 1, ps = { ["200001"] = { id = 200001, rank = 1 } } } } }
    }))
    rexec(r3, "set", "rank:refresh_mark", json.encode({ week = 1798000000 }))

    c1:disconnect(); c2:disconnect(); c3:disconnect()

    -- 生成临时 E2E 配置文件 _e2e_config.lua
    local cfg_lua = [[
return {
    export_dir = "_e2e_output",
    require_empty_target = true,
    dry_run = false,
    skip_robot_accounts = false,
    id_offset_gap = 1000000,
    uid_auto_inc_gap = 10000,
    batch_size = 50,
    meta_database = "merge_test_meta",
    sources = {
        { id = 1, tag = "S1", mysql = { host = "127.0.0.1", port = 3306, database = "merge_test_s1", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 10000 }, redis = { host = "127.0.0.1", port = 6379, db = 11, timeout = 5000 } },
        { id = 2, tag = "S2", mysql = { host = "127.0.0.1", port = 3306, database = "merge_test_s2", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 10000 }, redis = { host = "127.0.0.1", port = 6379, db = 12, timeout = 5000 } },
        { id = 3, tag = "S3", mysql = { host = "127.0.0.1", port = 3306, database = "merge_test_s3", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 10000 }, redis = { host = "127.0.0.1", port = 6379, db = 13, timeout = 5000 } },
    },
    target = {
        mysql = { host = "127.0.0.1", port = 3306, database = "merge_test_merged", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 10000 },
        redis = { host = "127.0.0.1", port = 6379, db = 14, timeout = 5000 },
    },
}
]]
    local cf = assert(io.open("_e2e_config.lua", "wb"))
    cf:write(cfg_lua)
    cf:close()
    print("[E2E][SETUP] 3 个仿真海外服 MySQL + Redis 构造完成！")
end

--------------------------------------------------------------------------------
-- ASSERT: 深度断言合并后 MySQL + Redis + 导出文件每一条业务预期
--------------------------------------------------------------------------------
local function do_assert()
    load_pb("protocol/proto.pb")
    local cm = connect_mysql(TEST_DBS.merged)
    local rm = rconn(REDIS_DBS.merged)
    local pass, fail = 0, 0
    local function T(name, cond, detail)
        if cond then
            pass = pass + 1
            print("[E2E][PASS] " .. name)
        else
            fail = fail + 1
            print("[E2E][FAIL] " .. name .. (detail and (" :: " .. tostring(detail)) or ""))
        end
    end

    -- 1. 账号保留集合（应为 6 个：100003, 100004, 200001, 200002, 300002, 300003）
    local accs = q(cm, "SELECT * FROM account ORDER BY user_id ASC;", "chk_acc")
    local acc_by_uid = {}
    for _, r in ipairs(accs) do acc_by_uid[tonumber(r.user_id)] = r end
    T("E1.1 合并后保留 6 个唯一 SteamID 账号", #accs == 6 and acc_by_uid[200001] and acc_by_uid[300002] and not acc_by_uid[100001] and not acc_by_uid[100002] and not acc_by_uid[300001])
    T("E1.2 Steam1 胜出号 200001 跨服聚合了 S3 封禁与正版身份(is_demo=0)",
        tonumber(acc_by_uid[200001].is_demo) == 0
        and tonumber(acc_by_uid[200001].ban_end_ts) == 777777
        and tonumber(acc_by_uid[200001].ban_trade_ts) == 888888)

    -- 2. 重名改名（300003 10字中文截断改名，100004 Hero 改名）
    local attr_300003 = pb_dec_b64("PBUserAttr", q(cm, "SELECT value FROM user_attr WHERE uid=300003;", "a300003")[1].value)
    local attr_100004 = pb_dec_b64("PBUserAttr", q(cm, "SELECT value FROM user_attr WHERE uid=100004;", "a100004")[1].value)
    T("E2.1 10字中文重名 300003 改名后 <=10 字符且写入 Redis nickname",
        attr_300003.nick_name ~= "一二三四五六七八九十"
        and utf8.len(attr_300003.nick_name) <= 10
        and tonumber(rexec(rm, "get", "nickname:uid" .. attr_300003.nick_name)) == 300003,
        attr_300003.nick_name)
    T("E2.2 Hero 重名：高经验 200002 保留原名，100004 改名且 account.username 同步",
        tonumber(rexec(rm, "get", "nickname:uidHero")) == 200002
        and attr_100004.nick_name == acc_by_uid[100004].username
        and attr_100004.nick_name ~= "Hero",
        attr_100004.nick_name)

    -- 3. 公会顺延、解散、重名改名及 user_attr.guild_name 同步
    local g90001 = pb_dec_b64("PBGuildInfoDB", q(cm, "SELECT value FROM c_guild WHERE guildId=90001;", "g1")[1].value)
    local g90002 = pb_dec_b64("PBGuildInfoDB", q(cm, "SELECT value FROM c_guild WHERE guildId=90002;", "g2")[1].value)
    local g90003 = q(cm, "SELECT * FROM c_guild WHERE guildId=90003;", "g3")
    local attr_200001 = pb_dec_b64("PBUserAttr", q(cm, "SELECT value FROM user_attr WHERE uid=200001;", "a200001")[1].value)
    local g90001_mcnt = 0
    for _ in pairs(g90001.members or {}) do g90001_mcnt = g90001_mcnt + 1 end
    T("E3.1 公会 90001 会长淘汰后顺延给 100003 且清洗 apply_list",
        g90001.president_uid == 100003 and g90001_mcnt == 1 and g90001.members[100003].duty_id == 1
        and #g90001.apply_list == 1 and g90001.apply_list[1].uid == 100004)
    T("E3.2 公会 90003 无存活成员已自动解散", #g90003 == 0)
    T("E3.3 公会 90002 重名已改为 Dragon_1 且同步到成员 user_attr.guild_name",
        g90002.name == "Dragon_1" and attr_200001.guild_name == "Dragon_1", g90002.name .. "/" .. attr_200001.guild_name)

    -- 4. 好友清洗 + Redis friend_relation（注：Moon json.decode 会将数字字符串键转为整数键，与 Friend.lua 预期一致）
    local f_100003 = pb_dec_b64("PBUserFriendDatas", q(cm, "SELECT value FROM friends WHERE uid=100003;", "f1")[1].value)
    local r_rel = json.decode(rexec(rm, "hget", "friend_relation", "100003"))
    local rel_100004 = r_rel[100004] or r_rel["100004"]
    local rel_100001 = r_rel[100001] or r_rel["100001"]
    T("E4.1 好友 100003 仅剩保留好友 100004 且 Redis friend_relation 一致",
        f_100003.friend_groups[1].group_friends[100004] ~= nil
        and f_100003.friend_groups[1].group_friends[100001] == nil
        and tonumber(rel_100004) == 1 and rel_100001 == nil)

    -- 5. 系统邮件实体化与新基线
    local mb_100003 = pb_dec_b64("PBUserMailBox", q(cm, "SELECT value FROM mails WHERE uid=100003;", "m1")[1].value)
    local mb_200001 = pb_dec_b64("PBUserMailBox", q(cm, "SELECT value FROM mails WHERE uid=200001;", "m2")[1].value)
    T("E5.1 玩家 100003 与 200001 各自实体化 1 封未领系统邮件且游标统一对齐 1055",
        mb_100003.last_system_mail_id == 1055 and mb_100003.mails_info[2000001] ~= nil
        and mb_200001.last_system_mail_id == 1055 and mb_200001.mails_info[2000011] ~= nil)

    -- 6. 交易行 & 皮肤交易行在售商品（原样保留 + ID 偏移 + Redis 缓存 + trades PB 同步）
    local tps = q(cm, "SELECT trade_id, seller_uid, state FROM trade_product ORDER BY trade_id ASC;", "tps")
    local tr_200001 = pb_dec_b64("PBSelfTradeInfo", q(cm, "SELECT value FROM trades WHERE uid=200001;", "tr2")[1].value)
    T("E6.1 交易行保留 2 条在售(100003 & 200001)，S2 ID 偏移=1000003 且同步进 trades.trade_ids & Redis",
        #tps == 2
        and tonumber(tps[1].trade_id) == 1 and tonumber(tps[1].seller_uid) == 100003
        and tonumber(tps[2].trade_id) == 1000003 and tonumber(tps[2].seller_uid) == 200001
        and tr_200001.trade_ids[1] == 1000003
        and tonumber(rexec(rm, "hlen", "trade_product_data")) == 2)

    local trec = q(cm, "SELECT * FROM trade_record WHERE trade_config_id=50001;", "trec")[1]
    T("E6.2 trade_record 行情聚合正确 (sale_num=30, yes_avg=166.67, last_deal=200)",
        tonumber(trec.sale_num) == 30 and tonumber(trec.last_deal_price) == 200 and math.abs(tonumber(trec.yes_average_price) - 5000/30) < 0.01)

    local stps = q(cm, "SELECT skin_trade_id, seller_uid FROM skin_trade_product ORDER BY skin_trade_id ASC;", "stps")
    T("E6.3 皮肤交易行保留 2 条在售且 Redis skin_trade_product_data 长度==2",
        #stps == 2 and tonumber(rexec(rm, "hlen", "skin_trade_product_data")) == 2)

    -- 7. 拍卖行四象限断言（重中之重！）
    local aucs = q(cm, "SELECT auction_id, seller_uid, buyer_uid, state FROM auction_product ORDER BY auction_id ASC;", "aucs")
    local w_300002 = rexec(rm, "hgetall", "auction_wait_mail300002")
    local w_200001 = rexec(rm, "hgetall", "auction_wait_mail200001")
    T("E7.1 拍卖行保留 2 行：aid=1(保留在售) + aid=2(卖家保留+买家淘汰 -> state=2, buyer_uid=0 退货防洗钱)",
        #aucs == 2
        and tonumber(aucs[1].auction_id) == 1 and tonumber(aucs[1].state) == 1 and tonumber(aucs[1].buyer_uid) == 100004
        and tonumber(aucs[2].auction_id) == 2 and tonumber(aucs[2].state) == 2 and tonumber(aucs[2].buyer_uid) == 0)
    T("E7.2 Redis auction_product_data 仅包含 state=1 的 1 件在拍商品",
        tonumber(rexec(rm, "hlen", "auction_product_data")) == 1)
    T("E7.3 拍卖象限3(卖家淘汰+买家保留 300002)已写入目标 Redis auction_wait_mail300002 全额退币 7777",
        type(w_300002) == "table" and #w_300002 == 2 and json.decode(w_300002[2]).price == 7777)
    T("E7.4 S2 原待退币邮件已带偏移迁移至目标 Redis auction_wait_mail200001",
        type(w_200001) == "table" and #w_200001 == 2 and json.decode(w_200001[2]).auction_id == 1000008 and json.decode(w_200001[2]).price == 450)

    -- 8. 支付底账 & 淘汰号付费 CSV 导出 & shop_server_sale 重置
    local max_bo = tonumber(q(cm, "SELECT MAX(orderid) AS m FROM bill_order;", "mbo")[1].m)
    T("E8.1 bill_order 全量底账 MAX(orderid)==3000999 (不因淘汰号 300001 而回退)", max_bo == 3000999)
    local csv_f = assert(io.open("_e2e_output/dropped_paid_orders.csv", "rb"))
    local csv_text = csv_f:read("*a")
    csv_f:close()
    T("E8.2 dropped_paid_orders.csv 包含全部 2 笔淘汰号实付订单(1000001 & 3000999)",
        csv_text:find("1000001", 1, true) ~= nil and csv_text:find("3000999", 1, true) ~= nil and csv_text:find("2000001", 1, true) == nil)
    T("E8.3 shop_server_sale 已重置为空", tonumber(q(cm, "SELECT COUNT(*) AS c FROM shop_server_sale;", "sss")[1].c) == 0)

    -- 9. Redis 排行榜重排、rank_reward 子卷重编、战报/结算队列迁移
    local r301 = json.decode(rexec(rm, "get", "rank:301"))
    local ps301 = r301[1].ps
    local p_100001 = ps301[100001] or ps301["100001"]
    local p_200001 = ps301[200001] or ps301["200001"]
    local p_100003 = ps301[100003] or ps301["100003"]
    local p_300003 = ps301[300003] or ps301["300003"]
    T("E9.1 排行榜 rank:301 剔除淘汰号、200001&100003并列第1、300003第2且刷新改名与新公会名",
        p_100001 == nil
        and p_200001 ~= nil and p_200001.rank == 1 and p_200001.gn == "Dragon_1"
        and p_100003 ~= nil and p_100003.rank == 1
        and p_300003 ~= nil and p_300003.rank == 2 and p_300003.name == attr_300003.nick_name)
    local rw301 = json.decode(rexec(rm, "get", "rank_reward:301"))
    local rw_p = rw301[202652] or rw301["202652"]
    local sr1 = rw_p.sr[1] or rw_p.sr["1"]
    local sr2 = rw_p.sr[2] or rw_p.sr["2"]
    T("E9.2 rank_reward:301 同周期合卷重编 rid=1,2 且剔除淘汰号 100001",
        sr1 ~= nil and sr2 ~= nil and (sr1.ps[100001] or sr1.ps["100001"]) == nil)
    T("E9.3 rank:refresh_mark 保留最新 week=1798000000",
        json.decode(rexec(rm, "get", "rank:refresh_mark")).week == 1798000000)
    local rep_id = tostring(1700000000 * 4294967296 + 100003)
    T("E9.4 battle_report_simple 与 battle_settle_200001 迁移成功",
        rexec(rm, "hget", "battle_report_simple", rep_id) ~= nil
        and rexec(rm, "lrange", "battle_settle_200001", 0, -1)[1] == "BASE64_SETTLE_PAYLOAD")

    -- 10. A 类纯拷贝表 coins 校验
    local c_rows = q(cm, "SELECT uid FROM coins ORDER BY uid ASC;", "coins")
    T("E10.1 coins 表精确保留 6 个存活 UID，0 淘汰号残留", #c_rows == 6)

    cm:disconnect()
    print(string.format("======================================\nE2E 深度断言完成: PASS=%d, FAIL=%d\n======================================", pass, fail))
    if fail > 0 then os.exit(1) end
end

--------------------------------------------------------------------------------
-- CLEANUP: 清理全部临时测试库与测试 Redis DB 11..14
--------------------------------------------------------------------------------
local function do_cleanup()
    local admin = connect_mysql(nil)
    for _, db_name in pairs(TEST_DBS) do
        q(admin, string.format("DROP DATABASE IF EXISTS `%s`;", db_name), "drop:" .. db_name)
    end
    admin:disconnect()
    for _, db_idx in pairs(REDIS_DBS) do
        local rc = rconn(db_idx)
        rexec(rc, "flushdb")
    end
    os.remove("_e2e_config.lua")
    print("[E2E][CLEANUP] 已清理全部临时库 (merge_test_*) 与临时 Redis (db 11~14)，本地 mgame 与 db 0 零影响。")
end

moon.async(function()
    local ok, err = xpcall(function()
        if mode == "setup" then
            do_setup()
        elseif mode == "assert" then
            do_assert()
        elseif mode == "cleanup" then
            do_cleanup()
        else
            error("unknown mode: " .. tostring(mode))
        end
    end, debug.traceback)
    if not ok then
        print("[E2E][ERROR]\n" .. tostring(err))
        os.exit(1)
    end
    moon.exit(0)
end)

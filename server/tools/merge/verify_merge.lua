---__init__
-- 海外三服合服后自动化校验闸门（MySQL + Protobuf + Redis 全量核对）
-- 用法（在 server/ 目录下执行）:
--   Linux:   ./moon/moon tools/merge/verify_merge.lua tools/merge/merge_config.lua
--   Windows: .\moon\moon.exe tools/merge/verify_merge.lua tools/merge/merge_config.lua
-- 任一项关键不变量失败将打印 [FAIL] 并以非 0 退出码中止，严禁带病开服！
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
local json = require("json")
local crypt = require("crypt")
local pb = require("pb")
local mysql = require("moon.db.mysql")
local redis = require("moon.db.redis")
local merge_core = require("tools.merge.merge_core")

local arg = moon.args()
local config_path = arg[1] or "tools/merge/merge_config.lua"

local pass_cnt, fail_cnt = 0, 0
local function check(cond, name, detail)
    if cond then
        pass_cnt = pass_cnt + 1
        print(string.format("[VERIFY][PASS] %s %s", name, detail and ("(" .. tostring(detail) .. ")") or ""))
    else
        fail_cnt = fail_cnt + 1
        print(string.format("[VERIFY][FAIL] %s %s", name, detail and ("-> " .. tostring(detail)) or ""))
    end
end

local function must_query(conn, sql, tag)
    local res = conn:query(sql)
    if not res or res.badresult then
        error(string.format("MySQL query failed [%s]: %s", tostring(tag), tostring(res and (res.message or res.err))))
    end
    return res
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
    assert(pb.load(content))
end

local function pb_decode_b64(msg_name, b64_str)
    if not b64_str or b64_str == "" then return nil end
    return pb.decode(msg_name, crypt.base64decode(b64_str))
end

local function redis_exec(rconn, cmd, ...)
    local res, err = rconn[cmd](rconn, ...)
    if res == false or res == redis.socket_error then
        error(string.format("Redis %s failed: %s", tostring(cmd), tostring(err)))
    end
    return res
end

local function table_exists(conn, db_name, tbl_name)
    local res = must_query(conn, string.format([[
        SELECT COUNT(*) AS cnt FROM information_schema.tables
        WHERE table_schema = %s AND table_name = %s;
    ]], mysql.quote_sql_str(db_name), mysql.quote_sql_str(tbl_name)), "exists:" .. tbl_name)
    return (tonumber(res[1] and res[1].cnt) or 0) > 0
end

local function main()
    local cfg = assert(dofile(resolve_path(config_path)))
    load_pb_file("protocol/proto.pb")

    local tgt_mysql = assert(mysql.connect(cfg.target.mysql))
    must_query(tgt_mysql, "SET NAMES utf8mb4;", "set_names")
    local tgt_redis = assert(redis.connect(cfg.target.redis))

    local src_mysqls = {}
    for i, s in ipairs(cfg.sources) do
        local c = assert(mysql.connect(s.mysql))
        must_query(c, "SET NAMES utf8mb4;", "s_set_names")
        src_mysqls[i] = { tag = s.tag, db = s.mysql.database, conn = c }
    end

    local tgt_db = cfg.target.mysql.database
    local meta_db = cfg.meta_database or "merge_meta"

    -- 1. 账号唯一性与数量一致性
    local meta_keep = must_query(tgt_mysql, string.format(
        "SELECT uid, authkey, final_nick_name, need_rename FROM `%s`.uid_decision WHERE keep_flag = 1;", meta_db), "meta_keep")
    local keep_set = {}
    for _, r in ipairs(meta_keep) do
        keep_set[tonumber(r.uid)] = r
    end

    local acc_cnt_res = must_query(tgt_mysql, "SELECT COUNT(*) AS cnt, COUNT(DISTINCT authkey) AS uak, MAX(user_id) AS max_uid FROM account;", "acc_cnt")
    local acc_cnt = tonumber(acc_cnt_res[1].cnt) or 0
    local uak_cnt = tonumber(acc_cnt_res[1].uak) or 0
    local max_uid = tonumber(acc_cnt_res[1].max_uid) or 0
    check(acc_cnt == #meta_keep, "account 行数 == 仲裁保留数", string.format("merged=%d expected=%d", acc_cnt, #meta_keep))
    check(acc_cnt == uak_cnt, "account.authkey (SteamID) 100% 唯一", string.format("rows=%d distinct_authkey=%d", acc_cnt, uak_cnt))

    -- 2. account AUTO_INCREMENT > MAX(user_id)
    local ai_res = must_query(tgt_mysql, string.format([[
        SELECT AUTO_INCREMENT AS ai FROM information_schema.tables
        WHERE table_schema = %s AND table_name = 'account';
    ]], mysql.quote_sql_str(tgt_db)), "acc_ai")
    local acc_ai = tonumber(ai_res[1] and ai_res[1].ai) or 0
    check(acc_ai > max_uid, "account AUTO_INCREMENT 严格大于 MAX(user_id)", string.format("AUTO_INCREMENT=%d MAX(user_id)=%d", acc_ai, max_uid))

    -- 3. user_attr 昵称唯一性、长度<=10、Redis nickname:uid* 与 user_simple_attr 核对
    local attr_rows = must_query(tgt_mysql, "SELECT uid, value FROM user_attr;", "scan_attr")
    local seen_nicks = {}
    local dup_nicks, renamed_overlen, legacy_overlen, bad_pb_attr, missing_redis_nick = 0, 0, 0, 0, 0
    local non_empty_nick_cnt = 0
    for _, r in ipairs(attr_rows) do
        local uid = tonumber(r.uid)
        local ok_d, pb_tbl = pcall(pb_decode_b64, "PBUserAttr", r.value)
        if not ok_d or not pb_tbl then
            bad_pb_attr = bad_pb_attr + 1
        else
            local nick = tostring(pb_tbl.nick_name or "")
            if nick ~= "" then
                non_empty_nick_cnt = non_empty_nick_cnt + 1
                if seen_nicks[nick] then
                    dup_nicks = dup_nicks + 1
                end
                seen_nicks[nick] = uid
                if merge_core.utf8_len_safe(nick) > merge_core.MAX_NICK_LEN then
                    local dec_row = keep_set[uid]
                    if dec_row and tonumber(dec_row.need_rename) == 1 then
                        renamed_overlen = renamed_overlen + 1
                    else
                        -- 源库原本已存在的超长昵称（如服务端强制整改生成的 "违规昵称"+uid）
                        legacy_overlen = legacy_overlen + 1
                    end
                end
                local ruid = redis_exec(tgt_redis, "get", "nickname:uid" .. nick)
                if tonumber(ruid) ~= uid then
                    missing_redis_nick = missing_redis_nick + 1
                end
            end
        end
    end
    check(bad_pb_attr == 0, "user_attr Protobuf 全量解码成功", "bad=" .. bad_pb_attr)
    check(dup_nicks == 0, "user_attr 昵称全服 0 重复", "dup=" .. dup_nicks)
    check(renamed_overlen == 0, "合服改名昵称长度全部 <= 10 (防触发强制改名违规昵称)",
        string.format("renamed_overlen=%d legacy_preexisting_overlen=%d", renamed_overlen, legacy_overlen))
    check(missing_redis_nick == 0, "Redis nickname:uid<nick> 与 user_attr 100% 匹配",
        string.format("checked=%d mismatch=%d", non_empty_nick_cnt, missing_redis_nick))

    local sa_len = tonumber(redis_exec(tgt_redis, "hlen", "user_simple_attr")) or 0
    check(sa_len == #attr_rows, "Redis user_simple_attr 数量 == user_attr 行数",
        string.format("redis=%d mysql=%d", sa_len, #attr_rows))

    -- 4. 好友一致性 & Redis friend_relation 核对（0 淘汰 UID 残留）
    if table_exists(tgt_mysql, tgt_db, "friends") then
        local frows = must_query(tgt_mysql, "SELECT uid, value FROM friends;", "scan_friends")
        local orphan_friend_refs, missing_redis_rel = 0, 0
        for _, r in ipairs(frows) do
            local uid = tonumber(r.uid)
            local fpb = pb_decode_b64("PBUserFriendDatas", r.value)
            if fpb and fpb.friend_groups then
                for _, g in pairs(fpb.friend_groups) do
                    if g and g.group_friends then
                        for fuid, _ in pairs(g.group_friends) do
                            if not keep_set[tonumber(fuid)] then
                                orphan_friend_refs = orphan_friend_refs + 1
                            end
                        end
                    end
                end
            end
            local raw_rel = redis_exec(tgt_redis, "hget", "friend_relation", tostring(uid))
            if type(raw_rel) ~= "string" then
                missing_redis_rel = missing_redis_rel + 1
            end
        end
        check(orphan_friend_refs == 0, "friends 表中 0 个被淘汰 UID 残留", "orphans=" .. orphan_friend_refs)
        check(missing_redis_rel == 0, "Redis friend_relation 覆盖全部 friends 玩家（防登录清空好友）",
            string.format("friends=%d missing_redis=%d", #frows, missing_redis_rel))
    end

    -- 5. 充值底账校验（保留 UID 的 DONE 总金额 100% 一致，且 MAX(orderid) >= 3 服历史最大值）
    if table_exists(tgt_mysql, tgt_db, "bill_order") then
        local src_total_rows, src_max_oid, src_keep_done_sum = 0, 0, 0
        for _, sm in ipairs(src_mysqls) do
            if table_exists(sm.conn, sm.db, "bill_order") then
                local r = must_query(sm.conn, "SELECT COUNT(*) AS cnt, COALESCE(MAX(orderid),0) AS moid FROM bill_order;", sm.tag .. ":bill_stat")
                src_total_rows = src_total_rows + (tonumber(r[1].cnt) or 0)
                local m = tonumber(r[1].moid) or 0
                if m > src_max_oid then src_max_oid = m end

                local done_rows = must_query(sm.conn, "SELECT uid, SUM(bill_amount) AS amt FROM bill_order WHERE state = 2 GROUP BY uid;", sm.tag .. ":bill_done")
                for _, dr in ipairs(done_rows) do
                    if keep_set[tonumber(dr.uid)] then
                        src_keep_done_sum = src_keep_done_sum + (tonumber(dr.amt) or 0)
                    end
                end
            end
        end

        local tgt_b = must_query(tgt_mysql, "SELECT COUNT(*) AS cnt, COALESCE(MAX(orderid),0) AS moid FROM bill_order;", "tgt_bill_stat")
        local tgt_rows = tonumber(tgt_b[1].cnt) or 0
        local tgt_max_oid = tonumber(tgt_b[1].moid) or 0

        local tgt_done_rows = must_query(tgt_mysql, "SELECT uid, SUM(bill_amount) AS amt FROM bill_order WHERE state = 2 GROUP BY uid;", "tgt_bill_done")
        local tgt_keep_done_sum = 0
        for _, dr in ipairs(tgt_done_rows) do
            if keep_set[tonumber(dr.uid)] then
                tgt_keep_done_sum = tgt_keep_done_sum + (tonumber(dr.amt) or 0)
            end
        end

        check(tgt_rows == src_total_rows, "bill_order 全量财务底账行数 100% 一致", string.format("merged=%d src_sum=%d", tgt_rows, src_total_rows))
        check(tgt_max_oid >= src_max_oid, "bill_order MAX(orderid) >= 3 服历史最大值（防 Steam 撞单）", string.format("merged=%d src_max=%d", tgt_max_oid, src_max_oid))
        check(tgt_keep_done_sum == src_keep_done_sum, "保留 UID 累计已支付金额 SUM(bill_amount) 100% 一致",
            string.format("merged=%d expected=%d", tgt_keep_done_sum, src_keep_done_sum))
    end

    -- 6. 市场在售商品与 Redis 缓存 100% 对齐 + 0 被淘汰卖家/买家在拍残留
    local MARKET_GM_UIDS = { [100] = true }
    local gm_market_mode = cfg.gm_market_mode or "s1_only"
    local function verify_market_redis(tbl, id_col, redis_hash, allow_gm)
        if not table_exists(tgt_mysql, tgt_db, tbl) then return end
        local onsale = must_query(tgt_mysql, string.format("SELECT `%s` AS pid, seller_uid FROM `%s` WHERE state = 1;", id_col, tbl), "verify:" .. tbl)
        local bad_seller, gm_onsale, missing_cache = 0, 0, 0
        for _, r in ipairs(onsale) do
            local suid = tonumber(r.seller_uid)
            if not keep_set[suid] then
                if allow_gm and gm_market_mode ~= "drop" and MARKET_GM_UIDS[suid] then
                    gm_onsale = gm_onsale + 1
                else
                    bad_seller = bad_seller + 1
                end
            end
            local exists = tonumber(redis_exec(tgt_redis, "hexists", redis_hash, tostring(r.pid))) or 0
            if exists == 0 then missing_cache = missing_cache + 1 end
        end
        local hlen = tonumber(redis_exec(tgt_redis, "hlen", redis_hash)) or 0
        check(bad_seller == 0, tbl .. " 在售商品 0 被淘汰卖家", string.format("bad_seller=%d gm_onsale=%d", bad_seller, gm_onsale))
        check(missing_cache == 0 and hlen == #onsale,
            tbl .. " 在售商品与 Redis " .. redis_hash .. " 100% 一致",
            string.format("mysql_onsale=%d redis_hlen=%d missing=%d", #onsale, hlen, missing_cache))
    end

    verify_market_redis("trade_product", "trade_id", "trade_product_data", true)
    verify_market_redis("skin_trade_product", "skin_trade_id", "skin_trade_product_data", true)
    verify_market_redis("auction_product", "auction_id", "auction_product_data", false)

    if table_exists(tgt_mysql, tgt_db, "auction_product") then
        local bad_bidder = 0
        local arows = must_query(tgt_mysql, "SELECT auction_id, buyer_uid FROM auction_product WHERE state = 1 AND buyer_uid > 0;", "verify_auc_buyer")
        for _, r in ipairs(arows) do
            if not keep_set[tonumber(r.buyer_uid)] then bad_bidder = bad_bidder + 1 end
        end
        check(bad_bidder == 0, "auction_product 在拍商品 0 被淘汰买家出价残留（防洗钱规则）", "bad_bidder=" .. bad_bidder)
    end

    -- 7. shop_server_sale 已重置清空
    if table_exists(tgt_mysql, tgt_db, "shop_server_sale") then
        local sss = must_query(tgt_mysql, "SELECT COUNT(*) AS cnt FROM shop_server_sale;", "verify_shop_sale")
        check((tonumber(sss[1].cnt) or 0) == 0, "shop_server_sale 全服限购已重置为空", "rows=" .. tostring(sss[1].cnt))
    end

    -- 8. system_mail AUTO_INCREMENT 与全部玩家 mails.last_system_mail_id 一致
    if table_exists(tgt_mysql, tgt_db, "system_mail") and table_exists(tgt_mysql, tgt_db, "mails") then
        local sm_ai_res = must_query(tgt_mysql, string.format([[
            SELECT AUTO_INCREMENT AS ai FROM information_schema.tables
            WHERE table_schema = %s AND table_name = 'system_mail';
        ]], mysql.quote_sql_str(tgt_db)), "sm_ai")
        local sm_ai = tonumber(sm_ai_res[1] and sm_ai_res[1].ai) or 0
        local expected_n_base = sm_ai - 1
        local mrows = must_query(tgt_mysql, "SELECT uid, value FROM mails;", "verify_mails")
        local bad_cursor = 0
        for _, r in ipairs(mrows) do
            local mpb = pb_decode_b64("PBUserMailBox", r.value)
            if not mpb or tonumber(mpb.last_system_mail_id) ~= expected_n_base then
                bad_cursor = bad_cursor + 1
            end
        end
        check(sm_ai > 1000 and sm_ai < 900000 and bad_cursor == 0,
            "system_mail 基线与全服玩家 last_system_mail_id 100% 对齐",
            string.format("AUTO_INCREMENT=%d checked_mailboxes=%d mismatch=%d", sm_ai, #mrows, bad_cursor))
    end

    -- 9. 排行榜 Redis 完整性（直接扫描目标 Redis 中全部 rank:<id>，无版本耦合）
    do
        local bad_rank_uid, checked_boards = 0, 0
        local rkeys = redis_exec(tgt_redis, "keys", "rank:*")
        if type(rkeys) == "table" then
            for _, rk in ipairs(rkeys) do
                if tostring(rk):match("^rank:%d+$") then
                    checked_boards = checked_boards + 1
                    local raw = redis_exec(tgt_redis, "get", rk)
                    if type(raw) == "string" and #raw > 0 then
                        local vols = json.decode(raw)
                        if type(vols) == "table" then
                            for _, v in ipairs(vols) do
                                if type(v.ps) == "table" then
                                    for k, _ in pairs(v.ps) do
                                        if not keep_set[tonumber(k)] then
                                            bad_rank_uid = bad_rank_uid + 1
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
        check(bad_rank_uid == 0, "Redis 排行榜(rank:*) 0 被淘汰 UID 残留",
            string.format("checked_boards=%d bad_uids=%d", checked_boards, bad_rank_uid))
    end

    pcall(function() tgt_mysql:disconnect() end)
    for _, sm in ipairs(src_mysqls) do pcall(function() sm.conn:disconnect() end) end

    print("==================================================================")
    print(string.format("[VERIFY] 校验结束: PASS=%d, FAIL=%d", pass_cnt, fail_cnt))
    print("==================================================================")
    if fail_cnt > 0 then
        print("[VERIFY][ABORT] 存在校验失败项！禁止切服开服，请排查或直接回滚！")
        os.exit(1)
    end
end

moon.async(function()
    local ok, err = xpcall(main, debug.traceback)
    if not ok then
        print("[VERIFY][FATAL]\n" .. tostring(err))
        os.exit(1)
    end
    moon.exit(0)
end)

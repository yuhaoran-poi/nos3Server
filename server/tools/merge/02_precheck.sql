-- ============================================================================
-- 海外三服合服前只读预检 SQL（在已导入 mgame_s1 / mgame_s2 / mgame_s3 的合服机执行）
-- ============================================================================

-- [检查 1] 3 服 UID 分段是否严格无重叠，且全部 < 2^32 (4294967295，保证 battle_report_id 低 32 位不撞号)
SELECT 'S1' AS srv, COUNT(*) AS accounts, MIN(user_id) AS min_uid, MAX(user_id) AS max_uid,
       SUM(CASE WHEN user_id > 4294967295 THEN 1 ELSE 0 END) AS uid_over_u32
FROM mgame_s1.account
UNION ALL
SELECT 'S2', COUNT(*), MIN(user_id), MAX(user_id),
       SUM(CASE WHEN user_id > 4294967295 THEN 1 ELSE 0 END)
FROM mgame_s2.account
UNION ALL
SELECT 'S3', COUNT(*), MIN(user_id), MAX(user_id),
       SUM(CASE WHEN user_id > 4294967295 THEN 1 ELSE 0 END)
FROM mgame_s3.account;

-- [检查 2] 确认 3 服并集内无重复 user_id（必须返回 0）
SELECT COUNT(*) AS duplicate_uid_cnt
FROM (
    SELECT user_id FROM mgame_s1.account
    UNION ALL SELECT user_id FROM mgame_s2.account
    UNION ALL SELECT user_id FROM mgame_s3.account
) t
GROUP BY user_id
HAVING COUNT(*) > 1;

-- [检查 3] SteamID (authkey) 跨服冲突统计
SELECT COUNT(*) AS conflict_steamid_cnt,
       COALESCE(SUM(cnt - 1), 0) AS dropped_account_cnt
FROM (
    SELECT authkey, COUNT(*) AS cnt
    FROM (
        SELECT authkey FROM mgame_s1.account
        UNION ALL SELECT authkey FROM mgame_s2.account
        UNION ALL SELECT authkey FROM mgame_s3.account
    ) a
    GROUP BY authkey
    HAVING cnt > 1
) c;

-- [检查 4] 3 服在途充值订单检查（正式停服切库前必须全为 0！）
SELECT 'S1' AS srv, COUNT(*) AS inflight_bill_orders FROM mgame_s1.bill_order WHERE state IN (0, 1)
UNION ALL
SELECT 'S2', COUNT(*) FROM mgame_s2.bill_order WHERE state IN (0, 1)
UNION ALL
SELECT 'S3', COUNT(*) FROM mgame_s3.bill_order WHERE state IN (0, 1);

-- [检查 5] 3 服 bill_order.orderid 分段与重复检查（必须无重复）
SELECT 'S1' AS srv, COUNT(*) AS cnt, MIN(orderid) AS min_oid, MAX(orderid) AS max_oid FROM mgame_s1.bill_order
UNION ALL
SELECT 'S2', COUNT(*), MIN(orderid), MAX(orderid) FROM mgame_s2.bill_order
UNION ALL
SELECT 'S3', COUNT(*), MIN(orderid), MAX(orderid) FROM mgame_s3.bill_order;

SELECT COUNT(*) AS duplicate_bill_orderid_cnt
FROM (
    SELECT orderid FROM mgame_s1.bill_order
    UNION ALL SELECT orderid FROM mgame_s2.bill_order
    UNION ALL SELECT orderid FROM mgame_s3.bill_order
) b
GROUP BY orderid
HAVING COUNT(*) > 1;

-- [检查 6] 3 服赛季状态对齐检查（应一致）
SELECT 'S1' AS srv, MAX(season_id) AS cur_season_id FROM mgame_s1.season_server_data
UNION ALL
SELECT 'S2', MAX(season_id) FROM mgame_s2.season_server_data
UNION ALL
SELECT 'S3', MAX(season_id) FROM mgame_s3.season_server_data;

-- [检查 7] 交易行 / 拍卖行 / 皮肤交易行 / 系统邮件 / 公会 体量摸底
SELECT 'S1' AS srv,
       (SELECT COUNT(*) FROM mgame_s1.trade_product WHERE state = 1) AS trade_onsale,
       (SELECT COUNT(*) FROM mgame_s1.auction_product WHERE state = 1) AS auction_onsale,
       (SELECT COUNT(*) FROM mgame_s1.auction_product WHERE state = 1 AND buyer_uid > 0) AS auction_with_bid,
       (SELECT COUNT(*) FROM mgame_s1.skin_trade_product WHERE state = 1) AS skin_onsale,
       (SELECT COALESCE(MAX(mail_id), 0) FROM mgame_s1.system_mail) AS max_sysmail_id,
       (SELECT COUNT(*) FROM mgame_s1.c_guild) AS guild_cnt
UNION ALL
SELECT 'S2',
       (SELECT COUNT(*) FROM mgame_s2.trade_product WHERE state = 1),
       (SELECT COUNT(*) FROM mgame_s2.auction_product WHERE state = 1),
       (SELECT COUNT(*) FROM mgame_s2.auction_product WHERE state = 1 AND buyer_uid > 0),
       (SELECT COUNT(*) FROM mgame_s2.skin_trade_product WHERE state = 1),
       (SELECT COALESCE(MAX(mail_id), 0) FROM mgame_s2.system_mail),
       (SELECT COUNT(*) FROM mgame_s2.c_guild)
UNION ALL
SELECT 'S3',
       (SELECT COUNT(*) FROM mgame_s3.trade_product WHERE state = 1),
       (SELECT COUNT(*) FROM mgame_s3.auction_product WHERE state = 1),
       (SELECT COUNT(*) FROM mgame_s3.auction_product WHERE state = 1 AND buyer_uid > 0),
       (SELECT COUNT(*) FROM mgame_s3.skin_trade_product WHERE state = 1),
       (SELECT COALESCE(MAX(mail_id), 0) FROM mgame_s3.system_mail),
       (SELECT COUNT(*) FROM mgame_s3.c_guild);

-- [检查 8] 公会 guildId 跨服碰撞检查（必须返回 0 行）
SELECT guildId, COUNT(*) AS cnt
FROM (
    SELECT guildId FROM mgame_s1.c_guild
    UNION ALL SELECT guildId FROM mgame_s2.c_guild
    UNION ALL SELECT guildId FROM mgame_s3.c_guild
) g
GROUP BY guildId
HAVING cnt > 1;

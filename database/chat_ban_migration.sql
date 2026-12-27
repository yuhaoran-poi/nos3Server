-- 聊天禁言字段迁移脚本（幂等，兼容 MySQL 5.7 / 8.0）
-- 为 mgame.account 新增 ban_chat_ts 字段，存储聊天禁言截止时间戳（Unix 秒，0 表示未禁言）

SET @col_exists := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'account'
      AND COLUMN_NAME = 'ban_chat_ts'
);

SET @ddl := IF(
    @col_exists = 0,
    'ALTER TABLE `mgame`.`account` ADD COLUMN `ban_chat_ts` BIGINT NOT NULL DEFAULT 0 COMMENT ''聊天禁言截止时间戳(秒)'' AFTER `ban_auction_ts`;',
    'SELECT ''ban_chat_ts already exists'' AS status;'
);

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 历史战绩 V2 字段与索引增量迁移脚本（幂等，兼容 MySQL 5.7 / 8.0）
-- 目标表：mgame.battle_report
-- 新增窄列：
--   match_id           BIGINT NOT NULL DEFAULT 0   DS 对局唯一 ID（复用 roomid），历史老数据为 0
--   squad_id           INT NOT NULL DEFAULT 0      小队 ID（PVE 组队统一为 1，诡域争锋 1~6，单人 0）
--   expected_team_size TINYINT NOT NULL DEFAULT 1  开局预期小队人数
--   brief_data         VARCHAR(512) NOT NULL DEFAULT '' 轻量摘要 JSON（不含大物品列表）
-- 新增索引：
--   idx_match_squad (match_id, squad_id)                   用于 Redis 过期后按队回查（最多 4 行）
--   idx_uid_ts      (uid, start_ts DESC, report_id DESC)   用于列表分页窄列扫描（禁止 SELECT report_data）

SET @col_match_id := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND COLUMN_NAME = 'match_id'
);
SET @ddl := IF(
    @col_match_id = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD COLUMN `match_id` BIGINT NOT NULL DEFAULT 0 COMMENT ''DS对局唯一ID（复用roomid），老数据为0'';',
    'SELECT ''match_id already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @col_squad_id := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND COLUMN_NAME = 'squad_id'
);
SET @ddl := IF(
    @col_squad_id = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD COLUMN `squad_id` INT NOT NULL DEFAULT 0 COMMENT ''小队ID（PVE统一1，诡域争锋1~6，单人0）'';',
    'SELECT ''squad_id already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @col_team_size := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND COLUMN_NAME = 'expected_team_size'
);
SET @ddl := IF(
    @col_team_size = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD COLUMN `expected_team_size` TINYINT NOT NULL DEFAULT 1 COMMENT ''开局预期小队人数'';',
    'SELECT ''expected_team_size already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @col_brief_data := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.COLUMNS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND COLUMN_NAME = 'brief_data'
);
SET @ddl := IF(
    @col_brief_data = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD COLUMN `brief_data` VARCHAR(512) NOT NULL DEFAULT '''' COMMENT ''轻量摘要JSON（不含大物品列表）'';',
    'SELECT ''brief_data already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @idx_match_squad := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.STATISTICS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND INDEX_NAME = 'idx_match_squad'
);
SET @ddl := IF(
    @idx_match_squad = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD INDEX `idx_match_squad` (`match_id`, `squad_id`);',
    'SELECT ''idx_match_squad already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @idx_uid_ts := (
    SELECT COUNT(*)
    FROM INFORMATION_SCHEMA.STATISTICS
    WHERE TABLE_SCHEMA = 'mgame'
      AND TABLE_NAME = 'battle_report'
      AND INDEX_NAME = 'idx_uid_ts'
);
SET @ddl := IF(
    @idx_uid_ts = 0,
    'ALTER TABLE `mgame`.`battle_report` ADD INDEX `idx_uid_ts` (`uid`, `start_ts` DESC, `report_id` DESC);',
    'SELECT ''idx_uid_ts already exists'' AS status;'
);
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- 验收 EXPLAIN 示例（执行迁移后在测试库 / 生产只读库手动核验）：
-- EXPLAIN SELECT report_id, uid, start_ts, roleid, fall_down_cnt, chapter_id, difficulty, season_id, match_id, squad_id, expected_team_size, brief_data
--   FROM mgame.battle_report
--   WHERE uid = 35757
--   ORDER BY start_ts DESC, report_id DESC
--   LIMIT 20;
-- 预期: key = idx_uid_ts, Extra 无 Using filesort
--
-- EXPLAIN SELECT report_id, uid, start_ts, roleid, brief_data
--   FROM mgame.battle_report
--   WHERE match_id = 100000001 AND squad_id = 1
--   LIMIT 4;
-- 预期: key = idx_match_squad

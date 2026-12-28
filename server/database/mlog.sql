-- 创建mlog数据库
CREATE DATABASE IF NOT EXISTS mlog;

-- 使用mlog数据库
USE mlog;

 

-- 创建道具变更表
CREATE TABLE IF NOT EXISTS t_item_change (
    uid BIGINT NOT NULL,
    item_id INT NOT NULL,
    change_num INT NOT NULL,
    before_num INT NOT NULL,
    after_num INT NOT NULL,
    reason INT NOT NULL,
    reason_detail VARCHAR(255) NOT NULL,
    create_time TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 宗门操作日志表
CREATE TABLE IF NOT EXISTS guild_op_log (
    id BIGINT NOT NULL AUTO_INCREMENT,
    guild_id BIGINT NOT NULL,
    op_uid BIGINT NOT NULL DEFAULT 0,
    target_uid BIGINT NOT NULL DEFAULT 0,
    action_type INT NOT NULL DEFAULT 0,
    detail VARCHAR(512) NOT NULL DEFAULT '',
    ts BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (id),
    KEY idx_guild_ts (guild_id, ts),
    KEY idx_op_uid (op_uid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 宗门战对局日志表
CREATE TABLE IF NOT EXISTS guild_war_match_log (
    match_id BIGINT NOT NULL,
    scale_id INT NOT NULL,
    start_ts BIGINT NOT NULL,
    end_ts BIGINT NOT NULL,
    factions_json JSON NOT NULL,
    mvp_json JSON NOT NULL,
    PRIMARY KEY (match_id),
    KEY idx_start_ts (start_ts)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 斗灵台对局流水表
CREATE TABLE IF NOT EXISTS ghost_arena_log (
    id BIGINT NOT NULL AUTO_INCREMENT,
    uid BIGINT NOT NULL,
    opponent_uid BIGINT NOT NULL DEFAULT 0,
    is_win TINYINT NOT NULL DEFAULT 0,
    round_no INT NOT NULL DEFAULT 1,
    score_before INT NOT NULL DEFAULT 0,
    score_after INT NOT NULL DEFAULT 0,
    lineup_json JSON NULL,
    queue_ms INT NOT NULL DEFAULT 0,
    settle_ts BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (id),
    KEY idx_uid_ts (uid, settle_ts),
    KEY idx_settle_ts (settle_ts)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- PVPVE 匹配与对局流水表
CREATE TABLE IF NOT EXISTS pvpve_match_log (
    match_id BIGINT NOT NULL,
    difficulty INT NOT NULL DEFAULT 1,
    map_id INT NOT NULL DEFAULT 0,
    boss_id INT NOT NULL DEFAULT 0,
    player_count INT NOT NULL DEFAULT 0,
    entry_fee INT NOT NULL DEFAULT 0,
    queue_avg_ms INT NOT NULL DEFAULT 0,
    status TINYINT NOT NULL DEFAULT 0,
    start_ts BIGINT NOT NULL DEFAULT 0,
    end_ts BIGINT NOT NULL DEFAULT 0,
    summary_json JSON NULL,
    PRIMARY KEY (match_id),
    KEY idx_start_ts (start_ts),
    KEY idx_diff_status (difficulty, status)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
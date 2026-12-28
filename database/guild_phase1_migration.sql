-- =============================================================================
-- 《驱灵天师》宗门系统 V4.0 一期数据库建表迁移脚本 (Strictly Local)
-- =============================================================================

CREATE DATABASE IF NOT EXISTS mgame DEFAULT CHARACTER SET utf8mb4;
CREATE DATABASE IF NOT EXISTS mlog  DEFAULT CHARACTER SET utf8mb4;

-- 1. 宗门主体数据
CREATE TABLE IF NOT EXISTS mgame.c_guild (
    guildId BIGINT NOT NULL,
    value MEDIUMBLOB NOT NULL,
    json JSON DEFAULT NULL,
    PRIMARY KEY (guildId)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;

-- 2. 宗门商店兼容表 (一期功勋商店个人限购存 user_guild_ext)
CREATE TABLE IF NOT EXISTS mgame.c_guild_shop (
    guildId BIGINT NOT NULL,
    value MEDIUMBLOB NOT NULL,
    json JSON DEFAULT NULL,
    PRIMARY KEY (guildId)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;

-- 3. 宗门仓库兼容表
CREATE TABLE IF NOT EXISTS mgame.c_guild_bag (
    guildId BIGINT NOT NULL,
    value MEDIUMBLOB NOT NULL,
    json JSON DEFAULT NULL,
    PRIMARY KEY (guildId)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;

-- 4. 宗门动态日志表
CREATE TABLE IF NOT EXISTS mgame.c_guild_record (
    guildId BIGINT NOT NULL,
    value MEDIUMBLOB NOT NULL,
    json JSON DEFAULT NULL,
    PRIMARY KEY (guildId)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;

-- 5. 宗门名与6位显示UID全局唯一索引表
CREATE TABLE IF NOT EXISTS mgame.guild_name_index (
    guild_id BIGINT NOT NULL,
    show_uid INT NOT NULL,
    guild_name VARCHAR(32) NOT NULL,
    created_ts BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (guild_id),
    UNIQUE KEY uk_show_uid (show_uid),
    UNIQUE KEY uk_guild_name (guild_name)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 6. 玩家宗门扩展持久化表 (11条技能/日常差事/捐献/讨伐/商店个人限购)
CREATE TABLE IF NOT EXISTS mgame.user_guild_ext (
    uid BIGINT NOT NULL,
    value MEDIUMBLOB NOT NULL,
    json JSON DEFAULT NULL,
    updated_ts BIGINT NOT NULL DEFAULT 0,
    PRIMARY KEY (uid)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;

-- 7. 宗门关键操作审计日志表
CREATE TABLE IF NOT EXISTS mlog.guild_op_log (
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

-- =============================================================================
-- 二期独立表 (仅归档参考，一期不自动创建/不加载)
-- =============================================================================
/*
CREATE TABLE IF NOT EXISTS mgame.guild_war_season (
    season_id INT NOT NULL,
    guild_id BIGINT NOT NULL,
    tier INT NOT NULL DEFAULT 1,
    points INT NOT NULL DEFAULT 0,
    win_cnt INT NOT NULL DEFAULT 0,
    match_cnt INT NOT NULL DEFAULT 0,
    updated_ts BIGINT NOT NULL,
    PRIMARY KEY (season_id, guild_id),
    KEY idx_season_tier_pts (season_id, tier, points DESC)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS mlog.guild_war_match_log (
    match_id BIGINT NOT NULL,
    scale_id INT NOT NULL,
    start_ts BIGINT NOT NULL,
    end_ts BIGINT NOT NULL,
    factions_json JSON NOT NULL,
    mvp_json JSON NOT NULL,
    PRIMARY KEY (match_id),
    KEY idx_start_ts (start_ts)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;
*/

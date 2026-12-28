-- ============================================================================
-- 《驱灵天师》宗门系统 V4.0 — 二期三宗战场独立数据库迁移脚本
-- 与一期 4 张表 (c_guild / guild_name_index / user_guild_ext / guild_op_log) 零耦合
-- ============================================================================

-- 1. mgame.guild_war_season (三宗战场赛季段位与积分)
CREATE TABLE IF NOT EXISTS mgame.guild_war_season (
    season_id  INT    NOT NULL,
    guild_id   BIGINT NOT NULL,
    tier       INT    NOT NULL DEFAULT 1, -- 1青铜 2玄铁 3紫金 4天阶
    points     INT    NOT NULL DEFAULT 0,
    win_cnt    INT    NOT NULL DEFAULT 0,
    match_cnt  INT    NOT NULL DEFAULT 0,
    updated_ts BIGINT NOT NULL,
    PRIMARY KEY (season_id, guild_id),
    KEY idx_season_tier_pts (season_id, tier, points DESC)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- 2. mlog.guild_war_match_log (战场战报与反作弊审计)
CREATE TABLE IF NOT EXISTS mlog.guild_war_match_log (
    match_id      BIGINT NOT NULL,
    scale_id      INT    NOT NULL,
    start_ts      BIGINT NOT NULL,
    end_ts        BIGINT NOT NULL,
    factions_json JSON   NOT NULL, -- 三宗掌控度/名次/击杀/复活余量
    mvp_json      JSON   NOT NULL, -- 4项MVP勋章快照
    PRIMARY KEY (match_id),
    KEY idx_start_ts (start_ts)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

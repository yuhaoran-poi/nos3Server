/*
 Navicat Premium Data Transfer

 Source Server         : localhost8.0
 Source Server Type    : MySQL
 Source Server Version : 80041
 Source Host           : localhost:3306
 Source Schema         : mgame

 Target Server Type    : MySQL
 Target Server Version : 80041
 File Encoding         : 65001

 Date: 26/05/2025 16:20:59
*/

SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

-- ----------------------------
-- Table structure for account
-- ----------------------------
DROP TABLE IF EXISTS `account`;
CREATE TABLE `account`  (
  `user_id` bigint unsigned NOT NULL,
  `authkey` varchar(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL,
  `username` varchar(64) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL,
  `password_hash` char(32) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci NOT NULL,
  `ban_end_ts` bigint NOT NULL DEFAULT 0,
  `ban_trade_ts` bigint NOT NULL DEFAULT 0,
  `ban_auction_ts` bigint NOT NULL DEFAULT 0,
  `ban_chat_ts` bigint NOT NULL DEFAULT 0 COMMENT '聊天禁言截止时间戳(秒)',
  `create_time` timestamp(0) NULL DEFAULT CURRENT_TIMESTAMP,
  `last_login` timestamp(0) NULL DEFAULT NULL,
  PRIMARY KEY (`user_id`) USING BTREE,
  UNIQUE INDEX `username`(`username`) USING BTREE
) ENGINE = InnoDB AUTO_INCREMENT = 98 CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for c_guild
-- ----------------------------
DROP TABLE IF EXISTS `c_guild`;
CREATE TABLE `c_guild`  (
  `guildId` bigint(0) NOT NULL,
  `value` mediumblob NOT NULL,
  `json` json NULL,
  PRIMARY KEY (`guildId`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for c_guild_bag
-- ----------------------------
DROP TABLE IF EXISTS `c_guild_bag`;
CREATE TABLE `c_guild_bag`  (
  `guildId` bigint(0) NOT NULL,
  `value` mediumblob NOT NULL,
  `json` json NULL,
  PRIMARY KEY (`guildId`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for c_guild_record
-- ----------------------------
DROP TABLE IF EXISTS `c_guild_record`;
CREATE TABLE `c_guild_record`  (
  `guildId` bigint(0) NOT NULL,
  `value` mediumblob NOT NULL,
  `json` json NULL,
  PRIMARY KEY (`guildId`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for c_guild_shop
-- ----------------------------
DROP TABLE IF EXISTS `c_guild_shop`;
CREATE TABLE `c_guild_shop`  (
  `guildId` bigint(0) NOT NULL,
  `value` mediumblob NOT NULL,
  `json` json NULL,
  PRIMARY KEY (`guildId`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for coins
-- ----------------------------
DROP TABLE IF EXISTS `coins`;
CREATE TABLE `coins`  (
  `uid` bigint(0) NOT NULL,
  `value` mediumblob NULL,
  `json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for ghosts
-- ----------------------------
DROP TABLE IF EXISTS `ghosts`;
CREATE TABLE `ghosts`  (
  `uid` bigint(0) NOT NULL,
  `value` mediumblob NULL,
  `json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for itemimages
-- ----------------------------
DROP TABLE IF EXISTS `itemimages`;
CREATE TABLE `itemimages`  (
  `uid` bigint(0) NOT NULL,
  `value` mediumblob NULL,
  `json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for itemimages_copy1 (分类图鉴/强化/升星/诡器图鉴持久化表)
-- ----------------------------
CREATE TABLE IF NOT EXISTS `itemimages_copy1` (
  `uid` bigint(0) NOT NULL,
  `item_value` mediumblob NULL,
  `item_json` json NULL,
  `magic_item_value` mediumblob NULL,
  `magic_item_json` json NULL,
  `human_diagrams_value` mediumblob NULL,
  `human_diagrams_json` json NULL,
  `ghost_diagrams_value` mediumblob NULL,
  `ghost_diagrams_json` json NULL,
  `skin_value` mediumblob NULL,
  `skin_json` json NULL,
  `space_ring_value` mediumblob NULL,
  `space_ring_json` json NULL,
  `item_wear_skin_value` mediumblob NULL,
  `item_wear_skin_json` json NULL,
  `composite_formula_value` mediumblob NULL,
  `composite_formula_json` json NULL,
  `ghost_relic_value` mediumblob NULL,
  `ghost_relic_json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for roles
-- ----------------------------
DROP TABLE IF EXISTS `roles`;
CREATE TABLE `roles`  (
  `uid` bigint(0) NOT NULL,
  `value` mediumblob NULL,
  `json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for user_attr
-- ----------------------------
DROP TABLE IF EXISTS `user_attr`;
CREATE TABLE `user_attr`  (
  `uid` bigint(0) NOT NULL,
  `value` mediumblob NULL,
  `json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for userbag
-- ----------------------------
DROP TABLE IF EXISTS `userbag`;
CREATE TABLE `userbag`  (
  `uid` bigint(0) NOT NULL,
  `cangku` mediumblob NULL,
  `cangku_json` json NULL,
  `consume` mediumblob NULL,
  `consume_json` json NULL,
  `booty` mediumblob NULL,
  `booty_json` json NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for guild_name_index
-- ----------------------------
CREATE TABLE IF NOT EXISTS `guild_name_index`  (
  `guild_id` bigint NOT NULL,
  `show_uid` int NOT NULL,
  `guild_name` varchar(32) NOT NULL,
  `created_ts` bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (`guild_id`) USING BTREE,
  UNIQUE KEY `uk_show_uid` (`show_uid`) USING BTREE,
  UNIQUE KEY `uk_guild_name` (`guild_name`) USING BTREE
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for user_guild_ext
-- ----------------------------
CREATE TABLE IF NOT EXISTS `user_guild_ext`  (
  `uid` bigint NOT NULL,
  `value` mediumblob NOT NULL,
  `json` json NULL,
  `updated_ts` bigint NOT NULL DEFAULT 0,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for guild_war_season
-- ----------------------------
CREATE TABLE IF NOT EXISTS `guild_war_season`  (
  `season_id` int NOT NULL,
  `guild_id` bigint NOT NULL,
  `tier` int NOT NULL DEFAULT 1,
  `points` int NOT NULL DEFAULT 0,
  `win_cnt` int NOT NULL DEFAULT 0,
  `match_cnt` int NOT NULL DEFAULT 0,
  `updated_ts` bigint NOT NULL,
  PRIMARY KEY (`season_id`, `guild_id`) USING BTREE,
  KEY `idx_season_tier_pts` (`season_id`, `tier`, `points` DESC)
) ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for userdata
-- ----------------------------
DROP TABLE IF EXISTS `userdata`;
CREATE TABLE `userdata`  (
  `uid` bigint(0) NOT NULL,
  `data` text CHARACTER SET utf8mb4 COLLATE utf8mb4_bin NOT NULL,
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_bin ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for invite_relations (邀友同行绑定关系表)
-- ----------------------------
CREATE TABLE IF NOT EXISTS `invite_relations` (
  `invitee_uid` bigint NOT NULL COMMENT '被邀请人UID(终生唯一, 不可二次绑定)',
  `inviter_uid` bigint NOT NULL COMMENT '邀请人UID',
  `invitee_name` varchar(64) NOT NULL DEFAULT '' COMMENT '被邀请人昵称快照',
  `inviter_name` varchar(64) NOT NULL DEFAULT '' COMMENT '邀请人昵称快照',
  `invitee_max_level` int NOT NULL DEFAULT 1 COMMENT '被邀请人历史最高账号等级',
  `status` tinyint NOT NULL DEFAULT 1 COMMENT '1=活跃席位 2=已移除(释放席位但不可重绑)',
  `full_counted` tinyint NOT NULL DEFAULT 0 COMMENT '是否已计入满档40级累计(防重复计数)',
  `bind_time` bigint NOT NULL DEFAULT 0 COMMENT '绑定时间戳',
  `remove_time` bigint NOT NULL DEFAULT 0 COMMENT '移除时间戳',
  PRIMARY KEY (`invitee_uid`) USING BTREE,
  INDEX `idx_inviter_status` (`inviter_uid`, `status`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for invite_player_state (邀友同行玩家个人领奖与循环积分状态表)
-- ----------------------------
CREATE TABLE IF NOT EXISTS `invite_player_state` (
  `uid` bigint NOT NULL,
  `total_bound_history` int NOT NULL DEFAULT 0 COMMENT '历史累计成功邀请人数',
  `full_achieved_history` int NOT NULL DEFAULT 0 COMMENT '历史累计满档(40级)好友人数',
  `cycle_score` int NOT NULL DEFAULT 0 COMMENT '当前循环积分',
  `cycle_boxes_opened` int NOT NULL DEFAULT 0 COMMENT '累计开启循环礼盒次数',
  `weekly_cycle_used` int NOT NULL DEFAULT 0 COMMENT '本周已领循环次数',
  `weekly_reset_key` int NOT NULL DEFAULT 0 COMMENT '周重置锚点(YYYYWW)',
  `claimed_json` longtext CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci COMMENT '已领记录JSON',
  PRIMARY KEY (`uid`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic;

-- ----------------------------
-- Table structure for chat_report_log (聊天举报审计日志表)
-- ----------------------------
CREATE TABLE IF NOT EXISTS `chat_report_log` (
  `id` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  `reporter_uid` BIGINT UNSIGNED NOT NULL COMMENT '举报人UID',
  `target_uid` BIGINT UNSIGNED NOT NULL COMMENT '被举报人UID',
  `channel_type` INT NOT NULL DEFAULT 0 COMMENT '聊天频道类型',
  `reason_type` TINYINT NOT NULL DEFAULT 4 COMMENT '举报原因(1广告刷屏 2辱骂攻击 3诈骗违规 4其他)',
  `msg_content` VARCHAR(512) NOT NULL DEFAULT '' COMMENT '被举报原话快照',
  `msg_send_time` BIGINT NOT NULL DEFAULT 0 COMMENT '原话发送时间戳(秒)',
  `triggered_ban` TINYINT(1) NOT NULL DEFAULT 0 COMMENT '本次是否触发自动禁言',
  `ban_duration` INT NOT NULL DEFAULT 0 COMMENT '触发的自动禁言时长(秒)',
  `create_time` TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '举报时间',
  PRIMARY KEY (`id`) USING BTREE,
  INDEX `idx_target_time` (`target_uid`, `create_time`) USING BTREE,
  INDEX `idx_reporter_time` (`reporter_uid`, `create_time`) USING BTREE
) ENGINE = InnoDB CHARACTER SET = utf8mb4 COLLATE = utf8mb4_0900_ai_ci ROW_FORMAT = Dynamic COMMENT='聊天举报审计日志表';

SET FOREIGN_KEY_CHECKS = 1;

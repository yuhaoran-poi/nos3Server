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

SET FOREIGN_KEY_CHECKS = 1;

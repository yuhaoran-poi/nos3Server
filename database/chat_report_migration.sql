-- 聊天举报审计日志表迁移脚本（幂等，兼容 MySQL 5.7 / 8.0）
CREATE TABLE IF NOT EXISTS `mgame`.`chat_report_log` (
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
  PRIMARY KEY (`id`),
  INDEX `idx_target_time` (`target_uid`, `create_time`),
  INDEX `idx_reporter_time` (`reporter_uid`, `create_time`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COMMENT='聊天举报审计日志表';

-- 海外三服合一配置文件模板
-- 使用方法：复制本文件为 merge_config.lua 并填入实际临时合服机/源库/目标库地址
-- 注意：严禁把 target 指向任何正在服役的旧服 MySQL 或 Redis！

return {
    -- 输出目录（导出被淘汰付费订单 CSV、改名清单、合服审计报告；相对 tools/merge/ 目录）
    export_dir = "output",

    -- 安全闸门：默认要求目标库 account 表与目标 Redis 均为空，防止误覆盖线上库
    require_empty_target = true,

    -- true = 仅执行预检、仲裁决策与 CSV/报告导出，不写入目标 MySQL/Redis
    dry_run = false,

    -- 是否忽略 robot 测试账号（authkey 以 "robot" 开头）；生产合服建议 true 或按需 false
    skip_robot_accounts = false,

    -- 交易/拍卖/皮肤交易 ID 偏移基准步长（实际偏移 = max(前面服最大值) + id_offset_gap）
    id_offset_gap = 1000000,

    -- 合服后 account 表 AUTO_INCREMENT 相对 MAX(user_id) 的安全余量
    uid_auto_inc_gap = 10000,

    -- 交易行/皮肤交易行官方 GM_UID=100 挂单保留策略："s1_only"(默认仅保留主服S1) | "all"(全保留) | "drop"(不保留)
    gm_market_mode = "s1_only",

    -- 批量写入行数
    batch_size = 500,

    -- 三个海外源服（强烈建议使用冷备恢复到合服临时机后的只读副本，绝不直连修改生产库）
    sources = {
        {
            id = 1,
            tag = "S1", -- 仅用于日志与审计报表标识
            mysql = {
                host = "127.0.0.1",
                port = 3306,
                database = "mgame_s1",
                user = "root",
                password = "CHANGE_ME",
                auth_plugin = "mysql_native_password",
                timeout = 30000,
                max_packet_size = 64 * 1024 * 1024,
            },
            redis = {
                host = "127.0.0.1",
                port = 6379,
                db = 1,
                auth = nil, -- 无密码填 nil
                timeout = 10000,
            },
        },
        {
            id = 2,
            tag = "S2",
            mysql = {
                host = "127.0.0.1",
                port = 3306,
                database = "mgame_s2",
                user = "root",
                password = "CHANGE_ME",
                auth_plugin = "mysql_native_password",
                timeout = 30000,
                max_packet_size = 64 * 1024 * 1024,
            },
            redis = {
                host = "127.0.0.1",
                port = 6379,
                db = 2,
                auth = nil,
                timeout = 10000,
            },
        },
        {
            id = 3,
            tag = "S3",
            mysql = {
                host = "127.0.0.1",
                port = 3306,
                database = "mgame_s3",
                user = "root",
                password = "CHANGE_ME",
                auth_plugin = "mysql_native_password",
                timeout = 30000,
                max_packet_size = 64 * 1024 * 1024,
            },
            redis = {
                host = "127.0.0.1",
                port = 6379,
                db = 3,
                auth = nil,
                timeout = 10000,
            },
        },
    },

    -- 合服产出的全新目标 MySQL 与目标 Redis（必须与 3 个 sources 物理隔离）
    target = {
        mysql = {
            host = "127.0.0.1",
            port = 3306,
            database = "mgame_merged",
            user = "root",
            password = "CHANGE_ME",
            auth_plugin = "mysql_native_password",
            timeout = 30000,
            max_packet_size = 64 * 1024 * 1024,
        },
        redis = {
            host = "127.0.0.1",
            port = 6379,
            db = 0,
            auth = nil,
            timeout = 10000,
        },
    },

    -- 审计元数据存放库（存储 uid_decision 仲裁决策表，便于合服后追溯）
    meta_database = "merge_meta",
}

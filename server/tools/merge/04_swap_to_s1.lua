---__init__
-- MySQL 原子秒切回 S1 & 1 分钟反向回滚脚本（跨平台，Windows 本地演练与 Linux 生产通用）
-- 用法（在 server/ 目录下执行）:
--   查看状态: .\moon\moon.exe tools/merge/04_swap_to_s1.lua status   merge_config.lua
--   切入 S1 : .\moon\moon.exe tools/merge/04_swap_to_s1.lua swap     merge_config.lua
--   秒级回滚: .\moon\moon.exe tools/merge/04_swap_to_s1.lua rollback merge_config.lua
--
-- 说明：
--   使用 MySQL 单条原子多表 RENAME TABLE 语句：
--   - swap:     s1_db(mgame).* -> s1_bak_db(mgame_s1_bak).*，同时 merged_db(mgame_merged).* -> s1_db(mgame).*
--   - rollback: s1_db(mgame).* -> mgame_failed_<ts>.*，同时 s1_bak_db(mgame_s1_bak).* -> s1_db(mgame).*
--   同 MySQL 实例内纯元数据切换，即使几十 GB 数据也仅耗时 1~2 秒，且要么全部成功要么全部不生效。
if _G["__init__"] then
    return {
        thread = 1,
        enable_stdout = true,
        loglevel = "INFO",
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "../../?.lua",
            "../../?/init.lua",
            "../../moon/lualib/?.lua",
            "../../moon/service/?.lua",
            "moon/lualib/?.lua",
            "moon/service/?.lua",
        }, ";")
    }
end

local moon = require("moon")
local mysql = require("moon.db.mysql")

local arg = moon.args()
local action = arg[1] or "status"
local config_path = arg[2] or "merge_config.lua"
local s1_db_override = arg[3]      -- 可选：自定义 S1 生产库名（默认读取 cfg.sources[1].mysql.database）
local bak_db_override = arg[4]     -- 可选：自定义回滚备份库名（默认 <s1_db>_s1_bak）

local function resolve_path(rel)
    local f = io.open(rel, "rb")
    if f then f:close(); return rel end
    local up = "../../" .. rel
    local f2 = io.open(up, "rb")
    if f2 then f2:close(); return up end
    return rel
end

local function q(conn, sql, tag)
    local res = conn:query(sql)
    if not res or res.badresult then
        error(string.format("SQL[%s] failed: %s\n%s", tostring(tag), tostring(res and (res.message or res.err)), sql:sub(1, 300)))
    end
    return res
end

local function sq(s)
    return mysql.quote_sql_str(tostring(s))
end

local function list_tables(conn, db_name)
    local res = q(conn, string.format([[
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = %s AND table_type = 'BASE TABLE'
        ORDER BY table_name ASC;
    ]], sq(db_name)), "list:" .. db_name)
    local out = {}
    for _, r in ipairs(res) do
        out[#out + 1] = r.table_name or r.TABLE_NAME
    end
    return out
end

local function account_count(conn, db_name)
    local res = conn:query(string.format("SELECT COUNT(*) AS cnt FROM `%s`.`account`;", db_name))
    if not res or res.badresult or not res[1] then
        return -1
    end
    return tonumber(res[1].cnt) or 0
end

local function main()
    local cfg = assert(dofile(resolve_path(config_path)), "cannot load config: " .. config_path)
    local s1_db = s1_db_override or cfg.sources[1].mysql.database
    local merged_db = cfg.target.mysql.database
    local bak_db = bak_db_override or (s1_db .. "_s1_bak")

    assert(s1_db ~= merged_db, string.format(
        "配置冲突：s1_db(%s) 与 merged_db(%s) 同名，无法执行原子换表！请确认 merge_config.lua 中 target.mysql.database 为独立库名（如 mgame_merged）。",
        s1_db, merged_db))

    -- 确认 S1 与 merged 在同一 MySQL 实例（RENAME TABLE 要求同实例）
    assert(cfg.sources[1].mysql.host == cfg.target.mysql.host
        and cfg.sources[1].mysql.port == cfg.target.mysql.port,
        "RENAME TABLE 原子切换要求 S1 与 merged 位于同一 MySQL 实例！")

    local opts = {}
    for k, v in pairs(cfg.target.mysql) do opts[k] = v end
    opts.database = nil
    local conn = assert(mysql.connect(opts))
    assert(not conn.badresult, tostring(conn.message))
    q(conn, "SET NAMES utf8mb4;", "set_names")

    local function print_status()
        for _, dbn in ipairs({ s1_db, merged_db, bak_db }) do
            local tbls = list_tables(conn, dbn)
            local acnt = (#tbls > 0) and account_count(conn, dbn) or 0
            print(string.format("[SWAP][STATUS] %-24s tables=%-3d account_rows=%d", dbn, #tbls, acnt))
        end
    end

    if action == "status" then
        print_status()
    elseif action == "swap" then
        print(string.format("[SWAP] 准备执行原子切换: %s -> %s (留底), %s -> %s (上线)", s1_db, bak_db, merged_db, s1_db))
        local s1_tbls = list_tables(conn, s1_db)
        local mg_tbls = list_tables(conn, merged_db)
        local bak_tbls = list_tables(conn, bak_db)

        assert(#mg_tbls > 0, string.format("拦截：%s 中没有任何表，请先执行 run_merge.lua！", merged_db))
        local mg_acc = account_count(conn, merged_db)
        assert(mg_acc > 0, string.format("拦截：%s.account 行数为 %d，拒绝切入空库！", merged_db, mg_acc))
        assert(#bak_tbls == 0, string.format(
            "安全拦截：备份库 %s 已有 %d 张表（可能已切换过或有残留），拒绝覆盖旧备份！", bak_db, #bak_tbls))

        q(conn, string.format("CREATE DATABASE IF NOT EXISTS `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;", bak_db), "mk_bak")

        -- 拼装单条原子 RENAME TABLE（先将原 S1 全部表移出到 bak_db，再将 merged_db 全部表移入 s1_db）
        local pairs_sql = {}
        for _, t in ipairs(s1_tbls) do
            pairs_sql[#pairs_sql + 1] = string.format("`%s`.`%s` TO `%s`.`%s`", s1_db, t, bak_db, t)
        end
        for _, t in ipairs(mg_tbls) do
            pairs_sql[#pairs_sql + 1] = string.format("`%s`.`%s` TO `%s`.`%s`", merged_db, t, s1_db, t)
        end

        q(conn, "SET FOREIGN_KEY_CHECKS = 0;", "fk0")
        q(conn, "RENAME TABLE " .. table.concat(pairs_sql, ", ") .. ";", "atomic_swap")
        q(conn, "SET FOREIGN_KEY_CHECKS = 1;", "fk1")

        local after_acc = account_count(conn, s1_db)
        assert(after_acc == mg_acc, string.format("切后核对失败: %s.account=%d != expected=%d", s1_db, after_acc, mg_acc))
        print(string.format("[SWAP][OK] MySQL 原子切换成功！%s 现已包含合服后数据 (tables=%d, account=%d)；原 S1 已无损保留于 %s。",
            s1_db, #mg_tbls, after_acc, bak_db))
        print_status()
    elseif action == "rollback" then
        local failed_db = s1_db .. "_failed_" .. os.date("%Y%m%d_%H%M%S")
        print(string.format("[ROLLBACK] 准备执行 1 分钟原子回滚: %s -> %s (留证), %s -> %s (恢复原 S1)",
            s1_db, failed_db, bak_db, s1_db))
        local cur_tbls = list_tables(conn, s1_db)
        local bak_tbls = list_tables(conn, bak_db)

        assert(#bak_tbls > 0, string.format("拦截：备份库 %s 为空，无法通过 RENAME 回滚（请改用 03_rollback.sh 从冷备恢复）！", bak_db))
        local bak_acc = account_count(conn, bak_db)
        assert(bak_acc >= 0, string.format("拦截：%s.account 不可读！", bak_db))

        q(conn, string.format("CREATE DATABASE IF NOT EXISTS `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;", failed_db), "mk_failed")

        local pairs_sql = {}
        for _, t in ipairs(cur_tbls) do
            pairs_sql[#pairs_sql + 1] = string.format("`%s`.`%s` TO `%s`.`%s`", s1_db, t, failed_db, t)
        end
        for _, t in ipairs(bak_tbls) do
            pairs_sql[#pairs_sql + 1] = string.format("`%s`.`%s` TO `%s`.`%s`", bak_db, t, s1_db, t)
        end

        q(conn, "SET FOREIGN_KEY_CHECKS = 0;", "fk0")
        q(conn, "RENAME TABLE " .. table.concat(pairs_sql, ", ") .. ";", "atomic_rollback")
        q(conn, "SET FOREIGN_KEY_CHECKS = 1;", "fk1")

        local restored_acc = account_count(conn, s1_db)
        assert(restored_acc == bak_acc, string.format("回滚后核对失败: %s.account=%d != expected=%d", s1_db, restored_acc, bak_acc))
        print(string.format("[ROLLBACK][OK] MySQL 原子回滚成功！原 S1 (%s, tables=%d, account=%d) 已无损恢复；故障库已留存于 %s 便于复盘。",
            s1_db, #bak_tbls, restored_acc, failed_db))
        print_status()
    else
        error("未知操作: " .. tostring(action) .. "，仅支持 status | swap | rollback")
    end

    pcall(function() conn:disconnect() end)
end

moon.async(function()
    local ok, err = xpcall(main, debug.traceback)
    if not ok then
        print("[SWAP][ERROR]\n" .. tostring(err))
        os.exit(1)
    end
    moon.exit(0)
end)

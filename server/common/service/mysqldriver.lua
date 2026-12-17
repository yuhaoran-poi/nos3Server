--require("common.LuaPanda").start("127.0.0.1", 8818)
local moon = require("moon")
local mysql = require("moon.db.mysql")
local buffer = require("buffer")

local conf = ...

-- 共享状态:全 driver 实例都用这套
local pool_stats = {
    total = 0,             -- 配置的 poolsize
    alive = 0,             -- 当前可用数
    reconnects = 0,        -- 累计重连次数
    last_err = nil,        -- 最近一次错误
    last_recover_ts = 0,
    last_empty_log_ts = 0, -- 上次池子空警告时间(避免刷屏)
    slow_query_count = 0,  -- 累计慢查询次数(超过阈值的)
}

-- 慢查询阈值(毫秒),可通过 conf.slow_threshold_ms 覆盖
-- 与 SHORT_WAIT_MS=500 对齐,只抓 SQL 本身的慢,不被池子争用干扰
local SLOW_THRESHOLD_MS = 500

-- 连接池空时的等待策略(毫秒)
local SHORT_WAIT_MS = 500 -- 池子空但无 pending 时,基础等待(允许正常 SQL 慢一点也能拿到连接)
local LONG_WAIT_MS = 1500 -- 有 pending 时上限(给重连 worker 充分时间回流)
-- 注意:SHORT_WAIT_MS + max_pending * 100 <= LONG_WAIT_MS
-- 当前公式:每个 pending 加 100ms,所以 LONG_WAIT_MS - SHORT_WAIT_MS 至少要能容纳所有 pending
-- poolsize 通常 5~10 → 10 * 100 = 1000,SHORT=500 时 LONG 至少 1500

-- 只分析有界的首语句前缀。遇到字面量、注释或非标准写法时宁可缺少表名，
-- 不回退到 SQL 片段。SQL 及错误正文均不进入限频表。
local LOG_MAX_GROUPS = 64
local function sql_target(sql)
    local head = sql:sub(1, 512):match([[^[^'";#/%-]*]])
    head = head:gsub("`([%a_][%w_]*)`", "%1"):gsub("%s+", " "):gsub("^ ", "")
    local upper = head:upper()
    local op = upper:match("^(%a+) ")
    local pos
    if op == "INSERT" or op == "REPLACE" then
        pos = upper:match("^%a+ INTO ()") or upper:match("^%a+ IGNORE INTO ()")
    elseif op == "UPDATE" then
        pos = upper:match("^UPDATE ()")
    elseif op == "SELECT" or op == "DELETE" then
        pos = upper:match(" FROM ()")
    else
        return "OTHER", "?"
    end
    local name = pos and head:match("^([%a_][%w_%.]*)", pos)
    return op, name and #name <= 129 and name or "?"
end

local function mysql_error_tag(res)
    local errno = tonumber(res.errno) or 0
    local tag = " errno=" .. errno
    -- 只提取常见缺列错误中的标识符。重复键、语法错误等原文可能含用户输入。
    if errno == 1054 and type(res.message) == "string" then
        local column = res.message:sub(1, 160):match("^Unknown column '([%a_][%w_%.]*)'")
        if column then tag = tag .. " column=" .. column end
    end
    return tag
end

-- 每个驱动实例独立限频。首条立即输出，重复项仅计数，批量汇总不占用查询协程。
local groups, group_count, overflow = {}, 0, 0
local function flush_sql_logs()
    if group_count == 0 then return end
    local previous, skipped = groups, overflow
    groups, group_count, overflow = {}, 0, 0
    for key, entry in pairs(previous) do
        if entry.count > 1 then
            pcall(entry.log, string.format("[%s]MYSQL_DRV summary %s count=%d suppressed=%d max_ms=%d",
                conf.name, key, entry.count, entry.count - 1, entry.max_ms))
        end
    end
    if skipped > 0 then
        moon.error(string.format("[%s]MYSQL_DRV summary overflow suppressed=%d", conf.name, skipped))
    end
end

local function log_sql(log, kind, pool, sender, session, sql, info)
    local op, name = sql_target(sql)
    local key = string.format("%s pool=%s mode=%s op=%s table=%s%s", kind, pool,
        session == 0 and "send" or "call", op, name, info.result and mysql_error_tag(info.result) or "")
    local entry = groups[key]
    if entry then
        entry.count = entry.count + 1
        entry.max_ms = math.max(entry.max_ms, info.ms)
        return
    end
    if group_count >= LOG_MAX_GROUPS then
        overflow = overflow + 1
        if overflow == 1 then
            moon.error(string.format("[%s]MYSQL_DRV log group limit reached, additional groups suppressed", conf.name))
        end
        return
    end
    groups[key] = { count = 1, max_ms = info.ms, log = log }
    group_count = group_count + 1

    local detail = ""
    if info.target then
        detail = string.format(" waited=%dms target=%dms pending=%d", info.ms, info.target, info.pending)
    elseif info.slow then
        detail = string.format(" threshold=%dms total_slow=%d", SLOW_THRESHOLD_MS, pool_stats.slow_query_count)
    end
    if info.inflight then
        local count, samples = 0, {}
        for _, active in pairs(info.inflight) do
            count = count + 1
            if count <= 3 then
                local verb, target = sql_target(active)
                samples[count] = verb .. ":" .. target
            end
        end
        detail = detail .. string.format(" inflight_count=%d sample=%s", count, table.concat(samples, ","))
    end
    log(string.format("[%s]MYSQL_DRV %s sender=%s session=%d bytes=%d ms=%d%s",
        conf.name, key, sender, session, #sql, info.ms, detail))
end

if conf.name then
    local list = require("list")
    local dbs = list.new()
    -- 登录前置校验保留连接池(不占业务池, 条数可配 conf.reservedsize):
    -- 突增登录时业务池被 User.Load 打满, 保留连接保证
    -- loginuser(ODKU建号取号一条SQL)秒回, 不与业务池竞争。
    -- 容量参考: 每登录1条SQL(~1ms/条), 4条 ≈ 4000登录/s的排空能力,
    -- 且500ms等待窗内可接纳 ~4x500=2000登录/波, 匹配2000并发压测目标
    local reserved_dbs = list.new()
    -- 需要重连的连接队列(被踢出主池,后台重连后回流)
    local pending_reconnect = list.new()
    -- 正在执行的 SQL 追踪(连接句柄 -> SQL),用于 POOL_EMPTY 时定位占着连接不放的语句
    local inflight = {}
    -- 业务池 poolsize 条 + 保留池 reservedsize 条(默认1, 兼容旧配置)
    local reserved_size = conf.reservedsize or 1
    pool_stats.total = (conf.poolsize or 1) + reserved_size

    -- conf 覆盖(可选,运维想调阈值不用改代码)
    if conf.slow_threshold_ms and type(conf.slow_threshold_ms) == "number" then
        SLOW_THRESHOLD_MS = conf.slow_threshold_ms
    end
    if conf.short_wait_ms and type(conf.short_wait_ms) == "number" then
        SHORT_WAIT_MS = conf.short_wait_ms
    end
    if conf.long_wait_ms and type(conf.long_wait_ms) == "number" then
        LONG_WAIT_MS = conf.long_wait_ms
    end

    -- 后台重连 worker:从 pending 队列取坏连接,按指数退避重试
    moon.async(function()
        local backoff = 1 -- 秒,失败后翻倍,成功重置
        while true do
            while list.size(pending_reconnect) == 0 do
                moon.sleep(1000) -- 队列空,1 秒后再看
            end

            local db_or_err = list.pop(pending_reconnect)
            -- db_or_err 是上次失败的连接对象(可能是 mysql 句柄,也可能已经是错误 dict)
            if db_or_err and db_or_err.disconnect then
                pcall(function() db_or_err:disconnect() end) -- 尝试优雅关闭
            end

            -- 尝试重建连接
            local ok, new_db = pcall(mysql.connect, conf.opts)
            if ok and new_db and not new_db.code then
                -- 按旧连接的池标记回流:保留连接重连后必须回保留池,否则保留池会被慢慢掏空
                local is_reserved = db_or_err and db_or_err.__reserved
                new_db.__reserved = is_reserved
                if is_reserved then
                    list.push(reserved_dbs, new_db)
                else
                    list.push(dbs, new_db)
                end
                pool_stats.alive = list.size(dbs) + list.size(reserved_dbs)
                pool_stats.reconnects = pool_stats.reconnects + 1
                pool_stats.last_recover_ts = moon.time()
                pcall(moon.warn, string.format(
                    "[%s]MYSQL_DRV mysql reconnected (alive=%d/%d, total reconnects=%d, reserved=%s)",
                    conf.name, pool_stats.alive, pool_stats.total, pool_stats.reconnects, tostring(is_reserved and true or false)))
                backoff = 1
            else
                pool_stats.last_err = new_db and new_db.message or tostring(new_db)
                pcall(moon.error, string.format(
                    "[%s]MYSQL_DRV mysql reconnect failed, retry in %ds: %s",
                    conf.name, backoff, pool_stats.last_err))
                moon.sleep(backoff * 1000)
                backoff = math.min(backoff * 2, 60) -- 1→2→4→8→...→60 封顶
                -- 重连失败,放回 pending 继续等
                if db_or_err then
                    list.push(pending_reconnect, db_or_err)
                end
            end
        end
    end)

    -- 初始化连接池(后台异步,启动不阻塞)
    moon.async(function()
        -- 保留池:登录前置校验专用连接(reservedsize 条)
        for _ = 1, reserved_size do
            local ok, db = pcall(mysql.connect, conf.opts)
            if ok and db and not db.code then
                db.__reserved = true
                list.push(reserved_dbs, db)
            else
                pool_stats.last_err = db and db.message or tostring(db)
                pcall(moon.error, string.format("[%s]MYSQL_DRV initial reserved mysql connect failed: %s",
                    conf.name, pool_stats.last_err))
                -- 占个位,等后台 worker 帮忙重连(标记reserved,回流保留池)
                list.push(pending_reconnect, { placeholder = true, __reserved = true })
            end
            pool_stats.alive = list.size(dbs) + list.size(reserved_dbs)
        end
        -- 业务池
        for _ = 1, (conf.poolsize or 1) do
            local ok, db = pcall(mysql.connect, conf.opts)
            if ok and db and not db.code then
                list.push(dbs, db)
                pool_stats.alive = list.size(dbs) + list.size(reserved_dbs)
            else
                pool_stats.last_err = db and db.message or tostring(db)
                pcall(moon.error, string.format("[%s]MYSQL_DRV initial mysql connect failed: %s",
                    conf.name, pool_stats.last_err))
                -- 占个位,等后台 worker 帮忙重连
                list.push(pending_reconnect, { placeholder = true })
            end
        end
    end)

    -- 周期 ping 健康检查(L25-39 升级版), 业务池与保留池都检查
    moon.async(function()
        local rounds = 0
        while true do
            moon.sleep(30000) -- 30 秒一轮
            for _, pool in ipairs({ dbs, reserved_dbs }) do
                -- 原子 pop:不先做 size 检查,直接 pop,根据结果分支
                -- 避免与 SQL handler / force_reconnect 并发时 size>0 但 pop 出 nil 的 race
                local db = list.pop(pool)
                if db then
                    local ok, ret = pcall(function() return db:ping() end)
                    if not ok or not ret or ret.server_status ~= 2 then
                        -- ping 失败:踢出主池,丢进待重连队列
                        pcall(moon.warn, string.format("[%s]MYSQL_DRV mysql ping failed, mark for reconnect: status=%s",
                            conf.name, tostring(type(ret) == "table" and ret.server_status or "unavailable")))
                        list.push(pending_reconnect, db)
                    else
                        -- 正常,放回
                        list.push(pool, db)
                    end
                    pool_stats.alive = list.size(dbs) + list.size(reserved_dbs)
                elseif list.size(pending_reconnect) > 0 then
                    -- 池子是空的但有 pending,说明正在重连,打点日志
                    -- (避免每 30 秒被空日志刷屏,只在第一次空时打)
                    if pool_stats.last_empty_log_ts == 0
                        or moon.time() - pool_stats.last_empty_log_ts > 300 then
                        pool_stats.last_empty_log_ts = moon.time()
                        pcall(moon.warn, string.format(
                            "[%s]MYSQL_DRV pool empty, waiting reconnect (alive=%d/%d, pending=%d)",
                            conf.name, pool_stats.alive, pool_stats.total, list.size(pending_reconnect)))
                    end
                end
            end
            -- 每两轮健康检查（约 60 秒）结算，不新增定时器或等待点。
            rounds = rounds + 1
            if rounds == 2 then
                rounds = 0
                pcall(flush_sql_logs)
            end
        end
    end)

    -- 合并 dispatch:moon.dispatch 同一个 PTYPE 只会保留最后一个 handler
    -- 必须把诊断命令和 SQL 查询统一入口,按 op 路由
    moon.dispatch("lua", function(sender, sessionid, op, payload)
        local sender_hex = string.format("0x%X", sender)

        -- 控制命令:诊断
        if op == "_diag" then
            local result = {
                name = conf.name,
                pool_total = pool_stats.total,
                pool_alive = list.size(dbs) + list.size(reserved_dbs),
                reserved_alive = list.size(reserved_dbs),
                pool_pending = list.size(pending_reconnect),
                reconnects = pool_stats.reconnects,
                slow_query_count = pool_stats.slow_query_count,
                slow_threshold_ms = SLOW_THRESHOLD_MS,
                last_err = pool_stats.last_err,
                last_recover_ts = pool_stats.last_recover_ts,
            }
            pcall(moon.info, string.format(
                "[%s]MYSQL_DRV _diag from sender=%s session=%d -> alive=%d/%d (reserved=%d), pending=%d, reconnects=%d, slow=%d, threshold=%dms, last_err=%s",
                conf.name, sender_hex, sessionid,
                result.pool_alive, result.pool_total, result.reserved_alive, result.pool_pending,
                result.reconnects, result.slow_query_count, result.slow_threshold_ms,
                tostring(result.last_err)))
            return result
        end

        -- 控制命令:强制重连(把池子里的所有连接全部踢到 pending 触发重连)
        if op == "_force_reconnect" then
            -- 原子 pop 循环:不再先 size 检查,直接 pop,pop 出 nil 说明池子空了
            local count = 0
            for _, kick_pool in ipairs({ dbs, reserved_dbs }) do
                while true do
                    local db = list.pop(kick_pool)
                    if not db then break end
                    list.push(pending_reconnect, db)
                    count = count + 1
                end
            end
            pool_stats.alive = 0
            pcall(moon.warn, string.format(
                "[%s]MYSQL_DRV _force_reconnect from sender=%s session=%d -> kicked %d connections (alive=0/%d, pending=%d)",
                conf.name, sender_hex, sessionid, count,
                pool_stats.total, list.size(pending_reconnect)))
            return { ok = true, kicked = count }
        end

        -- SQL 查询路径(向下兼容原签名,op 即为 sql 字符串)
        local sql = op
        local pool = dbs
        local pool_name = "normal"
        if op == "_reserved" then
            -- 保留连接:登录前置校验专用(checkuser/createuser/getuserbyauthkey),
            -- payload 为 SQL,从保留池取连接,不与业务池竞争
            sql = payload
            pool = reserved_dbs
            pool_name = "reserved"
        end
        if type(sql) ~= "string" then
            local kind = "INVALID_SQL op_type=" .. type(op) .. " payload_type=" .. type(payload)
            pcall(log_sql, moon.error, kind, pool_name, sender_hex, sessionid, "", { ms = 0 })
            if sessionid ~= 0 then
                moon.response("lua", sender, sessionid, {
                    badresult = true,
                    code = "INVALID_SQL",
                    message = string.format("op must be a SQL string, got %s/%s", type(op), type(payload)),
                })
            end
            return
        end

        -- 优化3:动态等待策略
        -- - 池子空但无 pending:适度等待(SHORT_WAIT_MS,500ms),容忍瞬时尖刺
        -- - 池子空且有 pending:延长等待(LONG_WAIT_MS,1500ms),给重连 worker 时间回流
        local pending_cnt = list.size(pending_reconnect)
        local wait_target = SHORT_WAIT_MS
        if pending_cnt > 0 then
            -- 每个 pending 额外加 100ms,但不超过 LONG_WAIT_MS
            wait_target = math.min(SHORT_WAIT_MS + pending_cnt * 100, LONG_WAIT_MS)
        end
        -- 保留池(登录前置校验)专用等待窗: prechk 都是毫秒级短查询,
        -- 突发登录打满保留池时多等一会儿(默认1500ms)换准入容量:
        -- 容量=连接数x等待窗/每登录SQL占用, 4条x1500ms/2ms=3000登录/波,
        -- 避免像业务池那样500ms就快速拒绝(拒绝码1202)
        if pool == reserved_dbs then
            wait_target = math.max(wait_target, conf.reserved_wait_ms or 1500)
        end

        -- 原子 pop-in-wait:在等待循环内直接尝试 pop,避免 size>0 但 pop 失败的 race
        local db
        local wait_cnt = 0
        while wait_cnt < wait_target do
            db = list.pop(pool)
            if db then break end
            moon.sleep(1)
            wait_cnt = wait_cnt + 1
        end

        if not db then
            -- 池子空且等待超时,立即返回错误给 caller(由 caller 决定 retry)
            local err_res = {
                badresult = true,
                code = "POOL_EMPTY",
                message = string.format(
                    "no available mysql connection (pool=%s, alive=0/%d, pending=%d, wait=%dms, last_err=%s)",
                    pool_name, pool_stats.total, pending_cnt, wait_target, tostring(pool_stats.last_err)),
            }
            pcall(log_sql, moon.error, "POOL_EMPTY", pool_name, sender_hex, sessionid, sql,
                { ms = wait_cnt, target = wait_target, pending = pending_cnt, inflight = inflight })
            if sessionid ~= 0 then
                moon.response("lua", sender, sessionid, err_res)
            end
            return
        end

        -- 拿到连接,登记到 in-flight,等所有归还路径(push/pending)统一清理
        inflight[db] = sql

        -- 只保护诊断逻辑，日志异常不能中断查询、连接归还或回包。
        if wait_cnt > 50 then
            pcall(log_sql, moon.warn, "pool contention", pool_name, sender_hex, sessionid, sql,
                { ms = wait_cnt, target = wait_target, pending = pending_cnt })
        end

        -- 慢查询计数仍按实际次数累计，与日志限频无关。
        local query_start = moon.now()
        local ok, res = pcall(function() return db:query(sql) end)
        local query_cost = moon.now() - query_start

        if query_cost > SLOW_THRESHOLD_MS then
            pool_stats.slow_query_count = pool_stats.slow_query_count + 1
            pcall(log_sql, moon.warn, "slow query", pool_name, sender_hex, sessionid, sql,
                { ms = query_cost, slow = true })
        end

        if not ok then
            -- query 本身抛异常(连接被踢 / 协议错误),踢出重连
            pcall(log_sql, moon.error, "mysql query exception", pool_name, sender_hex, sessionid, sql,
                { ms = query_cost })
            inflight[db] = nil
            list.push(pending_reconnect, db)
            pool_stats.alive = list.size(dbs) + list.size(reserved_dbs)
            res = {
                badresult = true,
                code = "QUERY_EXCEPTION",
                message = tostring(res),
            }
        elseif res and res.errno then
            -- MySQL 返回错误,连接本身可能还活着(语法错/约束冲突),放回池子
            pcall(log_sql, moon.error, "mysql query failed", pool_name, sender_hex, sessionid, sql,
                { ms = query_cost, result = res })
            inflight[db] = nil
            list.push(pool, db)
            res = {
                badresult = true,
                code = "MYSQL_ERROR",
                message = tostring(res.message),
                errno = res.errno,
            }
        else
            -- 正常,放回池子
            inflight[db] = nil
            list.push(pool, db)
        end

        if sessionid ~= 0 then
            moon.response("lua", sender, sessionid, res)
        end
    end)
end

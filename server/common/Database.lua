local moon = require("moon")
local json = require("json")
local redisd = require("redisd")
local uuid = require("uuid")
local protocol = require("common.protocol_pb")
local crypt = require("crypt")
local TradeDef = require("common.def.TradeDef")
local AuctionDef = require("common.def.AuctionDef")
local ItemDef = require("common.def.ItemDef")
local BagDef = require("common.def.BagDef")
local SkinTradeDef = require("common.def.SkinTradeDef")
local BillDef = require("common.def.BillDef")
-- local ItemDefine = require("common.logic.ItemDefine")
local GameCfg = require("common.GameCfg")

---@type sqlclient
local pgsql = require("sqldriver")

local schema = require("schema")

local jencode = json.encode

local jdecode = json.decode

local redis_call = redisd.call

local redis_send = redisd.send

local _M = {}

function _M.loadallopenid(addr_db)
    local res, err = redis_call(addr_db, "hgetall", "openidmap")
    if res == false then
        error("loadallopenid failed:" .. tostring(err))
    end
    return res
end

function _M.loadserverdata(addr_db)
    local res, err = redis_call(addr_db, "get", "serverdata")
    if res == false then
        error("loadserverdata failed:" .. tostring(err))
    end
    return res
end

function _M.saveserverdata(addr_db, data)
    local res, err = redis_call(addr_db, "set", "serverdata", data)
    if res == false then
        error("loadserverdata failed:" .. tostring(err))
    end
    return res
end

function _M.saveserverdata_with_key(addr_db, key, data)
    local res, err = redis_call(addr_db, "set", key, data)
    if res == false then
        error("saveserverdata_with_key failed:" .. tostring(err))
    end
    return res
end

function _M.loadserverdata_with_key(addr_db, key)
    local res, err = redis_call(addr_db, "get", key)
    if res == false then
        error("loadserverdata_with_key failed:" .. tostring(err))
    end
    return res
end

function _M.loadGloabalDsGnId(addr_db)
    local res, err = redis_call(addr_db, "get", "GloabalDsGnId")
    if res == false then
        error("loadGloabalDsGnId failed:" .. tostring(err))
    end
    return res
end

function _M.saveGloabalDsGnId(addr_db, data)
    local res, err = redis_call(addr_db, "set", "GloabalDsGnId", data)
    if res == false then
        error("saveGloabalDsGnId failed:" .. tostring(err))
    end
    return res
end

function _M.queryuserid(addr_db, authkey)
    local res, err = redis_call(addr_db, "hget", "openidmap", authkey)
    if res == false then
        error("queryuserid failed:" .. tostring(err))
    end

    if res then
        return math.tointeger(res)
    end

    return res
end

function _M.insertuserid(addr_db, authkey, userid)
    return redis_call(addr_db, "hset", "openidmap", authkey, userid)
end

-- function _M.loaduser(addr_db, userid)
--     local res, err = redis_call(addr_db, "hget", "usermap", userid)
--     if res == false then
--         error("loaduser failed:" .. tostring(err))
--     end

--     if res then
--         res = jdecode(res)
--     end

--     return res
-- end

-- function _M.saveuser(addr_db, userid, data)
--     if moon.DEBUG() then
--         schema.validate("UserData", data)
--     end

--     data = jencode(data)
--     redis_send(addr_db, "hset", "usermap", userid, data)
-- end

if moon.queryservice("db_game") > 0 then
    ---async
    ---@param db integer
    ---@param uid integer
    ---@return UserData?
    -- function _M.loaduser(db, uid)
    --     local res, err = pgsql.query(db, string.format("select * from userdata where uid=%s;", uid), uid)
    --     if not res then
    --         error("loaduser failed:" .. err)
    --     end

    --     if res.code then
    --         error("loaduser failed db error:" .. json.encode(res))
    --     end

    --     local row = res.data[1]
    --     if row then
    --         return jdecode(row.data)
    --     end
    --     ---空数据:新玩家
    --     return nil
    -- end

    -- function _M.saveuser(db, uid, data)
    --     assert(data)

    --     if moon.DEBUG() then
    --         schema.validate("UserData", data)
    --     end

    --     local tmp = {
    --         "insert into userdata(uid, data) values(",
    --         uid,
    --         ",'",
    --         data, -- auto encode as json
    --         "') on conflict (uid) do update set data = excluded.data;"
    --     }
    --     pgsql.execute(db, tmp, uid)
    -- end
end

function _M.LoadUserMail(addr_db, uid)
    local res, err = redis_call(addr_db, "HGETALL", "mail_" .. uid)
    if err then
        moon.error("LoadUserMail failed ", uid, err)
        return false
    end
    local maillist = {}
    assert(#res % 2 == 0, tostring(uid))
    for i = 1, #res, 2 do
        local mail = json.decode(res[i + 1])
        maillist[tonumber(res[i])] = mail
    end
    return maillist
end

---@param addr_db integer
---@param uid integer
---@param mailId integer
---@param mail MailData
function _M.SaveUserMail(addr_db, uid, mailId, mail)
    redis_send(addr_db, "HSET", "mail_" .. uid, mailId, json.encode(mail))
end

---@param addr_db integer
---@param uid integer
---@param mailIdList integer[]
function _M.DelUserMail(addr_db, uid, mailIdList)
    redis_send(addr_db, "HDEL", "mail_" .. uid, table.unpack(mailIdList))
end

function _M.query_rank(addr_db, uid)
    local res, err = redis_call(addr_db, "HGETALL", "rank_" .. uid)
    if res == false then
        error("query_rank failed:" .. tostring(err))
    end

    local rank_data = { ghost = 0, human = 0 }
    if res and #res > 0 then
        rank_data.ghost = tonumber(res[2]) or 0
        rank_data.human = tonumber(res[4]) or 0
    end
    return rank_data
end

function _M.query_role(addr_db, uid)
    local res, err = redis_call(addr_db, "HGETALL", "role_" .. uid)
    if res == false then
        error("query_role failed:" .. tostring(err))
    end

    local role_data = { equipped_id = 0, unlocked_skins = {} }
    if res and #res > 0 then
        role_data.equipped_id = tonumber(res[2]) or 0
        role_data.unlocked_skins = json.decode(res[4] or "[]")
    end
    return role_data
end

function _M.RedisGetUserAttr(addr_db, uid, fields)
    local user_attr = {}
    if fields and type(fields) == "table" and table.size(fields) > 0 then
        local res, err = redis_call(addr_db, "HMGET", "user_attr_" .. uid, table.unpack(fields))
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        if err then
            error("RedisGetUserAttr failed:" .. tostring(err))
        end
        if res and #res > 0 then
            for i = 1, #res do
                user_attr[fields[i]] = json.decode(res[i] or "null")
            end
        end
    else
        local res, err = redis_call(addr_db, "HGETALL", "user_attr_" .. uid)
        if err then
            error("RedisGetUserAttr failed:" .. tostring(err))
        end
        if res and #res > 0 then
            for i = 1, #res, 2 do
                user_attr[res[i]] = json.decode(res[i + 1] or "null")
            end
        end
    end

    return user_attr
end

function _M.RedisSetUserAttr(addr_db, uid, user_attr)
    local tmp = {}
    for k, v in pairs(user_attr) do
        table.insert(tmp, k)
        table.insert(tmp, json.encode(v))
    end
    redis_send(addr_db, "HMSET", "user_attr_" .. uid, table.unpack(tmp))
end

function _M.RedisGetSimpleUserAttr(addr_db, uids)
    local res, err = redis_call(addr_db, "HMGET", "user_simple_attr", table.unpack(uids))
    if err then
        error("RedisGetSimpleUserAttr failed:" .. tostring(err))
    end
    local uids_attrs = {}
    if res and #res > 0 then
        moon.warn(string.format("RedisGetSimpleUserAttr res = %s", json.pretty_encode(res)))
        for i = 1, #res do
            uids_attrs[uids[i]] = json.decode(res[i] or "null")
        end
    end

    return uids_attrs
end

function _M.RedisSetSimpleUserAttr(addr_db, simple_user_attrs)
    local tmp = {}
    for uid, simple_user_attr in pairs(simple_user_attrs) do
        table.insert(tmp, uid)
        table.insert(tmp, json.encode(simple_user_attr))
    end
    -- moon.warn(string.format("RedisSetSimpleUserAttr res = %s", json.pretty_encode(tmp)))
    redis_send(addr_db, "HSET", "user_simple_attr", table.unpack(tmp))
end

-- 新增分布式会话管理（核心改造点）
function _M.create_session(addr_db, uid)
    local session_id = moon.md5(tostring(uid) .. moon.time()) -- 使用框架API生成全局唯一会话ID
    redis_send(addr_db, "HSET", "sessions", uid, session_id)  -- 使用现有redis_send基础能力
    return session_id
end

function _M.validate_session(addr_db, uid, session_id)
    local res = redis_call(addr_db, "HGET", "sessions", uid) -- 复用现有redis_call接口
    return res == session_id
end

-- 登录取号/建号一条流(单次call合包, 老号零自增消耗, 根治登录跳号):
-- 语句1 INSERT...SELECT...WHERE NOT EXISTS + ODKU:
--   老号: NOT EXISTS 不满足 → INSERT 影响 0 行 → 不分配自增号
--        (预分配烧号只发生在VALUES形式的"尝试插入"; INSERT...SELECT按实际
--         插入行数分配, 0行插入零消耗, 挂ODKU不破坏该性质);
--   新号: 插入成功拿自增uid(OK包insert_id);
--   并发首登竞态: 双双通过NOT EXISTS后一成一败, 败者撞uk_authkey由ODKU
--   兜底——LAST_INSERT_ID(user_id)把已存在uid塞回, 不做任何写入
--   (该场景烧1号, 罕见且可接受)。
-- 语句2 取回uid+封禁字段: 新老号统一从行集取uid(老号OK包insert_id为0)。
-- 依赖(必须满足, 否则老号重登会插出重复行或串号):
-- 1) account.authkey 必须有唯一索引 uk_authkey;
-- 2) username 不能有唯一索引——运行期会被昵称同步覆盖(updateusernickname),
--    若保留唯一索引, 新号INSERT可能撞到"昵称恰好等于他人authkey"的行,
--    ODKU会误登他人账号(全库实测 username 已全部不等于 authkey 且无业务消费方)。
-- 返回: 成功为 multiresultset = { [1]=OK包, [2]=行集(必含uid行),
-- multiresultset=true }; 失败为 badresult 表/nil(调用方走CreateAccountFailed重试)。
function _M.loginuser(addr, authkey, is_demo)
    local cmd = string.format([[
        INSERT INTO mgame.account (authkey, username, password_hash, is_demo)
        SELECT '%s','%s','%s', %d FROM DUAL
        WHERE NOT EXISTS (SELECT 1 FROM mgame.account WHERE authkey = '%s')
        ON DUPLICATE KEY UPDATE user_id = LAST_INSERT_ID(user_id);
        SELECT user_id, ban_end_ts, is_demo, ban_trade_ts, ban_auction_ts, ban_chat_ts FROM mgame.account WHERE authkey = '%s';
    ]], authkey, authkey, "", is_demo, authkey, authkey)
    -- "_reserved": 登录前置校验专用保留连接, 突增登录业务池被 User.Load 打满时仍秒回
    return moon.call("lua", addr, "_reserved", cmd)
end

-- 获取用户ID方法
function _M.getuserbyauthkey(addr, authkey)
    local cmd = string.format([[
        SELECT user_id, username, password_hash, last_login, ban_end_ts, ban_trade_ts, ban_auction_ts, ban_chat_ts FROM mgame.account WHERE authkey = '%s';
    ]], authkey)
    return moon.call("lua", addr, "_reserved", cmd)
end

function _M.setuserbants(addr, user_id, ban_end_ts)
    local cmd = string.format([[
        UPDATE mgame.account SET ban_end_ts = %d WHERE user_id = %d;
    ]], ban_end_ts, user_id)
    moon.send("lua", addr, cmd)
end

function _M.setusertradebants(addr, user_id, ban_trade_ts)
    local cmd = string.format([[
        UPDATE mgame.account SET ban_trade_ts = %d WHERE user_id = %d;
    ]], ban_trade_ts, user_id)
    moon.send("lua", addr, cmd)
end

function _M.setuserauctionbants(addr, user_id, ban_auction_ts)
    local cmd = string.format([[
        UPDATE mgame.account SET ban_auction_ts = %d WHERE user_id = %d;
    ]], ban_auction_ts, user_id)
    moon.send("lua", addr, cmd)
end

function _M.setuserchatbants(addr, user_id, ban_chat_ts)
    local cmd = string.format([[
        UPDATE mgame.account SET ban_chat_ts = %d WHERE user_id = %d;
    ]], ban_chat_ts, user_id)
    return moon.call("lua", addr, cmd)
end

function _M.getuserchatbants(addr, user_id)
    local cmd = string.format([[
        SELECT user_id, ban_chat_ts FROM mgame.account WHERE user_id = %d LIMIT 1;
    ]], user_id)
    return moon.call("lua", addr, cmd)
end

local function escape_chat_report_sql(s)
    if type(s) ~= "string" then
        return ""
    end
    s = s:gsub("%z", ""):gsub("[\r\n]", " ")
    if #s > 480 then
        s = s:sub(1, 480)
        -- 避免截断多字节 UTF-8 字符尾部
        while #s > 0 do
            local b = string.byte(s, #s)
            if b < 0x80 or b >= 0xC0 then
                if b >= 0xC0 then
                    s = s:sub(1, #s - 1)
                end
                break
            end
            s = s:sub(1, #s - 1)
        end
    end
    return (s:gsub("\\", "\\\\"):gsub("'", "\\'"))
end

function _M.insert_chat_report_log(addr, log)
    local reporter_uid = math.tointeger(log.reporter_uid) or 0
    local target_uid = math.tointeger(log.target_uid) or 0
    local channel_type = math.tointeger(log.channel_type) or 0
    local reason_type = math.tointeger(log.reason_type) or 4
    local msg_send_time = math.tointeger(log.msg_send_time) or 0
    local triggered_ban = log.triggered_ban and 1 or 0
    local ban_duration = math.tointeger(log.ban_duration) or 0
    local msg_content = escape_chat_report_sql(log.msg_content or "")
    local cmd = string.format([[
        INSERT INTO mgame.chat_report_log
            (reporter_uid, target_uid, channel_type, reason_type, msg_content, msg_send_time, triggered_ban, ban_duration)
        VALUES (%d, %d, %d, %d, '%s', %d, %d, %d);
    ]], reporter_uid, target_uid, channel_type, reason_type, msg_content, msg_send_time, triggered_ban, ban_duration)
    moon.send("lua", addr, cmd)
end

-- 标记玩家近期在聊天频道成功发言（非阻塞 SETEX，用于举报真实性校验）
function _M.RedisMarkChatSpoke(addr_db_redis, uid, ttl_sec)
    if not addr_db_redis or not uid then
        return
    end
    redis_send(addr_db_redis, "SETEX", "chat:spoke:" .. tostring(uid), math.max(60, tonumber(ttl_sec) or 86400), tostring(moon.time()))
end

-- 校验玩家在统计窗口内是否曾成功发言
function _M.RedisHasChatSpoke(addr_db_redis, uid)
    if not addr_db_redis or not uid then
        return false
    end
    local res, err = redis_call(addr_db_redis, "EXISTS", "chat:spoke:" .. tostring(uid))
    if res == false then
        moon.error("RedisHasChatSpoke failed:", tostring(err))
        return false
    end
    return tonumber(res) == 1
end

-- 清理玩家近期发言标记（触发自动禁言后重置，防止解禁后旧消息被重复触发二次自动禁言）
function _M.RedisClearChatSpoke(addr_db_redis, uid)
    if not addr_db_redis or not uid then
        return
    end
    redis_send(addr_db_redis, "DEL", "chat:spoke:" .. tostring(uid))
end

-- 获取举报人当日已举报次数
function _M.RedisGetChatReportDailyCount(addr_db_redis, day_key, reporter_uid)
    if not addr_db_redis or not reporter_uid then
        return 0
    end
    local key = string.format("chat:report_daily:%s:%s", tostring(day_key), tostring(reporter_uid))
    local res, err = redis_call(addr_db_redis, "GET", key)
    if res == false then
        moon.error("RedisGetChatReportDailyCount failed:", tostring(err))
        return 0
    end
    return tonumber(res) or 0
end

-- 递增举报人当日举报次数（保留 25 小时自动过期）
function _M.RedisIncrChatReportDailyCount(addr_db_redis, day_key, reporter_uid)
    if not addr_db_redis or not reporter_uid then
        return
    end
    local key = string.format("chat:report_daily:%s:%s", tostring(day_key), tostring(reporter_uid))
    redis_send(addr_db_redis, "INCR", key)
    redis_send(addr_db_redis, "EXPIRE", key, 90000)
end

-- 向被举报人的去重集合中添加举报人 UID
-- 返回: is_duplicate(bool), current_count(int), err(string|nil)
function _M.RedisAddChatReportTarget(addr_db_redis, target_uid, reporter_uid, window_sec)
    if not addr_db_redis or not target_uid or not reporter_uid then
        return false, 0, "invalid redis params"
    end
    local key = "chat:report_uids:" .. tostring(target_uid)
    local is_member, m_err = redis_call(addr_db_redis, "SISMEMBER", key, tostring(reporter_uid))
    if is_member == false then
        moon.error("RedisAddChatReportTarget SISMEMBER failed:", tostring(m_err))
        return false, 0, tostring(m_err)
    end
    if tonumber(is_member) == 1 then
        return true, 0, nil
    end
    local added, a_err = redis_call(addr_db_redis, "SADD", key, tostring(reporter_uid))
    if added == false then
        moon.error("RedisAddChatReportTarget SADD failed:", tostring(a_err))
        return false, 0, tostring(a_err)
    end
    local ttl = redis_call(addr_db_redis, "TTL", key)
    if tonumber(ttl) and tonumber(ttl) < 0 then
        redis_send(addr_db_redis, "EXPIRE", key, math.max(60, tonumber(window_sec) or 86400))
    end
    local cnt, c_err = redis_call(addr_db_redis, "SCARD", key)
    if cnt == false then
        moon.error("RedisAddChatReportTarget SCARD failed:", tostring(c_err))
        return false, 1, nil
    end
    return false, tonumber(cnt) or 1, nil
end

-- 清空被举报人的当前统计窗口举报计数集合（触发自动禁言后重置）
function _M.RedisClearChatReportTarget(addr_db_redis, target_uid)
    if not addr_db_redis or not target_uid then
        return
    end
    redis_send(addr_db_redis, "DEL", "chat:report_uids:" .. tostring(target_uid))
end

-- 自动禁言冷却期内的独立举报人去重集合（不污染正式计数集合 chat:report_uids:<uid>）
-- 返回: is_duplicate(bool), err(string|nil)
function _M.RedisAddChatReportCooldownDedup(addr_db_redis, target_uid, reporter_uid, ttl_sec)
    if not addr_db_redis or not target_uid or not reporter_uid then
        return false, "invalid redis params"
    end
    local key = "chat:report_cd_uids:" .. tostring(target_uid)
    local is_member, m_err = redis_call(addr_db_redis, "SISMEMBER", key, tostring(reporter_uid))
    if is_member == false then
        moon.error("RedisAddChatReportCooldownDedup SISMEMBER failed:", tostring(m_err))
        return false, tostring(m_err)
    end
    if tonumber(is_member) == 1 then
        return true, nil
    end
    local added, a_err = redis_call(addr_db_redis, "SADD", key, tostring(reporter_uid))
    if added == false then
        moon.error("RedisAddChatReportCooldownDedup SADD failed:", tostring(a_err))
        return false, tostring(a_err)
    end
    local ttl = redis_call(addr_db_redis, "TTL", key)
    if tonumber(ttl) and tonumber(ttl) < 0 then
        redis_send(addr_db_redis, "EXPIRE", key, math.max(10, tonumber(ttl_sec) or 3600))
    end
    return false, nil
end

function _M.RedisClearChatReportCooldownDedup(addr_db_redis, target_uid)
    if not addr_db_redis or not target_uid then
        return
    end
    redis_send(addr_db_redis, "DEL", "chat:report_cd_uids:" .. tostring(target_uid))
end

-- 自动禁言触发后将本轮举报人集合原子迁移至冷却期去重集合（清空正式计数集合，并防止原举报人冷却期内重复刷举报）
function _M.RedisMoveChatReportToCooldownDedup(addr_db_redis, target_uid, ttl_sec)
    if not addr_db_redis or not target_uid then
        return
    end
    local src_key = "chat:report_uids:" .. tostring(target_uid)
    local dst_key = "chat:report_cd_uids:" .. tostring(target_uid)
    local ttl = math.max(60, tonumber(ttl_sec) or 3600)
    local ok, err = redis_call(addr_db_redis, "RENAME", src_key, dst_key)
    if ok == false then
        moon.warn("RedisMoveChatReportToCooldownDedup RENAME fallback:", tostring(err))
        redis_send(addr_db_redis, "DEL", src_key)
        redis_send(addr_db_redis, "DEL", dst_key)
        return
    end
    redis_send(addr_db_redis, "EXPIRE", dst_key, ttl)
end

-- 获取用户方法
function _M.loaduser(addr, uid)
    local cmd = string.format([[
        SELECT user_id, authkey, username, password_hash, last_login FROM mgame.account WHERE user_id = %d;
    ]], uid)
    return moon.call("lua", addr, cmd)
end

function _M.getuser(addr, username)
    local cmd = string.format([[
        SELECT user_id, authkey, username, password_hash, last_login FROM mgame.account WHERE username = '%s';
    ]], username)
    return moon.call("lua", addr, cmd)
end

-- 更新用户登录时间方法
function _M.updatelogin(addr, user_id)
    local cmd = string.format([[
        UPDATE mgame.account SET last_login = NOW() WHERE user_id = %d;
    ]], user_id)
    moon.send("lua", addr, cmd)
end

-- 更新用户昵称方法
function _M.updateusernickname(addr, user_id, nickname)
    if nickname == nil or nickname == "" then
        nickname = "dbt" .. tostring(user_id)
    end
    local cmd = string.format([[
        UPDATE mgame.account SET username = '%s' WHERE user_id = %d;
    ]], nickname, user_id)
    moon.send("lua", addr, cmd)
end

-- 更新用户is_demo方法
function _M.updateuserisdemo(addr, user_id, is_demo)
    local cmd = string.format([[
        UPDATE mgame.account SET is_demo = %d WHERE user_id = %d;
    ]], is_demo, user_id)
    moon.send("lua", addr, cmd)
end

-- function _M.loaduserdata(addr, uid)
--     local cmd = string.format([[
--         SELECT data FROM mgame.userdata WHERE uid = %d;
--     ]], uid)
--     local res, err = moon.call("lua", addr, cmd)
--     if res and #res > 0 then
--         return jdecode(res[1].data)
--     end
--     print("loaduserdata failed", uid, err)
--     return nil
-- end

-- function _M.saveuserdata(addr, uid, data)
--     assert(data)

--     local data_str = jencode(data)

--     local cmd = string.format([[
--         INSERT INTO mgame.userdata (uid, data)
--         VALUES (%d, '%s')
--         ON DUPLICATE KEY UPDATE data = '%s';
--     ]], uid, data_str, data_str)
--     moon.send("lua", addr, cmd)
-- end

function _M.loaduser_attr(addr, uid)
    local cmd = string.format([[
        SELECT uid, value, json FROM mgame.user_attr WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    -- 查询失败(如 POOL_EMPTY/SOCKET 超时): 带 err 返回, 与"无数据"(返回 nil)区分,
    -- 防止登录时老玩家被当成新号初始化而覆盖存档(其余 load 同)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local success, result = pcall(function()
            local _, tmp_data = protocol.decodewithname("PBUserAttr", pbdata)
            return tmp_data
        end)

        if success then
            return result
        else
            -- 解码失败，可能是协议格式不兼容，尝试修复
            moon.error(string.format("Failed to decode PBUserAttr for uid %d: %s", uid, result))

            -- 尝试使用旧的解码方式或其他修复逻辑
            -- 这里可以根据具体情况实现数据迁移逻辑
            -- 目前返回默认值，让系统重新初始化
            local UserAttrDef = require("common.def.UserAttrDef")
            local default_attr = UserAttrDef.newUserAttr()
            default_attr.uid = uid
            return default_attr
        end
    end

    return nil
end

function _M.saveuser_attr(addr, uid, data)
    assert(data)

    local pbname, pb_data = protocol.encodewithname("PBUserAttr", data)
    local pbvalue = crypt.base64encode(pb_data)
    local data_str = jencode(data)
    local datavalue = crypt.base64encode(data_str)

    local cmd = string.format([[
        INSERT INTO mgame.user_attr (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, datavalue, pbvalue, datavalue)
    return moon.call("lua", addr, cmd)
end

-- 房间索引前缀常量
local ROOM_PREFIX = "room:"
local INDEX_PREFIX = "room:index:"
local TEMP_PREFIX = "room:temp:"

-- 创建/更新房间
function _M.upsert_room(addr_db, roomid, room_tags, room_data)
    -- 获取旧值
    local ola_values = {}
    local old_json, err = redis_call(addr_db, "MGET", ROOM_PREFIX .. roomid)
    --
    if old_json and next(old_json) ~= nil then
        ola_values = json.decode(old_json[1])
    end

    -- 存储新数据
    redis_send(addr_db, "MSET", ROOM_PREFIX .. roomid, json.encode(room_data))

    -- 更新索引
    for tag, new_value in pairs(room_tags) do
        local old_value = ola_values[tag]
        -- 删除旧索引
        if old_value and old_value ~= new_value then
            local del_pipeline = {}
            table.insert(del_pipeline, "SREM")
            table.insert(del_pipeline, INDEX_PREFIX .. tag .. ":" .. old_value)
            table.insert(del_pipeline, roomid)
            redis_send(addr_db, table.unpack(del_pipeline))
        end

        -- 添加新索引
        local add_pipeline = {}
        table.insert(add_pipeline, "SADD")
        table.insert(add_pipeline, INDEX_PREFIX .. tag .. ":" .. new_value)
        table.insert(add_pipeline, roomid)
        redis_send(addr_db, table.unpack(add_pipeline))

        -- 添加0索引
        local add_pipeline_0 = {}
        table.insert(add_pipeline_0, "SADD")
        table.insert(add_pipeline_0, INDEX_PREFIX .. tag .. ":" .. 0)
        table.insert(add_pipeline_0, roomid)
        redis_send(addr_db, table.unpack(add_pipeline_0))
    end
end

-- 复合条件分页查询
function _M.search_rooms(addr_db, conditions, page, page_size)
    -- 生成临时键
    local temp_key = TEMP_PREFIX .. moon.md5(json.encode(conditions))
    -- 查看临时键是否存在
    local exists, e_err = redis_call(addr_db, "EXISTS", temp_key)
    if exists == 0 then
        -- 新建临时键
        -- 构建查询条件集合
        local sets = {}
        for tag, value in pairs(conditions) do
            table.insert(sets, INDEX_PREFIX .. tag .. ":" .. value)
        end

        -- 执行集合运算
        if #sets == 0 then return { total = 0, data = {} } end

        redis_send(addr_db, "SINTERSTORE", temp_key, table.unpack(sets))
        redis_send(addr_db, "EXPIRE", temp_key, 10)
    end

    -- 分页查询
    local ids, i_err = redis_call(addr_db, "SMEMBERS", temp_key)
    if #ids > 0 then
        table.sort(ids)
        local total = #ids
        -- 计算分页范围
        local beg_idx = math.max(1, (page - 1) * page_size + 1)
        local end_idx = math.min(beg_idx + page_size - 1, total)
        -- 提取当前页数据
        local pipeline = {}
        table.insert(pipeline, "MGET")
        local can_get = false
        for i = beg_idx, end_idx do
            if ids[i] then
                table.insert(pipeline, ROOM_PREFIX .. ids[i])
                can_get = true
            else
                break -- 防止索引越界
            end
        end

        if can_get then
            local res, r_err = redis_call(addr_db, table.unpack(pipeline))
            if res and next(res) ~= nil then
                for i = 1, #res do
                    if res[i] then
                        res[i] = json.decode(res[i])
                    end
                end
            end
            return {
                total = #res,
                data = res
            }
        end
    end

    return {
        total = 0,
        data = {}
    }
end

-- 删除房间
function _M.delete_room(addr_db, roomid)
    -- 获取房间信息
    local ola_values = {}
    local old_json, err = redis_call(addr_db, "MGET", ROOM_PREFIX .. roomid)
    if old_json and next(old_json) ~= nil then
        ola_values = json.decode(old_json[1])
        if not ola_values then
            ola_values = {}
        end
    end

    -- 删除主数据
    redis_send(addr_db, "DEL", ROOM_PREFIX .. roomid)

    -- 清理索引
    for k, v in pairs(ola_values) do
        local del_pipeline = {}
        table.insert(del_pipeline, "SREM")
        table.insert(del_pipeline, INDEX_PREFIX .. k .. ":" .. v)
        table.insert(del_pipeline, roomid)

        redis_send(addr_db, table.unpack(del_pipeline))

        -- 删除0索引
        local del_pipeline_0 = {}
        table.insert(del_pipeline_0, "SREM")
        table.insert(del_pipeline_0, INDEX_PREFIX .. k .. ":" .. 0)
        table.insert(del_pipeline_0, roomid)
        redis_send(addr_db, table.unpack(del_pipeline_0))
    end
end

-- 清理redis的房间记录
function _M.clear_all_room_keys(addr_db)
    -- 首先获取所有带ROOM_PREFIX前缀的键
    local cursor = tonumber(0)
    local batch_size = 1000 -- 每次处理的键数量

    -- 删除房间数据
    repeat
        local res, err = redis_call(addr_db, "SCAN", cursor, "MATCH", ROOM_PREFIX .. "*", "COUNT", batch_size)
        if err then
            moon.error("Scan room keys failed: " .. tostring(err))
            break
        end

        cursor = tonumber(res[1])
        local keys = res[2]

        if #keys > 0 then
            local pipeline = {}
            table.insert(pipeline, "DEL")
            for _, key in pairs(keys) do
                table.insert(pipeline, key)
            end
            redis_send(addr_db, table.unpack(pipeline))
        end
    until cursor == 0

    moon.info("All room keys and indexes have been cleared")
end

-- 加载所有公会id
function _M.load_guildids(addr)
    local cmd = [[
        SELECT guildId FROM mgame.c_guild;
    ]]
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local guild_ids = {}
        for _, row in pairs(res) do
            table.insert(guild_ids, row.guildId)
        end
        return guild_ids
    end
    print("load_guildids failed", err)
    return {}
end

-- 加载公会信息
function _M.load_guildinfo(addr, guild_id)
    local cmd = string.format([[
        SELECT value, json FROM mgame.c_guild WHERE guildId = %d;
    ]], guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBGuildInfoDB", pbdata)
        return tmp_data
    end
    print("load_guildinfo failed", guild_id, err)
    return nil
end

function _M.load_guildshop(addr, guild_id)
    local cmd = string.format([[
        SELECT value, json FROM mgame.c_guild_shop WHERE guildId = %d;
    ]], guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBGuildShopDB", pbdata)
        return tmp_data
    end
    print("load_guildshop failed", guild_id, err)
    return nil
end

function _M.load_guildbag(addr, guild_id)
    local cmd = string.format([[
        SELECT value, json FROM mgame.c_guild_bag WHERE guildId = %d;
    ]], guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBGuildBagDB", pbdata)
        return tmp_data
    end
    print("load_guildbag failed", guild_id, err)
    return nil
end

function _M.load_guildrecord(addr, guild_id)
    local cmd = string.format([[
        SELECT value, json FROM mgame.c_guild_record WHERE guildId = %d;
    ]], guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBGuildRecordDB", pbdata)
        return tmp_data
    end
    print("load_guildrecord failed", guild_id, err)
    return nil
end

local function sql_escape(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("\\", "\\\\"):gsub("'", "\\'"))
end

function _M.ensure_guild_tables(addr)
    local stmts = {
        [[CREATE TABLE IF NOT EXISTS mgame.c_guild (
            guildId BIGINT NOT NULL,
            value MEDIUMBLOB NOT NULL,
            json JSON DEFAULT NULL,
            PRIMARY KEY (guildId)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;]],
        [[CREATE TABLE IF NOT EXISTS mgame.c_guild_shop (
            guildId BIGINT NOT NULL,
            value MEDIUMBLOB NOT NULL,
            json JSON DEFAULT NULL,
            PRIMARY KEY (guildId)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;]],
        [[CREATE TABLE IF NOT EXISTS mgame.c_guild_bag (
            guildId BIGINT NOT NULL,
            value MEDIUMBLOB NOT NULL,
            json JSON DEFAULT NULL,
            PRIMARY KEY (guildId)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;]],
        [[CREATE TABLE IF NOT EXISTS mgame.c_guild_record (
            guildId BIGINT NOT NULL,
            value MEDIUMBLOB NOT NULL,
            json JSON DEFAULT NULL,
            PRIMARY KEY (guildId)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;]],
        [[CREATE TABLE IF NOT EXISTS mgame.guild_name_index (
            guild_id BIGINT NOT NULL,
            show_uid INT NOT NULL,
            guild_name VARCHAR(32) NOT NULL,
            created_ts BIGINT NOT NULL DEFAULT 0,
            PRIMARY KEY (guild_id),
            UNIQUE KEY uk_show_uid (show_uid),
            UNIQUE KEY uk_guild_name (guild_name)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;]],
        [[CREATE TABLE IF NOT EXISTS mgame.user_guild_ext (
            uid BIGINT NOT NULL,
            value MEDIUMBLOB NOT NULL,
            json JSON DEFAULT NULL,
            updated_ts BIGINT NOT NULL DEFAULT 0,
            PRIMARY KEY (uid)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 ROW_FORMAT=DYNAMIC;]],
        [[CREATE TABLE IF NOT EXISTS mlog.guild_op_log (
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
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;]],
    }
    for _, sql in ipairs(stmts) do
        local ok, err = moon.call("lua", addr, sql)
        if not ok or (type(ok) == "table" and ok.badresult) then
            moon.error("ensure_guild_tables failed:", tostring(err or (ok and ok.message)))
            return false, err or (ok and ok.message)
        end
    end
    return true
end

function _M.ensure_guild_war_tables(addr_game, addr_log)
    local game_sql = [[CREATE TABLE IF NOT EXISTS mgame.guild_war_season (
        season_id  INT    NOT NULL,
        guild_id   BIGINT NOT NULL,
        tier       INT    NOT NULL DEFAULT 1,
        points     INT    NOT NULL DEFAULT 0,
        win_cnt    INT    NOT NULL DEFAULT 0,
        match_cnt  INT    NOT NULL DEFAULT 0,
        updated_ts BIGINT NOT NULL,
        PRIMARY KEY (season_id, guild_id),
        KEY idx_season_tier_pts (season_id, tier, points DESC)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;]]

    local log_sql = [[CREATE TABLE IF NOT EXISTS mlog.guild_war_match_log (
        match_id      BIGINT NOT NULL,
        scale_id      INT    NOT NULL,
        start_ts      BIGINT NOT NULL,
        end_ts        BIGINT NOT NULL,
        factions_json JSON   NOT NULL,
        mvp_json      JSON   NOT NULL,
        PRIMARY KEY (match_id),
        KEY idx_start_ts (start_ts)
    ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;]]

    if addr_game and addr_game > 0 then
        local ok, err = moon.call("lua", addr_game, game_sql)
        if not ok or (type(ok) == "table" and ok.badresult) then
            moon.error("ensure_guild_war_tables(game) failed:", tostring(err or (ok and ok.message)))
            return false, err or (ok and ok.message)
        end
    end
    local target_log = (addr_log and addr_log > 0) and addr_log or addr_game
    if target_log and target_log > 0 then
        local ok, err = moon.call("lua", target_log, log_sql)
        if not ok or (type(ok) == "table" and ok.badresult) then
            moon.error("ensure_guild_war_tables(log) failed:", tostring(err or (ok and ok.message)))
            return false, err or (ok and ok.message)
        end
    end
    return true
end

function _M.load_guild_war_season(addr_game, season_id)
    local out = {}
    if not addr_game or addr_game <= 0 then
        return out
    end
    local cmd = string.format([[
        SELECT season_id, guild_id, tier, points, win_cnt, match_cnt, updated_ts
        FROM mgame.guild_war_season WHERE season_id = %d;
    ]], tonumber(season_id) or 1)
    local res, err = moon.call("lua", addr_game, cmd)
    if res and type(res) == "table" and not res.badresult then
        for _, row in ipairs(res) do
            local gid = tonumber(row.guild_id)
            if gid and gid > 0 then
                out[gid] = {
                    season_id = tonumber(row.season_id) or (tonumber(season_id) or 1),
                    guild_id = gid,
                    tier = tonumber(row.tier) or 1,
                    points = tonumber(row.points) or 0,
                    win_cnt = tonumber(row.win_cnt) or 0,
                    match_cnt = tonumber(row.match_cnt) or 0,
                    updated_ts = tonumber(row.updated_ts) or 0,
                }
            end
        end
        return out
    end
    print("load_guild_war_season failed", season_id, err)
    return out
end

function _M.upsert_guild_war_season(addr_game, season_id, guild_id, tier, points, win_cnt, match_cnt, updated_ts)
    if not addr_game or addr_game <= 0 then
        return false
    end
    local cmd = string.format([[
        INSERT INTO mgame.guild_war_season (season_id, guild_id, tier, points, win_cnt, match_cnt, updated_ts)
        VALUES (%d, %d, %d, %d, %d, %d, %d)
        ON DUPLICATE KEY UPDATE
            tier = VALUES(tier),
            points = VALUES(points),
            win_cnt = VALUES(win_cnt),
            match_cnt = VALUES(match_cnt),
            updated_ts = VALUES(updated_ts);
    ]], tonumber(season_id) or 1, tonumber(guild_id) or 0, tonumber(tier) or 1,
        tonumber(points) or 0, tonumber(win_cnt) or 0, tonumber(match_cnt) or 0, tonumber(updated_ts) or 0)
    return moon.call("lua", addr_game, cmd)
end

function _M.insert_guild_war_match_log(addr_log, match_id, scale_id, start_ts, end_ts, factions_json, mvp_json)
    if not addr_log or addr_log <= 0 then
        return false
    end
    local f_esc = sql_escape(type(factions_json) == "string" and factions_json or jencode(factions_json or {}))
    local m_esc = sql_escape(type(mvp_json) == "string" and mvp_json or jencode(mvp_json or {}))
    local cmd = string.format([[
        INSERT IGNORE INTO mlog.guild_war_match_log (match_id, scale_id, start_ts, end_ts, factions_json, mvp_json)
        VALUES (%d, %d, %d, %d, '%s', '%s');
    ]], tonumber(match_id) or 0, tonumber(scale_id) or 1, tonumber(start_ts) or 0, tonumber(end_ts) or 0, f_esc, m_esc)
    return moon.call("lua", addr_log, cmd)
end

function _M.save_guildinfo(addr, guild_id, data)
    assert(data)

    local data_str = sql_escape(jencode(data))
    local _, pbdata = protocol.encodewithname("PBGuildInfoDB", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.c_guild (guildId, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], guild_id, pbvalue, data_str, pbvalue, data_str)
    return moon.call("lua", addr, cmd)
end

function _M.save_guildshop(addr, guild_id, data)
    assert(data)

    local data_str = sql_escape(jencode(data))
    local _, pbdata = protocol.encodewithname("PBGuildShopDB", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.c_guild_shop (guildId, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], guild_id, pbvalue, data_str, pbvalue, data_str)
    return moon.call("lua", addr, cmd)
end

function _M.save_guildbag(addr, guild_id, data)
    assert(data)

    local data_str = sql_escape(jencode(data))
    local _, pbdata = protocol.encodewithname("PBGuildBagDB", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.c_guild_bag (guildId, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], guild_id, pbvalue, data_str, pbvalue, data_str)
    return moon.call("lua", addr, cmd)
end

function _M.save_guildrecord(addr, guild_id, data)
    assert(data)

    local data_str = sql_escape(jencode(data))
    local _, pbdata = protocol.encodewithname("PBGuildRecordDB", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.c_guild_record (guildId, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], guild_id, pbvalue, data_str, pbvalue, data_str)
    return moon.call("lua", addr, cmd)
end

-- 背包相关数据
-- function _M.saveuserbag(addr, uid, data)
--     assert(data)

--     local data_str = jencode(data)
--     --local _, pbdata = protocol.encodewithname("PBGuildRecordDB", data)

--     local cmd = string.format([[
--         INSERT INTO mgame.userbag (uid, data_json)
--         VALUES (%d, '%s')
--         ON DUPLICATE KEY UPDATE data_json = '%s';
--     ]], uid, data_str, data_str)
--     moon.send("lua", addr, cmd)
-- end

function _M.saveuserbags(addr, uid, bags_data, data_version)
    assert(bags_data)

    local str_sql = "INSERT INTO mgame.userbag(uid"
    local str_param1 = ""
    local str_param2 = ""
    local str_param3 = ""
    local had_param = false

    for bagTypeName, bagData in pairs(bags_data) do
        local data_str = jencode(bagData)
        local _, pbdata = protocol.encodewithname("PBBag", bagData)
        if data_str and pbdata then
            local pbvalue = crypt.base64encode(pbdata)
            had_param = true

            str_param1 = str_param1 .. ", " .. bagTypeName .. ", " .. bagTypeName .. "_json"
            str_param2 = str_param2 .. ", '" .. pbvalue .. "', '" .. data_str .. "'"
            if str_param3 ~= "" then
                str_param3 = str_param3 .. ", "
            end
            str_param3 = str_param3 ..
                " " .. bagTypeName .. "='" .. pbvalue .. "', " .. bagTypeName .. "_json='" .. data_str .. "'"
        end
    end
    if not had_param then
        return false
    end

    if data_version and data_version > 0 then
        str_param1 = str_param1 .. ", data_version"
        str_param2 = str_param2 .. ", " .. data_version
        str_param3 = str_param3 .. ", data_version = " .. data_version
    end
    str_sql = str_sql ..
        str_param1 .. ") VALUES (" .. uid .. str_param2 .. ")" .. "ON DUPLICATE KEY UPDATE" .. str_param3 .. ";"
    moon.send("lua", addr, str_sql)
    -- moon.error("saveuserbags str_sql: " .. str_sql)

    -- if data_version and data_version > 0 then
    --     local update_str_sql = string.format([[
    --         UPDATE mgame.userbag SET data_version = %d WHERE uid = %d;
    --     ]], data_version, uid)
    --     moon.send("lua", addr, update_str_sql)
    --     moon.error("saveuserbags update_str_sql: " .. update_str_sql)
    -- end

    return true
end

-- function _M.loaduserbags(addr, uid, bags_id)
--     assert(bags_id)

--     local str_sql = "SELECT uid"
--     local str_param1 = ""
--     local had_param = false
--     for bagTypeName, _ in pairs(bags_id) do
--         if bagTypeName then
--             had_param = true
--             str_param1 = str_param1 .. ", " .. bagTypeName
--         end
--     end
--     if not had_param then
--         return nil
--     end

--     str_sql = str_sql .. str_param1 .. " FROM mgame.userbag WHERE uid=" .. uid
--     local sql_res, err = moon.call("lua", addr, str_sql)
--     if not err and sql_res and #sql_res > 0 then
--         local bag_res = {}
--         for bagTypeName, _ in pairs(bags_id) do
--             if sql_res[1][bagTypeName] then
--                 local pbdata = crypt.base64decode(sql_res[1][bagTypeName])
--                 local _, tmp_data = protocol.decodewithname("PBBag", pbdata)
--                 if tmp_data then
--                     bag_res[bagTypeName] = tmp_data
--                 end
--             end
--         end

--         return bag_res
--     end

--     return nil
-- end
function _M.loaduserbags_readonly(addr, uid, bags_id)
    assert(bags_id)

    local str_sql = "SELECT uid"
    local str_param1 = ""
    local had_param = false
    for bagTypeName, enabled in pairs(bags_id) do
        if bagTypeName and enabled then
            had_param = true
            str_param1 = str_param1 .. ", " .. bagTypeName
        end
    end
    if not had_param then
        return nil
    end

    str_sql = str_sql .. str_param1 .. " FROM mgame.userbag WHERE uid=" .. tonumber(uid)
    local sql_res, err = moon.call("lua", addr, str_sql)
    if not sql_res or sql_res.badresult then
        return nil, sql_res or { code = "NO_RESPONSE" }
    end
    if not err and sql_res and #sql_res > 0 then
        local bag_res = {}
        for bagTypeName, enabled in pairs(bags_id) do
            if bagTypeName and enabled then
                local raw_val = sql_res[1][bagTypeName]
                if raw_val and raw_val ~= "" then
                    local ok_dec, tmp_data = pcall(function()
                        local pbdata = crypt.base64decode(raw_val)
                        local _, decoded = protocol.decodewithname("PBBag", pbdata)
                        return decoded
                    end)
                    if ok_dec and tmp_data then
                        bag_res[bagTypeName] = tmp_data
                    end
                end
            end
        end
        return bag_res
    end

    return nil
end

function _M.loaduserbags(addr, uid, bags_id, data_version)
    assert(bags_id)

    local str_sql = "SELECT uid"
    local str_param1 = ""
    local had_param = false
    for bagTypeName, _ in pairs(bags_id) do
        if bagTypeName then
            had_param = true
            str_param1 = str_param1 .. ", " .. bagTypeName
        end
    end
    if not had_param then
        return nil
    end

    str_sql = str_sql .. str_param1 .. ", data_version " .. " FROM mgame.userbag WHERE uid=" .. uid
    local sql_res, err = moon.call("lua", addr, str_sql)
    if not sql_res or sql_res.badresult then
        return nil, sql_res or { code = "NO_RESPONSE" }
    end
    if not err and sql_res and #sql_res > 0 then
        local bag_res = {}
        if sql_res[1]["data_version"] ~= data_version then
            -- 使用数据修复
            local fix_str_sql = string.format([[
                SELECT cangku_json, consume_json, booty_json, tool_json FROM mgame.userbag WHERE uid=%d;
            ]], uid)
            local fix_sql_res, fix_err = moon.call("lua", addr, fix_str_sql)
            if not fix_sql_res or fix_sql_res.badresult then
                return nil, fix_sql_res or { code = "NO_RESPONSE" }
            end
            if not fix_err and fix_sql_res and #fix_sql_res > 0 then
                local canku_json_tbl = jdecode(fix_sql_res[1]["cangku_json"])
                local consume_json_tbl = jdecode(fix_sql_res[1]["consume_json"])
                local booty_json_tbl = jdecode(fix_sql_res[1]["booty_json"])
                local tool_json_tbl = jdecode(fix_sql_res[1]["tool_json"])

                local new_bagdata = BagDef.newBags()
                new_bagdata[BagDef.BagType.Cangku].bag_item_type = 1
                new_bagdata[BagDef.BagType.Consume].bag_item_type = 2
                new_bagdata[BagDef.BagType.Booty].bag_item_type = 1
                new_bagdata[BagDef.BagType.Tool].bag_item_type = 3
                if canku_json_tbl then
                    new_bagdata[BagDef.BagType.Cangku].capacity = canku_json_tbl.capacity
                    new_bagdata[BagDef.BagType.Cangku].items = canku_json_tbl.items
                    new_bagdata[BagDef.BagType.Cangku].grid_id = 1
                    -- new_bagdata[BagDef.BagType.Cangku].item_lock = canku_json_tbl.item_lock
                    -- new_bagdata[BagDef.BagType.Cangku].uniq_item_lock = canku_json_tbl.uniq_item_lock

                    local warehouse_cfgs = GameCfg.WarehouseExpansion
                    if warehouse_cfgs and table.size(warehouse_cfgs) > 0 then
                        for cfg_id, warehouse_cfg in pairs(warehouse_cfgs) do
                            if warehouse_cfg.warehouse_grids
                                and warehouse_cfg.warehouse_grids > 0
                                and warehouse_cfg.warehouse_grids <= canku_json_tbl.capacity
                                and cfg_id > new_bagdata[BagDef.BagType.Cangku].grid_id then
                                new_bagdata[BagDef.BagType.Cangku].grid_id = cfg_id
                            end
                        end
                    end
                else
                    moon.error("loaduserbags fix failed, canku_json_tbl is nil, uid=", uid)
                    return nil
                end
                if consume_json_tbl then
                    new_bagdata[BagDef.BagType.Consume].capacity = consume_json_tbl.capacity
                    new_bagdata[BagDef.BagType.Consume].items = consume_json_tbl.items
                    new_bagdata[BagDef.BagType.Consume].grid_id = 1
                    -- new_bagdata[BagDef.BagType.Consume].item_lock = consume_json_tbl.item_lock
                    -- new_bagdata[BagDef.BagType.Consume].uniq_item_lock = consume_json_tbl.uniq_item_lock

                    local consume_cfgs = GameCfg.ConsumablesBackpackExpansion
                    if consume_cfgs and table.size(consume_cfgs) > 0 then
                        for cfg_id, consume_cfg in pairs(consume_cfgs) do
                            if consume_cfg.consumables_backpack_grids
                                and consume_cfg.consumables_backpack_grids > 0
                                and consume_cfg.consumables_backpack_grids < consume_json_tbl.capacity
                                and cfg_id > new_bagdata[BagDef.BagType.Consume].grid_id then
                                new_bagdata[BagDef.BagType.Consume].grid_id = cfg_id
                            end
                        end
                    end
                else
                    moon.error("loaduserbags fix failed, consume_json_tbl is nil, uid=", uid)
                    return nil
                end
                if booty_json_tbl then
                    new_bagdata[BagDef.BagType.Booty].capacity = booty_json_tbl.capacity
                    new_bagdata[BagDef.BagType.Booty].items = booty_json_tbl.items
                    new_bagdata[BagDef.BagType.Booty].grid_id = 1
                    -- new_bagdata[BagDef.BagType.Booty].item_lock = booty_json_tbl.item_lock
                    -- new_bagdata[BagDef.BagType.Booty].uniq_item_lock = booty_json_tbl.uniq_item_lock

                    local booty_cfgs = GameCfg.BootyBackpackExpansion
                    if booty_cfgs and table.size(booty_cfgs) > 0 then
                        for cfg_id, booty_cfg in pairs(booty_cfgs) do
                            if booty_cfg.booty_backpack_grids
                                and booty_cfg.booty_backpack_grids > 0
                                and booty_cfg.booty_backpack_grids < booty_json_tbl.capacity
                                and cfg_id > new_bagdata[BagDef.BagType.Booty].grid_id then
                                new_bagdata[BagDef.BagType.Booty].grid_id = cfg_id
                            end
                        end
                    end
                else
                    moon.error("loaduserbags fix failed, booty_json_tbl is nil, uid=", uid)
                    return nil
                end
                if tool_json_tbl then
                    new_bagdata[BagDef.BagType.Tool].capacity = tool_json_tbl.capacity
                    new_bagdata[BagDef.BagType.Tool].items = tool_json_tbl.items
                    new_bagdata[BagDef.BagType.Tool].grid_id = 1
                    -- new_bagdata[BagDef.BagType.Tool].item_lock = tool_json_tbl.item_lock
                    -- new_bagdata[BagDef.BagType.Tool].uniq_item_lock = tool_json_tbl.uniq_item_lock

                    local tool_cfgs = GameCfg.ToolBackpackExpansion
                    if tool_cfgs and table.size(tool_cfgs) > 0 then
                        for cfg_id, tool_cfg in pairs(tool_cfgs) do
                            if tool_cfg.grids
                                and tool_cfg.grids > 0
                                and tool_cfg.grids < tool_json_tbl.capacity
                                and cfg_id > new_bagdata[BagDef.BagType.Tool].grid_id then
                                new_bagdata[BagDef.BagType.Tool].grid_id = cfg_id
                            end
                        end
                    end
                else
                    moon.error("loaduserbags fix failed, tool_json_tbl is nil, uid=", uid)
                    return nil
                end

                _M.saveuserbags(addr, uid, new_bagdata, data_version)

                for bagTypeName, _ in pairs(bags_id) do
                    if new_bagdata[bagTypeName] then
                        bag_res[bagTypeName] = new_bagdata[bagTypeName]
                    end
                end
                moon.info("fix_bag success, uid=", uid)
            end
        else
            for bagTypeName, _ in pairs(bags_id) do
                if sql_res[1][bagTypeName] then
                    local pbdata = crypt.base64decode(sql_res[1][bagTypeName])
                    local _, tmp_data = protocol.decodewithname("PBBag", pbdata)
                    if tmp_data then
                        bag_res[bagTypeName] = tmp_data
                    end
                end
            end
        end

        return bag_res
    end

    return nil
end

function _M.loaduserroles(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.roles WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserRoleDatas", pbdata)
        return tmp_data
    end
    print("loaduserroles failed", uid, err)
    return nil
end

function _M.saveuserroles(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBUserRoleDatas", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.roles (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.loaduserghosts(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.ghosts WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserGhostDatas", pbdata)
        return tmp_data
    end
    print("loaduserghosts failed", uid, err)
    return nil
end

function _M.saveuserghosts(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBUserGhostDatas", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.ghosts (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

-- 周天轮转(门票流转)活动数据(服务器私有结构 WeekRotationPlayerData, 走json列存取, 不涉及PB消息)
function _M.loadweekrotation(addr, uid)
    local cmd = string.format([[
        SELECT json FROM mgame.weekrotations WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 and res[1].json and res[1].json ~= "" then
        local ok, data = pcall(jdecode, res[1].json)
        if ok then
            return data
        end
        moon.error("loadweekrotation jdecode failed, uid = ", uid)
        return nil
    end
    return nil
end

function _M.saveweekrotation(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local cmd = string.format([[
        INSERT INTO mgame.weekrotations (uid, value, json)
        VALUES (%d, '', '%s')
        ON DUPLICATE KEY UPDATE json = '%s';
    ]], uid, data_str, data_str)

    return moon.send("lua", addr, cmd)
end

-- 天选宝箱活动数据(服务器私有结构 ChosenTreasureChestPlayerData, 走json列存取, 不涉及PB消息)
function _M.loadchosentreasurechest(addr, uid)
    local cmd = string.format([[
        SELECT json FROM mgame.chosentreasurechests WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 and res[1].json and res[1].json ~= "" then
        local ok, data = pcall(jdecode, res[1].json)
        if ok then
            return data
        end
        moon.error("loadchosentreasurechest jdecode failed, uid = ", uid)
        return nil
    end
    return nil
end

function _M.savechosentreasurechest(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local cmd = string.format([[
        INSERT INTO mgame.chosentreasurechests (uid, value, json)
        VALUES (%d, '', '%s')
        ON DUPLICATE KEY UPDATE json = '%s';
    ]], uid, data_str, data_str)

    return moon.send("lua", addr, cmd)
end

-- function _M.loaduseritemimage(addr, uid)
--     local cmd = string.format([[
--         SELECT value, json FROM mgame.itemimages WHERE uid = %d;
--     ]], uid)
--     local res, err = moon.call("lua", addr, cmd)
--     if res and #res > 0 then
--         -- local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
--         local pbdata = crypt.base64decode(res[1].value)
--         local _, tmp_data = protocol.decodewithname("PBUserImage", pbdata)
--         return tmp_data
--     end
--     print("loaduseritemimage failed", uid, err)
--     return nil
-- end

-- function _M.saveuseritemimage(addr, uid, data)
--     assert(data)

--     local data_str = jencode(data)
--     local _, pbdata = protocol.encodewithname("PBUserImage", data)
--     local pbvalue = crypt.base64encode(pbdata)
--     local cmd = string.format([[
--         INSERT INTO mgame.itemimages (uid, value, json)
--         VALUES (%d, '%s', '%s')
--         ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
--     ]], uid, pbvalue, data_str, pbvalue, data_str)

--     return moon.send("lua", addr, cmd)
-- end

function _M.loaduseritemimage(addr, uid)
    local cmd = string.format([[
        SELECT item_value, magic_item_value, human_diagrams_value, ghost_diagrams_value, skin_value,
        space_ring_value, item_wear_skin_value, composite_formula_value, ghost_relic_value FROM mgame.itemimages_copy1
        WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local user_image_data = ItemDef.newUserImage()
        local ok_1, data_1 = protocol.decodewithname("PBCommonImageGroup", crypt.base64decode(res[1].item_value))
        if ok_1 then
            user_image_data.item_image = data_1.common_image
        else
            print("loaduseritemimage item_value failed", uid, err)
            return nil
        end
        local ok_2, data_2 = protocol.decodewithname("PBCommonImageGroup", crypt.base64decode(res[1].magic_item_value))
        if ok_2 then
            user_image_data.magic_item_image = data_2.common_image
        else
            print("loaduseritemimage magic_item_value failed", uid, err)
            return nil
        end
        local ok_3, data_3 = protocol.decodewithname("PBCommonImageGroup",
            crypt.base64decode(res[1].human_diagrams_value))
        if ok_3 then
            user_image_data.human_diagrams_image = data_3.common_image
        else
            print("loaduseritemimage human_diagrams_value failed", uid, err)
            return nil
        end
        local ok_4, data_4 = protocol.decodewithname("PBCommonImageGroup",
            crypt.base64decode(res[1].ghost_diagrams_value))
        if ok_4 then
            user_image_data.ghost_diagrams_image = data_4.common_image
        else
            print("loaduseritemimage ghost_diagrams_value failed", uid, err)
            return nil
        end
        local ok_5, data_5 = protocol.decodewithname("PBSkinImageGroup", crypt.base64decode(res[1].skin_value))
        if ok_5 then
            user_image_data.skin_image = data_5.skin_image
        else
            print("loaduseritemimage skin_value failed", uid, err)
            return nil
        end
        local ok_6, data_6 = protocol.decodewithname("PBCommonImageGroup", crypt.base64decode(res[1].space_ring_value))
        if ok_6 then
            user_image_data.space_ring_image = data_6.common_image
        else
            print("loaduseritemimage space_ring_value failed", uid, err)
            return nil
        end
        local ok_7, data_7 = protocol.decodewithname("PBItemWearGroup", crypt.base64decode(res[1].item_wear_skin_value))
        if ok_7 then
            user_image_data.item_wear_skin = data_7.item_wear_skin
        else
            print("loaduseritemimage item_wear_skin_value failed", uid, err)
            return nil
        end
        local ok_8, data_8 = protocol.decodewithname("PBFormulaGroup", crypt.base64decode(res[1].composite_formula_value))
        if ok_8 then
            user_image_data.composite_formula = data_8.formula_group
        else
            print("loaduseritemimage composite_formula_value failed", uid, err)
            return nil
        end
        if res[1].ghost_relic_value and res[1].ghost_relic_value ~= "" then
            local ok_9, data_9 = protocol.decodewithname("PBCommonImageGroup", crypt.base64decode(res[1].ghost_relic_value))
            if ok_9 and data_9 then
                user_image_data.ghost_relic_image = data_9.common_image or {}
            else
                moon.warn("loaduseritemimage ghost_relic_value decode fallback empty", uid)
                user_image_data.ghost_relic_image = {}
            end
        else
            user_image_data.ghost_relic_image = {}
        end

        return user_image_data
    end
    if not err and res and #res == 0 then
        return nil, nil, true
    end
    print("loaduseritemimage failed", uid, err)
    return nil
end

function _M.saveuseritemimage(addr, uid, data, change_fields)
    assert(data)

    if change_fields.all then
        local data_1 = ItemDef.newCommonImageGroup()
        data_1.common_image = data.item_image or {}
        local data_str_1 = jencode(data_1)
        local _, pbdata_1 = protocol.encodewithname("PBCommonImageGroup", data_1)
        local pbvalue_1 = crypt.base64encode(pbdata_1)
        local data_2 = ItemDef.newCommonImageGroup()
        data_2.common_image = data.magic_item_image or {}
        local data_str_2 = jencode(data_2)
        local _, pbdata_2 = protocol.encodewithname("PBCommonImageGroup", data_2)
        local pbvalue_2 = crypt.base64encode(pbdata_2)
        local data_3 = ItemDef.newCommonImageGroup()
        data_3.common_image = data.human_diagrams_image or {}
        local data_str_3 = jencode(data_3)
        local _, pbdata_3 = protocol.encodewithname("PBCommonImageGroup", data_3)
        local pbvalue_3 = crypt.base64encode(pbdata_3)
        local data_4 = ItemDef.newCommonImageGroup()
        data_4.common_image = data.ghost_diagrams_image or {}
        local data_str_4 = jencode(data_4)
        local _, pbdata_4 = protocol.encodewithname("PBCommonImageGroup", data_4)
        local pbvalue_4 = crypt.base64encode(pbdata_4)
        local data_5 = ItemDef.newSkinImageGroup()
        data_5.skin_image = data.skin_image or {}
        local data_str_5 = jencode(data_5)
        local _, pbdata_5 = protocol.encodewithname("PBSkinImageGroup", data_5)
        local pbvalue_5 = crypt.base64encode(pbdata_5)
        local data_6 = ItemDef.newCommonImageGroup()
        data_6.common_image = data.space_ring_image or {}
        local data_str_6 = jencode(data_6)
        local _, pbdata_6 = protocol.encodewithname("PBCommonImageGroup", data_6)
        local pbvalue_6 = crypt.base64encode(pbdata_6)
        local data_7 = ItemDef.newItemWearGroup()
        data_7.item_wear_skin = data.item_wear_skin or {}
        local data_str_7 = jencode(data_7)
        local _, pbdata_7 = protocol.encodewithname("PBItemWearGroup", data_7)
        local pbvalue_7 = crypt.base64encode(pbdata_7)
        local data_8 = ItemDef.newFormulaGroup()
        data_8.formula_group = data.composite_formula or {}
        local data_str_8 = jencode(data_8)
        local _, pbdata_8 = protocol.encodewithname("PBFormulaGroup", data_8)
        local pbvalue_8 = crypt.base64encode(pbdata_8)
        local data_9 = ItemDef.newCommonImageGroup()
        data_9.common_image = data.ghost_relic_image or {}
        local data_str_9 = jencode(data_9)
        local _, pbdata_9 = protocol.encodewithname("PBCommonImageGroup", data_9)
        local pbvalue_9 = crypt.base64encode(pbdata_9)

        local cmd = string.format([[
        INSERT INTO mgame.itemimages_copy1 (uid, item_value, item_json, magic_item_value, magic_item_json,
        human_diagrams_value, human_diagrams_json, ghost_diagrams_value, ghost_diagrams_json, skin_value,
        skin_json, space_ring_value, space_ring_json, item_wear_skin_value, item_wear_skin_json,
        composite_formula_value, composite_formula_json, ghost_relic_value, ghost_relic_json)
        VALUES (%d, '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s')
        ON DUPLICATE KEY UPDATE item_value = '%s', item_json = '%s', magic_item_value = '%s',
        magic_item_json = '%s', human_diagrams_value = '%s', human_diagrams_json = '%s',
        ghost_diagrams_value = '%s', ghost_diagrams_json = '%s', skin_value = '%s', skin_json = '%s',
        space_ring_value = '%s', space_ring_json = '%s', item_wear_skin_value = '%s', item_wear_skin_json = '%s',
        composite_formula_value = '%s', composite_formula_json = '%s',
        ghost_relic_value = '%s', ghost_relic_json = '%s';
        ]], uid, pbvalue_1, data_str_1, pbvalue_2, data_str_2, pbvalue_3, data_str_3, pbvalue_4, data_str_4,
            pbvalue_5, data_str_5, pbvalue_6, data_str_6, pbvalue_7, data_str_7, pbvalue_8, data_str_8, pbvalue_9, data_str_9,
            pbvalue_1, data_str_1, pbvalue_2, data_str_2, pbvalue_3, data_str_3, pbvalue_4, data_str_4,
            pbvalue_5, data_str_5, pbvalue_6, data_str_6, pbvalue_7, data_str_7, pbvalue_8, data_str_8, pbvalue_9, data_str_9)

        return moon.send("lua", addr, cmd)
    else
        local update_fields = {}
        if change_fields.item_image then
            if not data.item_image then
                moon.error("saveuseritemimage item_image is nil")
                return
            end
            local data_1 = ItemDef.newCommonImageGroup()
            data_1.common_image = data.item_image
            local data_str_1 = jencode(data_1)
            local _, pbdata_1 = protocol.encodewithname("PBCommonImageGroup", data_1)
            local pbvalue_1 = crypt.base64encode(pbdata_1)
            table.insert(update_fields, string.format("item_value = '%s'", pbvalue_1))
            table.insert(update_fields, string.format("item_json = '%s'", data_str_1))
        end
        if change_fields.magic_item_image then
            if not data.magic_item_image then
                moon.error("saveuseritemimage magic_item_image is nil")
                return
            end
            local data_2 = ItemDef.newCommonImageGroup()
            data_2.common_image = data.magic_item_image
            local data_str_2 = jencode(data_2)
            local _, pbdata_2 = protocol.encodewithname("PBCommonImageGroup", data_2)
            local pbvalue_2 = crypt.base64encode(pbdata_2)
            table.insert(update_fields, string.format("magic_item_value = '%s'", pbvalue_2))
            table.insert(update_fields, string.format("magic_item_json = '%s'", data_str_2))
        end
        if change_fields.human_diagrams_image then
            if not data.human_diagrams_image then
                moon.error("saveuseritemimage human_diagrams_image is nil")
                return
            end
            local data_3 = ItemDef.newCommonImageGroup()
            data_3.common_image = data.human_diagrams_image
            local data_str_3 = jencode(data_3)
            local _, pbdata_3 = protocol.encodewithname("PBCommonImageGroup", data_3)
            local pbvalue_3 = crypt.base64encode(pbdata_3)
            table.insert(update_fields, string.format("human_diagrams_value = '%s'", pbvalue_3))
            table.insert(update_fields, string.format("human_diagrams_json = '%s'", data_str_3))
        end
        if change_fields.ghost_diagrams_image then
            if not data.ghost_diagrams_image then
                moon.error("saveuseritemimage ghost_diagrams_image is nil")
                return
            end
            local data_4 = ItemDef.newCommonImageGroup()
            data_4.common_image = data.ghost_diagrams_image
            local data_str_4 = jencode(data_4)
            local _, pbdata_4 = protocol.encodewithname("PBCommonImageGroup", data_4)
            local pbvalue_4 = crypt.base64encode(pbdata_4)
            table.insert(update_fields, string.format("ghost_diagrams_value = '%s'", pbvalue_4))
            table.insert(update_fields, string.format("ghost_diagrams_json = '%s'", data_str_4))
        end
        if change_fields.skin_image then
            if not data.skin_image then
                moon.error("saveuseritemimage skin_image is nil")
                return
            end
            local data_5 = ItemDef.newSkinImageGroup()
            data_5.skin_image = data.skin_image
            local data_str_5 = jencode(data_5)
            local _, pbdata_5 = protocol.encodewithname("PBSkinImageGroup", data_5)
            local pbvalue_5 = crypt.base64encode(pbdata_5)
            table.insert(update_fields, string.format("skin_value = '%s'", pbvalue_5))
            table.insert(update_fields, string.format("skin_json = '%s'", data_str_5))
        end
        if change_fields.space_ring_image then
            if not data.space_ring_image then
                moon.error("saveuseritemimage space_ring_image is nil")
                return
            end
            local data_6 = ItemDef.newCommonImageGroup()
            data_6.common_image = data.space_ring_image
            local data_str_6 = jencode(data_6)
            local _, pbdata_6 = protocol.encodewithname("PBCommonImageGroup", data_6)
            local pbvalue_6 = crypt.base64encode(pbdata_6)
            table.insert(update_fields, string.format("space_ring_value = '%s'", pbvalue_6))
            table.insert(update_fields, string.format("space_ring_json = '%s'", data_str_6))
        end
        if change_fields.item_wear_skin then
            if not data.item_wear_skin then
                moon.error("saveuseritemimage item_wear_skin is nil")
                return
            end
            local data_7 = ItemDef.newItemWearGroup()
            data_7.item_wear_skin = data.item_wear_skin
            local data_str_7 = jencode(data_7)
            local _, pbdata_7 = protocol.encodewithname("PBItemWearGroup", data_7)
            local pbvalue_7 = crypt.base64encode(pbdata_7)
            table.insert(update_fields, string.format("item_wear_skin_value = '%s'", pbvalue_7))
            table.insert(update_fields, string.format("item_wear_skin_json = '%s'", data_str_7))
        end
        if change_fields.composite_formula then
            if not data.composite_formula then
                moon.error("saveuseritemimage composite_formula is nil")
                return
            end
            local data_8 = ItemDef.newFormulaGroup()
            data_8.formula_group = data.composite_formula
            local data_str_8 = jencode(data_8)
            local _, pbdata_8 = protocol.encodewithname("PBFormulaGroup", data_8)
            local pbvalue_8 = crypt.base64encode(pbdata_8)
            table.insert(update_fields, string.format("composite_formula_value = '%s'", pbvalue_8))
            table.insert(update_fields, string.format("composite_formula_json = '%s'", data_str_8))
        end
        if change_fields.ghost_relic_image then
            local data_9 = ItemDef.newCommonImageGroup()
            data_9.common_image = data.ghost_relic_image or {}
            local data_str_9 = jencode(data_9)
            local _, pbdata_9 = protocol.encodewithname("PBCommonImageGroup", data_9)
            local pbvalue_9 = crypt.base64encode(pbdata_9)
            table.insert(update_fields, string.format("ghost_relic_value = '%s'", pbvalue_9))
            table.insert(update_fields, string.format("ghost_relic_json = '%s'", data_str_9))
        end

        if table.size(update_fields) == 0 then
            moon.error("saveuseritemimage update_fields is empty")
            return
        end

        local cmd = string.format([[
        UPDATE mgame.itemimages_copy1 SET %s WHERE uid = %d;
        ]], table.concat(update_fields, ", "), uid)

        return moon.send("lua", addr, cmd)
    end
end

function _M.loadusercoins(addr, uid)
    local cmd = string.format([[
        SELECT value, json, data_version FROM mgame.coins WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserCoins", pbdata)
        local lingshi_coin_id = 2
        if res[1].data_version ~= 1 then
            if tmp_data.coins[lingshi_coin_id] then
                tmp_data.coins[lingshi_coin_id].coin_count = 0
            end
            _M.saveusercoins(addr, uid, tmp_data)
        end
        return tmp_data
    end
    print("loadusercoins failed", uid, err)

    return nil
end

function _M.saveusercoins(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBUserCoins", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.coins (uid, value, json, data_version)
        VALUES (%d, '%s', '%s', %d)
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s', data_version = %d;
    ]], uid, pbvalue, data_str, 1, pbvalue, data_str, 1)

    moon.send("lua", addr, cmd)

    return true
end

-- 记录背包道具变更日志
function _M.ItemChangeLog(addr, uid, config_id, old_num, new_num, mod_uniqid, del_uniqids, add_uniqids,
                          old_item_data, new_item_data, relation_roleid, relation_ghostid, relation_ghost_uniqid,
                          relation_imageid, change_type, change_reason, log_ts)
    local del_uniqids_str = jencode(del_uniqids) or ""
    local add_uniqids_str = jencode(add_uniqids) or ""
    local old_item_data_str = jencode(old_item_data) or ""
    local new_item_data_str = jencode(new_item_data) or ""
    local cmd = string.format([[
        INSERT INTO mlog.bag_change_log (uid, config_id, old_num, new_num, mod_uniqid, del_uniqids,
     add_uniqids, old_item_data, new_item_data, relation_roleid, relation_ghostid, relation_ghost_uniqid, relation_imageid, change_type, change_reason, log_ts)
        VALUES (%d, %d, %d, %d, %d, '%s', '%s', '%s', '%s', %d, %d, %d, %d, %d, %d, %d);
    ]], uid, config_id, old_num, new_num, mod_uniqid, del_uniqids_str, add_uniqids_str, old_item_data_str,
        new_item_data_str, relation_roleid, relation_ghostid, relation_ghost_uniqid, relation_imageid, change_type,
        change_reason, log_ts)
    moon.send("lua", addr, cmd)
end

-- 批量:每 chunk 合并为 1 条多 VALUES INSERT,大幅降低连接占用
-- item 字段顺序:uid, config_id, old_num, new_num, mod_uniqid, del_uniqids, add_uniqids,
--              old_item_data, new_item_data, relation_roleid, relation_ghostid,
--              relation_ghost_uniqid, relation_imageid, change_type, change_reason, log_ts
local LOG_BATCH_SIZE = 30 -- item_data JSON 较大,30 条 ≈ 60-150KB,远低于 max_allowed_packet 64MB
function _M.ItemChangeLogList(addr, items)
    if not items or #items == 0 then return end
    local total = #items
    local offset = 1
    while offset <= total do
        local chunk_end = math.min(offset + LOG_BATCH_SIZE - 1, total)
        local values_parts = {}
        for i = offset, chunk_end do
            local ld = items[i]
            local del_uniqids_str = jencode(ld.del_uniqids) or ""
            local add_uniqids_str = jencode(ld.add_uniqids) or ""
            local old_item_data_str = jencode(ld.old_item_data) or ""
            local new_item_data_str = jencode(ld.new_item_data) or ""
            table.insert(values_parts, string.format(
                "(%d, %d, %d, %d, %d, '%s', '%s', '%s', '%s', %d, %d, %d, %d, %d, %d, %d)",
                ld.uid, ld.config_id, ld.old_num, ld.new_num, ld.mod_uniqid,
                del_uniqids_str, add_uniqids_str, old_item_data_str, new_item_data_str,
                ld.relation_roleid, ld.relation_ghostid, ld.relation_ghost_uniqid,
                ld.relation_imageid, ld.change_type, ld.change_reason, ld.log_ts))
        end
        local cmd = string.format([[
            INSERT INTO mlog.bag_change_log (uid, config_id, old_num, new_num, mod_uniqid, del_uniqids,
         add_uniqids, old_item_data, new_item_data, relation_roleid, relation_ghostid, relation_ghost_uniqid, relation_imageid, change_type, change_reason, log_ts)
            VALUES %s;
        ]], table.concat(values_parts, ","))
        moon.send("lua", addr, cmd)
        offset = chunk_end + 1
    end
end

-- 记录角色变更日志
function _M.RoleChangeLog(addr, uid, config_id, star_level, exp, role_data, reason, log_ts)
    local role_data_str = jencode(role_data) or ""
    local cmd = string.format([[
        INSERT INTO mlog.role_change_log (uid, config_id, star_level, exp, role_data, reason, log_ts)
        VALUES (%d, %d, %d, %d, '%s', '%s', %d);
    ]], uid, config_id, star_level, exp, role_data_str, reason, log_ts)
    moon.send("lua", addr, cmd)
end

-- 批量:每 chunk 合并为 1 条多 VALUES INSERT
-- item 字段顺序:uid, config_id, star_level, exp, role_data, reason, log_ts
function _M.RoleChangeLogList(addr, roles)
    if not roles or #roles == 0 then return end
    local total = #roles
    local offset = 1
    while offset <= total do
        local chunk_end = math.min(offset + LOG_BATCH_SIZE - 1, total)
        local values_parts = {}
        for i = offset, chunk_end do
            local ld = roles[i]
            local role_data_str = jencode(ld.role_data) or ""
            -- reason 是字符串(原版也未做转义),保持与单条版本一致
            local reason_str = tostring(ld.reason or "")
            table.insert(values_parts, string.format(
                "(%d, %d, %d, %d, '%s', '%s', %d)",
                ld.uid, ld.config_id, ld.star_level, ld.exp,
                role_data_str, reason_str, ld.log_ts))
        end
        local cmd = string.format([[
            INSERT INTO mlog.role_change_log (uid, config_id, star_level, exp, role_data, reason, log_ts)
            VALUES %s;
        ]], table.concat(values_parts, ","))
        moon.send("lua", addr, cmd)
        offset = chunk_end + 1
    end
end

function _M.loadfriends(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.friends WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserFriendDatas", pbdata)
        return tmp_data
    end
    print("loadfriends failed", uid, err)
    return nil
end

function _M.savefriends(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local datavalue = crypt.base64encode(data_str)
    local _, pbdata = protocol.encodewithname("PBUserFriendDatas", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.friends (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, datavalue, pbvalue, datavalue)

    return moon.send("lua", addr, cmd)
end

-- 好友离线数据前缀常量
local FRIEND_RELATION = "friend_relation"

function _M.RedisGetFriendRelation(addr_db_redis, uids)
    local res, err = redis_call(addr_db_redis, "HMGET", FRIEND_RELATION, table.unpack(uids))
    if err then
        error("RedisGetFriendRelation failed:" .. tostring(err))
        return {}
    end
    local user_relations = {}
    if res and #res > 0 then
        moon.warn(string.format("RedisGetFriendRelation res = %s", json.pretty_encode(res)))
        for i = 1, #res do
            user_relations[uids[i]] = json.decode(res[i] or "null")
        end
    end

    return user_relations
end

function _M.RedisSetFriendRelation(addr_db_redis, user_relations)
    local tmp = {}
    for uid, relations in pairs(user_relations) do
        table.insert(tmp, uid)
        table.insert(tmp, json.encode(relations))
    end
    redis_send(addr_db_redis, "HSET", FRIEND_RELATION, table.unpack(tmp))
end

function _M.loadmails(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.mails WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserMailBox", pbdata)
        return tmp_data
    end
    print("loadmails failed", uid, err)
    return nil
end

function _M.savemails(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local datavalue = crypt.base64encode(data_str)
    local _, pbdata = protocol.encodewithname("PBUserMailBox", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.mails (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, datavalue, pbvalue, datavalue)

    return moon.send("lua", addr, cmd)
end

function _M.select_mailids(addr, uid, last_system_mail_id, now_ts)
    local cmd = string.format([[
        SELECT mail_id FROM mgame.system_mail WHERE mail_id > %d AND end_ts > %d AND valid = 1 AND (all_user = 1 OR JSON_CONTAINS(recv_uids, '%d'));
    ]], last_system_mail_id, now_ts, uid)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("select_mailids err = %s", json.pretty_encode(err)))
        return nil
    else
        if res then
            local mail_ids = {}
            for _, row in pairs(res) do
                mail_ids[row.mail_id] = 1
            end
            return mail_ids
        end
    end
    print("select_mailids failed", uid, err)
    return nil
end

function _M.select_cover_new_mailids(addr, uid, last_system_mail_id, now_ts)
    local cmd = string.format([[
        SELECT mail_id FROM mgame.system_mail WHERE mail_id <= %d AND end_ts > %d AND valid = 1 AND all_user = 1 AND cover_new = 1;
    ]], last_system_mail_id, now_ts)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("select_cover_new_mailids err = %s", json.pretty_encode(err)))
        return nil
    else
        if res then
            local mail_ids = {}
            for _, row in pairs(res) do
                mail_ids[row.mail_id] = 1
            end
            return mail_ids
        end
    end
    print("select_cover_new_mailids failed", uid, err)
    return nil
end

function _M.select_expire_mailids(addr, uid, now_ts)
    local cmd = string.format([[
        SELECT mail_id FROM mgame.system_mail WHERE end_ts > %d AND valid = 0 AND (all_user = 1 OR JSON_CONTAINS(recv_uids, CAST(%d AS JSON), '$'));
    ]], now_ts, uid)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("select_expire_mailids err = %s", json.pretty_encode(err)))
        return nil
    else
        if res then
            local mail_ids = {}
            for _, row in pairs(res) do
                mail_ids[row.mail_id] = 1
            end
            return mail_ids
        end
    end
    print("select_expire_mailids failed", uid, err)
    return nil
end

function _M.add_system_mail(addr, mail_info, all_user, recv_uids, cover_new)
    local items_str = jencode(mail_info.items_simple)
    local item_datas_str = jencode(mail_info.item_datas)
    local coins_str = jencode(mail_info.coins)
    local uids_str = json.encode(recv_uids)
    local _, pbdata = protocol.encodewithname("PBMailData", mail_info)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.system_mail (mail_type, beg_ts, end_ts, mail_title_id, mail_title, mail_icon_id, mail_content_id, mail_content, sign, items_simple, item_datas, coins, mail_data, all_user, recv_uids, valid, cover_new)
        VALUES (%d, %d, %d, %d, '%s', %d, %d, '%s', '%s', '%s', '%s', '%s', '%s', %d, '%s', %d, %d);
    ]], mail_info.simple_data.mail_type, mail_info.simple_data.beg_ts, mail_info.simple_data.end_ts,
        mail_info.simple_data.mail_title_id, mail_info.simple_data.mail_title, mail_info.mail_icon_id,
        mail_info.mail_content_id, mail_info.mail_content, mail_info.sign, items_str, item_datas_str,
        coins_str, pbvalue, all_user, uids_str, 1, cover_new)
    moon.info("add_system_mail cmd: ", cmd)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("add_system_mail err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            moon.debug(string.format("add_system_mail res = %s", json.pretty_encode(res)))
            return res.insert_id
        end
    end

    return 0
end

function _M.invalid_system_mail(addr, mail_id)
    local cmd = string.format([[
        UPDATE mgame.system_mail SET valid = 0 WHERE mail_id = %d;
    ]], mail_id)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("invalid_system_mail err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            moon.debug(string.format("invalid_system_mail res = %s", json.pretty_encode(res)))
            return res.affected_rows
        end
    end

    return 0
end

function _M.get_last_system_mail_id(addr)
    local cmd = string.format([[
        SELECT mail_id FROM mgame.system_mail ORDER BY mail_id DESC LIMIT 1;
    ]])
    local res, err = moon.call("lua", addr, cmd)
    if res and res[1] then
        return tonumber(res[1].mail_id) or 0
    end
    return 0
end

-- 系统邮件数据前缀常量
local SYSTEM_MAIL_INFO = "system_mail_info"

function _M.RedisGetSystemMailsInfo(addr_db_redis, mail_ids)
    local res, err = redis_call(addr_db_redis, "HMGET", SYSTEM_MAIL_INFO, table.unpack(mail_ids))
    if err then
        error("RedisGetSystemMailsInfo failed:" .. tostring(err))
        return {}
    end
    local mails_info = {}
    if res and #res > 0 then
        moon.warn(string.format("RedisGetSystemMailsInfo res = %s", json.pretty_encode(res)))
        for i = 1, #res do
            mails_info[mail_ids[i]] = json.decode(res[i] or "null")
        end
    end

    return mails_info
end

function _M.RedisSetSystemMailsInfo(addr_db_redis, mail_info)
    local tmp = {}
    table.insert(tmp, mail_info.simple_data.mail_id)
    table.insert(tmp, json.encode(mail_info))
    redis_send(addr_db_redis, "HSET", SYSTEM_MAIL_INFO, table.unpack(tmp))
end

function _M.RedisDelSystemMailsInfo(addr_db_redis, mail_id)
    redis_send(addr_db_redis, "HDEL", SYSTEM_MAIL_INFO, mail_id)
end

function _M.loadtradeinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.trades WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBSelfTradeInfo", pbdata)
        return tmp_data
    end
    print("loadtradeinfo failed", uid, err)
    return nil
end

function _M.savetradeinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBSelfTradeInfo", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.trades (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.getmaxtradeid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(trade_id) as max_trade_id FROM mgame.trade_product;")
    if err then
        error("getmaxtradeid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_trade_id) or 0
    end
    return 0
end

function _M.addtradeproduct(addr, product_data, condition1, condition2, condition3, condition4, condition5)
    -- local item_data_str = jencode(product_data.item_data)
    -- local _, pbdata = protocol.encodewithname("PBItemData", product_data.item_data)
    -- local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.trade_product (trade_id, config_id, total_num, seller_uid, beg_ts, end_ts,
        single_price, sale_num, now_num, condition1, condition2,
        condition3, condition4, condition5, state)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d);
    ]], product_data.trade_id, product_data.config_id, product_data.total_num,
        product_data.seller_uid, product_data.beg_ts, product_data.end_ts,
        product_data.trade_data.single_price, product_data.trade_data.sale_num,
        product_data.trade_data.now_num, condition1, condition2, condition3, condition4, condition5, product_data.state)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("addtradeproduct err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            return res.affected_rows or 0
        end
    end
    return 0
end

function _M.gettradeproductwithnum(addr, start_trade_id, state, num)
    local cmd = string.format([[
        SELECT trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state FROM mgame.trade_product WHERE trade_id > %d AND state = %d ORDER BY trade_id LIMIT %d;
    ]], start_trade_id, state, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettradeproductwithnum err = %s", json.pretty_encode(err)))
        return nil
    end

    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local trade_product = TradeDef.newTradeProductBaseData()
            trade_product.trade_id = res[i].trade_id
            trade_product.config_id = res[i].config_id
            trade_product.total_num = res[i].total_num
            trade_product.seller_uid = res[i].seller_uid
            trade_product.beg_ts = res[i].beg_ts
            trade_product.end_ts = res[i].end_ts
            trade_product.state = res[i].state
            trade_product.trade_data.single_price = res[i].single_price
            trade_product.trade_data.sale_num = res[i].sale_num
            trade_product.trade_data.now_num = res[i].now_num

            table.insert(ret, trade_product)
        end
        return ret
    end
    moon.error("gettradeproductwithnum failed", start_trade_id, num, err)
    return nil
end

function _M.gettradeproductwithids(addr, trade_ids)
    local where_str = ""
    if #trade_ids == 1 then
        where_str = "trade_id = " .. trade_ids[1] .. " AND state=" .. TradeDef.StateType.ON_SALE
    else
        where_str = "trade_id IN ("
        for i = 1, #trade_ids do
            where_str = where_str .. trade_ids[i]
            if i < #trade_ids then
                where_str = where_str .. ","
            end
        end
        where_str = where_str .. ") AND state=" .. TradeDef.StateType.ON_SALE
    end

    local cmd = string.format([[
        SELECT trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state FROM mgame.trade_product WHERE %s;
    ]], where_str)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettradeproductwithids err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.gettradeproductwithids", "req_count", #trade_ids,
            "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local trade_product = TradeDef.newTradeProductBaseData()
            trade_product.trade_id = res[i].trade_id
            trade_product.config_id = res[i].config_id
            trade_product.total_num = res[i].total_num
            trade_product.seller_uid = res[i].seller_uid
            trade_product.beg_ts = res[i].beg_ts
            trade_product.end_ts = res[i].end_ts
            trade_product.state = res[i].state
            trade_product.trade_data.single_price = res[i].single_price
            trade_product.trade_data.sale_num = res[i].sale_num
            trade_product.trade_data.now_num = res[i].now_num

            table.insert(ret, trade_product)
        end
        return ret
    end
    return {}
end

function _M.gettradeproduct(addr, where_data, num)
    local where_str = ""
    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "trade_id" or field == "config_id" or field == "seller_uid"
                or field == "beg_ts" or field == "end_ts" or field == "single_price"
                or field == "sale_num" or field == "now_num" or field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("gettradeproduct: unknown field '%s', skipping", field)
                return false
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. table.concat(where_fields, " AND ")
    end

    local cmd = string.format([[
        SELECT trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state FROM mgame.trade_product WHERE %s LIMIT %d;
    ]], where_str, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettradeproduct err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local trade_product = TradeDef.newTradeProductBaseData()
            trade_product.trade_id = res[i].trade_id
            trade_product.config_id = res[i].config_id
            trade_product.total_num = res[i].total_num
            trade_product.seller_uid = res[i].seller_uid
            trade_product.beg_ts = res[i].beg_ts
            trade_product.end_ts = res[i].end_ts
            trade_product.state = res[i].state
            trade_product.trade_data.single_price = res[i].single_price
            trade_product.trade_data.sale_num = res[i].sale_num
            trade_product.trade_data.now_num = res[i].now_num

            table.insert(ret, trade_product)
        end
        return ret
    end
    -- moon.error("gettradeproduct failed", where_str, err)
    return nil
end

function _M.updatetradeproductwithids(addr, trade_ids, where_data, update_data)
    if not update_data or type(update_data) ~= "table" then
        moon.error("updatetradeproductwithids: update_data should be a table")
        return false
    end

    local where_str = "trade_id IN ("
    for i = 1, #trade_ids do
        where_str = where_str .. trade_ids[i]
        if i < #trade_ids then
            where_str = where_str .. ","
        end
    end
    where_str = where_str .. ") "

    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("updatetradeproductwithids: unknown field '%s', skipping", field)
                return false
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. " AND " .. table.concat(where_fields, " AND ")
    end

    local update_fields = {}
    for field, value in pairs(update_data) do
        if field == "beg_ts" or field == "end_ts" or field == "single_price" or field == "sale_num"
            or field == "now_num" or field == "state" or field == "condition1" or field == "condition2"
            or field == "condition3" or field == "condition4" or field == "condition5" then
            -- 数值型字段
            table.insert(update_fields, string.format("%s = %d", field, value))
        else
            -- 对于未知字段，可以选择忽略或报错
            moon.error("updatetradeproductwithids: unknown field '%s', skipping", field)
        end
    end
    if #update_fields == 0 then
        moon.error("updatetradeproductwithids: no valid fields to update")
        return false
    end

    local cmd = string.format([[
        UPDATE mgame.trade_product SET %s WHERE %s;
    ]], table.concat(update_fields, ", "), where_str)

    return moon.send("lua", addr, cmd)
end

function _M.updatetradeproduct(addr, trade_id, where_data, update_data, need_ret)
    if not update_data or type(update_data) ~= "table" then
        moon.error("updatetradeproduct: update_data should be a table")
        return 0
    end

    local where_str = string.format("trade_id = %d", trade_id)

    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("updatetradeproduct: unknown field '%s', skipping", field)
                return 0
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. " AND " .. table.concat(where_fields, " AND ")
    end

    local update_fields = {}
    for field, value in pairs(update_data) do
        if field == "beg_ts" or field == "end_ts" or field == "single_price" or field == "sale_num"
            or field == "now_num" or field == "state" or field == "condition1" or field == "condition2"
            or field == "condition3" or field == "condition4" or field == "condition5" then
            -- 数值型字段
            table.insert(update_fields, string.format("%s = %d", field, value))
        else
            -- 对于未知字段，可以选择忽略或报错
            moon.error("updatetradeproduct: unknown field '%s', skipping", field)
        end
    end
    if #update_fields == 0 then
        moon.error("updatetradeproduct: no valid fields to update")
        return 0
    end

    local cmd = string.format([[
        UPDATE mgame.trade_product SET %s WHERE %s;
    ]], table.concat(update_fields, ", "), where_str)
    if need_ret then
        local res, err = moon.call("lua", addr, cmd)
        if err then
            moon.error(string.format("updatetradeproduct err = %s", json.pretty_encode(err)))
            return 0
        else
            if res then
                return res.affected_rows
            end
        end
        return 0
    else
        moon.send("lua", addr, cmd)
        return 0
    end
end

function _M.loadauctioninfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.auctions WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBSelfAuctionInfo", pbdata)
        return tmp_data
    end
    print("loadauctioninfo failed", uid, err)
    return nil
end

function _M.saveauctioninfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBSelfAuctionInfo", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.auctions (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.getmaxauctionid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(auction_id) as max_auction_id FROM mgame.auction_product;")
    if err then
        error("getmaxauctionid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_auction_id) or 0
    end
    return 0
end

function _M.addauctionproduct(addr, product_data, condition1, condition2, condition3, condition4, condition5,
                              custom_conditions1, custom_condition2)
    local item_data_str = jencode(product_data.item_data)
    local _, pbdata = protocol.encodewithname("PBItemData", product_data.item_data)
    local pbvalue = crypt.base64encode(pbdata)
    local custome_condition_str = jencode(custom_conditions1)
    local cmd = string.format([[
        INSERT INTO mgame.auction_product (auction_id, config_id, uniqid, seller_uid, beg_ts, end_ts, delay_cnt, item_data, item_data_json, start_price, buyout_price, cur_price, buyer_uid, condition1, condition2, condition3, condition4, condition5, custom_conditions1, custom_conditions2, state) VALUES (%d, %d, %d, %d, %d, %d, %d, '%s', '%s', %d, %d, %d, %d, %d, %d, %d, %d, %d, '%s', %d, %d);]],
        product_data.auction_id, product_data.item_data.common_info.config_id, product_data.item_data.common_info.uniqid,
        product_data.seller_uid, product_data.beg_ts, product_data.end_ts, product_data.delay_cnt, pbvalue, item_data_str,
        product_data.auction_data.start_price, product_data.auction_data.buyout_price,
        product_data.auction_data.cur_price, product_data.auction_data.buyer_uid, condition1, condition2, condition3,
        condition4, condition5, custome_condition_str, custom_condition2, product_data.state)
    moon.info("Database.addauctionproduct pending",
        "auction_id", product_data.auction_id,
        "seller_uid", product_data.seller_uid,
        "config_id", product_data.item_data.common_info.config_id)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("addauctionproduct err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            return res.affected_rows or 0
        end
    end
    return 0
end

function _M.getauctionwithids(addr, state_type, ids, sort_describe, start_idx, num)
    local where_str = "state = " .. state_type .. " AND config_id IN (" .. table.concat(ids, ",") .. ")"

    local cmd = string.format([[
        SELECT auction_id, config_id, uniqid, seller_uid, beg_ts, end_ts, delay_cnt, item_data, start_price, buyout_price, cur_price, buyer_uid FROM mgame.auction_product WHERE %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionwithids err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local auction_products = {}
        for i = 1, #res do
            local product = AuctionDef.newAuctionProductBaseData()
            product.auction_id = res[i].auction_id
            product.seller_uid = res[i].seller_uid
            product.config_id = res[i].config_id
            product.uniqid = res[i].uniqid

            local decode_ok = true
            local item_data_str = res[i].item_data
            if item_data_str and #item_data_str > 0 then
                local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
                if ok then
                    product.item_data = item_data
                else
                    moon.error(string.format("getauctionwithids decode item_data failed: %s, auction_id=%s",
                        tostring(item_data), tostring(product.auction_id)))
                    decode_ok = false
                end
            end

            if decode_ok then
                product.beg_ts = res[i].beg_ts
                product.end_ts = res[i].end_ts
                product.delay_cnt = res[i].delay_cnt
                product.state = state_type
                product.auction_data.start_price = res[i].start_price
                product.auction_data.buyout_price = res[i].buyout_price
                product.auction_data.cur_price = res[i].cur_price
                product.auction_data.buyer_uid = res[i].buyer_uid
                table.insert(auction_products, product)
            end
        end
        return auction_products
    end
    return {}
end

-- 按卖家取指定状态的在售商品(登录对账CheckData重建玩家在售列表用, MySQL是权威数据源)。
-- 上架是跨进程两段操作(auctionmgr写auction_product表, game侧登记玩家auction_ids),
-- 任一段中断(如call挂起期间玩家掉线/user服务退出)都会造成"商品在售但玩家列表无记录"(线上479),
-- 按卖家全量重建可自动找回此类半程状态
function _M.getauctionproductbyseller(addr, state_type, seller_uid)
    local cmd = string.format([[
        SELECT auction_id, config_id, uniqid, seller_uid, beg_ts, end_ts, delay_cnt, item_data, start_price, buyout_price, cur_price, buyer_uid, state FROM mgame.auction_product WHERE state = %d AND seller_uid = %d;
    ]], state_type, seller_uid)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionproductbyseller err = %s", json.pretty_encode(err)))
        return nil
    end
    local products = {}
    if res and #res > 0 then
        for i = 1, #res do
            local product = AuctionDef.newAuctionProductBaseData()
            product.auction_id = res[i].auction_id
            product.seller_uid = res[i].seller_uid
            product.config_id = res[i].config_id
            product.uniqid = res[i].uniqid

            local decode_ok = true
            local item_data_str = res[i].item_data
            if item_data_str and #item_data_str > 0 then
                local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
                if ok then
                    product.item_data = item_data
                else
                    -- 单条解码失败跳过并记错, 不中断整批(对账场景一条坏数据不应让全部重建作废)
                    moon.error(string.format("getauctionproductbyseller decode item_data failed: %s, auction_id=%s",
                        tostring(item_data), tostring(res[i].auction_id)))
                    decode_ok = false
                end
            end

            if decode_ok then
                product.beg_ts = res[i].beg_ts
                product.end_ts = res[i].end_ts
                product.delay_cnt = res[i].delay_cnt
                product.auction_data.start_price = res[i].start_price
                product.auction_data.buyout_price = res[i].buyout_price
                product.auction_data.cur_price = res[i].cur_price
                product.auction_data.buyer_uid = res[i].buyer_uid
                -- state必须回填: 模板默认UNKNOWN(0)会被后续出价/下架写回DB造成污染(同getauctionproductwithnum的修复)
                product.state = res[i].state
                table.insert(products, product)
            end
        end
    end
    return products
end

function _M.getauctionwithconditions(addr, state_type, condition1, condition2, condition3, condition4, condition5,
                                     custome_conditions1, custome_condition2, sort_describe, start_idx, num)
    local where_str = "state = " .. state_type
    if condition1 and condition1 > 0 then
        where_str = where_str .. " AND " .. string.format("condition1=%d", condition1)
    end
    if condition2 and condition2 > 0 then
        where_str = where_str .. " AND " .. string.format("condition2=%d", condition2)
    end
    if condition3 and condition3 > 0 then
        where_str = where_str .. " AND " .. string.format("condition3 = %d", condition3)
    end
    if condition4 and condition4 > 0 then
        where_str = where_str .. " AND " .. string.format("condition4 = %d", condition4)
    end
    if condition5 and condition5 > 0 then
        where_str = where_str .. " AND " .. string.format("condition5 = %d", condition5)
    end
    if custome_conditions1 and table.size(custome_conditions1) > 0 then
        local custom_conditions1_str = string.format("JSON_CONTAINS(custom_conditions1, '[%s]') > 0",
            table.concat(custome_conditions1, ","))
        where_str = where_str .. " AND " .. custom_conditions1_str
    end
    if custome_condition2 and custome_condition2 > 0 then
        where_str = where_str .. " AND " .. string.format("custom_conditions2 = %d", custome_condition2)
    end

    local cmd = string.format([[
        SELECT auction_id, config_id, uniqid, seller_uid, delay_cnt, beg_ts, end_ts, item_data, start_price, buyout_price, cur_price, buyer_uid FROM mgame.auction_product WHERE %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionwithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.getauctionwithconditions", "state", state_type,
            "start_idx", start_idx, "num", num,
            "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local auction_products = {}
        for i = 1, #res do
            local product = AuctionDef.newAuctionProductBaseData()
            product.auction_id = res[i].auction_id
            product.seller_uid = res[i].seller_uid
            product.config_id = res[i].config_id
            product.uniqid = res[i].uniqid

            local decode_ok = true
            local item_data_str = res[i].item_data
            if item_data_str and #item_data_str > 0 then
                local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
                if ok then
                    product.item_data = item_data
                else
                    moon.error(string.format("getauctionwithconditions decode item_data failed: %s, auction_id=%s",
                        tostring(item_data), tostring(product.auction_id)))
                    decode_ok = false
                end
            end

            if decode_ok then
                product.beg_ts = res[i].beg_ts
                product.end_ts = res[i].end_ts
                product.delay_cnt = res[i].delay_cnt
                product.state = state_type
                product.auction_data.start_price = res[i].start_price
                product.auction_data.buyout_price = res[i].buyout_price
                product.auction_data.cur_price = res[i].cur_price
                product.auction_data.buyer_uid = res[i].buyer_uid
                table.insert(auction_products, product)
            end
        end
        return auction_products
    end
    return {}
end

local function sanitize_positive_ints(values)
    local result = {}
    if type(values) ~= "table" then
        return result
    end
    for _, v in ipairs(values) do
        local n = math.tointeger(tonumber(v))
        if n and n > 0 then
            table.insert(result, n)
        end
    end
    return result
end

local function parse_auction_summary_rows(res)
    local compact_rows = {}
    if res and #res > 0 then
        for i = 1, #res do
            local cfg_id = math.tointeger(tonumber(res[i].config_id)) or 0
            if cfg_id > 0 then
                table.insert(compact_rows, {
                    c = cfg_id,
                    p = math.tointeger(tonumber(res[i].min_price)) or 0,
                    n = math.tointeger(tonumber(res[i].cnt)) or 0,
                })
            end
        end
    end
    return compact_rows
end

-- 按 config_id 列表聚合摘要(不读取/不解码 item_data)
function _M.getauctionsummarywithids(addr, state_type, ids)
    local clean_ids = sanitize_positive_ints(ids)
    if #clean_ids == 0 then
        return {}
    end
    local where_str = string.format("state = %d AND config_id IN (%s)", state_type, table.concat(clean_ids, ","))
    local cmd = string.format([[
        SELECT config_id, MIN(cur_price) AS min_price, COUNT(*) AS cnt
        FROM mgame.auction_product
        WHERE %s
        GROUP BY config_id
        ORDER BY config_id ASC
        LIMIT 1000;
    ]], where_str)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionsummarywithids err = %s", json.pretty_encode(err)))
        return nil
    end
    return parse_auction_summary_rows(res)
end

-- 按筛选条件聚合摘要(不读取/不解码 item_data)
function _M.getauctionsummarywithconditions(addr, state_type, condition1, condition2, condition3, condition4,
                                            condition5, custome_conditions1, custome_condition2)
    local where_str = string.format("state = %d", state_type)
    if condition1 and condition1 > 0 then
        where_str = where_str .. " AND " .. string.format("condition1=%d", condition1)
    end
    if condition2 and condition2 > 0 then
        where_str = where_str .. " AND " .. string.format("condition2=%d", condition2)
    end
    if condition3 and condition3 > 0 then
        where_str = where_str .. " AND " .. string.format("condition3 = %d", condition3)
    end
    if condition4 and condition4 > 0 then
        where_str = where_str .. " AND " .. string.format("condition4 = %d", condition4)
    end
    if condition5 and condition5 > 0 then
        where_str = where_str .. " AND " .. string.format("condition5 = %d", condition5)
    end
    local clean_custom1 = sanitize_positive_ints(custome_conditions1)
    if #clean_custom1 > 0 then
        where_str = where_str .. " AND " .. string.format("JSON_CONTAINS(custom_conditions1, '[%s]') > 0",
            table.concat(clean_custom1, ","))
    end
    if custome_condition2 and custome_condition2 > 0 then
        where_str = where_str .. " AND " .. string.format("custom_conditions2 = %d", custome_condition2)
    end

    local cmd = string.format([[
        SELECT config_id, MIN(cur_price) AS min_price, COUNT(*) AS cnt
        FROM mgame.auction_product
        WHERE %s
        GROUP BY config_id
        ORDER BY config_id ASC
        LIMIT 1000;
    ]], where_str)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionsummarywithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    return parse_auction_summary_rows(res)
end

function _M.getauctionproduct(addr, where_data, num)
    local where_str = ""
    if where_data.seller_uid then
        where_str = string.format("seller_uid = %d", where_data.seller_uid)
    end
    if where_data.state then
        if where_str ~= "" then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("state = %d", where_data.state)
    end
    if where_data.auction_id then
        if where_str ~= "" then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("auction_id = %d", where_data.auction_id)
    end

    local cmd = string.format([[
        SELECT auction_id, config_id, uniqid, seller_uid, delay_cnt, beg_ts, end_ts, item_data, start_price, buyout_price, cur_price, buyer_uid FROM mgame.auction_product WHERE %s LIMIT %d;
    ]], where_str, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionproduct err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.getauctionproduct", "num", num,
            "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local auction_products = {}
        for i = 1, #res do
            local product = AuctionDef.newAuctionProductBaseData()
            product.auction_id = res[i].auction_id
            product.seller_uid = res[i].seller_uid
            product.config_id = res[i].config_id
            product.uniqid = res[i].uniqid

            local decode_ok = true
            local item_data_str = res[i].item_data
            if item_data_str and #item_data_str > 0 then
                local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
                if ok then
                    product.item_data = item_data
                else
                    moon.error(string.format("getauctionproduct decode item_data failed: %s, auction_id=%s",
                        tostring(item_data), tostring(product.auction_id)))
                    decode_ok = false
                end
            end

            if decode_ok then
                product.beg_ts = res[i].beg_ts
                product.end_ts = res[i].end_ts
                product.delay_cnt = res[i].delay_cnt
                product.state = res[i].state or where_data.state or 0
                product.auction_data.start_price = res[i].start_price
                product.auction_data.buyout_price = res[i].buyout_price
                product.auction_data.cur_price = res[i].cur_price
                product.auction_data.buyer_uid = res[i].buyer_uid
                table.insert(auction_products, product)
            end
        end
        return auction_products
    end
    return nil
end

function _M.getauctionproductwithnum(addr, start_auction_id, state, num)
    local cmd = string.format([[
        SELECT auction_id, config_id, uniqid, seller_uid, delay_cnt, beg_ts, end_ts, item_data, start_price, buyout_price, cur_price, buyer_uid, state FROM mgame.auction_product WHERE auction_id > %d AND state = %d ORDER BY auction_id LIMIT %d;
    ]], start_auction_id, state, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getauctionproductwithnum err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.getauctionproductwithnum", "start_auction_id", start_auction_id,
            "state", state, "num", num,
            "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local auction_products = {}
        local max_auction_id = start_auction_id
        for i = 1, #res do
            local row_aid = res[i].auction_id or 0
            if row_aid > max_auction_id then
                max_auction_id = row_aid
            end
            local product = AuctionDef.newAuctionProductBaseData()
            product.auction_id = res[i].auction_id
            product.seller_uid = res[i].seller_uid
            product.config_id = res[i].config_id
            product.uniqid = res[i].uniqid

            local decode_ok = true
            local item_data_str = res[i].item_data
            if item_data_str and #item_data_str > 0 then
                local ok, item_data = protocol.decodewithname("PBItemData", crypt.base64decode(item_data_str))
                if ok then
                    product.item_data = item_data
                else
                    moon.error(string.format("getauctionproductwithnum decode item_data failed: %s, auction_id=%s",
                        tostring(item_data), tostring(product.auction_id)))
                    decode_ok = false
                end
            end

            if decode_ok then
                product.beg_ts = res[i].beg_ts
                product.end_ts = res[i].end_ts
                product.delay_cnt = res[i].delay_cnt
                -- state必须从行回填: 此函数是Auctionmgr重启重载内存商品表的唯一来源,
                -- 缺失时商品state会是模板默认UNKNOWN(0), 之后BuyAuctionProduct的
                -- 无条件update会把0写回DB, 导致到期下架CAS(WHERE state=1)永久失配
                product.state = res[i].state
                product.auction_data.start_price = res[i].start_price
                product.auction_data.buyout_price = res[i].buyout_price
                product.auction_data.cur_price = res[i].cur_price
                product.auction_data.buyer_uid = res[i].buyer_uid
                table.insert(auction_products, product)
            end
        end
        return auction_products, #res, max_auction_id
    end
    return {}, 0, start_auction_id
end

function _M.updateauctionproduct(addr, auction_id, where_data, update_data, need_ret)
    if not update_data or type(update_data) ~= "table" then
        moon.error("updateauctionproduct: update_data should be a table")
        return 0
    end

    local where_str = string.format("auction_id = %d", auction_id)

    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("updateauctionproduct: unknown field '%s', skipping", field)
                return 0
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. " AND " .. table.concat(where_fields, " AND ")
    end

    local update_fields = {}
    for field, value in pairs(update_data) do
        if field == "beg_ts" or field == "end_ts" or field == "delay_cnt" or field == "cur_price"
            or field == "buyer_uid" or field == "state" or field == "condition1" or field == "condition2"
            or field == "condition3" or field == "condition4" or field == "condition5" then
            -- 数值型字段
            table.insert(update_fields, string.format("%s = %d", field, value))
        else
            -- 对于未知字段，可以选择忽略或报错
            moon.error("updateauctionproduct: unknown field '%s', skipping", field)
        end
    end
    if #update_fields == 0 then
        moon.error("updateauctionproduct: no valid fields to update")
        return 0
    end

    local cmd = string.format([[
        UPDATE mgame.auction_product SET %s WHERE %s;
    ]], table.concat(update_fields, ", "), where_str)
    if need_ret then
        local res, err = moon.call("lua", addr, cmd)
        if err then
            moon.error(string.format("updateauctionproduct err = %s", json.pretty_encode(err)))
            return 0
        else
            if res then
                return res.affected_rows or 0
            end
        end
        return 0
    else
        moon.send("lua", addr, cmd)
        return 0
    end
end

function _M.updatetraderecord(addr, record_data, condition1, condition2, condition3, condition4, condition5)
    assert(record_data)

    local now_total_num = 0
    if record_data.price_to_num then
        for price, value in pairs(record_data.price_to_num) do
            now_total_num = now_total_num + value.now_num
        end
    end
    local cmd = string.format([[
        INSERT INTO mgame.trade_record (trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %f, %d, %d, %d, %d, %d, %d, %d, %d)
        ON DUPLICATE KEY UPDATE sale_num = VALUES(sale_num), sale_total_price = VALUES(sale_total_price), last_deal_price = VALUES(last_deal_price), update_ts = VALUES(update_ts), yes_sale_num = VALUES(yes_sale_num), yes_sale_total_price = VALUES(yes_sale_total_price), yes_average_price = VALUES(yes_average_price), min_price = VALUES(min_price), min_price_num = VALUES(min_price_num), now_total_num = VALUES(now_total_num), condition1 = VALUES(condition1), condition2 = VALUES(condition2), condition3 = VALUES(condition3), condition4 = VALUES(condition4), condition5 = VALUES(condition5);
    ]], record_data.trade_config_id, record_data.sale_num, record_data.sale_total_price, record_data.last_deal_price,
        record_data.update_ts, record_data.yes_sale_num, record_data.yes_sale_total_price, record_data.yes_average_price,
        record_data.min_price, record_data.min_price_num, now_total_num, condition1, condition2, condition3, condition4,
        condition5)
    -- moon.debug(cmd)

    -- 方案4:仅 updatetraderecord 走 moon.call + POOL_EMPTY 重试,其他 DB 操作保持原样
    -- 改 moon.send -> moon.call 是为了拿到错误码;单次调用阻塞可接受(调用点都在 manager 定时器或一次性启动流程)
    return _M._call_with_pool_retry(addr, cmd, 3, "updatetraderecord")
end

-- 仅供 _M.updatetraderecord和 _M.updatetraderecordlist 使用:捕获 POOL_EMPTY 短暂重试,其他错误立即返回
function _M._call_with_pool_retry(addr, cmd, max_retry, tag)
    max_retry = max_retry or 3
    for i = 1, max_retry do
        local res, err = moon.call("lua", addr, cmd)
        if not err then
            return res
        end
        local err_str = (err and (err.code or err.message)) or tostring(err)
        -- 只对 POOL_EMPTY 重试,其他错误(语法/约束冲突等)立即返回
        if not string.find(err_str, "POOL_EMPTY") then
            moon.error(string.format("[%s] call failed (no retry): %s", tag or "db", err_str))
            return nil, err
        end
        if i < max_retry then
            moon.warn(string.format("[%s] POOL_EMPTY retry %d/%d: %s",
                tag or "db", i, max_retry, err_str))
            moon.sleep(50 * i) -- 50ms, 100ms 退避
        end
    end
    moon.error(string.format("[%s] POOL_EMPTY after %d retries, give up", tag or "db", max_retry))
    return nil, { code = "POOL_EMPTY_AFTER_RETRY" }
end

-- 方案1:批量 upsert,分块发送避免单条 SQL 过长
-- 每个 chunk 最多 BATCH_SIZE 条(50 条 ≈ 10KB,远低于 max_allowed_packet 64MB)
-- 单 chunk 内合并为 1 条 INSERT...ON DUPLICATE KEY UPDATE
local UPDATERECORD_BATCH_SIZE = 50

local KNOWN_TRADE_RECORD_ERR_CODES = {
    POOL_EMPTY = "POOL_EMPTY",
    POOL_EMPTY_AFTER_RETRY = "POOL_EMPTY_AFTER_RETRY",
    MYSQL_ERROR = "MYSQL_ERROR",
    QUERY_EXCEPTION = "QUERY_EXCEPTION",
    INVALID_SQL = "INVALID_SQL",
    SOCKET = "SOCKET",
}

local function classify_trade_record_chunk_error(res, err)
    if err ~= nil then
        if type(err) == "table" and type(err.code) == "string" then
            return KNOWN_TRADE_RECORD_ERR_CODES[err.code] or "DB_RPC_ERROR"
        end
        return "DB_RPC_ERROR"
    end
    if type(res) ~= "table" then
        return "EMPTY_RESULT"
    end
    if res.badresult or res.errno or res.code then
        if type(res.code) == "string" then
            return KNOWN_TRADE_RECORD_ERR_CODES[res.code] or "DB_BAD_RESULT"
        end
        return "DB_BAD_RESULT"
    end
    return nil
end

function _M.updatetraderecordlist(addr, record_data_list, conditions_list)
    if not record_data_list or #record_data_list == 0 then
        return true
    end
    assert(#record_data_list == #conditions_list, "updatetraderecordlist: list length mismatch")

    local total = #record_data_list
    local offset = 1
    local failed_ids = nil

    while offset <= total do
        local chunk_end = math.min(offset + UPDATERECORD_BATCH_SIZE - 1, total)
        local values_parts = {}

        for i = offset, chunk_end do
            local rd = record_data_list[i]
            local c = conditions_list[i]
            local now_total_num = 0
            if rd.price_to_num then
                for _, v in pairs(rd.price_to_num) do
                    now_total_num = now_total_num + v.now_num
                end
            end
            table.insert(values_parts, string.format(
                "(%d, %d, %d, %d, %d, %d, %d, %f, %d, %d, %d, %d, %d, %d, %d, %d)",
                rd.trade_config_id, rd.sale_num, rd.sale_total_price, rd.last_deal_price,
                rd.update_ts, rd.yes_sale_num, rd.yes_sale_total_price, rd.yes_average_price,
                rd.min_price, rd.min_price_num, now_total_num,
                c[1], c[2], c[3], c[4], c[5]))
        end

        local cmd = string.format([[
            INSERT INTO mgame.trade_record (trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5)
            VALUES %s
            ON DUPLICATE KEY UPDATE
              sale_num = VALUES(sale_num),
              sale_total_price = VALUES(sale_total_price),
              last_deal_price = VALUES(last_deal_price),
              update_ts = VALUES(update_ts),
              yes_sale_num = VALUES(yes_sale_num),
              yes_sale_total_price = VALUES(yes_sale_total_price),
              yes_average_price = VALUES(yes_average_price),
              min_price = VALUES(min_price),
              min_price_num = VALUES(min_price_num),
              now_total_num = VALUES(now_total_num),
              condition1 = VALUES(condition1),
              condition2 = VALUES(condition2),
              condition3 = VALUES(condition3),
              condition4 = VALUES(condition4),
              condition5 = VALUES(condition5);
        ]], table.concat(values_parts, ","))

        -- 保留原双返回值路径退避;真实驱动单值 badresult 表直接判失败留至下轮补写,不追加同步等待;
        -- 仅当真实驱动明确返回单值 POOL_EMPTY 时,保留当前块与后续未尝试块并结束本轮,避免持锁连撞多块空池
        local ok_call, res, err = pcall(_M._call_with_pool_retry, addr, cmd, 3, "updatetraderecordlist")
        local err_reason = nil
        if not ok_call then
            err_reason = "CALL_EXCEPTION"
        else
            err_reason = classify_trade_record_chunk_error(res, err)
        end
        if err_reason then
            local pool_exhausted = ok_call and err == nil and type(res) == "table"
                and res.badresult == true and res.code == "POOL_EMPTY"
            local failed_count = chunk_end - offset + 1
            local skipped_count = pool_exhausted and (total - chunk_end) or 0
            if not ok_call or err == nil then
                if pool_exhausted then
                    moon.error(string.format(
                        "[updatetraderecordlist] chunk failed: reason=%s failed_count=%d skipped_count=%d",
                        err_reason, failed_count, skipped_count))
                else
                    moon.error(string.format("[updatetraderecordlist] chunk failed: reason=%s count=%d",
                        err_reason, failed_count))
                end
            end
            failed_ids = failed_ids or {}
            local mark_end = pool_exhausted and total or chunk_end
            for i = offset, mark_end do
                failed_ids[record_data_list[i].trade_config_id] = 1
            end
            if pool_exhausted then
                break
            end
        end

        offset = chunk_end + 1
    end

    if failed_ids then
        return false, failed_ids
    end
    return true
end

function _M.gettraderecordwithids(addr, ids, sort_describe)
    local where_str = "trade_config_id IN ("
    for i = 1, #ids do
        where_str = where_str .. ids[i]
        if i < #ids then
            where_str = where_str .. ","
        end
    end
    where_str = where_str .. ")"

    local cmd = string.format([[
        SELECT trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.trade_record WHERE %s ORDER BY %s;
    ]], where_str, sort_describe)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettraderecordwithids err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local trade_records = {}
        for i = 1, #res do
            local record = TradeDef.newTradeSearchSimpleData()
            record.config_id = res[i].trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(trade_records, record)
        end
        return trade_records
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.gettraderecordwithids", "req_count", #ids, "rows", 0)
    end
    return {}
end

function _M.gettraderecordswithconditions(addr, condition1, condition2, condition3, condition4, condition5
    , sort_describe, start_idx, num)
    local where_str = "WHERE "
    if condition1 and condition1 > 0 then
        where_str = where_str .. string.format("condition1=%d", condition1)
    end
    if condition2 and condition2 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition2=%d", condition2)
    end
    if condition3 and condition3 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition3 = %d", condition3)
    end
    if condition4 and condition4 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition4 = %d", condition4)
    end
    if condition5 and condition5 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition5 = %d", condition5)
    end

    if where_str == "WHERE " then
        where_str = ""
    end

    local cmd = string.format([[
        SELECT trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.trade_record %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettraderecordswithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.gettraderecordswithconditions", "start_idx", start_idx,
            "num", num, "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local trade_records = {}
        for i = 1, #res do
            local record = TradeDef.newTradeSearchSimpleData()
            record.config_id = res[i].trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(trade_records, record)
        end
        return trade_records
    end
    return {}
end

function _M.gettraderecordsonsale(addr, condition1, condition2, condition3, condition4, condition5
    , sort_describe, start_idx, num)
    local where_str = "WHERE "
    if condition1 and condition1 > 0 then
        where_str = where_str .. string.format("condition1=%d", condition1)
    end
    if condition2 and condition2 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition2=%d", condition2)
    end
    if condition3 and condition3 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition3 = %d", condition3)
    end
    if condition4 and condition4 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition4 = %d", condition4)
    end
    if condition5 and condition5 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition5 = %d", condition5)
    end

    if where_str == "WHERE " then
        where_str = "WHERE min_price_num > 0 AND now_total_num > 0"
    else
        where_str = where_str .. " AND min_price_num > 0 AND now_total_num > 0"
    end

    local cmd = string.format([[
        SELECT trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.trade_record %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettraderecordswithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.gettraderecordsonsale", "start_idx", start_idx,
            "num", num, "rows", type(res) == "table" and #res or 0)
    end
    if res and #res > 0 then
        local trade_records = {}
        for i = 1, #res do
            local record = TradeDef.newTradeSearchSimpleData()
            record.config_id = res[i].trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(trade_records, record)
        end
        return trade_records
    end
    return {}
end

function _M.gettraderecordseq(addr, start_config_id, num)
    local cmd = string.format([[
        SELECT trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5 FROM mgame.trade_record WHERE trade_config_id > %d ORDER BY trade_config_id ASC LIMIT %d;
    ]], start_config_id, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettraderecordseq err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local record = {}
            record.trade_config_id = res[i].trade_config_id
            record.sale_num = res[i].sale_num
            record.sale_total_price = res[i].sale_total_price
            record.last_deal_price = res[i].last_deal_price
            record.update_ts = res[i].update_ts
            record.yes_sale_num = res[i].yes_sale_num
            record.yes_sale_total_price = res[i].yes_sale_total_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price = res[i].min_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            record.condition1 = res[i].condition1
            record.condition2 = res[i].condition2
            record.condition3 = res[i].condition3
            record.condition4 = res[i].condition4
            record.condition5 = res[i].condition5
            table.insert(ret, record)
        end
        return ret
    end
    moon.error("gettraderecordseq failed", start_config_id, num, err)
    return nil
end

function _M.gettraderecordaveragepriceseq(addr, start_config_id, num)
    local cmd = string.format([[
        SELECT trade_config_id, yes_average_price FROM mgame.trade_record WHERE trade_config_id > %d ORDER BY trade_config_id ASC LIMIT %d;
    ]], start_config_id, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("gettraderecordaveragepriceseq err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            ret[res[i].trade_config_id] = res[i].yes_average_price
        end
        return ret
    end
    return {}
end

local TRADE_YES_AVG_PRICE_CACHE_KEY = "trade_yes_avg_price_cache"
local TRADE_YES_AVG_PRICE_CACHE_TTL = 60

-- 读取昨日均价全量缓存(fail-open, 将 JSON 字符串 key 还原为 int32 key)
function _M.RedisGetTradeYesAvgPriceCache(addr_db_redis)
    if not addr_db_redis then
        return false, nil
    end
    local raw = redis_call(addr_db_redis, "GET", TRADE_YES_AVG_PRICE_CACHE_KEY)
    if raw == false or type(raw) ~= "string" or #raw == 0 then
        return false, nil
    end
    local ok, decoded = pcall(jdecode, raw)
    if not ok or type(decoded) ~= "table" then
        return false, nil
    end
    local id_price_list = {}
    for k, v in pairs(decoded) do
        local id = math.tointeger(tonumber(k))
        local price = tonumber(v)
        if id and id > 0 and price then
            id_price_list[id] = price
        end
    end
    return true, id_price_list
end

-- 写入昨日均价全量缓存(非阻塞 SETEX, TTL 默认 60s)
function _M.RedisSetTradeYesAvgPriceCache(addr_db_redis, id_price_list, ttl_sec)
    if not addr_db_redis or type(id_price_list) ~= "table" then
        return
    end
    local str_map = {}
    for k, v in pairs(id_price_list) do
        local id = math.tointeger(tonumber(k))
        local price = tonumber(v)
        if id and id > 0 and price then
            str_map[tostring(id)] = price
        end
    end
    local encoded = jencode(str_map)
    if type(encoded) == "string" then
        redis_send(addr_db_redis, "SETEX", TRADE_YES_AVG_PRICE_CACHE_KEY, ttl_sec or TRADE_YES_AVG_PRICE_CACHE_TTL, encoded)
    end
end

-- function _M.RedisAddCompletelogid(addr_db_redis, uid, log_id)
--     local redis_key = string.format("trade:completed:log_ids:%d", uid)
--     redis_send(addr_db_redis, "SADD", redis_key, log_id)
-- end

-- function _M.RedisDelProductData(addr_db_redis, product_ids)
--     redis_send(addr_db_redis, "HDEL", PRODUCT_DATA, table.unpack(product_ids))
-- end

function _M.getmaxtradelogid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(log_id) as max_log_id FROM mgame.trade_log;")
    if err then
        error("getmaxtradelogid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_log_id) or 0
    end
    return 0
end

function _M.loadplayertradelog(addr, uid)
    local cmd = string.format([[
        SELECT log_id, trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, trade_ts,
        trade_tax, send_mail FROM mgame.trade_log WHERE (seller_uid = %d OR buyer_uid = %d)
        ORDER BY trade_ts DESC LIMIT 100;
    ]], uid, uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local trade_logs = {}
        for i = 1, #res do
            local trade_log = TradeDef.newTradeLogData()
            trade_log.log_id = res[i].log_id
            trade_log.trade_id = res[i].trade_id
            trade_log.config_id = res[i].config_id
            trade_log.deal_num = res[i].deal_num
            trade_log.deal_price = res[i].deal_price
            trade_log.seller_uid = res[i].seller_uid
            trade_log.buyer_uid = res[i].buyer_uid
            trade_log.trade_ts = res[i].trade_ts
            trade_log.trade_tax = res[i].trade_tax
            trade_log.send_mail = res[i].send_mail
            table.insert(trade_logs, trade_log)
        end
        return trade_logs
    end
    -- moon.error("loadplayertradelog failed", uid, err)
    return nil
end

function _M.addtradelog(addr, trade_log)
    local cmd = string.format([[
        INSERT INTO mgame.trade_log (log_id, trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid,
        trade_ts, trade_tax, send_mail)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %d, %d, %d);
    ]], trade_log.log_id, trade_log.trade_id, trade_log.config_id, trade_log.deal_num, trade_log.deal_price,
        trade_log.seller_uid, trade_log.buyer_uid, trade_log.trade_ts, trade_log.trade_tax, trade_log.send_mail)

    return moon.send("lua", addr, cmd)
end

function _M.updatetradelog(addr, log_id, send_mail)
    local cmd = string.format([[
        UPDATE mgame.trade_log SET send_mail = %d WHERE log_id = %d;
    ]], send_mail, log_id)
    return moon.send("lua", addr, cmd)
end

function _M.updatetradeloglist(addr, log_ids, send_mail)
    local cmd = string.format([[
        UPDATE mgame.trade_log SET send_mail = %d WHERE log_id IN (%s);
    ]], send_mail, table.concat(log_ids, ","))
    moon.info("updatetradeloglist", "pending_count", #log_ids, "send_mail", send_mail)
    return moon.send("lua", addr, cmd)
end

function _M.gettradelog(addr, log_id)
    local cmd = string.format([[
        SELECT log_id, trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, trade_ts,
        trade_tax, send_mail FROM mgame.trade_log WHERE log_id = %d;
    ]], log_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local trade_log = TradeDef.newTradeLogData()
        trade_log.log_id = res[1].log_id
        trade_log.trade_id = res[1].trade_id
        trade_log.config_id = res[1].config_id
        trade_log.deal_num = res[1].deal_num
        trade_log.deal_price = res[1].deal_price
        trade_log.seller_uid = res[1].seller_uid
        trade_log.buyer_uid = res[1].buyer_uid
        trade_log.trade_ts = res[1].trade_ts
        trade_log.trade_tax = res[1].trade_tax
        trade_log.send_mail = res[1].send_mail
        return trade_log
    end
    moon.error("gettradelog failed", log_id, err)
    return nil
end

function _M.gettradelognomail(addr, uid)
    local cmd = string.format([[
        SELECT log_id, trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, trade_ts,
        trade_tax, send_mail FROM mgame.trade_log WHERE seller_uid = %d AND send_mail = 0;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local trade_logs = {}
        for i = 1, #res do
            local trade_log = TradeDef.newTradeLogData()
            trade_log.log_id = res[i].log_id
            trade_log.trade_id = res[i].trade_id
            trade_log.config_id = res[i].config_id
            trade_log.deal_num = res[i].deal_num
            trade_log.deal_price = res[i].deal_price
            trade_log.seller_uid = res[i].seller_uid
            trade_log.buyer_uid = res[i].buyer_uid
            trade_log.trade_ts = res[i].trade_ts
            trade_log.trade_tax = res[i].trade_tax
            trade_log.send_mail = res[i].send_mail
            trade_logs[trade_log.log_id] = trade_log
        end
        return trade_logs
    end
    -- moon.error("loadplayertradelog failed", uid, err)
    return nil
end

-- GM回收补偿: 查询时间段内被回收账号(buyer_uid=GM_UID)回收、未打返还标记(gm_return_sign=0)的成交日志id
-- 供Trademgr.GmSetRecycleReturnFlag批量打标记(0→1)用; 查无记录返回nil
function _M.gettradelogid_recycle(addr, GM_UID, start_ts, end_ts)
    local cmd = string.format([[
        SELECT log_id FROM mgame.trade_log WHERE buyer_uid = %d and trade_ts >= %d AND trade_ts <= %d and gm_return_sign = 0;
    ]], GM_UID, start_ts, end_ts)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local trade_log_ids = {}
        for i = 1, #res do
            table.insert(trade_log_ids, res[i].log_id)
        end
        return trade_log_ids
    end
    return nil
end

-- GM回收补偿: 将指定成交日志的gm_return_sign从old_sign改为new_sign(带旧值条件, 天然幂等)
-- 0→1: Trademgr打待返还标记; 1→2: 玩家服发送返还邮件成功后置已返还
-- 异步UPDATE(moon.send)无返回确认; 空列表直接返回, 避免拼出IN()空子句的SQL语法错误
function _M.updatetradelog_recycle_sign(addr, trade_log_ids, old_sign, new_sign)
    if not trade_log_ids or #trade_log_ids == 0 then
        return
    end
    local cmd = string.format([[
        UPDATE mgame.trade_log SET gm_return_sign = %d WHERE gm_return_sign = %d AND log_id IN (%s);
    ]], new_sign, old_sign, table.concat(trade_log_ids, ","))
    moon.info("updatetradelog_recycle_sign", "pending_count", #trade_log_ids,
        "old_sign", old_sign, "new_sign", new_sign)
    return moon.send("lua", addr, cmd)
end

-- GM回收补偿: 查询玩家名下待返还的回收成交日志, 返回以log_id为key的map(调用方用pairs遍历)
-- GM回收场景买家是回收账号(GM_UID), 玩家是卖家, 故按seller_uid过滤; 查无记录返回nil
function _M.gettradelog_recycle_need_deal(addr, uid)
    local cmd = string.format([[
        SELECT * FROM mgame.trade_log WHERE seller_uid = %d AND gm_return_sign = 1;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local trade_logs = {}
        for i = 1, #res do
            local trade_log = TradeDef.newTradeLogData()
            trade_log.log_id = res[i].log_id
            trade_log.trade_id = res[i].trade_id
            trade_log.config_id = res[i].config_id
            trade_log.deal_num = res[i].deal_num
            trade_log.deal_price = res[i].deal_price
            trade_log.seller_uid = res[i].seller_uid
            trade_log.buyer_uid = res[i].buyer_uid
            trade_log.trade_ts = res[i].trade_ts
            trade_log.trade_tax = res[i].trade_tax
            trade_log.send_mail = res[i].send_mail
            trade_logs[trade_log.log_id] = trade_log
        end
        return trade_logs
    end
    return nil
end

function _M.getmaxauctionlogid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(log_id) as max_log_id FROM mgame.auction_log;")
    if err then
        error("getmaxauctionlogid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_log_id) or 0
    end
    return 0
end

function _M.loadplayerauctionlog(addr, uid)
    local cmd = string.format([[
        SELECT log_id, auction_id, config_id, uniqid, item_data, deal_price, seller_uid, buyer_uid, auction_ts,
        auction_tax, send_seller_mail, send_buyer_mail FROM mgame.auction_log WHERE (seller_uid = %d OR buyer_uid = %d)
        ORDER BY auction_ts DESC LIMIT 100;
    ]], uid, uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local auction_logs = {}
        for i = 1, #res do
            local pbdata = crypt.base64decode(res[i].item_data)
            local ok, item_data = protocol.decodewithname("PBItemData", pbdata)
            if not ok then
                moon.error(string.format("loadplayerauctionlog decode item_data failed: %s, log_id=%s",
                    tostring(item_data), tostring(res[i].log_id)))
            else
                local auction_log = AuctionDef.newAuctionLogData()
                auction_log.log_id = res[i].log_id
                auction_log.auction_id = res[i].auction_id
                auction_log.config_id = res[i].config_id
                auction_log.uniqid = res[i].uniqid
                auction_log.item_data = item_data
                auction_log.deal_price = res[i].deal_price
                auction_log.seller_uid = res[i].seller_uid
                auction_log.buyer_uid = res[i].buyer_uid
                auction_log.auction_ts = res[i].auction_ts
                auction_log.auction_tax = res[i].auction_tax
                auction_log.send_seller_mail = res[i].send_seller_mail
                auction_log.send_buyer_mail = res[i].send_buyer_mail
                auction_logs[auction_log.auction_id] = auction_log
            end
        end
        return auction_logs
    end
    if err then
        moon.error("loadplayerauctionlog failed", uid, err)
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.loadplayerauctionlog", "uid", uid, "rows", 0)
    end
    return {}
end

function _M.addauctionlog(addr, auction_log)
    local item_data_str = jencode(auction_log.item_data)
    local _, pbdata = protocol.encodewithname("PBItemData", auction_log.item_data)
    local pbvalue = crypt.base64encode(pbdata)

    local cmd = string.format([[
        INSERT INTO mgame.auction_log (log_id, auction_id, config_id, uniqid, item_data, item_data_json,
        deal_price, seller_uid, buyer_uid, auction_ts, auction_tax, send_seller_mail, send_buyer_mail)
        VALUES (%d, %d, %d, %d, '%s', '%s', %d, %d, %d, %d, %d, %d, %d);
    ]], auction_log.log_id, auction_log.auction_id, auction_log.config_id, auction_log.uniqid, pbvalue,
        item_data_str, auction_log.deal_price, auction_log.seller_uid, auction_log.buyer_uid,
        auction_log.auction_ts, auction_log.auction_tax, auction_log.send_seller_mail, auction_log.send_buyer_mail)

    return moon.send("lua", addr, cmd)
end

function _M.getauctionlog(addr, log_id)
    local cmd = string.format([[
        SELECT log_id, auction_id, config_id, uniqid, item_data, deal_price, seller_uid, buyer_uid, auction_ts,
        auction_tax, send_seller_mail, send_buyer_mail FROM mgame.auction_log WHERE log_id = %d;
    ]], log_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].item_data)
        local _, item_data = protocol.decodewithname("PBItemData", pbdata)

        local auction_log = AuctionDef.newAuctionLogData()
        auction_log.log_id = res[1].log_id
        auction_log.auction_id = res[1].auction_id
        auction_log.config_id = res[1].config_id
        auction_log.uniqid = res[1].uniqid
        auction_log.item_data = item_data
        auction_log.deal_price = res[1].deal_price
        auction_log.seller_uid = res[1].seller_uid
        auction_log.buyer_uid = res[1].buyer_uid
        auction_log.auction_ts = res[1].auction_ts
        auction_log.auction_tax = res[1].auction_tax
        auction_log.send_seller_mail = res[1].send_seller_mail
        auction_log.send_buyer_mail = res[1].send_buyer_mail
        return auction_log
    end
    moon.error("getauctionlog failed", log_id, err)
    return nil
end

function _M.getgetauctionlognomail(addr, uid)
    local cmd = string.format([[
        SELECT log_id, auction_id, config_id, uniqid, item_data, deal_price, seller_uid, buyer_uid, auction_ts,
        auction_tax, send_seller_mail, send_buyer_mail FROM mgame.auction_log WHERE
        (seller_uid = %d AND send_seller_mail = 0) OR (buyer_uid = %d AND send_buyer_mail = 0);
    ]], uid, uid)

    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local auction_logs = {}
        for i = 1, #res do
            local pbdata = crypt.base64decode(res[i].item_data)
            local ok, item_data = protocol.decodewithname("PBItemData", pbdata)
            if not ok then
                moon.error(string.format("getgetauctionlognomail decode item_data failed: %s, log_id=%s",
                    tostring(item_data), tostring(res[i].log_id)))
            else
                local auction_log = AuctionDef.newAuctionLogData()
                auction_log.log_id = res[i].log_id
                auction_log.auction_id = res[i].auction_id
                auction_log.config_id = res[i].config_id
                auction_log.uniqid = res[i].uniqid
                auction_log.item_data = item_data
                auction_log.deal_price = res[i].deal_price
                auction_log.seller_uid = res[i].seller_uid
                auction_log.buyer_uid = res[i].buyer_uid
                auction_log.auction_ts = res[i].auction_ts
                auction_log.auction_tax = res[i].auction_tax
                auction_log.send_seller_mail = res[i].send_seller_mail
                auction_log.send_buyer_mail = res[i].send_buyer_mail
                auction_logs[auction_log.auction_id] = auction_log
            end
        end
        return auction_logs
    end
    if err then
        moon.error("getauctionlognomail failed", uid, err)
        return nil
    end
    if moon.DEBUG and moon.DEBUG() then
        moon.debug("Database.getgetauctionlognomail", "uid", uid, "rows", 0)
    end
    return {}
end

function _M.updateauctionlog(addr, log_id, send_seller_mail, send_buyer_mail)
    if send_seller_mail then
        local cmd = string.format([[
        UPDATE mgame.auction_log SET send_seller_mail = %d WHERE log_id = %d;
        ]], send_seller_mail, log_id)
        return moon.send("lua", addr, cmd)
    end
    if send_buyer_mail then
        local cmd = string.format([[
        UPDATE mgame.auction_log SET send_buyer_mail = %d WHERE log_id = %d;
        ]], send_buyer_mail, log_id)
        return moon.send("lua", addr, cmd)
    end
end

local REDIS_BATCH_SIZE = 200

local function redis_hdel_batched(addr_db_redis, hash_key, ids)
    if not ids or #ids == 0 then
        return
    end
    for i = 1, #ids, REDIS_BATCH_SIZE do
        local last = math.min(i + REDIS_BATCH_SIZE - 1, #ids)
        redis_send(addr_db_redis, "HDEL", hash_key, table.unpack(ids, i, last))
    end
end

-- 交易行数据前缀常量
local PRODUCT_DATA = "trade_product_data"

function _M.RedisGetProductData(addr_db_redis, product_ids)
    if not product_ids or #product_ids == 0 then
        return {}
    end
    local product_datas = {}
    for i = 1, #product_ids, REDIS_BATCH_SIZE do
        local last = math.min(i + REDIS_BATCH_SIZE - 1, #product_ids)
        local res, err = redis_call(addr_db_redis, "HMGET", PRODUCT_DATA, table.unpack(product_ids, i, last))
        if err then
            moon.error("RedisGetProductData failed:" .. tostring(err))
        elseif type(res) == "table" and next(res) then
            local decoded_rows = 0
            for _, raw_data in pairs(res) do
                if raw_data and type(raw_data) == "string" and #raw_data > 0 then
                    local ok, decoded = pcall(json.decode, raw_data)
                    if ok and type(decoded) == "table" and decoded.trade_id then
                        product_datas[decoded.trade_id] = decoded
                        decoded_rows = decoded_rows + 1
                    end
                end
            end
            if moon.DEBUG and moon.DEBUG() then
                moon.debug("Database.RedisGetProductData", "batch_count", last - i + 1, "rows", decoded_rows)
            end
        end
    end

    return product_datas
end

function _M.RedisSetProductData(addr_db_redis, product_data)
    local tmp = {}
    table.insert(tmp, product_data.trade_id)
    table.insert(tmp, json.encode(product_data))
    redis_send(addr_db_redis, "HSET", PRODUCT_DATA, table.unpack(tmp))
end

function _M.RedisDelProductData(addr_db_redis, product_ids)
    redis_hdel_batched(addr_db_redis, PRODUCT_DATA, product_ids)
end

-- 拍卖行数据前缀常量
local AUCTION_PRODUCT_DATA = "auction_product_data"

function _M.RedisGetAuctionProductData(addr_db_redis, product_ids)
    if not product_ids or #product_ids == 0 then
        return {}
    end
    local product_datas = {}
    for i = 1, #product_ids, REDIS_BATCH_SIZE do
        local last = math.min(i + REDIS_BATCH_SIZE - 1, #product_ids)
        local res, err = redis_call(addr_db_redis, "HMGET", AUCTION_PRODUCT_DATA, table.unpack(product_ids, i, last))
        if err then
            moon.error("RedisGetAuctionProductData failed:" .. tostring(err))
        elseif type(res) == "table" then
            local batch_len = last - i + 1
            if moon.DEBUG and moon.DEBUG() then
                moon.debug("Database.RedisGetAuctionProductData", "batch_count", batch_len)
            end
            for j = 1, batch_len do
                -- HMGET 缺失槽位为 nil 或 json.null, 逐槽按 batch_len 遍历避免 Lua 稀疏数组 #res 截断
                local raw = res[j]
                if type(raw) == "string" and #raw > 0 then
                    local ok, data = pcall(json.decode, raw)
                    if ok and data ~= json.null and type(data) == "table" then
                        product_datas[product_ids[i + j - 1]] = data
                    end
                end
            end
        end
    end

    return product_datas
end

local AUCTION_SUMMARY_VER_KEY = "auction_summary_ver"
local AUCTION_SUMMARY_CACHE_PREFIX = "auction_summary_cache:"
local AUCTION_SUMMARY_CACHE_TTL = 5

function _M.RedisSetAuctionProductData(addr_db_redis, product_data)
    local tmp = {}
    table.insert(tmp, product_data.auction_id)
    table.insert(tmp, json.encode(product_data))
    redis_send(addr_db_redis, "HSET", AUCTION_PRODUCT_DATA, table.unpack(tmp))
    redis_send(addr_db_redis, "INCR", AUCTION_SUMMARY_VER_KEY)
end

function _M.RedisDelAuctionProductData(addr_db_redis, product_ids)
    if not product_ids or #product_ids == 0 then
        return
    end
    redis_hdel_batched(addr_db_redis, AUCTION_PRODUCT_DATA, product_ids)
    redis_send(addr_db_redis, "INCR", AUCTION_SUMMARY_VER_KEY)
end

-- 将紧凑摘要行 [{c=config_id, p=min_price, n=cnt}] 转为轻量 PBAuctionProductBaseData(不带 item_data)
function _M.BuildAuctionSummaryProducts(compact_rows, state_type)
    local products = {}
    if type(compact_rows) ~= "table" then
        return products
    end
    for i = 1, #compact_rows do
        local row = compact_rows[i]
        local cfg_id = math.tointeger(tonumber(row and row.c)) or 0
        if cfg_id > 0 then
            table.insert(products, {
                auction_id = 0,
                seller_uid = 0,
                config_id = cfg_id,
                uniqid = 0,
                item_data = nil,
                beg_ts = 0,
                end_ts = 0,
                delay_cnt = math.tointeger(tonumber(row.n)) or 0,
                state = state_type,
                auction_data = {
                    start_price = 0,
                    buyout_price = 0,
                    cur_price = math.tointeger(tonumber(row.p)) or 0,
                    buyer_uid = 0,
                },
            })
        end
    end
    return products
end

-- 读取版本化拍卖行摘要缓存(fail-open: Redis 异常时返回 miss 走 DB)
function _M.RedisGetAuctionSummaryCache(addr_db_redis, cache_suffix, state_type)
    if not addr_db_redis or not cache_suffix then
        return false, nil, nil
    end
    -- 超长 suffix(如 75~200 个 config_id 列表)改用 SHA-1 短哈希作为缓存键, 避免绕过 Redis 缓存穿透到 MySQL
    local key_suffix = cache_suffix
    if #key_suffix > 512 then
        key_suffix = "h:" .. crypt.hexencode(crypt.sha1(cache_suffix))
    end
    local ver = redis_call(addr_db_redis, "GET", AUCTION_SUMMARY_VER_KEY)
    if ver == false then
        return false, nil, nil
    end
    local full_key = AUCTION_SUMMARY_CACHE_PREFIX .. tostring(ver or "0") .. ":" .. key_suffix
    local raw = redis_call(addr_db_redis, "GET", full_key)
    if raw == false then
        return false, nil, nil
    end
    if type(raw) == "string" and #raw > 0 then
        local ok, decoded = pcall(jdecode, raw)
        if ok and type(decoded) == "table" then
            return true, _M.BuildAuctionSummaryProducts(decoded, state_type), full_key
        end
    end
    return false, nil, full_key
end

-- 写入版本化拍卖行摘要缓存(非阻塞 SETEX, 空数组也会缓存以防穿透)
function _M.RedisSetAuctionSummaryCache(addr_db_redis, full_key, compact_rows, ttl_sec)
    if not addr_db_redis or not full_key then
        return
    end
    local encoded = jencode(compact_rows or {})
    if type(encoded) == "string" then
        redis_send(addr_db_redis, "SETEX", full_key, ttl_sec or AUCTION_SUMMARY_CACHE_TTL, encoded)
    end
end

-- 商店数据
function _M.loadshopinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json, treasure_value, treasure_json FROM mgame.shops WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    -- 注意: 本函数成功时返回两个数据值, err 放在第三个返回值
    if not res or res.badresult then
        return nil, nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBShopPlayerData", pbdata)
        local treasure_pbdata = crypt.base64decode(res[1].treasure_value)
        local _, treasure_data = protocol.decodewithname("PBTreasurePlayerData", treasure_pbdata)
        return tmp_data, treasure_data
    end
    moon.error("loadshopinfo failed", uid, err)
    return nil, nil
end

function _M.saveshopinfo(addr, uid, data, treasure_data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBShopPlayerData", data)
    local pbvalue = crypt.base64encode(pbdata)
    local treasure_data_str = jencode(treasure_data)
    local _, treasure_pbdata = protocol.encodewithname("PBTreasurePlayerData", treasure_data)
    local treasurevalue = crypt.base64encode(treasure_pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.shops (uid, value, json, treasure_value, treasure_json)
        VALUES (%d, '%s', '%s', '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s', treasure_value = '%s', treasure_json = '%s';
    ]], uid, pbvalue, data_str, treasurevalue, treasure_data_str, pbvalue, data_str, treasurevalue, treasure_data_str)

    return moon.send("lua", addr, cmd)
end

function _M.loadshopserversale(addr, product_ids)
    if not product_ids or table.size(product_ids) == 0 then
        local cmd = string.format([[
            SELECT product_id, sale_num FROM mgame.shop_server_sale;
        ]])
        local res, err = moon.call("lua", addr, cmd)
        if res and #res > 0 then
            local shop_server_sale = {}
            for i = 1, #res do
                shop_server_sale[res[i].product_id] = res[i].sale_num
            end
            return shop_server_sale
        end
        moon.error("loadshopserversale failed", err)
        return nil
    else
        local product_id_str = table.concat(product_ids, ",")
        local cmd = string.format([[
            SELECT product_id, sale_num FROM mgame.shop_server_sale WHERE product_id IN (%s);
        ]], product_id_str)
        local res, err = moon.call("lua", addr, cmd)
        if res and #res > 0 then
            local shop_server_sale = {}
            for i = 1, #res do
                shop_server_sale[res[i].product_id] = res[i].sale_num
            end
            return shop_server_sale
        end
        moon.error("loadshopserversale failed", err)
        return nil
    end
end

function _M.saveshopserversale(addr, shop_server_sale)
    assert(shop_server_sale)

    for product_id, sale_num in pairs(shop_server_sale) do
        local cmd = string.format([[
            INSERT INTO mgame.shop_server_sale (product_id, sale_num)
            VALUES (%d, %d)
            ON DUPLICATE KEY UPDATE sale_num = %d;
        ]], product_id, sale_num, sale_num)
        moon.send("lua", addr, cmd)
    end
end

function _M.saveshopbuylog(addr, shop_buy_log)
    assert(shop_buy_log)
    if not shop_buy_log.buy_data or table.size(shop_buy_log.buy_data) == 0 then
        return
    end

    for _, buy_single in pairs(shop_buy_log.buy_data) do
        local single_price_str = jencode(buy_single.single_price)
        local total_price_str = jencode(buy_single.total_price)

        local cmd = string.format([[
        INSERT INTO mgame.shop_buy_log (order_id, buyer_uid, buy_ts, product_id, product_num, single_price, total_price)
        VALUES (%d, %d, %d, %d, %d, '%s', '%s');
        ]], shop_buy_log.order_id, shop_buy_log.buyer_uid, shop_buy_log.buy_ts, buy_single.product_id,
            buy_single.product_num, single_price_str, total_price_str)

        moon.send("lua", addr, cmd)
    end
end

function _M.loadusergods(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.gods WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserGods", pbdata)
        return tmp_data
    end
    print("loadusergods failed", uid, err)
    return nil
end

function _M.saveusergods(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBUserGods", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.gods (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

-- 加载用户古董展柜数据
function _M.loaduserantiqueshowcase(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.antiqueshowcase WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBAntiqueShowcaseDataS", pbdata)
        return tmp_data
    end
    print("loaduserantiqueshowcase failed", uid, err)
    return nil
end

-- 保存用户古董展柜数据
function _M.saveuserantiqueshowcase(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBAntiqueShowcaseDataS", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.antiqueshowcase (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

-- 好友离线数据前缀常量
local NICKNAME_UID = "nickname:uid"

function _M.RedisGetNick(addr_db_redis, nickname)
    local res, err = redis_call(addr_db_redis, "GET", NICKNAME_UID .. nickname)
    if err then
        error("RedisCheckNick failed:" .. tostring(err))
        return 0
    end

    if res and #res > 0 then
        moon.warn(string.format("RedisCheckNick res = %s", json.pretty_encode(res)))
        -- for i = 1, #res do
        --     nick_info[nickname] = json.decode(res[i] or "null")
        -- end
        return tonumber(res or "0")
    end

    return 0
end

function _M.RedisSetNick(addr_db_redis, nickname, uid)
    redis_send(addr_db_redis, "SET", NICKNAME_UID .. nickname, uid)
end

function _M.RedisDelNick(addr_db_redis, nickname)
    redis_send(addr_db_redis, "DEL", NICKNAME_UID .. nickname)
end

-- 战绩和返还列表操作
local BATTLE_SETTLE_INFO = "battle_settle_"
local BATTLE_RETURN_INFO = "battle_return_"
function _M.GetBattleSettleKey()
    return BATTLE_SETTLE_INFO
end

function _M.GetBattleReturnKey()
    return BATTLE_RETURN_INFO
end

---@param addr_db integer
---@param key string
---@param value any
---@return integer 列表长度
function _M.BattleListPushRight(addr_db, key, uid, value)
    local value_str = jencode(value)
    local base64_str = crypt.base64encode(value_str)
    local res, err = redis_call(addr_db, "RPUSH", key .. uid, base64_str)
    if err then
        moon.error("ListPushRight failed:" .. tostring(err) .. uid .. " value" .. value_str)
    end
    return res
end

---@param addr_db integer
---@param key string
---@return any 弹出的元素
function _M.BattleListPopLeft(addr_db, key, uid)
    local res, err = redis_call(addr_db, "LPOP", key .. uid)
    if err then
        moon.error("ListPopLeft failed:" .. tostring(err) .. uid)
    end
    if res then
        local value_str = crypt.base64decode(res)
        local value = jdecode(value_str)
        return value
    end
    return nil
end

---@param addr_db integer
---@param key string
---@param start integer 开始索引（0为第一个元素）
---@param stop integer 结束索引（-1为最后一个元素）
---@return table 元素列表
function _M.BattleListRange(addr_db, key, uid, start, stop)
    local res, err = redis_call(addr_db, "LRANGE", key .. uid, start, stop)
    if err then
        moon.error("ListRange failed:" .. tostring(err) .. uid)
    end
    if res then
        for i = 1, #res do
            local value_str = crypt.base64decode(res[i])
            local value = jdecode(value_str)
            res[i] = value
        end
    end
    return res
end

---@param addr_db integer
---@param key string
---@return integer 列表长度
function _M.BattleListLen(addr_db, key, uid)
    local res, err = redis_call(addr_db, "LLEN", key .. uid)
    if err then
        moon.error("ListLen failed:" .. tostring(err) .. uid)
    end
    return res
end

---@param addr_db integer
---@param key string
function _M.BattleDeleteEmptyList(addr_db, key, uid)
    -- Lua脚本：检查列表是否为空，为空则删除
    local script = [[
        local len = redis.call('LLEN', KEYS[1])
        if len == 0 then
            return redis.call('DEL', KEYS[1])
        end
        return 0
    ]]

    local res, err = redis_send(addr_db, "EVAL", script, 1, key .. uid)
    if err then
        moon.error("DeleteEmptyList failed:" .. tostring(err) .. uid)
    end
end

-- 段位数据
function _M.loadgradeinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.grades WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBGradePlayerData", pbdata)
        return tmp_data
    end
    -- moon.error("loadgradeinfo failed", uid, err)
    return nil
end

function _M.savegradeinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBGradePlayerData", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.grades (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

-- 充值数据
function _M.loadbillinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.bills WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBBillData", pbdata)
        return tmp_data
    end
    -- moon.error("loadgradeinfo failed", uid, err)
    return nil
end

function _M.savebillinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBBillData", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.bills (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.getmaxorderid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(orderid) as max_order_id FROM mgame.bill_order;")
    if err then
        error("getmaxbillorderid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_order_id) or 0
    end
    return 0
end

function _M.addbillorder(addr, order_info)
    assert(order_info)

    local cmd = string.format([[
        INSERT INTO mgame.bill_order (orderid, transid, steamid, uid, bill_id, bill_num,
        bill_amount, create_ts, is_sanbox, state, update_ts, bill_demo)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d);
    ]], order_info.orderid, order_info.transid, order_info.steamid, order_info.uid, order_info.bill_id,
        order_info.bill_num, order_info.bill_amount, order_info.create_ts, order_info.is_sanbox, order_info.state,
        moon.time(), order_info.bill_demo or 0)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("addbillorder err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            moon.debug(string.format("addbillorder res = %s", json.pretty_encode(res)))
            return res.affected_rows
        end
    end
end

function _M.updatebillorderstate(addr, orderid, before_state, update_state, need_ret)
    local cmd = string.format([[
        UPDATE mgame.bill_order SET update_ts = %d, state = %d WHERE orderid = %d and state = %d;
    ]], moon.time(), update_state, orderid, before_state)

    if need_ret then
        local res, err = moon.call("lua", addr, cmd)
        if err then
            moon.error(string.format("updatebillorderstate err = %s", json.pretty_encode(err)))
            return 0
        else
            if res then
                moon.debug(string.format("updatebillorderstate res = %s", json.pretty_encode(res)))
                return res.affected_rows
            end
        end
        return 0
    else
        moon.send("lua", addr, cmd)
    end

    return 0
end

function _M.loadbillorder(addr, orderid)
    local cmd = string.format([[
        SELECT orderid, transid, steamid, uid, bill_id, bill_num,
        bill_amount, create_ts, is_sanbox, state, bill_demo FROM mgame.bill_order WHERE orderid = %d;
    ]], orderid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res == 1 then
        return res[1]
    end
    moon.error("loadbillorder failed", orderid, err)
    return nil
end

-- 对账查询: 指定玩家全部在途订单(state IN (0=WAIT, 1=PAID)),
-- 不依赖 bills.on_order_id 指针——指针/内存名单丢失造成的孤儿单靠它找回
function _M.loadprocessingbillorders(addr, uid, min_create_ts)
    local cmd = string.format([[
        SELECT orderid, transid, steamid, uid, bill_id, bill_num,
        bill_amount, create_ts, is_sanbox, state, bill_demo FROM mgame.bill_order
        WHERE uid = %d AND state IN (%d, %d) AND create_ts >= %d
        ORDER BY create_ts;
    ]], uid, BillDef.orderStatus.WAIT, BillDef.orderStatus.PAID, min_create_ts)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error("loadprocessingbillorders failed", uid, err)
        return nil
    end
    return res or {}
end

-- 对账查询: 指定玩家已完成订单(state=2, DONE)的累充总额(分), 登录自愈对账的权威源
-- 注意: 退款单(state=5)不在SUM内; 账本大于该值是合法状态(现有口径退款不追回累充), 消费侧只单向补不退
function _M.sumdonebillorderamount(addr, uid)
    local cmd = string.format([[
        SELECT IFNULL(SUM(bill_amount), 0) AS order_total FROM mgame.bill_order WHERE uid = %d AND state = %d;
    ]], uid, BillDef.orderStatus.DONE)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error("sumdonebillorderamount failed", uid, err)
        return nil
    end
    if res and #res == 1 then
        return tonumber(res[1].order_total) or 0
    end
    return 0
end

local AUCTION_WAIT_MAIL_KEY = "auction_wait_mail"

function _M.RedisGetAuctionWaitMail(addr_db_redis, uid, auction_id, price)
    local key_str = tostring(auction_id) .. "_" .. tostring(price)
    local res, err = redis_call(addr_db_redis, "HGET", AUCTION_WAIT_MAIL_KEY .. uid, key_str)
    if err then
        moon.error("RedisGetAuctionWaitMail failed:", uid, auction_id, price, tostring(err))
        return nil
    end
    if type(res) == "string" and #res > 0 then
        local ok, mail_data = pcall(json.decode, res)
        if ok and mail_data ~= json.null and type(mail_data) == "table" then
            return mail_data
        end
        moon.error("RedisGetAuctionWaitMail decode failed:", uid, auction_id, price, tostring(mail_data))
    end
    return nil
end

function _M.RedisDelAuctionWaitMail(addr_db_redis, uid, auction_id, price)
    local key_str = tostring(auction_id) .. "_" .. tostring(price)
    redis_send(addr_db_redis, "HDEL", AUCTION_WAIT_MAIL_KEY .. uid, key_str)
end

function _M.RedisDelAuctionWaitMailSync(addr_db_redis, uid, auction_id, price)
    local key_str = tostring(auction_id) .. "_" .. tostring(price)
    local res, err = redis_call(addr_db_redis, "HDEL", AUCTION_WAIT_MAIL_KEY .. uid, key_str)
    if err then
        moon.error(string.format("RedisDelAuctionWaitMailSync failed uid=%s auction_id=%s price=%s err=%s",
            tostring(uid), tostring(auction_id), tostring(price), tostring(err)))
        return -1
    end
    return tonumber(res) or 0
end

function _M.RedisGetAllAuctionWaitMails(addr_db_redis, uid)
    local res, err = redis_call(addr_db_redis, "HGETALL", AUCTION_WAIT_MAIL_KEY .. uid)
    if err then
        moon.error("RedisGetAllAuctionWaitMails failed:", uid, tostring(err))
        return {}
    end
    local mails = {}
    if type(res) == "table" and #res > 0 then
        for i = 1, #res, 2 do
            local key_str = res[i]
            local raw_val = res[i + 1]
            if key_str and type(raw_val) == "string" and #raw_val > 0 then
                local ok, mail_data = pcall(json.decode, raw_val)
                if ok and mail_data ~= json.null and type(mail_data) == "table" then
                    mails[key_str] = mail_data
                else
                    moon.error("RedisGetAllAuctionWaitMails decode failed:", uid, key_str, tostring(mail_data))
                end
            end
        end
    end
    return mails
end

function _M.RedisDelAllAuctionWaitMails(addr_db_redis, uid)
    redis_send(addr_db_redis, "DEL", AUCTION_WAIT_MAIL_KEY .. uid)
end

function _M.RedisSetAuctionWaitMail(addr_db_redis, wait_data)
    local key_str = tostring(wait_data.auction_id) .. "_" .. tostring(wait_data.price)
    local tmp = {}
    table.insert(tmp, key_str)
    table.insert(tmp, json.encode(wait_data))
    local res, err = redis_call(addr_db_redis, "HSET", AUCTION_WAIT_MAIL_KEY .. wait_data.uid, table.unpack(tmp))
    if err then
        moon.error(string.format("RedisSetAuctionWaitMail failed = %s, wait_data = %s",
            json.pretty_encode(err), json.pretty_encode(wait_data)))
        return nil
    end
    moon.debug(string.format("RedisSetAuctionWaitMail res = %s", res))
    return res
end

-- 任务数据
function _M.loadmissioninfo(addr, uid)
    local cmd = string.format([[
        SELECT linear_value, linear_json, period_value, period_json, achv_value, achv_json, activity_value, activity_json FROM mgame.missions WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pb_linear_data = crypt.base64decode(res[1].linear_value)
        local _, tmp_linear_data = protocol.decodewithname("PBLinearMissionInfo", pb_linear_data)
        local pb_period_data = crypt.base64decode(res[1].period_value)
        local _, tmp_period_data = protocol.decodewithname("PBPeriodMissionInfo", pb_period_data)
        local pb_achv_data = crypt.base64decode(res[1].achv_value)
        local _, tmp_achv_data = protocol.decodewithname("PBAchivementMissionInfo", pb_achv_data)
        local player_mission_info = {
            linear_info = tmp_linear_data,
            period_info = tmp_period_data,
            achivement_info = tmp_achv_data,
        }
        if res[1].activity_value and res[1].activity_value ~= "" then
            local pb_activity_data = crypt.base64decode(res[1].activity_value)
            local _, tmp_activity_data = protocol.decodewithname("PBActivityMissionInfo", pb_activity_data)
            player_mission_info.activity_info = tmp_activity_data
        end
        return player_mission_info
    end
    moon.error("loadmissioninfo failed", uid, err)
    return nil
end

function _M.savemissioninfo(addr, uid, linear_data, period_data, achv_data, activity_data)
    assert(linear_data and period_data and achv_data)

    local linear_data_str = jencode(linear_data)
    local _, pb_linear_data = protocol.encodewithname("PBLinearMissionInfo", linear_data)
    local pb_linear_value = crypt.base64encode(pb_linear_data)
    local period_data_str = jencode(period_data)
    local _, pb_period_data = protocol.encodewithname("PBPeriodMissionInfo", period_data)
    local pb_period_value = crypt.base64encode(pb_period_data)
    local achv_data_str = jencode(achv_data)
    local _, pb_achv_data = protocol.encodewithname("PBAchivementMissionInfo", achv_data)
    local pb_achv_value = crypt.base64encode(pb_achv_data)
    local activity_data_str = ""
    local pb_activity_value = ""
    if activity_data then
        activity_data_str = jencode(activity_data)
        local _, pb_activity_data = protocol.encodewithname("PBActivityMissionInfo", activity_data)
        pb_activity_value = crypt.base64encode(pb_activity_data)
    end
    local cmd = string.format([[
        INSERT INTO mgame.missions (uid, linear_value, linear_json, period_value, period_json, achv_value, achv_json, activity_value, activity_json)
        VALUES (%d, '%s', '%s', '%s', '%s', '%s', '%s', '%s', '%s')
        ON DUPLICATE KEY UPDATE linear_value = '%s', linear_json = '%s', period_value = '%s', period_json = '%s', achv_value = '%s', achv_json = '%s', activity_value = '%s', activity_json = '%s';
    ]], uid, pb_linear_value, linear_data_str, pb_period_value, period_data_str, pb_achv_value, achv_data_str,
        pb_activity_value, activity_data_str,
        pb_linear_value, linear_data_str, pb_period_value, period_data_str, pb_achv_value, achv_data_str,
        pb_activity_value, activity_data_str)

    return moon.send("lua", addr, cmd)
end

function _M.loaduseraweitem(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.aweitems WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBUserAweItems", pbdata)
        return tmp_data
    end
    print("loaduseraweitem failed", uid, err)
    return nil
end

function _M.saveuseraweitem(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBUserAweItems", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.aweitems (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

-- 简略战报数据前缀常量
local BATTLE_REPORT_SIMPLE_INFO = "battle_report_simple"

function _M.RedisGetBattleReportSimple(addr_db_redis, report_ids)
    local res, err = redis_call(addr_db_redis, "HMGET", BATTLE_REPORT_SIMPLE_INFO, table.unpack(report_ids))
    if err then
        error("RedisGetBattleReportSimple failed:" .. tostring(err))
        return {}
    end
    local report_infos = {}
    if res and #res > 0 then
        moon.warn(string.format("RedisGetBattleReportSimple res = %s", json.pretty_encode(res)))
        for i = 1, #res do
            report_infos[report_ids[i]] = res[i] or nil
        end
    end

    return report_infos
end

function _M.RedisSetBattleReportSimple(addr_db_redis, report_id, report_info)
    local tmp = {}
    table.insert(tmp, report_id)
    table.insert(tmp, report_info)
    redis_send(addr_db_redis, "HSET", BATTLE_REPORT_SIMPLE_INFO, table.unpack(tmp))
end

function _M.RedisDelBattleReportSimple(addr_db_redis, report_id)
    redis_send(addr_db_redis, "HDEL", BATTLE_REPORT_SIMPLE_INFO, report_id)
end

-- 历史战绩 V2 分队 Redis 缓存：battle_team:{match_id}:{squad_id}
local BATTLE_TEAM_KEY_PREFIX = "battle_team:"
local BATTLE_TEAM_TTL_ACTIVE = 7200
local BATTLE_TEAM_TTL_BACKFILL = 600

local function sql_escape_str(s)
    if type(s) ~= "string" then
        return ""
    end
    return (s:gsub("\\", "\\\\"):gsub("'", "\\'"):gsub("\0", ""):gsub("\r", "\\r"):gsub("\n", "\\n"):gsub("\26", "\\Z"))
end

function _M.GetBattleTeamKey(match_id, squad_id)
    return string.format("%s%d:%d", BATTLE_TEAM_KEY_PREFIX, math.tointeger(match_id) or 0, math.tointeger(squad_id) or 0)
end

function _M.RedisSetBattleTeamRoster(addr_db_redis, match_id, squad_id, roster_json, ttl)
    if not addr_db_redis or addr_db_redis == 0 or not match_id or match_id <= 0 then
        return
    end
    local key = _M.GetBattleTeamKey(match_id, squad_id or 0)
    redis_send(addr_db_redis, "HSET", key, "__roster", roster_json or "[]")
    redis_send(addr_db_redis, "EXPIRE", key, math.max(60, math.tointeger(ttl) or BATTLE_TEAM_TTL_ACTIVE))
end

function _M.RedisSetBattleTeamMember(addr_db_redis, match_id, squad_id, uid, brief_json, ttl)
    if not addr_db_redis or addr_db_redis == 0 or not match_id or match_id <= 0 or not uid or uid <= 0 then
        return
    end
    local key = _M.GetBattleTeamKey(match_id, squad_id or 0)
    redis_send(addr_db_redis, "HSET", key, tostring(uid), brief_json or "{}")
    redis_send(addr_db_redis, "EXPIRE", key, math.max(60, math.tointeger(ttl) or BATTLE_TEAM_TTL_ACTIVE))
end

function _M.RedisMarkBattleTeamEnded(addr_db_redis, match_id, squad_id, ttl)
    if not addr_db_redis or addr_db_redis == 0 or not match_id or match_id <= 0 then
        return
    end
    local key = _M.GetBattleTeamKey(match_id, squad_id or 0)
    redis_send(addr_db_redis, "HSET", key, "__ended", "1")
    redis_send(addr_db_redis, "EXPIRE", key, math.max(60, math.tointeger(ttl) or BATTLE_TEAM_TTL_ACTIVE))
end

function _M.RedisGetBattleTeamHash(addr_db_redis, match_id, squad_id)
    if not addr_db_redis or addr_db_redis == 0 or not match_id or match_id <= 0 then
        return nil
    end
    local key = _M.GetBattleTeamKey(match_id, squad_id or 0)
    local res, err = redis_call(addr_db_redis, "HGETALL", key)
    if err then
        moon.warn("RedisGetBattleTeamHash failed:", key, tostring(err))
        return nil
    end
    if not res or #res == 0 then
        return nil
    end
    local map = {}
    for i = 1, #res, 2 do
        local k = res[i]
        local v = res[i + 1]
        if k ~= nil and v ~= nil then
            map[tostring(k)] = v
        end
    end
    return map
end

function _M.addbattlereport(addr, report_id, uid, start_ts, report_data, cur_role_id, fall_down_cnt, chapter_id,
                            difficulty, season_id, match_id, squad_id, expected_team_size, brief_data)
    assert(report_id and uid and start_ts and report_data and cur_role_id and fall_down_cnt and chapter_id and difficulty)

    -- base64 编码后入库(与 battle_settle_info 一致): 规避战报 JSON 含单引号导致 SQL 语法错误
    local datavalue = crypt.base64encode(report_data)
    local brief_escaped = sql_escape_str(brief_data or "")
    -- 注意: 列名为 roleid(与线上表结构一致), 不是 cur_role_id
    local cmd = string.format([[
        INSERT INTO mgame.battle_report (report_id, uid, start_ts, report_data, roleid, fall_down_cnt, chapter_id, difficulty, season_id, match_id, squad_id, expected_team_size, brief_data)
        VALUES (%d, %d, %d, '%s', %d, %d, %d, %d, %d, %d, %d, %d, '%s');
    ]], report_id, uid, start_ts, datavalue, cur_role_id, fall_down_cnt, chapter_id, difficulty, season_id or 0,
        math.tointeger(match_id) or 0, math.tointeger(squad_id) or 0, math.tointeger(expected_team_size) or 1, brief_escaped)

    return moon.send("lua", addr, cmd)
end

-- 历史战绩 V2 老数据异步回填窄列 brief_data（仅当原值为空且 JSON <= 512B 时单行更新，非阻塞）
function _M.updatebattlereport_brief(addr, report_id, brief_data)
    local rid = math.tointeger(report_id) or 0
    if not addr or addr == 0 or rid <= 0 or type(brief_data) ~= "string" or #brief_data == 0 or #brief_data > 512 then
        return
    end
    local brief_escaped = sql_escape_str(brief_data)
    local cmd = string.format([[
        UPDATE mgame.battle_report
        SET brief_data = '%s'
        WHERE report_id = %d AND brief_data = '';
    ]], brief_escaped, rid)
    return moon.send("lua", addr, cmd)
end

-- 历史战绩 V2 列表窄列查询（严禁 SELECT report_data，固定取近 20 场以同时算出 total_count/win_count）
function _M.getbattlereportlist_brief(addr, uid, chapter_id, difficulty, season_id)
    local chapter_min, chapter_max = 0, 0
    if chapter_id and chapter_id > 0 then
        chapter_min = math.floor((chapter_id - 1) / 1000) * 1000 + 1
        chapter_max = chapter_min + 999
    end

    local cmd = string.format([[
        SELECT report_id, uid, start_ts, roleid, fall_down_cnt, chapter_id, difficulty, season_id, match_id, squad_id, expected_team_size, brief_data
        FROM mgame.battle_report
        WHERE uid = %d
          AND (%d = 0 OR chapter_id BETWEEN %d AND %d)
          AND (%d = 0 OR difficulty = %d)
          AND (%d = 0 OR season_id = %d)
        ORDER BY start_ts DESC, report_id DESC
        LIMIT 20;]],
        uid,
        chapter_min, chapter_min, chapter_max,
        difficulty or 0, difficulty or 0,
        season_id or 0, season_id or 0)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error("getbattlereportlist_brief failed:", uid, tostring(err))
        return {}
    end
    return res or {}
end

-- Redis 未命中时按 (match_id, squad_id) 走 idx_match_squad 回查（最多 4 行，禁止 SELECT report_data）
function _M.getbattlereports_by_match_squad(addr, match_id, squad_id)
    if not match_id or match_id <= 0 then
        return {}
    end
    local cmd = string.format([[
        SELECT report_id, uid, start_ts, roleid, brief_data
        FROM mgame.battle_report
        WHERE match_id = %d AND squad_id = %d
        LIMIT 4;]],
        math.tointeger(match_id) or 0, math.tointeger(squad_id) or 0)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error("getbattlereports_by_match_squad failed:", match_id, squad_id, tostring(err))
        return {}
    end
    return res or {}
end

-- 按 report_id 单主键懒加载完整战报 JSON（兼容历史明文 JSON 与 base64 编码）
function _M.getbattlereport_by_id(addr, report_id)
    local cmd = string.format([[
        SELECT report_id, uid, start_ts, chapter_id, difficulty, match_id, squad_id, report_data
        FROM mgame.battle_report
        WHERE report_id = %d
        LIMIT 1;]],
        math.tointeger(report_id) or 0)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or #res == 0 then
        if err then
            moon.error("getbattlereport_by_id failed:", report_id, tostring(err))
        end
        return nil
    end
    local row = res[1]
    local raw = row.report_data
    if raw and raw:sub(1, 1) ~= "{" then
        local ok, decoded = pcall(crypt.base64decode, raw)
        if ok and decoded then
            raw = decoded
        else
            moon.warn("getbattlereport_by_id base64decode failed, report_id:", row.report_id, "uid:", row.uid, decoded)
        end
    end
    row.report_data = raw
    return row
end

-- 老数据缺少 report_data.ext 时按 report_id 单主键回退查 battle_settle_info
function _M.getsettleinfo_by_id(addr, report_id)
    local cmd = string.format([[
        SELECT settle_info
        FROM mgame.battle_settle_info
        WHERE report_id = %d
        LIMIT 1;]],
        math.tointeger(report_id) or 0)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or #res == 0 then
        return nil
    end
    local raw = res[1].settle_info
    if not raw or raw == "" then
        return nil
    end
    if raw:sub(1, 1) ~= "{" then
        local ok_b, decoded = pcall(crypt.base64decode, raw)
        if ok_b and decoded then
            raw = decoded
        end
    end
    local ok_j, tbl = pcall(jdecode, raw)
    if ok_j and type(tbl) == "table" then
        return tbl
    end
    return nil
end

-- chapter_id: 千段区间筛选, 传 1-1000 内任意值查 1-1000, 传 1001-2000 内任意值查 1001-2000, 以此类推; 0 = 不筛选
-- difficulty/season_id: 筛选条件, 0 = 不筛选
function _M.getbattlereports(addr, uid, start_idx, end_idx, chapter_id, difficulty, season_id)
    -- start_idx: 起始索引（从0开始）
    -- end_idx: 结束索引
    -- 实际查询数量 = end_idx - start_idx + 1
    local limit_num = end_idx - start_idx + 1

    -- 章节千段区间: 1-1000, 1001-2000, ...
    local chapter_min, chapter_max = 0, 0
    if chapter_id and chapter_id > 0 then
        chapter_min = math.floor((chapter_id - 1) / 1000) * 1000 + 1
        chapter_max = chapter_min + 999
    end

    local cmd = string.format([[
        SELECT report_id, uid, start_ts, report_data FROM mgame.battle_report
        WHERE uid = %d
          AND (%d = 0 OR chapter_id BETWEEN %d AND %d)
          AND (%d = 0 OR difficulty = %d)
          AND (%d = 0 OR season_id = %d)
        ORDER BY start_ts DESC, report_id DESC LIMIT %d OFFSET %d;]],
        uid,
        chapter_min, chapter_min, chapter_max,
        difficulty or 0, difficulty or 0,
        season_id or 0, season_id or 0,
        limit_num, start_idx)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        error("getbattlereports failed:" .. tostring(err))
        return {}
    end
    local report_infos = {}
    if res and #res > 0 then
        for i = 1, #res do
            -- 协议 map<int64, string>: value 必须是战报数据字符串, 不能塞整行记录 table
            -- 新数据为 base64(以'e'开头,'{'的base64前缀), 旧数据为明文 JSON(以'{'开头), 读取时兼容两种
            local raw = res[i].report_data
            if raw and raw:sub(1, 1) ~= "{" then
                -- base64decode对非法输入不是返回nil而是直接error,
                -- 脏行/截断数据会让整个战报列表请求被打挂, 必须pcall兜底,
                -- 解码失败时原样返回(退回base64入库前的行为)
                local ok, decoded = pcall(crypt.base64decode, raw)
                if ok and decoded then
                    raw = decoded
                else
                    -- 留痕: 不打挂请求, 但记录哪条战报解不开, 便于事后定位脏行
                    moon.warn("getbattlereports base64decode failed, report_id:", res[i].report_id, "uid:", res[i].uid, decoded)
                end
            end
            report_infos[res[i].report_id] = raw
        end
    else
        moon.error("getbattlereports failed", uid, err)
    end
    return report_infos
end

function _M.addsettleinfo(addr, report_id, uid, start_ts, settle_info)
    moon.info("addsettleinfo report_id ", report_id)
    assert(report_id and uid and start_ts and settle_info)

    local data_str = jencode(settle_info)
    local datavalue = crypt.base64encode(data_str)
    local cmd = string.format([[
        INSERT INTO mgame.battle_settle_info (report_id, uid, start_ts, settle_info)
        VALUES (%d, %d, %d, '%s');
    ]], report_id, uid, start_ts, datavalue)

    return moon.send("lua", addr, cmd)
end

-- 赛季通行证
function _M.loadseasonpassinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.seasonpass WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBSeasonPassPlayerData", pbdata)
        return tmp_data
    end
    -- moon.error("loadseasonpassinfo failed", uid, err)
    return nil
end

function _M.saveseasonpassinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBSeasonPassPlayerData", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.seasonpass (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.getmaxseasonid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(season_id) as season_id FROM mgame.season_server_data;")
    if err then
        error("getmaxseasonid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].season_id) or 0
    end
    return 0
end

function _M.setseasonserverdata(addr, season_id, start_ts, end_ts)
    local cmd = string.format([[
        INSERT INTO mgame.season_server_data (season_id, start_ts, end_ts)
        VALUES (%d, %d, %d);
    ]], season_id, start_ts, end_ts)

    return moon.send("lua", addr, cmd)
end

-- 赛季数据
function _M.loadseasonsinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.seasons WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if not res or res.badresult then
        return nil, res or { code = "NO_RESPONSE" }
    end
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBSeasonPlayerData", pbdata)
        return tmp_data
    end
    -- moon.error("loadseasonsinfo failed", uid, err)
    return nil
end

function _M.saveseasonsinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBSeasonPlayerData", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.seasons (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.loadskintradeinfo(addr, uid)
    local cmd = string.format([[
        SELECT value, json FROM mgame.skintrades WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].value)
        local _, tmp_data = protocol.decodewithname("PBSelfSkinTradeInfo", pbdata)
        return tmp_data
    end
    print("loadskintradeinfo failed", uid, err)
    return nil
end

function _M.saveskintradeinfo(addr, uid, data)
    assert(data)

    local data_str = jencode(data)
    local _, pbdata = protocol.encodewithname("PBSelfSkinTradeInfo", data)
    local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.skintrades (uid, value, json)
        VALUES (%d, '%s', '%s')
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s';
    ]], uid, pbvalue, data_str, pbvalue, data_str)

    return moon.send("lua", addr, cmd)
end

function _M.getmaxskintradeid(addr)
    local res, err = moon.call("lua", addr,
        "SELECT MAX(skin_trade_id) as max_skin_trade_id FROM mgame.skin_trade_product;")
    if err then
        error("getmaxskintradeid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_skin_trade_id) or 0
    end
    return 0
end

function _M.addskintradeproduct(addr, product_data, condition1, condition2, condition3, condition4, condition5)
    -- local item_data_str = jencode(product_data.item_data)
    -- local _, pbdata = protocol.encodewithname("PBItemData", product_data.item_data)
    -- local pbvalue = crypt.base64encode(pbdata)
    local cmd = string.format([[
        INSERT INTO mgame.skin_trade_product (skin_trade_id, config_id, total_num, seller_uid, beg_ts, end_ts,
        single_price, sale_num, now_num, condition1, condition2,
        condition3, condition4, condition5, state, uniqid)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d, %d);
    ]], product_data.skin_trade_id, product_data.config_id, product_data.total_num,
        product_data.seller_uid, product_data.beg_ts, product_data.end_ts,
        product_data.skin_trade_data.single_price, product_data.skin_trade_data.sale_num,
        product_data.skin_trade_data.now_num, condition1, condition2, condition3, condition4, condition5,
        product_data.state, product_data.uniqid)

    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("addskintradeproduct err = %s", json.pretty_encode(err)))
        return 0
    else
        if res then
            moon.debug(string.format("addskintradeproduct res = %s", json.pretty_encode(res)))
            return res.affected_rows
        end
    end
end

function _M.getskintradeproductwithnum(addr, start_trade_id, state, num)
    local cmd = string.format([[
        SELECT skin_trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state, uniqid FROM mgame.skin_trade_product WHERE skin_trade_id >= %d AND state = %d ORDER BY skin_trade_id LIMIT %d;
    ]], start_trade_id, state, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintradeproductwithnum err = %s", json.pretty_encode(err)))
        return nil
    end

    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local skin_trade_product = SkinTradeDef.newSkinTradeProductBaseData()
            skin_trade_product.skin_trade_id = res[i].skin_trade_id
            skin_trade_product.config_id = res[i].config_id
            skin_trade_product.total_num = res[i].total_num
            skin_trade_product.seller_uid = res[i].seller_uid
            skin_trade_product.beg_ts = res[i].beg_ts
            skin_trade_product.end_ts = res[i].end_ts
            skin_trade_product.state = res[i].state
            skin_trade_product.skin_trade_data.single_price = res[i].single_price
            skin_trade_product.skin_trade_data.sale_num = res[i].sale_num
            skin_trade_product.skin_trade_data.now_num = res[i].now_num
            skin_trade_product.uniqid = res[i].uniqid

            table.insert(ret, skin_trade_product)
        end
        return ret
    end
    moon.error("getskintradeproductwithnum failed", start_trade_id, num, err)
    return nil
end

function _M.getskintradeproductwithids(addr, trade_ids)
    local where_str = ""
    if #trade_ids == 1 then
        where_str = "skin_trade_id = " .. trade_ids[1] .. " AND state=" .. SkinTradeDef.StateType.ON_SALE
    else
        where_str = "skin_trade_id IN ("
        for i = 1, #trade_ids do
            where_str = where_str .. trade_ids[i]
            if i < #trade_ids then
                where_str = where_str .. ","
            end
        end
        where_str = where_str .. ") AND state=" .. SkinTradeDef.StateType.ON_SALE
    end

    local cmd = string.format([[
        SELECT skin_trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state, uniqid FROM mgame.skin_trade_product WHERE %s;
    ]], where_str)
    moon.debug(string.format("getskintradeproductwithids cmd = %s", cmd))
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintradeproductwithids err = %s", json.pretty_encode(err)))
        return nil
    end
    moon.debug(string.format("getskintradeproductwithids res = %s", json.pretty_encode(res)))
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local skin_trade_product = SkinTradeDef.newSkinTradeProductBaseData()
            skin_trade_product.skin_trade_id = res[i].skin_trade_id
            skin_trade_product.config_id = res[i].config_id
            skin_trade_product.total_num = res[i].total_num
            skin_trade_product.seller_uid = res[i].seller_uid
            skin_trade_product.beg_ts = res[i].beg_ts
            skin_trade_product.end_ts = res[i].end_ts
            skin_trade_product.state = res[i].state
            skin_trade_product.skin_trade_data.single_price = res[i].single_price
            skin_trade_product.skin_trade_data.sale_num = res[i].sale_num
            skin_trade_product.skin_trade_data.now_num = res[i].now_num
            skin_trade_product.uniqid = res[i].uniqid

            table.insert(ret, skin_trade_product)
        end
        return ret
    end
    moon.error("getskintradeproductwithids failed", where_str, err)
    return nil
end

function _M.getskintradeproduct(addr, where_data, num)
    local where_str = ""
    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "skin_trade_id" or field == "config_id" or field == "seller_uid"
                or field == "beg_ts" or field == "end_ts" or field == "single_price"
                or field == "sale_num" or field == "now_num" or field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("getskintradeproduct: unknown field '%s', skipping", field)
                return false
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. table.concat(where_fields, " AND ")
    end

    local cmd = string.format([[
        SELECT skin_trade_id, config_id, total_num, seller_uid, beg_ts, end_ts, single_price, sale_num, now_num, state, uniqid FROM mgame.skin_trade_product WHERE %s LIMIT %d;
    ]], where_str, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintradeproduct err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local skin_trade_product = SkinTradeDef.newSkinTradeProductBaseData()
            skin_trade_product.skin_trade_id = res[i].skin_trade_id
            skin_trade_product.config_id = res[i].config_id
            skin_trade_product.total_num = res[i].total_num
            skin_trade_product.seller_uid = res[i].seller_uid
            skin_trade_product.beg_ts = res[i].beg_ts
            skin_trade_product.end_ts = res[i].end_ts
            skin_trade_product.state = res[i].state
            skin_trade_product.skin_trade_data.single_price = res[i].single_price
            skin_trade_product.skin_trade_data.sale_num = res[i].sale_num
            skin_trade_product.skin_trade_data.now_num = res[i].now_num
            skin_trade_product.uniqid = res[i].uniqid

            table.insert(ret, skin_trade_product)
        end
        return ret
    end
    -- moon.error("getskintradeproduct failed", where_str, err)
    return nil
end

function _M.updateskintradeproductwithids(addr, trade_ids, where_data, update_data)
    if not update_data or type(update_data) ~= "table" then
        moon.error("updateskintradeproductwithids: update_data should be a table")
        return false
    end

    local where_str = "skin_trade_id IN ("
    for i = 1, #trade_ids do
        where_str = where_str .. trade_ids[i]
        if i < #trade_ids then
            where_str = where_str .. ","
        end
    end
    where_str = where_str .. ") "

    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("updateskintradeproductwithids: unknown field '%s', skipping", field)
                return false
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. " AND " .. table.concat(where_fields, " AND ")
    end

    local update_fields = {}
    for field, value in pairs(update_data) do
        if field == "beg_ts" or field == "end_ts" or field == "single_price" or field == "sale_num"
            or field == "now_num" or field == "state" or field == "condition1" or field == "condition2"
            or field == "condition3" or field == "condition4" or field == "condition5" then
            -- 数值型字段
            table.insert(update_fields, string.format("%s = %d", field, value))
        else
            -- 对于未知字段，可以选择忽略或报错
            moon.error("updateskintradeproductwithids: unknown field '%s', skipping", field)
        end
    end
    if #update_fields == 0 then
        moon.error("updateskintradeproductwithids: no valid fields to update")
        return false
    end

    local cmd = string.format([[
        UPDATE mgame.skin_trade_product SET %s WHERE %s;
    ]], table.concat(update_fields, ", "), where_str)

    return moon.send("lua", addr, cmd)
end

function _M.updateskintradeproduct(addr, skin_trade_id, where_data, update_data, need_ret)
    if not update_data or type(update_data) ~= "table" then
        moon.error("updateskintradeproduct: update_data should be a table")
        return 0
    end

    local where_str = string.format("skin_trade_id = %d", skin_trade_id)

    local where_fields = {}
    if where_data then
        for field, value in pairs(where_data) do
            if field == "state" then
                -- 数值型字段
                table.insert(where_fields, string.format("%s = %d", field, value))
            else
                -- 对于未知字段，可以选择忽略或报错
                moon.error("updateskintradeproduct: unknown field '%s', skipping", field)
                return 0
            end
        end
    end
    if #where_fields > 0 then
        where_str = where_str .. " AND " .. table.concat(where_fields, " AND ")
    end

    local update_fields = {}
    for field, value in pairs(update_data) do
        if field == "beg_ts" or field == "end_ts" or field == "single_price" or field == "sale_num"
            or field == "now_num" or field == "state" or field == "condition1" or field == "condition2"
            or field == "condition3" or field == "condition4" or field == "condition5" then
            -- 数值型字段
            table.insert(update_fields, string.format("%s = %d", field, value))
        else
            -- 对于未知字段，可以选择忽略或报错
            moon.error("updateskintradeproduct: unknown field '%s', skipping", field)
        end
    end
    if #update_fields == 0 then
        moon.error("updateskintradeproduct: no valid fields to update")
        return 0
    end

    local cmd = string.format([[
        UPDATE mgame.skin_trade_product SET %s WHERE %s;
    ]], table.concat(update_fields, ", "), where_str)
    if need_ret then
        local res, err = moon.call("lua", addr, cmd)
        if err then
            moon.error(string.format("updateskintradeproduct err = %s", json.pretty_encode(err)))
            return 0
        else
            if res then
                moon.debug(string.format("updateskintradeproduct res = %s", json.pretty_encode(res)))
                return res.affected_rows
            end
        end
        return 0
    else
        moon.send("lua", addr, cmd)
        return 0
    end
end

function _M.updateskintraderecord(addr, record_data, condition1, condition2, condition3, condition4, condition5)
    assert(record_data)
    moon.debug(string.format("updateskintraderecord: %s", json.pretty_encode(record_data)))

    local now_total_num = 0
    if record_data.price_to_num then
        for price, value in pairs(record_data.price_to_num) do
            now_total_num = now_total_num + value.now_num
        end
    end
    local cmd = string.format([[
        INSERT INTO mgame.skin_trade_record (skin_trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %f, %d, %d, %d, %d, %d, %d, %d, %d)
        ON DUPLICATE KEY UPDATE sale_num = VALUES(sale_num), sale_total_price = VALUES(sale_total_price), last_deal_price = VALUES(last_deal_price), update_ts = VALUES(update_ts), yes_sale_num = VALUES(yes_sale_num), yes_sale_total_price = VALUES(yes_sale_total_price), yes_average_price = VALUES(yes_average_price), min_price = VALUES(min_price), min_price_num = VALUES(min_price_num), now_total_num = VALUES(now_total_num), condition1 = VALUES(condition1), condition2 = VALUES(condition2), condition3 = VALUES(condition3), condition4 = VALUES(condition4), condition5 = VALUES(condition5);
    ]], record_data.skin_trade_config_id, record_data.sale_num, record_data.sale_total_price, record_data
        .last_deal_price,
        record_data.update_ts, record_data.yes_sale_num, record_data.yes_sale_total_price, record_data.yes_average_price,
        record_data.min_price, record_data.min_price_num, now_total_num, condition1, condition2, condition3, condition4,
        condition5)
    -- moon.debug(cmd)

    -- 方案4:仅 updateskintraderecord 走 moon.call + POOL_EMPTY 重试,其他 DB 操作保持原样
    -- 改 moon.send -> moon.call 是为了拿到错误码;单次调用阻塞可接受(调用点都在 manager 定时器或一次性启动流程)
    return _M._call_with_pool_retry(addr, cmd, 3, "updateskintraderecord")
end

function _M.updateskintraderecordlist(addr, record_data_list, conditions_list)
    if not record_data_list or #record_data_list == 0 then
        return true
    end
    assert(#record_data_list == #conditions_list, "updateskintraderecordlist: list length mismatch")

    local total = #record_data_list
    local offset = 1
    local any_fail = false

    while offset <= total do
        local chunk_end = math.min(offset + UPDATERECORD_BATCH_SIZE - 1, total)
        local values_parts = {}

        for i = offset, chunk_end do
            local rd = record_data_list[i]
            local c = conditions_list[i]
            local now_total_num = 0
            if rd.price_to_num then
                for _, v in pairs(rd.price_to_num) do
                    now_total_num = now_total_num + v.now_num
                end
            end
            table.insert(values_parts, string.format(
                "(%d, %d, %d, %d, %d, %d, %d, %f, %d, %d, %d, %d, %d, %d, %d, %d)",
                rd.skin_trade_config_id, rd.sale_num, rd.sale_total_price, rd.last_deal_price,
                rd.update_ts, rd.yes_sale_num, rd.yes_sale_total_price, rd.yes_average_price,
                rd.min_price, rd.min_price_num, now_total_num,
                c[1], c[2], c[3], c[4], c[5]))
        end

        local cmd = string.format([[
            INSERT INTO mgame.skin_trade_record (skin_trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5)
            VALUES %s
            ON DUPLICATE KEY UPDATE
              sale_num = VALUES(sale_num),
              sale_total_price = VALUES(sale_total_price),
              last_deal_price = VALUES(last_deal_price),
              update_ts = VALUES(update_ts),
              yes_sale_num = VALUES(yes_sale_num),
              yes_sale_total_price = VALUES(yes_sale_total_price),
              yes_average_price = VALUES(yes_average_price),
              min_price = VALUES(min_price),
              min_price_num = VALUES(min_price_num),
              now_total_num = VALUES(now_total_num),
              condition1 = VALUES(condition1),
              condition2 = VALUES(condition2),
              condition3 = VALUES(condition3),
              condition4 = VALUES(condition4),
              condition5 = VALUES(condition5);
        ]], table.concat(values_parts, ","))

        -- 批量也走重试,任一 chunk 失败不影响已成功的
        local res, err = _M._call_with_pool_retry(addr, cmd, 3, "updateskintraderecordlist")
        if err then
            any_fail = true
        end

        offset = chunk_end + 1
    end

    return not any_fail
end

function _M.getskintraderecordwithids(addr, ids, sort_describe)
    local where_str = "skin_trade_config_id IN ("
    for i = 1, #ids do
        where_str = where_str .. ids[i]
        if i < #ids then
            where_str = where_str .. ","
        end
    end
    where_str = where_str .. ")"

    local cmd = string.format([[
        SELECT skin_trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.skin_trade_record WHERE %s ORDER BY %s;
    ]], where_str, sort_describe)
    moon.debug(cmd)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintraderecordwithids err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local skin_trade_records = {}
        for i = 1, #res do
            local record = SkinTradeDef.newSkinTradeSearchSimpleData()
            record.config_id = res[i].skin_trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(skin_trade_records, record)
        end
        return skin_trade_records
    end
    moon.error("getskintraderecordwithids failed", where_str, err)
    return nil
end

function _M.getskintraderecordswithconditions(addr, condition1, condition2, condition3, condition4, condition5
    , sort_describe, start_idx, num)
    local where_str = "WHERE "
    if condition1 > 0 then
        where_str = where_str .. string.format("condition1=%d", condition1)
    end
    if condition2 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition2=%d", condition2)
    end
    if condition3 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition3 = %d", condition3)
    end
    if condition4 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition4 = %d", condition4)
    end
    if condition5 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition5 = %d", condition5)
    end

    if where_str == "WHERE " then
        where_str = ""
    end

    local cmd = string.format([[
        SELECT skin_trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.skin_trade_record %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    moon.debug(cmd)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintraderecordswithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    moon.debug(string.format("getskintraderecordswithconditions res = %s", json.pretty_encode(res)))
    if res and #res > 0 then
        local skin_trade_records = {}
        for i = 1, #res do
            local record = SkinTradeDef.newSkinTradeSearchSimpleData()
            record.config_id = res[i].skin_trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(skin_trade_records, record)
        end
        return skin_trade_records
    end
    moon.error("getskintraderecordswithconditions failed", where_str, err)
    return nil
end

function _M.getskintraderecordsonsale(addr, condition1, condition2, condition3, condition4, condition5
    , sort_describe, start_idx, num)
    local where_str = "WHERE "
    if condition1 > 0 then
        where_str = where_str .. string.format("condition1=%d", condition1)
    end
    if condition2 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition2=%d", condition2)
    end
    if condition3 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition3 = %d", condition3)
    end
    if condition4 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition4 = %d", condition4)
    end
    if condition5 > 0 then
        if where_str ~= "WHERE " then
            where_str = where_str .. " AND "
        end
        where_str = where_str .. string.format("condition5 = %d", condition5)
    end

    if where_str == "WHERE " then
        where_str = "WHERE min_price_num > 0 AND now_total_num > 0"
    else
        where_str = where_str .. " AND min_price_num > 0 AND now_total_num > 0"
    end

    local cmd = string.format([[
        SELECT skin_trade_config_id, last_deal_price, yes_average_price, min_price, min_price_num, now_total_num FROM mgame.skin_trade_record %s ORDER BY %s LIMIT %d OFFSET %d;
    ]], where_str, sort_describe, num, start_idx)
    moon.debug(cmd)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintraderecordswithconditions err = %s", json.pretty_encode(err)))
        return nil
    end
    moon.debug(string.format("getskintraderecordswithconditions res = %s", json.pretty_encode(res)))
    if res and #res > 0 then
        local skin_trade_records = {}
        for i = 1, #res do
            local record = SkinTradeDef.newSkinTradeSearchSimpleData()
            record.config_id = res[i].skin_trade_config_id
            record.min_price = res[i].min_price
            record.last_deal_price = res[i].last_deal_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            table.insert(skin_trade_records, record)
        end
        return skin_trade_records
    end
    moon.error("getskintraderecordswithconditions failed", where_str, err)
    return nil
end

function _M.getskintraderecordseq(addr, start_config_id, num)
    local cmd = string.format([[
        SELECT skin_trade_config_id, sale_num, sale_total_price, last_deal_price, update_ts, yes_sale_num, yes_sale_total_price, yes_average_price, min_price, min_price_num, now_total_num, condition1, condition2, condition3, condition4, condition5 FROM mgame.skin_trade_record WHERE skin_trade_config_id > %d ORDER BY skin_trade_config_id ASC LIMIT %d;
    ]], start_config_id, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintraderecordseq err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            local record = {}
            record.skin_trade_config_id = res[i].skin_trade_config_id
            record.sale_num = res[i].sale_num
            record.sale_total_price = res[i].sale_total_price
            record.last_deal_price = res[i].last_deal_price
            record.update_ts = res[i].update_ts
            record.yes_sale_num = res[i].yes_sale_num
            record.yes_sale_total_price = res[i].yes_sale_total_price
            record.yes_average_price = res[i].yes_average_price
            record.min_price = res[i].min_price
            record.min_price_num = res[i].min_price_num
            record.now_total_num = res[i].now_total_num
            record.condition1 = res[i].condition1
            record.condition2 = res[i].condition2
            record.condition3 = res[i].condition3
            record.condition4 = res[i].condition4
            record.condition5 = res[i].condition5
            table.insert(ret, record)
        end
        return ret
    end
    moon.error("getskintraderecordseq failed", start_config_id, num, err)
    return nil
end

function _M.getskintraderecordaveragepriceseq(addr, start_config_id, num)
    local cmd = string.format([[
        SELECT skin_trade_config_id, yes_average_price FROM mgame.skin_trade_record WHERE skin_trade_config_id > %d ORDER BY skin_trade_config_id ASC LIMIT %d;
    ]], start_config_id, num)
    local res, err = moon.call("lua", addr, cmd)
    if err then
        moon.error(string.format("getskintraderecordaveragepriceseq err = %s", json.pretty_encode(err)))
        return nil
    end
    if res and #res > 0 then
        local ret = {}
        for i = 1, #res do
            ret[res[i].skin_trade_config_id] = res[i].yes_average_price
        end
        return ret
    end
    moon.error("getskintraderecordaveragepriceseq failed", start_config_id, num, err)
    return nil
end

function _M.getmaxskintradelogid(addr)
    local res, err = moon.call("lua", addr, "SELECT MAX(log_id) as max_log_id FROM mgame.skin_trade_log;")
    if err then
        error("getmaxskintradelogid failed:" .. tostring(err))
        return -1
    end
    if res and res[1] then
        return tonumber(res[1].max_log_id) or 0
    end
    return 0
end

function _M.loadplayerskintradelog(addr, uid)
    local cmd = string.format([[
        SELECT log_id, skin_trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, skin_trade_ts,
        skin_trade_tax, send_mail, uniqid FROM mgame.skin_trade_log WHERE (seller_uid = %d OR buyer_uid = %d)
        ORDER BY skin_trade_ts DESC LIMIT 100;
    ]], uid, uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local skin_trade_logs = {}
        for i = 1, #res do
            local skin_trade_log = SkinTradeDef.newSkinTradeLogData()
            skin_trade_log.log_id = res[i].log_id
            skin_trade_log.skin_trade_id = res[i].skin_trade_id
            skin_trade_log.config_id = res[i].config_id
            skin_trade_log.deal_num = res[i].deal_num
            skin_trade_log.deal_price = res[i].deal_price
            skin_trade_log.seller_uid = res[i].seller_uid
            skin_trade_log.buyer_uid = res[i].buyer_uid
            skin_trade_log.skin_trade_ts = res[i].skin_trade_ts
            skin_trade_log.skin_trade_tax = res[i].skin_trade_tax
            skin_trade_log.send_mail = res[i].send_mail
            skin_trade_log.uniqid = res[i].uniqid
            table.insert(skin_trade_logs, skin_trade_log)
        end
        return skin_trade_logs
    end
    -- moon.error("loadplayerskintradelog failed", uid, err)
    return nil
end

function _M.addskintradelog(addr, trade_log)
    local cmd = string.format([[
        INSERT INTO mgame.skin_trade_log (log_id, skin_trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid,
        skin_trade_ts, skin_trade_tax, send_mail)
        VALUES (%d, %d, %d, %d, %d, %d, %d, %d, %d, %d);
    ]], trade_log.log_id, trade_log.skin_trade_id, trade_log.config_id, trade_log.deal_num, trade_log.deal_price,
        trade_log.seller_uid, trade_log.buyer_uid, trade_log.skin_trade_ts, trade_log.skin_trade_tax, trade_log
        .send_mail)

    return moon.send("lua", addr, cmd)
end

function _M.updateskintradelog(addr, log_id, send_mail)
    local cmd = string.format([[
        UPDATE mgame.skin_trade_log SET send_mail = %d WHERE log_id = %d;
    ]], send_mail, log_id)
    return moon.send("lua", addr, cmd)
end

function _M.updateskintradeloglist(addr, log_ids, send_mail)
    local cmd = string.format([[
        UPDATE mgame.skin_trade_log SET send_mail = %d WHERE log_id IN (%s);
    ]], send_mail, table.concat(log_ids, ","))
    moon.info("updateskintradeloglist execute cmd:", cmd)
    return moon.send("lua", addr, cmd)
end

function _M.getskintradelog(addr, log_id)
    local cmd = string.format([[
        SELECT log_id, skin_trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, skin_trade_ts,
        skin_trade_tax, send_mail, uniqid FROM mgame.skin_trade_log WHERE log_id = %d;
    ]], log_id)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local pbdata = crypt.base64decode(res[1].item_data)
        local _, item_data = protocol.decodewithname("PBItemData", pbdata)
        local skin_trade_log = SkinTradeDef.newSkinTradeLogData()
        skin_trade_log.log_id = res[1].log_id
        skin_trade_log.skin_trade_id = res[1].skin_trade_id
        skin_trade_log.config_id = res[1].config_id
        skin_trade_log.deal_num = res[1].deal_num
        skin_trade_log.deal_price = res[1].deal_price
        skin_trade_log.seller_uid = res[1].seller_uid
        skin_trade_log.buyer_uid = res[1].buyer_uid
        skin_trade_log.skin_trade_ts = res[1].skin_trade_ts
        skin_trade_log.skin_trade_tax = res[1].skin_trade_tax
        skin_trade_log.send_mail = res[1].send_mail
        skin_trade_log.uniqid = res[1].uniqid
        return skin_trade_log
    end
    moon.error("getskintradelog failed", log_id, err)
    return nil
end

function _M.getskintradelognomail(addr, uid)
    local cmd = string.format([[
        SELECT log_id, skin_trade_id, config_id, deal_num, deal_price, seller_uid, buyer_uid, skin_trade_ts,
        skin_trade_tax, send_mail FROM mgame.skin_trade_log WHERE seller_uid = %d AND send_mail = 0;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if res and #res > 0 then
        local skin_trade_logs = {}
        for i = 1, #res do
            local skin_trade_log = SkinTradeDef.newSkinTradeLogData()
            skin_trade_log.log_id = res[i].log_id
            skin_trade_log.skin_trade_id = res[i].skin_trade_id
            skin_trade_log.config_id = res[i].config_id
            skin_trade_log.deal_num = res[i].deal_num
            skin_trade_log.deal_price = res[i].deal_price
            skin_trade_log.seller_uid = res[i].seller_uid
            skin_trade_log.buyer_uid = res[i].buyer_uid
            skin_trade_log.skin_trade_ts = res[i].skin_trade_ts
            skin_trade_log.skin_trade_tax = res[i].skin_trade_tax
            skin_trade_log.send_mail = res[i].send_mail
            skin_trade_log.uniqid = res[i].uniqid
            skin_trade_logs[skin_trade_log.log_id] = skin_trade_log
        end
        return skin_trade_logs
    end
    -- moon.error("loadplayertradelog failed", uid, err)
    return nil
end

-- 皮肤交易行数据前缀常量
local SKIN_PRODUCT_DATA = "skin_trade_product_data"

function _M.RedisGetSkinProductData(addr_db_redis, product_ids)
    local res, err = redis_call(addr_db_redis, "HMGET", SKIN_PRODUCT_DATA, table.unpack(product_ids))
    if err then
        moon.error("RedisGetSkinProductData failed:" .. tostring(err))
        return {}
    end
    local product_datas = {}
    if res and next(res) then
        moon.warn(string.format("RedisGetSkinProductData res = %s", json.pretty_encode(res)))
        for _, raw_data in pairs(res) do
            if raw_data and type(raw_data) == "string" and #raw_data > 0 then
                local ok, decoded = pcall(json.decode, raw_data)
                if ok and type(decoded) == "table" and decoded.skin_trade_id then
                    product_datas[decoded.skin_trade_id] = decoded
                end
            end
        end
    end

    return product_datas
end

function _M.RedisSetSkinProductData(addr_db_redis, product_data)
    local tmp = {}
    table.insert(tmp, product_data.skin_trade_id)
    table.insert(tmp, json.encode(product_data))
    redis_send(addr_db_redis, "HSET", SKIN_PRODUCT_DATA, table.unpack(tmp))
end

function _M.RedisDelSkinProductData(addr_db_redis, product_ids)
    redis_send(addr_db_redis, "HDEL", SKIN_PRODUCT_DATA, table.unpack(product_ids))
end

function _M.checksteamdlc(addr, uid, dlc_appid)
    local cmd
    if dlc_appid then
        cmd = string.format([[
            SELECT steamid, add_ts FROM mgame.steamdlc WHERE uid = %d AND dlc_appid = %d;
        ]], uid, dlc_appid)
    else
        cmd = string.format([[
            SELECT steamid, add_ts FROM mgame.steamdlc WHERE uid = %d;
        ]], uid)
    end
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        moon.error("checksteamdlc failed", uid, dlc_appid, err or (res and res.message))
        return true
    end
    if #res > 0 then
        return true
    end
    return false
end

-- 查询玩家已领取过的全部 DLC appid 集合: 成功返回 { [dlc_appid] = true }, nil; 失败返回 nil, err
function _M.getsteamdlcs(addr, uid)
    local cmd = string.format([[
        SELECT dlc_appid FROM mgame.steamdlc WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        moon.error("getsteamdlcs failed", uid, err or (res and res.message))
        return nil, err or (res and res.message) or "db_error"
    end
    local owned = {}
    for _, row in ipairs(res) do
        local appid = tonumber(row.dlc_appid)
        if appid then
            owned[appid] = true
        end
    end
    return owned, nil
end

-- 同步写入 DLC 领取记录(依赖主键 (uid, dlc_appid) + INSERT IGNORE 防重):
-- 返回 1=本次首次占坑成功, 0=已存在(防重跳过), -1=数据库失败
function _M.addsteamdlc(addr, uid, dlc_appid, steamid)
    local cmd = string.format([[
        INSERT IGNORE INTO mgame.steamdlc (uid, dlc_appid, steamid, add_ts) VALUES (%d, %d, %d, %d);
    ]], uid, dlc_appid, steamid, moon.time())
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        moon.error("addsteamdlc failed", uid, dlc_appid, err or (res and res.message))
        return -1
    end
    return res.affected_rows or 0
end

-- 仅用于 RecvTriggerMail 失败时回滚刚写入的占坑记录，避免玩家吞奖
function _M.delsteamdlc(addr, uid, dlc_appid)
    local cmd = string.format([[
        DELETE FROM mgame.steamdlc WHERE uid = %d AND dlc_appid = %d;
    ]], uid, dlc_appid)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        moon.error("delsteamdlc failed", uid, dlc_appid, err or (res and res.message))
        return false
    end
    return true
end

-- ============================================================================
-- 宗门系统 V4.0 一期数据库 & Redis 辅助接口
-- ============================================================================

function _M.load_user_guild_ext(addr, uid)
    local cmd = string.format([[
        SELECT value FROM mgame.user_guild_ext WHERE uid = %d;
    ]], uid)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        return nil, err or (res and res.message)
    end
    if #res > 0 and res[1].value and res[1].value ~= "" then
        local pbdata = crypt.base64decode(res[1].value)
        local ok, tmp_data = pcall(function()
            local _, d = protocol.decodewithname("PBUserGuildExtDB", pbdata)
            return d
        end)
        if ok and tmp_data then
            return tmp_data, nil
        end
    end
    return nil, nil
end

function _M.save_user_guild_ext(addr, uid, data)
    assert(data)
    local data_str = sql_escape(jencode(data))
    local _, pbdata = protocol.encodewithname("PBUserGuildExtDB", data)
    local pbvalue = crypt.base64encode(pbdata)
    local now_ts = moon.time()
    local cmd = string.format([[
        INSERT INTO mgame.user_guild_ext (uid, value, json, updated_ts)
        VALUES (%d, '%s', '%s', %d)
        ON DUPLICATE KEY UPDATE value = '%s', json = '%s', updated_ts = %d;
    ]], uid, pbvalue, data_str, now_ts, pbvalue, data_str, now_ts)
    return moon.call("lua", addr, cmd)
end

function _M.load_all_guild_name_index(addr)
    local cmd = [[
        SELECT guild_id, show_uid, guild_name FROM mgame.guild_name_index;
    ]]
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        moon.error("load_all_guild_name_index failed:", tostring(err or (res and res.message)))
        return {}
    end
    return res
end

function _M.insert_guild_name_index(addr, guild_id, show_uid, guild_name)
    local cmd = string.format([[
        INSERT INTO mgame.guild_name_index (guild_id, show_uid, guild_name, created_ts)
        VALUES (%d, %d, '%s', %d);
    ]], guild_id, show_uid, sql_escape(guild_name), moon.time())
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        return false, err or (res and res.message)
    end
    return true
end

function _M.update_guild_name_index(addr, guild_id, new_name)
    local cmd = string.format([[
        UPDATE mgame.guild_name_index SET guild_name = '%s' WHERE guild_id = %d;
    ]], sql_escape(new_name), guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        return false, err or (res and res.message)
    end
    return true
end

function _M.delete_guild_name_index(addr, guild_id)
    local cmd = string.format([[
        DELETE FROM mgame.guild_name_index WHERE guild_id = %d;
    ]], guild_id)
    local res, err = moon.call("lua", addr, cmd)
    if err or not res or res.badresult then
        return false, err or (res and res.message)
    end
    return true
end

function _M.insert_guild_op_log(addr, guild_id, op_uid, target_uid, action_type, detail_str)
    if not addr or addr == 0 then
        return
    end
    local raw_detail = tostring(detail_str or "")
    if #raw_detail > 500 then
        local cut = 500
        while cut > 0 and (raw_detail:byte(cut) & 0xC0) == 0x80 do
            cut = cut - 1
        end
        if cut > 0 and raw_detail:byte(cut) >= 0xC0 then
            cut = cut - 1
        end
        raw_detail = raw_detail:sub(1, cut)
    end
    local safe_detail = sql_escape(raw_detail)
    local cmd = string.format([[
        INSERT INTO mlog.guild_op_log (guild_id, op_uid, target_uid, action_type, detail, ts)
        VALUES (%d, %d, %d, %d, '%s', %d);
    ]], guild_id or 0, op_uid or 0, target_uid or 0, action_type or 0, safe_detail, moon.time())
    moon.async(function()
        pcall(moon.call, "lua", addr, cmd)
    end)
end

-- Redis 索引与缓存
function _M.GuildSetNameMap(addr_redis, guild_name, guild_id)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HSET", "guild:name_to_id", guild_name, tostring(guild_id))
end

function _M.GuildDelNameMap(addr_redis, guild_name)
    if not addr_redis or addr_redis == 0 or not guild_name then return end
    redis_send(addr_redis, "HDEL", "guild:name_to_id", guild_name)
end

function _M.GuildSetShowUidMap(addr_redis, show_uid, guild_id)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HSET", "guild:showuid_to_id", tostring(show_uid), tostring(guild_id))
end

function _M.GuildDelShowUidMap(addr_redis, show_uid)
    if not addr_redis or addr_redis == 0 or not show_uid then return end
    redis_send(addr_redis, "HDEL", "guild:showuid_to_id", tostring(show_uid))
end

function _M.GuildSetUidMap(addr_redis, uid, guild_id)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HSET", "guild:uid_to_guild", tostring(uid), tostring(guild_id))
end

function _M.GuildDelUidMap(addr_redis, uid)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HDEL", "guild:uid_to_guild", tostring(uid))
end

function _M.GuildGetUidMap(addr_redis, uid)
    if not addr_redis or addr_redis == 0 then return 0 end
    local res, err = redis_call(addr_redis, "HGET", "guild:uid_to_guild", tostring(uid))
    if res and not err then
        return tonumber(res) or 0
    end
    return 0
end

function _M.GuildSetSummary(addr_redis, guild_id, summary_tbl)
    if not addr_redis or addr_redis == 0 or not summary_tbl then return end
    redis_send(addr_redis, "HSET", "guild:summary_list", tostring(guild_id), jencode(summary_tbl))
end

function _M.GuildDelSummary(addr_redis, guild_id)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HDEL", "guild:summary_list", tostring(guild_id))
end

function _M.GuildGetAllSummaries(addr_redis)
    if not addr_redis or addr_redis == 0 then return {} end
    local res, err = redis_call(addr_redis, "HGETALL", "guild:summary_list")
    if not res or err then return {} end
    local list = {}
    for i = 1, #res, 2 do
        local gid = tonumber(res[i])
        local ok, obj = pcall(jdecode, res[i + 1])
        if gid and ok and obj then
            list[gid] = obj
        end
    end
    return list
end

function _M.GuildSetRestore(addr_redis, guild_id, target_uid, snapshot_tbl)
    if not addr_redis or addr_redis == 0 then return end
    local key = "guild:removed_restore:" .. tostring(guild_id)
    redis_send(addr_redis, "HSET", key, tostring(target_uid), jencode(snapshot_tbl))
    redis_send(addr_redis, "EXPIRE", key, 86400)
end

function _M.GuildDelRestore(addr_redis, guild_id, target_uid)
    if not addr_redis or addr_redis == 0 then return end
    local key = "guild:removed_restore:" .. tostring(guild_id)
    redis_send(addr_redis, "HDEL", key, tostring(target_uid))
end

function _M.GuildSetBossAffixWeek(addr_redis, week_id, elem_affix_id, combo_affix_id)
    if not addr_redis or addr_redis == 0 then return end
    redis_send(addr_redis, "HSET", "guild:boss_affix_week",
        "week_id", tostring(week_id),
        "elem_affix_id", tostring(elem_affix_id),
        "combo_affix_id", tostring(combo_affix_id))
end

return _M

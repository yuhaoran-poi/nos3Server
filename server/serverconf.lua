local db_redis = {
    [1] = {host = "127.0.0.1", port = 6379, timeout = 1000},
    [2] = {host = "127.0.0.1", port = 6379, timeout = 1000}
}

---注意:修改你的数据库名
local db_pg = {
    [1] = { user = "postgres", database = "postgres", password = "123456", host = "127.0.0.1", port = 5432, connect_timeout = 1000 },
    [2] = { user = "postgres", database = "postgres", password = "123456", host = "127.0.0.1", port = 5432, connect_timeout = 1000 },
}

-- local db_mysql = {
--     [1] = { host = "127.0.0.1", port = 3307, database = "mgame", user = "root", password = "123456", auth_plugin = "mysql_native_password", timeout = 5000, max_packet_size=64*1024*1024, ssl = false },
--     [2] = { host = "127.0.0.1", port = 3307, database = "mlog", user = "root", password = "123456", auth_plugin = "mysql_native_password", timeout = 5000, max_packet_size = 64 * 1024 * 1024, ssl = false },
-- }
local db_mysql = {
    [1] = { host = "127.0.0.1", port = 3306, database = "mgame", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 5000, max_packet_size = 64 * 1024 * 1024, ssl = false },
    [2] = { host = "127.0.0.1", port = 3306, database = "mlog", user = "root", password = "root", auth_plugin = "mysql_native_password", timeout = 5000, max_packet_size = 64 * 1024 * 1024, ssl = false },
}

---服务器相关配置
local conf = {
    ---动态获取服务器配置地址,保证和node.json中hub的host一致
    ---如果有多个hub节点建议用nginx做一个负载均衡http代理
    NODE_ETC_URL = "http://127.0.0.1:8003/conf.node?node=%s",
    CLUSTER_ETC_URL = "http://127.0.0.1:8003/conf.cluster?node=%s",
    SERVICE_ETC_URL = "http://127.0.0.1:8004/conf.service?node=%s",
    STEAM_APP_ID = 2490960,
    STEAM_APP_KEY = "b29fb75dd1a08b2fe5ddac3d57f610ec5abebc8492d1c1d6d699ff341902d650",
    WORLD_ID = 100,
    RECRUIT_CHANNEL_ID = 101,
    TEST_MODE = true,
    STEAM_CONF = {
        order_key = "DF94964FDF6066DEA240B8ED9FCF9CDE",
        appId = 2490960,
        language = "zh",
        currency = "CNY",
        create_order_url = "https://partner.steam-api.com/ISteamMicroTxn/InitTxn/v3/",
        query_order_url = "https://partner.steam-api.com/ISteamMicroTxn/QueryTxn/v3/",
    }
}

---每个区服的数据库配置
conf.db = {}

conf.db[1] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[2] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[3] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[1001] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[3999] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[2001] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[3001] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[3002] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
conf.db[3003] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[2] }
conf.db[3004] = { redis = db_redis[1], pg = db_pg[1], mysql = db_mysql[1] }
return conf
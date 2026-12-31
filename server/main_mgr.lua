---__init__
if _G["__init__"] then
    local arg = ...
    local loglevel = "DEBUG"
    local ok, sc = pcall(dofile, "serverconf.lua")
    if ok and type(sc) == "table" and type(sc.MGR_CONF) == "table"
        and type(sc.MGR_CONF.loglevel) == "string" and sc.MGR_CONF.loglevel ~= "" then
        loglevel = sc.MGR_CONF.loglevel
    end
    return {
        thread = 16,
        enable_stdout = true,
        logfile = string.format("log/manager-%s-%s.log", arg[1], os.date("%Y-%m-%d-%H-%M-%S")),
        loglevel = loglevel,
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "moon/lualib/?.lua",
            "moon/service/?.lua",
            -- Append your lua module search path
        }, ";")
    }
end

local moon = require("moon")
-- Bridge OS env (HTTPS_PROXY/HTTP_PROXY/...) into moon.env so that
-- moon's internal http client can read them. Must run before any
-- outbound HTTPS request issued by services in this process.
require("common.env_bridge").run()
local socket = require("moon.socket")
local json = require("json")
local uuid = require("uuid")
local httpc = require("moon.http.client")
local serverconf = require("serverconf")
local common = require("common")
local schema = require("schema")
local db = common.Database
local CreateTable = common.CreateTable


local arg = moon.args()

local function load_protocol(file)
    local pb = require "pb"
    local fobj = assert(io.open(file, "rb"))
    local content = fobj:read("*a")
    fobj:close()
    assert(pb.load(content))
    --- load once, then shared by other services
    pb.share_state()
end

-- If use protobuf, load *.pb file here, only need load once.
load_protocol("protocol/proto.pb")
schema.load(json.decode(io.readfile([[./protocol/json_verify.json]])))

local function run(node_conf)

    local db_conf = serverconf.db[node_conf.node]
    local mgr_conf = type(serverconf.MGR_CONF) == "table" and serverconf.MGR_CONF or nil
    if not mgr_conf then
        moon.error("[main_mgr] serverconf.MGR_CONF is missing! Please configure MGR_CONF in serverconf.lua.")
        mgr_conf = {}
    end

    local function pick_mgr_conf(service_name, key, default_val)
        local svc_conf = mgr_conf[service_name]
        if type(svc_conf) == "table" and svc_conf[key] ~= nil then
            return svc_conf[key]
        end
        if mgr_conf[key] ~= nil then
            return mgr_conf[key]
        end
        return default_val
    end

    local function pick_mgr_fleet(service_name, fleet_key, default_val)
        local svc_conf = mgr_conf[service_name]
        if type(svc_conf) == "table" and svc_conf.fleet ~= nil then
            return svc_conf.fleet
        end
        if mgr_conf[fleet_key] ~= nil then
            return mgr_conf[fleet_key]
        end
        moon.error(string.format("[main_mgr] serverconf.MGR_CONF.%s is missing! Fallback to %s", fleet_key, tostring(default_val)))
        return default_val
    end

    local services = {
        {
            unique = true,
            name = "cluster",
            file = "moon/service/cluster.lua",
            url = serverconf.CLUSTER_ETC_URL,
            threadid = 1,
        },
        {
            unique = true,
            name = "db_server",
            file = "moon/service/redisd.lua",
            threadid = 2,
            opts = db_conf.redis
        },
        {
            unique = true,
            name = "db_mgr",
            file = "moon/service/redisd.lua",
            threadid = 2,
            poolsize = 5,
            opts = db_conf.redis
        },
        {
            unique = true,
            name = "node",
            file = "common/service/service_node.lua",
            threadid = 3,
        },
        {
            unique = true,
            name = "sharetable",
            file = "moon/service/sharetable.lua",
            dir = "static/table",
            threadid = 4
        },
        {
            unique = true,
            name = "nodemgr",
            file = "manager/service_nodemgr.lua",
            threadid = 5,
            websocket = false,
        },
        {
            unique = true,
            name = "usermgr",
            file = "manager/service_usermgr.lua",
            threadid = 6,
            websocket = false,
        },
        {
            unique = true,
            name = "teammgr",
            file = "manager/service_teammgr.lua",
            threadid = 6,
            websocket = false,
        },
        {
            unique = true,
            name = "roommgr",
            file = "manager/service_roommgr.lua",
            threadid = 7,
            websocket = false,
            room_startid = 10000,
            allocate_url = pick_mgr_conf("roommgr", "allocate_url", "http://192.168.2.31:8000/api/allocator"),
            query_url = pick_mgr_conf("roommgr", "query_url", "http://192.168.2.31:8000/api/gameservers"),
            fleet = pick_mgr_fleet("roommgr", "room_fleet", "nos3-fleet-test"),
            redis_nginx_ip = pick_mgr_conf("roommgr", "redis_nginx_ip", "172.27.0.3"),
            redis_nginx_port = pick_mgr_conf("roommgr", "redis_nginx_port", 3379),
            redis_nginx_authkey = pick_mgr_conf("roommgr", "redis_nginx_authkey", "acgameUI00"),
            redis_nginx_title = pick_mgr_conf("roommgr", "redis_nginx_title", "battle_report_17"),
            mgr_host_ip = pick_mgr_conf("roommgr", "mgr_host_ip", "192.168.2.9"),
            mgr_host_port = pick_mgr_conf("roommgr", "mgr_host_port", 11288),
        },
        {
            unique = true,
            name = "pvpvematchmgr",
            file = "manager/service_pvpve_matchmgr.lua",
            threadid = 7,
            websocket = false,
            match_startid = 100000001,
            allocate_url = pick_mgr_conf("pvpvematchmgr", "allocate_url", "http://192.168.2.31:8000/api/allocator"),
            query_url = pick_mgr_conf("pvpvematchmgr", "query_url", "http://192.168.2.31:8000/api/gameservers"),
            fleet = pick_mgr_fleet("pvpvematchmgr", "pvpve_fleet", "nos3-fleet-test-room"),
            mgr_host_ip = pick_mgr_conf("pvpvematchmgr", "mgr_host_ip", "192.168.2.9"),
            mgr_host_port = pick_mgr_conf("pvpvematchmgr", "mgr_host_port", 11288),
        },
        {
            unique = true,
            name = "guildmgr",
            file = "manager/service_guildmgr.lua",
            threadid = 7,
            websocket = false,
            guild_startid = 100000,
        },
        {
            unique = true,
            name = "guildnamemgr",
            file = "manager/service_guildnamemgr.lua",
            threadid = 7,
            websocket = false,
        },
        {
            unique = true,
            name = "guildwarmgr",
            file = "manager/service_guildwarmgr.lua",
            threadid = 7,
            websocket = false,
        },
        {
            unique = true,
            name = "db_game",
            file = "common/service/mysqldriver.lua",
            threadid = 8,
            poolsize = 5,
            opts = db_conf.mysql
        },
        {
            unique = true,
            name = "citymgr",
            file = "manager/service_citymgr.lua",
            threadid = 9,
            websocket = false,
            city_startid = 10,
            allocate_url = pick_mgr_conf("citymgr", "allocate_url", "http://192.168.2.31:8000/api/allocator"),
            query_url = pick_mgr_conf("citymgr", "query_url", "http://192.168.2.31:8000/api/gameservers"),
            fleet = pick_mgr_fleet("citymgr", "city_fleet", "nos3-fleet-test"),
            redis_nginx_ip = pick_mgr_conf("citymgr", "redis_nginx_ip", "172.27.0.3"),
            redis_nginx_port = pick_mgr_conf("citymgr", "redis_nginx_port", 3379),
            redis_nginx_authkey = pick_mgr_conf("citymgr", "redis_nginx_authkey", "acgameUI00"),
            redis_nginx_title = pick_mgr_conf("citymgr", "redis_nginx_title", "battle_report_17"),
            mgr_host_ip = pick_mgr_conf("citymgr", "mgr_host_ip", "192.168.2.9"),
            mgr_host_port = pick_mgr_conf("citymgr", "mgr_host_port", 11288),
        },
        {
            unique = true,
            name = "friendmgr",
            file = "manager/service_friendmgr.lua",
            threadid = 10,
            websocket = false,
        },
        {
            unique = true,
            name = "mailmgr",
            file = "manager/service_mailmgr.lua",
            threadid = 11,
            websocket = false,
        },
        {
            unique = true,
            name = "shopmgr",
            file = "manager/service_shopmgr.lua",
            threadid = 11,
            websocket = false,
        },
        {
            unique = true,
            name = "trademgr",
            file = "manager/service_trademgr.lua",
            threadid = 12,
            websocket = false,
        },
        {
            unique = true,
            name = "auctionmgr",
            file = "manager/service_auctionmgr.lua",
            threadid = 12,
            websocket = false,
        },
        {
            unique = true,
            name = "billmgr",
            file = "manager/service_billmgr.lua",
            threadid = 13,
            websocket = false,
        },
        {
            unique = true,
            name = "battlereportmgr",
            file = "manager/service_battlereportmgr.lua",
            threadid = 14,
            websocket = false,
        },
        {
            unique = true,
            name = "seasonmgr",
            file = "manager/service_seasonmgr.lua",
            threadid = 15,
            websocket = false,
        },
        {
            unique = true,
            name = "invitemgr",
            file = "manager/service_invitemgr.lua",
            threadid = 15,
            websocket = false,
        },
    }

    local function Start()
        ---控制服务初始化顺序,Init一般为加载DB
        assert(moon.call("lua", moon.queryservice("node"), "Init"))
        assert(moon.call("lua", moon.queryservice("nodemgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("usermgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("teammgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("roommgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("pvpvematchmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("citymgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("friendmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("mailmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("shopmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("trademgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("auctionmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("billmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("battlereportmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("seasonmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("invitemgr"), "Init"))

        assert(moon.call("lua", moon.queryservice("nodemgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("usermgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("teammgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("roommgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("pvpvematchmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("citymgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("guildnamemgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("guildmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("guildmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("guildwarmgr"), "Init"))
        assert(moon.call("lua", moon.queryservice("guildwarmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("friendmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("mailmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("shopmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("trademgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("auctionmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("billmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("battlereportmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("seasonmgr"), "Start"))
        assert(moon.call("lua", moon.queryservice("invitemgr"), "Start"))

        local data = db.loadserverdata(moon.queryservice("db_server"))
        if not data then
            data = { boot_times = 0 }
        else
            data = json.decode(data)
        end
        ---服务器启动次数+1
        data.boot_times = data.boot_times + 1
        ---限制启动次数不超过UUID模块允许的最大值
        if data.boot_times > 1023 then
            data.boot_times = 1
        end
        moon.env("SERVER_START_TIMES", tostring(data.boot_times))
        ---初始化唯一ID生成器
        uuid.init(1, tonumber(arg[1]), data.boot_times)
        -- 初始化永不重复的 UniqueId(用同一个 serverid 避免与现有 uuid 段位宽冲突)
        common.UniqueId.init(tonumber(arg[1]))

        ---加载完数据后 开始接受网络连接
        assert(moon.call("lua", moon.queryservice("cluster"), "Listen"))
    end

    local server_ok = false
    local addrs = {}

    moon.async(function()
        for _, conf in ipairs(services) do
            local addr = moon.new_service(conf)
            ---如果关键服务创建失败，立刻退出进程
            if 0 == addr then
                moon.exit(-1)
                return
            end
            table.insert(addrs, addr)
        end

        local ok, err = xpcall(Start, debug.traceback)
        if not ok then
            moon.error("server will abort, init error\n", err)
            moon.exit(-1)
            return
        end
        server_ok = true
    end)

    ---注册进程退出信号处理
    moon.shutdown(function()
        print("receive shutdown")
        moon.async(function()
            if server_ok then
                -- wait other service shutdown
                local i = 5
                while i > 0 do
                    moon.sleep(1000)
                    print(i .. "......")
                    i = i - 1
                end

                if moon.queryservice("db_game") > 0 then
                    moon.send("lua", moon.queryservice("db_game"), "save_then_quit")
                end

                moon.kill(moon.queryservice("nodemgr"))
            else
                moon.exit(-1)
            end

            ---wait all service quit
            while true do
                local size = moon.server_stats("service.count")
                if size == 2 then
                    break
                end
                moon.sleep(200)
                print("bootstrap wait all service quit, now count:", size)
            end

            moon.kill(moon.queryservice("sharetable"))
            moon.quit()
        end)
    end)
end

moon.async(function()
    local response = httpc.get(string.format(serverconf.NODE_ETC_URL, arg[1]))
    if response.status_code ~= 200 then
        moon.error(response.status_code, response.body)
        moon.exit(-1)
        return
    end

    local node_conf = json.decode(response.body)

    moon.env("NODE", arg[1])
    moon.env("SERVER_NAME", node_conf.type .. "-" .. tostring(node_conf.node))
    moon.env("SERVER_TYPE", node_conf.type)
    run(node_conf)
end)


---__init__
if _G["__init__"] then
    local arg = ...
    return {
        thread = 16,
        enable_stdout = true,
        logfile = string.format("log/game-%s-%s.log", arg[1], os.date("%Y-%m-%d-%H-%M-%S")),
        loglevel = "DEBUG",
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "moon/lualib/?.lua",
            "moon/service/?.lua",
            -- Append your lua module search path
        }, ";")
    }
end

--require("common.LuaPanda").start("127.0.0.1", 8818)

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
local GameCfg = common.GameCfg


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

    local function pick_nonempty_str(v)
        return (type(v) == "string" and v ~= "") and v or nil
    end
    local resolved_ds_ticket = pick_nonempty_str(serverconf.DS_TICKET)
        or pick_nonempty_str(os.getenv("NOS_DS_TICKET"))
        or "TicketCityDS"
    if not serverconf.TEST_MODE and resolved_ds_ticket == "TicketCityDS" then
        moon.error("[Security] Production server is using default ds_ticket 'TicketCityDS'. Configure serverconf.DS_TICKET or NOS_DS_TICKET.")
    end

    local services = {
        {
            unique = true,
            name = "db_openid",
            file = "moon/service/redisd.lua",
            threadid = 1,
            poolsize = 5,
            opts = db_conf.redis
        },
        {
            unique = true,
            name = "db_server",
            file = "moon/service/redisd.lua",
            threadid = 1,
            opts = db_conf.redis
        },
        {
            unique = true,
            name = "db_user",
            file = "moon/service/redisd.lua",
            threadid = 1,
            poolsize = 5,
            opts = db_conf.redis
        },
        {
            unique = true,
            name = "db_game",
            file = "common/service/mysqldriver.lua",
            threadid = 2,
            -- 登录链每玩家约25条串行SQL, 大量并发登录时5连接吞吐不足会触发POOL_EMPTY,
            -- 调大到30提高并发吞吐(需确认MySQL max_connections余量, 默认151)
            poolsize = 30,
            -- 登录前置校验(loginuser 多语句合包)专用保留连接数: 每登录占用连接~2ms,
            -- 2条≈1000登录/s排空能力, 保留池专用等待窗1500ms可接纳~1500登录/波;
            -- 再大只会在doAuth排队前面堆连接, 挤占MySQL连接预算
            reservedsize = 2,
            opts = db_conf.mysql
        },
        {
            unique = true,
            name = "auth",
            file = "game/service_auth.lua",
            threadid = 3,
            ds_ticket = resolved_ds_ticket
        },
        {
            unique = true,
            name = "gate",
            file = "game/service_gate.lua",
            host = node_conf.host,
            port = node_conf.port,
            threadid = 4,
            websocket = false,
        },
        {
            unique = true,
            name = "center",
            file = "game/service_center.lua",
            threadid = 5,
        },
        {
            unique = true,
            name = "cluster",
            file = "moon/service/cluster.lua",
            url = serverconf.CLUSTER_ETC_URL,
            threadid = 6,
        },
        {
            unique = true,
            name = "node",
            file = "common/service/service_node.lua",
            threadid = 7,
        },
        {
            unique = true,
            name = "sharetable",
            file = "moon/service/sharetable.lua",
            dir = "static/table",
            threadid = 8
        },
        {
            unique = true,
            name = "mail",
            file = "game/service_mail.lua",
            threadid = 9
        },
        {
            unique = true,
            name = "dgate",
            file = "game/service_dgate.lua",
            host = node_conf.dhost,
            port = node_conf.dport,
            threadid = 10,
        },
        {
            unique = true,
            name = "ghost_arena",
            file = "game/service_ghost_arena.lua",
            threadid = 11,
        },
        -- {
        --     name = "robot",
        --     file = "robot/robot.lua",
        --     unique = true,
        --     host = "127.0.0.1",
        --     port = 12345
        -- }
    }

    local function register_chat_channels()
        local ChatLogic = require("common.logic.ChatLogic") --聊天逻辑
        local world_id = serverconf.WORLD_ID or 1
        local recruit_id = serverconf.RECRUIT_CHANNEL_ID or 1
        local node_id = moon.env("NODE")
        local addr_gate = moon.queryservice("gate")
        local ok_code = common.ErrorCode.None
        local res_w = ChatLogic.AddWorldChannelGameNode(node_id, addr_gate, world_id)
        local res = ChatLogic.AddSystemChannelGameNode(node_id, addr_gate)
        local res_recruit = ChatLogic.AddRecruitChannelGameNode(node_id, addr_gate, recruit_id)
        return res_w and res_w.code == ok_code
            and res and res.code == ok_code
            and res_recruit and res_recruit.code == ok_code
    end

    local chat_reg_ok = false
    local function Start()
        if moon.queryservice("db_game") > 0 then
            CreateTable(moon.queryservice("db_game"))
        end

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

        ---控制服务初始化顺序,Init一般为加载DB
        assert(moon.call("lua", moon.queryservice("auth"), "Init"))
        assert(moon.call("lua", moon.queryservice("center"), "Init"))
        assert(moon.call("lua", moon.queryservice("gate"), "Init"))
        assert(moon.call("lua", moon.queryservice("node"), "Init"))
        assert(moon.call("lua", moon.queryservice("dgate"), "Init"))
        assert(moon.call("lua", moon.queryservice("ghost_arena"), "Init"))
        ---加载完数据后 开始接受网络连接
        assert(moon.call("lua", moon.queryservice("cluster"), "Listen"))
        assert(moon.call("lua", moon.queryservice("gate"), "Start"))
        assert(moon.call("lua", moon.queryservice("dgate"), "Start"))
        
        local nodeinfo = {
            nid = moon.env("NODE"),
            node_type = moon.env("SERVER_TYPE"),
            addr_gate = moon.queryservice("gate"),
        }
        assert(moon.call("lua", moon.queryservice("node"), "Console.Notify_nodemgr", nodeinfo))
        -- 加入世界/系统/招募聊天频道，并在chat服务重启或晚起时自动重试/保活
        chat_reg_ok = register_chat_channels()

        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        -- GameCfg.Load()
        -- local tmp_conf = GameCfg
        -- local tmp_a = tmp_conf.ActionMission
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()

        moon.async(function()
            while true do
                local data = db.loadGloabalDsGnId(moon.queryservice("db_server"))
                if data then
                    moon.env("GloabalDsGnId", data)
                end
                -- 每5秒查詢一下
                moon.sleep(5000)
            end
        end)
    end

    local server_ok = false
    local shutting_down = false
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

        moon.async(function()
            local all_ok = chat_reg_ok
            while not shutting_down do
                moon.sleep(all_ok and 30000 or 3000)
                if shutting_down then
                    break
                end
                all_ok = register_chat_channels()
            end
        end)
    end)

    ---注册进程退出信号处理
    moon.shutdown(function()
        print("receive shutdown")
        shutting_down = true
        moon.async(function()
            if server_ok then
                -- 退出世界聊天频道
                local ChatLogic = require("common.logic.ChatLogic") --聊天逻辑
                ChatLogic.RemoveWorldChannelGameNode(moon.env("NODE"), serverconf.WORLD_ID or 1)
                ChatLogic.RemoveSystemChannelGameNode(moon.env("NODE"))
                ChatLogic.RemoveRecruitChannelGameNode(moon.env("NODE"), serverconf.RECRUIT_CHANNEL_ID or 1)
                -- 通知节点管理器
                assert(moon.call("lua", moon.queryservice("dgate"), "DGate.Shutdown"))
                assert(moon.call("lua", moon.queryservice("gate"), "Gate.Shutdown"))
                assert(moon.call("lua", moon.queryservice("center"), "Center.Shutdown"))
                assert(moon.call("lua", moon.queryservice("auth"), "Auth.Shutdown"))
                assert(moon.call("lua", moon.queryservice("mail"), "Mail.Shutdown"))

                -- wait other service shutdown
                local i = 5
                while i > 0 do
                    moon.sleep(1000)
                    print(i .. "......")
                    i = i - 1
                end
                moon.send("lua", moon.queryservice("db_server"), "save_then_quit")
                moon.send("lua", moon.queryservice("db_user"), "save_then_quit")
                moon.send("lua", moon.queryservice("db_openid"), "save_then_quit")

                if moon.queryservice("db_game") > 0 then
                    moon.send("lua", moon.queryservice("db_game"), "save_then_quit")
                end

                moon.kill(moon.queryservice("robot"))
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


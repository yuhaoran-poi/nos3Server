local moon = require("moon")
local socket = require("moon.socket")
local common = require("common")
local cluster = require("cluster")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local lock_wait = require("moon.queue")()
local lock_run = require("moon.queue")()
local protocol = require("common.protocol_pb")
local ChatLogic = require("common.logic.ChatLogic")
local serverconf = require("serverconf")
local jencode = json.encode
local jdecode = json.decode

---@type citymgr_context
local context = ...

local listenfd
local max_num = 199
local min_num = 70
local DS_LOGIN_TIMEOUT = 120 -- 主城 DS 进入运行表后等待 ConnectCity 登录成功的超时(秒), 超时则销毁并重新申请

---@class Citymgr
local Citymgr = {}

function Citymgr.Init()
    context.citys = {}        -- 全量主城数据存储
    context.uid_cityid = {}   -- 用户ID与主城ID的映射关系
    context.waitds_citys = {} -- 等待中主城列表
    context.addr_db_server = moon.queryservice("db_server")

    -- Citymgr.CreateCity()
    -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(10000) -- 每10秒检查一次
            -- 错误隔离: 轮询协程一旦抛出异常就会被 coresume 关闭且不会重启(moon.lua:108-116),
            -- 主城扩容会因此永久停摆, 所以这里必须包一层 xpcall 保证异常后下一拍继续跑
            local ok, err = xpcall(function()
                local allocated_citys = Citymgr.CheckWaitDSCitys()
                Citymgr.SetNewDsCitys(allocated_citys)
                Citymgr.CheckCityRun()
            end, debug.traceback)
            if not ok then
                moon.error("Citymgr polling error:\n", err)
            end
        end
    end)
    return true
end

function Citymgr.CheckWaitDSCitys()
    local now = moon.time()
    local scope <close> = lock_wait()
    -- moon.debug(string.format("CheckWaitDSCitys time:%d", now))

    local function allocate_cb(rsp_data)
        if not rsp_data or not rsp_data.error or rsp_data.error ~= "success" then
            return false
        end

        if not rsp_data.allocationresponse then
            return false
        end

        local ret = {}
        if not rsp_data.allocationresponse.address
            or not rsp_data.allocationresponse.gameServerName
            or not rsp_data.allocationresponse.nodeName then
            return false
        end

        ret.ds_ip = rsp_data.allocationresponse.address
        ret.region = rsp_data.allocationresponse.gameServerName
        ret.serverssion = rsp_data.allocationresponse.nodeName

        return true, ret
    end
    
    local function query_cb(rsp_data)
        if not rsp_data or not rsp_data.gameservers or #rsp_data.gameservers ~= 1 then
            return false
        end

        local gameserver = rsp_data.gameservers[1]
        if not gameserver.labels
            or not gameserver.labels["agones.dev/sdk-clb_address"] then
            return false
        end

        return true, gameserver.labels["agones.dev/sdk-clb_address"]
    end
    
    for k, v in pairs(context.waitds_citys) do
        if now - v.lasttime >= 10 then
            v.lasttime = now
            
            if v.status == 0 then
                moon.warn(string.format("allocate_url:\n%s", context.conf.allocate_url))
                -- pcall 只为保证这个轮询协程不因 httpc 异常而退出, 其余判定与失败处理逻辑保持原样
                local request_ok, response = pcall(httpc.post, context.conf.allocate_url, v.allocate_data)
                if not request_ok then
                    moon.error(string.format("allocate request failed:\n%s", tostring(response)))
                    response = {}
                end
                moon.warn(string.format("allocate response:\n%s", response))
                --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
                --local rsp_data = json.decode(response.body)
                local json_success, rsp_data = pcall(json.decode, response.body or "")
                if not json_success then
                    moon.error(string.format("json.decode response.body:\n%s", response.body))
                    v.failcnt = v.failcnt + 1
                else
                    local success, ret = allocate_cb(rsp_data)
                    if not success or not ret then
                        moon.error(string.format("allocate_cb rsp_data:\n%s", json.pretty_encode(rsp_data)))
                        v.failcnt = v.failcnt + 1
                    else
                        moon.info(string.format("allocate_cb rsp_data:\n%s", json.pretty_encode(rsp_data)))
                        v.ds_ip = ret.ds_ip
                        v.region = ret.region
                        v.serverssion = ret.serverssion

                        v.status = 1
                        v.failcnt = 0
                    end
                end
            elseif v.status == 1 then
                local get_url = context.conf.query_url .. "?name=" .. v.region
                moon.warn(string.format("query_url:\n%s", get_url))
                -- 同 status==0: pcall 只为保证轮询协程不因 httpc 异常而退出, 其余逻辑保持原样
                local request_ok, response = pcall(httpc.get, get_url)
                if not request_ok then
                    moon.error(string.format("query request failed:\n%s", tostring(response)))
                    response = {}
                end
                local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
                --local rsp_data = json.decode(response.body)
                local json_success, rsp_data = pcall(json.decode, response.body or "")
                if not json_success then
                    moon.error(string.format("json.decode response.body:\n%s", response.body))
                    v.failcnt = v.failcnt + 1
                else
                    local success, ret = query_cb(rsp_data)
                    if not success or not ret then
                        moon.error(string.format("query_cb rsp_data:\n%s", json.pretty_encode(rsp_data)))
                        v.failcnt = v.failcnt + 1
                    else
                        moon.info(string.format("query_cb rsp_data:\n%s", json.pretty_encode(rsp_data)))
                        v.ds_address = ret

                        v.status = 2
                        v.failcnt = 0
                    end
                end
            else
                v.failcnt = v.failcnt + 1
            end
        end
    end

    local allocated_citys = {}
    local fail_citys = {}
    for k, v in pairs(context.waitds_citys) do
        if v.status == 2 then
            allocated_citys[k] = v
        elseif v.failcnt > 5 then
            table.insert(fail_citys, k)
        end
    end
    for cityid, _ in pairs(allocated_citys) do
        context.waitds_citys[cityid] = nil
    end
    for _, cityid in ipairs(fail_citys) do
        local info = context.waitds_citys[cityid]
        moon.warn(string.format("CITYDS_WAIT_FAIL cityid:%d status:%s failcnt:%s region:%s",
            cityid, tostring(info and info.status), tostring(info and info.failcnt), tostring(info and info.region)))
        context.waitds_citys[cityid] = nil
    end
    
    if table.size(allocated_citys) > 0 then
        moon.warn(string.format("allocated_citys:\n%s", json.pretty_encode(allocated_citys)))
    end
    return allocated_citys
end

function Citymgr.SetNewDsCitys(allocated_citys)
    if table.size(allocated_citys) > 0 then
        moon.info(string.format("Citymgr.SetNewDsCitys allocated_citys:\n%s", json.pretty_encode(allocated_citys)))
    end
    for cityid, allocate_info in pairs(allocated_citys) do
        local city = {
            cityid = cityid,
            region = allocate_info.region,
            ds_address = allocate_info.ds_address,
            ds_ip = allocate_info.ds_ip,
            now_num = 0,
            pre_enter_num = 0,
            players = {},
            nid = 0,
            addr_dsnode = 0,
            create_ts = moon.time(),
        }

        -- 创建附近聊天频道
        local res = ChatLogic.NewNearbyChannel(cityid)
        if res.code ~= ErrorCode.None then
            moon.error(string.format("NewNearbyChannel cityid:%d, code:%d, error:%s", cityid, res.code, res.error))
        end

        local scope <close> = lock_run()
        context.citys[cityid] = city
        moon.info(string.format("Citymgr.SetNewDsCitys context.citys:\n%s", json.pretty_encode(context.citys)))
        if not context.citys[1] then
            moon.error(string.format("Citymgr.SetNewDsCitys context.citys[1] is nil"))
        end
    end
end

function Citymgr.AddWaitDSCitys(cityid, allocate_data)
    local scope <close> = lock_wait()

    context.waitds_citys[cityid] = {
        status = 0,
        lasttime = 0,
        failcnt = 0,
        ds_ip = "",
        region = "",
        serverssion = "",
        ds_address = "",
        allocate_data = allocate_data,
    }
end

function Citymgr.CheckCityRun()
    local function query_cb(rsp_data)
        -- 返回值第二参数为判死原因, 会进入 CITYDS_PROBE_DEAD 日志:
        -- gameservers_count_0=GS对象已被删(k8s回收/驱逐), count_N(N>1)=异常多实例,
        -- labels_missing=GS存在但标签异常, no_gameservers_field/empty_rsp=响应结构异常
        if not rsp_data then
            return false, "empty_rsp"
        end
        if not rsp_data.gameservers then
            return false, "no_gameservers_field"
        end
        if #rsp_data.gameservers ~= 1 then
            return false, "gameservers_count_" .. #rsp_data.gameservers
        end

        local gameserver = rsp_data.gameservers[1]
        if not gameserver.labels then
            return false, "labels_missing"
        end

        return true
    end

    if not serverconf.TEST_MODE then
        -- 检查是否有主城已死亡或者需要新创主城
        local now = moon.time()
        local dead_cityids = {}
        local canEnterRoom = {}
        for cityid, cityinfo in pairs(context.citys) do
            local get_url = context.conf.query_url .. "?name=" .. cityinfo.region
            -- httpc 在连接失败时会把错误文本放进 response.body, 直接 json.decode 会抛错;
            -- 抛错会让整个轮询协程永久退出(见 Init 的注释), 所以用 pcall 把失败收敛成一个判定结果。
            -- 注意: pcall 只负责不让轮询协程死掉 + 留下日志, 判定语义不变 ——
            -- 这个查询就是主城的存活探针: 查不到 / 响应不符合预期, 都判该城不可用并丢弃
            local query_ok, response = pcall(httpc.get, get_url)
            local rsp_data
            local fail_reason
            if query_ok then
                -- response 可能为 nil(httpc 某些失败路径不返回 table), 取 body 前必须先判空
                local body = (response and response.body) or ""
                local decode_ok, decoded = pcall(json.decode, body)
                if decode_ok then
                    rsp_data = decoded
                else
                    query_ok = false
                    fail_reason = "decode_fail"
                    moon.error(string.format("CheckCityRun json.decode failed cityid:%d url:%s body:\n%s",
                        cityid, get_url, tostring(body)))
                end
            else
                fail_reason = "http_fail"
                moon.error(string.format("CheckCityRun httpc.get failed cityid:%d url:%s err:%s",
                    cityid, get_url, tostring(response)))
            end

            local success = false
            if query_ok then
                success, fail_reason = query_cb(rsp_data)
            end

            if not success then
                if rsp_data ~= nil then
                    moon.error(string.format("CheckCityRun rsp_data:\n%s", json.pretty_encode(rsp_data)))
                end
                -- 探针判死留痕(路径B): 若为误杀, game侧不会出现对应的close/CITYDS_EXIT日志
                moon.warn(string.format("CITYDS_PROBE_DEAD cityid:%d region:%s reason:%s players:%d",
                    cityid, tostring(cityinfo.region), fail_reason or "unknown", table.size(cityinfo.players)))
                table.insert(dead_cityids, { cityid = cityid, reason = fail_reason or "unknown" })
            elseif (not cityinfo.addr_dsnode or cityinfo.addr_dsnode == 0)
                and cityinfo.create_ts and cityinfo.create_ts > 0
                and (now - cityinfo.create_ts) >= DS_LOGIN_TIMEOUT then
                -- DS 分配成功但长时间未完成 ConnectCity 登录(如 PB 版本不一致拒登后进程未退出等), 超时淘汰以便重新申请
                moon.warn(string.format("CITYDS_LOGIN_TIMEOUT cityid:%d region:%s elapsed:%ds",
                    cityid, tostring(cityinfo.region), now - cityinfo.create_ts))
                table.insert(dead_cityids, { cityid = cityid, reason = "ds_login_timeout" })
            elseif cityinfo.now_num < min_num then
                table.insert(canEnterRoom, cityid)
            end
        end

        for _, dead in pairs(dead_cityids) do
            local cityid = dead.cityid
            local cur_city = context.citys[cityid]
            -- 防止在 HTTP 探针让出期间 DS 刚完成 ConnectCity 登录被误杀
            if not (dead.reason == "ds_login_timeout" and cur_city and cur_city.addr_dsnode and cur_city.addr_dsnode > 0) then
                -- 销毁附近聊天频道
                local res = ChatLogic.RemoveNearbyChannel(cityid)
                if res.code ~= ErrorCode.None then
                    moon.error(string.format("RemoveNearbyChannel cityid:%d, code:%d", cityid, res.code))
                end
                Citymgr.DestroyCity(cityid, "probe:" .. dead.reason)
            end
        end

        if #canEnterRoom + table.size(context.waitds_citys) < 1 then
            moon.info("CheckCityRun #canEnterRoom = %d, table.size(context.waitds_citys) = %d", #canEnterRoom,
                table.size(context.waitds_citys))
            Citymgr.CreateCity()
        end
    end
end

-- 生成唯一房间ID（保留原逻辑）
local function generate_cityid()
    context.city_nowid = context.city_nowid + 1
    return context.city_nowid
end

function Citymgr.CreateCity()
    local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local cityid = generate_cityid()

    local city_info = {
        ds_id = cityid,
        chapter = 0,
        difficulty = 0,
        map_id = 0,
        boss_id = 0,
        server_ip = context.conf.mgr_host_ip,
        server_port = context.conf.mgr_host_port,
    }
    local _, pbdata = protocol.encodewithname("PBDsCreateData", city_info)
    local city_str = crypt.base64encode(pbdata)
    local allocate_data = {
        fleet = context.conf.fleet,
        room = city_str,
    }
    moon.info(string.format("CreateCity allocate_data =\n%s", json.pretty_encode(allocate_data)))
    Citymgr.AddWaitDSCitys(cityid, json.encode(allocate_data))
end

function Citymgr.DestroyCity(cityid, reason)
    local scope <close> = lock_run()

    local city = context.citys[cityid]
    if not city then
        return
    end
    -- reason: "ds_exit"=ds断链触发(DsNode.Exit, 路径A); "probe:xxx"=探针判死触发(路径B)
    moon.warn(string.format("CITYDS_DESTROY cityid:%d region:%s reason:%s players:%d",
        cityid, tostring(city.region), tostring(reason), table.size(city.players)))
    local notify_uids = {}
    for uid, _ in pairs(city.players) do
        context.uid_cityid[uid] = nil
        table.insert(notify_uids, uid)

        cluster.send(3999, "roommgr", "Roommgr.NotifyPlayerSwitchCity", { uid = uid, cityid = 0 })
    end
    context.send_users(notify_uids, {}, "City.OnDsDestory", { cityid = cityid })
    context.citys[cityid] = nil
end

function Citymgr.ConnectCity(req)
    local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if serverconf.TEST_MODE then
        return { code = ErrorCode.None, error = "连接主城成功" }
    end

    moon.warn(string.format("ConnectCity req:\n%s", json.pretty_encode(req)))
    moon.warn(string.format("ConnectCity context.citys:\n%s", json.pretty_encode(context.citys)))

    if not context.citys[req.cityid] then
        moon.error(string.format("ConnectCity req.cityid:%d, error:CityNotFound", req.cityid))
        return { code = ErrorCode.CityNotFound, error = "主城不存在" }
    end

    local city = context.citys[req.cityid]
    city.nid = req.nid
    city.addr_dsnode = req.addr_dsnode
    moon.warn(string.format("ConnectCity success context.citys:\n%s", json.pretty_encode(context.citys)))
    return { code = ErrorCode.None, error = "连接主城成功" }
end

function Citymgr.ApplyLoginToCity(uid)
    local function findFreeCity()
        local scope <close> = lock_run()
        -- 查找空闲主城加入
        for cityid, city in pairs(context.citys) do
            if city.addr_dsnode and city.now_num + city.pre_enter_num < min_num then
                -- city.pre_enter_num = city.pre_enter_num + 1
                return {
                    code = ErrorCode.None,
                    error = "允许加入",
                    cityid = cityid,
                    region = city.region,
                    ds_address = city.ds_address,
                    ds_ip = city.ds_ip,
                }
            end
        end

        for cityid, city in pairs(context.citys) do
            if city.now_num + city.pre_enter_num < max_num then
                -- city.pre_enter_num = city.pre_enter_num + 1
                return {
                    code = ErrorCode.None,
                    error = "允许加入",
                    cityid = cityid,
                    region = city.region,
                    ds_address = city.ds_address,
                    ds_ip = city.ds_ip,
                }
            end
        end

        return nil
    end

    -- 检查是否已在主城
    if context.uid_cityid[uid] then
        return { code = ErrorCode.CityAlreadyInCity, error = "已在其他主城", cityid = context.uid_cityid[uid] }
    end

    if not serverconf.TEST_MODE then
        local res = findFreeCity()
        if not res then
            return { code = ErrorCode.CityNotFound, error = "没有空闲主城" }
        end

        return res
    else
        local res = {
            code = ErrorCode.None,
            error = "允许加入",
            cityid = 1,
            region = "default",
            ds_address = "192.168.2.31-8888",
            ds_ip = "192.168.2.31",
        }
        if not context.citys[res.cityid] then
            local allocated_citys = {}
            allocated_citys[res.cityid] = {
                cityid = res.cityid,
                region = "default",
                ds_address = "192.168.2.31-8888",
                ds_ip = "192.168.2.31",
            }
            Citymgr.SetNewDsCitys(allocated_citys)
        end

        return res
    end
end

function Citymgr.GetCityidFromUid(uids)
    if not uids or table.size(uids) == 0 then
        return {}
    end

    local uid_cityid = {}
    for _, uid in pairs(uids) do
        local cityid = context.uid_cityid[uid]
        if cityid then
            uid_cityid[uid] = cityid
        end
    end

    return uid_cityid
end

function Citymgr.ApplySwitchCity(uid, cityid)
    local function findNowCity()
        local scope <close> = lock_run()

        local now_city = context.citys[cityid]
        if not now_city then
            return { code = ErrorCode.CityNotFound, error = "主城不存在", cityid = cityid }
        end
        if now_city.now_num >= max_num then
            return { code = ErrorCode.CityFull, error = "主城已满", cityid = cityid }
        end

        -- now_city.pre_enter_num = now_city.pre_enter_num + 1
        return {
            code = ErrorCode.None,
            error = "允许加入",
            cityid = cityid,
            region = now_city.region,
            ds_address = now_city.ds_address,
            ds_ip = now_city.ds_ip,
        }
    end

    local res = findNowCity()
    return res
end

function Citymgr.GetAllCityNum()
    local res = {}
    for cityid, city_info in pairs(context.citys) do
        res[cityid] = city_info.now_num
    end
    moon.info(string.format("GetAllCityNum res:\n%s", json.pretty_encode(res)))
    return res
end

function Citymgr.PlayerEnterCity(req)
    local function enterCity()
        local scope <close> = lock_run()

        if not context.citys[req.cityid] then
            moon.error(string.format("PlayerEnterCity uid:%d, cityid:%d, error:%s", req.uid, req.cityid, "主城不存在"))
            return { code = ErrorCode.CityNotFound, error = "主城不存在" }
        end
        local city = context.citys[req.cityid]
        city.now_num = city.now_num + 1
        city.players[req.uid] = 1
        context.uid_cityid[req.uid] = req.cityid

        return { code = ErrorCode.None, error = "进入主城成功" }
    end

    local res = enterCity()
    if res.code == ErrorCode.None then
        -- 加入附近频道
        local chat_ret = ChatLogic.JoinNearbyChannel(req.cityid, req.uid)
        if chat_ret.code ~= ErrorCode.None then
            moon.error(string.format("JoinNearbyChannel uid:%d, cityid:%d, code:%d, error:%s", req.uid, req.cityid,
                chat_ret.code, chat_ret.error))
        end
        -- 通知Roommgr玩家进入了主城
        cluster.send(3999, "roommgr", "Roommgr.NotifyPlayerSwitchCity", { uid = req.uid, cityid = req.cityid })
    end
    return res
end

function Citymgr.PlayerExitCity(req)
    local function exitCity()
        local scope <close> = lock_run()

        if not context.citys[req.cityid]
            or not context.uid_cityid[req.uid]
            or context.uid_cityid[req.uid] ~= req.cityid then
            return { code = ErrorCode.UserNotEnterCity, error = "玩家没进入" }
        end

        context.uid_cityid[req.uid] = nil
        local city = context.citys[req.cityid]
        city.now_num = city.now_num - 1
        city.players[req.uid] = nil

        return { code = ErrorCode.None, error = "退出主城成功" }
    end

    local res = exitCity()
    if res.code == ErrorCode.None then
        -- 退出附近频道
        local chat_ret = ChatLogic.LeaveNearbyChannel(req.cityid, req.uid)
        if chat_ret.code ~= ErrorCode.None then
            moon.error(string.format("LeaveNearbyChannel uid:%d, cityid:%d, code:%d, error:%s", req.uid, req.cityid,
                chat_ret.code, chat_ret.error))
        end
        -- 通知Roommgr玩家切换了主城
        cluster.send(3999, "roommgr", "Roommgr.NotifyPlayerSwitchCity", { uid = req.uid, cityid = 0 })
    end
    return res
end

function Citymgr.UpdateCityPlayer(req)
    local function updateCity()
        local scope <close> = lock_run()

        if not context.citys[req.cityid] then
            return
        end
        local city = context.citys[req.cityid]
        city.now_num = req.player_num
        city.pre_enter_num = 0
    end

    updateCity()
end

function Citymgr.SetCityDestroy(cityid)
    -- 销毁附近聊天频道
    local res = ChatLogic.RemoveNearbyChannel(cityid)
    if res.code ~= ErrorCode.None then
        moon.error(string.format("RemoveNearbyChannel cityid:%d, code:%d, error:%s", cityid, res.code, res.error or "nil"))
    end
    -- 调用来源是 DsNode.Exit: 即主城 ds 的 TCP 断开(路径A)
    Citymgr.DestroyCity(cityid, "ds_exit")
end

function Citymgr.Start()
    return true
end

function Citymgr.Shutdown()
    -- for _, n in pairs(context.citys) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Citymgr

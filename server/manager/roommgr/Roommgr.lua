local moon = require("moon")
local socket = require("moon.socket")
local common = require("common")
local cluster = require("cluster")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg --游戏配置
local Database = common.Database
local ErrorCode = common.ErrorCode
local lock_wait_room = require("moon.queue")()
local lock_away_uid = require("moon.queue")()
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local protocol = require("common.protocol_pb")
local RoomDef = require("common.def.RoomDef")
local ChatLogic = require("common.logic.ChatLogic")
local serverconf = require("serverconf")
local jencode = json.encode
local jdecode = json.decode

---@type roommgr_context
local context = ...

local listenfd
local maxplayers = 5

-- 卡死房间自愈参数: 兜底任何原因导致的state=1僵尸房间(玩家卡号)
local STUCK_CHECK_INTERVAL = 30  -- 僵尸房间巡检周期(秒)
-- DS地址下发给玩家后, DS登录中心服(ConnectRoomDS登记)的超时。
-- 注意: DS有可能从未与中心服建连(网络不可达/配置错/崩溃在loadmap后), 此时ConnectRoomDS
-- 一直不被调用, 断链救场链(DsNode.Exit补发)不存在, 该超时是此场景的唯一兜底(不是冗余)。
-- 时长对齐waitds原有等待窗口: failcnt>10共11次查询×≥10s间隔≈110s; 超时后房间复位,
-- 之后才连上的迟到DS由ConnectRoomDS的state校验拒绝并击杀
local DS_CONNECT_TIMEOUT = 110
local ROOM_MAX_PLAY_TIME = 7200  -- 整局最大时长(秒), 超时判死锁兜底复位(副本时长上限需策划确认)

---@class Roommgr
local Roommgr = {
    notify_uids = {},
    start_is_close = false,
}

function Roommgr.Init()
    -- 随机数种子
    local seed = os.time() + math.floor(tonumber(tostring(os.clock()):reverse():sub(1, 6)))
    math.randomseed(seed)
    print("Roommgr.Init Random seed initialized:", seed)
        
    context.rooms = {}          -- 全量房间数据存储
    context.uid_roomid = {}     -- uid到roomid的映射
    context.waitds_roomids = {} -- 等待中房间ID列表
    context.away_uids = {}      -- 暂离房间的uid列表
    context.roomid_addr_dsnode = {} -- 房间id对应的DS节点地址
    context.addr_db_server = moon.queryservice("db_server")
    context.ban_game_modes = {} -- 禁止游戏模式列表

    -- 新增定时器轮询
    moon.async(function()
        while true do
            moon.sleep(1000) -- 每秒检查一次
            local allocated_rooms, fail_rooms = Roommgr.CheckWaitDSRooms()
            Roommgr.NotifyDsRooms(allocated_rooms, fail_rooms)
        end
    end)
    moon.async(function()
        while true do
            moon.sleep(30000) -- 每30秒检查一次
            Roommgr.CheckAwayPlayers()
        end
    end)
    -- 卡死房间自愈巡检: 兜底DS启动失败/网络分区/DS假死等导致的state=1僵尸房间
    moon.async(function()
        while true do
            moon.sleep(STUCK_CHECK_INTERVAL * 1000)
            Roommgr.CheckStuckRooms()
        end
    end)

    -- 清理全部room记录
    Database.clear_all_room_keys(context.addr_db_server)

    return true
end

function Roommgr.CheckWaitDSRooms()
    local now = moon.time()
    local scope <close> = lock_wait_room()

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
            or not gameserver.labels["agones.dev/sdk-loadmap"]
            or gameserver.labels["agones.dev/sdk-loadmap"] ~= "true"
            or not gameserver.labels["agones.dev/sdk-clb_address"] then
            return false
        end

        return true, gameserver.labels["agones.dev/sdk-clb_address"]
    end
    
    for k, v in pairs(context.waitds_roomids) do
        if now - v.lasttime >= 10 then
            v.lasttime = now
            
            if v.status == 0 then
                local response = httpc.post(context.conf.allocate_url, v.allocate_data)
                print_r(response)
                -- moon.info(string.format("response = %s", json.pretty_encode(response)))
                --local rsp_data = json.decode(response.body)
                local json_success, rsp_data = pcall(json.decode, response.body or "")
                if not json_success then
                    v.failcnt = v.failcnt + 1
                else
                    local success, ret = allocate_cb(rsp_data)
                    if not success or not ret then
                        v.failcnt = v.failcnt + 1
                    else
                        v.ds_ip = ret.ds_ip
                        v.region = ret.region
                        v.serverssion = ret.serverssion

                        v.status = 1
                        v.failcnt = 0
                    end
                end
            elseif v.status == 1 then
                local get_url = context.conf.query_url .. "?name=" .. v.region
                -- print_r(get_url)
                moon.info("get_url = ", get_url)
                local response = httpc.get(get_url)
                --
                print_r(response)
                -- moon.info(string.format("response = %s", json.pretty_encode(response)))
                --local rsp_data = json.decode(response.body)
                local json_success, rsp_data = pcall(json.decode, response.body or "")
                if not json_success then
                    v.failcnt = v.failcnt + 1
                else
                    local success, ret = query_cb(rsp_data)
                    if not success or not ret then
                        v.failcnt = v.failcnt + 1
                    else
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

    local allocated_rooms = {}
    local fail_rooms = {}
    for k, v in pairs(context.waitds_roomids) do
        moon.info("roomid = %d, status = %d, failcnt = %d", k, v.status, v.failcnt)
        if v.status == 2 then
            allocated_rooms[k] = v
        elseif v.failcnt > 10 then
            -- table.insert(fail_rooms, k)
            fail_rooms[k] = v
        end
    end
    for roomid, _ in pairs(allocated_rooms) do
        context.waitds_roomids[roomid] = nil
    end
    for roomid, _ in pairs(fail_rooms) do
        context.waitds_roomids[roomid] = nil
    end
    --print("allocated_rooms")
    --print_r(allocated_rooms)

    return allocated_rooms, fail_rooms
end

-- 强制结束一局(卡死房间自愈/GM命令共用), 前向声明: NotifyDsRooms的fail分支
-- (分配失败)也要复用, 定义在下方
local force_end_play

function Roommgr.NotifyDsRooms(allocated_rooms, fail_rooms)
    for roomid, allocate_info in pairs(allocated_rooms) do

        local room = context.rooms[roomid]
        -- state==1防御: 房间可能已被GM强结/自愈复位(waitds残留场景), 不下发死地址
        if room and room.room_data.state == 1 then
            room.room_data.ds_address = allocate_info.ds_address
            room.room_data.ds_ip = allocate_info.ds_ip
            -- 记地址下发时刻: 供卡死房间巡检判定"DS超时未登录中心服"的启动失败型
            room.room_data.ds_notify_ts = moon.time()

            local notify_uids = {}
            for _, player in pairs(room.players) do
                table.insert(notify_uids, player.mem_info.uid)
            end
            context.send_users(notify_uids, {}, "Room.OnEnterDs", {
                roomid = roomid,
                ds_address = allocate_info.ds_address,
                ds_ip = allocate_info.ds_ip,
                }, {
                master_id = room.room_data.master_id,
                chapter = room.room_data.chapter,
                difficulty = room.room_data.difficulty,
                })
        end
    end

    for roomid, fail_info in pairs(fail_rooms) do
        local room = context.rooms[roomid]
        if room then
            -- 分配失败与启动失败共用复位路径(force_end_play的启动失败型分支):
            -- GameStartFailed通知/非暂离保持ready/暂离者补进定时退出列表/清early_retreat/
            -- 复位start_ts与redis持久化。此前fail分支不处理暂离者, 预备期离线玩家
            -- 会挂着is_ready=2卡死下次开局的全员is_ready==1校验
            force_end_play(roomid, "waitds:allocate_failed")
        end
    end
end

function Roommgr.CheckAwayPlayers()
    local function get_away_list()
        local scope <close> = lock_away_uid()

        local now_ts = moon.time()
        local away_list = {}
        for uid, away_value in pairs(context.away_uids) do
            if now_ts - away_value.away_time > 300 then
                -- 超过5分钟则执行退出房间
                away_list[uid] = away_value.roomid
            end
        end
        for uid, _ in pairs(away_list) do
            context.away_uids[uid] = nil
        end
        return away_list
    end
    
    local away_list = get_away_list()
    for uid, roomid in pairs(away_list) do
        if roomid == context.uid_roomid[uid] then
            Roommgr.SystemKickMember(roomid, uid)
        end
    end
end

function Roommgr.AddWaitDSRooms(roomid, allocate_data)
    local scope <close> = lock_wait_room()

    context.waitds_roomids[roomid] = {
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

-- 生成唯一房间ID（保留原逻辑）
local function generate_roomid()
    context.room_nowid = context.room_nowid + 1
    return context.room_nowid
end

function Roommgr.CreateRoom(req)
    if context.uid_roomid[req.msg.uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "用户已经在房间中", roomid = context.uid_roomid[req.msg.uid] }
    end
    --moon.info(string.format("Roommgr.CreateRoom self_info:\n%s", json.pretty_encode(req.self_info)))
    local room = RoomDef.newRoomWholeInfo()
    local roomid = generate_roomid()
    -- local roomid = 10001
    room.room_data.roomid = roomid
    room.room_data.is_open = req.msg.is_open
    room.room_data.needcheck = req.msg.needcheck
    room.room_data.needpwd = req.msg.needpwd
    room.room_data.pwd = req.msg.pwd
    room.room_data.chapter = req.msg.chapter
    room.room_data.difficulty = req.msg.difficulty
    room.room_data.describe = req.msg.describe
    room.room_data.master_id = req.msg.uid
    room.master_id = req.msg.uid
    room.master_name = req.self_info.nick_name

    local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { req.msg.uid })
    if err then
        moon.error(string.format("GetCityidFromUid uid:%d, error:%s", req.msg.uid, err))
    end
    if uid_cityid and uid_cityid[req.msg.uid] then
        table.insert(room.players,
            { is_ready = 1, mem_info = req.self_info, cityid = uid_cityid[req.msg.uid], is_early_retreat = 0 })
    else
        table.insert(room.players, { is_ready = 1, mem_info = req.self_info, cityid = 0, is_early_retreat = 0 })
    end
    -- moon.info(string.format("Roommgr.CreateRoom mem_info:\n%s", json.pretty_encode(room.players[1].mem_info)))
    
    -- 创建房间聊天频道
    local res = ChatLogic.NewRoomChannel(roomid)
    if res.code ~= ErrorCode.None then
        moon.error(string.format("NewRoomChannel roomid:%d, code:%d, error:%s", roomid, res.code, res.error))
        return { code = ErrorCode.ChatChannelCreateFailed, error = "创建房间聊天频道失败", roomid = roomid }
    end

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    --
    Database.upsert_room(context.addr_db_server, roomid, room_tags, redis_data)

    context.rooms[roomid] = room
    moon.debug(string.format("Roommgr.CreateRoom uid:%d, roomid:%d", req.msg.uid, roomid))
    context.uid_roomid[req.msg.uid] = roomid
    return { code = ErrorCode.None, error = "创建房间成功", roomid = roomid }
end

function Roommgr.SearchRooms(req)
    local result = {}

    if req.roomid then
        local room = context.rooms[req.roomid]
        if room then
            local search_data = RoomDef.newRoomSearchInfo()
            search_data.roomid = room.room_data.roomid
            search_data.chapter = room.room_data.chapter
            search_data.difficulty = room.room_data.difficulty
            search_data.playercnt = #room.players
            search_data.master_id = room.master_id
            search_data.master_name = room.master_name
            search_data.is_open = room.room_data.is_open
            search_data.needcheck = room.room_data.needcheck
            search_data.needpwd = room.room_data.needpwd
            search_data.describe = room.room_data.describe
            table.insert(result, search_data)
        end
    end

    return { code = ErrorCode.None, error = "搜索完成", roomid = req.roomid, search_data = result }
end

function Roommgr.ModRoom(req)
    local room = context.rooms[req.roomid]
    -- 房间不存在
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 验证房主权限
    if room.master_id ~= req.uid then
        return {
            code = ErrorCode.RoomPermissionDenied,
            error = "无修改权限",
            is_open = room.room_data.is_open,
            needcheck = room.room_data.needcheck,
            needpwd = room.room_data.needpwd,
            pwd = room.room_data.pwd,
            chapter = room.room_data.chapter,
            difficulty = room.room_data.difficulty,
            describe = room.room_data.describe,
        }
    end

    room.room_data.is_open = req.is_open or room.room_data.is_open
    room.room_data.needcheck = req.needcheck or room.room_data.needcheck
    room.room_data.needpwd = req.needpwd or room.room_data.needpwd
    room.room_data.pwd = req.pwd or room.room_data.pwd
    room.room_data.chapter = req.chapter or room.room_data.chapter
    room.room_data.difficulty = req.difficulty or room.room_data.difficulty
    room.room_data.describe = req.describe or room.room_data.describe

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.ModRoomData,
        sync_info = {
            room_data = room.room_data,
        },
    })

    return {
        code = ErrorCode.None,
        error = "修改完成",
        is_open = room.room_data.is_open,
        needcheck = room.room_data.needcheck,
        needpwd = room.room_data.needpwd,
        pwd = room.room_data.pwd,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty
    }
end

function Roommgr.ApplyToRoom(req)
    local room = context.rooms[req.msg.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在", roomid = req.msg.roomid }
    end

    -- 检查是否已在房间
    if context.uid_roomid[req.msg.uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "已在其他房间", roomid = context.uid_roomid[req.msg.uid] }
    end

    -- 检查是否可以申请
    if room.room_data.is_open == 0 or room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomNotOpen, error = "房间未开放" }
    end
    if room.room_data.needcheck ~= 1 then
        return { code = ErrorCode.RoomNotNeedCheck, error = "房间不需要审核" }
    end

    -- 检查重复申请
    for _, apply in pairs(room.apply_list) do
        if apply.uid == req.msg.uid then
            return { code = ErrorCode.RoomDuplicateApply, error = "已提交过申请", roomid = req.msg.roomid }
        end
    end

    -- 记录申请信息
    table.insert(room.apply_list, {
        uid = req.msg.uid,
        apply_info = req.apply_info,
        apply_time = moon.time()
    })

    -- 通知房主有新申请
    local notify_uids = {}
    table.insert(notify_uids, room.master_id)
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerApply,
        sync_info = {
            apply_list = room.apply_list,
        },
    })

    return { code = ErrorCode.None, error = "申请已提交", roomid = req.msg.roomid }
end

function Roommgr.DealApply(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 检查是否可以申请
    if room.room_data.is_open == 0 or room.room_data.state ~= 0 or room.room_data.needcheck ~= 1 then
        return { code = ErrorCode.RoomPermissionDenied, error = "无操作权限" }
    end

    -- 验证房主身份
    if room.master_id ~= req.master_uid then
        return { code = ErrorCode.RoomPermissionDenied, error = "无操作权限" }
    end

    -- 查找对应申请
    local apply_index = nil
    for i, apply in pairs(room.apply_list) do
        if apply.uid == req.deal_uid then
            apply_index = i
            break
        end
    end
    if not apply_index then
        return { code = ErrorCode.RoomApplyNotFound, error = "申请不存在" }
    end
    local apply_data = table.remove(room.apply_list, apply_index)

    -- 处理申请
    if req.deal_op == 1 then -- 同意申请
        -- 检查是否已在其他房间
        if context.uid_roomid[req.deal_uid] then
            return { code = ErrorCode.RoomAlreadyInRoom, error = "玩家已在其他房间" }
        end

        -- 检查房间是否已满
        if table.size(room.players) >= maxplayers then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end

        -- 添加玩家到房间
        local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { apply_data.apply_info.uid })
        if err then
            moon.error(string.format("GetCityidFromUid uid:%d, error:%s", apply_data.apply_info.uid, err))
        end
        local apply_cityid = 0
        if uid_cityid and uid_cityid[apply_data.apply_info.uid] then
            apply_cityid = uid_cityid[apply_data.apply_info.uid]
        end
        table.insert(room.players,
            { is_ready = 0, mem_info = apply_data.apply_info, cityid = apply_cityid, is_early_retreat = 0 })
        
        moon.debug(string.format("Roommgr.DealApply uid:%d, roomid:%d", req.deal_uid, req.roomid))
        context.uid_roomid[req.deal_uid] = req.roomid

        local room_tags = {
            is_open = room.room_data.is_open,
            chapter = room.room_data.chapter,
            difficulty = room.room_data.difficulty,
        }
        local redis_data = table.copy(room.room_data, true)
        redis_data.pwd = nil
        redis_data.playercnt = #room.players
        redis_data.master_id = room.master_id
        redis_data.master_name = room.master_name
        Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

        -- 通知申请玩家结果
        local notify_uids = {}
        table.insert(notify_uids, apply_data.apply_info.uid)
        context.send_users(notify_uids, {}, "Room.OnDealApplyRoomSync", {
            deal_op = req.deal_op,
            roomid = req.roomid,
        })

        -- 广播新成员加入
        local notify_uids = {}
        for _, player in pairs(room.players) do
            table.insert(notify_uids, player.mem_info.uid)
        end
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.PlayerEnter,
            sync_info = {
                master_id = room.master_id,
                players = {},
            }
        }
        table.insert(sync_msg.sync_info.players, {
            seat_idx = #room.players,
            is_ready = 0,
            mem_info = apply_data.apply_info,
            cityid = apply_cityid,
            is_early_retreat = 0,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    else
        -- -- 通知申请玩家结果
        -- local notify_uids = {}
        -- table.insert(notify_uids, apply_data.apply_info.uid)
        -- context.send_users(notify_uids, {}, "Room.OnDealApplyRoomSync", {
        --     deal_op = req.deal_op,
        --     roomid = req.roomid,
        -- })
    end

    local res = { code = ErrorCode.None, error = "操作成功", deal_uid = req.deal_uid, deal_op = req.deal_op }
    return res
end

function Roommgr.EnterRoom(req)
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local room = context.rooms[req.msg.roomid]
    if not room then
        moon.error(string.format("Roommgr.EnterRoom roomid:%d not found", req.msg.roomid))
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 检查是否已在房间 
    if context.uid_roomid[req.msg.uid] then
        moon.error(string.format("Roommgr.EnterRoom already in room uid:%d, roomid:%d, req.msg.roomid:%d", req.msg.uid,
            context.uid_roomid[req.msg.uid], req.msg.roomid))
        return { code = ErrorCode.RoomAlreadyInRoom, error = "已在其他房间", roomid = context.uid_roomid[req.msg.uid] }
    end

    -- 检查是否可以直接加入
    if room.room_data.is_open == 0 or room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomNotOpen, error = "房间未开放" }
    end

    -- 检查审核
    if room.room_data.needcheck == 1 then
        return { code = ErrorCode.RoomNeedCheck, error = "房间需要审核" }
    end

    -- 检查密码
    if room.room_data.needpwd == 1 and room.room_data.pwd ~= req.msg.pwd then
        return { code = ErrorCode.RoomPwdError, error = "密码错误" }
    end

    if table.size(room.players) >= maxplayers then
        return { code = ErrorCode.RoomFull, error = "房间已满" }
    end

    -- 添加玩家到房间
    local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { req.mem_info.uid })
    if err then
        moon.error(string.format("GetCityidFromUid uid:%d, error:%s", req.mem_info.uid, err))
    end
    local mem_cityid = 0
    if uid_cityid and uid_cityid[req.mem_info.uid] then
        mem_cityid = uid_cityid[req.mem_info.uid]
    end
    table.insert(room.players, { is_ready = 0, mem_info = req.mem_info, cityid = mem_cityid, is_early_retreat = 0 })
    moon.debug(string.format("Roommgr.EnterRoom uid:%d, roomid:%d", req.msg.uid, req.msg.roomid))
    context.uid_roomid[req.msg.uid] = req.msg.roomid
    moon.debug(string.format("Roommgr.EnterRoom context.uid_roomid=%s", json.pretty_encode(context.uid_roomid)))

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

    -- 广播新成员加入
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerEnter,
        sync_info = {
            master_id = room.master_id,
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = #room.players,
        is_ready = 0,
        mem_info = req.mem_info,
        cityid = mem_cityid,
        is_early_retreat = 0,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    return { code = ErrorCode.None, error = "操作成功", uid = req.msg.uid, roomid = req.msg.roomid }
end

function Roommgr.ReturnRoom(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local roomid = context.uid_roomid[req.uid]
    if not roomid then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    local room = context.rooms[roomid]
    if not room then
        moon.debug(string.format("Roommgr.ReturnRoom room not found, uid:%d, roomid:%d", req.uid, roomid))
        context.uid_roomid[req.uid] = nil
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证玩家是否在房间内
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        moon.debug(string.format("Roommgr.ReturnRoom member not found, uid:%d, roomid:%d", req.uid, roomid))
        context.uid_roomid[req.uid] = nil
        return { code = ErrorCode.RoomMemberNotFound, error = "不在该房间内" }
    end

    -- 更新准备状态（0-未准备 1-准备 2-暂离）
    if req.uid == room.room_data.master_id then
        room.players[member_index].is_ready = 1
    else
        room.players[member_index].is_ready = 0
    end

    -- 广播状态更新--排除返回者本人
    local notify_uids = {}
    for _, player in pairs(room.players) do
        if player.mem_info.uid ~= req.uid then
            table.insert(notify_uids, player.mem_info.uid)
        end
    end
    if #notify_uids > 0 then
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.PlayerReady,
            sync_info = {
                players = {},
            }
        }
        table.insert(sync_msg.sync_info.players, {
            seat_idx = member_index,
            is_ready = room.players[member_index].is_ready,
            mem_info = {
                uid = req.uid
            },
            is_early_retreat = room.players[member_index].is_early_retreat,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    end

    -- 回归房间
    local function return_room(return_uid, return_roomid)
        local scope <close> = lock_away_uid()

        local away_value = context.away_uids[return_uid]
        if away_value and away_value.roomid == return_roomid then
            context.away_uids[return_uid] = nil
        end
    end
    return_room(req.uid, roomid)

    -- 构造房间信息返回结构
    local res = {
        code = ErrorCode.None,
        error = "房间信息查询成功",
        room_data = room.room_data,
        member_datas = {}
    }

    -- 填充成员数据
    for i, member in pairs(room.players) do
        --moon.info(string.format("Roommgr.GetRoomInfo member.mem_info:\n%s", json.pretty_encode(member.mem_info)))
        table.insert(res.member_datas, {
            seat_idx = i,
            is_ready = member.is_ready,
            mem_info = member.mem_info,
            cityid = member.cityid,
            is_early_retreat = member.is_early_retreat,
            mode_monster_tags = member.mode_monster_tags,
        })
    end

    return res
end

function Roommgr.ExitRoom(req)
    moon.info("ExitRoom beg roomid = , uid = ", req.roomid, req.uid)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证玩家是否在房间内
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "不在该房间内" }
    end

    if room.room_data.state ~= 0 and not req.is_force then
        -- 提前撤离的玩家可以退出
        if not room.players[member_index].is_early_retreat or room.players[member_index].is_early_retreat ~= 1 then
            return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
        end
    end

    -- 移除玩家数据
    table.remove(room.players, member_index)
    moon.debug(string.format("Roommgr.ExitRoom uid:%d, roomid:%d", req.uid, req.roomid))
    context.uid_roomid[req.uid] = nil

    -- 房主退出特殊处理
    if req.uid == room.master_id then
        if #room.players > 0 then
            room.room_data.master_id = room.players[1].mem_info.uid
            room.master_id = room.players[1].mem_info.uid
            room.master_name = room.players[1].mem_info.nick_name
            room.players[1].is_ready = 1

            -- 广播状态更新
            if room.players[1].mode_monster_tags then
                local notify_uids = {}
                for _, player in pairs(room.players) do
                    table.insert(notify_uids, player.mem_info.uid)
                end
                if #notify_uids > 0 then
                    local sync_msg = {
                        roomid = room.room_data.roomid,
                        sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                        sync_info = {
                            room_data = room.room_data,
                            players = {},
                        }
                    }
                    table.insert(sync_msg.sync_info.players, {
                        seat_idx = 1,
                        mem_info = {
                            uid = room.players[1].mem_info.uid
                        },
                        mode_monster_tags = room.players[1].mode_monster_tags,
                    })
                    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
                end
            end
        end
    end

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

    -- 消除暂离房间
    local function clear_away_room(return_uid, return_roomid)
        local scope <close> = lock_away_uid()

        local away_value = context.away_uids[return_uid]
        if away_value and away_value.roomid == return_roomid then
            context.away_uids[return_uid] = nil
        end
    end
    clear_away_room(req.uid, req.roomid)

    -- 广播玩家退出
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    -- context.send_users(notify_uids, {}, "Room.OnMemberExit", {
    --     uid = req.uid,
    --     roomid = req.roomid,
    -- })
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerExit,
        sync_info = {
            roomdata = room.room_data,
            master_id = room.master_id,
            master_name = room.master_name,
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        is_ready = 0,
        mem_info = {
            uid = req.uid,
        },
        is_early_retreat = 0,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    if #room.players == 0 then
        -- 销毁房间聊天频道
        moon.warn("Roommgr.ExitRoom roomid:", req.roomid, "master_id:", req.uid)
        local res = ChatLogic.RemoveRoomChannel(req.roomid)
        if res.code ~= ErrorCode.None then
            moon.error(string.format("RemoveRoomChannel roomid:%d, code:%d, error:%s", req.roomid, res.code, res.error))
        end
        -- 从房间列表中移除
        context.rooms[req.roomid] = nil
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        Database.delete_room(context.addr_db_server, req.roomid)
    end

    return { code = ErrorCode.None, error = "退出成功", uid = req.uid, roomid = req.roomid }
end

function Roommgr.AwayRoom(req)
    moon.info("AwayRoom beg roomid = , uid = ", req.roomid, req.uid)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证玩家是否在房间内
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "不在该房间内" }
    end

    -- 更新准备状态（0-未准备 1-准备 2-暂离）
    room.players[member_index].is_ready = 2

    -- 广播状态更新
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerReady,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        is_ready = room.players[member_index].is_ready,
        mem_info = {
            uid = req.uid
        },
        is_early_retreat = room.players[member_index].is_early_retreat,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    -- 暂离房间
    local function away_room(away_uid, away_roomid)
        local scope <close> = lock_away_uid()

        context.away_uids[away_uid] = {
            roomid = away_roomid,
            away_time = moon.time(),
        }
    end
    if room.room_data.state == 0 then
        -- 未开始游戏的房间内设置暂离玩家进入定时退出列表
        away_room(req.uid, req.roomid)
    end

    return { code = ErrorCode.None, error = "暂离成功", uid = req.uid, roomid = req.roomid }
end

function Roommgr.EarlyRetreat(req)
    moon.info("EarlyRetreat beg roomid = , uid = ", req.roomid, req.uid)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 1 then
        return { code = ErrorCode.RoomInGame, error = "房间不在游戏中" }
    end

    -- 验证玩家是否在房间内
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "不在该房间内" }
    end

    -- 更新准备状态（0-未准备 1-准备 2-暂离 3-提前撤离）
    room.players[member_index].is_early_retreat = 1

    -- 广播状态更新
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerEarlyRetreat,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        is_ready = room.players[member_index].is_ready,
        mem_info = {
            uid = req.uid
        },
        is_early_retreat = room.players[member_index].is_early_retreat,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    return { code = ErrorCode.None, error = "提前撤离成功", uid = req.uid, roomid = req.roomid }
end

function Roommgr.KickMember(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 验证房主身份
    if room.master_id ~= req.self_uid then
        return { code = ErrorCode.RoomPermissionDenied, error = "无踢人权限" }
    end

    -- 查找被踢玩家
    local kick_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.kick_uid then
            kick_index = i
            break
        end
    end

    if not kick_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "目标玩家不在房间" }
    end

    -- 获取通知列表
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end

    -- 移除玩家
    table.remove(room.players, kick_index)
    moon.debug(string.format("Roommgr.KickMember uid:%d, roomid:%d", req.kick_uid, req.roomid))
    context.uid_roomid[req.kick_uid] = nil
    -- context.send_users(notify_uids, {}, "Room.OnMemberKick", {
    --     roomid = req.roomid,
    --     kick_uid = req.kick_uid,
    -- })
    -- 广播踢人通知
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerKick,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = kick_index,
        is_ready = 0,
        mem_info = {
            uid = req.kick_uid,
        },
        is_early_retreat = 0,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    return { code = ErrorCode.None, error = "踢出成功", roomid = req.roomid, kick_uid = req.kick_uid }
end

function Roommgr.SystemKickMember(roomid, kick_uid)
    local room = context.rooms[roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 查找被踢玩家
    local kick_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == kick_uid then
            kick_index = i
            break
        end
    end

    if not kick_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "目标玩家不在房间" }
    end

    -- 移除玩家
    table.remove(room.players, kick_index)
    moon.debug(string.format("Roommgr.SystemKickMember uid:%d, roomid:%d", kick_uid, roomid))
    context.uid_roomid[kick_uid] = nil

    -- 房主被踢出特殊处理
    if kick_uid == room.master_id then
        if #room.players > 0 then
            room.room_data.master_id = room.players[1].mem_info.uid
            room.master_id = room.players[1].mem_info.uid
            room.master_name = room.players[1].mem_info.nick_name
            room.players[1].is_ready = 1

            -- 广播状态更新
            if room.players[1].mode_monster_tags then
                local notify_uids = {}
                for _, player in pairs(room.players) do
                    table.insert(notify_uids, player.mem_info.uid)
                end
                if #notify_uids > 0 then
                    local sync_msg = {
                        roomid = room.room_data.roomid,
                        sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                        sync_info = {
                            room_data = room.room_data,
                            players = {},
                        }
                    }
                    table.insert(sync_msg.sync_info.players, {
                        seat_idx = 1,
                        mem_info = {
                            uid = room.players[1].mem_info.uid
                        },
                        mode_monster_tags = room.players[1].mode_monster_tags,
                    })
                    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
                end
            end
        end
    end

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

    -- 广播踢人通知
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    -- context.send_users(notify_uids, {}, "Room.OnMemberKick", {
    --     roomid = req.roomid,
    --     kick_uid = req.kick_uid,
    -- })
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerKick,
        sync_info = {
            roomdata = room.room_data,
            master_id = room.master_id,
            master_name = room.master_name,
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = kick_index,
        is_ready = 0,
        mem_info = {
            uid = kick_uid,
        },
        is_early_retreat = 0,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    if #room.players == 0 then
        -- 销毁房间聊天频道
        moon.warn("Roommgr.SystemKickMember roomid:", room.room_data.roomid, "master_id:", kick_uid)
        local res = ChatLogic.RemoveRoomChannel(room.room_data.roomid)
        if res.code ~= ErrorCode.None then
            moon.error(string.format("RemoveRoomChannel roomid:%d, code:%d, error:%s", room.room_data.roomid, res.code, res.error))
        end
        -- 从房间列表中移除
        context.rooms[room.room_data.roomid] = nil
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        Database.delete_room(context.addr_db_server, room.room_data.roomid)
    end

    return { code = ErrorCode.None, error = "踢出成功", roomid = roomid, kick_uid = kick_uid }
end

-- 新增邀请功能
function Roommgr.InviteMember(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 查找玩家在房间中的位置
    local self_index, invite_index = nil, nil
    local mem_name = ""
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            self_index = i
            mem_name = member.mem_info.nick_name
        end
        if member.mem_info.uid == req.invite_uid then
            invite_index = i
        end
    end
    if not self_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "自己不在房间内" }
    end
    if invite_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "玩家已在房间内" }
    end

    -- 查询被邀请玩家是否已在其他房间游戏中
    local other_roomid = context.uid_roomid[req.invite_uid]
    if other_roomid and other_roomid > 0 then
        -- 检查其他房间是否正在游戏中
        local other_room = context.rooms[other_roomid]
        if other_room and other_room.room_data.state ~= 0 then
            return { code = ErrorCode.OtherRoomInGame, error = "玩家已在其他游戏中" }
        end
    end

    -- 记录申请信息
    local had_invite = false
    for _, invite in pairs(room.invite_list) do
        if invite.invite_uid == req.invite_uid then
            invite.mem_uid = req.uid
            had_invite = true
            break
        end
    end
    if not had_invite then
        table.insert(room.invite_list, {
            mem_uid = req.uid,
            invite_uid = req.invite_uid,
            invite_time = moon.time()
        })
    end

    -- 通知被邀请方
    local notify_uids = {}
    table.insert(notify_uids, req.invite_uid)
    context.send_users(notify_uids, {}, "Room.OnInviteRoomSync", {
        roomid = room.room_data.roomid,
        mem_uid = req.invite_uid,
        mem_name = mem_name,
        room_info = room.room_data,
    })

    return { code = ErrorCode.None, error = "邀请已提交", uid = req.uid, roomid = req.roomid, invite_uid = req.invite_uid }
end

function Roommgr.DealInvite(req)
    local room = context.rooms[req.msg.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 检查是否已在其他房间
    if context.uid_roomid[req.msg.uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "你已在其他房间" }
    end

    -- 查找对应申请
    local invite_index = nil
    for i, invite in pairs(room.invite_list) do
        if invite.invite_uid == req.msg.uid then
            invite_index = i
            break
        end
    end
    
    if not invite_index then
        return { code = ErrorCode.RoomInviteNotFound, error = "邀请不存在" }
    end
    local invite_data = table.remove(room.invite_list, invite_index)

    -- 处理邀请
    if req.msg.deal_op == 1 then -- 同意邀请
        if table.size(room.players) >= maxplayers then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end
        -- 添加玩家到房间
        local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { req.invite_info.uid })
        if err then
            moon.error(string.format("GetCityidFromUid uid:%d, error:%s", req.invite_info.uid, err))
        end
        local invite_cityid = 0
        if uid_cityid and uid_cityid[req.invite_info.uid] then
            invite_cityid = uid_cityid[req.invite_info.uid]
        end
        table.insert(room.players, { is_ready = 0, mem_info = req.invite_info, cityid = invite_cityid, is_early_retreat = 0 })
        moon.debug(string.format("Roommgr.DealInvite uid:%d, roomid:%d", req.msg.uid, req.msg.roomid))
        context.uid_roomid[req.msg.uid] = req.msg.roomid

        local room_tags = {
            is_open = room.room_data.is_open,
            chapter = room.room_data.chapter,
            difficulty = room.room_data.difficulty,
        }
        local redis_data = table.copy(room.room_data, true)
        redis_data.pwd = nil
        redis_data.playercnt = #room.players
        redis_data.master_id = room.master_id
        redis_data.master_name = room.master_name
        Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

        -- 广播新成员加入
        local notify_uids = {}
        for _, player in pairs(room.players) do
            table.insert(notify_uids, player.mem_info.uid)
        end
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.PlayerEnter,
            sync_info = {
                master_id = room.master_id,
                players = {},
            }
        }
        table.insert(sync_msg.sync_info.players, {
            seat_idx = #room.players,
            is_ready = 0,
            mem_info = req.invite_info,
            cityid = invite_cityid,
            is_early_retreat = 0,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    else
        local notify_uids = {}
        table.insert(notify_uids, invite_data.mem_info)
        context.send_users(notify_uids, {}, "Room.OnDealInviteRoomSync", {
            invite_uid = invite_data.inviter_uid,
            deal_op = req.msg.deal_op,
        })
    end

    return { code = ErrorCode.None, error = "", uid = req.msg.uid, roomid = req.msg.roomid, deal_op = req.msg.deal_op }
end

function Roommgr.UpdateReadyStatus(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 查找玩家在房间中的位置
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            member_index = i
            break
        end
    end

    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "玩家不在房间内" }
    end

    -- 更新准备状态（0-未准备 1-准备 2-暂离）
    room.players[member_index].is_ready = req.ready_op

    -- 广播状态更新
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    -- context.send_users(notify_uids, {}, "Room.OnReadyStatusUpdate", {
    --     uid = req.uid,
    --     roomid = req.roomid,
    --     is_ready = req.ready_op,
    -- })
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerReady,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        is_ready = room.players[member_index].is_ready,
        mem_info = {
            uid = req.uid
        },
        is_early_retreat = room.players[member_index].is_early_retreat,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    return { code = ErrorCode.None, error = "更新准备状态", uid = req.uid, roomid = req.roomid, is_ready = req.is_ready }
end

function Roommgr.GetRoomInfo(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证请求者是否在房间内
    local in_room = false
    for _, member in pairs(room.players) do
        if member.mem_info.uid == req.uid then
            in_room = true
            break
        end
    end

    if not in_room then
        return { code = ErrorCode.RoomPermissionDenied, error = "无查看权限" }
    end

    -- 构造房间信息返回结构
    local res = {
        code = ErrorCode.None,
        error = "房间信息查询成功",
        room_data = room.room_data,
        member_datas = {}
    }

    -- 填充成员数据
    for i, member in pairs(room.players) do
        --moon.info(string.format("Roommgr.GetRoomInfo member.mem_info:\n%s", json.pretty_encode(member.mem_info)))
        table.insert(res.member_datas, {
            seat_idx = i,
            is_ready = member.is_ready,
            mem_info = member.mem_info,
            cityid = member.cityid,
            is_early_retreat = member.is_early_retreat,
            mode_monster_tags = member.mode_monster_tags,
        })
    end
    --moon.info(string.format("Roommgr.GetRoomInfo res:\n%s", json.pretty_encode(res)))
    return res
end

function Roommgr.RandomMapAndBoss(room_data)
    if table.size(GameCfg.GameChapter) <= 0 then
        return ErrorCode.ConfigError
    end

    local cur_idx = 0
    for idx, tmp_conf in pairs(GameCfg.GameChapter) do
        if tmp_conf.chapterid == room_data.chapter
            and tmp_conf.difficulty == room_data.difficulty then
            cur_idx = idx
            break
        end
    end
    if cur_idx == 0 then
        return ErrorCode.ConfigError
    end

    local tmp_conf = GameCfg.GameChapter[cur_idx]

    -- [随机鬼王] 鬼王入侵不再按 GameModeBoss 时间窗每日固定一只, 改走下方 GameChapter.bossid 权重随机;
    -- 要恢复每日固定制, 取消下面整段注释即可
    local sure_boss = false
    --[[ 鬼王入侵模式(每日固定鬼王, 已停用)
    local game_mode_cfg = GameCfg.GameMode[RoomDef.GameMode.BOSS_MODE]
    if game_mode_cfg
        and tmp_conf.chapterid >= game_mode_cfg.begin_id
        and tmp_conf.chapterid <= game_mode_cfg.end_id then
        local now_ts = moon.time()
        local game_boss_cfgs = GameCfg.GameModeBoss
        if game_boss_cfgs and table.size(game_boss_cfgs) > 0 then
            for _, game_boss_cfg in pairs(game_boss_cfgs) do
                if game_boss_cfg.time_start <= now_ts and game_boss_cfg.time_end >= now_ts then
                    room_data.boss_id = game_boss_cfg.boss_id
                    sure_boss = true
                    break
                end
            end
            if not sure_boss then
                room_data.boss_id = game_boss_cfgs[1].boss_id
                sure_boss = true
            end
        end
    end
    -- 随机鬼王(已停用) ]]

    local map_total_weight = 0
    for id, weight in pairs(tmp_conf.mapid) do
        map_total_weight = map_total_weight + weight
    end
    local map_rand = math.random(map_total_weight)
    for id, weight in pairs(tmp_conf.mapid) do
        map_rand = map_rand - weight
        if map_rand <= 0 then
            room_data.map_id = id
            break
        end
    end

    if not sure_boss then
        local boss_total_weight = 0
        for id, weight in pairs(tmp_conf.bossid) do
            boss_total_weight = boss_total_weight + weight
        end
        local boss_rand = math.random(boss_total_weight)
        for id, weight in pairs(tmp_conf.bossid) do
            boss_rand = boss_rand - weight
            if boss_rand <= 0 then
                room_data.boss_id = id
                break
            end
        end
    end

    return ErrorCode.None
end

function Roommgr.PreStart(room_id)
    local room = context.rooms[room_id]
    if not room then
        return false
    end

    local now_ts = moon.time()
    if room.room_data
        and room.room_data.pre_start
        and room.room_data.pre_start > 0
        and now_ts - room.room_data.pre_start < 10 then
        return false
    end

    room.room_data.pre_start = now_ts
    return true
end

function Roommgr.CheckPreStart(room_data)
    if room_data and room_data.pre_start and room_data.pre_start > 0 then
        local now_ts = moon.time()
        if now_ts - room_data.pre_start < 10 then
            return true
        end

        room_data.pre_start = 0
    end

    return false
end

function Roommgr.GetMasterAndChapter(room_id)
    local room = context.rooms[room_id]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    if Roommgr.start_is_close then
        return { code = ErrorCode.RoomStartClose, error = "开始游戏被关闭" }
    end

    local game_mode_cfgs = GameCfg.GameMode
    if game_mode_cfgs and table.size(game_mode_cfgs) > 0 then
        for _, game_mode_cfg in pairs(game_mode_cfgs) do
            if game_mode_cfg.begin_id <= room.room_data.chapter
                and room.room_data.chapter <= game_mode_cfg.end_id then
                if context.ban_game_modes[game_mode_cfg.id] then
                    return { code = ErrorCode.GameModeBan, error = "游戏模式被禁用" }
                end

                break
            end
        end
    end

    local mem_uids = {}
    for _, member in pairs(room.players) do
        -- 检查所有玩家准备状态
        if member.is_ready ~= 1 then
            moon.warn("Roommgr.GetMasterAndChapter uid, is_ready", member.mem_info.uid, member.is_ready)
            return { code = ErrorCode.RoomNotAllReady, error = "存在未准备玩家", error_uid = member.mem_info.uid }
        end
        table.insert(mem_uids, member.mem_info.uid)
    end

    local conf_idx = 0
    for idx, tmp_conf in pairs(GameCfg.GameChapter) do
        if tmp_conf.chapterid == room.room_data.chapter
            and tmp_conf.difficulty == room.room_data.difficulty then
            conf_idx = idx

            -- 检查玩家账户经验是否满足
            if tmp_conf.playerlvlimits and tmp_conf.playerlvlimits > 0 then
                for _, player in pairs(room.players) do
                    if not player.mem_info.account_exp
                        or player.mem_info.account_exp < tmp_conf.playerlvlimits then
                        if not player.mem_info.account_exp then
                            moon.error(string.format("player %d account_exp is nil mem_info: %s", player.mem_info.uid,
                                json.pretty_encode(player.mem_info)))
                        end
                        moon.warn(string.format(
                            "RoomPlayerAccountExpError uid=%d chapter=%d difficulty=%d account_exp=%s playerlvlimits=%d",
                            player.mem_info.uid, room.room_data.chapter, room.room_data.difficulty,
                            tostring(player.mem_info.account_exp), tmp_conf.playerlvlimits))
                        return { code = ErrorCode.RoomPlayerAccountExpError, error = "玩家账户等级不满足难度要求", error_uid = player.mem_info.uid }
                    end
                end
            end
            
            break
        end
    end

    -- 检查所有玩家记录
    local records_errcode = Roommgr.CheckRecords(room.room_data.chapter, room.room_data.difficulty, room.players)
    if not records_errcode then
        return { code = ErrorCode.BattleRecordsNotComplete, error = "检查玩家记录失败" }
    end

    return { code = ErrorCode.None,
        error = "获取房主和章节成功",
        master_id = room.master_id,
        chapter = room.room_data.chapter,
        mem_uids = mem_uids,
        conf_idx = conf_idx
    }
end

function Roommgr.CheckRecords(chapterid, difficulty, players)
    if difficulty == 1 then
        return true
    end

    local now_mode = RoomDef.GameMode.STORY_MODE
    local game_mode_cfgs = GameCfg.GameMode
    if game_mode_cfgs and table.size(game_mode_cfgs) > 0 then
        for _, game_mode_cfg in pairs(game_mode_cfgs) do
            if game_mode_cfg.begin_id <= chapterid and chapterid <= game_mode_cfg.end_id then
                now_mode = game_mode_cfg.id
                break
            end
        end
    end

    for member_index, info in pairs(players) do
        if now_mode == RoomDef.GameMode.STORY_MODE then
            if not info.story_line_record[chapterid] or info.story_line_record[chapterid] < difficulty - 1 then
                return false
            end
        elseif now_mode == RoomDef.GameMode.GHOST_GATE_MODE then
            if not info.ghost_gate_record[chapterid] or info.ghost_gate_record[chapterid] < difficulty - 1 then
                return false
            end
        elseif now_mode == RoomDef.GameMode.BOSS_MODE then
            if not info.boss_battle_record[chapterid] or info.boss_battle_record[chapterid] < difficulty - 1 then
                return false
            end
        elseif now_mode == RoomDef.GameMode.TOWER_MODE then
            if not info.tower_battle_record[chapterid] or info.tower_battle_record[chapterid] < difficulty - 1 then
                return false
            end
        else
            return false
        end
    end

    return true
end

function Roommgr.StartGame(req)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证房主身份
    if room.master_id ~= req.uid or room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomPermissionDenied, error = "无开始游戏权限" }
    end

    -- 检查所有玩家准备状态
    for _, player in pairs(room.players) do
        if player.is_ready ~= 1 then
            moon.warn("Roommgr.StartGame uid, is_ready", player.mem_info.uid, player.is_ready)
            return { code = ErrorCode.RoomNotAllReady, error = "存在未准备玩家", error_uid = player.mem_info.uid }
        end
    end

    local map_errcode = Roommgr.RandomMapAndBoss(room.room_data)
    if map_errcode ~= ErrorCode.None then
        return { code = map_errcode, error = "随机地图失败" }
    end

    -- 检查所有玩家记录
    -- local records_errcode = Roommgr.CheckRecords(room.room_data.chapter, room.room_data.difficulty, room.players)
    -- if not records_errcode then
    --     return { code = ErrorCode.BattleRecordsNotComplete, error = "检查玩家记录失败" }
    -- end

    -- [精力] 开局扣精力实扣结果: 传 DS(PBDsCreateData), 宝箱是否发放由 DS 按此判定
    -- map: uid -> 实扣值(10=足额, 0~9=不足额实扣数)
    -- 注: room_data 可能是从Redis反序列化的只读表(老房间重启后加载), 不能写入, 用局部变量传递
    local energy_paid_full = req.energy_paid_full or {}
    -- 准备进入DS
    local mode_key = room.room_data.chapter * 100 + room.room_data.difficulty
    local room_info = {
        ds_id = room.room_data.roomid,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
        map_id = room.room_data.map_id,
        boss_id = room.room_data.boss_id,
        redis_ip = context.conf.redis_nginx_ip,
        redis_port = context.conf.redis_nginx_port,
        server_ip = context.conf.mgr_host_ip,
        server_port = context.conf.mgr_host_port,
        uids = {},
        energy_paid_full = energy_paid_full,   -- uid->实扣精力值(10足额/0~9不足额)
    }
    -- uids(玩家列表)不受词条开关影响, 无论use_tags取值都必须下发给DS
    for _, player in pairs(room.players) do
        table.insert(room_info.uids, player.mem_info.uid)
    end
    if room.room_data.use_tags == 1 then
        for _, player in pairs(room.players) do
            if player.mem_info.uid == room.master_id then
                if player.mode_monster_tags and player.mode_monster_tags[mode_key] then
                    room_info.mode_monster_tags = player.mode_monster_tags[mode_key]
                else
                    room_info.mode_monster_tags = {}
                end
            end
        end
    else
        room_info.mode_monster_tags = {}
    end
    
    local _, pbdata = protocol.encodewithname("PBDsCreateData", room_info)
    local room_str = crypt.base64encode(pbdata)
    local allocate_data = {
        fleet = context.conf.fleet,
        room = room_str,
    }
    if not serverconf.TEST_MODE then
        Roommgr.AddWaitDSRooms(room.room_data.roomid, json.encode(allocate_data))
    end

    -- 更新房间状态
    room.room_data.state = 1   -- 游戏中状态
    room.room_data.start_ts = moon.time() -- 开局时刻: 供卡死房间巡检判定整局超时(死锁兜底)
    room.room_data.last_start_is_open = room.room_data.is_open
    room.room_data.is_open = 0 -- 游戏开始后关闭房间

    local room_tags = {
        is_open = room.room_data.is_open, -- 游戏开始后关闭房间
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, req.roomid, room_tags, redis_data)

    -- 通知玩家游戏准备开始
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.GameStart,
    }
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    if serverconf.TEST_MODE then
        -----临时通知所有玩家进入DS------------
        moon.warn("Roommgr.StartGame test_url get")
        local test_port = math.random(room.room_data.roomid - 2000, 10000)
        -- local test_url =
        --     "http://192.168.2.31:8080/job/LaunchGH-DS/buildWithParameters?token=WXCY&MAP=5200&DSID=" ..
        --     room.room_data.roomid .. "&PORT=" .. test_port
        local test_url = "http://192.168.2.31:8080/job/LaunchGH-DS/buildWithParameters?token=WXCY&MAP=" ..
            room.room_data.map_id ..
            "&DSID=" ..
            room.room_data.roomid ..
            "&PORT=" ..
            test_port ..
            "&UIDS=" ..
            table.concat(notify_uids, "p") ..
            "&CHAPTER=" .. room.room_data.chapter .. "&DIFFICULTY=" .. room.room_data.difficulty
        moon.info("Roommgr.StartGame test_url", test_url)
        -- print_r(httpc.get(test_url))

        Roommgr.notify_uids = {}
        for _, player in pairs(room.players) do
            table.insert(Roommgr.notify_uids, player.mem_info.uid)
            moon.error("OnEnterDs ", player.mem_info.uid)
        end
        moon.async(function()
            moon.sleep(40000) -- 40秒后发送
            local test_room = context.rooms[req.roomid]
            if test_room then
                test_room.room_data.ds_address = "192.168.2.31-" .. test_port
                test_room.room_data.ds_ip = "192.168.2.31"
            end
            context.send_users(Roommgr.notify_uids, {}, "Room.OnEnterDs", {
                roomid = req.roomid,
                ds_address = "192.168.2.31-" .. test_port,
                ds_ip = "192.168.2.31",
                master_id = room.room_data.master_id,
                chapter = room.room_data.chapter,
                difficulty = room.room_data.difficulty,
            }, {
                master_id = room.room_data.master_id,
                chapter = room.room_data.chapter,
                difficulty = room.room_data.difficulty,
            })
        end)
        -----临时通知所有玩家进入DS------------
    end

    return { code = ErrorCode.None, error = "游戏开始成功", roomid = req.roomid }
end

function Roommgr.GetRoomCreateData(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not req.roomid then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    
    local mode_key = room.room_data.chapter * 100 + room.room_data.difficulty
    local room_info = {
        ds_id = room.room_data.roomid,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
        map_id = room.room_data.map_id,
        boss_id = room.room_data.boss_id,
        redis_ip = context.conf.redis_nginx_ip,
        redis_port = context.conf.redis_nginx_port,
        uids = {},
    }
    -- uids(玩家列表)不受词条开关影响, 无论use_tags取值都必须下发给DS
    for _, player in pairs(room.players) do
        table.insert(room_info.uids, player.mem_info.uid)
    end
    if room.room_data.use_tags == 1 then
        for _, player in pairs(room.players) do
            if player.mem_info.uid == room.master_id then
                if player.mode_monster_tags and player.mode_monster_tags[mode_key] then
                    room_info.mode_monster_tags = player.mode_monster_tags[mode_key]
                else
                    room_info.mode_monster_tags = {}
                end
            end
        end
    else
        room_info.mode_monster_tags = {}
    end
    
    local _, pbdata = protocol.encodewithname("PBDsCreateData", room_info)
    local room_str = crypt.base64encode(pbdata)
    return { code = ErrorCode.None, error = "success", roomid = req.roomid, room_str = room_str }
end

function Roommgr.ConnectRoomDS(msg)
    local room = context.rooms[msg.roomid]
    if not room then
        moon.error("Roommgr.ConnectRoomDS room not found, roomid = ", msg.roomid)
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 迟到DS保护: DS可能极慢启动, 在启动失败自愈(110s)/GM强结/正常结束之后才连上中心服。
    -- 此时房间已复位, 该DS上跑的是已废弃对局——拒绝注册并令其退出(ConnectRoomDS是
    -- clusterd.send异步调用, 返回错误码无人消费, 必须主动杀)。不拦的话:
    -- 1)注册表残留/覆盖错乱该房间救场链; 2)该DS注册后无人再杀它, Agones Pod泄漏
    if room.room_data.state ~= 1 then
        moon.error(string.format("Roommgr.ConnectRoomDS room not in game(late ds), roomid = %d, state = %d",
            msg.roomid, room.room_data.state))
        cluster.send(msg.nid, msg.addr_dsnode, "DsNode.Exit", { silent = true })
        return { code = ErrorCode.RoomInvalidState, error = "房间不在游戏中(迟到DS)" }
    end

    context.roomid_addr_dsnode[msg.roomid] = {
        nid = msg.nid,
        addr_dsnode = msg.addr_dsnode,
    }
    moon.warn(string.format("ConnectRoomDS success context.rooms:\n%s", json.pretty_encode(context.rooms)))
    return { code = ErrorCode.None, error = "连接房间DS成功" }
end

-- 强制结束一局(卡死房间自愈/GM命令共用): 复位语义与正常PlayEnd严格对齐
-- 房间: state=0, is_open恢复开局前值, 清ds_address/ds_ip与时间戳
-- 玩家: 整局死锁型(DS已登记)走PlayEnd语义——NotifyPlayEnd拉玩家回房间态,
--       ready重置(房主1/成员0), 暂离者(is_ready=2)进定时退出列表, 清early_retreat;
--       启动失败型(DS从未登记)走waitds分配失败分支语义——GameStartFailed通知,
--       不动ready(全员仍为准备态, 玩家可立即重开, 与NotifyDsRooms fail分支一致)
-- DS:   清roomid_addr_dsnode并以silent通知DsNode.Exit让其自杀交还Agones(不复位后
--       不补发PlayEnd); 若此后仍有旧PlayEnd到达, 会被state~=1与roomid_addr_dsnode双重校验拦截
-- 竞态: 入口二次校验state==1——扫描到复位之间对局可能已正常结束, 已复位则跳过
force_end_play = function(roomid, reason)
    local room = context.rooms[roomid]
    if not room or room.room_data.state ~= 1 then
        return false, "room not in game"
    end

    -- 作废waitds中的分配请求(GM可强结分配中的房间): 不清的话分配结果稍后到达,
    -- NotifyDsRooms会把死地址下发给已复位的房间
    context.waitds_roomids[roomid] = nil

    local addr_info = context.roomid_addr_dsnode[roomid]
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end

    if addr_info then
        -- 整局死锁型: 对齐PlayEnd的玩家通知(客户端从DS回房间态, OutPlay会
        -- 通知DS退出并恢复is_online/好友状态, GameEnd sync解锁lock_item_role)
        context.send_users(notify_uids, {}, "User.NotifyPlayEnd", {
            roomid = roomid,
            need_exit_room = false,
        })
    else
        -- 启动失败型: 玩家拿死地址卡在进副本, 对齐分配失败分支(客户端已处理:
        -- GameStartFailed sync会解锁lock_item_role并回到房间界面)
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
            roomid = roomid,
            sync_type = RoomDef.SyncType.GameStartFailed,
        })
    end

    -- 玩家状态复位(两种类型统一处理暂离与提前撤退残留):
    -- AwayRoom无state检查, 战斗预备期(分配等待/下发等待)即可标is_ready=2且不进
    -- away列表——不补录会永远挂着暂离态, 卡死下次开局的全员is_ready==1校验;
    -- EarlyRetreat只查state==1, 预备期也可设置, 残留必须清零
    for _, player in pairs(room.players) do
        if player.is_ready == 2 then
            -- 暂离玩家补进定时退出列表(与PlayEnd的away_room一致, 5分钟后SystemKick)
            local scope <close> = lock_away_uid()
            context.away_uids[player.mem_info.uid] = {
                roomid = roomid,
                away_time = moon.time(),
            }
        elseif addr_info then
            -- 整局死锁型: 战后回未准备态(房主默认就绪, 与PlayEnd一致)
            if player.mem_info.uid == room.room_data.master_id then
                player.is_ready = 1
            else
                player.is_ready = 0
            end
        end
        -- else 启动失败型: 非暂离玩家保持ready(开局时全员1, 可立即重开,
        -- 与waitds分配失败分支语义一致)
        player.is_early_retreat = 0
    end

    -- 房间状态复位(两种类型共用, 与PlayEnd一致)
    -- 注: room_data为const保护表, 时间戳清零用0而非nil(nil会让key缺失, 再写触发只读保护)
    room.room_data.state = 0
    room.room_data.is_open = room.room_data.last_start_is_open
    room.room_data.ds_address = ""
    room.room_data.ds_ip = ""
    room.room_data.start_ts = 0
    room.room_data.ds_notify_ts = 0

    -- redis持久化(与PlayEnd一致)
    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, roomid, room_tags, redis_data)

    -- 清DS注册并通知DS退出(silent: 复位已在中心服完成, DS无需再补发PlayEnd)
    context.roomid_addr_dsnode[roomid] = nil
    if addr_info then
        cluster.send(addr_info.nid, addr_info.addr_dsnode, "DsNode.Exit", { silent = true })
    end

    moon.error(string.format("Roommgr force_end_play roomid = %d, reason = %s, players = %d",
        roomid, reason, #notify_uids))
    return true
end

-- 卡死房间巡检: 兜底任何原因导致的state=1僵尸房间
--  a) 启动失败型: DS地址已下发, 但超时未登录中心服(未登记roomid_addr_dsnode)
--     ——覆盖DS启动阶段崩溃/Pod被杀, dgate无条目可报的窗口
--  b) 整局死锁型: DS已登记但整局远超最大时长——覆盖半开连接/UE5假死,
--     dgate收不到close事件、断链救场链(DsNode.Exit补发PlayEnd)永不触发的窗口
-- 不误杀: waitds分配中的房间、正常时长内、无时间戳的存量局(0=未打点, 改动上线前已在打的旧房间)
function Roommgr.CheckStuckRooms()
    local now = moon.time()
    local stuck = {}
    for roomid, room in pairs(context.rooms) do
        if room.room_data.state == 1 and not context.waitds_roomids[roomid] then
            if not context.roomid_addr_dsnode[roomid] then
                if room.room_data.ds_notify_ts > 0 and now - room.room_data.ds_notify_ts > DS_CONNECT_TIMEOUT then
                    stuck[#stuck + 1] = { roomid = roomid, reason = "ds_not_connected" }
                end
            elseif room.room_data.start_ts > 0 and now - room.room_data.start_ts > ROOM_MAX_PLAY_TIME then
                stuck[#stuck + 1] = { roomid = roomid, reason = "play_timeout" }
            end
        end
    end
    for _, item in ipairs(stuck) do
        force_end_play(item.roomid, "stuck:" .. item.reason)
    end
    return #stuck
end

function Roommgr.PlayEnd(msg)
    moon.warn("Roommgr.PlayEnd roomid = ", msg.roomid)
    local room = context.rooms[msg.roomid]
    if not room then
        moon.error("Roommgr.PlayEnd room not found, roomid = ", msg.roomid)
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    if not msg.nid or not msg.addr_dsnode then
        moon.error("Roommgr.PlayEnd room ds link invalid(1), roomid = ", msg.roomid)
        return { code = ErrorCode.RoomDsLinkInvalid, error = "房间ds链接非法" }
    end
    local addr_dsnode = context.roomid_addr_dsnode[msg.roomid]
    if not addr_dsnode or addr_dsnode.nid ~= msg.nid or addr_dsnode.addr_dsnode ~= msg.addr_dsnode then
        -- 多为 DsNode.Exit 的补发救场被拦: 发送者不是当前局的注册 dsnode(如上一局
        -- 的旧 dsnode 延迟退出)。此前该分支静默, 无法区分"救场被拦"与"消息丢失"
        moon.error("Roommgr.PlayEnd room ds link invalid(2), roomid = ", msg.roomid)
        return { code = ErrorCode.RoomDsLinkInvalid, error = "房间ds链接非法" }
    end

    if room.room_data.state ~= 1 then
        moon.error("Roommgr.PlayEnd room state error, roomid, state = ", msg.roomid, room.room_data.state)
        return { code = ErrorCode.RoomInvalidState, error = "房间状态错误" }
    end

    room.room_data.state = 0
    room.room_data.is_open = room.room_data.last_start_is_open -- 游戏结束后恢复房间
    room.room_data.ds_address = ""
    room.room_data.ds_ip = ""
    -- 清自愈巡检时间戳(用0而非nil, const表key缺失后再写会触发只读保护)
    room.room_data.start_ts = 0
    room.room_data.ds_notify_ts = 0

    local send_data = {
        roomid = msg.roomid,
        need_exit_room = false,
    }
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    context.send_users(notify_uids, {}, "User.NotifyPlayEnd", send_data)

    -- 将暂离状态玩家设置到定时退出列表
    local function away_room(roomid, uid)
        moon.error("Roommgr.PlayEnd away_room roomid, uid", roomid, uid)
        local scope <close> = lock_away_uid()

        context.away_uids[uid] = {
            roomid = roomid,
            away_time = moon.time(),
        }
    end
    for _, player in pairs(room.players) do
        if player.is_ready == 2 then
            away_room(room.room_data.roomid, player.mem_info.uid)
        else
            if player.mem_info.uid == room.room_data.master_id then
                player.is_ready = 1
            else
                player.is_ready = 0
            end
        end
        player.is_early_retreat = 0
    end

    local room_tags = {
        is_open = room.room_data.is_open, -- 游戏开始后关闭房间
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, msg.roomid, room_tags, redis_data)

    context.roomid_addr_dsnode[msg.roomid] = nil
    return { code = ErrorCode.None, error = "游戏结束成功" }
end

function Roommgr.MemberChangeRoleInfo(msg)
    local room = context.rooms[msg.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    -- if room.room_data.state ~= 0 then
    --     return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    -- end

    -- 查找玩家在房间中的位置
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == msg.uid then
            member_index = i
            break
        end
    end

    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "玩家不在房间内" }
    end

    -- 更新角色
    moon.warn(string.format("Roommgr.MemberChangeRoleInfo role_info:\n%s", json.pretty_encode(msg.role_info)))
    local magic_item_id = 0
    if msg.role_info.magic_item
        and msg.role_info.magic_item.common_info
        and msg.role_info.magic_item.common_info.config_id then
        magic_item_id = msg.role_info.magic_item.common_info.config_id
    end
    room.players[member_index].mem_info.cur_show_role = {
        config_id = msg.role_info.config_id,
        skins = msg.role_info.skins,
        magic_item_id = magic_item_id,
    }
    moon.info(string.format("Roommgr.MemberChangeRoleInfo room.players[member_index].mem_info.cur_show_role:\n%s",
        json.pretty_encode(room.players[member_index].mem_info.cur_show_role)))

    -- 广播状态更新
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    -- context.send_users(notify_uids, {}, "Room.OnReadyStatusUpdate", {
    --     uid = req.uid,
    --     roomid = req.roomid,
    --     is_ready = req.ready_op,
    -- })
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerChangeRoleInfo,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        mem_info = {
            uid = msg.uid,
            cur_show_role = room.players[member_index].mem_info.cur_show_role
        },
    })
    moon.info(string.format("Roommgr.MemberChangeRoleInfo sync_msg:\n%s", json.pretty_encode(sync_msg)))
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    return { code = ErrorCode.None }
end

function Roommgr.MemberChangeAccountExp(msg)
    local room = context.rooms[msg.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    -- if room.room_data.state ~= 0 then
    --     return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    -- end

    -- 查找玩家在房间中的位置
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == msg.uid then
            member_index = i
            break
        end
    end

    if not member_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "玩家不在房间内" }
    end

    -- 更新玩家经验
    room.players[member_index].mem_info.account_exp = msg.account_exp

    -- 广播状态更新
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    -- context.send_users(notify_uids, {}, "Room.OnReadyStatusUpdate", {
    --     uid = req.uid,
    --     roomid = req.roomid,
    --     is_ready = req.ready_op,
    -- })
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerChangeAccountExp,
        sync_info = {
            players = {},
        }
    }
    table.insert(sync_msg.sync_info.players, {
        seat_idx = member_index,
        mem_info = {
            uid = msg.uid,
            account_exp = msg.account_exp,
        },
    })
    moon.info(string.format("Roommgr.MemberChangeAccountExp sync_msg:\n%s", json.pretty_encode(sync_msg)))
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
end

function Roommgr.NotifyPlayerSwitchCity(uid, cityid)
    local roomid = context.uid_roomid[uid]
    if not roomid then
        return
    end
    local room = context.rooms[roomid]
    if not room then
        moon.debug(string.format("Roommgr.NotifyPlayerSwitchCity room not found, uid:%d, roomid:%d", uid, roomid))
        context.uid_roomid[uid] = nil
        return
    end

    -- 验证玩家是否在房间内
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == uid then
            member_index = i
            break
        end
    end
    if not member_index then
        moon.debug(string.format("Roommgr.NotifyPlayerSwitchCity member not found, uid:%d, roomid:%d", uid, roomid))
        context.uid_roomid[uid] = nil
        return
    end

    -- 更新主城id
    room.players[member_index].cityid = cityid

    -- 广播状态更新--排除返回者本人
    local notify_uids = {}
    for _, player in pairs(room.players) do
        if player.mem_info.uid ~= uid then
            table.insert(notify_uids, player.mem_info.uid)
        end
    end
    if #notify_uids > 0 then
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.PlayerSwitchCity,
            sync_info = {
                players = {},
            }
        }
        table.insert(sync_msg.sync_info.players, {
            seat_idx = member_index,
            mem_info = {
                uid = uid
            },
            cityid = cityid,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    end
end

function Roommgr.NotifyPlayersSwitchCity(uids_cityids)
    if not uids_cityids or table.size(uids_cityids) <= 0 then
        return
    end

    for uid, cityid in pairs(uids_cityids) do
        Roommgr.NotifyPlayerSwitchCity(uid, cityid)
    end
end

function Roommgr.UpdatePlayerRecord(update_data)
    local room = context.rooms[update_data.roomid]
    if not room then
        return
    end

    -- 查找玩家在房间中的位置
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == update_data.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        return
    end

    -- 更新records
    room.players[member_index].story_line_record = update_data.records.story_line_record
    room.players[member_index].ghost_gate_record = update_data.records.ghost_gate_record
    room.players[member_index].boss_battle_record = update_data.records.boss_battle_record
    room.players[member_index].tower_battle_record = update_data.records.tower_battle_record
end

function Roommgr.UpdatePlayerModeTags(update_data)
    local room = context.rooms[update_data.roomid]
    if not room then
        return
    end

    -- 查找玩家在房间中的位置
    local member_index = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == update_data.uid then
            member_index = i
            break
        end
    end
    if not member_index then
        return
    end

    -- 更新mode_monster_tags
    room.players[member_index].mode_monster_tags = update_data.mode_monster_tags

    if room.room_data.master_id == update_data.uid then
        -- 广播状态更新
        local notify_uids = {}
        for _, player in pairs(room.players) do
            table.insert(notify_uids, player.mem_info.uid)
        end
        if #notify_uids > 0 then
            local sync_msg = {
                roomid = room.room_data.roomid,
                sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                sync_info = {
                    room_data = room.room_data,
                    players = {},
                }
            }
            table.insert(sync_msg.sync_info.players, {
                seat_idx = member_index,
                mem_info = {
                    uid = update_data.uid
                },
                mode_monster_tags = update_data.mode_monster_tags,
            })
            context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
        end
    end
end

function Roommgr.ModMaster(now_master_id, roomid, mod_master_id)
    local room = context.rooms[roomid]
    if not room then
        return ErrorCode.RoomNotFound
    end
    if room.room_data.state ~= 0 then
        return ErrorCode.RoomInGame
    end
    if now_master_id == mod_master_id then
        return ErrorCode.RoomMemberNotFound
    end

    if room.room_data.master_id ~= now_master_id then
        return ErrorCode.RoomPermissionDenied
    end

    local now_master_seat_idx = 0
    local notify_uids = {}
    for idx, player in pairs(room.players) do
        if player.mem_info.uid == mod_master_id then
            now_master_seat_idx = idx
            if player.is_ready == 2 then
                return ErrorCode.RoomMemberNotFound
            end
        end
        table.insert(notify_uids, player.mem_info.uid)
    end
    if now_master_seat_idx == 0 then
        return ErrorCode.RoomMemberNotFound
    end

    -- 取消所有非暂离玩家的准备状态
    for _, player in pairs(room.players) do
        if player.is_ready == 1 then
            player.is_ready = 0
        end
    end

    -- 修改房主
    room.room_data.master_id = room.players[now_master_seat_idx].mem_info.uid
    room.master_id = room.players[now_master_seat_idx].mem_info.uid
    room.master_name = room.players[now_master_seat_idx].mem_info.nick_name
    room.players[now_master_seat_idx].is_ready = 1

    if #notify_uids > 0 then
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.MasterChange,
            sync_info = {
                master_id = room.master_id,
            }
        }
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    end

    -- 广播房间词条更新
    if room.players[now_master_seat_idx].mode_monster_tags then
        if #notify_uids > 0 then
            local sync_msg = {
                roomid = room.room_data.roomid,
                sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                sync_info = {
                    room_data = room.room_data,
                    players = {},
                }
            }
            table.insert(sync_msg.sync_info.players, {
                seat_idx = now_master_seat_idx,
                mem_info = {
                    uid = room.players[now_master_seat_idx].mem_info.uid
                },
                mode_monster_tags = room.players[now_master_seat_idx].mode_monster_tags,
            })
            context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
        end
    end

    local room_tags = {
        is_open = room.room_data.is_open,
        chapter = room.room_data.chapter,
        difficulty = room.room_data.difficulty,
    }
    local redis_data = table.copy(room.room_data, true)
    redis_data.pwd = nil
    redis_data.playercnt = #room.players
    redis_data.master_id = room.master_id
    redis_data.master_name = room.master_name
    Database.upsert_room(context.addr_db_server, room.room_data.roomid, room_tags, redis_data)

    return ErrorCode.None
end

function Roommgr.StartGameIsClose(is_close)
    Roommgr.start_is_close = is_close
end

function Roommgr.ChangeNeedUseTags(req)
    local room = context.rooms[req.roomid]
    -- 房间不存在
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 验证房主权限
    if room.master_id ~= req.uid then
        return {
            code = ErrorCode.RoomPermissionDenied,
            error = "无修改权限",
            use_tags = room.room_data.use_tags,
        }
    end

    room.room_data.use_tags = req.use_tags or room.room_data.use_tags

    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end

    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.ModRoomData,
        sync_info = {
            room_data = room.room_data,
        },
    })

    return {
        code = ErrorCode.None,
        error = "修改完成",
        use_tags = room.room_data.use_tags,
    }
end

function Roommgr.GMAddBanGameMode(game_mode_id)
    context.ban_game_modes[game_mode_id] = true
end

-- GM强制结束一局: 传roomid, 或传uid经uid_roomid定位, 紧急解卡死号, 无需重启roommgr
-- 复位语义与自愈巡检一致(玩家/房间状态恢复对齐PlayEnd/分配失败分支)
function Roommgr.GMForceEndRoom(roomid, uid)
    if not roomid and uid then
        roomid = context.uid_roomid[uid]
    end
    if not roomid then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在(uid未在房间或roomid无效)" }
    end
    local ok, reason = force_end_play(roomid, "gm_force")
    if not ok then
        return { code = ErrorCode.RoomInvalidState, error = "房间不在游戏中或不存在" }
    end
    return { code = ErrorCode.None, error = "强制结束成功", roomid = roomid }
end

function Roommgr.GMRemoveBanGameMode(game_mode_id)
    context.ban_game_modes[game_mode_id] = nil
end

function Roommgr.Start()
    return true
end

function Roommgr.Shutdown()
    -- for _, n in pairs(context.rooms) do
    --     socket.close(n.fd)
    -- end
    if listenfd then
        socket.close(listenfd)
    end
    moon.quit()
    return true
end

return Roommgr

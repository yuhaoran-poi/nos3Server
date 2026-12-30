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
local moon_queue = require("moon.queue")
local room_redis_locks = {}
local room_redis_refs = {}
local creating_room_uids = {}
local away_token_seq = 0
local httpc = require("moon.http.client")
local json = require("json")
local crypt = require("crypt")
local protocol = require("common.protocol_pb")
local RoomDef = require("common.def.RoomDef")
local GuildDef = require("common.def.GuildDef")
local UserAttrDef = require("common.def.UserAttrDef")
local ProtoEnum = require("tools.ProtoEnum")
local ChatLogic = require("common.logic.ChatLogic")
local CommonCfgDef = require("common.def.CommonCfgDef")
local serverconf = require("serverconf")
local jencode = json.encode
local jdecode = json.decode

---@type roommgr_context
local context = ...

local listenfd
local maxplayers = 5
local function get_room_max_players(chapter)
    local cid = tonumber(chapter) or 0
    if cid >= 5001 and cid <= 6000 then
        return 3
    end
    return maxplayers
end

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
    context.room_idle = {}      -- 房间等待态防挂机计时(纯内存,不污染room_data/Redis)
    context.recent_left_rooms = {} -- 主动退房/被踢冷却(uid->{roomid=expire_ts})
    context.roomid_addr_dsnode = {} -- 房间id对应的DS节点地址
    context.addr_db_server = moon.queryservice("db_server")
    context.addr_db_redis = moon.queryservice("db_mgr")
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
            moon.sleep(5000) -- 每5秒检查一次离线暂离玩家
            Roommgr.CheckAwayPlayers()
        end
    end)
    -- 等待态防挂机巡检: 房主长时间未开局/队员长时间未准备/单人及私密房兜底清理
    moon.async(function()
        while true do
            moon.sleep(3000)
            Roommgr.CheckIdleRooms()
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

-- 仅在实际请求时记录结果，不输出 URL、响应正文或每秒重复的等待状态。
local function log_ds_request(roomid, action, response, json_success, wait)
    local log = json_success and moon.info or moon.warn
    log("Roommgr.CheckWaitDSRooms", action, "roomid", roomid, "http", response.status_code,
        "json_ok", json_success, "status", wait.status, "failcnt", wait.failcnt)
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
                log_ds_request(k, "allocate", response, json_success, v)
            elseif v.status == 1 then
                local get_url = context.conf.query_url .. "?name=" .. v.region
                local response = httpc.get(get_url)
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
                log_ds_request(k, "query", response, json_success, v)
            else
                v.failcnt = v.failcnt + 1
                moon.warn("Roommgr.CheckWaitDSRooms invalid status", v.status, "roomid", k, "failcnt", v.failcnt)
            end
        end
    end

    local allocated_rooms = {}
    local fail_rooms = {}
    for k, v in pairs(context.waitds_roomids) do
        if v.status == 2 then
            allocated_rooms[k] = v
        elseif v.failcnt > 10 then
            moon.warn("Roommgr.CheckWaitDSRooms failed roomid", k, "status", v.status, "failcnt", v.failcnt)
            fail_rooms[k] = v
        end
    end
    for roomid, _ in pairs(allocated_rooms) do
        context.waitds_roomids[roomid] = nil
    end
    for roomid, _ in pairs(fail_rooms) do
        context.waitds_roomids[roomid] = nil
    end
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

local function get_idle_cfg(name, default_val, allow_zero)
    local cfg = CommonCfgDef.getConf(name)
    if type(cfg) == "table" and type(cfg.value) == "number"
        and (cfg.value > 0 or (allow_zero and cfg.value == 0)) then
        return cfg.value
    end
    return default_val
end

local function is_public_room(room)
    -- 非公开房(is_open==0)、密码房(needpwd==1)、公开审核房(needcheck==1)均按30分钟等待规则处理；
    -- 仅纯公开无密码无审核房走公开房短超时规则
    return room.room_data.is_open == 1 and room.room_data.needpwd == 0 and room.room_data.needcheck == 0
end

local function is_master_online(room)
    for _, player in pairs(room.players) do
        if player.mem_info.uid == room.master_id then
            return player.is_ready ~= 2
        end
    end
    return false
end

local function calc_ready_ratio(room)
    local total = #room.players
    if total <= 0 then
        return 0
    end
    local ready = 0
    for _, player in pairs(room.players) do
        if player.is_ready == 1 then
            ready = ready + 1
        end
    end
    return ready / total
end

local function is_account_exp_enough(chapter, difficulty, account_exp)
    if table.size(GameCfg.GameChapter) <= 0 then
        return true
    end
    for _, tmp_conf in pairs(GameCfg.GameChapter) do
        if tmp_conf.chapterid == chapter and tmp_conf.difficulty == difficulty then
            if tmp_conf.playerlvlimits and tmp_conf.playerlvlimits > 0 then
                return (account_exp or 0) >= tmp_conf.playerlvlimits
            end
            return true
        end
    end
    return true
end

local function record_recent_left_room(uid, roomid, now)
    if not uid or uid <= 0 or not roomid or roomid <= 0 then
        return
    end
    local cooldown = get_idle_cfg("RoomQuickJoinCooldown", 60)
    local t = context.recent_left_rooms[uid]
    if not t then
        t = {}
        context.recent_left_rooms[uid] = t
    end
    t[roomid] = (now or moon.time()) + cooldown
end

local function is_recent_left_room(uid, roomid, now)
    local t = context.recent_left_rooms[uid]
    if not t then
        return false
    end
    local expire_ts = t[roomid]
    if not expire_ts then
        return false
    end
    if (now or moon.time()) >= expire_ts then
        t[roomid] = nil
        return false
    end
    return true
end

local function cleanup_recent_left_rooms(now)
    local ts = now or moon.time()
    for uid, t in pairs(context.recent_left_rooms) do
        for rid, expire_ts in pairs(t) do
            if ts >= expire_ts then
                t[rid] = nil
            end
        end
        if not next(t) then
            context.recent_left_rooms[uid] = nil
        end
    end
end

local function count_online_players(room)
    local cnt = 0
    for _, player in pairs(room.players) do
        if player.is_ready ~= 2 then
            cnt = cnt + 1
        end
    end
    return cnt
end

local function get_online_uids(room)
    local uids = {}
    for _, player in pairs(room.players) do
        if player.is_ready ~= 2 then
            table.insert(uids, player.mem_info.uid)
        end
    end
    return uids
end

local function sync_room_redis(room, override_is_open)
    if not room or not room.room_data then
        return
    end
    local roomid = room.room_data.roomid
    local q = room_redis_locks[roomid]
    if not q then
        q = moon_queue()
        room_redis_locks[roomid] = q
    end
    room_redis_refs[roomid] = (room_redis_refs[roomid] or 0) + 1
    local ok, err = pcall(function()
        local scope <close> = q()
        if context.rooms[roomid] ~= room then
            return
        end
        local effective_is_open = override_is_open ~= nil and override_is_open or room.room_data.is_open
        local room_tags = {
            is_open = effective_is_open,
            chapter = room.room_data.chapter,
            difficulty = room.room_data.difficulty,
        }
        local redis_data = table.copy(room.room_data, true)
        redis_data.is_open = effective_is_open
        redis_data.pwd = nil
        redis_data.playercnt = #room.players
        redis_data.master_id = room.master_id
        redis_data.master_name = room.master_name
        Database.upsert_room(context.addr_db_server, roomid, room_tags, redis_data)
    end)
    room_redis_refs[roomid] = (room_redis_refs[roomid] or 1) - 1
    if room_redis_refs[roomid] <= 0 then
        room_redis_refs[roomid] = nil
        room_redis_locks[roomid] = nil
    end
    if not ok then
        error(err)
    end
end

local function delete_room_redis(roomid)
    local q = room_redis_locks[roomid]
    if not q then
        q = moon_queue()
        room_redis_locks[roomid] = q
    end
    room_redis_refs[roomid] = (room_redis_refs[roomid] or 0) + 1
    local ok, err = pcall(function()
        local scope <close> = q()
        if not context.rooms[roomid] then
            Database.delete_room(context.addr_db_server, roomid)
        end
    end)
    room_redis_refs[roomid] = (room_redis_refs[roomid] or 1) - 1
    if room_redis_refs[roomid] <= 0 then
        room_redis_refs[roomid] = nil
        room_redis_locks[roomid] = nil
    end
    if not ok then
        error(err)
    end
end

local function is_room_alive(roomid, room)
    return room ~= nil and context.rooms[roomid] == room and not room.is_dissolved
end

local function ensure_room_idle(roomid, room, now)
    local ts = now or moon.time()
    if room and not is_room_alive(roomid, room) then
        -- 已解散/摘除的房间绝不回写 context.room_idle, 防止僵尸条目泄漏
        return {
            master_active_ts = ts,
            all_ready_ts = 0,
            all_offline_ts = 0,
            master_extend_until = 0,
            all_ready_extend_until = 0,
            warn_reason = 0,
            warn_ts = 0,
            warn_target_uid = 0,
            renew_cnt = 0,
            all_ready_renew_cnt = 0,
            member_unready_ts = {},
            member_warned = {},
        }
    end
    local idle = context.room_idle[roomid]
    if not idle then
        idle = {
            master_active_ts = ts,
            all_ready_ts = 0,
            all_offline_ts = 0,
            master_extend_until = 0,
            all_ready_extend_until = 0,
            warn_reason = 0,
            warn_ts = 0,
            warn_target_uid = 0,
            renew_cnt = 0,
            all_ready_renew_cnt = 0,
            member_unready_ts = {},
            member_warned = {},
        }
        if room then
            for _, player in pairs(room.players) do
                local uid = player.mem_info.uid
                if uid ~= room.master_id and player.is_ready == 0 then
                    idle.member_unready_ts[uid] = ts
                end
            end
        end
        context.room_idle[roomid] = idle
    end
    return idle
end

local function send_idle_warning(room, reason, countdown_sec, target_uid)
    local notify_uids = get_online_uids(room)
    if #notify_uids == 0 then
        return
    end
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.IdleWarning,
        extra_reason = reason,
        countdown_sec = countdown_sec,
        target_uid = target_uid or 0,
    })
end

local function flush_cancel_warnings(room, pending_cancels)
    if not pending_cancels or #pending_cancels == 0 or not room then
        return
    end
    local roomid = room.room_data.roomid
    for _, item in ipairs(pending_cancels) do
        if not is_room_alive(roomid, room) then
            break
        end
        send_idle_warning(room, item.reason, 0, item.target_uid)
    end
end

local function clear_idle_warn(room, notify_cancel, pending_cancels)
    local idle = context.room_idle[room.room_data.roomid]
    if not idle or idle.warn_reason == 0 then
        return
    end
    local old_reason = idle.warn_reason
    local old_target = idle.warn_target_uid
    idle.warn_reason = 0
    idle.warn_ts = 0
    idle.warn_target_uid = 0
    if notify_cancel then
        if pending_cancels then
            table.insert(pending_cancels, { reason = old_reason, target_uid = old_target })
        else
            send_idle_warning(room, old_reason, 0, old_target)
        end
    end
end

local function clear_member_unready_warn(room, uid, notify_cancel, pending_cancels)
    local idle = context.room_idle[room.room_data.roomid]
    if not idle or not idle.member_warned[uid] then
        return
    end
    idle.member_warned[uid] = nil
    if notify_cancel then
        if pending_cancels then
            table.insert(pending_cancels, { reason = RoomDef.IdleReason.MemberUnready, target_uid = uid })
        else
            send_idle_warning(room, RoomDef.IdleReason.MemberUnready, 0, uid)
        end
    end
end

local function touch_master_active(room, now, include_all_ready, pending_cancels)
    local ts = now or moon.time()
    local idle = ensure_room_idle(room.room_data.roomid, room, ts)
    idle.master_active_ts = ts
    if include_all_ready and idle.all_ready_ts > 0 then
        idle.all_ready_ts = ts
    end
    if idle.warn_reason == RoomDef.IdleReason.MasterNoAction
        or idle.warn_reason == RoomDef.IdleReason.SoloTimeout
        or (include_all_ready and idle.warn_reason == RoomDef.IdleReason.MasterAllReady) then
        clear_idle_warn(room, true, pending_cancels)
    end
end

local function reset_room_idle_all(room, now, notify_cancel, pending_cancels)
    local ts = now or moon.time()
    local idle = ensure_room_idle(room.room_data.roomid, room, ts)
    clear_idle_warn(room, notify_cancel, pending_cancels)
    if notify_cancel then
        for uid, warned in pairs(idle.member_warned) do
            if warned then
                if pending_cancels then
                    table.insert(pending_cancels, { reason = RoomDef.IdleReason.MemberUnready, target_uid = uid })
                else
                    send_idle_warning(room, RoomDef.IdleReason.MemberUnready, 0, uid)
                end
            end
        end
    end
    idle.master_active_ts = ts
    idle.all_ready_ts = 0
    idle.master_extend_until = 0
    idle.all_ready_extend_until = 0
    idle.renew_cnt = 0
    idle.all_ready_renew_cnt = 0
    idle.member_unready_ts = {}
    idle.member_warned = {}
    for _, player in pairs(room.players) do
        local uid = player.mem_info.uid
        if uid ~= room.master_id and player.is_ready == 0 then
            idle.member_unready_ts[uid] = ts
        end
    end
end

local function refresh_all_ready_ts(room, now, pending_cancels)
    local ts = now or moon.time()
    local idle = ensure_room_idle(room.room_data.roomid, room, ts)
    local all_ready = (room.room_data.state == 0 and is_public_room(room) and #room.players >= 2)
    if all_ready then
        for _, player in pairs(room.players) do
            if player.is_ready ~= 1 then
                all_ready = false
                break
            end
        end
    end
    if all_ready then
        if idle.all_ready_ts == 0 then
            idle.all_ready_ts = ts
        end
    else
        idle.all_ready_ts = 0
        idle.all_ready_extend_until = 0
        idle.all_ready_renew_cnt = 0
        if idle.warn_reason == RoomDef.IdleReason.MasterAllReady then
            clear_idle_warn(room, true, pending_cancels)
        end
    end
end

local function pick_next_master(room)
    for idx, player in pairs(room.players) do
        if player.is_ready == 1 then
            return idx, player
        end
    end
    for idx, player in pairs(room.players) do
        if player.is_ready ~= 2 then
            return idx, player
        end
    end
    return nil, nil
end

local function mark_member_away(room, uid, now)
    local ts = now or moon.time()
    local roomid = room.room_data.roomid
    away_token_seq = away_token_seq + 1
    local token = away_token_seq
    for _, player in pairs(room.players) do
        if player.mem_info.uid == uid then
            player.away_token = token
            player.away_time = ts
            break
        end
    end
    local scope <close> = lock_away_uid()
    if context.rooms[roomid] ~= room or room.is_dissolved then
        return nil
    end
    local still_away = false
    for _, player in pairs(room.players) do
        if player.mem_info.uid == uid then
            if player.is_ready == 2 then
                player.away_token = token
                player.away_time = ts
                still_away = true
            else
                player.away_token = nil
            end
            break
        end
    end
    if not still_away then
        return nil
    end
    context.away_uids[uid] = {
        roomid = roomid,
        away_time = ts,
        away_token = token,
    }
    return token
end

local function clear_away_uid(uid, roomid, expected_token)
    local scope <close> = lock_away_uid()
    local away_value = context.away_uids[uid]
    if away_value and away_value.roomid == roomid then
        if not expected_token or away_value.away_token == expected_token then
            context.away_uids[uid] = nil
        end
    end
end

local function dissolve_room(roomid, room, notify_uids, sync_msg)
    if not room or room.is_dissolved then
        return
    end
    -- 先同步摘除可访问状态再触发可能让出协程的通知与频道/Redis清理，杜绝解散期间新人加入占坑
    room.is_dissolved = true
    context.rooms[roomid] = nil
    context.room_idle[roomid] = nil
    for _, player in pairs(room.players) do
        local p_uid = player.mem_info.uid
        if context.uid_roomid[p_uid] == roomid then
            context.uid_roomid[p_uid] = nil
        end
        clear_away_uid(p_uid, roomid)
    end
    room.players = {}
    if sync_msg and notify_uids and #notify_uids > 0 then
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    end
    moon.warn("Roommgr.dissolve_room roomid:", roomid)
    local res = ChatLogic.RemoveRoomChannel(roomid)
    if res.code ~= ErrorCode.None then
        moon.error(string.format("RemoveRoomChannel roomid:%d, code:%d, error:%s", roomid, res.code, res.error))
    end
    delete_room_redis(roomid)
end

local function system_remove_member(roomid, kick_uid, idle_reason, expected_away_token)
    local room = context.rooms[roomid]
    if not room or room.is_dissolved then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    local kick_index = nil
    local kick_member = nil
    for i, member in pairs(room.players) do
        if member.mem_info.uid == kick_uid then
            kick_index = i
            kick_member = member
            break
        end
    end
    if not kick_index then
        return { code = ErrorCode.RoomMemberNotFound, error = "目标玩家不在房间" }
    end
    if expected_away_token then
        if kick_member.is_ready ~= 2 or kick_member.away_token ~= expected_away_token then
            return { code = ErrorCode.None, error = "玩家已重连或离开，跳过本次离线清理", roomid = roomid, kick_uid = kick_uid }
        end
        if count_online_players(room) == 0 then
            local all_offline_timeout = get_idle_cfg("RoomAwayAllOfflineTimeout", 30)
            local cur_idle = context.room_idle[roomid]
            local off_ts = (cur_idle and cur_idle.all_offline_ts > 0) and cur_idle.all_offline_ts or (kick_member.away_time or 0)
            if moon.time() - off_ts < all_offline_timeout then
                return { code = ErrorCode.None, error = "全员离线保留时长未满，暂缓清理", roomid = roomid, kick_uid = kick_uid }
            end
        end
    end

    -- 必须先于table.remove收集通知列表(含被移出者本人), 否则在线被移出者收不到同步与清房通知
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end

    local kicked_player = table.remove(room.players, kick_index)
    local kicked_away_token = expected_away_token or (kicked_player and kicked_player.away_token)
    moon.info(string.format("Roommgr.system_remove_member uid:%d, roomid:%d, reason:%s",
        kick_uid, roomid, tostring(idle_reason)))
    context.uid_roomid[kick_uid] = nil
    record_recent_left_room(kick_uid, roomid)

    local idle = context.room_idle[roomid]
    if idle then
        idle.member_unready_ts[kick_uid] = nil
        idle.member_warned[kick_uid] = nil
    end

    local online_cnt = count_online_players(room)
    local new_master_uid = nil
    local new_master_tags = nil
    local pending_cancels = {}

    if online_cnt == 0 then
        -- 无剩余在线成员(无人或全员离线), 先同步解散再清理away_uids与发通知
        room.room_data.master_id = 0
        room.master_id = 0
        room.master_name = ""
        local sync_msg = {
            roomid = room.room_data.roomid,
            sync_type = RoomDef.SyncType.SystemAutoKick,
            extra_reason = idle_reason or RoomDef.IdleReason.OfflineTimeout,
            target_uid = kick_uid,
            sync_info = {
                room_data = room.room_data,
                master_id = 0,
                master_name = "",
                players = {
                    {
                        seat_idx = kick_index,
                        is_ready = 0,
                        mem_info = {
                            uid = kick_uid,
                            nick_name = kicked_player.mem_info.nick_name,
                        },
                        is_early_retreat = 0,
                    }
                },
            }
        }
        dissolve_room(roomid, room, notify_uids, sync_msg)
        clear_away_uid(kick_uid, roomid, kicked_away_token)
        return { code = ErrorCode.None, error = "踢出成功", roomid = roomid, kick_uid = kick_uid }
    end

    if kick_uid == room.master_id then
        local _, new_master_player = pick_next_master(room)
        if new_master_player then
            room.room_data.master_id = new_master_player.mem_info.uid
            room.master_id = new_master_player.mem_info.uid
            room.master_name = new_master_player.mem_info.nick_name
            new_master_player.is_ready = 1
            new_master_uid = new_master_player.mem_info.uid
            new_master_tags = new_master_player.mode_monster_tags
            local now = moon.time()
            reset_room_idle_all(room, now, true, pending_cancels)
            refresh_all_ready_ts(room, now, pending_cancels)
        end
    else
        if idle and idle.warn_target_uid == kick_uid then
            clear_idle_warn(room, false)
        end
        refresh_all_ready_ts(room, moon.time(), pending_cancels)
    end

    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.SystemAutoKick,
        extra_reason = idle_reason or RoomDef.IdleReason.OfflineTimeout,
        target_uid = kick_uid,
        sync_info = {
            room_data = room.room_data,
            master_id = room.master_id,
            master_name = room.master_name,
            players = {
                {
                    seat_idx = kick_index,
                    is_ready = 0,
                    mem_info = {
                        uid = kick_uid,
                        nick_name = kicked_player.mem_info.nick_name,
                    },
                    is_early_retreat = 0,
                }
            },
        }
    }
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    clear_away_uid(kick_uid, roomid, kicked_away_token)

    if is_room_alive(roomid, room) then
        flush_cancel_warnings(room, pending_cancels)
    end

    if new_master_tags and is_room_alive(roomid, room) and room.master_id == new_master_uid then
        local remain_uids = {}
        local fresh_master_idx = nil
        for idx, player in pairs(room.players) do
            table.insert(remain_uids, player.mem_info.uid)
            if player.mem_info.uid == new_master_uid then
                fresh_master_idx = idx
            end
        end
        if #remain_uids > 0 and fresh_master_idx then
            context.send_users(remain_uids, {}, "Room.OnRoomInfoSync", {
                roomid = room.room_data.roomid,
                sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                sync_info = {
                    room_data = room.room_data,
                    players = {
                        {
                            seat_idx = fresh_master_idx,
                            mem_info = {
                                uid = new_master_uid
                            },
                            mode_monster_tags = new_master_tags,
                        }
                    },
                }
            })
        end
    end

    if is_room_alive(roomid, room) then
        sync_room_redis(room)
    end

    return { code = ErrorCode.None, error = "踢出成功", roomid = roomid, kick_uid = kick_uid }
end

function Roommgr.CheckAwayPlayers()
    local function get_away_list()
        local scope <close> = lock_away_uid()

        local now_ts = moon.time()
        local away_list = {}
        local stale_uids = {}
        local all_offline_timeout = get_idle_cfg("RoomAwayAllOfflineTimeout", 30)
        local master_away_timeout = get_idle_cfg("RoomAwayMasterTimeout", 45)
        local member_away_timeout = get_idle_cfg("RoomAwayMemberTimeout", 60)

        for uid, away_value in pairs(context.away_uids) do
            local room = context.rooms[away_value.roomid]
            if not room or context.uid_roomid[uid] ~= away_value.roomid then
                table.insert(stale_uids, uid)
            elseif room.room_data.state == 0 then
                local online_cnt = count_online_players(room)
                if online_cnt == 0 then
                    local idle = context.room_idle[away_value.roomid]
                    local off_ts = (idle and idle.all_offline_ts > 0) and idle.all_offline_ts or away_value.away_time
                    if now_ts - off_ts >= all_offline_timeout then
                        away_list[uid] = {
                            roomid = away_value.roomid,
                            away_token = away_value.away_token,
                        }
                    end
                else
                    local threshold = (uid == room.master_id) and master_away_timeout or member_away_timeout
                    if now_ts - away_value.away_time >= threshold then
                        away_list[uid] = {
                            roomid = away_value.roomid,
                            away_token = away_value.away_token,
                        }
                    end
                end
            end
        end
        for _, uid in ipairs(stale_uids) do
            context.away_uids[uid] = nil
        end
        return away_list
    end

    local away_list = get_away_list()
    for uid, entry in pairs(away_list) do
        if entry.roomid == context.uid_roomid[uid] then
            system_remove_member(entry.roomid, uid, RoomDef.IdleReason.OfflineTimeout, entry.away_token)
        end
    end
end

function Roommgr.CheckIdleRooms()
    local now = moon.time()
    local roomids = {}
    for roomid, _ in pairs(context.rooms) do
        table.insert(roomids, roomid)
    end

    local all_ready_timeout = get_idle_cfg("RoomAllReadyIdleTimeout", 420)
    local all_ready_warn = get_idle_cfg("RoomAllReadyIdleWarn", 120)
    local master_idle_timeout = get_idle_cfg("RoomMasterIdleTimeout", 720)
    local master_idle_warn = get_idle_cfg("RoomMasterIdleWarn", 120)
    local solo_idle_timeout = get_idle_cfg("RoomSoloIdleTimeout", 720)
    local solo_idle_warn = get_idle_cfg("RoomSoloIdleWarn", 120)
    local private_idle_timeout = get_idle_cfg("RoomPrivateIdleTimeout", 0, true)

    for _, roomid in ipairs(roomids) do
        local room = context.rooms[roomid]
        if room and room.room_data.state == 0 and count_online_players(room) > 0 then
            local idle = ensure_room_idle(roomid, room, now)
            local master_online = false
            for _, player in pairs(room.players) do
                if player.mem_info.uid == room.master_id then
                    master_online = (player.is_ready ~= 2)
                    break
                end
            end

            if not is_public_room(room) then
                -- private_idle_timeout <= 0 时不限制非公开/密码/审核房在线挂机时长
                if private_idle_timeout > 0 and master_online then
                    local deadline = math.max(idle.master_active_ts + private_idle_timeout, idle.master_extend_until or 0)
                    local remaining = deadline - now
                    local reason = (#room.players > 1) and RoomDef.IdleReason.MasterNoAction or RoomDef.IdleReason.SoloTimeout
                    if remaining <= 0 then
                        system_remove_member(roomid, room.master_id, reason)
                    elseif remaining <= solo_idle_warn and idle.warn_reason == 0 then
                        idle.warn_reason = reason
                        idle.warn_ts = now
                        idle.warn_target_uid = room.master_id
                        send_idle_warning(room, reason, math.max(1, remaining), room.master_id)
                    end
                end
            elseif #room.players == 1 then
                if master_online then
                    local deadline = math.max(idle.master_active_ts + solo_idle_timeout, idle.master_extend_until or 0)
                    local remaining = deadline - now
                    if remaining <= 0 then
                        system_remove_member(roomid, room.master_id, RoomDef.IdleReason.SoloTimeout)
                    elseif remaining <= solo_idle_warn and idle.warn_reason == 0 then
                        idle.warn_reason = RoomDef.IdleReason.SoloTimeout
                        idle.warn_ts = now
                        idle.warn_target_uid = room.master_id
                        send_idle_warning(room, RoomDef.IdleReason.SoloTimeout, math.max(1, remaining), room.master_id)
                    end
                end
            else
                local kicked_master = false
                if master_online and idle.all_ready_ts > 0 then
                    local deadline = math.max(idle.all_ready_ts + all_ready_timeout, idle.all_ready_extend_until or 0)
                    local remaining = deadline - now
                    if remaining <= 0 then
                        system_remove_member(roomid, room.master_id, RoomDef.IdleReason.MasterAllReady)
                        kicked_master = true
                    elseif remaining <= all_ready_warn and idle.warn_reason ~= RoomDef.IdleReason.MasterAllReady then
                        idle.warn_reason = RoomDef.IdleReason.MasterAllReady
                        idle.warn_ts = now
                        idle.warn_target_uid = room.master_id
                        send_idle_warning(room, RoomDef.IdleReason.MasterAllReady, math.max(1, remaining), room.master_id)
                    end
                end

                if not kicked_master and is_room_alive(roomid, room) and room.room_data.state == 0
                    and is_master_online(room) and idle.warn_reason ~= RoomDef.IdleReason.MasterAllReady then
                    local deadline = math.max(idle.master_active_ts + master_idle_timeout, idle.master_extend_until or 0)
                    local remaining = deadline - now
                    if remaining <= 0 then
                        system_remove_member(roomid, room.master_id, RoomDef.IdleReason.MasterNoAction)
                        kicked_master = true
                    elseif remaining <= master_idle_warn and idle.warn_reason == 0 then
                        idle.warn_reason = RoomDef.IdleReason.MasterNoAction
                        idle.warn_ts = now
                        idle.warn_target_uid = room.master_id
                        send_idle_warning(room, RoomDef.IdleReason.MasterNoAction, math.max(1, remaining), room.master_id)
                    end
                end
                -- 队友未准备不自动踢出，由队长手动踢出
            end
        end
    end

    cleanup_recent_left_rooms(now)
end

function Roommgr.KeepAlive(req)
    local room = context.rooms[req.roomid]
    if not room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在", remain_renew_cnt = 0 }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中", remain_renew_cnt = 0 }
    end
    if room.master_id ~= req.uid then
        return { code = ErrorCode.RoomPermissionDenied, error = "仅队长可执行续期", remain_renew_cnt = 0 }
    end

    local now = moon.time()
    local idle = ensure_room_idle(req.roomid, room, now)
    local max_renew = get_idle_cfg("RoomKeepAliveMaxCount", 10)
    local extend_sec = get_idle_cfg("RoomKeepAliveExtendSec", 300)
    local all_ready_max = math.min(max_renew, get_idle_cfg("RoomKeepAliveAllReadyMaxCount", 3))
    local all_ready_timeout = get_idle_cfg("RoomAllReadyIdleTimeout", 420)
    local master_idle_timeout = get_idle_cfg("RoomMasterIdleTimeout", 720)
    local solo_idle_timeout = get_idle_cfg("RoomSoloIdleTimeout", 720)
    local private_idle_timeout = get_idle_cfg("RoomPrivateIdleTimeout", 0, true)

    local is_all_ready_mode = (idle.warn_reason == RoomDef.IdleReason.MasterAllReady) or (idle.all_ready_ts > 0)
    if is_all_ready_mode then
        if idle.all_ready_renew_cnt >= all_ready_max or idle.renew_cnt >= max_renew then
            return { code = ErrorCode.RoomKeepAliveLimit, error = "已达到最大续期次数", remain_renew_cnt = 0 }
        end
        idle.all_ready_renew_cnt = idle.all_ready_renew_cnt + 1
        idle.renew_cnt = idle.renew_cnt + 1
        idle.master_active_ts = now
        idle.master_extend_until = math.max(idle.master_extend_until or 0, now + master_idle_timeout + extend_sec)
        if idle.all_ready_ts > 0 then
            idle.all_ready_ts = now
        end
        idle.all_ready_extend_until = math.max(idle.all_ready_extend_until or 0, now + all_ready_timeout + extend_sec)
        clear_idle_warn(room, true)
        return {
            code = ErrorCode.None,
            error = "续期成功",
            remain_renew_cnt = math.max(0, math.min(all_ready_max - idle.all_ready_renew_cnt, max_renew - idle.renew_cnt)),
        }
    end
    if idle.renew_cnt >= max_renew then
        return { code = ErrorCode.RoomKeepAliveLimit, error = "已达到最大续期次数", remain_renew_cnt = 0 }
    end

    local base_timeout = master_idle_timeout
    if not is_public_room(room) then
        base_timeout = private_idle_timeout
    elseif #room.players == 1 then
        base_timeout = solo_idle_timeout
    end

    idle.renew_cnt = idle.renew_cnt + 1
    idle.master_active_ts = now
    if base_timeout > 0 then
        idle.master_extend_until = math.max(idle.master_extend_until or 0, now + base_timeout + extend_sec)
    end
    clear_idle_warn(room, true)

    return {
        code = ErrorCode.None,
        error = "续期成功",
        remain_renew_cnt = math.max(0, max_renew - idle.renew_cnt),
    }
end

function Roommgr.SearchOpenRooms(req)
    local chapter = req.chapter or 0
    local difficulty = req.difficulty or 0
    local page = (req.start_idx and req.start_idx > 0) and req.start_idx or 1
    local page_size = req.page_size or 100
    if page_size <= 0 then
        page_size = 100
    end

    local candidates = {}
    for roomid, room in pairs(context.rooms) do
        local game_mode = RoomDef.GetModeIdFromChapterId(room.room_data.chapter)
        if room and not room.is_dissolved and #room.players > 0 and room.room_data.state == 0
            and room.room_data.is_open == 1
            and (room.room_data.guild_id or 0) == 0
            and room.room_data.chapter ~= 4001
            and not context.ban_game_modes[game_mode]
            and count_online_players(room) > 0
            and is_master_online(room) then
            local match_chapter = (chapter == 0)
                or (chapter < 0 and game_mode == -chapter)
                or (chapter > 0 and room.room_data.chapter == chapter)
            local match_diff = (difficulty == 0 or room.room_data.difficulty == difficulty)
            if match_chapter and match_diff then
                local idle = context.room_idle[roomid]
                table.insert(candidates, {
                    room = room,
                    is_not_full = (#room.players < get_room_max_players(room.room_data.chapter)) and 1 or 0,
                    no_warn = (not idle or idle.warn_reason == 0) and 1 or 0,
                    player_cnt = #room.players,
                    active_ts = idle and idle.master_active_ts or 0,
                    roomid = roomid,
                })
            end
        end
    end

    table.sort(candidates, function(a, b)
        if a.is_not_full ~= b.is_not_full then
            return a.is_not_full > b.is_not_full
        end
        if a.no_warn ~= b.no_warn then
            return a.no_warn > b.no_warn
        end
        if a.player_cnt ~= b.player_cnt then
            return a.player_cnt > b.player_cnt
        end
        if a.active_ts ~= b.active_ts then
            return a.active_ts > b.active_ts
        end
        return a.roomid < b.roomid
    end)

    local result = {}
    local begin_pos = (page - 1) * page_size + 1
    local end_pos = math.min(#candidates, begin_pos + page_size - 1)
    for i = begin_pos, end_pos do
        local room = candidates[i].room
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

    return {
        code = ErrorCode.None,
        error = "搜索完成",
        roomid = 0,
        chapter = chapter,
        difficulty = difficulty,
        start_idx = page,
        search_data = result,
    }
end

local function is_member_records_enough(chapterid, difficulty, records)
    if chapterid and chapterid >= 5001 and chapterid <= 6000 then
        return true
    end
    if not difficulty or difficulty <= 1 then
        return true
    end
    if type(records) ~= "table" then
        return false
    end
    local now_mode = RoomDef.GetModeIdFromChapterId(chapterid)
    local game_mode_cfgs = GameCfg.GameMode
    if game_mode_cfgs and table.size(game_mode_cfgs) > 0 then
        for _, game_mode_cfg in pairs(game_mode_cfgs) do
            if game_mode_cfg.begin_id <= chapterid and chapterid <= game_mode_cfg.end_id then
                now_mode = game_mode_cfg.id
                break
            end
        end
    end
    local rec = nil
    if now_mode == RoomDef.GameMode.STORY_MODE then
        rec = records.story_line_record
    elseif now_mode == RoomDef.GameMode.GHOST_GATE_MODE then
        rec = records.ghost_gate_record
    elseif now_mode == RoomDef.GameMode.BOSS_MODE then
        rec = records.boss_battle_record
    elseif now_mode == RoomDef.GameMode.TOWER_MODE then
        rec = records.tower_battle_record
    else
        return false
    end
    return type(rec) == "table" and rec[chapterid] ~= nil and rec[chapterid] >= difficulty - 1
end

function Roommgr.QuickJoinRoom(req)
    local uid = req.uid
    if context.uid_roomid[uid] then
        return {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "已在其他房间",
            uid = uid,
            roomid = context.uid_roomid[uid],
        }
    end

    -- 先于选房完成Citymgr RPC, 选房与入房在同一协程内无yield原子执行, 避免高并发抢坑
    local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { uid })
    if err then
        moon.error(string.format("QuickJoinRoom GetCityidFromUid uid:%d, error:%s", uid, err))
    end
    local mem_cityid = 0
    if uid_cityid and uid_cityid[uid] then
        mem_cityid = uid_cityid[uid]
    end

    if context.uid_roomid[uid] then
        return {
            code = ErrorCode.RoomAlreadyInRoom,
            error = "已在其他房间",
            uid = uid,
            roomid = context.uid_roomid[uid],
        }
    end

    local now = moon.time()
    local chapter = req.chapter or 0
    local difficulty = req.difficulty or 0
    local candidates = {}

    for roomid, room in pairs(context.rooms) do
        local game_mode = RoomDef.GetModeIdFromChapterId(room.room_data.chapter)
        local match_chapter = (chapter == 0)
            or (chapter < 0 and game_mode == -chapter)
            or (chapter > 0 and room.room_data.chapter == chapter)
        if not room.is_dissolved
            and #room.players > 0
            and room.room_data.state == 0
            and room.room_data.is_open == 1
            and room.room_data.needpwd == 0
            and room.room_data.needcheck == 0
            and #room.players < get_room_max_players(room.room_data.chapter)
            and match_chapter
            and (difficulty == 0 or room.room_data.difficulty == difficulty)
            and count_online_players(room) >= 1
            and is_master_online(room)
            and not is_recent_left_room(uid, roomid, now)
            and ((room.room_data.guild_id or 0) == 0 or ((req.mem_info and req.mem_info.guild_id) or 0) == room.room_data.guild_id) then
            local idle = context.room_idle[roomid]
            local account_exp = req.mem_info and req.mem_info.account_exp
            if not context.ban_game_modes[game_mode]
                and (not idle or idle.warn_reason == 0)
                and is_account_exp_enough(room.room_data.chapter, room.room_data.difficulty, account_exp)
                and is_member_records_enough(room.room_data.chapter, room.room_data.difficulty, req.records) then
                table.insert(candidates, {
                    room = room,
                    roomid = roomid,
                    player_cnt = #room.players,
                    ready_ratio = calc_ready_ratio(room),
                    active_ts = idle and idle.master_active_ts or 0,
                })
            end
        end
    end

    if #candidates == 0 then
        return {
            code = ErrorCode.RoomQuickJoinNotFound,
            error = "当前暂无可快速加入的公开队伍",
            uid = uid,
            roomid = 0,
        }
    end

    table.sort(candidates, function(a, b)
        if a.player_cnt ~= b.player_cnt then
            return a.player_cnt > b.player_cnt
        end
        if a.ready_ratio ~= b.ready_ratio then
            return a.ready_ratio > b.ready_ratio
        end
        if a.active_ts ~= b.active_ts then
            return a.active_ts > b.active_ts
        end
        return a.roomid < b.roomid
    end)

    local target = candidates[1]
    local room = target.room
    local roomid = target.roomid

    local prev_online = count_online_players(room)
    local new_player = {
        is_ready = 0,
        mem_info = req.mem_info,
        cityid = mem_cityid,
        is_early_retreat = 0,
    }
    if type(req.records) == "table" then
        new_player.story_line_record = req.records.story_line_record
        new_player.ghost_gate_record = req.records.ghost_gate_record
        new_player.boss_battle_record = req.records.boss_battle_record
        new_player.tower_battle_record = req.records.tower_battle_record
    end
    table.insert(room.players, new_player)
    local seat_idx = #room.players
    context.uid_roomid[uid] = roomid
    moon.info(string.format("Roommgr.QuickJoinRoom uid:%d, roomid:%d, players:%d", uid, roomid, seat_idx))

    local pending_cancels = {}
    local idle = ensure_room_idle(roomid, room, now)
    idle.all_offline_ts = 0
    idle.member_unready_ts[uid] = now
    idle.member_warned[uid] = nil
    if prev_online <= 1 and count_online_players(room) >= 2 then
        idle.master_active_ts = now
        if idle.warn_reason == RoomDef.IdleReason.SoloTimeout
            or idle.warn_reason == RoomDef.IdleReason.MasterNoAction then
            clear_idle_warn(room, true, pending_cancels)
        end
    end
    refresh_all_ready_ts(room, now, pending_cancels)

    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
        roomid = roomid,
        sync_type = RoomDef.SyncType.PlayerEnter,
        sync_info = {
            master_id = room.master_id,
            players = {
                {
                    seat_idx = seat_idx,
                    is_ready = 0,
                    mem_info = req.mem_info,
                    cityid = mem_cityid,
                    is_early_retreat = 0,
                }
            },
        }
    })
    flush_cancel_warnings(room, pending_cancels)
    sync_room_redis(room)

    return {
        code = ErrorCode.None,
        error = "快速加入成功",
        uid = uid,
        roomid = roomid,
    }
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
    local uid = req.msg.uid
    if context.uid_roomid[uid] or creating_room_uids[uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "用户已经在房间中", roomid = context.uid_roomid[uid] or 0 }
    end
    creating_room_uids[uid] = true
    local ok, ret = xpcall(function()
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
        room.room_data.guild_id = req.msg.guild_id or 0
        if room.room_data.chapter == 4001 then
            room.room_data.is_open = 0
            if room.room_data.guild_id == 0 then
                room.room_data.guild_id = (req.self_info and req.self_info.guild_id) or 0
            end
        end
        room.room_data.master_id = uid
        room.master_id = uid
        room.master_name = req.self_info.nick_name

        local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { uid })
        if err then
            moon.error(string.format("GetCityidFromUid uid:%d, error:%s", uid, err))
        end
        if context.uid_roomid[uid] then
            return { code = ErrorCode.RoomAlreadyInRoom, error = "用户已经在房间中", roomid = context.uid_roomid[uid] }
        end
        if uid_cityid and uid_cityid[uid] then
            table.insert(room.players,
                { is_ready = 1, mem_info = req.self_info, cityid = uid_cityid[uid], is_early_retreat = 0 })
        else
            table.insert(room.players, { is_ready = 1, mem_info = req.self_info, cityid = 0, is_early_retreat = 0 })
        end

        -- 创建房间聊天频道
        local res = ChatLogic.NewRoomChannel(roomid)
        if res.code ~= ErrorCode.None then
            moon.error(string.format("NewRoomChannel roomid:%d, code:%d, error:%s", roomid, res.code, res.error))
            return { code = ErrorCode.ChatChannelCreateFailed, error = "创建房间聊天频道失败", roomid = roomid }
        end
        if context.uid_roomid[uid] then
            ChatLogic.RemoveRoomChannel(roomid)
            return { code = ErrorCode.RoomAlreadyInRoom, error = "用户已经在房间中", roomid = context.uid_roomid[uid] }
        end

        context.rooms[roomid] = room
        moon.debug(string.format("Roommgr.CreateRoom uid:%d, roomid:%d", uid, roomid))
        context.uid_roomid[uid] = roomid
        ensure_room_idle(roomid, room, moon.time())
        sync_room_redis(room)
        return { code = ErrorCode.None, error = "创建房间成功", roomid = roomid }
    end, debug.traceback)
    creating_room_uids[uid] = nil
    if not ok then
        moon.error(string.format("Roommgr.CreateRoom exception uid:%d err:%s", uid, tostring(ret)))
        return { code = ErrorCode.ServerInternalError, error = "创建房间异常，请重试", roomid = 0 }
    end
    return ret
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
    if not room or room.is_dissolved or #room.players == 0 then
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

    local target_chapter = req.chapter or room.room_data.chapter
    -- 宗门鬼王讨伐专属房校验：切换至 4001 时房主必须有宗门且全员同宗，并写入 guild_id
    if target_chapter == 4001 then
        local host_gid = 0
        for _, p in pairs(room.players) do
            local puid = (p.mem_info and p.mem_info.uid) or p.uid
            if puid == room.master_id then
                host_gid = (p.mem_info and p.mem_info.guild_id) or p.guild_id or 0
                break
            end
        end
        if host_gid <= 0 then
            return {
                code = ErrorCode.GuildNotInGuild,
                error = "未加入宗门，无法切换为宗门鬼王讨伐",
                is_open = room.room_data.is_open,
                needcheck = room.room_data.needcheck,
                needpwd = room.room_data.needpwd,
                pwd = room.room_data.pwd,
                chapter = room.room_data.chapter,
                difficulty = room.room_data.difficulty,
                describe = room.room_data.describe,
            }
        end
        for _, p in pairs(room.players) do
            local pgid = (p.mem_info and p.mem_info.guild_id) or p.guild_id or 0
            if pgid ~= host_gid then
                return {
                    code = ErrorCode.GuildBossMemberMismatch,
                    error = "存在非同宗成员，无法切换为宗门鬼王讨伐",
                    is_open = room.room_data.is_open,
                    needcheck = room.room_data.needcheck,
                    needpwd = room.room_data.needpwd,
                    pwd = room.room_data.pwd,
                    chapter = room.room_data.chapter,
                    difficulty = room.room_data.difficulty,
                    describe = room.room_data.describe,
                }
            end
        end
        room.room_data.guild_id = host_gid
    else
        room.room_data.guild_id = 0
    end
    local target_max_players = get_room_max_players(target_chapter)
    local cur_player_cnt = table.size(room.players)
    if cur_player_cnt > target_max_players then
        return {
            code = ErrorCode.PvpveSquadTooLarge,
            error = string.format("当前队伍人数(%d人)超过该模式上限(最多%d人)，请先调整队伍人数后再切换", cur_player_cnt, target_max_players),
            is_open = room.room_data.is_open,
            needcheck = room.room_data.needcheck,
            needpwd = room.room_data.needpwd,
            pwd = room.room_data.pwd,
            chapter = room.room_data.chapter,
            difficulty = room.room_data.difficulty,
            describe = room.room_data.describe,
        }
    end

    local was_public = is_public_room(room)
    room.room_data.is_open = req.is_open or room.room_data.is_open
    room.room_data.needcheck = req.needcheck or room.room_data.needcheck
    room.room_data.needpwd = req.needpwd or room.room_data.needpwd
    room.room_data.pwd = req.pwd or room.room_data.pwd
    room.room_data.chapter = req.chapter or room.room_data.chapter
    room.room_data.difficulty = req.difficulty or room.room_data.difficulty
    room.room_data.describe = req.describe or room.room_data.describe
    local now_public = is_public_room(room)

    local now = moon.time()
    local pending_cancels = {}
    local idle = ensure_room_idle(room.room_data.roomid, room, now)
    if was_public and not now_public then
        -- 公开房切换为非公开/密码/审核房: 取消残留的公开房预警
        clear_idle_warn(room, true, pending_cancels)
        idle.master_extend_until = 0
        idle.all_ready_extend_until = 0
    elseif not was_public and now_public then
        -- 非公开/密码/审核房切换为纯公开房: 清空原30分钟续期截止时间，重新按公开房节奏计时
        idle.master_extend_until = 0
        idle.all_ready_extend_until = 0
    end
    touch_master_active(room, now, true, pending_cancels)
    refresh_all_ready_ts(room, now, pending_cancels)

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

    flush_cancel_warnings(room, pending_cancels)
    sync_room_redis(room)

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
    if not room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在", roomid = req.msg.roomid }
    end

    -- 检查是否已在房间
    if context.uid_roomid[req.msg.uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "已在其他房间", roomid = context.uid_roomid[req.msg.uid] }
    end

    -- 检查是否可以申请(先判游戏中与满员, 再允许非公开/密码/审核房提交入队申请)
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中", roomid = req.msg.roomid }
    end
    -- 宗门专属房/鬼王讨伐房 (guild_id > 0): 拒绝非同宗成员加入 (1048)
    if room.room_data.guild_id and room.room_data.guild_id > 0 then
        local joiner_gid = (req.apply_info and req.apply_info.guild_id) or 0
        if joiner_gid ~= room.room_data.guild_id then
            return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
        end
    end

    if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
        return { code = ErrorCode.RoomFull, error = "房间已满", roomid = req.msg.roomid }
    end
    if room.room_data.is_open == 1 and room.room_data.needcheck ~= 1 and room.room_data.needpwd ~= 1 then
        return { code = ErrorCode.RoomNotNeedCheck, error = "房间不需要审核", roomid = req.msg.roomid }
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
    if not room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 仅游戏等待阶段可审批入队申请(允许非公开/密码/审核房通过申请)
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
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
    touch_master_active(room, moon.time(), true)

    -- 处理申请
    if req.deal_op == 1 then -- 同意申请
        -- 检查是否已在其他房间
        if context.uid_roomid[req.deal_uid] then
            return { code = ErrorCode.RoomAlreadyInRoom, error = "玩家已在其他房间" }
        end

        -- 检查房间是否已满
        -- 宗门专属房/鬼王讨伐房 (guild_id > 0): 拒绝非同宗成员加入 (1048)
        if room.room_data.guild_id and room.room_data.guild_id > 0 then
            local joiner_gid = (apply_data.apply_info and apply_data.apply_info.guild_id) or 0
            if joiner_gid ~= room.room_data.guild_id then
                return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
            end
        end

        if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end

        -- 添加玩家到房间
        local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { apply_data.apply_info.uid })
        if err then
            moon.error(string.format("GetCityidFromUid uid:%d, error:%s", apply_data.apply_info.uid, err))
        end
        if context.rooms[req.roomid] ~= room or room.is_dissolved or #room.players == 0 or room.room_data.state ~= 0 then
            return { code = ErrorCode.RoomNotFound, error = "房间已失效" }
        end
        if room.room_data.guild_id and room.room_data.guild_id > 0 then
            local joiner_gid = (apply_data.apply_info and apply_data.apply_info.guild_id) or 0
            if joiner_gid ~= room.room_data.guild_id then
                return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
            end
        end
        if context.uid_roomid[req.deal_uid] then
            return { code = ErrorCode.RoomAlreadyInRoom, error = "玩家已在其他房间" }
        end
        if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end
        local apply_cityid = 0
        if uid_cityid and uid_cityid[apply_data.apply_info.uid] then
            apply_cityid = uid_cityid[apply_data.apply_info.uid]
        end
        local prev_online = count_online_players(room)
        table.insert(room.players,
            { is_ready = 0, mem_info = apply_data.apply_info, cityid = apply_cityid, is_early_retreat = 0 })
        local seat_idx = #room.players
        
        moon.debug(string.format("Roommgr.DealApply uid:%d, roomid:%d", req.deal_uid, req.roomid))
        context.uid_roomid[req.deal_uid] = req.roomid

        local now = moon.time()
        local pending_cancels = {}
        local idle = ensure_room_idle(room.room_data.roomid, room, now)
        idle.all_offline_ts = 0
        idle.member_unready_ts[req.deal_uid] = now
        idle.member_warned[req.deal_uid] = nil
        if prev_online <= 1 and count_online_players(room) >= 2 then
            idle.master_active_ts = now
            if idle.warn_reason == RoomDef.IdleReason.SoloTimeout
                or idle.warn_reason == RoomDef.IdleReason.MasterNoAction then
                clear_idle_warn(room, true, pending_cancels)
            end
        end
        touch_master_active(room, now, true, pending_cancels)
        refresh_all_ready_ts(room, now, pending_cancels)

        -- 先于任何让出捕获通知列表与同步包, 保证 PlayerEnter 顺序与 seat_idx 一致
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
            seat_idx = seat_idx,
            is_ready = 0,
            mem_info = apply_data.apply_info,
            cityid = apply_cityid,
            is_early_retreat = 0,
        })

        -- 通知申请玩家结果并广播新成员加入
        context.send_users({ apply_data.apply_info.uid }, {}, "Room.OnDealApplyRoomSync", {
            deal_op = req.deal_op,
            roomid = req.roomid,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
        flush_cancel_warnings(room, pending_cancels)
        sync_room_redis(room)
    else
        -- 通知申请玩家被拒绝
        context.send_users({ apply_data.apply_info.uid }, {}, "Room.OnDealApplyRoomSync", {
            deal_op = req.deal_op,
            roomid = req.roomid,
        })
    end

    local res = { code = ErrorCode.None, error = "操作成功", deal_uid = req.deal_uid, deal_op = req.deal_op }
    return res
end

function Roommgr.EnterRoom(req)
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local room = context.rooms[req.msg.roomid]
    if not room or room.is_dissolved or #room.players == 0 then
        moon.error(string.format("Roommgr.EnterRoom roomid:%d not found", req.msg.roomid))
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 检查是否已在房间 
    if context.uid_roomid[req.msg.uid] then
        moon.error(string.format("Roommgr.EnterRoom already in room uid:%d, roomid:%d, req.msg.roomid:%d", req.msg.uid,
            context.uid_roomid[req.msg.uid], req.msg.roomid))
        return { code = ErrorCode.RoomAlreadyInRoom, error = "已在其他房间", roomid = context.uid_roomid[req.msg.uid] }
    end

    -- 优先判断游戏状态(StartGame会将is_open置0, 需避免误报房间未开放)
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    local has_pwd_input = (type(req.msg.pwd) == "string" and req.msg.pwd ~= "")
    local can_enter_hidden_with_pwd = (room.room_data.is_open == 0 and room.room_data.needpwd == 1
        and room.room_data.needcheck == 0 and has_pwd_input)

    -- 检查是否可以直接加入
    if room.room_data.is_open == 0 and not can_enter_hidden_with_pwd then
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

    -- 宗门专属房/鬼王讨伐房 (guild_id > 0): 拒绝非同宗成员加入 (1048)
    if room.room_data.guild_id and room.room_data.guild_id > 0 then
        local joiner_gid = (req.mem_info and req.mem_info.guild_id) or 0
        if joiner_gid ~= room.room_data.guild_id then
            return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
        end
    end

    if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
        return { code = ErrorCode.RoomFull, error = "房间已满" }
    end

    -- 添加玩家到房间
    local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { req.mem_info.uid })
    if err then
        moon.error(string.format("GetCityidFromUid uid:%d, error:%s", req.mem_info.uid, err))
    end
    if context.rooms[req.msg.roomid] ~= room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间已失效" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end
    local still_can_enter_hidden_pwd = (room.room_data.is_open == 0 and room.room_data.needpwd == 1
        and room.room_data.needcheck == 0 and has_pwd_input)
    if room.room_data.is_open == 0 and not still_can_enter_hidden_pwd then
        return { code = ErrorCode.RoomNotOpen, error = "房间未开放" }
    end
    if room.room_data.needcheck == 1 then
        return { code = ErrorCode.RoomNeedCheck, error = "房间需要审核" }
    end
    if room.room_data.needpwd == 1 and room.room_data.pwd ~= req.msg.pwd then
        return { code = ErrorCode.RoomPwdError, error = "密码错误" }
    end
    if room.room_data.guild_id and room.room_data.guild_id > 0 then
        local joiner_gid = (req.mem_info and req.mem_info.guild_id) or 0
        if joiner_gid ~= room.room_data.guild_id then
            return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
        end
    end
    if context.uid_roomid[req.msg.uid] then
        return { code = ErrorCode.RoomAlreadyInRoom, error = "已在其他房间", roomid = context.uid_roomid[req.msg.uid] }
    end
    if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
        return { code = ErrorCode.RoomFull, error = "房间已满" }
    end
    local mem_cityid = 0
    if uid_cityid and uid_cityid[req.mem_info.uid] then
        mem_cityid = uid_cityid[req.mem_info.uid]
    end
    local prev_online = count_online_players(room)
    table.insert(room.players, { is_ready = 0, mem_info = req.mem_info, cityid = mem_cityid, is_early_retreat = 0 })
    local seat_idx = #room.players
    moon.debug("Roommgr.EnterRoom uid", req.msg.uid, "roomid", req.msg.roomid, "seat", seat_idx)
    context.uid_roomid[req.msg.uid] = req.msg.roomid

    local now = moon.time()
    local pending_cancels = {}
    local idle = ensure_room_idle(room.room_data.roomid, room, now)
    idle.all_offline_ts = 0
    idle.member_unready_ts[req.msg.uid] = now
    idle.member_warned[req.msg.uid] = nil
    if prev_online <= 1 and count_online_players(room) >= 2 then
        idle.master_active_ts = now
        if idle.warn_reason == RoomDef.IdleReason.SoloTimeout
            or idle.warn_reason == RoomDef.IdleReason.MasterNoAction then
            clear_idle_warn(room, true, pending_cancels)
        end
    end
    refresh_all_ready_ts(room, now, pending_cancels)

    -- 广播新成员加入(0-yield捕获后立即发出, 再发辅助取消预警与Redis同步)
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
        seat_idx = seat_idx,
        is_ready = 0,
        mem_info = req.mem_info,
        cityid = mem_cityid,
        is_early_retreat = 0,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    flush_cancel_warnings(room, pending_cancels)
    sync_room_redis(room)

    return { code = ErrorCode.None, error = "操作成功", uid = req.msg.uid, roomid = req.msg.roomid }
end

function Roommgr.ReturnRoom(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local roomid = context.uid_roomid[req.uid]
    if not roomid then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    local room = context.rooms[roomid]
    if not room or room.is_dissolved or #room.players == 0 then
        moon.debug(string.format("Roommgr.ReturnRoom room not found, uid:%d, roomid:%d", req.uid, roomid))
        context.uid_roomid[req.uid] = nil
        clear_away_uid(req.uid, roomid)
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
    local target_player = room.players[member_index]
    local old_away_token = target_player.away_token
    if req.uid == room.room_data.master_id then
        target_player.is_ready = 1
    else
        target_player.is_ready = 0
    end
    target_player.away_token = nil
    local new_ready = target_player.is_ready
    local early_retreat = target_player.is_early_retreat

    local pending_cancels = {}
    local need_cancel_master_offline = false
    if room.room_data.state == 0 then
        local now = moon.time()
        local idle = ensure_room_idle(roomid, room, now)
        idle.all_offline_ts = 0
        if req.uid == room.master_id then
            need_cancel_master_offline = true
            touch_master_active(room, now, false, pending_cancels)
        else
            idle.member_unready_ts[req.uid] = now
            idle.member_warned[req.uid] = nil
        end
        refresh_all_ready_ts(room, now, pending_cancels)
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
            is_ready = new_ready,
            mem_info = {
                uid = req.uid
            },
            is_early_retreat = early_retreat,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    end

    -- 仅按旧 away_token 清理暂离记录, 避免广播让出期间二次断线的新 away_uids 被误删
    if old_away_token then
        clear_away_uid(req.uid, roomid, old_away_token)
    end

    -- 广播/加锁让出期间房间可能已解散或玩家已被移出, 二次核验并重查当前成员(防索引位移与重建)
    if not is_room_alive(roomid, room) or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    local cur_member = nil
    for _, member in pairs(room.players) do
        if member.mem_info and member.mem_info.uid == req.uid then
            cur_member = member
            break
        end
    end
    if not cur_member then
        return { code = ErrorCode.RoomMemberNotFound, error = "不在该房间内" }
    end

    if room.room_data.state == 0 and cur_member.is_ready ~= 2 then
        if need_cancel_master_offline then
            send_idle_warning(room, RoomDef.IdleReason.OfflineTimeout, 0, req.uid)
        end
        flush_cancel_warnings(room, pending_cancels)
        if is_room_alive(roomid, room) then
            sync_room_redis(room, count_online_players(room) == 0 and 0 or nil)
        end
    end

    if not is_room_alive(roomid, room) or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 构造房间信息返回结构
    local res = {
        code = ErrorCode.None,
        error = "房间信息查询成功",
        room_data = room.room_data,
        member_datas = {},
        is_implicit = (context.pvpve_implicit_rooms and context.pvpve_implicit_rooms[roomid] == true) or false,
    }

    -- 填充成员数据
    for i, member in pairs(room.players) do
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
    local exited_player = table.remove(room.players, member_index)
    local exited_away_token = exited_player and exited_player.away_token
    moon.debug(string.format("Roommgr.ExitRoom uid:%d, roomid:%d", req.uid, req.roomid))
    context.uid_roomid[req.uid] = nil
    record_recent_left_room(req.uid, req.roomid)

    -- 无人剩余时立刻在 0-yield 下完成解散摘除, 杜绝重复删频道/僵尸 room_idle
    if #room.players == 0 then
        room.is_dissolved = true
        context.rooms[req.roomid] = nil
        context.room_idle[req.roomid] = nil
        clear_away_uid(req.uid, req.roomid, exited_away_token)
        moon.warn("Roommgr.ExitRoom roomid:", req.roomid, "master_id:", req.uid)
        local res = ChatLogic.RemoveRoomChannel(req.roomid)
        if res.code ~= ErrorCode.None then
            moon.error(string.format("RemoveRoomChannel roomid:%d, code:%d, error:%s", req.roomid, res.code, res.error))
        end
        delete_room_redis(req.roomid)
        return { code = ErrorCode.None, error = "退出成功", uid = req.uid, roomid = req.roomid }
    end

    -- 房主退出与空闲状态更新全部在 0-yield 内完成, 取消预警推迟到 PlayerExit 之后发
    local pending_cancels = {}
    local next_master_uid = nil
    local next_master_tags = nil
    local idle = context.room_idle[req.roomid]
    if idle then
        idle.member_unready_ts[req.uid] = nil
        clear_member_unready_warn(room, req.uid, true, pending_cancels)
    end
    if req.uid == room.master_id then
        local _, next_master_player = pick_next_master(room)
        if next_master_player then
            room.room_data.master_id = next_master_player.mem_info.uid
            room.master_id = next_master_player.mem_info.uid
            room.master_name = next_master_player.mem_info.nick_name
            next_master_player.is_ready = 1
            next_master_uid = next_master_player.mem_info.uid
            next_master_tags = next_master_player.mode_monster_tags
            local now = moon.time()
            reset_room_idle_all(room, now, true, pending_cancels)
            refresh_all_ready_ts(room, now, pending_cancels)
        else
            local fallback_master = room.players[1]
            room.room_data.master_id = fallback_master.mem_info.uid
            room.master_id = fallback_master.mem_info.uid
            room.master_name = fallback_master.mem_info.nick_name
            clear_idle_warn(room, false)
        end
    else
        if idle and idle.warn_target_uid == req.uid then
            clear_idle_warn(room, false)
        end
        refresh_all_ready_ts(room, moon.time(), pending_cancels)
    end

    if count_online_players(room) == 0 then
        local cur_idle = ensure_room_idle(req.roomid, room, moon.time())
        if cur_idle.all_offline_ts == 0 then
            cur_idle.all_offline_ts = moon.time()
        end
    end

    -- 广播玩家退出
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(notify_uids, player.mem_info.uid)
    end
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.PlayerExit,
        sync_info = {
            room_data = room.room_data,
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
    clear_away_uid(req.uid, req.roomid, exited_away_token)

    if is_room_alive(req.roomid, room) then
        flush_cancel_warnings(room, pending_cancels)
    end

    if next_master_tags and is_room_alive(req.roomid, room) and room.master_id == next_master_uid then
        local tag_uids = {}
        local fresh_master_idx = nil
        for idx, player in pairs(room.players) do
            table.insert(tag_uids, player.mem_info.uid)
            if player.mem_info.uid == next_master_uid then
                fresh_master_idx = idx
            end
        end
        if #tag_uids > 0 and fresh_master_idx then
            context.send_users(tag_uids, {}, "Room.OnRoomInfoSync", {
                roomid = room.room_data.roomid,
                sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                sync_info = {
                    room_data = room.room_data,
                    players = {
                        {
                            seat_idx = fresh_master_idx,
                            mem_info = {
                                uid = next_master_uid
                            },
                            mode_monster_tags = next_master_tags,
                        }
                    },
                }
            })
        end
    end

    if is_room_alive(req.roomid, room) then
        if count_online_players(room) == 0 then
            local cur_idle = ensure_room_idle(req.roomid, room, moon.time())
            if cur_idle.all_offline_ts == 0 then
                cur_idle.all_offline_ts = moon.time()
            end
            sync_room_redis(room, 0)
        else
            sync_room_redis(room)
        end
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
    local target_player = room.players[member_index]
    target_player.is_ready = 2

    -- 广播前先登记暂离与idle状态，避免send_users/lock_away_uid让出期间ReturnRoom回房导致残留暂离记录
    if room.room_data.state == 0 then
        local now = moon.time()
        mark_member_away(room, req.uid, now)
        if target_player.is_ready == 2 and context.rooms[req.roomid] == room and not room.is_dissolved then
            local idle = ensure_room_idle(req.roomid, room, now)
            idle.member_unready_ts[req.uid] = nil
            clear_member_unready_warn(room, req.uid, false)
            refresh_all_ready_ts(room, now)
            if count_online_players(room) == 0 and idle.all_offline_ts == 0 then
                idle.all_offline_ts = now
            end
        end
    end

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
        is_ready = target_player.is_ready,
        mem_info = {
            uid = req.uid
        },
        is_early_retreat = target_player.is_early_retreat,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)

    -- 广播期间可能已重连回房或房间解散，按最新状态二次确认
    if room.room_data.state == 0 and context.rooms[req.roomid] == room and not room.is_dissolved then
        if target_player.is_ready ~= 2 then
            clear_away_uid(req.uid, req.roomid)
        elseif count_online_players(room) == 0 then
            -- 全员离线立即从公开搜索列表下架, 避免路人搜到死房
            sync_room_redis(room, 0)
        elseif req.uid == room.master_id then
            send_idle_warning(room, RoomDef.IdleReason.OfflineTimeout,
                get_idle_cfg("RoomAwayMasterTimeout", 45), req.uid)
        end
    end

    return { code = ErrorCode.None, error = "暂离成功", uid = req.uid, roomid = req.roomid }
end

function Roommgr.EarlyRetreat(req)
    moon.info("EarlyRetreat beg roomid = , uid = ", req.roomid, req.uid)
    local room = context.rooms[req.roomid]
    if not room then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 1 and room.room_data.state ~= 2 then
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

    -- 更新准备状态（0-未准备 1-准备 2-暂离 3-提前撤离），并在 context 旁路表记录实际撤离时间戳(不向 room.players 写新 key，避免 const 表保护)
    room.players[member_index].is_early_retreat = 1
    context.early_retreat_ts_map = context.early_retreat_ts_map or {}
    context.early_retreat_ts_map[req.roomid] = context.early_retreat_ts_map[req.roomid] or {}
    context.early_retreat_ts_map[req.roomid][req.uid] = moon.time()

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
    if req.kick_uid == room.master_id then
        return { code = ErrorCode.RoomPermissionDenied, error = "不能踢出自己" }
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

    -- 移除玩家(先0-yield完成内存变更与PlayerKick发送, 再发取消预警/清暂离/写Redis)
    local kicked_player = table.remove(room.players, kick_index)
    local kicked_away_token = kicked_player and kicked_player.away_token
    moon.debug(string.format("Roommgr.KickMember uid:%d, roomid:%d", req.kick_uid, req.roomid))
    context.uid_roomid[req.kick_uid] = nil
    record_recent_left_room(req.kick_uid, req.roomid)

    local now = moon.time()
    local pending_cancels = {}
    local idle = context.room_idle[req.roomid]
    if idle then
        idle.member_unready_ts[req.kick_uid] = nil
        idle.member_warned[req.kick_uid] = nil
    end
    touch_master_active(room, now, true, pending_cancels)
    refresh_all_ready_ts(room, now, pending_cancels)
    -- 广播踢人通知需在任何可能让出协程的操作前发出，保证与并发加入事件顺序一致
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
    clear_away_uid(req.kick_uid, req.roomid, kicked_away_token)
    if is_room_alive(req.roomid, room) then
        flush_cancel_warnings(room, pending_cancels)
        sync_room_redis(room)
    end

    return { code = ErrorCode.None, error = "踢出成功", roomid = req.roomid, kick_uid = req.kick_uid }
end

function Roommgr.SystemKickMember(roomid, kick_uid)
    return system_remove_member(roomid, kick_uid, RoomDef.IdleReason.OfflineTimeout)
end

-- 新增邀请功能
function Roommgr.InviteMember(req)
    local room = context.rooms[req.roomid]
    if not room or room.is_dissolved or #room.players == 0 then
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

    -- 宗门专属房/鬼王讨伐房: 发出邀请时即拦截跨宗玩家 (1048)
    if room.room_data.guild_id and room.room_data.guild_id > 0 then
        local ok_g, invite_gid = pcall(cluster.call, 3999, "guildmgr", "GuildMgr.GetUserGuildId", req.invite_uid)
        if not ok_g or (tonumber(invite_gid) or 0) ~= room.room_data.guild_id then
            return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
        end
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

    -- 权威校验被邀请玩家在线状态（覆盖 PVPVE/隐式房/宗门战/离线等非普通 room 状态）
    if context.addr_db_redis and context.addr_db_redis ~= 0 then
        local ok_oa, oa = pcall(Database.RedisGetUserAttr, context.addr_db_redis, req.invite_uid,
            { ProtoEnum.UserAttrType.is_online })
        if ok_oa and type(oa) == "table" then
            local target_online = oa[ProtoEnum.UserAttrType.is_online]
            if target_online == json.null then
                target_online = nil
            end
            target_online = tonumber(target_online)
            if target_online == UserAttrDef.ONLINE_STATE.IN_GAME then
                return { code = ErrorCode.OtherRoomInGame, error = "玩家已在其他游戏中" }
            elseif target_online == UserAttrDef.ONLINE_STATE.OFFLINE then
                return { code = ErrorCode.UserOffline, error = "玩家不在线" }
            end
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

    if req.uid == room.master_id and is_room_alive(req.roomid, room) then
        touch_master_active(room, moon.time(), true)
    end

    return { code = ErrorCode.None, error = "邀请已提交", uid = req.uid, roomid = req.roomid, invite_uid = req.invite_uid }
end

function Roommgr.DealInvite(req)
    local room = context.rooms[req.msg.roomid]
    if not room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInGame, error = "房间正在游戏中" }
    end

    -- 仅同意邀请时拦截已在其他房间（允许拒绝旧房过期/已另入新房的邀请）
    if req.msg.deal_op == 1 and context.uid_roomid[req.msg.uid] then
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
        -- 宗门专属房/鬼王讨伐房 (guild_id > 0): 拒绝非同宗成员加入 (1048)
        if room.room_data.guild_id and room.room_data.guild_id > 0 then
            local joiner_gid = (req.invite_info and req.invite_info.guild_id) or 0
            if joiner_gid ~= room.room_data.guild_id then
                return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
            end
        end

        if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end
        -- 添加玩家到房间
        local uid_cityid, err = cluster.call(3999, "citymgr", "Citymgr.GetCityidFromUid", { req.invite_info.uid })
        if err then
            moon.error(string.format("GetCityidFromUid uid:%d, error:%s", req.invite_info.uid, err))
        end
        if context.rooms[req.msg.roomid] ~= room or room.is_dissolved or #room.players == 0 or room.room_data.state ~= 0 then
            return { code = ErrorCode.RoomNotFound, error = "房间已失效" }
        end
        if room.room_data.guild_id and room.room_data.guild_id > 0 then
            local joiner_gid = (req.invite_info and req.invite_info.guild_id) or 0
            if joiner_gid ~= room.room_data.guild_id then
                return { code = ErrorCode.GuildBossMemberMismatch, error = "非同宗成员无法加入宗门专属房间" }
            end
        end
        if context.uid_roomid[req.msg.uid] then
            return { code = ErrorCode.RoomAlreadyInRoom, error = "你已在其他房间" }
        end
        if table.size(room.players) >= get_room_max_players(room.room_data.chapter) then
            return { code = ErrorCode.RoomFull, error = "房间已满" }
        end
        local invite_cityid = 0
        if uid_cityid and uid_cityid[req.invite_info.uid] then
            invite_cityid = uid_cityid[req.invite_info.uid]
        end
        local prev_online = count_online_players(room)
        table.insert(room.players, { is_ready = 0, mem_info = req.invite_info, cityid = invite_cityid, is_early_retreat = 0 })
        local seat_idx = #room.players
        moon.debug(string.format("Roommgr.DealInvite uid:%d, roomid:%d", req.msg.uid, req.msg.roomid))
        context.uid_roomid[req.msg.uid] = req.msg.roomid

        local now = moon.time()
        local pending_cancels = {}
        local idle = ensure_room_idle(room.room_data.roomid, room, now)
        idle.all_offline_ts = 0
        idle.member_unready_ts[req.msg.uid] = now
        idle.member_warned[req.msg.uid] = nil
        if prev_online <= 1 and count_online_players(room) >= 2 then
            idle.master_active_ts = now
            if idle.warn_reason == RoomDef.IdleReason.SoloTimeout
                or idle.warn_reason == RoomDef.IdleReason.MasterNoAction then
                clear_idle_warn(room, true, pending_cancels)
            end
        end
        refresh_all_ready_ts(room, now, pending_cancels)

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
            seat_idx = seat_idx,
            is_ready = 0,
            mem_info = req.invite_info,
            cityid = invite_cityid,
            is_early_retreat = 0,
        })
        context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
        flush_cancel_warnings(room, pending_cancels)
        sync_room_redis(room)
    else
        if invite_data.mem_uid and invite_data.mem_uid > 0 then
            local notify_uids = { invite_data.mem_uid }
            context.send_users(notify_uids, {}, "Room.OnDealInviteRoomSync", {
                invite_uid = invite_data.invite_uid or req.msg.uid,
                deal_op = req.msg.deal_op,
            })
        end
    end

    return { code = ErrorCode.None, error = "", uid = req.msg.uid, roomid = req.msg.roomid, deal_op = req.msg.deal_op }
end

function Roommgr.GetRoomModeBrief(roomid)
    local room = context.rooms[roomid]
    if not room or room.is_dissolved or not room.room_data then
        return { found = false, chapter = 0, difficulty = 0 }
    end
    return {
        found = true,
        chapter = room.room_data.chapter or 0,
        difficulty = room.room_data.difficulty or 0,
    }
end

function Roommgr.UpdateReadyStatus(req)
    local room = context.rooms[req.roomid]
    if not room or room.is_dissolved or #room.players == 0 then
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
    local target_player = room.players[member_index]
    target_player.is_ready = req.ready_op
    local target_early_retreat = target_player.is_early_retreat
    local now = moon.time()
    local pending_cancels = {}
    local idle = ensure_room_idle(req.roomid, room, now)
    if req.ready_op == 1 then
        idle.member_unready_ts[req.uid] = nil
        clear_member_unready_warn(room, req.uid, true, pending_cancels)
    elseif req.ready_op == 0 then
        idle.member_unready_ts[req.uid] = now
        idle.member_warned[req.uid] = nil
    end
    refresh_all_ready_ts(room, now, pending_cancels)

    -- 广播状态更新(先于取消预警发, 且不依赖让出后下标回查)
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
        is_ready = req.ready_op,
        mem_info = {
            uid = req.uid
        },
        is_early_retreat = target_early_retreat,
    })
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    flush_cancel_warnings(room, pending_cancels)

    return { code = ErrorCode.None, error = "更新准备状态", uid = req.uid, roomid = req.roomid, is_ready = req.ready_op }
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
        member_datas = {},
        is_implicit = (context.pvpve_implicit_rooms and context.pvpve_implicit_rooms[req.roomid] == true) or false,
    }

    -- 填充成员数据
    for i, member in pairs(room.players) do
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
    -- 宗门鬼王讨伐 (chapter 4001): 锁定为当日轮换镇守鬼王，与客户端鬼王灵脉面板及个人档位碎片礼盒严格一致
    if room_data.chapter == 4001 and GuildDef and GuildDef.GetTodayBossRotation then
        local rot = GuildDef.GetTodayBossRotation()
        if rot and rot.boss_id and rot.boss_id > 0 then
            room_data.boss_id = rot.boss_id
            sure_boss = true
        end
    end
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
    if RoomDef.GetModeIdFromChapterId(room.room_data.chapter or 0) == RoomDef.GameMode.PVPVE_MODE then
        return { code = ErrorCode.ParamInvalid, error = "PVPVE 请通过匹配入口开局" }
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

    -- 宗门鬼王讨伐 (chapter 4001 / guild_id > 0): 开局前实时向 guildmgr 二次复核全员同宗归属，封堵进房后退宗/被踢竞态
    if room.room_data.chapter == 4001 or (room.room_data.guild_id and room.room_data.guild_id > 0) then
        local ok_hg, real_host_gid = pcall(cluster.call, 3999, "guildmgr", "GuildMgr.GetUserGuildId", room.master_id)
        local host_gid = (ok_hg and tonumber(real_host_gid)) or room.room_data.guild_id or 0
        if host_gid <= 0 then
            return { code = ErrorCode.GuildNotInGuild, error = "请先加入宗门", error_uid = room.master_id }
        end
        room.room_data.guild_id = host_gid
        for _, member in pairs(room.players) do
            local muid = member.mem_info and member.mem_info.uid or 0
            local ok_mg, real_mgid = pcall(cluster.call, 3999, "guildmgr", "GuildMgr.GetUserGuildId", muid)
            local mgid = (ok_mg and tonumber(real_mgid)) or (member.mem_info and member.mem_info.guild_id) or 0
            if member.mem_info then
                member.mem_info.guild_id = mgid
            end
            if mgid ~= host_gid then
                return { code = ErrorCode.GuildBossMemberMismatch, error = "存在非同宗成员，无法开启宗门鬼王讨伐", error_uid = muid }
            end
        end
    end

    local conf_idx = 0
    for idx, tmp_conf in pairs(GameCfg.GameChapter) do
        if tmp_conf.chapterid == room.room_data.chapter
            and tmp_conf.difficulty == room.room_data.difficulty then
            conf_idx = idx

            -- 检查玩家账户经验是否满足（宗门讨伐 4001 只要已加入同一宗门即可随同门参战）
            if room.room_data.chapter ~= 4001 and tmp_conf.playerlvlimits and tmp_conf.playerlvlimits > 0 then
                for _, player in pairs(room.players) do
                    if not player.mem_info.account_exp
                        or player.mem_info.account_exp < tmp_conf.playerlvlimits then
                        if not player.mem_info.account_exp then
                            moon.error("Roommgr.GetMasterAndChapter account_exp is nil, roomid", room_id,
                                "uid", player.mem_info.uid)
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
    if not room or room.is_dissolved or #room.players == 0 then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end

    -- 验证房主身份
    if room.master_id ~= req.uid or room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomPermissionDenied, error = "无开始游戏权限" }
    end
    if RoomDef.GetModeIdFromChapterId(room.room_data.chapter or 0) == RoomDef.GameMode.PVPVE_MODE then
        return { code = ErrorCode.ParamInvalid, error = "PVPVE 请通过匹配入口开局" }
    end

    -- 检查所有玩家准备状态与宗门专属房一致性(0-yield, 防止在 state=1 置位前让出导致解散房/双开局竞态)
    local req_gid = room.room_data.guild_id or 0
    for _, player in pairs(room.players) do
        if player.is_ready ~= 1 then
            moon.warn("Roommgr.StartGame uid, is_ready", player.mem_info.uid, player.is_ready)
            return { code = ErrorCode.RoomNotAllReady, error = "存在未准备玩家", error_uid = player.mem_info.uid }
        end
        if (room.room_data.chapter == 4001 or req_gid > 0) and (req_gid <= 0 or (player.mem_info and player.mem_info.guild_id or 0) ~= req_gid) then
            return { code = ErrorCode.GuildBossMemberMismatch, error = "存在非同宗成员，无法开启宗门鬼王讨伐", error_uid = player.mem_info and player.mem_info.uid or 0 }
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
    local notify_uids = {}
    for _, player in pairs(room.players) do
        table.insert(room_info.uids, player.mem_info.uid)
        table.insert(notify_uids, player.mem_info.uid)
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

    -- 先在 0-yield 下原子置位 state=1 并重置挂机状态, 再执行可能让出的 AddWaitDSRooms/sync_room_redis/send_users
    local now = moon.time()
    local pending_cancels = {}
    room.room_data.state = 1   -- 游戏中状态
    room.room_data.start_ts = now -- 开局时刻: 供卡死房间巡检判定整局超时(死锁兜底)
    room.room_data.last_start_is_open = room.room_data.is_open
    room.room_data.is_open = 0 -- 游戏开始后关闭房间
    reset_room_idle_all(room, now, true, pending_cancels)

    if not serverconf.TEST_MODE then
        Roommgr.AddWaitDSRooms(room.room_data.roomid, json.encode(allocate_data))
    end
    sync_room_redis(room)

    -- 通知玩家游戏准备开始
    local sync_msg = {
        roomid = room.room_data.roomid,
        sync_type = RoomDef.SyncType.GameStart,
    }
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    flush_cancel_warnings(room, pending_cancels)

    if serverconf.TEST_MODE then
        -----临时通知所有玩家进入DS------------
        local test_port = math.random(room.room_data.roomid - 2000, 10000)
        moon.info("Roommgr.StartGame test DS roomid", req.roomid, "map", room.room_data.map_id,
            "port", test_port, "players", #notify_uids, "chapter", room.room_data.chapter,
            "difficulty", room.room_data.difficulty)

        Roommgr.notify_uids = {}
        for _, player in pairs(room.players) do
            table.insert(Roommgr.notify_uids, player.mem_info.uid)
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
    moon.info("Roommgr.ConnectRoomDS success roomid", msg.roomid, "nid", msg.nid,
        "addr_dsnode", msg.addr_dsnode, "players", #room.players)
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
            -- 暂离玩家补进定时退出列表(与PlayEnd一致, 超时后SystemKick)
            mark_member_away(room, player.mem_info.uid, moon.time())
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
    if context.early_retreat_ts_map then
        context.early_retreat_ts_map[roomid] = nil
    end

    -- 房间状态复位(两种类型共用, 与PlayEnd一致)
    -- 注: room_data为const保护表, 时间戳清零用0而非nil(nil会让key缺失, 再写触发只读保护)
    if is_room_alive(roomid, room) then
        room.room_data.state = 0
        room.room_data.is_open = room.room_data.last_start_is_open
        room.room_data.ds_address = ""
        room.room_data.ds_ip = ""
        room.room_data.start_ts = 0
        room.room_data.ds_notify_ts = 0

        local now = moon.time()
        reset_room_idle_all(room, now, false)
        if not addr_info then
            refresh_all_ready_ts(room, now)
        end

        -- redis持久化(与PlayEnd一致; 全员离线时不恢复公开列表, 避免死房暴露)
        if count_online_players(room) == 0 then
            local cur_idle = ensure_room_idle(roomid, room, now)
            if cur_idle.all_offline_ts == 0 then
                cur_idle.all_offline_ts = now
            end
            sync_room_redis(room, 0)
        else
            local cur_idle = ensure_room_idle(roomid, room, now)
            cur_idle.all_offline_ts = 0
            sync_room_redis(room)
        end
    end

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
    local pvpve_check_ids = {}
    for roomid, room in pairs(context.rooms) do
        if room.room_data.state == 1 and not context.waitds_roomids[roomid] then
            if not context.roomid_addr_dsnode[roomid] then
                if room.room_data.ds_notify_ts > 0 and now - room.room_data.ds_notify_ts > DS_CONNECT_TIMEOUT then
                    stuck[#stuck + 1] = { roomid = roomid, reason = "ds_not_connected" }
                end
            elseif room.room_data.start_ts > 0 and now - room.room_data.start_ts > ROOM_MAX_PLAY_TIME then
                stuck[#stuck + 1] = { roomid = roomid, reason = "play_timeout" }
            end
        elseif room.room_data.state == 2 and context.pvpve_lock_ts and context.pvpve_lock_ts[roomid] then
            local age = now - context.pvpve_lock_ts[roomid]
            if age > 3600 then
                stuck[#stuck + 1] = { roomid = roomid, reason = "pvpve_state2_timeout" }
            elseif age > 120 then
                pvpve_check_ids[#pvpve_check_ids + 1] = roomid
            end
        end
    end
    -- 离开 pairs 遍历后再执行 yielding 查询，避免并发增删房间导致 invalid key to 'next'
    local addr_pvpve = (#pvpve_check_ids > 0) and moon.queryservice("pvpvematchmgr") or 0
    if addr_pvpve and addr_pvpve > 0 then
        for _, rid in ipairs(pvpve_check_ids) do
            local ok_act, act_res = pcall(moon.call, "lua", addr_pvpve, "PVPVEMatchMgr.HasRoomActivity", rid)
            if ok_act and type(act_res) == "table" and act_res.active == false then
                stuck[#stuck + 1] = { roomid = rid, reason = "pvpve_state2_orphan" }
            end
        end
    end
    for _, item in ipairs(stuck) do
        if item.reason == "pvpve_state2_timeout" or item.reason == "pvpve_state2_orphan" then
            Roommgr.PvpveReleaseRoom({ roomid = item.roomid, reason = item.reason })
        else
            force_end_play(item.roomid, "stuck:" .. item.reason)
        end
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

    -- 完局前采样有效同房成员，上报 friendmgr 记录最近同玩与结算 PVE 好友亲密度
    -- 注：通过局内传送门提前成功撤离回房等待的队友(is_early_retreat==1 且参战满最短有效时长)同样计入同局战友；中途强退者走 ExitRoom 已不在 room.players 中
    do
        local start_ts = room.room_data.start_ts or 0
        local duration_sec = start_ts > 0 and math.max(0, moon.time() - start_ts) or 0
        local min_retreat_sec = (GameCfg.FriendConfig and GameCfg.FriendConfig[1] and GameCfg.FriendConfig[1].pve_min_settle_sec) or 180
        local retreat_map = context.early_retreat_ts_map and context.early_retreat_ts_map[msg.roomid] or nil
        local members = {}
        for _, player in pairs(room.players or {}) do
            local puid = player.mem_info and player.mem_info.uid or 0
            if puid > 0 then
                local valid_member = true
                if (player.is_early_retreat or 0) == 1 then
                    local r_ts = (retreat_map and retreat_map[puid]) or 0
                    local played_sec = (start_ts > 0 and r_ts >= start_ts) and (r_ts - start_ts) or duration_sec
                    valid_member = (played_sec >= min_retreat_sec)
                end
                if valid_member then
                    table.insert(members, { uid = puid, evacuated = true })
                end
            end
        end
        if context.early_retreat_ts_map then
            context.early_retreat_ts_map[msg.roomid] = nil
        end
        if #members >= 2 then
            local addr_fm = moon.queryservice("friendmgr")
            if addr_fm and addr_fm ~= 0 then
                moon.send("lua", addr_fm, "Friendmgr.OnMatchFinished", {
                    is_pvpve = false,
                    game_mode = RoomDef.GetModeIdFromChapterId and RoomDef.GetModeIdFromChapterId(room.room_data.chapter or 0) or 0,
                    chapter = room.room_data.chapter or 0,
                    difficulty = room.room_data.difficulty or 0,
                    duration_sec = duration_sec,
                    squads = { { members = members } },
                })
            end
        end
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

    -- 将暂离状态玩家设置到定时退出列表(若NotifyPlayEnd让出期间房间已解散, 跳过idle与Redis重建防泄漏)
    if is_room_alive(msg.roomid, room) then
        local now = moon.time()
        for _, player in pairs(room.players) do
            if player.is_ready == 2 then
                moon.error("Roommgr.PlayEnd away_room roomid, uid", room.room_data.roomid, player.mem_info.uid)
                mark_member_away(room, player.mem_info.uid, now)
            else
                if player.mem_info.uid == room.room_data.master_id then
                    player.is_ready = 1
                else
                    player.is_ready = 0
                end
            end
            player.is_early_retreat = 0
        end

        if is_room_alive(msg.roomid, room) then
            reset_room_idle_all(room, now, false)
            if count_online_players(room) == 0 then
                local cur_idle = ensure_room_idle(msg.roomid, room, now)
                if cur_idle.all_offline_ts == 0 then
                    cur_idle.all_offline_ts = now
                end
                sync_room_redis(room, 0)
            else
                local cur_idle = ensure_room_idle(msg.roomid, room, now)
                cur_idle.all_offline_ts = 0
                sync_room_redis(room)
            end
        end
    end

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
        star_level = msg.role_info.star_level or 0,
    }

    local pending_cancels = {}
    if room.room_data.state == 0 and msg.uid == room.master_id then
        touch_master_active(room, moon.time(), true, pending_cancels)
    end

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
    moon.debug("Roommgr.MemberChangeRoleInfo roomid", msg.roomid, "uid", msg.uid,
        "role", msg.role_info.config_id, "star", msg.role_info.star_level or 0)
    context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", sync_msg)
    flush_cancel_warnings(room, pending_cancels)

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
    moon.debug("Roommgr.MemberChangeAccountExp roomid", msg.roomid, "uid", msg.uid)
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
    if not room or room.is_dissolved or #room.players == 0 then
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
        local pending_cancels = {}
        if room.room_data.state == 0 then
            -- 队长刷新词条属于积极备战操作，重置全员就绪与挂机计时并关闭倒计时提醒
            touch_master_active(room, moon.time(), true, pending_cancels)
        end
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
        flush_cancel_warnings(room, pending_cancels)
    end
end

function Roommgr.ModMaster(now_master_id, roomid, mod_master_id)
    local room = context.rooms[roomid]
    if not room or room.is_dissolved or #room.players == 0 then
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

    -- 修改房主(在任何让出前先捕获新房主数据, 避免让出后下标失效空指针)
    local new_master_player = room.players[now_master_seat_idx]
    local new_master_uid = new_master_player.mem_info.uid
    local new_master_tags = new_master_player.mode_monster_tags
    room.room_data.master_id = new_master_uid
    room.master_id = new_master_uid
    room.master_name = new_master_player.mem_info.nick_name
    new_master_player.is_ready = 1
    local pending_cancels = {}
    reset_room_idle_all(room, moon.time(), true, pending_cancels)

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

    if is_room_alive(roomid, room) then
        flush_cancel_warnings(room, pending_cancels)
    end

    -- 广播房间词条更新(让出后重新查找新房主实时座位号)
    if new_master_tags and is_room_alive(roomid, room) and room.master_id == new_master_uid then
        local fresh_seat_idx = nil
        local fresh_uids = {}
        for idx, player in pairs(room.players) do
            table.insert(fresh_uids, player.mem_info.uid)
            if player.mem_info.uid == new_master_uid then
                fresh_seat_idx = idx
            end
        end
        if fresh_seat_idx and #fresh_uids > 0 then
            local sync_msg = {
                roomid = room.room_data.roomid,
                sync_type = RoomDef.SyncType.PlayerChangeModeMonsterTags,
                sync_info = {
                    room_data = room.room_data,
                    players = {},
                }
            }
            table.insert(sync_msg.sync_info.players, {
                seat_idx = fresh_seat_idx,
                mem_info = {
                    uid = new_master_uid
                },
                mode_monster_tags = new_master_tags,
            })
            context.send_users(fresh_uids, {}, "Room.OnRoomInfoSync", sync_msg)
        end
    end

    if is_room_alive(roomid, room) then
        sync_room_redis(room)
    end

    return ErrorCode.None
end

function Roommgr.StartGameIsClose(is_close)
    Roommgr.start_is_close = is_close
end

function Roommgr.ChangeNeedUseTags(req)
    local room = context.rooms[req.roomid]
    -- 房间不存在
    if not room or room.is_dissolved or #room.players == 0 then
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

    local now = moon.time()
    local pending_cancels = {}
    touch_master_active(room, now, true, pending_cancels)
    refresh_all_ready_ts(room, now, pending_cancels)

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

    flush_cancel_warnings(room, pending_cancels)

    return {
        code = ErrorCode.None,
        error = "修改完成",
        use_tags = room.room_data.use_tags,
    }
end

function Roommgr.GMAddBanGameMode(game_mode_id)
    context.ban_game_modes[game_mode_id] = true
    return true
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
    return true
end

function Roommgr.GMGetBanGameModes()
    local list = {}
    for mode_id, banned in pairs(context.ban_game_modes or {}) do
        if banned then
            local num = tonumber(mode_id)
            table.insert(list, num or mode_id)
        end
    end
    table.sort(list, function(a, b) return tonumber(a) < tonumber(b) end)
    return list
end

-- PVPVE: 入队锁定大厅房间（未建房单排自动创建 1 人隐式私有房, state=2）
function Roommgr.PvpveLockRoomForMatch(req)
    if context.ban_game_modes and context.ban_game_modes[6] then
        return { code = ErrorCode.GameModeBan, error = "游戏模式被禁用" }
    end
    local uid = req.uid
    local roomid = req.roomid or 0
    if roomid == 0 then
        roomid = context.uid_roomid[uid] or 0
    end

    local room
    if roomid == 0 then
        -- 创建 1 人隐式私有房，避免单独维护散人路径
        room = RoomDef.newRoomWholeInfo()
        roomid = generate_roomid()
        room.room_data.roomid = roomid
        room.room_data.is_open = 0
        room.room_data.needcheck = 0
        room.room_data.needpwd = 0
        room.room_data.pwd = ""
        room.room_data.chapter = req.chapter or 5001
        room.room_data.difficulty = req.difficulty or 1
        room.room_data.state = 2 -- 匹配中锁装
        room.room_data.describe = ""
        room.master_id = uid
        room.room_data.master_id = uid
        room.room_data.master_name = (req.self_info and req.self_info.name) or ""
        table.insert(room.players, {
            mem_info = req.self_info or { uid = uid },
            is_ready = 1,
            cityid = 0,
            is_early_retreat = 0,
        })
        context.rooms[roomid] = room
        context.uid_roomid[uid] = roomid
        context.pvpve_implicit_rooms = context.pvpve_implicit_rooms or {}
        context.pvpve_implicit_rooms[roomid] = true
        context.pvpve_lock_ts = context.pvpve_lock_ts or {}
        context.pvpve_lock_ts[roomid] = moon.time()
        return { code = ErrorCode.None, roomid = roomid, member_uids = { uid }, is_implicit = true }
    end

    room = context.rooms[roomid]
    if not room or room.is_dissolved then
        return { code = ErrorCode.RoomNotFound, error = "房间不存在" }
    end
    if room.master_id ~= uid then
        return { code = ErrorCode.PvpveNotMaster, error = "仅房主可发起 PVPVE 匹配" }
    end
    if room.room_data.guild_id and room.room_data.guild_id > 0 then
        return { code = ErrorCode.RoomInvalidState, error = "宗门讨伐房间不可转入 PVPVE 匹配，请退出房间后重试" }
    end
    if room.room_data.state ~= 0 then
        return { code = ErrorCode.RoomInvalidState, error = "房间当前状态不可发起匹配" }
    end
    if #room.players > 3 then
        return { code = ErrorCode.PvpveSquadTooLarge, error = "诡域争锋小队人数不可超过 3 人" }
    end

    for _, p in ipairs(room.players) do
        if p.is_ready ~= 1 then
            return { code = ErrorCode.RoomNotAllReady, error = "存在未准备队员", error_uid = p.mem_info and p.mem_info.uid or 0 }
        end
    end

    room.room_data.chapter = req.chapter or 5001
    room.room_data.difficulty = req.difficulty or 1
    room.room_data.state = 2 -- 匹配中锁装
    context.pvpve_lock_ts = context.pvpve_lock_ts or {}
    context.pvpve_lock_ts[roomid] = moon.time()
    local member_uids = {}
    for _, p in ipairs(room.players) do
        p.is_early_retreat = 0
        local mu = (p.mem_info and p.mem_info.uid) or 0
        if mu > 0 then table.insert(member_uids, mu) end
    end
    sync_room_redis(room, 0)
    return { code = ErrorCode.None, roomid = roomid, member_uids = member_uids, is_implicit = false }
end

-- PVPVE: 取消匹配或小队全员撤离后立即释放房间回空闲态（隐式单人房直接解散并清理映射）
function Roommgr.PvpveReleaseRoom(req)
    local roomid = req.roomid or 0
    if context.pvpve_lock_ts then
        context.pvpve_lock_ts[roomid] = nil
    end
    local room = context.rooms[roomid]
    if not room or room.is_dissolved then
        if context.pvpve_implicit_rooms then
            context.pvpve_implicit_rooms[roomid] = nil
        end
        return { code = ErrorCode.None, was_implicit = false }
    end
    local was_implicit = (context.pvpve_implicit_rooms and context.pvpve_implicit_rooms[roomid] == true) or false
    if was_implicit then
        context.pvpve_implicit_rooms[roomid] = nil
        room.is_dissolved = true
        for _, p in ipairs(room.players) do
            local mu = (p.mem_info and p.mem_info.uid) or 0
            if mu > 0 and context.uid_roomid[mu] == roomid then
                context.uid_roomid[mu] = nil
            end
        end
        context.rooms[roomid] = nil
        return { code = ErrorCode.None, was_implicit = true }
    end
    if room.room_data.state == 2 or room.room_data.state == 1 then
        local now = moon.time()
        room.room_data.state = 0
        local notify_uids = {}
        local away_uids = {}
        local sync_players = {}
        for i, p in ipairs(room.players) do
            if p.is_ready == 2 then
                if p.mem_info and p.mem_info.uid and p.mem_info.uid > 0 then
                    table.insert(away_uids, p.mem_info.uid)
                end
            elseif p.mem_info and p.mem_info.uid == room.master_id then
                p.is_ready = 1
            else
                p.is_ready = 0
            end
            p.is_early_retreat = 0
            if p.mem_info and p.mem_info.uid and p.mem_info.uid > 0 then
                table.insert(notify_uids, p.mem_info.uid)
            end
            table.insert(sync_players, {
                seat_idx = i,
                is_ready = p.is_ready,
                mem_info = p.mem_info,
                cityid = p.cityid,
                is_early_retreat = p.is_early_retreat,
                mode_monster_tags = p.mode_monster_tags,
            })
        end
        if #notify_uids > 0 then
            context.send_users(notify_uids, {}, "Room.OnRoomInfoSync", {
                roomid = roomid,
                sync_type = RoomDef.SyncType.GameEnd,
                sync_info = {
                    room_data = room.room_data,
                    master_id = room.master_id,
                    master_name = room.master_name,
                    players = sync_players,
                },
            })
        end
        for _, auid in ipairs(away_uids) do
            if is_room_alive(roomid, room) then
                mark_member_away(room, auid, now)
            end
        end
        if not is_room_alive(roomid, room) then
            return { code = ErrorCode.None, was_implicit = false }
        end
        reset_room_idle_all(room, now, false)
        if count_online_players(room) == 0 then
            local cur_idle = ensure_room_idle(roomid, room, now)
            if cur_idle.all_offline_ts == 0 then
                cur_idle.all_offline_ts = now
            end
            sync_room_redis(room, 0)
        else
            local cur_idle = ensure_room_idle(roomid, room, now)
            cur_idle.all_offline_ts = 0
            sync_room_redis(room)
        end
    end
    return { code = ErrorCode.None, was_implicit = false }
end

function Roommgr.Start()
    -- 兼容未在 main_mgr.lua 注册 pvpvematchmgr 的环境：直接复用 roommgr 的现网 Agones/Fleet/Mgr 地址自动拉起
    if moon.queryservice("pvpvematchmgr") == 0 then
        local conf = context.conf or {}
        local addr = moon.new_service({
            unique = true,
            name = "pvpvematchmgr",
            file = "manager/service_pvpve_matchmgr.lua",
            threadid = conf.threadid or 7,
            websocket = false,
            match_startid = 100000001,
            allocate_url = conf.allocate_url,
            query_url = conf.query_url,
            fleet = conf.fleet,
            mgr_host_ip = conf.mgr_host_ip,
            mgr_host_port = conf.mgr_host_port,
        })
        assert(addr and addr > 0, "[Roommgr] auto-bootstrap pvpvematchmgr failed")
        assert(moon.call("lua", addr, "Init"))
        assert(moon.call("lua", addr, "Start"))
        moon.info("[Roommgr] auto-bootstrapped pvpvematchmgr addr=", addr, "fleet=", tostring(conf.fleet))
    end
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

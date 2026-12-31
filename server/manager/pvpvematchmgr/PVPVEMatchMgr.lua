-- PVPVE 匹配与对局托管核心服务（node 3999 / Mgr 服）
-- 依赖纯逻辑模块 common.logic.PvpveLogic，不物理合并 Roommgr 房间

local moon = require("moon")
local json = require("json")
local redisd = require("redisd")
local crypt = require("crypt")
local httpc = require("moon.http.client")
local clusterd = require("cluster")
local common = require("common")
local serverconf = require("serverconf")
local ErrorCode = common.ErrorCode
local protocol = common.protocol
local PvpveLogic = require("common.logic.PvpveLogic")
PvpveLogic.LoadFromGameCfg(common.GameCfg)

---@type pvpve_matchmgr_context
local context = ...

---@class PVPVEMatchMgr
local PVPVEMatchMgr = {}

local ESCROW_KEY_PREFIX = "pvpve:escrow:"
local MATCH_ID_SEQ_KEY = "pvpve:match_id_seq"
local DS_CONNECT_TIMEOUT_SEC = 110
local MAX_QUEUE_WAIT_SEC = (serverconf.TEST_MODE == true) and 120 or 300 -- 测试服 2 分钟快速撤队，正式服 5 分钟
local STAGGER_STEP_MS = 400
local MATCH_LOOP_MS = 2000
local COUNTDOWN_MS = 3000
local TICKET_COUNTER = 0
local MATCH_MAP_IDS = { 5501, 5502 }

local function next_ticket_id()
    TICKET_COUNTER = TICKET_COUNTER + 1
    return string.format("pv_%d_%d", moon.time(), TICKET_COUNTER)
end

local function redis_call(...)
    if not context.addr_db_redis or context.addr_db_redis == 0 then
        return nil
    end
    local ok, res, err = pcall(redisd.call, context.addr_db_redis, ...)
    if not ok or res == false then
        moon.error("[PVPVE] redis_call err:", res, err)
        return nil
    end
    return res
end

local function alloc_match_id()
    local min_id = (context.conf and tonumber(context.conf.match_startid)) or PvpveLogic.DS_ID_MIN
    if min_id < PvpveLogic.DS_ID_MIN then
        min_id = PvpveLogic.DS_ID_MIN
    end
    local seq = tonumber(redis_call("INCR", MATCH_ID_SEQ_KEY))
    if seq and seq > 0 then
        if seq < min_id then
            redis_call("SET", MATCH_ID_SEQ_KEY, tostring(min_id))
            seq = min_id
        end
        if seq >= PvpveLogic.DS_ID_MAX then
            moon.error(string.format("[PVPVE] match_id_seq exceeded DS_ID_MAX (%d), wrapping to %d", seq, min_id))
            redis_call("SET", MATCH_ID_SEQ_KEY, tostring(min_id))
            seq = min_id
        end
        context.match_nowid = seq + 1
        return math.floor(seq)
    end
    local id = context.match_nowid
    if not id or id < min_id or id >= PvpveLogic.DS_ID_MAX then
        id = min_id
    end
    context.match_nowid = id + 1
    moon.warn("[PVPVE] alloc_match_id Redis unavailable, fallback memory id=", id)
    return id
end

local function escrow_key(match_id)
    return ESCROW_KEY_PREFIX .. tostring(match_id)
end

local function save_escrow(match_id, escrow_data)
    local payload = json.encode(escrow_data)
    return redis_call("SET", escrow_key(match_id), payload, "EX", 86400)
end

local function delete_escrow(match_id)
    return redis_call("DEL", escrow_key(match_id))
end

local function send_user_cmd(uid, cmd, ...)
    if context.send_users then
        context.send_users({ uid }, {}, cmd, ...)
        return
    end
    local ok, online_map = pcall(moon.call, "lua", moon.queryservice("usermgr"), "Usermgr.getOnlineUsers", { uid })
    if ok and online_map and online_map[uid] then
        local info = online_map[uid]
        if info.nid and info.nid ~= 0 and info.addr_user and info.addr_user ~= 0 then
            clusterd.send(info.nid, info.addr_user, cmd, ...)
        end
    end
end

local function call_user_cmd(uid, cmd, ...)
    local ok, online_map = pcall(moon.call, "lua", moon.queryservice("usermgr"), "Usermgr.getOnlineUsers", { uid })
    if not ok or not online_map or not online_map[uid] then
        return nil, "offline"
    end
    local info = online_map[uid]
    if not info.nid or info.nid == 0 or not info.addr_user or info.addr_user == 0 then
        return nil, "offline"
    end
    local cok, res, err = pcall(clusterd.call, info.nid, info.addr_user, cmd, ...)
    if not cok then
        return nil, tostring(res)
    end
    return res, err
end

local function sync_ticket_state(tk, state, countdown_sec, match_id, squad_id, reason, queue_hint, exclude_uids)
    local wait_sec = math.max(0, moon.time() - (tk.enqueue_ts or moon.time()))
    for _, p in ipairs(tk.players or {}) do
        if not (exclude_uids and exclude_uids[p.uid]) then
            send_user_cmd(p.uid, "PvpveMatch.OnPvpveMatchStateSync", {
                state = state,
                pool_id = tk.pool_id or "",
                wait_sec = wait_sec,
                countdown_sec = countdown_sec or 0,
                match_id = match_id or 0,
                squad_id = squad_id or 0,
                reason = reason or "",
                queue_hint = queue_hint or "",
            })
        end
    end
end

local function release_lobby_room(lobby_roomid, reason, sync_call)
    if not lobby_roomid or lobby_roomid <= 0 then
        return
    end
    local addr_rm = moon.queryservice("roommgr")
    if addr_rm and addr_rm ~= 0 then
        local payload = {
            roomid = lobby_roomid,
            reason = reason or "pvpve_release",
        }
        if sync_call then
            pcall(moon.call, "lua", addr_rm, "Roommgr.PvpveReleaseRoom", payload)
        else
            moon.send("lua", addr_rm, "Roommgr.PvpveReleaseRoom", payload)
        end
    end
end

local function remove_ticket_from_pool_only(tk)
    local pool = context.pools[tk.pool_id]
    if pool then
        for idx, tid in ipairs(pool) do
            if tid == tk.id then
                table.remove(pool, idx)
                break
            end
        end
    end
end

local function clear_ticket_maps(tk)
    context.tickets[tk.id] = nil
    if tk.roomid and context.room_ticket[tk.roomid] == tk.id then
        context.room_ticket[tk.roomid] = nil
    end
    for _, p in ipairs(tk.players or {}) do
        if context.uid_ticket[p.uid] == tk.id then
            context.uid_ticket[p.uid] = nil
        end
    end
end

local function remove_ticket_from_pool(tk)
    remove_ticket_from_pool_only(tk)
    clear_ticket_maps(tk)
end

local function record_recent_encounters(squads)
    -- 每个逻辑小队整局只写入 1 条对手集合，确保 cap-3 环形缓冲记住完整 3 局
    for i = 1, #squads do
        local opp_uids = {}
        for j = 1, #squads do
            if i ~= j then
                for _, tk in ipairs(squads[j].tickets) do
                    for _, p in ipairs(tk.players) do
                        table.insert(opp_uids, p.uid)
                    end
                end
            end
        end
        for _, tk in ipairs(squads[i].tickets) do
            for _, p in ipairs(tk.players) do
                local hist = context.recent_encounters[p.uid]
                if not hist then
                    hist = {}
                    context.recent_encounters[p.uid] = hist
                end
                table.insert(hist, opp_uids)
                while #hist > 3 do
                    table.remove(hist, 1)
                end
            end
        end
    end
end

local function build_recent_set(uid)
    local set = {}
    local hist = context.recent_encounters[uid]
    if hist then
        for _, lst in ipairs(hist) do
            for _, opp_uid in ipairs(lst) do
                set[opp_uid] = true
            end
        end
    end
    return set
end

-- 退款辅助（在线直退，离线/失败走补发队列兜底日志）
local function refund_player_ticket(uid, match_id, fee, reason)
    if fee <= 0 then return true end
    local res, err = call_user_cmd(uid, "PvpveMatch.EscrowRefundTicket", match_id, fee, reason)
    if res and res.ok then
        return true
    end
    moon.error(string.format("[PVPVE][ESCROW_OFFLINE_REFUND] match=%d uid=%d fee=%d reason=%s err=%s",
        match_id, uid, fee, tostring(reason), tostring(err)))
    -- 写入离线退票队列供玩家下次登录自动领取
    local r_ok, r_res = pcall(redis_call, "RPUSH", string.format("pvpve:pending_refund:%d", uid), json.encode({
        match_id = match_id,
        fee = fee,
        reason = reason or "server_error",
        ts = moon.time(),
    }))
    if not r_ok or r_res == false or r_res == nil then
        moon.error(string.format("[PVPVE][ESCROW_RPUSH_FAIL] match=%d uid=%d fee=%d reason=%s",
            match_id, uid, fee, tostring(reason)))
        return false, false
    end
    return false, true
end

local function refund_all_escrow(match_id, reason)
    local m = context.active_matches[match_id]
    if not m or not m.escrow then
        return
    end
    if m.escrow.state == "REFUNDED" or m.refunding then
        return
    end
    m.refunding = true
    m.escrow.state = "REFUNDING"
    m.escrow.refund_reason = reason or "server_error"
    save_escrow(match_id, m.escrow)

    local all_resolved = true
    for uid_str, entry in pairs(m.escrow.entries or {}) do
        local uid = tonumber(uid_str) or 0
        if uid > 0 and entry.paid and not entry.refunded and not entry.settled then
            local refunded_now, queued_ok = refund_player_ticket(uid, match_id, entry.fee or 0, reason)
            if refunded_now or queued_ok then
                entry.refunded = true
                save_escrow(match_id, m.escrow)
            else
                all_resolved = false
            end
        end
    end
    m.escrow.state = all_resolved and "REFUNDED" or "REFUNDING"
    save_escrow(match_id, m.escrow)
    moon.warn(string.format("[PVPVE][ESCROW_REFUND_ALL] match=%d reason=%s all_resolved=%s", match_id, tostring(reason), tostring(all_resolved)))
end

local function release_match_resources(match_id, reason)
    local m = context.active_matches[match_id]
    if not m then
        return
    end
    for _, uid in ipairs(m.uids or {}) do
        if context.uid_match[uid] == match_id then
            context.uid_match[uid] = nil
        end
    end
    for rid, _ in pairs(m.lobby_rooms or {}) do
        if not m.released_rooms[rid] then
            m.released_rooms[rid] = true
            release_lobby_room(rid, reason)
        end
    end
    local can_delete_escrow = true
    if m.escrow and m.escrow.entries then
        for _, entry in pairs(m.escrow.entries) do
            if entry and entry.paid and not entry.refunded and not entry.settled then
                can_delete_escrow = false
                break
            end
        end
    end
    context.waitds_matches[match_id] = nil
    context.match_addr_dsnode[match_id] = nil
    local ended_m = context.active_matches[match_id]
    if ended_m and ended_m.uniqid_custody then
        context.ended_match_custody = context.ended_match_custody or {}
        context.ended_match_custody[match_id] = {
            custody = ended_m.uniqid_custody,
            expire_ts = moon.time() + 300,
        }
        -- 顺带清理过期坟场记录
        local now_ts = moon.time()
        for emid, entry in pairs(context.ended_match_custody) do
            if not entry or (entry.expire_ts or 0) <= now_ts then
                context.ended_match_custody[emid] = nil
            end
        end
    end
    context.active_matches[match_id] = nil
    if can_delete_escrow then
        delete_escrow(match_id)
    end
end

-- 启动阶段自动恢复未闭环的托管账本（防止 Mgr 崩溃吞票）
local function recover_unclosed_escrows()
    local keys = redis_call("KEYS", ESCROW_KEY_PREFIX .. "*")
    if type(keys) ~= "table" or #keys == 0 then
        return
    end
    for _, k in ipairs(keys) do
        local raw = redis_call("GET", k)
        local all_pushed = true
        if raw and raw ~= "" then
            local ok, esc = pcall(json.decode, raw)
            if ok and esc and esc.state ~= "SETTLED" and esc.state ~= "REFUNDED" then
                local mid = tonumber(esc.match_id) or 0
                for uid_str, entry in pairs(esc.entries or {}) do
                    local uid = tonumber(uid_str) or 0
                    if uid > 0 and entry.paid and not entry.refunded and not entry.settled then
                        local refunded_now, queued_ok = refund_player_ticket(uid, mid, entry.fee or 0, "mgr_crash_recovery")
                        if not refunded_now and not queued_ok then
                            all_pushed = false
                        end
                    end
                end
                moon.warn(string.format("[PVPVE][RECOVERY] refunded unclosed escrow key=%s state=%s all_pushed=%s",
                    k, tostring(esc.state), tostring(all_pushed)))
            end
        end
        if all_pushed then
            redis_call("DEL", k)
        end
    end
end

local function pick_weighted_id(weight_map, fallback_id)
    if type(weight_map) ~= "table" then
        return fallback_id
    end
    local total = 0
    local items = {}
    for k, w in pairs(weight_map) do
        local id_num = tonumber(k) or 0
        local wt = tonumber(w) or 0
        if id_num > 0 and wt > 0 then
            total = total + wt
            table.insert(items, { id = id_num, w = wt })
        end
    end
    if total <= 0 or #items == 0 then
        return fallback_id
    end
    local r = math.random(1, total)
    local acc = 0
    for _, it in ipairs(items) do
        acc = acc + it.w
        if r <= acc then
            return it.id
        end
    end
    return items[1].id
end

local function roll_map_and_boss(difficulty)
    local ok, game_chapter_tbl = pcall(require, "static.table.GameChapter")
    if ok and type(game_chapter_tbl) == "table" then
        for _, row in pairs(game_chapter_tbl) do
            if row.chapterid == PvpveLogic.CHAPTER_ID and row.difficulty == difficulty then
                local map_id = pick_weighted_id(row.mapid, MATCH_MAP_IDS[math.random(1, #MATCH_MAP_IDS)])
                local boss_id = pick_weighted_id(row.bossid, 2001)
                return map_id, boss_id
            end
        end
    end
    return MATCH_MAP_IDS[math.random(1, #MATCH_MAP_IDS)], 2001
end

local function build_ds_create_data(match)
    local ds_data = {
        ds_id = match.match_id,
        chapter = PvpveLogic.CHAPTER_ID,
        difficulty = match.difficulty,
        map_id = match.map_id,
        boss_id = match.boss_id or 2001,
        server_ip = context.conf.mgr_host_ip or "127.0.0.1",
        server_port = context.conf.mgr_host_port or 11288,
        uids = match.uids,
        mode_monster_tags = {},
        energy_paid_full = {},
        uid_squad_id = match.uid_squad_id,
        mode_rule_id = match.pool_id,
        safebox_max_weight_map = match.safebox_max_weight_map,
        uid_solo_flag = match.uid_solo_flag,
    }
    return ds_data
end

local function dispatch_enter_ds_staggered(match, ds_address, ds_ip)
    -- 按最多 6 支逻辑小队 0 / 400 / 800 / 1200 / 1600 / 2000ms 错峰下发，避免同毫秒拥塞
    for squad_idx, sq in ipairs(match.squads) do
        local delay_ms = (squad_idx - 1) * STAGGER_STEP_MS
        local sq_uids = {}
        for _, tk in ipairs(sq.tickets) do
            for _, p in ipairs(tk.players) do
                table.insert(sq_uids, p.uid)
            end
        end
        moon.async(function()
            if delay_ms > 0 then
                moon.sleep(delay_ms)
            end
            if not context.active_matches[match.match_id] then
                return
            end
            for _, uid in ipairs(sq_uids) do
                send_user_cmd(uid, "PvpveMatch.OnPvpveEnterDs", {
                    roomid = match.match_id,
                    ds_address = ds_address,
                    ds_ip = ds_ip,
                    chapter = PvpveLogic.CHAPTER_ID,
                    difficulty = match.difficulty,
                }, match.match_id, squad_idx)
            end
        end)
    end
end

local function allocate_cb(rsp_data)
    if not rsp_data or rsp_data.error ~= "success" or not rsp_data.allocationresponse then
        return false
    end
    local ar = rsp_data.allocationresponse
    if not ar.address or not ar.gameServerName or not ar.nodeName then
        return false
    end
    return true, { ds_ip = ar.address, region = ar.gameServerName, serverssion = ar.nodeName }
end

local function query_cb(rsp_data)
    if not rsp_data or not rsp_data.gameservers or #rsp_data.gameservers ~= 1 then
        return false
    end
    local gs = rsp_data.gameservers[1]
    if not gs.labels or gs.labels["agones.dev/sdk-loadmap"] ~= "true" or not gs.labels["agones.dev/sdk-clb_address"] then
        return false
    end
    return true, gs.labels["agones.dev/sdk-clb_address"]
end

local function ready_waitds_match(mid, ds_address, ds_ip)
    context.waitds_matches[mid] = nil
    local m = context.active_matches[mid]
    if m and not m.ending then
        m.ds_address = ds_address
        m.ds_ip = ds_ip
        m.ds_dispatch_ts = moon.time()
        m.escrow.state = "MATCH_RUNNING"
        save_escrow(mid, m.escrow)
        moon.info(string.format("[PVPVE][DS_READY] match=%d pool=%s ds_address=%s ds_ip=%s uids=%d",
            mid, tostring(m.pool_id), tostring(ds_address), tostring(ds_ip), #(m.uids or {})))
        for squad_idx, sq in ipairs(m.squads or {}) do
            for _, tk in ipairs(sq.tickets or {}) do
                sync_ticket_state(tk, 4, 0, mid, squad_idx, "", "正在进入诡域...")
            end
        end
        dispatch_enter_ds_staggered(m, ds_address, ds_ip)
    end
end

local function fail_waitds_match(mid, reason)
    local m = context.active_matches[mid]
    if m and not m.ending then
        if (reason == "DS_NEVER_CONNECTED" or reason == "DS_CONNECT_TIMEOUT") and m.ds_connected then
            return
        end
        m.ending = true
        moon.error(string.format("[PVPVE][DS_FAIL] match=%d pool=%s reason=%s uids=%d",
            mid, tostring(m.pool_id), tostring(reason), #(m.uids or {})))
        local ds_addr = context.match_addr_dsnode and context.match_addr_dsnode[mid]
        if ds_addr then
            pcall(clusterd.send, ds_addr.nid, ds_addr.addr_dsnode, "DsNode.Exit", { silent = true })
        end
        refund_all_escrow(mid, reason)
        for _, uid in ipairs(m.uids or {}) do
            send_user_cmd(uid, "User.OutPlay", { roomid = mid })
        end
        for _, tk in ipairs(m.all_tickets or {}) do
            sync_ticket_state(tk, 5, 0, mid, 0, reason, "服务器分配异常，门票已自动退回")
        end
        release_match_resources(mid, reason)
    end
end

local function check_waitds_matches()
    local now = moon.time()
    local to_fail = {}

    -- Snapshot keys before spawning async httpc polls to avoid mutation during pairs()
    local mids = {}
    for mid, _ in pairs(context.waitds_matches) do
        table.insert(mids, mid)
    end
    for _, mid in ipairs(mids) do
        local v = context.waitds_matches[mid]
        if not v then
            goto continue_waitds
        end
        if (now - v.start_ts) >= DS_CONNECT_TIMEOUT_SEC then
            table.insert(to_fail, { mid = mid, reason = "DS_CONNECT_TIMEOUT" })
        elseif not v.polling and (now - v.last_poll_ts) >= 5 then
            v.last_poll_ts = now
            v.polling = true
            local poll_status = v.status
            local alloc_url = context.conf.allocate_url
            local query_url = context.conf.query_url
            local alloc_data = v.allocate_data
            local poll_region = v.region
            moon.async(function()
                local ok_poll, err_poll = xpcall(function()
                    if poll_status == 0 then
                        if not alloc_url or alloc_url == "" then
                            moon.error("[PVPVE] allocate_url missing in service conf!")
                            v.failcnt = v.failcnt + 1
                        else
                            local resp = httpc.post(alloc_url, alloc_data)
                            if context.waitds_matches[mid] ~= v then
                                return
                            end
                            local ok, rsp_data = pcall(json.decode, (resp and resp.body) or "")
                            if ok then
                                local aok, ret = allocate_cb(rsp_data)
                                if aok and ret then
                                    v.ds_ip = ret.ds_ip
                                    v.region = ret.region
                                    v.status = 1
                                    v.failcnt = 0
                                else
                                    v.failcnt = v.failcnt + 1
                                    moon.error(string.format("[PVPVE][AGONES_ALLOC] match=%d status=0 failcnt=%d http_status=%s body=%s",
                                        mid, v.failcnt, tostring(resp and resp.status_code), tostring(resp and resp.body):sub(1, 240)))
                                end
                            else
                                v.failcnt = v.failcnt + 1
                                moon.error(string.format("[PVPVE][AGONES_ALLOC_JSON] match=%d status=0 failcnt=%d http_status=%s body=%s",
                                    mid, v.failcnt, tostring(resp and resp.status_code), tostring(resp and resp.body):sub(1, 240)))
                            end
                        end
                    elseif poll_status == 1 then
                        if not query_url or query_url == "" then
                            moon.error("[PVPVE] query_url missing in service conf!")
                            v.failcnt = v.failcnt + 1
                        else
                            local get_url = tostring(query_url) .. "?name=" .. tostring(poll_region)
                            local resp = httpc.get(get_url)
                            if context.waitds_matches[mid] ~= v then
                                return
                            end
                            local ok, rsp_data = pcall(json.decode, (resp and resp.body) or "")
                            if ok then
                                local qok, ds_addr = query_cb(rsp_data)
                                if qok and ds_addr then
                                    v.ds_address = ds_addr
                                    v.status = 2
                                    ready_waitds_match(mid, ds_addr, v.ds_ip)
                                    return
                                else
                                    v.failcnt = v.failcnt + 1
                                    moon.error(string.format("[PVPVE][AGONES_QUERY] match=%d region=%s failcnt=%d http_status=%s body=%s",
                                        mid, tostring(poll_region), v.failcnt, tostring(resp and resp.status_code), tostring(resp and resp.body):sub(1, 240)))
                                end
                            else
                                v.failcnt = v.failcnt + 1
                                moon.error(string.format("[PVPVE][AGONES_QUERY_JSON] match=%d region=%s failcnt=%d http_status=%s body=%s",
                                    mid, tostring(poll_region), v.failcnt, tostring(resp and resp.status_code), tostring(resp and resp.body):sub(1, 240)))
                            end
                        end
                    end
                    if context.waitds_matches[mid] == v then
                        local max_fail = (v.status == 0) and 5 or 22
                        if v.failcnt >= max_fail then
                            fail_waitds_match(mid, "AGONES_ALLOC_FAIL")
                        end
                    end
                end, debug.traceback)
                v.polling = false
                if not ok_poll then
                    moon.error(string.format("[PVPVE][AGONES_POLL_ERR] match=%d err=%s", mid, tostring(err_poll)))
                end
            end)
        end
        ::continue_waitds::
    end

    -- Sweep active_matches where DS was allocated but never called ConnectMatchDS, or hung past 3600s
    local to_timeout_force = {}
    for mid, m in pairs(context.active_matches) do
        if not m.ending then
            if not context.waitds_matches[mid] and not m.ds_connected and (now - (m.ds_dispatch_ts or m.start_ts or now)) >= 180 then
                table.insert(to_fail, { mid = mid, reason = "DS_NEVER_CONNECTED" })
            elseif m.ds_connected and (now - (m.start_ts or now)) >= 3600 then
                table.insert(to_timeout_force, mid)
            end
        end
    end

    for _, mid in ipairs(to_timeout_force) do
        local m = context.active_matches[mid]
        if m and not m.ending then
            m.ending = true
            moon.error(string.format("[PVPVE][TIMEOUT_FORCE] match=%d exceeded 3600s -> forcing cleanup", mid))
            local ds_addr = context.match_addr_dsnode and context.match_addr_dsnode[mid]
            if ds_addr then
                pcall(clusterd.send, ds_addr.nid, ds_addr.addr_dsnode, "DsNode.Exit", { silent = true })
            end
            refund_all_escrow(mid, "MAX_DURATION_TIMEOUT")
            for _, uid in ipairs(m.uids or {}) do
                if not (m.exited_uids and m.exited_uids[uid]) then
                    send_user_cmd(uid, "User.OutPlay", { roomid = mid })
                end
            end
            for _, tk in ipairs(m.all_tickets or {}) do
                sync_ticket_state(tk, 5, 0, mid, 0, "MAX_DURATION_TIMEOUT", "战场超时异常结束，门票已自动退回", m.exited_uids)
            end
            release_match_resources(mid, "max_duration_timeout")
        end
    end

    for _, f in ipairs(to_fail) do
        fail_waitds_match(f.mid, f.reason)
    end
end

-- 成局 3 秒不可取消倒计时 -> 原子预扣门票 -> 分配 DS -> 错峰入图（E3 已拍板）
local function launch_match_countdown_3s(pool_id, squads, audit_hits)
    local all_tickets = {}
    for _, sq in ipairs(squads) do
        for _, tk in ipairs(sq.tickets) do
            tk.locked = true
            tk.state = "COUNTDOWN_3S"
            -- Keep locked ticket inside tickets/uid_ticket/room_ticket until uid_match is written or rolled back!
            remove_ticket_from_pool_only(tk)
            table.insert(all_tickets, tk)
        end
    end

    -- 并发限流计数（含正在 3 秒倒计时的预备对局）
    local now = moon.time()
    table.insert(context.launch_ts_window, now)
    context.pending_match_cnt = (context.pending_match_cnt or 0) + 1

    moon.async(function()
        local preview_mid = 0
        local escrow = nil
        local match_registered = false
        local pending_decremented = false
        local function dec_pending()
            if not pending_decremented then
                pending_decremented = true
                if (context.pending_match_cnt or 0) > 0 then
                    context.pending_match_cnt = context.pending_match_cnt - 1
                end
            end
        end

        local ok_launch, err_launch = xpcall(function()
            preview_mid = alloc_match_id()
            local formed_uid_cnt = 0
            for _, sq in ipairs(squads) do
                for _, tk in ipairs(sq.tickets) do
                    formed_uid_cnt = formed_uid_cnt + #(tk.players or {})
                end
            end
            moon.info(string.format("[PVPVE][MATCH_FORMED] match=%d pool=%s squads=%d tickets=%d players=%d audit_hits=%d",
                preview_mid, tostring(pool_id), #squads, #all_tickets, formed_uid_cnt, (audit_hits and #audit_hits) or 0))
            for squad_idx, sq in ipairs(squads) do
                for _, tk in ipairs(sq.tickets) do
                    sync_ticket_state(tk, 2, 3, preview_mid, squad_idx, "", "")
                end
            end

            if audit_hits and #audit_hits > 0 then
                moon.warn(string.format("[AntiCheat][PVPVE_COLLISION] match=%d pool=%s hits=%s",
                    preview_mid, pool_id, json.encode(audit_hits)))
            end

            moon.sleep(COUNTDOWN_MS)

            local rule_cfg = PvpveLogic.RULE_CFG[pool_id]
            local fee = (rule_cfg and rule_cfg.entry_fee) or 0
            escrow = {
                match_id = preview_mid,
                pool_id = pool_id,
                state = "ESCROW_LOCKING",
                create_ts = moon.time(),
                entries = {},
            }
            -- Persist escrow BEFORE deducting coins so Mgr crash mid-deduct can always recover!
            save_escrow(preview_mid, escrow)

            -- 按大厅小队原子扣票；若某队掉线/余额不足，仅踢出异常队并退回已扣者，其余健康队秒回队头！
            local failed_tickets = {}
            local healthy_tickets = {}
            for _, tk in ipairs(all_tickets) do
                local tk_ok = true
                local tk_paid_uids = {}
                for _, p in ipairs(tk.players) do
                    local res, err = call_user_cmd(p.uid, "PvpveMatch.EscrowDeductTicket", preview_mid, fee)
                    if res and res.ok then
                        table.insert(tk_paid_uids, p.uid)
                        escrow.entries[tostring(p.uid)] = { fee = fee, paid = true, refunded = false, settled = false }
                        save_escrow(preview_mid, escrow)
                    else
                        tk_ok = false
                        moon.warn(string.format("[PVPVE] ticket deduct fail match=%d uid=%d err=%s",
                            preview_mid, p.uid, tostring(err or (res and res.error))))
                        break
                    end
                end
                if tk_ok then
                    table.insert(healthy_tickets, tk)
                else
                    for _, puid in ipairs(tk_paid_uids) do
                        local refunded_now, queued_ok = refund_player_ticket(puid, preview_mid, fee, "squad_deduct_rollback")
                        if refunded_now or queued_ok then
                            escrow.entries[tostring(puid)] = nil
                            save_escrow(preview_mid, escrow)
                        end
                    end
                    table.insert(failed_tickets, tk)
                end
            end

            if #failed_tickets > 0 then
                local requeue_ok_tickets = {}
                local all_rollback_resolved = true
                for _, tk in ipairs(healthy_tickets) do
                    local tk_online_ok = true
                    for _, p in ipairs(tk.players) do
                        local refunded_ok, queued_ok = refund_player_ticket(p.uid, preview_mid, fee, "other_squad_failed")
                        if not refunded_ok then
                            tk_online_ok = false
                        end
                        if escrow.entries[tostring(p.uid)] then
                            if refunded_ok or queued_ok then
                                escrow.entries[tostring(p.uid)].refunded = true
                                save_escrow(preview_mid, escrow)
                            else
                                all_rollback_resolved = false
                            end
                        end
                    end
                    if tk_online_ok then
                        table.insert(requeue_ok_tickets, tk)
                    else
                        table.insert(failed_tickets, tk)
                    end
                end
                for _, entry in pairs(escrow.entries or {}) do
                    if entry and entry.paid and not entry.refunded and not entry.settled then
                        all_rollback_resolved = false
                        break
                    end
                end
                for _, tk in ipairs(requeue_ok_tickets) do
                    tk.locked = false
                    tk.state = "QUEUING"
                    context.tickets[tk.id] = tk
                    if tk.roomid and tk.roomid > 0 then context.room_ticket[tk.roomid] = tk.id end
                    for _, p in ipairs(tk.players) do context.uid_ticket[p.uid] = tk.id end
                    table.insert(context.pools[pool_id], 1, tk.id)
                    sync_ticket_state(tk, 1, 0, 0, 0, "requeue_priority", "有小队异常已优先回到队头")
                end
                escrow.state = all_rollback_resolved and "REFUNDED" or "REFUNDING"
                escrow.refund_reason = "deduct_partial_fail"
                save_escrow(preview_mid, escrow)
                if all_rollback_resolved then
                    delete_escrow(preview_mid)
                end
                for _, tk in ipairs(failed_tickets) do
                    clear_ticket_maps(tk)
                    release_lobby_room(tk.roomid, "ticket_deduct_failed")
                    sync_ticket_state(tk, 5, 0, 0, 0, "ticket_deduct_failed", "门票扣除失败或队员掉线")
                end
                dec_pending()
                return
            end

            escrow.state = "ESCROW_LOCKED"
            save_escrow(preview_mid, escrow)

            local uids = {}
            local uid_squad_id = {}
            local uid_solo_flag = {}
            local safebox_max_weight_map = {}
            local lobby_rooms = {}
            for squad_idx, sq in ipairs(squads) do
                for _, tk in ipairs(sq.tickets) do
                    if tk.roomid and tk.roomid > 0 then
                        lobby_rooms[tk.roomid] = {}
                    end
                    for _, p in ipairs(tk.players) do
                        table.insert(uids, p.uid)
                        uid_squad_id[p.uid] = squad_idx
                        uid_solo_flag[p.uid] = sq.is_solo_entry and 1 or 0
                        safebox_max_weight_map[p.uid] = p.safebox_max_weight or 100000
                        context.uid_match[p.uid] = preview_mid
                        if tk.roomid and tk.roomid > 0 then
                            table.insert(lobby_rooms[tk.roomid], p.uid)
                        end
                    end
                    clear_ticket_maps(tk)
                end
            end

            local rolled_map_id, rolled_boss_id = roll_map_and_boss(rule_cfg.difficulty)
            local match = {
                match_id = preview_mid,
                pool_id = pool_id,
                difficulty = rule_cfg.difficulty,
                map_id = rolled_map_id,
                boss_id = rolled_boss_id,
                squads = squads,
                all_tickets = all_tickets,
                uids = uids,
                uid_squad_id = uid_squad_id,
                uid_solo_flag = uid_solo_flag,
                safebox_max_weight_map = safebox_max_weight_map,
                lobby_rooms = lobby_rooms,
                exited_uids = {},
                evacuated_uids = {},
                released_rooms = {},
                uniqid_custody = {},
                escrow = escrow,
                start_ts = moon.time(),
            }
            context.active_matches[preview_mid] = match
            match_registered = true
            dec_pending()
            record_recent_encounters(squads)

            for squad_idx, sq in ipairs(squads) do
                for _, tk in ipairs(sq.tickets) do
                    sync_ticket_state(tk, 3, 0, preview_mid, squad_idx, "", "正在分配服务器...")
                end
            end

            if serverconf.MOCK_LOCAL_DS == true then
                local test_port = math.random(12000, 19999)
                match.ds_address = "127.0.0.1-" .. tostring(test_port)
                match.ds_ip = "127.0.0.1"
                match.escrow.state = "MATCH_RUNNING"
                save_escrow(preview_mid, match.escrow)
                for squad_idx, sq in ipairs(squads) do
                    for _, tk in ipairs(sq.tickets) do
                        sync_ticket_state(tk, 4, 0, preview_mid, squad_idx, "", "正在进入诡域...")
                    end
                end
                dispatch_enter_ds_staggered(match, match.ds_address, match.ds_ip)
                return
            end

            local ds_data = build_ds_create_data(match)
            local _, pbdata = protocol.encodewithname("PBDsCreateData", ds_data)
            local room_str = crypt.base64encode(pbdata)
            local alloc_fleet = context.conf.pvpve_fleet or context.conf.fleet or "nos3-fleet-pvpve"
            moon.info(string.format("[PVPVE][ALLOC_START] match=%d pool=%s map=%d boss=%d fleet=%s uids=%s",
                preview_mid, tostring(pool_id), tonumber(rolled_map_id) or 0, tonumber(rolled_boss_id) or 0,
                tostring(alloc_fleet), table.concat(uids, ",")))
            local alloc_body = json.encode({
                fleet = alloc_fleet,
                room = room_str,
            })
            context.waitds_matches[preview_mid] = {
                status = 0,
                failcnt = 0,
                start_ts = moon.time(),
                last_poll_ts = 0,
                allocate_data = alloc_body,
            }
        end, debug.traceback)

        if not ok_launch then
            moon.error(string.format("[PVPVE] launch_match_countdown_3s failed match=%d pool=%s err=%s",
                preview_mid, tostring(pool_id), tostring(err_launch)))
            dec_pending()
            if not match_registered then
                if escrow and escrow.entries then
                    local all_refunded = true
                    for uid_str, entry in pairs(escrow.entries) do
                        if entry and entry.paid and not entry.refunded and not entry.settled then
                            local r_ok, q_ok = refund_player_ticket(tonumber(uid_str) or 0, preview_mid, entry.fee or 0, "launch_exception")
                            if r_ok or q_ok then
                                entry.refunded = true
                            else
                                all_refunded = false
                            end
                        end
                    end
                    escrow.state = all_refunded and "REFUNDED" or "REFUNDING"
                    escrow.refund_reason = "launch_exception"
                    pcall(save_escrow, preview_mid, escrow)
                    if all_refunded and preview_mid > 0 then
                        pcall(delete_escrow, preview_mid)
                    end
                end
                for _, tk in ipairs(all_tickets) do
                    clear_ticket_maps(tk)
                    pcall(release_lobby_room, tk.roomid, "launch_exception")
                    pcall(sync_ticket_state, tk, 5, 0, 0, 0, "launch_exception", "匹配启动异常，已退票并解锁")
                end
            end
        end
    end)
end

local function drain_grace_expired_pools(reason, msg)
    local drain_reason = reason or "open_window_closed"
    local drain_msg = msg or "今日开放时段已结束，未扣票"
    for pool_id, list in pairs(context.pools) do
        local copy = {}
        for _, tid in ipairs(list) do table.insert(copy, tid) end
        for _, tid in ipairs(copy) do
            local tk = context.tickets[tid]
            if tk and not tk.locked then
                remove_ticket_from_pool(tk)
                release_lobby_room(tk.roomid, drain_reason)
                sync_ticket_state(tk, 0, 0, 0, 0, drain_reason, drain_msg)
            end
        end
    end
end

function PVPVEMatchMgr.TryFormMatches(now_ts)
    local now = now_ts or moon.time()
    -- 清理 60s 限流窗口
    local cutoff = now - 60
    while #context.launch_ts_window > 0 and context.launch_ts_window[1] < cutoff do
        table.remove(context.launch_ts_window, 1)
    end

    if not context.runtime_cfg.pvpve_enabled then
        drain_grace_expired_pools("pvpve_disabled", "诡域争锋玩法维护中，已取消匹配（未扣票）")
        return
    end

    local _, _, allow_grace = PvpveLogic.IsInOpenWindow(now, serverconf.TEST_MODE == true)
    if not allow_grace then
        drain_grace_expired_pools()
        return
    end

    for pool_id, tid_list in pairs(context.pools) do
        local tickets = {}
        for _, tid in ipairs(tid_list) do
            local tk = context.tickets[tid]
            if tk and not tk.locked then
                -- 注入近 3 局相遇集合
                for _, p in ipairs(tk.players) do
                    p.recent_set = build_recent_set(p.uid)
                end
                table.insert(tickets, tk)
            end
        end
        table.sort(tickets, function(a, b) return (a.enqueue_ts or 0) < (b.enqueue_ts or 0) end)

        local used = {}
        local formed_in_pool = false
        for _, anchor in ipairs(tickets) do
            if not used[anchor.id] and context.tickets[anchor.id] and not anchor.locked then
                -- 熔断：并发上限 / 每分钟发车限流（含正在倒计时/等待分配的对局）
                local active_cnt = table.size(context.active_matches) + (context.pending_match_cnt or 0)
                if active_cnt >= context.runtime_cfg.pvpve_max_concurrent_matches then
                    break
                end
                if #context.launch_ts_window >= context.runtime_cfg.pvpve_match_rate_limit then
                    break
                end

                local raw_last_enq = context.pool_last_enqueue_ts and context.pool_last_enqueue_ts[pool_id] or 0
                local last_enq_ts = (raw_last_enq > 0) and raw_last_enq or nil
                local squads, _, audit_hits = PvpveLogic.TryFormOneMatch(tickets, used, anchor, now, pool_id, context.runtime_cfg, last_enq_ts)
                if squads then
                    formed_in_pool = true
                    for _, sq in ipairs(squads) do
                        for _, tk in ipairs(sq.tickets) do
                            used[tk.id] = true
                        end
                    end
                    launch_match_countdown_3s(pool_id, squads, audit_hits)
                elseif (now - (anchor.enqueue_ts or now)) >= MAX_QUEUE_WAIT_SEC then
                    -- 超过最长匹配等待时间仍不足 2 队成局，自动超时撤队并解锁房间（未扣票）
                    used[anchor.id] = true
                    local timeout_tk = anchor
                    remove_ticket_from_pool(timeout_tk)
                    release_lobby_room(timeout_tk.roomid, "match_timeout")
                    local timeout_min = math.max(1, math.floor(MAX_QUEUE_WAIT_SEC / 60))
                    moon.async(function()
                        sync_ticket_state(timeout_tk, 0, 0, 0, 0, "match_timeout",
                            string.format("匹配超时（已满%d分钟），未扣票，请重新匹配", timeout_min))
                    end)
                end
            end
        end
        if #tickets > 0 and not formed_in_pool then
            context._queue_diag_ts = context._queue_diag_ts or {}
            local last_diag = context._queue_diag_ts[pool_id] or 0
            if (now - last_diag) >= 10 then
                context._queue_diag_ts[pool_id] = now
                local total_p = 0
                local oldest_wait = 0
                for _, t in ipairs(tickets) do
                    total_p = total_p + (t.size or #(t.players or {}))
                    local w = math.max(0, now - (t.enqueue_ts or now))
                    if w > oldest_wait then oldest_wait = w end
                end
                local min_teams = tonumber(context.runtime_cfg and context.runtime_cfg.pvpve_min_teams) or PvpveLogic.MATCH_MIN_TEAMS or 2
                local idle_start = tonumber(context.runtime_cfg and context.runtime_cfg.pvpve_idle_start_sec) or PvpveLogic.IDLE_START_SEC or 60
                local fast_wait = tonumber(context.runtime_cfg and context.runtime_cfg.pvpve_fast_start_wait_sec) or PvpveLogic.FAST_START_WAIT_SEC or 90
                local last_enq = (context.pool_last_enqueue_ts and context.pool_last_enqueue_ts[pool_id]) or 0
                local idle_sec = (last_enq > 0) and math.max(0, now - last_enq) or oldest_wait
                moon.info(string.format("[PVPVE][QUEUE_DIAG] pool=%s tickets=%d players=%d oldest_wait=%ds idle_sec=%ds idle_start_sec=%d min_teams=%d fast_start_wait_sec=%d",
                    tostring(pool_id), #tickets, total_p, oldest_wait, idle_sec, idle_start, min_teams, fast_wait))
            end
        end
    end
end

-- ==================== 对外 RPC 接口 ====================

function PVPVEMatchMgr.EnqueueTicket(req)
    if not context.runtime_cfg.pvpve_enabled then
        return { code = ErrorCode.PvpveClosed, error = "PVPVE 玩法暂未开放" }
    end
    local now = moon.time()
    local _, allow_enqueue = PvpveLogic.IsInOpenWindow(now, serverconf.TEST_MODE == true)
    if not allow_enqueue then
        return { code = ErrorCode.PvpveNotInOpenWindow, error = "不在开放匹配时段（" .. PvpveLogic.FormatOpenWindowText() .. "）" }
    end
    if (table.size(context.active_matches) + (context.pending_match_cnt or 0)) >= context.runtime_cfg.pvpve_max_concurrent_matches then
        return { code = ErrorCode.PvpveConcurrencyLimit, error = "当前并发对局已达上限" }
    end

    local pool_id = req.pool_id
    if not PvpveLogic.RULE_CFG[pool_id] or not context.pools[pool_id] then
        return { code = ErrorCode.ParamInvalid, error = "无效场次" }
    end
    local players = req.players or {}
    if #players == 0 or #players > 3 then
        return { code = ErrorCode.PvpveSquadTooLarge, error = "PVPVE 小队人数须为 1~3 人" }
    end

    -- 防重入检查
    for _, p in ipairs(players) do
        if context.uid_ticket[p.uid] or context.uid_match[p.uid] then
            return { code = ErrorCode.PvpveAlreadyInQueue, error = "队伍中有成员已在匹配或对局中" }
        end
    end

    local scores = {}
    local max_gear = 0
    local all_newbie = (pool_id == "5001_1")
    for _, p in ipairs(players) do
        table.insert(scores, p.grade_score or 0)
        if (p.gear_value or 0) > max_gear then
            max_gear = p.gear_value or 0
        end
        -- 统一段位后新手软池仅按 PVPVE 局数 <5 判定（避免 PVE 高段位首次进 PVPVE 跳过新手保护）
        local newbie_cap = (PvpveLogic.RULE_CFG["5001_1"] and PvpveLogic.RULE_CFG["5001_1"].newbie_max_matches) or 5
        if (p.matches_played or 0) >= newbie_cap then
            all_newbie = false
        end
    end

    local tk = {
        id = next_ticket_id(),
        pool_id = pool_id,
        roomid = req.roomid or 0,
        master_uid = req.master_uid or players[1].uid,
        players = players,
        size = #players,
        allow_fill = (req.allow_fill == 1),
        kind = PvpveLogic.ClassifyTicketKind(#players, req.allow_fill == 1),
        mmr = PvpveLogic.CalcSquadMMR(scores),
        gear = max_gear,
        is_newbie_pool = all_newbie,
        enqueue_ts = now,
        locked = false,
        state = "QUEUING",
    }

    context.tickets[tk.id] = tk
    if tk.roomid > 0 then context.room_ticket[tk.roomid] = tk.id end
    for _, p in ipairs(players) do
        context.uid_ticket[p.uid] = tk.id
    end
    table.insert(context.pools[pool_id], tk.id)
    context.pool_last_enqueue_ts = context.pool_last_enqueue_ts or {}
    context.pool_last_enqueue_ts[pool_id] = now
    local enq_uids = {}
    for _, p in ipairs(players) do table.insert(enq_uids, tostring(p.uid)) end
    moon.info(string.format("[PVPVE][ENQUEUE] ticket=%s pool=%s room=%d size=%d allow_fill=%s kind=%s uids=%s",
        tostring(tk.id), tostring(pool_id), tonumber(tk.roomid) or 0, tk.size, tostring(tk.allow_fill), tostring(tk.kind), table.concat(enq_uids, ",")))
    -- Async push so EnqueueTicket never yields while holding an active pooled ticket
    moon.async(function()
        sync_ticket_state(tk, 1, 0, 0, 0, "", "")
    end)

    return {
        code = ErrorCode.None,
        error = "",
        ticket_id = tk.id,
        pool_id = pool_id,
        is_newbie_pool = all_newbie and 1 or 0,
    }
end

function PVPVEMatchMgr.CancelTicket(req)
    local uid = req.uid or 0
    if uid <= 0 then
        return { code = ErrorCode.PvpveNotInQueue, error = "不在匹配队列中" }
    end
    if context.uid_match[uid] and context.active_matches[context.uid_match[uid]] then
        return { code = ErrorCode.PvpveCountdownLocked, error = "正在分配服务器或对局中，不可取消" }
    end
    local tid = context.uid_ticket[uid]
    if not tid then
        return { code = ErrorCode.PvpveNotInQueue, error = "不在匹配队列中" }
    end
    local tk = context.tickets[tid]
    if not tk then
        return { code = ErrorCode.PvpveNotInQueue, error = "不在匹配队列中" }
    end
    if tk.locked then
        return { code = ErrorCode.PvpveCountdownLocked, error = "成局3秒倒计时中，不可取消" }
    end
    local wait_sec = math.max(0, moon.time() - (tk.enqueue_ts or moon.time()))
    local protect_sec = (context.runtime_cfg and tonumber(context.runtime_cfg.pvpve_cancel_protect_sec)) or PvpveLogic.CANCEL_PROTECT_SEC or 5
    if not req.force and protect_sec > 0 and wait_sec < protect_sec then
        return {
            code = ErrorCode.PvpveCountdownLocked,
            error = string.format("匹配保护中，%d秒后可取消", math.max(1, math.ceil(protect_sec - wait_sec))),
        }
    end
    remove_ticket_from_pool(tk)
    moon.info(string.format("PVPVEMatchMgr.CancelTicket uid=%d req_roomid=%d tk_roomid=%d",
        uid, tonumber(req.roomid) or 0, tonumber(tk.roomid) or 0))
    release_lobby_room(tk.roomid, "player_cancel_match", true)
    sync_ticket_state(tk, 0, 0, 0, 0, "player_cancel", "")
    return { code = ErrorCode.None, error = "" }
end

function PVPVEMatchMgr.GetMatchInfo(req)
    local uid = req.uid or 0
    local is_open, _, _, next_open_ts, stop_match_ts = PvpveLogic.IsInOpenWindow(moon.time(), serverconf.TEST_MODE == true)
    local tid = context.uid_ticket[uid]
    local mid = context.uid_match[uid] or 0
    local cur_state = 0
    local pool_id = ""
    local ds_address = ""
    local ds_ip = ""
    local squad_id = 0
    local difficulty = 1
    local wait_sec = 0
    if tid and context.tickets[tid] then
        local tk = context.tickets[tid]
        cur_state = tk.locked and 2 or 1
        pool_id = tk.pool_id
        wait_sec = math.max(0, moon.time() - (tk.enqueue_ts or moon.time()))
    elseif mid > 0 and context.active_matches[mid] then
        local m = context.active_matches[mid]
        cur_state = (m.ds_address and m.ds_address ~= "") and 4 or 3
        pool_id = m.pool_id
        ds_address = m.ds_address or ""
        ds_ip = m.ds_ip or ""
        squad_id = (m.uid_squad_id and m.uid_squad_id[uid]) or 0
        difficulty = m.difficulty or 1
    end
    return {
        code = ErrorCode.None,
        is_open = (is_open and context.runtime_cfg.pvpve_enabled) and 1 or 0,
        next_open_ts = next_open_ts,
        stop_match_ts = stop_match_ts,
        cur_state = cur_state,
        pool_id = pool_id,
        match_id = mid,
        ds_address = ds_address,
        ds_ip = ds_ip,
        squad_id = squad_id,
        difficulty = difficulty,
        wait_sec = wait_sec,
    }
end

function PVPVEMatchMgr.RequeuePendingRefund(uid, rec)
    uid = tonumber(uid) or 0
    if uid <= 0 or not rec or (rec.fee or 0) <= 0 then
        return { ok = false }
    end
    redis_call("RPUSH", string.format("pvpve:pending_refund:%d", uid), json.encode(rec))
    return { ok = true }
end

-- Game 节点无本地 db_mgr，统一经由 Mgr 节点领取离线退票队列
function PVPVEMatchMgr.ClaimPendingRefunds(uid)
    uid = tonumber(uid) or 0
    if uid <= 0 then
        return { ok = true, records = {} }
    end
    local key = string.format("pvpve:pending_refund:%d", uid)
    local records = {}
    for _ = 1, 20 do
        local raw = redis_call("LPOP", key)
        if not raw or raw == "" then
            break
        end
        local dok, rec = pcall(json.decode, raw)
        if dok and rec and (rec.fee or 0) > 0 then
            table.insert(records, rec)
        end
    end
    return { ok = true, records = records }
end

function PVPVEMatchMgr.ConnectMatchDS(msg)
    local mid = msg.match_id
    local m = context.active_matches[mid]
    if not m then
        moon.error("[PVPVE] ConnectMatchDS unknown match_id=", mid)
        return { code = ErrorCode.RoomNotFound, error = "match not found" }
    end
    m.ds_connected = true
    context.match_addr_dsnode[mid] = { nid = msg.nid, addr_dsnode = msg.addr_dsnode }
    return { code = ErrorCode.None, error = "" }
end

function PVPVEMatchMgr.GetMatchCreateData(req)
    local mid = req.match_id or req.roomid
    local m = context.active_matches[mid]
    if not m then
        return { code = ErrorCode.RoomNotFound, error = "match not found" }
    end
    local ds_data = build_ds_create_data(m)
    local _, pbdata = protocol.encodewithname("PBDsCreateData", ds_data)
    return { code = ErrorCode.None, error = "success", roomid = mid, room_str = crypt.base64encode(pbdata) }
end

local function get_custody_owner(entry)
    if type(entry) == "table" then
        return tonumber(entry.uid) or 0
    end
    return tonumber(entry)
end

-- 单人提前撤离/淘汰通知：立即释放该成员与其已全员离场的大厅小队 + uniqid 守恒核查
function PVPVEMatchMgr.OnPlayerExitMatch(msg)
    local mid = msg.match_id or msg.roomid
    local uid = msg.uid or 0
    local m = context.active_matches[mid]
    if not m then
        return { code = ErrorCode.None }
    end
    m.exited_uids[uid] = true
    if msg.evacuated == true then
        m.evacuated_uids = m.evacuated_uids or {}
        m.evacuated_uids[uid] = true
    end
    if context.uid_match[uid] == mid then
        context.uid_match[uid] = nil
    end
    send_user_cmd(uid, "PvpveMatch.OnPvpveMatchStateSync", {
        state = 0,
        pool_id = m.pool_id,
        wait_sec = 0,
        countdown_sec = 0,
        match_id = mid,
        squad_id = 0,
        reason = "match_exit",
        queue_hint = "",
    })

    -- 托管账本标记该玩家已结算（防崩溃二次退票）
    if msg.settled and m.escrow and m.escrow.entries[tostring(uid)] then
        m.escrow.entries[tostring(uid)].settled = true
        save_escrow(mid, m.escrow)
    end

    -- 高价值 uniqid 守恒校验（防物品复制）
    if msg.uniqids and type(msg.uniqids) == "table" then
        for _, uq in ipairs(msg.uniqids) do
            local key = tostring(uq)
            local prev_uid = get_custody_owner(m.uniqid_custody[key])
            if prev_uid and prev_uid ~= uid then
                moon.error(string.format("[AntiCheat][PVPVE_UNIQID_DUP] match=%d uniqid=%s prev=%d cur=%d",
                    mid, key, prev_uid, uid))
            elseif prev_uid == nil then
                m.uniqid_custody[key] = { uid = uid, token = "exit_notify" }
            end
        end
    end

    -- 若所属大厅小队全员已离场 -> 立即释放该小队重排，不等其他队结束；否则标记当前离线/提前离场队员 EarlyRetreat
    for rid, mem_uids in pairs(m.lobby_rooms or {}) do
        if not m.released_rooms[rid] then
            local contains_uid = false
            local all_out = true
            for _, mu in ipairs(mem_uids) do
                if mu == uid then
                    contains_uid = true
                end
                if not m.exited_uids[mu] then
                    all_out = false
                end
            end
            if contains_uid and not all_out then
                local addr_rm = moon.queryservice("roommgr")
                if addr_rm and addr_rm ~= 0 then
                    moon.send("lua", addr_rm, "Roommgr.EarlyRetreat", { roomid = rid, uid = uid })
                end
            end
            if all_out then
                m.released_rooms[rid] = true
                release_lobby_room(rid, "squad_all_exited")
            end
        end
    end
    return { code = ErrorCode.None }
end

function PVPVEMatchMgr.PlayEnd(msg)
    local mid = msg.match_id or msg.roomid
    local m = context.active_matches[mid]
    if not m or m.ending then
        moon.warn("[PVPVE] PlayEnd match not found or already ending=", mid)
        return { code = ErrorCode.None }
    end
    local reg_ds = context.match_addr_dsnode and context.match_addr_dsnode[mid]
    if reg_ds and msg.nid and msg.addr_dsnode and (reg_ds.nid ~= msg.nid or reg_ds.addr_dsnode ~= msg.addr_dsnode) then
        moon.warn(string.format("[PVPVE] PlayEnd ignored stale dsnode match=%d", mid))
        return { code = ErrorCode.None }
    end
    m.ending = true

    if msg.crashed then
        refund_all_escrow(mid, "DS_CRASH")
        for _, uid in ipairs(m.uids or {}) do
            if not (m.exited_uids and m.exited_uids[uid]) then
                send_user_cmd(uid, "PvpveMatch.OnPvpveMatchStateSync", {
                    state = 5,
                    pool_id = m.pool_id,
                    wait_sec = 0,
                    countdown_sec = 0,
                    match_id = mid,
                    squad_id = 0,
                    reason = "DS_CRASH",
                    queue_hint = "战场服务器异常，门票已自动退回",
                })
            end
        end
    else
        -- Mark all escrow entries settled on normal match completion so release_match_resources deletes Redis escrow key
        if m.escrow and m.escrow.entries then
            for _, e in pairs(m.escrow.entries) do
                if e and e.paid and not e.refunded then
                    e.settled = true
                end
            end
        end
        -- Defensive anti-dup check if PlayEnd carries uniqids (cross-player conflict only; same-uid already claimed by ClaimExtractUniqids)
        if msg.uniqids and type(msg.uniqids) == "table" then
            for _, entry in ipairs(msg.uniqids) do
                if type(entry) == "table" and entry.uniqid then
                    local key = tostring(entry.uniqid)
                    local entry_uid = tonumber(entry.uid) or 0
                    local prev_uid = get_custody_owner(m.uniqid_custody[key])
                    if prev_uid ~= nil and prev_uid ~= entry_uid then
                        moon.error(string.format("[AntiCheat][PVPVE_UNIQID_DUP_END] match=%d uniqid=%s prev=%d cur=%d",
                            mid, key, prev_uid, entry_uid))
                    elseif prev_uid == nil then
                        m.uniqid_custody[key] = { uid = entry_uid, token = "play_end" }
                    end
                end
            end
        end
        m.escrow.state = "SETTLED"
        save_escrow(mid, m.escrow)

        if msg.evacuated_uids and type(msg.evacuated_uids) == "table" then
            m.evacuated_uids = m.evacuated_uids or {}
            for euid, flag in pairs(msg.evacuated_uids) do
                local nu = tonumber(euid)
                if nu and flag then
                    m.evacuated_uids[nu] = true
                end
            end
        end
        -- 按同 squad_id 分组上报 friendmgr 记录最近同玩与结算 PVPVE 好友亲密度（严禁跨小队；仅真实成功撤离者享受同撤离额外+4奖励）
        local squad_payloads = {}
        for _, sq in ipairs(m.squads or {}) do
            local members = {}
            for _, tk in ipairs(sq.tickets or {}) do
                for _, p in ipairs(tk.players or {}) do
                    local puid = tonumber(p.uid) or 0
                    if puid > 0 then
                        local evac = (m.evacuated_uids ~= nil and m.evacuated_uids[puid] == true)
                        table.insert(members, { uid = puid, evacuated = evac })
                    end
                end
            end
            if #members >= 2 then
                table.insert(squad_payloads, { members = members })
            end
        end
        if #squad_payloads > 0 then
            local addr_fm = moon.queryservice("friendmgr")
            if addr_fm and addr_fm ~= 0 then
                local diff = (m.pool_id == "5001_2") and 2 or 1
                local match_dur = (m.start_ts and m.start_ts > 0) and math.max(0, moon.time() - m.start_ts) or 0
                moon.send("lua", addr_fm, "Friendmgr.OnMatchFinished", {
                    is_pvpve = true,
                    game_mode = PvpveLogic.GAME_MODE_ID or 6,
                    chapter = PvpveLogic.CHAPTER_ID or 5001,
                    difficulty = diff,
                    duration_sec = match_dur,
                    squads = squad_payloads,
                })
            end
        end
    end

    -- Wake up every player still attached to this match so nobody soft-locks with context.match_id ~= nil
    for _, uid in ipairs(m.uids or {}) do
        if not (m.exited_uids and m.exited_uids[uid]) then
            send_user_cmd(uid, "User.OutPlay", { roomid = mid })
            if not msg.crashed then
                send_user_cmd(uid, "User.NotifyGameSettle")
                send_user_cmd(uid, "PvpveMatch.OnPvpveMatchStateSync", {
                    state = 0,
                    pool_id = m.pool_id,
                    wait_sec = 0,
                    countdown_sec = 0,
                    match_id = mid,
                    squad_id = 0,
                    reason = "match_end",
                    queue_hint = "",
                })
            end
        end
    end

    release_match_resources(mid, msg.crashed and "ds_crash" or "match_end")
    return { code = ErrorCode.None }
end

-- 运行期熔断开关热调（3 个核心开关）
function PVPVEMatchMgr.SetRuntimeConfig(key, value)
    if context.runtime_cfg[key] == nil then
        return false, "unknown key"
    end
    if type(value) ~= type(context.runtime_cfg[key]) then
        return false, string.format("type mismatch: expect %s got %s", type(context.runtime_cfg[key]), type(value))
    end
    context.runtime_cfg[key] = value
    moon.warn(string.format("[PVPVE][FUSE] %s = %s", tostring(key), tostring(value)))
    if key == "pvpve_enabled" and value == false then
        drain_grace_expired_pools("pvpve_disabled", "诡域争锋玩法维护中，已取消匹配（未扣票）")
    end
    return true
end

-- 查询 PVPVE 运行期状态（供 Console 运维后台查看）
function PVPVEMatchMgr.GetRuntimeStatus()
    local now = moon.time()
    local is_open, allow_enqueue, allow_grace, next_open_ts, stop_match_ts =
        PvpveLogic.IsInOpenWindow(now, serverconf.TEST_MODE == true)
    local pool_counts = {}
    for pid, list in pairs(context.pools or {}) do
        pool_counts[pid] = #list
    end
    return {
        runtime_cfg = context.runtime_cfg,
        is_open = is_open,
        allow_enqueue = allow_enqueue,
        allow_grace = allow_grace,
        next_open_ts = next_open_ts,
        stop_match_ts = stop_match_ts,
        test_mode = (serverconf.TEST_MODE == true),
        pool_ticket_counts = pool_counts,
        active_matches = table.size(context.active_matches or {}),
        pending_matches = context.pending_match_cnt or 0,
    }
end

-- 供 Roommgr 孤儿 state=2 巡检查询某房间是否仍有活跃匹配票据或进行中对局
function PVPVEMatchMgr.HasRoomActivity(roomid)
    roomid = tonumber(roomid) or 0
    if roomid <= 0 then
        return { active = false }
    end
    local tid = context.room_ticket and context.room_ticket[roomid]
    if tid and context.tickets and context.tickets[tid] then
        return { active = true, kind = "ticket" }
    end
    for _, m in pairs(context.active_matches or {}) do
        if m and m.lobby_rooms and m.lobby_rooms[roomid] then
            return { active = true, kind = "match" }
        end
    end
    return { active = false }
end

-- 原子占坑 uniqid（入库/邮件退回前拦截复制品；支持同 uid + 同 claim_token 幂等 RPC 重试）
function PVPVEMatchMgr.ClaimExtractUniqids(req)
    local mid = req and (req.match_id or req.roomid) or 0
    local uid = tonumber(req and req.uid) or 0
    local claim_token = req and req.claim_token or nil
    local uniqids = (req and req.uniqids) or {}
    local allowed = {}
    local rejected = {}
    local m = context.active_matches[mid]
    local custody_tbl = nil
    if m then
        m.uniqid_custody = m.uniqid_custody or {}
        custody_tbl = m.uniqid_custody
    elseif context.ended_match_custody and context.ended_match_custody[mid] then
        local entry = context.ended_match_custody[mid]
        if (entry.expire_ts or 0) > moon.time() then
            custody_tbl = entry.custody
        else
            context.ended_match_custody[mid] = nil
        end
    end
    if type(uniqids) ~= "table" then
        return { allowed = allowed, rejected = rejected }
    end
    if not custody_tbl then
        -- Fail-closed：未知或已超时的 match_id 严禁无条件放行，记录告警并拒绝全部待认领 uniqid
        if #uniqids > 0 then
            moon.error(string.format("[AntiCheat][PVPVE_UNIQID_UNKNOWN_MATCH] match=%d uid=%d cnt=%d", mid, uid, #uniqids))
            for _, uq in ipairs(uniqids) do
                rejected[tostring(uq)] = true
            end
        end
        return { allowed = allowed, rejected = rejected }
    end
    for _, uq in ipairs(uniqids) do
        local key = tostring(uq)
        local prev = custody_tbl[key]
        local prev_uid = type(prev) == "table" and (tonumber(prev.uid) or 0) or tonumber(prev)
        local prev_token = type(prev) == "table" and prev.token or nil
        if prev_uid ~= nil then
            if prev_uid == uid and claim_token ~= nil and claim_token ~= "" and prev_token == claim_token then
                -- 同一次结算事件的 RPC 幂等重试：允许放行，不误删合法战利品
                table.insert(allowed, uq)
            else
                moon.error(string.format("[AntiCheat][PVPVE_UNIQID_DUP_CLAIM] match=%d uniqid=%s prev_uid=%d prev_tok=%s cur_uid=%d cur_tok=%s",
                    mid, key, prev_uid, tostring(prev_token), uid, tostring(claim_token)))
                rejected[key] = true
            end
        else
            custody_tbl[key] = { uid = uid, token = claim_token }
            table.insert(allowed, uq)
        end
    end
    return { allowed = allowed, rejected = rejected }
end

function PVPVEMatchMgr.Init()
    math.randomseed(os.time() + math.floor((os.clock() or 0) * 1000))
    PvpveLogic.LoadFromGameCfg(common.GameCfg)
    local conf = context.conf or {}
    local min_id = tonumber(conf.match_startid) or PvpveLogic.DS_ID_MIN
    if min_id < PvpveLogic.DS_ID_MIN then
        min_id = PvpveLogic.DS_ID_MIN
    end
    local seq_raw = redis_call("GET", MATCH_ID_SEQ_KEY)
    local seq_num = tonumber(seq_raw)
    if not seq_num or seq_num < min_id then
        redis_call("SET", MATCH_ID_SEQ_KEY, tostring(min_id - 1))
        context.match_nowid = min_id
    else
        context.match_nowid = math.floor(seq_num) + 1
    end
    if not conf.allocate_url or conf.allocate_url == "" then
        moon.error("[PVPVE][CONF_MISSING] pvpvematchmgr.allocate_url is missing in main_mgr.lua!")
    end
    if not conf.query_url or conf.query_url == "" then
        moon.error("[PVPVE][CONF_MISSING] pvpvematchmgr.query_url is missing in main_mgr.lua!")
    end
    if not conf.fleet and not conf.pvpve_fleet then
        moon.error("[PVPVE][CONF_MISSING] pvpvematchmgr.fleet / pvpve_fleet is missing in main_mgr.lua (will fallback to nos3-fleet-pvpve)!")
    end
    if not conf.mgr_host_ip or conf.mgr_host_ip == "" then
        moon.error("[PVPVE][CONF_MISSING] pvpvematchmgr.mgr_host_ip is missing in main_mgr.lua (DS will fail to connect 127.0.0.1)!")
    end
    if not conf.mgr_host_port or tonumber(conf.mgr_host_port) == nil then
        moon.error("[PVPVE][CONF_MISSING] pvpvematchmgr.mgr_host_port is missing in main_mgr.lua!")
    end
    recover_unclosed_escrows()
    return true
end

function PVPVEMatchMgr.OnReload()
    PvpveLogic.LoadFromGameCfg(common.GameCfg)
end

function PVPVEMatchMgr.Start()
    moon.async(function()
        while true do
            moon.sleep(MATCH_LOOP_MS)
            local ok, err = xpcall(PVPVEMatchMgr.TryFormMatches, debug.traceback, moon.time())
            if not ok then
                moon.error("[PVPVE] TryFormMatches err:", err)
            end
            local wok, werr = xpcall(check_waitds_matches, debug.traceback)
            if not wok then
                moon.error("[PVPVE] check_waitds_matches err:", werr)
            end
        end
    end)
    return true
end

function PVPVEMatchMgr.Shutdown()
    moon.warn("[PVPVE] PVPVEMatchMgr shutdown")
end

return PVPVEMatchMgr

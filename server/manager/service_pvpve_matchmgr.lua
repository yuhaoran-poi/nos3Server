-- PVPVE 匹配与托管服务入口 (node 3999 / Mgr 服)
-- 环境配置说明：请由运维按补丁说明在 server/main_mgr.lua 注册本服务（禁止将 main_mgr.lua 提交到 Git）

local moon = require("moon")
local common = require("common")
local setup = require("common.setup")

local conf = ...

---@class pvpve_matchmgr_context:base_context
local context = {
    conf = conf or {},
    match_nowid = (conf and conf.match_startid) or 100000001,
    pools = {
        ["5001_1"] = {}, -- ticket_id array
        ["5001_2"] = {},
    },
    pool_last_enqueue_ts = {
        ["5001_1"] = 0,
        ["5001_2"] = 0,
    },
    tickets = {},          -- ticket_id -> ticket
    uid_ticket = {},       -- uid -> ticket_id
    room_ticket = {},      -- lobby_roomid -> ticket_id
    waitds_matches = {},   -- match_id -> waitds state
    active_matches = {},   -- match_id -> match state
    uid_match = {},        -- uid -> match_id
    match_addr_dsnode = {},-- match_id -> { nid, addr_dsnode }
    recent_encounters = {},-- uid -> { recent match opponent uid lists (max 3) }
    -- 运行期熔断与匹配降档热调参数（pvpve_max_alive_ai 已移至 UE5 DS 侧配置）
    runtime_cfg = {
        pvpve_enabled = true,
        pvpve_max_concurrent_matches = 64,
        pvpve_match_rate_limit = 5,
        pvpve_cancel_protect_sec = 5,
        pvpve_min_teams = 2,
        pvpve_min_players = 2,
        pvpve_idle_start_sec = 60,
        pvpve_fast_start_wait_sec = 90,
    },
    launch_ts_window = {}, -- 最近1分钟成局时间戳（限流）
}

setup(context, "pvpvematchmgr")
context.addr_db_redis = moon.queryservice("db_mgr")

moon.shutdown(function()
    moon.quit()
end)

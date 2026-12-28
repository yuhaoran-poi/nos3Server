local moon = require("moon")
local common = require("common")
local setup = require("common.setup")

local conf = ...

---@class invitemgr_context:base_context
local context = {
    conf = conf,
    rel_cache = {},     -- [invitee_uid] = relation_table
    list_cache = {},    -- [inviter_uid] = { [invitee_uid] = true }
    state_cache = {},   -- [uid] = player_state_table
}

setup(context)
context.addr_db_redis = moon.queryservice("db_mgr")
if moon.queryservice("db_game") > 0 then
    context.addr_db_game = moon.queryservice("db_game")
end

moon.shutdown(function()
    moon.quit()
end)

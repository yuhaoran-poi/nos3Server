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
    pending_db_writes = 0,
}

setup(context)
context.addr_db_redis = moon.queryservice("db_mgr")
if moon.queryservice("db_game") > 0 then
    context.addr_db_game = moon.queryservice("db_game")
end

moon.shutdown(function()
    for _ = 1, 50 do
        if (context.pending_db_writes or 0) <= 0 then
            break
        end
        moon.sleep(100)
    end
    if (context.pending_db_writes or 0) > 0 then
        moon.error("[service_invitemgr] shutdown with pending_db_writes=", context.pending_db_writes)
    end
    moon.quit()
end)

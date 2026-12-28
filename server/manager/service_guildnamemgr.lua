--require("common.LuaPanda").start("127.0.0.1", 8818)
local moon = require("moon")
local setup = require("common.setup")

local conf = ...

---@class guildnamemgr_context:base_context
---@field scripts table
local context = {
    conf = conf,
    scripts = {},
    addr_db_game = 0,
    addr_db_redis = 0,
}

setup(context, "guildnamemgr")

moon.shutdown(function()
    moon.info("[service_guildnamemgr] shutting down")
    moon.quit()
end)

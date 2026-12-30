local moon = require "moon"
local common = require "common"
local Database = common.Database
local ErrorCode = common.ErrorCode

---@type agent_context
local context = ...

---@class Agent
local Agent = {}

function Agent.Init()
    context.addr_db_game = moon.queryservice("db_game")
    local ok, err = Database.ensure_guild_tables(context.addr_db_game)
    assert(ok, "Failed to ensure guild tables: " .. tostring(err))
    return true
end

function Agent.Start()
    return true
end

--- 创建 Guild 服务并初始化 V4.0 一期宗门
---@param guild_id integer
---@param show_uid integer
---@param guild_name string
---@param badge_char string
---@param creator_uid integer
---@return table
function Agent.CreateGuild(guild_id, show_uid, guild_name, badge_char, creator_uid, opts)
    local conf = {
        name = "guild" .. guild_id,
        file = "social/service_guild.lua",
    }
    local addr_guild = moon.new_service(conf)
    if addr_guild == 0 then
        return { code = ErrorCode.CreateGuildServiceErr, error = "create guild service failed!" }
    end
    local res, err = moon.call("lua", addr_guild, "Guild.Create",
        guild_id, show_uid, guild_name, badge_char, creator_uid, opts)
    if not res then
        moon.error("create guild failed: ", err)
        pcall(moon.kill, addr_guild)
        return { code = ErrorCode.CreateGuildDataErr, error = tostring(err) }
    end
    if res.code ~= ErrorCode.None then
        pcall(moon.kill, addr_guild)
        return { code = res.code, error = res.error }
    end
    return {
        code = ErrorCode.None,
        guild_id = guild_id,
        addr_guild = addr_guild,
        summary = res.summary,
    }
end

--- 创建 Guild 服务并从数据库加载数据
---@param guild_id integer
function Agent.LoadGuild(guild_id)
    local conf = {
        name = "guild" .. guild_id,
        file = "social/service_guild.lua",
    }
    local addr_guild = moon.new_service(conf)
    if addr_guild == 0 then
        moon.error("create guild service failed for load:", guild_id)
        return
    end
    moon.send("lua", addr_guild, "Guild.Load", guild_id, addr_guild)
end

function Agent.Shutdown()
    moon.quit()
    return true
end

return Agent

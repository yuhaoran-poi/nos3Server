local moon = require("moon")
local queue = require("moon.queue")
local common = require("common")
local Database = common.Database
local ErrorCode = common.ErrorCode
local GuildDef = require("common.def.GuildDef")
local WordFilter = require("common.logic.WordFilter")

---@type guildnamemgr_context
local context = ...

local lock = queue()

-- 内存唯一索引
local name_to_id = {}      -- [guild_name] = guild_id
local id_to_name = {}      -- [guild_id]   = guild_name
local showuid_to_id = {}   -- [show_uid]   = guild_id
local id_to_showuid = {}   -- [guild_id]   = show_uid
local next_show_uid = 100001

---@class GuildNameMgr
local GuildNameMgr = {}

local function map_validate_err(reason)
    if reason == "sensitive" then
        return ErrorCode.GuildNameSensitive
    end
    return ErrorCode.GuildNameInvalid
end

local function alloc_show_uid()
    -- 优先从 next_show_uid 顺序查找空闲 6 位纯数字 UID (100000..999999)
    for _ = 1, 900000 do
        if next_show_uid > 999999 then
            next_show_uid = 100000
        end
        local candidate = next_show_uid
        next_show_uid = next_show_uid + 1
        if not showuid_to_id[candidate] then
            return candidate
        end
    end
    return nil
end

function GuildNameMgr.Init()
    local scope <close> = lock()
    context.addr_db_game = moon.queryservice("db_game")
    context.addr_db_redis = moon.queryservice("db_mgr")

    local ok, err = Database.ensure_guild_tables(context.addr_db_game)
    if not ok then
        moon.error("GuildNameMgr.Init ensure_guild_tables failed:", tostring(err))
    end

    name_to_id = {}
    id_to_name = {}
    showuid_to_id = {}
    id_to_showuid = {}

    local max_uid = 100000
    local rows = Database.load_all_guild_name_index(context.addr_db_game)
    for _, row in ipairs(rows) do
        local gid = tonumber(row.guild_id)
        local suid = tonumber(row.show_uid)
        local gname = row.guild_name
        if gid and suid and gname and gname ~= "" then
            name_to_id[gname] = gid
            id_to_name[gid] = gname
            showuid_to_id[suid] = gid
            id_to_showuid[gid] = suid
            if suid > max_uid then
                max_uid = suid
            end
            Database.GuildSetNameMap(context.addr_db_redis, gname, gid)
            Database.GuildSetShowUidMap(context.addr_db_redis, suid, gid)
        end
    end
    next_show_uid = (max_uid < 999999) and (max_uid + 1) or 100000
    moon.info("GuildNameMgr.Init loaded entries:", #rows, "next_show_uid:", next_show_uid)
    return true
end

function GuildNameMgr.Start()
    return true
end

--- 预占唯一宗门名并分配 6 位显示 UID
---@param guild_id integer
---@param raw_name string
---@return table
function GuildNameMgr.Reserve(guild_id, raw_name)
    local scope <close> = lock()
    local min_len = GuildDef.GetBaseConst("NameMinLen", 2)
    local max_len = GuildDef.GetBaseConst("NameMaxLen", 8)
    local prefix = GuildDef.GetBaseStrConst("ReserveNamePrefix", "违规宗门")
    local ok, reason = WordFilter.ValidateGuildName(raw_name, min_len, max_len, prefix)
    if not ok then
        return { code = map_validate_err(reason), error = reason }
    end
    if name_to_id[raw_name] then
        return { code = ErrorCode.GuildNameAlreadyExist, error = "name already exists" }
    end
    local show_uid = alloc_show_uid()
    if not show_uid then
        return { code = ErrorCode.ServerInternalError, error = "no available show_uid" }
    end
    local ins_ok, ins_err = Database.insert_guild_name_index(context.addr_db_game, guild_id, show_uid, raw_name)
    if not ins_ok then
        moon.error("GuildNameMgr.Reserve db insert failed:", tostring(ins_err))
        return { code = ErrorCode.GuildNameAlreadyExist, error = tostring(ins_err) }
    end
    name_to_id[raw_name] = guild_id
    id_to_name[guild_id] = raw_name
    showuid_to_id[show_uid] = guild_id
    id_to_showuid[guild_id] = show_uid
    Database.GuildSetNameMap(context.addr_db_redis, raw_name, guild_id)
    Database.GuildSetShowUidMap(context.addr_db_redis, show_uid, guild_id)
    return { code = ErrorCode.None, show_uid = show_uid, name = raw_name }
end

--- 释放宗门名与显示 UID (回滚或解散时调用)
---@param guild_id integer
---@return table
function GuildNameMgr.Release(guild_id)
    local scope <close> = lock()
    local old_name = id_to_name[guild_id]
    local old_suid = id_to_showuid[guild_id]
    if old_name then
        name_to_id[old_name] = nil
        id_to_name[guild_id] = nil
        Database.GuildDelNameMap(context.addr_db_redis, old_name)
    end
    if old_suid then
        showuid_to_id[old_suid] = nil
        id_to_showuid[guild_id] = nil
        Database.GuildDelShowUidMap(context.addr_db_redis, old_suid)
    end
    Database.delete_guild_name_index(context.addr_db_game, guild_id)
    return { code = ErrorCode.None }
end

--- 宗门改名 (原子更新 DB + 内存 + Redis)
---@param guild_id integer
---@param new_name string
---@return table
function GuildNameMgr.Rename(guild_id, new_name)
    local scope <close> = lock()
    local old_name = id_to_name[guild_id]
    if not old_name then
        return { code = ErrorCode.GuildNotExist, error = "guild name index missing" }
    end
    local min_len = GuildDef.GetBaseConst("NameMinLen", 2)
    local max_len = GuildDef.GetBaseConst("NameMaxLen", 8)
    local prefix = GuildDef.GetBaseStrConst("ReserveNamePrefix", "违规宗门")
    local ok, reason = WordFilter.ValidateGuildName(new_name, min_len, max_len, prefix)
    if not ok then
        return { code = map_validate_err(reason), error = reason }
    end
    if new_name == old_name then
        return { code = ErrorCode.GuildNameAlreadyExist, error = "same name" }
    end
    local holder = name_to_id[new_name]
    if holder and holder ~= guild_id then
        return { code = ErrorCode.GuildNameAlreadyExist, error = "name already exists" }
    end
    local upd_ok, upd_err = Database.update_guild_name_index(context.addr_db_game, guild_id, new_name)
    if not upd_ok then
        return { code = ErrorCode.GuildNameAlreadyExist, error = tostring(upd_err) }
    end
    name_to_id[old_name] = nil
    name_to_id[new_name] = guild_id
    id_to_name[guild_id] = new_name
    Database.GuildDelNameMap(context.addr_db_redis, old_name)
    Database.GuildSetNameMap(context.addr_db_redis, new_name, guild_id)
    return { code = ErrorCode.None, old_name = old_name, new_name = new_name }
end

--- 合规强制改名 ("违规宗门" + show_uid)
---@param guild_id integer
---@return table
function GuildNameMgr.ForceRename(guild_id)
    local scope <close> = lock()
    local old_name = id_to_name[guild_id]
    local show_uid = id_to_showuid[guild_id]
    if not old_name or not show_uid then
        return { code = ErrorCode.GuildNotExist }
    end
    local prefix = GuildDef.GetBaseStrConst("ReserveNamePrefix", "违规宗门")
    local new_name = prefix .. tostring(show_uid)
    local upd_ok, upd_err = Database.update_guild_name_index(context.addr_db_game, guild_id, new_name)
    if not upd_ok then
        return { code = ErrorCode.ServerInternalError, error = tostring(upd_err) }
    end
    name_to_id[old_name] = nil
    name_to_id[new_name] = guild_id
    id_to_name[guild_id] = new_name
    Database.GuildDelNameMap(context.addr_db_redis, old_name)
    Database.GuildSetNameMap(context.addr_db_redis, new_name, guild_id)
    return { code = ErrorCode.None, old_name = old_name, new_name = new_name, show_uid = show_uid }
end

--- 按精确 show_uid 或精确宗门名查询 guild_id
---@param keyword string
---@return integer
function GuildNameMgr.Lookup(keyword)
    if not keyword or keyword == "" then
        return 0
    end
    local num = tonumber(keyword)
    if num and showuid_to_id[num] then
        return showuid_to_id[num]
    end
    return name_to_id[keyword] or 0
end

return GuildNameMgr

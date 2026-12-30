local moon = require("moon")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg
local Database = common.Database
local ErrorCode = common.ErrorCode
local LuaExt = common.LuaExt
local cluster = require("cluster")
local queue = require("moon.queue")
local GuildDef = require("common.def.GuildDef")
local WordFilter = require("common.logic.WordFilter")

---@type guildmgr_context
local context = ...

local lock = queue()
local guild_summary_map = {} -- [guild_id] = PBGuildSimpleInfo table
local init_done = false

---@class GuildMgr
local GuildMgr = {}

function GuildMgr.Init()
    guild_summary_map = Database.GuildGetAllSummaries(context.addr_db_redis) or {}
    init_done = true
    return true
end

function GuildMgr.Start()
    local conf = context.conf or {}
    -- 兼容未在 main_mgr.lua 注册 guildnamemgr 的环境（需在 GuildMgr.Init 之前初始化）
    if moon.queryservice("guildnamemgr") == 0 then
        local addr = moon.new_service({
            unique = true,
            name = "guildnamemgr",
            file = "manager/service_guildnamemgr.lua",
            threadid = conf.threadid or 7,
            websocket = false,
        })
        assert(addr and addr > 0, "[GuildMgr] auto-bootstrap guildnamemgr failed")
        assert(moon.call("lua", addr, "Init"))
        moon.info("[GuildMgr] auto-bootstrapped guildnamemgr addr=", addr)
    end
    if not init_done then
        GuildMgr.Init()
    end
    -- 启动协程定时刷新本周鬼王讨伐词条到 Redis
    moon.async(function()
        while true do
            local week_id, elem_id, combo_id = GuildDef.GetBossWeekAffixes()
            Database.GuildSetBossAffixWeek(context.addr_db_redis, week_id, elem_id, combo_id)
            moon.sleep(60000)
        end
    end)

    -- 启动协程加载所有宗门，直到成功
    moon.async(function()
        while true do
            local ok = GuildMgr.LoadGuilds()
            if ok then
                break
            end
            moon.sleep(3000)
        end
    end)

    -- 兼容未在 main_mgr.lua 注册 guildwarmgr 的环境
    if moon.queryservice("guildwarmgr") == 0 then
        local addr = moon.new_service({
            unique = true,
            name = "guildwarmgr",
            file = "manager/service_guildwarmgr.lua",
            threadid = conf.threadid or 7,
            websocket = false,
        })
        assert(addr and addr > 0, "[GuildMgr] auto-bootstrap guildwarmgr failed")
        assert(moon.call("lua", addr, "Init"))
        assert(moon.call("lua", addr, "Start"))
        moon.info("[GuildMgr] auto-bootstrapped guildwarmgr addr=", addr)
    end

    return true
end

--- 从 c_guild 表读取所有宗门 id，分配到负载最低的 social 节点
function GuildMgr.LoadGuilds()
    local scope <close> = lock()
    if context.load_guild_start then
        moon.warn("LoadGuilds already started")
        return true
    end
    local guild_ids = Database.load_guildids(context.addr_db_game)
    if not guild_ids then
        moon.error("LoadGuilds failed")
        return false
    end
    if context.allguild_load then
        moon.warn("All guilds already loaded")
        return true
    end
    local node_count = table.size(context.node_guilds)
    local guild_count = table.size(guild_ids)
    if node_count < math.ceil(guild_count / 1000) then
        moon.warn("Node count is less than guild count / 1000 node_count:", node_count, "guild_count:", guild_count)
        return false
    end
    for _, guild_id in pairs(guild_ids) do
        local node = GuildMgr.FindLeastLoadedNode()
        if node then
            context.guilds[guild_id] = {
                guild_id = guild_id,
                guild_node = node,
                addr_guild = 0,
                status = 0, -- 0: loading, 1: online
            }
            context.node_guilds[node][guild_id] = true
            cluster.send(node, "agent", "Agent.LoadGuild", guild_id)
        else
            moon.error("LoadGuild failed:", guild_id)
            return false
        end
    end
    moon.info("LoadGuilds success, count:", guild_count)
    context.load_guild_start = true
    return true
end

function GuildMgr.FindLeastLoadedNode()
    local min_node = nil
    local min_count = math.huge
    for nid, guild_ids in pairs(context.node_guilds) do
        local count = table.size(guild_ids)
        if count < min_count then
            min_count = count
            min_node = nid
        end
    end
    return min_node
end

--- 处理宗门加载完成通知，并重建成员索引与摘要
---@param guild_id integer
---@param addr_guild integer
---@param summary? table
---@param member_uids? integer[]
function GuildMgr.GuildLoad(guild_id, addr_guild, summary, member_uids)
    local guild = context.guilds[guild_id]
    if not guild then
        moon.error("Guild not found:", guild_id)
        return
    end
    guild.addr_guild = addr_guild
    guild.status = 1

    if summary then
        guild_summary_map[guild_id] = summary
        if summary.status == 1 then
            Database.GuildSetSummary(context.addr_db_redis, guild_id, summary)
        else
            Database.GuildDelSummary(context.addr_db_redis, guild_id)
        end
    end

    if member_uids then
        for _, uid in ipairs(member_uids) do
            context.uid_to_guild[uid] = guild_id
            Database.GuildSetUidMap(context.addr_db_redis, uid, guild_id)
        end
    end

    local all_loaded = true
    for _, g in pairs(context.guilds) do
        if g.status ~= 1 then
            all_loaded = false
            break
        end
    end
    if all_loaded and not context.allguild_load then
        context.allguild_load = true
        moon.info("All guilds loaded")
    end
    moon.info("Guild loaded:", guild_id)
end

--- 原子 CAS：绑定玩家到宗门（防多宗并发审批重复入宗）
---@param uid integer
---@param guild_id integer
---@return table
function GuildMgr.TryBindUserGuild(uid, guild_id)
    local scope <close> = lock()
    local cur = context.uid_to_guild[uid] or 0
    if cur ~= 0 and cur ~= guild_id then
        return { code = ErrorCode.GuildAlreadyInGuild, guild_id = cur }
    end
    context.uid_to_guild[uid] = guild_id
    Database.GuildSetUidMap(context.addr_db_redis, uid, guild_id)
    return { code = ErrorCode.None, guild_id = guild_id }
end

--- 原子解绑玩家与宗门
---@param uid integer
---@param expected_guild_id? integer
---@return table
function GuildMgr.UnbindUserGuild(uid, expected_guild_id)
    local scope <close> = lock()
    local cur = context.uid_to_guild[uid] or 0
    if expected_guild_id and expected_guild_id ~= 0 and cur ~= expected_guild_id then
        return { code = ErrorCode.None, skipped = true }
    end
    context.uid_to_guild[uid] = nil
    Database.GuildDelUidMap(context.addr_db_redis, uid)
    return { code = ErrorCode.None }
end

---@param uid integer
---@return integer
function GuildMgr.GetUserGuildId(uid)
    return context.uid_to_guild[uid] or 0
end

--- 同步单个宗门的成员索引（如 Guild.Load 后补全）
---@param guild_id integer
---@param member_uids integer[]
function GuildMgr.SyncGuildMembersIndex(guild_id, member_uids)
    local scope <close> = lock()
    for _, uid in ipairs(member_uids or {}) do
        context.uid_to_guild[uid] = guild_id
        Database.GuildSetUidMap(context.addr_db_redis, uid, guild_id)
    end
    return { code = ErrorCode.None }
end

--- 更新宗门摘要缓存与 Redis
---@param summary table
function GuildMgr.UpdateGuildSummary(summary)
    if not summary or not summary.guild_id then
        return { code = ErrorCode.None }
    end
    local gid = summary.guild_id
    guild_summary_map[gid] = summary
    if summary.status == 1 then
        Database.GuildSetSummary(context.addr_db_redis, gid, summary)
    else
        Database.GuildDelSummary(context.addr_db_redis, gid)
    end
    return { code = ErrorCode.None }
end

--- 宗门解散回调：清理索引、摘要、成员映射并释放唯一名
---@param guild_id integer
---@param member_uids integer[]
function GuildMgr.OnGuildDismissed(guild_id, member_uids)
    local scope <close> = lock()
    local guild = context.guilds[guild_id]
    if guild and guild.guild_node and context.node_guilds[guild.guild_node] then
        context.node_guilds[guild.guild_node][guild_id] = nil
    end
    context.guilds[guild_id] = nil
    guild_summary_map[guild_id] = nil
    Database.GuildDelSummary(context.addr_db_redis, guild_id)

    for _, uid in ipairs(member_uids or {}) do
        if context.uid_to_guild[uid] == guild_id then
            context.uid_to_guild[uid] = nil
            Database.GuildDelUidMap(context.addr_db_redis, uid)
        end
    end

    local addr_namemgr = moon.queryservice("guildnamemgr")
    if addr_namemgr and addr_namemgr > 0 then
        moon.call("lua", addr_namemgr, "GuildNameMgr.Release", guild_id)
    end
    moon.info("Guild dismissed:", guild_id)
    return { code = ErrorCode.None }
end

--- 创建宗门（含唯一名预占 + 原子绑定 + 失败逆向回滚）
---@param creator_uid integer
---@param guild_name string
---@param badge_char string
---@return table
function GuildMgr.CreateGuild(creator_uid, guild_name, badge_char, opts)
    opts = type(opts) == "table" and opts or {}
    local badge_ok, badge_reason = WordFilter.ValidateBadgeChar(badge_char)
    if not badge_ok then
        return {
            code = (badge_reason == "sensitive") and ErrorCode.GuildNameSensitive or ErrorCode.GuildNameInvalid,
            error = badge_reason,
        }
    end

    local guild_id = common.UniqueId.next()
    local bind_res = GuildMgr.TryBindUserGuild(creator_uid, guild_id)
    if bind_res.code ~= ErrorCode.None then
        return bind_res
    end

    local min_node = GuildMgr.FindLeastLoadedNode()
    if not min_node then
        GuildMgr.UnbindUserGuild(creator_uid, guild_id)
        return { code = ErrorCode.AgentNotAvailable, error = "no social node available" }
    end

    local addr_namemgr = moon.queryservice("guildnamemgr")
    if not addr_namemgr or addr_namemgr == 0 then
        GuildMgr.UnbindUserGuild(creator_uid, guild_id)
        return { code = ErrorCode.ServerInternalError, error = "guildnamemgr not ready" }
    end

    local name_res, name_err = moon.call("lua", addr_namemgr, "GuildNameMgr.Reserve", guild_id, guild_name)
    if not name_res or name_res.code ~= ErrorCode.None then
        GuildMgr.UnbindUserGuild(creator_uid, guild_id)
        return {
            code = (name_res and name_res.code) or ErrorCode.ServerInternalError,
            error = (name_res and name_res.error) or tostring(name_err),
        }
    end
    local show_uid = name_res.show_uid

    local res, err = cluster.call(min_node, "agent", "Agent.CreateGuild",
        guild_id, show_uid, guild_name, badge_char, creator_uid, opts)
    if not res or res.code ~= ErrorCode.None then
        -- 逆向回滚唯一名与玩家绑定
        moon.call("lua", addr_namemgr, "GuildNameMgr.Release", guild_id)
        GuildMgr.UnbindUserGuild(creator_uid, guild_id)
        moon.error("CreateGuild agent failed:", tostring(err or (res and res.error)))
        return {
            code = (res and res.code) or ErrorCode.AgentCreateFailed,
            error = (res and res.error) or tostring(err),
        }
    end

    context.node_guilds[min_node][guild_id] = res.addr_guild
    context.guilds[guild_id] = {
        guild_id = guild_id,
        creator_uid = creator_uid,
        guild_name = guild_name,
        show_uid = show_uid,
        badge_char = badge_char,
        guild_node = min_node,
        addr_guild = res.addr_guild,
        status = 1,
    }
    if res.summary then
        guild_summary_map[guild_id] = res.summary
        Database.GuildSetSummary(context.addr_db_redis, guild_id, res.summary)
    end

    return {
        code = ErrorCode.None,
        guild_id = guild_id,
        show_uid = show_uid,
        guild_name = guild_name,
        badge_char = badge_char,
        addr_guild = res.addr_guild,
        guild_node = min_node,
        info = res.summary,
    }
end

--- 搜索/推荐宗门列表（分页 + 排序 + 招新模式筛选）
---@param keyword? string
---@param page? integer
---@param page_size? integer
---@param sort_by? integer 0=默认(等级+周活跃) 1=周活跃降序 2=人数降序
---@param join_mode_filter? integer -1/nil=全部 0=需审批 1=自由加入 2=关闭招新
---@return table
function GuildMgr.SearchGuilds(keyword, page, page_size, sort_by, join_mode_filter)
    page = math.max(1, tonumber(page) or 1)
    page_size = math.max(1, math.min(50, tonumber(page_size) or 20))
    sort_by = tonumber(sort_by) or 0
    local jm_filter = tonumber(join_mode_filter)
    if jm_filter == nil then jm_filter = -1 end
    keyword = (type(keyword) == "string") and keyword:match("^%s*(.-)%s*$") or ""
    local lower_kw = string.lower(keyword)
    local kw_num = tonumber(keyword)

    local matched = {}
    for _, summary in pairs(guild_summary_map) do
        if summary and summary.status == 1 then
            local mode_ok = (jm_filter < 0) or ((summary.join_mode or 0) == jm_filter)
            local ok = false
            if mode_ok then
                if keyword == "" then
                    ok = true
                elseif kw_num and summary.show_uid == kw_num then
                    ok = true
                elseif summary.name and string.find(string.lower(summary.name), lower_kw, 1, true) then
                    ok = true
                end
            end
            if ok then
                matched[#matched + 1] = summary
            end
        end
    end

    table.sort(matched, function(a, b)
        if sort_by == 1 then
            if (a.week_activeness or 0) ~= (b.week_activeness or 0) then
                return (a.week_activeness or 0) > (b.week_activeness or 0)
            end
        elseif sort_by == 2 then
            if (a.member_count or 0) ~= (b.member_count or 0) then
                return (a.member_count or 0) > (b.member_count or 0)
            end
        end
        if (a.level or 1) ~= (b.level or 1) then
            return (a.level or 1) > (b.level or 1)
        end
        if (a.week_activeness or 0) ~= (b.week_activeness or 0) then
            return (a.week_activeness or 0) > (b.week_activeness or 0)
        end
        return (a.guild_id or 0) < (b.guild_id or 0)
    end)

    local total = #matched
    local start_idx = (page - 1) * page_size + 1
    local end_idx = math.min(total, start_idx + page_size - 1)
    local result = {}
    for i = start_idx, end_idx do
        result[#result + 1] = matched[i]
    end
    return { code = ErrorCode.None, list = result, total = total }
end

--- 获取当周宗门鬼王讨伐词条
---@return table
function GuildMgr.GetGuildBossAffixWeek()
    local week_id, elem_id, combo_id = GuildDef.GetBossWeekAffixes()
    Database.GuildSetBossAffixWeek(context.addr_db_redis, week_id, elem_id, combo_id)
    return {
        week_id = week_id,
        elem_affix_id = elem_id,
        combo_affix_id = combo_id,
    }
end

---@param nid integer 节点ID
---@param addr_agent integer agent服务地址
---@return boolean
function GuildMgr.AgentOnline(nid, addr_agent)
    context.node_agents[nid] = addr_agent
    context.node_guilds[nid] = context.node_guilds[nid] or {}
    moon.info("Agent online:", nid, addr_agent)
    return true
end

---@param nid integer 节点ID
---@return boolean
function GuildMgr.AgentOffline(nid)
    context.node_agents[nid] = nil
    context.node_guilds[nid] = nil
    moon.info("Agent offline:", nid)
    return true
end

--- 周榜结算回调（由 RankMgr.SettleGuildBossWeekRank 异步投递，转发对应宗门服务发奖）
---@param msg table
function GuildMgr.OnBossWeekRankSettled(msg)
    if type(msg) ~= "table" or not msg.guild_id then
        return
    end
    local guild = context.guilds[msg.guild_id]
    if guild and guild.guild_node and guild.addr_guild and guild.addr_guild > 0 then
        cluster.send(guild.guild_node, guild.addr_guild, "Guild.DispatchBossRankMail",
            msg.rank or 0, msg.reward_contribute or 0, msg.reward_lingbi or 0, msg.template_id or 2000030,
            msg.box_cnt or 0, msg.grant_frame_id or 0)
    end
end

---@param guild_id integer
---@return {code:integer, guild_node?:integer, addr_guild?:integer}
function GuildMgr.GetGuildNodeAndAddr(guild_id)
    local guild = context.guilds[guild_id]
    if not guild or guild.status == 2 then
        return { code = ErrorCode.GuildNotExist }
    end
    return {
        code = ErrorCode.None,
        guild_node = guild.guild_node,
        addr_guild = guild.addr_guild,
    }
end

return GuildMgr

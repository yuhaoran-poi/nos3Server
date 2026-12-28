local moon = require("moon")
local common = require("common")
local GuildWarMgr = require("manager.guildwarmgr.GuildWarMgr")

local command = {}

function command.Init()
    common.GameCfg.Load()
    return GuildWarMgr.Init()
end

function command.Start()
    return GuildWarMgr.Start()
end

function command.Signup(guild_id, uid, tier, active_cnt, altar_lv, member_uids, guild_name, badge_char)
    return GuildWarMgr.Signup(guild_id, uid, tier, active_cnt, altar_lv, member_uids, guild_name, badge_char)
end

function command.JoinBattle(match_id, uid, guild_id)
    return GuildWarMgr.JoinBattle(match_id, uid, guild_id)
end

function command.QueryActiveMatchByUid(uid)
    return GuildWarMgr.QueryActiveMatchByUid(uid)
end

function command.IsGuildInActiveWar(guild_id)
    return GuildWarMgr.IsGuildInActiveWar(guild_id)
end

function command.OnDsMatchSettle(settle_msg)
    return GuildWarMgr.OnDsMatchSettle(settle_msg)
end

function command.ValidateWindow(now_ts)
    return GuildWarMgr.IsInWeekendWindow(now_ts)
end

moon.dispatch("lua", function(sender, session, cmd, ...)
    local f = command[cmd]
    if not f then
        moon.error(string.format("service_guildwarmgr unknown cmd: %s", tostring(cmd)))
        if session ~= 0 then
            moon.response("lua", sender, session, nil, "unknown cmd")
        end
        return
    end
    local ok, res, extra = xpcall(f, debug.traceback, ...)
    if not ok then
        moon.error(string.format("service_guildwarmgr cmd=%s err=%s", tostring(cmd), tostring(res)))
        if session ~= 0 then
            moon.response("lua", sender, session, nil, res)
        end
        return
    end
    if session ~= 0 then
        moon.response("lua", sender, session, res, extra)
    end
end)

moon.shutdown(function()
    moon.info("[service_guildwarmgr] shutting down")
    moon.quit()
end)

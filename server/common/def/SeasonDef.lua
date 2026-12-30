local LuaExt = require "common.LuaExt"

local SeasonDef = {
    SEASON_COIN = 8,
    MAX_SINGLE_MATCH_SEC = 14400,       -- 单局合法时长上限(秒): 4小时(ROOM_MAX_PLAY_TIME=7200的2倍)
    MAX_SEASON_TOTAL_SEC = 365 * 86400, -- 单赛季累计时长绝对上限(秒): 8760小时
    DEFAULT_AVG_MATCH_SEC = 900,        -- 污染历史记录修复时的单局估算时长(秒): 15分钟
}

local defaultPBSeasonData = {
    season_id = 0,
    battle_num = {},
    battle_complete = {},
    booty_value = 0,
    total_game_ts = 0,
    kill_monster_cnt = 0,
    season_beg_ts = 0,
    season_end_ts = 0,
}

local defaultPBSeasonPlayerData = {
    cur_season_id = 0,
    season_infos = {},
    story_line_record = {},
    ghost_gate_record = {},
    boss_battle_record = {},
    tower_battle_record = {},
}

---@return PBSeasonData
function SeasonDef.newSeasonData()
    return LuaExt.const(table.copy(defaultPBSeasonData))
end

---@return PBSeasonPlayerData
function SeasonDef.newSeasonPlayerData()
    return LuaExt.const(table.copy(defaultPBSeasonPlayerData))
end

--- 校验并清洗单赛季累计游戏时长（防御历史脏数据或异常大值）
---@param season_data PBSeasonData
---@param now_ts integer|nil
---@return boolean changed, number old_ts, number new_ts
function SeasonDef.SanitizeSeasonData(season_data, now_ts)
    if type(season_data) ~= "table" then
        return false, 0, 0
    end

    local total_battles = 0
    if type(season_data.battle_num) == "table" then
        for _, cnt in pairs(season_data.battle_num) do
            if type(cnt) == "number" and cnt > 0 then
                total_battles = total_battles + cnt
            end
        end
    end

    local max_valid_ts = 0
    if total_battles > 0 then
        max_valid_ts = math.min(SeasonDef.MAX_SEASON_TOTAL_SEC, total_battles * SeasonDef.MAX_SINGLE_MATCH_SEC)
        if season_data.season_beg_ts and season_data.season_beg_ts > 0 and now_ts and now_ts > season_data.season_beg_ts then
            local wall_cap = (now_ts - season_data.season_beg_ts) + 86400
            max_valid_ts = math.min(max_valid_ts, wall_cap)
        end
    end

    local old_ts = tonumber(season_data.total_game_ts) or 0
    if old_ts < 0 then
        season_data.total_game_ts = 0
        return true, old_ts, 0
    end
    if old_ts > max_valid_ts then
        local new_ts = math.min(total_battles * SeasonDef.DEFAULT_AVG_MATCH_SEC, max_valid_ts)
        season_data.total_game_ts = new_ts
        return true, old_ts, new_ts
    end

    return false, old_ts, old_ts
end

--- 遍历并清洗玩家全部赛季的累计游戏时长
---@param seasons PBSeasonPlayerData
---@param now_ts integer|nil
---@return boolean any_changed, table|nil repaired_list
function SeasonDef.SanitizeSeasonPlayerData(seasons, now_ts)
    if type(seasons) ~= "table" or type(seasons.season_infos) ~= "table" then
        return false, nil
    end

    local any_changed = false
    local repaired_list = nil
    for sid, season_data in pairs(seasons.season_infos) do
        local changed, old_ts, new_ts = SeasonDef.SanitizeSeasonData(season_data, now_ts)
        if changed then
            any_changed = true
            if not repaired_list then
                repaired_list = {}
            end
            table.insert(repaired_list, { season_id = sid, old_ts = old_ts, new_ts = new_ts })
        end
    end

    return any_changed, repaired_list
end

return SeasonDef

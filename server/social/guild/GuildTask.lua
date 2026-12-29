local common = require "common"
local GameCfg = common.GameCfg

---@type guild_context
local context = ...
local scripts = context and context.scripts or nil

---@class GuildTask
local GuildTask = {}

function GuildTask.Init()
    if scripts and scripts.GuildModel then
        local data = scripts.GuildModel.Get()
        if data and not data.guild_task then
            data.guild_task = {}
        end
    end
end

function GuildTask.Start()
    -- 保持接口兼容
end

--- 获取宗门每周活跃宝箱配置（复用 PeriodAward.xlsx type == 3）
---@return table
function GuildTask.GetWeeklyChestConfigs()
    local list = {}
    local tbl = GameCfg and GameCfg.PeriodAward
    if not tbl then
        return list
    end
    for _, row in pairs(tbl) do
        if type(row) == "table" and row.type == 3 then
            list[#list + 1] = row
        end
    end
    table.sort(list, function(a, b) return (a.award_target or 0) < (b.award_target or 0) end)
    return list
end

--- 按 award_id 查找宗门周活跃宝箱配置（校验 type == 3）
---@param award_id integer
---@return table|nil cfg
---@return integer|nil bit_index (0-based)
function GuildTask.GetWeeklyChestById(award_id)
    local list = GuildTask.GetWeeklyChestConfigs()
    for idx, row in ipairs(list) do
        if row.id == award_id then
            return row, idx - 1
        end
    end
    return nil, nil
end

local GuildDef = require("common.def.GuildDef")

--- 从 15 条宗门每日差事池中加权抽取指定数量（排除 exclude_ids；支持限制强社交任务每日最多 1 条）
---@param exclude_ids table
---@param account_lv integer
---@param forbid_hard_social? boolean
---@return table|nil
function GuildTask.DrawOneMission(exclude_ids, account_lv, forbid_hard_social)
    local tbl = GameCfg and GameCfg.GuildDailyMissionConfig
    if not tbl then
        return nil
    end
    local pool = {}
    local total_w = 0
    for _, row in pairs(tbl) do
        if type(row) == "table"
            and (not exclude_ids or not exclude_ids[row.id])
            and (account_lv or 1) >= (row.unlock_level or 1)
            and (not forbid_hard_social or not GuildDef.IsHardSocialMission(row.id)) then
            local w = math.max(1, row.weight or 100)
            pool[#pool + 1] = { row = row, w = w }
            total_w = total_w + w
        end
    end
    if #pool == 0 or total_w <= 0 then
        return nil
    end
    local r = math.random(1, total_w)
    local acc = 0
    for _, item in ipairs(pool) do
        acc = acc + item.w
        if r <= acc then
            return item.row
        end
    end
    return pool[1].row
end

return GuildTask

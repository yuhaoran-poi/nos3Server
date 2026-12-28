--[[
* @file : GuildTreasury.lua
* @brief : V9.0 宗门金库与每日6品类无放回随机捐献轮换
]]

local common = require "common"
local GuildDef = require "common.def.GuildDef"
local GameCfg = common.GameCfg

---@type guild_context
local context = ...
local scripts = context and context.scripts or nil

---@class GuildTreasury
local GuildTreasury = {}

local DONATE_CAT_COUNT = 6

local function shuffle_cats(prev_cat)
    local order = {}
    for i = 1, DONATE_CAT_COUNT do
        order[i] = i
    end
    for i = #order, 2, -1 do
        local j = math.random(1, i)
        order[i], order[j] = order[j], order[i]
    end
    -- 确保新一轮首日不与前一日重复
    if prev_cat and order[1] == prev_cat and #order > 1 then
        order[1], order[#order] = order[#order], order[1]
    end
    return order
end

function GuildTreasury.Init()
    -- 保持接口兼容
end

function GuildTreasury.Start()
    -- 保持接口兼容
end

--- 确保单宗每日材料捐献品类已按 UTC+8 06:00 刷新（6品类无放回洗牌）
---@param info table
---@param now_ts? integer
---@return integer daily_cat_id
---@return boolean changed
function GuildTreasury.EnsureDailyDonateCategory(info, now_ts)
    local today = GuildDef.GetDayId(now_ts)
    if info.daily_donate_day_id == today
        and info.daily_donate_cat_id
        and info.daily_donate_cat_id >= 1
        and info.daily_donate_cat_id <= DONATE_CAT_COUNT then
        return info.daily_donate_cat_id, false
    end

    local prev_cat = info.daily_donate_cat_id
    if not info.donate_cycle_order or #info.donate_cycle_order == 0 then
        info.donate_cycle_order = shuffle_cats(prev_cat)
    end
    local next_cat = table.remove(info.donate_cycle_order, 1)
    if not next_cat or next_cat < 1 or next_cat > DONATE_CAT_COUNT then
        info.donate_cycle_order = shuffle_cats(prev_cat)
        next_cat = table.remove(info.donate_cycle_order, 1)
    end
    info.daily_donate_cat_id = next_cat
    info.daily_donate_day_id = today
    return next_cat, true
end

--- 获取某品类对应的4档材料捐献配置
---@param cat_id integer
---@return table
function GuildTreasury.GetDonateRecipesByCategory(cat_id)
    local out = {}
    local tbl = GameCfg and GameCfg.GuildDonateConfig
    if not tbl then
        return out
    end
    for _, row in pairs(tbl) do
        if row.donate_type == 1 and row.rotation_group == cat_id then
            out[#out + 1] = row
        end
    end
    table.sort(out, function(a, b) return (a.tier or 0) < (b.tier or 0) end)
    return out
end

--- 检查5栋建筑是否全部满级
---@param info table
---@return boolean
function GuildTreasury.AreAllBuildingsMaxed(info)
    local blds = info.buildings or {}
    for b = 1, 5 do
        if (blds[b] or 1) < GuildDef.GetBuildingMaxLevel(b) then
            return false
        end
    end
    return true
end

--- 入账宗门资金（5栋全满后自动转入 reserve_fund 储备金池）
---@param info table
---@param amount integer
---@return integer added_fund
---@return integer added_reserve
function GuildTreasury.AddFund(info, amount)
    local add = math.max(0, math.floor(amount or 0))
    if add == 0 then
        return 0, 0
    end
    if GuildTreasury.AreAllBuildingsMaxed(info) then
        info.reserve_fund = (info.reserve_fund or 0) + add
        return 0, add
    end
    info.fund = (info.fund or 0) + add
    return add, 0
end

return GuildTreasury

local GuildDef = require("common.def.GuildDef")
local GuildEnum = require("common.Enum.GuildEnum")

---@type guild_context
local context = ...
local scripts = context.scripts

---@class GuildShop
local GuildShop = {}

function GuildShop.Init()
    return true
end

function GuildShop.Start()
    return true
end

--- 返回本宗百宝阁实时等级、解锁阶位、折扣万分比与限购扩容档
--- (商品个人限购记录存玩家 user_guild_ext，换宗不重置)
---@return table
function GuildShop.GetShopMeta()
    local info = scripts.GuildModel.GetGuildInfoDB()
    local treasure_lv = 1
    if info and info.buildings then
        treasure_lv = info.buildings[GuildEnum.EGuildBuildingType.eGB_Treasure] or 1
    end
    local cfg = GuildDef.GetBuildingCfg(GuildEnum.EGuildBuildingType.eGB_Treasure, treasure_lv)
    local unlock_tier = (cfg and cfg.param1) or 1
    local discount_bp = (cfg and cfg.param2) or math.floor(treasure_lv / 2) * 100
    local quota_tier = (cfg and cfg.param3) or ((treasure_lv >= 20) and 2 or ((treasure_lv >= 10) and 1 or 0))
    return {
        treasure_lv = treasure_lv,
        unlock_tier = unlock_tier,
        discount_bp = discount_bp,
        quota_tier = quota_tier,
    }
end

return GuildShop

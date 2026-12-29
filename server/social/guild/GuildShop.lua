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
    local treasure_bid = GuildEnum.EGuildBuildingType.eGB_Treasure -- V12.0: 2=百宝阁
    local treasure_lv = 1
    if info and info.buildings then
        treasure_lv = info.buildings[treasure_bid] or 1
    end
    local cfg = GuildDef.GetBuildingCfg(treasure_bid, treasure_lv)
    local unlock_tier = (cfg and cfg.param1) or 1
    -- 安全上限: 百宝阁折扣万分比严禁超过 5000 (50% 折扣)，杜绝零元购漏洞
    local discount_bp = math.max(0, math.min(5000, (cfg and cfg.param2) or 0))
    -- GuildBuildingConfig[2001..2020] 的扩容阶位配在 param1 (Lv.1~9=1, Lv.10~19=2, Lv.20=3)
    local quota_tier = math.max(0, unlock_tier - 1)
    if cfg and (cfg.param3 or 0) > quota_tier then
        quota_tier = cfg.param3
    end
    return {
        treasure_lv = treasure_lv,
        unlock_tier = unlock_tier,
        discount_bp = discount_bp,
        quota_tier = quota_tier,
    }
end

return GuildShop

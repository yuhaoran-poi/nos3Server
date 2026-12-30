local LuaExt = require "common.LuaExt"

local ItemDef = {
    ChangeReason = {
        BagMove = 1, --背包移动道具
        ItemDecompose = 2, --背包分解道具
        BagAddCapacity = 3, --背包增加容量
        GhostWearEquip = 4, --鬼宠装备道具
        GhostTakeoffEquip = 5, --鬼宠脱下道具
        GetMailAttach = 6,     --获取邮件附件
        RoleWearEquip = 7,     --角色装备道具
        RoleTakeoffEquip = 8,  --角色脱下道具
        RoleSkillUpStar = 9,   --角色升级技能星数
        RoleUpLvReward = 10,   --角色升级奖励
        RoleStudyBook = 11,    --角色学习书籍
        RoleCompositeSkill = 12, --角色合成技能
        ShopBuy = 13,            --商城购买
        TradeSale = 14,          --交易行出售
        RoleEquipLight = 15,     --角色装备开光
        GhostEquipLight = 16,    --鬼宠装备开光
        BagLight = 17,           --背包开光
        DsAddItems = 18,         --Ds增加道具
        ImageUpLv = 19,          --图鉴升级
        UseItemUpLv = 20,        --使用道具升级
        ImageUpStar = 21,        --图鉴升星
        ItemRepair = 22,         --道具修理
        ItemComposite = 23,      --道具合成
        InlayItem = 24,          --镶嵌道具
        GodsUnlock = 25,         --解锁神明
        GodsUpLv = 26,           --升级神明
        GodsBlockUnlock = 27,    --解锁神龛
        SortOutItems = 28,       --整理物品
        BattleSettle = 29,       --战斗结算
        BattleRunAway = 30,      --战斗逃跑
        GradeReward = 31,        --段位奖励
        Bill = 32,               --玩家充值
        ModNickName = 33,        --修改昵称
        TradeBuy = 34,       --交易行购买
        AuctionBuy = 35,         --拍卖行购买
        AuctionSale = 36,        --拍卖行出售
        TreasureOpen = 37,       --开宝箱
        TakeMissionReward = 38,  --领取任务奖励
        AweItemUpLv = 39,        --镇山之宝升级
        AweItemUpStar = 40,      --镇山之宝升星
        AweItemUnlock = 41,      --镇山之宝解锁
        AntiqueIdentify = 42,       -- 古董鉴定
        AntiqueShow = 43,        -- 古董展示
        GodsBurnIncense = 44,    -- 神明上香
        SeasonPassUnlock = 45,   -- 解锁赛季通行证
        SeasonPassGetReward = 46, -- 获取赛季通行证奖励
        ImageUnlock = 47,         -- 图鉴解锁
        FormulaUnlock = 48,       -- 配方解锁
        SeasonEndClear = 49,      -- 赛季结束清除
        GameStartCost = 50,       -- 游戏开始消耗
        GameModeRecover = 51,    -- 游戏模式恢复道具
        -- WearEquipment = 25,      --装备道具
        -- TakeOffEquipment = 26,   --脱下道具
        -- WearSkin = 27,           --装备皮肤
        -- ChangeEmoji = 28,        --改变emoji
        -- SkillUpStar = 29,        --升级技能星数
        -- UpLvReward = 30,         --升级奖励
        -- StudyBook = 31,          --学习书籍
        -- CompositeSkill = 32,     --合成技能
        -- SwitchSkill = 33,        --切换技能
        -- AddRole = 34,            --增加角色
        -- LightMagicItem = 35,     --角色法器开光
        -- LightDiagramsCard = 36,  --角色八卦牌开光
        -- UpLv = 37,               --升级
        -- UpStar = 38,             --升级星数
        -- InlayTabooWord = 39,     --镶嵌讳字
        RankReward = 52, --排行榜奖励
        UseItem = 53, --使用道具
        UnlockAntiquePreset = 54,   -- 解锁古董预设
        UseAntiquePreset = 55,     -- 使用古董预设
        RefreshMonsterTags = 56,  -- 刷新敌方战斗怪物词条
        DsDelItems = 57,          --Ds删除道具
        UnlockEquipScheme = 58, --解锁装备分页(灵币)
        WeekRotationReward = 59, --周天轮转活动(档位宝箱/开箱产出)
        ChosenChestOpen = 60,       --天选宝箱开箱(扣令/发物件)
        ChosenChestBuyTicket = 61,  --天选宝箱购买令(灵石兑换)
        ChosenChestGift = 62,       --天选宝箱免费领取令
        HeavenlyRewardCoinClaim = 64,  --天赏币(HeavenlyRewardCoin)累充一键领取
        GMFinishAntiqueEquip = 65,     --GM一键古董装备鉴定/开光满(测试)
        -- 灵宠系统与斗灵台(66..85)
        GhostCapture = 66,             --局内捕捉获得魂魄/灵宠
        GhostSummon = 67,              --召唤生成灵宠
        GhostUnseal = 68,              --开启封灵魂瓮
        GhostSealToUrn = 69,           --成品灵宠封灵入瓮
        GhostFeedQuality = 70,         --喂养副宠提品
        GhostFuse = 71,                --灵宠融合
        GhostLearnBook = 72,           --学习被动技能书
        GhostRestoreLife = 73,         --延寿丹恢复阴寿
        GhostDecompose = 74,           --分解灵宠/封灵魂瓮
        GhostExpandBag = 75,           --灵宠背包扩容
        GhostHallUnlock = 76,          --养灵殿解锁席位
        GhostHallIncense = 77,         --养灵殿点聚阴香
        GhostHallPatrolReward = 78,    --养灵殿领取夜游奖励
        GhostBookMerge = 79,           --被动技能书10合1大回收
        GhostRelicWear = 80,           --穿戴诡器(槽位11)
        GhostRelicTakeoff = 81,        --卸下诡器(槽位11)
        GhostRelicLight = 82,          --诡器开光/强化
        GhostBattleSettle = 83,        --对局结算灵宠寿命/奖励
        GhostGalleryHeal = 84,         --养灵殿温养回寿
        GhostArenaReward = 85,         --斗灵台单局/首晋奖励
        -- 宗门系统(86..97)
        GuildGeneral = 86,             --宗门通用操作/扣费
        GuildReward = 87,              --宗门通用奖励
        GuildCreate = 88,              --创建宗门(含回滚)
        GuildRename = 89,              --宗门改名(含回滚)
        GuildModifyBadge = 90,         --修改宗印(含回滚)
        GuildDonate = 91,              --宗门供奉/加饷
        GuildShopBuy = 92,             --宗门百宝阁兑换
        GuildAppraiseLock = 93,        --鉴宝斋锁定/解锁
        GuildAppraisePut = 94,         --鉴宝斋上架(含回滚)
        GuildAppraiseTake = 95,        --鉴宝斋取回
        GuildDivination = 96,          --灵签阁求签/重卜
        GuildWarSettle = 97,           --宗门鬼王讨伐结算
        -- PVPVE 模式(98..101)
        PvpveEntryFee = 98,            --PVPVE 入场费扣除
        PvpveRefund = 99,              --PVPVE 入场费退回
        PvpveSafeBoxTake = 100,        --[DEPRECATED] PVPVE 乾坤匣取回仓库（已改为局外纯档位管理，出局自动入库/发邮件）
        PvpveSafeBoxBuy = 101,         --PVPVE 乾坤匣解锁/续费
    },
    TabooWordInlay = {
        RoleType = 1000,
        GhostType = 1001,
    },
    LogType = {
        ChangeNum = 1,  --变更道具数量
        ChangeInfo = 2, --变更道具信息
    },
}

local defaultPBCoin = {
    coin_id = 0,
    coin_count = 0,
}

local defaultPBSkill = {
    config_id = 0,
    star = 0,
    star_fail_cnt = 0,
}

-- 通用道具数据
local defaultPBItemCommonData = {
    config_id = 0,
    uniqid = 0,
    item_count = 0,
    item_type = 0,
    trade_cnt = 0,
}

local defaultPBDurabItem = {
    cur_durability = 0,
    strong_value = 0,
    repair_strong_cnt = 0,
}

local defaultPBMagicItem = {
    cur_durability = 0,
    strong_value = 0,
    tabooword_id = 0,
    light_cnt = 0,
    repair_strong_cnt = 0,
    tags = {},
    ability_tag = {},
}

local defaultPBDiagramsCard = {
    cur_durability = 0,
    strong_value = 0,
    tabooword_id = 0,
    light_cnt = 0,
    repair_strong_cnt = 0,
    tags = {},
    ability_tag = {},
}

local defaultPBSpaceRing = {
    cur_durability = 0,
    strong_value = 0,
    tabooword_id = 0,
    light_cnt = 0,
    repair_strong_cnt = 0,
    tags = {},
    ability_tag = {},
}

local defaultPBGhostRelic = {
    cur_durability = 0,
    strong_value = 0,
    tabooword_id = 0,
    light_cnt = 0,
    repair_strong_cnt = 0,
    tags = {},
    ability_tag = {},
}

local defaultPBSealedGhost = {
    config_id = 0,
    uniqid = 0,
    quality = 1,
    life = 0,
    max_life = 0,
    trade_cnt = 0,
    is_locked = false,
    nick_name = "",
    skin_id = 0,
    nature = 0,
    unlocked_passive_slots = 6,
    inherit_rates = { health_rate = 10000, atk_rate = 10000, yangqi_rate = 10000, def_rate = 10000 },
    pet_passives = {},
    equipped_active_skills = {},
    is_variant = false,
    exp = 0,
}

-- 道具数据
local defaultPBItemData = {
    itype = 0,
    common_info =  LuaExt.const(table.copy(defaultPBItemCommonData)),
    special_info = {},
    extra_param = 0,
}

local defaultPBItemSimple = {
    config_id = 0,
    item_count = 0,
    uniqid = 0,
}

local defaultPBItemLog = {
    uid = 0,
    config_id = 0,
    old_num = 0,
    new_num = 0,
    mod_uniqid = 0,
    del_uniqids = {},
    add_uniqids = {},
    old_item_data = {},
    new_item_data = {},
    relation_roleid = 0,
    relation_ghostid = 0,
    relation_ghost_uniqid = 0,
    relation_imageid = 0,
    change_type = 0,
    change_reason = 0,
    log_ts = 0,
}

local defaultPBImage = {
    config_id = 0,
    star_level = 0,
    exp = 0,
    star_fail_cnt = 0,
}

local defaultPBSkinImage = {
    config_id = 0,
    valid_ts = 0,
}

local defaultPBCommonImageGroup = {
    common_image = {},
}

local defaultPBSkinImageGroup = {
    skin_image = {},
}

local defaultPBItemWearGroup = {
    item_wear_skin = {},
}

local defaultPBFormulaGroup = {
    formula_group = {},
}

local defaultPBUserImage = {
    item_image = {},
    magic_item_image = {},
    human_diagrams_image = {},
    ghost_diagrams_image = {},
    skin_image = {},
    space_ring_image = {},
    item_wear_skin = {},
    composite_formula = {},
    ghost_relic_image = {},
}

local defaultPBAntique = {
    quality = 0,
    price = {},
    remain_identify_num = 0,
    tags = {},
    is_fake = 0,
    identify_histroy = {},
}

local defaultAntiqueShowcase = {
    showcase_id = 0,
    box_num = 0,
    antique_show_list = {},
}

local defaultAntiqueShowcaseS = {
    antique_showcase_list = {},
    antique_preset_list = {},    -- 预设列表
    current_preset_idx = 0,      -- 当前使用的预设索引（0表示未使用）
}

local defaultPBAntiquePreset = {
    preset_idx = 0,              -- 预设索引（1-5）
    is_unlock = false,           -- 是否已解锁
    showcase_data = {},          -- 预设的展示柜数据
}

local defaultPBAweItem = {
    id = 0,
    up_level = 0,
    up_star = 0,
    bonus_attribute = {},
    buff_id = {},
    up_lv_fail_cnt = 0,
    star_lv_fail_cnt = 0,
}

--- @return PBCoin
function ItemDef.newCoin()
    return LuaExt.const(table.copy(defaultPBCoin))
end

--- @return PBSkill
function ItemDef.newSkill()
    return LuaExt.const(table.copy(defaultPBSkill))
end

--- @return PBItemCommon
function ItemDef.newItemCommonData()
    return LuaExt.const(table.copy(defaultPBItemCommonData))
end

--- @return PBDurabItem
function ItemDef.newDurabItem()
    return LuaExt.const(table.copy(defaultPBDurabItem))
end

--- @return PBMagicItem
function ItemDef.newMagicItem()
    return LuaExt.const(table.copy(defaultPBMagicItem))
end

--- @return PBDiagramsCard
function ItemDef.newDiagramsCard()
    return LuaExt.const(table.copy(defaultPBDiagramsCard))
end

--- @return PBSpaceRing
function ItemDef.newSpaceRing()
    return LuaExt.const(table.copy(defaultPBSpaceRing))
end

--- @return PBGhostRelic
function ItemDef.newGhostRelic()
    return LuaExt.const(table.copy(defaultPBGhostRelic))
end

--- @return PBSealedGhost
function ItemDef.newSealedGhost()
    return LuaExt.const(table.copy(defaultPBSealedGhost))
end

--- @return PBItemData
function ItemDef.newItemData()
    return LuaExt.const(table.copy(defaultPBItemData))
end

--- @return PBItemSimple
function ItemDef.newItemSimple()
    return LuaExt.const(table.copy(defaultPBItemSimple))
end

---@return PBItemLog
function ItemDef.newPBItemLog()
    return LuaExt.const(table.copy(defaultPBItemLog))
end

--- @return PBImage
function ItemDef.newImage()
    return LuaExt.const(table.copy(defaultPBImage))
end

--- @return PBSkinImage
function ItemDef.newSkinImage()
    return LuaExt.const(table.copy(defaultPBSkinImage))
end

--- @return PBCommonImageGroup
function ItemDef.newCommonImageGroup()
    return LuaExt.const(table.copy(defaultPBCommonImageGroup))
end

--- @return PBSkinImageGroup
function ItemDef.newSkinImageGroup()
    return LuaExt.const(table.copy(defaultPBSkinImageGroup))
end

--- @return PBItemWearGroup
function ItemDef.newItemWearGroup()
    return LuaExt.const(table.copy(defaultPBItemWearGroup))
end

--- @return PBFormulaGroup
function ItemDef.newFormulaGroup()
    return LuaExt.const(table.copy(defaultPBFormulaGroup))
end

--- @return PBUserImage
function ItemDef.newUserImage()
    return LuaExt.const(table.copy(defaultPBUserImage))
end

--- @return PBAntique
function ItemDef.newAntique()
    return LuaExt.const(table.copy(defaultPBAntique))
end

--- @return PBAntiqueShowcaseData
function ItemDef.newAntiqueShowcase()
    return LuaExt.const(table.copy(defaultAntiqueShowcase))
end

--- @return PBAntiqueShowcaseDataS
function ItemDef.newAntiqueShowcaseS()
    return LuaExt.const(table.copy(defaultAntiqueShowcaseS))
end

--- @return PBAntiquePreset
function ItemDef.newAntiquePreset(preset_idx)
    local preset = LuaExt.const(table.copy(defaultPBAntiquePreset))
    preset.preset_idx = preset_idx
    preset.is_unlock = false
    preset.showcase_data = {}
    return preset
end

--- @return PBAweItem
function ItemDef.newAweItem()
    return LuaExt.const(table.copy(defaultPBAweItem))
end

--- @return PBItemData
function ItemDef.newItemDataFromData(itemdata, itype, item_type)
    local new_data = LuaExt.const(table.copy(defaultPBItemData))
    new_data.itype = itype
    if itemdata.common_info then
        if itemdata.common_info.config_id then
            new_data.common_info.config_id = itemdata.common_info.config_id
        end
        if itemdata.common_info.uniqid then
            new_data.common_info.uniqid = itemdata.common_info.uniqid
        end
        if itemdata.common_info.item_count then
            new_data.common_info.item_count = itemdata.common_info.item_count
        end
        if itemdata.common_info.trade_cnt then
            new_data.common_info.trade_cnt = itemdata.common_info.trade_cnt
        end
        new_data.common_info.item_type = item_type
    end
    if itemdata.special_info then
        if itemdata.special_info.durab_item and next(itemdata.special_info.durab_item) ~= nil then
            new_data.special_info.durab_item = LuaExt.const(table.copy(defaultPBDurabItem))
            new_data.special_info.durab_item.cur_durability = itemdata.special_info.durab_item.cur_durability
            new_data.special_info.durab_item.strong_value = itemdata.special_info.durab_item.strong_value
            new_data.special_info.durab_item.repair_strong_cnt = itemdata.special_info.durab_item.repair_strong_cnt or 0
        end
        if itemdata.special_info.magic_item and next(itemdata.special_info.magic_item) ~= nil then
            new_data.special_info.magic_item = LuaExt.const(table.copy(defaultPBMagicItem))
            new_data.special_info.magic_item.cur_durability = itemdata.special_info.magic_item.cur_durability
            new_data.special_info.magic_item.strong_value = itemdata.special_info.magic_item.strong_value
            new_data.special_info.magic_item.tabooword_id = itemdata.special_info.magic_item.tabooword_id
            new_data.special_info.magic_item.light_cnt = itemdata.special_info.magic_item.light_cnt
            new_data.special_info.magic_item.repair_strong_cnt = itemdata.special_info.magic_item.repair_strong_cnt or 0
            new_data.special_info.magic_item.tags = itemdata.special_info.magic_item.tags
            new_data.special_info.magic_item.ability_tag = itemdata.special_info.magic_item.ability_tag
        end
        local src_diagrams = itemdata.special_info.diagrams_item or itemdata.special_info.diagrams_card
        if src_diagrams and next(src_diagrams) ~= nil then
            new_data.special_info.diagrams_item = LuaExt.const(table.copy(defaultPBDiagramsCard))
            new_data.special_info.diagrams_item.cur_durability = src_diagrams.cur_durability
            new_data.special_info.diagrams_item.strong_value = src_diagrams.strong_value
            new_data.special_info.diagrams_item.tabooword_id = src_diagrams.tabooword_id
            new_data.special_info.diagrams_item.light_cnt = src_diagrams.light_cnt
            new_data.special_info.diagrams_item.repair_strong_cnt = src_diagrams.repair_strong_cnt or 0
            new_data.special_info.diagrams_item.tags = src_diagrams.tags
            new_data.special_info.diagrams_item.ability_tag = src_diagrams.ability_tag
        end
        if itemdata.special_info.antique_item and next(itemdata.special_info.antique_item) ~= nil then
            new_data.special_info.antique_item = LuaExt.const(table.copy(defaultPBAntique))
            new_data.special_info.antique_item.quality = itemdata.special_info.antique_item.quality
            new_data.special_info.antique_item.price = itemdata.special_info.antique_item.price
            new_data.special_info.antique_item.remain_identify_num = itemdata.special_info.antique_item
                .remain_identify_num
            new_data.special_info.antique_item.tags = itemdata.special_info.antique_item.tags
            new_data.special_info.antique_item.is_fake = itemdata.special_info.antique_item.is_fake
            new_data.special_info.antique_item.identify_histroy = itemdata.special_info.antique_item.identify_histroy
        end
        if itemdata.special_info.space_ring and next(itemdata.special_info.space_ring) ~= nil then
            new_data.special_info.space_ring = LuaExt.const(table.copy(defaultPBSpaceRing))
            new_data.special_info.space_ring.cur_durability = itemdata.special_info.space_ring.cur_durability
            new_data.special_info.space_ring.strong_value = itemdata.special_info.space_ring.strong_value
            new_data.special_info.space_ring.tabooword_id = itemdata.special_info.space_ring.tabooword_id
            new_data.special_info.space_ring.light_cnt = itemdata.special_info.space_ring.light_cnt
            new_data.special_info.space_ring.repair_strong_cnt = itemdata.special_info.space_ring.repair_strong_cnt or 0
            new_data.special_info.space_ring.tags = itemdata.special_info.space_ring.tags
            new_data.special_info.space_ring.ability_tag = itemdata.special_info.space_ring.ability_tag
        end
        if itemdata.special_info.sealed_ghost and next(itemdata.special_info.sealed_ghost) ~= nil then
            new_data.special_info.sealed_ghost = table.copy(itemdata.special_info.sealed_ghost)
        end
        if itemdata.special_info.ghost_relic and next(itemdata.special_info.ghost_relic) ~= nil then
            new_data.special_info.ghost_relic = LuaExt.const(table.copy(defaultPBGhostRelic))
            new_data.special_info.ghost_relic.cur_durability = itemdata.special_info.ghost_relic.cur_durability or 0
            new_data.special_info.ghost_relic.strong_value = itemdata.special_info.ghost_relic.strong_value or 0
            new_data.special_info.ghost_relic.tabooword_id = itemdata.special_info.ghost_relic.tabooword_id or 0
            new_data.special_info.ghost_relic.light_cnt = itemdata.special_info.ghost_relic.light_cnt or 0
            new_data.special_info.ghost_relic.repair_strong_cnt = itemdata.special_info.ghost_relic.repair_strong_cnt or 0
            new_data.special_info.ghost_relic.tags = table.copy(itemdata.special_info.ghost_relic.tags or {})
            new_data.special_info.ghost_relic.ability_tag = table.copy(itemdata.special_info.ghost_relic.ability_tag or {})
        end
    end

    return new_data
end

return ItemDef
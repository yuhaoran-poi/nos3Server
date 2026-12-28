local LuaExt = require "common.LuaExt"

local GhostDef = {
    GhostDefine = {
        GhostID = { Start = 1017000, End = 1017999 },
        GhostSkin = { Start = 1070000, End = 1119999 },
    },
    PetState = {
        Idle = 0,       -- 空闲
        Battle = 1,     -- 出战中
        Gallery = 2,    -- 养灵殿中
        Dormant = 3,    -- 零寿休眠
    },
    HallMode = {
        Rest = 0,       -- 静置展示
        Heal = 1,       -- 温养回寿
        Patrol = 2,     -- 夜游差遣
    },
}

local defaultPBSimpleGhostData = {
    config_id = 0,
    skin_id = 0,
}

local defaultPBGhostInheritRates = {
    health_rate = 10000,
    atk_rate = 10000,
    yangqi_rate = 10000,
    def_rate = 10000,
}

local defaultPBGhostPassiveSkill = {
    book_item_id = 0,
    attr_group = 0,
    tier = 1,
}

local defaultPBGhostHallSlot = {
    slot_id = 0,
    ghost_uniqid = 0,
    mode = 0,
    start_ts = 0,
    last_settle_ts = 0,
    patrol_end_ts = 0,
    patrol_tier_idx = 0,
    daily_healed = 0,
    daily_incense = 0,
    daily_reset_ymd = 0,
    incense_end_ts = 0,
}

local defaultPBGhostData = {
    config_id = 0,
    uniqid = 0,
    star_level = 0,
    exp = 0,
    digrams_cards = {},
    passive_skills = {},
    active_skills = {},
    attrs = {},
    nature = 0,
    -- v2 灵宠扩展字段 (Tag 10..22)
    quality = 1,
    life = 1000,
    max_life = 1000,
    trade_cnt = 1,
    is_locked = false,
    nick_name = "",
    skin_id = 0,
    unlocked_passive_slots = 6,
    inherit_rates = LuaExt.const(table.copy(defaultPBGhostInheritRates)),
    pet_passives = {},
    equipped_active_skills = {},
    pet_state = 0,
    is_variant = false,
}

local defaultPBGhostImage = {
    config_id = 0,
    star_level = 0,
    exp = 0,
    cur_skin_id = 0,
    skin_id_list = {},
    star_fail_cnt = 0,
}

local defaultPBUserGhostDatas = {
    battle_ghost_id = 0,
    battle_ghost_uniqid = 0,
    ghost_list = {},
    ghost_image_list = {},
    mode_monster_tags = {},
    -- v2 灵宠扩展字段 (Tag 6..10)
    bag_capacity = 4,
    expand_lv = 0,
    del_ghost_uniqids = {},
    gallery_slots = {},
    unlocked_gallery_slot = 1,
}

---@return PBSimpleGhostData
function GhostDef.newSimpleGhostData()
    return LuaExt.const(table.copy(defaultPBSimpleGhostData))
end

---@return PBGhostInheritRates
function GhostDef.newInheritRates()
    return LuaExt.const(table.copy(defaultPBGhostInheritRates))
end

---@return PBGhostPassiveSkill
function GhostDef.newPassiveSkill()
    return LuaExt.const(table.copy(defaultPBGhostPassiveSkill))
end

---@return PBGhostHallSlot
function GhostDef.newGhostHallSlot(slot_id)
    local slot = LuaExt.const(table.copy(defaultPBGhostHallSlot))
    slot.slot_id = slot_id or 0
    return slot
end

---@return PBGhostData
function GhostDef.newGhostData()
    local data = LuaExt.const(table.copy(defaultPBGhostData))
    data.inherit_rates = GhostDef.newInheritRates()
    return data
end

---@return PBGhostImage
function GhostDef.newGhostImage()
    return LuaExt.const(table.copy(defaultPBGhostImage))
end

---@return PBUserGhostDatas
function GhostDef.newUserGhostDatas()
    return LuaExt.const(table.copy(defaultPBUserGhostDatas))
end

return GhostDef

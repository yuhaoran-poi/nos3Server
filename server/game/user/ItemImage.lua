local moon = require "moon"
local common = require "common"
local uuid = require "uuid"
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ItemDefine = require("common.logic.ItemDefine")
local CommonCfgDef = require("common.def.CommonCfgDef")
local MissionDef = require("common.def.MissionDef")

---@type user_context
local context = ...
local scripts = context.scripts

-- local ItemImageDefine = {
--     ItemImageID = { Start = 1017000, End = 1017999 },
--     ItemImageSkin = { Start = 1070000, End = 1119999 },
-- }

---@class ItemImage
local ItemImage = {}
local row_missing_in_db = false

function ItemImage.Init()
    row_missing_in_db = false
    --加载全部图鉴数据
    local itemImageinfos, row_not_found = ItemImage.LoadItemImages()
    if itemImageinfos then
        scripts.UserModel.SetItemImages(itemImageinfos)
    elseif row_not_found and not context.db_init_failed then
        row_missing_in_db = true
    end

    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        itemImages = ItemDef.newUserImage()
        scripts.UserModel.SetItemImages(itemImages)
    end
end

function ItemImage.Start(isnew)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return false
    end

    if isnew then
        local init_cfg = GameCfg.Init[1]
        if init_cfg then
            for _, init_add_id in pairs(init_cfg.collection) do
                ItemImage.AddItemImage(init_add_id, {}, true)
            end
        end

        local change_fields = {
            all = true,
        }
        ItemImage.SaveItemImagesNow(change_fields)
    elseif row_missing_in_db then
        -- 兜底自愈：若老号在 itemimages_copy1 缺行，补插完整初始行，防止后续单列 UPDATE 匹配 0 行静默丢档
        moon.warn("ItemImage.Start: itemimages_copy1 row missing, auto-inserting initial row, uid=", context.uid)
        ItemImage.SaveItemImagesNow({ all = true })
    end
end

function ItemImage.SaveItemImagesNow(change_fields)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return false
    end

    if row_missing_in_db then
        change_fields = { all = true }
    end

    local success = Database.saveuseritemimage(context.addr_db_user, context.uid, itemImages, change_fields)
    if change_fields and change_fields.all then
        row_missing_in_db = false
    end
    return success
end

function ItemImage.LoadItemImages()
    local itemImageinfos, db_err, row_not_found = Database.loaduseritemimage(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return itemImageinfos, row_not_found
end

function ItemImage.SaveAndSync(config_ids, composite_formula_ids)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return false
    end

    local update_msg = {
        update_images = {},
    }
    local change_fields = {}
    
    if config_ids then
        for _, config_id in pairs(config_ids) do
            local item_type = ItemDefine.GetItemType(config_id)
            if item_type == ItemDefine.EItemSmallType.MagicItem then
                if itemImages.magic_item_image[config_id] then
                    if not update_msg.update_images.magic_item_image then
                        update_msg.update_images.magic_item_image = {}
                    end
                    update_msg.update_images.magic_item_image[config_id] = itemImages.magic_item_image[config_id]
                    change_fields.magic_item_image = true
                end
            elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
                if itemImages.human_diagrams_image[config_id] then
                    if not update_msg.update_images.human_diagrams_image then
                        update_msg.update_images.human_diagrams_image = {}
                    end
                    update_msg.update_images.human_diagrams_image[config_id] = itemImages.human_diagrams_image
                        [config_id]
                    change_fields.human_diagrams_image = true
                end
            elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
                if itemImages.ghost_diagrams_image[config_id] then
                    if not update_msg.update_images.ghost_diagrams_image then
                        update_msg.update_images.ghost_diagrams_image = {}
                    end
                    update_msg.update_images.ghost_diagrams_image[config_id] = itemImages.ghost_diagrams_image
                        [config_id]
                    change_fields.ghost_diagrams_image = true
                end
            elseif item_type == ItemDefine.EItemSmallType.RoleSkin
                or item_type == ItemDefine.EItemSmallType.GhostSkin
                or item_type == ItemDefine.EItemSmallType.ItemSkin
                or item_type == ItemDefine.EItemSmallType.HeadSkin
                or item_type == ItemDefine.EItemSmallType.HeadFrameSkin
                or item_type == ItemDefine.EItemSmallType.TitleSkin then
                if not update_msg.update_images.skin_image then
                    update_msg.update_images.skin_image = {}
                end
                update_msg.update_images.skin_image[config_id] = itemImages.skin_image[config_id]
                change_fields.skin_image = true
            elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
                if itemImages.space_ring_image[config_id] then
                    if not update_msg.update_images.space_ring_image then
                        update_msg.update_images.space_ring_image = {}
                    end
                    update_msg.update_images.space_ring_image[config_id] = itemImages.space_ring_image[config_id]
                    change_fields.space_ring_image = true
                end
            elseif item_type == ItemDefine.EItemSmallType.GhostRelic then
                if not itemImages.ghost_relic_image then
                    itemImages.ghost_relic_image = {}
                end
                if itemImages.ghost_relic_image[config_id] then
                    if not update_msg.update_images.ghost_relic_image then
                        update_msg.update_images.ghost_relic_image = {}
                    end
                    update_msg.update_images.ghost_relic_image[config_id] = itemImages.ghost_relic_image[config_id]
                    change_fields.ghost_relic_image = true
                end
            else
                if itemImages.item_image[config_id] then
                    if not update_msg.update_images.item_image then
                        update_msg.update_images.item_image = {}
                    end
                    update_msg.update_images.item_image[config_id] = itemImages.item_image[config_id]
                    change_fields.item_image = true
                end
            end
        end
    end
    
    if composite_formula_ids then
        for _, cid in pairs(composite_formula_ids) do
            if itemImages.composite_formula[cid] then
                if not update_msg.update_images.composite_formula then
                    update_msg.update_images.composite_formula = {}
                end
                update_msg.update_images.composite_formula[cid] = itemImages.composite_formula[cid]
                change_fields.composite_formula = true
            end
        end
    end

    context.S2C(context.net_id, CmdCode["PBImageUpdateSyncCmd"], update_msg, 0)

    ItemImage.SaveItemImagesNow(change_fields)
end

function ItemImage.GetSkinTypeCnt(itemImages)
    if not itemImages then
        itemImages = scripts.UserModel.GetItemImages()
        if not itemImages then
            return 0, 0
        end
    end

    if not itemImages.skin_image then
        return 0, 0
    end

    local role_cnt, item_cnt = 0, 0
    for config_id, skin in pairs(itemImages.skin_image) do
        if skin.valid_ts == 0 then
            local item_type = ItemDefine.GetItemType(config_id)
            if item_type == ItemDefine.EItemSmallType.RoleSkin then
                role_cnt = role_cnt + 1
            elseif item_type == ItemDefine.EItemSmallType.ItemSkin then
                item_cnt = item_cnt + 1
            end
        end
    end
    return role_cnt, item_cnt
end

-- map<int32, PBImage> item_image				= 1;	//道具图鉴	有key则执行覆盖
-- map<int32, PBImage> magic_item_image		= 2;	//法器图鉴	有key则执行覆盖
-- map<int32, PBImage> human_diagrams_image	= 3;	//角色八卦牌图鉴	有key则执行覆盖
-- map<int32, PBImage> ghost_diagrams_image	= 4;	//鬼宠八卦牌图鉴	有key则执行覆盖
-- map<int32, PBSkinImage> skin_image            = 5;    //皮肤动作表情图鉴    有key则执行覆盖
-- map<int32, PBImage> space_ring_image       = 6;    //空间戒指图鉴    有key则执行覆盖
function ItemImage.AddItemImage(config_id, change_image_ids, use_item)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return ErrorCode.ServerInternalError
    end

    local item_type = ItemDefine.GetItemType(config_id)
    if item_type == ItemDefine.EItemSmallType.MagicItem then
        if not itemImages.magic_item_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.magic_item_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
        if not itemImages.human_diagrams_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.human_diagrams_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
        if not itemImages.ghost_diagrams_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.ghost_diagrams_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    elseif (item_type == ItemDefine.EItemSmallType.RoleSkin
            or item_type == ItemDefine.EItemSmallType.GhostSkin
            or item_type == ItemDefine.EItemSmallType.ItemSkin
            or item_type == ItemDefine.EItemSmallType.HeadSkin
            or item_type == ItemDefine.EItemSmallType.HeadFrameSkin
            or item_type == ItemDefine.EItemSmallType.TitleSkin) and use_item then
        if not itemImages.skin_image[config_id] or itemImages.skin_image[config_id].valid_ts ~= 0 then
            local itemImage_info = ItemDef.newSkinImage()
            itemImage_info.config_id = config_id
            itemImages.skin_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
            if item_type == ItemDefine.EItemSmallType.GhostSkin and scripts.Ghost and scripts.Ghost.UnlockGhostSkin then
                scripts.Ghost.UnlockGhostSkin(config_id, true)
            end
        else
            return ErrorCode.ItemImageExist
        end
    elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
        if not itemImages.space_ring_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.space_ring_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    elseif item_type == ItemDefine.EItemSmallType.GhostRelic then
        if not itemImages.ghost_relic_image then
            itemImages.ghost_relic_image = {}
        end
        if not itemImages.ghost_relic_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.ghost_relic_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    elseif item_type == ItemDefine.EItemSmallType.PlayItem
        or item_type == ItemDefine.EItemSmallType.DurabItem
        or item_type == ItemDefine.EItemSmallType.Tool then
        if not itemImages.item_image[config_id] then
            local itemImage_info = ItemDef.newImage()
            itemImage_info.config_id = config_id
            itemImages.item_image[config_id] = itemImage_info

            table.insert(change_image_ids, config_id)
        else
            return ErrorCode.ItemImageExist
        end
    else
        return ErrorCode.ItemNotExist
    end

    -- 触发皮肤解锁任务(攒批触发, 仅一次任务同步)
    local condition_list = {}
    -- 按皮肤类型解锁总数（Skin表type字段）
    local skin_cfg = GameCfg.Skin[config_id]
    if skin_cfg and skin_cfg.type then
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.UNLOCK_SKIN_CNT,
            params = { skin_cfg.type },
            change_cnt = 1,
        })
    end

    if item_type == ItemDefine.EItemSmallType.RoleSkin then
        -- 角色皮肤数量
        local now_cnt, _ = ItemImage.GetSkinTypeCnt(itemImages)
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.UNLOCK_ROLE_SKIN_CNT,
            params = {},
            change_cnt = now_cnt,
        })
        -- 指定皮肤解锁
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.UNLOCK_ROLE_SKIN,
            params = { config_id },
            change_cnt = 1,
        })
    elseif item_type == ItemDefine.EItemSmallType.ItemSkin then
        -- 道具皮肤数量
        local _, now_cnt = ItemImage.GetSkinTypeCnt(itemImages)
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.UNLOCK_ITEM_SKIN_CNT,
            params = {},
            change_cnt = now_cnt,
        })
    end
    if table.size(condition_list) > 0 then
        scripts.Mission.TriggerConditionList(condition_list, nil, true)
    end
    return ErrorCode.None
end

function ItemImage.AddItemImageValidtime(config_id, change_image_ids, use_item, valid_ts)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return ErrorCode.ServerInternalError
    end

    local item_type = ItemDefine.GetItemType(config_id)
    if (item_type == ItemDefine.EItemSmallType.RoleSkin
            or item_type == ItemDefine.EItemSmallType.GhostSkin
            or item_type == ItemDefine.EItemSmallType.ItemSkin
            or item_type == ItemDefine.EItemSmallType.HeadSkin
            or item_type == ItemDefine.EItemSmallType.HeadFrameSkin
            or item_type == ItemDefine.EItemSmallType.TitleSkin) and use_item then
        if itemImages.skin_image[config_id] and itemImages.skin_image[config_id].valid_ts == 0 then
            return ErrorCode.ItemImageExist
        else
            local now_ts = moon.time()
            if not itemImages.skin_image[config_id] then
                local itemImage_info = ItemDef.newSkinImage()
                itemImage_info.config_id = config_id
                itemImage_info.valid_ts = now_ts + valid_ts
                itemImages.skin_image[config_id] = itemImage_info
            else
                if now_ts >= itemImages.skin_image[config_id].valid_ts then
                    itemImages.skin_image[config_id].valid_ts = now_ts + valid_ts
                else
                    itemImages.skin_image[config_id].valid_ts = itemImages.skin_image[config_id].valid_ts + valid_ts
                end
            end

            table.insert(change_image_ids, config_id)
            if item_type == ItemDefine.EItemSmallType.GhostSkin and scripts.Ghost and scripts.Ghost.UnlockGhostSkin then
                scripts.Ghost.UnlockGhostSkin(config_id, true)
            end
        end
    else
        return ErrorCode.ItemNotExist
    end

    return ErrorCode.None
end

function ItemImage.GetImage(config_id)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return false
    end

    local item_type = ItemDefine.GetItemType(config_id)
    if item_type == ItemDefine.EItemSmallType.MagicItem then
        return itemImages.magic_item_image[config_id], item_type
    elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
        return itemImages.human_diagrams_image[config_id], item_type
    elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
        return itemImages.ghost_diagrams_image[config_id], item_type
    elseif item_type == ItemDefine.EItemSmallType.RoleSkin
        or item_type == ItemDefine.EItemSmallType.GhostSkin
        or item_type == ItemDefine.EItemSmallType.ItemSkin
        or item_type == ItemDefine.EItemSmallType.HeadSkin
        or item_type == ItemDefine.EItemSmallType.HeadFrameSkin
        or item_type == ItemDefine.EItemSmallType.TitleSkin then
        return itemImages.skin_image[config_id], item_type
    elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
        return itemImages.space_ring_image[config_id], item_type
    elseif item_type == ItemDefine.EItemSmallType.GhostRelic then
        return itemImages.ghost_relic_image and itemImages.ghost_relic_image[config_id] or nil, item_type
    else
        return itemImages.item_image[config_id], item_type
    end
end

function ItemImage.CheckImageValid(config_id)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return false
    end

    local item_type = ItemDefine.GetItemType(config_id)
    if item_type == ItemDefine.EItemSmallType.MagicItem then
        if not itemImages.magic_item_image[config_id] then
            return false
        end
        return true
    elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
        if not itemImages.human_diagrams_image[config_id] then
            return false
        end
        return true
    elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
        if not itemImages.ghost_diagrams_image[config_id] then
            return false
        end
        return true
    elseif item_type == ItemDefine.EItemSmallType.RoleSkin
        or item_type == ItemDefine.EItemSmallType.GhostSkin
        or item_type == ItemDefine.EItemSmallType.ItemSkin
        or item_type == ItemDefine.EItemSmallType.HeadSkin
        or item_type == ItemDefine.EItemSmallType.HeadFrameSkin
        or item_type == ItemDefine.EItemSmallType.TitleSkin then
        if not itemImages.skin_image[config_id] then
            return false
        end
        if itemImages.skin_image[config_id].valid_ts == 0 then
            return true
        end
        if itemImages.skin_image[config_id].valid_ts > moon.time() then
            return true
        end
        return false
    elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
        if not itemImages.space_ring_image[config_id] then
            return false
        end
        return true
    elseif item_type == ItemDefine.EItemSmallType.GhostRelic then
        if not itemImages.ghost_relic_image or not itemImages.ghost_relic_image[config_id] then
            return false
        end
        return true
    else
        return false
    end
end

function ItemImage.UpLvImage(config_id, add_exp)
    local image_data, item_type = ItemImage.GetImage(config_id)
    if not image_data then
        return ErrorCode.ItemNotExist
    end

    local function get_sorted_lv_rows(up_exp_cfgs)
        local keys = {}
        for k, _ in pairs(up_exp_cfgs or {}) do
            local nk = tonumber(k)
            if nk then
                table.insert(keys, nk)
            end
        end
        table.sort(keys)
        return keys
    end

    local function check_add_exp(up_exp_cfgs, exps, remain_exp, quality)
        local exp_key = "exp" .. (quality)
        local allexp_key = "allexp" .. (quality)
        local cost_key = "cost" .. (quality)

        local lv_keys = get_sorted_lv_rows(up_exp_cfgs)
        local sim_exp = image_data.exp or 0
        local prev_allexp = 0
        for idx, lv in ipairs(lv_keys) do
            local cfg = up_exp_cfgs[lv]
            if not cfg or cfg[exp_key] == nil or cfg[allexp_key] == nil or cfg[cost_key] == nil then
                return remain_exp
            end
            local cur_allexp = cfg[allexp_key] or 0
            -- 第1级门槛为0，2级起必须严格递增；若出现0或不再递增代表已超过该品质最大等级上限(如白品10级封顶)
            if idx >= 2 and cur_allexp <= prev_allexp then
                break
            end
            prev_allexp = cur_allexp
            if cur_allexp > sim_exp and remain_exp > 0 then
                local cost_id = cfg[cost_key] or 0
                if cost_id <= 0 then
                    break
                end
                local seg_cap = cur_allexp - sim_exp
                local can_add = math.min(seg_cap, remain_exp)
                exps[cost_id] = (exps[cost_id] or 0) + can_add
                sim_exp = sim_exp + can_add
                remain_exp = remain_exp - can_add
                if remain_exp <= 0 then
                    remain_exp = 0
                    break
                end
            end
        end

        return remain_exp
    end

    -- 检索加经验配置
    local exps = {}
    local remain_exp = add_exp
    local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    if not uniqitem_cfg then
        local item_cfg = GameCfg.Item[config_id]
        if not item_cfg then
            return ErrorCode.ConfigError
        end

        if item_cfg.lvup and item_cfg.lvup == 1
            and item_cfg.table_lvup and item_cfg.type2 then
            local up_exp_cfgs = GameCfg[item_cfg.table_lvup]
            if up_exp_cfgs then
                remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, item_cfg.type2)
            end
        end
    else
        if uniqitem_cfg.lvup and uniqitem_cfg.lvup == 1
            and uniqitem_cfg.table_lvup and uniqitem_cfg.type2 then
            local up_exp_cfgs = GameCfg[uniqitem_cfg.table_lvup]
            if up_exp_cfgs then
                remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, uniqitem_cfg.type2)
            end
        end
    end

    -- if item_type == ItemDefine.EItemSmallType.MagicItem then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.MagicItemUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, uniqitem_cfg.type2)
    --     end
    -- elseif item_type == ItemDefine.EItemSmallType.PlayItem then
    --     local item_cfg = GameCfg.Item[config_id]
    --     if not item_cfg or not item_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.GamePropUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, item_cfg.type2)
    --     end
    -- elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.BaGuaBrandUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, uniqitem_cfg.type2)
    --     end
    -- elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.GhostEquipmentUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, 0)
    --     end
    -- elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.SpaceRingUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, uniqitem_cfg.type2)
    --     end
    -- elseif item_type == ItemDefine.EItemSmallType.DurabItem then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError
    --     end
    --     local up_exp_cfgs = GameCfg.GamePropUpLv
    --     if up_exp_cfgs then
    --         remain_exp = check_add_exp(up_exp_cfgs, exps, remain_exp, uniqitem_cfg.type2)
    --     end
    -- end

    if remain_exp > 0 or table.size(exps) <= 0 then
        return ErrorCode.ItemMaxExp
    end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    for id, count in pairs(exps) do
        local cur_cfg = GameCfg.UpLvCostIDMapping[id]
        if not cur_cfg or not cur_cfg.cost or not cur_cfg.cnt then
            return ErrorCode.ItemUpLvCostNotExist
        end

        ItemDefine.GetItemsFromCfg(cur_cfg.cost, (count / cur_cfg.cnt), true, cost_items, cost_coins)
    end

    -- 检查资源是否足够
    local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_code_items ~= ErrorCode.None then
        return err_code_items
    end
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        return err_code_coins
    end

    -- 增加经验
    local new_exp = image_data.exp + add_exp
    image_data.exp = new_exp

    -- 扣除消耗
    local change_log = {}
    local err_code_del = ErrorCode.None
    if table.size(cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end
    if table.size(cost_coins) > 0 then
        err_code_del = scripts.Bag.DealCoins(cost_coins, change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end

    -- 触发装备强化任务(攒批触发, 仅一次任务同步)
    local eqp_cfg = GameCfg.UniqueItem[config_id]
    if not eqp_cfg then
        eqp_cfg = GameCfg.Item[config_id]
    end
    if eqp_cfg and eqp_cfg.type2 then
        local eqp_type = eqp_cfg.type1 or 0
        local condition_list = {
            { cond_id = MissionDef.EConditionIds.STRENGTHEN_EQP_CNT, params = { eqp_cfg.type2, eqp_type }, change_cnt = 1 },
        }
        if eqp_cfg.table_lvup then
            local up_exp_cfgs = GameCfg[eqp_cfg.table_lvup]
            if up_exp_cfgs then
                local allexp_key = "allexp" .. eqp_cfg.type2
                -- 门槛必须严格递增才计入等级: 防御配表"空行导出为0"的占位行
                -- (如SpaceRingUpLv的allexp2只配到30级, 31~50行allexp2=0, 0<=exp恒真
                --  会被误计入导致等级/成就进度虚高; 0不大于前一门槛, 永不计入)
                local cur_level = 0
                local last_allexp = -1
                for _, lv in ipairs(get_sorted_lv_rows(up_exp_cfgs)) do
                    local cfg = up_exp_cfgs[lv]
                    local allexp = cfg and cfg[allexp_key]
                    if allexp and allexp > last_allexp then
                        if allexp <= image_data.exp then
                            cur_level = cur_level + 1
                            last_allexp = allexp
                        else
                            break
                        end
                    elseif last_allexp >= 0 then
                        break
                    end
                end
                if cur_level > 0 then
                    table.insert(condition_list, {
                        cond_id = MissionDef.EConditionIds.EQP_MAX_LEVEL,
                        params = { eqp_cfg.type2, eqp_type },
                        change_cnt = cur_level,
                    })
                end
            end
        end
        scripts.Mission.TriggerConditionList(condition_list, nil, true)
    end

    return ErrorCode.None, change_log
end

function ItemImage.CheckUseItemUpLv(config_id, exp_id, up_exp_total, item_exps)
    local image_data, item_type = ItemImage.GetImage(config_id)
    if not image_data then
        return ErrorCode.ItemNotExist, 0, {}
    end

    -- local function check_add_exp(up_exp_cfgs, cur_exp, after_up_exp)
    --     for _, cfg in pairs(up_exp_cfgs) do
    --         if image_data.exp < cfg.allexp and after_up_exp >= cfg.allexp then
    --             if cfg.cost ~= exp_id then
    --                 return ErrorCode.ConfigError
    --             end
    --         end

    --         if after_up_exp < cfg.allexp then
    --             return ErrorCode.None
    --         end
    --     end

    --     return ErrorCode.ItemMaxExp
    -- end
    local function check_add_exp(up_exp_cfgs, cur_exp, after_up_exp, quality)
        local allexp_key = "allexp" .. (quality)
        local cost_key = "cost" .. (quality)

        local lv_keys = {}
        for k, _ in pairs(up_exp_cfgs or {}) do
            local nk = tonumber(k)
            if nk then
                table.insert(lv_keys, nk)
            end
        end
        table.sort(lv_keys)

        local success = false
        local max_exp = 0
        for idx, lv in ipairs(lv_keys) do
            local cfg = up_exp_cfgs[lv]
            if not cfg or cfg[allexp_key] == nil or cfg[cost_key] == nil then
                return ErrorCode.ConfigError, 0, {}
            end
            local cur_allexp = cfg[allexp_key] or 0
            -- 2级起若门槛不再严格递增(为0占位行)，代表已达该品质等级封顶
            if idx >= 2 and cur_allexp <= max_exp then
                break
            end
            if cur_exp < cur_allexp then
                if cfg[cost_key] ~= exp_id then
                    return ErrorCode.ConfigError, 0, {}
                end
                if after_up_exp <= cur_allexp then
                    success = true
                    max_exp = cur_allexp
                    break
                end
            end
            max_exp = cur_allexp
        end
        if max_exp <= 0 or cur_exp >= max_exp then
            return ErrorCode.ItemMaxExp, 0, {}
        end
        if success then
            local cost_items = {}
            for cost_id, exp_num in pairs(item_exps) do
                cost_items[cost_id] = {
                    id = cost_id,
                    count = -exp_num.num,
                    pos = 0,
                }
            end
            return ErrorCode.None, up_exp_total, cost_items
        end

        local cost_items = {}
        local need_exp = max_exp - cur_exp
        if need_exp > 0 then
            for cost_id, exp_num in pairs(item_exps) do
                local need_num = math.ceil(need_exp / exp_num.exp_cnt)
                need_num = math.min(need_num, exp_num.num)
                cost_items[cost_id] = {
                    id = cost_id,
                    count = -need_num,
                    pos = 0,
                }
                need_exp = need_exp - need_num * exp_num.exp_cnt
                if need_exp <= 0 then
                    break
                end
            end
        end

        return ErrorCode.None, max_exp - cur_exp, cost_items
    end

    local after_up_exp = image_data.exp + up_exp_total
    local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    if not uniqitem_cfg then
        local item_cfg = GameCfg.Item[config_id]
        if not item_cfg then
            return ErrorCode.ConfigError, 0, {}
        end

        if item_cfg.lvup and item_cfg.lvup == 1
            and item_cfg.table_lvup and item_cfg.type2 then
            local up_exp_cfgs = GameCfg[item_cfg.table_lvup]
            if up_exp_cfgs then
                return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, item_cfg.type2)
            end
        end
    else
        if uniqitem_cfg.lvup and uniqitem_cfg.lvup == 1
            and uniqitem_cfg.table_lvup and uniqitem_cfg.type2 then
            local up_exp_cfgs = GameCfg[uniqitem_cfg.table_lvup]
            if up_exp_cfgs then
                return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, uniqitem_cfg.type2)
            end
        end
    end

    -- if item_type == ItemDefine.EItemSmallType.MagicItem then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError, 0, {}
    --     end
    --     local up_exp_cfgs = GameCfg.MagicItemUpLv
    --     return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, uniqitem_cfg.type2)
    -- elseif item_type == ItemDefine.EItemSmallType.PlayItem then
    --     local item_cfg = GameCfg.Item[config_id]
    --     if not item_cfg or not item_cfg.type2 then
    --         return ErrorCode.ConfigError, 0, {}
    --     end
    --     local up_exp_cfgs = GameCfg.GamePropUpLv
    --     return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, item_cfg.type2)
    -- elseif item_type == ItemDefine.EItemSmallType.HumanDiagrams then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError, 0, {}
    --     end
    --     local up_exp_cfgs = GameCfg.BaGuaBrandUpLv
    --     return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, uniqitem_cfg.type2)
    -- elseif item_type == ItemDefine.EItemSmallType.GhostDiagrams then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError, 0, {}
    --     end
    --     local up_exp_cfgs = GameCfg.GhostEquipmentUpLv
    --     return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, 0)
    -- elseif item_type == ItemDefine.EItemSmallType.SpaceRing then
    --     local uniqitem_cfg = GameCfg.UniqueItem[config_id]
    --     if not uniqitem_cfg or not uniqitem_cfg.type2 then
    --         return ErrorCode.ConfigError, 0, {}
    --     end
    --     local up_exp_cfgs = GameCfg.SpaceRingUpLv
    --     return check_add_exp(up_exp_cfgs, image_data.exp, after_up_exp, uniqitem_cfg.type2)
    -- end
    
    -- image_data.exp = after_up_exp

    return ErrorCode.ConfigError, 0, {}
end

function ItemImage.UpExp(config_id, exp_cnt)
    local image_data, item_type = ItemImage.GetImage(config_id)
    if not image_data then
        return ErrorCode.ItemNotExist
    end

    image_data.exp = image_data.exp + exp_cnt

    return ErrorCode.None
end

function ItemImage.UpStarImage(config_id)
    local image_data, item_type = ItemImage.GetImage(config_id)
    if not image_data then
        return ErrorCode.ItemNotExist
    end
    
    local star_cfg = GameCfg.UpStar[image_data.config_id]
    if not star_cfg then
        moon.error("UpStar config not found, config_id = ", image_data.config_id)
        return ErrorCode.ConfigError
    end
    if image_data.star_level >= star_cfg.maxlv then
        return ErrorCode.ItemMaxStar
    end

    local cost_key = "cost" .. (image_data.star_level + 1)
    if not star_cfg[cost_key] then
        moon.error("UpStar cost not found, config_id = ", image_data.config_id, " star_level = ", image_data.star_level)
        return ErrorCode.ConfigError
    end
    local cost_cfg = star_cfg[cost_key]

    local rate_key = "rate" .. (image_data.star_level + 1)
    if not star_cfg[rate_key] then
        moon.error("UpStar rate not found, config_id = ", image_data.config_id, " star_level = ", image_data.star_level)
        return ErrorCode.ConfigError
    end
    local rate_cfg = star_cfg[rate_key]

    local add_rate_cfg = CommonCfgDef.getConf("UpStarAdditionRate")
    if not add_rate_cfg then
        moon.error("UpStarAdditionRate config not found")
        return ErrorCode.ConfigError
    end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(cost_cfg, 1, true, cost_items, cost_coins)

    -- 检查资源是否足够
    local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_code_items ~= ErrorCode.None then
        moon.error("UpStar check items not enough, err_code = ", err_code_items)
        return err_code_items
    end
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        moon.error("UpStar check coins not enough, err_code = ", err_code_coins)
        return err_code_coins
    end

    -- 扣除消耗
    local change_log = {}
    local err_code_del = ErrorCode.None
    if table.size(cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_log)
        if err_code_del ~= ErrorCode.None then
            moon.error("UpStar del items failed, err_code = ", err_code_del)
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end
    if table.size(cost_coins) > 0 then
        err_code_del = scripts.Bag.DealCoins(cost_coins, change_log)
        if err_code_del ~= ErrorCode.None then
            moon.error("UpStar deal coins failed, err_code = ", err_code_del)
            scripts.Bag.RollBackWithChange(change_log)
            return err_code_del
        end
    end

    -- 计算升星概率
    local now_rate = rate_cfg + add_rate_cfg.value * image_data.star_fail_cnt
    local random_rate = math.random(1, 10000)
    if random_rate > now_rate then
        -- 增加升星失败次数
        image_data.star_fail_cnt = image_data.star_fail_cnt + 1
        return ErrorCode.UpStarProbFail, change_log
    else
        -- 增加星星
        image_data.star_level = image_data.star_level + 1
        image_data.star_fail_cnt = 0
        -- 触发装备升星任务
        local star_cfg2 = GameCfg.UniqueItem[config_id]
        if not star_cfg2 then
            star_cfg2 = GameCfg.Item[config_id]
        end
        if star_cfg2 and star_cfg2.type2 then
            local eqp_type = star_cfg2.type1 or 0
            -- 触发装备升星任务(攒批触发, 仅一次任务同步)
            scripts.Mission.TriggerConditionList({
                { cond_id = MissionDef.EConditionIds.UPSTAR_EQP_CNT, params = { star_cfg2.type2, eqp_type }, change_cnt = 1 },
                { cond_id = MissionDef.EConditionIds.EQP_MAX_STAR, params = { star_cfg2.type2, eqp_type }, change_cnt = image_data.star_level },
            }, nil, true)
        end
        return ErrorCode.None, change_log
    end
end

function ItemImage.GetImagesInfo()
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return { errcode = ErrorCode.ServerInternalError }
    end

    return { errcode = ErrorCode.None, image_data = itemImages }
end

function ItemImage.UseItemAddImage(item_cfg, msg_data, change_image_ids)
    local err_code = ErrorCode.ItemTypeMismatch
    if item_cfg.use_type == 1
        and msg_data.use_item_cnt == 1
        and item_cfg.use_skin
        and item_cfg.use_skin > 0 then
        err_code = ItemImage.AddItemImage(item_cfg.use_skin, change_image_ids, true)
        return err_code
    elseif item_cfg.use_type == 2
        and item_cfg.use_skin
        and item_cfg.use_skin > 0
        and item_cfg.skin_time
        and item_cfg.skin_time > 0 then
        err_code = ItemImage.AddItemImageValidtime(item_cfg.use_skin, change_image_ids, true,
            item_cfg.skin_time * msg_data.use_item_cnt)
        return err_code
    elseif item_cfg.use_type == 3 then
        moon.error("UseItemAddImage: use_type = 3")
        return ErrorCode.ConfigError
    end

    return err_code
end

function ItemImage.UseUniqItemAddImage(item_cfg, msg_data, change_image_ids)
    local err_code = ErrorCode.ItemTypeMismatch
    if item_cfg.use_type == 1
        and item_cfg.use_skin
        and item_cfg.use_skin > 0 then
        err_code = ItemImage.AddItemImage(item_cfg.use_skin, change_image_ids, true)
        return err_code
    end

    return err_code
end

function ItemImage.ItemChangeSkin(item_config_id, skin_id)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return ErrorCode.ServerInternalError
    end
    if not itemImages.item_image[item_config_id] then
        return ErrorCode.ItemNotExist
    end
    if skin_id > 0 then
        if not ItemImage.CheckImageValid(skin_id) then
            return ErrorCode.ItemNotExist
        end
        local item_skin_cfg = GameCfg.ItemSkin[skin_id]
        if not item_skin_cfg or item_skin_cfg.belong ~= item_config_id then
            return ErrorCode.SkinNotMatch
        end
    end
    itemImages.item_wear_skin[item_config_id] = skin_id

    local change_fields = {
        item_wear_skin = true,
    }
    ItemImage.SaveItemImagesNow(change_fields)
    return ErrorCode.None
end

function ItemImage.GetCompositeFormula(formula_id)
    local item_images = scripts.UserModel.GetItemImages()
    if not item_images then
        return nil
    end
    if not item_images.composite_formula[formula_id] then
        return nil
    end

    return item_images.composite_formula[formula_id]
end

function ItemImage.UnlockCompositeFormula(formula_id)
    local item_images = scripts.UserModel.GetItemImages()
    if not item_images then
        return ErrorCode.ServerInternalError
    end
    if item_images.composite_formula[formula_id] then
        return ErrorCode.FormulaAlreadyUnlock
    end

    item_images.composite_formula[formula_id] = moon.time()
    return ErrorCode.None
end

function ItemImage.OtherGetImagesData()
    local item_images = scripts.UserModel.GetItemImages()
    if not item_images then
        return {}
    end

    local ret = {
        magic_item_image = item_images.magic_item_image,
        human_diagrams_image = item_images.human_diagrams_image,
        space_ring_image = item_images.space_ring_image,
        ghost_relic_image = item_images.ghost_relic_image,
    }

    return ret
end

function ItemImage.PBImageGetDataReqCmd(req)
    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return context.S2C(context.net_id, CmdCode["PBImageGetDataRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "服务器内部错误" }, req.msg_context.stub_id)
    end

    local res = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        image_data = itemImages,
    }
    return context.S2C(context.net_id, CmdCode["PBImageGetDataRspCmd"], res, req.msg_context.stub_id)
end

function ItemImage.PBImageUnLockReqCmd(req)
    -- 参数验证
    if not req.msg.uid or not req.msg.item_config_id then
        return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
        }, req.msg_context.stub_id)
    end

    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务器内部错误" }, req.msg_context.stub_id)
    end

    local unlock_cfg = GameCfg.IllustratedGuide[req.msg.item_config_id]
    if not unlock_cfg then
        return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
            code = ErrorCode.ItemNotExist,
            error = "物品不存在",
            uid = req.msg.uid,
            item_config_id = req.msg.item_config_id,
        }, req.msg_context.stub_id)
    end
    -- if unlock_cfg.unlock_lv and scripts.User.GetNowExp() < unlock_cfg.unlock_lv then
    --     return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
    --         code = ErrorCode.UpExpNotEnough,
    --         error = "等级经验不足",
    --         uid = req.msg.uid,
    --         item_config_id = req.msg.item_config_id,
    --     }, req.msg_context.stub_id)
    -- end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(unlock_cfg.unlock_cost, 1, true, cost_items, cost_coins)

    -- 检查资源是否足够
    if table.size(cost_items) > 0 then
        local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if err_code_items ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
                code = err_code_items,
                error = "物品不足",
                uid = req.msg.uid,
                item_config_id = req.msg.item_config_id,
            }, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_code_coins ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
                code = err_code_coins,
                error = "货币不足",
                uid = req.msg.uid,
                item_config_id = req.msg.item_config_id,
            }, req.msg_context.stub_id)
        end
    end

    local change_image_ids = {}
    local unlock_err_code = ItemImage.AddItemImage(req.msg.item_config_id, change_image_ids, true)
    if unlock_err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
            code = unlock_err_code,
            error = "解锁失败",
            uid = req.msg.uid,
            item_config_id = req.msg.item_config_id,
        }, req.msg_context.stub_id)
    end

    -- 扣除消耗
    local bag_change_log = {}
    local err_code_del = ErrorCode.None
    if table.size(cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
                code = err_code_del,
                error = "物品不足",
                uid = req.msg.uid,
                item_config_id = req.msg.item_config_id,
            }, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        err_code_del = scripts.Bag.DealCoins(cost_coins, bag_change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
                code = err_code_del,
                error = "货币不足",
                uid = req.msg.uid,
                item_config_id = req.msg.item_config_id,
            }, req.msg_context.stub_id)
        end
    end

    -- 保存数据
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.ImageUnlock)
    if table.size(change_image_ids) > 0 then
        ItemImage.SaveAndSync(change_image_ids)
    end

    return context.S2C(context.net_id, CmdCode.PBImageUnLockRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        item_config_id = req.msg.item_config_id,
    }, req.msg_context.stub_id)
end

function ItemImage.PBFormulaUnLockReqCmd(req)
    -- 参数验证
    if not req.msg.uid or not req.msg.formula_id then
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
        }, req.msg_context.stub_id)
    end

    local itemImages = scripts.UserModel.GetItemImages()
    if not itemImages then
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd,
            { code = ErrorCode.ServerInternalError, error = "服务器内部错误" }, req.msg_context.stub_id)
    end

    local unlock_cfg = GameCfg.Composite[req.msg.formula_id]
    if not unlock_cfg then
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
            code = ErrorCode.ConfigError,
            error = "配方不存在",
            uid = req.msg.uid,
            formula_id = req.msg.formula_id,
        }, req.msg_context.stub_id)
    end
    if unlock_cfg.unlock_lv and scripts.User.GetNowExp() < unlock_cfg.unlock_lv then
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
            code = ErrorCode.UpExpNotEnough,
            error = "等级经验不足",
            uid = req.msg.uid,
            formula_id = req.msg.formula_id,
        }, req.msg_context.stub_id)
    end

    local formula_ts = ItemImage.GetCompositeFormula(req.msg.formula_id)
    if formula_ts and formula_ts > 0 then
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
            code = ErrorCode.FormulaAlreadyUnlock,
            error = "配方已解锁",
            uid = req.msg.uid,
            formula_id = req.msg.formula_id,
        }, req.msg_context.stub_id)
    end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(unlock_cfg.unlock_cost, 1, true, cost_items, cost_coins)

    -- 检查资源是否足够
    if table.size(cost_items) > 0 then
        local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if err_code_items ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
                code = err_code_items,
                error = "物品不足",
                uid = req.msg.uid,
                formula_id = req.msg.formula_id,
            }, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_code_coins ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
                code = err_code_coins,
                error = "货币不足",
                uid = req.msg.uid,
                formula_id = req.msg.formula_id,
            }, req.msg_context.stub_id)
        end
    end

    -- 扣除消耗
    local bag_change_log = {}
    local err_code_del = ErrorCode.None
    if table.size(cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
                code = err_code_del,
                error = "物品不足",
                uid = req.msg.uid,
                formula_id = req.msg.formula_id,
            }, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        err_code_del = scripts.Bag.DealCoins(cost_coins, bag_change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
                code = err_code_del,
                error = "货币不足",
                uid = req.msg.uid,
                formula_id = req.msg.formula_id,
            }, req.msg_context.stub_id)
        end
    end

    local unlock_err_code = ItemImage.UnlockCompositeFormula(req.msg.formula_id)
    if unlock_err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
            code = unlock_err_code,
            error = "解锁失败",
            uid = req.msg.uid,
            formula_id = req.msg.formula_id,
        }, req.msg_context.stub_id)
    end

    -- 保存数据
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.FormulaUnlock)
    ItemImage.SaveAndSync({}, {req.msg.formula_id})

    return context.S2C(context.net_id, CmdCode.PBFormulaUnLockRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        formula_id = req.msg.formula_id,
    }, req.msg_context.stub_id)
end

return ItemImage
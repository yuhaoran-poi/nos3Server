local moon = require "moon"
local common = require "common"
local uuid = require "uuid"
local clusterd = require("cluster")
local json = require "json"
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local GhostDef = require("common.def.GhostDef")
local BagDef = require("common.def.BagDef")
local ProtoEnum = require("tools.ProtoEnum")
local ItemDefine = require("common.logic.ItemDefine")
local ItemDef = require("common.def.ItemDef")
local CommonCfgDef = require("common.def.CommonCfgDef")
local RoomDef = require("common.def.RoomDef")
local WordFilter = require("common.logic.WordFilter")

---@type user_context
local context = ...
local scripts = context.scripts

---@class Ghost
local Ghost = {}

function Ghost.Init()
    --加载全部角色数据
    local ghostinfos = Ghost.LoadGhosts()
    if ghostinfos then
        scripts.UserModel.SetGhosts(ghostinfos)
    end

    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        ghosts = GhostDef.newUserGhostDatas()
        scripts.UserModel.SetGhosts(ghosts)
    end
    Ghost.EnsureDefaults()
end

function Ghost.Start(isnew)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end

    if isnew then
        local init_cfg = GameCfg.Init[1]
        if not init_cfg then
            return false
        end

        for k, v in pairs(init_cfg.warehouse_bag) do
            if k >= GhostDef.GhostDefine.GhostID.Start and k <= GhostDef.GhostDefine.GhostID.End then
                local ret = Ghost.AddGhost(k)

                if ret.code == ErrorCode.None and k == init_cfg.battle_ghost then
                    Ghost.SetGhostBattle(ret.uniqid, false)
                end
            end
        end

        for cfg_id, cfg_val in pairs(GameCfg.GameTagPool) do
            if not ghosts.mode_monster_tags[cfg_id]
                or not ghosts.mode_monster_tags[cfg_id].tags
                or table.size(ghosts.mode_monster_tags[cfg_id].tags) == 0 then
                local tag_code, new_tags = Ghost.GetNewModeTags(cfg_val)
                if tag_code == ErrorCode.None and new_tags then
                    ghosts.mode_monster_tags[cfg_id] = {
                        tags = new_tags
                    }
                end
            end
        end
        Ghost.SaveGhostsNow()
    else
        if not ghosts.mode_monster_tags then
            ghosts.mode_monster_tags = {}
        end

        for cfg_id, cfg_val in pairs(GameCfg.GameTagPool) do
            if not ghosts.mode_monster_tags[cfg_id]
                or not ghosts.mode_monster_tags[cfg_id].tags
                or table.size(ghosts.mode_monster_tags[cfg_id].tags) == 0 then
                local tag_code, new_tags = Ghost.GetNewModeTags(cfg_val)
                if tag_code == ErrorCode.None and new_tags then
                    ghosts.mode_monster_tags[cfg_id] = {
                        tags = new_tags
                    }
                end
            end
        end

        Ghost.SaveGhostsNow()
    end
    Ghost.EnsureDefaults()
end

function Ghost.SaveGhostsNow()
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end

    local success = Database.saveuserghosts(context.addr_db_user, context.uid, ghosts)
    return success
end

function Ghost.LoadGhosts()
    local ghostinfos, db_err = Database.loaduserghosts(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return ghostinfos
end

function Ghost.AddLog(ghostid, reason)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_list or not ghosts.ghost_list[ghostid] then
        return false
    end

    local log_info = {
        reason = reason,
        info = {},
    }
    log_info.info = table.copy(ghosts.ghost_list[ghostid], true)

    --存储日志

    return true
end

function Ghost.SaveAndLog(change_ghosts)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end

    local update_info = {
        battle_ghost_id = ghosts.battle_ghost_id,
        battle_ghost_uniqid = ghosts.battle_ghost_uniqid,
        ghost_list = {},
        ghost_image_list = {},
    }
    if change_ghosts.ghost then
        for uniqid, reason in pairs(change_ghosts.ghost) do
            local ghostinfo = ghosts.ghost_list[uniqid]
            if not ghostinfo then
                return false
            end
            update_info.ghost_list[uniqid] = table.copy(ghostinfo)
            local ghostimage = ghosts.ghost_image_list[ghostinfo.config_id]
            if not ghostimage then
                return false
            end
            if not update_info.ghost_image_list[ghostinfo.config_id] then
                update_info.ghost_image_list[ghostinfo.config_id] = ghostimage
            end
        end
    end
    if change_ghosts.image then
        for config_id, reason in pairs(change_ghosts.image) do
            local ghostimage = ghosts.ghost_image_list[config_id]
            if not ghostimage then
                return false
            end
            if not update_info.ghost_image_list[config_id] then
                update_info.ghost_image_list[config_id] = ghostimage
            end
        end
    end

    Ghost.SaveGhostsNow()
    context.S2C(context.net_id, CmdCode["PBGhostInfoSyncCmd"], { ghosts_info = update_info }, 0)

    --存储日志

    return true
end

function Ghost.AddGhost(ghost_config_id)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return { code = ErrorCode.ServerInternalError, error = "no ghosts" }
    end

    local ghost_cfg = GameCfg.GhostInfo[ghost_config_id]
    if not ghost_cfg then
        return { code = ErrorCode.ConfigError, error = "no ghost_cfg" }
    end

    local ghost_info = GhostDef.newGhostData()
    ghost_info.config_id = ghost_config_id
    -- ghost_info.uniqid = uuid.next()
    ghost_info.uniqid = common.UniqueId.next()

    ghosts.ghost_list[ghost_info.uniqid] = ghost_info

    if not ghosts.ghost_image_list[ghost_config_id] then
        local ghost_image = GhostDef.newGhostImage()
        ghost_image.config_id = ghost_config_id

        ghosts.ghost_image_list[ghost_config_id] = ghost_image
    end

    return { code = ErrorCode.None, error = "success", uniqid = ghost_info.uniqid }
end

function Ghost.SetGhostBattle(ghost_uniqid, sync_client)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end

    if ghosts.ghost_list[ghost_uniqid] then
        local ghost_info = ghosts.ghost_list[ghost_uniqid]
        local ghost_image = ghosts.ghost_image_list[ghost_info.config_id]
        ghosts.battle_ghost_id = ghost_info.config_id
        ghosts.battle_ghost_uniqid = ghost_info.uniqid

        local show_ghost = GhostDef.newSimpleGhostData()
        show_ghost.config_id = ghost_info.config_id
        show_ghost.skin_id = (ghost_info.skin_id and ghost_info.skin_id > 0) and ghost_info.skin_id or (ghost_image and ghost_image.cur_skin_id or 0)

        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.cur_show_ghost] = show_ghost
        scripts.User.SetUserAttr(update_user_attr, sync_client)
    elseif not ghost_uniqid or ghost_uniqid == 0 then
        ghosts.battle_ghost_id = 0
        ghosts.battle_ghost_uniqid = 0
        local show_ghost = GhostDef.newSimpleGhostData()
        show_ghost.config_id = 0
        show_ghost.skin_id = 0
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.cur_show_ghost] = show_ghost
        scripts.User.SetUserAttr(update_user_attr, sync_client)
    end
end

---@return PBGhostData ? nil
function Ghost.GetGhostInfo(ghostid)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_list or not ghosts.ghost_list[ghostid] then
        return nil
    end

    return ghosts.ghost_list[ghostid]
end

function Ghost.ModDiagramsCard(ghostid, item_data, slot)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_list or not ghosts.ghost_list[ghostid] then
        return ErrorCode.GhostNotExist
    end

    local ghost_info = ghosts.ghost_list[ghostid]
    ghost_info.digrams_cards[slot] = item_data

    return ErrorCode.None
end

function Ghost.UpLv(config_id, add_exp)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_image_list or not ghosts.ghost_image_list[config_id] then
        return ErrorCode.GhostNotExist
    end

    local ghost_image_info = ghosts.ghost_image_list[config_id]
    local up_exp_cfgs = GameCfg.GhostUpLv
    if not up_exp_cfgs then
        return ErrorCode.ConfigError
    end

    local exps = {}
    local remain_exp = add_exp
    for _, cfg in pairs(up_exp_cfgs) do
        if cfg.allexp > ghost_image_info.exp then
            if ghost_image_info.exp + add_exp >= cfg.allexp then
                local canAdd = math.min(cfg.allexp - ghost_image_info.exp, remain_exp)
                if not exps[cfg.cost] then
                    exps[cfg.cost] = 0
                end
                exps[cfg.cost] = exps[cfg.cost] + canAdd
                remain_exp = remain_exp - canAdd
            else
                if not exps[cfg.cost] then
                    exps[cfg.cost] = 0
                end
                exps[cfg.cost] = exps[cfg.cost] + remain_exp
                remain_exp = 0

                break
            end
        end
    end
    if remain_exp > 0 or table.size(exps) <= 0 then
        return ErrorCode.GhostMaxExp
    end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    for id, count in pairs(exps) do
        local cur_cfg = GameCfg.UpLvCostIDMapping[id]
        if not cur_cfg or not cur_cfg.cost or not cur_cfg.cnt then
            return ErrorCode.ItemUpLvCostNotExist
        end

        ItemDefine.GetItemsFromCfg(cur_cfg.cost, count / cur_cfg.cnt, true, cost_items, cost_coins)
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
    local new_exp = ghost_image_info.exp + add_exp
    ghost_image_info.exp = new_exp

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

    return ErrorCode.None, change_log
end

function Ghost.CheckUseItemUpLv(config_id, exp_id, up_exp_total, item_exps)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_image_list or not ghosts.ghost_image_list[config_id] then
        return ErrorCode.GhostNotExist, 0, {}
    end

    local up_exp_cfgs = GameCfg.GhostUpLv
    if not up_exp_cfgs then
        return ErrorCode.ConfigError, 0, {}
    end

    local success = false
    local max_exp = 0
    local ghost_image_info = ghosts.ghost_image_list[config_id]
    local after_up_exp = ghost_image_info.exp + up_exp_total
    for _, cfg in pairs(up_exp_cfgs) do
        if ghost_image_info.exp < cfg.allexp then
            if cfg.cost ~= exp_id then
                return ErrorCode.ConfigError, 0, {}
            end
        end
        if after_up_exp <= cfg.allexp then
            success = true
            break
        end
        max_exp = cfg.allexp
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
    local need_exp = max_exp - ghost_image_info.exp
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

    return ErrorCode.None, max_exp - ghost_image_info.exp, cost_items

    -- local ghost_image_info = ghosts.ghost_image_list[config_id]
    -- local after_up_exp = ghost_image_info.exp + exp_cnt
    -- local success = false
    -- local up_exp_cfgs = GameCfg.GhostUpLv
    -- if not up_exp_cfgs then
    --     return ErrorCode.ConfigError
    -- end

    -- for _, cfg in pairs(up_exp_cfgs) do
    --     if ghost_image_info.exp < cfg.allexp and after_up_exp >= cfg.allexp then
    --         if cfg.cost ~= exp_id then
    --             return ErrorCode.ConfigError
    --         end
    --     end

    --     if after_up_exp < cfg.allexp then
    --         success = true
    --         break
    --     end
    -- end
    -- if not success then
    --     return ErrorCode.GhostMaxExp
    -- end

    -- -- ghost_image_info.exp = after_up_exp

    -- return ErrorCode.None
end

function Ghost.UpExp(config_id, exp_cnt)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_image_list or not ghosts.ghost_image_list[config_id] then
        return ErrorCode.GhostNotExist
    end

    local ghost_image_info = ghosts.ghost_image_list[config_id]
    ghost_image_info.exp = ghost_image_info.exp + exp_cnt

    return ErrorCode.None
end

function Ghost.UpStar(config_id)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_image_list or not ghosts.ghost_image_list[config_id] then
        return ErrorCode.GhostNotExist
    end

    local ghost_image_info = ghosts.ghost_image_list[config_id]
    local star_cfg = GameCfg.UpStar[ghost_image_info.config_id]
    if not star_cfg then
        return ErrorCode.ConfigError
    end
    if ghost_image_info.star_level >= star_cfg.maxlv then
        return ErrorCode.ItemMaxStar
    end

    local cost_key = "cost" .. (ghost_image_info.star_level + 1)
    if not star_cfg[cost_key] then
        return ErrorCode.ConfigError
    end
    local cost_cfg = star_cfg[cost_key]

    local rate_key = "rate" .. (ghost_image_info.star_level + 1)
    if not star_cfg[rate_key] then
        return ErrorCode.ConfigError
    end
    local rate_cfg = star_cfg[rate_key]

    local add_rate_cfg = CommonCfgDef.getConf("UpStarAdditionRate")
    if not add_rate_cfg then
        return ErrorCode.ConfigError
    end

    -- 计算消耗资源
    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(cost_cfg, 1, true, cost_items, cost_coins)

    -- 检查资源是否足够
    local err_code_items = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_code_items ~= ErrorCode.None then
        return err_code_items
    end
    local err_code_coins = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code_coins ~= ErrorCode.None then
        return err_code_coins
    end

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

    -- 计算升星概率
    local now_rate = rate_cfg + add_rate_cfg.value * ghost_image_info.star_fail_cnt
    local random_rate = math.random(1, 10000)
    if random_rate > now_rate then
        -- 增加升星失败次数
        ghost_image_info.star_fail_cnt = ghost_image_info.star_fail_cnt + 1
        return ErrorCode.UpStarProbFail, change_log
    else
        -- 增加星星
        ghost_image_info.star_level = ghost_image_info.star_level + 1
        ghost_image_info.star_fail_cnt = 0
        return ErrorCode.None, change_log
    end
end

function Ghost.InlayTabooWord(ghost_uniqid, taboo_word_id, inlay_type, uniqid)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts or not ghosts.ghost_list or not ghosts.ghost_list[ghost_uniqid] then
        return ErrorCode.GhostNotExist
    end

    local ghost_info = ghosts.ghost_list[ghost_uniqid]
    local item_data = nil
    if ghost_info.digrams_cards then
        for _, digrams_card in pairs(ghost_info.digrams_cards) do
            if digrams_card
                and digrams_card.common_info
                and digrams_card.common_info.uniqid == uniqid then
                item_data = digrams_card
                break
            end
        end
    end
    if not item_data then
        return ErrorCode.ItemNotExist
    end

    local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
    local item_cfg = GameCfg.Item[taboo_word_id]
    if not uniqitem_cfg or not item_cfg then
        return ErrorCode.ConfigError
    end
    if uniqitem_cfg.type4 ~= item_cfg.type4
        or uniqitem_cfg.type5 ~= item_cfg.type5 then
        return ErrorCode.InlayTypeNotMatch
    end

    -- 扣除道具消耗
    local cost_items = {}
    cost_items[taboo_word_id] = {
        id = taboo_word_id,
        count = -1,
        pos = 0,
    }
    local err_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_code ~= ErrorCode.None then
        return ErrorCode.ItemNotEnough
    end

    local bag_change_log = {}
    local err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
    if err_code_del ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return ErrorCode.ItemNotEnough
    end

    -- 镶嵌讳字
    item_data.special_info.diagrams_item.tabooword_id = taboo_word_id

    return ErrorCode.None, bag_change_log, ghost_info.config_id
end

function Ghost.PBClientGetUsrGhostsInfoReqCmd(req)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return context.S2C(context.net_id, CmdCode["PBClientGetUsrGhostsInfoRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        ghosts_info = ghosts,
    }

    return context.S2C(context.net_id, CmdCode["PBClientGetUsrGhostsInfoRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Ghost.GetGhostEquipment(ghost_info, config_id, equip_idx)
    local item_small_type = ItemDefine.GetItemType(config_id)
    if item_small_type == ItemDefine.EItemSmallType.GhostDiagrams then
        -- 检测现在是否携带有相应位置八卦牌
        if ghost_info.digrams_cards
            and ghost_info.digrams_cards[equip_idx]
            and ghost_info.digrams_cards[equip_idx].common_info then
            return item_small_type, ghost_info.digrams_cards[equip_idx]
        end
    end

    return item_small_type, nil
end

function Ghost.ChangeEquipment(ghost_info, config_id, equip_idx, equip_item_data)
    local item_small_type = ItemDefine.GetItemType(config_id)
    if item_small_type == ItemDefine.EItemSmallType.GhostDiagrams then
        if equip_item_data then
            ghost_info.digrams_cards[equip_idx] = equip_item_data
        else
            ghost_info.digrams_cards[equip_idx] = nil
        end
    end
end

function Ghost.PBGhostWearEquipReqCmd(req)
    -- v13决策8.A: 旧鬼宠八卦牌已废弃，保留协议壳防崩并统一拦截引导至人类角色诡器槽位11
    if true then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ItemTypeMismatch, error = "旧鬼宠八卦牌已废弃，请使用人类角色诡器槽位11", uid = req.msg.uid or context.uid },
            req.msg_context.stub_id)
    end
    -- 参数验证
    if not req.msg.ghost_uniqid
        or not req.msg.equip_config_id
        or not req.msg.equip_uniqid
        or not req.msg.pos
        or req.msg.pos <= 0 then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ParamInvalid, error = "无效请求参数", uid = req.msg.uid }, req.msg_context.stub_id)
    end

    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local ghost_info = ghosts.ghost_list[req.msg.ghost_uniqid]
    if not ghost_info then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.GhostNotExist, error = "鬼宠不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local errcode, item_data = scripts.Bag.GetOneItemData(req.msg.bag_name, req.msg.pos)
    if errcode ~= ErrorCode.None or not item_data then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = errcode, error = "装备不存在", uid = context.uid }, req.msg_context.stub_id)
    end
    if item_data.common_info.config_id ~= req.msg.equip_config_id
        or item_data.common_info.uniqid ~= req.msg.equip_uniqid then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ItemNotExist, error = "装备不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local del_unique_items = {}
    del_unique_items[item_data.common_info.uniqid] = {
        config_id = item_data.common_info.config_id,
        uniqid = item_data.common_info.uniqid,
        pos = req.msg.pos,
    }
    local bag_change_log = {}
    local err_code = ErrorCode.None

    local item_small_type, takeoff_item_data = Ghost.GetGhostEquipment(ghost_info, item_data.common_info.config_id,
        req.msg.equip_idx)
    if item_small_type ~= ItemDefine.EItemSmallType.GhostDiagrams then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ItemNotExist, error = "装备不存在", uid = context.uid }, req.msg_context.stub_id)
    end
    -- 检测八卦牌位置是否正确
    local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
    if not uniqitem_cfg or uniqitem_cfg.type5 ~= req.msg.equip_idx then
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = ErrorCode.ConfigError, error = "八卦牌配置不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    -- 扣除道具消耗
    err_code = scripts.Bag.DelItems(req.msg.bag_name, {}, del_unique_items, bag_change_log)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
            { code = err_code, error = "更换装备失败", uid = context.uid }, req.msg_context.stub_id)
    end

    if takeoff_item_data then
        local takeoff_items = {}
        table.insert(takeoff_items, takeoff_item_data)
        -- 添加道具
        err_code = scripts.Bag.AddItems(req.msg.bag_name, {}, takeoff_items, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"],
                { code = err_code, error = "更换装备失败", uid = context.uid }, req.msg_context.stub_id)
        end
    end

    -- 鬼宠穿戴新装备
    Ghost.ChangeEquipment(ghost_info, item_data.common_info.config_id, req.msg.equip_idx, item_data)

    -- 保存数据并同步给客户端
    -- local save_bags = {}
    -- for bagType, _ in pairs(bag_change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- scripts.Bag.SaveAndLog(save_bags, bag_change_log)
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GhostWearEquip, 0, ghost_info.config_id,
    req.msg.ghost_uniqid)

    local change_ghosts = {
        ghost = {},
        image = {},
    }
    change_ghosts.ghost[req.msg.ghost_uniqid] = "WearEquipment"
    Ghost.SaveAndLog(change_ghosts)

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        ghost_uniqid = req.msg.ghost_uniqid,
        bag_name = req.msg.bag_name,
        pos = req.msg.pos,
        equip_config_id = req.msg.equip_config_id,
        equip_uniqid = req.msg.equip_uniqid,
        equip_idx = req.msg.equip_idx,
    }
    return context.S2C(context.net_id, CmdCode["PBGhostWearEquipRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Ghost.PBGhostTakeOffEquipReqCmd(req)
    -- v13决策8.A: 旧鬼宠八卦牌已废弃，保留协议壳防崩并统一拦截引导至人类角色诡器槽位11
    if true then
        return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
            { code = ErrorCode.ItemTypeMismatch, error = "旧鬼宠八卦牌已废弃，请使用人类角色诡器槽位11", uid = req.msg.uid or context.uid },
            req.msg_context.stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local ghost_info = ghosts.ghost_list[req.msg.ghost_uniqid]
    if not ghost_info then
        return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
            { code = ErrorCode.GhostNotExist, error = "角色不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local bag_change_log = {}
    local err_code = ErrorCode.None
    local item_small_type, takeoff_item_data = Ghost.GetGhostEquipment(ghost_info, req.msg.takeoff_config_id,
        req.msg.takeoff_idx)
    if item_small_type == ItemDefine.EItemSmallType.HumanDiagrams then
        -- 检测八卦牌位置是否正确
        local uniqitem_cfg = GameCfg.UniqueItem[req.msg.takeoff_config_id]
        if not uniqitem_cfg or uniqitem_cfg.type5 ~= req.msg.takeoff_idx then
            return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
                { code = ErrorCode.ConfigError, error = "八卦牌配置不存在", uid = context.uid }, req.msg_context.stub_id)
        end
    end

    -- 判断卸下的装备是否一致
    if not takeoff_item_data
        or not takeoff_item_data.common_info
        or takeoff_item_data.common_info.config_id ~= req.msg.takeoff_config_id
        or takeoff_item_data.common_info.uniqid ~= req.msg.takeoff_uniqid then
        return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
            { code = ErrorCode.ItemNotExist, error = "装备不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local takeoff_items = {}
    table.insert(takeoff_items, takeoff_item_data)
    -- 添加道具
    err_code = scripts.Bag.AddItems(req.msg.bag_name, {}, takeoff_items, bag_change_log)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"],
            { code = err_code, error = "更换装备失败", uid = context.uid }, req.msg_context.stub_id)
    end

    -- 角色卸下新装备
    Ghost.ChangeEquipment(ghost_info, req.msg.takeoff_config_id, req.msg.takeoff_idx, nil)

    -- 保存数据并同步给客户端
    -- local save_bags = {}
    -- for bagType, _ in pairs(bag_change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- scripts.Bag.SaveAndLog(save_bags, bag_change_log)
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GhostTakeoffEquip, 0, ghost_info.config_id,
    req.msg.ghost_uniqid)

    local change_ghosts = {
        ghost = {},
        image = {},
    }
    change_ghosts.ghost[req.msg.ghost_uniqid] = "TakeOffEquipment"
    Ghost.SaveAndLog(change_ghosts)

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        ghost_uniqid = req.msg.ghost_uniqid,
        bag_name = req.msg.bag_name,
        takeoff_config_id = req.msg.takeoff_config_id,
        takeoff_uniqid = req.msg.takeoff_uniqid,
        takeoff_idx = req.msg.takeoff_idx,
    }
    return context.S2C(context.net_id, CmdCode["PBGhostTakeOffEquipRspCmd"], rsp_msg, req.msg_context.stub_id)
end

function Ghost.PBGhostWearSkinReqCmd(req)
    Ghost.EnsureDefaults()
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.LockItemRole,
                error = "变更操作被锁定",
                uid = context.uid,
                ghost_config_id = req.msg.ghost_config_id,
                skin = req.msg.skin
            }, req.msg_context.stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.GhostNotExist,
                error = "",
                uid = context.uid,
                ghost_config_id = req.msg.ghost_config_id,
                skin = req.msg.skin
            }, req.msg_context.stub_id)
    end
    local cfg_id = req.msg.ghost_config_id
    local target_skin = req.msg.skin or 0
    if not ghosts.ghost_image_list then
        ghosts.ghost_image_list = {}
    end
    if not ghosts.ghost_image_list[cfg_id] and GameCfg.GhostInfo and GameCfg.GhostInfo[cfg_id] then
        local img = GhostDef.newGhostImage()
        img.config_id = cfg_id
        img.skin_id_list = {}
        if GameCfg.Skin and scripts.ItemImage and scripts.ItemImage.CheckImageValid then
            for sid, scfg in pairs(GameCfg.Skin) do
                if scfg and scfg.type == 22 and scfg.belong == cfg_id and scripts.ItemImage.CheckImageValid(sid) then
                    table.insert(img.skin_id_list, sid)
                end
            end
        end
        ghosts.ghost_image_list[cfg_id] = img
    end
    if not ghosts.ghost_image_list[cfg_id] then
        return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.GhostNotExist,
                error = "",
                uid = context.uid,
                ghost_config_id = cfg_id,
                skin = target_skin
            }, req.msg_context.stub_id)
    end
    local ghost_image_info = ghosts.ghost_image_list[cfg_id]

    if target_skin ~= 0 then
        local scfg = GameCfg.Skin and GameCfg.Skin[target_skin]
        if not scfg or scfg.belong ~= cfg_id then
            return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
                {
                    code = ErrorCode.ItemNotExist,
                    error = "皮肤归属不匹配",
                    uid = context.uid,
                    ghost_config_id = cfg_id,
                    skin = target_skin
                }, req.msg_context.stub_id)
        end
        if scripts.ItemImage and scripts.ItemImage.CheckImageValid and scripts.ItemImage.CheckImageValid(target_skin) then
            local already = false
            for _, sid in pairs(ghost_image_info.skin_id_list or {}) do
                if sid == target_skin then already = true; break end
            end
            if not already then
                ghost_image_info.skin_id_list = ghost_image_info.skin_id_list or {}
                table.insert(ghost_image_info.skin_id_list, target_skin)
            end
        end
    end

    if target_skin ~= 0 and table.size(ghost_image_info.skin_id_list) <= 0 then
        return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.ItemNotExist,
                error = "",
                uid = context.uid,
                ghost_config_id = cfg_id,
                skin = target_skin
            }, req.msg_context.stub_id)
    end

    local find_skin = (target_skin == 0)
    if target_skin == 0 then
        ghost_image_info.cur_skin_id = 0
    else
        for _, skin_id in pairs(ghost_image_info.skin_id_list) do
            if skin_id == target_skin then
                ghost_image_info.cur_skin_id = skin_id
                find_skin = true
                break
            end
        end
    end

    if find_skin then
        local change_ghosts = {
            ghost = {},
            image = {},
        }
        change_ghosts.image[cfg_id] = "WearSkin"
        Ghost.SaveAndLog(change_ghosts)

        context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.None,
                error = "",
                uid = context.uid,
                ghost_config_id = cfg_id,
                skin = target_skin
            }, req.msg_context.stub_id)
    else
        return context.S2C(context.net_id, CmdCode["PBGhostWearSkinRspCmd"],
            {
                code = ErrorCode.ItemNotExist,
                error = "",
                uid = context.uid,
                ghost_config_id = cfg_id,
                skin = target_skin
            }, req.msg_context.stub_id)
    end
end

function Ghost.GetNowModeTags()
    moon.info("GetNowModeTags beg")
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return {}
    end
    if not ghosts.mode_monster_tags then
        ghosts.mode_monster_tags = {}
    end
    if table.size(ghosts.mode_monster_tags) < table.size(GameCfg.GameTagPool) then
        for cfg_id, cfg_val in pairs(GameCfg.GameTagPool) do
            if not ghosts.mode_monster_tags[cfg_id] then
                local tag_code, new_tags = Ghost.GetNewModeTags(cfg_val)
                moon.info("GetNowModeTags tag_code", tag_code)
                if tag_code == ErrorCode.None and new_tags then
                    ghosts.mode_monster_tags[cfg_id] = {
                        tags = new_tags
                    }
                end
            end
        end
        Ghost.SaveGhostsNow()
    end

    return ghosts.mode_monster_tags
end

function Ghost.SetNewModeTags(set_modeid, new_tags)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return ErrorCode.ServerInternalError
    end
    if not ghosts.mode_monster_tags then
        ghosts.mode_monster_tags = {}
    end

    -- 统一存为PBMonsterTags形态{tags=...}, 裸数组经pb.encode会编码为空消息
    ghosts.mode_monster_tags[set_modeid] = { tags = new_tags }
    return ErrorCode.None
end

function Ghost.GetNewModeTags(cur_chapter_cfg)
    moon.info("GetNewModeTags beg")
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return ErrorCode.ServerInternalError
    end
    if not ghosts.mode_monster_tags then
        ghosts.mode_monster_tags = {}
    end
    if not cur_chapter_cfg then
        moon.error("GetNewModeTags cur_chapter_cfg not found")
        return ErrorCode.ConfigError
    end

    local id_weight = table.copy(cur_chapter_cfg.pool, true)
    -- moon.info(string.format("GetNewModeTags id_weight: %s", json.pretty_encode(id_weight)))
    local new_tags = {}
    for i = 1, cur_chapter_cfg.maxtag do
        local new_tag_id = scripts.Item.RangeTags(id_weight)
        if new_tag_id == 0 then
            return ErrorCode.TagDuplicate
        end
        local tag_cfg = GameCfg.AllTag[new_tag_id]
        if not tag_cfg then
            moon.error("GetNewModeTags tag_id not found", new_tag_id)
            return ErrorCode.TagNotExist
        end
        local new_tag_value = math.random(tag_cfg.min, tag_cfg.max)
        table.insert(new_tags, {
            tag_id = new_tag_id,
            val = new_tag_value,
        })

        --现有词条去重
        id_weight[new_tag_id] = nil
        --去除互斥词条
        if tag_cfg.exclusion and table.size(tag_cfg.exclusion) > 0 then
            for _, ex_tag_id in pairs(tag_cfg.exclusion) do
                id_weight[ex_tag_id] = nil
            end
        end
    end

    -- 定位客户端空词条: 记录每次roll结果(含uid和时间戳), 客户端出现空词条时按时间戳比对出渲染异常的tag_id
    moon.info(string.format("mode_tags roll ts=%s uid=%s mode=%s tags=%s",
        tostring(moon.time()), tostring(context.uid), tostring(cur_chapter_cfg.id), json.encode(new_tags)))

    return ErrorCode.None, new_tags
end

function Ghost.PBRefreshMonsterTagsReqCmd(req)
    -- 旧版敌方怪物词条刷新接口已下线，保留协议壳防崩
    return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd,
        {
            code = ErrorCode.ParamInvalid,
            error = "该旧版功能已下线",
            uid = context.uid,
            mode_difficulty_id = req.msg.mode_difficulty_id,
        }, req.msg_context.stub_id)
end

local function old_PBRefreshMonsterTags_disabled_noop(req)
    if not req.msg.mode_difficulty_id then
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd,
            {
                code = ErrorCode.ParamInvalid,
                error = "参数错误",
                uid = context.uid,
                mode_difficulty_id = req.msg.mode_difficulty_id,
            }, req.msg_context.stub_id)
    end

    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd,
            {
                code = ErrorCode.ServerInternalError,
                error = "",
                uid = context.uid,
                mode_difficulty_id = req.msg.mode_difficulty_id,
            }, req.msg_context.stub_id)
    end

    local cur_cfg = GameCfg.GameTagPool[req.msg.mode_difficulty_id]
    if not cur_cfg then
        moon.error("mode_difficulty_id cfg not found", req.msg.mode_difficulty_id)
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd,
            {
                code = ErrorCode.ConfigError,
                error = "配置错误",
                uid = context.uid,
                mode_difficulty_id = req.msg.mode_difficulty_id,
            }, req.msg_context.stub_id)
    end

    -- 字段名对齐proto: PBRefreshMonsterTagsRspCmd无chapter_id/difficulty/tags字段,
    -- 之前写的tags客户端收不到(now_tags), chapter_id/difficulty同样被丢弃
    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        mode_difficulty_id = req.msg.mode_difficulty_id,
        now_tags = { tags = {} },
    }

    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(cur_cfg.tagcost, 1, true, cost_items, cost_coins)
    -- 检测道具是否足够
    rsp_msg.code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "道具不足"
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    rsp_msg.code = scripts.Bag.CheckCoinsEnough(cost_coins)
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "货币不足"
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local tag_code, new_tags = Ghost.GetNewModeTags(cur_cfg)
    if tag_code ~= ErrorCode.None or not new_tags then
        rsp_msg.code = tag_code
        rsp_msg.error = "刷新词条失败"
        return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local bag_change_log = {}
    -- 扣除道具消耗
    if table.size(cost_items) > 0 then
        rsp_msg.code = scripts.Bag.DelItems(req.msg.bag_name, cost_items, {}, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        rsp_msg.code = scripts.Bag.DealCoins(cost_coins, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    ghosts.mode_monster_tags[cur_cfg.id] = { tags = new_tags }
    rsp_msg.now_tags = { tags = new_tags }

    Ghost.SaveGhostsNow()
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.RefreshMonsterTags)
    context.S2C(context.net_id, CmdCode.PBRefreshMonsterTagsRspCmd, rsp_msg, req.msg_context.stub_id)

    local mode_monster_tags = Ghost.GetNowModeTags()
    clusterd.send(3999, "roommgr", "Roommgr.UpdatePlayerModeTags", {
        roomid = context.roomid,
        uid = context.uid,
        mode_monster_tags = mode_monster_tags,
    })
end

-- ==================== 灵宠系统 v2 核心实现 ====================

local function get_common_val(id, default_val)
    local cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[id]
    if cfg and cfg.value ~= nil then
        return cfg.value
    end
    return default_val
end

local function weighted_pick(weight_map)
    if not weight_map then
        return nil
    end
    local total = 0
    for _, w in pairs(weight_map) do
        if w and w > 0 then
            total = total + w
        end
    end
    if total <= 0 then
        return nil
    end
    local r = math.random(1, total)
    for k, w in pairs(weight_map) do
        if w and w > 0 then
            r = r - w
            if r <= 0 then
                return k
            end
        end
    end
    return nil
end

local function get_skill_book_meta(book_item_id)
    if not book_item_id or book_item_id < 95011 or book_item_id > 95227 then
        return nil, nil
    end
    if not GameCfg.Item or not GameCfg.Item[book_item_id] then
        return nil, nil
    end
    local attr_group = math.floor((book_item_id - 95000) / 10)
    local tier = book_item_id % 10
    if attr_group < 1 or attr_group > 22 or tier < 1 or tier > 7 then
        return nil, nil
    end
    return attr_group, tier
end

local function get_uplv_cfg(tier, quality)
    local key = tier * 100 + quality
    return GameCfg.GhostUpLv and GameCfg.GhostUpLv[key] or nil
end

local function get_max_slots(tier, quality, is_variant)
    local uplv_cfg = get_uplv_cfg(tier, quality)
    local base_slots = (uplv_cfg and uplv_cfg.max_skill_slots) or 6
    if is_variant then
        base_slots = base_slots + get_common_val(140, 2)
    end
    return base_slots
end

local function roll_inherit_rates(tier, quality)
    local uplv_cfg = get_uplv_cfg(tier, quality)
    local min_pm = (uplv_cfg and uplv_cfg.inherit_min_pm) or 5000
    local max_pm = (uplv_cfg and uplv_cfg.inherit_max_pm) or 7099
    if max_pm < min_pm then
        max_pm = min_pm
    end
    return {
        health_rate = math.random(min_pm, max_pm),
        atk_rate = math.random(min_pm, max_pm),
        yangqi_rate = math.random(min_pm, max_pm),
        def_rate = math.random(min_pm, max_pm),
    }
end

local function ensure_default_ghost_image(ghosts, config_id)
    if not ghosts or not config_id or config_id <= 0 then
        return nil
    end
    if not ghosts.ghost_image_list then
        ghosts.ghost_image_list = {}
    end
    local img = ghosts.ghost_image_list[config_id]
    if not img then
        img = GhostDef.newGhostImage()
        img.config_id = config_id
        img.skin_id_list = {}
        ghosts.ghost_image_list[config_id] = img
    end
    if not img.skin_id_list then
        img.skin_id_list = {}
    end
    if GameCfg.Skin then
        local has_skin = {}
        local cleaned_list = {}
        local item_images = scripts.UserModel and scripts.UserModel.GetItemImages and scripts.UserModel.GetItemImages()
        local skin_image_map = item_images and item_images.skin_image
        local now_ts = moon.time()
        for _, sid in ipairs(img.skin_id_list) do
            local simg = skin_image_map and skin_image_map[sid]
            local expired = (simg and simg.valid_ts and simg.valid_ts > 0 and simg.valid_ts <= now_ts)
            if not expired and not has_skin[sid] then
                has_skin[sid] = true
                cleaned_list[#cleaned_list + 1] = sid
            end
        end
        if scripts.ItemImage and scripts.ItemImage.CheckImageValid then
            for sid, scfg in pairs(GameCfg.Skin) do
                if scfg and scfg.type == 22 and scfg.belong == config_id and not has_skin[sid] then
                    if scripts.ItemImage.CheckImageValid(sid) then
                        cleaned_list[#cleaned_list + 1] = sid
                        has_skin[sid] = true
                    end
                end
            end
        end
        img.skin_id_list = cleaned_list
        if img.cur_skin_id and img.cur_skin_id ~= 0 and not has_skin[img.cur_skin_id] then
            img.cur_skin_id = 0
        end
    end
    return img
end

function Ghost.UnlockGhostSkin(skin_id, sync_now)
    local scfg = GameCfg.Skin and GameCfg.Skin[skin_id]
    if not scfg or scfg.type ~= 22 or not scfg.belong or scfg.belong <= 0 then
        return false
    end
    local ghosts = scripts.UserModel and scripts.UserModel.GetGhosts and scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end
    ghosts.ghost_image_list = ghosts.ghost_image_list or {}
    local img = ensure_default_ghost_image(ghosts, scfg.belong)
    local found = false
    for _, sid in ipairs(img.skin_id_list or {}) do
        if sid == skin_id then
            found = true
            break
        end
    end
    if not found then
        table.insert(img.skin_id_list, skin_id)
    end
    if sync_now then
        Ghost.SaveAndLog({ image = { [scfg.belong] = "UnlockSkin" } })
    end
    return true
end

local function calc_ymd(ts)
    local t = os.date("*t", ts or moon.time())
    return t.year * 10000 + t.month * 100 + t.day
end

local function count_bag_ghosts(ghosts)
    local n = 0
    if ghosts and ghosts.ghost_list then
        for _ in pairs(ghosts.ghost_list) do
            n = n + 1
        end
    end
    return n
end

local function find_urn_in_cangku(uniqid)
    if not uniqid or uniqid <= 0 then
        return nil, nil
    end
    local bagdata = scripts.UserModel.GetBagData()
    local bag = bagdata and bagdata[BagDef.BagType.Cangku]
    if not bag or not bag.items then
        return nil, nil
    end
    for pos, item_data in pairs(bag.items) do
        if item_data
            and item_data.common_info
            and item_data.common_info.uniqid == uniqid
            and item_data.itype == ItemDefine.EItemSmallType.SealedGhost then
            return pos, item_data
        end
    end
    return nil, nil
end

local function snapshot_from_ghost(g)
    local snap = ItemDef.newSealedGhost()
    snap.config_id = g.config_id
    snap.uniqid = g.uniqid
    snap.quality = g.quality or 1
    snap.life = g.life or 0
    snap.max_life = g.max_life or get_common_val(101, 1000)
    snap.trade_cnt = g.trade_cnt or 0
    snap.is_locked = g.is_locked and true or false
    snap.nick_name = g.nick_name or ""
    snap.skin_id = 0 -- 封灵时强制清零皮肤
    snap.nature = g.nature or 0
    snap.unlocked_passive_slots = g.unlocked_passive_slots or 6
    local ir = g.inherit_rates or {}
    snap.inherit_rates = {
        health_rate = ir.health_rate or 10000,
        atk_rate = ir.atk_rate or 10000,
        yangqi_rate = ir.yangqi_rate or 10000,
        def_rate = ir.def_rate or 10000,
    }
    snap.pet_passives = {}
    for _, sk in ipairs(g.pet_passives or {}) do
        table.insert(snap.pet_passives, {
            book_item_id = sk.book_item_id,
            attr_group = sk.attr_group,
            tier = sk.tier,
        })
    end
    snap.equipped_active_skills = table.copy(g.equipped_active_skills or {})
    snap.is_variant = g.is_variant and true or false
    snap.exp = g.exp or 0
    return snap
end

local function ghost_from_snapshot(snap, new_uniqid)
    local g = GhostDef.newGhostData()
    g.config_id = snap.config_id
    g.uniqid = new_uniqid or snap.uniqid or common.UniqueId.next()
    g.quality = (snap.quality and snap.quality >= 1) and snap.quality or 1
    g.exp = snap.exp or 0
    g.max_life = (snap.max_life and snap.max_life > 0) and snap.max_life or get_common_val(101, 1000)
    g.life = snap.life or g.max_life
    if g.life > g.max_life then
        g.life = g.max_life
    end
    g.trade_cnt = snap.trade_cnt or 0
    g.is_locked = snap.is_locked and true or false
    g.nick_name = snap.nick_name or ""
    g.skin_id = 0
    g.nature = snap.nature or 0
    g.is_variant = snap.is_variant and true or false
    local gcfg = GameCfg.GhostInfo and GameCfg.GhostInfo[g.config_id]
    local tier = (gcfg and gcfg.tier) or 1
    g.unlocked_passive_slots = (snap.unlocked_passive_slots and snap.unlocked_passive_slots > 0)
        and snap.unlocked_passive_slots or get_max_slots(tier, g.quality, g.is_variant)
    local ir = snap.inherit_rates or {}
    g.inherit_rates = {
        health_rate = ir.health_rate or 10000,
        atk_rate = ir.atk_rate or 10000,
        yangqi_rate = ir.yangqi_rate or 10000,
        def_rate = ir.def_rate or 10000,
    }
    g.pet_passives = {}
    for _, sk in ipairs(snap.pet_passives or {}) do
        table.insert(g.pet_passives, {
            book_item_id = sk.book_item_id,
            attr_group = sk.attr_group,
            tier = sk.tier,
        })
    end
    g.equipped_active_skills = table.copy(snap.equipped_active_skills or {})
    if g.life <= 0 then
        g.pet_state = GhostDef.PetState.Dormant
    else
        g.pet_state = GhostDef.PetState.Idle
    end
    return g
end

local function normalize_ghost(g)
    if not g then
        return
    end
    local gcfg = GameCfg.GhostInfo and GameCfg.GhostInfo[g.config_id]
    local tier = (gcfg and gcfg.tier) or 1
    if not g.quality or g.quality < 1 then g.quality = 1 end
    if not g.max_life or g.max_life <= 0 then g.max_life = (gcfg and gcfg.max_life) or get_common_val(101, 1000) end
    if g.life == nil then g.life = g.max_life end
    if not g.inherit_rates then g.inherit_rates = GhostDef.newInheritRates() end
    if not g.pet_passives then g.pet_passives = {} end
    if not g.equipped_active_skills then
        g.equipped_active_skills = table.copy((gcfg and gcfg.active_skills) or {})
    end
    if not g.unlocked_passive_slots or g.unlocked_passive_slots <= 0 then
        g.unlocked_passive_slots = get_max_slots(tier, g.quality, g.is_variant)
    end
    if g.pet_state == nil then
        g.pet_state = (g.life <= 0) and GhostDef.PetState.Dormant or GhostDef.PetState.Idle
    end
end

local function find_hall_slot_of_ghost(ghosts, ghost_uniqid)
    if not ghosts or not ghosts.gallery_slots then
        return nil
    end
    for slot_id, slot in pairs(ghosts.gallery_slots) do
        if slot and slot.ghost_uniqid == ghost_uniqid then
            return slot_id, slot
        end
    end
    return nil
end

local function reset_slot_daily_if_needed(slot, now_ts)
    local ymd = calc_ymd(now_ts)
    if slot.daily_reset_ymd ~= ymd then
        slot.daily_reset_ymd = ymd
        slot.daily_healed = 0
        slot.daily_incense = 0
    end
end

local function settle_hall_heal(ghosts, slot, now_ts)
    if not slot or slot.ghost_uniqid == 0 or slot.mode ~= GhostDef.HallMode.Heal then
        return 0, false
    end
    local g = ghosts.ghost_list[slot.ghost_uniqid]
    if not g then
        return 0, false
    end
    normalize_ghost(g)
    reset_slot_daily_if_needed(slot, now_ts)
    local last_ts = (slot.last_settle_ts and slot.last_settle_ts > 0) and slot.last_settle_ts or slot.start_ts
    if not last_ts or last_ts <= 0 then
        slot.last_settle_ts = now_ts
        return 0, false
    end
    local elapsed = now_ts - last_ts
    if elapsed < 60 then
        return 0, false
    end
    local daily_cap = get_common_val(125, 60)
    local remain_daily = daily_cap - (slot.daily_healed or 0)
    if remain_daily <= 0 or g.life >= g.max_life then
        slot.last_settle_ts = now_ts
        return 0, false
    end
    local per_hour = get_common_val(124, 5)
    local double_sec = 0
    if slot.incense_end_ts and slot.incense_end_ts > last_ts then
        double_sec = math.min(now_ts, slot.incense_end_ts) - last_ts
    end
    local normal_sec = math.max(0, elapsed - double_sec)
    local raw_heal = math.floor((normal_sec * per_hour + double_sec * per_hour * 2) / 3600)
    if raw_heal <= 0 then
        return 0, false
    end
    local heal = math.min(raw_heal, remain_daily, g.max_life - g.life)
    if heal <= 0 then
        slot.last_settle_ts = now_ts
        return 0, false
    end
    g.life = g.life + heal
    slot.daily_healed = (slot.daily_healed or 0) + heal
    slot.last_settle_ts = now_ts
    return heal, true
end

function Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return
    end
    if not ghosts.bag_capacity or ghosts.bag_capacity < 4 then
        ghosts.bag_capacity = 4
    end
    if not ghosts.expand_lv or ghosts.expand_lv < 0 then
        ghosts.expand_lv = 0
    end
    if not ghosts.unlocked_gallery_slot or ghosts.unlocked_gallery_slot < 1 then
        ghosts.unlocked_gallery_slot = 1
    end
    if not ghosts.gallery_slots then
        ghosts.gallery_slots = {}
    end
    for i = 1, 6 do
        if not ghosts.gallery_slots[i] then
            ghosts.gallery_slots[i] = GhostDef.newGhostHallSlot(i)
        else
            ghosts.gallery_slots[i].slot_id = i
        end
    end
    if not ghosts.del_ghost_uniqids then
        ghosts.del_ghost_uniqids = {}
    end
    if ghosts.ghost_list then
        for _, g in pairs(ghosts.ghost_list) do
            normalize_ghost(g)
            ensure_default_ghost_image(ghosts, g.config_id)
        end
    end
end

function Ghost.SyncAndSave(changed_uniqids, del_uniqids, include_hall)
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return false
    end
    local sync_info = {
        battle_ghost_id = ghosts.battle_ghost_id or 0,
        battle_ghost_uniqid = ghosts.battle_ghost_uniqid or 0,
        bag_capacity = ghosts.bag_capacity or 4,
        expand_lv = ghosts.expand_lv or 0,
        unlocked_gallery_slot = ghosts.unlocked_gallery_slot or 1,
        ghost_list = {},
        ghost_image_list = {},
        del_ghost_uniqids = del_uniqids or {},
    }
    for _, uniqid in ipairs(changed_uniqids or {}) do
        local g = ghosts.ghost_list and ghosts.ghost_list[uniqid]
        if g then
            sync_info.ghost_list[uniqid] = table.copy(g)
            local img = ghosts.ghost_image_list and ghosts.ghost_image_list[g.config_id]
            if img then
                sync_info.ghost_image_list[g.config_id] = img
            end
        end
    end
    if include_hall then
        sync_info.gallery_slots = ghosts.gallery_slots or {}
    end
    Ghost.SaveGhostsNow()
    context.S2C(context.net_id, CmdCode["PBGhostInfoSyncCmd"], { ghosts_info = sync_info }, 0)
    return true
end

local function roll_init_passives(rule)
    local init_min = (rule and rule.init_skill_min) or 0
    local init_max = (rule and rule.init_skill_max) or 6
    if init_max < init_min then
        init_max = init_min
    end
    local count = math.random(init_min, init_max)
    local used_books = {}
    local passives = {}
    for _ = 1, count do
        local book_tier = (rule and rule.quality_weights and weighted_pick(rule.quality_weights)) or 2
        local candidates = {}
        for attr_group = 1, 22 do
            local bid = 95000 + attr_group * 10 + book_tier
            if GameCfg.Item and GameCfg.Item[bid] and not used_books[bid] then
                table.insert(candidates, { book_item_id = bid, attr_group = attr_group, tier = book_tier })
            end
        end
        if #candidates > 0 then
            local pick = candidates[math.random(1, #candidates)]
            used_books[pick.book_item_id] = true
            table.insert(passives, pick)
        end
    end
    return passives
end

function Ghost.RollNewGhost(ghost_config_id, opts)
    opts = opts or {}
    local gcfg = GameCfg.GhostInfo and GameCfg.GhostInfo[ghost_config_id]
    if not gcfg then
        return nil, ErrorCode.ConfigError
    end
    local tier = gcfg.tier or 1
    local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
    if not rule then
        return nil, ErrorCode.ConfigError
    end

    -- 出生恒为凡品(quality=1), 支持 opts.quality 供 GM/测试指定
    local quality = opts.quality or 1
    local uplv_cfg = get_uplv_cfg(tier, quality)
    local min_pm = (uplv_cfg and uplv_cfg.inherit_min_pm) or 5000
    local max_pm = (uplv_cfg and uplv_cfg.inherit_max_pm) or 7099
    if max_pm < min_pm then
        max_pm = min_pm
    end

    local is_variant = opts.is_variant
    if is_variant == nil then
        local rate = get_common_val(139, 150) -- 150/10000 = 1.5%
        is_variant = (math.random(1, 10000) <= rate)
    end

    -- 性格随机（账号首次召唤正向性格 #1/#4/#9 保底）
    local nature = 0
    local ghosts_model = scripts.UserModel.GetGhosts()
    local is_first_summon = (opts.first_summon == true)
        or (ghosts_model and next(ghosts_model.ghost_list or {}) == nil and next(ghosts_model.ghost_image_list or {}) == nil)
    if is_first_summon then
        local pos_pool = { 1, 4, 9 }
        local candidates = {}
        if gcfg.personality_ids and #gcfg.personality_ids > 0 then
            local allowed = {}
            for _, pid in ipairs(gcfg.personality_ids) do
                allowed[pid] = true
            end
            for _, pid in ipairs(pos_pool) do
                if allowed[pid] then
                    table.insert(candidates, pid)
                end
            end
        end
        if #candidates == 0 then
            candidates = pos_pool
        end
        nature = candidates[math.random(1, #candidates)]
    elseif gcfg.personality_ids and #gcfg.personality_ids > 0 then
        local p_weights = {}
        for _, pid in ipairs(gcfg.personality_ids) do
            local pcfg = GameCfg.GhostPersonality and GameCfg.GhostPersonality[pid]
            if pcfg and pcfg.draw_weight_pm and pcfg.draw_weight_pm > 0 then
                p_weights[pid] = pcfg.draw_weight_pm
            end
        end
        nature = weighted_pick(p_weights) or gcfg.personality_ids[math.random(1, #gcfg.personality_ids)]
    end

    local g = GhostDef.newGhostData()
    g.config_id = ghost_config_id
    g.uniqid = common.UniqueId.next()
    g.quality = quality
    g.exp = 0
    g.max_life = rule.max_life or get_common_val(101, 1000)
    g.life = rule.base_life or g.max_life
    g.trade_cnt = (opts.trade_cnt ~= nil) and opts.trade_cnt or (rule.init_trade_cnt or 1)
    g.nick_name = ""
    g.skin_id = 0
    g.nature = nature
    g.is_variant = is_variant and true or false
    -- 变异灵宠出生自动加锁防误吞噬/误分解
    g.is_locked = g.is_variant and true or false
    -- 变异灵宠仅+2被动槽, 不加四项资质继承率
    g.unlocked_passive_slots = get_max_slots(tier, quality, g.is_variant)
    g.inherit_rates = {
        health_rate = math.random(min_pm, max_pm),
        atk_rate = math.random(min_pm, max_pm),
        yangqi_rate = math.random(min_pm, max_pm),
        def_rate = math.random(min_pm, max_pm),
    }
    g.pet_passives = opts.pet_passives or roll_init_passives(rule)
    g.equipped_active_skills = table.copy(gcfg.active_skills or {})
    g.pet_state = GhostDef.PetState.Idle
    return g, ErrorCode.None
end

function Ghost.GmAddGhost(ghost_config_id)
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return { ok = false, error = "ghost model unavailable" }
    end
    if not GameCfg.GhostInfo or not GameCfg.GhostInfo[ghost_config_id] then
        return { ok = false, error = "invalid ghost_config_id" }
    end
    if count_bag_ghosts(ghosts) >= (ghosts.bag_capacity or 4) then
        return { ok = false, error = "ghost bag full" }
    end
    local g, err = Ghost.RollNewGhost(ghost_config_id)
    if err ~= ErrorCode.None or not g then
        return { ok = false, error = "roll ghost failed: " .. tostring(err) }
    end
    ghosts.ghost_list[g.uniqid] = g
    ensure_default_ghost_image(ghosts, g.config_id)
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return { ok = true, uniqid = g.uniqid, config_id = g.config_id }
end

function Ghost.CreateSealedGhostItem(ghost_config_id, opts)
    local g, err = Ghost.RollNewGhost(ghost_config_id, opts)
    if err ~= ErrorCode.None or not g then
        return nil, nil, err
    end
    local ghosts_model = scripts.UserModel and scripts.UserModel.GetGhosts and scripts.UserModel.GetGhosts()
    if ghosts_model and (not ghosts_model.ghost_image_list or not ghosts_model.ghost_image_list[ghost_config_id]) then
        ensure_default_ghost_image(ghosts_model, ghost_config_id)
        Ghost.SaveGhostsNow()
    end
    local gcfg = GameCfg.GhostInfo[ghost_config_id]
    local rule = GameCfg.GhostTierRule[gcfg.tier or 1]
    local urn_id = rule and rule.sealed_item_id
    if not urn_id or not GameCfg.UniqueItem or not GameCfg.UniqueItem[urn_id] then
        return nil, nil, ErrorCode.ConfigError
    end
    local ucfg = GameCfg.UniqueItem[urn_id]
    local item_data = ItemDef.newItemData()
    item_data.itype = ItemDefine.EItemSmallType.SealedGhost
    item_data.common_info.config_id = urn_id
    item_data.common_info.uniqid = common.UniqueId.next()
    item_data.common_info.item_count = 1
    item_data.common_info.item_type = ucfg.type1 or 0
    item_data.common_info.trade_cnt = g.trade_cnt or 0
    local snap = snapshot_from_ghost(g)
    -- 仓库封灵魂瓮不带业务死锁标记(防变异瓮无法交易/提品/融合/分解), 解封入背包时再自动加锁
    snap.is_locked = false
    item_data.special_info.sealed_ghost = snap
    return item_data, g, ErrorCode.None
end

function Ghost.CanUnsealFromUrn(item_data)
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return ErrorCode.ServerInternalError
    end
    if not item_data or not item_data.special_info or not item_data.special_info.sealed_ghost then
        return ErrorCode.GhostUrnInvalid
    end
    local snap = item_data.special_info.sealed_ghost
    if not snap.config_id or not GameCfg.GhostInfo or not GameCfg.GhostInfo[snap.config_id] then
        return ErrorCode.GhostUrnInvalid
    end
    if count_bag_ghosts(ghosts) >= (ghosts.bag_capacity or 4) then
        return ErrorCode.GhostBagFull
    end
    return ErrorCode.None
end

function Ghost.UnsealFromUrn(item_data)
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    if not ghosts then
        return ErrorCode.ServerInternalError, nil
    end
    if not item_data or not item_data.special_info or not item_data.special_info.sealed_ghost then
        return ErrorCode.GhostUrnInvalid, nil
    end
    local snap = item_data.special_info.sealed_ghost
    if not snap.config_id or not GameCfg.GhostInfo or not GameCfg.GhostInfo[snap.config_id] then
        return ErrorCode.GhostUrnInvalid, nil
    end
    if count_bag_ghosts(ghosts) >= (ghosts.bag_capacity or 4) then
        return ErrorCode.GhostBagFull, nil
    end
    local new_uniqid = (snap.uniqid and snap.uniqid > 0 and not ghosts.ghost_list[snap.uniqid])
        and snap.uniqid or common.UniqueId.next()
    local g = ghost_from_snapshot(snap, new_uniqid)
    if g.is_variant and not snap.is_locked then
        g.is_locked = true
    end
    if item_data.common_info and type(item_data.common_info.trade_cnt) == "number" then
        g.trade_cnt = math.min(g.trade_cnt or 0, math.max(0, item_data.common_info.trade_cnt))
    end
    ghosts.ghost_list[g.uniqid] = g
    ensure_default_ghost_image(ghosts, g.config_id)
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return ErrorCode.None, g
end

function Ghost.GetBattleGhostInfo(is_pvpve)
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    local battle_ghost = nil
    if ghosts and ghosts.battle_ghost_uniqid and ghosts.battle_ghost_uniqid > 0 then
        local g = ghosts.ghost_list and ghosts.ghost_list[ghosts.battle_ghost_uniqid]
        if g and g.pet_state ~= GhostDef.PetState.Dormant and (g.life or 0) > 0 then
            battle_ghost = table.copy(g)
        end
    end

    local relic_tags = {}
    local relic_tabooword_id = 0
    local user_attr = scripts.UserModel.GetUserAttr()
    local battle_role_id = user_attr and user_attr.cur_show_role and user_attr.cur_show_role.config_id
    if battle_role_id and scripts.Role and scripts.Role.GetRoleInfo then
        local role_data = scripts.Role.GetRoleInfo(battle_role_id)
        if role_data and role_data.equip_schemes and role_data.cur_scheme_idx then
            local scheme = role_data.equip_schemes[role_data.cur_scheme_idx]
            local relic = scheme and scheme.equips and scheme.equips[11]
            local gr_info = relic and relic.special_info and relic.special_info.ghost_relic or nil
            -- 耐久度耗尽(cur_durability <= 0)时诡器失效，不生效任何开光词条、讳字与图鉴属性
            if gr_info and (gr_info.cur_durability or 0) > 0 then
                relic_tabooword_id = gr_info.tabooword_id or 0
                if gr_info.tags then
                    relic_tags = table.copy(gr_info.tags)
                    -- 兼容旧版未按万分比放大的固定值词条(200002/200004/200011..200017)
                    for _, t in ipairs(relic_tags) do
                        local tid = t.tag_id or 0
                        local tv = t.val or t.value or 0
                        if (tid == 200002 and tv > 0 and tv <= 150)
                            or (tid == 200004 and tv > 0 and tv <= 40)
                            or (tid >= 200011 and tid <= 200017 and tv > 0 and tv <= 200) then
                            tv = tv * 10000
                        end
                        t.val = tv
                        t.value = nil
                    end
                end
                -- 诡器(640001..640006)双轨成长结算：
                -- 1) 图鉴强化升级(item_lv 1..60) -> 基础固定值：生命上限(95011) + 防御力(95081)
                -- 2) 图鉴升星突破(star_level 0..5) -> 升星固定值：攻击力(95041) + 韧性攻击(95061)
                -- 注：PVPVE 公平规则下不带入强化与升星等级(恒按 1级0星 计算基础白值)
                local cfg_id = relic.config_id or (relic.common_info and relic.common_info.config_id) or 0
                local tier_idx = math.max(1, math.min(6, cfg_id - 640000))
                if cfg_id >= 640001 and cfg_id <= 640006 then
                    local img_lv, img_star = 1, 0
                    if not is_pvpve and scripts.ItemImage and scripts.ItemImage.GetImage then
                        local img_data = scripts.ItemImage.GetImage(cfg_id)
                        if img_data then
                            img_star = math.max(0, math.min(5, img_data.star_level or 0))
                            local cur_exp = img_data.exp or 0
                            local up_cfgs = GameCfg.GhostEquipmentUpLv
                            local allexp_key = "allexp" .. (tier_idx + 1) -- type2 = 2..7
                            if up_cfgs and cur_exp > 0 then
                                local calc_lv = 1
                                for lv = 2, 60 do
                                    local row = up_cfgs[lv]
                                    local req_exp = row and row[allexp_key] or 0
                                    if req_exp > 0 and cur_exp >= req_exp then
                                        calc_lv = lv
                                    else
                                        break
                                    end
                                end
                                img_lv = calc_lv
                            end
                        end
                    end
                    local BASE_HP  = { 300, 650, 1200, 2000, 3200, 4800 }
                    local BASE_DEF = { 25,  55,  100,  170,  270,  400  }
                    -- 对齐客户端 GhostRelic.json 的 0..5 星固定攻击与韧性攻击表 (index = img_star + 1)
                    local STAR_ATK_TBL = {
                        { 10,  20,  30,  40,  50,  60  },
                        { 22,  43,  65,  87,  108, 130 },
                        { 40,  80,  120, 160, 200, 240 },
                        { 67,  133, 200, 267, 333, 400 },
                        { 107, 213, 320, 427, 533, 640 },
                        { 160, 320, 480, 640, 800, 960 },
                    }
                    local STAR_YQ_TBL = {
                        { 7,   13,  20,  27,  33,  40  },
                        { 14,  28,  43,  57,  71,  85  },
                        { 26,  52,  78,  103, 129, 155 },
                        { 43,  87,  130, 173, 217, 260 },
                        { 70,  140, 210, 280, 350, 420 },
                        { 105, 210, 315, 420, 525, 630 },
                    }
                    local lv_mult = 1.0 + (img_lv - 1) * 0.02 -- 1级=100%, 60级=218%
                    local flat_hp  = math.floor(BASE_HP[tier_idx] * lv_mult)
                    local flat_def = math.floor(BASE_DEF[tier_idx] * lv_mult)
                    local star_idx = math.max(1, math.min(6, img_star + 1))
                    local flat_atk = STAR_ATK_TBL[tier_idx][star_idx] or 0
                    local flat_yq  = STAR_YQ_TBL[tier_idx][star_idx] or 0
                    table.insert(relic_tags, { tag_id = 95011, val = flat_hp * 10000 })
                    table.insert(relic_tags, { tag_id = 95081, val = flat_def * 10000 })
                    if flat_atk > 0 then
                        table.insert(relic_tags, { tag_id = 95041, val = flat_atk * 10000 })
                    end
                    if flat_yq > 0 then
                        table.insert(relic_tags, { tag_id = 95061, val = flat_yq * 10000 })
                    end
                end
            end
        end
    end
    return {
        code = ErrorCode.None,
        battle_ghost = battle_ghost,
        relic_tags = relic_tags,
        relic_tabooword_id = relic_tabooword_id,
    }
end

function Ghost.ApplyBattleSettle(ghost_change)
    if not ghost_change or not ghost_change.ghost_uniqid or ghost_change.ghost_uniqid <= 0 then
        return ErrorCode.None
    end
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    local g = ghosts and ghosts.ghost_list and ghosts.ghost_list[ghost_change.ghost_uniqid]
    if not g then
        return ErrorCode.GhostNotExist
    end
    normalize_ghost(g)
    local cost = math.max(0, ghost_change.life_cost or 0)
    if cost > 0 then
        g.life = math.max(0, (g.life or 0) - cost)
    end
    if g.life <= 0 then
        g.pet_state = GhostDef.PetState.Dormant
        if ghosts.battle_ghost_uniqid == g.uniqid then
            Ghost.SetGhostBattle(0, false)
        end
    end
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return ErrorCode.None
end

-- 1. 切换出战灵宠
function Ghost.PBGhostSetBattleReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local target_uniqid = req.msg.ghost_uniqid or 0
    local changed = {}

    if target_uniqid == 0 then
        if ghosts.battle_ghost_uniqid and ghosts.battle_ghost_uniqid > 0 then
            local old_g = ghosts.ghost_list[ghosts.battle_ghost_uniqid]
            if old_g then
                old_g.pet_state = (old_g.life <= 0) and GhostDef.PetState.Dormant or GhostDef.PetState.Idle
                table.insert(changed, old_g.uniqid)
            end
        end
        Ghost.SetGhostBattle(0, true)
        Ghost.SyncAndSave(changed, {}, false)
        return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd, {
            code = ErrorCode.None,
            error = "",
            battle_ghost_uniqid = 0,
            battle_ghost_id = 0,
        }, stub_id)
    end

    local g = ghosts.ghost_list[target_uniqid]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd, {
            code = ErrorCode.GhostNotExist,
            error = "灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(g)
    if g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd, {
            code = ErrorCode.GhostInGallery,
            error = "灵宠正在养灵殿中",
        }, stub_id)
    end
    if g.life <= 0 or g.pet_state == GhostDef.PetState.Dormant then
        return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd, {
            code = ErrorCode.GhostZeroLife,
            error = "灵宠阴寿耗尽休眠中",
        }, stub_id)
    end

    if ghosts.battle_ghost_uniqid and ghosts.battle_ghost_uniqid > 0 and ghosts.battle_ghost_uniqid ~= g.uniqid then
        local old_g = ghosts.ghost_list[ghosts.battle_ghost_uniqid]
        if old_g then
            old_g.pet_state = (old_g.life <= 0) and GhostDef.PetState.Dormant or GhostDef.PetState.Idle
            table.insert(changed, old_g.uniqid)
        end
    end
    g.pet_state = GhostDef.PetState.Battle
    table.insert(changed, g.uniqid)
    Ghost.SetGhostBattle(g.uniqid, true)
    Ghost.SyncAndSave(changed, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostSetBattleRspCmd, {
        code = ErrorCode.None,
        error = "",
        battle_ghost_uniqid = g.uniqid,
        battle_ghost_id = g.config_id,
    }, stub_id)
end

-- 2. 喂养副宠提品(背包灵宠 + 仓库封灵魂瓮; 绑定副宠不传染可交易主宠)
function Ghost.PBGhostFeedQualityReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local main_g = ghosts.ghost_list[req.msg.main_uniqid or 0]
    if not main_g then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
            code = ErrorCode.GhostNotExist, error = "主灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(main_g)
    if main_g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
            code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可提品",
        }, stub_id)
    end
    if main_g.quality >= 7 then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
            code = ErrorCode.GhostQualityMax, error = "已达最高品阶",
        }, stub_id)
    end
    local gcfg = GameCfg.GhostInfo[main_g.config_id]
    local tier = (gcfg and gcfg.tier) or 1
    local food_list = req.msg.food_uniqids or {}
    local urn_list = req.msg.urn_uniqids or {}
    if #food_list + #urn_list <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
            code = ErrorCode.ParamInvalid, error = "请选择副宠材料",
        }, stub_id)
    end
    if #food_list + #urn_list > 20 then
        return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
            code = ErrorCode.ParamInvalid, error = "单次提品最多投入20只材料",
        }, stub_id)
    end

    local total_exp = 0
    local total_cost_coins = {}
    local del_ghost_ids = {}
    local del_urn_map = {}
    local seen = {}

    for _, f_id in ipairs(food_list) do
        if f_id == main_g.uniqid or seen[f_id] then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.ParamInvalid, error = "副宠列表重复或包含主宠",
            }, stub_id)
        end
        seen[f_id] = true
        local fg = ghosts.ghost_list[f_id]
        if not fg then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostNotExist, error = "副宠不存在",
            }, stub_id)
        end
        if fg.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostLocked, error = "副宠已锁定",
            }, stub_id)
        end
        if fg.pet_state == GhostDef.PetState.Battle or ghosts.battle_ghost_uniqid == f_id then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostInBattle, error = "出战灵宠不可吞噬",
            }, stub_id)
        end
        if fg.pet_state == GhostDef.PetState.Gallery then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可吞噬",
            }, stub_id)
        end
        local f_cfg = GameCfg.GhostInfo[fg.config_id]
        if not f_cfg or (f_cfg.tier or 1) ~= tier or fg.config_id ~= main_g.config_id then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.ParamInvalid, error = "仅可吞噬同级同种灵宠",
            }, stub_id)
        end
        local f_uplv = get_uplv_cfg(f_cfg.tier or 1, fg.quality or 1)
        total_exp = total_exp + ((f_uplv and f_uplv.feed_material_exp) or 10) + math.floor((fg.exp or 0) * 0.8)
        if f_uplv and f_uplv.feed_cost_coin then
            ItemDefine.GetItemsFromCfg(f_uplv.feed_cost_coin, 1, true, {}, total_cost_coins)
        end
        table.insert(del_ghost_ids, f_id)
    end

    local seen_urn = {}
    for _, u_id in ipairs(urn_list) do
        if seen_urn[u_id] then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.ParamInvalid, error = "封灵魂瓮列表重复",
            }, stub_id)
        end
        seen_urn[u_id] = true
        local pos, item_data = find_urn_in_cangku(u_id)
        if not pos or not item_data or not item_data.special_info or not item_data.special_info.sealed_ghost then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostUrnInvalid, error = "封灵魂瓮无效",
            }, stub_id)
        end
        local snap = item_data.special_info.sealed_ghost
        if snap.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.GhostLocked, error = "封灵魂瓮已锁定",
            }, stub_id)
        end
        local s_cfg = GameCfg.GhostInfo[snap.config_id]
        if not s_cfg or (s_cfg.tier or 1) ~= tier or snap.config_id ~= main_g.config_id then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = ErrorCode.ParamInvalid, error = "仅可吞噬同级同种封灵魂瓮",
            }, stub_id)
        end
        local s_uplv = get_uplv_cfg(s_cfg.tier or 1, snap.quality or 1)
        total_exp = total_exp + ((s_uplv and s_uplv.feed_material_exp) or 10) + math.floor((snap.exp or 0) * 0.8)
        if s_uplv and s_uplv.feed_cost_coin then
            ItemDefine.GetItemsFromCfg(s_uplv.feed_cost_coin, 1, true, {}, total_cost_coins)
        end
        del_urn_map[u_id] = { config_id = item_data.common_info.config_id, uniqid = u_id, pos = pos }
    end

    if table.size(total_cost_coins) > 0 then
        local err_c = scripts.Bag.CheckCoinsEnough(total_cost_coins)
        if err_c ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
                code = err_c, error = "精魄不足",
            }, stub_id)
        end
    end

    local bag_log = {}
    if next(del_urn_map) ~= nil then
        local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_urn_map, bag_log)
        if err_d ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, { code = err_d, error = "扣除魂瓮失败" }, stub_id)
        end
    end
    if table.size(total_cost_coins) > 0 then
        local err_dc = scripts.Bag.DealCoins(total_cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, { code = err_dc, error = "扣费失败" }, stub_id)
        end
    end

    for _, f_id in ipairs(del_ghost_ids) do
        ghosts.ghost_list[f_id] = nil
    end
    local old_quality = main_g.quality
    main_g.exp = (main_g.exp or 0) + total_exp
    while main_g.quality < 7 do
        local cur_uplv = get_uplv_cfg(tier, main_g.quality)
        if not cur_uplv or not cur_uplv.req_exp or cur_uplv.req_exp <= 0 then
            break
        end
        if main_g.exp >= cur_uplv.req_exp then
            main_g.exp = main_g.exp - cur_uplv.req_exp
            main_g.quality = main_g.quality + 1
        else
            break
        end
    end
    if main_g.quality >= 7 then
        main_g.exp = 0
    end
    if main_g.quality > old_quality then
        main_g.inherit_rates = roll_inherit_rates(tier, main_g.quality)
    end
    main_g.unlocked_passive_slots = get_max_slots(tier, main_g.quality, main_g.is_variant)

    if table.size(bag_log) > 0 then
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostFeedQuality)
    end
    Ghost.SyncAndSave({ main_g.uniqid }, del_ghost_ids, false)
    return context.S2C(context.net_id, CmdCode.PBGhostFeedQualityRspCmd, {
        code = ErrorCode.None, error = "", main_ghost = main_g,
    }, stub_id)
end

-- 3. 灵宠融合(支持背包灵宠与仓库封灵魂瓮; 同级校验; 锚定主宠被动数去重等概率重抽; 不改品阶/继承率/槽位上限)
function Ghost.PBGhostFuseReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local main_id = req.msg.main_uniqid or 0
    local sub_id = req.msg.sub_uniqid or 0
    if main_id == sub_id then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.ParamInvalid, error = "主副灵宠不能相同",
        }, stub_id)
    end
    local main_g = ghosts.ghost_list[main_id]
    if not main_g then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.GhostNotExist, error = "主灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(main_g)
    if main_g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可融合",
        }, stub_id)
    end

    local sub_g = ghosts.ghost_list[sub_id]
    local is_urn = false
    local urn_pos, urn_item, sub_snap = nil, nil, nil
    if sub_g then
        normalize_ghost(sub_g)
        if sub_g.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = ErrorCode.GhostLocked, error = "副宠已锁定" }, stub_id)
        end
        if sub_g.pet_state == GhostDef.PetState.Battle or ghosts.battle_ghost_uniqid == sub_id then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = ErrorCode.GhostInBattle, error = "出战灵宠不可融合" }, stub_id)
        end
        if sub_g.pet_state == GhostDef.PetState.Gallery then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可融合" }, stub_id)
        end
    else
        urn_pos, urn_item = find_urn_in_cangku(sub_id)
        if not urn_pos or not urn_item or not urn_item.special_info or not urn_item.special_info.sealed_ghost then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
                code = ErrorCode.GhostNotExist, error = "副宠不存在",
            }, stub_id)
        end
        is_urn = true
        sub_snap = urn_item.special_info.sealed_ghost
        if sub_snap.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = ErrorCode.GhostLocked, error = "封灵魂瓮已锁定" }, stub_id)
        end
    end

    local mcfg = GameCfg.GhostInfo[main_g.config_id]
    local tier = (mcfg and mcfg.tier) or 1
    local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
    local sub_config_id = is_urn and sub_snap.config_id or sub_g.config_id
    local sub_cfg = GameCfg.GhostInfo[sub_config_id]
    local sub_tier = (sub_cfg and sub_cfg.tier) or 1
    local max_diff = (rule and rule.fuse_level_diff) or 0
    if not sub_cfg or math.abs(sub_tier - tier) > max_diff then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.ParamInvalid, error = "融合副宠必须与主宠同级别",
        }, stub_id)
    end

    -- 第一步：锚定容量与合并去重池（在扣费和销毁副宠前完成零收益拦截）
    local cap = #(main_g.pet_passives or {})
    if cap <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.ParamInvalid, error = "主宠尚无被动技能，无法融合",
        }, stub_id)
    end
    local pool = {}
    local has_book = {}
    for _, sk in ipairs(main_g.pet_passives or {}) do
        if sk and sk.book_item_id and not has_book[sk.book_item_id] then
            has_book[sk.book_item_id] = true
            table.insert(pool, {
                book_item_id = sk.book_item_id,
                attr_group = sk.attr_group,
                tier = sk.tier,
            })
        end
    end
    local sub_passives = is_urn and (sub_snap.pet_passives or {}) or (sub_g.pet_passives or {})
    for _, sk in ipairs(sub_passives) do
        if sk and sk.book_item_id and not has_book[sk.book_item_id] then
            has_book[sk.book_item_id] = true
            table.insert(pool, {
                book_item_id = sk.book_item_id,
                attr_group = sk.attr_group,
                tier = sk.tier,
            })
        end
    end
    if #pool <= cap then
        return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
            code = ErrorCode.ParamInvalid, error = "副宠无新技能，本次融合无收益",
        }, stub_id)
    end

    local cost_coins = {}
    if rule and rule.fuse_cost then
        ItemDefine.GetItemsFromCfg(rule.fuse_cost, 1, true, {}, cost_coins)
    end
    if table.size(cost_coins) > 0 then
        local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_c ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = err_c, error = "精魄不足" }, stub_id)
        end
    end

    local bag_log = {}
    if is_urn then
        local del_urn_map = {
            [sub_id] = { config_id = urn_item.common_info.config_id, uniqid = sub_id, pos = urn_pos },
        }
        local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_urn_map, bag_log)
        if err_d ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = err_d, error = "扣除魂瓮失败" }, stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, { code = err_dc, error = "扣费失败" }, stub_id)
        end
    end

    -- 第三步：Fisher-Yates 均匀洗牌并抽取 cap 个技能回填
    for i = #pool, 2, -1 do
        local j = math.random(1, i)
        pool[i], pool[j] = pool[j], pool[i]
    end
    local picked = {}
    for i = 1, cap do
        table.insert(picked, pool[i])
    end
    main_g.pet_passives = picked

    local del_ghost_ids = {}
    if not is_urn then
        ghosts.ghost_list[sub_id] = nil
        del_ghost_ids = { sub_id }
    end
    if table.size(bag_log) > 0 then
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostFuse)
    end
    Ghost.SyncAndSave({ main_g.uniqid }, del_ghost_ids, false)
    return context.S2C(context.net_id, CmdCode.PBGhostFuseRspCmd, {
        code = ErrorCode.None, error = "", main_ghost = main_g,
    }, stub_id)
end

-- 4. 打被动技能书(单次临时锁槽, 允许不同品质同名书共存, 禁相同book_item_id)
function Ghost.PBGhostLearnSkillBookReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local g = ghosts.ghost_list[req.msg.ghost_uniqid or 0]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = ErrorCode.GhostNotExist, error = "灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(g)
    if g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = ErrorCode.GhostInGallery, error = "养灵殿温养中灵宠不可学习技能书，请先移出",
        }, stub_id)
    end
    local book_id = req.msg.book_item_id or 0
    local attr_group, book_tier = get_skill_book_meta(book_id)
    if not attr_group then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = ErrorCode.GhostSkillBookInvalid, error = "技能书无效",
        }, stub_id)
    end
    for _, sk in ipairs(g.pet_passives) do
        if sk.book_item_id == book_id then
            return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
                code = ErrorCode.GhostSkillBookInvalid, error = "已拥有相同技能书",
            }, stub_id)
        end
    end
    local gcfg = GameCfg.GhostInfo and GameCfg.GhostInfo[g.config_id]
    local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[(gcfg and gcfg.tier) or 1]
    local lock_list = req.msg.lock_slot_indices or {}
    local max_lock = (rule and rule.skill_lock_costs and #rule.skill_lock_costs) or get_common_val(107, 5)
    if #lock_list > max_lock then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = ErrorCode.GhostSkillLockLimit, error = "锁槽数量超过上限",
        }, stub_id)
    end
    local locked_set = {}
    for _, idx in ipairs(lock_list) do
        if idx < 0 or idx >= #g.pet_passives or locked_set[idx + 1] then
            return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
                code = ErrorCode.GhostSkillLockLimit, error = "锁槽索引非法",
            }, stub_id)
        end
        locked_set[idx + 1] = true
    end

    local cost_items = { [book_id] = { id = book_id, count = -1, pos = 0 } }
    local need_lock_cost = (#lock_list > 0)
    if need_lock_cost then
        local lock_cnt = rule and rule.skill_lock_costs and rule.skill_lock_costs[#lock_list]
        if lock_cnt and lock_cnt > 0 then
            cost_items[34221] = { id = 34221, count = -lock_cnt, pos = 0 }
        else
            local lock_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[113 + #lock_list]
            if lock_cfg and lock_cfg.items then
                ItemDefine.GetItemsFromCfg(lock_cfg.items, 1, true, cost_items, {})
            end
        end
    end
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg({ [32] = 50 }, 1, true, {}, cost_coins)
    local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_c ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = err_c, error = "精魄不足",
        }, stub_id)
    end
    local err_i = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_i ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = err_i, error = "技能书或锁技符不足",
        }, stub_id)
    end
    local open_cnt = math.max(0, (g.unlocked_passive_slots or 6) - #g.pet_passives)
    local candidates = {}
    for i = 1, #g.pet_passives do
        if not locked_set[i] then
            table.insert(candidates, i)
        end
    end
    local unlocked_cnt = #candidates
    local total_weight = open_cnt + unlocked_cnt
    if total_weight <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = ErrorCode.GhostSkillLockLimit, error = "没有可开格或可覆盖的未锁槽位",
        }, stub_id)
    end
    local bag_log = {}
    local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_log)
    if err_d ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = err_d, error = "扣除材料失败",
        }, stub_id)
    end
    local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
    if err_dc ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
            code = err_dc, error = "扣费失败",
        }, stub_id)
    end

    local new_sk = { book_item_id = book_id, attr_group = attr_group, tier = book_tier }
    local replaced_slot = -1
    local roll = math.random(1, total_weight)
    if roll <= open_cnt then
        table.insert(g.pet_passives, new_sk)
        replaced_slot = -1
    else
        local pick_i = candidates[math.random(1, unlocked_cnt)]
        g.pet_passives[pick_i] = new_sk
        replaced_slot = pick_i - 1
    end

    scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostLearnBook)
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostLearnSkillBookRspCmd, {
        code = ErrorCode.None, error = "", ghost = g, replaced_slot = replaced_slot,
    }, stub_id)
end

-- 5. 延寿丹恢复阴寿(34201..34210)
function Ghost.PBGhostRestoreLifeReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local g = ghosts.ghost_list[req.msg.ghost_uniqid or 0]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.GhostNotExist, error = "灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(g)
    if g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.GhostInGallery, error = "养灵殿温养中灵宠不可延寿，请先移出",
        }, stub_id)
    end
    if (g.life or 0) >= (g.max_life or 1000) then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "灵宠阴寿已满",
        }, stub_id)
    end
    local item_id = req.msg.item_id or 0
    local cnt = req.msg.item_count or 0
    if item_id < 34201 or item_id > 34210 or type(cnt) ~= "number" or cnt <= 0 or cnt ~= math.floor(cnt) then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "延寿丹参数非法",
        }, stub_id)
    end
    local icfg = GameCfg.Item and GameCfg.Item[item_id]
    local gcfg = GameCfg.GhostInfo[g.config_id]
    local pill_tier = math.floor((item_id - 34201) / 2) + 1
    if not icfg or (gcfg and gcfg.tier and gcfg.tier ~= pill_tier) then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "延寿丹阶位不匹配",
        }, stub_id)
    end
    local heal_per = (icfg.use_award and icfg.use_award[34]) or 100
    local need_life = (g.max_life or 1000) - (g.life or 0)
    local max_cnt = math.ceil(need_life / heal_per)
    if cnt > max_cnt then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "延寿丹数量超出所需上限",
        }, stub_id)
    end
    local cost_items = { [item_id] = { id = item_id, count = -cnt, pos = 0 } }
    local err_i = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_i ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = err_i, error = "延寿丹不足",
        }, stub_id)
    end
    local bag_log = {}
    local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_log)
    if err_d ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
            code = err_d, error = "扣除延寿丹失败",
        }, stub_id)
    end
    g.life = math.min(g.max_life, (g.life or 0) + heal_per * cnt)
    if g.life > 0 and g.pet_state == GhostDef.PetState.Dormant then
        g.pet_state = GhostDef.PetState.Idle
    end
    scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostRestoreLife)
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostRestoreLifeRspCmd, {
        code = ErrorCode.None, error = "", ghost = g,
    }, stub_id)
end

-- 6. 分解灵宠或仓库封灵魂瓮
function Ghost.PBGhostDecomposeReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local g_ids = req.msg.ghost_uniqids or {}
    local u_ids = req.msg.urn_uniqids or {}
    if #g_ids + #u_ids <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "请选择分解目标",
        }, stub_id)
    end
    if #g_ids + #u_ids > 50 then
        return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, {
            code = ErrorCode.ParamInvalid, error = "单次分解上限50个",
        }, stub_id)
    end

    local reward_map = {}
    local del_ghost_ids = {}
    local del_urn_map = {}
    local seen_g, seen_u = {}, {}

    local function add_reward(cid, num)
        if cid and num and num > 0 then
            reward_map[cid] = (reward_map[cid] or 0) + num
        end
    end

    for _, gid in ipairs(g_ids) do
        if seen_g[gid] then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.ParamInvalid, error = "灵宠列表重复" }, stub_id)
        end
        seen_g[gid] = true
        local g = ghosts.ghost_list[gid]
        if not g then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostNotExist, error = "灵宠不存在" }, stub_id)
        end
        if g.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostLocked, error = "灵宠已锁定" }, stub_id)
        end
        if g.pet_state == GhostDef.PetState.Battle or ghosts.battle_ghost_uniqid == gid then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostInBattle, error = "出战灵宠不可分解" }, stub_id)
        end
        if g.pet_state == GhostDef.PetState.Gallery then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可分解" }, stub_id)
        end
        local gcfg = GameCfg.GhostInfo[g.config_id]
        local tier = (gcfg and gcfg.tier) or 1
        local uplv = get_uplv_cfg(tier, g.quality or 1)
        local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
        add_reward(32, (uplv and uplv.recycle_coin) or (rule and rule.recycle_base_coin) or 10)
        if gcfg and gcfg.named_soul_id and gcfg.named_soul_id > 0 then
            add_reward(gcfg.named_soul_id, (rule and rule.recycle_named_soul_cnt) or 1)
        end
        table.insert(del_ghost_ids, gid)
    end

    for _, uid in ipairs(u_ids) do
        if seen_u[uid] then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.ParamInvalid, error = "封灵魂瓮列表重复" }, stub_id)
        end
        seen_u[uid] = true
        local pos, item_data = find_urn_in_cangku(uid)
        if not pos or not item_data or not item_data.special_info or not item_data.special_info.sealed_ghost then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostUrnInvalid, error = "封灵魂瓮无效" }, stub_id)
        end
        local snap = item_data.special_info.sealed_ghost
        if snap.is_locked then
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = ErrorCode.GhostLocked, error = "封灵魂瓮已锁定" }, stub_id)
        end
        local gcfg = GameCfg.GhostInfo[snap.config_id]
        local tier = (gcfg and gcfg.tier) or 1
        local uplv = get_uplv_cfg(tier, snap.quality or 1)
        local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
        add_reward(32, (uplv and uplv.recycle_coin) or (rule and rule.recycle_base_coin) or 10)
        if gcfg and gcfg.named_soul_id and gcfg.named_soul_id > 0 then
            add_reward(gcfg.named_soul_id, (rule and rule.recycle_named_soul_cnt) or 1)
        end
        del_urn_map[uid] = { config_id = item_data.common_info.config_id, uniqid = uid, pos = pos }
    end

    local bag_log = {}
    if next(del_urn_map) ~= nil then
        local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_urn_map, bag_log)
        if err_d ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = err_d, error = "扣除魂瓮失败" }, stub_id)
        end
    end

    local add_list = {}
    for cid, cnt in pairs(reward_map) do
        table.insert(add_list, { id = cid, count = cnt })
    end
    local stack_items, unstack_items, stack_coins = {}, {}, {}
    ItemDefine.GetItemDataFromIdCount(add_list, {}, stack_items, unstack_items, stack_coins)
    if table.size(stack_items) + table.size(unstack_items) > 0 then
        local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_log)
        if err_a ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = err_a, error = "仓库空间不足" }, stub_id)
        end
    end
    if table.size(stack_coins) > 0 then
        local err_c = scripts.Bag.DealCoins(stack_coins, bag_log)
        if err_c ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, { code = err_c, error = "发放精魄失败" }, stub_id)
        end
    end
    for _, gid in ipairs(del_ghost_ids) do
        ghosts.ghost_list[gid] = nil
    end
    scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostDecompose)
    if #del_ghost_ids > 0 then
        Ghost.SyncAndSave({}, del_ghost_ids, false)
    end
    return context.S2C(context.net_id, CmdCode.PBGhostDecomposeRspCmd, {
        code = ErrorCode.None, error = "", rewards = reward_map,
    }, stub_id)
end

-- 7. 加锁/解锁/改名/实例换肤 (op=1锁定, op=2改名, op=3实例级换肤nick_name传skin_id字符串)
function Ghost.PBGhostLockOrRenameReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
            code = ErrorCode.LockItemRole, error = "对局锁定期间不可修改灵宠",
        }, stub_id)
    end
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    local g = ghosts.ghost_list[req.msg.ghost_uniqid or 0]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
            code = ErrorCode.GhostNotExist, error = "灵宠不存在",
        }, stub_id)
    end
    if req.msg.op == 1 then
        g.is_locked = req.msg.is_locked and true or false
    elseif req.msg.op == 2 then
        local name = req.msg.nick_name or ""
        name = name:match("^%s*(.-)%s*$") or ""
        if string.find(name, "[%c]") then
            return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                code = ErrorCode.GhostNicknameInvalid, error = "昵称包含非法控制字符",
            }, stub_id)
        end
        if name ~= "" then
            if string.find(name, "%s") then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.GhostNicknameInvalid, error = "昵称不可包含空格",
                }, stub_id)
            end
            local ok_utf8, ulen = pcall(utf8.len, name)
            if not ok_utf8 or not ulen or ulen < 1 then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.GhostNicknameInvalid, error = "昵称编码非法",
                }, stub_id)
            end
            local width = 0
            for _, cp in utf8.codes(name) do
                width = width + ((cp <= 127) and 1 or 2)
            end
            if width < 1 or width > 12 then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.GhostNicknameInvalid, error = "昵称限中文6字或英文12字符内",
                }, stub_id)
            end
            if WordFilter.ContainsSensitive(name) then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.GhostNicknameInvalid, error = "昵称包含敏感词",
                }, stub_id)
            end
        end
        g.nick_name = name
    elseif req.msg.op == 3 then
        local target_skin = tonumber(req.msg.nick_name) or 0
        local img = ensure_default_ghost_image(ghosts, g.config_id)
        if target_skin == 0 then
            g.skin_id = 0
        else
            local scfg = GameCfg.Skin and GameCfg.Skin[target_skin]
            if not scfg or scfg.belong ~= g.config_id then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.ItemNotExist, error = "皮肤归属与该灵宠不匹配",
                }, stub_id)
            end
            local owned = false
            if img and img.skin_id_list then
                for _, sid in ipairs(img.skin_id_list) do
                    if sid == target_skin then
                        owned = true
                        break
                    end
                end
            end
            if not owned and scripts.ItemImage and scripts.ItemImage.CheckImageValid and scripts.ItemImage.CheckImageValid(target_skin) then
                owned = true
                if img then
                    img.skin_id_list = img.skin_id_list or {}
                    table.insert(img.skin_id_list, target_skin)
                end
            end
            if not owned then
                return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
                    code = ErrorCode.ItemNotExist, error = "未拥有该灵宠皮肤",
                }, stub_id)
            end
            g.skin_id = target_skin
        end
    else
        return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
            code = ErrorCode.ParamInvalid, error = "未知操作",
        }, stub_id)
    end
    if req.msg.op == 3 and ghosts.battle_ghost_uniqid == g.uniqid then
        Ghost.SetGhostBattle(g.uniqid, true)
    end
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostLockOrRenameRspCmd, {
        code = ErrorCode.None, error = "", ghost = g,
    }, stub_id)
end

-- 8. 灵宠背包扩容(4->32格)
function Ghost.PBGhostExpandBagReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostExpandBagRspCmd, {
            code = ErrorCode.LockItemRole, error = "对局锁定期间不可扩容灵宠背包",
        }, stub_id)
    end
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    local next_id = (ghosts.expand_lv or 0) + 2
    local cfg = GameCfg.GhostBagExpansion and GameCfg.GhostBagExpansion[next_id]
    if not cfg then
        return context.S2C(context.net_id, CmdCode.PBGhostExpandBagRspCmd, {
            code = ErrorCode.GhostBagMaxCap, error = "灵宠背包已达上限",
        }, stub_id)
    end
    local cost_coins = {}
    if cfg.cost then
        ItemDefine.GetItemsFromCfg(cfg.cost, 1, true, {}, cost_coins)
    end
    if table.size(cost_coins) > 0 then
        local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_c ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBGhostExpandBagRspCmd, {
                code = err_c, error = "精魄不足",
            }, stub_id)
        end
        local bag_log = {}
        local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostExpandBagRspCmd, {
                code = err_dc, error = "扣费失败",
            }, stub_id)
        end
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostExpandBag)
    end
    ghosts.expand_lv = (ghosts.expand_lv or 0) + 1
    ghosts.bag_capacity = cfg.grids
    Ghost.SyncAndSave({}, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostExpandBagRspCmd, {
        code = ErrorCode.None, error = "", bag_capacity = ghosts.bag_capacity, expand_lv = ghosts.expand_lv,
    }, stub_id)
end

-- 9. 养灵殿统一路由(op=1解锁席位,2入/出殿,3温养结算,4聚阴香,5发起夜游,6领夜游奖励)
function Ghost.PBGhostGalleryOpReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostGalleryOpRspCmd, {
            code = ErrorCode.LockItemRole, error = "对局锁定期间不可操作养灵殿",
        }, stub_id)
    end
    Ghost.EnsureDefaults()
    local ghosts = scripts.UserModel.GetGhosts()
    local op = req.msg.op or 0
    local slot_id = req.msg.slot_id or 0
    local now_ts = moon.time()
    local rewards = {}
    local updated_ghosts = {}
    local changed_ids = {}

    local function reply(code, err_msg)
        return context.S2C(context.net_id, CmdCode.PBGhostGalleryOpRspCmd, {
            code = code,
            error = err_msg or "",
            unlocked_gallery_slot = ghosts.unlocked_gallery_slot or 1,
            slots = ghosts.gallery_slots or {},
            rewards = rewards,
            updated_ghosts = updated_ghosts,
        }, stub_id)
    end

    if op == 1 then -- 解锁席位
        local next_slot = (ghosts.unlocked_gallery_slot or 1) + 1
        if next_slot > 6 then
            return reply(ErrorCode.GhostHallSlotInvalid, "已解锁全部席位")
        end
        local cc = GameCfg.CommonConfig and GameCfg.CommonConfig[117 + next_slot]
        local cost_coins = {}
        if cc and cc.items then
            ItemDefine.GetItemsFromCfg(cc.items, 1, true, {}, cost_coins)
        end
        if table.size(cost_coins) > 0 then
            local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
            if err_c ~= ErrorCode.None then return reply(err_c, "精魄不足") end
            local bag_log = {}
            local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
            if err_dc ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_log)
                return reply(err_dc, "扣费失败")
            end
            scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostHallUnlock)
        end
        ghosts.unlocked_gallery_slot = next_slot
        Ghost.SyncAndSave({}, {}, true)
        return reply(ErrorCode.None, "")
    end

    local function calc_patrol_rewards(g, tier_idx, out_rewards)
        local gcfg = g and GameCfg.GhostInfo[g.config_id]
        local tier = (gcfg and gcfg.tier) or 1
        local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
        local dur_idx = (tier_idx and tier_idx >= 1 and tier_idx <= 3) and tier_idx or 1
        -- 1. 精魄(Coin32): GhostTierRule.patrol_base_coin * GhostUpLv.recycle_factor_pct * CommonConfig[262].items[dur_idx] / 10000
        local mult_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[262]
        local default_mult = ({ 100, 160, 350 })[dur_idx] or 100
        local mult_pct = (mult_cfg and mult_cfg.items and mult_cfg.items[dur_idx]) or default_mult
        local uplv = get_uplv_cfg(tier, (g and g.quality) or 1)
        local qual_pct = (uplv and uplv.recycle_factor_pct) or 100
        local base_coin = (rule and rule.patrol_base_coin) or 8
        local coin_amt = math.max(1, math.floor((base_coin * qual_pct * mult_pct + 5000) / 10000))
        out_rewards[32] = (out_rewards[32] or 0) + coin_amt
        -- 2. 随机被动技能书残页(45701..45707): CommonConfig[256+tier], 数量 CommonConfig[263]
        local page_pool_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[256 + tier]
        if page_pool_cfg and page_pool_cfg.items then
            local page_id = weighted_pick(page_pool_cfg.items)
            if page_id then
                local qty_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[263]
                local encoded = qty_cfg and qty_cfg.items and qty_cfg.items[tier * 10 + dur_idx]
                local p_min, p_max = 1, 1
                if encoded and encoded >= 100 then
                    p_min = math.floor(encoded / 100)
                    p_max = encoded % 100
                    if p_max < p_min then p_max = p_min end
                end
                out_rewards[page_id] = (out_rewards[page_id] or 0) + math.random(p_min, p_max)
            end
        end
        -- 3. 随机 43xxx 制造材料: GhostTierRule.patrol_drop_pool, 数量 CommonConfig[264]
        if rule and rule.patrol_drop_pool then
            local drop_id = weighted_pick(rule.patrol_drop_pool)
            if drop_id then
                local mat_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[264]
                local encoded = mat_cfg and mat_cfg.items and mat_cfg.items[dur_idx]
                local m_min, m_max = 1, 3
                if encoded and encoded >= 100 then
                    m_min = math.floor(encoded / 100)
                    m_max = encoded % 100
                    if m_max < m_min then m_max = m_min end
                end
                out_rewards[drop_id] = (out_rewards[drop_id] or 0) + math.random(m_min, m_max)
            end
        end
    end

    if op == 6 and slot_id == 0 then
        -- 一键领取所有已完成夜游
        local bag_log = {}
        local add_list = {}
        local claimed_slots = {}
        for i = 1, (ghosts.unlocked_gallery_slot or 1) do
            local s = ghosts.gallery_slots[i]
            if s and s.ghost_uniqid > 0 and s.mode == GhostDef.HallMode.Patrol and now_ts >= (s.patrol_end_ts or 0) then
                local g = ghosts.ghost_list[s.ghost_uniqid]
                calc_patrol_rewards(g, s.patrol_tier_idx or 1, rewards)
                table.insert(claimed_slots, s)
            end
        end
        for cid, cnt in pairs(rewards) do
            table.insert(add_list, { id = cid, count = cnt })
        end
        if #add_list > 0 then
            local si, ui, sc = {}, {}, {}
            ItemDefine.GetItemDataFromIdCount(add_list, {}, si, ui, sc)
            if table.size(si) + table.size(ui) > 0 then
                local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, bag_log)
                if err_a ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_log)
                    rewards = {}
                    return reply(err_a, "仓库空间不足")
                end
            end
            if table.size(sc) > 0 then
                local err_c = scripts.Bag.DealCoins(sc, bag_log)
                if err_c ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_log)
                    rewards = {}
                    return reply(err_c, "仓库空间不足")
                end
            end
            for _, s in ipairs(claimed_slots) do
                s.mode = GhostDef.HallMode.Rest
                s.patrol_end_ts = 0
                s.patrol_tier_idx = 0
            end
            scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostHallPatrolReward)
        end
        Ghost.SyncAndSave({}, {}, true)
        return reply(ErrorCode.None, "")
    end

    if slot_id < 1 or slot_id > (ghosts.unlocked_gallery_slot or 1) then
        return reply(ErrorCode.GhostHallSlotInvalid, "席位未解锁或无效")
    end
    local slot = ghosts.gallery_slots[slot_id]
    reset_slot_daily_if_needed(slot, now_ts)

    if op == 2 then -- 入/出殿 (ghost_uniqid=0出殿)
        local gid = req.msg.ghost_uniqid or 0
        if gid == 0 then
            if slot.ghost_uniqid > 0 then
                if slot.mode == GhostDef.HallMode.Heal then
                    local _, changed = settle_hall_heal(ghosts, slot, now_ts)
                    if changed then table.insert(changed_ids, slot.ghost_uniqid) end
                elseif slot.mode == GhostDef.HallMode.Patrol then
                    if now_ts < (slot.patrol_end_ts or 0) then
                        return reply(ErrorCode.GhostHallPatrolNotDone, "夜游未完成")
                    end
                    return reply(ErrorCode.GhostHallStateConflict, "夜游已完成，请先领取奖励再移出")
                end
                local og = ghosts.ghost_list[slot.ghost_uniqid]
                if og then
                    og.pet_state = (og.life <= 0) and GhostDef.PetState.Dormant or GhostDef.PetState.Idle
                    table.insert(changed_ids, og.uniqid)
                    table.insert(updated_ghosts, og)
                end
                slot.ghost_uniqid = 0
                slot.mode = GhostDef.HallMode.Rest
                slot.patrol_end_ts = 0
                slot.patrol_tier_idx = 0
            end
        else
            local g = ghosts.ghost_list[gid]
            if not g then return reply(ErrorCode.GhostNotExist, "灵宠不存在") end
            if g.pet_state == GhostDef.PetState.Battle or ghosts.battle_ghost_uniqid == gid then
                return reply(ErrorCode.GhostInBattle, "出战灵宠不可入殿")
            end
            local exist_slot = find_hall_slot_of_ghost(ghosts, gid)
            if exist_slot and exist_slot ~= slot_id then
                return reply(ErrorCode.GhostHallStateConflict, "灵宠已在其他席位")
            end
            if slot.ghost_uniqid > 0 then
                return reply(ErrorCode.GhostHallStateConflict, "席位已有灵宠")
            end
            g.pet_state = GhostDef.PetState.Gallery
            slot.ghost_uniqid = gid
            slot.mode = GhostDef.HallMode.Rest
            slot.start_ts = now_ts
            slot.last_settle_ts = now_ts
            table.insert(changed_ids, gid)
            table.insert(updated_ghosts, g)
        end
        Ghost.SyncAndSave(changed_ids, {}, true)
        return reply(ErrorCode.None, "")
    elseif op == 3 then -- 开启/结算温养
        if slot.ghost_uniqid == 0 then return reply(ErrorCode.GhostNotExist, "席位为空") end
        if slot.mode == GhostDef.HallMode.Patrol then return reply(ErrorCode.GhostHallStateConflict, "夜游中不可温养") end
        if slot.mode == GhostDef.HallMode.Heal then
            local _, changed = settle_hall_heal(ghosts, slot, now_ts)
            if changed then
                table.insert(changed_ids, slot.ghost_uniqid)
                table.insert(updated_ghosts, ghosts.ghost_list[slot.ghost_uniqid])
            end
        else
            local g = ghosts.ghost_list[slot.ghost_uniqid]
            if g and (g.life or 0) >= (g.max_life or 1000) then
                return reply(ErrorCode.ParamInvalid, "灵宠阴寿已满，无需温养")
            end
            slot.mode = GhostDef.HallMode.Heal
            slot.start_ts = now_ts
            slot.last_settle_ts = now_ts
        end
        Ghost.SyncAndSave(changed_ids, {}, true)
        return reply(ErrorCode.None, "")
    elseif op == 4 then -- 聚阴香(消耗仓库34211聚阴香x1, 对标Gods.lua)
        if slot.ghost_uniqid == 0 then return reply(ErrorCode.GhostNotExist, "席位为空") end
        if slot.mode == GhostDef.HallMode.Patrol then
            return reply(ErrorCode.GhostHallStateConflict, "夜游中不可点聚阴香")
        end
        if slot.daily_incense == 1 then return reply(ErrorCode.GhostHallIncenseUsed, "今日已点聚阴香") end
        local g_check = ghosts.ghost_list[slot.ghost_uniqid]
        if g_check and (g_check.life or 0) >= (g_check.max_life or 1000) then
            return reply(ErrorCode.ParamInvalid, "灵宠阴寿已满，无需点燃聚阴香")
        end
        local cost_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[126]
        local cost_items = {}
        local cost_coins = {}
        if cost_cfg and cost_cfg.items then
            ItemDefine.GetItemsFromCfg(cost_cfg.items, 1, true, cost_items, cost_coins)
        end
        if table.size(cost_items) > 0 then
            local err_i = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
            if err_i ~= ErrorCode.None then return reply(err_i, "聚阴香不足") end
        end
        if table.size(cost_coins) > 0 then
            local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
            if err_c ~= ErrorCode.None then return reply(err_c, "灵币不足") end
        end
        local bag_log = {}
        if table.size(cost_items) > 0 then
            local err_di = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_log)
            if err_di ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_log)
                return reply(err_di, "聚阴香不足")
            end
        end
        if table.size(cost_coins) > 0 then
            local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
            if err_dc ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_log)
                return reply(err_dc, "扣费失败")
            end
        end
        if #bag_log > 0 or table.size(cost_items) > 0 or table.size(cost_coins) > 0 then
            scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostHallIncense)
        end
        local bonus_life = get_common_val(127, 20)
        local g = ghosts.ghost_list[slot.ghost_uniqid]
        if slot.mode == GhostDef.HallMode.Heal then
            settle_hall_heal(ghosts, slot, now_ts)
            slot.last_settle_ts = now_ts
        end
        if g then
            g.life = math.min(g.max_life, (g.life or 0) + bonus_life)
            table.insert(changed_ids, g.uniqid)
            table.insert(updated_ghosts, g)
        end
        slot.daily_incense = 1
        slot.incense_end_ts = now_ts + 4 * 3600
        -- 静置态点聚阴香自动切入温养态，避免4h双倍空转浪费
        if slot.mode == GhostDef.HallMode.Rest then
            slot.mode = GhostDef.HallMode.Heal
            slot.start_ts = now_ts
            slot.last_settle_ts = now_ts
        end
        Ghost.SyncAndSave(changed_ids, {}, true)
        return reply(ErrorCode.None, "")
    elseif op == 5 then -- 发起夜游(8h/12h/24h, 出发预扣阴寿 20/h)
        if slot.ghost_uniqid == 0 then return reply(ErrorCode.GhostNotExist, "席位为空") end
        if slot.mode == GhostDef.HallMode.Patrol then return reply(ErrorCode.GhostHallStateConflict, "已在夜游中") end
        local g = ghosts.ghost_list[slot.ghost_uniqid]
        if not g then return reply(ErrorCode.GhostNotExist, "灵宠不存在") end
        if slot.mode == GhostDef.HallMode.Heal then
            local _, changed = settle_hall_heal(ghosts, slot, now_ts)
            if changed then
                table.insert(changed_ids, slot.ghost_uniqid)
            end
        end
        local tier_idx = req.msg.patrol_tier_idx or 1
        if tier_idx < 1 or tier_idx > 3 then tier_idx = 1 end
        local default_hours = ({ 8, 12, 24 })[tier_idx] or 8
        local hours = get_common_val(127 + tier_idx, default_hours)
        local life_per_hour = get_common_val(256, 20)
        local need_life = hours * life_per_hour
        if (g.life or 0) < need_life then
            if #changed_ids > 0 then
                table.insert(updated_ghosts, g)
                Ghost.SyncAndSave(changed_ids, {}, true)
            end
            return reply(ErrorCode.GhostZeroLife, "阴寿不足")
        end
        g.life = g.life - need_life
        if #changed_ids == 0 then
            table.insert(changed_ids, g.uniqid)
        end
        table.insert(updated_ghosts, g)
        slot.mode = GhostDef.HallMode.Patrol
        slot.patrol_tier_idx = tier_idx
        slot.start_ts = now_ts
        slot.patrol_end_ts = now_ts + hours * 3600
        Ghost.SyncAndSave(changed_ids, {}, true)
        return reply(ErrorCode.None, "")
    elseif op == 6 then -- 领取单个席位夜游奖励
        if slot.ghost_uniqid == 0 or slot.mode ~= GhostDef.HallMode.Patrol then
            return reply(ErrorCode.GhostHallStateConflict, "无进行中夜游")
        end
        if now_ts < (slot.patrol_end_ts or 0) then
            return reply(ErrorCode.GhostHallPatrolNotDone, "夜游未完成")
        end
        local g = ghosts.ghost_list[slot.ghost_uniqid]
        calc_patrol_rewards(g, slot.patrol_tier_idx or 1, rewards)
        local add_list = {}
        for cid, cnt in pairs(rewards) do table.insert(add_list, { id = cid, count = cnt }) end
        local bag_log = {}
        local si, ui, sc = {}, {}, {}
        ItemDefine.GetItemDataFromIdCount(add_list, {}, si, ui, sc)
        if table.size(si) + table.size(ui) > 0 then
            local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, bag_log)
            if err_a ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_log)
                rewards = {}
                return reply(err_a, "仓库空间不足")
            end
        end
        if table.size(sc) > 0 then
            local err_c = scripts.Bag.DealCoins(sc, bag_log)
            if err_c ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_log)
                rewards = {}
                return reply(err_c, "仓库空间不足")
            end
        end
        scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostHallPatrolReward)
        slot.mode = GhostDef.HallMode.Rest
        slot.patrol_end_ts = 0
        slot.patrol_tier_idx = 0
        Ghost.SyncAndSave({}, {}, true)
        return reply(ErrorCode.None, "")
    elseif op == 7 then -- 夜游提前召回(不退阴寿、不发奖、归静置)
        if slot.ghost_uniqid == 0 or slot.mode ~= GhostDef.HallMode.Patrol then
            return reply(ErrorCode.GhostHallStateConflict, "无进行中夜游")
        end
        if now_ts >= (slot.patrol_end_ts or 0) then
            return reply(ErrorCode.GhostHallStateConflict, "夜游已完成请直接领取")
        end
        slot.mode = GhostDef.HallMode.Rest
        slot.patrol_end_ts = 0
        slot.patrol_tier_idx = 0
        slot.start_ts = now_ts
        slot.last_settle_ts = now_ts
        Ghost.SyncAndSave({}, {}, true)
        return reply(ErrorCode.None, "")
    end
    return reply(ErrorCode.ParamInvalid, "未知养灵殿操作")
end

-- 10. 成品灵宠封灵入瓮(扣20精魄, 强制skin_id=0, 入仓库882001..882005)
function Ghost.PBGhostSealToUrnReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local gid = req.msg.ghost_uniqid or 0
    local g = ghosts.ghost_list[gid]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, {
            code = ErrorCode.GhostNotExist, error = "灵宠不存在",
        }, stub_id)
    end
    normalize_ghost(g)
    if g.is_locked then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = ErrorCode.GhostLocked, error = "灵宠已锁定" }, stub_id)
    end
    if g.pet_state == GhostDef.PetState.Battle or ghosts.battle_ghost_uniqid == gid then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = ErrorCode.GhostInBattle, error = "出战灵宠不可封灵" }, stub_id)
    end
    if g.pet_state == GhostDef.PetState.Gallery then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = ErrorCode.GhostInGallery, error = "养灵殿灵宠不可封灵" }, stub_id)
    end
    local gcfg = GameCfg.GhostInfo[g.config_id]
    local tier = (gcfg and gcfg.tier) or 1
    local rule = GameCfg.GhostTierRule and GameCfg.GhostTierRule[tier]
    local urn_id = rule and rule.sealed_item_id
    local ucfg = urn_id and GameCfg.UniqueItem and GameCfg.UniqueItem[urn_id]
    if not ucfg then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = ErrorCode.ConfigError, error = "魂瓮配置缺失" }, stub_id)
    end
    local cost_coins = {}
    if rule.seal_cost then
        ItemDefine.GetItemsFromCfg(rule.seal_cost, 1, true, {}, cost_coins)
    end
    local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_c ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = err_c, error = "精魄不足" }, stub_id)
    end
    local urn_item = ItemDef.newItemData()
    urn_item.itype = ItemDefine.EItemSmallType.SealedGhost
    urn_item.common_info.config_id = urn_id
    urn_item.common_info.uniqid = common.UniqueId.next()
    urn_item.common_info.item_count = 1
    urn_item.common_info.item_type = ucfg.type1 or 0
    urn_item.common_info.trade_cnt = g.trade_cnt or 0
    urn_item.special_info.sealed_ghost = snapshot_from_ghost(g)

    local bag_log = {}
    local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, {}, { urn_item }, bag_log)
    if err_a ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = err_a, error = "仓库空间不足" }, stub_id)
    end
    if table.size(cost_coins) > 0 then
        local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, { code = err_dc, error = "扣费失败" }, stub_id)
        end
    end
    ghosts.ghost_list[gid] = nil
    scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostSealToUrn)
    Ghost.SyncAndSave({}, { gid }, false)
    return context.S2C(context.net_id, CmdCode.PBGhostSealToUrnRspCmd, {
        code = ErrorCode.None, error = "", removed_ghost_id = gid, urn_item = urn_item,
    }, stub_id)
end

-- 11. 主动技能切换(V1预留)
function Ghost.PBGhostActiveSkillSwitchReqCmd(req)
    Ghost.EnsureDefaults()
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local ghosts = scripts.UserModel.GetGhosts()
    local g = ghosts.ghost_list[req.msg.ghost_uniqid or 0]
    if not g then
        return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd, {
            code = ErrorCode.GhostNotExist, error = "灵宠不存在",
        }, stub_id)
    end
    local skill_ids = req.msg.skill_ids or {}
    local max_cnt = get_common_val(109, 5)
    if #skill_ids > max_cnt then
        return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd, {
            code = ErrorCode.ParamInvalid, error = "主动技超过上限",
        }, stub_id)
    end
    local gcfg = GameCfg.GhostInfo[g.config_id]
    local allowed = {}
    for _, sid in ipairs((gcfg and gcfg.active_skills) or {}) do
        allowed[sid] = true
    end
    local seen_sid = {}
    for _, sid in ipairs(skill_ids) do
        if seen_sid[sid] then
            return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd, {
                code = ErrorCode.ParamInvalid, error = "主动技不可重复装备",
            }, stub_id)
        end
        seen_sid[sid] = true
        if not allowed[sid] then
            return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd, {
                code = ErrorCode.ParamInvalid, error = "非本灵宠可用主动技",
            }, stub_id)
        end
    end
    g.equipped_active_skills = table.copy(skill_ids)
    Ghost.SyncAndSave({ g.uniqid }, {}, false)
    return context.S2C(context.net_id, CmdCode.PBGhostActiveSkillSwitchRspCmd, {
        code = ErrorCode.None, error = "", ghost = g,
    }, stub_id)
end

-- 12. 被动技能书全档10合1大回收
function Ghost.PBGhostMergeBookReqCmd(req)
    local stub_id = req.msg_context.stub_id
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd,
            { code = ErrorCode.LockItemRole, error = "变更操作被锁定" }, stub_id)
    end
    local book_counts = req.msg.book_counts or {}
    local need_cnt = get_common_val(142, 10)
    local total = 0
    local target_tier = nil
    local cost_items = {}

    for bid, cnt in pairs(book_counts) do
        local ag, bt = get_skill_book_meta(bid)
        if not ag or type(cnt) ~= "number" or cnt <= 0 or cnt ~= math.floor(cnt) or bt < 1 or bt > 6 then
            return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, {
                code = ErrorCode.GhostBookMergeInvalid, error = "技能书品阶不合法(须同阶1..6)",
            }, stub_id)
        end
        if target_tier == nil then
            target_tier = bt
        elseif target_tier ~= bt then
            return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, {
                code = ErrorCode.GhostBookMergeInvalid, error = "投入技能书须同一品阶",
            }, stub_id)
        end
        total = total + cnt
        cost_items[bid] = { id = bid, count = -cnt, pos = 0 }
    end
    if total ~= need_cnt or not target_tier then
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, {
            code = ErrorCode.GhostBookMergeInvalid, error = "投入数量须为10本",
        }, stub_id)
    end

    local cost_cfg = GameCfg.CommonConfig and GameCfg.CommonConfig[142 + target_tier]
    local cost_coins = {}
    if cost_cfg and cost_cfg.items then
        ItemDefine.GetItemsFromCfg(cost_cfg.items, 1, true, {}, cost_coins)
    end
    local coin32_cost = 0
    if cost_coins[32] then
        coin32_cost = math.abs(type(cost_coins[32]) == "table" and (cost_coins[32].coin_count or 0) or cost_coins[32])
    end
    local err_i = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_i ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = err_i, error = "技能书不足" }, stub_id)
    end
    if table.size(cost_coins) > 0 then
        local err_c = scripts.Bag.CheckCoinsEnough(cost_coins)
        if err_c ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = err_c, error = "精魄不足" }, stub_id)
        end
    end

    -- 目标高一阶随机技能书(22组任选)
    local next_tier = target_tier + 1
    local new_book_id = 95000 + math.random(1, 22) * 10 + next_tier
    if not GameCfg.Item or not GameCfg.Item[new_book_id] then
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = ErrorCode.ConfigError, error = "目标技能书不存在" }, stub_id)
    end

    local bag_log = {}
    local err_d = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_log)
    if err_d ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = err_d, error = "扣除技能书失败" }, stub_id)
    end
    if table.size(cost_coins) > 0 then
        local err_dc = scripts.Bag.DealCoins(cost_coins, bag_log)
        if err_dc ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_log)
            return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = err_dc, error = "扣费失败" }, stub_id)
        end
    end
    local si, ui, sc = {}, {}, {}
    ItemDefine.GetItemDataFromIdCount({ { id = new_book_id, count = 1 } }, {}, si, ui, sc)
    local err_a = scripts.Bag.AddItems(BagDef.BagType.Cangku, si, ui, bag_log)
    if err_a ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_log)
        return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, { code = err_a, error = "仓库空间不足" }, stub_id)
    end
    scripts.Bag.SaveAndLog(bag_log, ItemDef.ChangeReason.GhostBookMerge)
    return context.S2C(context.net_id, CmdCode.PBGhostMergeBookRspCmd, {
        code = ErrorCode.None, error = "", new_book_item_id = new_book_id, cost_coin_32 = coin32_cost,
    }, stub_id)
end

return Ghost
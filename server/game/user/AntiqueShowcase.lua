-- AntiqueShowcase.lua
--require("common.LuaPanda").start("127.0.0.1", 8818)
local moon    = require "moon"
local common  = require "common"
local uuid    = require "uuid"
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local BagDef = require("common.def.BagDef")
local ItemDef         = require("common.def.ItemDef")
local MissionDef = require("common.def.MissionDef")
local ItemDefine = require("common.logic.ItemDefine")
local ChatLogic = require("common.logic.ChatLogic")

---@type user_context
local context = ...
local scripts = context.scripts

---@class AntiqueShowcase
local AntiqueShowcase = {}

function AntiqueShowcase.Init()
    --加载全部展柜数据
    local showcaseInfos = AntiqueShowcase.LoadShowcases()
    if showcaseInfos then
        scripts.UserModel.SetAntiqueShowcase(showcaseInfos)
    end

    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        -- 初始化展示柜数据结构
        showcases = ItemDef.newAntiqueShowcaseS()

        -- 根据配置表动态创建展示柜
        local showcaseConfig = GameCfg.AntiqueSlot
        if not showcaseConfig or next(showcaseConfig) == nil then
            return ErrorCode.ConfigError, "配置错误"
        end

        for _, config in pairs(showcaseConfig) do
            local newShowcase = ItemDef.newAntiqueShowcase()
            newShowcase.showcase_id = config.id
            newShowcase.box_num = config.num

            showcases.antique_showcase_list[newShowcase.showcase_id] = newShowcase
        end

        scripts.UserModel.SetAntiqueShowcase(showcases)
    end

    -- 初始化预设数据
    local need_save = AntiqueShowcase.InitPresets()
    if need_save then
        AntiqueShowcase.SaveShowcasesNow()
    end
end

function AntiqueShowcase.Start(isnew)
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return false
    end

    -- Start阶段(全部模块Init已完成, 背包必已加载): 执行越界古董退包(调小格数遗留), 有变更则落库
    if AntiqueShowcase.RefreshBoxNumFromConfig(showcases, true) then
        AntiqueShowcase.SaveShowcasesNow()
    end

    if isnew then
        AntiqueShowcase.SaveShowcasesNow()
    end
end

function AntiqueShowcase.SaveShowcasesNow()
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return false
    end

    local success = Database.saveuserantiqueshowcase(context.addr_db_user, context.uid, showcases)
    return success
end

function AntiqueShowcase.LoadShowcases()
    local showcaseInfos, db_err = Database.loaduserantiqueshowcase(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    if showcaseInfos then
        -- 登录(Init阶段, 背包可能未加载)只对齐box_num不退包; 越界古董退包在Start阶段执行(那时背包必已加载)
        if AntiqueShowcase.RefreshBoxNumFromConfig(showcaseInfos, false) then
            Database.saveuserantiqueshowcase(context.addr_db_user, context.uid, showcaseInfos)
        end
    end
    return showcaseInfos
end

-- 展柜格数与配置表对齐: 玩家数据里的box_num只在建号初始化时写入一次, 后续以配置表为准
-- (上架越界校验走配置表num, 客户端格位数依据同步数据里的box_num, 两者需一致)
-- 覆盖: 当前激活柜(antique_showcase_list) + 全部预设页(antique_preset_list[].showcase_data, 每页独立一份柜数据)
-- 调小时: 越界格(idx>新num)的古董自动退回背包(走AntiqueShow=43记账); 退包失败(背包满等)则保留原格,
--         下次对齐重试, 玩家也可用一键卸载自救(单格下架会被越界校验拒绝)
-- 退包时机注意: 允许退包的调用点必须在背包加载之后(模块Init顺序无保证, 登录Init阶段只对齐不退包,
--              Start阶段/操作同步路径才退包), 否则AddItems失败仅是推迟、无数据风险
-- @param allow_retreat boolean 是否执行越界退包(登录Init阶段传false)
-- @return boolean 有无变更
function AntiqueShowcase.RefreshBoxNumFromConfig(showcases, allow_retreat)
    allow_retreat = (allow_retreat ~= false)
    showcases = showcases or scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return false
    end
    local cfgs = GameCfg.AntiqueSlot
    if not cfgs then
        return false
    end
    local changed = false

    -- 越界格(idx>新num)古董退包: 退一件清一格, 失败保留待重试
    local function retreat_overflow(showcase_list)
        if not allow_retreat or not showcase_list then
            return
        end
        for showcase_id, showcase in pairs(showcase_list) do
            local cfg = cfgs[showcase_id]
            local list = showcase and showcase.antique_show_list
            if cfg and list then
                for idx, antique_data in pairs(list) do
                    if idx > cfg.num and antique_data and antique_data.common_info then
                        local bag_change_log = {}
                        local takeoff_items = { [antique_data.common_info.uniqid] = antique_data }
                        local err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, {}, takeoff_items, bag_change_log)
                        if err_code == ErrorCode.None then
                            list[idx] = nil
                            changed = true
                            scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.AntiqueShow)
                            moon.info(string.format(
                                "[AntiqueShowcase] retreat overflow antique on shrink: uid=%d cabinet=%d idx=%d item=%d uniqid=%d",
                                context.uid, showcase_id, idx,
                                antique_data.common_info.config_id or 0, antique_data.common_info.uniqid or 0))
                        else
                            -- 退包失败(背包满等): 保留原格, 留待下次对齐重试
                            moon.error(string.format(
                                "[AntiqueShowcase] retreat overflow antique failed: uid=%d cabinet=%d idx=%d err=%d (保留, 下次重试)",
                                context.uid, showcase_id, idx, err_code))
                        end
                    end
                end
            end
        end
    end

    local function align_list(showcase_list)
        if not showcase_list then
            return
        end
        for showcase_id, showcase in pairs(showcase_list) do
            local cfg = cfgs[showcase_id]
            if cfg and showcase.box_num ~= cfg.num then
                -- 先退越界古董再缩格数(退包失败时格子里仍有数据, box_num照样对齐; 残留格下次对齐重试)
                retreat_overflow({ [showcase_id] = showcase })
                showcase.box_num = cfg.num
                changed = true
            end
        end
    end
    align_list(showcases.antique_showcase_list)
    if showcases.antique_preset_list then
        for _idx, preset in pairs(showcases.antique_preset_list) do
            align_list(preset and preset.showcase_data)
        end
    end
    -- 兜底: 清理box_num未变但仍有越界残留的格子(如上次退包失败遗留)
    retreat_overflow(showcases.antique_showcase_list)
    if showcases.antique_preset_list then
        for _idx, preset in pairs(showcases.antique_preset_list) do
            retreat_overflow(preset and preset.showcase_data)
        end
    end
    return changed
end

-- 同步完整展示柜数据（含预设列表）给客户端并保存
function AntiqueShowcase.SyncAllToClient()
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return false
    end

    -- 同步前对齐box_num(配置表热更后无需重登, 下一次同步即生效)
    AntiqueShowcase.RefreshBoxNumFromConfig(showcases)

    local update_msg = {
        antique_showcase_data = showcases,
    }

    context.S2C(context.net_id, CmdCode["PBAntiqueShowcaseUpdateSyncCmd"], update_msg, 0)

    AntiqueShowcase.SaveShowcasesNow()
end

-- 新增展柜（如果不存在）
function AntiqueShowcase.AddShowcase(showcase_id, change_ids)
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return false
    end

    if not showcases[showcase_id] then
        local newShowcase = ItemDef.newAntiqueShowcase()
        newShowcase.showcase_id = showcase_id
        newShowcase.box_num = 0
        showcases.antique_showcase_list[showcase_id] = newShowcase

        table.insert(change_ids, showcase_id)
    end

    return true
end

-- 获取目标展柜
function AntiqueShowcase.GetShowcase(showcase_id)
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return nil
    end

    return showcases.antique_showcase_list[showcase_id]
end

-- 获取所有展柜
function AntiqueShowcase.GetShowcaseS()
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return { errcode = ErrorCode.ServerInternalError }
    end

    return { errcode = ErrorCode.None, showcase_data = showcases }
end

-- 鉴定古董
function AntiqueShowcase.IdentifyAntique(config_id, uniqid, bag_pos)
    -- 参数检查
    if not config_id or config_id <= 0 or not bag_pos or bag_pos <= 0 then
        return ErrorCode.ParamInvalid, "无效请求参数"
    end

    local err_code, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, bag_pos)
    if err_code ~= ErrorCode.None or not item_data or not item_data.common_info then
        return err_code ~= ErrorCode.None and err_code or ErrorCode.ItemNotExist, "未拥有古董"
    end

    if item_data.common_info.config_id ~= config_id then
        return ErrorCode.ParamInvalid, "道具信息不匹配"
    end

    local change_logs = {}
    local is_stack_antique = item_data.itype == ItemDefine.EItemSmallType.StackAntique

    -- 非堆叠古董的前置检查
    if not is_stack_antique then
        if not uniqid or uniqid <= 0 or item_data.common_info.uniqid ~= uniqid then
            return ErrorCode.ParamInvalid, "无效请求参数"
        end

        local u_i_cfg = GameCfg.UniqueItem[config_id]
        if not u_i_cfg then
            return ErrorCode.ItemNotExist, "道具不存在"
        end

        if not item_data.special_info or not item_data.special_info.antique_item then
            return ErrorCode.ItemNotExist, "古董信息不存在"
        end

        if item_data.special_info.antique_item.remain_identify_num <= 0 or item_data.special_info.antique_item.is_fake == 1 then
            return ErrorCode.IdentifyInvalid, "古董剩余可鉴定次数不足或是赝品"
        end
    end

    -- 提前计算真实 config_id 和消耗（在转换道具之前检查）
    local real_config_id = config_id
    if is_stack_antique then
        local light_convert_cfg = GameCfg.LightConvert[config_id]
        if not light_convert_cfg or not light_convert_cfg.getid or light_convert_cfg.getid <= 0 then
            return ErrorCode.ItemNotExist, "道具不存在"
        end
        real_config_id = light_convert_cfg.getid
    end

    local a_cfg = GameCfg.AntiqueItem[real_config_id]
    if not a_cfg then
        return ErrorCode.ItemNotExist, "道具不存在"
    end

    -- 获取消耗
    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(a_cfg.identifycost, 1, true, cost_items, cost_coins)

    -- 检测道具是否足够（在转换之前检查，避免转换后无法回滚）
    err_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if err_code ~= ErrorCode.None then
        return err_code, "道具不足"
    end

    err_code = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code ~= ErrorCode.None then
        return err_code, "金币不足"
    end

    -- 消耗已确认足够，现在执行可堆叠古董的转换
    if is_stack_antique then
        local special_err_code, change_log = scripts.Bag.GetSpecialItemFromCommonItem(BagDef.BagType.Cangku, bag_pos, config_id)
        if special_err_code ~= ErrorCode.None then
            return special_err_code, "转换古董失败"
        end

        if change_log then
            for bag_type, logs in pairs(change_log) do
                change_logs[bag_type] = change_logs[bag_type] or {}
                for pos, old_item in pairs(logs) do
                    if table.size(old_item) == 0 then
                        bag_pos = pos
                    else
                        change_logs[bag_type][pos] = old_item
                    end
                end
            end
        end

        err_code, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, bag_pos)
        if err_code ~= ErrorCode.None or not item_data then
            scripts.Bag.RollBackWithChange(change_logs)
            return err_code, "获取转换后的古董失败"
        end
    end

    local old_item_data = table.copy(item_data, true) or item_data

    -- 扣除道具消耗
    if table.size(cost_items) > 0 then
        err_code = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_logs)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_logs)
            return err_code, "道具不足"
        end
    end

    -- 扣除金币消耗
    if table.size(cost_coins) > 0 then
        err_code = scripts.Bag.DealCoins(cost_coins, change_logs)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_logs)
            return err_code, "金币不足"
        end
    end

    -- 消耗一次鉴定次数
    local rsp_remain_identify_num = item_data.special_info.antique_item.remain_identify_num - 1

    local r_s_code, is_succ = scripts.Bag.RandomSucc(a_cfg.trueprobability)
    if r_s_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_logs)
        return r_s_code, "鉴定失败"
    end

    local rsp_is_fake = 0
    local rsp_price = 0
    -- 价格的降平升
    local price_probability = 0

    if is_succ == 0 then
        rsp_is_fake = 1
        -- [需求] 赝品价值不清零: 在原价基础上随机降低 70%~90%
        local fake_code, fake_rate = scripts.Bag.RandomValue(70, 90)
        if fake_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_logs)
            return fake_code, "鉴定失败"
        end
        rsp_price = math.floor(item_data.special_info.antique_item.price.coin_count * (100 - fake_rate) / 100)
    else
        -- 获得随机该古董的降平升的权重池
        local random_pool = {}
        for probability_id, weight in pairs(a_cfg.priceprobability) do
            random_pool[probability_id] = weight
        end

        -- 通过随机一次升降平拿到价格变化率
        local g_r_e_code, random_probability_id = scripts.Bag.RandomWeightedIndex(random_pool)
        if g_r_e_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_logs)
            return g_r_e_code, "鉴定失败"
        end

        price_probability = random_probability_id or 0

        local a_p_t_cfgmap = GameCfg.AntiquePriceTagChangeRate
        if not a_p_t_cfgmap or next(a_p_t_cfgmap) == nil then
            return ErrorCode.ConfigError, "配置错误"
        end

        -- 找到与品质和价格变化率相同的配置
        local tar_config_id = 0
        for cid, cfg in pairs(a_p_t_cfgmap) do
            if cfg.type == item_data.special_info.antique_item.quality and cfg.pricechange == price_probability then
                tar_config_id = cid
                break
            end
        end

        local a_p_t_cfg = GameCfg.AntiquePriceTagChangeRate[tar_config_id]
        if not a_p_t_cfg then
            return ErrorCode.ConfigError, "配置错误"
        end

        -- 获取价格变化率
        local r_v_code, price_rate_val = scripts.Bag.RandomValue(a_p_t_cfg.lowlimit, a_p_t_cfg.upperlimit)
        if r_v_code ~= ErrorCode.None then
            return r_v_code, "鉴定失败"
        end

        local price_rate = price_rate_val * 0.01

        -- 计算价格
        rsp_price = math.floor(item_data.special_info.antique_item.price.coin_count * (1 + price_rate))

        -- 词条权重map
        local tag_weight_map = {}

        -- 收集已有词条ID，防止鉴定出重复词条
        local existing_tag_ids = {}
        local existing_tags = item_data.special_info.antique_item.tags
        if existing_tags then
            for _, tag in ipairs(existing_tags) do
                existing_tag_ids[tag.tag_id] = true
            end
        end

        local tagpool = a_p_t_cfg.pooltype
        if not tagpool or next(tagpool) == nil then
            return ErrorCode.ConfigError, "配置错误"
        end

        local r_w_i_code, tagpool_id = scripts.Bag.RandomWeightedIndex(tagpool)
        if r_w_i_code ~= ErrorCode.None then
            return r_w_i_code, "鉴定失败"
        end

        local a_t_p_cfg = GameCfg.AllTagPool[tagpool_id]
        if not a_t_p_cfg then
            return ErrorCode.ConfigError, "配置错误"
        end

        for tag_id, weight in pairs(a_t_p_cfg.all_tag) do
            -- 去除已有词条及与已有词条互斥的词条
            local is_excluded = existing_tag_ids[tag_id]
            if not is_excluded then
                local tag_cfg = GameCfg.AllTag[tag_id]
                if tag_cfg and tag_cfg.exclusion then
                    for _, ex_tag_id in pairs(tag_cfg.exclusion) do
                        if existing_tag_ids[ex_tag_id] then
                            is_excluded = true
                            break
                        end
                    end
                end
            end

            if not is_excluded then
                tag_weight_map[tag_id] = weight
            end
        end

        if next(tag_weight_map) == nil then
            return ErrorCode.TagDuplicate, "词条已全部获得或互斥，无法鉴定出新词条"
        end

        local r_w_code, tag_id = scripts.Bag.RandomWeightedIndex(tag_weight_map)
        if r_w_code ~= ErrorCode.None then
            return r_w_code, "鉴定失败"
        end

        local a_t_cfg = GameCfg.AllTag[tag_id]
        if not a_t_cfg then
            return ErrorCode.ConfigError, "配置错误"
        end

        local r_v_code_ex, tag_val = scripts.Bag.RandomValue(a_t_cfg.min, a_t_cfg.max)
        if r_v_code_ex ~= ErrorCode.None then
            return r_v_code_ex, "鉴定失败"
        end

        local new_tag = {
            tag_id = tag_id,
            val = tag_val,
        }
        table.insert(item_data.special_info.antique_item.tags, new_tag)
        table.insert(item_data.special_info.antique_item.identify_histroy, price_probability)
    end

    item_data.special_info.antique_item.remain_identify_num = rsp_remain_identify_num
    item_data.special_info.antique_item.is_fake = rsp_is_fake
    item_data.special_info.antique_item.price.coin_count = rsp_price

    if not change_logs[BagDef.BagType.Cangku] then
        change_logs[BagDef.BagType.Cangku] = {}
    end
    scripts.Bag.AddLog(change_logs[BagDef.BagType.Cangku], bag_pos, old_item_data)

    if table.size(change_logs) > 0 then
        scripts.Bag.SaveAndLog(change_logs, ItemDef.ChangeReason.AntiqueIdentify)
    end

    -- 触发鉴定相关任务(攒批触发, 仅一次任务同步)
    local condition_list = {
        { cond_id = MissionDef.EConditionIds.APPRAISE_ANTIQUE_CNT, params = { a_cfg.quality }, change_cnt = 1 },
    }

    -- 成功鉴定：完成所有鉴定次数且非赝品
    if rsp_remain_identify_num <= 0 and rsp_is_fake ~= 1 then
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.APPRAISE_SUCCESS_CNT,
            params = { a_cfg.quality },
            change_cnt = 1,
        })
    end
    scripts.Mission.TriggerConditionList(condition_list, nil, true)

    -- 古董榜(新): 红古董(quality=5)鉴定完成(次数用尽)且为真才上榜, 周榜+总榜取最高(merge=max)
    -- 旧混合古董榜已屏蔽(RankLogic入口过滤), 不再调用 UpdateRank_Antique
    if rsp_price > 0 and rsp_is_fake ~= 1 and rsp_remain_identify_num <= 0 and a_cfg.quality == 5 then
        scripts.Rank.OnAntiqueAppraised(real_config_id, rsp_price)
        pcall(AntiqueShowcase.BroadcastRedAntiqueAppraised, item_data, "self")
    end

    moon.info(string.format("IdentifyAntique - uid=%d, config_id=%d, uniqid=%s, pos=%d, is_succ=%d, is_fake=%d, price=%d, final_price=%d",
    context.uid, config_id, tostring(uniqid), bag_pos, is_succ, rsp_is_fake, price_probability, rsp_price))

    local rsp_config_id = real_config_id
    local rsp_uniqid = item_data.common_info.uniqid
    local rsp_pos = bag_pos

    if is_succ == 1 then
        return ErrorCode.None, "鉴定完成 古董为真品", price_probability, rsp_config_id, rsp_uniqid, rsp_pos
    elseif is_succ ==0 then
        return ErrorCode.None, "鉴定完成 古董为赝品", price_probability, rsp_config_id, rsp_uniqid, rsp_pos
    end
end

-- 神话藏品鉴定成功随机播报模板 Key 池（对应客户端 ST_MainCityZone，支持全语种自动本地化）
local RED_ANTIQUE_SELF_TPLS = {
    "SysBroadcast_RedAntique_Self_1",
    "SysBroadcast_RedAntique_Self_2",
    "SysBroadcast_RedAntique_Self_3",
    "SysBroadcast_RedAntique_Self_4",
    "SysBroadcast_RedAntique_Self_5",
    "SysBroadcast_RedAntique_Self_6",
    "SysBroadcast_RedAntique_Self_7",
    "SysBroadcast_RedAntique_Self_8",
}

local RED_ANTIQUE_GUILD_TPLS = {
    "SysBroadcast_RedAntique_Guild_1",
    "SysBroadcast_RedAntique_Guild_2",
    "SysBroadcast_RedAntique_Guild_3",
    "SysBroadcast_RedAntique_Guild_4",
    "SysBroadcast_RedAntique_Guild_5",
    "SysBroadcast_RedAntique_Guild_6",
    "SysBroadcast_RedAntique_Guild_7",
    "SysBroadcast_RedAntique_Guild_8",
}

local PRICE_CHANGE_EXCELLENT = 3 -- 鉴定价格变动: 1-降 2-平 3-升(优)
local RED_ANTIQUE_EXCELLENT_TAG_COLOR = 7 -- 神话藏品(quality=5)鉴定为优时对应最高词条品质(粉)

-- 校验古董全部鉴定词条是否均为「优」(全部鉴定历史为 3-升 且全部词条品质均为最高档 color=7)
local function is_all_appraisal_excellent(ant, a_cfg)
    local expected_num = tonumber(a_cfg and a_cfg.identifynum) or 0
    if expected_num <= 0 then
        return false
    end
    local history = ant.identify_histroy
    if type(history) ~= "table" or #history ~= expected_num then
        return false
    end
    for i = 1, expected_num do
        if history[i] ~= PRICE_CHANGE_EXCELLENT then
            return false
        end
    end
    local tags = ant.tags
    if type(tags) ~= "table" or #tags ~= expected_num then
        return false
    end
    local all_tag_cfg = GameCfg and GameCfg.AllTag
    if all_tag_cfg then
        for i = 1, expected_num do
            local tag = tags[i]
            local tag_cfg = tag and tag.tag_id and all_tag_cfg[tag.tag_id] or nil
            if not tag_cfg or tag_cfg.color ~= RED_ANTIQUE_EXCELLENT_TAG_COLOR then
                return false
            end
        end
    end
    return true
end

-- 神话藏品鉴定成功全服系统频道播报（仅进聊天系统频道，不弹顶部跑马灯；附带可点击查看的藏品链接）
-- 仅当神话藏品(quality=5)全部鉴定次数用尽、为真品且全部词条均鉴定为「优」时才播报
-- @param item_data table 鉴定完成后的完整 PBItemData
-- @param source_tag string|nil "self"=个人鉴定, "guild_appraise"=宗门鉴宝斋掌眼
function AntiqueShowcase.BroadcastRedAntiqueAppraised(item_data, source_tag)
    if not item_data or not item_data.common_info or not item_data.special_info or not item_data.special_info.antique_item then
        return
    end
    local ant = item_data.special_info.antique_item
    local cfg_id = item_data.common_info.config_id
    local a_cfg = cfg_id and GameCfg.AntiqueItem and GameCfg.AntiqueItem[cfg_id] or nil
    if not a_cfg or a_cfg.quality ~= 5 then
        return
    end
    if (ant.is_fake or 0) == 1 or (ant.remain_identify_num or 0) > 0 then
        return
    end
    local final_price = (ant.price and ant.price.coin_count) or 0
    if final_price <= 0 then
        return
    end
    if not is_all_appraisal_excellent(ant, a_cfg) then
        return
    end

    local user_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or {}
    local display_name = user_attr.nick_name or ("Player" .. tostring(context.uid or 0))
    if (user_attr.guild_id or 0) > 0 and user_attr.guild_badge_char and user_attr.guild_badge_char ~= "" then
        display_name = string.format("[%s] %s", user_attr.guild_badge_char, display_name)
    end
    -- 清洗分隔符 '|' 及富文本尖括号/表情标记，防止昵称或宗印注入 UMG RichText 标签或干扰多语言模板解析
    display_name = display_name:gsub("|", " "):gsub("<", "＜"):gsub(">", "＞"):gsub("{#", "｛#")

    local msg_attach = ChatLogic.EncodeChatItemAttach(item_data)
    -- 通用语言无关模板协议: @SYS_TPL|{ST_MainCityZone_Key}|{arg0}|{arg1}
    -- 随机抽取多种风格播报词条，由客户端按当前语种自动本地化渲染（保留 <Item id="0"></> 浮窗链接）
    local pool = (source_tag == "guild_appraise") and RED_ANTIQUE_GUILD_TPLS or RED_ANTIQUE_SELF_TPLS
    local tpl_key = pool[math.random(1, #pool)]
    local msg_content = string.format("@SYS_TPL|%s|%s|%d", tpl_key, display_name, final_price)

    ChatLogic.SendMsgToSystemChannel(msg_content, msg_attach, {
        title = ChatLogic.ESystemNoticeMode.CHAT_ONLY,
    })
    moon.info(string.format("[RedAntiqueBroadcast] uid=%s cfg_id=%s price=%d source=%s tpl=%s has_attach=%s",
        tostring(context.uid), tostring(cfg_id), final_price, tostring(source_tag), tostring(tpl_key), tostring(msg_attach ~= nil)))
end

-- 展示古董
-- @param preset_idx 预设页索引（1-5），nil或0表示使用当前激活的展示柜
function AntiqueShowcase.AntiqueShow(config_id, uniqid, showcase_id, showcase_idx, operate_type, bag_pos, preset_idx)
    -- 参数验证
    if not showcase_id or not showcase_idx or showcase_id <= 0 or showcase_idx <= 0 then
        return ErrorCode.ParamInvalid, "参数错误"
    end

    -- 获取配置并验证
    local antique_cfg = GameCfg.AntiqueItem[config_id]
    if not antique_cfg then
        return ErrorCode.ItemNotExist, "古董不存在"
    end

    local showcase_cfg = GameCfg.AntiqueSlot[showcase_id]
    if not showcase_cfg then
        return ErrorCode.ShowcaseNotFound, "展示柜不存在"
    end

    -- 获取要操作的展示柜数据
    local tar_showcase
    if preset_idx and preset_idx > 0 then
        -- 操作指定预设页的展示柜
        local showcases = scripts.UserModel.GetAntiqueShowcase()
        if not showcases or not showcases.antique_preset_list then
            return ErrorCode.ServerInternalError, "数据加载失败"
        end
        local preset = showcases.antique_preset_list[preset_idx]
        if not preset then
            return ErrorCode.ParamInvalid, "预设页不存在"
        end
        if not preset.is_unlock then
            return ErrorCode.PresetNotUnlock, "预设页未解锁"
        end
        if not preset.showcase_data then
            preset.showcase_data = {}
        end
        if not preset.showcase_data[showcase_id] then
            -- 初始化该展示柜在该页的数据
            local new_showcase = ItemDef.newAntiqueShowcase()
            new_showcase.showcase_id = showcase_id
            new_showcase.box_num = showcase_cfg.num
            preset.showcase_data[showcase_id] = new_showcase
        end
        tar_showcase = preset.showcase_data[showcase_id]
    else
        -- 操作当前激活的展示柜（兼容旧逻辑）
        tar_showcase = AntiqueShowcase.GetShowcase(showcase_id)
    end

    if not tar_showcase then
        return ErrorCode.ShowcaseNotFound, "展示柜不存在"
    end

    -- 检查展示索引是否越界 因临时改表暂时改为按配置表上数量检查
    --if showcase_idx > showcase_cfg.box_num then
    if showcase_idx > showcase_cfg.num then
        return ErrorCode.ShowcaseIdxOutOfBounds, "展示索引越界"
    end

    -- 检测目标展示下标位置是否已有古董 有则交换 没有则直接展示
    local aimShowAntique = tar_showcase.antique_show_list[showcase_idx]
    local bag_change_log = {}

    if operate_type == 1 then
        -- 展示古董
        if not config_id or not uniqid or config_id <= 0 or uniqid <= 0 or not bag_pos or bag_pos <= 0 then
            return ErrorCode.ParamInvalid, "参数错误"
        end

        -- 检查品质是否符合展示要求
        if antique_cfg.quality ~= showcase_cfg.quality then
            return ErrorCode.QualityNotMatch, "品质不符合展示要求"
        end

        -- 查找用户的古董
        local err_code, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, bag_pos)
        if err_code ~= ErrorCode.None or not item_data then
            return err_code, "古董不存在"
        end

        -- 检查是否为可堆叠古董（未鉴定的古董）
        if item_data.itype == ItemDefine.EItemSmallType.StackAntique then
            return ErrorCode.IdentifyInvalid, "未鉴定的古董不能展示"
        end

        -- 检查唯一古董是否已鉴定（至少鉴定过一次）
        if item_data.special_info and item_data.special_info.antique_item then
            local antique_item = item_data.special_info.antique_item
            -- 未鉴定的古董：剩余鉴定次数等于初始次数（说明从未鉴定过）
            if antique_cfg and antique_item.remain_identify_num == antique_cfg.identifynum then
                return ErrorCode.IdentifyInvalid, "未鉴定的古董不能展示"
            end
            -- 赝品不能展示
            if antique_item.is_fake == 1 then
                return ErrorCode.AntiqueIsFake, "赝品不可展示"
            end
        end

        -- 检查同品质同名古董是否已展示（同一展示柜内不能有相同的古董）
        -- 替换操作同样要查重, 仅排除目标位置自身(它将被换下)
        -- [修复] 原逻辑 is_replace 时整体跳过查重, 可绕出同柜重复(全量数据已发现2例)
        local is_replace = aimShowAntique and aimShowAntique.common_info and aimShowAntique.common_info.uniqid
        for _, show_antique in pairs(tar_showcase.antique_show_list) do
            if show_antique and show_antique.common_info then
                local is_self = is_replace and show_antique.common_info.uniqid == aimShowAntique.common_info.uniqid
                if not is_self and show_antique.common_info.config_id == config_id then
                    return ErrorCode.SameAntiqueInShowcase, "该展柜已有相同古董展示"
                end
            end
        end

        local old_item_data = table.copy(item_data) or item_data

        if aimShowAntique and aimShowAntique.common_info and aimShowAntique.common_info.uniqid then
            local del_unique_items = { [uniqid] = { config_id = config_id, uniqid = uniqid, pos = bag_pos } }
            local takeoff_items = { [aimShowAntique.common_info.uniqid] = aimShowAntique }

            -- 删除背包内古董
            err_code = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_unique_items, bag_change_log)
            if err_code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return err_code, "删除古董失败"
            end

            -- 添加被替换的古董
            err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, {}, takeoff_items, bag_change_log)
            if err_code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return err_code, "添加古董失败"
            end
        else
            -- 删除背包内古董
            local del_unique_items = { [uniqid] = { config_id = config_id, uniqid = uniqid, pos = bag_pos } }
            err_code = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_unique_items, bag_change_log)
            if err_code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return err_code, "删除古董失败"
            end
        end

        -- 展示目标古董
        tar_showcase.antique_show_list[showcase_idx] = old_item_data

        if not bag_change_log[BagDef.BagType.Cangku] then
            bag_change_log[BagDef.BagType.Cangku] = {}
        end
        scripts.Bag.AddLog(bag_change_log[BagDef.BagType.Cangku], bag_pos, item_data)
    elseif operate_type == 0 then
        -- 取消展示古董
        if not aimShowAntique or not aimShowAntique.common_info or aimShowAntique.common_info.uniqid ~= uniqid then
            return ErrorCode.AntiqueNotInShowcase, "古董不在展示框中"
        end

        local takeoff_items = { [aimShowAntique.common_info.uniqid] = aimShowAntique }

        -- 将古董返回背包
        local err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, {}, takeoff_items, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return err_code, "添加古董失败"
        end

        -- 清除展示的古董
        tar_showcase.antique_show_list[showcase_idx] = nil
    else
        return ErrorCode.InvalidOperateType, "操作类型错误"
    end

    -- 保存数据并同步给客户端（含预设列表）
    AntiqueShowcase.SyncAllToClient()

    if table.size(bag_change_log) > 0 then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.AntiqueShow)
    end

    -- 触发展示古董数量
    scripts.Mission.TriggerCondition(MissionDef.EConditionIds.SHOW_ANTIQUE_CNT, { showcase_id },
        table.size(tar_showcase.antique_show_list))

    return ErrorCode.None, "操作成功"
end

function AntiqueShowcase.GetAntiqueShowcaseInfo()
    local antiqueShowcse = scripts.UserModel.GetAntiqueShowcase()
    if not antiqueShowcse then
        return { errcode = ErrorCode.ServerInternalError, error = "服务器内部错误" }
    end

    return { errcode = ErrorCode.None, error = "", antique_showcase_data = antiqueShowcse }
end

function AntiqueShowcase.PBAntiqueShowcaseDataReqCmd(req)
    local antiqueShowcse = scripts.UserModel.GetAntiqueShowcase()
    if not antiqueShowcse then
        return context.S2C(context.net_id, CmdCode["PBAntiqueShowcaseDataRspCmd"], {code = ErrorCode.ServerInternalError, error = "服务器内部错误"}, req.msg_context.stub_id)
    end

    local res = {
        code = ErrorCode.None,
        error = "",
        antique_showcase_data = antiqueShowcse
    }
    return context.S2C(context.net_id, CmdCode["PBAntiqueShowcaseDataRspCmd"], res, req.msg_context.stub_id)
end

function AntiqueShowcase.GetAntiqueInfo(config_id, uniqid, bag_pos)
    local err_code, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, bag_pos)
    if err_code ~= ErrorCode.None or not item_data then
        moon.error(string.format("AntiqueShowcase.GetAntiqueInfo111: uid %d, err_code %d, bag_pos %d not found", context.uid, err_code, bag_pos))
        return nil
    end

    if not item_data.common_info then
        moon.error(string.format("AntiqueShowcase.GetAntiqueInfo222: uid %d, config_id %d, uniqid %d, bag_pos %d no common_info", context.uid, config_id, uniqid, bag_pos))
        return nil
    end

    if item_data.common_info.config_id ~= config_id or item_data.common_info.uniqid ~= uniqid then
        moon.error(string.format("AntiqueShowcase.GetAntiqueInfo333: uid %d, config_id %d, uniqid %d, item_data.config_id %d, item_data.uniqid %d, bag_pos %d not match", context.uid, config_id, uniqid, item_data.common_info.config_id, item_data.common_info.uniqid, bag_pos, bag_pos))
        return nil
    end

    if not item_data.special_info or not item_data.special_info.antique_item then
        moon.error(string.format("AntiqueShowcase.GetAntiqueInfo444: uid %d, config_id %d, uniqid %d, bag_pos %d no antique_item", context.uid, config_id, uniqid, bag_pos))
        return nil
    end

    local antique_item = item_data.special_info.antique_item
    moon.info(string.format("GetAntiqueInfo - uid=%d, config_id=%d, uniqid=%d, bag_pos=%d, is_fake=%d, price=%d",
        context.uid, config_id, uniqid, bag_pos, antique_item.is_fake,
        antique_item.price.coin_count))

    return antique_item
end

-- 预设常量
local MAX_PRESET_COUNT = 5           -- 最多5套预设（preset_idx = 1-5）
local DEFAULT_UNLOCKED_PRESETS = 1   -- 默认免费解锁第1套预设

-- 初始化预设数据
-- @return true 需要保存, false 不需要保存
function AntiqueShowcase.InitPresets()
    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        moon.error(string.format("[AntiqueShowcase] InitPresets failed: showcases is nil, uid=%d", context.uid))
        return false
    end

    local need_save = false

    -- 初始化预设列表
    showcases.antique_preset_list = showcases.antique_preset_list or {}
    showcases.current_preset_idx = showcases.current_preset_idx or 0

    moon.info(string.format("[AntiqueShowcase] InitPresets: uid=%d, initializing presets...", context.uid))

    -- 补充缺失的预设
    for i = 1, MAX_PRESET_COUNT do
        if not showcases.antique_preset_list[i] then
            local preset = ItemDef.newAntiquePreset(i)
            preset.is_unlock = (i <= DEFAULT_UNLOCKED_PRESETS)
            preset.showcase_data = {}
            showcases.antique_preset_list[i] = preset
            need_save = true
            moon.info(string.format("[AntiqueShowcase] InitPresets: created preset_idx=%d, is_unlock=%s",
                i, tostring(preset.is_unlock)))
        end
    end

    -- 迁移现有展示柜数据到第一页（兼容老数据）
    -- 如果第一页未解锁，先解锁
    if not showcases.antique_preset_list[1].is_unlock then
        showcases.antique_preset_list[1].is_unlock = true
        need_save = true
        moon.info(string.format("[AntiqueShowcase] InitPresets: unlocked first preset for migration, uid=%d", context.uid))
    end

    -- 如果第一页的showcase_data为空，且当前有展示柜数据，则迁移
    local first_preset = showcases.antique_preset_list[1]
    if table.size(first_preset.showcase_data) == 0 and table.size(showcases.antique_showcase_list) > 0 then
        local copied_data = table.copy(showcases.antique_showcase_list, true)
        if copied_data then
            first_preset.showcase_data = copied_data
        else
            first_preset.showcase_data = {}
            for k, v in pairs(showcases.antique_showcase_list) do
                first_preset.showcase_data[k] = v
            end
        end
        showcases.current_preset_idx = 1
        need_save = true
        moon.info(string.format("[AntiqueShowcase] InitPresets: migrated showcase data to first preset, uid=%d, showcase_count=%d",
            context.uid, table.size(showcases.antique_showcase_list)))
    end

    -- 如果current_preset_idx为0，设置为1（默认使用第一页）
    if showcases.current_preset_idx == 0 then
        showcases.current_preset_idx = 1
        need_save = true
        moon.info(string.format("[AntiqueShowcase] InitPresets: set current_preset_idx to 1, uid=%d", context.uid))
    end

    moon.info(string.format("[AntiqueShowcase] InitPresets: uid=%d, presets initialized, current_preset_idx=%d, need_save=%s",
        context.uid, showcases.current_preset_idx, tostring(need_save)))

    return need_save
end

-- 获取解锁预设的消耗
function AntiqueShowcase.GetPresetUnlockCost(preset_idx)
    -- 从配置表读取消耗
    -- 返回格式: { [coin_id] = { coin_count = xxx } }（负值表示扣除）
    local unlock_cost = {}
    local preset_cfg = GameCfg.AntiquePreset[preset_idx]
    if preset_cfg and preset_cfg.preset_cost then
        for coin_id, coin_count in pairs(preset_cfg.preset_cost) do
            unlock_cost[coin_id] = { coin_count = -coin_count }
        end
    end
    return unlock_cost
end

-- 解锁预设页
function AntiqueShowcase.UnlockPreset(preset_idx)
    if preset_idx < 1 or preset_idx > MAX_PRESET_COUNT then
        return ErrorCode.ParamInvalid, "预设索引无效"
    end

    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return ErrorCode.ServerInternalError, "数据加载失败"
    end

    -- 确保预设数据已初始化
    AntiqueShowcase.InitPresets()

    local preset = showcases.antique_preset_list[preset_idx]
    if not preset then
        return ErrorCode.ServerInternalError, "预设数据不存在"
    end

    if preset.is_unlock then
        return ErrorCode.PresetAlreadyUnlock, "预设已解锁"
    end

    -- 检查前置预设是否已解锁
    for i = 1, preset_idx - 1 do
        if not showcases.antique_preset_list[i].is_unlock then
            return ErrorCode.PresetPrevNotUnlock, "前置预设未解锁"
        end
    end

    -- 获取解锁消耗
    local cost_coins = AntiqueShowcase.GetPresetUnlockCost(preset_idx)

    -- 扣除货币
    local change_logs = {}
    local err_code = scripts.Bag.CheckCoinsEnough(cost_coins)
    if err_code ~= ErrorCode.None then
        return err_code, "货币不足"
    end

    err_code = scripts.Bag.DealCoins(cost_coins, change_logs)
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(change_logs)
        return err_code, "扣除货币失败"
    end

    -- 解锁预设
    preset.is_unlock = true

    -- 保存数据
    AntiqueShowcase.SaveShowcasesNow()
    scripts.Bag.SaveAndLog(change_logs, ItemDef.ChangeReason.UnlockAntiquePreset)

    moon.info(string.format("UnlockPreset - uid=%d, preset_idx=%d success", context.uid, preset_idx))

    return ErrorCode.None, "解锁成功"
end

-- 使用预设，切换当前使用的预设页
function AntiqueShowcase.UsePreset(preset_idx)
    if preset_idx < 1 or preset_idx > MAX_PRESET_COUNT then
        return ErrorCode.ParamInvalid, "预设索引无效"
    end

    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return ErrorCode.ServerInternalError, "数据加载失败"
    end

    -- 确保预设数据已初始化
    AntiqueShowcase.InitPresets()

    local preset = showcases.antique_preset_list[preset_idx]
    if not preset then
        return ErrorCode.ServerInternalError, "预设数据不存在"
    end

    if not preset.is_unlock then
        return ErrorCode.PresetNotUnlock, "预设未解锁"
    end

    -- 已经是当前使用的预设页，无需切换
    if showcases.current_preset_idx == preset_idx then
        return ErrorCode.None, "已是当前预设页"
    end

    -- 更新当前使用的预设索引
    showcases.current_preset_idx = preset_idx

    -- 保存数据
    AntiqueShowcase.SaveShowcasesNow()

    moon.info(string.format("UsePreset - uid=%d, preset_idx=%d success", context.uid, preset_idx))

    return ErrorCode.None, "切换成功"
end

-- 一键卸载预设页所有古董到背包
function AntiqueShowcase.RemoveAllAntiquesFromPreset(preset_idx)
    if preset_idx < 1 or preset_idx > MAX_PRESET_COUNT then
        return ErrorCode.ParamInvalid, "预设索引无效"
    end

    local showcases = scripts.UserModel.GetAntiqueShowcase()
    if not showcases then
        return ErrorCode.ServerInternalError, "数据加载失败"
    end

    -- 确保预设数据已初始化
    AntiqueShowcase.InitPresets()

    local preset = showcases.antique_preset_list[preset_idx]
    if not preset then
        return ErrorCode.ServerInternalError, "预设数据不存在"
    end

    if not preset.is_unlock then
        return ErrorCode.PresetNotUnlock, "预设页未解锁"
    end

    if not preset.showcase_data or table.size(preset.showcase_data) == 0 then
        return ErrorCode.PresetEmpty, "预设页为空"
    end

    local bag_change_log = {}
    local total_count = 0

    -- 遍历预设页的所有展示柜，将古董放回背包
    for showcase_id, showcase_data in pairs(preset.showcase_data) do
        if showcase_data.antique_show_list then
            local add_unstack_items = {}
            for showcase_idx, antique_data in pairs(showcase_data.antique_show_list) do
                if antique_data and antique_data.common_info then
                    -- 检查背包中是否已有该 uniqid，避免重复
                    local err_code, pos, existing_item = scripts.Bag.GetUniqItemData(BagDef.BagType.Cangku, antique_data.common_info.uniqid)
                    if err_code ~= ErrorCode.None or not existing_item then
                        -- 背包中没有，才添加
                        table.insert(add_unstack_items, antique_data)
                    end
                    total_count = total_count + 1
                end
            end

            -- 将古董放回背包
            if #add_unstack_items > 0 then
                local err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, {}, add_unstack_items, bag_change_log)
                if err_code ~= ErrorCode.None then
                    scripts.Bag.RollBackWithChange(bag_change_log)
                    return err_code, "背包空间不足"
                end
            end

            -- 清空展示柜的展示列表
            showcase_data.antique_show_list = {}
        end
    end

    -- 保存数据
    if table.size(bag_change_log) > 0 then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.AntiqueShow)
    end
    -- 同步完整数据（含预设列表）并保存
    AntiqueShowcase.SyncAllToClient()

    moon.info(string.format("RemoveAllAntiquesFromPreset - uid=%d, preset_idx=%d, total_count=%d", context.uid, preset_idx, total_count))

    return ErrorCode.None, "卸载成功", total_count
end

return AntiqueShowcase
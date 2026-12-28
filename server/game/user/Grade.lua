local moon = require "moon"
local datetime = require("moon.datetime")
local common = require "common"
local clusterd = require("cluster")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local GradeDef = require("common.def.GradeDef")
local MissionDef = require("common.def.MissionDef")
local ItemDefine = require("common.logic.ItemDefine")
local BagDef = require("common.def.BagDef")
local ItemDef = require("common.def.ItemDef")
local ProtoEnum = require("tools.ProtoEnum")
local Rank = require("game.user.Rank")
local PvpveLogic = require("common.logic.PvpveLogic")

---@type user_context
local context = ...
local scripts = context.scripts

---@class Grade
local Grade = {}

function Grade.Init()
    PvpveLogic.LoadFromGameCfg(GameCfg)
    --加载段位数据
    local Grade_player_data = Grade.LoadGradeInfo()
    if Grade_player_data then
        scripts.UserModel.SetGrades(Grade_player_data)
    end

    local Grades = scripts.UserModel.GetGrades()
    if not Grades then
        Grades = GradeDef.newGradePlayerData()
        Grades.cur_season_id = 1
        local grade_info = GradeDef.newGradeInfo()
        grade_info.season_id = Grades.cur_season_id
        Grades.grade_infos[Grades.cur_season_id] = grade_info
        scripts.UserModel.SetGrades(Grades)
    end
end

function Grade.Start()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades then
        return
    end

    -- Grade.SaveGradesNow()
    scripts.UserModel.AddDirtyModule("Grade")
end

function Grade.SaveGradesNow()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades then
        return false
    end

    local success = Database.savegradeinfo(context.addr_db_user, context.uid, Grades)
    scripts.UserModel.RemoveDirtyModule("Grade")
    return success
end

function Grade.TimingSave()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades then
        return false
    end

    local success = Database.savegradeinfo(context.addr_db_user, context.uid, Grades)
    return success
end

function Grade.LoadGradeInfo()
    local trade_info, db_err = Database.loadgradeinfo(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return trade_info
end

---@return PBGradeShowInfo
function Grade.GetGradeShowInfo(grade_info)
    local grade_show_info = GradeDef.newGradeShowInfo()
    grade_show_info.season_id = grade_info.season_id
    grade_show_info.grade_show_data.grade_id = grade_info.grade_data.grade_id
    grade_show_info.grade_show_data.now_grade_score = grade_info.grade_data.now_grade_score
    grade_show_info.grade_show_data.highest_grade_score = grade_info.grade_data.highest_grade_score

    return grade_show_info
end

function Grade.GetGradeShowInfos()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return nil
    end

    local grade_show_infos = {}
    for season_id, grade_info in pairs(Grades.grade_infos) do
        local grade_show_info = Grade.GetGradeShowInfo(grade_info)
        if grade_show_info then
            grade_show_infos[season_id] = grade_show_info
        end
    end

    return grade_show_infos
end

function Grade.ChangeScore(change_score)
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return
    end

    local rank_level_cfgs = GameCfg.RankLevel
    if not rank_level_cfgs or table.size(rank_level_cfgs) == 0 then
        return
    end

    local grade_info = Grades.grade_infos[Grades.cur_season_id]
    if not grade_info then
        grade_info = GradeDef.newGradeInfo()
        grade_info.season_id = Grades.cur_season_id
        Grades.grade_infos[Grades.cur_season_id] = grade_info
    end

    if not grade_info.grade_data then
        grade_info.grade_data = GradeDef.newGradeData()
    end

    if change_score < 0 then
        local old_score = grade_info.grade_data.now_grade_score
        local new_score = old_score + change_score
        if new_score < 0 then
            new_score = 0
        end

        for id, rank_level_cfg in pairs(rank_level_cfgs) do
            if rank_level_cfg.exp > old_score then
                break
            end
            if rank_level_cfg.exp > new_score
                and rank_level_cfg.exp <= old_score then
                if rank_level_cfg.lock == 1 then
                    new_score = rank_level_cfg.exp
                end
            end
        end
        grade_info.grade_data.now_grade_score = new_score
    elseif change_score > 0 then
        grade_info.grade_data.now_grade_score = grade_info.grade_data.now_grade_score + change_score
    end

    local is_new_highest = false
    if grade_info.grade_data.highest_grade_score < grade_info.grade_data.now_grade_score then
        grade_info.grade_data.highest_grade_score = grade_info.grade_data.now_grade_score
        is_new_highest = true
    end

    -- 触发"账户历史最高段位积分"任务(覆盖型, 传账户历史最高分)
    if is_new_highest and scripts.Mission then
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.HISTORY_MAX_GRADE_SCORE, {},
            Grade.GetHistoryMaxScore())
    end

    -- 段位榜更新已删除(旧14榜下线)

    Grades.grade_infos[Grades.cur_season_id] = grade_info
    -- Grade.SaveGradesNow()
    scripts.UserModel.AddDirtyModule("Grade")

    -- 同步到玩家属性上
    local grade_show_info = Grade.GetGradeShowInfo(grade_info)
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.grade_show_info] = grade_show_info
    scripts.User.SetUserAttr(update_user_attr, true)
end

function Grade.GMChangeScore(change_score)
    moon.warn("GMChangeScore", context.uid, change_score)
    Grade.ChangeScore(change_score)

    return true
end

function Grade.SeasonChange(new_season_id)
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return
    end

    if Grades.cur_season_id == new_season_id then
        return
    end

    Grades.cur_season_id = new_season_id
    local grade_info = GradeDef.newGradeInfo()
    grade_info.season_id = Grades.cur_season_id
    Grades.grade_infos[Grades.cur_season_id] = grade_info
    Grade.SaveGradesNow()
end

function Grade.GetCurSeasonScore()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return 0
    end

    local grade_info = Grades.grade_infos[Grades.cur_season_id]
    if not grade_info then
        return 0
    end

    local grade_data = grade_info.grade_data
    if not grade_data then
        return 0
    end

    return grade_data.now_grade_score
end

-- ==================== PVPVE 与 PVE 共用统一段位分数、展示与 S1 奖励体系 ====================

function Grade.GetCurPvpveScore()
    return Grade.GetCurSeasonScore()
end

function Grade.GetPvpveMatchesPlayed()
    local Seasons = scripts.UserModel and scripts.UserModel.GetSeasons and scripts.UserModel.GetSeasons()
    if not Seasons or not Seasons.season_infos then return 0 end
    local sdata = Seasons.season_infos[Seasons.cur_season_id]
    if not sdata or not sdata.battle_num then return 0 end
    local n1 = sdata.battle_num[5001001] or 0
    local n2 = sdata.battle_num[5001002] or 0
    return n1 + n2
end

function Grade.ChangePvpveScore(settle_info)
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return 0, 0
    end
    local grade_info = Grades.grade_infos[Grades.cur_season_id]
    if not grade_info then
        grade_info = GradeDef.newGradeInfo()
        grade_info.season_id = Grades.cur_season_id
        Grades.grade_infos[Grades.cur_season_id] = grade_info
    end
    if not grade_info.grade_data then
        grade_info.grade_data = GradeDef.newGradeData()
    end
    local old_score = grade_info.grade_data.now_grade_score or 0
    local delta, new_score = PvpveLogic.ComputeGradeDelta(old_score, settle_info or {}, GameCfg.RankLevel)
    grade_info.grade_data.now_grade_score = new_score
    local is_new_highest = false
    if (grade_info.grade_data.highest_grade_score or 0) < new_score then
        grade_info.grade_data.highest_grade_score = new_score
        is_new_highest = true
    end
    Grades.grade_infos[Grades.cur_season_id] = grade_info

    if is_new_highest and scripts.Mission then
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.HISTORY_MAX_GRADE_SCORE, {},
            Grade.GetHistoryMaxScore())
    end

    scripts.UserModel.AddDirtyModule("Grade")

    -- 同步到玩家主段位属性（PVE / PVPVE 共用同一段位显示）
    local grade_show_info = Grade.GetGradeShowInfo(grade_info)
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.grade_show_info] = grade_show_info
    scripts.User.SetUserAttr(update_user_attr, true)

    return delta, new_score
end

-- 账户历史最高段位积分: 取所有赛季单赛季最高分的最大值(跨赛季永久保留)
function Grade.GetHistoryMaxScore()
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return 0
    end

    local max_score = 0
    for _, grade_info in pairs(Grades.grade_infos) do
        if grade_info and grade_info.grade_data
            and grade_info.grade_data.highest_grade_score
            and grade_info.grade_data.highest_grade_score > max_score then
            max_score = grade_info.grade_data.highest_grade_score
        end
    end

    return max_score
end

function Grade.PBGetGradeDataReqCmd(req)
    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return context.S2C(context.net_id, CmdCode["PBGetGradeDataRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        now_sys_ts = moon.time(),
        grade_player_data = Grades,
    }
    return context.S2C(context.net_id, CmdCode["PBGetGradeDataRspCmd"], rsp, req.msg_context.stub_id)
end

function Grade.PBGetGradeRewardReqCmd(req)
    -- 参数验证
    if not req.msg.level_ids
        or table.size(req.msg.level_ids) == 0 then
        return context.S2C(context.net_id, CmdCode.PBGetGradeRewardRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local Grades = scripts.UserModel.GetGrades()
    if not Grades or not Grades.grade_infos then
        return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    -- PVE 与 PVPVE 共用统一主段位（Grades.grade_infos）与 S1 四层赛季奖励体系
    local grade_info = Grades.grade_infos[Grades.cur_season_id]
    if not grade_info then
        return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
            { code = ErrorCode.GradeNoData, error = "段位数据不存在", uid = context.uid }, req.msg_context.stub_id)
    end

    local grade_data = grade_info.grade_data
    if not grade_data then
        return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
            { code = ErrorCode.GradeUnlock, error = "段位未解锁", uid = context.uid }, req.msg_context.stub_id)
    end

    -- local grade_cfg = GameCfg.RankConfig[req.msg.grade_id]
    -- if not grade_cfg or not grade_cfg.exp_type or not grade_cfg.reward_type then
    --     return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
    --         { code = ErrorCode.ConfigError, error = "段位配置不存在", uid = context.uid }, req.msg_context.stub_id)
    -- end

-- PVPVE 赛季段位四层奖励池映射（season_id * 1000 + slot，未配新赛季自动回退 S1 池 1000 + slot）
local function resolve_pvpve_reward_pool_id(season_id, grade_level_cfg)
    local rk = math.tointeger(grade_level_cfg.rank) or 1
    local pin = math.tointeger(grade_level_cfg.pin) or 1
    local st = math.tointeger(grade_level_cfg.star) or 0
    local lock = math.tointeger(grade_level_cfg.lock) or 0
    local slot
    if lock == 1 or rk >= 6 then
        if rk < 1 then rk = 1 end
        if rk > 6 then rk = 6 end
        slot = 20 + rk -- L4 大阶晋级大奖 21..26
    elseif st == 0 then
        if rk < 1 then rk = 1 end
        if rk > 5 then rk = 5 end
        if pin == 6 or pin == 3 then
            slot = 15 + rk -- L3 逢三盲盒节点 16..20
        else
            slot = 10 + rk -- L2 普通升品 11..15
        end
    else
        if rk < 1 then rk = 1 end
        if rk > 5 then rk = 5 end
        slot = rk -- L1 升星微补给 1..5
    end
    local sid = math.max(1, math.tointeger(season_id) or 1)
    local candidate = sid * 1000 + slot
    if GameCfg.RankRewardPool[candidate] then
        return candidate
    end
    return 1000 + slot
end

    local add_items = {}
    local seen_level_ids = {}
    local target_level_ids = {}
    local is_claim_all = false
    for _, lid in pairs(req.msg.level_ids) do
        if lid == 0 or lid == -1 then
            is_claim_all = true
            break
        end
    end
    if is_claim_all then
        for lid, cfg in pairs(GameCfg.RankLevel) do
            if type(lid) == "number" and cfg and cfg.exp and grade_data.highest_grade_score >= cfg.exp
                and not grade_data.already_get_reward_ids[lid] then
                table.insert(target_level_ids, lid)
            end
        end
        table.sort(target_level_ids)
        if #target_level_ids == 0 then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.GradeRewardAlreadyGet, error = "暂无可领取的段位奖励", uid = context.uid, grade_data = grade_data },
                req.msg_context.stub_id)
        end
    else
        target_level_ids = req.msg.level_ids
    end

    for _, level_id in pairs(target_level_ids) do
        if seen_level_ids[level_id] or grade_data.already_get_reward_ids[level_id] then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.GradeRewardAlreadyGet, error = "段位奖励已领取", uid = context.uid, grade_data = grade_data },
                req.msg_context.stub_id)
        end
        seen_level_ids[level_id] = true
        -- if level_id > grade_cfg.maxlv then
        --     return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
        --         { code = ErrorCode.ParamInvalid, error = "段位等级超出范围", uid = context.uid }, req.msg_context.stub_id)
        -- end

        local grade_level_cfg = GameCfg.RankLevel[level_id]
        if not grade_level_cfg then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.ConfigError, error = "段位等级配置不存在", uid = context.uid }, req.msg_context.stub_id)
        end
        if grade_data.highest_grade_score < grade_level_cfg.exp then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.GradeScoreNotEnough, error = "段位未到等级", uid = context.uid, grade_data = grade_data },
                req.msg_context.stub_id)
        end

        local reward_pool_id = resolve_pvpve_reward_pool_id(Grades.cur_season_id, grade_level_cfg)
        local grade_reward_cfg = GameCfg.RankRewardPool[reward_pool_id] or GameCfg.RankRewardPool[grade_level_cfg.reward]
        if not grade_reward_cfg then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.ConfigError, error = "段位奖励配置不存在", uid = context.uid }, req.msg_context.stub_id)
        end
        for item_id, item_cnt in pairs(grade_reward_cfg.reward) do
            if not add_items[item_id] then
                add_items[item_id] = {
                    id = item_id,
                    count = 0,
                    pos = 0,
                }
            end
            add_items[item_id].count = add_items[item_id].count + item_cnt
        end
    end

    local stack_items, unstack_items, deal_coins = {}, {}, {}
    if table.size(add_items) > 0 then
        local ok = ItemDefine.GetItemDataFromIdCount(add_items, {}, stack_items, unstack_items, deal_coins)
        if not ok then
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = ErrorCode.ConfigError, error = "段位奖励配置不存在", uid = context.uid }, req.msg_context.stub_id)
        end
    end
    local bag_check_items = {}
    for item_id, item_info in pairs(add_items) do
        if ItemDefine.GetItemPosType(item_id) ~= ItemDefine.EItemBigType.Coin then
            bag_check_items[item_id] = item_info
        end
    end
    local bag_err_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, bag_check_items, table.size(unstack_items))
    if bag_err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
            { code = bag_err_code, error = "背包空间不足", uid = context.uid }, req.msg_context.stub_id)
    end
    -- 添加道具
    local bag_change_log = {}
    if table.size(stack_items) + table.size(unstack_items) > 0 then
        bag_err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
        if bag_err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = bag_err_code, error = "背包空间不足", uid = context.uid }, req.msg_context.stub_id)
        end
    end
    if table.size(deal_coins) > 0 then
        bag_err_code = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if bag_err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
                { code = bag_err_code, error = "添加货币失败", uid = context.uid }, req.msg_context.stub_id)
        end
    end

    -- 标记已领取
    for _, level_id in pairs(target_level_ids) do
        grade_data.already_get_reward_ids[level_id] = 1
    end
    -- 保存数据
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GradeReward)
    Grade.SaveGradesNow()

    return context.S2C(context.net_id, CmdCode["PBGetGradeRewardRspCmd"],
        { code = ErrorCode.None, error = "", uid = context.uid, grade_data = grade_data }, req.msg_context.stub_id)
end

return Grade
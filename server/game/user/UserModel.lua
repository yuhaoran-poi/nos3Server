local moon = require("moon")
local common = require("common")
local Database = common.Database

----DB Model 标准定义格式

---@type user_context
local context = ...
local scripts = context.scripts

---定时存储标记
local dirty = false


local DBData

---@class UserModel
local UserModel = {
    dirty_module = {},
}

function UserModel.Create(data)
    if DBData then
        return DBData
    end

    DBData = data
    return data
end

---是否存在待存档数据: 属性脏(dirty)或任一业务模块脏(dirty_module)。
---定时存档必须同时检查两套标记——此前只查dirty, 纯模块修改(读邮件/任务等
---84处AddDirtyModule调用)在属性不变期间永远不会定时落库, 只能靠退出时全量保存,
---服务器崩溃时丢失窗口=整个会话时长
local function HasDirtyData()
    return dirty or next(UserModel.dirty_module) ~= nil
end

function UserModel.SaveRun()
    ---定义自动存储
    moon.async(function()
        while true do
            moon.sleep(10000)
            if HasDirtyData() then
                local ok, err = xpcall(UserModel.Save, debug.traceback, true)
                if not ok then
                    moon.error(err)
                end
            end
        end
    end)
end

---需要立刻保存重要数据时,使用这个函数,参数使用默认值即可
---@param checkDirty? boolean
function UserModel.Save(checkDirty)
    if checkDirty and not HasDirtyData() then
        return
    end

    --Database.saveuserdata(context.addr_db_user, DBData.user_data.user_id, DBData.user_data)
    if dirty then
        -- 先清标记再存档: saveuser_attr是moon.call, 等待DB返回(yield)期间本服务其他协程
        -- 可能修改属性并重新置dirty; 若存完再清, 会把等待期间置的新标记覆盖掉——
        -- 该次修改既不在本次快照(编码于yield前)又丢失重存标记
        dirty = false
        Database.saveuser_attr(context.addr_db_user, DBData.user_attr.uid, DBData.user_attr)
    end
    if next(UserModel.dirty_module) then
        -- 先换新表再存档(快照语义): 当前各模块TimingSave均为moon.send无yield, 但若未来
        -- 某模块改用moon.call, yield期间AddDirtyModule写入的标记会被循环后的整表替换吞掉
        local dirty_modules = UserModel.dirty_module
        UserModel.dirty_module = {}
        for module_name, extra_params in pairs(dirty_modules) do
            if module_name == "Bag" then
                scripts.Bag.TimingSave(extra_params)
            else
                scripts[module_name].TimingSave()
            end
        end
    end
end

function UserModel.AddDirtyModule(module_name, extra_params)
    if module_name == "Bag" then
        if not UserModel.dirty_module.Bag then
            UserModel.dirty_module.Bag = extra_params
        else
            for bagtype, _ in pairs(extra_params) do
                if not UserModel.dirty_module.Bag[bagtype] then
                    UserModel.dirty_module.Bag[bagtype] = 1
                end
            end
        end
    else
        UserModel.dirty_module[module_name] = true
    end
end

function UserModel.RemoveDirtyModule(module_name, extra_params)
    if module_name == "Bag" then
        if not UserModel.dirty_module.Bag then
            return
        end

        for bagtype, _ in pairs(extra_params) do
            if UserModel.dirty_module.Bag[bagtype] then
                UserModel.dirty_module.Bag[bagtype] = nil
            end
        end
        if table.size(UserModel.dirty_module.Bag) == 0 then
            UserModel.dirty_module.Bag = nil
        end
    else
        UserModel.dirty_module[module_name] = nil
    end
end

---只读,使用这个函数
function UserModel.Get()
    return DBData
end
-- function UserModel.GetUserData()
--     return DBData.user_data
-- end

-- function UserModel.MutGetUserData()
--     dirty = true
--     return DBData.user_data
-- end

---需要修改数据时,使用这个函数
---已逐渐废弃,建议使用UserModel.MutGetUserAttr()
function UserModel.MutGet()
    dirty = true
    return DBData
end

-- ---@return PBUserSimpleInfo ? nil
-- function UserModel.GetSimple()
--     if DBData and DBData.simple then
--         return DBData.simple
--     end
--     return nil
-- end

-- function UserModel.SetSimple(simple_data)
--     DBData.simple = simple_data
-- end

---@return PBUserAttr
function UserModel.GetUserAttr()
    return DBData.user_attr
end

---@return PBUserAttr
function UserModel.MutGetUserAttr()
    dirty = true
    return DBData.user_attr
end

---@return PBBags ? nil
function UserModel.GetBagData()
    if DBData and DBData.bagdata then
        return DBData.bagdata
    end
    return nil
end

function UserModel.SetBagData(baginfos)
    if not DBData then
        return
    end

    if not DBData.bagdata then
        DBData.bagdata = baginfos
    else
        for bagtype, baginfo in pairs(baginfos) do
            DBData.bagdata[bagtype] = baginfo
        end
    end
end

---@return PBUserRoleDatas ? nil
function UserModel.GetRoles()
    if DBData and DBData.roles then
        return DBData.roles
    end
    return nil
end

function UserModel.SetRoles(roleinfos)
    DBData.roles = roleinfos
end

---@return PBUserGhostDatas ? nil
function UserModel.GetGhosts()
    if DBData and DBData.ghosts then
        return DBData.ghosts
    end
    return nil
end

function UserModel.SetGhosts(ghostinfos)
    DBData.ghosts = ghostinfos
end

---@return PBUserImage ? nil
function UserModel.GetItemImages()
    if DBData and DBData.itemimages then
        return DBData.itemimages
    end
    return nil
end

function UserModel.SetItemImages(itemImageinfos)
    DBData.itemimages = itemImageinfos
end

---@return PBUserCoins ? nil
function UserModel.GetCoinsData()
    if DBData and DBData.coinsdata then
        return DBData.coinsdata
    end
    return nil
end

function UserModel.SetCoinsData(coininfos)
    if not DBData then
        return
    end

    if not DBData.coinsdata then
        DBData.coinsdata = coininfos
    else
        for coin_id, coin_info in pairs(coininfos) do
            DBData.coinsdata[coin_id] = coin_info
        end
    end
end

---@return PBUserFriendDatas ? nil
function UserModel.GetFriends()
    if DBData and DBData.friends then
        return DBData.friends
    end
    return nil
end

function UserModel.SetFriends(friendinfos)
    DBData.friends = friendinfos
end

---@return PBUserMailBox ? nil
function UserModel.GetMails()
    if DBData and DBData.mails then
        return DBData.mails
    end
    return nil
end

function UserModel.SetMails(mailinfos)
    DBData.mails = mailinfos
end

---@return PBSelfTradeData ? nil
function UserModel.GetTradeData()
    if DBData and DBData.trade_data then
        return DBData.trade_data
    end
    return nil
end

function UserModel.SetTradeData(trade_data)
    DBData.trade_data = trade_data
end

---@return PBSelfAuctionData ? nil
function UserModel.GetAuctionData()
    if DBData and DBData.auction_data then
        return DBData.auction_data
    end
    return nil
end

function UserModel.SetAuctionData(auction_data)
    DBData.auction_data = auction_data
end

---@return PBShopPlayerData ? nil
function UserModel.GetShopData()
    if DBData and DBData.shops then
        return DBData.shops
    end
    return nil
end

function UserModel.SetShopData(shopinfos)
    DBData.shops = shopinfos
end

---@return PBUserGods ? nil
function UserModel.GetGods()
    if DBData and DBData.gods then
        return DBData.gods
    end
    return nil
end

function UserModel.SetGods(godsinfo)
    DBData.gods = godsinfo
end

---@return PBAntiqueShowcaseDataS ? nil
function UserModel.GetAntiqueShowcase()
    if DBData and DBData.antique_showcase then
        return DBData.antique_showcase
    end
    return nil
end

function UserModel.SetAntiqueShowcase(antique_showcase)
    DBData.antique_showcase = antique_showcase
    -- if not DBData then
    --     return
    -- end

    -- if not DBData.antique_showcase then
    --     -- 第一次直接赋值整张表
    --     DBData.antique_showcase = antique_showcase
    -- else
    --     -- 如果要按 showcase_id 更新/合并
    --     for _, showcase in pairs(antique_showcase) do
    --         local sid = showcase.showcase_id
    --         DBData.antique_showcase[sid] = showcase
    --     end
    -- end
end

---@return PBGradePlayerData ? nil
function UserModel.GetGrades()
    if DBData and DBData.grades then
        return DBData.grades
    end
    return nil
end

function UserModel.SetGrades(grades)
    DBData.grades = grades
end

---@return PBBillData ? nil
function UserModel.GetBills()
    if DBData and DBData.bills then
        return DBData.bills
    end
    return nil
end

function UserModel.SetBills(bills)
    DBData.bills = bills
end

---@return PBTreasurePlayerData ? nil
function UserModel.GetTreasureData()
    if DBData and DBData.treasure then
        return DBData.treasure
    end
    return nil
end

function UserModel.SetTreasureData(treasure_data)
    DBData.treasure = treasure_data
end

---@return PBPlayerMissionInfo ? nil
function UserModel.GetMissionInfo()
    if DBData and DBData.mission_info then
        return DBData.mission_info
    end
    return nil
end

function UserModel.SetMissionInfo(mission_info)
    DBData.mission_info = mission_info
end

---@return PBUserAweItems ? nil
function UserModel.GetAweItems()
    if DBData and DBData.aweitems then
        return DBData.aweitems
    end
    return nil
end

function UserModel.SetAweItems(aweitems)
    DBData.aweitems = aweitems
end

---@return PBSeasonPassPlayerData ? nil
function UserModel.GetSeasonPass()
    if DBData and DBData.season_pass then
        return DBData.season_pass
    end
    return nil
end

function UserModel.SetSeasonPass(season_pass_data)
    DBData.season_pass = season_pass_data
end

---@return PBSeasonPlayerData ? nil
function UserModel.GetSeasons()
    if DBData and DBData.seasons then
        return DBData.seasons
    end
    return nil
end

function UserModel.SetSeasons(season_player_data)
    DBData.seasons = season_player_data
end

---@return WeekRotationPlayerData
function UserModel.GetWeekRotation()
    if DBData and DBData.week_rotation then
        return DBData.week_rotation
    end
    return nil
end

function UserModel.SetWeekRotation(week_rotation_data)
    DBData.week_rotation = week_rotation_data
end

---@return ChosenTreasureChestPlayerData
function UserModel.GetChosenTreasureChest()
    if DBData and DBData.chosen_treasure_chest then
        return DBData.chosen_treasure_chest
    end
    return nil
end

function UserModel.SetChosenTreasureChest(chosen_treasure_chest_data)
    DBData.chosen_treasure_chest = chosen_treasure_chest_data
end

---@return PBSelfSkinTradeData ? nil
function UserModel.GetSkinTradeData()
    if DBData and DBData.skin_trade_data then
        return DBData.skin_trade_data
    end
    return nil
end

function UserModel.SetSkinTradeData(trade_data)
    DBData.skin_trade_data = trade_data
end

return UserModel
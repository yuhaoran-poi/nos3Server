local moon = require "moon"
local json = require "json"
local common = require "common"
local ErrorCode = common.ErrorCode --逻辑错误码
local CmdCode = common.CmdCode     --命令码
local Database = common.Database
local GradeDef = require("common.def.GradeDef")
local BagDef = require("common.def.BagDef")
local GhostDef = require("common.def.GhostDef")
local SeasonDef = require("common.def.SeasonDef")
local ProtoEnum = require("tools.ProtoEnum")

-- 与 User.GetUserDetails() 保持一致的公开属性白名单, 防止离线详情泄露内部/敏感字段
-- (如 plateform_id, chat_ban, chat_ban_time, is_demo, ban_trade_ts, ban_auction_ts 等)
local OFFLINE_DETAIL_ATTR_FIELDS = {
    ProtoEnum.UserAttrType.uid,
    ProtoEnum.UserAttrType.nick_name,
    ProtoEnum.UserAttrType.head_icon,
    ProtoEnum.UserAttrType.sex,
    ProtoEnum.UserAttrType.head_frame,
    ProtoEnum.UserAttrType.grade_show_info,
    ProtoEnum.UserAttrType.guild_id,
    ProtoEnum.UserAttrType.guild_name,
    ProtoEnum.UserAttrType.cur_show_role,
    ProtoEnum.UserAttrType.title,
    ProtoEnum.UserAttrType.player_flag,
    ProtoEnum.UserAttrType.cur_show_ghost,
    ProtoEnum.UserAttrType.cur_model_role,
    ProtoEnum.UserAttrType.account_exp,
    ProtoEnum.UserAttrType.battle_report_ids,
}

local UserAttrLogic = {}

function UserAttrLogic.GetOtherUserAttr(context, quest_uid, fields)
    local res, err = context.call_user(quest_uid, "User.GetOnlineUserAttr", fields)
    if not res then
        moon.error("GetOtherUserAttr failed:", err)
        return nil
    end

    return res
end

function UserAttrLogic.QueryOtherUserAttr(context, quest_uid, fields)
    --内存中不存在则查询数据库
    local user_attr = Database.RedisGetUserAttr(context.addr_db_redis, quest_uid, fields)
    if user_attr then
        -- Redis HMGET 对缺失字段会 json.decode("null") -> json.null(userdata),
        -- 需清理为 nil, 否则 Redis 未命中时 table.size(user_attr) > 0 会跳过 MySQL 回源, 且缺失子表会触发 userdata 索引错误
        for k, v in pairs(user_attr) do
            if v == json.null then
                user_attr[k] = nil
            end
        end
    end
    if not user_attr or table.size(user_attr) <= 0 then
        local db_data = Database.loaduser_attr(context.addr_db_user, quest_uid)
        if not db_data then
            return nil
        else
            local res_attr = {}
            if type(fields) == "table" then
                for _, field in pairs(fields) do
                    if db_data[field] ~= nil then
                        res_attr[field] = db_data[field]
                    end
                end
            else
                res_attr = db_data
            end

            return res_attr
        end
    else
        return user_attr
    end
end

function UserAttrLogic.GetOtherOnlineUserDetails(context, quest_uid)
    local res, err = context.call_user(quest_uid, "User.GetUserDetails")
    if err then
        moon.error("GetOtherOnlineUserDetails failed:", err)
        return nil
    end

    return res
end

function UserAttrLogic.QueryOtherUsersSimpleAttr(context, quest_uids)
    local users_attr = Database.RedisGetSimpleUserAttr(context.addr_db_redis, quest_uids)
    if not users_attr or table.size(users_attr) <= 0 then
        return nil
    else
        return users_attr
    end
end

function UserAttrLogic.GetOtherOfflineSeasonAndGrade(context, quest_uid)
    local season_data = Database.loadseasonsinfo(context.addr_db_user, quest_uid)
    if season_data then
        SeasonDef.SanitizeSeasonPlayerData(season_data, moon.time())
    end
    local grade_player_data = Database.loadgradeinfo(context.addr_db_user, quest_uid)
    local grade_show_infos = nil
    if grade_player_data and grade_player_data.grade_infos then
        grade_show_infos = {}
        for season_id, grade_info in pairs(grade_player_data.grade_infos) do
            if grade_info and grade_info.grade_data then
                local grade_show_info = GradeDef.newGradeShowInfo()
                grade_show_info.season_id = grade_info.season_id
                grade_show_info.grade_show_data.grade_id = grade_info.grade_data.grade_id
                grade_show_info.grade_show_data.now_grade_score = grade_info.grade_data.now_grade_score
                grade_show_info.grade_show_data.highest_grade_score = grade_info.grade_data.highest_grade_score
                grade_show_infos[season_id] = grade_show_info
            end
        end
    end
    return season_data, grade_show_infos
end

--- 离线玩家详情查询（只读库与Redis，不修改/不回写任何玩家存档）
function UserAttrLogic.GetOtherOfflineUserDetails(context, quest_uid)
    local user_attr = UserAttrLogic.QueryOtherUserAttr(context, quest_uid, OFFLINE_DETAIL_ATTR_FIELDS)
    if not user_attr or table.size(user_attr) <= 0 then
        return nil
    end

    local addr_db = context.addr_db_user
    local roles = Database.loaduserroles(addr_db, quest_uid)
    local role_list = roles and roles.role_list or nil
    local cur_role_id = type(user_attr.cur_show_role) == "table" and user_attr.cur_show_role.config_id or nil
    local cur_model_role_id = type(user_attr.cur_model_role) == "table" and user_attr.cur_model_role.config_id or nil
    local role_data = (role_list and cur_role_id) and role_list[cur_role_id] or nil
    local model_role_data = (role_list and cur_model_role_id) and role_list[cur_model_role_id] or nil

    local ghosts = Database.loaduserghosts(addr_db, quest_uid)
    local cur_ghost_id = type(user_attr.cur_show_ghost) == "table" and user_attr.cur_show_ghost.config_id or nil
    local battle_ghost_uid = ghosts and ghosts.battle_ghost_uniqid
    local function is_valid_battle_pet(g)
        return type(g) == "table"
            and g.pet_state ~= GhostDef.PetState.Dormant
            and g.pet_state ~= GhostDef.PetState.Gallery
            and (g.life or 0) > 0
    end
    local ghost_data = nil
    if ghosts and type(ghosts.ghost_list) == "table" then
        if battle_ghost_uid and battle_ghost_uid > 0 and is_valid_battle_pet(ghosts.ghost_list[battle_ghost_uid]) then
            ghost_data = ghosts.ghost_list[battle_ghost_uid]
        else
            -- ghost_list 为 uniqid 字典，切勿用 config_id 直接下标取值；按出战标记或 cur_show_ghost.config_id 匹配有效非休眠灵宠
            for _, g in pairs(ghosts.ghost_list) do
                if is_valid_battle_pet(g) and (g.pet_state == GhostDef.PetState.Battle or (cur_ghost_id and g.config_id == cur_ghost_id)) then
                    ghost_data = g
                    if g.pet_state == GhostDef.PetState.Battle then
                        break
                    end
                end
            end
        end
    end

    local bags = Database.loaduserbags_readonly(addr_db, quest_uid, { [BagDef.BagType.Consume] = true })
    local consume_bag_data = (bags and bags[BagDef.BagType.Consume]) or {}

    local item_images = Database.loaduseritemimage(addr_db, quest_uid)
    local show_images_data = item_images and {
        magic_item_image = item_images.magic_item_image,
        human_diagrams_image = item_images.human_diagrams_image,
        space_ring_image = item_images.space_ring_image,
        ghost_relic_image = item_images.ghost_relic_image,
    } or {}

    local antique_showcase_data = Database.loaduserantiqueshowcase(addr_db, quest_uid)
    local aweitems_data = Database.loaduseraweitem(addr_db, quest_uid)
    local gods_data = Database.loadusergods(addr_db, quest_uid)
    local season_data, grade_show_infos = UserAttrLogic.GetOtherOfflineSeasonAndGrade(context, quest_uid)

    return {
        user_attr = user_attr,
        role_data = role_data,
        ghost_data = ghost_data,
        grade_show_infos = grade_show_infos,
        consume_bag_data = consume_bag_data,
        model_role_data = model_role_data,
        show_images_data = show_images_data,
        antique_showcase_data = antique_showcase_data,
        aweitems_data = aweitems_data,
        season_data = season_data,
        gods_data = gods_data,
    }
end

return UserAttrLogic

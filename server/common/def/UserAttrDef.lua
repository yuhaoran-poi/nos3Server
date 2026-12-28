local LuaExt = require "common.LuaExt"
local GradeDef = require "common.def.GradeDef"

local UserAttrDef = {
    ONLINE_STATE = {
        OFFLINE = 0,
        ONLINE = 1,
        IN_ROOM = 2,
        IN_GAME = 3,
    },
}

local defaultPBRankNode = {
	grade = 0,--品阶
	level = 0,--品级
	star = 0,--当前星星数量
	score = 0,--隐藏分
	zhu_ji_points = 0,--筑基点（用于升星或抵扣星星）
	all_stars = 0,--所有星星数（记录玩家所有的星星数量，用于换算品阶、品级这些）
}

-- 段位
local defaultPBRankLevel = {
    ghost_rank = LuaExt.const(table.copy(defaultPBRankNode)),
    human_rank = LuaExt.const(table.copy(defaultPBRankNode)),
    ghost_top_rank = LuaExt.const(table.copy(defaultPBRankNode)),
    human_top_rank = LuaExt.const(table.copy(defaultPBRankNode)),
}

--经验卡/灵币卡/亲密度卡的信息
local defaultPBCardInfo = {
	left_count = 0,--剩余次数
	ratio = 0,--倍率
}
 
--vip
local defaultPBVipInfo = {
	begts = 0,--vip开始时间
	endts = 0,--vip结束时间
	buy_gift_ts = 0,--最后一次购买限购礼包时间
}

local defaultPBSimpleRoleData = {
    config_id = 0,
    skins = {},
    magic_item_id = 0,
    star_level = 0,
}

local defaultPBPinchFaceData = {
    setting_data = "",
}

local defaultPBSimpleGhostData = {
    config_id = 0,
    skin_id = 0,
}

local defaultPBBuffData = {
    buff_id = 0,
    buff_effect = 0,
    period_type = 0,
    end_ts = 0,
    surplus_cnt = 0,
    coefficient = 0,
}

local defaultPBUserAttr = {
    uid = 0,                                                             --用户ID
    plateform_id = "",                                                   --平台ID
    nick_name = "",                                                      --昵称
    head_icon = 0,                                                       --头像
    sex = 0,                                                             --0-未选 1-男 2-女
    praise_num = 0,                                                      --点赞
    head_frame = 0,                                                      --头像框
    account_create_time = 0,                                             --账户创建时间
    account_level = 1,                                                   --账号等级
    account_exp = 0,                                                     --账号经验
    guild_id = 0,                                                       --公会UID
    guild_name = "",                                                     --公会名称
    guild_badge_char = "",                                               --宗门单字徽章
    guild_duty = 0,                                                      --宗门职务
    guild_show_uid = 0,                                                  --宗门6位显示UID
    grade_show_info = GradeDef.newGradeShowInfo(),                       --段位
    cur_show_role = LuaExt.const(table.copy(defaultPBSimpleRoleData)),   --当前出战的角色
    pinch_face_data = LuaExt.const(table.copy(defaultPBPinchFaceData)),  --捏脸数据
    title = 0,                                                           --当前佩戴的称号
    player_flag = 0,                                                     --玩家标签
    online_time = 0,                                                     --最后一次在线时间
    sum_online_time = 0,                                                 --累计在线时长 单位秒
    cur_show_ghost = LuaExt.const(table.copy(defaultPBSimpleGhostData)), --当前展示的鬼宠
    is_online = UserAttrDef.ONLINE_STATE.OFFLINE,                        --是否在线
    chat_ban = false,                                                    --是否被禁言
    chat_ban_time = 0,                                                   --禁言时间
    last_chat_time = 0,                                                  --最后一次发言时间
    buff_datas = {},                                                     --账户加成数据
    battle_report_ids = {},                                              --战斗报告ID列表
    cur_model_role = LuaExt.const(table.copy(defaultPBSimpleRoleData)),  --当前展示的角色
    last_fresh_mode_ts = 0,                                            --最后一次刷新模式的时间
    last_energy_fresh_ts = 0,                                          --最后一次精力每日恢复时间
    battle_role_energy = 0,                                              --当前出战角色精力(显示镜像)
    is_demo = 0,                                                         --是否是demo账号 0-否 1-是
    ban_trade_ts = 0,                                                    --交易行被禁用
    ban_auction_ts = 0,                                                  --拍卖行被禁用
    safebox_active_tier = 0,                                             --PVPVE 保险箱当前档位
    safebox_expire_ts = {},                                              --PVPVE 保险箱各档位到期时间戳
    safebox_bag = { bag_item_type = 0, capacity = 999, grid_id = 0, items = {}, item_lock = {}, uniq_item_lock = {} }, --PVPVE 保险箱背包
    guild_badge_frame_id = 0,                                            --宗门徽章边框ID
}

---@return PBBuffData
function UserAttrDef.newBuffData()
    return LuaExt.const(table.copy(defaultPBBuffData))
end

---@return PBUserAttr
function UserAttrDef.newUserAttr()
    return LuaExt.const(table.copy(defaultPBUserAttr))
end

return UserAttrDef
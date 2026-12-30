---@class PBChannelType
local PBChannelType = {
    CHANNEL_TYPE_NONE = 0, -- 无
    CHANNEL_TYPE_NEARBY = 1, -- 附近
    CHANNEL_TYPE_WORLD = 2, -- 世界
    CHANNEL_TYPE_TEAM = 3, -- 队伍
    CHANNEL_TYPE_GUILD = 4, -- 公会
    CHANNEL_TYPE_PRIVATE = 5, -- 私聊
    CHANNEL_TYPE_SYSTEM = 6, -- 系统
    CHANNEL_TYPE_ROOM = 7, -- 房间
    CHANNEL_TYPE_RECRUIT = 8, -- 招募
}

---@class AccountBuffType
local AccountBuffType = {
    Buff_None = 0, -- 无效果
    Buff_RoleExp = 1, -- 结算加成_角色经验
    Buff_AccExp = 2, -- 结算加成_账户经验
    Buff_Currency1 = 3, -- 结算加成_货币加成1（货币id=1）
    Buff_Weight = 4, -- 增加局内负重
    Buff_TradeSlot = 5, -- 交易行同时上架栏位增加
    Buff_AuctionLimit = 6, -- 每日寄售总次数上限增加
    Buff_Warehouse = 7, -- 局外基础仓库存储容量扩充
    Buff_DurabilityCost = 8, -- 修复耐久度货币消耗百分比降低
    Buff_RoleExpPct = 9, -- 结算时角色经验值百分比加成
    Buff_DeathLoss = 10, -- 局内死亡时耐久度损失比例降低
    Buff_EvacLoss = 11, -- 撤离失败时耐久度损失比例降低
}

---@class enPBGuildStatus
local enPBGuildStatus = {
    eGS_None = 0,
    eGS_Normal = 1, -- 正常运营
    eGS_Destroy = 2, -- 已解散销毁
}

---@class enPBGuildDuty
local enPBGuildDuty = {
    eGD_None = 0,
    eGD_President = 1, -- 宗主 (1人)
    eGD_Elder = 2, -- 长老 (最多3人)
    eGD_Disciple = 3, -- 弟子
    eGD_VicePresident = 4, -- V9.0: 副宗主 (大殿<50级1人, >=50级2人)
}

---@class enPBGuildRightBit
local enPBGuildRightBit = {
    eGR_None = 0,
    eGR_Approve = 1, -- Bit0 (1<<0): 审批入宗申请
    eGR_Invite = 2, -- Bit1 (1<<1): 好友邀请入宗
    eGR_Expel = 4, -- Bit2 (1<<2): 移除普通弟子 (长老每日限3次)
    eGR_UpgradeBuilding = 8, -- Bit3 (1<<3): 升级宗门建筑 (仅限优先修建建筑)
    eGR_Notice = 16, -- Bit4 (1<<4): 编辑宗门公告
    eGR_WarCommand = 32, -- Bit5 (1<<5): 二期预留: 三宗战场指挥与军令法宝
}

---@class enPBGuildBuildingType
local enPBGuildBuildingType = {
    eGB_None = 0,
    eGB_MainHall = 1, -- 山门大殿 (1..20)
    eGB_Treasure = 2, -- 百宝阁   (1..20)
    eGB_JuyiHall = 3, -- 聚义堂   (1..20)
    eGB_AppraisePavilion = 4, -- 鉴宝斋   (1..20)
    eGB_DivinationPavilion = 5, -- 灵签阁   (1..20)
}

---@class enPBGuildDonateType
local enPBGuildDonateType = {
    eDonate_None = 0,
    eDonate_Material = 1, -- 材料捐献 -> 宗门经验
    eDonate_Coin = 2, -- 灵币捐献 -> 宗门资金
}

---@class enPBGuildRecordType
local enPBGuildRecordType = {
    eRT_None = 0,
    eRT_Create = 1,
    eRT_Join = 2,
    eRT_Quit = 3,
    eRT_Expel = 4,
    eRT_Restore = 5,
    eRT_DutyChange = 6,
    eRT_Transfer = 7,
    eRT_AutoTransfer = 8,
    eRT_Rename = 9,
    eRT_ChangeBadge = 10,
    eRT_LevelUp = 11,
    eRT_Donate = 12,
    eRT_Dismiss = 13,
    eRT_ForceRename = 14,
    eRT_BuildingUpgrade = 15,
    eRT_NoticeChange = 16,
    eRT_AssistUpgrade = 17, -- V9.0: 建筑免费助力
    eRT_JoinSettingChange = 18, -- V9.0: 招新设置变更
    eRT_ReserveDistribute = 19, -- V9.0: 储备金发放
}

---@class PBSelectionOpType
local PBSelectionOpType = {
    PBSelectionOp_None = 0,
    PBSelectionOp_Disable_Map = 1,
    PBSelectionOp_Disable_Role = 2,
    PBSelectionOp_Selection_Map = 3,
    PBSelectionOp_Selection_Role = 4,
    PBSelectionOp_Setup_Item = 5,
    PBSelectionOp_Setup_Skin = 6,
    PBSelectionOp_Setup_LRSVieItem = 7,
}

---@class PBSelectionStateType
local PBSelectionStateType = {
    PBSelectionState_None = 0,
    PBSelectionState_Disable = 1,
    PBSelectionState_Selection = 2,
    PBSelectionState_Setup = 3,
    PBSelectionState_Succ = 4,
    PBSelectionState_Close = 5,
    PBSelectionState_LRS_SelectionGhost = 6,
    PBSelectionState_LRS_SetupGhost = 7,
    PBSelectionState_SH_Ghost_Select_Skin = 8,
}

---@class UserAttrType
local UserAttrType = {
    uid = "uid",
    plateform_id = "plateform_id",
    nick_name = "nick_name",
    head_icon = "head_icon",
    sex = "sex", -- 0-未选 1-男 2-女
    praise_num = "praise_num", -- 点赞
    head_frame = "head_frame", -- 头像框
    account_create_time = "account_create_time", -- 账户创建时间
    account_level = "account_level",
    account_exp = "account_exp",
    guild_id = "guild_id",
    guild_name = "guild_name",
    grade_show_info = "grade_show_info", -- 覆盖更新
    cur_show_role = "cur_show_role", -- 覆盖更新 战斗角色
    pinch_face_data = "pinch_face_data", -- 捏脸数据	覆盖更新
    title = "title", -- 当前佩戴的称号
    player_flag = "player_flag", -- 玩家标签
    online_time = "online_time", -- 最后一次在线时间
    sum_online_time = "sum_online_time", -- 累计在线时长 单位秒
    cur_show_ghost = "cur_show_ghost", -- 覆盖更新
    is_online = "is_online", -- 是否在线
    chat_ban = "chat_ban", -- 是否禁言
    chat_ban_time = "chat_ban_time", -- 禁言时间(结束时间)
    last_chat_time = "last_chat_time", -- 上次发言时间
    buff_datas = "buff_datas", -- 账户加成数据
    battle_report_ids = "battle_report_ids", -- 战报id
    cur_model_role = "cur_model_role", -- 覆盖更新 展示角色
    last_fresh_mode_ts = "last_fresh_mode_ts", -- 最后一次更新游戏模式票时间
    last_energy_fresh_ts = "last_energy_fresh_ts", -- 最后一次精力每日恢复时间(每日6点判定)
    battle_role_energy = "battle_role_energy", -- 当前出战角色精力(显示镜像, 权威在角色energy字段)
    is_demo = "is_demo",
    ban_trade_ts = "ban_trade_ts",
    ban_auction_ts = "ban_auction_ts",
    guild_badge_char = "guild_badge_char",
    guild_duty = "guild_duty",
    guild_show_uid = "guild_show_uid",
    safebox_active_tier = "safebox_active_tier", -- [PVPVE] 乾坤匣当前启用档位(0/1/2)
    safebox_expire_ts = "safebox_expire_ts", -- [PVPVE] 档位到期时间戳(unix秒, key=1/2)
    safebox_bag = "safebox_bag", -- [PVPVE] 局外乾坤匣独立持久背包(纯负重无限滚动)
    guild_badge_frame_id = "guild_badge_frame_id", -- V11.2: 宗门多形态宗印边框ID
}



return {
    PBChannelType=PBChannelType,
    AccountBuffType=AccountBuffType,
    enPBGuildStatus=enPBGuildStatus,
    enPBGuildDuty=enPBGuildDuty,
    enPBGuildRightBit=enPBGuildRightBit,
    enPBGuildBuildingType=enPBGuildBuildingType,
    enPBGuildDonateType=enPBGuildDonateType,
    enPBGuildRecordType=enPBGuildRecordType,
    PBSelectionOpType=PBSelectionOpType,
    PBSelectionStateType=PBSelectionStateType,
    UserAttrType=UserAttrType,
}

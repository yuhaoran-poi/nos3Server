
---@enum ErrorCode
local ErrorCode = {
    None = 0,
    ServerInternalError = 1,
    ParamInvalid = 2,
    ConfigError = 3,
    OperationNotPermit = 4,
    ProtoError = 5,
    DemoGameTimeOver = 6,

    ---没有这个装备
    EquipNotFound = 101,
    ---这个部位没有装备
    EquipSlotEmpty = 102,
    ---无效的装备槽位
    EquipInvalidSlot = 103,
    ---分解不存在的装备或者穿戴中的装备
    EquipInvalidDecompose = 104,

    ---正在战斗中
    FightAlreadyStart = 201,

    ---道具不足
    ItemNotEnough = 301,
    ---道具不存在
    ItemNotExist = 302,
    ---道具类型不匹配
    ItemTypeMismatch = 303,
    ---不是法器
    NoMagicItem = 304,
    ---八卦牌不存在
    DigramsCardNotExist = 305,
    --- 货币不存在
    CoinNotExist = 306,
    --- 货币不足
    CoinNotEnough = 307,
    --- 禁止分解
    ForbidDecompose = 308,
    --- 分解失败
    DecomposeFailed = 309,
    --- 道具图鉴已存在
    ItemImageExist = 310,
    ---道具不能出售
    ItemNotSell = 311,
    ---分解无法获得道具
    DecomposeNotGet = 312,
    ---货币数量超出限制
    CoinMaxNumOverflow = 313,

    ---宝物相关错误码
    ---没有拥有该宝物
    TreasureNotFound = 401,
    ---宝物CD中
    TreasureInCD = 402,

    ---没有这个商品ID
    ShopItemNotExist = 501,
    ---商品已售
    ShopItemSoldOut = 502,
    ---兑换次数不够
    ExchangeNotEnough = 503,
    ---购物车种类超出限制
    ShopBuyCarKindOverflow = 504,
    ---购物车数量超出限制
    ShopBuyCarNumOverflow = 505,
    ---不允许购买
    ShopBuyInvalid = 506,
    ---购物车内不存在
    ShopBuyCarNotExist = 507,
    ---购物车内数量不足
    ShopBuyCarNumNotEnough = 508,
    ---购买记录超出限制
    ShopBuyLogOverflow = 509,
    ---商店邮件配置不存在
    ShopMailNotFound = 510,
    ---购买次数超过限购
    ShopBuyQuotaExceed = 511,
    ---购买数量错误
    ShopBuyNumError = 512,
    ---购买发送邮件失败
    ShopMailSendFailed = 513,
    ---购买次数超过限购
    ShopBuyLimitExceed = 514,
    ---宝箱超时
    TreasureOutTime = 515,
    ---宝箱不足
    TreasureNotEnough = 516,
    ---宝箱发送邮件失败
    TreasureMailSendFailed = 517,
    ---使用礼包数量错误
    UseGiftNumError = 518,
    --- 仓库空间不足，无法开启宝箱
    TreasureBagFull = 519,

    ---奖励已经领取过
    DailyTaskReceived = 701,

    ---队伍相关错误码
    ---已经在队伍中
    TeamAlreadyInTeam = 801,
    ---不在队伍中
    TeamNotInTeam = 802,
    ---不是队长
    TeamNotMaster = 803,
    ---创建队伍失败
    TeamCreateFailed = 804,
    ---加入队伍失败
    TeamJoinFailed = 805,
    ---退出队伍失败
    TeamExitFailed = 806,
    ---踢出队员失败
    TeamKickoutFailed = 807,
    ---获取队伍信息失败
    TeamGetInfoFailed = 808,
    ---队伍不存在
    TeamNotExist = 809,
    ---队伍已满
    TeamFull = 810,
    ---队伍数据损坏
    TeamDataCorrupted = 811,
    --- 队伍匹配中不能加入
    TeamMatching = 812,
    --- 初始化匹配数据失败
    InitMatchDataErr = 813,

    ---房间系统错误码（900-910）
    --- 玩家没有全部准备
    RoomNotAllReady = 900,
    ---未创建房间
    RoomNotCreated = 901,
    ---房间不存在
    RoomNotFound = 902,
    ---无房间操作权限
    RoomPermissionDenied = 903,
    ---玩家不在房间内
    RoomMemberNotFound = 904,
    ---重复的房间申请
    RoomDuplicateApply = 905,
    ---无效的准备操作
    RoomInvalidReadyOp = 906,
    ---房间人数已满
    RoomFull = 907,
    ---已在房间内
    RoomAlreadyInRoom = 908,
    ---房间状态错误
    RoomInvalidState = 909,
    ---房间申请不存在
    RoomApplyNotFound = 910,
    ---房间未公开
    RoomNotOpen = 911,
    ---房间密码错误
    RoomPwdError = 912,
    ---房间邀请不存在
    RoomInviteNotFound = 913,
    ---房间正在游戏中
    RoomInGame = 914,
    ---房间不需要审核
    RoomNotNeedCheck = 915,
    ---房间需要审核
    RoomNeedCheck = 916,
    ---战斗记录未完成
    BattleRecordsNotComplete = 917,
    ---房间ds链接非法
    RoomDsLinkInvalid = 918,
    ---玩家账户等级不满足难度要求
    RoomPlayerAccountExpError = 919,
    ---开始游戏被关闭
    RoomStartClose = 920,
    ---游戏模式被禁用
    GameModeBan = 921,
    ---玩家已在其他游戏中
    OtherRoomInGame = 922,
    ---房间续期次数已达上限
    RoomKeepAliveLimit = 923,
    ---当前暂无可快速加入的公开房间
    RoomQuickJoinNotFound = 924,

    ---公会相关错误码
    ---已在公会中
    GuildAlreadyInGuild = 1001,
    ---代理不可用
    AgentNotAvailable = 1002,
    ---创建公会失败
    AgentCreateFailed = 1003,
    ---公会不存在
    GuildNotExist = 1004,
    ---公会已满
    GuildFull = 1005,
    ---不在公会中
    GuildNotInGuild = 1006,
    ---公会数据损坏
    GuildDataCorrupted = 1007,
    ---公会成员不存在
    GuildMemberNotExist = 1008,
    ---无效的公会职位
    GuildInvalidPosition = 1009,
    ---没有权限
    GuildNoPermission = 1010,
    ---不能变更自己职位
    GuildCannotChangeSelfPosition = 1011,
    ---创建公会服务错误
    CreateGuildServiceErr = 1012,
    ---创建公会数据错误
    CreateGuildDataErr = 1013,
    ---创建公会数据存档错误
    CreateGuildDataSaveErr = 1014,
    --- 创建公会失败
    GuildCreateFailed = 1015,
    ---会长不能退出自己的公会
    GuildPresidentCannotQuit = 1016,
    ---公会退出失败
    GuildQuitFailed = 1017,
    ---查询公会节点和地址失败
    GuildGetGuildNodeFailed = 1018,
    ---申请加入公会失败
    GuildApplyJoinGuildFailed = 1019,
    ---公会申请不存在
    GuildApplyNotFound = 1020,
    ---公会状态异常
    GuildStatusAbnormal = 1021,
    --- 已经申请过
    GuildAlreadyApplied = 1022,
    --- 答复申请加入公会失败
    GuildAnswerApplyJoinGuildFailed = 1023,
    --- 不在申请列表中
    GuildApplyNotExist = 1024,
    --- 邀请加入公会失败 
    GuildInviteJoinGuildFailed = 1025,
    --- 答复申请加入公会失败
    GuildAnswerInviteJoinGuildFailed = 1026,
    --- 踢出成员失败 
    GuildExpelFailed = 1027,
    --- 不能踢出会长
    GuildCannotExpelPresident = 1028,
    --- 解释公会失败
    GuildDismissFailed = 1029,
    --- 宗门名长度或字符不合法
    GuildNameInvalid = 1030,
    --- 宗门名或宗徽字含敏感词
    GuildNameSensitive = 1031,
    --- 宗门名已被占用
    GuildNameAlreadyExist = 1032,
    --- 处于24小时入宗冷却期
    GuildJoinCooldown = 1033,
    --- 账户等级不足（需>=10级）
    GuildAccountLvTooLow = 1034,
    --- 长老已满3人
    GuildElderLimitReached = 1035,
    --- 今日移除弟子次数已达上限（3/3）
    GuildExpelDailyLimit = 1036,
    --- 超过24小时恢复期限或记录不存在
    GuildRestoreExpired = 1037,
    --- 本周主动转让次数已用完
    GuildTransferWeeklyLimit = 1038,
    --- 目标成员近7天未登录
    GuildTransferTargetInactive = 1039,
    --- 今日更换宗徽字次数已用完
    GuildBadgeDailyLimit = 1040,
    --- 解散二次确认宗门名不匹配
    GuildDismissNameMismatch = 1041,
    --- 经验与10%缓冲均已满，请先升级山门大殿
    GuildExpFullBlockDonate = 1042,
    --- 当前级经验未满，无法升级
    GuildExpNotFull = 1043,
    --- 宗门资金不足，无法升级
    GuildFundNotEnough = 1044,
    --- 今日捐献次数已用完（5/5）
    GuildDonateDailyLimit = 1045,
    --- 技能已达当前宗门/藏经阁等级上限
    GuildSkillCapByGuildLv = 1046,
    --- 今日宗门讨伐挑战次数已用完（5/5）
    GuildBossDailyAttemptLimit = 1047,
    --- 队内含非同宗成员或次数已用完成员
    GuildBossMemberMismatch = 1048,
    --- 收件箱异常或邀请已过期
    GuildInviteInboxFull = 1049,
    --- 山门大殿等级不足，无法升级该子建筑
    GuildBuildingNeedMainLv = 1050,
    --- 仅宗主或获授Bit3建筑权的长老可升级
    GuildBuildingNoRight = 1051,
    --- 该建筑已达满级
    GuildBuildingMaxLevel = 1052,
    --- 宗门公告含敏感词或超长
    GuildNoticeSensitive = 1053,
    --- 今日免费重随次数已用完（1/1）
    GuildMissionRerollLimit = 1054,
    --- 已完成或已领奖的差事不可重随
    GuildMissionRerollInvalid = 1055,
    --- 该商品暂未开放
    GuildShopNotEnabled = 1056,
    --- 百宝阁等级不足，尚未解锁该商品
    GuildShopBuildingLocked = 1057,
    --- 该商品已达限购上限
    GuildShopQuotaExceeded = 1058,
    --- 贡献点或战场功勋不足
    GuildShopCoinNotEnough = 1059,
    --- 镇妖台等级或本周破盾管数未达标
    GuildBossMilestoneLocked = 1060,
    --- 本周该档里程碑宝箱已领取
    GuildBossMilestoneClaimed = 1061,
    --- 本周须至少在本宗参与1次有效讨伐才可领取
    GuildBossMilestoneNoJoin = 1062,
    --- 九州灵脉战场仅在周末20:00-21:30开放
    GuildWarNotOpenTime = 1063,
    --- 宗门周活跃人数不足（最低需10人）
    GuildWarActiveNotEnough = 1064,
    --- 本周计奖场次已用完（可继续娱乐加赛）
    GuildWarWeeklyRewardUsed = 1065,
    --- 该货币/绑定门票已达携带上限（如7/7）
    GuildShopCoinCapReached = 1066,
    --- 宗门处于三宗战场匹配或开战中，禁止解散
    GuildDismissBlockedInWar = 1067,
    --- 长老仅可升级宗主标记的优先修建建筑
    GuildBuildingNotPriority = 1068,

    ---主城相关错误码
    --- 主城不存在
    CityNotFound = 1101,
    --- 已经在主城里
    CityAlreadyInCity = 1102,
    --- 玩家没进入主城
    UserNotEnterCity = 1103,
    --- 主城验证不通过
    CityVerifyFailed = 1104,
    --- 主城已连接
    CityAlreadyConnected = 1105,
    --- 主城已满
    CityFull = 1106,

    ---用户相关错误码
    --- 昵称已存在
    NicknameAlreadyExist = 1201,
    --- 创建账户失败
    CreateAccountFailed = 1202,
    --- 密码错误
    PasswordError = 1203,
    --- 用户已登录
    UserAlreadyLogin = 1204,
    --- 用户不在线
    UserOffline = 1205,
    --- 用户不存在
    UserNotExist = 1206,
    --- 账户已被封禁
    AccountBanned = 1207,

    --聊天相关错误码
    --- 聊天频道已经存在
    ChannelAlreadyExists = 1301,
    --- 聊天频道不存在
    ChannelNotExists = 1302,
    --- 聊天频道创建失败
    CreateChatChannelServiceErr = 1303,
    --- 禁言中
    ChatSilence = 1304,
    --- 聊天参数错误
    ChatInvalidParam = 1305,
    --- 聊天内容过长
    ChatWordLimit = 1306,
    --- 过于频繁发送聊天消息
    ChatSendInterval = 1307,
    --- 不在聊天频道中
    NotInChannel = 1308,
    --- 创建公会聊天频道失败
    CreateGuildChannelErr = 1309,
    --- 加入公会聊天频道失败
    JoinGuildChannelErr = 1310,
    --- 退出公会聊天频道失败
    LeaveGuildChannelErr = 1313,
    --- 初始化频道数据失败
    InitChatChannelDataErr = 1312,
    --- 创建队伍聊天频道失败
    CreateTeamChannelErr = 1314,
    --- 加入队伍聊天频道失败
    JoinTeamChannelErr = 1315,
    --- 退出队伍聊天频道失败
    LeaveTeamChannelErr = 1316,
    --- 初始化队伍频道数据失败
    InitTeamChannelDataErr = 1317,
    --- 删除公会聊天频道失败
    RemoveGuildChannelErr = 1318,
    --- 删除队伍聊天频道失败
    RemoveTeamChannelErr = 1319,
    --- 加入系统频道游戏节点失败
    AddSystemChannelGameNodeErr = 1320,
    --- 退出系统频道失败
    RemoveSystemChannelGameNodeErr = 1321,
    --- 加入世界频道游戏节点失败
    AddWorldChannelGameNodeErr = 1322,
    --- 退出世界频道失败
    RemoveWorldChannelGameNodeErr = 1323,
    --- 已在聊天黑名单中
    ChatBlack = 1324,
    --- 创建附近聊天频道失败
    CreateNearbyChannelErr = 1325,
    --- 删除附近聊天频道失败
    RemoveNearbyChannelErr = 1326,
    --- 加入附近聊天频道失败
    JoinNearbyChannelErr = 1327,
    --- 退出附近聊天频道失败
    LeaveNearbyChannelErr = 1328,
    --- 创建房间聊天频道失败
    CreateRoomChannelErr = 1329,
    --- 删除房间聊天频道失败
    RemoveRoomChannelErr = 1330,
    --- 加入房间聊天频道失败
    JoinRoomChannelErr = 1331,
    --- 退出房间聊天频道失败
    LeaveRoomChannelErr = 1332,
    --- 创建房间聊天频道失败
    ChatChannelCreateFailed = 1333,
    --- 重复发送聊天
    ChatRepeat = 1334,
    --- 不能举报自己
    ChatReportSelf = 1335,
    --- 近期已举报过该玩家
    ChatReportDuplicate = 1336,
    --- 举报过于频繁
    ChatReportCooldown = 1337,
    --- 今日举报次数已达上限
    ChatReportDailyLimit = 1338,
    --- 该玩家近期未发言，无法举报
    ChatReportNoRecentMsg = 1339,
    --- 举报目标玩家不存在
    ChatReportTargetNotFound = 1340,
    --- 禁言期间无法发起举报
    ChatReportBannedReporter = 1341,

    --- 匹配相关错误码
    --- 已有匹配房间
    MatchRoomAlreadyExist = 1401,
    --- 匹配房间不存在
    MatchRoomNotExist = 1402,
    --- 匹配房间未准备
    MatchRoomNotReady = 1403,
    --- 匹配房间已满
    MatchRoomFull = 1404,
    --- 匹配参数无效
    MatchInvalidParam = 1405,
    --- 匹配类型无效
   
    MatchInvalidMatchType = 1406,
    --- 匹配阵营类型无效

    MatchInvalidCampType = 1407,
    --- 队长才能创建匹配房间

    MatchOnlyLeaderCanCreateRoom = 1408,
    --- 鬼阵营队伍人数不能超过1人
    MatchGhostTeamMemberCountLimit = 1409,
    --- 房主请求开始匹配失败
    MatchReqFailed = 1410,
    --- 创建匹配房间服务失败
    CreateMatchRoomServiceErr = 1411,

    --背包相关错误码
    --- 背包不存在
    BagNotExist = 1501,
    --- 背包类型不匹配
    BagTypeMismatch = 1502,
    --- 背包已满
    BagFull = 1503,
    --- 背包道具不足
    BagNotEnough = 1504,
    --- 不允许拆分
    SplitNotAllowed = 1505,
    --- 拆分数量不足
    SplitCountInvalid = 1506,
    --- 移动目标已被占用
    MoveTargetOccupied = 1507,
    --- 不允许堆叠
    StackNotAllowed = 1508,
    --- 堆叠类型不匹配
    StackTypeMismatch = 1509,
    --- 堆叠达到上限
    StackFull = 1510,
    --- 背包保存失败
    BagSaveFailed = 1511,
    --- 背包容量溢出
    BagCapacityOverflow = 1512,
    --- 背包为空
    BagEmpty = 1513,
    --- 背包整理失败
    BagSortOutFailed = 1514,
    --- 背包道具变更操作被锁定
    LockItemRole = 1515,
    --- 装备分页未解锁
    RoleSchemeLocked = 1516,
    --- 精力已满(精力丹不可使用)
    EnergyFull = 1517,

    --装备强化系列错误码
    --- 开光次数达到上限
    LightMax = 1601,
    --- 词条池不存在
    TagPoolNotExist = 1602,
    --- 词条不存在
    TagNotExist = 1603,
    --- 词条重复
    TagDuplicate = 1604,
    --- 开光法器失败
    LightMagicItemFail = 1605,
    --- 开光八卦牌失败
    LightDigramsCardFail = 1606,
    --- 坚固值不足
    StrongNotEnough = 1607,
    --- 耐久度上限
    DurabilityMax = 1608,
    --- 道具经验上限
    ItemMaxExp = 1609,
    --- 道具升级消耗不足
    ItemUpLvCostNotExist = 1610,
    --- 道具星级上限
    ItemMaxStar = 1611,
    --- 合成失败
    CompositeFail = 1612,
    --- 镶嵌类型错误
    InlayTypeInvalid = 1613,
    --- 镶嵌目标类型不匹配
    InlayTypeNotMatch = 1614,
        --- 不可鉴定
    IdentifyInvalid = 1615,
    --- 未找到展示位置
    ShowcaseNotFound = 1616,
    --- 展示位置索引超出范围
    ShowcaseIdxOutOfBounds = 1617,
    --- 品质不匹配
    QualityNotMatch = 1618,
    --- 该位置已有相同的古董
    SameAntiqueInShowcase = 1619,
    --- 古董不在该展示位置
    AntiqueNotInShowcase = 1620,
    --- 操作类型无效
    InvalidOperateType = 1621,
    --- 强化空间戒指失败
    LightSpaceRingFail = 1622,
    --- 升星概率失败
    UpStarProbFail = 1623,
    --- 赝品不可展示
    AntiqueIsFake = 1624,
    --- 坚固值不为0
    StrongNotZero = 1625,
    --- 坚固值修复次数已达上限
    StrongRepairMax = 1626,

    --角色相关错误码
    --- 角色不存在
    RoleNotExist = 1701,
    --- 鬼宠不存在
    GhostNotExist = 1702,
    --- 角色经验上限
    RoleMaxExp = 1703,
    --- 鬼宠经验上限
    GhostMaxExp = 1704,
    --- 角色已存在
    RoleExist = 1705,
    --- 角色添加失败
    RoleAddFail = 1706,
    --- 表情类型不匹配
    EmojiNotMatch = 1707,
    --- 技能不存在
    SkillNotExist = 1708,
    --- 角色奖励已领取
    RoleRewardAlreadyGet = 1709,
    --- 等级经验不足
    UpExpNotEnough = 1710,
    --- 真经已学习
    BookAlreadyStudy = 1711,
    --- 前置真经未学习
    BookPreNotStudy = 1712,
    --- 技能类型不匹配
    RoleSkillNotMatch = 1713,
    --- 技能已激活
    RoleSkillAlreadyActive = 1714,
    --- 技能不存在
    RoleSkillNotExist = 1715,
    --- 皮肤不匹配
    SkinNotMatch = 1716,
    --- 合成配方已解锁
    FormulaAlreadyUnlock = 1717,
    --- 合成配方未解锁
    FormulaNoUnlock = 1718,

    --角色相关错误码
    --- 好友申请错误码
    FriendApplyErr = 1800,
    --- 好友达到上限
    FriendLimit = 1801,
    --- 好友申请达到上限
    FriendApplyLimit = 1802,
    --- 已在好友申请列表
    FriendInApplyList = 1803,
    --- 已在黑名单
    FriendInBlackList = 1804,
    --- 好友不存在
    FriendNotExist = 1805,
    --- 好友添加失败
    FriendAddErr = 1806,
    --- 好友已在好友列表
    FriendInFriendList = 1807,
    --- 好友申请不存在
    FriendApplyNotExist = 1808,
    --- 好友不在黑名单
    FriendNotInBlackList = 1809,

    --邮件相关错误码
    --- 邮件不存在
    MailNotExist = 1901,
    --- 邮件配置错误
    MailConfigError = 1902,
    --- 邮件类型错误
    MailTypeError = 1903,
    --- 邮件已领取
    MailHasGet = 1904,
    --- 邮件没有奖励
    MailNoReward = 1905,
    --- 仓库和邮箱均已满，请先清理后再操作
    BagAndMailFull = 1906,

    --神明系统相关错误码
    --- 神明已解锁
    GodAlreadyUnlock = 2001,
    --- 神明未解锁
    GodNotUnlock = 2002,
    --- 神龛已解锁
    GodBlockAlreadyUnlock = 2003,
    --- 神龛未解锁
    GodBlockNotUnlock = 2004,
    --- 神龛解锁等级不足
    GodBlockUnlockLevelNotEnough = 2005,
    --- 神龛解锁神明数量不足
    GodBlockUnlockGodNumNotEnough = 2006,
    --- 神明解锁段位不足
    GodUnlockRankNotEnough = 2007,
    --- 神明等级不足
    GodLevelNotEnough = 2008,

    --段位系统相关错误码
    --- 段位数据不存在
    GradeNoData = 2051,
    --- 段位未解锁
    GradeUnlock = 2052,
    --- 段位奖励已领取
    GradeRewardAlreadyGet = 2053,
    --- 段位积分不足
    GradeScoreNotEnough = 2054,

    --交易行系统相关错误码
    --- 搜索商品类型错误
    SearchProductTypeErr = 2101,
    --- 搜索商品起始错误
    SearchProductStartErr = 2102,
    --- 搜索商品失败
    SearchProductFailed = 2103,
    --- 搜索商品无结果
    SearchProductNone = 2104,
    --- 交易行容量不足
    TradeCapacityNotEnough = 2105,
    --- 交易行销售商品错误
    SaleProductErr = 2106,
    --- 搜索商品ID列表溢出
    SearchIdsOverflow = 2107,
    --- 搜索参数无效
    SearchParamsInvalid = 2108,
    --- 交易行商品不存在
    TradeProductNotExist = 2109,
    --- 交易行价格过高
    TradePriceTooHigh = 2110,
    --- 交易行商品数量为0
    TradeProductNumZero = 2111,
    --- 交易行购买商品错误
    TradeBuyError = 2112,
    --- 交易行下架商品错误
    TradeTakeOffError = 2113,
    --- 道具不允许交易
    TradeItemNotAllowed = 2114,
    --- 交易次数不足
    TradeCntNotEnough = 2115,
    --- 关注商品数量超过最大数量
    FocusIdOverflow = 2116,
    --- 购买价格过低
    BuyPriceTooLow = 2117,
    --- 交易行商品不是卖家
    TradeProductNotSeller = 2118,
    --- 拍卖行使用等级不足
    TradeLevelNotEnough = 2119,
    --- 仓库已满，使用邮件发送商品
    TradeMailSend = 2120,
    --- 一口价过低
    BuyOutTooLow = 2121,

    --充值系统相关错误码
    --- 充值ID错误
    BillIdInvalid = 2151,
    --- 充值订单已存在
    OnOrder = 2152,
    --- 获取充值订单ID失败
    GetOrderIdFailed = 2153,
    --- 获取SteamID失败
    GetSteamIdFailed = 2154,
    --- 解析充值订单失败
    OrderParsingFailed = 2155,
    --- 添加充值订单失败
    AddOrderFailed = 2156,
    --- 创建充值订单失败
    CreateOrderFailed = 2157,
    --- 充值订单不存在
    OrderNotFound = 2158,
    --- 创建充值订单失败
    OrderCreateFailed = 2159,

    --任务系统相关错误码
    --- 任务不存在
    MissionNotFound = 2201,
    --- 任务不是刷新任务
    MissionNotRefresh = 2202,
    --- 没有任务可以替换
    NoMissionCanReplace = 2203,
    --- 任务奖励已领取
    MissionAlreadyGetReward = 2204,
    --- 任务超时
    MissionOverTime = 2205,
    --- 任务类型太多
    MissionManyType = 2206,
    --- 成就点不足
    MissionVitalityNotEnough = 2207,
    --- 点数类型无效或未开通
    MissionVitalityTypeInvalid = 2208,

    --镇山之宝系统相关错误码
    --- 镇山之宝已解锁
    AweItemAlreadyUnlock = 2251,
    --- 镇山之宝未解锁
    AweItemNotUnlock = 2252,
    --- 镇山之宝已到最大等级
    AweItemUpLvMax = 2253,

    -- 古董预设系统相关错误码
    --- 预设未解锁
    PresetNotUnlock = 2261,
    --- 前置预设未解锁
    PresetPrevNotUnlock = 2262,
    --- 预设为空
    PresetEmpty = 2263,
    --- 预设已解锁
    PresetAlreadyUnlock = 2264,

    -- 战报系统相关错误码
    --- 战报不存在
    ReportNotExist = 2301,
    --- 战报消耗品同步错误
    ReportConsumeItemSyncError = 2302,

    -- 赛季通行证相关错误码
    --- 未解锁赛季通行证
    NotUnlockSeasonPass = 2351,
    --- 已解锁赛季通行证
    AlreadyUnlockSeasonPass = 2352,
    --- 未到解锁时间
    NotTimeUnlockSeaonPass = 2353,
    --- 已领取奖励
    AlreadyGetReward = 2354,

    ---排行榜系统相关错误码
    --- 排行榜奖励不存在
    RankRewardNotExist = 2401,
    --- 排行榜奖励已领取
    RankRewardAlreadyGet = 2402,
    --- 排行榜类型不存在
    RankTypeNotExist = 2403,
    --- 排行榜数据不存在
    RankDataNotExist = 2404,
    --- 排行榜奖励领取处理中(上一次领取请求尚未完成)
    RankRewardClaiming = 2405,

    --登录排队相关错误码
    --- 登录排队中(非终态): 客户端应展示前方人数并节流重发登录请求查询位置
    LoginQueuing = 2451,
    --- 服务器繁忙(排队已满或排队超时): 客户端应提示稍后重试
    ServerBusy = 2452,
    --- 客户端版本过旧(需重启Steam更新或验证游戏完整性)
    ClientVersionMismatch = 2453,
    --- 协议版本不匹配(需重启Steam更新或验证游戏完整性)
    ProtoVersionMismatch = 2454,
    --- 游戏更新维护中/正在停服
    ServerMaintenance = 2455,

    --天选宝箱相关错误码
    --- 宝匣不存在
    ChosenChestNotFound = 2501,
    --- 宝匣未在售(待上线/已下线)
    ChosenChestNotOnSale = 2502,
    --- 本期已开满(八档集齐)
    ChosenChestAlreadyFinished = 2503,
    --- 令不足(客户端应弹本箱买令页)
    ChosenChestTicketNotEnough = 2504,
    --- 免费令已领取(每箱全期一次)
    ChosenChestGiftAlreadyClaimed = 2505,
    --- 账号等级未达免费领取门槛
    ChosenChestGiftLevelNotEnough = 2506,
    --- 购买令数量非法
    ChosenChestBuyNumInvalid = 2507,

    --灵宠与斗灵台相关错误码(2601..2620)
    --- 灵宠系统未解锁
    GhostNotUnlocked = 2601,
    --- 灵宠不存在(复用现有 Role/Ghost 错误码 GhostNotExist = 1702，避免覆盖旧定义)
    -- GhostNotExist = 2602,
    --- 灵宠已锁定
    GhostLocked = 2603,
    --- 灵宠正在出战中
    GhostInBattle = 2604,
    --- 灵宠处于养灵殿中
    GhostInGallery = 2605,
    --- 灵宠阴寿已耗尽(休眠中)
    GhostZeroLife = 2606,
    --- 灵宠背包已满
    GhostBagFull = 2607,
    --- 灵宠背包容量已达上限
    GhostBagMaxCap = 2608,
    --- 灵宠品阶已达上限
    GhostQualityMax = 2609,
    --- 灵宠技能锁槽超限
    GhostSkillLockLimit = 2610,
    --- 灵宠技能书无效或冲突
    GhostSkillBookInvalid = 2611,
    --- 灵宠封灵魂瓮数据无效
    GhostUrnInvalid = 2612,
    --- 养灵殿席位未解锁或无效
    GhostHallSlotInvalid = 2613,
    --- 养灵殿席位状态冲突
    GhostHallStateConflict = 2614,
    --- 养灵殿夜游尚未完成
    GhostHallPatrolNotDone = 2615,
    --- 养灵殿当日聚阴香已点
    GhostHallIncenseUsed = 2616,
    --- 灵宠昵称非法或过长
    GhostNicknameInvalid = 2617,
    --- 灵宠技能书10合1材料不合法
    GhostBookMergeInvalid = 2618,
    --- 斗灵台未开启(Pet_ArenaEnable=0)
    GhostArenaClosed = 2619,
    --- 斗灵台阵盘校验失败(越界/重叠/非法法物)
    GhostArenaInvalidBoard = 2620,

    --诡域争锋(PVPVE)相关错误码(2701..2715)
    --- 诡域争锋玩法暂未开启或处于熔断维护中
    PvpveClosed = 2701,
    --- 当前不在开放时段内（按 CommonConfig 动态配置，测试期默认全天开放）
    PvpveNotInOpenWindow = 2702,
    --- 小队人数超限（诡域争锋最多 3 人）
    PvpveSquadTooLarge = 2703,
    --- 仅房主可发起诡域争锋匹配
    PvpveNotMaster = 2704,
    --- 已在诡域争锋匹配队列或对局中
    PvpveAlreadyInQueue = 2705,
    --- 不在诡域争锋匹配队列中
    PvpveNotInQueue = 2706,
    --- 当前已进入成局3秒不可取消倒计时
    PvpveCountdownLocked = 2707,
    --- [DEPRECATED] 历史价值门槛错误码（已改为纯品质分池，保留编号防错位）
    PvpveEquipValueInvalid = 2708,
    --- 装备品质不符合当前场次要求（含未穿戴或低于/高于限制）
    PvpveEquipQualityInvalid = 2709,
    --- 穿戴装备存在耐久为0的破损装备，请先修复后再入场
    PvpveEquipDurabilityLow = 2710,
    --- [DEPRECATED] 历史价值门槛错误码（已改为纯品质分池，保留编号防错位）
    PvpveBagValueInvalid = 2711,
    --- 道具栏单件品质超出当前场次上限
    PvpveBagQualityInvalid = 2712,
    --- 门票灵币不足（动态读取 GameChapter 门票配置）
    PvpveTicketNotEnough = 2713,
    --- 账户等级未达到当前场次要求
    PvpveLevelNotEnough = 2714,
    --- 当前并发对局已达熔断上限，请稍后再试
    PvpveConcurrencyLimit = 2715,
}

return ErrorCode
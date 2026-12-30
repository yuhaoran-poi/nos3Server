-- 宗门系统 V4.0 相关枚举定义

local GuildEnum = {
    -- 宗门记录类型
    EGuildRecordType = {
        eRT_None            = 0,
        eRT_Create          = 1,
        eRT_Join            = 2,
        eRT_Quit            = 3,
        eRT_Expel           = 4,
        eRT_Restore         = 5,
        eRT_DutyChange      = 6,
        eRT_Transfer        = 7,
        eRT_AutoTransfer    = 8,
        eRT_Rename          = 9,
        eRT_ChangeBadge     = 10,
        eRT_LevelUp         = 11,
        eRT_Donate          = 12,
        eRT_Dismiss         = 13,
        eRT_ForceRename     = 14,
        eRT_BuildingUpgrade   = 15,
        eRT_NoticeChange      = 16,
        eRT_AssistUpgrade     = 17, -- V9.0: 建筑免费助力
        eRT_JoinSettingChange = 18, -- V9.0: 招新设置变更
        eRT_ReserveDistribute = 19, -- V9.0: 储备金发放
        -- 兼容别名
        eRT_JOIN              = 2,
        eRT_QUIT              = 3,
        eRT_EXPEL             = 4,
    },

    -- 宗门状态
    EGuildStatus = {
        eGS_None    = 0,
        eGS_Normal  = 1, -- 正常运营
        eGS_Destroy = 2, -- 已解散销毁
    },

    -- 宗门职务
    EGuildDuty = {
        eGD_None          = 0,
        eGD_President     = 1, -- 宗主
        eGD_Elder         = 2, -- 长老
        eGD_Disciple      = 3, -- 弟子
        eGD_VicePresident = 4, -- V9.0: 副宗主
    },

    -- V9.0 入宗招新模式
    EGuildJoinMode = {
        Approve = 0, -- 需审批
        Free    = 1, -- 自由加入
        Closed  = 2, -- 关闭招新
    },

    -- 权限位掩码
    EGuildRightBit = {
        eGR_None            = 0,
        eGR_Approve         = 1,  -- Bit0: 审批入宗
        eGR_Invite          = 2,  -- Bit1: 好友邀请
        eGR_Expel           = 4,  -- Bit2: 移除普通弟子
        eGR_UpgradeBuilding = 8,  -- Bit3: 升级优先修建建筑
        eGR_Notice          = 16, -- Bit4: 修改宗门公告
        eGR_WarCommand      = 32, -- Bit5: 二期三宗战场指挥
    },

    -- 宗门建筑类型 (V12.6: 1山门大殿 2百宝阁 3聚义堂 4鉴宝斋 5灵签阁)
    EGuildBuildingType = {
        eGB_None               = 0,
        eGB_MainHall           = 1, -- 山门大殿 (1..20)
        eGB_Treasure           = 2, -- 百宝阁   (1..20)
        eGB_JuyiHall           = 3, -- 聚义堂   (1..20)
        eGB_AppraisePavilion   = 4, -- 鉴宝斋   (1..20)
        eGB_DivinationPavilion = 5, -- 灵签阁   (1..20)
        -- 兼容别名（仅供 dsnode / GuildWar / 旧逻辑过渡，待 guild.proto 重生成后清理）
        eGB_Library            = 2,
        eGB_Juyi               = 3,
        eGB_DemonTower         = 4,
        eGB_SpiritAltar        = 5,
    },

    -- 捐献轨道
    EGuildDonateType = {
        eDonate_None     = 0,
        eDonate_Material = 1, -- 材料捐献 -> 宗门经验
        eDonate_Coin     = 2, -- 灵币捐献 -> 宗门资金
    },
}

return GuildEnum

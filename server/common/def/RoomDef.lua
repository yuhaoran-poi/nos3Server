local LuaExt = require "common.LuaExt"

local RoomDef = {
    SyncType = {
        ModRoomData = 1,    -- 修改房间信息
        PlayerEnter = 2,    -- 玩家加入
        PlayerExit = 3,     -- 玩家退出
        PlayerKick = 4,     -- 玩家被踢出
        PlayerReady = 5,    -- 玩家改变准备状态
        PlayerApply = 6, -- 有玩家申请加入
        GameStart = 7,   -- 游戏开始
        GameStartFailed = 8, -- 游戏开始失败
        PlayerChangeRoleInfo = 9, -- 玩家变更出战角色
        PlayerSwitchCity = 10,    -- 玩家切换主城
        GameEnd = 11,             -- 游戏结束
        PlayerEarlyRetreat = 12,  -- 玩家提前退出
        PlayerChangeModeMonsterTags = 13, -- 玩家变更模式怪物词条
        MasterChange = 14, -- 房主变更
        PlayerChangeAccountExp = 15, -- 玩家变更账号经验
        IdleWarning = 16, -- 挂机/未准备/房主离线预警(countdown_sec=0表示取消预警)
        SystemAutoKick = 17, -- 系统自动移出(房主挂机/单人房解散/队员未准备/离线超时)
    },
    IdleReason = {
        MasterAllReady = 1, -- 全员就绪但房主未开局
        MasterNoAction = 2, -- 房主长时间无操作
        SoloTimeout    = 3, -- 单人房/私密房超时解散
        MemberUnready  = 4, -- 队员长时间未准备
        OfflineTimeout = 5, -- 离线超时移出
    },
    GameMode = {
        STORY_MODE = 1,
        GHOST_GATE_MODE = 2,
        BOSS_MODE = 3,
        TOWER_MODE = 4,
        GUILD_BOSS_MODE = 5,
        PVPVE_MODE = 6,
    },
}

local defaultPBRoomSearchInfo = {
    roomid = 0,
    chapter = 0,
    difficulty = 0,
    playercnt = 0,
    master_id = 0,
    master_name = "",
    is_open = 0,
    needcheck = 0,
    needpwd = 0,
    describe = "",
    guild_id = 0,
}

local defaultPBRoomInfo = {
    roomid = 0,
    is_open = 0,
    needcheck = 0,
    needpwd = 0,
    pwd = "",
    chapter = 0,
    difficulty = 0,
    state = 0,
    describe = "",
    map_id = 0,
    boss_id = 0,
    master_id = 0,
    master_name = "",
    ds_address = "",
    ds_ip = "",
    last_start_is_open = 0,
    use_tags = 1,
    guild_id = 0,
    -- 卡死房间自愈巡检时间戳与开局防重入标记(PBRoomInfo经LuaExt.const只读保护, 新增key会触发
    -- __newindex报错, 必须在模板中预置; 0=未打点)
    start_ts = 0,     -- 本局开局时刻
    ds_notify_ts = 0, -- DS地址下发给玩家的时刻
    pre_start = 0,    -- 预开局防重入时间戳
}

local defaultPBRoomWholeInfo = {
    room_data = LuaExt.const(table.copy(defaultPBRoomInfo)),
    master_id = 0,
    master_name = "",
    players = {},
    apply_list = {},
    invite_list = {},
    -- 房间解散运行态标记(PBRoomWholeInfo经LuaExt.const只读保护, 必须预置避免__index/__newindex抛错)
    is_dissolved = false,
}

---@return PBRoomSearchInfo
function RoomDef.newRoomSearchInfo()
    return LuaExt.const(table.copy(defaultPBRoomSearchInfo))
end

---@return PBRoomInfo
function RoomDef.newRoomInfo()
    return LuaExt.const(table.copy(defaultPBRoomInfo))
end

---@return PBRoomWholeInfo
function RoomDef.newRoomWholeInfo()
    return LuaExt.const(table.copy(defaultPBRoomWholeInfo))
end

function RoomDef.GetModeIdFromChapterId(chapter_id)
    if chapter_id >= 1 and chapter_id <= 1000 then
        return RoomDef.GameMode.STORY_MODE
    elseif chapter_id >= 1001 and chapter_id <= 2000 then
        return RoomDef.GameMode.GHOST_GATE_MODE
    elseif chapter_id >= 2001 and chapter_id <= 3000 then
        return RoomDef.GameMode.BOSS_MODE
    elseif chapter_id >= 3001 and chapter_id <= 4000 then
        return RoomDef.GameMode.TOWER_MODE
    elseif chapter_id >= 4001 and chapter_id <= 5000 then
        return RoomDef.GameMode.GUILD_BOSS_MODE
    elseif chapter_id >= 5001 and chapter_id <= 6000 then
        return RoomDef.GameMode.PVPVE_MODE
    else
        return 0
    end
end

return RoomDef

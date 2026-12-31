local moon = require("moon")
local datetime = require("moon.datetime")
local common = require("common")
local clusterd = require("cluster")
local json = require "json"
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg
local Database = common.Database
local protocol = common.protocol
local ErrorCode = common.ErrorCode
local UserAttrDef = require("common.def.UserAttrDef")
local RoleDef = require("common.def.RoleDef")
local GhostDef = require("common.def.GhostDef")
local BagDef = require("common.def.BagDef")
local ProtoEnum = require("tools.ProtoEnum")
local UserAttrLogic = require("common.logic.UserAttrLogic")
local CommonCfgDef = require("common.def.CommonCfgDef")
local ItemDefine = require("common.logic.ItemDefine")
local ItemDef = require("common.def.ItemDef")
local ChatLogic = require("common.logic.ChatLogic")
local MissionDef = require("common.def.MissionDef")
local RoomDef = require("common.def.RoomDef")

---@type user_context
local context = ...
local scripts = context.scripts

local state = { ---内存中的状态
    online = false,
    ismatching = false
}

local MAX_NICK_LEN = 10              -- 昵称最大长度(字符数, utf8)
local FORCE_NICK_PREFIX = "违规昵称"  -- 强制整改昵称前缀, 玩家不可主动使用

local simple_fields = {
    ProtoEnum.UserAttrType.uid,
    ProtoEnum.UserAttrType.nick_name,
    ProtoEnum.UserAttrType.head_icon,
    ProtoEnum.UserAttrType.sex,
    ProtoEnum.UserAttrType.head_frame,
    ProtoEnum.UserAttrType.account_exp,
    ProtoEnum.UserAttrType.guild_id,
    ProtoEnum.UserAttrType.guild_name,
    ProtoEnum.UserAttrType.guild_badge_char,
    ProtoEnum.UserAttrType.guild_duty,
    ProtoEnum.UserAttrType.guild_show_uid,
    ProtoEnum.UserAttrType.guild_badge_frame_id,
    ProtoEnum.UserAttrType.cur_show_role,
    ProtoEnum.UserAttrType.title,
    ProtoEnum.UserAttrType.player_flag,
    ProtoEnum.UserAttrType.is_online,
    ProtoEnum.UserAttrType.battle_report_ids,
    ProtoEnum.UserAttrType.cur_model_role,
}

local function hasSimpleAttr(user_attr)  
    for _, simple_field in pairs(simple_fields) do
        if user_attr[simple_field] then
            return true
        end
    end

    return false
end

---@class User
local User = {}
function User.Load(req)
    local function fn()
        -- 防丢档: 登录加载失败标记。任一模块 LoadXxx 时数据库查询失败会置位,
        -- 由检查点0/1/2统一中止登录(return false -> Auth 2002), 绝不让失败结果
        -- 流入"无数据 -> 新号初始化"分支覆盖真实存档
        context.db_init_failed = nil

        -- 向Usermgr申请是否允许登录
        local res, mgr_err = clusterd.call(3999, "usermgr", "Usermgr.ApplyLogin",
            { uid = req.uid, nid = moon.env("NODE"), addr_user = req.addr_user })

        if res.error ~= "success" then
            moon.error(string.format("User.Load res = %s", json.pretty_encode(res)))
            return false
        end

        local data = scripts.UserModel.Get()
        if data then
            --moon.error(string.format("User.Load return data = %s", json.pretty_encode(data)))
            return data
        end
        
        -- 加载GameCfg
        GameCfg.Load()

        ---加载UserAttr数据
        local db_user_attr, err = Database.loaduser_attr(context.addr_db_user, req.uid)
        -- 检查点0: 查询失败不是"无数据", 绝不能落入下方 isnew 分支
        if err then
            moon.error(string.format("User.Load abort, loaduser_attr failed (%s): %s, uid = %d",
                tostring(err.code), tostring(err.message), req.uid))
            return false
        end
        if db_user_attr then
            data = {
                user_id = db_user_attr.uid,
                authkey = req.plateform_id,
                user_attr = db_user_attr, -- 取出结果集第一条记录
            }
        end

        local isnew = false
        if not data then
            if req.pull then
                return false
            end

            isnew = true
            --数据库中不存在则视为新用户初始化
            data = {
                authkey = req.plateform_id,
                user_id = req.uid,
                user_attr = UserAttrDef.newUserAttr(),
            }
            data.user_attr.uid = data.user_id
            data.user_attr.plateform_id = data.authkey
            -- data.user_attr.nick_name = data.name or data.authkey
            data.user_attr.account_create_time = moon.time()
        end
        -- data.user_attr.online_time = moon.time()
        data.user_attr.is_online = UserAttrDef.ONLINE_STATE.ONLINE

        scripts.UserModel.Create(data)
        context.uid = req.uid
        context.net_id = req.net_id
        -- moon.warn(string.format("User.Load context.net_id = %d", context.net_id))

        if isnew then
            ---根据初始化表进行user_attr初始化
            local init_cfg = GameCfg.Init[1]
            if not init_cfg then
                return false
            end

            ---存储UserAttr数据
            local user_attr = scripts.UserModel.MutGetUserAttr()
            user_attr.head_icon = init_cfg.head
            user_attr.head_frame = init_cfg.head_box
            user_attr.account_exp = init_cfg.exp
            user_attr.title = init_cfg.title
        end

        ---初始化自己数据
        context.batch_invoke_throw("Init", isnew)

        -- 检查点1: Init 链上查询失败 -> 不进入 Start(Start 里的快照写如 SaveMailsNow
        -- 不能把空数据写库), 直接中止登录
        if context.db_init_failed then
            local qerr = context.db_init_failed
            if qerr and qerr.code and qerr.message then
                moon.error(string.format("User.Load abort, init query failed (%s): %s, uid = %d",
                    tostring(qerr.code), tostring(qerr.message), req.uid))
            else
                moon.error(string.format("User.Load abort, init query failed, uid = %d", req.uid))
            end
            return false
        end

        ---初始化互相引用的数据
        context.batch_invoke_throw("Start", isnew)

        -- 检查点2: Start 链上查询失败 -> 中止登录, 下方 redis/昵称写与 SaveRun 均不执行
        if context.db_init_failed then
            local qerr = context.db_init_failed
            moon.error(string.format("User.Load abort, start query failed (%s): %s, uid = %d",
                tostring(qerr.code), tostring(qerr.message), req.uid))
            return false
        end
        -- ---加载道具图鉴数据
        -- local image_res = scripts.ItemImage.Start()
        -- if image_res.code ~= ErrorCode.None then
        --     return false
        -- end
        -- ---加载背包数据
        -- scripts.Bag.Start()
        -- ---加载角色数据
        -- local role_res = scripts.Role.Start()
        -- if role_res.code ~= ErrorCode.None then
        --     return false
        -- end
        -- ---加载鬼宠数据
        -- local ghost_res = scripts.Ghost.Start()
        -- if ghost_res.code ~= ErrorCode.None then
        --     return false
        -- end

        local now_attr = scripts.UserModel.MutGetUserAttr()
        -- 同步is_demo
        if req.is_demo and req.is_demo ~= now_attr.is_demo then
            now_attr.is_demo = req.is_demo
        end
        -- 同步ban_trade_ts
        if req.ban_trade_ts and req.ban_trade_ts ~= now_attr.ban_trade_ts then
            now_attr.ban_trade_ts = req.ban_trade_ts
        end
        -- 同步ban_auction_ts
        if req.ban_auction_ts and req.ban_auction_ts ~= now_attr.ban_auction_ts then
            now_attr.ban_auction_ts = req.ban_auction_ts
        end
        -- 同步后台禁言状态(ban_chat_ts): 以后台落库字段为权威，确保离线解禁/缩短时长后重登立即生效
        context.gm_ban_chat_ts = tonumber(req.ban_chat_ts) or 0
        local login_now_ts = moon.time()
        if context.gm_ban_chat_ts > login_now_ts then
            now_attr.chat_ban = true
            now_attr.chat_ban_time = context.gm_ban_chat_ts
        else
            -- 无有效后台禁言时：仅保留仍在有效期内且不超过防刷临时禁言上限的临时禁言，清除离线已解禁/过期的后台禁言残留
            local temp_ban_cap = 60
            if GameCfg.ChatChannelConfig and GameCfg.ChatChannelConfig[5] then
                temp_ban_cap = tonumber(GameCfg.ChatChannelConfig[5].value) or 60
            end
            if now_attr.chat_ban then
                local remain = (now_attr.chat_ban_time or 0) - login_now_ts
                if remain <= 0 or remain > temp_ban_cap then
                    now_attr.chat_ban = false
                    now_attr.chat_ban_time = 0
                end
            else
                now_attr.chat_ban_time = 0
            end
        end

        -- 强制整改超长昵称: 长度>10字符改为"违规昵称"+uid
        -- (该前缀玩家不可主动取, 见PBModNickNameReqCmd; 下方updateusernickname会随之落库)
        local old_nick = now_attr.nick_name
        if old_nick and old_nick ~= "" then
            local nick_len = utf8.len(old_nick)
            if (not nick_len or nick_len > MAX_NICK_LEN)
                and old_nick:sub(1, #FORCE_NICK_PREFIX) ~= FORCE_NICK_PREFIX then
                local new_nick = FORCE_NICK_PREFIX .. tostring(context.uid)
                now_attr.nick_name = new_nick
                Database.RedisDelNick(context.addr_db_redis, old_nick)
                Database.RedisSetNick(context.addr_db_redis, new_nick, context.uid)
                moon.warn(string.format("ForceRename oversize nick, uid=%d old_len=%s new_nick=%s",
                    context.uid, tostring(nick_len), new_nick))
            end
        end

        -- 同步到redis
        local to_redis_data = scripts.UserModel.GetUserAttr()
        Database.RedisSetUserAttr(context.addr_db_redis, context.uid, to_redis_data)

        local simple_attr = User.GetUserSimpleData()
        --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        local simple_to_redis = {}
        simple_to_redis[context.uid] = simple_attr
        Database.RedisSetSimpleUserAttr(context.addr_db_redis, simple_to_redis)
        --local user_attr_res = User.LoadUserAttr()
        --if user_attr_res.code ~= ErrorCode.None then
        --    return false
        --end
        -- 更新用户昵称
        Database.updateusernickname(context.addr_db_user, context.uid, simple_attr[ProtoEnum.UserAttrType.nick_name] or "")

        scripts.UserModel.SaveRun()

        return data
    end

    local ok, res = xpcall(fn, debug.traceback, req)
    if not ok or not res then
        return false, res
    end

    if not res then
        local errmsg = string.format("user init failed, can not find user %d", req.uid)
        moon.error(errmsg)
        return false, errmsg
    end
    return true
end

function User.QueryUserAttr(fields)
    local DB = scripts.UserModel.Get()

    if not DB or not DB.user_attr or table.size(DB.user_attr) <= 0 then
        --内存中不存在则查询数据库
        local user_attr = Database.RedisGetUserAttr(context.addr_db_redis, context.uid, fields)
        if not user_attr or table.size(user_attr) <= 0 then
            local db_data = Database.loaduser_attr(context.addr_db_user, context.uid)
            if not db_data then
                return { code = ErrorCode.ServerInternalError, error = "no user_attr" }
            else
                local res_attr = {}
                if type(fields) == "table" then
                    for _, field in pairs(fields) do
                        if db_data[field] then
                            res_attr[field] = db_data[field]
                        end
                    end
                else
                    res_attr = db_data
                end
                
                return { code = ErrorCode.None, error = "success", user_attr = res_attr }
            end
        else
            return { code = ErrorCode.None, error = "success", user_attr = user_attr }
        end
    else
        local res_attr = {}
        if type(fields) == "table" then
            for _, field in pairs(fields) do
                if DB.user_attr[field] then
                    res_attr[field] = DB.user_attr[field]
                end
            end
        else
            res_attr = DB.user_attr
        end
        return { code = ErrorCode.None, error = "success", user_attr = res_attr }
    end
end

function User.SetUserAttr(user_attr, sync_client)
    moon.warn(string.format("user_attr res = %s", json.pretty_encode(user_attr)))
    moon.warn("sync_client = ", sync_client)
    if not user_attr or type(user_attr) ~= "table" or table.size(user_attr) <= 0 then
        moon.error("user_attr is nil or not table or size <= 0")
        return false
    end

    local t = {}
    local db_user_attr = scripts.UserModel.MutGetUserAttr()
    -- 同步到内存
    for field, value in pairs(user_attr) do
        if user_attr[field] ~= nil then
            db_user_attr[field] = value
            t[field] = value
        end
    end
    -- 同步到redis
    Database.RedisSetUserAttr(context.addr_db_redis, context.uid, t)
    if hasSimpleAttr(t) then
        local simple_attr = {}
        for _, field in pairs(simple_fields) do
            if db_user_attr[field] then
                simple_attr[field] = db_user_attr[field]
            end
        end

        local simple_to_redis = {}
        simple_to_redis[context.uid] = simple_attr
        Database.RedisSetSimpleUserAttr(context.addr_db_redis, simple_to_redis)
    end

    ----local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- 同步到客户端
    if sync_client then
        local msg_data = {
            attr = t
        }
        moon.warn(string.format("msg_data res = %s", json.pretty_encode(msg_data)))
        context.S2C(context.net_id, CmdCode["PBUserAttrSyncCmd"], msg_data, 0)
    end
end

function User.GetOnlineUserAttr(fields)
    local db_user_attr = scripts.UserModel.GetUserAttr()
    local user_attr = {}
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if type(fields) == "table" then
        for _, field in pairs(fields) do
            if db_user_attr[field] then
                user_attr[field] = db_user_attr[field]
            end
        end
    else
        -- 取全数据
        return db_user_attr
    end
    return user_attr
end

function User.GetLastFreshModeTime()
    local db_user_attr = scripts.UserModel.GetUserAttr()
    if not db_user_attr then
        return -1
    end

    if db_user_attr.last_fresh_mode_ts then
        return db_user_attr.last_fresh_mode_ts
    else
        return 0
    end
end

-- 精力最后每日恢复时间(-1=attr未加载, 0=从未恢复过)
function User.GetLastEnergyFreshTime()
    local db_user_attr = scripts.UserModel.GetUserAttr()
    if not db_user_attr then
        return -1
    end

    if db_user_attr.last_energy_fresh_ts then
        return db_user_attr.last_energy_fresh_ts
    else
        return 0
    end
end

function User.GetNowLevel()
    local db_user_attr = scripts.UserModel.GetUserAttr()
    if not db_user_attr then
        return -1
    end

    if db_user_attr.account_level then
        return db_user_attr.account_level
    else
        return 0
    end
end

function User.GetNowExp()
    local db_user_attr = scripts.UserModel.GetUserAttr()
    if not db_user_attr then
        return -1
    end

    if db_user_attr.account_exp then
        return db_user_attr.account_exp
    else
        return 0
    end
end

function User.GetLastOnlineTime()
    local db_user_attr = scripts.UserModel.GetUserAttr()
    if not db_user_attr then
        return -1
    end

    if db_user_attr.online_time then
        return db_user_attr.online_time
    else
        return 0
    end
end

function User.GetUserSimpleData()
    local simple_data = User.GetOnlineUserAttr(simple_fields)

    return simple_data
end

function User.GetUsrRoomBriefData()
    local room_member_fields = {
        ProtoEnum.UserAttrType.uid,
        ProtoEnum.UserAttrType.nick_name,
        ProtoEnum.UserAttrType.head_icon,
        ProtoEnum.UserAttrType.sex,
        ProtoEnum.UserAttrType.head_frame,
        ProtoEnum.UserAttrType.grade_show_info,
        ProtoEnum.UserAttrType.guild_id,
        ProtoEnum.UserAttrType.guild_name,
        ProtoEnum.UserAttrType.guild_badge_char,
        ProtoEnum.UserAttrType.guild_duty,
        ProtoEnum.UserAttrType.guild_show_uid,
        ProtoEnum.UserAttrType.guild_badge_frame_id,
        ProtoEnum.UserAttrType.cur_show_role,
        ProtoEnum.UserAttrType.title,
        ProtoEnum.UserAttrType.player_flag,
        ProtoEnum.UserAttrType.cur_show_ghost,
        ProtoEnum.UserAttrType.cur_model_role,
        ProtoEnum.UserAttrType.account_exp,
    }
    local room_member_data = User.GetOnlineUserAttr(room_member_fields)
    if room_member_data and room_member_data.cur_show_role
        and room_member_data.cur_show_role.config_id
        and room_member_data.cur_show_role.config_id > 0 then
        local role_data = scripts.Role.GetRoleInfo(room_member_data.cur_show_role.config_id)
        if role_data then
            local show_role = table.copy(room_member_data.cur_show_role, true)
            show_role.star_level = role_data.star_level or 0
            room_member_data.cur_show_role = show_role
        end
    end

    return room_member_data
end

function User.GetUserDetails()
    local details_fields = {
        ProtoEnum.UserAttrType.uid,
        ProtoEnum.UserAttrType.nick_name,
        ProtoEnum.UserAttrType.head_icon,
        ProtoEnum.UserAttrType.sex,
        ProtoEnum.UserAttrType.head_frame,
        ProtoEnum.UserAttrType.grade_show_info,
        ProtoEnum.UserAttrType.guild_id,
        ProtoEnum.UserAttrType.guild_name,
        ProtoEnum.UserAttrType.guild_badge_char,
        ProtoEnum.UserAttrType.guild_duty,
        ProtoEnum.UserAttrType.guild_show_uid,
        ProtoEnum.UserAttrType.guild_badge_frame_id,
        ProtoEnum.UserAttrType.cur_show_role,
        ProtoEnum.UserAttrType.title,
        ProtoEnum.UserAttrType.player_flag,
        ProtoEnum.UserAttrType.cur_show_ghost,
        ProtoEnum.UserAttrType.cur_model_role,
        ProtoEnum.UserAttrType.account_exp,
        ProtoEnum.UserAttrType.battle_report_ids,
    }
    local details_data = User.GetOnlineUserAttr(details_fields)
    local role_data = scripts.Role.GetRoleInfo(details_data.cur_show_role.config_id)
    local ghost_bundle = scripts.Ghost.GetBattleGhostInfo()
    local ghost_data = ghost_bundle and ghost_bundle.battle_ghost or nil
    local grade_show_infos = scripts.Grade.GetGradeShowInfos()
    local model_role_data = scripts.Role.GetRoleInfo(details_data.cur_model_role.config_id)
    local res = scripts.Bag.GetBagdata({ BagDef.BagType.Consume })
    local other_images_data = scripts.ItemImage.OtherGetImagesData()
    local showcase_result = scripts.AntiqueShowcase.GetAntiqueShowcaseInfo()
    local aweItems_result = scripts.AweItem.GetAweItemsInfo()
    local season_data = scripts.UserModel.GetSeasons()
    local gods_data = scripts.UserModel.GetGods()
    return {
        user_attr = details_data,
        role_data = role_data,
        ghost_data = ghost_data,
        grade_show_infos = grade_show_infos,
        consume_bag_data = res.bag_datas[BagDef.BagType.Consume] or {},
        model_role_data = model_role_data,
        show_images_data = other_images_data,
        antique_showcase_data = showcase_result.antique_showcase_data,
        aweitems_data = aweItems_result,
        season_data = season_data,
        gods_data = gods_data,
    }
end

function User.Login(req)
    if req.pull then --服务器主动拉起玩家
        return scripts.UserModel.Get().authkey
    end
    if type(req.addr) == "string" and req.addr ~= "" then
        local ip = req.addr:match("^%[([^%]]+)%]") or req.addr:match("^([^:]+)")
        if ip and ip ~= "" then
            context.client_ip = ip
        end
    end
    if state.online then
        context.batch_invoke("Offline")
    end
    context.batch_invoke("Online")
    return scripts.UserModel.Get().authkey
end

function User.Logout()
    context.batch_invoke("Offline")
    return true
end

function User.InitCheckData()
    scripts.Mission.CheckNewMissions()
    User.CheckAccountLevel()
    User.NotifyGameSettle()
    User.NotifyGameReturnItems()
    if scripts.PvpveMatch and scripts.PvpveMatch.ClaimPendingRefunds then
        scripts.PvpveMatch.ClaimPendingRefunds()
    end
    if scripts.PvpveMatch and scripts.PvpveMatch.RestoreSessionState then
        scripts.PvpveMatch.RestoreSessionState()
    end
    -- test
    scripts.Bill.CheckDLC()
    -- 注: 聊天历史消息推送在ChatProxy.Online(客户端Login的Online批次)触发,
    -- 此处(Auth.BindUser后立即执行)chat_online未置位, 推早了永远不生效
end

function User.Init()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    --GameCfg.Load()
    -- 返还邮件配置自检: DungeonAwardEmailId缺失或对应邮件未激活时, ds道具返还会持续失败回推积压, 启动即告警
    local mail_id_cfg = CommonCfgDef.getConf("DungeonAwardEmailId")
    if not mail_id_cfg then
        moon.error("User.Init err: DungeonAwardEmailId cfg missing, ds return items will keep failing")
    else
        local mail_cfg = GameCfg.ImmediatelyEmailTemplateConfig[mail_id_cfg.value]
        if not mail_cfg or mail_cfg.is_active == 0 then
            moon.error("User.Init err: return-mail config not active, id=", mail_id_cfg.value)
        end
    end

    -- 合成溢出补发邮件配置自检
    local composite_mail_cfg = CommonCfgDef.getConf("CompositeOverflowMail")
    if not composite_mail_cfg then
        moon.error("User.Init err: CompositeOverflowMail cfg missing, composite overflow mail will fail")
    else
        local mail_cfg = GameCfg.ImmediatelyEmailTemplateConfig[composite_mail_cfg.value]
        if not mail_cfg or mail_cfg.is_active == 0 then
            moon.error("User.Init err: composite overflow mail config not active, id=", composite_mail_cfg.value)
        end
    end
end

function User.Start()

end

function User.Online()
    state.online = true
    scripts.UserModel.MutGet().logintime = moon.time()

    moon.info(string.format("[User] Online: player logged in, uid=%d nowTime=%d", context.uid, moon.time()))
    -- 排行榜奖励改为玩家主动领取(PBRankGetRewardReqCmd), 不再登录后自动检查/邮件发放.
    -- 保留 CheckUnclaimedRankRewards/StartDailyCheck 方法定义备用, 此处不触发.
    -- moon.async(function()
    --     moon.sleep(30000)
    --     User.CheckUnclaimedRankRewards()
    --     User.StartDailyCheck()
    -- end)
end

function User.StartDailyCheck()
    moon.async(function()
        while state.online do
            local now = moon.time()
            local now_beijing = now + 8 * 3600
            local next_midnight_beijing = math.floor(now_beijing / 86400) * 86400 + 86400
            local sleep_seconds = next_midnight_beijing - 8 * 3600 - now

            moon.info(string.format("[User] StartDailyCheck: waiting until Beijing midnight, uid=%d, sleep_seconds=%d", context.uid, sleep_seconds))
            moon.sleep(sleep_seconds * 1000)

            moon.info(string.format("[User] StartDailyCheck: midnight passed, waiting 60s for rank settlement, uid=%d", context.uid))
            moon.sleep(60000)

            if state.online then
                moon.info(string.format("[User] StartDailyCheck: calling CheckUnclaimedRankRewards for uid=%d", context.uid))
                User.CheckUnclaimedRankRewards()
            end
        end
    end)
end

function User.CheckUnclaimedRankRewards()
    -- 旧榜未领奖补发(走邮件)已删除: 旧14榜下线, 新三榜为点领直入背包
end

-- 给在线玩家发送排行榜奖励邮件（由排行榜服务调用）
function User.SendRankRewardMail(msg)
    moon.info(string.format("[User] SendRankRewardMail called: msg=%s", json.encode(msg)))
    local uid = msg.uid
    local title = msg.title
    local content = msg.content
    local items = msg.items
    local rank_type = msg.rank_type
    local period = msg.period

    if context.uid ~= uid then
        moon.error(string.format("[User] SendRankRewardMail: uid mismatch, current=%d, target=%d", context.uid, uid))
        return false
    end

    local items_simple = {}
    local coins = {}
    for config_id, item_data in pairs(items) do
        if config_id >= ItemDefine.Coin.start and config_id <= ItemDefine.Coin.End then
            coins[config_id] = item_data
        else
            items_simple[config_id] = item_data
        end
    end

    local mail_ret = scripts.Mail.RecvImmediateMail(2000022, items_simple, {}, coins, {})
    if mail_ret then
        moon.info(string.format("[User] SendRankRewardMail: mail sent to player %d", uid))
    else
        moon.error(string.format("[User] SendRankRewardMail: failed to send mail to player %d", uid))
    end

    return true
end

function User.Offline()
    if not state.online then
        return
    end

    print(context.uid, "offline")
    state.online = false

    if state.ismatching then
        state.ismatching = false
        moon.send("lua", context.addr_center, "Center.UnMatch", context.uid)
    end
end

function User.ExitPlayDs()
    if not context.play_ds_node
        or not context.play_ds_node.ds_node or context.play_ds_node.ds_node == 0
        or not context.play_ds_node.ds_addr or context.play_ds_node.ds_addr == 0 then
        return
    end

    local mine_node = math.tointeger(moon.env("NODE"))
    if mine_node == context.play_ds_node.ds_node then
        moon.send("lua", context.play_ds_node.ds_addr, "DsNode.ExitPlayDs", context.uid)
    else
        clusterd.send(context.play_ds_node.ds_node, context.play_ds_node.ds_addr, "DsNode.ExitPlayDs", context.uid)
    end

    context.play_ds_node = nil
end

function User.InPlay(msg)
    moon.warn("User.InPlay roomid = ", msg.roomid)
    local is_pvpve = msg.roomid and msg.roomid >= 100000001
    if is_pvpve then
        if not context.match_id or context.match_id ~= msg.roomid then
            moon.error("User.InPlay match_id not match, roomid = ", msg.roomid)
            return
        end
    elseif not context.roomid or context.roomid ~= msg.roomid then
        moon.error("User.InPlay roomid not match, roomid = ", msg.roomid)
        return
    end
    if msg.ds_node and msg.ds_node ~= 0
        and msg.ds_addr and msg.ds_addr ~= 0 then
        context.play_ds_node = {
            ds_node = msg.ds_node,
            ds_addr = msg.ds_addr,
        }
    end
    local cur_attr = scripts.UserModel and scripts.UserModel.GetUserAttr and scripts.UserModel.GetUserAttr() or nil
    local was_in_game = cur_attr and cur_attr.is_online == UserAttrDef.ONLINE_STATE.IN_GAME
    -- 同步游戏中状态到redis
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_GAME
    User.SetUserAttr(update_user_attr, true)
    -- 同步游戏中状态到好友（幂等避免重复广播）
    if not was_in_game then
        scripts.Friend.InGame()
    end
end

function User.OutPlay(out_data)
    moon.warn("User.OutPlay roomid = ", out_data.roomid)
    local is_pvpve = out_data.roomid and out_data.roomid >= 100000001
    if is_pvpve then
        if not context.match_id or context.match_id ~= out_data.roomid then
            moon.error("User.OutPlay match_id not match, roomid = ", out_data.roomid)
            return
        end
        User.ExitPlayDs()
        -- 临时断线离场（need_settle == 0 -> is_early_retreat == false）：保留 match_id 与装备锁以便重连 DS
        if out_data.is_early_retreat == false then
            return
        end
        context.match_id = nil
        context.pvpve_squad_id = nil
        context.pvpve_locked = nil
        context.lock_item_role = 0
        if context.pvpve_implicit_room then
            context.pvpve_implicit_room = nil
            context.roomid = nil
        elseif context.roomid and context.roomid > 0 then
            clusterd.send(3999, "roommgr", "Roommgr.EarlyRetreat", { roomid = context.roomid, uid = context.uid })
        end

        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.is_online] = context.roomid and UserAttrDef.ONLINE_STATE.IN_ROOM or UserAttrDef.ONLINE_STATE.ONLINE
        User.SetUserAttr(update_user_attr, true)
        if context.roomid then
            scripts.Friend.InRoom()
        else
            scripts.Friend.Online()
        end
        return
    end
    if not context.roomid or context.roomid ~= out_data.roomid then
        moon.error("User.OutPlay roomid not match, roomid = ", out_data.roomid)
        return
    end
    -- 退出游戏中的副本ds(如果有的话)
    User.ExitPlayDs()

    local query_user_attr = {}
    table.insert(query_user_attr, ProtoEnum.UserAttrType.is_online)
    local query_res = User.QueryUserAttr(query_user_attr)

    if out_data.need_exit_room then
        clusterd.send(3999, "roommgr", "Roommgr.ExitRoom",
            { uid = context.uid, roomid = context.roomid, is_force = true })
        context.roomid = nil
        context.lock_item_role = 0

        -- 同步退出房间状态
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.ONLINE
        User.SetUserAttr(update_user_attr, true)
        -- 同步离开游戏中状态到好友 置为ONLINE
        scripts.Friend.Online()

        -- 退出队伍频道
        local chat_ret = ChatLogic.LeaveRoomChannel(out_data.roomid, context.uid)
        if chat_ret.code ~= ErrorCode.None then
            moon.error(string.format("LeaveRoomChannel uid:%d, roomid:%d, code:%d, error:%s", context.uid,
                out_data.roomid,
                chat_ret.code, chat_ret.error))
        end
    else
        if out_data.is_early_retreat then
            -- 处理提前撤离玩家
            clusterd.send(3999, "roommgr", "Roommgr.EarlyRetreat", { uid = context.uid, roomid = context.roomid })
        end

        if query_res.user_attr[ProtoEnum.UserAttrType.is_online] == UserAttrDef.ONLINE_STATE.IN_GAME then
            -- 同步离开游戏中状态到redis
            local update_user_attr = {}
            update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.IN_ROOM
            User.SetUserAttr(update_user_attr, true)
            -- 同步离开游戏中状态到好友 置为IN_ROOM
            scripts.Friend.InRoom()
        end
    end
    
    -- if out_data.need_settle and out_data.need_settle == 1 and out_data.player_settle then
    --     -- scripts.Room.GameSettle(out_data.player_settle)
    -- end
end

function User.NotifyGameSettle()
    while true do
        local settle_info = Database.BattleListPopLeft(context.addr_db_redis, Database.GetBattleSettleKey(), context.uid)
        if settle_info then
            scripts.Room.GameSettle(settle_info)
            if settle_info.ghost_change and scripts.Ghost and scripts.Ghost.ApplyBattleSettle then
                scripts.Ghost.ApplyBattleSettle(settle_info.ghost_change)
            end
        else
            break
        end
    end
end

-- GM/测试: 往结算队列塞一条带宝箱的伪造结算(配合 GM test_settle 触发完整 GameSettle 链路)
function User.GMPushTestSettle(config_id)
    config_id = math.tointeger(config_id) or 0
    local settle_info = {
        reward_boxs = { { config_id = config_id, item_count = 1 } },
    }
    Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleSettleKey(), context.uid, settle_info)
    moon.info(string.format("GMPushTestSettle uid=%d box=%d", context.uid, config_id))
    return true
end

-- GM/测试: 伪造一条通关结算, 产出带章节/难度/胜负的战报(客户端章节解锁判定用)
-- 用法: gm_pass_chapter <uid> <chapter_id> <difficulty> 后执行 test_settle <uid>(或重新登录)消费
-- 刻意不带奖励/段位分/经验/排行榜字段; 正常产生赛季统计、周积分(命中当周池时)、任务埋点(等同真实通关该关)
function User.GMPassChapter(chapter_id, difficulty)
    chapter_id = math.tointeger(chapter_id) or 0
    difficulty = math.tointeger(difficulty) or 0
    if chapter_id <= 0 or difficulty <= 0 then
        return false
    end
    local now_ts = moon.time()
    -- 战报roleid列取当前出战角色(仅回显, 不加经验不加耐久变更)
    local battle_role_id = 0
    local roles = scripts.UserModel.GetRoles()
    if roles and roles.battle_role_id then
        battle_role_id = roles.battle_role_id
    end
    -- 模拟DS的PBGameSettle解码结构: 仅带产战报与章节统计所需的最小字段集
    local settle_info = {
        chapter_id = chapter_id,
        difficulty = difficulty,
        is_complete = 1,              -- 通关(客户端解锁判定的关键标记)
        is_retreat = 0,
        kill_ghost_king = 0,
        booty_value = 0,              -- 必须显式0: Season.AddBattleNum裸算术, nil会崩(proto3解码int64缺省为0)
        start_game_ts = now_ts - 600, -- 模拟10分钟一局
        end_game_ts = now_ts,
        kill_monsters = {},           -- 必须空表: GameSettle统计处无nil防护
        game_missions = {},
        battle_god_ids = {},
        total_open_cnt = {},
        fall_down_cnt = 0,
        game_role_change = { { roleid = battle_role_id } },
        settle_data = json.encode({
            chapter_id = chapter_id,
            difficulty = difficulty,
            is_complete = 1,
            is_retreat = 0,
            start_game_ts = now_ts - 600,
            end_game_ts = now_ts,
            fall_down_cnt = 0,
            kill_monsters = {},
            booty_value = 0,
            damage_value = 0,
            healing_value = 0,
        }),
        settle_simple_data = json.encode({
            chapter_id = chapter_id,
            difficulty = difficulty,
            is_complete = 1,
            start_game_ts = now_ts - 600,
            end_game_ts = now_ts,
        }),
    }
    Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleSettleKey(), context.uid, settle_info)
    moon.info(string.format("GMPassChapter uid=%d chapter=%d difficulty=%d", context.uid, chapter_id, difficulty))
    return true
end

-- GM/测试: 直接把全部章节的通过最高记录填充到指定难度(客户端章节锁解锁用)
-- 走Season记录直写, 不产战报/不触发结算链路/无任务埋点; 客户端重登后拉 PBGetSeasonPlayerReqCmd 生效
-- difficulty缺省5(地狱): 填最高值可同时满足任何"达到X难度"类解锁条件
function User.GMUnlockChapters(difficulty)
    difficulty = math.tointeger(difficulty) or 0
    if difficulty <= 0 then
        difficulty = 5
    end
    local Seasons = scripts.UserModel.GetSeasons()
    if not Seasons then
        return false
    end
    Seasons.story_line_record = Seasons.story_line_record or {}
    Seasons.ghost_gate_record = Seasons.ghost_gate_record or {}
    Seasons.boss_battle_record = Seasons.boss_battle_record or {}
    Seasons.tower_battle_record = Seasons.tower_battle_record or {}

    local cnt = 0
    for _, conf in pairs(GameCfg.GameChapter or {}) do
        local chapterid = conf.chapterid
        if chapterid then
            -- 按模式区间路由到对应record map(与Season.AddBattleNum同口径)
            local record_map = nil
            for _, mode_cfg in pairs(GameCfg.GameMode or {}) do
                if mode_cfg.begin_id <= chapterid and chapterid <= mode_cfg.end_id then
                    if mode_cfg.id == RoomDef.GameMode.STORY_MODE then
                        record_map = Seasons.story_line_record
                    elseif mode_cfg.id == RoomDef.GameMode.GHOST_GATE_MODE then
                        record_map = Seasons.ghost_gate_record
                    elseif mode_cfg.id == RoomDef.GameMode.BOSS_MODE then
                        record_map = Seasons.boss_battle_record
                    elseif mode_cfg.id == RoomDef.GameMode.TOWER_MODE then
                        record_map = Seasons.tower_battle_record
                    end
                    break
                end
            end
            if record_map and (not record_map[chapterid] or record_map[chapterid] < difficulty) then
                record_map[chapterid] = difficulty
                cnt = cnt + 1
            end
        end
    end
    scripts.UserModel.AddDirtyModule("Season")
    moon.info(string.format("GMUnlockChapters uid=%d difficulty=%d updated=%d", context.uid, difficulty, cnt))
    return true
end

function User.NotifyPlayEnd(out_data)
    User.OutPlay(out_data)
    User.NotifyGameSettle()

    local sync_msg = {
        roomid = out_data.roomid,
        sync_type = RoomDef.SyncType.GameEnd,
    }
    scripts.Room.OnRoomInfoSync(sync_msg)
end

function User.NotifyGameReturnItems()
    while true do
        local return_info = Database.BattleListPopLeft(context.addr_db_redis, Database.GetBattleReturnKey(), context.uid)
        if not return_info then
            break
        end
        -- LPOP即删, 发放失败必须回推队尾留待下次登录重试, 否则道具丢失;
        -- break防止同因失败(如邮件配置错误)在同一次循环里反复失败
        local ok, ret = xpcall(scripts.Room.GameReturnItems, debug.traceback, return_info)
        if not ok then
            moon.error("NotifyGameReturnItems xpcall err:", ret)
            ret = false
        end
        if ret ~= true then
            Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleReturnKey(), context.uid, return_info)
            break
        end
    end
end

function User.OnHour()
    -- body
end

function User.OnDay()
    -- body
end

local exit_started = false

function User.Exit()
    -- 幂等保护: QuitOneUser与顶号等路径可能先后触发Exit,
    -- 重复执行会双倍落库与双次NotifyLogout, 第二次直接返回
    if exit_started then
        return true
    end
    exit_started = true
    moon.warn("User.Exit uid = ", context.uid)
    -- 排空在途经济协程（如交易/拍卖/开局门票 RPC 等待中），防止在预扣后尚未发货/退款时
    -- 直接 UserModel.Save() 固化预扣余额并 moon.quit() 导致资损
    if context.drain_econ_lock then
        local drained = context.drain_econ_lock(5000)
        if not drained then
            moon.error(string.format("User.Exit drain_econ_lock timeout uid=%d", context.uid or 0))
        end
    end
    local ok, err = xpcall(scripts.UserModel.Save, debug.traceback)
    if not ok then
        moon.error("user exit save db error", err)
    end

    -- 退出房间
    scripts.Room.ForceExitRoom()
    -- 退出游戏中的副本ds(如果有的话)
    User.ExitPlayDs()

    -- 同步离线状态到redis
    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.OFFLINE
    User.SetUserAttr(update_user_attr, false)

    User.Logout()

    -- 通知usermgr(带addr_user=moon.id: 同节点新旧user服务nid相同,
    -- usermgr凭addr_user识别过期注销, 防止误删新登录的注册)
    local res, err_umg = clusterd.call(3999, "usermgr", "Usermgr.NotifyLogout", { uid = context.uid, nid = moon.env("NODE"), addr_user = moon.id })
    if err_umg then
        moon.error(string.format("User.Exit err_umg = %s", json.pretty_encode(err_umg)))
    end
    if res and res.error ~= "success" then
        moon.error(string.format("User.Exit res = %s", json.pretty_encode(res)))
    end

    moon.quit()
    return true
end

-- function User.C2SUserData()
--     context.S2C(CmdCode.S2CUserData, scripts.UserModel.Get())
-- end

function User.CheckAccountLevel()
    local min_level = 1
    local max_level = table.size(GameCfg.ExperienceLevel)

    local query_user_attr = {}
    table.insert(query_user_attr, ProtoEnum.UserAttrType.account_exp)
    local query_res = User.QueryUserAttr(query_user_attr)
    local now_exp = 0
    if query_res.user_attr[ProtoEnum.UserAttrType.account_exp] then
        now_exp = query_res.user_attr[ProtoEnum.UserAttrType.account_exp]
    end

    local now_level = min_level
    for i = min_level, max_level, 1 do
        local conf_lv = GameCfg.ExperienceLevel[i]
        if not conf_lv then
            break
        end
        if now_exp < conf_lv.level_exp then
            break
        else
            now_level = i
        end
    end

    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.account_level] = now_level
    User.SetUserAttr(update_user_attr, false)
    if scripts.InviteFriend and scripts.InviteFriend.OnAccountLevelUp then
        scripts.InviteFriend.OnAccountLevelUp(now_level)
    end
end

function User.AddAccountExp(add_exp)
    if add_exp == 0 then
        return
    end
    local min_level = 1
    local max_level = table.size(GameCfg.ExperienceLevel)

    local query_user_attr = {}
    table.insert(query_user_attr, ProtoEnum.UserAttrType.account_level)
    table.insert(query_user_attr, ProtoEnum.UserAttrType.account_exp)
    local query_res = User.QueryUserAttr(query_user_attr)
    local now_level = min_level
    if query_res.user_attr[ProtoEnum.UserAttrType.account_level] then
        now_level = query_res.user_attr[ProtoEnum.UserAttrType.account_level]
    end
    local old_level = now_level
    local now_exp = 0
    if query_res.user_attr[ProtoEnum.UserAttrType.account_exp] then
        now_exp = query_res.user_attr[ProtoEnum.UserAttrType.account_exp]
    end
    now_exp = now_exp + add_exp

    -- 经验转换等级
    if add_exp < 0 then
        for i = now_level, min_level, -1 do
            local conf_lv = GameCfg.ExperienceLevel[i]
            if not conf_lv then
                break
            end
            if now_exp >= conf_lv.level_exp then
                now_level = i
                break
            end
        end
    else
        for i = now_level, max_level, 1 do
            local conf_lv = GameCfg.ExperienceLevel[i]
            if not conf_lv then
                break
            end
            if now_exp < conf_lv.level_exp then
                break
            else
                now_level = i
            end
        end
    end
    local new_level = now_level
    if new_level > old_level then
        -- 触发账户等级
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.ACCOUNT_LEVEL, {}, new_level)
        if scripts.InviteFriend and scripts.InviteFriend.OnAccountLevelUp then
            scripts.InviteFriend.OnAccountLevelUp(new_level)
        end
    end

    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.account_level] = now_level
    update_user_attr[ProtoEnum.UserAttrType.account_exp] = now_exp
    -- 玩家榜更新已删除(旧14榜下线)
    User.SetUserAttr(update_user_attr, true)

    scripts.Room.SyncAccountExp(now_exp)
end

function User.GetAccountBuff()
    local query_res = User.QueryUserAttr({ ProtoEnum.UserAttrType.buff_datas })
    if query_res.code ~= ErrorCode.None then
        moon.error("GetAccountBuff failed:", query_res.error)
        return nil, query_res.code
    end

    local buff_datas = query_res.user_attr[ProtoEnum.UserAttrType.buff_datas] or {}
    return buff_datas, ErrorCode.None
end

function User.GMAddAccountExp(add_exp)
    -- GM增加账户经验
    User.AddAccountExp(add_exp)

    return true
end

function User.PBClientGetUsrSimInfoReqCmd(req)
    local simple_data = User.GetUserSimpleData()

    -- local tmp_uids = {}
    -- table.insert(tmp_uids, context.uid)
    -- table.insert(tmp_uids, context.uid + 1)
    -- local user_attr = Database.RedisGetSimpleUserAttr(context.addr_db_redis, tmp_uids)
    
    local ret = {
        code = ErrorCode.None,
        error = "success",
        uid = context.uid,
        info = simple_data,
    }
    -- moon.warn(string.format("PBClientGetUsrSimInfoReqCmd ret = %s", json.pretty_encode(ret)))
    -- moon.warn(string.format("PBClientGetUsrSimInfoReqCmd req.msg_context.stub_id = %d", req.msg_context.stub_id))
    context.S2C(context.net_id, CmdCode["PBClientGetUsrSimInfoRspCmd"], ret, req.msg_context.stub_id)
end

function User.PBClientGetAllUserAttrReqCmd(req)
    local total_attr = User.GetOnlineUserAttr()
    -- moon.warn(string.format("PBClientGetAllUserAttrReqCmd total_attr = %s", json.pretty_encode(total_attr)))
    local ret = {
        code = ErrorCode.None,
        error = "success",
        uid = context.uid,
        info = total_attr,
    }
    context.S2C(context.net_id, CmdCode["PBClientGetAllUserAttrRspCmd"], ret, req.msg_context.stub_id)
end

function User.C2SPing(req)
    req.stime = moon.time()
    context.S2C(CmdCode.S2CPong, req)
end

function User.RecoverGameModeItem(recover_list)
    local add_items, add_coins = {}, {}
    local ok = ItemDefine.GetItemsFromCfg(recover_list, 1, false, add_items, add_coins)
    if not ok then
        return false
    end
    local stack_items, unstack_items, deal_coins = {}, {}, {}
    ok = ItemDefine.GetItemDataFromIdCount(add_items, add_coins, stack_items, unstack_items, deal_coins)
    if not ok then
        return false
    end

    local bag_change_log = {}
    if table.size(deal_coins) > 0 then
        local bag_err_code = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if bag_err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return false
        end
    end

    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GameModeRecover)
    return true
end

--PBPingCmd
function User.PBPingCmd(req)
    local ret =
    {
        time = req.msg.time
    }
    context.S2C(context.net_id, CmdCode.PBPongCmd, ret, req.msg_context.stub_id)

    local last_online_time = User.GetLastOnlineTime()
    if last_online_time < 0 then
        return
    end
    local last_fresh_mode_ts = User.GetLastFreshModeTime()
    if last_fresh_mode_ts < 0 then
        return
    end

    local now_ts = moon.time()

    -- 恢复游戏模式货币
    local mode_cfgs = GameCfg.GameMode
    if mode_cfgs and table.size(mode_cfgs) > 0 then
        -- local day_cost_time = 24 * 60 * 60
        -- -- 周恢复短路: 上次结算时刻必然落在当周恢复点之后、下周一零点之前,
        -- -- 距今不足最短恢复点偏移时不可能跨过任何配置的恢复点, 跳过整段检测
        -- local need_recover_check = (last_fresh_mode_ts == 0)
        -- if not need_recover_check then
        --     local min_drift
        --     for _, mode_cfg in pairs(mode_cfgs) do
        --         if mode_cfg.recover_num and table.size(mode_cfg.recover_num) > 0 then
        --             local drift = (mode_cfg.recover_week - 1) * day_cost_time + mode_cfg.recover_time
        --             if not min_drift or drift < min_drift then
        --                 min_drift = drift
        --             end
        --         end
        --     end
        --     need_recover_check = (min_drift == nil) or (now_ts - last_fresh_mode_ts >= min_drift)
        -- end
        -- if need_recover_check then
        --     local recover_list = {}
        --     for _, mode_cfg in pairs(mode_cfgs) do
        --         if mode_cfg.recover_num and table.size(mode_cfg.recover_num) > 0 then
        --             if last_fresh_mode_ts == 0 then
        --                 for recover_id, recover_cnt in pairs(mode_cfg.recover_num) do
        --                     if not recover_list[recover_id] then
        --                         recover_list[recover_id] = 0
        --                     end
        --                     recover_list[recover_id] = recover_list[recover_id] + recover_cnt
        --                 end
        --             else
        --                 local drift_ts = (mode_cfg.recover_week - 1) * day_cost_time + mode_cfg.recover_time
        --                 if not datetime.is_same_week(last_fresh_mode_ts - drift_ts, now_ts - drift_ts) then
        --                     for recover_id, recover_cnt in pairs(mode_cfg.recover_num) do
        --                         if not recover_list[recover_id] then
        --                             recover_list[recover_id] = 0
        --                         end
        --                         recover_list[recover_id] = recover_list[recover_id] + recover_cnt
        --                     end
        --                 end
        --             end
        --         end
        --     end
        --     if table.size(recover_list) > 0 then
        --         local ok = User.RecoverGameModeItem(recover_list)
        --         if ok then
        --             local update_user_attr = {}
        --             update_user_attr[ProtoEnum.UserAttrType.last_fresh_mode_ts] = now_ts
        --             User.SetUserAttr(update_user_attr, false)
        --         end
        --     end
        -- end

        -- 改为每日恢复
        local recover_list = {}
        for _, mode_cfg in pairs(mode_cfgs) do
            if mode_cfg.recover_num and table.size(mode_cfg.recover_num) > 0 then
                if last_fresh_mode_ts == 0 then
                    for recover_id, recover_cnt in pairs(mode_cfg.recover_num) do
                        if not recover_list[recover_id] then
                            recover_list[recover_id] = 0
                        end
                        recover_list[recover_id] = recover_list[recover_id] + recover_cnt
                    end
                else
                    if not datetime.is_same_day(last_fresh_mode_ts - mode_cfg.recover_time, now_ts - mode_cfg.recover_time) then
                        for recover_id, recover_cnt in pairs(mode_cfg.recover_num) do
                            if not recover_list[recover_id] then
                                recover_list[recover_id] = 0
                            end
                            recover_list[recover_id] = recover_list[recover_id] + recover_cnt
                        end
                    end
                end
            end
        end
        if table.size(recover_list) > 0 then
            local recover_zero = true
            for _, recover_cnt in pairs(recover_list) do
                if recover_cnt > 0 then
                    recover_zero = false
                end
            end
            if recover_zero then
                local update_user_attr = {}
                update_user_attr[ProtoEnum.UserAttrType.last_fresh_mode_ts] = now_ts
                User.SetUserAttr(update_user_attr, false)
            else
                local ok = User.RecoverGameModeItem(recover_list)
                if ok then
                    local update_user_attr = {}
                    update_user_attr[ProtoEnum.UserAttrType.last_fresh_mode_ts] = now_ts
                    User.SetUserAttr(update_user_attr, false)
                end
            end
        end
    end

    -- [精力] 每日凌晨6点恢复: 对所有精力不满的角色补满至100(已满不动)
    -- 判定与模式票一致: 时间戳偏移恢复点后按自然日比较, 跨6点后的首次心跳触发
    do
        local last_energy_ts = User.GetLastEnergyFreshTime()
        if last_energy_ts >= 0 then
            local recover_offset = RoleDef.EnergyDef.RecoverHour * 3600
            if last_energy_ts == 0
                or not datetime.is_same_day(last_energy_ts - recover_offset, now_ts - recover_offset) then
                local roles = scripts.UserModel.GetRoles()
                if roles and roles.role_list then
                    local energy_max = scripts.Role.GetEnergyMax()
                    local changed = false
                    for _, role_info in pairs(roles.role_list) do
                        local cur = role_info.energy or energy_max
                        if cur < energy_max then
                            role_info.energy = energy_max
                            changed = true
                        end
                    end
                    local update_user_attr = {}
                    update_user_attr[ProtoEnum.UserAttrType.last_energy_fresh_ts] = now_ts
                    if changed then
                        local change_roles = {}
                        for roleid, _ in pairs(roles.role_list) do
                            change_roles[roleid] = "EnergyDailyRecover"
                        end
                        scripts.Role.SaveAndLog(change_roles)
                        scripts.Role.SyncBattleRoleEnergyAttr()
                    end
                    User.SetUserAttr(update_user_attr, true)
                end
            end
        end
    end

    local add_time = now_ts - last_online_time
    if add_time >= 60 * 2 then
        add_time = 60
    end
    local change_day = false
    if not datetime.is_same_day(last_online_time, now_ts) then
        change_day = true
    end
    if change_day or add_time >= 60 then
        -- 触发签到/在线任务(攒批触发, 仅一次任务同步)
        local condition_list = {}
        if change_day then
            -- 触发签到
            table.insert(condition_list, {
                cond_id = MissionDef.EConditionIds.SIGN_CNT,
                params = {},
                change_cnt = 1,
            })
            -- 连续签到：昨天在线则累加，断签重置为1
            local yesterday_ts = now_ts - 86400
            if datetime.is_same_day(last_online_time, yesterday_ts) then
                table.insert(condition_list, {
                    cond_id = MissionDef.EConditionIds.CONTINUE_SIGN_CNT,
                    params = { 1 },
                    change_cnt = 1,
                })
            else
                table.insert(condition_list, {
                    cond_id = MissionDef.EConditionIds.CONTINUE_SIGN_CNT,
                    params = { 0 },
                    change_cnt = 1,
                })
            end
            -- 持续在线计入第二天登录
            Database.updatelogin(context.addr_db_user, context.uid)
        end
        -- 触发在线时间累计
        table.insert(condition_list, {
            cond_id = MissionDef.EConditionIds.ONLINE_TIME,
            params = {},
            change_cnt = add_time,
        })
        scripts.Mission.TriggerConditionList(condition_list, nil, true)

        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.online_time] = now_ts
        User.SetUserAttr(update_user_attr, false)
    end
end

-- function User.SimpleSetShowRole(role_info)
--     local user_attr = scripts.UserModel.GetUserAttr()
--     if not user_attr then
--         return false
--     end

--     if not user_attr.cur_show_role then
--         user_attr.cur_show_role = RoleDef.newSimpleRoleData()
--     end
--     user_attr.cur_show_role.config_id = role_info.config_id
--     user_attr.cur_show_role.skins = role_info.skins

--     return true
-- end

-- function User.SimpleSetShowGhost(ghost_info, ghost_image)
--     local user_attr = scripts.UserModel.GetUserAttr()
--     if not user_attr then
--         return false
--     end

--     if not user_attr.cur_show_ghost then
--         user_attr.cur_show_ghost = GhostDef.newSimpleGhostData()
--     end
--     user_attr.cur_show_ghost.config_id = ghost_info.config_id
--     user_attr.cur_show_ghost.skin_id = ghost_image.cur_skin_id

--     return true
-- end

local function LightRoleEquipment(msg)
    local role_info = scripts.Role.GetRoleInfo(msg.roleid)
    if not role_info then
        return ErrorCode.RoleNotExist
    end

    if role_info.magic_item
        and role_info.magic_item.common_info
        and role_info.magic_item.common_info.uniqid == msg.uniqid then
        local item_data = role_info.magic_item
        local old_item_data = table.copy(item_data, true)
        local err_code, change_log = scripts.Bag.Light(item_data)
        if err_code ~= ErrorCode.None or not change_log then
            return ErrorCode.LightMagicItemFail
        end

        -- 存储背包数据
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     -- 只存储了背包变更数据
        --     scripts.Bag.SaveAndLog(save_bags, change_log)
        -- end
        if table.size(change_log) > 0 then
            -- 只存储了背包变更数据
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.RoleEquipLight, msg.roleid)
        end
        -- 存储角色数据
        if scripts.Role.ModMagicItem(msg.roleid, item_data) == ErrorCode.None then
            if old_item_data and old_item_data.common_info then
                -- 单独插入一条变更日志
                local write_log_datas = {}
                local new_write_log = ItemDef.newPBItemLog()
                new_write_log.uid = context.uid
                new_write_log.config_id = old_item_data.common_info.config_id
                new_write_log.old_num = 1
                new_write_log.new_num = 1
                new_write_log.mod_uniqid = msg.uniqid
                table.insert(new_write_log.old_item_data, old_item_data)
                table.insert(new_write_log.new_item_data, item_data)
                new_write_log.relation_roleid = msg.roleid
                new_write_log.change_type = ItemDef.LogType.ChangeInfo
                new_write_log.change_reason = ItemDef.ChangeReason.RoleEquipLight
                new_write_log.log_ts = moon.time()
                table.insert(write_log_datas, new_write_log)
                scripts.Item.SendLog(write_log_datas)
            end

            local change_roles = {}
            change_roles[msg.roleid] = "LightMagicItem"
            scripts.Role.SaveAndLog(change_roles)
        else
            moon.error("LightRoleEquipment LightMagicItem Fail:", msg.roleid)
        end

        -- 触发开光装备次数
        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if uniqitem_cfg then
            scripts.Mission.TriggerCondition(MissionDef.EConditionIds.LIGHT_EQP_CNT,
                { uniqitem_cfg.type1, uniqitem_cfg.type2 }, 1)
        end
        return ErrorCode.None, item_data
    elseif role_info.space_ring
        and role_info.space_ring.common_info
        and role_info.space_ring.common_info.uniqid == msg.uniqid then
        local item_data = role_info.space_ring
        local old_item_data = table.copy(item_data, true)
        local err_code, change_log = scripts.Bag.Light(item_data)
        if err_code ~= ErrorCode.None or not change_log then
            return ErrorCode.LightSpaceRingFail
        end
        if table.size(change_log) > 0 then
            -- 只存储了背包变更数据
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.RoleEquipLight, msg.roleid)
        end
        -- 存储角色数据
        if scripts.Role.ModSpaceRing(msg.roleid, item_data) == ErrorCode.None then
            if old_item_data and old_item_data.common_info then
                -- 单独插入一条变更日志
                local write_log_datas = {}
                local new_write_log = ItemDef.newPBItemLog()
                new_write_log.uid = context.uid
                new_write_log.config_id = old_item_data.common_info.config_id
                new_write_log.old_num = 1
                new_write_log.new_num = 1
                new_write_log.mod_uniqid = msg.uniqid
                table.insert(new_write_log.old_item_data, old_item_data)
                table.insert(new_write_log.new_item_data, item_data)
                new_write_log.relation_roleid = msg.roleid
                new_write_log.change_type = ItemDef.LogType.ChangeInfo
                new_write_log.change_reason = ItemDef.ChangeReason.RoleEquipLight
                new_write_log.log_ts = moon.time()
                table.insert(write_log_datas, new_write_log)
                scripts.Item.SendLog(write_log_datas)
            end

            local change_roles = {}
            change_roles[msg.roleid] = "LightSpaceRing"
            scripts.Role.SaveAndLog(change_roles)
        else
            moon.error("LightRoleEquipment LightSpaceRing Fail:", msg.roleid)
        end

        -- 触发开光装备次数
        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if uniqitem_cfg then
            scripts.Mission.TriggerCondition(MissionDef.EConditionIds.LIGHT_EQP_CNT,
                { uniqitem_cfg.type1, uniqitem_cfg.type2 }, 1)
        end
        return ErrorCode.None, item_data
    elseif scripts.Role.GetActiveGhostRelic
        and scripts.Role.GetActiveGhostRelic(role_info)
        and scripts.Role.GetActiveGhostRelic(role_info).common_info.uniqid == msg.uniqid then
        local item_data = scripts.Role.GetActiveGhostRelic(role_info)
        local old_item_data = table.copy(item_data, true)
        local err_code, change_log = scripts.Bag.Light(item_data)
        if err_code ~= ErrorCode.None or not change_log then
            return err_code ~= ErrorCode.None and err_code or ErrorCode.ServerInternalError
        end
        if table.size(change_log) > 0 then
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GhostRelicLight, msg.roleid)
        end
        if scripts.Role.ModGhostRelic(msg.roleid, item_data) == ErrorCode.None then
            if old_item_data and old_item_data.common_info then
                local write_log_datas = {}
                local new_write_log = ItemDef.newPBItemLog()
                new_write_log.uid = context.uid
                new_write_log.config_id = old_item_data.common_info.config_id
                new_write_log.old_num = 1
                new_write_log.new_num = 1
                new_write_log.mod_uniqid = msg.uniqid
                table.insert(new_write_log.old_item_data, old_item_data)
                table.insert(new_write_log.new_item_data, item_data)
                new_write_log.relation_roleid = msg.roleid
                new_write_log.change_type = ItemDef.LogType.ChangeInfo
                new_write_log.change_reason = ItemDef.ChangeReason.GhostRelicLight
                new_write_log.log_ts = moon.time()
                table.insert(write_log_datas, new_write_log)
                scripts.Item.SendLog(write_log_datas)
            end
            local change_roles = {}
            change_roles[msg.roleid] = "LightGhostRelic"
            scripts.Role.SaveAndLog(change_roles)
        else
            moon.error("LightRoleEquipment LightGhostRelic Fail:", msg.roleid)
        end
        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if uniqitem_cfg then
            scripts.Mission.TriggerCondition(MissionDef.EConditionIds.LIGHT_EQP_CNT,
                { uniqitem_cfg.type1, uniqitem_cfg.type2 }, 1)
        end
        return ErrorCode.None, item_data
    else
        local slot = 0
        for k, v in pairs(role_info.digrams_cards) do
            if v.common_info.uniqid == msg.uniqid then
                slot = k
                break
            end
        end
        if slot == 0 then
            return ErrorCode.DigramsCardNotExist
        end

        local item_data = role_info.digrams_cards[slot]
        local old_item_data = table.copy(item_data, true)
        local err_code, change_log = scripts.Bag.Light(item_data)
        if err_code ~= ErrorCode.None or not change_log then
            return ErrorCode.LightDigramsCardFail
        end

        -- 存储背包数据
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     -- 只存储了背包变更数据
        --     scripts.Bag.SaveAndLog(save_bags, change_log)
        -- end
        if table.size(change_log) > 0 then
            -- 只存储了背包变更数据
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.RoleEquipLight)
        end
        -- 存储角色数据
        if scripts.Role.ModDiagramsCard(msg.roleid, item_data, slot) == ErrorCode.None then
            if old_item_data and old_item_data.common_info then
                -- 单独插入一条变更日志
                local write_log_datas = {}
                local new_write_log = ItemDef.newPBItemLog()
                new_write_log.uid = context.uid
                new_write_log.config_id = old_item_data.common_info.config_id
                new_write_log.old_num = 1
                new_write_log.new_num = 1
                new_write_log.mod_uniqid = msg.uniqid
                table.insert(new_write_log.old_item_data, old_item_data)
                table.insert(new_write_log.new_item_data, item_data)
                new_write_log.relation_roleid = msg.roleid
                new_write_log.change_type = ItemDef.LogType.ChangeInfo
                new_write_log.change_reason = ItemDef.ChangeReason.RoleEquipLight
                new_write_log.log_ts = moon.time()
                table.insert(write_log_datas, new_write_log)
                scripts.Item.SendLog(write_log_datas)
            end

            local change_roles = {}
            change_roles[msg.roleid] = "LightDiagramsCard"
            scripts.Role.SaveAndLog(change_roles)
        else
            moon.error("LightRoleEquipment LightDiagramsCard Fail:", msg.roleid)
        end

        -- 触发开光装备次数
        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if uniqitem_cfg then
            scripts.Mission.TriggerCondition(MissionDef.EConditionIds.LIGHT_EQP_CNT,
                { uniqitem_cfg.type1, uniqitem_cfg.type2 }, 1)
        end
        return ErrorCode.None, item_data
    end
end

local function LightGhostEquipment(msg)
    local ghost_info = scripts.Ghost.GetGhostInfo(msg.ghostid)
    if not ghost_info then
        return ErrorCode.GhostNotExist
    end

    if ghost_info.digrams_cards then
        local slot = 0
        for k, v in pairs(ghost_info.digrams_cards) do
            if v.common_info.uniqid == msg.uniqid then
                slot = k
                break
            end
        end
        if slot == 0 then
            return ErrorCode.DigramsCardNotExist
        end

        local item_data = ghost_info.digrams_cards[slot]
        local old_item_data = table.copy(item_data, true)
        local err_code, change_log = scripts.Bag.Light(item_data)
        if err_code ~= ErrorCode.None or not change_log then
            return ErrorCode.LightDigramsCardFail
        end

        -- 存储背包数据
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     -- 只存储了背包变更数据
        --     scripts.Bag.SaveAndLog(save_bags, change_log)
        -- end
        if table.size(change_log) > 0 then
            -- 只存储了背包变更数据
            scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.GhostEquipLight)
        end
        -- 存储角色数据
        scripts.Ghost.ModDiagramsCard(msg.ghostid, item_data, slot)
        if old_item_data and old_item_data.common_info then
            -- 单独插入一条变更日志
            local write_log_datas = {}
            local new_write_log = ItemDef.newPBItemLog()
            new_write_log.uid = context.uid
            new_write_log.config_id = old_item_data.common_info.config_id
            new_write_log.old_num = 1
            new_write_log.new_num = 1
            new_write_log.mod_uniqid = msg.uniqid
            table.insert(new_write_log.old_item_data, old_item_data)
            table.insert(new_write_log.new_item_data, item_data)
            new_write_log.relation_ghostid = msg.ghostid
            new_write_log.relation_ghost_uniqid = msg.ghostid
            new_write_log.change_type = ItemDef.LogType.ChangeInfo
            new_write_log.change_reason = ItemDef.ChangeReason.GhostEquipLight
            new_write_log.log_ts = moon.time()
            table.insert(write_log_datas, new_write_log)
            scripts.Item.SendLog(write_log_datas)
        end
        scripts.Ghost.SaveGhostsNow()
        scripts.Ghost.AddLog(msg.ghostid, "LightDiagramsCard")

        return ErrorCode.None, item_data
    else
        return ErrorCode.DigramsCardNotExist
    end
end

local function LightBagItem(msg)
    local light_bagid = msg.bag_name
    local light_pos = msg.pos

    local is_new_item = false
    local new_add_bag_log
    if not msg.uniqid or msg.uniqid == 0 then
        local err_code = ErrorCode.None
        err_code, new_add_bag_log = scripts.Bag.GetSpecialItemFromCommonItem(msg.bag_name, msg.pos, msg.config_id)
        if err_code ~= ErrorCode.None or not new_add_bag_log then
            return err_code
        end

        local save_bags = {}
        for bagType, logs in pairs(new_add_bag_log) do
            save_bags[bagType] = 1
            for pos, old_itemdata in pairs(logs) do
                if table.size(old_itemdata) <= 0 then
                    light_bagid = bagType
                    light_pos = pos
                end
            end
        end

        -- 生成新唯一道具，进行保存
        -- scripts.Bag.SaveAndLog(save_bags, change_log)
        -- scripts.Bag.SaveAndLog(new_add_bag_log, ItemDef.ChangeReason.BagLight)
        is_new_item = true
    end

    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local get_err_code, item_data = scripts.Bag.MutOneItemData(light_bagid, light_pos)
    if get_err_code ~= ErrorCode.None
        or not item_data
        or (msg.uniqid ~= 0 and item_data.common_info.uniqid ~= msg.uniqid) then
        if is_new_item and new_add_bag_log then
            scripts.Bag.RollBackWithChange(new_add_bag_log)
        end
        return get_err_code
    end
    -- 去掉默认词条
    if is_new_item then
        if item_data.special_info and item_data.special_info.magic_item
            and item_data.special_info.magic_item.tags and table.size(item_data.special_info.magic_item.tags) > 0 then
            item_data.special_info.magic_item.tags = {}
        end
        if item_data.special_info and item_data.special_info.diagrams_item
            and item_data.special_info.diagrams_item.tags and table.size(item_data.special_info.diagrams_item.tags) > 0 then
            item_data.special_info.diagrams_item.tags = {}
        end
        if item_data.special_info and item_data.special_info.space_ring
            and item_data.special_info.space_ring.tags and table.size(item_data.special_info.space_ring.tags) > 0 then
            item_data.special_info.space_ring.tags = {}
        end
        if item_data.special_info and item_data.special_info.ghost_relic
            and item_data.special_info.ghost_relic.tags and table.size(item_data.special_info.ghost_relic.tags) > 0 then
            item_data.special_info.ghost_relic.tags = {}
        end
    end

    -- 记录旧道具数据
    local old_itemdata = table.copy(item_data)
    if not old_itemdata then
        if is_new_item and new_add_bag_log then
            scripts.Bag.RollBackWithChange(new_add_bag_log)
        end
        return ErrorCode.BagNotExist
    end

    local light_err_code, change_log = scripts.Bag.Light(item_data)
    if light_err_code ~= ErrorCode.None or not change_log then
        if is_new_item and new_add_bag_log then
            scripts.Bag.RollBackWithChange(new_add_bag_log)
        end
        return light_err_code
    end
    -- 开光成功，存储新产生的道具数据
    scripts.Bag.SaveAndLog(new_add_bag_log, ItemDef.ChangeReason.BagLight)

    -- 存储数据
    if not change_log[light_bagid] then
        change_log[light_bagid] = {}
    end
    -- scripts.Bag.AddLog(change_log[light_bagid], light_pos, ItemDef.LogType.ChangeInfo, old_itemdata,common_info.config_id,old_itemdata.common_info.uniqid, old_itemdata.common_info.item_count, old_itemdata)
    scripts.Bag.AddLog(change_log[light_bagid], light_pos, old_itemdata)

    -- local save_bags = {}
    -- for bagType, _ in pairs(change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- if table.size(save_bags) > 0 then
    --     scripts.Bag.SaveAndLog(save_bags, change_log)
    -- end
    if table.size(change_log) > 0 then
        scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.BagLight)
    end

    -- 触发开光装备次数
    local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
    if uniqitem_cfg then
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.LIGHT_EQP_CNT,
            { uniqitem_cfg.type1, uniqitem_cfg.type2 }, 1)
    end
    return ErrorCode.None, item_data
end

-- 客户端请求--装备开光
function User.PBClientLightReqCmd(req)
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBClientLightRspCmd, {
            code = ErrorCode.LockItemRole,
            error = "变更操作被锁定",
            uid = context.uid,
            roleid = (req.msg and req.msg.roleid) or 0,
            ghostid = (req.msg and req.msg.ghostid) or 0,
            bag_name = (req.msg and req.msg.bag_name) or "",
            pos = (req.msg and req.msg.pos) or 0,
            config_id = (req.msg and req.msg.config_id) or 0,
            uniqid = (req.msg and req.msg.uniqid) or 0,
        }, req.msg_context.stub_id)
    end
    local err_code, item_data = ErrorCode.None, nil
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- 参数有效性验证
    if req.msg.roleid and req.msg.roleid ~= 0
        and req.msg.uniqid and req.msg.uniqid ~= 0 then
        err_code, item_data = LightRoleEquipment(req.msg)
    elseif req.msg.ghostid and req.msg.ghostid ~= 0
        and req.msg.uniqid and req.msg.uniqid ~= 0 then
        err_code, item_data = LightGhostEquipment(req.msg)
    elseif req.msg.bag_name and req.msg.bag_name ~= ""
        and req.msg.pos and req.msg.pos ~= 0 then
        err_code, item_data = LightBagItem(req.msg)
    else
        return context.S2C(context.net_id, CmdCode.PBClientLightRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            roleid = req.msg.roleid or 0,
            ghostid = req.msg.ghostid or 0,
            bag_name = req.msg.bag_name or "",
            pos = req.msg.pos or 0,
            config_id = req.msg.config_id or 0,
            uniqid = req.msg.uniqid or 0,
        }, req.msg_context.stub_id)
    end

    if err_code == ErrorCode.None and item_data then
        return context.S2C(context.net_id, CmdCode.PBClientLightRspCmd, {
            code = ErrorCode.None,
            error = "",
            uid = context.uid,
            roleid = req.msg.roleid or 0,
            ghostid = req.msg.ghostid or 0,
            bag_name = req.msg.bag_name or "",
            pos = req.msg.pos or 0,
            config_id = req.msg.config_id or 0,
            -- uniqid = req.msg.uniqid or 0,
            uniqid = item_data.common_info.uniqid or 0,
        }, req.msg_context.stub_id)
    else
        return context.S2C(context.net_id, CmdCode.PBClientLightRspCmd, {
            code = err_code,
            error = "开光失败",
            uid = context.uid,
            roleid = req.msg.roleid or 0,
            ghostid = req.msg.ghostid or 0,
            bag_name = req.msg.bag_name or "",
            pos = req.msg.pos or 0,
            config_id = req.msg.config_id or 0,
            uniqid = req.msg.uniqid or 0,
        }, req.msg_context.stub_id)
    end
end

-- 客户端请求--所有背包和货币信息
function User.PBClientGetUsrBagsInfoReqCmd(req)
    local bagdata = scripts.UserModel.GetBagData()
    if not bagdata then
        return context.S2C(context.net_id, CmdCode["PBClientGetUsrBagsInfoRspCmd"],
            { code = ErrorCode.BagNotExist, error = "背包未加载", uid = context.uid }, req.msg_context.stub_id)
    end

    local coinsdata = scripts.UserModel.GetCoinsData()
    if not coinsdata then
        return context.S2C(context.net_id, CmdCode["PBClientGetUsrBagsInfoRspCmd"],
            { code = ErrorCode.BagNotExist, error = "货币未加载", uid = context.uid }, req.msg_context.stub_id)
    end

    local res = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        bags_info = {
            bags = {}
        },
        coins_info = coinsdata,
    }
    for _, bag_name in pairs(req.msg.bags_name) do
        if bagdata[bag_name] then
            res.bags_info.bags[bag_name] = bagdata[bag_name]
        end
    end

    return context.S2C(context.net_id, CmdCode["PBClientGetUsrBagsInfoRspCmd"], res, req.msg_context.stub_id)
end

-- DS给玩家加道具
function User.DsAddItems(simple_items)
    local bagdata = scripts.UserModel.GetBagData()
    if not bagdata then
        return ErrorCode.BagNotExist
    end

    local coinsdata = scripts.UserModel.GetCoinsData()
    if not coinsdata then
        return ErrorCode.BagNotExist
    end

    local add_items = {}
    local add_coins = {}
    local change_log = {}
    local err_code = ErrorCode.None
    for _, item in pairs(simple_items) do
        local smallType = ItemDefine.GetItemType(item.config_id)
        if smallType == ItemDefine.EItemSmallType.Coin then
            add_coins[item.config_id] = {
                coin_id = item.config_id,
                coin_count = item.item_count,
            }
        else
            add_items[item.config_id] = {id = item.config_id, count = item.item_count, pos = 0 }
        end
    end

    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if table.size(add_items) + table.size(add_coins) <= 0 then
        err_code = ErrorCode.ItemNotExist
    end

    -- 根据道具表生成item_data
    -- local add_list = {}
    -- ItemDefine.GetItemListFromItemsCoins(add_items, add_coins, add_list)
    local stack_items, unstack_items, deal_coins = {}, {}, {}
    local ok = ItemDefine.GetItemDataFromIdCount(add_items, add_coins, stack_items, unstack_items, deal_coins)
    if not ok then
        return ErrorCode.ConfigError
    end

    if table.size(stack_items) + table.size(unstack_items) > 0 then
        err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code
        end
    end
    if table.size(deal_coins) > 0 then
        err_code = scripts.Bag.DealCoins(deal_coins, change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code
        end
    end

    if err_code == ErrorCode.None then
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        -- scripts.Bag.SaveAndLog(save_bags, change_log)
        scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.DsAddItems)
    end
    return err_code
end

function User.DsDelItems(simple_items)
    local bagdata = scripts.UserModel.GetBagData()
    if not bagdata then
        return ErrorCode.BagNotExist
    end

    local coinsdata = scripts.UserModel.GetCoinsData()
    if not coinsdata then
        return ErrorCode.BagNotExist
    end

    local del_items = {}
    local del_coins = {}
    local change_log = {}
    local err_code = ErrorCode.None
    for _, item in pairs(simple_items) do
        local smallType = ItemDefine.GetItemType(item.config_id)
        if smallType == ItemDefine.EItemSmallType.Coin then
            del_coins[item.config_id] = {
                coin_id = item.config_id,
                coin_count = item.item_count,
            }
        else
            del_items[item.pos] = {
                config_id = item.config_id,
                uniqid = item.uniqid,
                item_count = item.item_count,
            }
        end
    end

    if table.size(del_items) + table.size(del_coins) <= 0 then
        err_code = ErrorCode.ItemNotExist
    end

    if table.size(del_items) > 0 then
        err_code = scripts.Bag.DelItemsPos(BagDef.BagType.Cangku, del_items, change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code
        end
    end
    if table.size(del_coins) > 0 then
        err_code = scripts.Bag.DealCoins(del_coins, change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(change_log)
            return err_code
        end
    end

    if err_code == ErrorCode.None then
        scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.DsDelItems)
    end
    return err_code
end

-- 客户端请求--图鉴升级
function User.PBClientItemUpLvReqCmd(req)
    -- 参数验证
    if not req.msg.config_id or req.msg.add_exp <= 0 then
        return context.S2C(context.net_id, CmdCode.PBClientItemUpLvRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            config_id = req.msg.config_id or 0,
            add_exp = req.msg.add_exp or 0,
        }, req.msg_context.stub_id)
    end

    local err_code, change_log = ErrorCode.None, nil
    -- if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
    --     and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
    --     err_code, change_log = scripts.Role.UpLv(req.msg.config_id, req.msg.add_exp)
    -- elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
    -- if GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
    --     and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
    --     err_code, change_log = scripts.Ghost.UpLv(req.msg.config_id, req.msg.add_exp)
    -- else
        -- 图鉴升级
        err_code, change_log = scripts.ItemImage.UpLvImage(req.msg.config_id, req.msg.add_exp)
    -- end

    if err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBClientItemUpLvRspCmd, {
            code = err_code,
            error = "升级失败",
            uid = context.uid,
            config_id = req.msg.config_id,
            add_exp = req.msg.add_exp,
        }, req.msg_context.stub_id)
    end

    context.S2C(context.net_id, CmdCode.PBClientItemUpLvRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        config_id = req.msg.config_id,
        add_exp = req.msg.add_exp,
    }, req.msg_context.stub_id)

    -- 存储背包变更
    if change_log then
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     scripts.Bag.SaveAndLog(save_bags, change_log)
        -- end
        if table.size(change_log) > 0 then
            if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
                and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpLv, req.msg.config_id)
            elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
                and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpLv, 0, req.msg.config_id)
            else
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpLv, 0, 0, 0, req.msg.config_id)
            end
        end
    end
    if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
        and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
        local change_roles = {}
        change_roles[req.msg.config_id] = "UpLv"
        scripts.Role.SaveAndLog(change_roles)
    elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
        and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
        local change_ghosts = {
            ghost = {},
            image = {},
        }
        change_ghosts.image[req.msg.config_id] = "UpLv"
        scripts.Ghost.SaveAndLog(change_ghosts)
    else
        -- 图鉴信息变更
        local change_image_ids = {}
        table.insert(change_image_ids, req.msg.config_id)
        scripts.ItemImage.SaveAndSync(change_image_ids)
    end
end

-- 客户端请求--使用道具升级
function User.PBUseItemUpLvReqCmd(req)
    -- 参数验证
    if not req.msg.target_id or not req.msg.cost_items or table.size(req.msg.cost_items) <= 0 then
        return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            target_id = req.msg.target_id or 0,
            cost_items = req.msg.cost_items or {},
        }, req.msg_context.stub_id)
    end
    for _, cost_item in pairs(req.msg.cost_items) do
        if not cost_item.config_id or cost_item.item_count <= 0 then
            return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
                code = ErrorCode.ParamInvalid,
                error = "无效请求参数",
                uid = context.uid,
                target_id = req.msg.target_id,
                cost_items = {},
            }, req.msg_context.stub_id)
        end
    end

    local cost_items, item_exps = {}, {}
    local up_exp_id, up_exp_total = 0, 0
    for _, cost_item in pairs(req.msg.cost_items) do
        local item_cfg = GameCfg.Item[cost_item.config_id]
        if not item_cfg or not item_cfg.use_award or table.size(item_cfg.use_award) ~= 1 then
            return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
                code = ErrorCode.ConfigError,
                error = "道具配置错误",
                uid = context.uid,
                target_id = req.msg.target_id,
                cost_items = {},
            }, req.msg_context.stub_id)
        end

        for exp_id, exp_cnt in pairs(item_cfg.use_award) do
            if up_exp_id ~= 0 and up_exp_id ~= exp_id then
                return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
                    code = ErrorCode.ConfigError,
                    error = "道具配置错误",
                    uid = context.uid,
                    target_id = req.msg.target_id,
                    cost_items = {},
                }, req.msg_context.stub_id)
            end
            up_exp_id = exp_id

            if not item_exps[cost_item.config_id] then
                item_exps[cost_item.config_id] = {
                    exp_cnt = exp_cnt,
                    num = 0,
                }
            end
            -- item_exps[cost_item.config_id].num = item_exps[cost_item.config_id].num + cost_item.item_count
            up_exp_total = up_exp_total + exp_cnt * cost_item.item_count
        end

        if not cost_items[cost_item.config_id] then
            cost_items[cost_item.config_id] = {
                id = cost_item.config_id,
                count = 0,
                pos = 0,
            }
        end
        cost_items[cost_item.config_id].count = cost_items[cost_item.config_id].count - cost_item.item_count
    end
    for cost_id, cost_item in pairs(cost_items) do
        if cost_item.count < 0 and item_exps[cost_id] then
            item_exps[cost_id].num = -cost_item.count
        end
    end

    -- 检测道具是否足够
    local bag_cost_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if bag_cost_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
            code = bag_cost_code,
            error = "道具不足",
            uid = context.uid,
            target_id = req.msg.target_id,
            cost_items = {},
        }, req.msg_context.stub_id)
    end

    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- 检查经验增加
    local err_code, up_exp_cnt, real_cost_items = ErrorCode.None, 0, {}
    if RoleDef.RoleDefine.RoleID.Start <= req.msg.target_id
        and req.msg.target_id <= RoleDef.RoleDefine.RoleID.End then
        err_code, up_exp_cnt, real_cost_items = scripts.Role.CheckUseItemUpLv(req.msg.target_id, up_exp_id, up_exp_total, item_exps)
    elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.target_id
        and req.msg.target_id <= GhostDef.GhostDefine.GhostID.End then
        err_code, up_exp_cnt, real_cost_items = scripts.Ghost.CheckUseItemUpLv(req.msg.target_id, up_exp_id, up_exp_total,
            item_exps)
    else
        -- 图鉴升级
        err_code, up_exp_cnt, real_cost_items = scripts.ItemImage.CheckUseItemUpLv(req.msg.target_id, up_exp_id,
            up_exp_total, item_exps)
    end
    if err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
            code = err_code,
            error = "升级失败",
            uid = context.uid,
            target_id = req.msg.target_id,
            cost_id = req.msg.cost_id,
            cost_num = req.msg.cost_num,
        }, req.msg_context.stub_id)
    end

    -- 扣除消耗
    local bag_change_log = {}
    local err_code_del = ErrorCode.None
    if table.size(real_cost_items) > 0 then
        err_code_del = scripts.Bag.DelItems(BagDef.BagType.Cangku, real_cost_items, {}, bag_change_log)
        if err_code_del ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
                code = err_code_del,
                error = "道具不足",
                uid = context.uid,
                target_id = req.msg.target_id,
                cost_id = req.msg.cost_id,
                cost_num = req.msg.cost_num,
            }, req.msg_context.stub_id)
        end
    end

    -- 增加经验
    if RoleDef.RoleDefine.RoleID.Start <= req.msg.target_id
        and req.msg.target_id <= RoleDef.RoleDefine.RoleID.End then
        err_code = scripts.Role.UpExp(req.msg.target_id, up_exp_cnt)
    -- elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.target_id
    --     and req.msg.target_id <= GhostDef.GhostDefine.GhostID.End then
    --     err_code = scripts.Ghost.UpExp(req.msg.target_id, up_exp_cnt)
    else
        -- 图鉴升级
        err_code = scripts.ItemImage.UpExp(req.msg.target_id, up_exp_cnt)
    end
    if err_code ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
            code = err_code,
            error = "增加经验失败",
            uid = context.uid,
            target_id = req.msg.target_id,
            cost_id = req.msg.cost_id,
            cost_num = req.msg.cost_num,
        }, req.msg_context.stub_id)
    end

    context.S2C(context.net_id, CmdCode.PBUseItemUpLvRspCmd, {
        code = err_code,
        error = "success",
        uid = context.uid,
        target_id = req.msg.target_id,
        cost_id = req.msg.cost_id,
        cost_num = req.msg.cost_num,
    }, req.msg_context.stub_id)

    -- 存储背包变更
    if bag_change_log then
        -- local save_bags = {}
        -- for bagType, _ in pairs(bag_change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     scripts.Bag.SaveAndLog(save_bags, bag_change_log)
        -- end
        if table.size(bag_change_log) > 0 then
            if RoleDef.RoleDefine.RoleID.Start <= req.msg.target_id
                and req.msg.target_id <= RoleDef.RoleDefine.RoleID.End then
                scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.UseItemUpLv, req.msg.target_id)
            elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.target_id
                and req.msg.target_id <= GhostDef.GhostDefine.GhostID.End then
                scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.UseItemUpLv, 0, req.msg.target_id)
            else
                scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.UseItemUpLv, 0, 0, 0, req.msg.target_id)
            end
        end
    end
    if RoleDef.RoleDefine.RoleID.Start <= req.msg.target_id
        and req.msg.target_id <= RoleDef.RoleDefine.RoleID.End then
        local change_roles = {}
        change_roles[req.msg.target_id] = "UpLv"
        scripts.Role.SaveAndLog(change_roles)
    elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.target_id
        and req.msg.target_id <= GhostDef.GhostDefine.GhostID.End then
        local change_ghosts = {
            ghost = {},
            image = {},
        }
        change_ghosts.image[req.msg.target_id] = "UpLv"
        scripts.Ghost.SaveAndLog(change_ghosts)
    else
        -- 图鉴信息变更
        local change_image_ids = {}
        table.insert(change_image_ids, req.msg.target_id)
        scripts.ItemImage.SaveAndSync(change_image_ids)
    end
end

-- 客户端请求--图鉴升星
function User.PBClientItemUpStarReqCmd(req)
    -- 参数验证
    if not req.msg.config_id then
        return context.S2C(context.net_id, CmdCode.PBClientItemUpStarRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            config_id = req.msg.config_id or 0,
        }, req.msg_context.stub_id)
    end

    local err_code, change_log = ErrorCode.None, nil
    if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
        and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
        err_code, change_log = scripts.Role.UpStar(req.msg.config_id)
    -- elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
    --     and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
    --     err_code, change_log = scripts.Ghost.UpStar(req.msg.config_id)
    elseif ItemDefine.AweItem.start <= req.msg.config_id
        and req.msg.config_id <= ItemDefine.AweItem.End then
        -- 镇山之宝升星
        err_code, change_log = scripts.AweItem.UpStar(req.msg.config_id)
    else
        -- 图鉴升星
        err_code, change_log = scripts.ItemImage.UpStarImage(req.msg.config_id)
    end
    if err_code ~= ErrorCode.None and err_code ~= ErrorCode.UpStarProbFail then
        return context.S2C(context.net_id, CmdCode.PBClientItemUpStarRspCmd, {
            code = err_code,
            error = "升星失败",
            uid = context.uid,
            config_id = req.msg.config_id,
        }, req.msg_context.stub_id)
    end

    context.S2C(context.net_id, CmdCode.PBClientItemUpStarRspCmd, {
        code = err_code,
        error = "",
        uid = context.uid,
        config_id = req.msg.config_id,
    }, req.msg_context.stub_id)

    -- 存储背包变更
    if change_log then
        -- local save_bags = {}
        -- for bagType, _ in pairs(change_log) do
        --     save_bags[bagType] = 1
        -- end
        -- if table.size(save_bags) > 0 then
        --     scripts.Bag.SaveAndLog(save_bags, change_log)
        -- end
        if table.size(change_log) > 0 then
            if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
                and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpStar, req.msg.config_id)
            -- elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
            --     and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
            --     scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpStar, 0, req.msg.config_id)
            elseif ItemDefine.AweItem.start <= req.msg.config_id
                and req.msg.config_id <= ItemDefine.AweItem.End then
                -- 镇山之宝升星
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.AweItemUpStar, req.msg.config_id)
            else
                scripts.Bag.SaveAndLog(change_log, ItemDef.ChangeReason.ImageUpStar, 0, 0, 0, req.msg.config_id)
            end
        end
    end

    if RoleDef.RoleDefine.RoleID.Start <= req.msg.config_id
        and req.msg.config_id <= RoleDef.RoleDefine.RoleID.End then
        local change_roles = {}
        change_roles[req.msg.config_id] = "UpStar"
        scripts.Role.SaveAndLog(change_roles)
    -- elseif GhostDef.GhostDefine.GhostID.Start <= req.msg.config_id
    --     and req.msg.config_id <= GhostDef.GhostDefine.GhostID.End then
    --     local change_ghosts = {
    --         ghost = {},
    --         image = {},
    --     }
    --     change_ghosts.image[req.msg.config_id] = "UpStar"
    --     scripts.Ghost.SaveAndLog(change_ghosts)
    else
        -- 图鉴信息变更
        local change_image_ids = {}
        table.insert(change_image_ids, req.msg.config_id)
        scripts.ItemImage.SaveAndSync(change_image_ids)
    end
end

-- function User.PBGetOtherDetailReqCmd(req)
--     if context.uid ~= req.msg.uid
--         or req.msg.quest_uid == 0
--         or req.msg.uid == req.msg.quest_uid then
--         return context.S2C(context.net_id, CmdCode.PBGetOtherDetailReqCmd, {
--             code = ErrorCode.ParamInvalid,
--             error = "无效请求参数",
--             uid = context.uid,
--             quest_uid = req.msg.quest_uid or 0,
--         }, req.msg_context.stub_id)
--     end

--     local detail_fields = {
--         ProtoEnum.UserAttrType.uid,
--         ProtoEnum.UserAttrType.nick_name,
--         ProtoEnum.UserAttrType.head_icon,
--         ProtoEnum.UserAttrType.sex,
--         ProtoEnum.UserAttrType.head_frame,
--         ProtoEnum.UserAttrType.account_exp,
--         ProtoEnum.UserAttrType.guild_id,
--         ProtoEnum.UserAttrType.guild_name,
--         ProtoEnum.UserAttrType.rank_level,
--         ProtoEnum.UserAttrType.cur_show_role,
--         ProtoEnum.UserAttrType.title,
--         ProtoEnum.UserAttrType.player_flag,
--     }
--     local user_attr_res = UserAttrLogic.GetOtherUserAttr(context, req.msg.uid, detail_fields)
--     if user_attr_res then
--         return context.S2C(context.net_id, CmdCode.PBGetOtherDetailReqCmd, {
--             code = ErrorCode.None,
--             error = "",
--             uid = context.uid,
--             quest_uid = req.msg.quest_uid,
--             user_attr = user_attr_res,
--         })
--     else
--         return context.S2C(context.net_id, CmdCode.PBGetOtherDetailReqCmd, {
--             code = ErrorCode.UserOffline,
--             error = "用户离线",
--             uid = context.uid,
--             quest_uid = req.msg.quest_uid or 0,
--         }, req.msg_context.stub_id)
--     end
-- end

function User.PBGetOtherSimpleReqCmd(req)
    if context.uid ~= req.msg.uid
        or (not req.msg.quest_uid and not req.msg.nick_name) then
        return context.S2C(context.net_id, CmdCode.PBGetOtherSimpleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    end

    if req.msg.nick_name and (not req.msg.quest_uid or req.msg.quest_uid == 0) then
        local quest_uid = Database.RedisGetNick(context.addr_db_redis, req.msg.nick_name)
        moon.warn("quest_uid = ", quest_uid)
        if quest_uid > 0 then
            req.msg.quest_uid = quest_uid
        else
            return context.S2C(context.net_id, CmdCode.PBGetOtherSimpleRspCmd, {
                code = ErrorCode.UserNotExist,
                error = "用户不存在",
                uid = context.uid,
                quest_uid = req.msg.quest_uid or 0,
            }, req.msg_context.stub_id)
        end
    end

    if req.msg.uid == req.msg.quest_uid then
        return context.S2C(context.net_id, CmdCode.PBGetOtherSimpleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    end

    local quest_uids = {}
    table.insert(quest_uids, req.msg.quest_uid)
    local users_attr = UserAttrLogic.QueryOtherUsersSimpleAttr(context, quest_uids)
    if not users_attr or table.size(users_attr) ~= 1 then
        return context.S2C(context.net_id, CmdCode.PBGetOtherSimpleRspCmd, {
            code = ErrorCode.UserNotExist,
            error = "用户不存在",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    else
        return context.S2C(context.net_id, CmdCode.PBGetOtherSimpleRspCmd, {
            code = ErrorCode.None,
            error = "",
            uid = context.uid,
            quest_uid = req.msg.quest_uid,
            info = users_attr[req.msg.quest_uid],
        }, req.msg_context.stub_id)
    end
end

function User.PBGetOtherDetailReqCmd(req)
    if context.uid ~= req.msg.uid
        or not req.msg.quest_uid or req.msg.quest_uid <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGetOtherDetailRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    end

    local res
    if req.msg.uid == req.msg.quest_uid then
        res = User.GetUserDetails()
    else
        res = UserAttrLogic.GetOtherOnlineUserDetails(context, req.msg.quest_uid)
    end

    if res then
        return context.S2C(context.net_id, CmdCode.PBGetOtherDetailRspCmd, {
            code = ErrorCode.None,
            error = "",
            uid = context.uid,
            quest_uid = req.msg.quest_uid,
            info = res.user_attr,
            role_data = res.role_data,
            ghost_data = res.ghost_data,
            grade_show_infos = res.grade_show_infos,
            consume_bag = res.consume_bag_data,
            model_role_data = res.model_role_data,
            show_images_data = res.show_images_data,
            antique_showcase_data = res.antique_showcase_data,
            aweitems_data = res.aweitems_data,
            season_data = res.season_data,
            gods_data = res.gods_data,
        }, req.msg_context.stub_id)
    else
        -- 离线查询短 TTL 缓存(命中30s / 不存在负缓存5s, 最多保留32个目标), 防止高频重复点同一离线/无效UID压垮MySQL连接池
        local now_ts = moon.time()
        local cache = context.offline_detail_cache
        if not cache then
            cache = {}
            context.offline_detail_cache = cache
        end
        local cached = cache[req.msg.quest_uid]
        local ttl = (cached and cached.not_found) and 5 or 30
        local offline_details
        if cached and (now_ts - cached.ts) < ttl then
            offline_details = cached.details
        else
            offline_details = UserAttrLogic.GetOtherOfflineUserDetails(context, req.msg.quest_uid)
            if table.size(cache) >= 32 then
                for k, v in pairs(cache) do
                    local entry_ttl = v.not_found and 5 or 30
                    if (now_ts - v.ts) >= entry_ttl then
                        cache[k] = nil
                    end
                end
                if table.size(cache) >= 32 then
                    cache = {}
                    context.offline_detail_cache = cache
                end
            end
            cache[req.msg.quest_uid] = {
                ts = now_ts,
                not_found = (offline_details == nil),
                details = offline_details,
            }
        end

        if offline_details then
            return context.S2C(context.net_id, CmdCode.PBGetOtherDetailRspCmd, {
                code = ErrorCode.None,
                error = "",
                uid = context.uid,
                quest_uid = req.msg.quest_uid,
                info = offline_details.user_attr,
                role_data = offline_details.role_data,
                ghost_data = offline_details.ghost_data,
                grade_show_infos = offline_details.grade_show_infos,
                consume_bag = offline_details.consume_bag_data,
                model_role_data = offline_details.model_role_data,
                show_images_data = offline_details.show_images_data,
                antique_showcase_data = offline_details.antique_showcase_data,
                aweitems_data = offline_details.aweitems_data,
                season_data = offline_details.season_data,
                gods_data = offline_details.gods_data,
            }, req.msg_context.stub_id)
        end

        return context.S2C(context.net_id, CmdCode.PBGetOtherDetailRspCmd, {
            code = ErrorCode.UserNotExist,
            error = "用户不存在",
            uid = context.uid,
            quest_uid = req.msg.quest_uid or 0,
        }, req.msg_context.stub_id)
    end
end

-- 客户端请求--道具修复
function User.PBClientItemRepairReqCmd(req)
    -- 参数验证
    if not req.msg.repair_uniqid or not req.msg.pos or req.msg.pos <= 0 then
        return context.S2C(context.net_id, CmdCode.PBClientItemRepairRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            repair_uniqid = req.msg.repair_uniqid or 0,
            pos = req.msg.pos or 0,
        }, req.msg_context.stub_id)
    end

    local function repair_func()
        local errcode, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, req.msg.pos)
        if errcode ~= ErrorCode.None or not item_data then
            return errcode
        end
        local old_item_data = table.copy(item_data)

        -- 消耗配置
        -- local common_cfg = CommonCfgDef.getConf("MaintenanceCost")
        -- if not common_cfg then
        --     moon.error("repair_func common_cfg is nil")
        --     return ErrorCode.ConfigError
        -- end

        local maintenance_cfgs = GameCfg.MaintenanceCost1
        if not maintenance_cfgs or table.size(maintenance_cfgs) <= 0 then
            moon.error("repair_func maintenance_cfgs is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end
        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if not uniqitem_cfg then
            moon.error("repair_func uniqitem_cfg is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end
        local cur_maintenance_cfg
        for _, maintenance_cfg in pairs(maintenance_cfgs) do
            if maintenance_cfg.type1 == uniqitem_cfg.type1
                and maintenance_cfg.type2 == uniqitem_cfg.type2 then
                cur_maintenance_cfg = maintenance_cfg
                break
            end
        end
        if not cur_maintenance_cfg or not cur_maintenance_cfg.cost then
            moon.error("repair_func cur_maintenance_cfg is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end

        local cost_items = {}
        local cost_coins = {}
        local change_logs = {}
        local add_durability = 0

        local smallType = ItemDefine.GetItemType(item_data.common_info.config_id)
        if smallType == ItemDefine.EItemSmallType.MagicItem then
            if item_data.special_info.magic_item.strong_value <= 0 then
                return ErrorCode.StrongNotEnough
            end
            -- local magic_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
            -- if not magic_cfg then
            --     moon.error("repair_func magic_cfg is nil", item_data.common_info.config_id)
            --     return ErrorCode.ConfigError
            -- end
            -- if item_data.special_info.magic_item.cur_durability >= magic_cfg.durability then
            --     return ErrorCode.DurabilityMax
            -- end
            -- add_durability = math.min(magic_cfg.durability - item_data.special_info.magic_item.cur_durability,
            --     item_data.special_info.magic_item.strong_value)
            -- ItemDefine.GetItemsFromCfg(common_cfg.items, add_durability, true, cost_items, cost_coins)

            if item_data.special_info.magic_item.cur_durability >= uniqitem_cfg.durability then
                return ErrorCode.DurabilityMax
            end
            add_durability = math.min(uniqitem_cfg.durability - item_data.special_info.magic_item.cur_durability,
                item_data.special_info.magic_item.strong_value)
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg.cost, add_durability, true, cost_items, cost_coins)

        elseif smallType == ItemDefine.EItemSmallType.HumanDiagrams
            or smallType == ItemDefine.EItemSmallType.GhostDiagrams then
            if item_data.special_info.diagrams_item.strong_value <= 0 then
                return ErrorCode.StrongNotEnough
            end
            -- local uniq_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
            -- if not uniq_cfg then
            --     moon.error("repair_func uniq_cfg is nil", item_data.common_info.config_id)
            --     return ErrorCode.ConfigError
            -- end
            -- if item_data.special_info.diagrams_item.cur_durability >= uniq_cfg.durability then
            --     return ErrorCode.DurabilityMax
            -- end
            -- add_durability = math.min(uniq_cfg.durability - item_data.special_info.diagrams_item.cur_durability,
            --     item_data.special_info.diagrams_item.strong_value)
            -- ItemDefine.GetItemsFromCfg(common_cfg.items, add_durability, true, cost_items, cost_coins)

            if item_data.special_info.diagrams_item.cur_durability >= uniqitem_cfg.durability then
                return ErrorCode.DurabilityMax
            end
            add_durability = math.min(uniqitem_cfg.durability - item_data.special_info.diagrams_item.cur_durability,
                item_data.special_info.diagrams_item.strong_value)
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg.cost, add_durability, true, cost_items, cost_coins)

        elseif smallType == ItemDefine.EItemSmallType.SpaceRing then
            if item_data.special_info.space_ring.strong_value <= 0 then
                return ErrorCode.StrongNotEnough
            end
            -- local uniq_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
            -- if not uniq_cfg then
            --     moon.error("repair_func uniq_cfg is nil", item_data.common_info.config_id)
            --     return ErrorCode.ConfigError
            -- end
            -- if item_data.special_info.space_ring.cur_durability >= uniq_cfg.durability then
            --     return ErrorCode.DurabilityMax
            -- end
            -- add_durability = math.min(uniq_cfg.durability - item_data.special_info.space_ring.cur_durability,
            --     item_data.special_info.space_ring.strong_value)
            -- ItemDefine.GetItemsFromCfg(common_cfg.items, add_durability, true, cost_items, cost_coins)

            if item_data.special_info.space_ring.cur_durability >= uniqitem_cfg.durability then
                return ErrorCode.DurabilityMax
            end
            add_durability = math.min(uniqitem_cfg.durability - item_data.special_info.space_ring.cur_durability,
                item_data.special_info.space_ring.strong_value)
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg.cost, add_durability, true, cost_items, cost_coins)

        elseif smallType == ItemDefine.EItemSmallType.GhostRelic then
            if item_data.special_info.ghost_relic.strong_value <= 0 then
                return ErrorCode.StrongNotEnough
            end
            if item_data.special_info.ghost_relic.cur_durability >= uniqitem_cfg.durability then
                return ErrorCode.DurabilityMax
            end
            add_durability = math.min(uniqitem_cfg.durability - item_data.special_info.ghost_relic.cur_durability,
                item_data.special_info.ghost_relic.strong_value)
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg.cost, add_durability, true, cost_items, cost_coins)

        else
            return ErrorCode.ItemTypeMismatch
        end

        -- 获取镇山之宝修复耐久度货币消耗折扣
        local repair_discount = scripts.AweItem.GetRepairCostDiscount()

        -- 应用折扣到货币消耗
        if repair_discount > 0 and cost_coins then
            for coin_id, coin_data in pairs(cost_coins) do
                local original_count = coin_data.coin_count or coin_data.count
                if original_count then
                    local discounted_count = math.floor(original_count * (10000 - repair_discount) / 10000)
                    if coin_data.coin_count then
                        coin_data.coin_count = discounted_count
                    end
                    moon.info(string.format("PBClientItemRepairReqCmd: uid=%d, coin_id=%d, original=%d, discounted=%d, discount=%d",
                        context.uid, coin_id, original_count, discounted_count, repair_discount))
                end
            end
        end

        -- 检测道具是否足够
        errcode = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if errcode ~= ErrorCode.None then
            return errcode
        end
        errcode = scripts.Bag.CheckCoinsEnough(cost_coins)
        if errcode ~= ErrorCode.None then
            return errcode
        end

        -- 扣除道具
        if table.size(cost_items) > 0 then
            errcode = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_logs)
            if errcode ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(change_logs)
                return errcode
            end
        end
        if table.size(cost_coins) > 0 then
            errcode = scripts.Bag.DealCoins(cost_coins, change_logs)
            if errcode ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(change_logs)
                return errcode
            end
        end

        if smallType == ItemDefine.EItemSmallType.MagicItem then
            -- 增加法器耐久度
            item_data.special_info.magic_item.cur_durability = item_data.special_info.magic_item.cur_durability
                + add_durability
            item_data.special_info.magic_item.strong_value = item_data.special_info.magic_item.strong_value
                - add_durability

        elseif smallType == ItemDefine.EItemSmallType.HumanDiagrams
            or smallType == ItemDefine.EItemSmallType.GhostDiagrams then
            -- 增加八卦牌耐久度
            item_data.special_info.diagrams_item.cur_durability = item_data.special_info.diagrams_item.cur_durability
                + add_durability
            item_data.special_info.diagrams_item.strong_value = item_data.special_info.diagrams_item.strong_value
                - add_durability

        elseif smallType == ItemDefine.EItemSmallType.SpaceRing then
            -- 增加戒指耐久度
            item_data.special_info.space_ring.cur_durability = item_data.special_info.space_ring.cur_durability
                + add_durability
            item_data.special_info.space_ring.strong_value = item_data.special_info.space_ring.strong_value
                - add_durability

        elseif smallType == ItemDefine.EItemSmallType.GhostRelic then
            -- 增加诡器耐久度
            item_data.special_info.ghost_relic.cur_durability = item_data.special_info.ghost_relic.cur_durability
                + add_durability
            item_data.special_info.ghost_relic.strong_value = item_data.special_info.ghost_relic.strong_value
                - add_durability

        end

        -- 存储数据
        if not change_logs[BagDef.BagType.Cangku] then
            change_logs[BagDef.BagType.Cangku] = {}
        end
        scripts.Bag.AddLog(change_logs[BagDef.BagType.Cangku], req.msg.pos, old_item_data)
        if table.size(change_logs) > 0 then
            scripts.Bag.SaveAndLog(change_logs, ItemDef.ChangeReason.ItemRepair)
        end

        return ErrorCode.None, item_data
    end

    local errcode = repair_func()
    return context.S2C(context.net_id, CmdCode.PBClientItemRepairRspCmd, {
        code = errcode,
        error = "",
        uid = context.uid,
        repair_uniqid = req.msg.repair_uniqid or 0,
        pos = req.msg.pos or 0,
    }, req.msg_context.stub_id)
end

-- function User.PBUseSkinGiftReqCmd(req)
--     -- 参数验证
--     if not req.msg.uid or not req.msg.gift_id then
--         return context.S2C(context.net_id, CmdCode.PBUseSkinGiftRspCmd, {
--             code = ErrorCode.ParamInvalid,
--             error = "无效请求参数",
--             uid = context.uid,
--             gift_id = req.msg.gift_id or 0,
--         }, req.msg_context.stub_id)
--     end

--     -- 读取皮肤礼包表
-- end

local MAX_COMPOSITE_CNT_HARD_LIMIT = 9999

local function build_composite_weight_cache(composite_cfg)
    if not composite_cfg or not composite_cfg.weight then
        return nil
    end
    local entries = {}
    local total = 0
    for id, weight in pairs(composite_cfg.weight) do
        if weight and weight > 0 then
            total = total + weight
            table.insert(entries, { id = id, acc = total })
        end
    end
    if total <= 0 then
        return nil
    end
    return { total = total, entries = entries }
end

local function pick_weighted_composite_id(weight_cache)
    local entries = weight_cache.entries
    local target = math.random(1, weight_cache.total)
    local lo, hi = 1, #entries
    while lo < hi do
        local mid = math.floor((lo + hi) / 2)
        if entries[mid].acc < target then
            lo = mid + 1
        else
            hi = mid
        end
    end
    return entries[lo] and entries[lo].id or nil
end

function User.Composite(composite_cfg, add_roles, add_items, com_item_list, weight_cache)
    local random_rate = math.random(1, 10000)
    if random_rate > composite_cfg.rate then
        return { code = ErrorCode.CompositeFail, error = "合成失败" }
    end

    local use_weight = false
    local picked_id = nil
    if weight_cache and weight_cache.total and weight_cache.total > 0 then
        use_weight = true
        picked_id = pick_weighted_composite_id(weight_cache)
    else
        local total_weight = 0
        if composite_cfg.weight then
            for id, weight in pairs(composite_cfg.weight) do
                total_weight = total_weight + weight
            end
        end
        if total_weight > 0 then
            use_weight = true
            local random_weight = math.random(1, total_weight)
            for id, weight in pairs(composite_cfg.weight) do
                random_weight = random_weight - weight
                if random_weight <= 0 then
                    picked_id = id
                    break
                end
            end
        end
    end

    if use_weight then
        if picked_id and composite_cfg.item_id[picked_id] then
            if RoleDef.RoleDefine.RoleID.Start <= picked_id
                and picked_id <= RoleDef.RoleDefine.RoleID.End then
                if add_roles[picked_id] then
                    return { code = ErrorCode.RoleExist, error = "角色已拥有" }
                else
                    add_roles[picked_id] = 1
                end
            else
                if not add_items[picked_id] then
                    add_items[picked_id] = {
                        id = picked_id,
                        count = 0,
                        pos = 0,
                    }
                end
                add_items[picked_id].count = add_items[picked_id].count + composite_cfg.item_id[picked_id]
                table.insert(com_item_list, picked_id)
            end
        end
    else
        if RoleDef.RoleDefine.RoleID.Start <= composite_cfg.item_id
            and composite_cfg.item_id <= RoleDef.RoleDefine.RoleID.End then
            if add_roles[composite_cfg.item_id] then
                return { code = ErrorCode.RoleExist, error = "角色已拥有" }
            else
                add_roles[composite_cfg.item_id] = 1
            end
        else
            if not add_items[composite_cfg.item_id] then
                add_items[composite_cfg.item_id] = {
                    id = composite_cfg.item_id,
                    count = 0,
                    pos = 0,
                }
            end
            add_items[composite_cfg.item_id].count = add_items[composite_cfg.item_id].count + composite_cfg.num
            table.insert(com_item_list, composite_cfg.item_id)
        end
    end

    -- 检测是否可以添加
    -- for _, roleid in pairs(add_roles) do
    --     local role_info = scripts.Role.GetRoleInfo(roleid)
    --     if role_info then
    --         return { code = ErrorCode.RoleExist, error = "角色已拥有" }
    --     end
    -- end
    -- if table.size(add_items) > 0 then
    --     local err_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, add_items, 0)
    --     if err_code ~= ErrorCode.None then
    --         return { code = err_code, error = "背包空间不足" }
    --     end
    -- end

    return { code = ErrorCode.None, error = "合成成功" }
end

local function can_send_composite_overflow_mail()
    local mail_id_cfg = CommonCfgDef.getConf("CompositeOverflowMail")
    if not mail_id_cfg or not mail_id_cfg.value then
        moon.error("can_send_composite_overflow_mail CompositeOverflowMail cfg missing")
        return false
    end
    local mail_cfg = GameCfg.ImmediatelyEmailTemplateConfig[mail_id_cfg.value]
    if not mail_cfg or mail_cfg.is_active == 0 then
        moon.error("can_send_composite_overflow_mail config not active id=", mail_id_cfg.value)
        return false
    end
    if not scripts.UserModel.GetMails() then
        moon.error("can_send_composite_overflow_mail GetMails failed")
        return false
    end
    if not scripts.Mail.HasSafeSlot() then
        return false
    end
    return true
end

local function send_composite_overflow_mail(stack_items, unstack_items)
    local mail_id_cfg = CommonCfgDef.getConf("CompositeOverflowMail")
    if not mail_id_cfg or not mail_id_cfg.value then
        moon.error("send_composite_overflow_mail CompositeOverflowMail cfg missing")
        return false
    end

    local items_simple = {}
    for item_id, item in pairs(stack_items) do
        local new_simple_item = ItemDef.newItemSimple()
        new_simple_item.config_id = item_id
        new_simple_item.item_count = item.common_info.item_count
        items_simple[item_id] = new_simple_item
    end
    local item_datas = {}
    for _, item_data in pairs(unstack_items) do
        table.insert(item_datas, item_data)
    end

    local mail_ret = scripts.Mail.RecvImmediateMail(mail_id_cfg.value, items_simple, item_datas, {}, nil, false)
    if not mail_ret then
        moon.error(string.format("send_composite_overflow_mail failed uid=%d mail_cfg_id=%s",
            context.uid, tostring(mail_id_cfg.value)))
        return false
    end
    return true
end

function User.PBSureCompositeReqCmd(req)
    -- 参数验证
    if not req.msg.uid
        or not req.msg.composite_id
        or not req.msg.composite_cnt
        or req.msg.composite_cnt <= 0 then
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            composite_id = req.msg.composite_id or 0,
        }, req.msg_context.stub_id)
    end
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, {
            code = ErrorCode.LockItemRole,
            error = "对局锁定期间不可合成",
            uid = context.uid,
            composite_id = req.msg.composite_id or 0,
            composite_cnt = req.msg.composite_cnt or 0,
        }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        composite_id = req.msg.composite_id or 0,
        composite_cnt = req.msg.composite_cnt or 0,
    }
    local composite_cfg = GameCfg.Composite[req.msg.composite_id]
    if not composite_cfg then
        rsp_msg.code = ErrorCode.ConfigError
        rsp_msg.error = "配置不存在"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    local effective_max = math.min(composite_cfg.max_num or 1, MAX_COMPOSITE_CNT_HARD_LIMIT)
    if req.msg.composite_cnt <= 0 or req.msg.composite_cnt > effective_max then
        rsp_msg.code = ErrorCode.ParamInvalid
        rsp_msg.error = "超出单次最大合成数量"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    -- 镇山之宝跳过配方检测（item_id在1016000-1016499范围内）；灵宠召唤(1017000-1017999)同样豁免
    local item_id = composite_cfg.item_id
    local is_num_id = type(item_id) == "number"
    local is_awe_item = is_num_id and item_id >= ItemDefine.AweItem.start and item_id <= ItemDefine.AweItem.End
    local is_ghost_summon = is_num_id and item_id >= GhostDef.GhostDefine.GhostID.Start and item_id <= GhostDef.GhostDefine.GhostID.End
    if not is_awe_item and not is_ghost_summon and not scripts.ItemImage.GetCompositeFormula(req.msg.composite_id) then
        rsp_msg.code = ErrorCode.FormulaNoUnlock
        rsp_msg.error = "配方未解锁"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(composite_cfg.cost, req.msg.composite_cnt, true, cost_items, cost_coins)

    -- 检测道具是否足够
    rsp_msg.code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "道具不足"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    rsp_msg.code = scripts.Bag.CheckCoinsEnough(cost_coins)
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "货币不足"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local add_roles = {}
    local add_items = {}
    local com_item_list = {}
    for i = 1, req.msg.composite_cnt do
        local composite_ret = User.Composite(composite_cfg, add_roles, add_items, com_item_list)
        if composite_ret.code ~= ErrorCode.None
            and composite_ret.code ~= ErrorCode.CompositeFail then
            rsp_msg.code = composite_ret.code
            rsp_msg.error = composite_ret.error
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    -- 检测是否可以添加
    if table.size(add_roles) > 0 and not scripts.UserModel.GetRoles() then
        rsp_msg.code = ErrorCode.ServerInternalError
        rsp_msg.error = "角色数据异常"
        return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    for roleid, _ in pairs(add_roles) do
        local role_info = scripts.Role.GetRoleInfo(roleid)
        if role_info then
            rsp_msg.code = ErrorCode.RoleExist
            rsp_msg.error = "角色已拥有"
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
        local role_cfg = GameCfg.HumanRole[roleid]
        if not role_cfg then
            rsp_msg.code = ErrorCode.ConfigError
            rsp_msg.error = "配置不存在"
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    local ok, stack_items, unstack_items, deal_coins = false, {}, {}, {}
    if is_ghost_summon then
        -- 灵宠召唤走制造流程: 生成封灵魂瓮入仓库(满仓直接提示拒绝制造, 不走溢出邮件)
        local urn_add_items = {}
        local ok_count = 0
        for _ = 1, req.msg.composite_cnt do
            if add_items[item_id] and add_items[item_id].count > 0 then
                ok_count = add_items[item_id].count
                break
            end
        end
        for _ = 1, ok_count do
            local urn_item, _, uerr = scripts.Ghost.CreateSealedGhostItem(item_id)
            if uerr ~= ErrorCode.None or not urn_item then
                rsp_msg.code = uerr ~= ErrorCode.None and uerr or ErrorCode.ConfigError
                rsp_msg.error = "生成灵宠魂瓮失败"
                return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
            table.insert(unstack_items, urn_item)
            local uid_cfg = urn_item.common_info.config_id
            if not urn_add_items[uid_cfg] then
                urn_add_items[uid_cfg] = { id = uid_cfg, count = 0, pos = 0 }
            end
            urn_add_items[uid_cfg].count = urn_add_items[uid_cfg].count + 1
        end
        if ok_count > 0 then
            add_items = urn_add_items
        end
        ok = true
    elseif table.size(add_items) > 0 then
        ok = ItemDefine.GetItemDataFromIdCount(add_items, {}, stack_items, unstack_items, deal_coins)
        if not ok then
            rsp_msg.code = ErrorCode.ConfigError
            rsp_msg.error = "配置错误"
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    local bag_change_log = {}
    local change_roles = {}
    -- 扣除道具消耗
    if table.size(cost_items) > 0 then
        rsp_msg.code = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        rsp_msg.code = scripts.Bag.DealCoins(cost_coins, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    local space_code = ErrorCode.None
    local has_out_items = (table.size(stack_items) + table.size(unstack_items) > 0)
    if has_out_items then
        -- 扣材料后按实时 baginfo.items 检测空位：计入本次消耗腾出的格子；仍满仓则转邮件补发
        space_code = scripts.Bag.CheckEmptyFromItems(BagDef.BagType.Cangku, add_items, 0)
        if space_code == ErrorCode.BagFull then
            if is_ghost_summon or not can_send_composite_overflow_mail() then
                scripts.Bag.RollBackWithChange(bag_change_log)
                if not is_ghost_summon and not scripts.Mail.HasSafeSlot() then
                    rsp_msg.code = ErrorCode.BagAndMailFull
                    rsp_msg.error = "仓库和邮箱均已满，请先清理后再操作"
                else
                    rsp_msg.code = ErrorCode.BagFull
                    rsp_msg.error = is_ghost_summon and "仓库空间不足，无法召唤" or "背包空间不足"
                end
                return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
        elseif space_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            rsp_msg.code = space_code
            rsp_msg.error = "背包校验失败"
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    -- 先执行物品入仓/溢出邮件补发，确保失败时不会留下已添加的角色半程状态
    if has_out_items then
        if space_code == ErrorCode.None then
            rsp_msg.code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
            if rsp_msg.code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
        elseif space_code == ErrorCode.BagFull then
            if not send_composite_overflow_mail(stack_items, unstack_items) then
                scripts.Bag.RollBackWithChange(bag_change_log)
                if not scripts.Mail.HasSafeSlot() then
                    rsp_msg.code = ErrorCode.BagAndMailFull
                    rsp_msg.error = "仓库和邮箱均已满，请先清理后再操作"
                else
                    rsp_msg.code = ErrorCode.BagFull
                    rsp_msg.error = "背包空间不足"
                end
                return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
            rsp_msg.error = "COMPOSITE_OVERFLOW_MAIL"
            moon.info(string.format("PBSureCompositeReqCmd warehouse full, sent overflow mail: uid=%d composite_id=%d cnt=%d",
                context.uid, req.msg.composite_id, req.msg.composite_cnt))
        end
    end

    for roleid, _ in pairs(add_roles) do
        rsp_msg.code = scripts.Role.AddRole(roleid)
        if rsp_msg.code ~= ErrorCode.None then
            rsp_msg.code = ErrorCode.RoleAddFail
            rsp_msg.error = "角色添加失败"

            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end

        change_roles[roleid] = "AddRole"
    end

    if table.size(add_items) > 0 and not has_out_items then
        rsp_msg.code = User.SpecialComposite(add_items)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    -- 执行完成回复
    context.S2C(context.net_id, CmdCode.PBSureCompositeRspCmd, rsp_msg, req.msg_context.stub_id)

    -- 数据存储更新
    -- local save_bags = {}
    -- for bagType, _ in pairs(bag_change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- scripts.Bag.SaveAndLog(save_bags, bag_change_log)
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.ItemComposite)

    if table.size(change_roles) > 0 then
        scripts.Role.SaveAndLog(change_roles)
    end

    -- 触发制作道具次数
    local target_prop_cnt = {}
    for _, com_item_id in pairs(com_item_list) do
        local prop = 0
        local item_cfg = GameCfg.Item[com_item_id]
        if item_cfg and item_cfg.type2 then
            prop = item_cfg.type2
        else
            local uniqitem_cfg = GameCfg.UniqueItem[com_item_id]
            if uniqitem_cfg and uniqitem_cfg.type2 then
                prop = uniqitem_cfg.type2
            end
        end
        if prop > 0 then
            if not target_prop_cnt[prop] then
                target_prop_cnt[prop] = 0
            end
            target_prop_cnt[prop] = target_prop_cnt[prop] + 1
        end
    end
    if table.size(add_roles) > 0 then
        if not target_prop_cnt[5] then
            target_prop_cnt[5] = 0
        end
        target_prop_cnt[5] = target_prop_cnt[5] + table.size(add_roles)
    end
    for prop, cnt in pairs(target_prop_cnt) do
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.MAKE_ITEM_CNT,
            { composite_cfg.show_ui, composite_cfg.id, prop }, cnt)
    end
end

function User.PBRandomCompositeReqCmd(req)
    -- 参数验证
    if not req.msg.uid
        or not req.msg.composite_id
        or not req.msg.composite_cnt
        or req.msg.composite_cnt <= 0 then
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = req.msg.uid,
            composite_id = req.msg.composite_id or 0,
        }, req.msg_context.stub_id)
    end
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, {
            code = ErrorCode.LockItemRole,
            error = "对局锁定期间不可合成",
            uid = context.uid,
            composite_id = req.msg.composite_id or 0,
            composite_cnt = req.msg.composite_cnt or 0,
            add_items = {},
        }, req.msg_context.stub_id)
    end

    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        composite_id = req.msg.composite_id,
        composite_cnt = req.msg.composite_cnt,
        add_items = {},
    }
    local composite_cfg = GameCfg.RandomComposite[req.msg.composite_id]
    if not composite_cfg then
        rsp_msg.code = ErrorCode.ConfigError
        rsp_msg.error = "配置不存在"
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    local effective_max = math.min(composite_cfg.max_num or 1, MAX_COMPOSITE_CNT_HARD_LIMIT)
    if req.msg.composite_cnt <= 0 or req.msg.composite_cnt > effective_max then
        rsp_msg.code = ErrorCode.ParamInvalid
        rsp_msg.error = "超出单次最大合成数量"
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local cost_items = {}
    local cost_coins = {}
    ItemDefine.GetItemsFromCfg(composite_cfg.cost, req.msg.composite_cnt, true, cost_items, cost_coins)

    -- 检测道具是否足够
    rsp_msg.code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "道具不足"
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    rsp_msg.code = scripts.Bag.CheckCoinsEnough(cost_coins)
    if rsp_msg.code ~= ErrorCode.None then
        rsp_msg.error = "货币不足"
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    local add_roles = {}
    local add_items = {}
    local com_item_list = {}
    local weight_cache = build_composite_weight_cache(composite_cfg)
    for i = 1, req.msg.composite_cnt do
        local composite_ret = User.Composite(composite_cfg, add_roles, add_items, com_item_list, weight_cache)
        if composite_ret.code ~= ErrorCode.None
            and composite_ret.code ~= ErrorCode.CompositeFail then
            rsp_msg.code = composite_ret.code
            rsp_msg.error = composite_ret.error
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    -- 检测是否可以添加
    if table.size(add_roles) > 0 and not scripts.UserModel.GetRoles() then
        rsp_msg.code = ErrorCode.ServerInternalError
        rsp_msg.error = "角色数据异常"
        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
    end
    for roleid, _ in pairs(add_roles) do
        local role_info = scripts.Role.GetRoleInfo(roleid)
        if role_info then
            rsp_msg.code = ErrorCode.RoleExist
            rsp_msg.error = "角色已拥有"
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
        local role_cfg = GameCfg.HumanRole[roleid]
        if not role_cfg then
            rsp_msg.code = ErrorCode.ConfigError
            rsp_msg.error = "配置不存在"
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    local ok, stack_items, unstack_items, deal_coins = false, {}, {}, {}
    local is_ghost_summon = false
    if table.size(add_items) > 0 then
        local ghost_add_items = {}
        local normal_add_items = {}
        for out_id, out_info in pairs(add_items) do
            if type(out_id) == "number"
                and out_id >= GhostDef.GhostDefine.GhostID.Start
                and out_id <= GhostDef.GhostDefine.GhostID.End then
                ghost_add_items[out_id] = out_info
                is_ghost_summon = true
            else
                normal_add_items[out_id] = out_info
            end
        end
        if is_ghost_summon then
            local merged_add_items = {}
            for k, v in pairs(normal_add_items) do
                merged_add_items[k] = v
            end
            for gid, ginfo in pairs(ghost_add_items) do
                local ok_count = (ginfo and ginfo.count) or 0
                for _ = 1, ok_count do
                    local urn_item, _, uerr = scripts.Ghost.CreateSealedGhostItem(gid)
                    if uerr ~= ErrorCode.None or not urn_item then
                        rsp_msg.code = uerr ~= ErrorCode.None and uerr or ErrorCode.ConfigError
                        rsp_msg.error = "生成灵宠魂瓮失败"
                        return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
                    end
                    table.insert(unstack_items, urn_item)
                    local uid_cfg = urn_item.common_info.config_id
                    if not merged_add_items[uid_cfg] then
                        merged_add_items[uid_cfg] = { id = uid_cfg, count = 0, pos = 0 }
                    end
                    merged_add_items[uid_cfg].count = merged_add_items[uid_cfg].count + 1
                end
            end
            add_items = merged_add_items
            if table.size(normal_add_items) > 0 then
                ok = ItemDefine.GetItemDataFromIdCount(normal_add_items, {}, stack_items, unstack_items, deal_coins)
                if not ok then
                    rsp_msg.code = ErrorCode.ConfigError
                    rsp_msg.error = "配置错误"
                    return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
                end
            else
                ok = true
            end
        else
            ok = ItemDefine.GetItemDataFromIdCount(add_items, {}, stack_items, unstack_items, deal_coins)
            if not ok then
                rsp_msg.code = ErrorCode.ConfigError
                rsp_msg.error = "配置错误"
                return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
        end
    end

    local bag_change_log = {}
    local change_roles = {}
    -- 扣除道具消耗
    if table.size(cost_items) > 0 then
        rsp_msg.code = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end
    if table.size(cost_coins) > 0 then
        rsp_msg.code = scripts.Bag.DealCoins(cost_coins, bag_change_log)
        if rsp_msg.code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    local space_code = ErrorCode.None
    local has_out_items = (table.size(stack_items) + table.size(unstack_items) > 0)
    if has_out_items then
        -- 扣材料后按实时 baginfo.items 检测空位：计入本次消耗腾出的格子；仍满仓则转邮件补发
        space_code = scripts.Bag.CheckEmptyFromItems(BagDef.BagType.Cangku, add_items, 0)
        if space_code == ErrorCode.BagFull then
            if is_ghost_summon then
                scripts.Bag.RollBackWithChange(bag_change_log)
                rsp_msg.code = ErrorCode.BagFull
                rsp_msg.error = "仓库空间不足，无法召唤"
                return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            elseif not can_send_composite_overflow_mail() then
                scripts.Bag.RollBackWithChange(bag_change_log)
                if not scripts.Mail.HasSafeSlot() then
                    rsp_msg.code = ErrorCode.BagAndMailFull
                    rsp_msg.error = "仓库和邮箱均已满，请先清理后再操作"
                else
                    rsp_msg.code = ErrorCode.BagFull
                    rsp_msg.error = "背包空间不足"
                end
                return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
        elseif space_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            rsp_msg.code = space_code
            rsp_msg.error = "背包校验失败"
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end
    end

    -- 先执行物品入仓/溢出邮件补发，确保失败时不会留下已添加的角色半程状态
    if has_out_items then
        if space_code == ErrorCode.None then
            rsp_msg.code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
            if rsp_msg.code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
        elseif space_code == ErrorCode.BagFull then
            if not send_composite_overflow_mail(stack_items, unstack_items) then
                scripts.Bag.RollBackWithChange(bag_change_log)
                if not scripts.Mail.HasSafeSlot() then
                    rsp_msg.code = ErrorCode.BagAndMailFull
                    rsp_msg.error = "仓库和邮箱均已满，请先清理后再操作"
                else
                    rsp_msg.code = ErrorCode.BagFull
                    rsp_msg.error = "背包空间不足"
                end
                return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
            end
            rsp_msg.error = "COMPOSITE_OVERFLOW_MAIL"
            moon.info(string.format("PBRandomCompositeReqCmd warehouse full, sent overflow mail: uid=%d composite_id=%d cnt=%d",
                context.uid, req.msg.composite_id, req.msg.composite_cnt))
        end
    end

    for roleid, _ in pairs(add_roles) do
        rsp_msg.code = scripts.Role.AddRole(roleid)
        if rsp_msg.code ~= ErrorCode.None then
            rsp_msg.code = ErrorCode.RoleAddFail
            rsp_msg.error = "角色添加失败"

            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)
        end

        change_roles[roleid] = "AddRole"
    end

    if table.size(stack_items) > 0 then
        for item_id, item_data in pairs(stack_items) do
            table.insert(rsp_msg.add_items, item_data)
        end
    end
    if table.size(unstack_items) > 0 then
        for _, item_data in pairs(unstack_items) do
            table.insert(rsp_msg.add_items, item_data)
        end
    end

    -- 执行完成回复
    context.S2C(context.net_id, CmdCode.PBRandomCompositeRspCmd, rsp_msg, req.msg_context.stub_id)

    -- 数据存储更新
    -- local save_bags = {}
    -- for bagType, _ in pairs(bag_change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- scripts.Bag.SaveAndLog(save_bags, bag_change_log)
    scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.ItemComposite)

    if table.size(change_roles) > 0 then
        scripts.Role.SaveAndLog(change_roles)
    end
end

function User.PBInlayTabooWordReqCmd(req)
    if context.lock_item_role == 1 then
        return context.S2C(context.net_id, CmdCode.PBInlayTabooWordRspCmd, {
            code = ErrorCode.LockItemRole,
            error = "变更操作被锁定",
            uid = context.uid,
            roleid = (req.msg and req.msg.roleid) or 0,
            ghost_uniqid = (req.msg and req.msg.ghost_uniqid) or 0,
            inlay_type = (req.msg and req.msg.inlay_type) or 0,
            uniqid = (req.msg and req.msg.uniqid) or 0,
            tabooword_id = (req.msg and req.msg.tabooword_id) or 0,
        }, req.msg_context.stub_id)
    end
    -- 参数验证
    if not req.msg.uid
        or not req.msg.inlay_type
        or not req.msg.uniqid
        or not req.msg.tabooword_id then
        return context.S2C(context.net_id, CmdCode.PBInlayTabooWordRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = req.msg.uid,
            roleid = req.msg.roleid or 0,
            ghost_uniqid = req.msg.ghost_uniqid or 0,
            inlay_type = req.msg.inlay_type or 0,
            uniqid = req.msg.uniqid or 0,
            tabooword_id = req.msg.tabooword_id or 0,
        }, req.msg_context.stub_id)
    end

    local rsp_msg = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        roleid = req.msg.roleid or 0,
        ghost_uniqid = req.msg.ghost_uniqid or 0,
        inlay_type = req.msg.inlay_type or 0,
        uniqid = req.msg.uniqid or 0,
        tabooword_id = req.msg.tabooword_id or 0,
    }
    local bag_change_log = nil
    local change_roles = {}
    local change_ghosts = {}
    local change_ghost_config_id = nil
    if req.msg.inlay_type == 1 then
        -- 法器
        if req.msg.roleid and req.msg.roleid > 0 then
            rsp_msg.code, bag_change_log = scripts.Role.InlayTabooWord(req.msg.roleid, req.msg.tabooword_id,
                req.msg.inlay_type, req.msg.uniqid)
            change_roles[req.msg.roleid] = "InlayTabooWord"
        else
            rsp_msg.code, bag_change_log = scripts.Bag.InlayTabooWord(req.msg.tabooword_id, req.msg.inlay_type,
                req.msg.uniqid)
        end
    elseif req.msg.inlay_type == 2 then
        -- 八卦牌
        if req.msg.roleid and req.msg.roleid > 0 then
            rsp_msg.code, bag_change_log = scripts.Role.InlayTabooWord(req.msg.roleid, req.msg.tabooword_id,
                req.msg.inlay_type, req.msg.uniqid)
            change_roles[req.msg.roleid] = "InlayTabooWord"
        -- elseif req.msg.ghost_uniqid and req.msg.ghost_uniqid > 0 then
        --     rsp_msg.code, bag_change_log, change_ghost_config_id = scripts.Ghost.InlayTabooWord(req.msg.ghost_uniqid,
        --     req.msg.tabooword_id, req.msg.inlay_type, req.msg.uniqid)
        --     change_ghosts[req.msg.ghost_uniqid] = "InlayTabooWord"
        else
            rsp_msg.code, bag_change_log = scripts.Bag.InlayTabooWord(req.msg.tabooword_id, req.msg.inlay_type,
                req.msg.uniqid)
        end
    elseif req.msg.inlay_type == 3 then
        -- 戒指
        if req.msg.roleid and req.msg.roleid > 0 then
            rsp_msg.code, bag_change_log = scripts.Role.InlayTabooWord(req.msg.roleid, req.msg.tabooword_id,
                req.msg.inlay_type, req.msg.uniqid)
            change_roles[req.msg.roleid] = "InlayTabooWord"
        else
            rsp_msg.code, bag_change_log = scripts.Bag.InlayTabooWord(req.msg.tabooword_id, req.msg.inlay_type,
                req.msg.uniqid)
        end
    else
        rsp_msg.code = ErrorCode.InlayTypeInvalid
        rsp_msg.error = "镶嵌类型错误"
    end

    if rsp_msg.code ~= ErrorCode.None or not bag_change_log then
        return context.S2C(context.net_id, CmdCode.PBInlayTabooWordRspCmd, rsp_msg, req.msg_context.stub_id)
    end

    context.S2C(context.net_id, CmdCode.PBInlayTabooWordRspCmd, rsp_msg, req.msg_context.stub_id)

    -- 数据存储更新
    -- local save_bags = {}
    -- for bagType, _ in pairs(bag_change_log) do
    --     save_bags[bagType] = 1
    -- end
    -- scripts.Bag.SaveAndLog(save_bags, bag_change_log)
    if table.size(change_roles) > 0 then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.InlayItem, req.msg.roleid)
    -- elseif table.size(change_ghosts) > 0 and change_ghost_config_id then
    --     scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.InlayItem, 0, change_ghost_config_id,
    --         req.msg.ghost_uniqid)
    else
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.InlayItem)
    end

    if table.size(change_roles) > 0 then
        scripts.Role.SaveAndLog(change_roles)
    -- elseif table.size(change_ghosts) > 0 then
    --     scripts.Ghost.SaveAndLog(change_ghosts)
    end

    -- 触发镶嵌讳字次数
    local item_cfg = GameCfg.Item[req.msg.tabooword_id]
    if item_cfg and item_cfg.type2 then
        scripts.Mission.TriggerCondition(MissionDef.EConditionIds.INLAY_TABOO_WORD_CNT,
            { req.msg.tabooword_id, item_cfg.type2 }, 1)
    end
end

function User.PBModNickNameReqCmd(req)
    -- 参数验证
    if not req.msg.uid
        or not req.msg.nick_name
        or req.msg.nick_name == ""
        or not utf8.len(req.msg.nick_name)
        or utf8.len(req.msg.nick_name) > MAX_NICK_LEN then
        return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = req.msg.uid,
            nick_name = req.msg.nick_name or "",
        }, req.msg_context.stub_id)
    end
    -- 禁止主动取"违规昵称"开头(该前缀保留给系统强制整改使用)
    if req.msg.nick_name:sub(1, #FORCE_NICK_PREFIX) == FORCE_NICK_PREFIX then
        return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = req.msg.uid,
            nick_name = req.msg.nick_name,
        }, req.msg_context.stub_id)
    end

    local quest_uid = Database.RedisGetNick(context.addr_db_redis, req.msg.nick_name)
    moon.warn("quest_uid = ", quest_uid)
    if quest_uid > 0 then
        return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
            code = ErrorCode.NicknameAlreadyExist,
            error = "昵称已存在",
            uid = req.msg.uid,
            nick_name = req.msg.nick_name or "",
        }, req.msg_context.stub_id)
    end

    local nickname_fields = {
        ProtoEnum.UserAttrType.nick_name,
    }
    local user_attr = User.GetOnlineUserAttr(nickname_fields)
    moon.warn(string.format("user_attr res = %s", json.pretty_encode(user_attr)))
    if not user_attr[ProtoEnum.UserAttrType.nick_name]
        or user_attr[ProtoEnum.UserAttrType.nick_name] == "" then
        -- 修复调用SetUserAttr的方式，创建一个包含属性和值的表
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.nick_name] = req.msg.nick_name
        User.SetUserAttr(update_user_attr, true)
        Database.RedisSetNick(context.addr_db_redis, req.msg.nick_name, context.uid)
        Database.updateusernickname(context.addr_db_user, context.uid, req.msg.nick_name)
    else
        local old_nick_name = user_attr[ProtoEnum.UserAttrType.nick_name]
        if old_nick_name == req.msg.nick_name then
            return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
                code = ErrorCode.NicknameAlreadyExist,
                error = "昵称与当前昵称相同",
                uid = req.msg.uid,
                nick_name = user_attr[ProtoEnum.UserAttrType.nick_name],
            }, req.msg_context.stub_id)
        end

        local init_cfg = GameCfg.Init[1]
        if not init_cfg then
            return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
                code = ErrorCode.ConfigError,
                error = "初始化配置错误",
                uid = req.msg.uid,
                nick_name = old_nick_name,
            }, req.msg_context.stub_id)
        end

        local cost_items = {}
        cost_items[init_cfg.named_item] = {
            id = init_cfg.named_item,
            count = -1,
            pos = 0,
        }
        -- 检测道具是否足够
        local bag_cost_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if bag_cost_code ~= ErrorCode.None then
            return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
                code = bag_cost_code,
                error = "道具不足",
                uid = req.msg.uid,
                nick_name = old_nick_name,
            }, req.msg_context.stub_id)
        end

        if table.size(cost_items) > 0 then
            local bag_change_log = {}
            local errcode = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
            if errcode ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
                    code = errcode,
                    error = "道具不足",
                    uid = req.msg.uid,
                    nick_name = old_nick_name,
                }, req.msg_context.stub_id)
            end
            scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.ModNickName)
        end

        Database.RedisDelNick(context.addr_db_redis, old_nick_name)
        local update_user_attr = {}
        update_user_attr[ProtoEnum.UserAttrType.nick_name] = req.msg.nick_name
        User.SetUserAttr(update_user_attr, true)
        Database.RedisSetNick(context.addr_db_redis, req.msg.nick_name, context.uid)
        Database.updateusernickname(context.addr_db_user, context.uid, req.msg.nick_name)
    end

    local new_nick_name = req.msg.nick_name
    if scripts.InviteFriend and scripts.InviteFriend.OnNickNameChanged then
        scripts.InviteFriend.OnNickNameChanged(new_nick_name)
    end
    moon.async(function()
        clusterd.call(3004, "rank", "RankMgr.UpdatePlayerInfo", {
            uid = context.uid,
            info = {name = new_nick_name}
        })
    end)

    return context.S2C(context.net_id, CmdCode.PBModNickNameRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = req.msg.uid,
        nick_name = req.msg.nick_name,
    }, req.msg_context.stub_id)
end

function User.OpenGift(item_cfg, msg_data, bag_change_log, add_roles)
    local err_code = ErrorCode.ItemTypeMismatch
    local reward_cfg_list = {}
    if item_cfg.use_type == 4 then
        -- 普通礼包
        if not item_cfg.use_award or table.size(item_cfg.use_award) == 0 then
            err_code = ErrorCode.ConfigError
            return err_code
        end
        for item_id, item_cnt in pairs(item_cfg.use_award) do
            if not reward_cfg_list[item_id] then
                reward_cfg_list[item_id] = 0
            end
            reward_cfg_list[item_id] = reward_cfg_list[item_id] + (item_cnt * msg_data.use_item_cnt)
        end
    elseif item_cfg.use_type == 5 then
        -- 自选礼包
        if not item_cfg.use_award or table.size(item_cfg.use_award) == 0 then
            err_code = ErrorCode.ConfigError
            return err_code
        end
        if not item_cfg.award_count
            or item_cfg.award_count <= 0
            or item_cfg.award_count >= table.size(item_cfg.use_award) then
            err_code = ErrorCode.ConfigError
            return err_code
        end
        if not msg_data.choose_item_ids or table.size(msg_data.choose_item_ids) ~= item_cfg.award_count then
            err_code = ErrorCode.ParamInvalid
            return err_code
        end
        for item_id, _ in pairs(msg_data.choose_item_ids) do
            if not item_cfg.use_award[item_id] then
                err_code = ErrorCode.ParamInvalid
                return err_code
            end
            if not reward_cfg_list[item_id] then
                reward_cfg_list[item_id] = 0
            end
            reward_cfg_list[item_id] = reward_cfg_list[item_id] + (item_cfg.use_award[item_id] * msg_data.use_item_cnt)
        end
    elseif item_cfg.use_type == 6 then
        -- 随机礼包
        if not msg_data.use_item_cnt or msg_data.use_item_cnt <= 0 or msg_data.use_item_cnt > 10 then
            moon.error("msg_data.use_item_cnt error")
            err_code = ErrorCode.ParamInvalid
            return err_code
        end
        if not item_cfg.use_award or table.size(item_cfg.use_award) == 0 then
            moon.error("use_award error")
            err_code = ErrorCode.ConfigError
            return err_code
        end
        if not item_cfg.award_count
            or item_cfg.award_count <= 0
            or item_cfg.award_count >= table.size(item_cfg.use_award) then
            moon.error("award_count error")
            err_code = ErrorCode.ConfigError
            return err_code
        end
        if not item_cfg.award_weight or table.size(item_cfg.award_weight) ~= table.size(item_cfg.use_award) then
            moon.error("award_weight error")
            err_code = ErrorCode.ConfigError
            return err_code
        else
            for item_id, item_cnt in pairs(item_cfg.use_award) do
                if not item_cfg.award_weight[item_id] then
                    moon.error("award_weight item error")
                    err_code = ErrorCode.ConfigError
                    return err_code
                end
            end
        end
        if not item_cfg.award_repetition
            or (item_cfg.award_repetition ~= 1 and item_cfg.award_repetition ~= 2) then
            moon.error("award_repetition error")
            err_code = ErrorCode.ConfigError
            return err_code
        end
        
        for i = 1, msg_data.use_item_cnt do
            local id_weight = table.copy(item_cfg.award_weight, true)
            for j = 1, item_cfg.award_count do
                local rand_item_id = scripts.Item.RangeTags(id_weight)
                if rand_item_id == 0 then
                    moon.error("rand_item_id error")
                    err_code = ErrorCode.ConfigError
                    return err_code
                end
                if not item_cfg.use_award[rand_item_id] then
                    moon.error("use_award rand_item_id error")
                    err_code = ErrorCode.ConfigError
                    return err_code
                end
                if not reward_cfg_list[rand_item_id] then
                    reward_cfg_list[rand_item_id] = 0
                end
                reward_cfg_list[rand_item_id] = reward_cfg_list[rand_item_id] + item_cfg.use_award[rand_item_id]

                if item_cfg.award_repetition == 1 then
                    id_weight[rand_item_id] = nil
                end
            end
        end
    else
        return err_code
    end

    if table.size(reward_cfg_list) == 0 then
        moon.error("reward_cfg_list error")
        err_code = ErrorCode.ConfigError
        return err_code
    end

    -- 检测是否有角色
    for reward_id, reward_cnt in pairs(reward_cfg_list) do
        if RoleDef.RoleDefine.RoleID.Start <= reward_id
            and reward_id <= RoleDef.RoleDefine.RoleID.End then
            if reward_cnt > 1 or add_roles[reward_id] then
                return ErrorCode.UseGiftNumError
            end
            add_roles[reward_id] = 1
        end
    end
    -- 检测角色是否可以获得
    if table.size(add_roles) > 0 then
        local role_err_code = scripts.Role.CheckAddRoles(add_roles)
        if role_err_code ~= ErrorCode.None then
            return role_err_code
        end

        -- 将角色从reward_cfg_list中移除
        for role_id, _ in pairs(add_roles) do
            reward_cfg_list[role_id] = nil
        end
    end

    local add_items, add_coins = {}, {}
    ItemDefine.GetItemsFromCfg(reward_cfg_list, 1, false, add_items, add_coins)
    err_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, add_items, 0)
    if err_code ~= ErrorCode.None then
        moon.error(string.format("User.OpenGift CheckEmptyEnough err:\n%s", json.pretty_encode(add_items)))
        return err_code
    end

    local stack_items, unstack_items, deal_coins = {}, {}, {}
    local ok = ItemDefine.GetItemDataFromIdCount(add_items, add_coins, stack_items, unstack_items, deal_coins)
    if not ok then
        moon.error(string.format("User.OpenGift GetItemDataFromIdCount err:\n%s", json.pretty_encode(add_items)))
        err_code = ErrorCode.ConfigError
        return err_code
    end
    local item_data_list = {}
    if table.size(stack_items) > 0 then
        for item_id, item_data in pairs(stack_items) do
            table.insert(item_data_list, item_data)
        end
    end
    if table.size(unstack_items) > 0 then
        for _, item_data in pairs(unstack_items) do
            table.insert(item_data_list, item_data)
        end
    end
    local coin_data_list = {}
    if table.size(deal_coins) > 0 then
        for coin_id, coin_data in pairs(deal_coins) do
            table.insert(coin_data_list, coin_data)
        end
    end
    
    -- 添加道具
    if table.size(stack_items) + table.size(unstack_items) > 0 then
        err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("User.OpenGift AddItems stack_items err:\n%s",
                json.pretty_encode(stack_items)))
            moon.error(string.format("User.OpenGift AddItems unstack_items err:\n%s",
                json.pretty_encode(unstack_items)))
            return err_code
        end
    end
    if table.size(deal_coins) > 0 then
        err_code = scripts.Bag.DealCoins(deal_coins, bag_change_log, true)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("User.OpenGift DealCoins err:\n%s", json.pretty_encode(deal_coins)))
            return err_code
        end
    end

    return err_code, item_data_list, coin_data_list
end

function User.OpenUniqueGift(item_cfg, msg_data, bag_change_log)
    local err_code = ErrorCode.ItemTypeMismatch
    local reward_cfg_list = {}
    if item_cfg.use_type == 8 then
        -- 唯一礼包
        if not item_cfg.use_award or table.size(item_cfg.use_award) == 0 then
            err_code = ErrorCode.ConfigError
            return err_code
        end
        for item_id, item_cnt in pairs(item_cfg.use_award) do
            if not reward_cfg_list[item_id] then
                reward_cfg_list[item_id] = 0
            end
            reward_cfg_list[item_id] = reward_cfg_list[item_id] + item_cnt
        end
    end

    if table.size(reward_cfg_list) == 0 then
        moon.error("reward_cfg_list error")
        err_code = ErrorCode.ConfigError
        return err_code
    end

    local add_items, add_coins = {}, {}
    ItemDefine.GetItemsFromCfg(reward_cfg_list, 1, false, add_items, add_coins)
    err_code = scripts.Bag.CheckEmptyEnough(BagDef.BagType.Cangku, add_items, 0)
    if err_code ~= ErrorCode.None then
        moon.error(string.format("User.OpenUniqueGift CheckEmptyEnough err:\n%s", json.pretty_encode(add_items)))
        return err_code
    end

    local stack_items, unstack_items, deal_coins = {}, {}, {}
    local ok = ItemDefine.GetItemDataFromIdCount(add_items, add_coins, stack_items, unstack_items, deal_coins)
    if not ok then
        moon.error(string.format("User.OpenUniqueGift GetItemDataFromIdCount err:\n%s", json.pretty_encode(add_items)))
        err_code = ErrorCode.ConfigError
        return err_code
    end

    -- 添加道具
    if table.size(stack_items) + table.size(unstack_items) > 0 then
        err_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("User.OpenUniqueGift AddItems stack_items err:\n%s",
                json.pretty_encode(stack_items)))
            moon.error(string.format("User.OpenUniqueGift AddItems unstack_items err:\n%s",
                json.pretty_encode(unstack_items)))
            return err_code
        end
    end
    if table.size(deal_coins) > 0 then
        err_code = scripts.Bag.DealCoins(deal_coins, bag_change_log)
        if err_code ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            moon.error(string.format("User.OpenUniqueGift DealCoins err:\n%s", json.pretty_encode(deal_coins)))
            return err_code
        end
    end

    return err_code
end

function User.AddAccountBuff(item_cfg, msg_data, buff_id)
    local err_code = ErrorCode.ItemTypeMismatch
    local buff_cfg
    if buff_id and item_cfg == nil and msg_data == nil then
        buff_cfg = GameCfg.AccountBuffConfig[buff_id]
    elseif item_cfg.buff_type and item_cfg.buff_count then
        buff_cfg = GameCfg.AccountBuffConfig[item_cfg.buff_type]
    else
        err_code = ErrorCode.ConfigError
        return err_code
    end

    if not buff_cfg then
        err_code = ErrorCode.ConfigError
        return err_code
    end

    local now_ts = moon.time()
    local query_user_attr = {}
    table.insert(query_user_attr, ProtoEnum.UserAttrType.buff_datas)
    local query_res = User.QueryUserAttr(query_user_attr)
    local buff_datas = query_res.user_attr[ProtoEnum.UserAttrType.buff_datas]
    if buff_datas then
        if buff_datas[buff_cfg.buff_effect] then
            local old_buff_data = buff_datas[buff_cfg.buff_effect]
            if old_buff_data.buff_id == buff_cfg.id then
                if buff_cfg.period_type == 1 then
                    old_buff_data.surplus_cnt = old_buff_data.surplus_cnt + (item_cfg.buff_count * msg_data.use_item_cnt)
                elseif buff_cfg.period_type == 2 then
                    if now_ts > old_buff_data.end_ts then
                        old_buff_data.end_ts = now_ts + (item_cfg.buff_count * msg_data.use_item_cnt)
                    else
                        old_buff_data.end_ts = old_buff_data.end_ts + (item_cfg.buff_count * msg_data.use_item_cnt)
                    end
                elseif buff_cfg.period_type == 3 then
                    -- 赛季结束时间
                    old_buff_data.end_ts = now_ts
                else
                    err_code = ErrorCode.ConfigError
                    return err_code
                end
            else
                local new_buff_data = UserAttrDef.newBuffData()
                new_buff_data.buff_id = buff_cfg.id
                new_buff_data.buff_effect = buff_cfg.buff_effect
                new_buff_data.period_type = buff_cfg.period_type
                new_buff_data.end_ts = 0
                new_buff_data.surplus_cnt = 0
                new_buff_data.coefficient = buff_cfg.buff_coefficient
                if buff_cfg.period_type == 1 then
                    new_buff_data.surplus_cnt = item_cfg.buff_count * msg_data.use_item_cnt
                elseif buff_cfg.period_type == 2 then
                    new_buff_data.end_ts = now_ts + (item_cfg.buff_count * msg_data.use_item_cnt)
                elseif buff_cfg.period_type == 3 then
                    -- 赛季结束时间
                    new_buff_data.end_ts = now_ts + 86400
                else
                    err_code = ErrorCode.ConfigError
                    return err_code
                end
                buff_datas[buff_cfg.buff_effect] = new_buff_data
            end
        else
            local new_buff_data = UserAttrDef.newBuffData()
            new_buff_data.buff_id = buff_cfg.id
            new_buff_data.buff_effect = buff_cfg.buff_effect
            new_buff_data.period_type = buff_cfg.period_type
            new_buff_data.end_ts = 0
            new_buff_data.surplus_cnt = 0
            new_buff_data.coefficient = buff_cfg.buff_coefficient
            if buff_cfg.period_type == 1 then
                new_buff_data.surplus_cnt = item_cfg.buff_count * msg_data.use_item_cnt
            elseif buff_cfg.period_type == 2 then
                new_buff_data.end_ts = now_ts + (item_cfg.buff_count * msg_data.use_item_cnt)
            elseif buff_cfg.period_type == 3 then
                -- 赛季结束时间
                new_buff_data.end_ts = now_ts + 86400
            else
                err_code = ErrorCode.ConfigError
                return err_code
            end
            buff_datas[buff_cfg.buff_effect] = new_buff_data
        end
    else
        moon.error(string.format("User.AddAccountBuff QueryUserAttr err:\n%s", json.pretty_encode(query_res)))
        err_code = ErrorCode.ServerInternalError
        return err_code
    end

    return ErrorCode.None, buff_datas
end

-- 客户端请求--使用道具
function User.PBUseItemReqCmd(req)
    -- 参数验证
    if not req.msg.use_item_id
        or not req.msg.use_item_cnt
        or req.msg.use_item_cnt <= 0 then
        return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            use_item_id = req.msg.use_item_id or 0,
            use_item_cnt = req.msg.use_item_cnt or 0,
        }, req.msg_context.stub_id)
    end
    if req.msg.choose_item_ids and table.size(req.msg.choose_item_ids) > 0 then
        for key, value in pairs(req.msg.choose_item_ids) do
            if value <= 0 then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = ErrorCode.ParamInvalid,
                    error = "无效请求参数",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id or 0,
                    use_item_cnt = req.msg.use_item_cnt or 0,
                }, req.msg_context.stub_id)
            end
        end
    end

    local cost_items = {}
    cost_items[req.msg.use_item_id] = {
        id = req.msg.use_item_id,
        count = -req.msg.use_item_cnt,
        pos = 0,
    }
    -- 检测道具是否足够
    local bag_cost_code = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
    if bag_cost_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
            code = bag_cost_code,
            error = "道具不足",
            uid = context.uid,
            use_item_id = req.msg.use_item_id,
            use_item_cnt = req.msg.use_item_cnt,
        }, req.msg_context.stub_id)
    end

    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- 不同使用类型
    local change_image_ids = {}
    local bag_change_log = {}
    local add_roles = {}
    local update_user_attr = {}
    local use_item_role_config_id = 0 -- 精力丹实际回复的角色(成功rsp回显)
    local grant_safebox_trial = nil
    local gift_add_items = {}
    local gift_add_coins = {}
    local item_cfg = GameCfg.Item[req.msg.use_item_id]
    if item_cfg and item_cfg.use_type then
        if item_cfg.use_type == 1
            or item_cfg.use_type == 2
            or item_cfg.use_type == 3 then
            local err_code = scripts.ItemImage.UseItemAddImage(item_cfg, req.msg, change_image_ids)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = err_code,
                    error = "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
        elseif item_cfg.use_type == 4
            or item_cfg.use_type == 5
            or item_cfg.use_type == 6 then
            -- 使用礼包
            local err_code, item_data_list, coin_data_list = User.OpenGift(item_cfg, req.msg, bag_change_log, add_roles)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = err_code,
                    error = "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
            if item_data_list and table.size(item_data_list) > 0 then
                for _, item_data in pairs(item_data_list) do
                    table.insert(gift_add_items, item_data)
                end
            end
            if coin_data_list and table.size(coin_data_list) > 0 then
                for _, coin_data in pairs(coin_data_list) do
                    table.insert(gift_add_coins, coin_data)
                end
            end
        elseif item_cfg.use_type == 7 then
            -- 使用账户功能buff卡
            local err_code, buff_datas = User.AddAccountBuff(item_cfg, req.msg)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = err_code,
                    error = "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
            update_user_attr[ProtoEnum.UserAttrType.buff_datas] = buff_datas
        elseif item_cfg.use_type == 9 then
            -- [精力] 精力丹: 单颗回复量读 use_award 中 coin 41(出战精力)的配置值, 缺省用 RoleDef.EnergyDef.PillRecover
            -- 2026-11改版: 支持指定角色回复(role_config_id=0或空=出战角色, 兼容旧版)
            local per_energy = (item_cfg.use_award and item_cfg.use_award[41]) or RoleDef.EnergyDef.PillRecover
            local err_code, applied_role_config_id = scripts.Role.AddBattleRoleEnergy(per_energy * req.msg.use_item_cnt, req.msg.role_config_id or 0)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = err_code,
                    error = err_code == ErrorCode.EnergyFull and "精力已满" or "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
            use_item_role_config_id = applied_role_config_id or 0
        elseif item_cfg.use_type == 10 and (tonumber(item_cfg.buff_type) or 0) > 0 and (tonumber(item_cfg.buff_count) or 0) > 0 then
            -- [PVPVE] 乾坤匣体验卡: buff_type=目标档位(1=典藏25斤,2=镇魂45斤), buff_count=单张体验天数（延后至 DelItems 扣道具成功后发放）
            if context.lock_item_role == 1 or context.match_id then
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = ErrorCode.LockItemRole,
                    error = "匹配或对局锁定中，不可使用乾坤匣体验卡",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
            grant_safebox_trial = {
                target_tier = tonumber(item_cfg.buff_type) or 1,
                days = (tonumber(item_cfg.buff_count) or 1) * req.msg.use_item_cnt,
            }
        else
            return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                code = ErrorCode.ItemTypeMismatch,
                error = "道具类型错误",
                uid = context.uid,
                use_item_id = req.msg.use_item_id,
                use_item_cnt = req.msg.use_item_cnt,
            }, req.msg_context.stub_id)
        end
    else
        return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
            code = ErrorCode.ItemTypeMismatch,
            error = "道具类型错误",
            uid = context.uid,
            use_item_id = req.msg.use_item_id,
            use_item_cnt = req.msg.use_item_cnt,
        }, req.msg_context.stub_id)
    end

    -- 扣除消耗
    local errcode = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, bag_change_log)
    if errcode ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
            code = errcode,
            error = "道具不足",
            uid = context.uid,
            use_item_id = req.msg.use_item_id,
            use_item_cnt = req.msg.use_item_cnt,
        }, req.msg_context.stub_id)
    end

    if grant_safebox_trial then
        local sb_err = scripts.PvpveMatch.GrantSafeBoxTrialDays(grant_safebox_trial.target_tier, grant_safebox_trial.days)
        if sb_err ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                code = sb_err,
                error = "乾坤匣体验卡使用失败",
                uid = context.uid,
                use_item_id = req.msg.use_item_id,
                use_item_cnt = req.msg.use_item_cnt,
            }, req.msg_context.stub_id)
        end
    end

    local change_roles = {}
    if table.size(add_roles) then
        -- 添加角色
        for roleid, _ in pairs(add_roles) do
            local role_err_code = scripts.Role.AddRole(roleid)
            if role_err_code ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(bag_change_log)
                return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
                    code = ErrorCode.RoleAddFail,
                    error = "添加角色失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_item_cnt = req.msg.use_item_cnt,
                }, req.msg_context.stub_id)
            end
            change_roles[roleid] = "AddRole"
        end
    end

    -- 存储背包变更
    if bag_change_log then
        if table.size(bag_change_log) > 0 then
            scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.UseItem, 0, 0, 0, 0)
        end
    end
    -- 角色变更
    if table.size(change_roles) > 0 then
        scripts.Role.SaveAndLog(change_roles)
    end
    -- 图鉴信息变更
    if table.size(change_image_ids) > 0 then
        scripts.ItemImage.SaveAndSync(change_image_ids)
    end
    -- 账户数据变更
    if table.size(update_user_attr) > 0 then
        User.SetUserAttr(update_user_attr, true)
    end

    return context.S2C(context.net_id, CmdCode.PBUseItemRspCmd, {
        code = ErrorCode.None,
        error = "success",
        uid = context.uid,
        use_item_id = req.msg.use_item_id,
        use_item_cnt = req.msg.use_item_cnt,
        role_config_id = use_item_role_config_id,
        gift_add_items = gift_add_items,
        gift_add_coins = gift_add_coins,
    }, req.msg_context.stub_id)
end

-- 客户端请求--使用唯一道具
function User.PBUseUniqItemReqCmd(req)
    -- 参数验证
    if not req.msg.use_item_id
        or not req.msg.use_uniqid
        or not req.msg.use_pos then
        return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            use_item_id = req.msg.use_item_id or 0,
            use_uniqid = req.msg.use_uniqid or 0,
            use_pos = req.msg.use_pos or 0,
        }, req.msg_context.stub_id)
    end

    local get_err_code, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, req.msg.use_pos)
    if get_err_code ~= ErrorCode.None
        or not item_data
        or req.msg.use_item_id ~= item_data.common_info.config_id
        or req.msg.use_uniqid ~= item_data.common_info.uniqid then
        return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
            code = ErrorCode.ItemNotExist,
            error = "道具不存在",
            uid = context.uid,
            use_item_id = req.msg.use_item_id,
            use_uniqid = req.msg.use_uniqid,
            use_pos = req.msg.use_pos,
        }, req.msg_context.stub_id)
    end

    local change_image_ids = {}
    local bag_change_log = {}
    local is_unseal_urn = false
    local uniqitem_cfg = GameCfg.UniqueItem[req.msg.use_item_id]
    if uniqitem_cfg and uniqitem_cfg.use_type then
        if uniqitem_cfg.use_type == 1 then
            local err_code = scripts.ItemImage.UseUniqItemAddImage(uniqitem_cfg, req.msg, change_image_ids)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
                    code = err_code,
                    error = "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_uniqid = req.msg.use_uniqid,
                    use_pos = req.msg.use_pos,
                }, req.msg_context.stub_id)
            end
        elseif uniqitem_cfg.use_type == 8 then
            -- 唯一礼包
            local err_code = User.OpenUniqueGift(uniqitem_cfg, req.msg, bag_change_log)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
                    code = err_code,
                    error = "使用道具失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_uniqid = req.msg.use_uniqid,
                    use_pos = req.msg.use_pos,
                }, req.msg_context.stub_id)
            end
        elseif uniqitem_cfg.use_type == 11 then
            if context.lock_item_role == 1 then
                return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
                    code = ErrorCode.LockItemRole,
                    error = "对局锁定期间不可解封灵宠",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_uniqid = req.msg.use_uniqid,
                    use_pos = req.msg.use_pos,
                }, req.msg_context.stub_id)
            end
            -- 封灵魂瓮解封: 扣瓮前仅做校验，真正发宠在 Bag.DelItems 成功之后保证原子性
            local err_code = scripts.Ghost.CanUnsealFromUrn(item_data)
            if err_code ~= ErrorCode.None then
                return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
                    code = err_code,
                    error = err_code == ErrorCode.GhostBagFull and "灵宠背包已满" or "解封魂瓮失败",
                    uid = context.uid,
                    use_item_id = req.msg.use_item_id,
                    use_uniqid = req.msg.use_uniqid,
                    use_pos = req.msg.use_pos,
                }, req.msg_context.stub_id)
            end
            is_unseal_urn = true
        end
    end

    local del_unique_items = {}
    del_unique_items[req.msg.use_uniqid] = {
        config_id = req.msg.use_item_id,
        uniqid = req.msg.use_uniqid,
        pos = req.msg.use_pos,
    }
    -- 扣除消耗
    local errcode = scripts.Bag.DelItems(BagDef.BagType.Cangku, {}, del_unique_items, bag_change_log)
    if errcode ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
            code = errcode,
            error = "道具不足",
            uid = context.uid,
            use_item_id = req.msg.use_item_id,
            use_uniqid = req.msg.use_uniqid,
            use_pos = req.msg.use_pos,
        }, req.msg_context.stub_id)
    end

    if is_unseal_urn then
        local uerr = scripts.Ghost.UnsealFromUrn(item_data)
        if uerr ~= ErrorCode.None then
            scripts.Bag.RollBackWithChange(bag_change_log)
            return context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
                code = uerr,
                error = uerr == ErrorCode.GhostBagFull and "灵宠背包已满" or "解封魂瓮失败",
                uid = context.uid,
                use_item_id = req.msg.use_item_id,
                use_uniqid = req.msg.use_uniqid,
                use_pos = req.msg.use_pos,
            }, req.msg_context.stub_id)
        end
    end

    context.S2C(context.net_id, CmdCode.PBUseUniqItemRspCmd, {
        code = ErrorCode.None,
        error = "success",
        uid = context.uid,
        use_item_id = req.msg.use_item_id,
        use_uniqid = req.msg.use_uniqid,
        use_pos = req.msg.use_pos,
    }, req.msg_context.stub_id)

    -- 存储背包变更
    if bag_change_log then
        if table.size(bag_change_log) > 0 then
            scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.UseItem, 0, 0, 0, 0)
        end
    end
    -- 图鉴信息变更
    if table.size(change_image_ids) > 0 then
        scripts.ItemImage.SaveAndSync(change_image_ids)
    end
end

function User.PBRefuseReturnRoomReqCmd(req)
    -- 参数验证
    if not req.msg.uid or not req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBRefuseReturnRoomRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            roomid = req.msg.roomid or 0,
        }, req.msg_context.stub_id)
    end

    if req.msg.uid then
        -- 拒绝玩家不重连的选择
        return context.S2C(context.net_id, CmdCode.PBRefuseReturnRoomRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无法拒绝重连",
            uid = context.uid,
            roomid = req.msg.roomid or 0,
        }, req.msg_context.stub_id)
    end

    if context.roomid ~= req.msg.roomid then
        return context.S2C(context.net_id, CmdCode.PBRefuseReturnRoomRspCmd, {
            code = ErrorCode.RoomNotFound,
            error = "无效请求参数",
            uid = context.uid,
            roomid = req.msg.roomid or 0,
        }, req.msg_context.stub_id)
    end

    -- 玩家强制退出房间
    local out_data = {
        roomid = req.msg.roomid,
        need_exit_room = true,
    }
    User.OutPlay(out_data)

    -- 清空消耗品背包
    local bag_change_log = {}
    local sync_baginfo = {
        capacity = 0,
        items = {}
    }
    local capacitys = scripts.Bag.GetBagCapacity({ BagDef.BagType.Consume })
    if capacitys and capacitys[BagDef.BagType.Consume] then
        sync_baginfo.capacity = capacitys[BagDef.BagType.Consume]
    end
    local errcode = scripts.Bag.SyncBagInfo(BagDef.BagType.Consume, sync_baginfo, bag_change_log)
    if errcode ~= ErrorCode.None then
        scripts.Bag.RollBackWithChange(bag_change_log)
        moon.error(string.format("PBRefuseReturnRoomReqCmd SyncBagInfo err:\n%s", json.pretty_encode(sync_baginfo)))
        return context.S2C(context.net_id, CmdCode.PBRefuseReturnRoomRspCmd, {
            code = ErrorCode.BagSortOutFailed,
            error = "背包清理失败",
            uid = context.uid,
            roomid = req.msg.roomid or 0,
        }, req.msg_context.stub_id)
    end
    if table.size(bag_change_log) > 0 then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.BattleRunAway)
    end

    return context.S2C(context.net_id, CmdCode.PBRefuseReturnRoomRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        roomid = req.msg.roomid or 0,
    }, req.msg_context.stub_id)
end

function User.PBItemChangeSkinReqCmd(req)
    -- 参数验证
    if not req.msg.item_config_id or not req.msg.skin_id then
        return context.S2C(context.net_id, CmdCode.PBItemChangeSkinRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            item_config_id = req.msg.item_config_id or 0,
            skin_id = req.msg.skin_id or 0,
        }, req.msg_context.stub_id)
    end

    local err_code = scripts.ItemImage.ItemChangeSkin(req.msg.item_config_id, req.msg.skin_id)
    if err_code ~= ErrorCode.None then
        return context.S2C(context.net_id, CmdCode.PBItemChangeSkinRspCmd, {
            code = err_code,
            error = "更换皮肤失败",
            uid = context.uid,
            item_config_id = req.msg.item_config_id or 0,
            skin_id = req.msg.skin_id or 0,
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode.PBItemChangeSkinRspCmd, {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        item_config_id = req.msg.item_config_id or 0,
        skin_id = req.msg.skin_id or 0,
    }, req.msg_context.stub_id)
end

function User.PBHeadFrameTitleChangeHeadReqCmd(req)
    if not req.msg.head_icon_id or not req.msg.head_frame_id or not req.msg.title_id then
        return context.S2C(context.net_id, CmdCode["PBHeadFrameTitleChangeHeadRspCmd"], {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            head_icon_id = req.msg.head_icon_id or 0,
            head_frame_id = req.msg.head_frame_id or 0,
            title_id = req.msg.title_id or 0,
        }, req.msg_context.stub_id)
    end

    if req.msg.head_icon_id > 0 then
        if not scripts.ItemImage.CheckImageValid(req.msg.head_icon_id) then
            return context.S2C(context.net_id, CmdCode["PBHeadFrameTitleChangeHeadRspCmd"], {
                code = ErrorCode.ItemNotExist,
                error = "头像皮肤不存在或已过期",
                uid = context.uid,
                head_icon_id = req.msg.head_icon_id or 0,
                head_frame_id = req.msg.head_frame_id or 0,
                title_id = req.msg.title_id or 0,
            }, req.msg_context.stub_id)
        end
    end
    if req.msg.head_frame_id > 0 then
        if not scripts.ItemImage.CheckImageValid(req.msg.head_frame_id) then
            return context.S2C(context.net_id, CmdCode["PBHeadFrameTitleChangeHeadRspCmd"], {
                code = ErrorCode.ItemNotExist,
                error = "头像框皮肤不存在或已过期",
                uid = context.uid,
                head_icon_id = req.msg.head_icon_id or 0,
                head_frame_id = req.msg.head_frame_id or 0,
                title_id = req.msg.title_id or 0,
            }, req.msg_context.stub_id)
        end
    end
    if req.msg.title_id > 0 then
        if not scripts.ItemImage.CheckImageValid(req.msg.title_id) then
            return context.S2C(context.net_id, CmdCode["PBHeadFrameTitleChangeHeadRspCmd"], {
                code = ErrorCode.ItemNotExist,
                error = "称号皮肤不存在或已过期",
                uid = context.uid,
                head_icon_id = req.msg.head_icon_id or 0,
                head_frame_id = req.msg.head_frame_id or 0,
                title_id = req.msg.title_id or 0,
            }, req.msg_context.stub_id)
        end
    end

    local update_user_attr = {}
    update_user_attr[ProtoEnum.UserAttrType.head_icon] = req.msg.head_icon_id
    update_user_attr[ProtoEnum.UserAttrType.head_frame] = req.msg.head_frame_id
    update_user_attr[ProtoEnum.UserAttrType.title] = req.msg.title_id
    User.SetUserAttr(update_user_attr, true)

    local head_icon_id = req.msg.head_icon_id
    local head_frame_id = req.msg.head_frame_id
    moon.async(function()
        clusterd.call(3004, "rank", "RankMgr.UpdatePlayerInfo", {
            uid = context.uid,
            info = {
                avatar = head_icon_id,
                avatar_frame = head_frame_id
            }
        })
    end)

    return context.S2C(context.net_id, CmdCode["PBHeadFrameTitleChangeHeadRspCmd"], {
        code = ErrorCode.None,
        error = "更换成功",
        uid = context.uid,
        head_icon_id = req.msg.head_icon_id,
        head_frame_id = req.msg.head_frame_id,
        title_id = req.msg.title_id,
    }, req.msg_context.stub_id)
end

function User.PBGetTreasureInfoReqCmd(req)
    if not req.msg.uid then
        return context.S2C(context.net_id, CmdCode.PBGetTreasureInfoRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local treasures = scripts.Shop.GetTreasureDatas()

    return context.S2C(context.net_id, CmdCode.PBGetTreasureInfoRspCmd, {
        code = ErrorCode.None,
        error = "获取宝箱信息成功",
        uid = context.uid,
        treasure_datas = treasures,
    }, req.msg_context.stub_id)
end

function User.PBOpenTreasureReqCmd(req)
    if not req.msg.uid
        or not req.msg.open_treasure_id
        or not req.msg.open_count
        or req.msg.open_count <= 0
        or req.msg.open_count > 100
        or math.floor(req.msg.open_count) ~= req.msg.open_count then
        return context.S2C(context.net_id, CmdCode.PBOpenTreasureRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local err_code, re_list = scripts.Shop.OpenTreasure(req.msg.open_treasure_id, req.msg.open_count)
    local treasure_data = scripts.Shop.GetTreasureData(req.msg.open_treasure_id)
    if err_code ~= ErrorCode.None then
        local err_msg = (err_code == ErrorCode.TreasureBagFull or err_code == ErrorCode.BagFull)
            and "仓库空间不足，无法开启宝箱" or "打开宝箱失败"
        return context.S2C(context.net_id, CmdCode.PBOpenTreasureRspCmd, {
            code = err_code,
            error = err_msg,
            uid = context.uid,
            treasure_data = treasure_data,
        }, req.msg_context.stub_id)
    end

    local add_items = {}
    if re_list and table.size(re_list) > 0 then
        if req.msg.open_count > 10 then
            local merged_by_id = {}
            for _, re in ipairs(re_list) do
                local entry = merged_by_id[re.id]
                if entry then
                    entry.item_count = entry.item_count + re.count
                else
                    local new_item_simple = ItemDef.newItemSimple()
                    new_item_simple.config_id = re.id
                    new_item_simple.item_count = re.count
                    merged_by_id[re.id] = new_item_simple
                    table.insert(add_items, new_item_simple)
                end
            end
        else
            for _, re in pairs(re_list) do
                local new_item_simple = ItemDef.newItemSimple()
                new_item_simple.config_id = re.id
                new_item_simple.item_count = re.count
                table.insert(add_items, new_item_simple)
            end
        end
    end

    return context.S2C(context.net_id, CmdCode.PBOpenTreasureRspCmd, {
        code = err_code,
        error = "打开宝箱成功",
        uid = context.uid,
        treasure_data = treasure_data,
        add_items = add_items,
    }, req.msg_context.stub_id)
end

function User.SpecialComposite(add_items)
    if not add_items then
        return ErrorCode.ParamInvalid
    end

    -- AweItem的id
    local err_code = ErrorCode.None
    for _, item in pairs(add_items) do
        if not item.id or not item.count or item.count == 0 then
            return ErrorCode.ParamInvalid
        end
        if item.id >=ItemDefine.AweItem.start and item.id <= ItemDefine.AweItem.End then
            err_code = scripts.AweItem.AweItemUnlock(item.id)
        end
    end

    return err_code
end

function User.PBGetBattleReportSimpleReqCmd(req)
    if not req.msg.uid
        or not req.msg.battle_report_ids
        or table.size(req.msg.battle_report_ids) == 0 then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportSimpleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    local report_infos = Database.RedisGetBattleReportSimple(context.addr_db_redis, req.msg.battle_report_ids)
    if not report_infos or table.size(report_infos) == 0 then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportSimpleRspCmd, {
            code = ErrorCode.ReportNotExist,
            error = "战报不存在",
            uid = context.uid,
        }, req.msg_context.stub_id)
    end

    return context.S2C(context.net_id, CmdCode.PBGetBattleReportSimpleRspCmd, {
        code = ErrorCode.None,
        error = "获取战报成功",
        uid = context.uid,
        battle_report_infos = report_infos,
    }, req.msg_context.stub_id)
end

local BATTLE_UNSETTLED_TIMEOUT_SEC = 2400

local function normalize_battle_open_cnt(raw_list)
    local open_agg = {}
    local open_list = {}
    for _, c in pairs(raw_list or {}) do
        local q = math.tointeger(c.pot_quality) or 0
        local t = math.tointeger(c.pot_type) or 0
        local cnt = math.tointeger(c.open_cnt) or 0
        if t == 8 then
            t = 3
            q = 1
        end
        if t >= 1 and t <= 7 and cnt > 0 then
            local key = t * 100 + q
            local slot = open_agg[key]
            if not slot then
                slot = { pot_type = t, pot_quality = q, open_cnt = cnt }
                open_agg[key] = slot
                table.insert(open_list, slot)
            else
                slot.open_cnt = slot.open_cnt + cnt
            end
        end
    end
    return open_list
end

local function calc_battle_tag_score(mode_tags)
    local score = 0
    for _, tid in pairs(mode_tags or {}) do
        local tcfg = GameCfg.AllTag and GameCfg.AllTag[tid]
        if tcfg and tcfg.tagscore then
            score = score + tcfg.tagscore
        end
    end
    return score
end

local function calc_account_level_by_exp(account_exp)
    local exp_val = tonumber(account_exp) or 0
    local cfg_tbl = GameCfg.ExperienceLevel
    if not cfg_tbl then
        return 1
    end
    local max_lv = table.size(cfg_tbl)
    local lv = 1
    for i = 1, max_lv do
        local conf = cfg_tbl[i]
        if not conf or exp_val < (conf.level_exp or 0) then
            break
        end
        lv = i
    end
    return lv
end

local function build_self_fallback_brief(row)
    -- 3.A 历史老行（brief_data == ""）按单主键回读一次 report_data，避免误显示「撤离失败 · 0」
    local report_id = math.tointeger(row.report_id) or 0
    if report_id > 0 then
        local full_row = Database.getbattlereport_by_id(context.addr_db_user, report_id)
        if full_row and type(full_row.report_data) == "string" and full_row.report_data ~= "" then
            local ok, t = pcall(json.decode, full_row.report_data)
            if ok and type(t) == "table" then
                local dur = 0
                local st = math.tointeger(t.GameStartTime) or math.tointeger(row.start_ts) or 0
                local et = math.tointeger(t.GameEndTime) or 0
                if st > 0 and et > st and (et - st) < 1000000 then
                    dur = et - st
                end
                local b = {
                    result = math.tointeger(t.Result or t.result) or 0,
                    role_id = math.tointeger(t.CharacterID or row.roleid) or 0,
                    dur = dur,
                    dmg = math.tointeger(t.Damage) or 0,
                    booty_val = math.tointeger(t.TotalPrice_Booty) or 0,
                }
                local function put_nz(k, v)
                    local n = math.tointeger(v) or 0
                    if n ~= 0 then b[k] = n end
                end
                put_nz("report_id", report_id)
                put_nz("boss_dmg", t.BossTakeDamage)
                put_nz("take_dmg", t.SelfDamage)
                put_nz("heal", t.Heal)
                put_nz("kill", t.kill)
                put_nz("down", t.DownCount or row.fall_down_cnt)
                put_nz("soul", t.Soul)
                if type(t.ext) == "table" then
                    put_nz("pull", t.ext.pull_up_cnt)
                    put_nz("pvp_k", t.ext.pvp_kills)
                    put_nz("pvp_a", t.ext.pvp_assists)
                    put_nz("pvp_brk", t.ext.pvp_yangqi_breaks)
                    put_nz("pvp_loot", t.ext.loot_value_from_pvp)
                    put_nz("gb_score", t.ext.guild_boss_score)
                    put_nz("gb_brk", t.ext.guild_boss_break_cnt)
                    put_nz("gb_stay", t.ext.guild_boss_stay_sec)
                    if type(t.ext.mode_tags) == "table" then
                        put_nz("tag_cnt", #t.ext.mode_tags)
                    end
                    put_nz("tag_score", t.ext.tag_score)
                end
                -- 4.A 与 Room.lua 同口径汇总品质优先 Top 4 preview_items（超 512B 自动省略保底核心指标）
                local preview_agg = {}
                local function add_preview(raw_id, raw_cnt)
                    local iid = math.tointeger(raw_id) or 0
                    local icnt = math.tointeger(raw_cnt) or 0
                    if iid > 0 and icnt > 0 then
                        local slot = preview_agg[iid]
                        if not slot then
                            local q = 1
                            local icfg = GameCfg.Item and GameCfg.Item[iid]
                            if icfg and icfg.type2 then
                                q = math.tointeger(icfg.type2) or 1
                            else
                                local ucfg = GameCfg.UniqueItem and GameCfg.UniqueItem[iid]
                                if ucfg and ucfg.type2 then
                                    q = math.tointeger(ucfg.type2) or 1
                                end
                            end
                            preview_agg[iid] = { id = iid, cnt = icnt, q = q }
                        else
                            slot.cnt = slot.cnt + icnt
                        end
                    end
                end
                if type(t.BagItemList_Gained) == "table" then
                    for _, it in ipairs(t.BagItemList_Gained) do
                        local pb = (type(it) == "table" and it.PBItemSimpleData) or it
                        if type(pb) == "table" then
                            add_preview(pb.ConfigId or it.ItemId or it.item_id or it.config_id, pb.ItemCount or it.Count or it.count or it.item_count)
                        end
                    end
                end
                for _, list_key in ipairs({ "TaskBoxList", "BossBoxList", "ExtraBoxList" }) do
                    if type(t[list_key]) == "table" then
                        for _, box in ipairs(t[list_key]) do
                            if type(box) == "table" then
                                add_preview(box.ConfigId or box.config_id, box.ItemCount or box.item_count)
                            end
                        end
                    end
                end
                if type(t.ext) == "table" and type(t.ext.booty_coins) == "table" then
                    for k, coin in pairs(t.ext.booty_coins) do
                        if type(coin) == "table" then
                            add_preview(coin.coin_id or k, coin.coin_count)
                        end
                    end
                end
                local preview_sorted = {}
                for _, slot in pairs(preview_agg) do
                    table.insert(preview_sorted, slot)
                end
                table.sort(preview_sorted, function(a, b2)
                    if a.q ~= b2.q then return a.q > b2.q end
                    if a.cnt ~= b2.cnt then return a.cnt > b2.cnt end
                    return a.id < b2.id
                end)
                local preview_items = {}
                for idx = 1, math.min(4, #preview_sorted) do
                    local s = preview_sorted[idx]
                    table.insert(preview_items, { s.id, s.cnt })
                end
                if #preview_items > 0 then
                    b.preview_items = preview_items
                end
                local bjson = json.encode(b)
                if type(bjson) == "string" and #bjson > 512 and b.preview_items ~= nil then
                    b.preview_items = nil
                    bjson = json.encode(b)
                end
                if type(bjson) == "string" and #bjson > 0 and #bjson <= 512 then
                    Database.updatebattlereport_brief(context.addr_db_user, report_id, bjson)
                end
                return bjson
            end
        end
    end
    local fallback = {
        result = 0,
        role_id = math.tointeger(row.roleid) or 0,
        dur = 0,
        down = math.tointeger(row.fall_down_cnt) or 0,
    }
    if report_id > 0 then
        fallback.report_id = report_id
    end
    return json.encode(fallback)
end

local function strip_brief_for_wire(raw_json, is_self)
    if type(raw_json) ~= "string" or raw_json == "" then
        return ""
    end
    local ok, t = pcall(json.decode, raw_json)
    if not ok or type(t) ~= "table" then
        return raw_json
    end
    t.report_id = nil
    t.uid = nil
    t.role_id = nil
    if not is_self then
        t.preview_items = nil
    end
    return json.encode(t)
end

function User.PBGetBattleReportDetailReqCmd(req)
    if not req.msg.start_idx or not req.msg.end_idx then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportDetailRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = req.msg.uid or context.uid,
        }, req.msg_context.stub_id)
    end

    -- 服务端硬限：最多查询近 20 场（索引 0~19），单页跨度 <= 10
    local start_idx = math.tointeger(req.msg.start_idx) or 0
    local end_idx = math.tointeger(req.msg.end_idx) or 9
    if start_idx < 0 then start_idx = 0 end
    if start_idx > 19 then start_idx = 19 end
    if end_idx < start_idx then end_idx = start_idx end
    if end_idx > 19 then end_idx = 19 end
    if (end_idx - start_idx + 1) > 10 then
        end_idx = start_idx + 9
    end

    -- 查询目标: uid 传 0/不传 = 查自己, 传其他玩家 uid = 查该玩家(战报公开)
    local target_uid = math.tointeger(req.msg.uid) or context.uid
    if target_uid <= 0 then
        target_uid = context.uid
    end

    local rows = Database.getbattlereportlist_brief(
        context.addr_db_user,
        target_uid,
        req.msg.chapter_id or 0,
        req.msg.difficulty or 0,
        req.msg.season_id or 0
    )

    local total_count = #rows
    if total_count == 0 then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportDetailRspCmd, {
            code = ErrorCode.None,
            error = "",
            uid = target_uid,
            list_items = {},
            total_count = 0,
            win_count = 0,
        }, req.msg_context.stub_id)
    end

    local win_count = 0
    local fallback_briefs = {}
    for _, r in ipairs(rows) do
        local bjson = (r.brief_data and r.brief_data ~= "") and r.brief_data or ""
        if bjson == "" then
            local rid = math.tointeger(r.report_id) or 0
            bjson = build_self_fallback_brief(r)
            if rid > 0 then
                fallback_briefs[rid] = bjson
            end
        end
        if bjson ~= "" then
            local ok_b, bt = pcall(json.decode, bjson)
            if ok_b and type(bt) == "table" and (bt.result == 1 or bt.result == 2) then
                win_count = win_count + 1
            end
        end
    end

    local now_ts = moon.time()
    local list_items = {}
    local slice_start = start_idx + 1
    local slice_end = math.min(total_count, end_idx + 1)

    for i = slice_start, slice_end do
        local row = rows[i]
        local self_uid = math.tointeger(row.uid) or target_uid
        local report_id = math.tointeger(row.report_id) or 0
        local match_id = math.tointeger(row.match_id) or 0
        local squad_id = math.tointeger(row.squad_id) or 0
        local expected_sz = math.max(1, math.tointeger(row.expected_team_size) or 1)
        local start_ts = math.tointeger(row.start_ts) or 0
        local self_brief = (row.brief_data and row.brief_data ~= "") and row.brief_data or (fallback_briefs[report_id] or build_self_fallback_brief(row))

        local team_members = {}
        local seen_uids = {}

        if match_id == 0 then
            -- 老数据（match_id == 0）：仅展示本人，不生成队友占位
            local sa_map = {}
            local ok_s, res_s = pcall(Database.RedisGetSimpleUserAttr, context.addr_db_redis, { self_uid })
            if ok_s and type(res_s) == "table" then sa_map = res_s end
            local sa = sa_map[self_uid] or {}
            table.insert(team_members, {
                uid = self_uid,
                report_id = report_id,
                status = 2,
                nick_name = sa.nick_name or "",
                head_icon = math.tointeger(sa.head_icon) or 0,
                head_frame = math.tointeger(sa.head_frame) or 0,
                level = calc_account_level_by_exp(sa.account_exp),
                guild_id = math.tointeger(sa.guild_id) or 0,
                guild_name = sa.guild_name or "",
                guild_badge_frame_id = math.tointeger(sa.guild_badge_frame_id) or 0,
                role_id = math.tointeger(row.roleid) or 0,
                brief_json = "", -- 本人摘要已置于父级 self_brief_json，去重省流
            })
        else
            local hash = Database.RedisGetBattleTeamHash(context.addr_db_redis, match_id, squad_id)
            local settled_map = {}
            local roster_list = {}
            local is_ended = false

            if hash then
                is_ended = (hash["__ended"] == "1")
                if hash["__roster"] and hash["__roster"] ~= "" then
                    local ok_r, rlist = pcall(json.decode, hash["__roster"])
                    if ok_r and type(rlist) == "table" then
                        roster_list = rlist
                    end
                end
                for k, v in pairs(hash) do
                    if k ~= "__roster" and k ~= "__ended" then
                        local muid = math.tointeger(k) or tonumber(k)
                        if muid and muid > 0 and type(v) == "string" and v ~= "" then
                            local ok_m, mt = pcall(json.decode, v)
                            settled_map[muid] = {
                                report_id = (ok_m and type(mt) == "table" and math.tointeger(mt.report_id)) or 0,
                                role_id = (ok_m and type(mt) == "table" and math.tointeger(mt.role_id)) or 0,
                                brief_json = v,
                            }
                        end
                    end
                end
                -- 防御性补查：若 Redis Hash 命中但缺失 __roster（兼容旧回填残留），补查 SimpleUserAttr 并写回
                if #roster_list == 0 then
                    local need_uids = {}
                    for muid, _ in pairs(settled_map) do
                        table.insert(need_uids, muid)
                    end
                    if #need_uids > 0 then
                        local ok_s, res_s = pcall(Database.RedisGetSimpleUserAttr, context.addr_db_redis, need_uids)
                        if ok_s and type(res_s) == "table" then
                            for _, muid in ipairs(need_uids) do
                                local sa = res_s[muid] or {}
                                table.insert(roster_list, {
                                    uid = muid,
                                    nick_name = sa.nick_name or "",
                                    head_icon = math.tointeger(sa.head_icon) or 0,
                                    head_frame = math.tointeger(sa.head_frame) or 0,
                                    level = calc_account_level_by_exp(sa.account_exp),
                                    guild_id = math.tointeger(sa.guild_id) or 0,
                                    guild_name = sa.guild_name or "",
                                    guild_badge_frame_id = math.tointeger(sa.guild_badge_frame_id) or 0,
                                    role_id = settled_map[muid] and settled_map[muid].role_id or 0,
                                })
                            end
                            if #roster_list > 0 then
                                Database.RedisSetBattleTeamRoster(context.addr_db_redis, match_id, squad_id, json.encode(roster_list), 600)
                            end
                        end
                    end
                end
            else
                -- Redis 未命中：按 (match_id, squad_id) 走 idx_match_squad 点查（最多 4 行）并回填 TTL 600s
                local db_rows = Database.getbattlereports_by_match_squad(context.addr_db_user, match_id, squad_id)
                local need_simple_uids = {}
                for _, dr in ipairs(db_rows) do
                    local muid = math.tointeger(dr.uid) or 0
                    if muid > 0 then
                        local dr_rid = math.tointeger(dr.report_id) or 0
                        local dr_role = math.tointeger(dr.roleid) or 0
                        local mb = (dr.brief_data and dr.brief_data ~= "") and dr.brief_data or build_self_fallback_brief(dr)
                        local mb_redis = mb
                        local ok_mb, t_mb = pcall(json.decode, mb)
                        if ok_mb and type(t_mb) == "table" then
                            local changed = false
                            if (math.tointeger(t_mb.report_id) or 0) <= 0 and dr_rid > 0 then
                                t_mb.report_id = dr_rid
                                changed = true
                            end
                            if (math.tointeger(t_mb.role_id) or 0) <= 0 and dr_role > 0 then
                                t_mb.role_id = dr_role
                                changed = true
                            end
                            if changed then
                                mb_redis = json.encode(t_mb)
                            end
                        end
                        settled_map[muid] = {
                            report_id = dr_rid,
                            role_id = dr_role,
                            brief_json = mb_redis,
                        }
                        table.insert(need_simple_uids, muid)
                        Database.RedisSetBattleTeamMember(context.addr_db_redis, match_id, squad_id, muid, mb_redis, 600)
                    end
                end
                if #need_simple_uids > 0 then
                    local ok_s, res_s = pcall(Database.RedisGetSimpleUserAttr, context.addr_db_redis, need_simple_uids)
                    if ok_s and type(res_s) == "table" then
                        for _, muid in ipairs(need_simple_uids) do
                            local sa = res_s[muid] or {}
                            table.insert(roster_list, {
                                uid = muid,
                                nick_name = sa.nick_name or "",
                                head_icon = math.tointeger(sa.head_icon) or 0,
                                head_frame = math.tointeger(sa.head_frame) or 0,
                                level = calc_account_level_by_exp(sa.account_exp),
                                guild_id = math.tointeger(sa.guild_id) or 0,
                                guild_name = sa.guild_name or "",
                                guild_badge_frame_id = math.tointeger(sa.guild_badge_frame_id) or 0,
                                role_id = settled_map[muid] and settled_map[muid].role_id or 0,
                            })
                        end
                    end
                end
                if #roster_list > 0 then
                    Database.RedisSetBattleTeamRoster(context.addr_db_redis, match_id, squad_id, json.encode(roster_list), 600)
                end
                if (now_ts - start_ts) > BATTLE_UNSETTLED_TIMEOUT_SEC or #db_rows >= expected_sz then
                    is_ended = true
                    Database.RedisMarkBattleTeamEnded(context.addr_db_redis, match_id, squad_id, 600)
                end
            end

            -- 确保本人一定在已结算集合内
            if not settled_map[self_uid] then
                settled_map[self_uid] = {
                    report_id = report_id,
                    role_id = math.tointeger(row.roleid) or 0,
                    brief_json = self_brief,
                }
            end

            for _, rm in ipairs(roster_list) do
                local muid = math.tointeger(rm.uid) or 0
                if muid > 0 and not seen_uids[muid] then
                    seen_uids[muid] = true
                    local sinfo = settled_map[muid]
                    local status = 0
                    if sinfo then
                        status = 2
                    elseif is_ended or (now_ts - start_ts) > BATTLE_UNSETTLED_TIMEOUT_SEC then
                        status = 1
                    end
                    table.insert(team_members, {
                        uid = muid,
                        report_id = sinfo and sinfo.report_id or 0,
                        status = status,
                        nick_name = rm.nick_name or "",
                        head_icon = math.tointeger(rm.head_icon) or 0,
                        head_frame = math.tointeger(rm.head_frame) or 0,
                        level = math.tointeger(rm.level) or 1,
                        guild_id = math.tointeger(rm.guild_id) or 0,
                        guild_name = rm.guild_name or "",
                        guild_badge_frame_id = math.tointeger(rm.guild_badge_frame_id) or 0,
                        role_id = (sinfo and sinfo.role_id and sinfo.role_id > 0) and sinfo.role_id or (math.tointeger(rm.role_id) or 0),
                        brief_json = (sinfo and muid ~= self_uid) and strip_brief_for_wire(sinfo.brief_json, false) or "",
                    })
                end
            end

            -- 若 roster 缺失某已结算成员（含本人兜底），批量补查 SimpleUserAttr 补齐名片并回写 __roster
            local missing_uids = {}
            for muid, _ in pairs(settled_map) do
                if not seen_uids[muid] then
                    table.insert(missing_uids, muid)
                end
            end
            if #missing_uids > 0 then
                local missing_sa_map = {}
                local ok_ms, res_ms = pcall(Database.RedisGetSimpleUserAttr, context.addr_db_redis, missing_uids)
                if ok_ms and type(res_ms) == "table" then
                    missing_sa_map = res_ms
                end
                local roster_updated = false
                for _, muid in ipairs(missing_uids) do
                    local sinfo = settled_map[muid]
                    if sinfo and not seen_uids[muid] then
                        seen_uids[muid] = true
                        local sa = missing_sa_map[muid] or {}
                        local m_nick = sa.nick_name or ""
                        local m_icon = math.tointeger(sa.head_icon) or 0
                        local m_frame = math.tointeger(sa.head_frame) or 0
                        local m_lv = calc_account_level_by_exp(sa.account_exp)
                        local m_gid = math.tointeger(sa.guild_id) or 0
                        local m_gname = sa.guild_name or ""
                        local m_gbadge = math.tointeger(sa.guild_badge_frame_id) or 0
                        local m_role = sinfo.role_id or 0
                        table.insert(team_members, {
                            uid = muid,
                            report_id = sinfo.report_id or 0,
                            status = 2,
                            nick_name = m_nick,
                            head_icon = m_icon,
                            head_frame = m_frame,
                            level = m_lv,
                            guild_id = m_gid,
                            guild_name = m_gname,
                            guild_badge_frame_id = m_gbadge,
                            role_id = m_role,
                            brief_json = (muid ~= self_uid) and strip_brief_for_wire(sinfo.brief_json, false) or "",
                        })
                        if m_nick ~= "" or m_icon > 0 or m_gid > 0 then
                            table.insert(roster_list, {
                                uid = muid,
                                nick_name = m_nick,
                                head_icon = m_icon,
                                head_frame = m_frame,
                                level = m_lv,
                                guild_id = m_gid,
                                guild_name = m_gname,
                                guild_badge_frame_id = m_gbadge,
                                role_id = m_role,
                            })
                            roster_updated = true
                        end
                    end
                end
                if roster_updated and #roster_list > 0 then
                    Database.RedisSetBattleTeamRoster(context.addr_db_redis, match_id, squad_id, json.encode(roster_list), 600)
                end
            end
        end

        table.insert(list_items, {
            report_id = report_id,
            match_id = match_id,
            squad_id = squad_id,
            expected_team_size = expected_sz,
            chapter_id = math.tointeger(row.chapter_id) or 0,
            difficulty = math.tointeger(row.difficulty) or 0,
            season_id = math.tointeger(row.season_id) or 0,
            start_ts = start_ts,
            self_brief_json = strip_brief_for_wire(self_brief, true),
            team_members = team_members,
        })
    end

    return context.S2C(context.net_id, CmdCode.PBGetBattleReportDetailRspCmd, {
        code = ErrorCode.None,
        error = "获取战报成功",
        uid = target_uid,
        battle_report_infos = {},
        list_items = list_items,
        total_count = total_count,
        win_count = win_count,
    }, req.msg_context.stub_id)
end

-- 按 report_id 单主键懒加载完整战报详情（支持秒切已结算队友、老数据回退 settle_info、他人视角剥离乾坤匣）
function User.PBGetBattleReportByIdReqCmd(req)
    local req_uid = math.tointeger(context.uid) or 0
    if req_uid > 0 then
        local now_sec = moon.time()
        local w = context.battle_byid_rate
        if not w or w.sec ~= now_sec then
            context.battle_byid_rate = { sec = now_sec, cnt = 1 }
        else
            w.cnt = w.cnt + 1
            if w.cnt > 5 then
                return context.S2C(context.net_id, CmdCode.PBGetBattleReportByIdRspCmd, {
                    code = ErrorCode.ParamInvalid,
                    error = "操作过于频繁，请稍后再试",
                    report_id = math.tointeger(req.msg.report_id) or 0,
                }, req.msg_context.stub_id)
            end
        end
    end
    local report_id = math.tointeger(req.msg.report_id) or 0
    if report_id <= 0 then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportByIdRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效战报ID",
            report_id = report_id,
        }, req.msg_context.stub_id)
    end

    local row = Database.getbattlereport_by_id(context.addr_db_user, report_id)
    if not row or not row.report_data then
        return context.S2C(context.net_id, CmdCode.PBGetBattleReportByIdRspCmd, {
            code = ErrorCode.ReportNotExist,
            error = "战报不存在",
            report_id = report_id,
        }, req.msg_context.stub_id)
    end

    local owner_uid = math.tointeger(row.uid) or 0
    local final_json = row.report_data
    local ok_d, tbl = pcall(json.decode, row.report_data)
    if ok_d and type(tbl) == "table" then
        -- 老数据无 ext 子对象时，单主键回退读取 battle_settle_info 合成（不含 durability_capped）
        if tbl.ext == nil then
            local si = Database.getsettleinfo_by_id(context.addr_db_user, report_id)
            if si then
                local mtags = si.mode_tags or {}
                tbl.ext = {
                    total_open_cnt = normalize_battle_open_cnt(si.total_open_cnt),
                    pull_up_cnt = math.tointeger(si.pull_up_cnt) or 0,
                    mode_tags = mtags,
                    tag_score = calc_battle_tag_score(mtags),
                    ghost_king_kills = si.ghost_king_kills or {},
                    guild_boss_team_dmg = math.tointeger(si.guild_boss_team_dmg) or 0,
                    guild_boss_score = math.tointeger(si.guild_boss_score) or 0,
                    guild_boss_break_cnt = math.tointeger(si.guild_boss_break_cnt) or 0,
                    guild_boss_stay_sec = math.tointeger(si.guild_boss_stay_sec) or 0,
                    pvp_kills = math.tointeger(si.pvp_kills) or 0,
                    pvp_assists = math.tointeger(si.pvp_assists) or 0,
                    pvp_yangqi_breaks = math.tointeger(si.pvp_yangqi_breaks) or 0,
                    loot_value_from_pvp = math.tointeger(si.loot_value_from_pvp) or 0,
                    squad_rank = math.tointeger(si.squad_rank) or 0,
                    durability_capped = math.tointeger(si.durability_capped) or 0,
                    safebox_bag = si.safebox_bag,
                    booty_coins = si.booty_coins or {},
                }
            end
        end

        -- 隐私保护：查看他人战报时严格剥离乾坤匣数据
        if context.uid ~= owner_uid and type(tbl.ext) == "table" and tbl.ext.safebox_bag ~= nil then
            tbl.ext.safebox_bag = nil
        end

        local ok_e, re_encoded = pcall(json.encode, tbl)
        if ok_e and type(re_encoded) == "string" then
            final_json = re_encoded
        end
    end

    return context.S2C(context.net_id, CmdCode.PBGetBattleReportByIdRspCmd, {
        code = ErrorCode.None,
        error = "获取战报成功",
        report_id = report_id,
        report_data = final_json,
    }, req.msg_context.stub_id)
end

function User.PBClientStrongRepairReqCmd(req)
    -- 参数验证
    if not req.msg.repair_uniqid or not req.msg.pos then
        return context.S2C(context.net_id, CmdCode.PBClientStrongRepairRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "无效请求参数",
            uid = context.uid,
            repair_uniqid = req.msg.repair_uniqid or 0,
            pos = req.msg.pos or 0,
        }, req.msg_context.stub_id)
    end

    local function repair_strong_func()
        local errcode, item_data = scripts.Bag.MutOneItemData(BagDef.BagType.Cangku, req.msg.pos)
        if errcode ~= ErrorCode.None or not item_data then
            return errcode
        end
        local old_item_data = table.copy(item_data)

        local uniqitem_cfg = GameCfg.UniqueItem[item_data.common_info.config_id]
        if not uniqitem_cfg then
            moon.error("repair_strong_func uniqitem_cfg is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end
        -- 消耗配置
        local maintenance_cfgs = GameCfg.MaintenanceCost2
        if not maintenance_cfgs or table.size(maintenance_cfgs) <= 0 then
            moon.error("repair_strong_func maintenance_cfgs is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end
        local cur_maintenance_cfg
        for _, maintenance_cfg in pairs(maintenance_cfgs) do
            if maintenance_cfg.type1 == uniqitem_cfg.type1
                and maintenance_cfg.type2 == uniqitem_cfg.type2 then
                cur_maintenance_cfg = maintenance_cfg
                break
            end
        end
        if not cur_maintenance_cfg then
            moon.error("repair_strong_func cur_maintenance_cfg is nil", item_data.common_info.config_id)
            return ErrorCode.ConfigError
        end

        local cost_items = {}
        local cost_coins = {}
        local change_logs = {}

        local smallType = ItemDefine.GetItemType(item_data.common_info.config_id)
        if smallType == ItemDefine.EItemSmallType.MagicItem then
            if item_data.special_info.magic_item.strong_value > 0 then
                return ErrorCode.StrongNotZero
            end
            if item_data.special_info.magic_item.repair_strong_cnt >= cur_maintenance_cfg.sturdy_reset_count then
                return ErrorCode.StrongRepairMax
            end
            local repair_cost_key = "cost" .. (item_data.special_info.magic_item.repair_strong_cnt + 1)
            if not cur_maintenance_cfg[repair_cost_key]
                or table.size(cur_maintenance_cfg[repair_cost_key]) <= 0 then
                return ErrorCode.ConfigError
            end
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg[repair_cost_key], 1, true, cost_items, cost_coins)

        elseif smallType == ItemDefine.EItemSmallType.HumanDiagrams
            or smallType == ItemDefine.EItemSmallType.GhostDiagrams then
            if item_data.special_info.diagrams_item.strong_value > 0 then
                return ErrorCode.StrongNotZero
            end
            if item_data.special_info.diagrams_item.repair_strong_cnt >= cur_maintenance_cfg.sturdy_reset_count then
                return ErrorCode.StrongRepairMax
            end
            local repair_cost_key = "cost" .. (item_data.special_info.diagrams_item.repair_strong_cnt + 1)
            if not cur_maintenance_cfg[repair_cost_key]
                or table.size(cur_maintenance_cfg[repair_cost_key]) <= 0 then
                return ErrorCode.ConfigError
            end
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg[repair_cost_key], 1, true, cost_items, cost_coins)

        elseif smallType == ItemDefine.EItemSmallType.SpaceRing then
            if item_data.special_info.space_ring.strong_value > 0 then
                return ErrorCode.StrongNotZero
            end
            if item_data.special_info.space_ring.repair_strong_cnt >= cur_maintenance_cfg.sturdy_reset_count then
                return ErrorCode.StrongRepairMax
            end
            local repair_cost_key = "cost" .. (item_data.special_info.space_ring.repair_strong_cnt + 1)
            if not cur_maintenance_cfg[repair_cost_key]
                or table.size(cur_maintenance_cfg[repair_cost_key]) <= 0 then
                return ErrorCode.ConfigError
            end
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg[repair_cost_key], 1, true, cost_items, cost_coins)
        
        elseif smallType == ItemDefine.EItemSmallType.GhostRelic then
            if item_data.special_info.ghost_relic.strong_value > 0 then
                return ErrorCode.StrongNotZero
            end
            if item_data.special_info.ghost_relic.repair_strong_cnt >= cur_maintenance_cfg.sturdy_reset_count then
                return ErrorCode.StrongRepairMax
            end
            local repair_cost_key = "cost" .. (item_data.special_info.ghost_relic.repair_strong_cnt + 1)
            if not cur_maintenance_cfg[repair_cost_key]
                or table.size(cur_maintenance_cfg[repair_cost_key]) <= 0 then
                return ErrorCode.ConfigError
            end
            ItemDefine.GetItemsFromCfg(cur_maintenance_cfg[repair_cost_key], 1, true, cost_items, cost_coins)

        else
            return ErrorCode.ItemTypeMismatch
        end

        -- 检测道具是否足够
        errcode = scripts.Bag.CheckItemsEnough(BagDef.BagType.Cangku, cost_items, {})
        if errcode ~= ErrorCode.None then
            return errcode
        end
        errcode = scripts.Bag.CheckCoinsEnough(cost_coins)
        if errcode ~= ErrorCode.None then
            return errcode
        end

        -- 扣除道具
        if table.size(cost_items) > 0 then
            errcode = scripts.Bag.DelItems(BagDef.BagType.Cangku, cost_items, {}, change_logs)
            if errcode ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(change_logs)
                return errcode
            end
        end
        if table.size(cost_coins) > 0 then
            errcode = scripts.Bag.DealCoins(cost_coins, change_logs)
            if errcode ~= ErrorCode.None then
                scripts.Bag.RollBackWithChange(change_logs)
                return errcode
            end
        end

        if smallType == ItemDefine.EItemSmallType.MagicItem then
            -- 增加法器坚固值
            item_data.special_info.magic_item.strong_value = uniqitem_cfg.sturdy
            item_data.special_info.magic_item.repair_strong_cnt = item_data.special_info.magic_item.repair_strong_cnt + 1
        elseif smallType == ItemDefine.EItemSmallType.HumanDiagrams
            or smallType == ItemDefine.EItemSmallType.GhostDiagrams then
            -- 增加八卦牌坚固值
            item_data.special_info.diagrams_item.strong_value = uniqitem_cfg.sturdy
            item_data.special_info.diagrams_item.repair_strong_cnt = item_data.special_info.diagrams_item.repair_strong_cnt + 1
        elseif smallType == ItemDefine.EItemSmallType.SpaceRing then
            -- 增加戒指坚固值
            item_data.special_info.space_ring.strong_value = uniqitem_cfg.sturdy
            item_data.special_info.space_ring.repair_strong_cnt = item_data.special_info.space_ring.repair_strong_cnt + 1
        elseif smallType == ItemDefine.EItemSmallType.GhostRelic then
            -- 增加诡器坚固值
            item_data.special_info.ghost_relic.strong_value = uniqitem_cfg.sturdy
            item_data.special_info.ghost_relic.repair_strong_cnt = item_data.special_info.ghost_relic.repair_strong_cnt + 1
        end

        -- 存储数据
        if not change_logs[BagDef.BagType.Cangku] then
            change_logs[BagDef.BagType.Cangku] = {}
        end
        scripts.Bag.AddLog(change_logs[BagDef.BagType.Cangku], req.msg.pos, old_item_data)
        if table.size(change_logs) > 0 then
            scripts.Bag.SaveAndLog(change_logs, ItemDef.ChangeReason.ItemRepair)
        end

        return ErrorCode.None, item_data
    end

    local errcode = repair_strong_func()
    return context.S2C(context.net_id, CmdCode.PBClientStrongRepairRspCmd, {
        code = errcode,
        error = "",
        uid = context.uid,
        repair_uniqid = req.msg.repair_uniqid or 0,
        pos = req.msg.pos or 0,
    }, req.msg_context.stub_id)
end

function User.PBTestBagReqCmd(req)
    return context.S2C(context.net_id, CmdCode.PBTestBagRspCmd, {
        code = ErrorCode.None,
        error = "",
        test_bag = req.msg.test_bag,
        test_item = req.msg.test_item,
    }, req.msg_context.stub_id)
end

return User
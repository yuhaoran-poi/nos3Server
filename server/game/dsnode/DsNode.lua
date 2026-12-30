local moon = require("moon")
local common = require("common")
local CmdCode = common.CmdCode
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local Database = common.Database
local clusterd = require("cluster")
local serverconf = require("serverconf")
local json = require "json"
local crypt = require("crypt")
local protocol = common.protocol
local UserAttrLogic = require("common.logic.UserAttrLogic")
local PvpveLogic = require("common.logic.PvpveLogic")

---@type dsnode_context
local context = ...
local scripts = context.scripts

--- 内存中的状态
local state = {
    online = false,
    ismatching = false
}
---@class DsNode
local DsNode = {}
function DsNode.Load(req)
    local function fn()
        --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        if req.msg.login_data.ds_type == 1 then
            local res, err = clusterd.call(3999, "citymgr", "Citymgr.ConnectCity", {
                cityid = req.dsid,
                nid = moon.env("NODE"),
                addr_dsnode = req.addr_dsnode,
            })
            if err or res.code ~= ErrorCode.None then
                return res
            end
        elseif PvpveLogic.IsPvpveDsId(req.dsid) then
            local res, err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.ConnectMatchDS", {
                match_id = req.dsid,
                nid = math.tointeger(moon.env("NODE")) or moon.env("NODE"),
                addr_dsnode = req.addr_dsnode,
            })
            if err or not res or res.code ~= ErrorCode.None then
                return res or { code = ErrorCode.ServerInternalError, error = tostring(err) }
            end
        else
            -- 暂时采用与city不同的处理方式
            clusterd.send(3999, "roommgr", "Roommgr.ConnectRoomDS", {
                roomid = req.dsid,
                nid = moon.env("NODE"),
                addr_dsnode = req.addr_dsnode,
            })
        end

        local isnew = false
        local data = {
            dsid = req.dsid,
            net_id = req.net_id,
            name = req.dsid,
        }

        context.ds_type = req.msg.login_data.ds_type
        context.dsid = req.dsid
        context.addr_dsnode = req.addr_dsnode
        --scripts.UserModel.Create(data)
        ---初始化自己数据
        context.batch_invoke("Init", isnew)
        ---初始化互相引用的数据
        context.batch_invoke("Start")
        return { code = ErrorCode.None, error = "", data = data }
    end

    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local ok, res = xpcall(fn, debug.traceback, req)
    if not ok then
        return ok, res
    end

    if not res or res.code ~= ErrorCode.None then
        local errmsg = string.format("ds init failed, can not find ds %d", req.dsid)
        moon.error(errmsg)
        return false, errmsg
    end

    context.net_id = res.data.net_id
    return true
end

function DsNode.Login(req)
    if state.online then
        context.batch_invoke("Offline")
    end
    context.batch_invoke("Online")

    return context.dsid
    --return scripts.UserModel.Get().openid
end

function DsNode.Logout()
    context.batch_invoke("Offline")
    return true
end

function DsNode.Init()
    GameCfg.Load()
    context.is_end = false
    context.start_time = moon.time() -- Exit 时用于计算 ds 存活时长
end

function DsNode.Start()

end

function DsNode.Online()
    state.online = true
    --scripts.UserModel.MutGet().logintime = moon.time()
end

function DsNode.Offline()
    if not state.online then
        return
    end

    print(context.net_id, "offline")
    state.online = false

	if state.ismatching then
        state.ismatching = false
        moon.send("lua", context.addr_center, "Center.UnMatch", context.net_id)
    end
end

-- local ok, err = xpcall(scripts.UserModel.Save, debug.traceback)
-- if not ok then
--     moon.error("user exit save db error", err)
-- end

-- -- 退出房间
-- scripts.Room.ForceExitRoom()
-- -- 退出游戏中的副本ds(如果有的话)
-- User.ExitPlayDs()

-- -- 同步离线状态到redis
-- local update_user_attr = {}
-- update_user_attr[ProtoEnum.UserAttrType.is_online] = UserAttrDef.ONLINE_STATE.OFFLINE
-- User.SetUserAttr(update_user_attr, false)

-- User.Logout()

-- -- 通知usermgr
-- local res, err = clusterd.call(3999, "usermgr", "Usermgr.NotifyLogout", { uid = context.uid, nid = moon.env("NODE") })
-- if err then
--     moon.error(string.format("User.Exit err = %s", json.pretty_encode(err)))
-- end
-- if res.error ~= "success" then
--     moon.error(string.format("User.Exit res = %s", json.pretty_encode(res)))
-- end

-- moon.quit()
-- return true
function DsNode.Exit(msg)
    -- 如果是 PVPVE 对局 (dsid >= 100000001) 则路由至 pvpvematchmgr
    if PvpveLogic.IsPvpveDsId(context.dsid) then
        if context.is_end then
            moon.warn("pvpve ds is play end", context.dsid)
        elseif msg and msg.silent then
            moon.warn("pvpve ds force exit by center, match_id = ", context.dsid)
        else
            moon.warn("pvpve ds crashed/disconnected before play end, rescue refund match_id = ", context.dsid)
            clusterd.send(3999, "pvpvematchmgr", "PVPVEMatchMgr.PlayEnd", {
                match_id = context.dsid,
                roomid = context.dsid,
                nid = math.tointeger(moon.env("NODE")) or moon.env("NODE"),
                addr_dsnode = context.addr_dsnode,
                crashed = true,
            })
        end
    -- 如果是普通副本则通知RoomMgr
    elseif context.dsid > 10000 then
        if context.is_end then
            moon.warn("ds is play end", context.dsid)
        elseif msg and msg.silent then
            -- 中心服主动强杀(卡死房间自愈/GM强结): 复位已在中心服完成, 不补发PlayEnd
            -- (此前强杀链路也会补发一次, 到达中心服后被注册校验拦截, 行为无害但语义多余)
            moon.warn("ds force exit by center, roomid = ", context.dsid)
        else
            -- 补发救场: 该 dsnode 未处理过结束上报(is_end=false)连接即断开。
            -- 注意此路径假设"连接断开=对局死亡", 若 DS 只是闪断后重连, 会把进行中的
            -- 对局拉回房间态(B 场景, 暂未做宽限期, 依赖此日志观察发生频率)
            moon.warn("ds not play end, rescue playend roomid, net_id = ", context.dsid, context.net_id)
            clusterd.send(3999, "roommgr", "Roommgr.PlayEnd",
                { roomid = context.dsid, nid = moon.env("NODE"), addr_dsnode = context.addr_dsnode })
        end
    else
        -- 走到这里说明 dgate 检测到主城 ds 的 TCP 断开(路径A); 探针判死(路径B)不经过这里
        moon.warn(string.format("CITYDS_EXIT cityid:%d net_id:%d uptime:%ds",
            context.dsid, context.net_id or -1,
            context.start_time and (moon.time() - context.start_time) or -1))
        clusterd.send(3999, "citymgr", "Citymgr.SetCityDestroy", context.dsid)
    end

    if context.dsid and context.dsid > 10000 and context.battle_squad_members and not context.battle_teams_ended then
        context.battle_teams_ended = true
        for sq_id, _ in pairs(context.battle_squad_members) do
            clusterd.send(3999, "battlereportmgr", "BattleReportmgr.MarkTeamEnded", context.dsid, sq_id)
        end
    end

    moon.quit()
    return true
end

function DsNode.C2SPing(req)
    req.stime = moon.time()
    context.S2C(CmdCode.S2CPong, req)
end

function DsNode.PBPingCmd(req)
    local ret =
    {
        time = req.msg.time
    }
    context.S2D(context.net_id, CmdCode.PBPongCmd, ret, req.msg_context.stub_id)
end

function DsNode.PBEnterCityReqCmd(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local res, err = clusterd.call(3999, "citymgr", "Citymgr.PlayerEnterCity", {
        cityid = req.msg.cityid,
        uid = req.msg.uid,
    })
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not err and res then
        local ret = {
            code = res.code,
            error = res.error,
        }
        context.S2D(context.net_id, CmdCode["PBEnterCityRspCmd"], ret, req.msg_context.stub_id) -- body
    else
        --moon.error(err)
        moon.error(string.format("err = %s", json.pretty_encode(res)))
    end
end

function DsNode.PBExitCityReqCmd(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local res, err = clusterd.call(3999, "citymgr", "Citymgr.PlayerExitCity", {
        cityid = req.msg.cityid,
        uid = req.msg.uid,
    })
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not err and res then
        local ret = {
            code = res.code,
            error = res.error,
        }
        context.S2D(context.net_id, CmdCode["PBExitCityRspCmd"], ret, req.msg_context.stub_id) -- body
    else
        --moon.error(err)
        moon.error(string.format("err = %s", json.pretty_encode(res)))
    end
end

function DsNode.PBUpdateCityReqCmd(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local res, err = clusterd.call(3999, "citymgr", "Citymgr.UpdateCityPlayer", {
        cityid = req.msg.cityid,
        player_num = req.msg.player_num,
    })
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not err and res then
        local ret = {
            code = res.code,
            error = res.error,
        }
        context.S2D(context.net_id, CmdCode["PBUpdateCityRspCmd"], ret, req.msg_context.stub_id) -- body
    else
        --moon.error(err)
        moon.error(string.format("err = %s", json.pretty_encode(res)))
    end
end

function DsNode.PBAddItemsCityPlayerReqCmd(req)
    -- 暂时省略校验，直接转发给玩家
    -- local res, err = context.call_user(req.msg.uid, "User.DsAddItems", req.msg.simple_items)
    -- -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    -- if err then
    --     moon.error(string.format("err = %s", json.pretty_encode(err)))
    -- end

    -- context.S2D(context.net_id, CmdCode["PBAddItemsCityPlayerRspCmd"], { code = res }, req.msg_context.stub_id)
    context.S2D(context.net_id, CmdCode["PBAddItemsCityPlayerRspCmd"], { code = ErrorCode.None }, req.msg_context.stub_id)
end

function DsNode.PBGetDsUserAttrReqCmd(req)
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no cityid"
        }
        context.S2D(context.net_id, CmdCode["PBGetDsUserAttrRspCmd"], ret, req.msg_context.stub_id)

        return
    end

    local ret = {
        code = ErrorCode.None,
        error = "",
        dsid = req.msg.dsid,
        quest_uid = req.msg.quest_uid,
    }
    local ret_attr = UserAttrLogic.GetOtherUserAttr(context, req.msg.quest_uid)
    if not ret_attr then
        ret.code = ErrorCode.UserOffline
        context.S2D(context.net_id, CmdCode["PBGetDsUserAttrRspCmd"], ret, req.msg_context.stub_id)
    else
        ret.info = ret_attr
        context.S2D(context.net_id, CmdCode["PBGetDsUserAttrRspCmd"], ret, req.msg_context.stub_id)
    end
end

function DsNode.PBGetDsUserBagsReqCmd(req)
    -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no cityid"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserBagsRspCmd"], ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "Bag.GetBagdata", req.msg.bags_name)
    if not res then
        moon.error("GetDsUserBags failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserBagsRspCmd"], ret, req.msg_context.stub_id)
    end

    local ret = {
        code = res.errcode,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
    }
    if res.bag_datas and table.size(res.bag_datas) >= 0 then
        ret.bag_datas = res.bag_datas
        -- PVPVE 规则对齐：乾坤匣物品出对局自动归入仓库且不可从仓库放入，进局一律为空匣
        return context.S2D(context.net_id, CmdCode["PBGetDsUserBagsRspCmd"], ret, req.msg_context.stub_id)
    else
        ret.code = res.errcode
        return context.S2D(context.net_id, CmdCode["PBGetDsUserBagsRspCmd"], ret, req.msg_context.stub_id)
    end
end

function DsNode.PBGetDsUserRolesReqCmd(req)
    if not req.msg.dsid
        or not req.msg.quest_uid
        or not req.msg.roleids
        or table.size(req.msg.roleids) <= 0 then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no cityid"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserRolesRspCmd"], ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "Role.GetRolesInfo", req.msg.roleids)
    if not res then
        moon.error("GetDsUserRoles failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserRolesRspCmd"], ret, req.msg_context.stub_id)
    end

    local ret = {
        code = res.errcode,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
    }
    if res.roles_info and table.size(res.roles_info) >= 0 then
        ret.role_datas = res.roles_info
        return context.S2D(context.net_id, CmdCode["PBGetDsUserRolesRspCmd"], ret, req.msg_context.stub_id)
    else
        ret.code = res.errcode
        return context.S2D(context.net_id, CmdCode["PBGetDsUserRolesRspCmd"], ret, req.msg_context.stub_id)
    end
end

local function calc_battle_account_level(account_exp)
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

local function save_battle_team_rosters(match_id, room_str)
    if not match_id or match_id <= 0 or not room_str or room_str == "" then
        return
    end
    local ok_b, pbdata = pcall(crypt.base64decode, room_str)
    if not ok_b or not pbdata then
        return
    end
    local ok_d, ds_data = pcall(protocol.decodewithname, "PBDsCreateData", pbdata)
    if not ok_d or type(ds_data) ~= "table" or not ds_data.uids or #ds_data.uids == 0 then
        return
    end

    local is_pvpve = PvpveLogic.IsPvpveDsId(match_id)
    local uid_squad_map = ds_data.uid_squad_id or {}
    context.battle_squad_map = {}
    context.battle_squad_members = {}

    local all_uids = {}
    for _, raw_uid in ipairs(ds_data.uids) do
        local uid = math.tointeger(raw_uid) or tonumber(raw_uid) or 0
        if uid > 0 then
            table.insert(all_uids, uid)
            local sq_id
            if is_pvpve then
                sq_id = math.tointeger(uid_squad_map[uid] or uid_squad_map[tostring(uid)]) or 1
            elseif #ds_data.uids <= 1 then
                sq_id = 0
            else
                sq_id = 1
            end
            context.battle_squad_map[uid] = sq_id
            if not context.battle_squad_members[sq_id] then
                context.battle_squad_members[sq_id] = {}
            end
            table.insert(context.battle_squad_members[sq_id], uid)
        end
    end

    if #all_uids == 0 then
        return
    end

    local simple_attrs = {}
    local ok_s, res_s = pcall(Database.RedisGetSimpleUserAttr, context.addr_db_redis, all_uids)
    if ok_s and type(res_s) == "table" then
        simple_attrs = res_s
    end

    for sq_id, members in pairs(context.battle_squad_members) do
        local roster = {}
        for _, uid in ipairs(members) do
            local sa = simple_attrs[uid] or {}
            table.insert(roster, {
                uid = uid,
                nick_name = sa.nick_name or "",
                head_icon = math.tointeger(sa.head_icon) or 0,
                head_frame = math.tointeger(sa.head_frame) or 0,
                level = calc_battle_account_level(sa.account_exp),
                guild_id = math.tointeger(sa.guild_id) or 0,
                guild_name = sa.guild_name or "",
                guild_badge_frame_id = math.tointeger(sa.guild_badge_frame_id) or 0,
                role_id = math.tointeger(sa.cur_show_role or sa.cur_model_role) or 0,
            })
        end
        clusterd.send(3999, "battlereportmgr", "BattleReportmgr.SaveTeamRoster", match_id, sq_id, json.encode(roster))
    end
end

local function inject_battle_team_meta(roomid, uid, settle_tbl)
    if type(settle_tbl) ~= "table" then
        return
    end
    local sq_id = (context.battle_squad_map and context.battle_squad_map[uid]) or 0
    local members = context.battle_squad_members and context.battle_squad_members[sq_id]
    local team_sz = (members and #members > 0) and #members or 1
    settle_tbl.battle_match_id = math.tointeger(roomid) or 0
    settle_tbl.battle_squad_id = math.tointeger(sq_id) or 0
    settle_tbl.battle_expected_team_size = team_sz
end

function DsNode.PBGetDsCreateDataReqCmd(req)
    if not req.msg.roomid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no roomid"
        }
        context.S2D(context.net_id, CmdCode["PBGetDsCreateDataRspCmd"], ret, req.msg_context.stub_id)

        return
    end

    local res, err
    if PvpveLogic.IsPvpveDsId(req.msg.roomid) then
        res, err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.GetMatchCreateData", {
            match_id = req.msg.roomid,
            roomid = req.msg.roomid,
        })
    else
        res, err = clusterd.call(3999, "roommgr", "Roommgr.GetRoomCreateData", {
            roomid = req.msg.roomid,
        })
    end
    if res then
        moon.warn(string.format("res = %s", json.pretty_encode(res)))
    end
    if err then
        moon.warn(string.format("err = %s", json.pretty_encode(err)))
    end
    if not err and res and res.code == ErrorCode.None then
        pcall(save_battle_team_rosters, req.msg.roomid, res.room_str)
        local ret = {
            code = res.code,
            error = res.error,
            roomid = req.msg.roomid,
            room_str = res.room_str,
        }
        context.S2D(context.net_id, CmdCode["PBGetDsCreateDataRspCmd"], ret, req.msg_context.stub_id)
    else
        local ret = {
            code = (res and res.code) or ErrorCode.ServerInternalError,
            error = (res and res.error) or tostring(err or "unknown error"),
            roomid = req.msg.roomid,
        }
        context.S2D(context.net_id, CmdCode["PBGetDsCreateDataRspCmd"], ret, req.msg_context.stub_id)
    end
end

function DsNode.PBGetDsUserImageReqCmd(req)
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no cityid"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserImageRspCmd"], ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "ItemImage.GetImagesInfo")
    if not res then
        moon.error("GetDsUserRoles failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserImageRspCmd"], ret, req.msg_context.stub_id)
    end

    --moon.warn(string.format("GetImagesInfo res = %s", json.pretty_encode(res)))

    local ret = {
        code = res.errcode,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
    }
    if res.errcode == ErrorCode.None and res.image_data then
        if PvpveLogic.IsPvpveDsId(context.dsid) then
            -- PVPVE 初级场/高级场初始化不带入强化等级（清空所有装备/道具强化图鉴，保留外观皮肤与合成配方）
            ret.image_data = {
                item_image = {},
                magic_item_image = {},
                human_diagrams_image = {},
                ghost_diagrams_image = {},
                space_ring_image = {},
                ghost_relic_image = {},
                skin_image = res.image_data.skin_image,
                item_wear_skin = res.image_data.item_wear_skin,
                composite_formula = res.image_data.composite_formula,
            }
        else
            ret.image_data = res.image_data
        end
        --moon.warn(string.format("GetImagesInfo ret = %s", json.pretty_encode(ret)))
        return context.S2D(context.net_id, CmdCode["PBGetDsUserImageRspCmd"], ret, req.msg_context.stub_id)
    else
        return context.S2D(context.net_id, CmdCode["PBGetDsUserImageRspCmd"], ret, req.msg_context.stub_id)
    end
end

function DsNode.CheckUserOnlineInfo(uids)
    local now_ts = moon.time()
    local need_query = false
    for _, uid in pairs(uids) do
        if not context.uid_addr_map[uid]
            or context.uid_addr_map[uid].node == 0
            or context.uid_addr_map[uid].addr_user == 0
            or now_ts - context.uid_addr_map[uid].get_ts > 60 then
            need_query = true
            break
        end
    end

    if need_query then
        --查询在线用户列表
        local online_uids, err = clusterd.call(3999, "usermgr", "Usermgr.getOnlineUsers", uids)
        if not online_uids then
            moon.error(err)
        end
        --更新uid_addr_map
        for uid, info in pairs(online_uids) do
            local node, addr_user = info.nid, info.addr_user
            if node ~= 0 or addr_user ~= 0 then
                context.uid_addr_map[uid] = {
                    node = info.nid,
                    addr_user = info.addr_user,
                    get_ts = now_ts,
                }
            end
        end
    end

    local offline_uids = {}
    for _, uid in pairs(uids) do
        if not context.uid_addr_map[uid]
            or context.uid_addr_map[uid].node == 0
            or context.uid_addr_map[uid].addr_user == 0 then
            table.insert(offline_uids, uid)
        end
    end
    if table.size(offline_uids) > 0 then
        return false, offline_uids
    end

    return true
end

function DsNode.ExitPlayDs(uid)
    if not context.uid_addr_map[uid] then
        return
    end

    context.S2D(context.net_id, CmdCode["PBNotifyDsPlayerOffSyncCmd"], { uid = uid }, 0)
    context.uid_addr_map[uid] = nil
end

function DsNode.PBDsNotifyPlayerEnterReqCmd(req)
    if not req.msg.roomid or not req.msg.uids then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no roomid or no uids"
        }
        return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayerEnterRspCmd"], ret, req.msg_context.stub_id)
    end

    local success, offline_uids = DsNode.CheckUserOnlineInfo(req.msg.uids)
    if not success then
        local ret = {
            code = ErrorCode.UserOffline,
            error = "user offline",
            uids = offline_uids,
        }
        return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayerEnterRspCmd"], ret, req.msg_context.stub_id)
    end

    --遍历在线用户列表，发送消息
    local mine_node = math.tointeger(moon.env("NODE"))
    for _, uid in pairs(req.msg.uids) do
        if context.uid_addr_map[uid] then
            local node, addr_user = context.uid_addr_map[uid].node, context.uid_addr_map[uid].addr_user
            if node ~= 0 or addr_user ~= 0 then
                if mine_node == node then
                    moon.send("lua", addr_user, "User.InPlay",
                        { ds_node = mine_node, ds_addr = context.addr_dsnode, roomid = req.msg.roomid })
                else
                    clusterd.send(node, addr_user, "User.InPlay", {ds_node = mine_node, ds_addr = context.addr_dsnode, roomid = req.msg.roomid})
                end
            else
                moon.warn("send_user User.InPlay failed, node = ", node, " uid= ", uid, "addr_user = ", addr_user)
            end
        end
    end

    local ret = {
        code = ErrorCode.None,
        error = "",
        roomid = req.msg.roomid,
        uids = req.msg.uids,
    }
    return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayerEnterRspCmd"], ret, req.msg_context.stub_id)
end

function DsNode.PBDsNotifyPlayerExitReqCmd(req)
    local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    if not req.msg.roomid or not req.msg.uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no roomid or no uid"
        }
        return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayerExitRspCmd"], ret, req.msg_context.stub_id)
    end

    local success, offline_uids = DsNode.CheckUserOnlineInfo({req.msg.uid})
    if not success then
        moon.warn(string.format("PBDsNotifyPlayerExitReqCmd user offline, uid = %s", json.pretty_encode(offline_uids)))
    end

    local mine_node = math.tointeger(moon.env("NODE"))
    local node, addr_user = 0, 0
    if context.uid_addr_map[req.msg.uid] then
        node, addr_user = context.uid_addr_map[req.msg.uid].node, context.uid_addr_map[req.msg.uid].addr_user
    end

    --寻找在线用户列表，发送消息
    if node ~= 0 or addr_user ~= 0 then
        local send_data = {
            roomid = req.msg.roomid,
            need_exit_room = false,
            is_early_retreat = false,
            -- need_settle = req.msg.need_settle,
            -- player_settle = req.msg.player_settle,
        }
        -- 现在提前撤离玩家不让踢出房间了
        -- if req.msg.need_settle and req.msg.need_settle == 1 then
        --     send_data.need_exit_room = true
        -- end
        if req.msg.need_settle and req.msg.need_settle == 1 then
            send_data.is_early_retreat = true
        end
        if mine_node == node then
            moon.send("lua", addr_user, "User.OutPlay", send_data)
        else
            clusterd.send(node, addr_user, "User.OutPlay", send_data)
        end
    else
        moon.warn("send_user User.OutPlay failed, node = ", node, " uid= ", req.msg.uid, "addr_user = ", addr_user)
    end

    -- 往数据库中写入结算信息并通知User（增加 already_settle[uid] 幂等锁防与 PlayEnd 双重结算）
    local did_settle = false
    if req.msg.need_settle and req.msg.need_settle == 1 then
        if not context.already_settle then
            context.already_settle = {}
        end
        if context.already_settle[req.msg.uid] then
            moon.error(string.format("PBDsNotifyPlayerExitReqCmd uid = %d already settle", req.msg.uid))
        else
            context.already_settle[req.msg.uid] = true
            did_settle = true
            -- PVPVE: atomically claim uniqids from BOTH out_uniq_items AND safebox_bag BEFORE pushing settlement to Redis (blocks duplication before grant!)
            if PvpveLogic.IsPvpveDsId(req.msg.roomid) and req.msg.player_settle then
                local candidate_uqs = {}
                if req.msg.player_settle.out_uniq_items then
                    for _, it in pairs(req.msg.player_settle.out_uniq_items) do
                        if it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                            table.insert(candidate_uqs, it.common_info.uniqid)
                        end
                    end
                end
                if req.msg.player_settle.safebox_bag and req.msg.player_settle.safebox_bag.items then
                    for _, it in pairs(req.msg.player_settle.safebox_bag.items) do
                        if it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                            table.insert(candidate_uqs, it.common_info.uniqid)
                        end
                    end
                end
                if #candidate_uqs > 0 then
                    local rejected_set = {}
                    -- 本 DSNode 本地唯一所有权表先行防重（即使 Mgr 节点瞬时超时也能 100% 阻断同局跨玩家复制）
                    context.pvpve_claimed_uqs = context.pvpve_claimed_uqs or {}
                    for _, uq in ipairs(candidate_uqs) do
                        local key = tostring(uq)
                        local prev = context.pvpve_claimed_uqs[key]
                        if prev ~= nil then
                            moon.error(string.format("[AntiCheat][DSNODE_LOCAL_DUP_BLOCKED] room=%d uniqid=%s prev=%d cur=%d",
                                req.msg.roomid, key, prev, req.msg.uid))
                            rejected_set[key] = true
                        else
                            context.pvpve_claimed_uqs[key] = req.msg.uid
                        end
                    end
                    local claim_res = nil
                    local claim_token = string.format("exit_%d_%d_%d", req.msg.roomid, req.msg.uid, moon.now())
                    for attempt = 1, 2 do
                        local ok_c, res_c, err_c = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.ClaimExtractUniqids", {
                            match_id = req.msg.roomid,
                            uid = req.msg.uid,
                            uniqids = candidate_uqs,
                            claim_token = claim_token,
                        })
                        if ok_c and type(res_c) == "table" then
                            claim_res = res_c
                            break
                        end
                        moon.error(string.format("[PVPVE] ClaimExtractUniqids exit rpc failed attempt=%d room=%d uid=%d err=%s",
                            attempt, req.msg.roomid, req.msg.uid, tostring(err_c or res_c)))
                        if attempt == 1 then moon.sleep(80) end
                    end
                    if claim_res and claim_res.rejected then
                        for k, v in pairs(claim_res.rejected) do
                            if v then rejected_set[k] = true end
                        end
                    end
                    if next(rejected_set) then
                        if req.msg.player_settle.out_uniq_items then
                            local filtered = {}
                            for _, it in pairs(req.msg.player_settle.out_uniq_items) do
                                local key = it.common_info and it.common_info.uniqid and tostring(it.common_info.uniqid) or ""
                                if key == "" or key == "0" or not rejected_set[key] then
                                    table.insert(filtered, it)
                                end
                            end
                            req.msg.player_settle.out_uniq_items = filtered
                        end
                        if req.msg.player_settle.safebox_bag and req.msg.player_settle.safebox_bag.items then
                            local filtered_sb = {}
                            for pos, it in pairs(req.msg.player_settle.safebox_bag.items) do
                                local key = it.common_info and it.common_info.uniqid and tostring(it.common_info.uniqid) or ""
                                if key == "" or key == "0" or not rejected_set[key] then
                                    filtered_sb[pos] = it
                                end
                            end
                            req.msg.player_settle.safebox_bag.items = filtered_sb
                        end
                    end
                end
            end
            inject_battle_team_meta(req.msg.roomid, req.msg.uid, req.msg.player_settle)
            moon.warn(string.format("PBDsNotifyPlayerExitReqCmd settle uid = %d, player_settle = %s", req.msg.uid, json.pretty_encode(req.msg.player_settle)))
            Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleSettleKey(), req.msg.uid,
                req.msg.player_settle)

            if node ~= 0 or addr_user ~= 0 then
                if mine_node == node then
                    moon.send("lua", addr_user, "User.NotifyGameSettle")
                else
                    clusterd.send(node, addr_user, "User.NotifyGameSettle")
                end
            end
        end
    end

    if PvpveLogic.IsPvpveDsId(req.msg.roomid) and req.msg.need_settle == 1 then
        local uniqids = {}
        if req.msg.player_settle and req.msg.player_settle.out_uniq_items then
            for _, it in pairs(req.msg.player_settle.out_uniq_items) do
                if it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                    table.insert(uniqids, it.common_info.uniqid)
                end
            end
        end
        local is_evacuated = did_settle and req.msg.player_settle ~= nil and ((tonumber(req.msg.player_settle.is_complete) or 0) > 0 or (tonumber(req.msg.player_settle.is_retreat) or 0) > 0)
        clusterd.send(3999, "pvpvematchmgr", "PVPVEMatchMgr.OnPlayerExitMatch", {
            match_id = req.msg.roomid,
            uid = req.msg.uid,
            settled = did_settle,
            evacuated = is_evacuated,
            uniqids = uniqids,
        })
    end

    context.uid_addr_map[req.msg.uid] = nil

    local ret = {
        code = ErrorCode.None,
        error = "",
        roomid = req.msg.roomid,
        uid = req.msg.uid,
    }
    return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayerExitRspCmd"], ret, req.msg_context.stub_id)
end

function DsNode.PBDsNotifyPlayEndReqCmd(req)
    moon.warn("PBDsNotifyPlayEndReqCmd roomid = ", req.msg.roomid)
    if not req.msg.roomid then
        moon.error("PBDsNotifyPlayEndReqCmd no roomid")
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no roomid or no uids"
        }
        return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayEndRspCmd"], ret, req.msg_context.stub_id)
    end

    -- 先往数据库中写入结算信息
    if req.msg.need_settle == 1 then
        -- [精力] 宝箱是否发放由 DS 按开局注入的实扣结果(PBDsCreateData.energy_paid_full)判定, 服务器不再注入/判定
        for uid, settle_info in pairs(req.msg.players_settle) do
            moon.warn(string.format("PBDsNotifyPlayEndReqCmd settle uid = %d, settle_info = %s", uid,
                json.pretty_encode(settle_info)))
            if context.already_settle and context.already_settle[uid] then
                moon.error(string.format("PBDsNotifyPlayEndReqCmd uid = %d already settle", uid))
            else
                if not context.already_settle then
                    context.already_settle = {}
                end
                context.already_settle[uid] = true
                -- PVPVE: atomically claim uniqids from BOTH out_uniq_items AND safebox_bag BEFORE pushing batch settlement to Redis
                if PvpveLogic.IsPvpveDsId(req.msg.roomid) and settle_info then
                    local candidate_uqs = {}
                    if settle_info.out_uniq_items then
                        for _, it in pairs(settle_info.out_uniq_items) do
                            if it and it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                                table.insert(candidate_uqs, it.common_info.uniqid)
                            end
                        end
                    end
                    if settle_info.safebox_bag and settle_info.safebox_bag.items then
                        for _, it in pairs(settle_info.safebox_bag.items) do
                            if it and it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                                table.insert(candidate_uqs, it.common_info.uniqid)
                            end
                        end
                    end
                    if #candidate_uqs > 0 then
                        local rejected_set = {}
                        context.pvpve_claimed_uqs = context.pvpve_claimed_uqs or {}
                        for _, uq in ipairs(candidate_uqs) do
                            local key = tostring(uq)
                            local prev = context.pvpve_claimed_uqs[key]
                            if prev ~= nil then
                                moon.error(string.format("[AntiCheat][DSNODE_LOCAL_DUP_BLOCKED] room=%d uniqid=%s prev=%d cur=%d",
                                    req.msg.roomid, key, prev, uid))
                                rejected_set[key] = true
                            else
                                context.pvpve_claimed_uqs[key] = uid
                            end
                        end
                        local claim_res = nil
                        local claim_token = string.format("playend_%d_%d_%d", req.msg.roomid, uid, moon.now())
                        for attempt = 1, 2 do
                            local ok_c, res_c, err_c = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.ClaimExtractUniqids", {
                                match_id = req.msg.roomid,
                                uid = uid,
                                uniqids = candidate_uqs,
                                claim_token = claim_token,
                            })
                            if ok_c and type(res_c) == "table" then
                                claim_res = res_c
                                break
                            end
                            moon.error(string.format("[PVPVE] ClaimExtractUniqids playend rpc failed attempt=%d room=%d uid=%d err=%s",
                                attempt, req.msg.roomid, uid, tostring(err_c or res_c)))
                            if attempt == 1 then moon.sleep(80) end
                        end
                        if claim_res and claim_res.rejected then
                            for k, v in pairs(claim_res.rejected) do
                                if v then rejected_set[k] = true end
                            end
                        end
                        if next(rejected_set) then
                            if settle_info.out_uniq_items then
                                local filtered = {}
                                for _, it in pairs(settle_info.out_uniq_items) do
                                    local key = it and it.common_info and it.common_info.uniqid and tostring(it.common_info.uniqid) or ""
                                    if key == "" or key == "0" or not rejected_set[key] then
                                        table.insert(filtered, it)
                                    end
                                end
                                settle_info.out_uniq_items = filtered
                            end
                            if settle_info.safebox_bag and settle_info.safebox_bag.items then
                                local filtered_sb = {}
                                for pos, it in pairs(settle_info.safebox_bag.items) do
                                    local key = it and it.common_info and it.common_info.uniqid and tostring(it.common_info.uniqid) or ""
                                    if key == "" or key == "0" or not rejected_set[key] then
                                        filtered_sb[pos] = it
                                    end
                                end
                                settle_info.safebox_bag.items = filtered_sb
                            end
                        end
                    end
                end
                inject_battle_team_meta(req.msg.roomid, uid, settle_info)
                Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleSettleKey(), uid, settle_info)
            end
        end
    end

    if PvpveLogic.IsPvpveDsId(req.msg.roomid) then
        local end_uniqids = {}
        local end_evacuated = {}
        if req.msg.players_settle then
            for puid, psettle in pairs(req.msg.players_settle) do
                if psettle then
                    if (tonumber(psettle.is_complete) or 0) > 0 or (tonumber(psettle.is_retreat) or 0) > 0 then
                        end_evacuated[tonumber(puid) or puid] = true
                    end
                    if psettle.out_uniq_items then
                        for _, it in pairs(psettle.out_uniq_items) do
                            if it and it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                                table.insert(end_uniqids, { uid = puid, uniqid = it.common_info.uniqid })
                            end
                        end
                    end
                end
            end
        end
        clusterd.send(3999, "pvpvematchmgr", "PVPVEMatchMgr.PlayEnd", {
            match_id = req.msg.roomid,
            roomid = req.msg.roomid,
            nid = math.tointeger(moon.env("NODE")) or moon.env("NODE"),
            addr_dsnode = context.addr_dsnode,
            crashed = false,
            uniqids = end_uniqids,
            evacuated_uids = end_evacuated,
        })
    else
        clusterd.send(3999, "roommgr", "Roommgr.PlayEnd",
            { roomid = req.msg.roomid, nid = moon.env("NODE"), addr_dsnode = context.addr_dsnode })
    end
    if context.battle_squad_members and not context.battle_teams_ended then
        context.battle_teams_ended = true
        for sq_id, _ in pairs(context.battle_squad_members) do
            clusterd.send(3999, "battlereportmgr", "BattleReportmgr.MarkTeamEnded", req.msg.roomid, sq_id)
        end
    end
    context.is_end = true

    local ret = {
        code = ErrorCode.None,
        error = "success end"
    }
    return context.S2D(context.net_id, CmdCode["PBDsNotifyPlayEndRspCmd"], ret, req.msg_context.stub_id)
end

function DsNode.PBGetDsUserBattleGodsReqCmd(req)
    if not req.msg.dsid
        or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no dsid or no quest_uid"
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGodsRspCmd, ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "Gods.GetBattleGods")
    if not res then
        moon.error("GetDsUserBattleGods failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user"
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGodsRspCmd, ret, req.msg_context.stub_id)
    end

    local ret = {
        code = res.errcode,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
        gods_info = res,
    }
    return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGodsRspCmd, ret, req.msg_context.stub_id)
end

function DsNode.PBGetDsUserBattleGhostReqCmd(req)
    if not req.msg.dsid
        or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no dsid or no quest_uid",
            dsid = context.dsid or (req.msg and req.msg.dsid) or 0,
            quest_uid = (req.msg and req.msg.quest_uid) or 0,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGhostRspCmd, ret, req.msg_context.stub_id)
    end

    local is_pvpve = PvpveLogic.IsPvpveDsId(context.dsid or req.msg.dsid or 0)
    local res, err = context.call_user(req.msg.quest_uid, "Ghost.GetBattleGhostInfo", is_pvpve)
    if not res then
        moon.error("GetDsUserBattleGhost failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user",
            dsid = context.dsid or req.msg.dsid or 0,
            quest_uid = req.msg.quest_uid,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGhostRspCmd, ret, req.msg_context.stub_id)
    end

    local ret = {
        code = res.code or ErrorCode.None,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
        battle_ghost = res.battle_ghost,
        relic_tags = res.relic_tags or {},
    }
    return context.S2D(context.net_id, CmdCode.PBGetDsUserBattleGhostRspCmd, ret, req.msg_context.stub_id)
end

-- v13: 主城 DS 12槽私密斗灵台权威结算上报
function DsNode.PBDsGhostArenaSettleReqCmd(req)
    local msg = req.msg or {}
    local ticket_id = msg.ticket_id or 0
    local uid = msg.uid or 0
    if not msg.dsid or ticket_id <= 0 or uid <= 0 then
        return context.S2D(context.net_id, CmdCode.PBDsGhostArenaSettleRspCmd, {
            code = ErrorCode.ParamInvalid,
            error = "invalid settle params",
            ticket_id = ticket_id,
        }, req.msg_context.stub_id)
    end
    local addr_arena = moon.queryservice("ghost_arena")
    if not addr_arena or addr_arena == 0 then
        return context.S2D(context.net_id, CmdCode.PBDsGhostArenaSettleRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "ghost_arena service unavailable",
            ticket_id = ticket_id,
        }, req.msg_context.stub_id)
    end
    local res = moon.call("lua", addr_arena, "SettleFromDs", ticket_id, uid, msg.winner or 2, msg.duration_ticks or 1)
    local target_node = nil
    -- 多 Game 节点容错：若本节点 ghost_arena 查无战票，经 usermgr 定位玩家所在节点并跨节点转发结算
    if res and res.code == ErrorCode.ParamInvalid and res.error == "战票不存在或已结算" then
        local ok_u, ures = pcall(clusterd.call, 3999, "usermgr", "Usermgr.getAddrUserByUid", uid)
        if ok_u and ures and ures.nid and ures.nid ~= 0 then
            local ok_r, remote_res = pcall(clusterd.call, ures.nid, "ghost_arena", "SettleFromDs", ticket_id, uid, msg.winner or 2, msg.duration_ticks or 1)
            if ok_r and remote_res then
                res = remote_res
                target_node = ures.nid
            end
        end
    end
    if not res then
        return context.S2D(context.net_id, CmdCode.PBDsGhostArenaSettleRspCmd, {
            code = ErrorCode.ServerInternalError,
            error = "settle rpc failed",
            ticket_id = ticket_id,
        }, req.msg_context.stub_id)
    end
    local function queue_offline(cmd_name, target_uid, payload)
        if target_node then
            pcall(clusterd.call, target_node, "ghost_arena", cmd_name, target_uid, payload)
        else
            pcall(moon.call, "lua", addr_arena, cmd_name, target_uid, payload)
        end
    end
    if res and res.code == ErrorCode.None then
        local ok, delivered = pcall(context.call_user, uid, "GhostArena.OnDsBattleSettled", res)
        if (not ok or not delivered) and (res.run_finished or (res.host_cheer_bonus and res.host_cheer_bonus > 0)) then
            -- 战斗结束瞬间玩家若掉线, 持久化入队待上线/重拉信息时自动补发, 杜绝丢奖!
            queue_offline("QueueOfflineSettleReward", uid, {
                code = res.code,
                run_finished = res.run_finished,
                score_delta = res.score_delta,
                rewards = res.rewards,
                replay = res.replay,
                run_state = res.run_state,
                new_score = res.new_score,
                host_cheer_bonus = res.host_cheer_bonus,
            })
        end
    end
    -- v13.1: 转发公开大台(#0)押注派奖/退本结果给各围观押注玩家（含离线/对局失效退本队列兜底）
    if res.bet_payouts then
        for _, info in ipairs(res.bet_payouts) do
            if info and info.uid and info.uid > 0 then
                local ok, delivered = pcall(context.call_user, info.uid, "GhostArena.OnBetSettled", info)
                if not ok or not delivered then
                    queue_offline("QueueOfflineBetPayout", info.uid, info)
                end
            end
        end
    end
    return context.S2D(context.net_id, CmdCode.PBDsGhostArenaSettleRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
        ticket_id = ticket_id,
    }, req.msg_context.stub_id)
end

-- 二期: 九州灵脉三宗战场 (10v10v10) DS 幂等战局结算上报 -> guildwarmgr
function DsNode.PBDsGuildWarSettleReqCmd(req)
    local msg = req.msg or {}
    local match_id = msg.match_id or 0
    if match_id <= 0 then
        return context.S2D(context.net_id, CmdCode.PBDsGuildWarSettleRspCmd, {
            code = ErrorCode.ParamInvalid or 1,
            error = "invalid match_id",
        }, req.msg_context.stub_id)
    end
    local ok, res = pcall(clusterd.call, 3999, "guildwarmgr", "OnDsMatchSettle", msg)
    if not ok or not res then
        return context.S2D(context.net_id, CmdCode.PBDsGuildWarSettleRspCmd, {
            code = ErrorCode.ServerInternalError or 1,
            error = tostring(res or "guildwarmgr settle rpc failed"),
        }, req.msg_context.stub_id)
    end
    return context.S2D(context.net_id, CmdCode.PBDsGuildWarSettleRspCmd, {
        code = res.code or ErrorCode.None,
        error = res.error or "",
    }, req.msg_context.stub_id)
end

function DsNode.PBDsNotifyRemainItemsReqCmd(req)
    if not req.msg.roomid or not req.msg.belong_uid or not req.msg.remain_items then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no roomid or no belong_uid or no remain_items"
        }
        return context.S2D(context.net_id, CmdCode.PBDsNotifyRemainItemsRspCmd, ret, req.msg_context.stub_id)
    end

    -- PVPVE: claim returned teammate item uniqids before crediting mail-back (blocks cross-player dup!)
    if PvpveLogic.IsPvpveDsId(req.msg.roomid) and table.size(req.msg.remain_items) > 0 then
        local ret_uqs = {}
        for _, it in pairs(req.msg.remain_items) do
            if it and it.common_info and it.common_info.uniqid and it.common_info.uniqid ~= 0 then
                table.insert(ret_uqs, it.common_info.uniqid)
            end
        end
        if #ret_uqs > 0 then
            local rejected_set = {}
            context.pvpve_claimed_uqs = context.pvpve_claimed_uqs or {}
            for _, uq in ipairs(ret_uqs) do
                local key = tostring(uq)
                local prev = context.pvpve_claimed_uqs[key]
                if prev ~= nil then
                    moon.error(string.format("[AntiCheat][DSNODE_LOCAL_DUP_BLOCKED] room=%d uniqid=%s prev=%d cur=%d",
                        req.msg.roomid, key, prev, req.msg.belong_uid))
                    rejected_set[key] = true
                else
                    context.pvpve_claimed_uqs[key] = req.msg.belong_uid
                end
            end
            local claim_res = nil
            local claim_token = string.format("remain_%d_%d_%d", req.msg.roomid, req.msg.belong_uid, moon.now())
            for attempt = 1, 2 do
                local ok_c, res_c, err_c = pcall(clusterd.call, 3999, "pvpvematchmgr", "PVPVEMatchMgr.ClaimExtractUniqids", {
                    match_id = req.msg.roomid,
                    uid = req.msg.belong_uid,
                    uniqids = ret_uqs,
                    claim_token = claim_token,
                })
                if ok_c and type(res_c) == "table" then
                    claim_res = res_c
                    break
                end
                moon.error(string.format("[PVPVE] ClaimExtractUniqids remain rpc failed attempt=%d room=%d uid=%d err=%s",
                    attempt, req.msg.roomid, req.msg.belong_uid, tostring(err_c or res_c)))
                if attempt == 1 then moon.sleep(80) end
            end
            if claim_res and claim_res.rejected then
                for k, v in pairs(claim_res.rejected) do
                    if v then rejected_set[k] = true end
                end
            end
            if next(rejected_set) then
                local filtered = {}
                for _, it in ipairs(req.msg.remain_items) do
                    local key = it and it.common_info and it.common_info.uniqid and tostring(it.common_info.uniqid) or ""
                    if key == "" or key == "0" or not rejected_set[key] then
                        table.insert(filtered, it)
                    end
                end
                req.msg.remain_items = filtered
            end
        end
    end

    -- 先往数据库中写入退还信息
    if table.size(req.msg.remain_items) > 0 then
        Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleReturnKey(), req.msg.belong_uid,
            req.msg.remain_items)

        local mine_node = math.tointeger(moon.env("NODE"))
        local target_info = context.uid_addr_map[req.msg.belong_uid]
        local target_node, target_addr = nil, nil
        if target_info then
            target_node, target_addr = target_info.node, target_info.addr_user
        else
            local ok, online_map = pcall(clusterd.call, 3999, "usermgr", "Usermgr.getOnlineUsers", { req.msg.belong_uid })
            local info = ok and online_map and online_map[req.msg.belong_uid] or nil
            if info and info.nid and info.nid ~= 0 and info.addr_user and info.addr_user ~= 0 then
                target_node, target_addr = info.nid, info.addr_user
            end
        end
        if target_node and target_addr then
            if mine_node == target_node then
                moon.send("lua", target_addr, "User.NotifyGameReturnItems")
            else
                clusterd.send(target_node, target_addr, "User.NotifyGameReturnItems")
            end
        end
    end
    local ret = {
        code = ErrorCode.None,
        error = "",
    }
    return context.S2D(context.net_id, CmdCode.PBDsNotifyRemainItemsRspCmd, ret, req.msg_context.stub_id)
end

function DsNode.PBGetDsUserAntiqueReqCmd(req)
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "no cityid"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserAntiqueRspCmd"], ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "AntiqueShowcase.GetAntiqueShowcaseInfo")
    if not res then
        moon.error("GetDsUserRoles failed:", err)
        local ret = {
            code = ErrorCode.UserOffline,
            error = "no user"
        }
        return context.S2D(context.net_id, CmdCode["PBGetDsUserAntiqueRspCmd"], ret, req.msg_context.stub_id)
    end

    --moon.warn(string.format("GetImagesInfo res = %s", json.pretty_encode(res)))

    local ret = {
        code = res.errcode,
        error = "",
        dsid = context.dsid,
        quest_uid = req.msg.quest_uid,
    }
    if res.errcode == ErrorCode.None and res.antique_showcase_data then
        if PvpveLogic.IsPvpveDsId(context.dsid) then
            -- PVPVE 初级场/高级场初始化不带入藏品词条加成
            ret.antique_showcase_data = {}
        else
            ret.antique_showcase_data = res.antique_showcase_data
        end
        --moon.warn(string.format("GetImagesInfo ret = %s", json.pretty_encode(ret)))
        return context.S2D(context.net_id, CmdCode["PBGetDsUserAntiqueRspCmd"], ret, req.msg_context.stub_id)
    else
        return context.S2D(context.net_id, CmdCode["PBGetDsUserAntiqueRspCmd"], ret, req.msg_context.stub_id)
    end
end

function DsNode.PBDsGetAllYesAveragePriceReqCmd(req)
    -- moon.warn("PBDsGetAllYesAveragePriceReqCmd start")
    -- if not req.msg.dsid then
    --     local ret = {
    --         code = ErrorCode.CityVerifyFailed,
    --         error = "no cityid"
    --     }
    --     return context.S2D(context.net_id, CmdCode.PBDsGetAllYesAveragePriceRspCmd, ret, req.msg_context.stub_id)
    -- end
    -- moon.warn("PBDsGetAllYesAveragePriceReqCmd step 2")
    local start_config_id = 0
    local id_price_list = {}
    while true do
        local records = Database.gettraderecordaveragepriceseq(context.addr_db_user, start_config_id, 1000)
        if not records or table.size(records) <= 0 then
            moon.error("Trademgr.Start gettraderecordaveragepriceseq failed", start_config_id, 1000)
            break
        end
        for id, price in pairs(records) do
            if id > start_config_id then
                start_config_id = id
            end
            id_price_list[id] = price
        end

        if table.size(records) < 1000 then
            break
        end
    end

    local skin_start_config_id = 0
    local skin_id_price_list = {}
    while true do
        local records = Database.getskintraderecordaveragepriceseq(context.addr_db_user, skin_start_config_id, 1000)
        if not records or table.size(records) <= 0 then
            moon.error("Trademgr.Start getskintraderecordaveragepriceseq failed", skin_start_config_id, 1000)
            break
        end
        for id, price in pairs(records) do
            if id > skin_start_config_id then
                skin_start_config_id = id
            end
            skin_id_price_list[id] = price
        end

        if table.size(records) < 1000 then
            break
        end
    end

    --moon.warn(string.format("GetImagesInfo res = %s", json.pretty_encode(res)))
    -- moon.warn("PBDsGetAllYesAveragePriceReqCmd step 3")
    local ret = {
        code = ErrorCode.None,
        error = "",
        dsid = context.dsid,
        yes_average_price = id_price_list,
        skin_yes_average_price = skin_id_price_list,
    }
    return context.S2D(context.net_id, CmdCode.PBDsGetAllYesAveragePriceRspCmd, ret, req.msg_context.stub_id)
end

-- 获取玩家账户buff数据
function DsNode.PBGetDsUserAccountBuffReqCmd(req)
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "param error",
            dsid = req.msg.dsid,
            quest_uid = req.msg.quest_uid,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserAccountBuffRspCmd, ret, req.msg_context.stub_id)
    end

    local buff_datas, err = context.call_user(req.msg.quest_uid, "User.GetAccountBuff")
    if not buff_datas then
        moon.error("PBGetDsUserAccountBuffReqCmd failed:", err)
        local ret = {
            code = (type(err) == "number" and err) or ErrorCode.UserOffline,
            error = tostring(err),
            dsid = req.msg.dsid,
            quest_uid = req.msg.quest_uid,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserAccountBuffRspCmd, ret, req.msg_context.stub_id)
    end

    local ret = {
        code = ErrorCode.None,
        error = "",
        dsid = req.msg.dsid,
        quest_uid = req.msg.quest_uid,
        buff_datas = buff_datas,
    }
    return context.S2D(context.net_id, CmdCode.PBGetDsUserAccountBuffRspCmd, ret, req.msg_context.stub_id)
end

-- 获取玩家镇山之宝数据
function DsNode.PBGetDsUserAweItemReqCmd(req)
    if not req.msg.dsid or not req.msg.quest_uid then
        local ret = {
            code = ErrorCode.CityVerifyFailed,
            error = "param error",
            dsid = req.msg.dsid,
            quest_uid = req.msg.quest_uid,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserAweItemRspCmd, ret, req.msg_context.stub_id)
    end

    local res, err = context.call_user(req.msg.quest_uid, "AweItem.GetAweItemsInfo")
    if not res then
        moon.error("PBGetDsUserAweItemReqCmd failed:", err)
        local ret = {
            code = (type(err) == "number" and err) or ErrorCode.UserOffline,
            error = tostring(err),
            dsid = req.msg.dsid,
            quest_uid = req.msg.quest_uid,
        }
        return context.S2D(context.net_id, CmdCode.PBGetDsUserAweItemRspCmd, ret, req.msg_context.stub_id)
    end

    local ret = {
        code = ErrorCode.None,
        error = "",
        dsid = req.msg.dsid,
        quest_uid = req.msg.quest_uid,
        awe_items = res,
    }
    return context.S2D(context.net_id, CmdCode.PBGetDsUserAweItemRspCmd, ret, req.msg_context.stub_id)
end

function DsNode.PBDsTestGameSettleReqCmd(req)
    local allow_test = (serverconf.ENABLE_TEST_CMD == true)
        or (serverconf.TEST_MODE == true and serverconf.ENABLE_TEST_CMD ~= false)
    if not allow_test then
        moon.warn(string.format("[DsNode] blocked PBDsTestGameSettleReqCmd dsid=%s roomid=%s uid=%s",
            tostring(context.dsid), tostring(req.msg and req.msg.roomid), tostring(req.msg and req.msg.uid)))
        return context.S2D(context.net_id, CmdCode.PBDsTestGameSettleRspCmd, {
            code = ErrorCode.OperationNotPermit,
            error = "test cmd disabled",
            roomid = (req.msg and req.msg.roomid) or 0,
            uid = (req.msg and req.msg.uid) or 0,
            settle_str = "",
        }, req.msg_context.stub_id)
    end
    local roomid = req.msg.roomid or 0
    local uid = req.msg.uid or 0
    local player_settle = req.msg.player_settle
    local settle_str = json.pretty_encode(player_settle)
    moon.warn(string.format("PBDsTestGameSettleReqCmd beg roomid=%d, uid=%d, settle_str=%s", roomid, uid, settle_str))
    Database.BattleListPushRight(context.addr_db_redis, Database.GetBattleSettleKey(), uid, player_settle)
    local settle_info = Database.BattleListPopLeft(context.addr_db_redis, Database.GetBattleSettleKey(), uid)
    moon.warn(string.format("PBDsTestGameSettleReqCmd end roomid=%d, uid=%d, settle_info=%s", roomid, uid,
        json.pretty_encode(settle_info)))
    local ret = {
        code = ErrorCode.None,
        error = "",
        roomid = roomid,
        uid = uid,
        player_settle = settle_info,
        settle_str = "",
    }
    return context.S2D(context.net_id, CmdCode.PBDsTestGameSettleRspCmd, ret, req.msg_context.stub_id)
end

-- DS获取玩家11条宗门永久技能快照
function DsNode.PBGetDsUserGuildSkillReqCmd(req)
    local dsid = (req.msg and req.msg.dsid) or 0
    local quest_uid = (req.msg and req.msg.quest_uid) or 0
    if quest_uid == 0 then
        return context.S2D(context.net_id, CmdCode.PBGetDsUserGuildSkillRspCmd, {
            code = ErrorCode.CityVerifyFailed,
            error = "param error",
            dsid = dsid,
            quest_uid = quest_uid,
        }, req.msg_context.stub_id)
    end
    if PvpveLogic.IsPvpveDsId(context.dsid) then
        -- PVPVE 不带入宗门技能加成
        return context.S2D(context.net_id, CmdCode.PBGetDsUserGuildSkillRspCmd, {
            code = ErrorCode.None,
            error = "",
            dsid = dsid,
            quest_uid = quest_uid,
            skill_data = { skill_levels = {} },
        }, req.msg_context.stub_id)
    end
    local skill_data, err = context.call_user(quest_uid, "GuildProxy.GetGuildSkillData")
    if not skill_data then
        return context.S2D(context.net_id, CmdCode.PBGetDsUserGuildSkillRspCmd, {
            code = ErrorCode.None,
            error = tostring(err or ""),
            dsid = dsid,
            quest_uid = quest_uid,
            skill_data = { skill_levels = {} },
        }, req.msg_context.stub_id)
    end
    return context.S2D(context.net_id, CmdCode.PBGetDsUserGuildSkillRspCmd, {
        code = ErrorCode.None,
        error = "",
        dsid = dsid,
        quest_uid = quest_uid,
        skill_data = skill_data,
    }, req.msg_context.stub_id)
end

-- DS获取宗门讨伐当周双词条与镇妖台/灵脉祭坛建筑加成
function DsNode.PBGetDsGuildBossBuffReqCmd(req)
    local dsid = (req.msg and req.msg.dsid) or 0
    local guild_id = (req.msg and req.msg.guild_id) or 0
    if guild_id == 0 then
        return context.S2D(context.net_id, CmdCode.PBGetDsGuildBossBuffRspCmd, {
            code = ErrorCode.GuildNotExist,
            error = "guild_id=0",
            dsid = dsid,
            guild_id = guild_id,
        }, req.msg_context.stub_id)
    end
    local node_res, node_err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if not node_res or node_res.code ~= ErrorCode.None or not node_res.addr_guild or node_res.addr_guild == 0 then
        return context.S2D(context.net_id, CmdCode.PBGetDsGuildBossBuffRspCmd, {
            code = (node_res and node_res.code) or ErrorCode.GuildNotExist,
            error = tostring(node_err or ""),
            dsid = dsid,
            guild_id = guild_id,
        }, req.msg_context.stub_id)
    end
    local buff_res, buff_err = clusterd.call(node_res.guild_node, node_res.addr_guild, "Guild.GetBossBuffInfo")
    if not buff_res or buff_res.code ~= ErrorCode.None then
        return context.S2D(context.net_id, CmdCode.PBGetDsGuildBossBuffRspCmd, {
            code = (buff_res and buff_res.code) or ErrorCode.ServerInternalError,
            error = tostring(buff_err or ""),
            dsid = dsid,
            guild_id = guild_id,
        }, req.msg_context.stub_id)
    end
    return context.S2D(context.net_id, CmdCode.PBGetDsGuildBossBuffRspCmd, {
        code = ErrorCode.None,
        error = "",
        dsid = dsid,
        guild_id = guild_id,
        week_id = buff_res.week_id or 0,
        elem_affix_id = buff_res.elem_affix_id or 101,
        combo_affix_id = buff_res.combo_affix_id or 201,
        demon_tower_lv = buff_res.demon_tower_lv or 1,
        spirit_altar_lv = buff_res.spirit_altar_lv or 1,
        break_bonus_bp = buff_res.break_bonus_bp or 100,
        revive_speedup_ms = buff_res.revive_speedup_ms or 200,
    }, req.msg_context.stub_id)
end

return DsNode

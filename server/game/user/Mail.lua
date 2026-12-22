local moon = require "moon"
local common = require "common"
local clusterd = require("cluster")
local json = require("json")
local GameCfg = common.GameCfg
local ErrorCode = common.ErrorCode
local CmdCode = common.CmdCode
local Database = common.Database
local ProtoEnum = require("tools.ProtoEnum")
local MailDef = require("common.def.MailDef")
local ItemDef = require("common.def.ItemDef")
local BagDef = require("common.def.BagDef")
local ItemDefine = require("common.logic.ItemDefine")

---@type user_context
local context = ...
local scripts = context.scripts

local MAX_MAIL_COUNT = 200
local HARD_MAX_MAIL_COUNT = 300
local MAIL_EXPIRE_TIME = 30 * 24 * 60 * 60
local AFTER_READ_MAIL_EXPIRE_TIME = 7 * 24 * 60 * 60
local AFTER_GET_MAIL_EXPIRE_TIME = 24 * 60 * 60
local SOFT_CLEANUP_MAIL_COUNT = 150
local SOFT_CLEANUP_MIN_AGE = 24 * 60 * 60

---@class Mail
local Mail = {}

function Mail.Init()
    --加载邮件数据
    local mails_data = Mail.LoadMails()
    if mails_data then
        scripts.UserModel.SetMails(mails_data)
    end

    local mails = scripts.UserModel.GetMails()
    if not mails then
        mails = MailDef.newUserMailBox()
        mails.last_system_mail_id = Mail.GetLastSystemMailId()
        scripts.UserModel.SetMails(mails)
    end
end

function Mail.Start(is_new)
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return
    end
    
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    -- 获取离线期间的系统邮件
    Mail.CheckSystemMail(is_new)

    Mail.SaveMailsNow()
end

function Mail.CheckExpireMail()
    local expired_ids = {}
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return expired_ids
    end

    local del_num = 0
    local now_ts = moon.time()
    for mail_id, mail_info in pairs(mails.mails_info) do
        if mail_info.simple_data.end_ts and mail_info.simple_data.end_ts <= now_ts then
            mails.mails_info[mail_id] = nil
            table.insert(expired_ids, mail_id)
            del_num = del_num + 1
        end
    end
    if del_num > 0 then
        -- Mail.SaveMailsNow()
        scripts.UserModel.AddDirtyModule("Mail")
    end
    return expired_ids
end

function Mail.CheckSystemMail(is_new)
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return
    end

    local now_ts = moon.time()
    local req_data = {
        uid = context.uid,
        last_system_mail_id = mails.last_system_mail_id,
        now_ts = now_ts,
        is_new = is_new,
    }
    local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.GetSystemMailIds", req_data)
    if err then
        moon.error("Mail.CheckSystemMail Mailmgr.GetSystemMailIds err:%s", err)
    else
        if res then
            -- 先删除失效的系统邮件
            if res.del_mailids then
                for mail_id, _ in pairs(res.del_mailids) do
                    if mails.mails_info[mail_id] then
                        local mail_info = mails.mails_info[mail_id]
                        if mail_info.simple_data.is_have_items == 0
                            or mail_info.simple_data.is_get == 0 then
                            mails.mails_info[mail_id] = nil
                        end
                    end
                end
            end
            
            -- 添加离线期间的系统邮件,新玩家包括cover_new_mailids
            if res.add_mailids then
                local query_mail_ids = {}
                for mail_id, _ in pairs(res.add_mailids) do
                    -- 查询为接收的邮件详情
                    if not mails.mails_info[mail_id] then
                        table.insert(query_mail_ids, mail_id)
                    end
                end
                if table.size(query_mail_ids) > 0 then
                    table.sort(query_mail_ids)
                    local new_mails_info = Database.RedisGetSystemMailsInfo(context.addr_db_redis, query_mail_ids)
                    for _, mail_id in ipairs(query_mail_ids) do
                        local new_mail_info = new_mails_info[mail_id]
                        if type(new_mail_info) == "table" and new_mail_info.simple_data then
                            local ret = Mail.AddMail(mails, new_mail_info)
                            if ret and mail_id > mails.last_system_mail_id then
                                -- 更新最后系统邮件ID
                                mails.last_system_mail_id = mail_id
                            end
                        end
                    end
                end
            end
        end
    end
end

-- 邮箱满容淘汰优先级（数值越小越先淘汰）：
-- 1: 已读且无未领附件
-- 2: 未读且无未领附件
-- 3: 已读且有未领附件（非系统邮件）
-- 4: 未读且有未领附件（非系统邮件）
-- 5: 已读且有未领附件（系统/补偿邮件）
-- 6: 未读且有未领附件（系统/补偿邮件）
local function get_mail_evict_priority(mail_info)
    local sd = mail_info and mail_info.simple_data
    if not sd then
        return 1, false
    end
    local has_unclaimed = (sd.is_have_items == 1 and sd.is_get == 0)
    local is_read = (sd.is_read == 1)
    local is_system = (sd.mail_type == MailDef.MailType.System)

    if not has_unclaimed then
        return is_read and 1 or 2, false
    elseif not is_system then
        return is_read and 3 or 4, true
    else
        return is_read and 5 or 6, true
    end
end

local function collect_unique_ids(dst, seen, list)
    if not list then
        return
    end
    for _, id in ipairs(list) do
        if id and not seen[id] then
            seen[id] = true
            table.insert(dst, id)
        end
    end
end

-- 邮箱列表展示层级（数值越小越靠前）：
-- 1: 系统邮件 · 有未领附件（官方补偿/福利置顶）
-- 2: 系统邮件 · 未读无附件（官方重要公告置顶）
-- 3: 普通邮件 · 有未领附件（交易/制作补发/任务奖励等）
-- 4: 普通邮件 · 未读无附件
-- 5: 系统邮件 · 已读且无未领附件（方便回查系统公告）
-- 6: 普通邮件 · 已读且无未领附件
local function get_mail_display_rank(sd)
    if not sd then
        return 6
    end
    local is_system = (sd.mail_type == MailDef.MailType.System)
    local has_unclaimed = (sd.is_have_items == 1 and sd.is_get == 0)
    local is_unread = (sd.is_read == 0)

    if has_unclaimed then
        return is_system and 1 or 3
    elseif is_unread then
        return is_system and 2 or 4
    else
        return is_system and 5 or 6
    end
end

-- 判断邮箱是否有安全空位可接收新的主动溢出发信（不淘汰任何未领附件邮件）
function Mail.HasSafeSlot()
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails or not mails.mails_info then
        return false
    end
    if table.size(mails.mails_info) < MAX_MAIL_COUNT then
        return true
    end
    for _, _mail_info in pairs(mails.mails_info) do
        local _, has_unclaimed = get_mail_evict_priority(_mail_info)
        if not has_unclaimed then
            return true
        end
    end
    return false
end

function Mail.AddMail(mails, mail_info, allow_overflow)
    if allow_overflow == nil then
        allow_overflow = true
    end
    if mails.mails_info[mail_info.simple_data.mail_id] then
        moon.error("Mail.AddMail uid, mail_id already exist", context.uid, mail_info.simple_data.mail_id)
        return false
    end

    local del_mail_ids = {}
    local cur_count = table.size(mails.mails_info)

    -- 软阈值瘦身：达到 150 封时，顺手自动清理超过 24 小时的已读且无未领附件邮件
    if cur_count >= SOFT_CLEANUP_MAIL_COUNT then
        local now_ts = moon.time()
        local soft_candidates = {}
        for _mail_id, _mail_info in pairs(mails.mails_info) do
            local priority = get_mail_evict_priority(_mail_info)
            local beg_ts = (_mail_info.simple_data and _mail_info.simple_data.beg_ts) or 0
            if priority == 1 and (now_ts - beg_ts) >= SOFT_CLEANUP_MIN_AGE then
                table.insert(soft_candidates, {
                    mail_id = _mail_id,
                    beg_ts = beg_ts,
                })
            end
        end
        if #soft_candidates > 0 then
            table.sort(soft_candidates, function(a, b)
                if a.beg_ts ~= b.beg_ts then
                    return a.beg_ts < b.beg_ts
                end
                return a.mail_id < b.mail_id
            end)
            for _, cand in ipairs(soft_candidates) do
                if cur_count < SOFT_CLEANUP_MAIL_COUNT then
                    break
                end
                mails.mails_info[cand.mail_id] = nil
                table.insert(del_mail_ids, cand.mail_id)
                cur_count = cur_count - 1
            end
        end
    end

    if cur_count >= MAX_MAIL_COUNT then
        -- 单遍 O(N) 线性扫描（零临时表分配），同时记录：
        -- empty_victim_*: 最佳空邮件淘汰目标（仅 has_unclaimed == false）
        -- any_victim_*: 全量 6 级优先级最佳淘汰目标（仅突破 HARD_MAX_MAIL_COUNT 时兜底使用）
        local empty_victim_id, empty_victim_priority, empty_victim_beg_ts = nil, nil, nil
        local any_victim_id, any_victim_priority, any_victim_beg_ts, any_victim_unclaimed = nil, nil, nil, false
        for _mail_id, _mail_info in pairs(mails.mails_info) do
            local priority, has_unclaimed = get_mail_evict_priority(_mail_info)
            local beg_ts = (_mail_info.simple_data and _mail_info.simple_data.beg_ts) or 0
            if not has_unclaimed then
                if empty_victim_id == nil
                    or priority < empty_victim_priority
                    or (priority == empty_victim_priority and (
                        beg_ts < empty_victim_beg_ts
                        or (beg_ts == empty_victim_beg_ts and _mail_id < empty_victim_id)
                    )) then
                    empty_victim_id = _mail_id
                    empty_victim_priority = priority
                    empty_victim_beg_ts = beg_ts
                end
            end
            if any_victim_id == nil
                or priority < any_victim_priority
                or (priority == any_victim_priority and (
                    beg_ts < any_victim_beg_ts
                    or (beg_ts == any_victim_beg_ts and _mail_id < any_victim_id)
                )) then
                any_victim_id = _mail_id
                any_victim_priority = priority
                any_victim_beg_ts = beg_ts
                any_victim_unclaimed = has_unclaimed
            end
        end

        if empty_victim_id then
            -- 优先淘汰无未领附件的空邮件，零资产损失
            mails.mails_info[empty_victim_id] = nil
            table.insert(del_mail_ids, empty_victim_id)
        elseif not allow_overflow then
            -- 主动操作类溢出发信：全为未领附件时直接拒绝，绝不挤丢旧邮件
            moon.warn(string.format(
                "Mail.AddMail reject active mail when all slots have unclaimed attachments: uid=%d cur_count=%d new_mail_id=%s",
                context.uid, cur_count, tostring(mail_info.simple_data.mail_id)))
            return false, del_mail_ids
        elseif cur_count < HARD_MAX_MAIL_COUNT then
            -- 被动/系统/退款发信：允许临时进入 [200, 300) 紧急缓冲区间，保护未领附件不被静默删除
            moon.warn(string.format(
                "Mail.AddMail overflow buffer used: uid=%d cur_count=%d hard_max=%d new_mail_id=%s",
                context.uid, cur_count, HARD_MAX_MAIL_COUNT, tostring(mail_info.simple_data.mail_id)))
        elseif any_victim_id then
            if any_victim_unclaimed then
                moon.warn(string.format(
                    "Mail.AddMail hard cap evict unclaimed mail: uid=%d cur_count=%d del_mail_id=%s priority=%d new_mail_id=%s",
                    context.uid, cur_count, tostring(any_victim_id), any_victim_priority,
                    tostring(mail_info.simple_data.mail_id)))
            end
            mails.mails_info[any_victim_id] = nil
            table.insert(del_mail_ids, any_victim_id)
        end
    end

    mails.mails_info[mail_info.simple_data.mail_id] = mail_info

    return true, del_mail_ids
end

function Mail.SaveMailsNow()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return false
    end

    local success = Database.savemails(context.addr_db_user, context.uid, mails)
    scripts.UserModel.RemoveDirtyModule("Mail")
    return success
end

function Mail.TimingSave()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return false
    end

    local success = Database.savemails(context.addr_db_user, context.uid, mails)
    return success
end

function Mail.LoadMails()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local mails_data, db_err = Database.loadmails(context.addr_db_user, context.uid)
    if db_err then
        context.db_init_failed = db_err -- 查询失败: 置登录失败标记, User.Load 检查点中止登录
    end
    return mails_data
end

function Mail.GetLastSystemMailId()
    --local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
    local last_system_mail_id = Database.get_last_system_mail_id(context.addr_db_user)
    return last_system_mail_id
end

-- 计算附件资源
-- param attachment_cfg {[1] = 1, [2] = 1}
-- return attachment_items {[PBItemSimple.config_id] = PBItemSimple}
-- return attachment_coins {[PBCoin.coin_id] = PBCoin}
function Mail.GetAttachmentFromCfg(attachment_cfg, attachment_items, attachment_coins)
    local items, coins = {}, {}
    ItemDefine.GetItemsFromCfg(attachment_cfg, 1, false, items, coins)
    for item_id, item in pairs(items) do
        local item_cfg = nil
        if GameCfg.Item[item_id] then
            item_cfg = GameCfg.Item[item_id]
        elseif GameCfg.UniqueItem[item_id] then
            item_cfg = GameCfg.UniqueItem[item_id]
        end
        if not item_cfg then
            return ErrorCode.ConfigError
        end

        if not attachment_items[item_id] then
            local item_simple = ItemDef.newItemSimple()
            item_simple.config_id = item_id
            attachment_items[item_id] = item_simple
        end
        attachment_items[item_id].item_count = attachment_items[item_id].item_count + item.count
    end
    for coin_id, coin in pairs(coins) do
        if not attachment_coins[coin_id] then
            local new_coin = ItemDef.newCoin()
            new_coin.coin_id = coin_id
            attachment_coins[coin_id] = new_coin
        end
        attachment_coins[coin_id].coin_count = attachment_coins[coin_id].coin_count + coin.coin_count
    end

    return ErrorCode.None
end

function Mail.RecvSystemMail(new_mail_info)
    -- 检查并删除过期邮件
    local expired_ids = Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return false
    end

    local ret, del_mail_ids = Mail.AddMail(mails, new_mail_info)
    if ret then
        -- local retxx = LuaPanda and LuaPanda.BP and LuaPanda.BP()
        if new_mail_info.simple_data.mail_id > mails.last_system_mail_id then
            -- 更新最后系统邮件ID
            mails.last_system_mail_id = new_mail_info.simple_data.mail_id
        end
        
        -- 恢复为脏模块 10s 错峰落盘，避免全服群发系统邮件时引发 db_user 瞬时写库风暴；
        -- 若窗口内异常宕机，last_system_mail_id 未推进，重登会由 CheckSystemMail 自动补拉。
        scripts.UserModel.AddDirtyModule("Mail")

        local sycn_msg = {
            add_mail_ids = {},
            del_mail_ids = {},
            update_mail_ids = {},
        }
        table.insert(sycn_msg.add_mail_ids, new_mail_info.simple_data.mail_id)
        local seen_del = {}
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, expired_ids)
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, del_mail_ids)
        context.S2C(context.net_id, CmdCode["PBMailSyncCmd"], sycn_msg, 0)
    end
end

function Mail.InvalidSystemMail(mail_id)
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return false
    end

    local mail_info = mails.mails_info[mail_id]
    if mail_info and mail_info.simple_data.mail_type == MailDef.MailType.System
        and (mail_info.simple_data.is_have_items == 0 or mail_info.simple_data.is_get == 0) then
        mails.mails_info[mail_id] = nil

        -- Mail.SaveMailsNow()
        scripts.UserModel.AddDirtyModule("Mail")

        local sycn_msg = {
            add_mail_ids = {},
            del_mail_ids = {},
            update_mail_ids = {},
        }
        table.insert(sycn_msg.del_mail_ids, mail_id)
        context.S2C(context.net_id, CmdCode["PBMailSyncCmd"], sycn_msg, 0)
    end
end

function Mail.RecvTriggerMail(config_id)
    -- 检查并删除过期邮件
    local expired_ids = Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return false
    end

    local mail_common_config = GameCfg.TriggerEmailTemplateConfig[config_id]
    if not mail_common_config or mail_common_config.is_active == 0 then
        return false
    end

    local new_mail_info = MailDef.newMailData()
    new_mail_info.simple_data.mail_id = mails.last_trigger_mail_id + 1
    new_mail_info.simple_data.mail_config_id = config_id
    new_mail_info.simple_data.mail_type = MailDef.MailType.TriggerConfig
    new_mail_info.simple_data.beg_ts = moon.time()
    new_mail_info.simple_data.end_ts = new_mail_info.simple_data.beg_ts + mail_common_config.validity_period
    new_mail_info.simple_data.mail_title_id = mail_common_config.title
    new_mail_info.simple_data.is_read = 0
    if table.size(mail_common_config.attachment) > 0 then
        new_mail_info.simple_data.is_have_items = 1
    end
    new_mail_info.simple_data.is_get = 0
    new_mail_info.mail_icon_id = mail_common_config.icon
    new_mail_info.mail_content_id = mail_common_config.content
    new_mail_info.sign = tostring(mail_common_config.signature)

    local ret, del_mail_ids = Mail.AddMail(mails, new_mail_info)
    if ret then
        mails.last_trigger_mail_id = mails.last_trigger_mail_id + 1
        Mail.SaveMailsNow()

        local sycn_msg = {
            add_mail_ids = {},
            del_mail_ids = {},
            update_mail_ids = {},
        }
        table.insert(sycn_msg.add_mail_ids, new_mail_info.simple_data.mail_id)
        local seen_del = {}
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, expired_ids)
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, del_mail_ids)
        context.S2C(context.net_id, CmdCode["PBMailSyncCmd"], sycn_msg, 0)
    end

    return ret
end

function Mail.RecvImmediateMail(config_id, items_simple, item_datas, coins, content_params, allow_overflow)
    local overflow = (allow_overflow ~= false)
    -- 检查并删除过期邮件
    local expired_ids = Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        moon.error("Mail.RecvImmediateMail GetMails failed")
        return false
    end

    local mail_common_config = GameCfg.ImmediatelyEmailTemplateConfig[config_id]
    if not mail_common_config or mail_common_config.is_active == 0 then
        moon.error("Mail.RecvImmediateMail config_id not active", config_id)
        return false
    end

    local new_mail_info = MailDef.newMailData()
    new_mail_info.simple_data.mail_id = mails.last_immediate_mail_id + 1
    new_mail_info.simple_data.mail_config_id = config_id
    new_mail_info.simple_data.mail_type = MailDef.MailType.ImmediateConfig
    new_mail_info.simple_data.beg_ts = moon.time()
    new_mail_info.simple_data.end_ts = new_mail_info.simple_data.beg_ts + mail_common_config.validity_period
    new_mail_info.simple_data.mail_title_id = mail_common_config.title
    new_mail_info.simple_data.is_read = 0
    if table.size(items_simple) + table.size(item_datas) + table.size(coins) > 0 then
        new_mail_info.simple_data.is_have_items = 1
    end
    new_mail_info.simple_data.is_get = 0
    new_mail_info.mail_icon_id = mail_common_config.icon
    new_mail_info.mail_content_id = mail_common_config.content
    if content_params and table.size(content_params) > 0 then
        new_mail_info.content_params = content_params
    end
    new_mail_info.sign = tostring(mail_common_config.signature)

    new_mail_info.items_simple = items_simple
    new_mail_info.item_datas = item_datas
    new_mail_info.coins = coins

    local ret, del_mail_ids = Mail.AddMail(mails, new_mail_info, overflow)
    if ret then
        mails.last_immediate_mail_id = mails.last_immediate_mail_id + 1
        Mail.SaveMailsNow()

        local sycn_msg = {
            add_mail_ids = {},
            del_mail_ids = {},
            update_mail_ids = {},
        }
        table.insert(sycn_msg.add_mail_ids, new_mail_info.simple_data.mail_id)
        local seen_del = {}
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, expired_ids)
        collect_unique_ids(sycn_msg.del_mail_ids, seen_del, del_mail_ids)
        context.S2C(context.net_id, CmdCode["PBMailSyncCmd"], sycn_msg, 0)
        moon.debug("Mail.RecvImmediateMail AddMail success", new_mail_info.simple_data.mail_id)
        return true
    end

    moon.error("Mail.RecvImmediateMail AddMail failed", new_mail_info.simple_data.mail_id)
    return false
end

function Mail.MergeAttachment(mail_info, attach_items, attach_item_datas, attach_coins)
    for config_id, item_simple in pairs(mail_info.items_simple) do
        if not attach_items[config_id] then
            attach_items[config_id] = {
                id = config_id,
                count = 0,
                pos = 0,
            }
        end
        attach_items[config_id].count = attach_items[config_id].count + item_simple.item_count
    end
    for _, item_data in pairs(mail_info.item_datas) do
        table.insert(attach_item_datas, item_data)
    end
    for coin_id, coin in pairs(mail_info.coins) do
        if not attach_coins[coin_id] then
            -- 必须拷贝对象: 直接引用邮件自身的coin, 下方else分支的原地累加会把
            -- 后续邮件的金额写进首封邮件的coins(领取后邮件仍留邮箱并落库,
            -- 表现为该邮件coins虚大于content_params, 如批量领取售出邮件)
            attach_coins[coin_id] = {
                coin_id = coin.coin_id,
                coin_count = coin.coin_count,
            }
        else
            attach_coins[coin_id].coin_count = attach_coins[coin_id].coin_count + coin.coin_count
        end
    end
end

function Mail.PBGetAllMailReqCmd(req)
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails then
        return context.S2C(context.net_id, CmdCode["PBGetAllMailRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        mail_simple_list = {}
    }
    if mails.mails_info then
        for _mail_id, _mail_info in pairs(mails.mails_info) do
            table.insert(rsp.mail_simple_list, _mail_info.simple_data)
        end
        -- 展示优先级置顶：系统待领 > 系统未读 > 普通待领 > 普通未读 > 系统已读空邮件 > 普通已读空邮件；同级按发送时间倒序（新邮件在上）、mail_id 倒序
        table.sort(rsp.mail_simple_list, function(a, b)
            local ra = get_mail_display_rank(a)
            local rb = get_mail_display_rank(b)
            if ra ~= rb then
                return ra < rb
            end
            local ta = (a and a.beg_ts) or 0
            local tb = (b and b.beg_ts) or 0
            if ta ~= tb then
                return ta > tb
            end
            return ((a and a.mail_id) or 0) > ((b and b.mail_id) or 0)
        end)
    end

    return context.S2C(context.net_id, CmdCode["PBGetAllMailRspCmd"], rsp, req.msg_context.stub_id)
end

function Mail.PBGetMailDetailReqCmd(req)
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails or not mails.mails_info then
        return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end
    
    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        mail_ids = req.msg.mail_ids,
        mail_list = {}
    }
    for _, mail_id in pairs(req.msg.mail_ids) do
        local mail_info = mails.mails_info[mail_id]
        if not mail_info then
            rsp.code = ErrorCode.MailNotExist
            rsp.error = "邮件不存在"
            return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
        end

        if mail_info.simple_data.mail_type == MailDef.MailType.System then
            table.insert(rsp.mail_list, mails.mails_info[mail_id])
        elseif mail_info.simple_data.mail_type == MailDef.MailType.TriggerConfig then
            local mail_common_config = GameCfg.TriggerEmailTemplateConfig[mail_info.simple_data.mail_config_id]
            if not mail_common_config then
                rsp.code = ErrorCode.MailConfigError
                rsp.error = "邮件配置错误"
                return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
            end

            local common_mail = table.copy(mail_info, true)
            if common_mail then
                common_mail.simple_data.mail_title_id = mail_common_config.title
                common_mail.simple_data.mail_title = ""
                common_mail.mail_content_id = mail_common_config.content
                common_mail.mail_content = ""
                if mail_common_config.attachment
                    and table.size(mail_common_config.attachment) > 0 then
                    local ret_code = Mail.GetAttachmentFromCfg(mail_common_config.attachment, common_mail.items_simple,
                        common_mail.coins)
                    if ret_code ~= ErrorCode.None then
                        rsp.code = ret_code
                        rsp.error = "获取附件失败"
                        return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
                    end
                end
                table.insert(rsp.mail_list, common_mail)
            end
        elseif mail_info.simple_data.mail_type == MailDef.MailType.ImmediateConfig then
            local mail_common_config = GameCfg.ImmediatelyEmailTemplateConfig[mail_info.simple_data.mail_config_id]
            if not mail_common_config then
                rsp.code = ErrorCode.MailConfigError
                rsp.error = "邮件配置错误"
                return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
            end

            local common_mail = table.copy(mail_info, true)
            if common_mail then
                common_mail.simple_data.mail_title_id = mail_common_config.title
                common_mail.simple_data.mail_title = ""
                common_mail.mail_content_id = mail_common_config.content
                common_mail.mail_content = ""
                table.insert(rsp.mail_list, common_mail)
            end
        else
            rsp.code = ErrorCode.MailTypeError
            rsp.error = "邮件类型错误"
            return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
        end
    end

    return context.S2C(context.net_id, CmdCode["PBGetMailDetailRspCmd"], rsp, req.msg_context.stub_id)
end

function Mail.PBReadMailReqCmd(req)
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails or not mails.mails_info then
        return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        mail_id = req.msg.mail_id,
        mail_data = {}
    }
    local mail_info = mails.mails_info[req.msg.mail_id]
    if not mail_info then
        rsp.code = ErrorCode.MailNotExist
        rsp.error = "邮件不存在"
        return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
    end

    if mail_info.simple_data.mail_type == MailDef.MailType.System then
        rsp.mail_data = mail_info
    elseif mail_info.simple_data.mail_type == MailDef.MailType.TriggerConfig then
        local mail_common_config = GameCfg.TriggerEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if not mail_common_config then
            rsp.code = ErrorCode.MailConfigError
            rsp.error = "邮件配置错误"
            return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
        end

        local common_mail = table.copy(mail_info, true)
        if common_mail then
            common_mail.simple_data.mail_title_id = mail_common_config.title
            common_mail.simple_data.mail_title = ""
            common_mail.mail_content_id = mail_common_config.content
            common_mail.mail_content = ""
            if mail_common_config.attachment
                and table.size(mail_common_config.attachment) > 0 then
                local ret_code = Mail.GetAttachmentFromCfg(mail_common_config.attachment, common_mail.items_simple,
                    common_mail.coins)
                if ret_code ~= ErrorCode.None then
                    rsp.code = ret_code
                    rsp.error = "获取附件失败"
                    return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
                end
            end
            rsp.mail_data = common_mail
        end
    elseif mail_info.simple_data.mail_type == MailDef.MailType.ImmediateConfig then
        local mail_common_config = GameCfg.ImmediatelyEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if not mail_common_config then
            rsp.code = ErrorCode.MailConfigError
            rsp.error = "邮件配置错误"
            return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
        end

        local common_mail = table.copy(mail_info, true)
        if common_mail then
            common_mail.simple_data.mail_title_id = mail_common_config.title
            common_mail.simple_data.mail_title = ""
            common_mail.mail_content_id = mail_common_config.content
            common_mail.mail_content = ""
            rsp.mail_data = common_mail
        end
    else
        rsp.code = ErrorCode.MailTypeError
        rsp.error = "邮件类型错误"
        return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
    end

    -- 数据存储更新
    mail_info.simple_data.is_read = 1
    local now_ts = moon.time()
    if mail_info.simple_data.mail_type == MailDef.MailType.System then
        if now_ts + AFTER_READ_MAIL_EXPIRE_TIME < mail_info.simple_data.end_ts then
            mail_info.simple_data.end_ts = now_ts + AFTER_READ_MAIL_EXPIRE_TIME
        end
    elseif mail_info.simple_data.mail_type == MailDef.MailType.TriggerConfig then
        local mail_common_config = GameCfg.TriggerEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if mail_common_config
            and now_ts + mail_common_config.read_validity_period < mail_info.simple_data.end_ts then
            mail_info.simple_data.end_ts = now_ts + mail_common_config.read_validity_period
        end
    elseif mail_info.simple_data.mail_type == MailDef.MailType.ImmediateConfig then
        local mail_time_config = GameCfg.ImmediatelyEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if mail_time_config
            and now_ts + mail_time_config.read_validity_period < mail_info.simple_data.end_ts then
            mail_info.simple_data.end_ts = now_ts + mail_time_config.read_validity_period
        end
    end
    -- Mail.SaveMailsNow()
    scripts.UserModel.AddDirtyModule("Mail")

    return context.S2C(context.net_id, CmdCode["PBReadMailRspCmd"], rsp, req.msg_context.stub_id)
end

local function merge_bag_change_log(dst_log, src_log)
    if not src_log then
        return
    end
    for bagType, logs in pairs(src_log) do
        if not dst_log[bagType] then
            dst_log[bagType] = {}
        end
        local dst_bucket = dst_log[bagType]
        for key, old_data in pairs(logs) do
            -- 仅保留整批操作前该槽位/货币的首次快照，确保末尾单次 SaveAndLog 与 Bag.dataMap 一致
            if dst_bucket[key] == nil then
                dst_bucket[key] = old_data
            end
        end
    end
end

local function collect_single_mail_attachments(mail_info)
    if not mail_info then
        return ErrorCode.MailNotExist, "邮件不存在"
    end
    if mail_info.simple_data.is_have_items == 0 or mail_info.simple_data.is_get == 1 then
        return ErrorCode.MailHasGet, "邮件已领取"
    end

    local attach_items, attach_item_datas, attach_coins = {}, {}, {}
    local mail_type = mail_info.simple_data.mail_type
    if mail_type == MailDef.MailType.System then
        Mail.MergeAttachment(mail_info, attach_items, attach_item_datas, attach_coins)
    elseif mail_type == MailDef.MailType.TriggerConfig then
        local mail_common_config = GameCfg.TriggerEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if not mail_common_config then
            return ErrorCode.MailConfigError, "邮件配置错误"
        end
        if mail_common_config.attachment and table.size(mail_common_config.attachment) > 0 then
            -- 深拷贝计算附件: GetAttachmentFromCfg是累加语义, 直接传mail_info.items_simple会把
            -- 配置附件固化写进邮件本体并随SaveMailsNow落库, 重复领取时每领一次膨胀一份
            local calc_mail = table.copy(mail_info, true)
            if not calc_mail then
                return ErrorCode.ServerInternalError, "数据加载出错"
            end
            local ret_code = Mail.GetAttachmentFromCfg(mail_common_config.attachment, calc_mail.items_simple,
                calc_mail.coins)
            if ret_code ~= ErrorCode.None then
                return ret_code, "获取附件失败"
            end
            Mail.MergeAttachment(calc_mail, attach_items, attach_item_datas, attach_coins)
        end
    elseif mail_type == MailDef.MailType.ImmediateConfig then
        local mail_common_config = GameCfg.ImmediatelyEmailTemplateConfig[mail_info.simple_data.mail_config_id]
        if not mail_common_config then
            return ErrorCode.MailConfigError, "邮件配置错误"
        end
        Mail.MergeAttachment(mail_info, attach_items, attach_item_datas, attach_coins)
    else
        return ErrorCode.MailTypeError, "邮件类型错误"
    end

    if table.size(attach_items) + table.size(attach_item_datas) + table.size(attach_coins) <= 0 then
        return ErrorCode.MailNoReward, "邮件没有奖励"
    end

    -- 先剔除宝箱（宝箱不占仓库格子）
    local chest_items = {}
    for config_id, item in pairs(attach_items) do
        local item_type = ItemDefine.GetItemType(config_id)
        if item_type == ItemDefine.EItemSmallType.TreasureChest then
            chest_items[config_id] = item.count
        end
    end
    for chest_id, _ in pairs(chest_items) do
        attach_items[chest_id] = nil
    end

    return ErrorCode.None, "", attach_items, attach_item_datas, attach_coins, chest_items
end

local function get_claim_fail_priority(code)
    if code == ErrorCode.BagFull then
        return 3
    elseif code == ErrorCode.CoinMaxNumOverflow then
        return 2
    else
        return 1
    end
end

function Mail.PBGetRewardReqCmd(req)
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails or not mails.mails_info then
        return context.S2C(context.net_id, CmdCode["PBGetRewardRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        mail_ids = {},
        mail_data = {}
    }

    -- 请求级去重: 过滤出唯一id, 保持客户端传入顺序逐封判断处理
    local seen_mail_ids = {}
    local unique_mail_ids = {}
    if req.msg.mail_ids then
        for _, mail_id in pairs(req.msg.mail_ids) do
            if not seen_mail_ids[mail_id] then
                seen_mail_ids[mail_id] = true
                table.insert(unique_mail_ids, mail_id)
            end
        end
    end
    if #unique_mail_ids == 0 then
        rsp.code = ErrorCode.MailNoReward
        rsp.error = "邮件没有奖励"
        return context.S2C(context.net_id, CmdCode["PBGetRewardRspCmd"], rsp, req.msg_context.stub_id)
    end

    local bag_change_log = {}
    local claimed_ids = {}
    local claimed_chest_items = {}
    local skipped_count = 0
    local best_fail_code = nil
    local best_fail_error = nil
    local best_fail_prio = 0

    local function record_fail(code, err_msg)
        skipped_count = skipped_count + 1
        local prio = get_claim_fail_priority(code)
        if prio > best_fail_prio then
            best_fail_prio = prio
            best_fail_code = code
            best_fail_error = err_msg
        end
    end

    for _, mail_id in ipairs(unique_mail_ids) do
        local mail_info = mails.mails_info[mail_id]
        local code, err_msg, attach_items, attach_item_datas, attach_coins, chest_items =
            collect_single_mail_attachments(mail_info)
        if code ~= ErrorCode.None then
            record_fail(code, err_msg)
        elseif next(chest_items) ~= nil and not scripts.UserModel.GetTreasureData() then
            record_fail(ErrorCode.ServerInternalError, "数据加载出错")
        else
            local item_cnt = table.size(attach_items)
            local item_data_cnt = table.size(attach_item_datas)
            local can_claim = true

            -- 基于实时 baginfo.items 校验单封空间；纯货币/纯宝箱邮件不占仓库格子
            if item_cnt > 0 or item_data_cnt > 0 then
                local check_code = scripts.Bag.CheckEmptyFromItems(BagDef.BagType.Cangku, attach_items, item_data_cnt)
                if check_code ~= ErrorCode.None then
                    record_fail(check_code, check_code == ErrorCode.BagFull and "背包已满" or "获取附件失败")
                    can_claim = false
                end
            end

            local stack_items, unstack_items, deal_coins = {}, {}, {}
            if can_claim then
                if item_cnt > 0 then
                    local ok = ItemDefine.GetItemDataFromIdCount(attach_items, {}, stack_items, unstack_items, deal_coins)
                    if not ok then
                        record_fail(ErrorCode.ConfigError, "获取附件失败")
                        can_claim = false
                    end
                end
            end

            if can_claim then
                for _, item_data in pairs(attach_item_datas) do
                    table.insert(unstack_items, item_data)
                end
                for coin_id, coin in pairs(attach_coins) do
                    if not deal_coins[coin_id] then
                        deal_coins[coin_id] = {
                            coin_id = coin.coin_id,
                            coin_count = coin.coin_count,
                        }
                    else
                        deal_coins[coin_id].coin_count = deal_coins[coin_id].coin_count + coin.coin_count
                    end
                end

                local mail_change_log = {}
                local mail_ok = true
                if next(stack_items) ~= nil or next(unstack_items) ~= nil then
                    local add_code = scripts.Bag.AddItems(BagDef.BagType.Cangku, stack_items, unstack_items, mail_change_log)
                    if add_code ~= ErrorCode.None then
                        scripts.Bag.RollBackWithChange(mail_change_log)
                        record_fail(add_code, add_code == ErrorCode.BagFull and "背包已满" or "添加物品失败")
                        mail_ok = false
                    end
                end
                if mail_ok and next(deal_coins) ~= nil then
                    local coin_code = scripts.Bag.DealCoins(deal_coins, mail_change_log, true)
                    if coin_code ~= ErrorCode.None then
                        scripts.Bag.RollBackWithChange(mail_change_log)
                        record_fail(coin_code, "添加金币失败")
                        mail_ok = false
                    end
                end

                if mail_ok then
                    merge_bag_change_log(bag_change_log, mail_change_log)
                    for chest_id, chest_count in pairs(chest_items) do
                        claimed_chest_items[chest_id] = (claimed_chest_items[chest_id] or 0) + chest_count
                    end
                    table.insert(claimed_ids, mail_id)
                end
            end
        end
    end

    if #claimed_ids == 0 then
        rsp.code = best_fail_code or ErrorCode.MailNoReward
        rsp.error = best_fail_error or "邮件没有奖励"
        rsp.mail_ids = {}
        return context.S2C(context.net_id, CmdCode["PBGetRewardRspCmd"], rsp, req.msg_context.stub_id)
    end

    -- 同步阶段一次性完成已领状态标记、宝箱发奖、背包更新落盘（含 dataMap 同步）与邮件落盘
    local now_ts = moon.time()
    for _, mail_id in ipairs(claimed_ids) do
        local mail_info = mails.mails_info[mail_id]
        if mail_info then
            mail_info.simple_data.is_read = 1
            mail_info.simple_data.is_get = 1
            -- 已领取附件的邮件留存期缩短为 24 小时，减少空邮件堆积
            local claimed_end_ts = now_ts + AFTER_GET_MAIL_EXPIRE_TIME
            if not mail_info.simple_data.end_ts or claimed_end_ts < mail_info.simple_data.end_ts then
                mail_info.simple_data.end_ts = claimed_end_ts
            end
        end
    end

    for chest_id, chest_count in pairs(claimed_chest_items) do
        scripts.Shop.AddTreasure(chest_id, chest_count)
    end

    if next(bag_change_log) ~= nil then
        scripts.Bag.SaveAndLog(bag_change_log, ItemDef.ChangeReason.GetMailAttach)
    end

    Mail.SaveMailsNow()

    if skipped_count > 0 then
        moon.info(string.format(
            "PBGetRewardReqCmd partial claim: uid=%d requested=%d claimed=%d skipped=%d top_fail_code=%s",
            context.uid, #unique_mail_ids, #claimed_ids, skipped_count, tostring(best_fail_code)))
    end

    rsp.mail_ids = claimed_ids
    return context.S2C(context.net_id, CmdCode["PBGetRewardRspCmd"], rsp, req.msg_context.stub_id)
end

function Mail.PBDelMailReqCmd(req)
    -- 检查并删除过期邮件
    Mail.CheckExpireMail()
    local mails = scripts.UserModel.GetMails()
    if not mails or not mails.mails_info then
        return context.S2C(context.net_id, CmdCode["PBDelMailRspCmd"],
            { code = ErrorCode.ServerInternalError, error = "数据加载出错", uid = context.uid }, req.msg_context.stub_id)
    end

    local rsp = {
        code = ErrorCode.None,
        error = "",
        uid = context.uid,
        mail_ids = {},
    }
    -- 请求级去重
    local seen_ids = {}
    local unique_mail_ids = {}
    if req.msg.mail_ids then
        for _, mail_id in pairs(req.msg.mail_ids) do
            if not seen_ids[mail_id] then
                seen_ids[mail_id] = true
                table.insert(unique_mail_ids, mail_id)
            end
        end
    end
    if #unique_mail_ids == 0 then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "无效请求参数"
        return context.S2C(context.net_id, CmdCode["PBDelMailRspCmd"], rsp, req.msg_context.stub_id)
    end

    local deleted_ids = {}
    local cleared_ids = {}
    local skipped_unclaimed = 0
    for _, mail_id in ipairs(unique_mail_ids) do
        local mail_info = mails.mails_info[mail_id]
        if not mail_info then
            -- 幂等处理：已过期/已被自动清理的邮件视为已清除，方便客户端同步红点
            table.insert(cleared_ids, mail_id)
        elseif mail_info.simple_data.is_have_items == 1 and mail_info.simple_data.is_get == 0 then
            -- 防误删：禁止删除包含未领取附件的邮件
            skipped_unclaimed = skipped_unclaimed + 1
        else
            mails.mails_info[mail_id] = nil
            table.insert(deleted_ids, mail_id)
            table.insert(cleared_ids, mail_id)
        end
    end

    if #deleted_ids > 0 then
        Mail.SaveMailsNow()
    end

    if #cleared_ids == 0 and skipped_unclaimed > 0 then
        rsp.code = ErrorCode.ParamInvalid
        rsp.error = "邮件包含未领取附件，无法删除"
        return context.S2C(context.net_id, CmdCode["PBDelMailRspCmd"], rsp, req.msg_context.stub_id)
    end

    rsp.mail_ids = cleared_ids
    return context.S2C(context.net_id, CmdCode["PBDelMailRspCmd"], rsp, req.msg_context.stub_id)
end

return Mail
-- 海外三服合一核心纯逻辑模块（无数据库 I/O，支持离线完整单元测试）
-- 严格对齐 nos3Server 代码库规则：
--   - 账号仲裁：account_exp DESC -> done_bill_amt DESC -> sum_online_time DESC -> last_login_ts DESC -> uid ASC
--   - 账号级风控聚合：MAX(ban_*_ts), MIN(is_demo)
--   - 昵称去重：严格满足 utf8.len(nick) <= 10 且不以 "违规昵称" 开头
--   - 好友清洗：剔除被淘汰 UID 并生成与 Friend.lua 完全一致的 friend_relation 映射
--   - 邮件对齐：将源服未领有效系统邮件实体化进玩家 mails_info，并统一推进 last_system_mail_id
--   - 拍卖行四象限分流：保留在售 / 卖家保留+买家淘汰退货防洗钱 / 卖家淘汰+买家保留写 auction_wait_mail 全额退币
--   - 排行榜合并：周榜/总榜合并保留玩家按 value DESC, ut ASC 密集排名并 1000 人/卷拆卷；rank_reward 按期合并重编 rid

local M = {}

M.MAX_NICK_LEN = 10
M.FORCE_NICK_PREFIX = "违规昵称"
M.FLOW_RANK_MAX_PLAYERS = 1000

M.TRADE_STATE = {
    UNKNOWN = 0,
    ON_SALE = 1,
    TAKE_DOWNING = 2,
    CLOSE = 3,
    TAKE_DOWNED = 4,
}

M.FRIEND_REL = {
    FRIEND_START = 1,
    FRIEND_END = 100,
    APPLY = 101,
    BLACK = 102,
}

M.SIMPLE_ATTR_FIELDS = {
    "uid",
    "nick_name",
    "head_icon",
    "sex",
    "head_frame",
    "account_exp",
    "guild_id",
    "guild_name",
    "cur_show_role",
    "title",
    "player_flag",
    "is_online",
    "battle_report_ids",
    "cur_model_role",
}

--- UTF-8 安全截取前 max_chars 个字符
---@param s string
---@param max_chars integer
---@return string
function M.utf8_sub(s, max_chars)
    if type(s) ~= "string" or s == "" or max_chars <= 0 then
        return ""
    end
    local len = utf8.len(s)
    if not len then
        -- 非法 UTF-8 字节序列兜底：仅保留 ASCII 安全字符
        local clean = s:gsub("[^\x20-\x7E]", "")
        return clean:sub(1, max_chars)
    end
    if len <= max_chars then
        return s
    end
    local offset = utf8.offset(s, max_chars + 1)
    if not offset then
        return s
    end
    return s:sub(1, offset - 1)
end

--- 计算昵称安全 UTF-8 字符长度
---@param s string
---@return integer
function M.utf8_len_safe(s)
    if type(s) ~= "string" or s == "" then
        return 0
    end
    return utf8.len(s) or #s
end

--- 1. 同 SteamID (authkey) 账号去重仲裁与风控字段聚合
--- 输入 candidates: 数组，每项含：
---   { src_server, uid, authkey, account_exp, done_bill_amt, sum_online_time,
---     last_login_ts, create_time_ts, nick_name, is_demo,
---     ban_end_ts, ban_trade_ts, ban_auction_ts, ban_chat_ts, guild_id }
--- 返回: { keep_map, drop_map, all_decisions, conflict_count }
function M.decide_accounts(candidates)
    local by_authkey = {}
    for _, row in ipairs(candidates) do
        local ak = tostring(row.authkey or "")
        assert(ak ~= "", "empty authkey for uid=" .. tostring(row.uid))
        local list = by_authkey[ak]
        if not list then
            list = {}
            by_authkey[ak] = list
        end
        list[#list + 1] = row
    end

    local keep_map = {}
    local drop_map = {}
    local all_decisions = {}
    local conflict_count = 0

    local function cmp(a, b)
        local exp_a, exp_b = tonumber(a.account_exp) or 0, tonumber(b.account_exp) or 0
        if exp_a ~= exp_b then return exp_a > exp_b end
        local bill_a, bill_b = tonumber(a.done_bill_amt) or 0, tonumber(b.done_bill_amt) or 0
        if bill_a ~= bill_b then return bill_a > bill_b end
        local ot_a, ot_b = tonumber(a.sum_online_time) or 0, tonumber(b.sum_online_time) or 0
        if ot_a ~= ot_b then return ot_a > ot_b end
        local ll_a, ll_b = tonumber(a.last_login_ts) or 0, tonumber(b.last_login_ts) or 0
        if ll_a ~= ll_b then return ll_a > ll_b end
        return (tonumber(a.uid) or 0) < (tonumber(b.uid) or 0)
    end

    for authkey, list in pairs(by_authkey) do
        table.sort(list, cmp)
        if #list > 1 then
            conflict_count = conflict_count + 1
        end

        -- 跨服聚合封禁时间戳（取 MAX）与 is_demo（取 MIN，0=正版优先）
        local max_ban_end = 0
        local max_ban_trade = 0
        local max_ban_auction = 0
        local max_ban_chat = 0
        local min_is_demo = 1
        for _, r in ipairs(list) do
            if (tonumber(r.ban_end_ts) or 0) > max_ban_end then max_ban_end = tonumber(r.ban_end_ts) or 0 end
            if (tonumber(r.ban_trade_ts) or 0) > max_ban_trade then max_ban_trade = tonumber(r.ban_trade_ts) or 0 end
            if (tonumber(r.ban_auction_ts) or 0) > max_ban_auction then max_ban_auction = tonumber(r.ban_auction_ts) or 0 end
            if (tonumber(r.ban_chat_ts) or 0) > max_ban_chat then max_ban_chat = tonumber(r.ban_chat_ts) or 0 end
            local demo_v = tonumber(r.is_demo)
            if demo_v == nil then demo_v = 1 end
            if demo_v < min_is_demo then min_is_demo = demo_v end
        end

        local winner = list[1]
        for idx, r in ipairs(list) do
            local dec = {
                src_server = r.src_server,
                uid = r.uid,
                authkey = authkey,
                account_exp = tonumber(r.account_exp) or 0,
                done_bill_amt = tonumber(r.done_bill_amt) or 0,
                sum_online_time = tonumber(r.sum_online_time) or 0,
                last_login_ts = tonumber(r.last_login_ts) or 0,
                create_time_ts = tonumber(r.create_time_ts) or 0,
                nick_name = tostring(r.nick_name or ""),
                guild_id = tonumber(r.guild_id) or 0,
                rk = idx,
                keep_flag = (idx == 1) and 1 or 0,
                winner_uid = winner.uid,
                winner_server = winner.src_server,
                agg_ban_end_ts = (idx == 1) and max_ban_end or (tonumber(r.ban_end_ts) or 0),
                agg_ban_trade_ts = (idx == 1) and max_ban_trade or (tonumber(r.ban_trade_ts) or 0),
                agg_ban_auction_ts = (idx == 1) and max_ban_auction or (tonumber(r.ban_auction_ts) or 0),
                agg_ban_chat_ts = (idx == 1) and max_ban_chat or (tonumber(r.ban_chat_ts) or 0),
                agg_is_demo = (idx == 1) and min_is_demo or (tonumber(r.is_demo) or 1),
                final_nick_name = tostring(r.nick_name or ""),
                need_rename = 0,
            }
            if idx == 1 then
                keep_map[r.uid] = dec
            else
                drop_map[r.uid] = dec
            end
            all_decisions[#all_decisions + 1] = dec
        end
    end

    table.sort(all_decisions, function(a, b) return a.uid < b.uid end)
    return {
        keep_map = keep_map,
        drop_map = drop_map,
        all_decisions = all_decisions,
        conflict_count = conflict_count,
    }
end

--- 2. 保留账号昵称去重（严格遵守 User.lua MAX_NICK_LEN = 10 UTF-8 字符）
--- 输入 keep_map: uid -> decision
--- 返回 renamed_map: uid -> { old_nick, new_nick }
function M.resolve_nicknames(keep_map)
    local by_nick = {}
    local occupied = {}

    for _, dec in pairs(keep_map) do
        local nick = dec.nick_name or ""
        if nick ~= "" then
            occupied[nick] = true
            local list = by_nick[nick]
            if not list then
                list = {}
                by_nick[nick] = list
            end
            list[#list + 1] = dec
        end
    end

    local renamed_map = {}

    -- 按字典序确定性遍历所有发生冲突的昵称组
    local conflict_nicks = {}
    for nick, list in pairs(by_nick) do
        if #list > 1 then
            conflict_nicks[#conflict_nicks + 1] = nick
        end
    end
    table.sort(conflict_nicks)

    for _, nick in ipairs(conflict_nicks) do
        local list = by_nick[nick]
        -- 优先级：account_exp DESC -> create_time_ts ASC -> uid ASC
        table.sort(list, function(a, b)
            if a.account_exp ~= b.account_exp then return a.account_exp > b.account_exp end
            if a.create_time_ts ~= b.create_time_ts then return a.create_time_ts < b.create_time_ts end
            return a.uid < b.uid
        end)

        -- list[1] 保留原昵称，list[2..#list] 生成唯一且 <=10 字符的新昵称
        for i = 2, #list do
            local dec = list[i]
            local new_nick = nil
            local seq = 1
            while true do
                local suffix = "_" .. tostring(seq)
                local max_prefix = M.MAX_NICK_LEN - #suffix
                if max_prefix < 1 then
                    -- 极端情况（超过 10^8 个同名，实际不可能），改用 uid 尾号
                    local tail = tostring(dec.uid)
                    if #tail > M.MAX_NICK_LEN - 1 then
                        tail = tail:sub(- (M.MAX_NICK_LEN - 1))
                    end
                    new_nick = "p" .. tail
                    if not occupied[new_nick] then
                        break
                    end
                    seq = seq + 1
                else
                    local prefix = M.utf8_sub(nick, max_prefix)
                    -- 禁止意外匹配 FORCE_NICK_PREFIX 导致不可预期行为
                    if prefix == "" then prefix = "u" end
                    local candidate = prefix .. suffix
                    if not occupied[candidate] and M.utf8_len_safe(candidate) <= M.MAX_NICK_LEN then
                        new_nick = candidate
                        break
                    end
                    seq = seq + 1
                end
            end

            occupied[new_nick] = true
            dec.final_nick_name = new_nick
            dec.need_rename = 1
            renamed_map[dec.uid] = {
                old_nick = nick,
                new_nick = new_nick,
                src_server = dec.src_server,
                authkey = dec.authkey,
            }
        end
    end

    return renamed_map
end

--- 3. 清洗好友数据并构建与 Friend.lua 完全一致的 Redis friend_relation 映射
--- 输入 friends_pb: PBUserFriendDatas 解码表, keep_map: uid -> dec
--- 返回: cleaned_pb, relations_map, modified(boolean)
function M.clean_friends_and_build_relations(friends_pb, keep_map)
    local modified = false
    local relations = {}

    if not friends_pb then
        return nil, relations, false
    end

    if friends_pb.friend_groups then
        for group_id, group_data in pairs(friends_pb.friend_groups) do
            if group_data and group_data.group_friends then
                local to_del = {}
                for fuid, _ in pairs(group_data.group_friends) do
                    local nfuid = tonumber(fuid) or fuid
                    if not keep_map[nfuid] then
                        to_del[#to_del + 1] = fuid
                    else
                        relations[nfuid] = tonumber(group_id) or 1
                    end
                end
                for _, fuid in ipairs(to_del) do
                    group_data.group_friends[fuid] = nil
                    modified = true
                end
            end
        end
    end

    if friends_pb.apply_friends then
        local to_del = {}
        for auid, _ in pairs(friends_pb.apply_friends) do
            local nauid = tonumber(auid) or auid
            if not keep_map[nauid] then
                to_del[#to_del + 1] = auid
            else
                relations[nauid] = M.FRIEND_REL.APPLY
            end
        end
        for _, auid in ipairs(to_del) do
            friends_pb.apply_friends[auid] = nil
            modified = true
        end
    end

    if friends_pb.black_list then
        local to_del = {}
        for buid, _ in pairs(friends_pb.black_list) do
            local nbuid = tonumber(buid) or buid
            if not keep_map[nbuid] then
                to_del[#to_del + 1] = buid
            else
                relations[nbuid] = M.FRIEND_REL.BLACK
            end
        end
        for _, buid in ipairs(to_del) do
            friends_pb.black_list[buid] = nil
            modified = true
        end
    end

    return friends_pb, relations, modified
end

--- 4. 实体化玩家未领取的源服有效系统邮件，并将 last_system_mail_id 对齐到统一新基线 n_base
--- unreceived_sys_mails: 数组，每项为 { orig_mail_id = int, mail_data = PBMailData表 }（按 orig_mail_id 升序）
--- 注意：分配个人本地 immediate_mail_id (>= 2000001)，彻底避免与 system_mail (<1000000) 撞号
function M.materialize_system_mails(mailbox_pb, unreceived_sys_mails, n_base)
    if not mailbox_pb then
        mailbox_pb = {
            last_system_mail_id = 0,
            last_trigger_mail_id = 1000000,
            last_immediate_mail_id = 2000000,
            mails_info = {},
        }
    end
    mailbox_pb.mails_info = mailbox_pb.mails_info or {}
    local cur_imm = tonumber(mailbox_pb.last_immediate_mail_id) or 2000000
    if cur_imm < 2000000 then cur_imm = 2000000 end

    local old_last_sys = tonumber(mailbox_pb.last_system_mail_id) or 0
    local added = 0

    if unreceived_sys_mails then
        for _, item in ipairs(unreceived_sys_mails) do
            if item.orig_mail_id > old_last_sys and not mailbox_pb.mails_info[item.orig_mail_id] then
                repeat
                    cur_imm = cur_imm + 1
                until not mailbox_pb.mails_info[cur_imm]

                -- 浅拷贝并覆写本地 mail_id，保持邮件内容、附件、过期时间完全不变
                local m = {}
                for k, v in pairs(item.mail_data) do
                    m[k] = v
                end
                local sd = {}
                if item.mail_data.simple_data then
                    for k, v in pairs(item.mail_data.simple_data) do
                        sd[k] = v
                    end
                end
                sd.mail_id = cur_imm
                m.simple_data = sd

                mailbox_pb.mails_info[cur_imm] = m
                added = added + 1
            end
        end
    end

    mailbox_pb.last_immediate_mail_id = cur_imm
    mailbox_pb.last_system_mail_id = n_base
    return mailbox_pb, added
end

--- 5. 公会成员清洗（自动兼容新旧两版 PBGuildInfoDB：新版 president_uid/build_ts/apply_list[] 与旧版 president_id/president_name/member_count/master_ids/spoilsmgr_ids/apply_list map）
--- 返回: cleaned_guild_pb (若解散返回 nil), dissolved(boolean), removed_count(int), new_president_uid(int|nil)
function M.clean_guild(guild_pb, keep_map, renamed_map)
    if not guild_pb then
        return nil, true, 0, nil
    end

    -- 通过已加载的 proto.pb 自动探测当前服 PBGuildInfoDB 版本
    local ok_pb, pb = pcall(require, "pb")
    local has_pres_uid, has_pres_id, apply_is_map = false, false, false
    if ok_pb and pb and pb.field then
        has_pres_uid = (pb.field("PBGuildInfoDB", "president_uid") ~= nil)
        has_pres_id = (pb.field("PBGuildInfoDB", "president_id") ~= nil)
        local _, _, apply_type = pb.field("PBGuildInfoDB", "apply_list")
        apply_is_map = (type(apply_type) == "string" and apply_type:sub(-5) == "Entry")
    end

    local removed_count = 0
    local remaining = {}
    local cur_pres = tonumber(guild_pb.president_uid) or tonumber(guild_pb.president_id) or 0
    local orig_pres_duty = 1

    if guild_pb.members then
        local to_del = {}
        for muid, mdata in pairs(guild_pb.members) do
            local nuid = tonumber(muid) or muid
            if nuid == cur_pres and tonumber(mdata.duty_id) then
                orig_pres_duty = tonumber(mdata.duty_id)
            end
            if not keep_map[nuid] then
                to_del[#to_del + 1] = muid
            else
                if renamed_map and renamed_map[nuid] then
                    mdata.nickname = renamed_map[nuid].new_nick
                end
                remaining[#remaining + 1] = {
                    uid = nuid,
                    duty_id = tonumber(mdata.duty_id) or 999,
                    join_ts = tonumber(mdata.join_ts) or tonumber(mdata.join_time) or 0,
                    week_contribute = tonumber(mdata.week_contribute) or 0,
                    nickname = mdata.nickname or "",
                }
            end
        end
        for _, muid in ipairs(to_del) do
            guild_pb.members[muid] = nil
            removed_count = removed_count + 1
        end
    end

    if #remaining == 0 then
        return nil, true, removed_count, nil
    end

    -- 清洗数组型 uid 列表
    local function filter_uid_array(arr)
        if type(arr) ~= "table" then return arr end
        local out = {}
        for _, v in ipairs(arr) do
            if keep_map[tonumber(v) or v] then
                out[#out + 1] = v
            end
        end
        return out
    end

    -- 清洗 map<uid, any>
    local function filter_uid_map(mp)
        if type(mp) ~= "table" then return mp end
        local to_del = {}
        for k, _ in pairs(mp) do
            if not keep_map[tonumber(k) or k] then
                to_del[#to_del + 1] = k
            end
        end
        for _, k in ipairs(to_del) do mp[k] = nil end
        return mp
    end

    -- 新旧版数组/Map字段统一清洗
    if guild_pb.master_ids then guild_pb.master_ids = filter_uid_array(guild_pb.master_ids) end
    if guild_pb.spoilsmgr_ids then guild_pb.spoilsmgr_ids = filter_uid_array(guild_pb.spoilsmgr_ids) end
    if guild_pb.upgrade_assist_uids then guild_pb.upgrade_assist_uids = filter_uid_array(guild_pb.upgrade_assist_uids) end
    if guild_pb.week_active_uids then guild_pb.week_active_uids = filter_uid_map(guild_pb.week_active_uids) end
    if type(guild_pb.boss_week) == "table" and type(guild_pb.boss_week.week_join_uids) == "table" then
        guild_pb.boss_week.week_join_uids = filter_uid_map(guild_pb.boss_week.week_join_uids)
    end

    -- 清洗 apply_list（自动按 proto 字段类型区分 map vs repeated array）
    if type(guild_pb.apply_list) == "table" then
        if apply_is_map then
            guild_pb.apply_list = filter_uid_map(guild_pb.apply_list)
            local acnt = 0
            for _, info in pairs(guild_pb.apply_list) do
                acnt = acnt + 1
                if type(info) == "table" and renamed_map and info.uid and renamed_map[tonumber(info.uid)] then
                    info.nickname = renamed_map[tonumber(info.uid)].new_nick
                end
            end
            if guild_pb.apply_count ~= nil then guild_pb.apply_count = acnt end
        else
            local new_apply = {}
            for _, info in pairs(guild_pb.apply_list) do
                if type(info) == "table" then
                    local auid = tonumber(info.uid)
                    if auid and keep_map[auid] then
                        if renamed_map and renamed_map[auid] then
                            info.nickname = renamed_map[auid].new_nick
                        end
                        new_apply[#new_apply + 1] = info
                    end
                end
            end
            guild_pb.apply_list = new_apply
        end
    end

    if guild_pb.member_count ~= nil then
        guild_pb.member_count = #remaining
    end

    -- 检查会长是否被淘汰或改名
    local new_president_uid = nil
    if not keep_map[cur_pres] then
        table.sort(remaining, function(a, b)
            if a.duty_id ~= b.duty_id then return a.duty_id < b.duty_id end
            if a.week_contribute ~= b.week_contribute then return a.week_contribute > b.week_contribute end
            if a.join_ts ~= b.join_ts then return a.join_ts < b.join_ts end
            return a.uid < b.uid
        end)
        local successor = remaining[1]
        if has_pres_uid or guild_pb.president_uid ~= nil then
            guild_pb.president_uid = successor.uid
        end
        if has_pres_id or guild_pb.president_id ~= nil then
            guild_pb.president_id = successor.uid
            guild_pb.president_name = successor.nickname
        end
        if guild_pb.members[successor.uid] then
            guild_pb.members[successor.uid].duty_id = orig_pres_duty
        end
        if guild_pb.pending_transfer ~= nil then
            guild_pb.pending_transfer = nil
        end
        new_president_uid = successor.uid
    else
        if (has_pres_id or guild_pb.president_name ~= nil) and renamed_map and renamed_map[cur_pres] then
            guild_pb.president_name = renamed_map[cur_pres].new_nick
        end
        if type(guild_pb.pending_transfer) == "table" then
            local tuid = tonumber(guild_pb.pending_transfer.target_uid) or 0
            if tuid > 0 and not keep_map[tuid] then
                guild_pb.pending_transfer = nil
            end
        end
    end

    return guild_pb, false, removed_count, new_president_uid
end

--- 6. 拍卖行商品四象限精准分流（已锁定口径：保留在售 / 卖家保留+买家淘汰退货防洗钱 / 卖家淘汰+买家保留全额退币）
--- 返回 action:
---   "keep_onsale"      -> 保留在售（写入 MySQL + Redis auction_product_data）
---   "return_to_seller" -> 置 state=TAKE_DOWNING, buyer_uid=0 写入 MySQL（登录自动邮件退货给保留卖家）
---   "refund_buyer"     -> 取消商品，返回 refund_wait_data 写入 Redis auction_wait_mail<buyer_uid>
---   "drop"             -> 丢弃
function M.route_auction_product(row, auction_offset, keep_map, now_ts)
    local state = tonumber(row.state) or 0
    local seller_uid = tonumber(row.seller_uid) or 0
    local buyer_uid = tonumber(row.buyer_uid) or 0
    local new_aid = (tonumber(row.auction_id) or 0) + auction_offset
    local seller_kept = keep_map[seller_uid] ~= nil
    local buyer_kept = buyer_uid > 0 and (keep_map[buyer_uid] ~= nil)

    if state == M.TRADE_STATE.ON_SALE then
        if seller_kept then
            if buyer_uid == 0 or buyer_kept then
                return "keep_onsale", {
                    new_auction_id = new_aid,
                    new_state = M.TRADE_STATE.ON_SALE,
                    new_buyer_uid = buyer_uid,
                }, nil
            else
                -- 卖家保留 + 买家淘汰 -> 退回商品给卖家（防洗钱）
                return "return_to_seller", {
                    new_auction_id = new_aid,
                    new_state = M.TRADE_STATE.TAKE_DOWNING,
                    new_buyer_uid = 0,
                }, nil
            end
        else
            if buyer_kept then
                -- 卖家淘汰 + 买家保留 -> 取消商品，全额退还托管出价币给保留买家
                return "refund_buyer", nil, {
                    uid = buyer_uid,
                    auction_id = new_aid,
                    config_id = tonumber(row.config_id) or 0,
                    uniqid = tonumber(row.uniqid) or 0,
                    price = tonumber(row.cur_price) or 0,
                    send_ts = now_ts,
                    win_uid = 0,
                }
            else
                return "drop", nil, nil
            end
        end
    elseif state == M.TRADE_STATE.TAKE_DOWNING then
        if seller_kept then
            return "return_to_seller", {
                new_auction_id = new_aid,
                new_state = M.TRADE_STATE.TAKE_DOWNING,
                new_buyer_uid = 0,
            }, nil
        end
        return "drop", nil, nil
    else
        return "drop", nil, nil
    end
end

--- 7. 合并交易行 / 皮肤交易行行情统计表（trade_record / skin_trade_record）
--- rows_list: 所有源服记录数组，每项含 config_id_field 键
function M.merge_market_records(rows_list, config_id_field)
    local by_cfg = {}
    for _, r in ipairs(rows_list) do
        local cid = tonumber(r[config_id_field]) or 0
        if cid > 0 then
            local agg = by_cfg[cid]
            if not agg then
                agg = {
                    [config_id_field] = cid,
                    sale_num = tonumber(r.sale_num) or 0,
                    sale_total_price = tonumber(r.sale_total_price) or 0,
                    last_deal_price = tonumber(r.last_deal_price) or 0,
                    update_ts = tonumber(r.update_ts) or 0,
                    yes_sale_num = tonumber(r.yes_sale_num) or 0,
                    yes_sale_total_price = tonumber(r.yes_sale_total_price) or 0,
                    yes_average_price = tonumber(r.yes_average_price) or 0,
                    min_price = tonumber(r.min_price) or 0,
                    min_price_num = tonumber(r.min_price_num) or 0,
                    now_total_num = tonumber(r.now_total_num) or 0,
                    condition1 = tonumber(r.condition1) or 0,
                    condition2 = tonumber(r.condition2) or 0,
                    condition3 = tonumber(r.condition3) or 0,
                    condition4 = tonumber(r.condition4) or 0,
                    condition5 = tonumber(r.condition5) or 0,
                }
                by_cfg[cid] = agg
            else
                agg.sale_num = agg.sale_num + (tonumber(r.sale_num) or 0)
                agg.sale_total_price = agg.sale_total_price + (tonumber(r.sale_total_price) or 0)
                local r_ts = tonumber(r.update_ts) or 0
                if r_ts >= agg.update_ts and (tonumber(r.last_deal_price) or 0) > 0 then
                    agg.update_ts = r_ts
                    agg.last_deal_price = tonumber(r.last_deal_price) or 0
                end
                agg.yes_sale_num = agg.yes_sale_num + (tonumber(r.yes_sale_num) or 0)
                agg.yes_sale_total_price = agg.yes_sale_total_price + (tonumber(r.yes_sale_total_price) or 0)
                agg.now_total_num = agg.now_total_num + (tonumber(r.now_total_num) or 0)
                local r_min = tonumber(r.min_price) or 0
                local r_min_num = tonumber(r.min_price_num) or 0
                if r_min > 0 then
                    if agg.min_price == 0 or r_min < agg.min_price then
                        agg.min_price = r_min
                        agg.min_price_num = r_min_num
                    elseif r_min == agg.min_price then
                        agg.min_price_num = agg.min_price_num + r_min_num
                    end
                end
            end
        end
    end

    local result = {}
    for _, agg in pairs(by_cfg) do
        if agg.yes_sale_num > 0 then
            agg.yes_average_price = agg.yes_sale_total_price / agg.yes_sale_num
        end
        result[#result + 1] = agg
    end
    table.sort(result, function(a, b) return a[config_id_field] < b[config_id_field] end)
    return result
end

--- 8. 合并当前周榜/总榜（rank:<rank_type>）：过滤保留实体、刷新改名、按 value DESC, ut ASC 密集排位、1000人/卷拆卷
--- server_boards: 数组，每项为一个源服解码后的 rank:<rank_type> 数组（含多个子卷）
function M.merge_rank_boards(rank_type, server_boards, keep_ids, renamed_map, guild_info_map, now_ts)
    local by_id = {}
    local max_ct = now_ts or 0
    local max_lrt = now_ts or 0

    for _, volumes in ipairs(server_boards) do
        if type(volumes) == "table" then
            for _, vol in ipairs(volumes) do
                if type(vol) == "table" then
                    if (tonumber(vol.ct) or 0) > max_ct then max_ct = tonumber(vol.ct) or 0 end
                    if (tonumber(vol.lrt) or 0) > max_lrt then max_lrt = tonumber(vol.lrt) or 0 end
                    local ps = vol.ps or vol.rank_items or {}
                    for k, item in pairs(ps) do
                        if type(item) == "table" then
                            local id = tonumber(item.id or item.uid or k)
                            if id and keep_ids[id] then
                                local copy = {}
                                for ik, iv in pairs(item) do copy[ik] = iv end
                                copy.id = id
                                copy.uid = nil
                                if renamed_map and renamed_map[id] then
                                    copy.name = renamed_map[id].new_nick
                                end
                                if guild_info_map and copy.gid and copy.gid > 0 then
                                    local ginfo = guild_info_map[tonumber(copy.gid)]
                                    if not ginfo then
                                        copy.gid = 0
                                        copy.gn = ""
                                    else
                                        copy.gn = ginfo.name
                                    end
                                end
                                local prev = by_id[id]
                                if not prev
                                    or (tonumber(copy.value) or 0) > (tonumber(prev.value) or 0)
                                    or ((tonumber(copy.value) or 0) == (tonumber(prev.value) or 0)
                                        and (tonumber(copy.ut) or 0) < (tonumber(prev.ut) or 0)) then
                                    by_id[id] = copy
                                end
                            end
                        end
                    end
                end
            end
        end
    end

    local players = {}
    for _, item in pairs(by_id) do
        players[#players + 1] = item
    end

    -- 严格对齐 RankLogic.SortRank: value DESC, ut ASC
    table.sort(players, function(a, b)
        local va, vb = tonumber(a.value) or 0, tonumber(b.value) or 0
        if va ~= vb then return va > vb end
        return (tonumber(a.ut) or 0) < (tonumber(b.ut) or 0)
    end)

    -- 密集名次 (1, 1, 2) + 1000 人/卷拆卷
    local merged_volumes = {}
    local rank_no, prev_val = 0, nil
    for i, item in ipairs(players) do
        local v = tonumber(item.value) or 0
        if prev_val == nil or v ~= prev_val then
            rank_no = rank_no + 1
        end
        item.rank = rank_no
        prev_val = v

        local vol_idx = math.floor((i - 1) / M.FLOW_RANK_MAX_PLAYERS) + 1
        local vol = merged_volumes[vol_idx]
        if not vol then
            vol = {
                rid = vol_idx,
                rt = rank_type,
                flow = true,
                ps = {},
                ct = max_ct,
                lrt = max_lrt,
            }
            merged_volumes[vol_idx] = vol
        end
        vol.ps[tostring(item.id)] = item
    end

    if #merged_volumes == 0 then
        merged_volumes[1] = {
            rid = 1,
            rt = rank_type,
            flow = true,
            ps = {},
            ct = max_ct,
            lrt = max_lrt,
        }
    end

    return merged_volumes, #players
end

--- 9. 合并上期锁榜未领奖快照（rank_reward:<rank_type>）：按 period 合并并重编 sr 的 rid 防撞键
function M.merge_rank_rewards(rank_type, server_rewards, keep_ids)
    local by_period = {}
    local total_entries = 0

    for _, reward_map in ipairs(server_rewards) do
        if type(reward_map) == "table" then
            for period_k, rdata in pairs(reward_map) do
                if type(rdata) == "table" and type(rdata.sr) == "table" then
                    local pkey = tostring(period_k)
                    local agg = by_period[pkey]
                    if not agg then
                        agg = {
                            rt = rank_type,
                            sr = {},
                            rt_ref = tonumber(rdata.rt_ref) or 0,
                            period = tonumber(rdata.period) or tonumber(period_k) or 0,
                            _next_rid = 1,
                        }
                        by_period[pkey] = agg
                    else
                        if (tonumber(rdata.rt_ref) or 0) > agg.rt_ref then
                            agg.rt_ref = tonumber(rdata.rt_ref) or 0
                        end
                    end

                    for _, sub in pairs(rdata.sr) do
                        if type(sub) == "table" and type(sub.ps) == "table" then
                            local filtered_ps = {}
                            local cnt = 0
                            for uid_k, pinfo in pairs(sub.ps) do
                                local nuid = tonumber(uid_k) or (type(pinfo) == "table" and tonumber(pinfo.id or pinfo.uid))
                                if nuid and keep_ids[nuid] then
                                    filtered_ps[tostring(nuid)] = pinfo
                                    cnt = cnt + 1
                                end
                            end
                            if cnt > 0 then
                                local new_rid = agg._next_rid
                                agg._next_rid = new_rid + 1
                                agg.sr[tostring(new_rid)] = {
                                    rid = new_rid,
                                    ps = filtered_ps,
                                }
                                total_entries = total_entries + cnt
                            end
                        end
                    end
                end
            end
        end
    end

    local out = {}
    for pkey, agg in pairs(by_period) do
        agg._next_rid = nil
        if next(agg.sr) ~= nil then
            out[pkey] = agg
        end
    end
    return out, total_entries
end

--- 10. 构建与 User.lua 完全一致的 user_simple_attr（14 个字段）
function M.build_user_simple_attr(user_attr_pb)
    local simple = {}
    for _, field in ipairs(M.SIMPLE_ATTR_FIELDS) do
        if user_attr_pb[field] ~= nil then
            simple[field] = user_attr_pb[field]
        end
    end
    -- 离线合服态一律标记为 OFFLINE (0)
    simple.is_online = 0
    return simple
end

return M

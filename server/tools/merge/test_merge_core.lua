---__init__
-- 合服核心逻辑 + 真实 protocol/proto.pb 编解码往返单元测试
-- 用法（在 server/ 目录下执行）:
--   Windows: .\moon\moon.exe tools/merge/test_merge_core.lua
--   Linux:   ./moon/moon tools/merge/test_merge_core.lua
if _G["__init__"] then
    return {
        thread = 1,
        enable_stdout = true,
        loglevel = "INFO",
        path = table.concat({
            "./?.lua",
            "./?/init.lua",
            "../../?.lua",
            "../../?/init.lua",
            "../../moon/lualib/?.lua",
            "../../moon/service/?.lua",
            "moon/lualib/?.lua",
            "moon/service/?.lua",
        }, ";")
    }
end

local moon = require("moon")
local pb = require("pb")
local crypt = require("crypt")
local json = require("json")
local merge_core = require("tools.merge.merge_core")

local passed, failed = 0, 0
local function T(name, cond, detail)
    if cond then
        passed = passed + 1
        print("[PASS] " .. name)
    else
        failed = failed + 1
        print("[FAIL] " .. name .. (detail and (" :: " .. tostring(detail)) or ""))
    end
end

local function load_pb(file)
    local f = io.open(file, "rb") or io.open("../../" .. file, "rb")
    assert(f, "cannot open proto file: " .. file)
    local c = f:read("*a")
    f:close()
    assert(pb.load(c))
end

moon.async(function()
    load_pb("protocol/proto.pb")

    -- 1. 测试同 SteamID 仲裁规则 + 平局裁决 + 封禁/正版字段聚合
    local dec = merge_core.decide_accounts({
        -- SteamA: S1 exp=500, S2 exp=1200 (应胜出), S3 exp=800 且被封禁到 999999
        { src_server = 1, uid = 100001, authkey = "76561198000000001", account_exp = 500, done_bill_amt = 100, sum_online_time = 10, last_login_ts = 100, create_time_ts = 10, nick_name = "Alice", is_demo = 0, ban_end_ts = 0, ban_chat_ts = 0 },
        { src_server = 2, uid = 200001, authkey = "76561198000000001", account_exp = 1200, done_bill_amt = 0, sum_online_time = 20, last_login_ts = 200, create_time_ts = 20, nick_name = "Alice2", is_demo = 1, ban_end_ts = 0, ban_chat_ts = 5000 },
        { src_server = 3, uid = 300001, authkey = "76561198000000001", account_exp = 800, done_bill_amt = 50, sum_online_time = 30, last_login_ts = 300, create_time_ts = 30, nick_name = "Alice3", is_demo = 1, ban_end_ts = 999999, ban_trade_ts = 888888, ban_chat_ts = 7000 },
        -- SteamB: 平局 exp=0，S2 有实付金额 600 应胜出
        { src_server = 1, uid = 100002, authkey = "76561198000000002", account_exp = 0, done_bill_amt = 0, sum_online_time = 999, last_login_ts = 999, create_time_ts = 1, nick_name = "Bob", is_demo = 1 },
        { src_server = 2, uid = 200002, authkey = "76561198000000002", account_exp = 0, done_bill_amt = 600, sum_online_time = 10, last_login_ts = 10, create_time_ts = 5, nick_name = "Alice2", is_demo = 0 },
        -- SteamC: 无冲突，超长 10 字中文重名测试
        { src_server = 1, uid = 100003, authkey = "76561198000000003", account_exp = 300, done_bill_amt = 0, sum_online_time = 5, last_login_ts = 5, create_time_ts = 5, nick_name = "一二三四五六七八九十", is_demo = 0 },
        { src_server = 3, uid = 300003, authkey = "76561198000000004", account_exp = 100, done_bill_amt = 0, sum_online_time = 5, last_login_ts = 5, create_time_ts = 6, nick_name = "一二三四五六七八九十", is_demo = 0 },
    })

    T("1.1 SteamA 保留 account_exp 最高 UID (200001)", dec.keep_map[200001] ~= nil and dec.drop_map[100001] ~= nil and dec.drop_map[300001] ~= nil)
    T("1.2 SteamA 跨服聚合封禁时间戳取 MAX", dec.keep_map[200001].agg_ban_end_ts == 999999 and dec.keep_map[200001].agg_ban_trade_ts == 888888 and dec.keep_map[200001].agg_ban_chat_ts == 7000)
    T("1.3 SteamA 跨服聚合 is_demo 取 MIN(正版优先)", dec.keep_map[200001].agg_is_demo == 0)
    T("1.4 SteamB 同经验按充值总额裁决保留 200002", dec.keep_map[200002] ~= nil and dec.drop_map[100002] ~= nil)
    T("1.5 冲突 SteamID 计数 == 2", dec.conflict_count == 2)

    -- 2. 测试重名改名（含 10 字中文昵称截断防触发 User.lua 违规昵称强改）
    local renamed = merge_core.resolve_nicknames(dec.keep_map)
    T("2.1 Alice2 冲突：高经验 200001 保留原名，200002 改名", dec.keep_map[200001].final_nick_name == "Alice2" and renamed[200002] ~= nil)
    T("2.2 10 字中文重名：低经验 300003 截断后追加后缀且 UTF-8 长度 <= 10",
        dec.keep_map[100003].final_nick_name == "一二三四五六七八九十"
        and renamed[300003] ~= nil
        and merge_core.utf8_len_safe(dec.keep_map[300003].final_nick_name) <= 10,
        dec.keep_map[300003].final_nick_name)

    -- 3. 测试真实 PBUserAttr 编解码往返
    local attr_orig = {
        uid = 300003,
        plateform_id = "76561198000000004",
        nick_name = dec.keep_map[300003].final_nick_name,
        account_exp = 100,
        guild_id = 0,
        guild_name = "",
        is_demo = 0,
    }
    local attr_b64 = crypt.base64encode(pb.encode("PBUserAttr", attr_orig))
    local attr_back = pb.decode("PBUserAttr", crypt.base64decode(attr_b64))
    T("3.1 PBUserAttr 真实 Protobuf 编解码往返无损",
        attr_back.uid == 300003 and attr_back.nick_name == dec.keep_map[300003].final_nick_name and attr_back.account_exp == 100)

    -- 4. 测试好友清洗 + Redis friend_relation 构建 + PBUserFriendDatas 编解码
    local friends_pb = {
        friend_groups = {
            [1] = {
                group_id = 1,
                group_name = "我的好友",
                group_friends = {
                    [200002] = { uid = 200002, notes = "kept" },
                    [100001] = { uid = 100001, notes = "dropped" },
                }
            }
        },
        apply_friends = {
            [300001] = { uid = 300001, nick_name = "dropped_apply" },
            [100003] = { uid = 100003, nick_name = "kept_apply" },
        },
        black_list = {
            [100002] = { uid = 100002, notes = "dropped_black" },
            [300003] = { uid = 300003, notes = "kept_black" },
        }
    }
    local f_clean, rels, f_mod = merge_core.clean_friends_and_build_relations(friends_pb, dec.keep_map)
    T("4.1 好友表剔除所有被淘汰 UID",
        f_mod
        and f_clean.friend_groups[1].group_friends[200002] ~= nil
        and f_clean.friend_groups[1].group_friends[100001] == nil
        and f_clean.apply_friends[300001] == nil and f_clean.apply_friends[100003] ~= nil
        and f_clean.black_list[100002] == nil and f_clean.black_list[300003] ~= nil)
    T("4.2 Redis friend_relation 映射值与 Friend.lua 完全一致",
        rels[200002] == 1 and rels[100003] == 101 and rels[300003] == 102 and rels[100001] == nil)
    local f_rt = pb.decode("PBUserFriendDatas", pb.encode("PBUserFriendDatas", f_clean))
    T("4.3 PBUserFriendDatas 真实 Protobuf 编解码往返成功", f_rt.friend_groups[1].group_friends[200002].uid == 200002)

    -- 5. 测试系统邮件实体化 & last_system_mail_id 基线对齐
    local mailbox = {
        last_system_mail_id = 10,
        last_trigger_mail_id = 1000000,
        last_immediate_mail_id = 2000005,
        mails_info = {
            [10] = { simple_data = { mail_id = 10, mail_title = "old_received" } },
        },
    }
    local unrecv = {
        { orig_mail_id = 9, mail_data = { simple_data = { mail_id = 9, mail_title = "already_old" } } },
        { orig_mail_id = 11, mail_data = { simple_data = { mail_id = 11, mail_title = "new_sys_11" }, mail_content = "hello" } },
    }
    local mb_out, added = merge_core.materialize_system_mails(mailbox, unrecv, 5000)
    T("5.1 仅实体化未领有效系统邮件并推进 last_system_mail_id=5000",
        added == 1 and mb_out.last_system_mail_id == 5000 and mb_out.last_immediate_mail_id == 2000006
        and mb_out.mails_info[2000006] ~= nil and mb_out.mails_info[2000006].simple_data.mail_id == 2000006)
    local mb_rt = pb.decode("PBUserMailBox", pb.encode("PBUserMailBox", mb_out))
    T("5.2 PBUserMailBox 真实 Protobuf 编解码往返成功", mb_rt.last_system_mail_id == 5000 and mb_rt.mails_info[2000006].mail_content == "hello")

    -- 6. 测试拍卖行四象限精准分流
    local a1, m1, w1 = merge_core.route_auction_product({ auction_id = 5, state = 1, seller_uid = 200001, buyer_uid = 200002, config_id = 101, uniqid = 9, cur_price = 500 }, 1000000, dec.keep_map, 1700000000)
    T("6.1 拍卖: 卖家保留+买家保留 -> 原样继续在售且 ID 偏移", a1 == "keep_onsale" and m1.new_auction_id == 1000005 and m1.new_state == 1 and w1 == nil)

    local a2, m2, w2 = merge_core.route_auction_product({ auction_id = 6, state = 1, seller_uid = 200001, buyer_uid = 100001, config_id = 101, uniqid = 9, cur_price = 99999 }, 1000000, dec.keep_map, 1700000000)
    T("6.2 拍卖: 卖家保留+买家淘汰 -> 置 TAKE_DOWNING 退货给卖家防洗钱", a2 == "return_to_seller" and m2.new_state == 2 and m2.new_buyer_uid == 0 and w2 == nil)

    local a3, m3, w3 = merge_core.route_auction_product({ auction_id = 7, state = 1, seller_uid = 100001, buyer_uid = 200002, config_id = 102, uniqid = 88, cur_price = 888 }, 1000000, dec.keep_map, 1700000000)
    T("6.3 拍卖: 卖家淘汰+买家保留 -> 取消拍品并产出 auction_wait_mail 全额退币", a3 == "refund_buyer" and m3 == nil and w3.uid == 200002 and w3.auction_id == 1000007 and w3.price == 888)

    local a4, m4, w4 = merge_core.route_auction_product({ auction_id = 8, state = 1, seller_uid = 100001, buyer_uid = 300001, config_id = 102, uniqid = 88, cur_price = 888 }, 1000000, dec.keep_map, 1700000000)
    T("6.4 拍卖: 卖家淘汰+买家淘汰 -> 直接丢弃", a4 == "drop" and m4 == nil and w4 == nil)

    -- 7. 测试公会清洗 + 会长顺延（自动适配当前服 proto.pb 的 PBGuildInfoDB 版本）
    local is_new_guild_pb = (pb.field("PBGuildInfoDB", "president_uid") ~= nil)
    local gpb
    if is_new_guild_pb then
        gpb = {
            guild_id = 9001,
            name = "TestGuild",
            president_uid = 100001,
            build_ts = 1000,
            members = {
                [100001] = { uid = 100001, nickname = "Alice", duty_id = 1, join_ts = 10 },
                [200002] = { uid = 200002, nickname = "Alice2", duty_id = 2, join_ts = 50 },
                [300003] = { uid = 300003, nickname = "一二三四五六七八九十", duty_id = 3, join_ts = 20 },
            },
            apply_list = {
                { uid = 100001, nickname = "Alice" },
                { uid = 100003, nickname = "一二三四五六七八九十" },
            },
            upgrade_assist_uids = { 100001, 200002 },
            pending_transfer = { target_uid = 100001, start_ts = 1, expire_ts = 999 },
        }
    else
        gpb = {
            guild_id = 9001,
            name = "TestGuild",
            president_id = 100001,
            president_name = "Alice",
            build_time = 1000,
            members = {
                [100001] = { uid = 100001, nickname = "Alice", duty_id = 1, join_time = 10 },
                [200002] = { uid = 200002, nickname = "Alice2", duty_id = 2, join_time = 50 },
                [300003] = { uid = 300003, nickname = "一二三四五六七八九十", duty_id = 3, join_time = 20 },
            },
            master_ids = { 100001, 200002 },
            member_count = 3,
        }
    end
    local gc, gdiss, grem, gnewp = merge_core.clean_guild(gpb, dec.keep_map, renamed)
    local gc_rt = pb.decode("PBGuildInfoDB", pb.encode("PBGuildInfoDB", gc))
    local rt_pres = is_new_guild_pb and gc_rt.president_uid or gc_rt.president_id
    T("7.1 公会会长淘汰后自动顺延给最高职务成员、同步新昵称并通过 PBGuildInfoDB 往返 (" .. (is_new_guild_pb and "新版PB" or "旧版PB") .. ")",
        not gdiss and grem == 1 and gnewp == 200002
        and rt_pres == 200002
        and gc_rt.members[200002].nickname == renamed[200002].new_nick
        and gc_rt.members[200002].duty_id == 1
        and gc_rt.members[100001] == nil,
        string.format("schema=%s rt_pres=%s", tostring(is_new_guild_pb), tostring(rt_pres)))

    -- 8. 测试排行榜合并重排（密集名次 1,1,2）与 rank_reward 子卷重编号
    local s1_rank = { { rid = 1, rt = 301, flow = true, ps = { ["200001"] = { id = 200001, name = "Alice2", value = 500, ut = 20 }, ["100001"] = { id = 100001, name = "Dropped", value = 9999, ut = 1 } } } }
    local s2_rank = { { rid = 1, rt = 301, flow = true, ps = { ["200002"] = { id = 200002, name = "Alice2", value = 500, ut = 10 }, ["100003"] = { id = 100003, name = "一二三四五六七八九十", value = 300, ut = 5 } } } }
    local merged_vols, rcnt = merge_core.merge_rank_boards(301, { s1_rank, s2_rank }, dec.keep_map, renamed, nil, 1700000000)
    local ps1 = merged_vols[1].ps
    T("8.1 排行榜剔除淘汰号并按密集名次重排(1,1,2)且刷新改名昵称",
        rcnt == 3 and ps1["100001"] == nil
        and ps1["200002"].rank == 1 and ps1["200001"].rank == 1 and ps1["100003"].rank == 2
        and ps1["200002"].name == renamed[200002].new_nick)

    local s1_rw = { ["202651"] = { rt = 301, period = 202651, sr = { ["1"] = { rid = 1, ps = { ["200001"] = { id = 200001, rank = 3 }, ["100001"] = { id = 100001, rank = 1 } } } } } }
    local s2_rw = { ["202651"] = { rt = 301, period = 202651, sr = { ["1"] = { rid = 1, ps = { ["200002"] = { id = 200002, rank = 2 } } } } } }
    local merged_rw, rw_cnt = merge_core.merge_rank_rewards(301, { s1_rw, s2_rw }, dec.keep_map)
    T("8.2 rank_reward 合并同 period 且重编子卷 rid=1,2 防撞键",
        rw_cnt == 2 and merged_rw["202651"].sr["1"] ~= nil and merged_rw["202651"].sr["2"] ~= nil
        and merged_rw["202651"].sr["1"].ps["100001"] == nil)

    -- 9. 语法编译检查：确保所有合服脚本无语法错误
    for _, fname in ipairs({ "merge_core.lua", "merge_config.example.lua", "run_merge.lua", "verify_merge.lua", "04_swap_to_s1.lua" }) do
        local fn, lerr = loadfile(fname)
        T("9. 语法检查通过: " .. fname, fn ~= nil, lerr)
    end

    print(string.format("======================================\n单元测试完成: PASS=%d, FAIL=%d\n======================================", passed, failed))
    if failed > 0 then os.exit(1) end
    moon.exit(0)
end)

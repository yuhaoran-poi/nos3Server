local moon = require("moon")
local json = require("json")
local fs = require("fs")
local datetime = require("moon.datetime")
local sharetable = require("sharetable")
local clusterd = require("cluster")
local ChatLogic = require("common.logic.ChatLogic") --聊天逻辑
local MailLogic = require("common.logic.MailLogic")
local TradeDef = require("common.def.TradeDef")
local serverconf = require("serverconf")
-- local GameCfg = require("common.cfg.GameCfg")

---@type node_context
local context = ...

local NODEID = math.tointeger(moon.env("NODE"))
local THREAD_NUM = math.tointeger(moon.env("THREAD_NUM"))

local static_tables_md5 = {}

local function Response(code, message, data)
	return json.encode({ code = code, message = message, data = data })
end

local function ResponseV2(res, err)
	if res == false then
		return json.encode({ code = -1, message = err, data = err })
	end
	return json.encode({ code = 0, data = res })
end

---@class Console
local Console = {}

function Console.Init()
    static_tables_md5 = Console.table_md5()
    return true
end

function Console.Notify_nodemgr(nodeinfo)
    local res, err = clusterd.call(3999, "nodemgr", "Nodemgr.BindNode", nodeinfo)
    print("Notify_nodemgr", res.error, err)
	if res.error == "success" then
		return true-- body
    else
		return false
	end
end

local help = [[
param '<>' means require
param '()' means optional

Gloabl command format:S<nodeid> command params. e. S1 help
Command List:
	tstate:                            Get worker thread state.
	gatestat:                          Get gate/dgate traffic statistics (node 1 only).
	packetlog status:                  Get gate/dgate protocol log modes. e. S1 packetlog status
	packetlog <gate|dgate|all> <rx|tx|both> <off|summary|full>:   Set protocol log mode. e. S1 packetlog gate rx full
	packetlog ping <on|off>:           on=print heartbeat for debugging, off=filter it(default).
	packetlog limit <gate|dgate|all> <key> <value>:   Tune capacity limits.
	  keys: max_records_per_sec, max_bytes_per_sec, max_decode_packet_size, sample_rate.
	  limits are per-service per-second windows (rx/tx shared), enforced per output line
	  before decode/format; sample_rate samples per outer packet (incl. login first-packet).
	packetlog reset:                   Restore file default config (also clears all traces).
	trace_user <uid> [seconds]:        Start timed trace of one player's bidirectional packets (default 600s, max 1800s). e. S1 trace_user 100086 600
	trace_user_stop <uid>:             Stop tracing the player.
	trace_user_list:                   List active player traces on this node.
	trace_ds <dsid> [seconds]:         Start timed trace of one DS instance (must be bound; bound to its connection). e. S1 trace_ds 10035 600
	trace_ds_stop <dsid>:              Stop tracing the DS.
	trace_ds_list:                     List active DS traces on this node.
	trace_clear:                       Clear all traces on both gateways (kill-switch; packetlog all both off does too).
	list:                              List all services.
	quit <address>:                    Force close the specificed service.
	time:                              Print current server's time.
	adjtime <seconds>:                 Forward adjust server time in seconds.
	settime <Y-M-D H:M:S>:             Forward set server time.
	next_hour:                         Forward adjust server time to next hour.
	loglevel <LEVEL>:                  Set log level 'DEBUG','INFO','WARN','ERROR'.
	gc:                                Let all services run gc.
	state:                             List all services's state.
	mem:                               List all services's lua memory.
	ping <address> :                   Ping the specificed service.
	reload:                            Reload static table files.
	syschat:                           Send system chat to all online users.
	add_account_exp:                   Add account exp to users.
	add_items:                         Add items to users.
	send_system_mail:                  Send system mail to users.
	cancel_system_mail:                Cancel system mail to users.
	add_treasure_box:                  Add treasure box to users.
	add_trade_product:                 Add trade product to users.
	hotfix <servicename> <filename_no_path_no_ext_1> <filename_no_path_no_ext_2>....: Hotfix script file. e. S1 hotfix user Hello
	queryservice <name>:               Query service address by name. e. S1 queryservice roommgr
	set_maintenance <true|false> [msg] [whitelist_csv|-]: Toggle login maintenance mode (wrap msg in "..." if it contains spaces; omit whitelist to keep, pass ""/"-"/"none"/"clear" to clear).
	get_maintenance:                   Get current login maintenance state and whitelist.
	pvpve_switch <on|off>:             Toggle PVPVE (GameMode 6) globally across roommgr & pvpvematchmgr. e. S1 pvpve_switch off
	pvpve_cfg <key> <value>:           Hot-tune PVPVE runtime config (pvpve_enabled, pvpve_max_concurrent_matches, pvpve_match_rate_limit).
	pvpve_status:                      Inspect PVPVE runtime switch, open window, queue counts & active matches.

User command format:     U<uid> command params
Command List:
	syschat <msg_content> <msg_attach> #发送系统聊天, 参数含空格时用""包裹. syschat "hello world" "attach text"
	addscore <uid> <count> #增加积分. 1234567 999 给玩家1234567增加999积分
	add_account_exp <uid> <count> #增加账号经验. 1234567 999 给玩家1234567增加999账号经验
	add_items <uid> <config_id> <item_count> #增加物品. 1234567 30001 2 给玩家1234567增加2个30001物品
	del_items <uid> <config_id> <item_count> <uniqid> <pos> #删除物品. 1234567 30001 2 1234567890 1 给玩家1234567删除2个30001物品,uniqid为1234567890,位置为1
	send_system_mail <uid> <send_info_str> #给玩家发系统邮件. 1234567 send_system_mail mail_info 给玩家1234567发系统邮件mail_info
	cancel_system_mail <uid> <mail_id> #撤销系统邮件. 1234567 cancel_system_mail 12345 给玩家1234567撤销系统邮件12345
	add_treasure_box <uid> <config_id> <item_count> #给玩家加宝箱. 1234567 30001 2 给玩家1234567加2个30001宝箱
	add_trade_product <sale_config_id> <sale_num> <sale_price> <sale_ts> #添加交易行商品. 10001 10 100 3600 添加交易行商品10001,10个,单价100元,3600秒有效
	take_down_trade_product <trade_id> #下架交易行商品. take_down_trade_product 1234567890 下架交易行商品1234567890
	close_start_game <close_reason> #关闭游戏开始. close_start_game 关闭游戏
	open_start_game <open_reason> #打开游戏开始. open_start_game 打开游戏
	add_grade_score <uid> <count> #增加段位积分. 1234567 999 给玩家1234567增加999段位积分
	set_user_bants <uid> <ban_end_ts> #设置玩家封禁时间. set_user_bants 1234567 3600 给玩家1234567封禁3600秒后解封
	free_user_ban <uid> #解封玩家. free_user_ban 1234567 解封玩家1234567
	set_chat_ban <uid> <duration_sec> #禁言玩家聊天(秒，0=解禁). set_chat_ban 1234567 3600 给玩家1234567禁言3600秒
	free_chat_ban <uid> #解除玩家聊天禁言. free_chat_ban 1234567
	trigger_mission <uid> <cond_id> (params) (change_cnt) #触发任务埋点. 1234567 44 "{}" 1 给玩家1234567触发条件44埋点增加1次, params为json数组如"[5,0]"
	add_week_score <uid> <activity_id> <count> #增加周天轮转活动积分(仅当周活动, 可负数扣减). 1234567 7001 999 给玩家1234567的7001活动加999积分
	finish_antique_equip <uid> #一键仓库古董装备开光/鉴定满(测试). U1234567 finish_antique_equip: 堆叠古董转换+鉴定满, 装备开光满词条拉满
	send_dlc_mail <uid> (appid|mail_id|all) #测试发送DLC奖励触发邮件(不验证Steam、不写mgame.steamdlc). U1234567 send_dlc_mail 1000004 或 5885170 或 all
	]]

function Console.help()
    return help
end

-- 发送系统聊天
function Console.syschat(msg_content, msg_attach)
    ChatLogic.SendMsgToSystemChannel(msg_content, msg_attach)
    return Response(0, "OK", { msg_content = msg_content, msg_attach = msg_attach })
end

---热更某个服务目录下的脚本
function Console.hotfix(sname, ...)
	local modlist = { ... }
	if #modlist == 0 then
		return string.format("server %d hotfix failed, empty file list", NODEID)
	end

	local fixlist = {}
	for _, modname in ipairs(modlist) do
		local filepath = string.format("game/%s/%s.lua", sname, modname)
		local content, err = io.readfile(filepath)
		if not content then
			return string.format("server %d hotfix %s failed, %s", NODEID, filepath, tostring(err))
		end
		fixlist[modname] = filepath
		moon.env(filepath, content)
	end

	if sname == "user" then
		moon.send("lua", moon.queryservice("auth"), "hotfix", fixlist)
	else
		moon.send("lua", moon.queryservice(sname), "hotfix", fixlist)
	end
	return Response(0, "OK", modlist)
end

function Console.table_md5()
	local res = {}
	local list = fs.listdir("static/table")
	for _, file in ipairs(list) do
		if not fs.isdir(file) then
			local name = fs.stem(file)
			local md5str = moon.md5(io.readfile(file))
			res[name] = md5str
		end
	end
	return res
end

---更新配表,新表覆盖旧表后,执行这个命令
function Console.reload(...)
	local names = { ... }
	if #names == 0 then
		local tmp = Console.table_md5()
		for name, md5 in pairs(static_tables_md5) do
			local newmd5 = tmp[name]
			if md5 ~= newmd5 then
				table.insert(names, name)
			end
		end
		static_tables_md5 = tmp
	end

	local res = {}
	if #names > 0 then
		local all_ok = true
		for k, name in ipairs(names) do
			local filename = name .. ".lua"
			names[k] = filename
			local ok, err = sharetable.loadfile(filename)
			if ok then
				table.insert(res, string.format("%s(success)", name))
			else
				table.insert(res, string.format("%s(failed,%s)", name, tostring(err)))
				all_ok = false
				break
			end
		end

		if all_ok then
			local clients = sharetable.clients()
			for _, v in ipairs(clients) do
				moon.send("lua", v, "reload", names)
			end
		end
	end
	return string.format("server %d reload (count %d): %s", NODEID, #res, table.concat(res, " "))
end

local last_tstate_time = moon.clock()
function Console.tstate()
	local info = moon.server_stats()
	local t = json.decode(info)
	local res = {}
	for i, one in ipairs(t) do
		if one.id > 0 then
			local cpu = 100 * (one.cpu / (moon.clock() - last_tstate_time))
			one.cpu = string.format("%.02f", cpu)
		end
		res[#res + 1] = json.encode(one) .. "\n"
	end
	last_tstate_time = moon.clock()
	return table.concat(res)
end

function Console.queryservice(name)
	return string.format("%08X", moon.queryservice(name))
end

function Console.list()
	local num = THREAD_NUM
	local response = {}
	for i = 1, num do
		local s = json.decode(moon.scan_services(i))
		if s then
			for _, v in pairs(s) do
				table.insert(response, json.encode(v))
			end
		end
	end
	return table.concat(response, "\n")
end

function Console.quit(address)
	address = tonumber(address, 16)
	moon.kill(address)
	return true
end

function Console.time()
	return os.date("%Y-%m-%d %H:%M:%S", moon.time())
end

function Console.adjtime(offset)
	offset = math.tointeger(offset)
	if not offset or offset <= 0 then
		return "failed"
	end

	if moon.adjtime(offset * 1000) then
		return "ok"
	else
		return false, "failed: time can not rollback " .. offset
	end
end

function Console.settime(YMD, HMS)
	local strtime = YMD .. " " .. HMS
	local tm = datetime.parse(strtime)
	local t = os.time(tm)
	local now = moon.time()
	local delta = t - now
	if moon.adjtime(delta * 1000) then
		return "ok"
	else
		return false, "failed: time can not rollback " .. strtime
	end
end

function Console.next_hour()
	local diff = 3600000 - moon.now() % 3600000
	moon.adjtime(diff)
	return tostring(diff)
end

function Console.loglevel(lv)
	moon.loglevel(lv)
	return lv
end

function Console.gc(addr)
	if addr then
		local res, err = moon.call("debug", tonumber(addr, 16), "gc")
		if not res then
			return string.format("error(%s)", tostring(err))
		else
			return string.format("%s Kb", tostring(res))
		end
	else
		local num = THREAD_NUM
		local total = 0
		for i = 1, num do
			local services = json.decode(moon.scan_services(i))
			if services then
				for _, s in pairs(services) do
					local res, err = moon.call("debug", tonumber(s.serviceid, 16), "gc")
					if not res then
						print("error: ", err)
					else
						total = total + res
					end
				end
			end
		end
		return string.format("%.2f Kb", total)
	end
end

function Console.state(addr)
	if addr then
		local state, err = moon.call("debug", tonumber(addr, 16), "state")
		if not state then
			return string.format("error(%s)", err)
		else
			return state
		end
	else
		local num = THREAD_NUM
		local res = {}
		for i = 1, num do
			local services = json.decode(moon.scan_services(i))
			if services then
				for _, s in ipairs(services) do
					local state, err = moon.call("debug", tonumber(s.serviceid, 16), "state")
					if not state then
						s.state = string.format("error(%s)", err)
					else
						s.state = state
					end
					table.insert(res, json.encode(s))
				end
			end
		end
		return table.concat(res, "\n")
	end
end

function Console.mem(addr)
	if addr then
		local kb, err = moon.call("debug", tonumber(addr, 16), "mem")
		if not kb then
			return string.format("err (%s)", err)
		else
			return string.format("%.2f Kb", kb)
		end
	else
		local num = THREAD_NUM
		local res = {}
		for i = 1, num do
			local services = json.decode(moon.scan_services(i))
			if services then
				for _, s in pairs(services) do
					local kb, err = moon.call("debug", tonumber(s.serviceid, 16), "mem")
					if not kb then
						s.mem = string.format("err (%s)", err)
					else
						s.mem = string.format("%.2f Kb", kb)
					end
					table.insert(res, json.encode(s))
				end
			end
		end
		return table.concat(res, "\n")
	end
end

function Console.addscore(uid, count)
	local ok, err = context.call_user(uid, "User.AddScore", count)
	if not ok then
		return Response(-1, "Failed", err)
	end
	return Response(0, "OK")
end

function Console.addmail(uid, mail_key)
    local ok, err = moon.call("lua", context.addr_mail, "Mail.AddMail", uid, {
        mail_key = mail_key,
        flag = 0,
        rewards = {
            { id = 10001, count = 1 },
            { id = 10002, count = 2 },
        },
    })
    return ResponseV2(ok, err)
end

function Console.send_system_mail(send_info_str)
    local ok, info = MailLogic.DealSystemMail(send_info_str)
    moon.info("Console.send_system_mail ok: %s, info: %s", ok, info)
    if ok then
        local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.AddSystemMail", info)
        if err then
            return Response(444, err, send_info_str)
        end

        if res.success then
            return Response(0, "OK", res.id)
        else
            return Response(444, "Failed", res.id)
        end
    else
        return Response(444, info, send_info_str)
    end
end

function Console.cancel_system_mail(cancel_id_str)
	local cancel_id = tonumber(cancel_id_str)
    if not cancel_id then
        return Response(444, "Failed", cancel_id_str)
    end
	
	local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.InvalidSystemMail", cancel_id)
    if err then
        return Response(444, err, cancel_id_str)
    end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", cancel_id_str)
	end
end

function Console.add_account_exp(uid, add_exp)
	add_exp = math.tointeger(add_exp)
    local res, err = context.call_user(uid, "User.GMAddAccountExp", add_exp)
    if err then
        return Response(444, err, string.format("%d %d", uid, add_exp))
    end

    if res then
		return Response(0, "OK")
    else
		return Response(444, "Failed", string.format("%d %d", uid, add_exp))
	end
end

function Console.add_items(uid, config_id, item_count)
    local item_simple = {
        config_id = config_id,
        item_count = item_count,
        uniqid = 0
    }
    local items = {}
    table.insert(items, item_simple)
    local res, err = context.call_user(uid, "User.DsAddItems", items)
    if err then
        return Response(444, err, string.format("%d %d, %d", uid, config_id, item_count))
    end

    if res then
        return Response(0, "OK")
    else
        return Response(444, "Failed", string.format("%d %d, %d", uid, config_id, item_count))
    end
end

function Console.del_items(uid, config_id, item_count, uniqid, pos)
	local item_simple = {
		config_id = config_id,
		item_count = item_count,
		uniqid = uniqid or 0,
		pos = pos or 0,
    }
	local items = {}
	table.insert(items, item_simple)
	local res, err = context.call_user(uid, "User.DsDelItems", items)
	if err then
		return Response(444, err, string.format("%d %d, %d %d %d", uid, config_id, item_count, uniqid, pos))
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d, %d %d %d", uid, config_id, item_count, uniqid, pos))
	end
end

function Console.add_treasure_box(uid, config_id, item_count)
	local res, err = context.call_user(uid, "Shop.AddTreasure", config_id, item_count)
	if err then
		return Response(444, err, string.format("%d %d, %d", uid, config_id, item_count))
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d, %d", uid, config_id, item_count))
	end
end

-- 增加周天轮转活动积分(仅当周开启的活动有效, 支持负数扣减)
function Console.add_week_score(uid, activity_id, score)
	activity_id = math.tointeger(activity_id)
	score = math.tointeger(score)
	if not activity_id or activity_id <= 0 or not score or score == 0 then
		return Response(444, "param error", string.format("%s %s %s", tostring(uid), tostring(activity_id), tostring(score)))
	end
	local res, err = context.call_user(uid, "WeekRotation.GMAddScore", activity_id, score)
	if err then
		return Response(444, err, string.format("%d %d %d", uid, activity_id, score))
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d %d", uid, activity_id, score))
	end
end

-- 重置玩家天选宝箱单箱进度(按当前配置期号重建, 测返场重置)
function Console.reset_chosen_chest(uid, box_id)
	box_id = math.tointeger(box_id)
	if not box_id or box_id <= 0 then
		return Response(444, "param error", string.format("%s %s", tostring(uid), tostring(box_id)))
	end
	local res, err = context.call_user(uid, "ChosenTreasureChest.GMResetBox", box_id)
	if err then
		return Response(444, err, string.format("%d %d", uid, box_id))
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d", uid, box_id))
	end
end

-- 直接加天选宝箱令(测开箱流程, 不走灵石兑换)
function Console.add_chosen_ticket(uid, box_id, num)
	box_id = math.tointeger(box_id)
	num = math.tointeger(num)
	if not box_id or box_id <= 0 or not num or num <= 0 then
		return Response(444, "param error", string.format("%s %s %s", tostring(uid), tostring(box_id), tostring(num)))
	end
	local res, err = context.call_user(uid, "ChosenTreasureChest.GMAddTicket", box_id, num)
	if err then
		return Response(444, err, string.format("%d %d %d", uid, box_id, num))
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d %d", uid, box_id, num))
	end
end

-- 一键把仓库所有古董和装备开光/鉴定到满(测试用: 堆叠古董逐件转换+鉴定满, 装备开光满)
function Console.finish_antique_equip(uid)
	local res, err = context.call_user(uid, "Bag.GMFinishAntiqueAndEquip")
	if err then
		-- 通信层错误(玩家不在线等)
		return Response(444, tostring(err), tostring(uid))
	end

	if res and res.ok then
		return Response(0, "OK", string.format("convert=%d antique=%d equip=%d",
			res.convert or 0, res.antique or 0, res.equip or 0))
	else
		return Response(444, "Failed", (res and res.msg) or "unknown")
	end
end

function Console.add_trade_product(sale_config_id, sale_num, sale_price, sale_ts)
    local product_data = TradeDef.newTradeProductBaseData()
    product_data.trade_id = 1
    product_data.seller_uid = 0
    product_data.config_id = sale_config_id
    product_data.total_num = sale_num
    product_data.beg_ts = moon.time()
    product_data.end_ts = moon.time() + sale_ts
    product_data.state = TradeDef.StateType.ON_SALE
    product_data.trade_data.single_price = sale_price
    product_data.trade_data.sale_num = 0
    product_data.trade_data.now_num = sale_num

    local sale_data = {
        uid = 0,
        product_data = product_data,
        condition1 = 0,
        condition2 = 0,
        condition3 = 0,
        condition4 = 0,
        condition5 = 0,
    }

    local res, err = clusterd.call(3999, "trademgr", "Trademgr.GmAddTradeProduct", sale_data)
    if err then
        moon.error("Console.add_trade_product err: ", sale_config_id, sale_num, sale_price, sale_ts)
        return Response(444, err, string.format("%d %d, %d %d", sale_config_id, sale_num, sale_price, sale_ts))
    else
        if res <= 0 then
            return Response(444, "Failed", string.format("%d %d, %d %d", sale_config_id, sale_num, sale_price, sale_ts))
        end

        return Response(0, "OK trade_id: " .. res)
    end
end

function Console.take_down_trade_product(trade_id)
	local res, err = clusterd.call(3999, "trademgr", "Trademgr.GmTakeOffProduct", trade_id)
	if err then
		moon.error("Console.take_down_trade_product err: ", trade_id)
		return Response(444, err, trade_id)
    else
        if res == 0 then
			return Response(0, "OK", trade_id)
		end
		return Response(0, "ret_code:" .. res, trade_id)
	end
end

function Console.close_start_game(close_reason)
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.StartGameIsClose", true)
	if err then
		moon.error("Console.close_start_game err: ", close_reason)
		return Response(444, err, string.format("%s", close_reason))
	else
		return Response(0, "OK")
	end
end

function Console.open_start_game(open_reason)
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.StartGameIsClose", false)
	if err then
		moon.error("Console.open_start_game err: ", open_reason)
		return Response(444, err, string.format("%s", open_reason))
	else
		return Response(0, "OK")
	end
end

function Console.set_maintenance(enabled, msg, ...)
	local addr_auth = moon.queryservice("auth")
	if not addr_auth or addr_auth == 0 then
		return Response(444, "auth service not found")
	end
	local is_enabled = (enabled == true or enabled == 1 or enabled == "1" or tostring(enabled):lower() == "true")
	local message = msg ~= nil and tostring(msg) or ""
	if message == '""' or message == "''" then
		message = ""
	end
	local whitelist = nil
	local wl_arg_cnt = select("#", ...)
	if wl_arg_cnt > 0 then
		local wl_parts = { ... }
		local has_non_nil = false
		for i = 1, wl_arg_cnt do
			if wl_parts[i] ~= nil then
				has_non_nil = true
				break
			end
		end
		if has_non_nil then
			whitelist = {}
			local chunks = {}
			for i = 1, wl_arg_cnt do
				if wl_parts[i] ~= nil then
					chunks[#chunks + 1] = tostring(wl_parts[i])
				end
			end
			local raw = table.concat(chunks, ","):gsub("^%s+", ""):gsub("%s+$", "")
			if raw == '""' or raw == "''" then
				raw = ""
			end
			local lower = raw:lower()
			if raw ~= "" and raw ~= "-" and lower ~= "none" and lower ~= "clear" then
				for id in string.gmatch(raw, "[^,%s]+") do
					table.insert(whitelist, id)
				end
			end
		end
	end
	local res, err = moon.call("lua", addr_auth, "Auth.SetMaintenance", is_enabled, message, whitelist)
	if err then
		return Response(444, tostring(err))
	end
	return Response(0, "OK", res)
end

function Console.get_maintenance()
	local addr_auth = moon.queryservice("auth")
	if not addr_auth or addr_auth == 0 then
		return Response(444, "auth service not found")
	end
	local res, err = moon.call("lua", addr_auth, "Auth.GetMaintenance")
	if err then
		return Response(444, tostring(err))
	end
	return Response(0, "OK", res)
end

function Console.add_grade_score(uid, add_score)
    add_score = math.tointeger(add_score)
    local res, err = context.call_user(uid, "Grade.GMChangeScore", add_score)
    if err then
        return Response(444, err, string.format("%d %d", uid, add_score))
    end

    if res then
        return Response(0, "OK")
    else
        return Response(444, "Failed", string.format("%d %d", uid, add_score))
    end
end

function Console.set_user_bants(uid, ban_end_ts)
    ban_end_ts = moon.time() + tonumber(ban_end_ts)
    local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.SetUserBants", uid, ban_end_ts)
    if err then
        return Response(444, err, uid)
    end

    if res then
        -- 通知所有Gate
        context.broadcast_gate("Gate.Kick", uid)
        return Response(0, "OK")
    else
        return Response(444, "Failed", uid)
    end
end

function Console.free_user_ban(uid)
	local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.SetUserBants", uid, 0)
	if err then
		return Response(444, err, uid)
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 触发任务埋点，用于测试任务进度
function Console.trigger_mission(uid, cond_id, params_str, change_cnt)
	cond_id = math.tointeger(cond_id)
	change_cnt = math.tointeger(change_cnt or 1)
	if not cond_id or cond_id <= 0 then
		return Response(444, "Invalid cond_id", string.format("%s %s", tostring(uid), tostring(cond_id)))
	end

	local params = {}
	if params_str and params_str ~= "" then
		local ok, decoded = pcall(json.decode, params_str)
		if not ok or type(decoded) ~= "table" then
			return Response(444, "Invalid params, need json array", params_str)
		end
		params = decoded
	end

	local res, err = context.call_user(uid, "Mission.TriggerCondition", cond_id, params, change_cnt)
	if err then
		return Response(444, err, string.format("%d %d", uid, cond_id))
	end

	if res ~= false then
		return Response(0, "OK")
	else
		return Response(444, "Failed", string.format("%d %d", uid, cond_id))
	end
end

-- ============ 精力系统测试/运营命令 ============

-- 设置角色精力: set_energy <uid> <energy> [role_id](可选, 0/缺省=出战角色)
function Console.set_energy(uid, energy, role_id)
	energy = math.tointeger(energy)
	if not energy or energy < 0 then
		return Response(444, "Invalid energy", string.format("%d %s", uid, tostring(energy)))
	end
	role_id = math.tointeger(role_id) or 0
	local res, err = context.call_user(uid, "Role.GMSetEnergy", energy, role_id)
	if err then
		return Response(444, err, uid)
	end
	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 模拟门票模式开局扣精力: cost_energy <uid> <conf_idx>(GameChapter表id)
function Console.cost_energy(uid, conf_idx)
	conf_idx = math.tointeger(conf_idx)
	if not conf_idx or conf_idx <= 0 then
		return Response(444, "Invalid conf_idx", string.format("%d %s", uid, tostring(conf_idx)))
	end
	local _, err = context.call_user(uid, "Role.CostEnergyForGame", conf_idx)
	if err then
		return Response(444, err, uid)
	end
	return Response(0, "OK")
end

-- 天赏币测试: 造累充数据(分): add_bill_amount <uid> <amount>(如868000=8680元)
function Console.add_bill_amount(uid, amount)
	amount = math.tointeger(amount)
	if not amount or amount <= 0 then
		return Response(444, "Invalid amount", string.format("%d %s", uid, tostring(amount)))
	end
	local res, err = context.call_user(uid, "Bill.GMAddBillAmount", amount)
	if err then
		return Response(444, err, uid)
	end
	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 测试发送 DLC 奖励触发邮件(不做 Steam 拥有校验，也不读写 mgame.steamdlc，仅发给在线玩家方便客户端验收)
-- 用法:
--   U<uid> send_dlc_mail            发送 serverconf.STEAM_CONF.dlc_list 第一项(默认 1000003)
--   U<uid> send_dlc_mail 5885170    按 DLC appid 映射对应 mail_id(如 5463700->1000003, 5885170->1000004)
--   U<uid> send_dlc_mail 1000004    直接按 TriggerEmailTemplateConfig 的 mail_id 发送
--   U<uid> send_dlc_mail all        发送 dlc_list 中配置的全部 DLC 奖励邮件
function Console.send_dlc_mail(uid, target_id)
	uid = math.tointeger(uid)
	if not uid or uid <= 0 then
		return Response(444, "Invalid uid", tostring(uid))
	end

	local DEFAULT_DLC_MAIL_ID = 1000003
	local steam_conf = serverconf and serverconf.STEAM_CONF
	local dlc_list = (steam_conf and type(steam_conf.dlc_list) == "table") and steam_conf.dlc_list or {}

	local mail_ids = {}
	if target_id == nil or tostring(target_id) == "" then
		local first_mail_id = dlc_list[1] and math.tointeger(dlc_list[1].mail_id)
		table.insert(mail_ids, first_mail_id or DEFAULT_DLC_MAIL_ID)
	elseif tostring(target_id):lower() == "all" then
		local seen = {}
		for _, cfg in ipairs(dlc_list) do
			local mid = type(cfg) == "table" and math.tointeger(cfg.mail_id)
			if mid and mid > 0 and not seen[mid] then
				seen[mid] = true
				table.insert(mail_ids, mid)
			end
		end
		if #mail_ids == 0 then
			table.insert(mail_ids, DEFAULT_DLC_MAIL_ID)
		end
	else
		local num_id = math.tointeger(target_id)
		if not num_id or num_id <= 0 then
			return Response(444, "Invalid target_id (use appid, mail_id, or all)", tostring(target_id))
		end
		local matched_mail_id = nil
		for _, cfg in ipairs(dlc_list) do
			if type(cfg) == "table" and math.tointeger(cfg.appid) == num_id then
				matched_mail_id = math.tointeger(cfg.mail_id) or DEFAULT_DLC_MAIL_ID
				break
			end
		end
		table.insert(mail_ids, matched_mail_id or num_id)
	end

	local sent = {}
	for _, mail_id in ipairs(mail_ids) do
		local res, err = context.call_user(uid, "Mail.RecvTriggerMail", mail_id)
		if err then
			return Response(444, tostring(err), { uid = uid, mail_id = mail_id, sent = sent })
		end
		if not res then
			return Response(444, "Mail.RecvTriggerMail failed (check TriggerEmailTemplateConfig / is_active)",
				{ uid = uid, mail_id = mail_id, sent = sent })
		end
		table.insert(sent, mail_id)
	end

	moon.info(string.format("Console.send_dlc_mail ok: uid=%d mail_ids=%s", uid, json.encode(sent)))
	return Response(0, "OK", { uid = uid, mail_ids = sent })
end

-- 往结算队列塞一条带宝箱的伪造结算: push_settle <uid> <box_config_id>
function Console.push_settle(uid, box_config_id)
	box_config_id = math.tointeger(box_config_id)
	if not box_config_id or box_config_id <= 0 then
		return Response(444, "Invalid box_config_id", string.format("%d %s", uid, tostring(box_config_id)))
	end
	local res, err = context.call_user(uid, "User.GMPushTestSettle", box_config_id)
	if err then
		return Response(444, err, uid)
	end
	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 伪造通关章节结算(产出带章节/难度/胜利的战报, 客户端章节解锁验证): gm_pass_chapter <uid> <chapter_id> <difficulty>
-- 塞队列后需 test_settle <uid> 或重新登录消费; 无奖励无排行数据
function Console.gm_pass_chapter(uid, chapter_id, difficulty)
	chapter_id = math.tointeger(chapter_id)
	difficulty = math.tointeger(difficulty)
	if not chapter_id or chapter_id <= 0 or not difficulty or difficulty <= 0 then
		return Response(444, "Invalid params",
			string.format("%d %s %s", uid, tostring(chapter_id), tostring(difficulty)))
	end
	local res, err = context.call_user(uid, "User.GMPassChapter", chapter_id, difficulty)
	if err then
		return Response(444, err, uid)
	end
	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 一键解锁全部章节(直填赛季通过记录, 不走结算): gm_unlock_chapters <uid> [difficulty](缺省5)
-- 客户端重新登录拉赛季数据后生效
function Console.gm_unlock_chapters(uid, difficulty)
	difficulty = math.tointeger(difficulty) or 0
	local res, err = context.call_user(uid, "User.GMUnlockChapters", difficulty)
	if err then
		return Response(444, err, uid)
	end
	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

-- 触发一次结算队列消费(走完整 GameSettle 链路): test_settle <uid>
function Console.test_settle(uid)
    local _, err = context.call_user(uid, "User.NotifyGameSettle")
    if err then
        return Response(444, err, uid)
    end
    return Response(0, "OK")
end

function Console.add_game_mode_ban(game_mode_id)
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.GMAddBanGameMode", game_mode_id)
	if err then
		return Response(444, err, game_mode_id)
	end

	return Response(0, "OK")
end

function Console.remove_game_mode_ban(game_mode_id)
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.GMRemoveBanGameMode", game_mode_id)
	if err then
		return Response(444, err, game_mode_id)
	end

	return Response(0, "OK")
end

function Console.get_game_mode_bans()
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.GMGetBanGameModes")
	if err then
		return Response(444, err)
	end

	return json.encode({ code = 0, banned_modes = res or {} })
end

function Console.set_trade_ban(uid, ban_end_ts)
	ban_end_ts = moon.time() + tonumber(ban_end_ts)
	local res, err = clusterd.call(3999, "trademgr", "Trademgr.GMTradeSetBan", uid, ban_end_ts)
	if err then
		return Response(444, err, uid)
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

function Console.set_auction_ban(uid, ban_end_ts)
	ban_end_ts = moon.time() + tonumber(ban_end_ts)
	local res, err = clusterd.call(3999, "auctionmgr", "Auctionmgr.GMAuctionSetBan", uid, ban_end_ts)
	if err then
		return Response(444, err, uid)
	end

	if res then
		return Response(0, "OK")
	else
		return Response(444, "Failed", uid)
	end
end

function Console.set_chat_ban(uid, duration_sec)
	uid = math.tointeger(uid)
	duration_sec = math.tointeger(duration_sec)
	if not uid or uid <= 0 then
		return Response(444, "Invalid uid", tostring(uid))
	end
	if not duration_sec or duration_sec < 0 then
		return Response(444, "Invalid duration_sec", tostring(duration_sec))
	end
	local ban_chat_ts = duration_sec == 0 and 0 or (moon.time() + duration_sec)
	local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.SetUserChatBants", uid, ban_chat_ts)
	if err then
		return Response(444, tostring(err), { uid = uid, ban_chat_ts = ban_chat_ts })
	end
	if res then
		return Response(0, "OK", { uid = uid, ban_chat_ts = ban_chat_ts })
	end
	return Response(444, "Failed", { uid = uid, ban_chat_ts = ban_chat_ts })
end

function Console.free_chat_ban(uid)
	uid = math.tointeger(uid)
	if not uid or uid <= 0 then
		return Response(444, "Invalid uid", tostring(uid))
	end
	local res, err = clusterd.call(3999, "mailmgr", "Mailmgr.SetUserChatBants", uid, 0)
	if err then
		return Response(444, tostring(err), { uid = uid, ban_chat_ts = 0 })
	end
	if res then
		return Response(0, "OK", { uid = uid, ban_chat_ts = 0 })
	end
	return Response(444, "Failed", { uid = uid, ban_chat_ts = 0 })
end

-- GM强制结束指定房间(解卡死号): 参数为roomid或uid(二选一, 传uid时经uid_roomid定位)
-- 复位语义与卡死房间自愈巡检一致: 玩家收结束通知回房间态, 房间恢复开局前状态
function Console.force_end_room(roomid, uid)
	local rid, u
	if roomid and tonumber(roomid) then
		rid = tonumber(roomid)
	elseif uid and tonumber(uid) then
		u = tonumber(uid)
	else
		return Response(444, "roomid or uid required")
	end
	local res, err = clusterd.call(3999, "roommgr", "Roommgr.GMForceEndRoom", rid, u)
	if err then
		return Response(444, err)
	end
	if res and res.code == 0 then
		return Response(0, "OK", res.roomid)
	end
	return Response(444, res and res.error or "Failed")
end

-- ===== 网关协议日志与流量统计(阶段A/B, 见GATE_LOGGING_PLAN.md) =====
-- 管理链路专用: Console在Game节点的node服务内, 通过moon.call查询本地gate/dgate。
-- 高频收发路径不新增RPC——以下调用仅发生在管理请求时。
-- 命令用法(经hub: S1 gatestat / S1 packetlog ...):
--   gatestat                              查询两个网关的流量统计快照
--   packetlog status                      查询当前模式/过滤开关/容量配置/计数
--   packetlog <gate|dgate|all> <rx|tx|both> <off|summary|full>   设置诊断模式
--   packetlog ping <on|off>               on=打印心跳(排障), off=过滤心跳(默认)
--   packetlog limit <gate|dgate|all> <key> <value>               调整容量配置
--     key: max_records_per_sec | max_bytes_per_sec | max_decode_packet_size | sample_rate
--   packetlog reset                       恢复文件默认配置(模式/过滤/容量, 运行时覆盖失效)
--   限时追踪(阶段C, 见trace_*命令): packetlog all both off 同时清除全部追踪
local DIAG_SERVICES = { { "gate", "Gate" }, { "dgate", "DGate" } }

local function diag_call(servicename, cmd, ...)
    local addr = moon.queryservice(servicename)
    if addr == 0 then
        return nil, string.format("service %s not found on node %d (gate diagnostics only on game node)", servicename, NODEID)
    end
    return moon.call("lua", addr, cmd, ...)
end

-- 诊断模式取值(与GatewayDiagnostics一致)
local DIAG_MODES = { off = true, summary = true, full = true }

-- 容量配置键(与GatewayDiagnostics一致)
local DIAG_LIMIT_KEYS = {
    max_records_per_sec = true,
    max_bytes_per_sec = true,
    max_decode_packet_size = true,
    sample_rate = true,
}

local function diag_targets(action)
    if action == "all" then
        return DIAG_SERVICES
    elseif action == "gate" or action == "dgate" then
        return { { action, action == "gate" and "Gate" or "DGate" } }
    end
    return nil
end

function Console.gatestat(...)
    if select("#", ...) ~= 0 then
        return Response(444, "usage: gatestat (no params)")
    end
    local res = {}
    for _, s in ipairs(DIAG_SERVICES) do
        local stat, err = diag_call(s[1], s[2] .. ".DiagStatus")
        if not stat then
            return Response(444, string.format("gatestat %s failed: %s", s[1], tostring(err)))
        end
        res[s[1]] = stat
    end
    return json.encode(res)
end

function Console.packetlog(...)
    -- 可变参数按子命令校验完整参数数量: 任何更新必须在校验通过后执行
    local args = { ... }
    local n = #args
    local action = tostring(args[1] or "")

    if action == "status" then
        if n ~= 1 then
            return Response(444, "usage: packetlog status (no params)")
        end
        local res = {}
        for _, s in ipairs(DIAG_SERVICES) do
            local stat, err = diag_call(s[1], s[2] .. ".DiagStatus")
            if not stat then
                return Response(444, string.format("packetlog status %s failed: %s", s[1], tostring(err)))
            end
            res[s[1]] = stat
        end
        return json.encode(res)

    elseif action == "reset" then
        if n ~= 1 then
            return Response(444, "usage: packetlog reset (no params)")
        end
        local res = {}
        local all_ok = true
        for _, s in ipairs(DIAG_SERVICES) do
            local ok, err = diag_call(s[1], s[2] .. ".DiagReset")
            if ok then
                res[s[1]] = "ok"
            else
                res[s[1]] = tostring(err)
                all_ok = false
            end
        end
        if all_ok then
            return json.encode({ code = 0, result = res })
        end
        return Response(444, "packetlog reset partial failed", res)

    elseif action == "ping" then
        if n ~= 2 or (args[2] ~= "on" and args[2] ~= "off") then
            return Response(444, "usage: packetlog ping <on|off>")
        end
        local a = args[2]
        local res = {}
        local all_ok = true
        for _, s in ipairs(DIAG_SERVICES) do
            local ok, err = diag_call(s[1], s[2] .. ".DiagSetPingFilter", a)
            if ok then
                res[s[1]] = "ok"
            else
                res[s[1]] = tostring(err)
                all_ok = false
            end
        end
        if all_ok then
            return json.encode({ code = 0, result = res })
        end
        return Response(444, "packetlog ping partial failed", res)

    elseif action == "limit" then
        -- packetlog limit <gate|dgate|all> <key> <value>
        if n ~= 4 then
            return Response(444, "usage: packetlog limit <gate|dgate|all> <key> <value>",
                "keys: max_records_per_sec | max_bytes_per_sec | max_decode_packet_size | sample_rate")
        end
        local targets = diag_targets(tostring(args[2]))
        if not targets then
            return Response(444, "invalid target: " .. tostring(args[2]))
        end
        local key = tostring(args[3])
        if not DIAG_LIMIT_KEYS[key] then
            return Response(444, "invalid limit key: " .. key)
        end
        local value = math.tointeger(args[4])
        if not value or value < 1 then
            return Response(444, "invalid limit value: " .. tostring(args[4]))
        end
        local res = {}
        local all_ok = true
        for _, s in ipairs(targets) do
            local ok, err = diag_call(s[1], s[2] .. ".DiagSetLimit", key, value)
            if ok then
                res[s[1]] = "ok"
            else
                res[s[1]] = tostring(err)
                all_ok = false
            end
        end
        if all_ok then
            return json.encode({ code = 0, result = res })
        end
        return Response(444, "packetlog limit partial failed", res)

    elseif action == "gate" or action == "dgate" or action == "all" then
        -- packetlog <gate|dgate|all> <rx|tx|both> <off|summary|full>
        if n ~= 3 then
            return Response(444, "usage: packetlog <gate|dgate|all> <rx|tx|both> <off|summary|full>")
        end
        local dir, mode = tostring(args[2]), tostring(args[3])
        if dir ~= "rx" and dir ~= "tx" and dir ~= "both" then
            return Response(444, "invalid dir: " .. dir)
        end
        if not DIAG_MODES[mode] then
            return Response(444, "invalid mode: " .. mode)
        end
        local targets = diag_targets(action)
        local res = {}
        local all_ok = true
        for _, s in ipairs(targets) do
            -- 收尾修订1: 模式设置同样以pcall包裹RPC抛错(服务返回false已能处理,
            -- 调用方真正抛出Lua异常时不再中断命令——后续模式与清除照常执行)
            local rpc_ok, ok, err = pcall(diag_call, s[1], s[2] .. ".DiagSetMode", dir, mode)
            if not rpc_ok then
                ok, err = false, "DiagSetMode RPC error: " .. tostring(ok)
            end
            if ok then
                res[s[1]] = "ok"
            else
                res[s[1]] = tostring(err)
                all_ok = false
            end
        end
        -- 一键止损(阶段C): packetlog all both off 同时清除两个网关全部追踪。
        -- 复核修订1: 清除结果如实纳入回执——失败/服务缺失/RPC异常计入部分失败
        -- (444), 成功侧携带清除数量; 每个服务独立处理, 某次失败继续尝试其他操作
        if action == "all" and dir == "both" and mode == "off" then
            for _, s in ipairs(DIAG_SERVICES) do
                local okrpc, okc, cleared = pcall(diag_call, s[1], s[2] .. ".TraceClear")
                if okrpc and okc == true then
                    res[s[1] .. "_traces_cleared"] = cleared or 0
                elseif okrpc and okc == nil then
                    res[s[1] .. "_trace_clear_error"] = tostring(cleared)
                    all_ok = false
                elseif okrpc then
                    res[s[1] .. "_trace_clear_error"] = tostring(cleared)
                    all_ok = false
                else
                    res[s[1] .. "_trace_clear_error"] = "rpc error: " .. tostring(okc)
                    all_ok = false
                end
            end
        end
        if all_ok then
            return json.encode({ code = 0, result = res })
        end
        return Response(444, "packetlog set partial failed", res)

    else
        return Response(444, "unknown action: " .. action,
            "usage: packetlog status | reset | ping <on|off> | limit <target> <key> <value> | <target> <rx|tx|both> <off|summary|full> | trace_user/trace_ds/trace_clear ...")
    end
end

-- ===== 限时追踪(阶段C, 见GATE_LOGGING_PLAN.md): 指定玩家及DS实例双向协议追踪 =====
-- 追踪独立于packetlog模式(普通协议日志off时仍可独立开启), 输出INFO级摘要行
-- (带[trace]标识); 追踪预算/采样/字节短路状态与普通诊断完全独立。
-- 权限沿用hub管理入口(S1前缀), 不新增公网监听。命令仅作用于本节点服务。
-- 玩家按本节点绑定UID追踪(兼容断线重登/顶号); DS按dsid绑定具体连接实例
-- (net_id不符不命中, 防同房间下一局串线)。到期立即停止输出。
-- trace_parse_id: 目标ID(uid/dsid)须为正整数
local function trace_parse_id(str, what)
    local v = math.tointeger(str)
    if not v or v < 1 then
        return nil, string.format("invalid %s: %s", what, tostring(str))
    end
    return v
end

-- trace_parse_sec: 秒数须为正整数(缺省nil走服务端default_sec=600, 上限1800)
local function trace_parse_sec(str)
    local v = math.tointeger(str)
    if not v or v < 1 then
        return nil, "invalid seconds: " .. tostring(str)
    end
    return v
end

function Console.trace_user(...)
    local args = { ... }
    local n = #args
    if n ~= 1 and n ~= 2 then
        return Response(444, "usage: trace_user <uid> [seconds]")
    end
    local uid, err = trace_parse_id(args[1], "uid")
    if not uid then
        return Response(444, err)
    end
    local sec
    if n == 2 then
        sec, err = trace_parse_sec(args[2])
        if not sec then
            return Response(444, err)
        end
    end
    local ok, info = diag_call("gate", "Gate.TraceUser", uid, sec)
    if ok then
        return json.encode({ code = 0, gate = info })
    end
    return Response(444, "trace_user failed: " .. tostring(info))
end

function Console.trace_user_stop(...)
    local args = { ... }
    if #args ~= 1 then
        return Response(444, "usage: trace_user_stop <uid>")
    end
    local uid, err = trace_parse_id(args[1], "uid")
    if not uid then
        return Response(444, err)
    end
    local ok, info = diag_call("gate", "Gate.TraceUserStop", uid)
    if ok then
        return json.encode({ code = 0, gate = info })
    end
    return Response(444, "trace_user_stop failed: " .. tostring(info))
end

function Console.trace_user_list(...)
    if select("#", ...) ~= 0 then
        return Response(444, "usage: trace_user_list (no params)")
    end
    local res, err = diag_call("gate", "Gate.TraceUserList")
    if not res then
        return Response(444, "trace_user_list failed: " .. tostring(err))
    end
    return json.encode(res)
end

function Console.trace_ds(...)
    local args = { ... }
    local n = #args
    if n ~= 1 and n ~= 2 then
        return Response(444, "usage: trace_ds <dsid> [seconds]")
    end
    local dsid, err = trace_parse_id(args[1], "dsid")
    if not dsid then
        return Response(444, err)
    end
    local sec
    if n == 2 then
        sec, err = trace_parse_sec(args[2])
        if not sec then
            return Response(444, err)
        end
    end
    local ok, info = diag_call("dgate", "DGate.TraceDS", dsid, sec)
    if ok then
        return json.encode({ code = 0, dgate = info })
    end
    return Response(444, "trace_ds failed: " .. tostring(info))
end

function Console.trace_ds_stop(...)
    local args = { ... }
    if #args ~= 1 then
        return Response(444, "usage: trace_ds_stop <dsid>")
    end
    local dsid, err = trace_parse_id(args[1], "dsid")
    if not dsid then
        return Response(444, err)
    end
    local ok, info = diag_call("dgate", "DGate.TraceDSStop", dsid)
    if ok then
        return json.encode({ code = 0, dgate = info })
    end
    return Response(444, "trace_ds_stop failed: " .. tostring(info))
end

function Console.trace_ds_list(...)
    if select("#", ...) ~= 0 then
        return Response(444, "usage: trace_ds_list (no params)")
    end
    local res, err = diag_call("dgate", "DGate.TraceDSList")
    if not res then
        return Response(444, "trace_ds_list failed: " .. tostring(err))
    end
    return json.encode(res)
end

function Console.trace_clear(...)
    if select("#", ...) ~= 0 then
        return Response(444, "usage: trace_clear (no params)")
    end
    -- 复核修订1: 如实区分成功清零(含数量)/服务缺失/失败返回及RPC异常;
    -- 每个服务独立处理, 某次失败继续尝试另一个网关
    local res = {}
    local all_ok = true
    for _, s in ipairs(DIAG_SERVICES) do
        local okrpc, ok, cleared = pcall(diag_call, s[1], s[2] .. ".TraceClear")
        if okrpc and ok == true then
            res[s[1]] = { traces_cleared = cleared or 0 }
        elseif okrpc and ok == nil then
            res[s[1]] = tostring(cleared)
            all_ok = false
        elseif okrpc then
            res[s[1]] = tostring(cleared)
            all_ok = false
        else
            res[s[1]] = "rpc error: " .. tostring(ok)
            all_ok = false
        end
    end
    if all_ok then
        return json.encode({ code = 0, result = res })
    end
    return Response(444, "trace_clear partial failed", res)
end

function Console.pvpve_switch(state_str)
    local s = string.lower(tostring(state_str or ""))
    local enable
    if s == "on" or s == "true" or s == "1" then
        enable = true
    elseif s == "off" or s == "false" or s == "0" then
        enable = false
    else
        return Response(444, "usage: pvpve_switch <on|off>")
    end
    local ok_m, err_m = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.SetRuntimeConfig", "pvpve_enabled", enable)
    local rm_cmd = enable and "Roommgr.GMRemoveBanGameMode" or "Roommgr.GMAddBanGameMode"
    local ok_r, err_r = clusterd.call(3999, "roommgr", rm_cmd, 6)
    return json.encode({
        code = (ok_m and ok_r) and 0 or -1,
        pvpve_enabled = enable,
        matchmgr = ok_m and "ok" or tostring(err_m),
        roommgr = ok_r and "ok" or tostring(err_r),
    })
end

function Console.pvpve_cfg(key, val_str)
    if not key or key == "" or val_str == nil then
        return Response(444, "usage: pvpve_cfg <key> <value>")
    end
    local v
    local low = string.lower(tostring(val_str))
    if low == "true" or low == "on" then
        v = true
    elseif low == "false" or low == "off" then
        v = false
    elseif tonumber(val_str) ~= nil then
        v = tonumber(val_str)
    else
        v = tostring(val_str)
    end
    local ok, err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.SetRuntimeConfig", tostring(key), v)
    if ok then
        return json.encode({ code = 0, key = key, value = v })
    end
    return Response(444, "pvpve_cfg failed: " .. tostring(err))
end

function Console.pvpve_status()
    local res, err = clusterd.call(3999, "pvpvematchmgr", "PVPVEMatchMgr.GetRuntimeStatus")
    if not res then
        return Response(444, "pvpve_status failed: " .. tostring(err))
    end
    return json.encode({ code = 0, data = res })
end

-- 宗门后台 GM 工具
function Console.guild_search(keyword, page, page_size)
    page = math.tointeger(page) or 1
    page_size = math.tointeger(page_size) or 20
    local res, err = clusterd.call(3999, "guildmgr", "GuildMgr.SearchGuilds", tostring(keyword or ""), page, page_size)
    if err or not res then
        return Response(444, "guild_search failed: " .. tostring(err))
    end
    return json.encode({ code = 0, data = res })
end

function Console.guild_info(guild_id)
    guild_id = math.tointeger(guild_id)
    if not guild_id or guild_id <= 0 then
        return Response(444, "Invalid guild_id", tostring(guild_id))
    end
    local loc, err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if err or type(loc) ~= "table" or loc.code ~= 0 or not loc.guild_node or not loc.addr_guild then
        return Response(444, "guild not loaded: " .. tostring(err or (loc and loc.code)), tostring(guild_id))
    end
    local detail, derr = clusterd.call(loc.guild_node, loc.addr_guild, "Guild.AdminGetDetail")
    if derr or not detail or detail.code ~= 0 then
        return Response(444, "guild_info failed: " .. tostring(derr or (detail and detail.code)), tostring(guild_id))
    end
    return json.encode({ code = 0, data = detail })
end

function Console.guild_force_rename(guild_id)
    guild_id = math.tointeger(guild_id)
    if not guild_id or guild_id <= 0 then
        return Response(444, "Invalid guild_id", tostring(guild_id))
    end
    local loc, err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if err or type(loc) ~= "table" or loc.code ~= 0 or not loc.guild_node or not loc.addr_guild then
        return Response(444, "guild not loaded: " .. tostring(err or (loc and loc.code)), tostring(guild_id))
    end
    local res, rerr = clusterd.call(loc.guild_node, loc.addr_guild, "Guild.ForceRename")
    if rerr or not res or res.code ~= 0 then
        return Response(444, "force_rename failed: " .. tostring(rerr or (res and res.code)), tostring(guild_id))
    end
    return Response(0, res.new_name or "OK", tostring(guild_id))
end

function Console.guild_add_fund(guild_id, amount)
    guild_id = math.tointeger(guild_id)
    amount = math.tointeger(amount)
    if not guild_id or guild_id <= 0 or not amount or amount == 0 then
        return Response(444, "usage: guild_add_fund <guild_id> <amount>")
    end
    local loc, err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if err or type(loc) ~= "table" or loc.code ~= 0 or not loc.guild_node or not loc.addr_guild then
        return Response(444, "guild not loaded: " .. tostring(err or (loc and loc.code)), tostring(guild_id))
    end
    local res, ferr = clusterd.call(loc.guild_node, loc.addr_guild, "Guild.AdminAddFund", amount)
    if ferr or not res or res.code ~= 0 then
        return Response(444, "guild_add_fund failed: " .. tostring(ferr or (res and res.code)), tostring(guild_id))
    end
    return Response(0, string.format("OK new_fund=%d", res.new_fund or 0), string.format("%d %d", guild_id, amount))
end

-- 灵宠后台 GM 工具：向指定玩家发放 V2 标准灵宠（含完整阴寿、品阶、性格与存档同步）
function Console.ghost_add(uid, config_id)
    uid = math.tointeger(uid)
    config_id = math.tointeger(config_id)
    if not uid or uid <= 0 or not config_id or config_id <= 0 then
        return Response(444, "usage: ghost_add <uid> <config_id>")
    end
    local res, err = context.call_user(uid, "Ghost.GmAddGhost", config_id)
    if err or type(res) ~= "table" or not res.ok then
        return Response(444, tostring(err or (res and res.error) or "Failed"), string.format("%d %d", uid, config_id))
    end
    return Response(0, string.format("OK uniqid=%s", tostring(res.uniqid or 0)), string.format("%d %d", uid, config_id))
end

function Console.guild_add_exp(guild_id, amount)
    guild_id = math.tointeger(guild_id)
    amount = math.tointeger(amount)
    if not guild_id or guild_id <= 0 or not amount or amount <= 0 then
        return Response(444, "usage: guild_add_exp <guild_id> <amount>")
    end
    local loc, err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if err or type(loc) ~= "table" or loc.code ~= 0 or not loc.guild_node or not loc.addr_guild then
        return Response(444, "guild not loaded: " .. tostring(err or (loc and loc.code)), tostring(guild_id))
    end
    local res, eerr = clusterd.call(loc.guild_node, loc.addr_guild, "Guild.AdminAddExp", amount)
    if eerr or not res or res.code ~= 0 then
        return Response(444, "guild_add_exp failed: " .. tostring(eerr or (res and res.code)), tostring(guild_id))
    end
    return Response(0, string.format("OK level=%d exp=%d", res.level or 1, res.exp or 0), string.format("%d %d", guild_id, amount))
end

function Console.guild_add_activeness(guild_id, amount)
    guild_id = math.tointeger(guild_id)
    amount = math.tointeger(amount)
    if not guild_id or guild_id <= 0 or not amount or amount == 0 then
        return Response(444, "usage: guild_add_activeness <guild_id> <amount>")
    end
    local loc, err = clusterd.call(3999, "guildmgr", "GuildMgr.GetGuildNodeAndAddr", guild_id)
    if err or type(loc) ~= "table" or loc.code ~= 0 or not loc.guild_node or not loc.addr_guild then
        return Response(444, "guild not loaded: " .. tostring(err or (loc and loc.code)), tostring(guild_id))
    end
    local res, aerr = clusterd.call(loc.guild_node, loc.addr_guild, "Guild.AdminAddActiveness", amount)
    if aerr or not res or res.code ~= 0 then
        return Response(444, "guild_add_activeness failed: " .. tostring(aerr or (res and res.code)), tostring(guild_id))
    end
    return Response(0, string.format("OK week_activeness=%d", res.week_activeness or 0), string.format("%d %d", guild_id, amount))
end

function Console.add_role_exp(uid, add_exp, role_id)
    uid = math.tointeger(uid)
    add_exp = math.tointeger(add_exp)
    role_id = math.tointeger(role_id) or 0
    if not uid or uid <= 0 or not add_exp or add_exp <= 0 then
        return Response(444, "usage: add_role_exp <uid> <add_exp> [role_id]")
    end
    local res, err = context.call_user(uid, "Role.GMAddRoleExp", role_id, add_exp)
    if err or type(res) ~= "table" or not res.ok then
        return Response(444, tostring(err or (res and res.error) or "Failed"), string.format("%d %d %d", uid, add_exp, role_id))
    end
    return Response(0, string.format("OK role=%s new_exp=%s", tostring(res.role_id or 0), tostring(res.new_exp or 0)), string.format("%d %d %d", uid, add_exp, role_id))
end

function Console.set_safebox_tier(uid, tier, days)
    uid = math.tointeger(uid)
    tier = math.tointeger(tier)
    days = math.tointeger(days) or 30
    if not uid or uid <= 0 or tier == nil or tier < 0 or tier > 2 then
        return Response(444, "usage: set_safebox_tier <uid> <0|1|2> [days]")
    end
    local res, err = context.call_user(uid, "PvpveMatch.GMSetSafeboxTier", tier, days)
    if err or type(res) ~= "table" or not res.ok then
        return Response(444, tostring(err or (res and res.error) or "Failed"), string.format("%d %d %d", uid, tier, days))
    end
    return Response(0, string.format("OK tier=%d expire_ts=%d", res.tier or 0, res.expire_ts or 0), string.format("%d %d %d", uid, tier, days))
end

return Console

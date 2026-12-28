local common = require "common"
local Database = common.Database
local GuildDef = require("common.def.GuildDef")
local GuildEnum = require("common.Enum.GuildEnum")

---@type guild_context
local context = ...
local scripts = context.scripts

local MAX_RECORDS = 100

---@class GuildRecord
local GuildRecord = {}

function GuildRecord.Init()
    return true
end

function GuildRecord.Start()
    return true
end

--- 添加一条宗门动态日志（内存保留最新 100 条 + 异步写入 mlog.guild_op_log）
---@param record_type integer
---@param op_uid? integer
---@param op_name? string
---@param target_uid? integer
---@param target_name? string
---@param param1? integer
---@param param2? integer
---@param detail? string
function GuildRecord.AddRecord(record_type, op_uid, op_name, target_uid, target_name, param1, param2, detail)
    local guild_record = scripts.GuildModel.MutGetGuildRecordDB()
    if not guild_record then
        return
    end
    guild_record.record_list = guild_record.record_list or {}
    local rec = GuildDef.newPBGuildRecordInfo()
    rec.record_type = record_type or 0
    rec.op_uid = op_uid or 0
    rec.op_name = op_name or ""
    rec.target_uid = target_uid or 0
    rec.target_name = target_name or ""
    rec.param1 = param1 or 0
    rec.param2 = param2 or 0
    rec.detail = detail or ""
    rec.record_time = os.time()

    if #guild_record.record_list >= MAX_RECORDS then
        table.remove(guild_record.record_list, 1)
    end
    guild_record.record_list[#guild_record.record_list + 1] = rec

    if context.addr_db_game and context.addr_db_game > 0 then
        Database.insert_guild_op_log(
            context.addr_db_game,
            context.guild_id,
            rec.op_uid,
            rec.target_uid,
            rec.record_type,
            rec.detail
        )
    end
end

-- 兼容旧调用签名
function GuildRecord.MemberJoin(uid, nickname)
    GuildRecord.AddRecord(GuildEnum.EGuildRecordType.eRT_Join, uid, nickname or "", uid, nickname or "")
end

function GuildRecord.MemberQuit(uid, nickname)
    GuildRecord.AddRecord(GuildEnum.EGuildRecordType.eRT_Quit, uid, nickname or "", uid, nickname or "")
end

function GuildRecord.ExpelQuit(op_uid, target_uid, op_name, target_name)
    GuildRecord.AddRecord(GuildEnum.EGuildRecordType.eRT_Expel, op_uid, op_name or "", target_uid, target_name or "")
end

--- 分页获取最新动态记录（倒序）
---@param page? integer
---@param page_size? integer
---@return table, integer
function GuildRecord.GetRecords(page, page_size)
    local guild_record = scripts.GuildModel.GetGuildRecordDB()
    local list = (guild_record and guild_record.record_list) or {}
    local total = #list
    page = math.max(1, tonumber(page) or 1)
    page_size = math.max(1, math.min(50, tonumber(page_size) or 20))
    local start_offset = (page - 1) * page_size
    local out = {}
    for i = total - start_offset, math.max(1, total - start_offset - page_size + 1), -1 do
        out[#out + 1] = list[i]
    end
    return out, total
end

return GuildRecord

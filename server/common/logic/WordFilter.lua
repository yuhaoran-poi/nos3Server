--- 统一敏感词过滤与宗门字符白名单校验模块 (V4.0)
--- 服务于建宗、改名、换徽字、宗门公告及 [宗门] 聊天频道
---@class WordFilter
local WordFilter = {}

-- 基础内置词库（可后续热更扩展为配置表）
local DEFAULT_WORDS = {
    "违规宗门",
    "违规昵称",
    "官方客服",
    "系统管理员",
    "GM管理员",
}

local trie_root = {}

local function utf8_chars(str)
    local chars = {}
    if type(str) ~= "string" or not utf8.len(str) then
        return chars
    end
    for _, code in utf8.codes(str) do
        chars[#chars + 1] = { code = code, ch = utf8.char(code) }
    end
    return chars
end

local function insert_word(word)
    local node = trie_root
    for _, code in utf8.codes(word) do
        local key = string.lower(utf8.char(code))
        if not node[key] then
            node[key] = {}
        end
        node = node[key]
    end
    node.__end = true
end

function WordFilter.Init(extra_words)
    trie_root = {}
    for _, w in ipairs(DEFAULT_WORDS) do
        insert_word(w)
    end
    if type(extra_words) == "table" then
        for _, w in ipairs(extra_words) do
            if type(w) == "string" and w ~= "" then
                insert_word(w)
            end
        end
    end
end

WordFilter.Init()

--- 是否包含敏感词
---@param text string
---@return boolean
function WordFilter.ContainsSensitive(text)
    if type(text) ~= "string" or text == "" then
        return false
    end
    local chars = utf8_chars(text)
    local n = #chars
    for i = 1, n do
        local node = trie_root
        for j = i, n do
            local key = string.lower(chars[j].ch)
            node = node[key]
            if not node then
                break
            end
            if node.__end then
                return true
            end
        end
    end
    return false
end

local function is_cjk(code)
    return code >= 0x4E00 and code <= 0x9FFF
end

local function is_ascii_alnum(code)
    return (code >= 0x30 and code <= 0x39)
        or (code >= 0x41 and code <= 0x5A)
        or (code >= 0x61 and code <= 0x7A)
end

--- 校验宗门名：2-8 UTF-8字符，仅中文/英文字母/数字，禁保留前缀与敏感词
---@param name string
---@param min_len? integer
---@param max_len? integer
---@param reserve_prefix? string
---@return boolean, string
function WordFilter.ValidateGuildName(name, min_len, max_len, reserve_prefix)
    min_len = min_len or 2
    max_len = max_len or 8
    reserve_prefix = reserve_prefix or "违规宗门"
    if type(name) ~= "string" then
        return false, "invalid_type"
    end
    local len = utf8.len(name)
    if not len or len < min_len or len > max_len then
        return false, "invalid_length"
    end
    if reserve_prefix ~= "" and string.sub(name, 1, #reserve_prefix) == reserve_prefix then
        return false, "reserved_prefix"
    end
    for _, code in utf8.codes(name) do
        if not (is_cjk(code) or is_ascii_alnum(code)) then
            return false, "invalid_char"
        end
    end
    if WordFilter.ContainsSensitive(name) then
        return false, "sensitive"
    end
    return true, ""
end

--- 校验宗徽字：恰好 1 个常用汉字 (U+4E00-U+9FFF) 且非敏感词
---@param badge_char string
---@return boolean, string
function WordFilter.ValidateBadgeChar(badge_char)
    if type(badge_char) ~= "string" then
        return false, "invalid_type"
    end
    local len = utf8.len(badge_char)
    if len ~= 1 then
        return false, "invalid_length"
    end
    local code = utf8.codepoint(badge_char, 1)
    if not code or not is_cjk(code) then
        return false, "invalid_char"
    end
    if WordFilter.ContainsSensitive(badge_char) then
        return false, "sensitive"
    end
    return true, ""
end

--- 校验宗门公告：长度 <= max_len (默认60字) 且无敏感词
---@param notice string
---@param max_len? integer
---@return boolean, string
function WordFilter.ValidateNotice(notice, max_len)
    max_len = max_len or 60
    if type(notice) ~= "string" then
        return false, "invalid_type"
    end
    local len = utf8.len(notice)
    if not len or len > max_len then
        return false, "invalid_length"
    end
    if notice ~= "" and WordFilter.ContainsSensitive(notice) then
        return false, "sensitive"
    end
    return true, ""
end

return WordFilter

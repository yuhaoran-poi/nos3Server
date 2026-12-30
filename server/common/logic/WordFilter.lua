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

local BLACKLIST_FILES = {
    "01_political.txt",
    "02_porn.txt",
    "03_abuse.txt",
    "04_illegal_violence.txt",
}

local WHITELIST_FILE = "Whitelist.txt"
local MIN_WORD_LEN = 2

local trie_root = {}
local whitelist_root = {}

local function is_ignorable_code(code)
    -- 空白、ASCII 标点、常见中文全角标点与零宽字符
    if code == 0x09 or code == 0x0A or code == 0x0B or code == 0x0C or code == 0x0D or code == 0x20 then
        return true
    end
    if (code >= 0x21 and code <= 0x2F)
        or (code >= 0x3A and code <= 0x40)
        or (code >= 0x5B and code <= 0x60)
        or (code >= 0x7B and code <= 0x7E) then
        return true
    end
    return code == 0x00A0 -- NBSP
        or code == 0x200B -- Zero-width space
        or code == 0x200C -- Zero-width non-joiner
        or code == 0x200D -- Zero-width joiner
        or code == 0xFEFF -- BOM / ZWNBSP
        or code == 0x3000 -- Ideographic space
        or code == 0x3001 -- 、
        or code == 0x3002 -- 。
        or code == 0x300A -- 《
        or code == 0x300B -- 》
        or code == 0x3010 -- 【
        or code == 0x3011 -- 】
        or code == 0x2018 -- ‘
        or code == 0x2019 -- ’
        or code == 0x201C -- “
        or code == 0x201D -- ”
        or code == 0x2014 -- —
        or code == 0x2026 -- …
        or code == 0xFF01 -- ！
        or code == 0xFF08 -- （
        or code == 0xFF09 -- ）
        or code == 0xFF0C -- ，
        or code == 0xFF0E -- ．
        or code == 0xFF1A -- ：
        or code == 0xFF1B -- ；
        or code == 0xFF1F -- ？
        or code == 0xFF5E -- ～
end

local function utf8_chars(str)
    local chars = {}
    if type(str) ~= "string" or not utf8.len(str) then
        return chars
    end
    for _, code in utf8.codes(str) do
        chars[#chars + 1] = { code = code, ch = string.lower(utf8.char(code)) }
    end
    return chars
end

local function strip_bom_and_trim(line)
    if type(line) ~= "string" then
        return ""
    end
    if string.sub(line, 1, 3) == "\xEF\xBB\xBF" then
        line = string.sub(line, 4)
    end
    line = string.gsub(line, "\r$", "")
    return line:match("^%s*(.-)%s*$") or ""
end

local function normalize_word(raw_word)
    local trimmed = strip_bom_and_trim(raw_word)
    if trimmed == "" or string.sub(trimmed, 1, 1) == "#" or string.sub(trimmed, 1, 2) == "//" then
        return ""
    end
    if not utf8.len(trimmed) then
        return ""
    end
    local buf = {}
    for _, code in utf8.codes(trimmed) do
        if not is_ignorable_code(code) then
            buf[#buf + 1] = string.lower(utf8.char(code))
        end
    end
    return table.concat(buf)
end

local function insert_word_to_trie(root, word)
    local norm = normalize_word(word)
    if norm == "" then
        return
    end
    local node = root
    for _, code in utf8.codes(norm) do
        local key = string.lower(utf8.char(code))
        if not node[key] then
            node[key] = {}
        end
        node = node[key]
    end
    node.__end = true
end

local function probe_lexicon_dir()
    local candidates = {
        "static/lexicons",
        "server/static/lexicons",
    }
    if debug and debug.getinfo then
        local info = debug.getinfo(1, "S")
        local src = info and info.source or ""
        if string.sub(src, 1, 1) == "@" then
            local dir = string.sub(src, 2):match("^(.*)[/\\][^/\\]+$")
            if dir then
                candidates[#candidates + 1] = dir .. "/../../static/lexicons"
            end
        end
    end
    for _, d in ipairs(candidates) do
        local f = io.open(d .. "/" .. WHITELIST_FILE, "r")
        if f then
            f:close()
            return d
        end
        local f2 = io.open(d .. "/" .. BLACKLIST_FILES[1], "r")
        if f2 then
            f2:close()
            return d
        end
    end
    return nil
end

local function load_lexicons_from_dir(dir_path)
    dir_path = dir_path or probe_lexicon_dir()
    if not dir_path then
        return
    end
    local wf = io.open(dir_path .. "/" .. WHITELIST_FILE, "r")
    if wf then
        for line in wf:lines() do
            local norm = normalize_word(line)
            if norm ~= "" then
                insert_word_to_trie(whitelist_root, norm)
            end
        end
        wf:close()
    end
    local seen = {}
    for _, fname in ipairs(BLACKLIST_FILES) do
        local bf = io.open(dir_path .. "/" .. fname, "r")
        if bf then
            for line in bf:lines() do
                local trimmed = strip_bom_and_trim(line)
                if trimmed ~= ""
                    and string.sub(trimmed, 1, 1) ~= "#"
                    and string.sub(trimmed, 1, 2) ~= "//"
                    and not string.find(trimmed, "+", 1, true)
                    and not string.find(trimmed, "|", 1, true) then
                    local norm = normalize_word(trimmed)
                    local nlen = utf8.len(norm)
                    if nlen and nlen >= MIN_WORD_LEN and not seen[norm] then
                        seen[norm] = true
                        insert_word_to_trie(trie_root, norm)
                    end
                end
            end
            bf:close()
        end
    end
end

function WordFilter.Init(extra_words, extra_whitelist, lexicon_dir)
    trie_root = {}
    whitelist_root = {}
    for _, w in ipairs(DEFAULT_WORDS) do
        insert_word_to_trie(trie_root, w)
    end
    load_lexicons_from_dir(lexicon_dir)
    if type(extra_words) == "table" then
        for _, w in ipairs(extra_words) do
            if type(w) == "string" and w ~= "" then
                local norm = normalize_word(w)
                local nlen = utf8.len(norm)
                if nlen and nlen >= MIN_WORD_LEN then
                    insert_word_to_trie(trie_root, norm)
                end
            end
        end
    end
    if type(extra_whitelist) == "table" then
        for _, w in ipairs(extra_whitelist) do
            if type(w) == "string" and w ~= "" then
                insert_word_to_trie(whitelist_root, w)
            end
        end
    end
end

WordFilter.Init()

local function find_longest_match_end(root, chars, start_idx)
    local first = chars[start_idx]
    local initial = first and root[first.ch]
    if not initial then
        return nil
    end
    local active = { initial }
    local longest_end = initial.__end and start_idx or nil
    local n = #chars
    for idx = start_idx + 1, n do
        local c = chars[idx]
        local ignorable = is_ignorable_code(c.code)
        local next_nodes = {}
        local seen = {}
        for _, cur in ipairs(active) do
            local child = cur[c.ch]
            if child then
                if not seen[child] then
                    seen[child] = true
                    next_nodes[#next_nodes + 1] = child
                end
                if child.__end then
                    longest_end = idx
                end
            end
            if ignorable and not seen[cur] then
                seen[cur] = true
                next_nodes[#next_nodes + 1] = cur
            end
        end
        if #next_nodes == 0 then
            break
        end
        active = next_nodes
    end
    return longest_end
end

local function collect_whitelist_ranges(chars)
    local ranges = {}
    if not next(whitelist_root) then
        return ranges
    end
    local n = #chars
    for i = 1, n do
        local end_idx = find_longest_match_end(whitelist_root, chars, i)
        if end_idx then
            ranges[#ranges + 1] = { i, end_idx }
        end
    end
    return ranges
end

local function is_covered_by_whitelist(match_start, match_end, ranges)
    for _, r in ipairs(ranges) do
        if match_start >= r[1] and match_end <= r[2] then
            return true
        end
    end
    return false
end

--- 是否包含敏感词（跳过空白/标点/零宽干扰符，支持白名单豁免）
---@param text string
---@return boolean
function WordFilter.ContainsSensitive(text)
    if type(text) ~= "string" or text == "" then
        return false
    end
    local chars = utf8_chars(text)
    local n = #chars
    if n == 0 then
        return false
    end
    local whitelist_ranges = collect_whitelist_ranges(chars)
    for i = 1, n do
        local end_idx = find_longest_match_end(trie_root, chars, i)
        if end_idx and not is_covered_by_whitelist(i, end_idx, whitelist_ranges) then
            return true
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

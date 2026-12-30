-- 斗灵台 2.0 3v3「6×4 乾坤诡袋」纯 Lua 确定性求解与校验内核
-- 零外部依赖(无 moon/redis/io), 可独立热更与离线校验
-- 对应表: GhostArenaPiece (59件/13配方), GhostArenaAffix (21条), GhostArenaBot (24套)
-- 全部属性采用官方角色面板中文语义:
--   防御力(def_flat) / 固定破甲(armor_piercing) / 护甲穿透(armor_ignore)
--   攻击暴击率(crit_prob) / 攻击爆伤(crit_dmg) / 暴击抗性(crit_res) / 暴伤减免(crit_dmg_res)
--   全属性攻击(wx_atk) / 全属性防御(wx_def) / 全伤害加成(final_pct) / 受到伤害(taken_pct)
--   敌方受到伤害(taken_enemy_pct) / 半血斩杀(exec_pct) / 移动速率(speed_pct) / 生命回复(hp_regen_pm)

local ok_json, json = pcall(require, "json")
local GhostArenaSim = {}

GhostArenaSim.ROWS = 4
GhostArenaSim.COLS = 6
GhostArenaSim.MAX_SQUAD = 3
GhostArenaSim.MAX_SLOTS = 6

-- 默认解锁中央 12 格: row 0..2, col 1..4
-- bit = row * 6 + col -> r0(1..4)=30, r1(7..10)=1920, r2(13..16)=122880 -> sum = 124830
GhostArenaSim.DEFAULT_INIT_MASK = 124830

-- 中央 2 格「天枢阵眼格」: (1,2)=bit 8, (1,3)=bit 9 -> 压中物件属性+15%, 主动法宝冷却-15%
GhostArenaSim.ZHENYAN_MASK = (1 << 8) | (1 << 9)

-- 四象外圈灵位 (全部置于初始未解锁外圈格; DEFAULT_INIT_MASK=124830 中 bits 6/11/19/22 均为 0)
GhostArenaSim.SIXIANG_CELLS = {
    { key = "qinglong", r = 1, c = 0, bit = (1 << 6) },  -- 青龙位: 全队固定破甲+25
    { key = "baihu",    r = 1, c = 5, bit = (1 << 11) }, -- 白虎位: 全队攻击爆伤+20%
    { key = "xuanwu",   r = 3, c = 1, bit = (1 << 19) }, -- 玄武位: 全队开场护盾+10%
    { key = "zhuque",   r = 3, c = 4, bit = (1 << 22) }, -- 朱雀位: 主动法宝初始冷却-0.6s
}

-- 诅咒件业障死灰 ID
GhostArenaSim.CURSE_ASH_ID = 1099

-- 事件帧类型 (对齐 PBArenaReplayFrame.ev_type 1..11)
GhostArenaSim.EV = {
    ATTACK   = 1,
    SKILL    = 2,
    SHIELD   = 3,
    HEAL     = 4,
    THUNDER  = 6,
    CC       = 8,
    REVIVE   = 9,
    DEATH    = 10,
    FRENZY   = 11,
}

-- 6 大流派枚举 (与 GhostArenaPiece.school 一致)
GhostArenaSim.SCHOOL = {
    PIERCE   = 1, -- 凶煞穿骨
    EXEC     = 2, -- 泣血斩杀
    ARMOR    = 3, -- 压棺玄甲
    REVIVE   = 4, -- 还魂续命
    WUXING   = 5, -- 五行诡阵
    TALISMAN = 6, -- 天师法阵 (全部道门法宝双标签)
    MARKET   = 7, -- 鬼市奇物
    CURSE    = 8, -- 阴煞诅咒
}

-- 基础宠物白值兜底表 (15/15 严格对齐 GhostInfo.lua 的 race_type 与 elem_type; elem: 1金/2木/3水/4火/5土/6天雷)
local SPECIES_BASE = {
    [1017000] = { hp = 2600, atk = 400, def = 90,  spd = 10500, wx_atk = 105, wx_def = 85,  race = 1,  elem = 3 }, -- 旗袍女鬼
    [1017001] = { hp = 3200, atk = 380, def = 120, spd = 9500,  wx_atk = 90,  wx_def = 85,  race = 2,  elem = 5 }, -- 变异村民
    [1017002] = { hp = 2900, atk = 350, def = 105, spd = 9200,  wx_atk = 85,  wx_def = 80,  race = 2,  elem = 3 }, -- 腐尸
    [1017003] = { hp = 3100, atk = 420, def = 110, spd = 10800, wx_atk = 110, wx_def = 95,  race = 1,  elem = 1 }, -- 撞魂鬼
    [1017004] = { hp = 3000, atk = 440, def = 105, spd = 11200, wx_atk = 115, wx_def = 90,  race = 1,  elem = 2 }, -- 吊死鬼
    [1017005] = { hp = 3400, atk = 390, def = 150, spd = 9800,  wx_atk = 100, wx_def = 115, race = 5,  elem = 4 }, -- 纸人
    [1017006] = { hp = 4400, atk = 530, def = 165, spd = 10800, wx_atk = 140, wx_def = 110, race = 10, elem = 4 }, -- 暴脾鬼
    [1017007] = { hp = 3600, atk = 465, def = 125, spd = 11800, wx_atk = 130, wx_def = 100, race = 1,  elem = 3 }, -- 水鬼
    [1017008] = { hp = 4100, atk = 530, def = 160, spd = 11500, wx_atk = 195, wx_def = 150, race = 4,  elem = 2 }, -- 蛊女
    [1017009] = { hp = 5000, atk = 440, def = 240, spd = 9600,  wx_atk = 115, wx_def = 150, race = 2,  elem = 5 }, -- 缝尸匠
    [1017010] = { hp = 4200, atk = 560, def = 165, spd = 11200, wx_atk = 210, wx_def = 145, race = 6,  elem = 4 }, -- 燎火鬼
    [1017011] = { hp = 4800, atk = 510, def = 200, spd = 10500, wx_atk = 170, wx_def = 165, race = 3,  elem = 1 }, -- 阳跷鬼
    [1017012] = { hp = 3700, atk = 540, def = 130, spd = 12800, wx_atk = 150, wx_def = 110, race = 1,  elem = 3 }, -- 影人
    [1017013] = { hp = 5600, atk = 500, def = 290, spd = 9200,  wx_atk = 135, wx_def = 165, race = 2,  elem = 6 }, -- 将臣
    [1017014] = { hp = 4200, atk = 610, def = 180, spd = 11500, wx_atk = 160, wx_def = 120, race = 1,  elem = 1 }, -- 花旦鬼
}

-- 7 大种族底层先天素质倾向 (单宠自带, 对齐 GhostInfo.race_type; 区别于斗灵台 3 宠同台编队羁绊)
local RACE_BASE_TENDENCY = {
    [1]  = { crit_prob = 4, speed_pct = 4 },          -- 鬼族: 灵巧高暴
    [2]  = { hp_pm = 400, def_flat = 25 },            -- 尸族: 重甲厚血
    [3]  = { armor_piercing = 28 },                   -- 怪族: 破甲突袭
    [4]  = { wx_atk = 22, taken_enemy_pct = 4 },      -- 妖族: 阴蚀异伤
    [5]  = { shield_pm = 500, wx_def = 20 },          -- 精族: 化灵护体
    [6]  = { atk_pm = 400, wx_atk = 28 },             -- 魔族: 烈煞强攻
    [10] = { atk_pm = 400, exec_pct = 8 },            -- 恶族: 凶戾斩杀
}

local function make_bucket()
    return {
        hp_pm = 0, hp_regen_pm = 0, shield_pm = 0, atk_pm = 0, def_flat = 0,
        armor_piercing = 0, armor_ignore = 0, crit_prob = 0, crit_dmg = 0,
        crit_res = 0, crit_dmg_res = 0, wx_atk = 0, wx_def = 0,
        final_pct = 0, taken_pct = 0, taken_enemy_pct = 0, speed_pct = 0, exec_pct = 0,
    }
end

local STAT_KEYS = {
    "hp_pm", "hp_regen_pm", "shield_pm", "atk_pm", "def_flat",
    "armor_piercing", "armor_ignore", "crit_prob", "crit_dmg",
    "crit_res", "crit_dmg_res", "wx_atk", "wx_def",
    "final_pct", "taken_pct", "taken_enemy_pct", "speed_pct", "exec_pct",
}

function GhostArenaSim.parse_kv(str)
    local out = {}
    if type(str) ~= "string" or str == "" then
        return out
    end
    for part in string.gmatch(str, "[^;]+") do
        local k, v = string.match(part, "^%s*([%w_]+)%s*=%s*(.-)%s*$")
        if k and v then
            local num = tonumber(v)
            if num then
                out[k] = num
            elseif string.sub(v, 1, 1) == "+" then
                out[k] = tonumber(string.sub(v, 2)) or v
            else
                out[k] = v
            end
        end
    end
    return out
end

function GhostArenaSim.parse_coords(str)
    local list = {}
    if type(str) ~= "string" or str == "" then
        return list
    end
    for pair in string.gmatch(str, "[^;]+") do
        local r, c = string.match(pair, "^%s*(%-?%d+)%s*,%s*(%-?%d+)%s*$")
        if r and c then
            table.insert(list, { r = tonumber(r), c = tonumber(c) })
        end
    end
    return list
end

function GhostArenaSim.rot_coord(r, c, rot)
    local rr, cc = r, c
    local n = ((rot or 0) % 4 + 4) % 4
    for _ = 1, n do
        rr, cc = cc, -rr
    end
    return rr, cc
end

function GhostArenaSim.in_bounds(r, c)
    return r >= 0 and r < GhostArenaSim.ROWS and c >= 0 and c < GhostArenaSim.COLS
end

function GhostArenaSim.cell_bit(r, c)
    return 1 << (r * GhostArenaSim.COLS + c)
end

function GhostArenaSim.is_cell_unlocked(mask, r, c)
    if not GhostArenaSim.in_bounds(r, c) then
        return false
    end
    return ((mask or 0) & GhostArenaSim.cell_bit(r, c)) ~= 0
end

function GhostArenaSim.rot_piece_shared(piece_cfg, base_r, base_c, rot)
    local cells = {}
    local stars = {}
    if not piece_cfg then
        return cells, stars
    end
    for _, off in ipairs(GhostArenaSim.parse_coords(piece_cfg.cells)) do
        local dr, dc = GhostArenaSim.rot_coord(off.r, off.c, rot)
        table.insert(cells, { r = base_r + dr, c = base_c + dc })
    end
    for _, off in ipairs(GhostArenaSim.parse_coords(piece_cfg.star_offsets)) do
        local dr, dc = GhostArenaSim.rot_coord(off.r, off.c, rot)
        table.insert(stars, { r = base_r + dr, c = base_c + dc })
    end
    return cells, stars
end

function GhostArenaSim.get_piece_kv(piece_cfg, star)
    if not piece_cfg then return {} end
    local s = math.max(1, math.min(3, star or 1))
    local pstr = (s == 3 and piece_cfg.param_lv3) or (s == 2 and piece_cfg.param_lv2) or piece_cfg.param_lv1
    return GhostArenaSim.parse_kv(pstr or "")
end

function GhostArenaSim.is_on_zhenyan(piece_cfg, base_r, base_c, rot)
    local cells = GhostArenaSim.rot_piece_shared(piece_cfg, base_r, base_c, rot)
    for _, cell in ipairs(cells) do
        if GhostArenaSim.in_bounds(cell.r, cell.c) and (GhostArenaSim.ZHENYAN_MASK & GhostArenaSim.cell_bit(cell.r, cell.c)) ~= 0 then
            return true
        end
    end
    return false
end

-- 严格 24-bit 6×4 阵盘与 3D 6-slot 灵宠上限校验
function GhostArenaSim.validate_board_mask(unlock_mask, pets, pieces, piece_table)
    local used_piece_cells = 0
    local used_pet_slots = {}
    local pet_cnt = 0

    for _, p in ipairs(pets or {}) do
        pet_cnt = pet_cnt + 1
        if pet_cnt > GhostArenaSim.MAX_SQUAD then
            return false, "pet_over_cap"
        end
        local s = p.slot_idx
        if s ~= nil then
            if s < 0 or s >= GhostArenaSim.MAX_SLOTS then
                return false, "pet_slot_oob"
            end
            if used_pet_slots[s] then
                return false, "pet_slot_dup"
            end
            used_pet_slots[s] = true
        end
    end

    for _, inst in ipairs(pieces or {}) do
        if (inst.row or -1) >= 0 then
            local pcfg = piece_table and piece_table[inst.piece_id]
            if not pcfg then
                return false, "piece_invalid_id"
            end
            local cells = GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)
            for _, cell in ipairs(cells) do
                if not GhostArenaSim.is_cell_unlocked(unlock_mask, cell.r, cell.c) then
                    return false, "piece_locked_or_oob"
                end
                local bit = GhostArenaSim.cell_bit(cell.r, cell.c)
                if (used_piece_cells & bit) ~= 0 then
                    return false, "piece_overlap"
                end
                used_piece_cells = used_piece_cells | bit
            end
        end
    end

    return true, "ok"
end

function GhostArenaSim.check_cell_orth_adj(mask, cell_idx)
    if cell_idx < 0 or cell_idx >= GhostArenaSim.ROWS * GhostArenaSim.COLS then
        return false
    end
    local r = math.floor(cell_idx / GhostArenaSim.COLS)
    local c = cell_idx % GhostArenaSim.COLS
    local dirs = { {1,0}, {-1,0}, {0,1}, {0,-1} }
    for _, d in ipairs(dirs) do
        local rr, cc = r + d[1], c + d[2]
        if GhostArenaSim.is_cell_unlocked(mask, rr, cc) then
            return true
        end
    end
    return false
end

function GhostArenaSim.can_place_at(unlock_mask, occ_mask, pcfg, r, c, rot)
    local cells = GhostArenaSim.rot_piece_shared(pcfg, r, c, rot)
    if #cells == 0 then return false end
    for _, cell in ipairs(cells) do
        if not GhostArenaSim.is_cell_unlocked(unlock_mask, cell.r, cell.c) then
            return false
        end
        if (occ_mask & GhostArenaSim.cell_bit(cell.r, cell.c)) ~= 0 then
            return false
        end
    end
    return true
end

function GhostArenaSim.find_first_fit(unlock_mask, pieces, piece_table, pcfg, pref_rots)
    local occ = 0
    for _, inst in ipairs(pieces or {}) do
        if (inst.row or -1) >= 0 then
            local icfg = piece_table and piece_table[inst.piece_id]
            if icfg then
                local cells = GhostArenaSim.rot_piece_shared(icfg, inst.row, inst.col, inst.rot or 0)
                for _, cell in ipairs(cells) do
                    if GhostArenaSim.in_bounds(cell.r, cell.c) then
                        occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c)
                    end
                end
            end
        end
    end
    local rots = pref_rots or { 0, 1, 2, 3 }
    for _, rot in ipairs(rots) do
        for r = 0, GhostArenaSim.ROWS - 1 do
            for c = 0, GhostArenaSim.COLS - 1 do
                if GhostArenaSim.can_place_at(unlock_mask, occ, pcfg, r, c, rot) then
                    return r, c, rot
                end
            end
        end
    end
    return nil, nil, nil
end

function GhostArenaSim.are_pieces_adjacent(piece_table, a, b)
    if not a or not b or (a.row or -1) < 0 or (b.row or -1) < 0 then
        return false
    end
    local acfg, bcfg = piece_table[a.piece_id], piece_table[b.piece_id]
    if not acfg or not bcfg then return false end
    local ca = GhostArenaSim.rot_piece_shared(acfg, a.row, a.col, a.rot or 0)
    local cb = GhostArenaSim.rot_piece_shared(bcfg, b.row, b.col, b.rot or 0)
    for _, x in ipairs(ca) do
        for _, y in ipairs(cb) do
            if math.abs(x.r - y.r) + math.abs(x.c - y.c) == 1 then
                return true
            end
        end
    end
    return false
end

-- 一键整理 (拓扑保护版): 优先锚定天枢阵眼格上的非诅咒件 -> 常规件按面积/稀有度降序紧排 -> 独棺压煞石放最孤立角格; 失败则回退全量贪心
function GhostArenaSim.auto_pack_bag(unlock_mask, pieces, piece_table)
    local placed = {}
    for _, inst in ipairs(pieces or {}) do
        if (inst.row or -1) >= 0 then
            table.insert(placed, inst)
        end
    end
    local function sort_desc(list)
        table.sort(list, function(a, b)
            local ca = #GhostArenaSim.parse_coords(piece_table[a.piece_id] and piece_table[a.piece_id].cells or "")
            local cb = #GhostArenaSim.parse_coords(piece_table[b.piece_id] and piece_table[b.piece_id].cells or "")
            if ca ~= cb then return ca > cb end
            local ra = (piece_table[a.piece_id] and piece_table[a.piece_id].rarity) or 1
            local rb = (piece_table[b.piece_id] and piece_table[b.piece_id].rarity) or 1
            if ra ~= rb then return ra > rb end
            return a.piece_id < b.piece_id
        end)
    end
    local function try_pack(use_anchors)
        local occ = 0
        local packed_pos = {}
        local normal = {}
        local isolated = {}
        for _, inst in ipairs(placed) do
            local pcfg = piece_table[inst.piece_id]
            if not pcfg then return nil end
            local kv = GhostArenaSim.get_piece_kv(pcfg, inst.star)
            local is_anchor = use_anchors
                and pcfg.school ~= GhostArenaSim.SCHOOL.CURSE
                and GhostArenaSim.is_on_zhenyan(pcfg, inst.row, inst.col, inst.rot or 0)
            if is_anchor and GhostArenaSim.can_place_at(unlock_mask, occ, pcfg, inst.row, inst.col, inst.rot or 0) then
                for _, cell in ipairs(GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)) do
                    occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c)
                end
                packed_pos[inst.inst_id] = { r = inst.row, c = inst.col, rot = (inst.rot or 0) % 4 }
            elseif kv.special == "isolated_bonus" then
                table.insert(isolated, inst)
            else
                table.insert(normal, inst)
            end
        end
        sort_desc(normal)
        sort_desc(isolated)
        for _, inst in ipairs(normal) do
            local pcfg = piece_table[inst.piece_id]
            local rots = { inst.rot % 4, (inst.rot + 1) % 4, (inst.rot + 2) % 4, (inst.rot + 3) % 4 }
            local ok = false
            for r = 0, GhostArenaSim.ROWS - 1 do
                if ok then break end
                for c = 0, GhostArenaSim.COLS - 1 do
                    if ok then break end
                    for _, rot in ipairs(rots) do
                        if GhostArenaSim.can_place_at(unlock_mask, occ, pcfg, r, c, rot) then
                            for _, cell in ipairs(GhostArenaSim.rot_piece_shared(pcfg, r, c, rot)) do
                                occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c)
                            end
                            packed_pos[inst.inst_id] = { r = r, c = c, rot = rot }
                            ok = true
                            break
                        end
                    end
                end
            end
            if not ok then return nil end
        end
        local dirs = { {1,0}, {-1,0}, {0,1}, {0,-1} }
        for _, inst in ipairs(isolated) do
            local pcfg = piece_table[inst.piece_id]
            local rots = { inst.rot % 4, (inst.rot + 1) % 4, (inst.rot + 2) % 4, (inst.rot + 3) % 4 }
            local best, best_adj = nil, 99
            for r = 0, GhostArenaSim.ROWS - 1 do
                for c = 0, GhostArenaSim.COLS - 1 do
                    for _, rot in ipairs(rots) do
                        if GhostArenaSim.can_place_at(unlock_mask, occ, pcfg, r, c, rot) then
                            local cells = GhostArenaSim.rot_piece_shared(pcfg, r, c, rot)
                            local adj = 0
                            for _, cell in ipairs(cells) do
                                for _, d in ipairs(dirs) do
                                    local rr, cc = cell.r + d[1], cell.c + d[2]
                                    if GhostArenaSim.in_bounds(rr, cc) and (occ & GhostArenaSim.cell_bit(rr, cc)) ~= 0 then
                                        adj = adj + 1
                                    end
                                end
                            end
                            if adj < best_adj then
                                best_adj = adj
                                best = { r = r, c = c, rot = rot, cells = cells }
                            end
                        end
                    end
                end
            end
            if not best then return nil end
            for _, cell in ipairs(best.cells) do
                occ = occ | GhostArenaSim.cell_bit(cell.r, cell.c)
            end
            packed_pos[inst.inst_id] = { r = best.r, c = best.c, rot = best.rot }
        end
        return packed_pos
    end

    local packed_pos = try_pack(true) or try_pack(false)
    if not packed_pos then return false end
    for _, inst in ipairs(placed) do
        local np = packed_pos[inst.inst_id]
        inst.row, inst.col, inst.rot = np.r, np.c, np.rot
    end
    return true
end

-- 55% 一期被动符卷公平压缩 + 单项封顶 (严格对齐 AllTagGhost.lua 25 组被动 95011..95257)
local function calc_passive_compress(pet_passives, compress_pct, pet_elem_type)
    local out = {
        hp_pm = 0, hp_regen_pm = 0, atk_pm = 0, def_flat = 0,
        armor_piercing = 0, armor_ignore = 0, crit_prob = 0, crit_dmg = 0,
        crit_res = 0, crit_dmg_res = 0, wx_atk = 0, wx_def = 0, final_pct = 0, speed_pct = 0,
    }
    local comp = (compress_pct or 5500) / 10000
    for _, pv in ipairs(pet_passives or {}) do
        local grp = pv.attr_group or 0
        local tier = math.max(1, math.min(7, pv.tier or 1))
        if grp == 1 then out.hp_pm = out.hp_pm + math.floor(tier * 220 * comp)
        elseif grp == 2 then out.hp_pm = out.hp_pm + math.floor(tier * 110 * comp)
        elseif grp == 3 then out.hp_regen_pm = out.hp_regen_pm + math.floor(tier * 18 * comp)
        elseif grp == 4 then out.atk_pm = out.atk_pm + math.floor(tier * 200 * comp)
        elseif grp == 5 then out.atk_pm = out.atk_pm + math.floor(tier * 100 * comp)
        elseif grp == 6 then
            out.atk_pm = out.atk_pm + math.floor(tier * 90 * comp)
            out.armor_piercing = out.armor_piercing + math.floor(tier * 8 * comp)
        elseif grp == 7 then out.armor_piercing = out.armor_piercing + math.floor(tier * 10 * comp)
        elseif grp == 8 then out.def_flat = out.def_flat + math.floor(tier * 24 * comp)
        elseif grp == 9 then out.def_flat = out.def_flat + math.floor(tier * 14 * comp)
        elseif grp == 10 then out.crit_prob = out.crit_prob + math.floor(tier * 2 * comp)
        elseif grp == 11 then out.crit_dmg = out.crit_dmg + math.floor(tier * 6 * comp)
        elseif grp == 12 then out.crit_res = out.crit_res + math.floor(tier * 2 * comp)
        elseif grp == 13 then out.crit_dmg_res = out.crit_dmg_res + math.floor(tier * 6 * comp)
        elseif grp == 14 then out.armor_piercing = out.armor_piercing + math.floor(tier * 16 * comp)
        elseif grp == 15 then out.armor_ignore = out.armor_ignore + math.floor(tier * 2 * comp)
        elseif grp == 16 then out.final_pct = out.final_pct + math.floor(tier * 3 * comp)
        elseif grp >= 17 and grp <= 22 then
            local book_elem = grp - 16
            if pet_elem_type == nil or pet_elem_type == 0 or pet_elem_type == book_elem then
                out.wx_atk = out.wx_atk + math.floor(tier * 18 * comp)
            end
        elseif grp == 23 then out.wx_atk = out.wx_atk + math.floor(tier * 15 * comp)
        elseif grp == 24 then out.wx_def = out.wx_def + math.floor(tier * 15 * comp)
        elseif grp == 25 then out.speed_pct = out.speed_pct + math.floor(tier * 2 * comp)
        end
    end
    out.hp_pm = math.min(2500, out.hp_pm)
    out.hp_regen_pm = math.min(180, out.hp_regen_pm)
    out.atk_pm = math.min(2500, out.atk_pm)
    out.def_flat = math.min(220, out.def_flat)
    out.armor_piercing = math.min(120, out.armor_piercing)
    out.armor_ignore = math.min(15, out.armor_ignore)
    out.crit_prob = math.min(15, out.crit_prob)
    out.crit_dmg = math.min(40, out.crit_dmg)
    out.crit_res = math.min(15, out.crit_res)
    out.crit_dmg_res = math.min(40, out.crit_dmg_res)
    out.final_pct = math.min(18, out.final_pct)
    out.wx_atk = math.min(160, out.wx_atk)
    out.wx_def = math.min(160, out.wx_def)
    out.speed_pct = math.min(12, out.speed_pct)
    return out
end

-- 方案 B: 标准御主基准 × 纯正向压缩继承率 (凡品 50%=1.00x .. 不朽 200%=1.30x; 空位体验游魂固定 0.90x)
local function calc_inherit_mult(rate_pm, is_rental)
    if is_rental then
        return 0.90
    end
    local r = math.max(5000, math.min(20000, rate_pm or 10000))
    return 1.00 + ((r - 5000) / 15000.0) * 0.30
end

local function add_kv_stats(bucket, kv, mult)
    local m = mult or 1.0
    for _, k in ipairs(STAT_KEYS) do
        if kv[k] and kv[k] ~= 0 then
            bucket[k] = (bucket[k] or 0) + kv[k] * m
        end
    end
end

-- 6 阶段 DAG 属性求解器 (含天枢阵眼格、天师法阵 2/4/6、13 组红品转化与 18 件法宝参数)
function GhostArenaSim.solve_bag(pieces, talent_id, mid_event_id, weekly_affix_id, tables)
    local piece_table = tables.GhostArenaPiece or {}
    local affix_table = tables.GhostArenaAffix or {}
    local placed = {}
    local occ = {}
    for _, inst in ipairs(pieces or {}) do
        if (inst.row or -1) >= 0 and piece_table[inst.piece_id] then
            table.insert(placed, inst)
            local cells = GhostArenaSim.rot_piece_shared(piece_table[inst.piece_id], inst.row, inst.col, inst.rot or 0)
            for _, cell in ipairs(cells) do
                if GhostArenaSim.in_bounds(cell.r, cell.c) then
                    occ[cell.r * GhostArenaSim.COLS + cell.c] = inst
                end
            end
        end
    end

    -- Stage 1: Ray bonuses (引魂线香 / 鲁班尺)
    local ray_bonus = {}
    for _, inst in ipairs(placed) do
        local pcfg = piece_table[inst.piece_id]
        local kv = GhostArenaSim.get_piece_kv(pcfg, inst.star)
        if kv.special == "ray_row" or kv.special == "ray_col" then
            local horiz = (kv.special == "ray_row") and ((inst.rot or 0) % 2 == 0) or ((inst.rot or 0) % 2 == 1)
            local gain = (kv.special == "ray_row") and 0.15 or 0.12
            local seen = {}
            if horiz then
                for c = 0, GhostArenaSim.COLS - 1 do
                    local o = occ[inst.row * GhostArenaSim.COLS + c]
                    if o and o ~= inst and not seen[o.inst_id] then
                        seen[o.inst_id] = true
                        ray_bonus[o.inst_id] = (ray_bonus[o.inst_id] or 0) + gain
                    end
                end
            else
                for r = 0, GhostArenaSim.ROWS - 1 do
                    local o = occ[r * GhostArenaSim.COLS + inst.col]
                    if o and o ~= inst and not seen[o.inst_id] then
                        seen[o.inst_id] = true
                        ray_bonus[o.inst_id] = (ray_bonus[o.inst_id] or 0) + gain
                    end
                end
            end
        end
    end

    local function count_stars_lit(inst)
        local pcfg = piece_table[inst.piece_id]
        local _, stars = GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)
        local hits = 0
        for _, sc in ipairs(stars) do
            if GhostArenaSim.in_bounds(sc.r, sc.c) then
                local o = occ[sc.r * GhostArenaSim.COLS + sc.c]
                if o and o ~= inst then hits = hits + 1 end
            end
        end
        return hits
    end

    local function get_inst_stats(inst)
        local pcfg = piece_table[inst.piece_id]
        local kv = GhostArenaSim.get_piece_kv(pcfg, inst.star)
        local mult = 1.0 + (ray_bonus[inst.inst_id] or 0)
        local stars_lit = count_stars_lit(inst)
        if stars_lit > 0 then
            mult = mult * (1.0 + stars_lit * 0.08)
        end
        if GhostArenaSim.is_on_zhenyan(pcfg, inst.row, inst.col, inst.rot or 0) then
            mult = mult * 1.15
        end
        if kv.special == "isolated_bonus" then
            local emp = 0
            local dirs = { {1,0}, {-1,0}, {0,1}, {0,-1} }
            for _, d in ipairs(dirs) do
                local rr, cc = inst.row + d[1], inst.col + d[2]
                if not GhostArenaSim.in_bounds(rr, cc) or not occ[rr * GhostArenaSim.COLS + cc] then
                    emp = emp + 1
                end
            end
            mult = mult * (1.0 + emp * 0.35)
        end
        local res = {}
        add_kv_stats(res, kv, mult)
        -- 浊煞内丹已吞噬尸料属性 (支持从 absorbed_json 自动反序列化兜底)
        local absorbed = inst.absorbed_stats
        if type(absorbed) ~= "table" and type(inst.absorbed_json) == "string" and inst.absorbed_json ~= "" and ok_json and json and json.decode then
            local dok, decoded = pcall(json.decode, inst.absorbed_json)
            if dok and type(decoded) == "table" then
                absorbed = decoded
                inst.absorbed_stats = decoded
            end
        end
        if type(absorbed) == "table" then
            add_kv_stats(res, absorbed, 1.0)
        end
        return res, kv, stars_lit
    end

    local scopes = { [0] = make_bucket(), [1] = make_bucket(), [2] = make_bucket(), [3] = make_bucket() }
    local school_cnt = { [1]=0, [2]=0, [3]=0, [4]=0, [5]=0, [6]=0 }
    local counted = {}
    local active_specials = {}
    local artifacts = {}
    local gold_bonus = 0
    local refresh_disc = 0
    local has_zero_core_def = false
    local start_hp_loss_pct = 0
    local censer_used, skin_used, mirror_used = false, false, false

    -- Stage 2 & 3: base + stars + zhenyan + burn_curse + one-way mirror/copy
    for _, inst in ipairs(placed) do
        local pcfg = piece_table[inst.piece_id]
        local stats, kv, stars_lit = get_inst_stats(inst)
        local sc_idx = kv.scope or 0
        if not scopes[sc_idx] then sc_idx = 0 end
        add_kv_stats(scopes[sc_idx], stats, 1.0)

        if not counted[inst.piece_id] then
            counted[inst.piece_id] = true
            if school_cnt[pcfg.school] ~= nil then
                school_cnt[pcfg.school] = school_cnt[pcfg.school] + 1
            end
            local ds = kv.dual_school
            if ds and school_cnt[ds] ~= nil and ds ~= pcfg.school then
                school_cnt[ds] = school_cnt[ds] + 1
            end
        end

        if kv.special then active_specials[kv.special] = true end
        if kv.special == "earn_gold" then gold_bonus = gold_bonus + (kv.gold_gain or 1) end
        if kv.special == "refresh_disc" then refresh_disc = math.max(refresh_disc, kv.refresh_disc or 1) end
        if kv.curse == "taken_pct" then scopes[0].taken_pct = scopes[0].taken_pct + (kv.curse_val or 12) end
        if kv.curse == "zero_core_def" then has_zero_core_def = true end
        if kv.curse == "start_hp_loss" then start_hp_loss_pct = math.max(start_hp_loss_pct, kv.curse_val or 0) end

        if kv.art_effect then
            local on_zy = GhostArenaSim.is_on_zhenyan(pcfg, inst.row, inst.col, inst.rot or 0)
            local base_cd = kv.cd_ms or 0
            local eff_cd = base_cd
            if base_cd > 0 then
                if kv.art_effect == "bagua_beam" then
                    eff_cd = base_cd - stars_lit * 800
                elseif kv.art_effect == "hunfan_banner" then
                    eff_cd = base_cd - stars_lit * 600
                elseif kv.art_effect == "mythic_bagualu" then
                    eff_cd = base_cd - stars_lit * 700
                else
                    eff_cd = base_cd * (1.0 - math.min(0.30, stars_lit * 0.08))
                end
                if on_zy then eff_cd = eff_cd * 0.85 end
                eff_cd = math.max(2000, math.floor(eff_cd))
            end
            table.insert(artifacts, {
                piece_id = inst.piece_id,
                star = inst.star or 1,
                effect = kv.art_effect,
                cd_ms = eff_cd,
                init_cd_ms = kv.init_cd_ms or 500,
                stars_lit = stars_lit,
                is_horiz = ((inst.rot or 0) % 2 == 0),
                on_zhenyan = on_zy,
            })
        end

        if kv.special == "burn_curse" and not censer_used then
            censer_used = true
            local ash = 0
            local dirs = { {1,0}, {-1,0}, {0,1}, {0,-1} }
            for _, d in ipairs(dirs) do
                local rr, cc = inst.row + d[1], inst.col + d[2]
                local o = GhostArenaSim.in_bounds(rr, cc) and occ[rr * GhostArenaSim.COLS + cc] or nil
                if o and o.piece_id == GhostArenaSim.CURSE_ASH_ID then ash = ash + 1 end
            end
            ash = math.min(4, ash)
            if ash > 0 then
                scopes[0].final_pct = scopes[0].final_pct + ash * 12
                scopes[0].taken_pct = scopes[0].taken_pct - ash * 4
            end
        end

        if (kv.special == "copy_left" and not skin_used) or (kv.special == "mirror_lr" and not mirror_used) then
            -- 旋转感知: 优先按旋转后的星标格查找邻件(优先相对锚点更偏左的星标格)
            local _, rstars = GhostArenaSim.rot_piece_shared(pcfg, inst.row, inst.col, inst.rot or 0)
            local target_inst = nil
            local sorted_stars = {}
            for _, sc in ipairs(rstars) do
                table.insert(sorted_stars, sc)
            end
            table.sort(sorted_stars, function(sa, sb)
                if sa.c ~= sb.c then return sa.c < sb.c end
                return sa.r < sb.r
            end)
            for _, sc in ipairs(sorted_stars) do
                if GhostArenaSim.in_bounds(sc.r, sc.c) then
                    local cand = occ[sc.r * GhostArenaSim.COLS + sc.c]
                    if cand and cand ~= inst then
                        target_inst = cand
                        break
                    end
                end
            end
            if not target_inst and inst.col - 1 >= 0 then
                local cand = occ[inst.row * GhostArenaSim.COLS + (inst.col - 1)]
                if cand and cand ~= inst then target_inst = cand end
            end
            if target_inst then
                local lcfg = piece_table[target_inst.piece_id]
                local lstats, lkv = get_inst_stats(target_inst)
                if lkv.special ~= "copy_left" and lkv.special ~= "mirror_lr" and lcfg.school ~= GhostArenaSim.SCHOOL.CURSE then
                    local ratio = (kv.special == "copy_left") and 1.0 or 0.5
                    local lsc = lkv.scope or 0
                    if not scopes[lsc] then lsc = 0 end
                    add_kv_stats(scopes[lsc], lstats, ratio)
                    if kv.special == "copy_left" then
                        skin_used = true
                        if school_cnt[lcfg.school] ~= nil then
                            school_cnt[lcfg.school] = school_cnt[lcfg.school] + 1
                        end
                    else
                        mirror_used = true
                    end
                end
            end
        end
    end

    -- Stage 4: 6 combat school bonuses (2/4/6)
    if school_cnt[1] >= 2 then scopes[0].atk_pm = scopes[0].atk_pm + 1200; scopes[0].armor_piercing = scopes[0].armor_piercing + 35 end
    if school_cnt[1] >= 4 then scopes[0].armor_piercing = scopes[0].armor_piercing + 80; scopes[0].armor_ignore = scopes[0].armor_ignore + 20 end
    if school_cnt[1] >= 6 then scopes[0].armor_ignore = scopes[0].armor_ignore + 40; scopes[0].atk_pm = scopes[0].atk_pm + 2500 end

    if school_cnt[2] >= 2 then scopes[0].crit_prob = scopes[0].crit_prob + 12; scopes[0].crit_dmg = scopes[0].crit_dmg + 25; scopes[0].speed_pct = scopes[0].speed_pct + 10 end
    if school_cnt[2] >= 4 then scopes[0].crit_prob = scopes[0].crit_prob + 24; scopes[0].crit_dmg = scopes[0].crit_dmg + 55; scopes[0].exec_pct = scopes[0].exec_pct + 25 end
    if school_cnt[2] >= 6 then scopes[0].crit_dmg = scopes[0].crit_dmg + 90; scopes[0].exec_pct = scopes[0].exec_pct + 50 end

    if school_cnt[3] >= 2 then scopes[0].shield_pm = scopes[0].shield_pm + 1500; scopes[0].def_flat = scopes[0].def_flat + 60 end
    if school_cnt[3] >= 4 then scopes[0].shield_pm = scopes[0].shield_pm + 2200; scopes[0].def_flat = scopes[0].def_flat + 140; scopes[0].crit_res = scopes[0].crit_res + 20 end
    if school_cnt[3] >= 6 then scopes[0].crit_res = scopes[0].crit_res + 35; scopes[0].crit_dmg_res = scopes[0].crit_dmg_res + 45 end

    if school_cnt[4] >= 2 then scopes[0].hp_pm = scopes[0].hp_pm + 1200; scopes[0].hp_regen_pm = scopes[0].hp_regen_pm + 150 end
    if school_cnt[4] >= 4 then scopes[0].hp_regen_pm = scopes[0].hp_regen_pm + 320; scopes[0].shield_pm = scopes[0].shield_pm + 2000 end
    -- 还魂续命 6 件改为实战每 5s 动态叠加 +10% 全伤害加成(上限 6 层), 通过 has_revive6_ramp 下发
    local has_revive6_ramp = (school_cnt[4] >= 6)

    if school_cnt[5] >= 2 then scopes[0].wx_atk = scopes[0].wx_atk + 45; scopes[0].wx_def = scopes[0].wx_def + 30 end
    if school_cnt[5] >= 4 then scopes[0].wx_atk = scopes[0].wx_atk + 95; scopes[0].taken_enemy_pct = scopes[0].taken_enemy_pct + 12 end
    -- 五行诡阵 6 件在 build_team 内按出战宠元素种类区分(同元/双元/三异元), 避免双吃超模
    local has_wuxing6 = (school_cnt[5] >= 6)

    -- 第 6 流派: 天师法阵 (dual-tagged fabao items)
    local fabao_dmg_mult_pm = 10000
    local extra_talisman_casts = 0
    local qi_speed_pm = 10000
    local fabao_cd_mult = 1.0
    local half_init_cd = false
    if school_cnt[6] >= 2 then fabao_dmg_mult_pm = 11800; scopes[0].wx_atk = scopes[0].wx_atk + 30 end
    if school_cnt[6] >= 4 then extra_talisman_casts = 1; fabao_cd_mult = 0.85 end
    if school_cnt[6] >= 6 then half_init_cd = true; qi_speed_pm = 14000; scopes[0].final_pct = scopes[0].final_pct + 16 end
    if fabao_cd_mult < 1.0 or half_init_cd then
        for _, a in ipairs(artifacts) do
            if a.cd_ms > 0 then a.cd_ms = math.max(2000, math.floor(a.cd_ms * fabao_cd_mult)) end
            if half_init_cd then a.init_cd_ms = math.max(250, math.floor(a.init_cd_ms * 0.5)) end
        end
    end

    -- 四象外圈灵位激活检测 (非诅咒件压中对应未锁外圈格即点亮一次)
    local sixiang_active = {}
    for _, sx in ipairs(GhostArenaSim.SIXIANG_CELLS) do
        local holder = occ[sx.r * GhostArenaSim.COLS + sx.c]
        if holder then
            local hcfg = piece_table[holder.piece_id]
            if hcfg and hcfg.school ~= GhostArenaSim.SCHOOL.CURSE then
                sixiang_active[sx.key] = true
                if sx.key == "qinglong" then
                    scopes[0].armor_piercing = scopes[0].armor_piercing + 25
                elseif sx.key == "baihu" then
                    scopes[0].crit_dmg = scopes[0].crit_dmg + 20
                elseif sx.key == "xuanwu" then
                    scopes[0].shield_pm = scopes[0].shield_pm + 1000
                elseif sx.key == "zhuque" then
                    for _, a in ipairs(artifacts) do
                        a.init_cd_ms = math.max(250, (a.init_cd_ms or 500) - 600)
                    end
                end
            end
        end
    end

    -- Weekly & talent affixes
    local solo_core_pm = 10000
    local solo_other_pm = 10000
    local per_elem_final_pct = 0
    local function apply_affix(aid)
        local acfg = aid and aid > 0 and affix_table[aid]
        if not acfg then return end
        local kv = GhostArenaSim.parse_kv(acfg.param_str)
        if kv.solo_core_pm then solo_core_pm = kv.solo_core_pm; solo_other_pm = kv.other_pm or 8500 end
        if kv.per_elem_final_pct then per_elem_final_pct = per_elem_final_pct + kv.per_elem_final_pct end
        if kv.speed_pct then scopes[0].speed_pct = scopes[0].speed_pct + kv.speed_pct end
        if kv.final_pct then scopes[0].final_pct = scopes[0].final_pct + kv.final_pct end
        if kv.wx_atk then scopes[0].wx_atk = scopes[0].wx_atk + kv.wx_atk end
        if kv.exec_pct then scopes[0].exec_pct = scopes[0].exec_pct + kv.exec_pct end
        if kv.shield_pm then scopes[0].shield_pm = scopes[0].shield_pm + kv.shield_pm end
        if kv.def_flat then scopes[0].def_flat = scopes[0].def_flat + kv.def_flat end
        if kv.crit_res then scopes[0].crit_res = scopes[0].crit_res + kv.crit_res end
    end
    apply_affix(talent_id)
    apply_affix(weekly_affix_id)

    return {
        scopes = scopes,
        school_cnt = school_cnt,
        active_specials = active_specials,
        artifacts = artifacts,
        gold_bonus = gold_bonus,
        refresh_disc = refresh_disc,
        has_zero_core_def = has_zero_core_def,
        start_hp_loss_pct = start_hp_loss_pct,
        fabao_dmg_mult_pm = fabao_dmg_mult_pm,
        extra_talisman_casts = extra_talisman_casts,
        qi_speed_pm = qi_speed_pm,
        damage_share_pm = active_specials["damage_share_22"] and 2200 or 0,
        solo_core_pm = solo_core_pm,
        solo_other_pm = solo_other_pm,
        per_elem_final_pct = per_elem_final_pct,
        has_revive6_ramp = has_revive6_ramp,
        has_wuxing6 = has_wuxing6,
        sixiang_active = sixiang_active,
    }
end

-- 构建单侧 3 只灵宠权威战斗 UnitMod (方案 B 标准御主基准×正向继承折算 + 55%封顶被动 + 底层种族素质 + 3宠编队羁绊)
function GhostArenaSim.build_team(side, pets, pieces, talent_id, mid_event_id, weekly_affix_id, tables, opts)
    opts = opts or {}
    local compress_pct = opts.compress_pct or 5500
    local ghost_info_tbl = (tables and tables.GhostInfo) or {}
    local bag = GhostArenaSim.solve_bag(pieces, talent_id, mid_event_id, weekly_affix_id, tables)
    local units = {}
    local slot_base = (side == 1) and 0 or 3

    -- 统一从 GhostInfo.lua 读取真实 elem_type 与 race_type (兜底回退 SPECIES_BASE)
    local elem_set, distinct_elems = {}, 0
    local race_cnt, distinct_races = {}, 0
    for i = 1, math.min(GhostArenaSim.MAX_SQUAD, #(pets or {})) do
        local p = pets[i]
        local cfg_id = p.config_id or 1017000
        local sp = SPECIES_BASE[cfg_id] or SPECIES_BASE[1017000]
        local ginfo = ghost_info_tbl[cfg_id]
        local el = (ginfo and ginfo.elem_type) or sp.elem or 1
        local rc = (ginfo and ginfo.race_type) or sp.race or 1
        if not elem_set[el] then
            elem_set[el] = true
            distinct_elems = distinct_elems + 1
        end
        if not race_cnt[rc] then
            race_cnt[rc] = 1
            distinct_races = distinct_races + 1
        else
            race_cnt[rc] = race_cnt[rc] + 1
        end
    end
    -- 斗灵台 3 宠同台编队羁绊 (仅多宠同台生效; 单宠种族素质已沉淀到 RACE_BASE_TENDENCY 底层)
    if (race_cnt[1] or 0) >= 2 then
        bag.scopes[0].crit_prob = bag.scopes[0].crit_prob + 10
        bag.scopes[0].speed_pct = bag.scopes[0].speed_pct + 8
    end
    if (race_cnt[1] or 0) >= 3 then
        bag.scopes[0].crit_prob = bag.scopes[0].crit_prob + 8
        bag.scopes[0].crit_dmg = bag.scopes[0].crit_dmg + 20
        bag.scopes[0].speed_pct = bag.scopes[0].speed_pct + 4
    end
    if (race_cnt[2] or 0) >= 2 then
        bag.scopes[0].def_flat = bag.scopes[0].def_flat + 65
        bag.scopes[0].hp_pm = bag.scopes[0].hp_pm + 1000
    end
    if (race_cnt[2] or 0) >= 3 then
        bag.scopes[0].def_flat = bag.scopes[0].def_flat + 65
        bag.scopes[0].hp_pm = bag.scopes[0].hp_pm + 800
        bag.scopes[0].crit_res = bag.scopes[0].crit_res + 12
    end
    if distinct_races >= 3 then
        bag.scopes[0].final_pct = bag.scopes[0].final_pct + 10
        bag.scopes[0].wx_atk = bag.scopes[0].wx_atk + 35
        bag.scopes[0].taken_pct = bag.scopes[0].taken_pct - 6
    end
    if bag.per_elem_final_pct and bag.per_elem_final_pct > 0 then
        bag.scopes[0].final_pct = bag.scopes[0].final_pct + distinct_elems * bag.per_elem_final_pct
    end
    if bag.has_wuxing6 then
        if distinct_elems <= 1 then
            bag.scopes[0].wx_atk = bag.scopes[0].wx_atk + 200
        elseif distinct_elems == 2 then
            bag.scopes[0].wx_atk = bag.scopes[0].wx_atk + 100
            bag.scopes[0].final_pct = bag.scopes[0].final_pct + 10
            bag.scopes[0].taken_enemy_pct = bag.scopes[0].taken_enemy_pct + 14
        else
            bag.scopes[0].final_pct = bag.scopes[0].final_pct + 20
            bag.scopes[0].taken_enemy_pct = bag.scopes[0].taken_enemy_pct + 28
        end
    end

    for i = 1, math.min(GhostArenaSim.MAX_SQUAD, #(pets or {})) do
        local p = pets[i]
        local cfg_id = p.config_id or 1017000
        local sp = SPECIES_BASE[cfg_id] or SPECIES_BASE[1017000]
        local ginfo = ghost_info_tbl[cfg_id]
        local unit_race = (ginfo and ginfo.race_type) or sp.race or 1
        local slot_idx = (p.slot_idx ~= nil) and p.slot_idx or (i - 1)
        local is_core = (p.is_core == true) or (p.core == 1)
        local row_scope = (slot_idx < 3) and 1 or 2

        local b = make_bucket()
        add_kv_stats(b, bag.scopes[0], 1.0)
        add_kv_stats(b, bag.scopes[row_scope], 1.0)
        if is_core then add_kv_stats(b, bag.scopes[3], 1.0) end
        -- 叠加单只灵宠底层先天种族素质 (全玩法一致)
        local rt = RACE_BASE_TENDENCY[unit_race]
        if rt then add_kv_stats(b, rt, 1.0) end

        local tmult = (is_core and bag.solo_core_pm or bag.solo_other_pm) / 10000.0
        local unit_elem = (ginfo and ginfo.elem_type) or sp.elem or 0
        local pv = calc_passive_compress(p.pet_passives, compress_pct, unit_elem)

        -- 方案 B: 斗灵台标准御主基准 × 正向继承折算 (体验游魂 0.90x; 凡品 1.00x .. 不朽 1.30x)
        local is_rental = (p.is_rental == true) or ((p.ghost_uniqid or 0) == 0 and p.hp_rate == nil and p.is_bot ~= true)
        local hp_mult = calc_inherit_mult(p.hp_rate, is_rental)
        local atk_mult = calc_inherit_mult(p.atk_rate, is_rental)
        local def_mult = calc_inherit_mult(p.def_rate, is_rental)

        local base_hp = math.floor(sp.hp * hp_mult * (1.0 + pv.hp_pm / 10000.0))
        local base_atk = math.floor(sp.atk * atk_mult * (1.0 + pv.atk_pm / 10000.0))
        local base_def = math.floor(sp.def * def_mult + pv.def_flat)

        local max_hp = math.max(100, math.floor(base_hp * (1.0 + (b.hp_pm * tmult) / 10000.0)))
        local atk = math.max(20, math.floor(base_atk * (1.0 + (b.atk_pm * tmult) / 10000.0)))
        local def_flat = math.max(0, math.floor(base_def + b.def_flat * tmult))
        local armor_piercing = math.min(5000, math.max(0, math.floor(pv.armor_piercing + b.armor_piercing * tmult)))
        local armor_ignore = math.max(0, pv.armor_ignore + b.armor_ignore * tmult)
        local crit_prob_raw = 12 + pv.crit_prob + b.crit_prob * tmult
        local crit_dmg = 150 + pv.crit_dmg + b.crit_dmg * tmult
        local crit_res = math.min(75, math.max(0, math.floor(pv.crit_res + b.crit_res * tmult)))
        local crit_dmg_res = math.max(0, math.floor(pv.crit_dmg_res + b.crit_dmg_res * tmult))
        local wx_atk = math.max(20, math.floor(sp.wx_atk + pv.wx_atk + b.wx_atk * tmult))
        local wx_def = math.max(10, math.floor(sp.wx_def + pv.wx_def + b.wx_def * tmult))
        local atk_spd_pm = math.min(30000, math.max(5000, math.floor(sp.spd * (1.0 + (pv.speed_pct + b.speed_pct) / 100.0))))
        local final_pct = pv.final_pct + b.final_pct * tmult
        local shield = math.max(0, math.floor(max_hp * (b.shield_pm * tmult) / 10000.0))
        local hp_regen_pm = math.max(0, math.floor(pv.hp_regen_pm + b.hp_regen_pm * tmult))

        -- Stage 5: 5 项红品属性转化
        if bag.active_specials["conv_dr_atk"] then
            atk = atk + math.floor(def_flat * 0.40)
        end
        if bag.active_specials["conv_overcrit"] and crit_prob_raw > 75 then
            local ov = crit_prob_raw - 75
            final_pct = final_pct + ov * 1.5
            armor_ignore = armor_ignore + ov * 0.4
        end
        if bag.active_specials["conv_speed_crit"] and atk_spd_pm > 10000 then
            crit_dmg = crit_dmg + math.floor((atk_spd_pm - 10000) / 1000) * 18
        end
        if bag.active_specials["conv_wxdef_pen"] then
            armor_piercing = math.min(5000, armor_piercing + math.floor(wx_def * 0.5))
        end
        if bag.active_specials["conv_hp_shield"] then
            shield = shield + math.floor(max_hp * math.min(0.45, hp_regen_pm * 0.0008))
        end
        if is_core and bag.has_zero_core_def then
            def_flat = 0
        end

        local crit_prob = math.min(75, math.max(0, math.floor(crit_prob_raw)))
        armor_ignore = math.min(70, math.floor(armor_ignore))
        shield = math.min(max_hp, shield)

        table.insert(units, {
            slot_idx = slot_base + (i - 1),
            config_id = cfg_id,
            row = (slot_idx < 3) and 0 or 1,
            col = slot_idx % 3,
            quality = p.quality or 1,
            is_variant = p.is_variant and true or false,
            max_hp = max_hp,
            atk = atk,
            armor = def_flat,
            atk_spd_pm = atk_spd_pm,
            init_shield = shield,
            reflect_pm = 0,
            lifesteal_pm = 0,
            heal_in_pm = 10000,
            dmg_down_pm = 0,
            cc_red_pm = 0,
            cd_red_pm = 0,
            revive_cnt = 0,
            revive_hp_pm = 0,
            thunder_pct = 0,
            thunder_period_ms = 0,
            poison_stacks = 0,
            poison_dps_pm = 0,
            heal_pct = 0,
            heal_period_ms = 0,
            bind_ms = 0,
            silence_ms = 0,
            on_skill_heal_pm = 0,
            on_skill_shield_pm = 0,
            on_skill_thunder_pm = 0,
            -- v2.0 官方属性 (Tag 31..48)
            def_flat = def_flat,
            armor_piercing = armor_piercing,
            armor_ignore = armor_ignore,
            crit_prob = crit_prob,
            crit_dmg = math.floor(crit_dmg),
            crit_res = crit_res,
            crit_dmg_res = crit_dmg_res,
            wx_atk = wx_atk,
            wx_def = wx_def,
            final_pct = math.floor(final_pct),
            taken_pct = math.floor(b.taken_pct),
            taken_enemy_pct = math.floor(b.taken_enemy_pct),
            exec_pct = math.floor(b.exec_pct),
            hp_regen_pm = hp_regen_pm,
            damage_share_pm = bag.damage_share_pm,
            is_core = is_core,
            race_id = unit_race,
            personality_id = p.nature or 0,
            start_hp_loss_pct = is_core and math.floor(bag.start_hp_loss_pct or 0) or 0,
            has_revive6_ramp = bag.has_revive6_ramp and true or false,
        })
    end

    return { units = units, bag = bag, race_cnt = race_cnt, distinct_races = distinct_races }
end

function GhostArenaSim.calc_team_power(team)
    local total = 0
    for _, u in ipairs((team and team.units) or {}) do
        total = total + math.floor(
            (u.max_hp or 0) * 0.12
            + (u.atk or 0) * 1.8
            + (u.def_flat or 0) * 1.2
            + (u.wx_atk or 0) * 1.1
            + (u.init_shield or 0) * 0.10
            + (u.final_pct or 0) * 8
            + (u.crit_prob or 0) * 4
        )
    end
    return math.max(100, total)
end

function GhostArenaSim.export_unit_mods(team, _slot_base)
    return team and team.units or {}
end

return GhostArenaSim

---@class GhostBagExpansion_cfg
---@field public id integer @扩充等级(1..15，对齐ToolBackpackExpansion)
---@field public grids integer @灵宠背包格子数量(4..32)
---@field public cost table @扩容消耗<Coin32:精魄>
return {
[1] = { id=1,grids=4,cost={} },
[2] = { id=2,grids=6,cost={[32]=8} },
[3] = { id=3,grids=8,cost={[32]=12} },
[4] = { id=4,grids=10,cost={[32]=16} },
[5] = { id=5,grids=12,cost={[32]=20} },
[6] = { id=6,grids=14,cost={[32]=24} },
[7] = { id=7,grids=16,cost={[32]=28} },
[8] = { id=8,grids=18,cost={[32]=32} },
[9] = { id=9,grids=20,cost={[32]=36} },
[10] = { id=10,grids=22,cost={[32]=40} },
[11] = { id=11,grids=24,cost={[32]=44} },
[12] = { id=12,grids=26,cost={[32]=48} },
[13] = { id=13,grids=28,cost={[32]=52} },
[14] = { id=14,grids=30,cost={[32]=56} },
[15] = { id=15,grids=32,cost={[32]=60} }
}
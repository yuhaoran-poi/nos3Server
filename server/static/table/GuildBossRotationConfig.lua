---@class GuildBossRotationConfig_cfg
---@field public id integer @主键ID
---@field public rotation_idx integer @轮换序(0-7)
---@field public boss_id integer @鬼王ID
---@field public weak_elem integer @弱点元素(1金2木3水4火5土6雷)
---@field public skin_shard_id integer @对应皮肤碎片ID
---@field public select_box_id integer @当日专属自选礼包ID
---@field public enabled integer @是否启用(1开0关)
return {
[1] = { id=1,rotation_idx=0,boss_id=2001,weak_elem=6,skin_shard_id=134019,select_box_id=354055,enabled=1 },
[2] = { id=2,rotation_idx=1,boss_id=2007,weak_elem=4,skin_shard_id=134013,select_box_id=354056,enabled=1 },
[3] = { id=3,rotation_idx=2,boss_id=2011,weak_elem=3,skin_shard_id=134021,select_box_id=354057,enabled=1 },
[4] = { id=4,rotation_idx=3,boss_id=2004,weak_elem=1,skin_shard_id=134012,select_box_id=354058,enabled=1 },
[5] = { id=5,rotation_idx=4,boss_id=2084,weak_elem=2,skin_shard_id=134011,select_box_id=354059,enabled=1 },
[6] = { id=6,rotation_idx=5,boss_id=2045,weak_elem=5,skin_shard_id=134020,select_box_id=354060,enabled=1 },
[7] = { id=7,rotation_idx=6,boss_id=2048,weak_elem=3,skin_shard_id=134000,select_box_id=354061,enabled=0 },
[8] = { id=8,rotation_idx=7,boss_id=2035,weak_elem=4,skin_shard_id=134008,select_box_id=354062,enabled=0 }
}
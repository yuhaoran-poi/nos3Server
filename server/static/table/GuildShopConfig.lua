---@class GuildShopConfig_cfg
---@field public id integer @商品ID
---@field public shelf_type integer @货架(1常驻/2二期战功)
---@field public unlock_building_lv integer @百宝阁解锁等级
---@field public cost_coin_id integer @消耗货币ID
---@field public default_price integer @原价
---@field public allow_discount integer @允许打折(1是0原价)
---@field public reward_type integer @奖励类型(1货币/2道具)
---@field public reward_id integer @奖励ID
---@field public reward_num integer @奖励数量
---@field public quota_type integer @限购类型(2永久/3日/4周)
---@field public quota_num integer @基础限购
---@field public lv10_bonus_quota integer @Lv10扩容
---@field public lv20_bonus_quota integer @Lv20扩容
---@field public is_bound integer @强制绑定(恒1)
---@field public enabled integer @启用(1开/0关)
return {
[1001] = { id=1001,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=120,allow_discount=1,reward_type=2,reward_id=354019,reward_num=1,quota_type=3,quota_num=10,lv10_bonus_quota=5,lv20_bonus_quota=10,is_bound=1,enabled=1 },
[1002] = { id=1002,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=80,allow_discount=1,reward_type=1,reward_id=36,reward_num=1000,quota_type=3,quota_num=10,lv10_bonus_quota=5,lv20_bonus_quota=10,is_bound=1,enabled=1 },
[1003] = { id=1003,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=80,allow_discount=1,reward_type=1,reward_id=37,reward_num=1000,quota_type=3,quota_num=10,lv10_bonus_quota=5,lv20_bonus_quota=10,is_bound=1,enabled=1 },
[1004] = { id=1004,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=60,allow_discount=1,reward_type=2,reward_id=354023,reward_num=2,quota_type=3,quota_num=5,lv10_bonus_quota=3,lv20_bonus_quota=5,is_bound=1,enabled=1 },
[1005] = { id=1005,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=70,allow_discount=1,reward_type=2,reward_id=354021,reward_num=2,quota_type=3,quota_num=5,lv10_bonus_quota=3,lv20_bonus_quota=5,is_bound=1,enabled=1 },
[1006] = { id=1006,shelf_type=1,unlock_building_lv=3,cost_coin_id=26,default_price=75,allow_discount=1,reward_type=2,reward_id=354022,reward_num=2,quota_type=3,quota_num=5,lv10_bonus_quota=3,lv20_bonus_quota=5,is_bound=1,enabled=1 },
[1101] = { id=1101,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=260,allow_discount=1,reward_type=1,reward_id=102,reward_num=1,quota_type=4,quota_num=1,lv10_bonus_quota=1,lv20_bonus_quota=2,is_bound=1,enabled=1 },
[1102] = { id=1102,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=260,allow_discount=1,reward_type=1,reward_id=104,reward_num=1,quota_type=4,quota_num=1,lv10_bonus_quota=1,lv20_bonus_quota=2,is_bound=1,enabled=1 },
[1103] = { id=1103,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=260,allow_discount=1,reward_type=1,reward_id=106,reward_num=1,quota_type=4,quota_num=1,lv10_bonus_quota=1,lv20_bonus_quota=2,is_bound=1,enabled=1 },
[1104] = { id=1104,shelf_type=1,unlock_building_lv=1,cost_coin_id=26,default_price=260,allow_discount=1,reward_type=1,reward_id=108,reward_num=1,quota_type=4,quota_num=1,lv10_bonus_quota=1,lv20_bonus_quota=2,is_bound=1,enabled=1 },
[1105] = { id=1105,shelf_type=1,unlock_building_lv=3,cost_coin_id=26,default_price=220,allow_discount=1,reward_type=2,reward_id=354034,reward_num=1,quota_type=4,quota_num=3,lv10_bonus_quota=2,lv20_bonus_quota=4,is_bound=1,enabled=1 },
[1106] = { id=1106,shelf_type=1,unlock_building_lv=3,cost_coin_id=26,default_price=220,allow_discount=1,reward_type=2,reward_id=354033,reward_num=1,quota_type=4,quota_num=3,lv10_bonus_quota=2,lv20_bonus_quota=4,is_bound=1,enabled=1 },
[1107] = { id=1107,shelf_type=1,unlock_building_lv=5,cost_coin_id=26,default_price=300,allow_discount=1,reward_type=2,reward_id=354032,reward_num=1,quota_type=4,quota_num=2,lv10_bonus_quota=1,lv20_bonus_quota=3,is_bound=1,enabled=1 },
[1108] = { id=1108,shelf_type=1,unlock_building_lv=5,cost_coin_id=26,default_price=420,allow_discount=1,reward_type=2,reward_id=354054,reward_num=1,quota_type=4,quota_num=2,lv10_bonus_quota=2,lv20_bonus_quota=4,is_bound=1,enabled=1 },
[1109] = { id=1109,shelf_type=1,unlock_building_lv=8,cost_coin_id=26,default_price=2800,allow_discount=0,reward_type=1,reward_id=36,reward_num=100000,quota_type=4,quota_num=1,lv10_bonus_quota=0,lv20_bonus_quota=1,is_bound=1,enabled=1 },
[1110] = { id=1110,shelf_type=1,unlock_building_lv=8,cost_coin_id=26,default_price=2800,allow_discount=0,reward_type=1,reward_id=37,reward_num=100000,quota_type=4,quota_num=1,lv10_bonus_quota=0,lv20_bonus_quota=1,is_bound=1,enabled=1 },
[1201] = { id=1201,shelf_type=1,unlock_building_lv=10,cost_coin_id=26,default_price=1200,allow_discount=0,reward_type=2,reward_id=334004,reward_num=1,quota_type=2,quota_num=1,lv10_bonus_quota=0,lv20_bonus_quota=0,is_bound=1,enabled=1 },
[1202] = { id=1202,shelf_type=1,unlock_building_lv=15,cost_coin_id=26,default_price=2000,allow_discount=0,reward_type=2,reward_id=334003,reward_num=1,quota_type=2,quota_num=1,lv10_bonus_quota=0,lv20_bonus_quota=0,is_bound=1,enabled=1 },
[2001] = { id=2001,shelf_type=2,unlock_building_lv=5,cost_coin_id=43,default_price=600,allow_discount=0,reward_type=2,reward_id=354045,reward_num=1,quota_type=4,quota_num=2,lv10_bonus_quota=0,lv20_bonus_quota=0,is_bound=1,enabled=0 },
[2002] = { id=2002,shelf_type=2,unlock_building_lv=15,cost_coin_id=43,default_price=1800,allow_discount=0,reward_type=2,reward_id=334001,reward_num=1,quota_type=2,quota_num=1,lv10_bonus_quota=0,lv20_bonus_quota=0,is_bound=1,enabled=0 }
}
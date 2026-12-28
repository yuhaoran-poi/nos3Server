---@class GuildBossMilestoneConfig_cfg
---@field public id integer @档位ID(1-4)
---@field public unlock_tower_lv integer @镇妖台等级门槛
---@field public breaks_per_cap_x100 integer @每上限人数基准管数x100
---@field public reward_contribute integer @贡献点奖励
---@field public reward_coin36 integer @法器强化石(Coin 36)
return {
[1] = { id=1,unlock_tower_lv=5,breaks_per_cap_x100=100,reward_contribute=60,reward_coin36=20 },
[2] = { id=2,unlock_tower_lv=10,breaks_per_cap_x100=200,reward_contribute=100,reward_coin36=40 },
[3] = { id=3,unlock_tower_lv=15,breaks_per_cap_x100=350,reward_contribute=150,reward_coin36=60 },
[4] = { id=4,unlock_tower_lv=20,breaks_per_cap_x100=500,reward_contribute=220,reward_coin36=100 }
}
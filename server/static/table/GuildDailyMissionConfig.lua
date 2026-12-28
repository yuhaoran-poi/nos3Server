---@class GuildDailyMissionConfig_cfg
---@field public id integer @任务ID
---@field public unlock_level integer @解锁账户等级
---@field public target1 integer @条件ID(对齐MissionDef)
---@field public target1_data integer @目标进度
---@field public target1_param1 integer @参数1
---@field public target1_param2 integer @参数2
---@field public target1_arr integer[] @数组参数
---@field public reward_contribute integer @个人贡献点
---@field public reward_guild_fund integer @宗门资金
---@field public weight integer @抽取权重
return {
[30001] = { id=30001,unlock_level=10,target1=44,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30002] = { id=30002,unlock_level=10,target1=45,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30003] = { id=30003,unlock_level=10,target1=13,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={1001,1002,1003,1004,1005,1006},reward_contribute=40,reward_guild_fund=10,weight=90 },
[30007] = { id=30007,unlock_level=10,target1=7,target1_data=20,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30008] = { id=30008,unlock_level=10,target1=54,target1_data=5,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30009] = { id=30009,unlock_level=10,target1=38,target1_data=1000000,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=90 },
[30010] = { id=30010,unlock_level=10,target1=94,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=80 },
[30011] = { id=30011,unlock_level=10,target1=95,target1_data=2,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30012] = { id=30012,unlock_level=10,target1=96,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=100 },
[30013] = { id=30013,unlock_level=10,target1=97,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=80 },
[30014] = { id=30014,unlock_level=10,target1=98,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=90 },
[30015] = { id=30015,unlock_level=10,target1=99,target1_data=1,target1_param1=0,target1_param2=0,target1_arr={},reward_contribute=40,reward_guild_fund=10,weight=80 }
}
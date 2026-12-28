---@class GuildWarScaleConfig_cfg
---@field public id integer @规模ID
---@field public team_size integer @单宗人数
---@field public total_players integer @总人数
---@field public min_week_active integer @最低周活跃人数
---@field public init_respawn_pool integer @初始复活池
---@field public sect_weekly_fund_cap integer @每周资金/赛季分计奖场数
---@field public fund_rank1 integer @第1名资金
---@field public fund_rank2 integer @第2名资金
---@field public fund_rank3 integer @第3名资金
---@field public merit_rank1 integer @第1名功勋
---@field public merit_rank2 integer @第2名功勋
---@field public merit_rank3 integer @第3名功勋
return {
[1] = { id=1,team_size=10,total_players=30,min_week_active=10,init_respawn_pool=40,sect_weekly_fund_cap=2,fund_rank1=25000,fund_rank2=15000,fund_rank3=10000,merit_rank1=350,merit_rank2=220,merit_rank3=130 }
}
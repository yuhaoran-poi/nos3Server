---@class InviteConfig_cfg
---@field public id integer @配置ID
---@field public new_player_max_level integer @新玩家最高等级(含, <10级即9)
---@field public new_player_max_reg_days integer @新玩家注册天数上限(0不限)
---@field public max_active_slots integer @同时最大绑定席位
---@field public weekly_cycle_limit integer @每周循环领奖上限(0不限)
---@field public cycle_box_cost integer @循环古董礼盒所需积分
---@field public full_tier_level integer @好友满档等级
---@field public cycle_box_rewards table @循环古董礼盒奖励
return {
[1] = { id=1,new_player_max_level=9,new_player_max_reg_days=0,max_active_slots=5,weekly_cycle_limit=30,cycle_box_cost=100,full_tier_level=40,cycle_box_rewards={[354019]=2,[354045]=1} }
}
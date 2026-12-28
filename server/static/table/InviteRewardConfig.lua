---@class InviteRewardConfig_cfg
---@field public id integer @奖励ID
---@field public reward_type integer @奖励类型 1-累计邀请人数 2-好友等级达标(按人头循环) 3-受邀新玩家成长 4-好友满档(40级)累计大奖
---@field public target_value integer @目标值(人数或等级)
---@field public cycle_score integer @附赠循环积分
---@field public rewards table @常规道具奖励
---@field public unique_rewards table @唯一道具/坐骑奖励
---@field public sort_order integer @排序
return {
[1001] = { id=1001,reward_type=1,target_value=1,cycle_score=0,rewards={[354043]=1},unique_rewards={},sort_order=1 },
[1002] = { id=1002,reward_type=1,target_value=3,cycle_score=0,rewards={[354044]=1,[354019]=1},unique_rewards={},sort_order=2 },
[1003] = { id=1003,reward_type=1,target_value=5,cycle_score=0,rewards={[354044]=2,[354019]=1},unique_rewards={},sort_order=3 },
[1004] = { id=1004,reward_type=1,target_value=10,cycle_score=0,rewards={[354045]=1,[354019]=2},unique_rewards={},sort_order=4 },
[2001] = { id=2001,reward_type=2,target_value=15,cycle_score=15,rewards={[354043]=1},unique_rewards={},sort_order=1 },
[2002] = { id=2002,reward_type=2,target_value=25,cycle_score=25,rewards={[354044]=1,[354019]=1},unique_rewards={},sort_order=2 },
[2003] = { id=2003,reward_type=2,target_value=40,cycle_score=60,rewards={[354045]=1,[354019]=2},unique_rewards={},sort_order=3 },
[3001] = { id=3001,reward_type=3,target_value=0,cycle_score=0,rewards={[354043]=2},unique_rewards={},sort_order=1 },
[3002] = { id=3002,reward_type=3,target_value=10,cycle_score=0,rewards={[354044]=1,[354019]=1},unique_rewards={},sort_order=2 },
[3003] = { id=3003,reward_type=3,target_value=20,cycle_score=0,rewards={[354045]=1,[354019]=1},unique_rewards={},sort_order=3 },
[3004] = { id=3004,reward_type=3,target_value=30,cycle_score=0,rewards={[354051]=2,[354019]=2},unique_rewards={},sort_order=4 },
[4001] = { id=4001,reward_type=4,target_value=1,cycle_score=0,rewards={[354045]=2,[354019]=2},unique_rewards={},sort_order=1 },
[4002] = { id=4002,reward_type=4,target_value=3,cycle_score=0,rewards={[354046]=2,[354051]=2},unique_rewards={},sort_order=2 },
[4003] = { id=4003,reward_type=4,target_value=5,cycle_score=0,rewards={[354046]=3},unique_rewards={[500027]=1},sort_order=3 }
}
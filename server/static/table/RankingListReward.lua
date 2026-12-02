---@class RankingListReward_cfg
---@field public id integer @
---@field public ranking_range table @排名范围(包含最大值最小值) key-最小排名，value-最大排名
---@field public reward_id integer[] @奖励id 读取RankingListRewardPool表
return {
[1] = { id=1,ranking_range={[1]=1},reward_id={1} },
[2] = { id=2,ranking_range={[2]=2},reward_id={2} },
[3] = { id=3,ranking_range={[3]=10},reward_id={3} },
[4] = { id=4,ranking_range={[11]=20},reward_id={4} },
[5] = { id=5,ranking_range={[21]=100},reward_id={5} }
}
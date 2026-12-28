---@class GhostArenaReward_cfg
---@field public id integer @配置行ID(100..105胜场结算,201..206段位晋级,301..305轮次商店权重)
---@field public category integer @分类(1=单局0..5胜结算,2=6大段位阶梯与首晋奖,3=R1..R5+商店权重)
---@field public key_val integer @检索键(分类1=胜场0..5;分类2=段位积分下限;分类3=轮次1..5)
---@field public score_delta integer @单局结算段位分变化(仅分类1使用)
---@field public daily_reward table @每日满额前3局发放奖励<道具或货币ID:数量>(仅分类1;1灵币/32精魄/34221技能锁)
---@field public first_reward table @首次晋升该段位一次性奖励<ID:数量>(仅分类2;83003..83005诡器胚/34223煞源精魄)
---@field public shop_weights integer[] @商店白,蓝,紫,金刷新权重数组(仅分类3使用;4项之和=10000)
---@field public match_bucket integer @异步快照匹配桶编号(1..6,仅分类2使用)
---@field public bonus_pool_id integer @额外概率奖励技能书池ID(AllTagPool.id,如20013蓝/20014紫,0=无)
---@field public bonus_rate_pct integer @额外技能书池触发概率万分比(10000=100%必出)
---@field public upgrade_pool_id integer @额外奖励升档技能书池ID(如20015金,0=无)
---@field public upgrade_rate_pct integer @升档替换概率万分比(如1500=15%紫升金)
return {
[100] = { id=100,category=1,key_val=0,score_delta=-15,daily_reward={[1]=3000,[32]=10},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[101] = { id=101,category=1,key_val=1,score_delta=-5,daily_reward={[1]=5000,[32]=20},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[102] = { id=102,category=1,key_val=2,score_delta=5,daily_reward={[1]=8000,[32]=35},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[103] = { id=103,category=1,key_val=3,score_delta=15,daily_reward={[1]=12000,[32]=55},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[104] = { id=104,category=1,key_val=4,score_delta=25,daily_reward={[1]=18000,[32]=80,[34221]=1},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=20013,bonus_rate_pct=3500,upgrade_pool_id=0,upgrade_rate_pct=0 },
[105] = { id=105,category=1,key_val=5,score_delta=40,daily_reward={[1]=25000,[32]=120,[34221]=1},first_reward={},shop_weights={},match_bucket=0,bonus_pool_id=20014,bonus_rate_pct=10000,upgrade_pool_id=20015,upgrade_rate_pct=1500 },
[201] = { id=201,category=2,key_val=0,score_delta=0,daily_reward={},first_reward={[1]=10000,[32]=30},shop_weights={},match_bucket=1,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[202] = { id=202,category=2,key_val=1150,score_delta=0,daily_reward={},first_reward={[1]=20000,[32]=60,[34221]=2},shop_weights={},match_bucket=2,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[203] = { id=203,category=2,key_val=1350,score_delta=0,daily_reward={},first_reward={[1]=35000,[32]=120,[34221]=3},shop_weights={},match_bucket=3,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[204] = { id=204,category=2,key_val=1650,score_delta=0,daily_reward={},first_reward={[1]=50000,[32]=200,[34221]=5,[83003]=1},shop_weights={},match_bucket=4,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[205] = { id=205,category=2,key_val=2000,score_delta=0,daily_reward={},first_reward={[1]=80000,[32]=350,[34221]=8,[83004]=1,[34223]=1},shop_weights={},match_bucket=5,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[206] = { id=206,category=2,key_val=2500,score_delta=0,daily_reward={},first_reward={[1]=120000,[32]=500,[34221]=12,[83005]=1,[34223]=2},shop_weights={},match_bucket=6,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[301] = { id=301,category=3,key_val=1,score_delta=0,daily_reward={},first_reward={},shop_weights={7000,3000,0,0},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[302] = { id=302,category=3,key_val=2,score_delta=0,daily_reward={},first_reward={},shop_weights={4500,4000,1500,0},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[303] = { id=303,category=3,key_val=3,score_delta=0,daily_reward={},first_reward={},shop_weights={2500,4000,2700,800},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[304] = { id=304,category=3,key_val=4,score_delta=0,daily_reward={},first_reward={},shop_weights={1500,3200,3500,1800},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[305] = { id=305,category=3,key_val=5,score_delta=0,daily_reward={},first_reward={},shop_weights={1000,2500,4000,2500},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[306] = { id=306,category=3,key_val=6,score_delta=0,daily_reward={},first_reward={},shop_weights={0,2200,4600,3200},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[307] = { id=307,category=3,key_val=7,score_delta=0,daily_reward={},first_reward={},shop_weights={0,1500,4500,4000},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 },
[308] = { id=308,category=3,key_val=8,score_delta=0,daily_reward={},first_reward={},shop_weights={0,1000,4200,4800},match_bucket=0,bonus_pool_id=0,bonus_rate_pct=0,upgrade_pool_id=0,upgrade_rate_pct=0 }
}
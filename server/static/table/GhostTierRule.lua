---@class GhostTierRule_cfg
---@field public id integer @灵宠级别ID(1鬼奴..5鬼王)
---@field public base_life integer @初始阴寿
---@field public max_life integer @阴寿上限
---@field public init_skill_min integer @初始被动下限
---@field public init_skill_max integer @初始被动上限
---@field public quality_weights table @被动品质抽取权重<品质:万分比>
---@field public fuse_cost table @融合精魄消耗<Coin32:数量>
---@field public fuse_level_diff integer @融合允许最大级别差(0=必须同级)
---@field public recycle_base_coin integer @凡品分解返还精魄基数
---@field public recycle_named_soul_cnt integer @分解固定返还指名魂魄数
---@field public generic_soul_id integer @对应兜底通用魂魄ID
---@field public generic_soul_recycle_coin integer @单枚通用魂魄分解精魄
---@field public sealed_item_id integer @封灵魂瓮唯一道具ID(UniqueItem 882001..882005；同时承接召唤入仓库与封灵入瓮)
---@field public init_trade_cnt integer @新召唤灵宠初始可交易次数
---@field public skill_lock_costs integer[] @打书锁1~5格消耗技能锁(34221)数量梯队
---@field public seal_cost table @成品灵宠封灵入瓮消耗<Coin32:精魄>(1.C方案:固定20精魄，不再消耗34222)
---@field public patrol_base_coin integer @养灵殿夜游4h基础精魄产出(乘以GhostUpLv.recycle_factor_pct与时长倍率)
---@field public patrol_drop_pool table @养灵殿夜游掉落43xxx制造材料池<道具ID:万分比权重>(和=10000)
return {
[1] = { id=1,base_life=1000,max_life=1000,init_skill_min=0,init_skill_max=6,quality_weights={[1]=1000,[2]=4000,[3]=3000,[4]=1500,[5]=350,[6]=100,[7]=50},fuse_cost={[32]=100},fuse_level_diff=0,recycle_base_coin=10,recycle_named_soul_cnt=1,generic_soul_id=35000,generic_soul_recycle_coin=1,sealed_item_id=882001,init_trade_cnt=1,skill_lock_costs={1,3,8,20,40},seal_cost={[32]=20},patrol_base_coin=8,patrol_drop_pool={[43000]=2500,[43004]=2500,[43026]=2500,[43029]=2500} },
[2] = { id=2,base_life=1000,max_life=1000,init_skill_min=0,init_skill_max=6,quality_weights={[1]=1000,[2]=4000,[3]=3000,[4]=1500,[5]=350,[6]=100,[7]=50},fuse_cost={[32]=100},fuse_level_diff=0,recycle_base_coin=20,recycle_named_soul_cnt=1,generic_soul_id=35001,generic_soul_recycle_coin=2,sealed_item_id=882002,init_trade_cnt=1,skill_lock_costs={1,3,8,20,40},seal_cost={[32]=20},patrol_base_coin=12,patrol_drop_pool={[43008]=2500,[43034]=2500,[43035]=2500,[43060]=2500} },
[3] = { id=3,base_life=1000,max_life=1000,init_skill_min=0,init_skill_max=6,quality_weights={[1]=1000,[2]=4000,[3]=3000,[4]=1500,[5]=350,[6]=100,[7]=50},fuse_cost={[32]=100},fuse_level_diff=0,recycle_base_coin=60,recycle_named_soul_cnt=1,generic_soul_id=35002,generic_soul_recycle_coin=5,sealed_item_id=882003,init_trade_cnt=1,skill_lock_costs={1,3,8,20,40},seal_cost={[32]=20},patrol_base_coin=20,patrol_drop_pool={[43014]=2500,[43040]=2500,[43066]=2500,[43067]=2500} },
[4] = { id=4,base_life=1000,max_life=1000,init_skill_min=0,init_skill_max=6,quality_weights={[1]=1000,[2]=4000,[3]=3000,[4]=1500,[5]=350,[6]=100,[7]=50},fuse_cost={[32]=100},fuse_level_diff=0,recycle_base_coin=200,recycle_named_soul_cnt=1,generic_soul_id=35003,generic_soul_recycle_coin=10,sealed_item_id=882004,init_trade_cnt=1,skill_lock_costs={1,3,8,20,40},seal_cost={[32]=20},patrol_base_coin=30,patrol_drop_pool={[43019]=2500,[43045]=2500,[43071]=2500,[43072]=2500} },
[5] = { id=5,base_life=1000,max_life=1000,init_skill_min=0,init_skill_max=6,quality_weights={[1]=1000,[2]=4000,[3]=3000,[4]=1500,[5]=350,[6]=100,[7]=50},fuse_cost={[32]=100},fuse_level_diff=0,recycle_base_coin=250,recycle_named_soul_cnt=1,generic_soul_id=35004,generic_soul_recycle_coin=15,sealed_item_id=882005,init_trade_cnt=1,skill_lock_costs={1,3,8,20,40},seal_cost={[32]=20},patrol_base_coin=45,patrol_drop_pool={[43023]=2500,[43049]=2500,[43075]=2500,[43076]=2500} }
}
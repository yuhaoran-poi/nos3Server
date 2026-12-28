---@class GuildBossStageConfig_cfg
---@field public id integer @主键ID
---@field public acc_lv_min integer @账户等级下限
---@field public acc_lv_max integer @账户等级上限
---@field public lv_scale_bp integer @等级段缩放万分比
---@field public tier integer @档位(1-4)
---@field public score_threshold integer @达标分数线
---@field public reward_contribute integer @贡献点奖励
---@field public reward_lingbi integer @灵币奖励(Coin 1)
---@field public score_hard_cap integer @服务端反作弊硬帽
return {
[101] = { id=101,acc_lv_min=1,acc_lv_max=19,lv_scale_bp=5000,tier=1,score_threshold=30000,reward_contribute=15,reward_lingbi=200000,score_hard_cap=500000 },
[102] = { id=102,acc_lv_min=1,acc_lv_max=19,lv_scale_bp=5000,tier=2,score_threshold=60000,reward_contribute=30,reward_lingbi=400000,score_hard_cap=500000 },
[103] = { id=103,acc_lv_min=1,acc_lv_max=19,lv_scale_bp=5000,tier=3,score_threshold=100000,reward_contribute=50,reward_lingbi=700000,score_hard_cap=500000 },
[104] = { id=104,acc_lv_min=1,acc_lv_max=19,lv_scale_bp=5000,tier=4,score_threshold=130000,reward_contribute=80,reward_lingbi=1000000,score_hard_cap=500000 },
[201] = { id=201,acc_lv_min=20,acc_lv_max=39,lv_scale_bp=8500,tier=1,score_threshold=51000,reward_contribute=15,reward_lingbi=200000,score_hard_cap=800000 },
[202] = { id=202,acc_lv_min=20,acc_lv_max=39,lv_scale_bp=8500,tier=2,score_threshold=102000,reward_contribute=30,reward_lingbi=400000,score_hard_cap=800000 },
[203] = { id=203,acc_lv_min=20,acc_lv_max=39,lv_scale_bp=8500,tier=3,score_threshold=170000,reward_contribute=50,reward_lingbi=700000,score_hard_cap=800000 },
[204] = { id=204,acc_lv_min=20,acc_lv_max=39,lv_scale_bp=8500,tier=4,score_threshold=221000,reward_contribute=80,reward_lingbi=1000000,score_hard_cap=800000 },
[301] = { id=301,acc_lv_min=40,acc_lv_max=500,lv_scale_bp=10000,tier=1,score_threshold=60000,reward_contribute=15,reward_lingbi=200000,score_hard_cap=1500000 },
[302] = { id=302,acc_lv_min=40,acc_lv_max=500,lv_scale_bp=10000,tier=2,score_threshold=120000,reward_contribute=30,reward_lingbi=400000,score_hard_cap=1500000 },
[303] = { id=303,acc_lv_min=40,acc_lv_max=500,lv_scale_bp=10000,tier=3,score_threshold=200000,reward_contribute=50,reward_lingbi=700000,score_hard_cap=1500000 },
[304] = { id=304,acc_lv_min=40,acc_lv_max=500,lv_scale_bp=10000,tier=4,score_threshold=260000,reward_contribute=80,reward_lingbi=1000000,score_hard_cap=1500000 }
}
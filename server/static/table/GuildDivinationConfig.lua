---@class GuildDivinationConfig_cfg
---@field public id integer @签ID
---@field public fortune_key string @签文Key
---@field public tier integer @签等(1上上/2上/3中/4下/5大凶/6紫气)
---@field public req_building_lv integer @最低灵签阁等级
---@field public is_hidden integer @是否隐藏(1是0否)
---@field public effect_type integer @效果类型
---@field public param1 integer @参数1
---@field public param2 integer @参数2
return {
[1] = { id=1,fortune_key="juyi_x2",tier=1,req_building_lv=5,is_hidden=0,effect_type=1,param1=20000,param2=0 },
[2] = { id=2,fortune_key="dianshi_chengjin",tier=1,req_building_lv=1,is_hidden=0,effect_type=2,param1=3000,param2=1000 },
[3] = { id=3,fortune_key="baibao_huimin",tier=1,req_building_lv=10,is_hidden=0,effect_type=3,param1=1500,param2=0 },
[4] = { id=4,fortune_key="xianghuo_ds",tier=2,req_building_lv=1,is_hidden=0,effect_type=4,param1=3000,param2=0 },
[5] = { id=5,fortune_key="fuze_mianchang",tier=2,req_building_lv=1,is_hidden=0,effect_type=5,param1=3000,param2=0 },
[6] = { id=6,fortune_key="miaoshou_zy",tier=2,req_building_lv=3,is_hidden=0,effect_type=6,param1=20000,param2=2 },
[7] = { id=7,fortune_key="pingan_ss",tier=3,req_building_lv=1,is_hidden=0,effect_type=7,param1=354023,param2=3 },
[8] = { id=8,fortune_key="xiaoyou_jz",tier=3,req_building_lv=1,is_hidden=0,effect_type=7,param1=354021,param2=3 },
[9] = { id=9,fortune_key="pocai_yinfu",tier=4,req_building_lv=1,is_hidden=0,effect_type=8,param1=4000,param2=5000 },
[10] = { id=10,fortune_key="daxiong",tier=5,req_building_lv=1,is_hidden=0,effect_type=9,param1=1000,param2=0 },
[11] = { id=11,fortune_key="ziqi_donglai",tier=6,req_building_lv=1,is_hidden=1,effect_type=10,param1=20000,param2=2000 }
}
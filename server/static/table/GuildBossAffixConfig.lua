---@class GuildBossAffixConfig_cfg
---@field public id integer @词条ID
---@field public affix_type integer @类型(1弱点/2合击)
---@field public week_mod integer @周序号取模
---@field public element_or_tag string @元素属性或Tag
---@field public dmg_bonus_bp integer @伤害加成万分比
---@field public break_bonus_bp integer @破盾加成万分比
---@field public trigger_param integer @触发参数
---@field public duration_sec integer @持续秒数
return {
[101] = { id=101,affix_type=1,week_mod=0,element_or_tag="GoldAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[102] = { id=102,affix_type=1,week_mod=1,element_or_tag="WaterAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[103] = { id=103,affix_type=1,week_mod=2,element_or_tag="WoodAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[104] = { id=104,affix_type=1,week_mod=3,element_or_tag="FireAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[105] = { id=105,affix_type=1,week_mod=4,element_or_tag="SoilAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[106] = { id=106,affix_type=1,week_mod=5,element_or_tag="YangAtk",dmg_bonus_bp=1500,break_bonus_bp=3500,trigger_param=0,duration_sec=0 },
[201] = { id=201,affix_type=2,week_mod=0,element_or_tag="Event.VirtualBarBreak",dmg_bonus_bp=2000,break_bonus_bp=0,trigger_param=1,duration_sec=15 },
[202] = { id=202,affix_type=2,week_mod=1,element_or_tag="AttackType.MainStart",dmg_bonus_bp=2500,break_bonus_bp=0,trigger_param=2,duration_sec=12 },
[203] = { id=203,affix_type=2,week_mod=2,element_or_tag="AttackType.Weapon",dmg_bonus_bp=0,break_bonus_bp=3000,trigger_param=30,duration_sec=8 },
[204] = { id=204,affix_type=2,week_mod=3,element_or_tag="AtkCriticalDamage",dmg_bonus_bp=3000,break_bonus_bp=10000,trigger_param=60,duration_sec=60 }
}
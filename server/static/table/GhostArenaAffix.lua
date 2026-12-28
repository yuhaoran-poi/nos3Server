---@class GhostArenaAffix_cfg
---@field public id integer @词缀/天赋/奇遇唯一ID(101..109开局天赋,201..206第3轮奇遇,301..306每周天时)
---@field public category integer @分类(1=开局道法阵基天赋3选1,2=第3轮中盘奇遇3选1,3=每周天时词缀轮换)
---@field public trigger_round integer @触发轮次(1=开局选天赋,3=第3轮整备前选奇遇,0=全周全局生效)
---@field public weight integer @随机抽取权重(每周天时固定0按week_idx%6+1轮换)
---@field public param_str string @结构化参数串(服务端解析)
---@field public desc string @玩家界面展示效果描述
return {
[101] = { id=101,category=1,trigger_round=1,weight=1000,param_str="solo_core_pm=14500;other_pm=8500",desc="阵眼主将吃1.45倍诡袋增益，其余2宠0.85倍" },
[102] = { id=102,category=1,trigger_round=1,weight=1000,param_str="per_elem_final_pct=10",desc="上阵灵宠每多1种元素，全队全伤害加成+10%" },
[103] = { id=103,category=1,trigger_round=1,weight=1000,param_str="init_gold=4;free_refresh=2",desc="开局+4斗灵钱，且前2次鬼市刷新免费" },
[104] = { id=104,category=1,trigger_round=1,weight=950,param_str="extra_unlock_cells=3",desc="开局立刻获得3点扩格点数，先行展开诡袋" },
[105] = { id=105,category=1,trigger_round=1,weight=900,param_str="grant_piece=1018;grant_curse=1099",desc="开局赠送「铜香炉」×1与「业障死灰」×1" },
[106] = { id=106,category=1,trigger_round=1,weight=950,param_str="speed_pct=18;final_pct=12",desc="全队移动速率+18%，全伤害加成+12%" },
[201] = { id=201,category=2,trigger_round=3,weight=1000,param_str="free_upgrade_star=1",desc="随机选定诡袋内1件非诅咒物件直升+1★(上限3★)" },
[202] = { id=202,category=2,trigger_round=3,weight=950,param_str="grant_piece=1012;gold=4",desc="赠送「刽子手血布」×1与4斗灵钱" },
[203] = { id=203,category=2,trigger_round=3,weight=950,param_str="cleanse_curse_gold=4",desc="净化诡袋内全部「业障死灰」，每块反奖4斗灵钱" },
[204] = { id=204,category=2,trigger_round=3,weight=1000,param_str="heal_life=1;full_life_gold=6;gold=4",desc="回复1颗已损魂火(满则改获6斗灵钱)并再获4斗灵钱" },
[205] = { id=205,category=2,trigger_round=3,weight=950,param_str="extra_unlock_cells=3",desc="立即获得3点扩格点数" },
[206] = { id=206,category=2,trigger_round=3,weight=850,param_str="cost_life=1;gold=8;grant_piece=1028",desc="魂火>1时耗1魂火换8斗灵钱与「怨煞画皮」×1" },
[301] = { id=301,category=3,trigger_round=0,weight=0,param_str="wx_atk=25;school_weight_5=2500",desc="本周全队全属性攻击+25，鬼市五行与雷击木权重提升" },
[302] = { id=302,category=3,trigger_round=0,weight=0,param_str="exec_pct=15;shield_pm=-1000",desc="本周半血斩杀伤害+15%，但开场护盾值-10%" },
[303] = { id=303,category=3,trigger_round=0,weight=0,param_str="def_flat=60;crit_res=8",desc="本周全队防御力+60，暴击抗性+8%" },
[401] = { id=401,category=4,trigger_round=4,weight=1000,param_str="grant_piece=1044",desc="免费获赠「三清镇魂幡」(T形定制法宝，全敌镇魂+群疗)" },
[402] = { id=402,category=4,trigger_round=4,weight=1000,param_str="grant_piece=1045",desc="免费获赠「锁魂玄铁链」(Z形玄甲，阵眼22%伤害分摊)" },
[403] = { id=403,category=4,trigger_round=4,weight=1000,param_str="grant_piece=1043",desc="免费获赠「七星桃木剑」(1×3定向斩击，尸鬼双倍撕防)" },
[404] = { id=404,category=4,trigger_round=4,weight=950,param_str="grant_piece=1042",desc="免费获赠「雷击木」(1×3雷阵，横前/竖后+感电)" },
[405] = { id=405,category=4,trigger_round=4,weight=950,param_str="grant_piece=1040",desc="免费获赠「太极八卦镜」(2×2化煞光柱，可合炼八卦炉)" },
[406] = { id=406,category=4,trigger_round=4,weight=950,param_str="grant_piece=1039",desc="免费获赠「照妖镜」(1×2扇形金光驱散50%护盾)" }
}
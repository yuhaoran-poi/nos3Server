---@class GuildWarDeployConfig_cfg
---@field public id integer @部署ID
---@field public category integer @类别(1战术符2阵地构筑3军令法宝)
---@field public unlock_altar_lv integer @灵脉祭坛解锁等级
---@field public chips_cost integer @灵筹消耗
---@field public max_alive_per_sect integer @单宗同时存活上限
---@field public cooldown_sec integer @冷却秒数
---@field public max_hp integer @最大生命值
---@field public require_command_bit integer @需Bit5指挥权(1是0否)
---@field public actor_class string @蓝图类路径
return {
[101] = { id=101,category=1,unlock_altar_lv=0,chips_cost=100,max_alive_per_sect=0,cooldown_sec=30,max_hp=0,require_command_bit=0,actor_class="BP_GW_Talisman_Blink" },
[102] = { id=102,category=1,unlock_altar_lv=0,chips_cost=150,max_alive_per_sect=0,cooldown_sec=45,max_hp=0,require_command_bit=0,actor_class="BP_GW_Talisman_Revive" },
[103] = { id=103,category=1,unlock_altar_lv=0,chips_cost=150,max_alive_per_sect=0,cooldown_sec=40,max_hp=0,require_command_bit=0,actor_class="BP_GW_Talisman_Reveal" },
[201] = { id=201,category=2,unlock_altar_lv=1,chips_cost=400,max_alive_per_sect=2,cooldown_sec=60,max_hp=12000,require_command_bit=0,actor_class="BP_GW_Deploy_FOB_T1" },
[202] = { id=202,category=2,unlock_altar_lv=5,chips_cost=350,max_alive_per_sect=4,cooldown_sec=45,max_hp=25000,require_command_bit=0,actor_class="BP_GW_Deploy_ShieldWall" },
[203] = { id=203,category=2,unlock_altar_lv=5,chips_cost=600,max_alive_per_sect=2,cooldown_sec=60,max_hp=15000,require_command_bit=0,actor_class="BP_GW_Deploy_Turret" },
[204] = { id=204,category=2,unlock_altar_lv=10,chips_cost=750,max_alive_per_sect=1,cooldown_sec=90,max_hp=24000,require_command_bit=0,actor_class="BP_GW_Deploy_FOB_T2" },
[205] = { id=205,category=2,unlock_altar_lv=10,chips_cost=500,max_alive_per_sect=1,cooldown_sec=75,max_hp=20000,require_command_bit=0,actor_class="BP_GW_Deploy_SpiritCart" },
[301] = { id=301,category=3,unlock_altar_lv=15,chips_cost=1200,max_alive_per_sect=1,cooldown_sec=120,max_hp=10000,require_command_bit=1,actor_class="BP_GW_Order_ThunderBarrage" },
[302] = { id=302,category=3,unlock_altar_lv=20,chips_cost=1500,max_alive_per_sect=1,cooldown_sec=180,max_hp=35000,require_command_bit=1,actor_class="BP_GW_Order_Airship" }
}
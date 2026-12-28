---@class SafeBoxExpansion_cfg
---@field public id integer @档位配置ID(1=T0基础,2=T1典藏,3=T2镇魂)
---@field public tier_name string @档位显示名
---@field public max_weight integer @最大负重(万分位:100000=10斤)
---@field public unlock_type integer @解锁方式(0=免费,1=灵石月卡,2=灵石赛季)
---@field public duration_days integer @有效天数(0=永久)
---@field public cost table @解锁/续费消耗<Coin2:灵石>
---@field public icon_id integer @图标对应道具ID
return {
[1] = { id=1,tier_name="基础乾坤匣",max_weight=100000,unlock_type=0,duration_days=0,cost={},icon_id=1120001 },
[2] = { id=2,tier_name="典藏乾坤匣",max_weight=250000,unlock_type=1,duration_days=30,cost={[2]=300},icon_id=1120002 },
[3] = { id=3,tier_name="镇魂乾坤匣",max_weight=450000,unlock_type=2,duration_days=90,cost={[2]=680},icon_id=1120003 }
}
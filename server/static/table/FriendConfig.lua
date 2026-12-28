---@class FriendConfig_cfg
---@field public id integer @唯一ID(必须为第一列且名称为id，类型为INT)
---@field public Friend_limit integer @好友列表上限
---@field public apply_limit integer @申请列表上限
---@field public Group_limit integer @分组上限
---@field public Blacklist_limit integer @黑名单上限
---@field public intimacy_week_limit integer @每周对局亲密度上限(送礼不计入)
---@field public intimacy_pve_add integer @PVE同房正常结算亲密度
---@field public intimacy_pvpve_add integer @PVPVE同小队结算基础亲密度
---@field public intimacy_pvpve_evac_bonus integer @PVPVE同小队共同撤离额外亲密度
---@field public intimacy_daily_gift_add integer @每日免费互赠香火亲密度
---@field public intimacy_min_build integer @建立亲密关系最低亲密度
---@field public relation_daolv_limit integer @道侣槽位上限
---@field public relation_jinlan_limit integer @金兰槽位上限
---@field public relation_zhiyou_limit integer @挚友槽位上限
---@field public relation_unbind_wait_sec integer @单方解除未回应自动生效秒数
---@field public recent_player_limit integer @最近同玩列表上限
---@field public intimacy_lv1_need integer @亲密等级Lv1阈值
---@field public intimacy_lv2_need integer @亲密等级Lv2阈值
---@field public intimacy_lv3_need integer @亲密等级Lv3阈值
---@field public intimacy_lv4_need integer @亲密等级Lv4阈值
---@field public pve_min_settle_sec integer @PVE亲密度最短有效在局秒数
return {
[1] = { id=1,Friend_limit=100,apply_limit=10,Group_limit=10,Blacklist_limit=50,intimacy_week_limit=2000,intimacy_pve_add=6,intimacy_pvpve_add=8,intimacy_pvpve_evac_bonus=4,intimacy_daily_gift_add=2,intimacy_min_build=100,relation_daolv_limit=1,relation_jinlan_limit=5,relation_zhiyou_limit=5,relation_unbind_wait_sec=86400,recent_player_limit=20,intimacy_lv1_need=100,intimacy_lv2_need=600,intimacy_lv3_need=1200,intimacy_lv4_need=2000,pve_min_settle_sec=180 }
}
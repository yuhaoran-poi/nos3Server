
Ñ%
activity.proto"á
PBWeekRotationView
activity_id (R
activityId
name (	Rname
sub_name (	RsubName#
activity_type (RactivityType
score (Rscore
round (Rround
	max_round (RmaxRound
locked (Rlocked

full_score	 (R	fullScore
tier_scores
 (R
tierScores
tier_chests (R
tierChests#
claimed_tiers (RclaimedTiers
end_ts (RendTs"≥
PBWeekRotationInfo
uid (Ruid
opened (Ropened

week_index (R	weekIndex
cycle_weeks (R
cycleWeeks3

activities (2.PBWeekRotationViewR
activities"/
PBGetWeekRotationInfoReqCmd
uid (Ruid"Ç
PBGetWeekRotationInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid'
info (2.PBWeekRotationInfoRinfo"É
PBClaimWeekRotationTierReqCmd
uid (Ruid
activity_id (R
activityId
tier (Rtier
	claim_all (RclaimAll"Ã
PBClaimWeekRotationTierRspCmd
code (Rcode
error (	Rerror
uid (Ruid
activity_id (R
activityId%
chests_granted (RchestsGranted'
info (2.PBWeekRotationInfoRinfo"R
PBWeekRotationSyncCmd
uid (Ruid'
info (2.PBWeekRotationInfoRinfo"c
PBWeekRotationNotifyCmd
uid (Ruid
notify_type (	R
notifyType
end_ts (RendTs"Ç
PBTestWeekRotationSettleReqCmd
uid (Ruid
chapter (Rchapter

difficulty (R
difficulty
times (Rtimes"v
PBTestWeekRotationSettleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
applied (Rapplied"˙
PBChosenTreasureChestView
box_id (RboxId
state (Rstate

start_time (R	startTime
end_time (RendTime
	ticket_id (RticketId
gift_lv (RgiftLv!
gift_claimed (RgiftClaimed
step_prices (R
stepPrices

slot_items	 (R	slotItems!
slot_weights
 (RslotWeights
drawn_slots (R
drawnSlots
cur_step (RcurStep"a
PBChosenTreasureChestInfo
uid (Ruid2
chests (2.PBChosenTreasureChestViewRchests"6
"PBGetChosenTreasureChestInfoReqCmd
uid (Ruid"ê
"PBGetChosenTreasureChestInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid.
info (2.PBChosenTreasureChestInfoRinfo"J
PBOpenChosenTreasureChestReqCmd
uid (Ruid
box_id (RboxId"›
PBOpenChosenTreasureChestRspCmd
code (Rcode
error (	Rerror
uid (Ruid
box_id (RboxId
step (Rstep
	hit_slots (RhitSlots
	hit_items (RhitItems
cur_step (RcurStep"a
$PBBuyChosenTreasureChestTicketReqCmd
uid (Ruid
box_id (RboxId
num (Rnum"§
$PBBuyChosenTreasureChestTicketRspCmd
code (Rcode
error (	Rerror
uid (Ruid
box_id (RboxId
num (Rnum
coin_id (RcoinId"M
"PBGetChosenTreasureChestGiftReqCmd
uid (Ruid
box_id (RboxId"ñ
"PBGetChosenTreasureChestGiftRspCmd
code (Rcode
error (	Rerror
uid (Ruid
box_id (RboxId

ticket_num (R	ticketNum"a
PBInviteFriendEntry
uid (Ruid
	nick_name (	RnickName
	max_level (RmaxLevel"P
PBInviteClaimedKey
	reward_id (RrewardId

target_uid (R	targetUid"π
PBInviteFriendInfo
uid (Ruid
inviter_uid (R
inviterUid!
inviter_name (	RinviterName.
total_bound_history (RtotalBoundHistory2
full_achieved_history (RfullAchievedHistory*
weekly_cycle_used (RweeklyCycleUsed
cycle_score (R
cycleScore,
cycle_boxes_opened (RcycleBoxesOpened0
invitees	 (2.PBInviteFriendEntryRinvitees<
claimed_records
 (2.PBInviteClaimedKeyRclaimedRecords")
PBGetInviteInfoReqCmd
uid (Ruid"|
PBGetInviteInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid'
info (2.PBInviteFriendInfoRinfo"H
PBBindInviterReqCmd
uid (Ruid
inviter_uid (R
inviterUid"z
PBBindInviterRspCmd
code (Rcode
error (	Rerror
uid (Ruid'
info (2.PBInviteFriendInfoRinfo"J
PBRemoveInviteeReqCmd
uid (Ruid
invitee_uid (R
inviteeUid"ù
PBRemoveInviteeRspCmd
code (Rcode
error (	Rerror
uid (Ruid
removed_uid (R
removedUid'
info (2.PBInviteFriendInfoRinfo"∑
PBClaimInviteRewardReqCmd
uid (Ruid
	reward_id (RrewardId

target_uid (R	targetUid&
claim_all_tiers (RclaimAllTiers$
open_cycle_box (RopenCycleBox"«
PBClaimInviteRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid#
granted_score (RgrantedScore 
sent_by_mail (R
sentByMail'
info (2.PBInviteFriendInfoRinfo"P
PBInviteInfoSyncCmd
uid (Ruid'
info (2.PBInviteFriendInfoRinfobproto3
≠K

item.proto"@
PBCoin
coin_id (RcoinId

coin_count (R	coinCount"
PBUserCoins-
coins (2.PBUserCoins.CoinsEntryRcoinsA

CoinsEntry
key (Rkey
value (2.PBCoinRvalue:8"9

PBBlessing
bless_id (RblessId
idx (Ridx"/
PBAttribute
id (Rid
val (Rval"0
PBTag
tag_id (RtagId
val (Rval"^
PBSkill
	config_id (RconfigId
star (Rstar"
star_fail_cnt (RstarFailCnt"É
PBDurabItem%
cur_durability (RcurDurability!
strong_value (RstrongValue*
repair_strong_cnt (RrepairStrongCnt"à
PBMagicItem%
cur_durability (RcurDurability!
strong_value (RstrongValue!
tabooword_id (RtaboowordId
	light_cnt (RlightCnt*
repair_strong_cnt (RrepairStrongCnt
tags (2.PBTagRtags'
ability_tag (2.PBTagR
abilityTag"ã
PBDiagramsCard%
cur_durability (RcurDurability!
strong_value (RstrongValue!
tabooword_id (RtaboowordId
	light_cnt (RlightCnt*
repair_strong_cnt (RrepairStrongCnt
tags (2.PBTagRtags'
ability_tag (2.PBTagR
abilityTag"à
PBSpaceRing%
cur_durability (RcurDurability!
strong_value (RstrongValue!
tabooword_id (RtaboowordId
	light_cnt (RlightCnt*
repair_strong_cnt (RrepairStrongCnt
tags (2.PBTagRtags'
ability_tag (2.PBTagR
abilityTag"â
PBGhostRelic%
cur_durability (RcurDurability!
strong_value (RstrongValue!
tabooword_id (RtaboowordId
	light_cnt (RlightCnt*
repair_strong_cnt (RrepairStrongCnt
tags (2.PBTagRtags'
ability_tag (2.PBTagR
abilityTag"j
PBGhostPassiveSkill 
book_item_id (R
bookItemId

attr_group (R	attrGroup
tier (Rtier"ç
PBGhostInheritRates
health_rate (R
healthRate
atk_rate (RatkRate
yangqi_rate (R
yangqiRate
def_rate (RdefRate"¶
PBSealedGhost
	config_id (RconfigId
uniqid (Runiqid
quality (Rquality
life (Rlife
max_life (RmaxLife
	trade_cnt (RtradeCnt
	is_locked (RisLocked
	nick_name (	RnickName
skin_id	 (RskinId
nature
 (Rnature4
unlocked_passive_slots (RunlockedPassiveSlots9
inherit_rates (2.PBGhostInheritRatesRinheritRates7
pet_passives (2.PBGhostPassiveSkillRpetPassives4
equipped_active_skills (RequippedActiveSkills

is_variant (R	isVariant
exp (Rexp"‘
	PBAntique
quality (Rquality
price (2.PBCoinRprice.
remain_identify_num (RremainIdentifyNum
tags (2.PBTagRtags
is_fake (RisFake)
identify_histroy (RidentifyHistroy"ú
PBItemCommon
	config_id (RconfigId
uniqid (Runiqid

item_count (R	itemCount
	item_type (RitemType
	trade_cnt (RtradeCnt"ﬁ
PBItemSpecial+

durab_item (2.PBDurabItemR	durabItem+

magic_item (2.PBMagicItemR	magicItem4
diagrams_item (2.PBDiagramsCardRdiagramsItem-
antique_item (2
.PBAntiqueRantiqueItem+

space_ring (2.PBSpaceRingR	spaceRing1
sealed_ghost (2.PBSealedGhostRsealedGhost.
ghost_relic (2.PBGhostRelicR
ghostRelic"¶

PBItemData
itype (Ritype.
common_info (2.PBItemCommonR
commonInfo1
special_info (2.PBItemSpecialRspecialInfo
extra_param (R
extraParam"b
PBItemSimple
	config_id (RconfigId

item_count (R	itemCount
uniqid (Runiqid"Ä
PBAuctionExtra
up_level (RupLevel
up_exp (RupExp

star_level (R	starLevel-
exattr_list (2.PBAttributeR
exattrList)
element_tags (2.PBTagRelementTags
tags (2.PBTagRtags
life (Rlife
	ghost_air (RghostAir/
monster_skills	 (2.PBSkillRmonsterSkills(
unlock_equip_num
 (RunlockEquipNum
	nick_name (	RnickName"=
PBPlayedGodsData
idx (Ridx
gods_id (RgodsId"P
PBPlayedGodsDataS;
played_gods_list (2.PBPlayedGodsDataRplayedGodsList"h
PBGodsDataS
	gods_list (RgodsList<
played_gods_data (2.PBPlayedGodsDataSRplayedGodsData"ø
	PBItemLog
uid (Ruid
	config_id (RconfigId
old_num (RoldNum
new_num (RnewNum

mod_uniqid (R	modUniqid
del_uniqids (R
delUniqids
add_uniqids (R
addUniqids/
old_item_data (2.PBItemDataRoldItemData/
new_item_data	 (2.PBItemDataRnewItemData'
relation_roleid
 (RrelationRoleid)
relation_ghostid (RrelationGhostid2
relation_ghost_uniqid (RrelationGhostUniqid)
relation_imageid (RrelationImageid
change_type (R
changeType#
change_reason (RchangeReason
log_ts (RlogTs"{
PBImage
	config_id (RconfigId

star_level (R	starLevel
exp (Rexp"
star_fail_cnt (RstarFailCnt"E
PBSkinImage
	config_id (RconfigId
valid_ts (RvalidTs"ß
PBCommonImageGroupG
common_image (2$.PBCommonImageGroup.CommonImageEntryRcommonImageH
CommonImageEntry
key (Rkey
value (2.PBImageRvalue:8"ü
PBSkinImageGroup?

skin_image (2 .PBSkinImageGroup.SkinImageEntryR	skinImageJ
SkinImageEntry
key (Rkey"
value (2.PBSkinImageRvalue:8"ú
PBItemWearGroupH
item_wear_skin (2".PBItemWearGroup.ItemWearSkinEntryRitemWearSkin?
ItemWearSkinEntry
key (Rkey
value (Rvalue:8"ô
PBFormulaGroupF
formula_group (2!.PBFormulaGroup.FormulaGroupEntryRformulaGroup?
FormulaGroupEntry
key (Rkey
value (Rvalue:8"◊

PBUserImage:

item_image (2.PBUserImage.ItemImageEntryR	itemImageJ
magic_item_image (2 .PBUserImage.MagicItemImageEntryRmagicItemImageV
human_diagrams_image (2$.PBUserImage.HumanDiagramsImageEntryRhumanDiagramsImageV
ghost_diagrams_image (2$.PBUserImage.GhostDiagramsImageEntryRghostDiagramsImage:

skin_image (2.PBUserImage.SkinImageEntryR	skinImageJ
space_ring_image (2 .PBUserImage.SpaceRingImageEntryRspaceRingImageD
item_wear_skin (2.PBUserImage.ItemWearSkinEntryRitemWearSkinO
composite_formula (2".PBUserImage.CompositeFormulaEntryRcompositeFormulaM
ghost_relic_image	 (2!.PBUserImage.GhostRelicImageEntryRghostRelicImageF
ItemImageEntry
key (Rkey
value (2.PBImageRvalue:8K
MagicItemImageEntry
key (Rkey
value (2.PBImageRvalue:8O
HumanDiagramsImageEntry
key (Rkey
value (2.PBImageRvalue:8O
GhostDiagramsImageEntry
key (Rkey
value (2.PBImageRvalue:8J
SkinImageEntry
key (Rkey"
value (2.PBSkinImageRvalue:8K
SpaceRingImageEntry
key (Rkey
value (2.PBImageRvalue:8?
ItemWearSkinEntry
key (Rkey
value (Rvalue:8C
CompositeFormulaEntry
key (Rkey
value (Rvalue:8L
GhostRelicImageEntry
key (Rkey
value (2.PBImageRvalue:8"˚
PBAntiqueShowcaseData
showcase_id (R
showcaseId
box_num (RboxNumW
antique_show_list (2+.PBAntiqueShowcaseData.AntiqueShowListEntryRantiqueShowListO
AntiqueShowListEntry
key (Rkey!
value (2.PBItemDataRvalue:8"Ô
PBAntiquePreset

preset_idx (R	presetIdx
	is_unlock (RisUnlockG
showcase_data (2".PBAntiquePreset.ShowcaseDataEntryRshowcaseDataW
ShowcaseDataEntry
key (Rkey,
value (2.PBAntiqueShowcaseDataRvalue:8"ƒ
PBAntiqueShowcaseDataSd
antique_showcase_list (20.PBAntiqueShowcaseDataS.AntiqueShowcaseListEntryRantiqueShowcaseList^
antique_preset_list (2..PBAntiqueShowcaseDataS.AntiquePresetListEntryRantiquePresetList,
current_preset_idx (RcurrentPresetIdx^
AntiqueShowcaseListEntry
key (Rkey,
value (2.PBAntiqueShowcaseDataRvalue:8V
AntiquePresetListEntry
key (Rkey&
value (2.PBAntiquePresetRvalue:8"(
PBImageGetDataReqCmd
uid (Ruid"
PBImageGetDataRspCmd
code (Rcode
error (	Rerror
uid (Ruid+

image_data (2.PBUserImageR	imageData"I
PBImageUpdateSyncCmd1
update_images (2.PBUserImageRupdateImages"
PBAntiqueShowcaseDataReqCmd"î
PBAntiqueShowcaseDataRspCmd
code (Rcode
error (	RerrorK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"m
PBAntiqueShowcaseUpdateSyncCmdK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"<
PBAntiquePresetUnlockReqCmd

preset_idx (R	presetIdx"≥
PBAntiquePresetUnlockRspCmd
code (Rcode
error (	Rerror

preset_idx (R	presetIdxK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"9
PBAntiquePresetUseReqCmd

preset_idx (R	presetIdx"∞
PBAntiquePresetUseRspCmd
code (Rcode
error (	Rerror

preset_idx (R	presetIdxK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"
PBAntiquePresetInfoReqCmd"í
PBAntiquePresetInfoRspCmd
code (Rcode
error (	RerrorK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"<
PBAntiquePresetRemoveReqCmd

preset_idx (R	presetIdx"á
PBAntiquePresetRemoveRspCmd
code (Rcode
error (	Rerror

preset_idx (R	presetIdx
total_count (R
totalCount"M
PBImageUnLockReqCmd
uid (Ruid$
item_config_id (RitemConfigId"w
PBImageUnLockRspCmd
code (Rcode
error (	Rerror
uid (Ruid$
item_config_id (RitemConfigId"H
PBFormulaUnLockReqCmd
uid (Ruid

formula_id (R	formulaId"r
PBFormulaUnLockRspCmd
code (Rcode
error (	Rerror
uid (Ruid

formula_id (R	formulaIdbproto3
  
auction.proto
item.proto"ç
PBAuctionData
start_price (R
startPrice!
buyout_price (RbuyoutPrice
	cur_price (RcurPrice
	buyer_uid (RbuyerUid"À
PBAuctionProductBaseData

auction_id (R	auctionId

seller_uid (R	sellerUid
	config_id (RconfigId
uniqid (Runiqid(
	item_data (2.PBItemDataRitemData
beg_ts (RbegTs
end_ts (RendTs
	delay_cnt (RdelayCnt
state	 (Rstate1
auction_data
 (2.PBAuctionDataRauctionData"î
PBAuctionLogData
log_id (RlogId

auction_id (R	auctionId
	config_id (RconfigId
uniqid (Runiqid(
	item_data (2.PBItemDataRitemData

deal_price (R	dealPrice

seller_uid (R	sellerUid
	buyer_uid (RbuyerUid

auction_ts	 (R	auctionTs
auction_tax
 (R
auctionTax(
send_seller_mail (RsendSellerMail&
send_buyer_mail (RsendBuyerMail"Ú
PBSelfAuctionInfo!
box_capacity (RboxCapacity$
can_onsale_cnt (RcanOnsaleCnt
	update_ts (RupdateTs
auction_ids (R
auctionIds
log_ids (RlogIdsV
focus_auctionid_ts (2(.PBSelfAuctionInfo.FocusAuctionidTsEntryRfocusAuctionidTsZ
ever_buy_auction_uid (2).PBSelfAuctionInfo.EverBuyAuctionUidEntryReverBuyAuctionUidC
FocusAuctionidTsEntry
key (Rkey
value (Rvalue:8D
EverBuyAuctionUidEntry
key (Rkey
value (Rvalue:8"ô
PBSelfAuctionData3
simple_info (2.PBSelfAuctionInfoR
simpleInfoF
product_list (2#.PBSelfAuctionData.ProductListEntryRproductList,
log_list (2.PBAuctionLogDataRlogListY
ProductListEntry
key (Rkey/
value (2.PBAuctionProductBaseDataRvalue:8"*
PBGetAuctionInfoReqCmd
uid (Ruid"≤
PBGetAuctionInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid>
self_auction_info (2.PBSelfAuctionDataRselfAuctionInfo

now_sys_ts (RnowSysTs"Ö
PBSearchAuctionProductReqCmd
uid (Ruid

config_ids (R	configIds

condition1 (R
condition1

condition2 (R
condition2

condition3 (R
condition3

condition4 (R
condition4

condition5 (R
condition5-
custom_conditions1 (RcustomConditions1+
custom_condition2	 (RcustomCondition2
	sort_type
 (RsortType
	start_idx (RstartIdx"û
PBSearchAuctionProductRspCmd
code (Rcode
error (	Rerror
uid (RuidB
search_products (2.PBAuctionProductBaseDataRsearchProducts"À
PBAuctionSaleReqCmd
uid (Ruid
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos
start_price (R
startPrice!
buyout_price (RbuyoutPrice
sale_ts (RsaleTs"p
PBAuctionSaleRspCmd
code (Rcode
error (	Rerror
uid (Ruid

auction_id (R	auctionId"z
PBAuctionBuyReqCmd
uid (Ruid

auction_id (R	auctionId
uniqid (Runiqid
	buy_price (RbuyPrice"ï
PBAuctionBuyRspCmd
code (Rcode
error (	Rerror
uid (Ruid$
real_buy_price (RrealBuyPrice

auction_id (R	auctionId"P
PBAuctionTakeOffProductReqCmd
uid (Ruid

auction_id (R	auctionId"z
PBAuctionTakeOffProductRspCmd
code (Rcode
error (	Rerror
uid (Ruid

auction_id (R	auctionId"f
PBAuctionChangeFocusIdReqCmd
uid (Ruid
focus_op (RfocusOp
focus_id (RfocusId"Ê
PBAuctionChangeFocusIdRspCmd
code (Rcode
error (	Rerror
uid (RuidL
focus_id_ts (2,.PBAuctionChangeFocusIdRspCmd.FocusIdTsEntryR	focusIdTs<
FocusIdTsEntry
key (Rkey
value (Rvalue:8"ª
PBAuctionFailSyncCmd]
ever_buy_auction_uid (2,.PBAuctionFailSyncCmd.EverBuyAuctionUidEntryReverBuyAuctionUidD
EverBuyAuctionUidEntry
key (Rkey
value (Rvalue:8"N
PBAuctionGetNowInfoReqCmd
uid (Ruid
auction_ids (R
auctionIds"ì
PBAuctionGetNowInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid[
now_auction_infos (2/.PBAuctionGetNowInfoRspCmd.NowAuctionInfosEntryRnowAuctionInfos]
NowAuctionInfosEntry
key (Rkey/
value (2.PBAuctionProductBaseDataRvalue:8bproto3
°

auth.proto"»
PBUserLoginData
uid (Ruid
steam_id (RsteamId
authkey (	Rauthkey
auth_ticket (	R
authTicket
macid (Rmacid
version (	Rversion

pb_version (	R	pbVersion"ú
PBClientLoginReqCmd/

login_data (2.PBUserLoginDataR	loginData
is_register (R
isRegister
password (	Rpassword
is_demo (RisDemo"¨
PBClientLoginRspCmd
code (Rcode
error (	Rerror
uid (Ruid
net_id (RnetId

reconn_key (	R	reconnKey#
queue_waiting (RqueueWaiting"±
PBDSLoginData
authkey (	Rauthkey
auth_ticket (	R
authTicket
version (	Rversion

pb_version (	R	pbVersion
ds_type (RdsType
ds_id (RdsId"@
PBDSLoginReqCmd-

login_data (2.PBDSLoginDataR	loginData"f
PBDSLoginRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
net_id (RnetId"ì
PBClientLoginQueueSyncCmd
uid (Ruid
net_id (RnetId#
queue_waiting (RqueueWaiting
code (Rcode
error (	Rerrorbproto3
‘>
ghost.proto
item.proto"I
PBSimpleGhostData
	config_id (RconfigId
skin_id (RskinId"˜
PBGhostData
	config_id (RconfigId
uniqid (Runiqid

star_level (R	starLevel
exp (RexpC
digrams_cards (2.PBGhostData.DigramsCardsEntryRdigramsCards/
passive_skills (2.PBSkillRpassiveSkills-
active_skills (2.PBSkillRactiveSkills"
attrs (2.PBAttributeRattrs
nature	 (Rnature
quality
 (Rquality
life (Rlife
max_life (RmaxLife
	trade_cnt (RtradeCnt
	is_locked (RisLocked
	nick_name (	RnickName
skin_id (RskinId4
unlocked_passive_slots (RunlockedPassiveSlots9
inherit_rates (2.PBGhostInheritRatesRinheritRates7
pet_passives (2.PBGhostPassiveSkillRpetPassives4
equipped_active_skills (RequippedActiveSkills
	pet_state (RpetState

is_variant (R	isVariantL
DigramsCardsEntry
key (Rkey!
value (2.PBItemDataRvalue:8"Ñ
PBGhostHallSlot
slot_id (RslotId!
ghost_uniqid (RghostUniqid
mode (Rmode
start_ts (RstartTs$
last_settle_ts (RlastSettleTs"
patrol_end_ts (RpatrolEndTs&
patrol_tier_idx (RpatrolTierIdx!
daily_healed (RdailyHealed#
daily_incense	 (RdailyIncense&
daily_reset_ymd
 (RdailyResetYmd$
incense_end_ts (RincenseEndTs"¬
PBGhostImage
	config_id (RconfigId

star_level (R	starLevel
exp (Rexp
cur_skin_id (R	curSkinId 
skin_id_list (R
skinIdList"
star_fail_cnt (RstarFailCnt"+
PBMonsterTags
tags (2.PBTagRtags"ˇ
PBUserGhostDatas&
battle_ghost_id (RbattleGhostId.
battle_ghost_uniqid (RbattleGhostUniqid?

ghost_list (2 .PBUserGhostDatas.GhostListEntryR	ghostListO
ghost_image_list (2%.PBUserGhostDatas.GhostImageListEntryRghostImageListR
mode_monster_tags (2&.PBUserGhostDatas.ModeMonsterTagsEntryRmodeMonsterTags!
bag_capacity (RbagCapacity
	expand_lv (RexpandLv*
del_ghost_uniqids (RdelGhostUniqidsH
gallery_slots	 (2#.PBUserGhostDatas.GallerySlotsEntryRgallerySlots2
unlocked_gallery_slot
 (RunlockedGallerySlotJ
GhostListEntry
key (Rkey"
value (2.PBGhostDataRvalue:8P
GhostImageListEntry
key (Rkey#
value (2.PBGhostImageRvalue:8R
ModeMonsterTagsEntry
key (Rkey$
value (2.PBMonsterTagsRvalue:8Q
GallerySlotsEntry
key (Rkey&
value (2.PBGhostHallSlotRvalue:8"Ä
PBGourd
gourd_id (RgourdId
	nick_name (	RnickName
up_level (RupLevel
up_exp (RupExp!
total_talent (RtotalTalent

cur_talent (R	curTalent-
talent_attr (2.PBAttributeR
talentAttr
	cd_end_ts	 (RcdEndTs"3
PBGourdS'

gourd_list (2.PBGourdR	gourdList"2
PBClientGetUsrGhostsInfoReqCmd
uid (Ruid"ê
PBClientGetUsrGhostsInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid2
ghosts_info (2.PBUserGhostDatasR
ghostsInfo"H
PBGhostInfoSyncCmd2
ghosts_info (2.PBUserGhostDatasR
ghostsInfo"‚
PBGhostWearEquipReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid
bag_name (	RbagName
pos (Rpos&
equip_config_id (RequipConfigId!
equip_uniqid (RequipUniqid
	equip_idx (RequipIdx"å
PBGhostWearEquipRspCmd
code (Rcode
error (	Rerror
uid (Ruid!
ghost_uniqid (RghostUniqid
bag_name (	RbagName
pos (Rpos&
equip_config_id (RequipConfigId!
equip_uniqid (RequipUniqid
	equip_idx	 (RequipIdx"ﬂ
PBGhostTakeOffEquipReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid
bag_name (	RbagName*
takeoff_config_id (RtakeoffConfigId%
takeoff_uniqid (RtakeoffUniqid
takeoff_idx (R
takeoffIdx"â
PBGhostTakeOffEquipRspCmd
code (Rcode
error (	Rerror
uid (Ruid!
ghost_uniqid (RghostUniqid
bag_name (	RbagName*
takeoff_config_id (RtakeoffConfigId%
takeoff_uniqid (RtakeoffUniqid
takeoff_idx (R
takeoffIdx"e
PBGhostWearSkinReqCmd
uid (Ruid&
ghost_config_id (RghostConfigId
skin (Rskin"è
PBGhostWearSkinRspCmd
code (Rcode
error (	Rerror
uid (Ruid&
ghost_config_id (RghostConfigId
skin (Rskin"\
PBRefreshMonsterTagsReqCmd
uid (Ruid,
mode_difficulty_id (RmodeDifficultyId"±
PBRefreshMonsterTagsRspCmd
code (Rcode
error (	Rerror
uid (Ruid,
mode_difficulty_id (RmodeDifficultyId)
now_tags (2.PBMonsterTagsRnowTags"M
PBGhostSetBattleReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid"ö
PBGhostSetBattleRspCmd
code (Rcode
error (	Rerror.
battle_ghost_uniqid (RbattleGhostUniqid&
battle_ghost_id (RbattleGhostId"ë
PBGhostFeedQualityReqCmd
uid (Ruid
main_uniqid (R
mainUniqid!
food_uniqids (RfoodUniqids
urn_uniqids (R
urnUniqids"q
PBGhostFeedQualityRspCmd
code (Rcode
error (	Rerror+

main_ghost (2.PBGhostDataR	mainGhost"e
PBGhostFuseReqCmd
uid (Ruid
main_uniqid (R
mainUniqid

sub_uniqid (R	subUniqid"j
PBGhostFuseRspCmd
code (Rcode
error (	Rerror+

main_ghost (2.PBGhostDataR	mainGhost"†
PBGhostLearnSkillBookReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid 
book_item_id (R
bookItemId*
lock_slot_indices (RlockSlotIndices"ê
PBGhostLearnSkillBookRspCmd
code (Rcode
error (	Rerror"
ghost (2.PBGhostDataRghost#
replaced_slot (RreplacedSlot"á
PBGhostRestoreLifeReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid
item_id (RitemId

item_count (R	itemCount"h
PBGhostRestoreLifeRspCmd
code (Rcode
error (	Rerror"
ghost (2.PBGhostDataRghost"p
PBGhostDecomposeReqCmd
uid (Ruid#
ghost_uniqids (RghostUniqids
urn_uniqids (R
urnUniqids"æ
PBGhostDecomposeRspCmd
code (Rcode
error (	Rerror>
rewards (2$.PBGhostDecomposeRspCmd.RewardsEntryRrewards:
RewardsEntry
key (Rkey
value (Rvalue:8"ö
PBGhostLockOrRenameReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid
op (Rop
	is_locked (RisLocked
	nick_name (	RnickName"i
PBGhostLockOrRenameRspCmd
code (Rcode
error (	Rerror"
ghost (2.PBGhostDataRghost"*
PBGhostExpandBagReqCmd
uid (Ruid"Ç
PBGhostExpandBagRspCmd
code (Rcode
error (	Rerror!
bag_capacity (RbagCapacity
	expand_lv (RexpandLv"û
PBGhostGalleryOpReqCmd
uid (Ruid
op (Rop
slot_id (RslotId!
ghost_uniqid (RghostUniqid&
patrol_tier_idx (RpatrolTierIdx"≠
PBGhostGalleryOpRspCmd
code (Rcode
error (	Rerror2
unlocked_gallery_slot (RunlockedGallerySlot8
slots (2".PBGhostGalleryOpRspCmd.SlotsEntryRslots>
rewards (2$.PBGhostGalleryOpRspCmd.RewardsEntryRrewards3
updated_ghosts (2.PBGhostDataRupdatedGhostsJ

SlotsEntry
key (Rkey&
value (2.PBGhostHallSlotRvalue:8:
RewardsEntry
key (Rkey
value (Rvalue:8"M
PBGhostSealToUrnReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid"î
PBGhostSealToUrnRspCmd
code (Rcode
error (	Rerror(
removed_ghost_id (RremovedGhostId&
urn_item (2.PBItemDataRurnItem"r
PBGhostActiveSkillSwitchReqCmd
uid (Ruid!
ghost_uniqid (RghostUniqid
	skill_ids (RskillIds"n
PBGhostActiveSkillSwitchRspCmd
code (Rcode
error (	Rerror"
ghost (2.PBGhostDataRghost"≥
PBGhostMergeBookReqCmd
uid (RuidH
book_counts (2'.PBGhostMergeBookReqCmd.BookCountsEntryR
bookCounts=
BookCountsEntry
key (Rkey
value (Rvalue:8"ç
PBGhostMergeBookRspCmd
code (Rcode
error (	Rerror'
new_book_item_id (RnewBookItemId 
cost_coin_32 (R
costCoin32bproto3
¸
common.protoghost.proto"ì
PBMessagePack
net_id (RnetId
	broadcast (R	broadcast
stub_id (RstubId
msg_type (RmsgType
msg_body (RmsgBody"Ä
PBDsCreateData
ds_id (RdsId
chapter (Rchapter

difficulty (R
difficulty
map_id (RmapId
boss_id (RbossId
	server_ip (	RserverIp
server_port (R
serverPort
uids (Ruids:
mode_monster_tags	 (2.PBMonsterTagsRmodeMonsterTagsM
energy_paid_full
 (2#.PBDsCreateData.EnergyPaidFullEntryRenergyPaidFullA
uid_squad_id (2.PBDsCreateData.UidSquadIdEntryR
uidSquadId 
mode_rule_id (	R
modeRuleId]
safebox_max_weight_map (2(.PBDsCreateData.SafeboxMaxWeightMapEntryRsafeboxMaxWeightMapD
uid_solo_flag (2 .PBDsCreateData.UidSoloFlagEntryRuidSoloFlagA
EnergyPaidFullEntry
key (Rkey
value (Rvalue:8=
UidSquadIdEntry
key (Rkey
value (Rvalue:8F
SafeboxMaxWeightMapEntry
key (Rkey
value (Rvalue:8>
UidSoloFlagEntry
key (Rkey
value (Rvalue:8"9
PBPacketCmd*
messages (2.PBMessagePackRmessages"
	PBPingCmd
time (Rtime"
	PBPongCmd
time (Rtime"¡

PBBuffData
buff_id (RbuffId
buff_effect (R
buffEffect
period_type (R
periodType
end_ts (RendTs
surplus_cnt (R
surplusCnt 
coefficient (Rcoefficient*¸
AccountBuffType
	Buff_None 
Buff_RoleExp
Buff_AccExp
Buff_Currency1
Buff_Weight
Buff_TradeSlot
Buff_AuctionLimit
Buff_Warehouse
Buff_DurabilityCost
Buff_RoleExpPct	
Buff_DeathLoss

Buff_EvacLossbproto3
‘
aweitem.protocommon.proto"µ
	PBAweItem
	config_id (RconfigId
up_level (RupLevel

star_level (R	starLevel'
star_lv_fail_cnt (RstarLvFailCnt(
	buff_data (2.PBBuffDataRbuffData"û
PBUserAweItemsA
awe_item_map (2.PBUserAweItems.AweItemMapEntryR
aweItemMapI
AweItemMapEntry
key (Rkey 
value (2
.PBAweItemRvalue:8"+
PBAweItemsGetInfoReqCmd
uid (Ruid"ä
PBAweItemsGetInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid3
awe_item_info (2.PBUserAweItemsRaweItemInfo"H
PBAweItemsSyncCmd3
awe_item_info (2.PBUserAweItemsRaweItemInfo"G
PBAweItemUpLvReqCmd
uid (Ruid
awe_item_id (R	aweItemId"Ü
PBAweItemUpLvRspCmd
code (Rcode
error (	Rerror
uid (Ruid3
awe_item_info (2.PBUserAweItemsRaweItemInfobproto3
ﬁ"
	bag.proto
item.proto"¡
PBBag"
bag_item_type (RbagItemType
capacity (Rcapacity
grid_id (RgridId'
items (2.PBBag.ItemsEntryRitems1
	item_lock (2.PBBag.ItemLockEntryRitemLock>
uniq_item_lock (2.PBBag.UniqItemLockEntryRuniqItemLockE

ItemsEntry
key (Rkey!
value (2.PBItemDataRvalue:8;
ItemLockEntry
key (Rkey
value (Rvalue:8?
UniqItemLockEntry
key (Rkey
value (Rvalue:8"p
PBBags%
bags (2.PBBags.BagsEntryRbags?
	BagsEntry
key (	Rkey
value (2.PBBagRvalue:8"C
PBBagGetDataReqCmd
uid (Ruid
	bags_name (	RbagsName"’
PBBagGetDataRspCmd
code (Rcode
error (	Rerror
uid (Ruid>
	bag_datas (2!.PBBagGetDataRspCmd.BagDatasEntryRbagDatasC
BagDatasEntry
key (	Rkey
value (2.PBBagRvalue:8"'
PBBagGetCoinsReqCmd
uid (Ruid"~
PBBagGetCoinsRspCmd
code (Rcode
error (	Rerror
uid (Ruid+

coin_datas (2.PBUserCoinsR	coinDatas"‹
PBBagUpdateSyncCmd#
change_reason (RchangeReasonG
update_items (2$.PBBagUpdateSyncCmd.UpdateItemsEntryRupdateItemsG
update_coins (2$.PBBagUpdateSyncCmd.UpdateCoinsEntryRupdateCoinsF
UpdateItemsEntry
key (	Rkey
value (2.PBBagRvalue:8G
UpdateCoinsEntry
key (Rkey
value (2.PBCoinRvalue:8"÷
PBBagOperateItemReqCmd
uid (Ruid!
operate_type (RoperateType
src_bag (	RsrcBag
src_pos (RsrcPos
dest_bag (	RdestBag
dest_pos (RdestPos
split_count (R
splitCount"T
PBBagOperateItemRspCmd
code (Rcode
error (	Rerror
uid (Ruid"w
PBDecomposeItem
	config_id (RconfigId
uniqid (Runiqid

item_count (R	itemCount
pos (Rpos"`
PBDecomposeReqCmd
uid (Ruid9
decompose_items (2.PBDecomposeItemRdecomposeItems"ä
PBDecomposeRspCmd
code (Rcode
error (	Rerror
uid (Ruid9
decompose_items (2.PBDecomposeItemRdecomposeItems"m
PBBagAddCapacityReqCmd
uid (Ruid
bag_name (	RbagName&
add_capacity_id (RaddCapacityId"í
PBBagAddCapacityRspCmd
code (Rcode
error (	Rerror
uid (Ruid
bag_name (	RbagName!
bag_data (2.PBBagRbagData"A
PBBagSortOutReqCmd
uid (Ruid
bag_name (	RbagName"k
PBBagSortOutRspCmd
code (Rcode
error (	Rerror
uid (Ruid
bag_name (	RbagName"`
PBAntiqueIdentifyReqCmd
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos"∫
PBAntiqueIdentifyRspCmd
code (Rcode
error (	Rerror
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos.
price_change_result (RpriceChangeResult"‚
PBAntiqueShowReqCmd
	config_id (RconfigId
uniqid (Runiqid
showcase_id (R
showcaseId!
showcase_idx (RshowcaseIdx!
operate_type (RoperateType
pos (Rpos

preset_idx (R	presetIdx"å
PBAntiqueShowRspCmd
code (Rcode
error (	Rerror
	config_id (RconfigId
uniqid (Runiqid
showcase_id (R
showcaseId!
showcase_idx (RshowcaseIdx!
operate_type (RoperateType
pos (Rpos

preset_idx	 (R	presetIdx"∏
PBItemSellNpcReqCmd
uid (RuidB

sell_items (2#.PBItemSellNpcReqCmd.SellItemsEntryR	sellItemsK
SellItemsEntry
key (Rkey#
value (2.PBItemSimpleRvalue:8"‚
PBItemSellNpcRspCmd
code (Rcode
error (	Rerror
uid (RuidB

sell_items (2#.PBItemSellNpcRspCmd.SellItemsEntryR	sellItemsK
SellItemsEntry
key (Rkey#
value (2.PBItemSimpleRvalue:8"|
PBBagSortOutRangeReqCmd
uid (Ruid
bag_name (	RbagName
	start_pos (RstartPos
end_pos (RendPos"p
PBBagSortOutRangeRspCmd
code (Rcode
error (	Rerror
uid (Ruid
bag_name (	RbagName"í
PBBagItemLockReqCmd
uid (Ruid$
lock_config_id (RlockConfigId 
lock_uniq_id (R
lockUniqId!
lock_operate (RlockOperate"ﬁ
PBBagItemLockRspCmd
code (Rcode
error (	Rerror
uid (Ruid?
	item_lock (2".PBBagItemLockRspCmd.ItemLockEntryRitemLockL
uniq_item_lock (2&.PBBagItemLockRspCmd.UniqItemLockEntryRuniqItemLock;
ItemLockEntry
key (Rkey
value (Rvalue:8?
UniqItemLockEntry
key (Rkey
value (Rvalue:8bproto3
Û

Bill.proto"D
PBHeavenlyRewardCoinClaimLog
ts (Rts
coins (Rcoins"∏

PBBillData&
day_bill_amount (RdayBillAmount(
week_bill_amount (RweekBillAmount*
month_bill_amount (RmonthBillAmount(
year_bill_amount (RyearBillAmount*
total_bill_amount (RtotalBillAmount
	update_ts (RupdateTs
on_order_id (R	onOrderId?
heavenly_reward_coin_claimed (RheavenlyRewardCoinClaimedX
heavenly_reward_coin_logs	 (2.PBHeavenlyRewardCoinClaimLogRheavenlyRewardCoinLogs"2
PBHeavenlyRewardCoinInfoReqCmd
uid (Ruid"µ
PBHeavenlyRewardCoinInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid*
total_bill_amount (RtotalBillAmount?
heavenly_reward_coin_claimed (RheavenlyRewardCoinClaimed
	can_claim (RcanClaim
progress (Rprogress1
logs (2.PBHeavenlyRewardCoinClaimLogRlogs"3
PBHeavenlyRewardCoinClaimReqCmd
uid (Ruid"◊
PBHeavenlyRewardCoinClaimRspCmd
code (Rcode
error (	Rerror
uid (Ruid
claim_coins (R
claimCoins
	can_claim (RcanClaim?
heavenly_reward_coin_claimed (RheavenlyRewardCoinClaimed*
total_bill_amount (RtotalBillAmount
progress (Rprogress1
logs	 (2.PBHeavenlyRewardCoinClaimLogRlogs"$
PBGetBillsReqCmd
uid (Ruid"z
PBGetBillsRspCmd
code (Rcode
error (	Rerror
uid (Ruid*

bills_data (2.PBBillDataR	billsData"{
PBApplyBillOrderReqCmd
uid (Ruid
bill_id (RbillId
bill_num (RbillNum
	bill_demo (RbillDemo"t
PBApplyBillOrderRspCmd
code (Rcode
error (	Rerror
uid (Ruid
on_order_id (R	onOrderId"J
PBCheckBillOrderReqCmd
uid (Ruid
on_order_id (R	onOrderId"ï
PBCheckBillOrderRspCmd
code (Rcode
error (	Rerror
uid (Ruid
on_order_id (R	onOrderId
order_state (R
orderState"h
PBBillDoneSyncCmd
bill_id (RbillId
bill_num (RbillNum
bill_amount (R
billAmountbproto3
∏	

chat.proto"“
PBChatMsgInfo!
channel_type (RchannelType
uid (Ruid
name (	Rname
	head_icon (RheadIcon

head_frame (R	headFrame
title (Rtitle
msg_content (	R
msgContent

msg_attach (R	msgAttach
	send_time	 (RsendTime
to_uid
 (RtoUid
guild_id (RguildId

guild_name (	R	guildName(
guild_badge_char (	RguildBadgeChar/
guild_badge_frame_id (RguildBadgeFrameId

guild_duty (R	guildDuty"à
PBChatReqCmd!
channel_type (RchannelType
msg_content (	R
msgContent

msg_attach (R	msgAttach
to_uid (RtoUid""
PBChatRspCmd
code (Rcode"4
PBChatSynCmd$
infos (2.PBChatMsgInfoRinfos"5
PBSyncWorldChatCmd
world_index (R
worldIndex":
PBChooseWorldChatReqCmd
world_index (R
worldIndex"O
PBChooseWorldChatRespCmd
code (Rcode
world_index (R
worldIndex"7
PBNotifyWorldChatCmd
world_index (R
worldIndex*Í
PBChannelType
CHANNEL_TYPE_NONE 
CHANNEL_TYPE_NEARBY
CHANNEL_TYPE_WORLD
CHANNEL_TYPE_TEAM
CHANNEL_TYPE_GUILD
CHANNEL_TYPE_PRIVATE
CHANNEL_TYPE_SYSTEM
CHANNEL_TYPE_ROOM
CHANNEL_TYPE_RECRUITbproto3
¶

city.proto"*
PBApplyLoginCityReqCmd
uid (Ruid"¶
PBApplyLoginCityRspCmd
code (Rcode
error (	Rerror
cityid (Rcityid
region (	Rregion

ds_address (	R	dsAddress
ds_ip (	RdsIp"D
PBNotifyDsDestorySyncCmd
uid (Ruid
cityid (Rcityid"C
PBApplySwitchCityReqCmd
uid (Ruid
cityid (Rcityid"ß
PBApplySwitchCityRspCmd
code (Rcode
error (	Rerror
cityid (Rcityid
region (	Rregion

ds_address (	R	dsAddress
ds_ip (	RdsIp"-
PBGetAllCityPlayersReqCmd
uid (Ruid"÷
PBGetAllCityPlayersRspCmd
code (Rcode
error (	RerrorO
city_num_list (2+.PBGetAllCityPlayersRspCmd.CityNumListEntryRcityNumList>
CityNumListEntry
key (Rkey
value (Rvalue:8bproto3
ÿF

role.proto
item.proto"4
PBPinchFaceData!
setting_data (	RsettingData"{
PBStudyBook
book_id (RbookId

start_time (R	startTime
end_time (RendTime
now_time (RnowTime"‡
PBSimpleRoleData
	config_id (RconfigId2
skins (2.PBSimpleRoleData.SkinsEntryRskins"
magic_item_id (RmagicItemId

star_level (R	starLevel8

SkinsEntry
key (Rkey
value (Rvalue:8"Œ
PBRoleEquipScheme

scheme_idx (R	schemeIdx
unlocked (Runlocked6
equips (2.PBRoleEquipScheme.EquipsEntryRequipsF
EquipsEntry
key (Rkey!
value (2.PBItemDataRvalue:8"›

PBRoleData
	config_id (RconfigId

star_level (R	starLevel
exp (Rexp*

magic_item (2.PBItemDataR	magicItemB
digrams_cards (2.PBRoleData.DigramsCardsEntryRdigramsCards<
equip_books (2.PBRoleData.EquipBooksEntryR
equipBooks<
study_books (2.PBRoleData.StudyBooksEntryR
studyBooks&
last_check_time (RlastCheckTime,
skins	 (2.PBRoleData.SkinsEntryRskins)
cur_main_skill_id
 (RcurMainSkillId9

main_skill (2.PBRoleData.MainSkillEntryR	mainSkill-
cur_minor_skill1_id (RcurMinorSkill1Id?
minor_skill1 (2.PBRoleData.MinorSkill1EntryRminorSkill1-
cur_minor_skill2_id (RcurMinorSkill2Id?
minor_skill2 (2.PBRoleData.MinorSkill2EntryRminorSkill2/
cur_passive_skill_id (RcurPassiveSkillIdB
passive_skill (2.PBRoleData.PassiveSkillEntryRpassiveSkill
emoji (Remoji@
up_lv_rewards (2.PBRoleData.UpLvRewardsEntryRupLvRewards*

space_ring (2.PBItemDataR	spaceRing"
star_fail_cnt (RstarFailCnt)
cur_big_skill1_id (RcurBigSkill1Id9

big_skill1 (2.PBRoleData.BigSkill1EntryR	bigSkill1)
cur_big_skill2_id (RcurBigSkill2Id9

big_skill2 (2.PBRoleData.BigSkill2EntryR	bigSkill21
cur_reserve_skill1_id (RcurReserveSkill1IdE
reserve_skill1 (2.PBRoleData.ReserveSkill1EntryRreserveSkill11
cur_reserve_skill2_id (RcurReserveSkill2IdE
reserve_skill2 (2.PBRoleData.ReserveSkill2EntryRreserveSkill2B
equip_schemes (2.PBRoleData.EquipSchemesEntryRequipSchemes$
cur_scheme_idx (RcurSchemeIdx
energy  (Renergy"
energy_pay_ts! (RenergyPayTsL
DigramsCardsEntry
key (Rkey!
value (2.PBItemDataRvalue:8=
EquipBooksEntry
key (Rkey
value (Rvalue:8K
StudyBooksEntry
key (Rkey"
value (2.PBStudyBookRvalue:88

SkinsEntry
key (Rkey
value (Rvalue:8F
MainSkillEntry
key (Rkey
value (2.PBSkillRvalue:8H
MinorSkill1Entry
key (Rkey
value (2.PBSkillRvalue:8H
MinorSkill2Entry
key (Rkey
value (2.PBSkillRvalue:8I
PassiveSkillEntry
key (Rkey
value (2.PBSkillRvalue:8>
UpLvRewardsEntry
key (Rkey
value (Rvalue:8F
BigSkill1Entry
key (Rkey
value (2.PBSkillRvalue:8F
BigSkill2Entry
key (Rkey
value (2.PBSkillRvalue:8J
ReserveSkill1Entry
key (Rkey
value (2.PBSkillRvalue:8J
ReserveSkill2Entry
key (Rkey
value (2.PBSkillRvalue:8S
EquipSchemesEntry
key (Rkey(
value (2.PBRoleEquipSchemeRvalue:8"‚
PBUserRoleDatas$
battle_role_id (RbattleRoleId"
model_role_id (RmodelRoleId;
	role_list (2.PBUserRoleDatas.RoleListEntryRroleListH
RoleListEntry
key (Rkey!
value (2.PBRoleDataRvalue:8"—
	PBRoleLog
uid (Ruid
	config_id (RconfigId

star_level (R	starLevel
exp (Rexp(
	role_data (2.PBRoleDataRroleData#
change_reason (	RchangeReason
log_ts (RlogTs"1
PBClientGetUsrRolesInfoReqCmd
uid (Ruid"å
PBClientGetUsrRolesInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid/

roles_info (2.PBUserRoleDatasR	rolesInfo"E
PBClientGetRoleInfoReqCmd
uid (Ruid
roleid (Rroleid"Å
PBClientGetRoleInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	role_info (2.PBRoleDataRroleInfo"D
PBRoleInfoSyncCmd/

roles_info (2.PBUserRoleDatasR	rolesInfo"ı
PBRoleWearEquipReqCmd
uid (Ruid
roleid (Rroleid
bag_name (	RbagName
pos (Rpos&
equip_config_id (RequipConfigId!
equip_uniqid (RequipUniqid
	equip_idx (RequipIdx

scheme_idx (R	schemeIdx"Ä
PBRoleWearEquipRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
bag_name (	RbagName
pos (Rpos&
equip_config_id (RequipConfigId!
equip_uniqid (RequipUniqid
	equip_idx	 (RequipIdx"Ú
PBRoleTakeOffEquipReqCmd
uid (Ruid
roleid (Rroleid
bag_name (	RbagName*
takeoff_config_id (RtakeoffConfigId%
takeoff_uniqid (RtakeoffUniqid
takeoff_idx (R
takeoffIdx

scheme_idx (R	schemeIdx"˝
PBRoleTakeOffEquipRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
bag_name (	RbagName*
takeoff_config_id (RtakeoffConfigId%
takeoff_uniqid (RtakeoffUniqid
takeoff_idx (R
takeoffIdx"≤
PBRoleWearSkinReqCmd
uid (Ruid
roleid (Rroleid6
skins (2 .PBRoleWearSkinReqCmd.SkinsEntryRskins8

SkinsEntry
key (Rkey
value (Rvalue:8"‹
PBRoleWearSkinRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid6
skins (2 .PBRoleWearSkinRspCmd.SkinsEntryRskins8

SkinsEntry
key (Rkey
value (Rvalue:8"Y
PBRoleChangeEmojiReqCmd
uid (Ruid
roleid (Rroleid
emoji (Remoji"É
PBRoleChangeEmojiRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
emoji (Remoji"D
PBChangeBattleRoleReqCmd
uid (Ruid
roleid (Rroleid"n
PBChangeBattleRoleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid"C
PBChangeModelRoleReqCmd
uid (Ruid
roleid (Rroleid"m
PBChangeModelRoleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid"^
PBRoleSkillUpStarReqCmd
uid (Ruid
roleid (Rroleid
skill_id (RskillId"à
PBRoleSkillUpStarRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
skill_id (RskillId"b
PBRoleGetUpLvRewardReqCmd
uid (Ruid
roleid (Rroleid
	reward_id (RrewardId"å
PBRoleGetUpLvRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
	reward_id (RrewardId"Z
PBRoleStudyBookReqCmd
uid (Ruid
roleid (Rroleid
book_id (RbookId"Ñ
PBRoleStudyBookRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
book_id (RbookId"i
PBRoleSkillCompositeReqCmd
uid (Ruid
roleid (Rroleid!
composite_id (RcompositeId"ì
PBRoleSkillCompositeRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid!
composite_id (RcompositeId"}
PBRoleSkillSwitchReqCmd
uid (Ruid
roleid (Rroleid

skill_type (R	skillType
skill_id (RskillId"ß
PBRoleSkillSwitchRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid

skill_type (R	skillType
skill_id (RskillId"Z
PBRepairEquipment
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos"~
PBRoleEquipmentRepairReqCmd
uid (Ruid
roleid (Rroleid5
need_repairs (2.PBRepairEquipmentRneedRepairs"Æ
PBRoleEquipmentRepairRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid;
already_repairs (2.PBRepairEquipmentRalreadyRepairs"î
!PBRoleEquipmentStrongRepairReqCmd
uid (Ruid
roleid (Rroleid
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos"æ
!PBRoleEquipmentStrongRepairRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
	config_id (RconfigId
uniqid (Runiqid
pos (Rpos"â
&PBRoleEquipmentBatchStrongRepairReqCmd
uid (Ruid
roleid (Rroleid5
need_repairs (2.PBRepairEquipmentRneedRepairs"π
&PBRoleEquipmentBatchStrongRepairRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid;
already_repairs (2.PBRepairEquipmentRalreadyRepairs"h
PBRoleUnlockEquipSchemeReqCmd
uid (Ruid
roleid (Rroleid

scheme_idx (R	schemeIdx"í
PBRoleUnlockEquipSchemeRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid

scheme_idx (R	schemeIdx"h
PBRoleSwitchEquipSchemeReqCmd
uid (Ruid
roleid (Rroleid

scheme_idx (R	schemeIdx"í
PBRoleSwitchEquipSchemeRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid

scheme_idx (R	schemeIdxbproto3
¿
grade.proto"§
PBGradeData
grade_id (RgradeId&
now_grade_score (RnowGradeScore.
highest_grade_score (RhighestGradeScoreZ
already_get_reward_ids (2%.PBGradeData.AlreadyGetRewardIdsEntryRalreadyGetRewardIdsF
AlreadyGetRewardIdsEntry
key (Rkey
value (Rvalue:8"W
PBGradeInfo
	season_id (RseasonId+

grade_data (2.PBGradeDataR	gradeData"Ñ
PBGradeShowData
grade_id (RgradeId&
now_grade_score (RnowGradeScore.
highest_grade_score (RhighestGradeScore"h
PBGradeShowInfo
	season_id (RseasonId8
grade_show_data (2.PBGradeShowDataRgradeShowData"
PBGradePlayerData"
cur_season_id (RcurSeasonIdC
grade_infos (2".PBGradePlayerData.GradeInfosEntryR
gradeInfosS
pvpve_grade_infos (2'.PBGradePlayerData.PvpveGradeInfosEntryRpvpveGradeInfosK
GradeInfosEntry
key (Rkey"
value (2.PBGradeInfoRvalue:8P
PvpveGradeInfosEntry
key (Rkey"
value (2.PBGradeInfoRvalue:8"(
PBGetGradeDataReqCmd
uid (Ruid"∞
PBGetGradeDataRspCmd
code (Rcode
error (	Rerror
uid (Ruid

now_sys_ts (RnowSysTs>
grade_player_data (2.PBGradePlayerDataRgradePlayerData"d
PBGetGradeRewardReqCmd
uid (Ruid
	level_ids (RlevelIds
	mode_type (RmodeType"Å
PBGetGradeRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid+

grade_data (2.PBGradeDataR	gradeDatabproto3
ø

shop.proto"Ÿ
PBShopBuySingle

product_id (R	productId
product_num (R
productNumD
single_price (2!.PBShopBuySingle.SinglePriceEntryRsinglePriceA
total_price (2 .PBShopBuySingle.TotalPriceEntryR
totalPrice>
SinglePriceEntry
key (Rkey
value (Rvalue:8=
TotalPriceEntry
key (Rkey
value (Rvalue:8"ñ
PBShopBuyLog
order_id (RorderId
	buyer_uid (RbuyerUid
buy_ts (RbuyTsH
log_total_price (2 .PBShopBuyLog.LogTotalPriceEntryRlogTotalPrice+
buy_data (2.PBShopBuySingleRbuyData@
LogTotalPriceEntry
key (Rkey
value (Rvalue:8"∞
PBShopPlayerData
uid (Ruid"
last_check_ts (RlastCheckTs"
self_order_id (RselfOrderIdO
buy_product_list (2%.PBShopPlayerData.BuyProductListEntryRbuyProductListC
buy_car_data (2!.PBShopPlayerData.BuyCarDataEntryR
buyCarData*
	shop_logs (2.PBShopBuyLogRshopLogsA
BuyProductListEntry
key (Rkey
value (Rvalue:8=
BuyCarDataEntry
key (Rkey
value (Rvalue:8"'
PBGetShopDataReqCmd
uid (Ruid"ø
PBGetShopDataRspCmd
code (Rcode
error (	Rerror
uid (Ruid

now_sys_ts (RnowSysTs;
shop_player_data (2.PBShopPlayerDataRshopPlayerDataO
shop_server_buy (2'.PBGetShopDataRspCmd.ShopServerBuyEntryRshopServerBuy@
ShopServerBuyEntry
key (Rkey
value (Rvalue:8"i
PBShopAddBuyCarReqCmd
uid (Ruid

product_id (R	productId
product_num (R
productNum"˙
PBShopAddBuyCarRspCmd
code (Rcode
error (	Rerror
uid (Ruid

now_sys_ts (RnowSysTsH
buy_car_data (2&.PBShopAddBuyCarRspCmd.BuyCarDataEntryR
buyCarData=
BuyCarDataEntry
key (Rkey
value (Rvalue:8"∫
PBShopDelBuyCarReqCmd
uid (RuidN
product_id_num (2(.PBShopDelBuyCarReqCmd.ProductIdNumEntryRproductIdNum?
ProductIdNumEntry
key (Rkey
value (Rvalue:8"˙
PBShopDelBuyCarRspCmd
code (Rcode
error (	Rerror
uid (Ruid

now_sys_ts (RnowSysTsH
buy_car_data (2&.PBShopDelBuyCarRspCmd.BuyCarDataEntryR
buyCarData=
BuyCarDataEntry
key (Rkey
value (Rvalue:8"p
PBShopSelectBuy

product_id (R	productId
product_num (R
productNum

price_type (R	priceType"n
PBShopBuyReqCmd
uid (Ruid
with_car (RwithCar.

buy_id_num (2.PBShopSelectBuyRbuyIdNum"õ
PBShopBuyRspCmd
code (Rcode
error (	Rerror
uid (Ruid

now_sys_ts (RnowSysTs.

buy_id_num (2.PBShopSelectBuyRbuyIdNum"Ê
PBTreasureSingle
	config_id (RconfigId
	now_count (RnowCount

open_count (R	openCount(
no_guarantee_cnt (RnoGuaranteeCnt2
already_guarantee_cnt (RalreadyGuaranteeCnt
	get_count (RgetCount"ä
PBTreasurePlayerDataL
treasure_list (2'.PBTreasurePlayerData.TreasureListEntryRtreasureList&
total_get_count (RtotalGetCount(
total_open_count (RtotalOpenCountR
TreasureListEntry
key (Rkey'
value (2.PBTreasureSingleRvalue:8bproto3
â
season.proto"Ï
PBSeasonData
	season_id (RseasonId;

battle_num (2.PBSeasonData.BattleNumEntryR	battleNumJ
battle_complete (2!.PBSeasonData.BattleCompleteEntryRbattleComplete
booty_value (R
bootyValue"
total_game_ts (RtotalGameTs(
kill_monster_cnt (RkillMonsterCnt"
season_beg_ts (RseasonBegTs"
season_end_ts (RseasonEndTs<
BattleNumEntry
key (Rkey
value (Rvalue:8A
BattleCompleteEntry
key (Rkey
value (Rvalue:8"ƒ
PBSeasonPlayerData"
cur_season_id (RcurSeasonIdG
season_infos (2$.PBSeasonPlayerData.SeasonInfosEntryRseasonInfosT
story_line_record (2(.PBSeasonPlayerData.StoryLineRecordEntryRstoryLineRecordT
ghost_gate_record (2(.PBSeasonPlayerData.GhostGateRecordEntryRghostGateRecordW
boss_battle_record (2).PBSeasonPlayerData.BossBattleRecordEntryRbossBattleRecordZ
tower_battle_record (2*.PBSeasonPlayerData.TowerBattleRecordEntryRtowerBattleRecordM
SeasonInfosEntry
key (Rkey#
value (2.PBSeasonDataRvalue:8B
StoryLineRecordEntry
key (Rkey
value (Rvalue:8B
GhostGateRecordEntry
key (Rkey
value (Rvalue:8C
BossBattleRecordEntry
key (Rkey
value (Rvalue:8D
TowerBattleRecordEntry
key (Rkey
value (Rvalue:8"+
PBGetSeasonPlayerReqCmd
uid (Ruid"ç
PBGetSeasonPlayerRspCmd
code (Rcode
error (	Rerror
uid (Ruid6
season_datas (2.PBSeasonPlayerDataRseasonDatasbproto3
™

gods.proto"9

PBGodImage
	config_id (RconfigId
lv (Rlv"ß

PBGodBlock
idx (Ridx
god_id (RgodId&
burn_incense_id (RburnIncenseId(
burn_incense_val (RburnIncenseVal
burn_end_ts (R	burnEndTs"ò

PBUserGods9

gods_image (2.PBUserGods.GodsImageEntryR	godsImage9

gods_block (2.PBUserGods.GodsBlockEntryR	godsBlockI
GodsImageEntry
key (Rkey!
value (2.PBGodImageRvalue:8I
GodsBlockEntry
key (Rkey!
value (2.PBGodBlockRvalue:8"'
PBGodsGetInfoReqCmd
uid (Ruid"{
PBGodsGetInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	gods_info (2.PBUserGodsRgodsInfo"=
PBGodsInfoSyncCmd(
	gods_info (2.PBUserGodsRgodsInfo"=
PBGodsUnlockReqCmd
uid (Ruid
god_id (RgodId"z
PBGodsUnlockRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	god_image (2.PBGodImageRgodImage";
PBGodsUpLvReqCmd
uid (Ruid
god_id (RgodId"x
PBGodsUpLvRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	god_image (2.PBGodImageRgodImage"J
PBGodsBlockUnlockReqCmd
uid (Ruid

unlock_idx (R	unlockIdx"
PBGodsBlockUnlockRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	god_block (2.PBGodBlockRgodBlock"a
PBGodsWearOrTakeoffReqCmd
uid (Ruid
	block_idx (RblockIdx
god_id (RgodId"Å
PBGodsWearOrTakeoffRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	god_block (2.PBGodBlockRgodBlock"á
PBGodsBurnIncenseReqCmd
uid (Ruid
	block_idx (RblockIdx
god_id (RgodId&
burn_incense_id (RburnIncenseId"
PBGodsBurnIncenseRspCmd
code (Rcode
error (	Rerror
uid (Ruid(
	god_block (2.PBGodBlockRgodBlockbproto3
ÃV

user.protocommon.proto
item.proto	bag.proto
role.protoghost.protograde.proto
shop.protoaweitem.protoseason.proto
gods.proto"≈

PBUserAttr
uid (Ruid!
plateform_id (	RplateformId
	nick_name (	RnickName
	head_icon (RheadIcon
sex (Rsex

praise_num (R	praiseNum

head_frame (R	headFrame.
account_create_time (RaccountCreateTime#
account_level	 (RaccountLevel
account_exp
 (R
accountExp
guild_id (RguildId

guild_name (	R	guildName8
grade_show_info (2.PBGradeShowInfoRgradeShowInfo5
cur_show_role (2.PBSimpleRoleDataRcurShowRole8
pinch_face_data (2.PBPinchFaceDataRpinchFaceData
title (Rtitle
player_flag (R
playerFlag
online_time (R
onlineTime&
sum_online_time (RsumOnlineTime8
cur_show_ghost (2.PBSimpleGhostDataRcurShowGhost
	is_online (RisOnline
chat_ban (RchatBan"
chat_ban_time (RchatBanTime$
last_chat_time (RlastChatTime9

buff_datas (2.PBUserAttr.BuffDatasEntryR	buffDatas*
battle_report_ids (RbattleReportIds7
cur_model_role (2.PBSimpleRoleDataRcurModelRole+
last_fresh_mode_ts (RlastFreshModeTs/
last_energy_fresh_ts (RlastEnergyFreshTs,
battle_role_energy (RbattleRoleEnergy
is_demo (RisDemo 
ban_trade_ts  (R
banTradeTs$
ban_auction_ts! (RbanAuctionTs(
guild_badge_char" (	RguildBadgeChar

guild_duty# (R	guildDuty$
guild_show_uid$ (RguildShowUid.
safebox_active_tier% (RsafeboxActiveTierL
safebox_expire_ts& (2 .PBUserAttr.SafeboxExpireTsEntryRsafeboxExpireTs'
safebox_bag' (2.PBBagR
safeboxBag/
guild_badge_frame_id( (RguildBadgeFrameIdI
BuffDatasEntry
key (Rkey!
value (2.PBBuffDataRvalue:8B
SafeboxExpireTsEntry
key (Rkey
value (Rvalue:8"/
PBClientGetUsrSimInfoReqCmd
uid (Ruid"z
PBClientGetUsrSimInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid
info (2.PBUserAttrRinfo"0
PBClientGetAllUserAttrReqCmd
uid (Ruid"{
PBClientGetAllUserAttrRspCmd
code (Rcode
error (	Rerror
uid (Ruid
info (2.PBUserAttrRinfo"Q
PBSetUserAttrReqCmd
uid (Ruid
type (Rtype
value (Rvalue"i
PBSetUserAttrRspCmd
code (Rcode
error (	Rerror
type (Rtype
value (Rvalue"4
PBUserAttrSyncCmd
attr (2.PBUserAttrRattr"0
PBClientGetUsrBagsInfoReqCmd
uid (Ruid"≠
PBClientGetUsrBagsInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid$
	bags_info (2.PBBagsRbagsInfo+

coins_info (2.PBUserCoinsR	coinsInfo"ª
PBClientLightReqCmd
uid (Ruid
roleid (Rroleid
ghostid (Rghostid
bag_name (	RbagName
pos (Rpos
	config_id (RconfigId
uniqid (Runiqid"Â
PBClientLightRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid
ghostid (Rghostid
bag_name (	RbagName
pos (Rpos
	config_id (RconfigId
uniqid	 (Runiqid"`
PBClientItemUpLvReqCmd
uid (Ruid
	config_id (RconfigId
add_exp (RaddExp"ä
PBClientItemUpLvRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	config_id (RconfigId
add_exp (RaddExp"r
PBUseItemUpLvReqCmd
uid (Ruid
	target_id (RtargetId,

cost_items (2.PBItemSimpleR	costItems"ú
PBUseItemUpLvRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	target_id (RtargetId,

cost_items (2.PBItemSimpleR	costItems"I
PBClientItemUpStarReqCmd
uid (Ruid
	config_id (RconfigId"s
PBClientItemUpStarRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	config_id (RconfigId"c
PBClientItemRepairReqCmd
uid (Ruid#
repair_uniqid (RrepairUniqid
pos (Rpos"ç
PBClientItemRepairRspCmd
code (Rcode
error (	Rerror
uid (Ruid#
repair_uniqid (RrepairUniqid
pos (Rpos"d
PBGetOtherSimpleReqCmd
uid (Ruid
	quest_uid (RquestUid
	nick_name (	RnickName"í
PBGetOtherSimpleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	quest_uid (RquestUid
info (2.PBUserAttrRinfo"G
PBGetOtherDetailReqCmd
uid (Ruid
	quest_uid (RquestUid"é
PBGetOtherDetailRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	quest_uid (RquestUid
info (2.PBUserAttrRinfo(
	role_data (2.PBRoleDataRroleData+

ghost_data (2.PBGhostDataR	ghostDataU
grade_show_infos (2+.PBGetOtherDetailRspCmd.GradeShowInfosEntryRgradeShowInfos'
consume_bag	 (2.PBBagR
consumeBag3
model_role_data
 (2.PBRoleDataRmodelRoleData6
show_images_data (2.PBUserImageRshowImagesDataK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData4
aweitems_data (2.PBUserAweItemsRaweitemsData4
season_data (2.PBSeasonPlayerDataR
seasonData(
	gods_data (2.PBUserGodsRgodsDataS
GradeShowInfosEntry
key (Rkey&
value (2.PBGradeShowInfoRvalue:8"@
PBUseSkinGiftReqCmd
uid (Ruid
gift_id (RgiftId"j
PBUseSkinGiftRspCmd
code (Rcode
error (	Rerror
uid (Ruid
gift_id (RgiftId"q
PBSureCompositeReqCmd
uid (Ruid!
composite_id (RcompositeId#
composite_cnt (RcompositeCnt"õ
PBSureCompositeRspCmd
code (Rcode
error (	Rerror
uid (Ruid!
composite_id (RcompositeId#
composite_cnt (RcompositeCnt"s
PBRandomCompositeReqCmd
uid (Ruid!
composite_id (RcompositeId#
composite_cnt (RcompositeCnt"«
PBRandomCompositeRspCmd
code (Rcode
error (	Rerror
uid (Ruid!
composite_id (RcompositeId#
composite_cnt (RcompositeCnt(
	add_items (2.PBItemDataRaddItems"ø
PBInlayTabooWordReqCmd
uid (Ruid
roleid (Rroleid!
ghost_uniqid (RghostUniqid

inlay_type (R	inlayType
uniqid (Runiqid!
tabooword_id (RtaboowordId"È
PBInlayTabooWordRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roleid (Rroleid!
ghost_uniqid (RghostUniqid

inlay_type (R	inlayType
uniqid (Runiqid!
tabooword_id (RtaboowordId"D
PBModNickNameReqCmd
uid (Ruid
	nick_name (	RnickName"n
PBModNickNameRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	nick_name (	RnickName"ö
PBUseItemReqCmd
uid (Ruid
use_item_id (R	useItemId 
use_item_cnt (R
useItemCntK
choose_item_ids (2#.PBUseItemReqCmd.ChooseItemIdsEntryRchooseItemIds$
role_config_id (RroleConfigId@
ChooseItemIdsEntry
key (Rkey
value (Rvalue:8"ó
PBUseItemRspCmd
code (Rcode
error (	Rerror
uid (Ruid
use_item_id (R	useItemId 
use_item_cnt (R
useItemCnt$
role_config_id (RroleConfigId1
gift_add_items (2.PBItemDataRgiftAddItems-
gift_add_coins (2.PBCoinRgiftAddCoins"
PBUseUniqItemReqCmd
uid (Ruid
use_item_id (R	useItemId

use_uniqid (R	useUniqid
use_pos (RusePos"©
PBUseUniqItemRspCmd
code (Rcode
error (	Rerror
uid (Ruid
use_item_id (R	useItemId

use_uniqid (R	useUniqid
use_pos (RusePos"D
PBRefuseReturnRoomReqCmd
uid (Ruid
roomid (Rroomid"n
PBRefuseReturnRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid"i
PBItemChangeSkinReqCmd
uid (Ruid$
item_config_id (RitemConfigId
skin_id (RskinId"ì
PBItemChangeSkinRspCmd
code (Rcode
error (	Rerror
uid (Ruid$
item_config_id (RitemConfigId
skin_id (RskinId"ï
 PBHeadFrameTitleChangeHeadReqCmd
uid (Ruid 
head_icon_id (R
headIconId"
head_frame_id (RheadFrameId
title_id (RtitleId"ø
 PBHeadFrameTitleChangeHeadRspCmd
code (Rcode
error (	Rerror
uid (Ruid 
head_icon_id (R
headIconId"
head_frame_id (RheadFrameId
title_id (RtitleId"+
PBGetTreasureInfoReqCmd
uid (Ruid"ì
PBGetTreasureInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid<
treasure_datas (2.PBTreasurePlayerDataRtreasureDatas"q
PBOpenTreasureReqCmd
uid (Ruid(
open_treasure_id (RopenTreasureId

open_count (R	openCount"∂
PBOpenTreasureRspCmd
code (Rcode
error (	Rerror
uid (Ruid6
treasure_data (2.PBTreasureSingleRtreasureData*
	add_items (2.PBItemSimpleRaddItems"]
PBGetBattleReportSimpleReqCmd
uid (Ruid*
battle_report_ids (RbattleReportIds"à
PBGetBattleReportSimpleRspCmd
code (Rcode
error (	Rerror
uid (Ruide
battle_report_infos (25.PBGetBattleReportSimpleRspCmd.BattleReportInfosEntryRbattleReportInfosD
BattleReportInfosEntry
key (Rkey
value (	Rvalue:8"Ú
PBBattleTeamMemberBrief
uid (Ruid
	report_id (RreportId
status (Rstatus
	nick_name (	RnickName
	head_icon (RheadIcon

head_frame (R	headFrame
level (Rlevel
guild_id (RguildId

guild_name	 (	R	guildName/
guild_badge_frame_id
 (RguildBadgeFrameId
role_id (RroleId

brief_json (	R	briefJson"ı
PBBattleReportListItem
	report_id (RreportId
match_id (RmatchId
squad_id (RsquadId,
expected_team_size (RexpectedTeamSize

chapter_id (R	chapterId

difficulty (R
difficulty
	season_id (RseasonId
start_ts (RstartTs&
self_brief_json	 (	RselfBriefJson;
team_members
 (2.PBBattleTeamMemberBriefRteamMembers"√
PBGetBattleReportDetailReqCmd
uid (Ruid
	start_idx (RstartIdx
end_idx (RendIdx

chapter_id (R	chapterId

difficulty (R
difficulty
	season_id (RseasonId"˛
PBGetBattleReportDetailRspCmd
code (Rcode
error (	Rerror
uid (Ruide
battle_report_infos (25.PBGetBattleReportDetailRspCmd.BattleReportInfosEntryRbattleReportInfos6

list_items (2.PBBattleReportListItemR	listItems
total_count (R
totalCount
	win_count (RwinCountD
BattleReportInfosEntry
key (Rkey
value (	Rvalue:8":
PBGetBattleReportByIdReqCmd
	report_id (RreportId"Ö
PBGetBattleReportByIdRspCmd
code (Rcode
error (	Rerror
	report_id (RreportId
report_data (	R
reportData"e
PBClientStrongRepairReqCmd
uid (Ruid#
repair_uniqid (RrepairUniqid
pos (Rpos"è
PBClientStrongRepairRspCmd
code (Rcode
error (	Rerror
uid (Ruid#
repair_uniqid (RrepairUniqid
pos (Rpos"^
PBTestBagReqCmd!
test_bag (2.PBBagRtestBag(
	test_item (2.PBItemDataRtestItem"à
PBTestBagRspCmd
code (Rcode
error (	Rerror!
test_bag (2.PBBagRtestBag(
	test_item (2.PBItemDataRtestItembproto3
‚≥
guild.proto
item.proto"±
PBGuildSimpleInfo
guild_id (RguildId
show_uid (RshowUid
name (	Rname

badge_char (	R	badgeChar
level (Rlevel!
member_count (RmemberCount(
member_max_count (RmemberMaxCount!
online_count (RonlineCount'
week_activeness	 (RweekActiveness&
week_active_num
 (RweekActiveNum%
president_name (	RpresidentName
status (Rstatus
notice (	Rnotice
	join_mode (RjoinMode
	min_level (RminLevel$
badge_frame_id (RbadgeFrameId%
recruit_notice (	RrecruitNotice"ü
PBGuildAppraiseShelfItem
shelf_id (RshelfId
	owner_uid (RownerUid

owner_name (	R	ownerName
item_cfg_id (R	itemCfgId 
item_uniq_id (R
itemUniqId

remain_num (R	remainNum
prepaid_fee (R
prepaidFee
status (Rstatus
is_fake	 (RisFake
helper_name
 (	R
helperName
final_price (R
finalPrice 
fake_cut_pct (R
fakeCutPct
put_ts (RputTs"L
PBGuildAppraiseOwnerHelpCnt
	owner_uid (RownerUid
cnt (Rcnt"u
PBGuildAppraiseHelpUserDB
	total_cnt (RtotalCnt;

owner_cnts (2.PBGuildAppraiseOwnerHelpCntR	ownerCnts"ﬂ
PBGuildDivinationBoardRow
uid (Ruid
name (	Rname

fortune_id (R	fortuneId#
incense_likes (RincenseLikes*
peace_incense_cnt (RpeaceIncenseCnt
acted (Racted
linked (Rlinked"X
PBGuildDivinationInteractUserDB
count (Rcount
target_uids (R
targetUids"ü
PBGuildSupplyDaySnapshot
day_id (RdayId'
yesterday_score (RyesterdayScore
grade (Rgrade
base_lingbi (R
baseLingbi

base_boxes (R	baseBoxes!
stipend_tier (RstipendTier%
stipend_lingbi (RstipendLingbi#
stipend_boxes (RstipendBoxes"ã
PBGuildBagAntiqueView
item_cfg_id (R	itemCfgId 
item_uniq_id (R
itemUniqId
bag_pos (RbagPos&
real_antique_id (RrealAntiqueId
quality (Rquality

remain_num (R	remainNum
	est_price (RestPrice
base_fee (RbaseFee"À
PBGuildMemberData
uid (Ruid
nickname (	Rnickname#
account_level (RaccountLevel
duty_id (RdutyId
duty_rights (R
dutyRights&
duty_appoint_ts (RdutyAppointTs
join_ts (RjoinTs"
last_login_ts (RlastLoginTs
online	 (Ronline'
week_contribute
 (RweekContribute(
daily_expel_used (RdailyExpelUsed*
daily_expel_reset (RdailyExpelReset)
total_contribute (RtotalContribute
	head_icon (RheadIcon

head_frame (R	headFrame
boss_day_id (R	bossDayId1
boss_best_score_today (RbossBestScoreToday.
boss_attempts_today (RbossAttemptsToday/
boss_tier1_this_week (RbossTier1ThisWeek,
supply_score_today (RsupplyScoreToday-
supply_score_day_id (RsupplyScoreDayId4
yesterday_supply_score (RyesterdaySupplyScore4
yesterday_supply_grade (RyesterdaySupplyGradeI
pending_supply_days (2.PBGuildSupplyDaySnapshotRpendingSupplyDays"ù
PBGuildApplyInfo
uid (Ruid
nickname (	Rnickname#
account_level (RaccountLevel
apply_ts (RapplyTs
	expire_ts (RexpireTs"¶
PBGuildInviteInfo
guild_id (RguildId
show_uid (RshowUid

guild_name (	R	guildName

badge_char (	R	badgeChar
guild_level (R
guildLevel
inviter_uid (R
inviterUid!
inviter_name (	RinviterName
	invite_ts (RinviteTs
	expire_ts	 (RexpireTs"Ä
PBGuildRemovedRestoreInfo
uid (Ruid
nickname (	Rnickname

removed_ts (R	removedTs
	expire_ts (RexpireTs*
prev_week_contrib (RprevWeekContrib+
prev_week_boss_dmg (RprevWeekBossDmg 
prev_week_id (R
prevWeekId"o
PBGuildTransferPending

target_uid (R	targetUid
start_ts (RstartTs
	expire_ts (RexpireTs"ﬂ
PBGuildBossWeekState
week_id (RweekId"
elem_affix_id (RelemAffixId$
combo_affix_id (RcomboAffixId*
guild_week_breaks (RguildWeekBreaks(
guild_week_score (RguildWeekScoreM
week_join_uids (2'.PBGuildBossWeekState.WeekJoinUidsEntryRweekJoinUids?
WeekJoinUidsEntry
key (Rkey
value (Rvalue:8"£
PBGuildShopItemView
cfg_id (RcfgId

real_price (R	realPrice

bought_cnt (R	boughtCnt
	max_quota (RmaxQuota
unlocked (Runlocked"⁄
PBGuildInfoDB
guild_id (RguildId
show_uid (RshowUid
name (	Rname

badge_char (	R	badgeChar
level (Rlevel
exp (Rexp
fund (Rfund#
president_uid (RpresidentUid
build_ts	 (RbuildTs
status
 (Rstatus
week_id (RweekId'
week_activeness (RweekActivenessL
week_active_uids (2".PBGuildInfoDB.WeekActiveUidsEntryRweekActiveUids5
members (2.PBGuildInfoDB.MembersEntryRmembers0

apply_list (2.PBGuildApplyInfoR	applyList=
restore_list (2.PBGuildRemovedRestoreInfoRrestoreList1
last_badge_modify_day (RlastBadgeModifyDay1
last_transfer_week_id (RlastTransferWeekIdB
pending_transfer (2.PBGuildTransferPendingRpendingTransfer!
exp_overflow (RexpOverflow
notice (	Rnotice;
	buildings (2.PBGuildInfoDB.BuildingsEntryR	buildings2
	boss_week (2.PBGuildBossWeekStateRbossWeek!
reserve_fund (RreserveFund0
priority_building_id (RpriorityBuildingId$
member_max_num (RmemberMaxNum
	join_mode (RjoinMode
	min_level (RminLevel$
badge_frame_id (RbadgeFrameId2
unlocked_badge_frames (RunlockedBadgeFrames2
upgrading_building_id (RupgradingBuildingId$
upgrade_end_ts  (RupgradeEndTs*
upgrade_total_sec! (RupgradeTotalSec.
upgrade_assist_uids" (RupgradeAssistUids-
daily_donate_cat_id# (RdailyDonateCatId-
daily_donate_day_id$ (RdailyDonateDayId,
donate_cycle_order% (RdonateCycleOrder%
recruit_notice& (	RrecruitNotice.
supply_stipend_tier' (RsupplyStipendTier*
divination_day_id( (RdivinationDayId8
divination_resonance_pts) (RdivinationResonancePtsH
appraise_shelf* (2!.PBGuildInfoDB.AppraiseShelfEntryRappraiseShelf*
appraise_help_day+ (RappraiseHelpDayO
appraise_help_cnt, (2#.PBGuildInfoDB.AppraiseHelpCntEntryRappraiseHelpCntN
divination_board- (2#.PBGuildInfoDB.DivinationBoardEntryRdivinationBoardZ
divination_interacts. (2'.PBGuildInfoDB.DivinationInteractsEntryRdivinationInteracts1
stipend_settle_day_id/ (RstipendSettleDayIdR
badge_frame_expire0 (2$.PBGuildInfoDB.BadgeFrameExpireEntryRbadgeFrameExpire
war_tier1 (RwarTierA
WeekActiveUidsEntry
key (Rkey
value (Rvalue:8N
MembersEntry
key (Rkey(
value (2.PBGuildMemberDataRvalue:8<
BuildingsEntry
key (Rkey
value (Rvalue:8[
AppraiseShelfEntry
key (Rkey/
value (2.PBGuildAppraiseShelfItemRvalue:8^
AppraiseHelpCntEntry
key (Rkey0
value (2.PBGuildAppraiseHelpUserDBRvalue:8^
DivinationBoardEntry
key (Rkey0
value (2.PBGuildDivinationBoardRowRvalue:8h
DivinationInteractsEntry
key (Rkey6
value (2 .PBGuildDivinationInteractUserDBRvalue:8C
BadgeFrameExpireEntry
key (Rkey
value (Rvalue:8"°
PBUserGuildSkillDataI
skill_levels (2&.PBUserGuildSkillData.SkillLevelsEntryRskillLevels>
SkillLevelsEntry
key (Rkey
value (Rvalue:8"ä
PBGuildDailyMissionItem

mission_id (R	missionId
	cur_value (RcurValue

target_val (R	targetVal
state (Rstate"œ
PBUserGuildExtDB
uid (Ruid4

skill_data (2.PBUserGuildSkillDataR	skillData-
last_daily_reset_ts (RlastDailyResetTs$
donate_mat_cnt (RdonateMatCnt&
donate_coin_cnt (RdonateCoinCnt,
boss_entered_today (RbossEnteredToday1
boss_best_score_today (RbossBestScoreToday.
join_cooldown_until (RjoinCooldownUntil 
week_bind_id	 (R
weekBindId+
week_bind_guild_id
 (RweekBindGuildId,
invites (2.PBGuildInviteInfoRinvites?
daily_missions (2.PBGuildDailyMissionItemRdailyMissions*
daily_reroll_used (RdailyRerollUsed.
boss_milestone_mask (RbossMilestoneMask/
last_weekly_reset_ts (RlastWeeklyResetTsI
shop_daily_buy (2#.PBUserGuildExtDB.ShopDailyBuyEntryRshopDailyBuyL
shop_weekly_buy (2$.PBUserGuildExtDB.ShopWeeklyBuyEntryRshopWeeklyBuyO
shop_forever_buy (2%.PBUserGuildExtDB.ShopForeverBuyEntryRshopForeverBuy.
boss_attempts_today (RbossAttemptsToday5
boss_claimed_tier_today (RbossClaimedTierToday3
boss_best_breaks_today (RbossBestBreaksToday1
boss_joined_this_week (RbossJoinedThisWeek0
week_personal_active (RweekPersonalActive&
week_chest_mask (RweekChestMask3
daily_exp_contrib_used (RdailyExpContribUsed1
team_assist_cnt_today (RteamAssistCntToday0
divination_free_used (RdivinationFreeUsed0
divination_paid_used (RdivinationPaidUsed:
divination_resonance_mask (RdivinationResonanceMask0
supply_claimed_today (RsupplyClaimedToday7
team_assist_earned_today (RteamAssistEarnedToday2
create_cooldown_until  (RcreateCooldownUntil2
divination_fortune_id! (RdivinationFortuneId+
divination_locked" (RdivinationLocked=
divination_free_reroll_used# (RdivinationFreeRerollUsed<
divination_instant_claimed$ (RdivinationInstantClaimed;
divination_reverse_week_id% (RdivinationReverseWeekIdA
divination_lucky_gift_claimed& (RdivinationLuckyGiftClaimed<
divination_talisman_active' (RdivinationTalismanActive?
ShopDailyBuyEntry
key (Rkey
value (Rvalue:8@
ShopWeeklyBuyEntry
key (Rkey
value (Rvalue:8A
ShopForeverBuyEntry
key (Rkey
value (Rvalue:8"È
PBGuildBossRankItem
rank (Rrank
guild_id (RguildId
show_uid (RshowUid
name (	Rname

badge_char (	R	badgeChar
total_score (R
totalScore
join_num (RjoinNum
reach_ts (RreachTs"ç
PBGuildRecordInfo
record_type (R
recordType
op_uid (RopUid
op_name (	RopName

target_uid (R	targetUid
target_name (	R
targetName
param1 (Rparam1
param2 (Rparam2
detail (	Rdetail
record_time	 (R
recordTime"a
PBGuildRecordDB
guild_id (RguildId3
record_list (2.PBGuildRecordInfoR
recordList"V
PBGuildShopDB
guild_id (RguildId*
last_refresh_time (RlastRefreshTime"Z
PBGuildBagDB
guild_id (RguildId/
bag_item_list (2.PBItemDataRbagItemList"M
PBGuildCreateGuildReqCmd
name (	Rname

badge_char (	R	badgeChar"l
PBGuildCreateGuildRspCmd
code (Rcode
error (	Rerror&
info (2.PBGuildSimpleInfoRinfo"`
PBGuildSearchReqCmd
keyword (	Rkeyword
page (Rpage
	page_size (RpageSize"}
PBGuildSearchRspCmd
code (Rcode
error (	Rerror&
list (2.PBGuildSimpleInfoRlist
total (Rtotal"
PBGuildGetDetailReqCmd" 
PBGuildGetDetailRspCmd
code (Rcode
error (	Rerror&
info (2.PBGuildSimpleInfoRinfo
exp (Rexp!
exp_overflow (RexpOverflow
fund (Rfund!
reserve_fund (RreserveFundD
	buildings (2&.PBGuildGetDetailRspCmd.BuildingsEntryR	buildings0
priority_building_id	 (RpriorityBuildingId2
	boss_week
 (2.PBGuildBossWeekStateRbossWeek
my_duty (RmyDuty
	my_rights (RmyRights,
self_ext (2.PBUserGuildExtDBRselfExt
	week_rank (RweekRank&
week_boss_score (RweekBossScore"
next_rank_gap (RnextRankGapB
pending_transfer (2.PBGuildTransferPendingRpendingTransfer2
upgrading_building_id (RupgradingBuildingId$
upgrade_end_ts (RupgradeEndTs*
upgrade_total_sec (RupgradeTotalSec,
upgrade_assist_cnt (RupgradeAssistCnt2
self_assisted_upgrade (RselfAssistedUpgrade-
daily_donate_cat_id (RdailyDonateCatId2
unlocked_badge_frames (RunlockedBadgeFrames%
recruit_notice (	RrecruitNotice.
supply_stipend_tier (RsupplyStipendTier8
divination_resonance_pts (RdivinationResonancePtsD
appraise_shelves (2.PBGuildAppraiseShelfItemRappraiseShelvesE
divination_board (2.PBGuildDivinationBoardRowRdivinationBoard9
bag_antiques (2.PBGuildBagAntiqueViewRbagAntiquesX
donate_mat_counts (2,.PBGuildGetDetailRspCmd.DonateMatCountsEntryRdonateMatCounts5
pending_supply_days_cnt  (RpendingSupplyDaysCnt2
pending_supply_lingbi! (RpendingSupplyLingbi0
pending_supply_boxes" (RpendingSupplyBoxes4
yesterday_supply_score# (RyesterdaySupplyScore4
yesterday_supply_grade$ (RyesterdaySupplyGrade,
today_supply_score% (RtodaySupplyScore<
BuildingsEntry
key (Rkey
value (Rvalue:8B
DonateMatCountsEntry
key (Rkey
value (Rvalue:8"c
PBGuildGetMembersReqCmd
page (Rpage
	page_size (RpageSize
sort_by (RsortBy"Å
PBGuildGetMembersRspCmd
code (Rcode
error (	Rerror&
list (2.PBGuildMemberDataRlist
total (Rtotal"
PBGuildGetApplyListReqCmd"l
PBGuildGetApplyListRspCmd
code (Rcode
error (	Rerror%
list (2.PBGuildApplyInfoRlist"J
PBGuildGetRecordsReqCmd
page (Rpage
	page_size (RpageSize"Å
PBGuildGetRecordsRspCmd
code (Rcode
error (	Rerror&
list (2.PBGuildRecordInfoRlist
total (Rtotal"3
PBGuildApplyJoinReqCmd
guild_id (RguildId"B
PBGuildApplyJoinRspCmd
code (Rcode
error (	Rerror"O
PBGuildAnswerApplyReqCmd

target_uid (R	targetUid
agree (Ragree"D
PBGuildAnswerApplyRspCmd
code (Rcode
error (	Rerror"4
PBGuildInviteReqCmd

target_uid (R	targetUid"?
PBGuildInviteRspCmd
code (Rcode
error (	Rerror"N
PBGuildAnswerInviteReqCmd
guild_id (RguildId
accept (Raccept"E
PBGuildAnswerInviteRspCmd
code (Rcode
error (	Rerror"P
PBGuildSetElderReqCmd

target_uid (R	targetUid
appoint (Rappoint"A
PBGuildSetElderRspCmd
code (Rcode
error (	Rerror"X
PBGuildSetRightsReqCmd

target_uid (R	targetUid
rights_mask (R
rightsMask"B
PBGuildSetRightsRspCmd
code (Rcode
error (	Rerror"6
PBGuildTransferReqCmd

target_uid (R	targetUid"A
PBGuildTransferRspCmd
code (Rcode
error (	Rerror"5
PBGuildAnswerTransferReqCmd
accept (Raccept"G
PBGuildAnswerTransferRspCmd
code (Rcode
error (	Rerror"3
PBGuildExpelReqCmd

target_uid (R	targetUid">
PBGuildExpelRspCmd
code (Rcode
error (	Rerror"5
PBGuildRestoreReqCmd

target_uid (R	targetUid"@
PBGuildRestoreRspCmd
code (Rcode
error (	Rerror"
PBGuildQuitReqCmd"=
PBGuildQuitRspCmd
code (Rcode
error (	Rerror"9
PBGuildDismissReqCmd!
confirm_name (	RconfirmName"@
PBGuildDismissRspCmd
code (Rcode
error (	Rerror"4
PBGuildModifyNameReqCmd
new_name (	RnewName"C
PBGuildModifyNameRspCmd
code (Rcode
error (	Rerror"f
PBGuildModifyBadgeReqCmd$
new_badge_char (	RnewBadgeChar$
badge_frame_id (RbadgeFrameId"D
PBGuildModifyBadgeRspCmd
code (Rcode
error (	Rerror"3
PBGuildModifyNoticeReqCmd
notice (	Rnotice"]
PBGuildModifyNoticeRspCmd
code (Rcode
error (	Rerror
notice (	Rnotice"?
PBGuildUpgradeBuildingReqCmd
building_id (R
buildingId"º
PBGuildUpgradeBuildingRspCmd
code (Rcode
error (	Rerror
building_id (R
buildingId
	new_level (RnewLevel
new_exp (RnewExp(
new_exp_overflow (RnewExpOverflow
remain_fund (R
remainFund$
upgrade_end_ts (RupgradeEndTs*
upgrade_total_sec	 (RupgradeTotalSec"C
 PBGuildSetPriorityBuildingReqCmd
building_id (R
buildingId"~
 PBGuildSetPriorityBuildingRspCmd
code (Rcode
error (	Rerror0
priority_building_id (RpriorityBuildingId"a
PBGuildDonateReqCmd
donate_type (R
donateType
tier (Rtier
cfg_id (RcfgId"É
PBGuildDonateRspCmd
code (Rcode
error (	Rerror
add_contrib (R
addContrib
new_exp (RnewExp(
new_exp_overflow (RnewExpOverflow
new_fund (RnewFund(
new_reserve_fund (RnewReserveFund
used_cnt (RusedCnt":
PBGuildClaimMissionReqCmd

mission_id (R	missionId"´
PBGuildClaimMissionRspCmd
code (Rcode
error (	Rerror
add_contrib (R
addContrib
new_fund (RnewFund(
new_reserve_fund (RnewReserveFund";
PBGuildRerollMissionReqCmd

slot_index (R	slotIndex"ú
PBGuildRerollMissionRspCmd
code (Rcode
error (	Rerror3
new_item (2.PBGuildDailyMissionItemRnewItem
used_reroll (R
usedReroll"6
PBGuildUpgradeSkillReqCmd
skill_id (RskillId"§
PBGuildUpgradeSkillRspCmd
code (Rcode
error (	Rerror
skill_id (RskillId
	new_level (RnewLevel%
remain_contrib (RremainContrib"
PBGuildBossGetRankReqCmd"°
PBGuildBossGetRankRspCmd
code (Rcode
error (	Rerror(
top3 (2.PBGuildBossRankItemRtop31
	self_item (2.PBGuildBossRankItemRselfItem"
PBGuildBossEnterSoloReqCmd"^
PBGuildBossEnterSoloRspCmd
code (Rcode
roomid (Rroomid
error (	Rerror"D
PBGuildBossClaimMilestoneReqCmd!
milestone_id (RmilestoneId"f
PBGuildBossClaimMilestoneRspCmd
code (Rcode
error (	Rerror
new_mask (RnewMask"9
PBGuildShopGetListReqCmd

shelf_type (R	shelfType"≤
PBGuildShopGetListRspCmd
code (Rcode
error (	Rerror
treasure_lv (R
treasureLv
discount_bp (R
discountBp*
items (2.PBGuildShopItemViewRitems"C
PBGuildShopBuyReqCmd
cfg_id (RcfgId
count (Rcount"û
PBGuildShopBuyRspCmd
code (Rcode
error (	Rerror
cfg_id (RcfgId$
new_bought_cnt (RnewBoughtCnt
remain_coin (R
remainCoin"®
PBGuildInfoSyncCmd&
info (2.PBGuildSimpleInfoRinfo
exp (Rexp!
exp_overflow (RexpOverflow
fund (Rfund!
reserve_fund (RreserveFund"X
PBGuildMemberChangeSyncCmd
op (Rop*
member (2.PBGuildMemberDataRmember"@
PBGuildApplyNotifySyncCmd#
pending_count (RpendingCount"H
PBGuildInviteNotifySyncCmd*
invite (2.PBGuildInviteInfoRinvite"\
PBGuildKickedSyncCmd

guild_name (	R	guildName%
cooldown_until (RcooldownUntil"8
PBGuildDismissedSyncCmd

guild_name (	R	guildName"∞
PBGuildBuildingUpgradeSyncCmd
building_id (R
buildingId
	new_level (RnewLevel
op_name (	RopName
remain_fund (R
remainFund&
new_max_members (RnewMaxMembers$
upgrade_end_ts (RupgradeEndTs*
upgrade_total_sec (RupgradeTotalSec

assist_cnt (R	assistCnt"X
PBGuildSetVicePresidentReqCmd

target_uid (R	targetUid
appoint (Rappoint"I
PBGuildSetVicePresidentRspCmd
code (Rcode
error (	Rerror"Å
PBGuildModifyJoinSettingReqCmd
	join_mode (RjoinMode
	min_level (RminLevel%
recruit_notice (	RrecruitNotice"´
PBGuildModifyJoinSettingRspCmd
code (Rcode
error (	Rerror
	join_mode (RjoinMode
	min_level (RminLevel%
recruit_notice (	RrecruitNotice"
PBGuildAssistUpgradeReqCmd"À
PBGuildAssistUpgradeRspCmd
code (Rcode
error (	Rerror+
new_upgrade_end_ts (RnewUpgradeEndTs

assist_cnt (R	assistCnt
finished (Rfinished
	new_level (RnewLevel"8
PBGuildClaimWeekChestReqCmd
award_id (RawardId"b
PBGuildClaimWeekChestRspCmd
code (Rcode
error (	Rerror
new_mask (RnewMask"5
PBGuildBatchAnswerApplyReqCmd
agree (Ragree"n
PBGuildBatchAnswerApplyRspCmd
code (Rcode
error (	Rerror#
processed_cnt (RprocessedCnt"B
PBGuildSetSupplyStipendReqCmd!
stipend_tier (RstipendTier"l
PBGuildSetSupplyStipendRspCmd
code (Rcode
error (	Rerror!
stipend_tier (RstipendTier"
PBGuildClaimSupplyReqCmd"´
PBGuildClaimSupplyRspCmd
code (Rcode
error (	Rerror!
claimed_days (RclaimedDays!
total_lingbi (RtotalLingbi
total_boxes (R
totalBoxes"
PBGuildClaimTeamAssistReqCmd"©
PBGuildClaimTeamAssistRspCmd
code (Rcode
error (	Rerror
claimed_cnt (R
claimedCnt

add_stones (R	addStones
add_contrib (R
addContrib"u
PBGuildAppraisePutReqCmd
item_cfg_id (R	itemCfgId 
item_uniq_id (R
itemUniqId
bag_pos (RbagPos"s
PBGuildAppraisePutRspCmd
code (Rcode
error (	Rerror-
item (2.PBGuildAppraiseShelfItemRitem"6
PBGuildAppraiseHelpReqCmd
shelf_id (RshelfId"ï
PBGuildAppraiseHelpRspCmd
code (Rcode
error (	Rerror-
item (2.PBGuildAppraiseShelfItemRitem
add_contrib (R
addContrib"R
PBGuildAppraiseTakeReqCmd
shelf_id (RshelfId
withdraw (Rwithdraw"∆
PBGuildAppraiseTakeRspCmd
code (Rcode
error (	Rerror

refund_fee (R	refundFee
is_fake (RisFake
final_price (R
finalPrice&
real_antique_id (RrealAntiqueId":
PBGuildDivinationDrawReqCmd
	is_reroll (RisReroll"›
PBGuildDivinationDrawRspCmd
code (Rcode
error (	Rerror

fortune_id (R	fortuneId
locked (Rlocked
	free_used (RfreeUsed
	paid_used (RpaidUsed#
resonance_pts (RresonancePts"P
PBGuildDivinationInteractReqCmd

target_uid (R	targetUid
op (Rop"≤
PBGuildDivinationInteractRspCmd
code (Rcode
error (	Rerror
add_contrib (R
addContrib

add_lingbi (R	addLingbi%
target_incense (RtargetIncense"L
%PBGuildDivinationClaimResonanceReqCmd#
milestone_idx (RmilestoneIdx"l
%PBGuildDivinationClaimResonanceRspCmd
code (Rcode
error (	Rerror
new_mask (RnewMask*@
enPBGuildStatus
eGS_None 

eGS_Normal
eGS_Destroy*h
enPBGuildDuty
eGD_None 
eGD_President
	eGD_Elder
eGD_Disciple
eGD_VicePresident*é
enPBGuildRightBit
eGR_None 
eGR_Approve

eGR_Invite
	eGR_Expel
eGR_UpgradeBuilding

eGR_Notice
eGR_WarCommand *É
enPBGuildBuildingType
eGB_None 
eGB_MainHall
eGB_Library
eGB_Treasure
eGB_DemonTower
eGB_SpiritAltar*O
enPBGuildDonateType
eDonate_None 
eDonate_Material
eDonate_Coin*ì
enPBGuildRecordType
eRT_None 

eRT_Create
eRT_Join
eRT_Quit
	eRT_Expel
eRT_Restore
eRT_DutyChange
eRT_Transfer
eRT_AutoTransfer

eRT_Rename	
eRT_ChangeBadge

eRT_LevelUp

eRT_Donate
eRT_Dismiss
eRT_ForceRename
eRT_BuildingUpgrade
eRT_NoticeChange
eRT_AssistUpgrade
eRT_JoinSettingChange
eRT_ReserveDistributebproto3
ÃU
dsnode.protocommon.proto
item.proto
user.proto	bag.proto
role.proto
gods.protoaweitem.protoghost.protoguild.proto"‡

PBGameChangeRoleInfo
roleid (Rroleid 
add_role_exp (R
addRoleExpb
magic_item_durability (2..PBGameChangeRoleInfo.MagicItemDurabilityEntryRmagicItemDurabilityk
digrams_cards_durability (21.PBGameChangeRoleInfo.DigramsCardsDurabilityEntryRdigramsCardsDurabilityb
space_ring_durability (2..PBGameChangeRoleInfo.SpaceRingDurabilityEntryRspaceRingDurabilityM
magic_item_exp (2'.PBGameChangeRoleInfo.MagicItemExpEntryRmagicItemExpV
digrams_cards_exp (2*.PBGameChangeRoleInfo.DigramsCardsExpEntryRdigramsCardsExpM
space_ring_exp (2'.PBGameChangeRoleInfo.SpaceRingExpEntryRspaceRingExpe
ghost_relic_durability	 (2/.PBGameChangeRoleInfo.GhostRelicDurabilityEntryRghostRelicDurabilityP
ghost_relic_exp
 (2(.PBGameChangeRoleInfo.GhostRelicExpEntryRghostRelicExpF
MagicItemDurabilityEntry
key (Rkey
value (Rvalue:8I
DigramsCardsDurabilityEntry
key (Rkey
value (Rvalue:8F
SpaceRingDurabilityEntry
key (Rkey
value (Rvalue:8?
MagicItemExpEntry
key (Rkey
value (Rvalue:8B
DigramsCardsExpEntry
key (Rkey
value (Rvalue:8?
SpaceRingExpEntry
key (Rkey
value (Rvalue:8G
GhostRelicDurabilityEntry
key (Rkey
value (Rvalue:8@
GhostRelicExpEntry
key (Rkey
value (Rvalue:8"ì
PBGhostSettleChange!
ghost_uniqid (RghostUniqid
	life_cost (RlifeCost
	death_cnt (RdeathCnt
capture_cnt (R
captureCnt"r
PBInGameKillMonster

monster_id (R	monsterId!
monster_type (RmonsterType
kill_cnt (RkillCnt"t
PBDsUseItemInfo
	config_id (RconfigId

item_count (R	itemCount%
cur_durability (RcurDurability"h
PBInGameOpenPot
open_cnt (RopenCnt
pot_type (RpotType
pot_quality (R
potQuality"ô
PBGameSettle
settle_data (	R
settleData-
account_experience (RaccountExperience?
game_role_change (2.PBGameChangeRoleInfoRgameRoleChange'
consume_bag (2.PBBagR
consumeBag#
	booty_bag (2.PBBagRbootyBag!
tool_bag (2.PBBagRtoolBag
grade_id (RgradeId!
change_score (RchangeScore.
reward_boxs	 (2.PBItemSimpleR
rewardBoxsD
game_missions
 (2.PBGameSettle.GameMissionsEntryRgameMissions9
kill_monsters (2.PBInGameKillMonsterRkillMonsters

chapter_id (R	chapterId

difficulty (R
difficulty$
battle_god_ids (RbattleGodIds
booty_value (R
bootyValue,
settle_simple_data (	RsettleSimpleData"
start_game_ts (RstartGameTs
end_game_ts (R	endGameTs
is_complete (R
isComplete>
booty_coins (2.PBGameSettle.BootyCoinsEntryR
bootyCoins>
booty_items (2.PBGameSettle.BootyItemsEntryR
bootyItems8
booty_use_items (2.PBDsUseItemInfoRbootyUseItems!
damage_value (RdamageValue#
healing_value (RhealingValue6
total_open_cnt (2.PBInGameOpenPotRtotalOpenCnt"
fall_down_cnt (RfallDownCnt
pull_up_cnt (R	pullUpCnt&
weight_use_rate (RweightUseRate
is_team (RisTeam

is_retreat (R	isRetreat,
main_task_complete (RmainTaskComplete 
sub_task_cnt  (R
subTaskCnt&
kill_ghost_king! (RkillGhostKing1
out_uniq_items" (2.PBItemDataRoutUniqItemsQ
game_collect_items# (2#.PBGameSettle.GameCollectItemsEntryRgameCollectItemsQ
game_consume_items$ (2#.PBGameSettle.GameConsumeItemsEntryRgameConsumeItemsK
ghost_king_kills% (2!.PBGameSettle.GhostKingKillsEntryRghostKingKills
	mode_tags& (RmodeTags7
ghost_change' (2.PBGhostSettleChangeRghostChange-
guild_boss_team_dmg( (RguildBossTeamDmg(
guild_boss_score) (RguildBossScore/
guild_boss_break_cnt* (RguildBossBreakCnt-
guild_boss_stay_sec+ (RguildBossStaySec
	pvp_kills, (RpvpKills
pvp_assists- (R
pvpAssists*
pvp_yangqi_breaks. (RpvpYangqiBreaks-
loot_value_from_pvp/ (RlootValueFromPvp

squad_rank0 (R	squadRank"
is_solo_entry1 (RisSoloEntry+
durability_capped2 (RdurabilityCapped-
pvp_net_booty_value3 (RpvpNetBootyValue'
safebox_bag4 (2.PBBagR
safeboxBag?
GameMissionsEntry
key (Rkey
value (Rvalue:8F
BootyCoinsEntry
key (Rkey
value (2.PBCoinRvalue:8=
BootyItemsEntry
key (Rkey
value (Rvalue:8C
GameCollectItemsEntry
key (Rkey
value (Rvalue:8C
GameConsumeItemsEntry
key (Rkey
value (Rvalue:8A
GhostKingKillsEntry
key (Rkey
value (Rvalue:8"=
PBEnterCityReqCmd
uid (Ruid
cityid (Rcityid"=
PBEnterCityRspCmd
code (Rcode
error (	Rerror"<
PBExitCityReqCmd
uid (Ruid
cityid (Rcityid"<
PBExitCityRspCmd
code (Rcode
error (	Rerror"K
PBUpdateCityReqCmd
cityid (Rcityid

player_num (R	playerNum">
PBUpdateCityRspCmd
code (Rcode
error (	Rerror"x
PBAddItemsCityPlayerReqCmd
uid (Ruid
cityid (Rcityid0
simple_items (2.PBItemSimpleRsimpleItems"F
PBAddItemsCityPlayerRspCmd
code (Rcode
error (	Rerror"H
PBGetDsUserAttrReqCmd
dsid (Rdsid
	quest_uid (RquestUid"ì
PBGetDsUserAttrRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid
info (2.PBUserAttrRinfo"e
PBGetDsUserBagsReqCmd
dsid (Rdsid
	quest_uid (RquestUid
	bags_name (	RbagsName"˙
PBGetDsUserBagsRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUidA
	bag_datas (2$.PBGetDsUserBagsRspCmd.BagDatasEntryRbagDatasC
BagDatasEntry
key (	Rkey
value (2.PBBagRvalue:8"c
PBGetDsUserRolesReqCmd
dsid (Rdsid
	quest_uid (RquestUid
roleids (Rroleids"Ö
PBGetDsUserRolesRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUidE

role_datas (2&.PBGetDsUserRolesRspCmd.RoleDatasEntryR	roleDatasI
RoleDatasEntry
key (Rkey!
value (2.PBRoleDataRvalue:8"1
PBGetDsCreateDataReqCmd
roomid (Rroomid"v
PBGetDsCreateDataRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid
room_str (	RroomStr"I
PBGetDsUserImageReqCmd
dsid (Rdsid
	quest_uid (RquestUid"†
PBGetDsUserImageRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid+

image_data (2.PBUserImageR	imageData"I
PBDsNotifyPlayerEnterReqCmd
roomid (Rroomid
uids (Ruids"s
PBDsNotifyPlayerEnterRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid
uids (Ruids"õ
PBDsNotifyPlayerExitReqCmd
roomid (Rroomid
uid (Ruid
need_settle (R
needSettle2
player_settle (2.PBGameSettleRplayerSettle"p
PBDsNotifyPlayerExitRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid
uid (Ruid"˜
PBDsNotifyPlayEndReqCmd
roomid (Rroomid
need_settle (R
needSettleR
players_settle (2+.PBDsNotifyPlayEndReqCmd.PlayersSettleEntryRplayersSettleO
PlayersSettleEntry
key (Rkey#
value (2.PBGameSettleRvalue:8"[
PBDsNotifyPlayEndRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid".
PBNotifyDsPlayerOffSyncCmd
uid (Ruid"N
PBGetDsUserBattleGodsReqCmd
dsid (Rdsid
	quest_uid (RquestUid"¢
PBGetDsUserBattleGodsRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid(
	gods_info (2.PBUserGodsRgodsInfo"Ñ
PBDsNotifyRemainItemsReqCmd
roomid (Rroomid

belong_uid (R	belongUid.
remain_items (2.PBItemDataRremainItems"G
PBDsNotifyRemainItemsRspCmd
code (Rcode
error (	Rerror"K
PBGetDsUserAntiqueReqCmd
dsid (Rdsid
	quest_uid (RquestUid"¬
PBGetDsUserAntiqueRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUidK
antique_showcase_data (2.PBAntiqueShowcaseDataSRantiqueShowcaseData"5
PBDsGetAllYesAveragePriceReqCmd
dsid (Rdsid"æ
PBDsGetAllYesAveragePriceRspCmd
code (Rcode
error (	Rerror
dsid (Rdsida
yes_average_price (25.PBDsGetAllYesAveragePriceRspCmd.YesAveragePriceEntryRyesAveragePricen
skin_yes_average_price (29.PBDsGetAllYesAveragePriceRspCmd.SkinYesAveragePriceEntryRskinYesAveragePriceB
YesAveragePriceEntry
key (Rkey
value (Rvalue:8F
SkinYesAveragePriceEntry
key (Rkey
value (Rvalue:8"O
PBGetDsUserAccountBuffReqCmd
dsid (Rdsid
	quest_uid (RquestUid"ë
PBGetDsUserAccountBuffRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUidK

buff_datas (2,.PBGetDsUserAccountBuffRspCmd.BuffDatasEntryR	buffDatasI
BuffDatasEntry
key (Rkey!
value (2.PBBuffDataRvalue:8"K
PBGetDsUserAweItemReqCmd
dsid (Rdsid
	quest_uid (RquestUid"£
PBGetDsUserAweItemRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid,
	awe_items (2.PBUserAweItemsRaweItems"x
PBDsTestGameSettleReqCmd
roomid (Rroomid
uid (Ruid2
player_settle (2.PBGameSettleRplayerSettle"¡
PBDsTestGameSettleRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid
uid (Ruid2
player_settle (2.PBGameSettleRplayerSettle

settle_str (	R	settleStr"O
PBGetDsUserBattleGhostReqCmd
dsid (Rdsid
	quest_uid (RquestUid"—
PBGetDsUserBattleGhostRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid/
battle_ghost (2.PBGhostDataRbattleGhost%

relic_tags (2.PBTagR	relicTags"û
PBDsGhostArenaSettleReqCmd
dsid (Rdsid
uid (Ruid
	ticket_id (RticketId
winner (Rwinner%
duration_ticks (RdurationTicks"c
PBDsGhostArenaSettleRspCmd
code (Rcode
error (	Rerror
	ticket_id (RticketId"N
PBGetDsUserGuildSkillReqCmd
dsid (Rdsid
	quest_uid (RquestUid"Æ
PBGetDsUserGuildSkillRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
	quest_uid (RquestUid4

skill_data (2.PBUserGuildSkillDataR	skillData"c
PBGetDsGuildBossBuffReqCmd
dsid (Rdsid
roomid (Rroomid
guild_id (RguildId"¯
PBGetDsGuildBossBuffRspCmd
code (Rcode
error (	Rerror
dsid (Rdsid
guild_id (RguildId
week_id (RweekId"
elem_affix_id (RelemAffixId$
combo_affix_id (RcomboAffixId$
demon_tower_lv (RdemonTowerLv&
spirit_altar_lv	 (RspiritAltarLv$
break_bonus_bp
 (RbreakBonusBp*
revive_speedup_ms (RreviveSpeedupMsbproto3
Ó=
friend.proto
user.proto"ö
PBFriendData
uid (Ruid
notes (	Rnotes
intimacy (Rintimacy#
week_intimacy (RweekIntimacy#
relation_type (RrelationType%
relation_level (RrelationLevel0
relation_create_time (RrelationCreateTime,
unbind_expire_time (RunbindExpireTime0
unbind_requester_uid	 (RunbindRequesterUid!
gifted_today
 (RgiftedToday 
show_on_card (R
showOnCard" 
PBFriendRelationApplyData
uid (Ruid#
relation_type (RrelationType

apply_time (R	applyTime
	nick_name (	RnickName
	head_icon (RheadIcon

head_frame (R	headFrame"∑
PBRecentPlayerData
uid (Ruid
	nick_name (	RnickName
	head_icon (RheadIcon

head_frame (R	headFrame#
account_level (RaccountLevel

guild_name (	R	guildName
	game_mode (RgameMode
chapter (Rchapter

difficulty	 (R
difficulty
	play_time
 (RplayTime"ë
PBFriendRelationPublicItem
uid (Ruid
	nick_name (	RnickName
	head_icon (RheadIcon

head_frame (R	headFrame#
relation_type (RrelationType%
relation_level (RrelationLevel
intimacy (Rintimacy 
show_on_card (R
showOnCard"Œ
PBApplyFriendData
uid (Ruid
	head_icon (RheadIcon
	nick_name (	RnickName#
account_level (RaccountLevel

head_frame (R	headFrame
title (Rtitle
guild_id (RguildId

guild_name (	R	guildName(
guild_badge_char	 (	RguildBadgeChar/
guild_badge_frame_id
 (RguildBadgeFrameId"Ë
PBFriendGroupData
group_id (RgroupId

group_name (	R	groupNameI
group_friends (2$.PBFriendGroupData.GroupFriendsEntryRgroupFriendsN
GroupFriendsEntry
key (Rkey#
value (2.PBFriendDataRvalue:8"˝
PBUserFriendDatasI
friend_groups (2$.PBUserFriendDatas.FriendGroupsEntryRfriendGroupsI
apply_friends (2$.PBUserFriendDatas.ApplyFriendsEntryRapplyFriends@

black_list (2!.PBUserFriendDatas.BlackListEntryR	blackListR
relation_applies (2'.PBUserFriendDatas.RelationAppliesEntryRrelationApplies:
recent_players (2.PBRecentPlayerDataRrecentPlayers)
relation_privacy (RrelationPrivacyS
FriendGroupsEntry
key (Rkey(
value (2.PBFriendGroupDataRvalue:8S
ApplyFriendsEntry
key (Rkey(
value (2.PBApplyFriendDataRvalue:8K
BlackListEntry
key (Rkey#
value (2.PBFriendDataRvalue:8^
RelationAppliesEntry
key (Rkey0
value (2.PBFriendRelationApplyDataRvalue:8")
PBGetFriendInfoReqCmd
uid (Ruid"º
PBGetFriendInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid5
friend_datas (2.PBUserFriendDatasRfriendDatas]
friends_simple_attr (2-.PBGetFriendInfoRspCmd.FriendsSimpleAttrEntryRfriendsSimpleAttrQ
FriendsSimpleAttrEntry
key (Rkey!
value (2.PBUserAttrRvalue:8"Ù
PBFriendSyncCmd5
friend_datas (2.PBUserFriendDatasRfriendDatasW
friends_simple_attr (2'.PBFriendSyncCmd.FriendsSimpleAttrEntryRfriendsSimpleAttrQ
FriendsSimpleAttrEntry
key (Rkey!
value (2.PBUserAttrRvalue:8"S
PBFriendOnlineSyncCmd

change_uid (R	changeUid
	is_online (RisOnline"F
PBApplyFriendReqCmd
uid (Ruid

target_uid (R	targetUid"p
PBApplyFriendRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid"e
PBFriendDealApplyReqCmd
uid (Ruid
	quest_uid (RquestUid
	deal_type (RdealType"r
PBFriendDealApplyRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	quest_uid (RquestUid";
PBFriendOtherRefuseSyncCmd

refuse_uid (R	refuseUid">
PBFriendDelReqCmd
uid (Ruid
del_uid (RdelUid"h
PBFriendDelRspCmd
code (Rcode
error (	Rerror
uid (Ruid
del_uid (RdelUid"G
PBFriendAddBlackReqCmd
uid (Ruid
	black_uid (RblackUid"q
PBFriendAddBlackRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	black_uid (RblackUid"G
PBFriendDelBlackReqCmd
uid (Ruid
	black_uid (RblackUid"q
PBFriendDelBlackRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	black_uid (RblackUid"_
PBFriendSetNotesReqCmd
uid (Ruid

target_uid (R	targetUid
notes (	Rnotes"s
PBFriendSetNotesRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid"L
PBFriendCreateGroupReqCmd
uid (Ruid

group_name (	R	groupName"ë
PBFriendCreateGroupRspCmd
code (Rcode
error (	Rerror
uid (Ruid
group_id (RgroupId

group_name (	R	groupName"J
PBFriendDailyGiftReqCmd
uid (Ruid

target_uid (R	targetUid"∫
PBFriendDailyGiftRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid!
add_intimacy (RaddIntimacy!
new_intimacy (RnewIntimacy"x
PBFriendSendGiftReqCmd
uid (Ruid

target_uid (R	targetUid
item_id (RitemId
count (Rcount"Ë
PBFriendSendGiftRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid
item_id (RitemId
count (Rcount!
add_intimacy (RaddIntimacy!
new_intimacy (RnewIntimacy"s
PBFriendApplyRelationReqCmd
uid (Ruid

target_uid (R	targetUid#
relation_type (RrelationType"ù
PBFriendApplyRelationRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid#
relation_type (RrelationType"m
PBFriendDealRelationApplyReqCmd
uid (Ruid
	quest_uid (RquestUid
	deal_type (RdealType"º
PBFriendDealRelationApplyRspCmd
code (Rcode
error (	Rerror
uid (Ruid
	quest_uid (RquestUid
	deal_type (RdealType#
relation_type (RrelationType"h
PBFriendUnbindRelationReqCmd
uid (Ruid

target_uid (R	targetUid
op_type (RopType"¿
PBFriendUnbindRelationRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid
op_type (RopType,
unbind_expire_time (RunbindExpireTime"∏
PBFriendSetRelationShowReqCmd
uid (Ruid
set_type (RsetType)
relation_privacy (RrelationPrivacy

target_uid (R	targetUid 
show_on_card (R
showOnCard"«
PBFriendSetRelationShowRspCmd
code (Rcode
error (	Rerror
uid (Ruid)
relation_privacy (RrelationPrivacy

target_uid (R	targetUid 
show_on_card (R
showOnCard"S
 PBFriendGetRelationProfileReqCmd
uid (Ruid

target_uid (R	targetUid"—
 PBFriendGetRelationProfileRspCmd
code (Rcode
error (	Rerror

target_uid (R	targetUid)
relation_privacy (RrelationPrivacy9
	relations (2.PBFriendRelationPublicItemR	relations"Ë
PBFriendIntimacyChangeSyncCmd

target_uid (R	targetUid!
add_intimacy (RaddIntimacy!
new_intimacy (RnewIntimacy#
relation_type (RrelationType%
relation_level (RrelationLevel
reason (Rreason"H
PBFriendDeleteGroupReqCmd
uid (Ruid
group_id (RgroupId"r
PBFriendDeleteGroupRspCmd
code (Rcode
error (	Rerror
uid (Ruid
group_id (RgroupId"â
PBFriendMoveReqCmd
uid (Ruid

target_uid (R	targetUid 
old_group_id (R
oldGroupId 
new_group_id (R
newGroupId"≥
PBFriendMoveRspCmd
code (Rcode
error (	Rerror
uid (Ruid

target_uid (R	targetUid 
old_group_id (R
oldGroupId 
new_group_id (R
newGroupId"h
PBFriendSetGroupNameReqCmd
uid (Ruid
group_id (RgroupId

group_name (	R	groupName"í
PBFriendSetGroupNameRspCmd
code (Rcode
error (	Rerror
uid (Ruid
group_id (RgroupId

group_name (	R	groupNamebproto3
◊;
ghost_arena.proto"Õ
PBArenaPieceInst
inst_id (RinstId
piece_id (RpieceId
star (Rstar
row (Rrow
col (Rcol
rot (Rrot
stacks (Rstacks#
absorbed_json (	RabsorbedJson"®
PBArenaPetSlot!
ghost_uniqid (RghostUniqid
	config_id (RconfigId
row (Rrow
col (Rcol
slot_idx (RslotIdx
is_core (RisCore"õ
PBArenaShopItem
slot_idx (RslotIdx
piece_id (RpieceId
cost (Rcost
locked (Rlocked&
is_black_market (RisBlackMarket"À
PBArenaRunState
run_id (RrunId
round (Rround
wins (Rwins
lives (Rlives
gold (Rgold
unlock_mask (R
unlockMask%
pending_expand (RpendingExpand&
weekly_affix_id (RweeklyAffixId#
pets	 (2.PBArenaPetSlotRpets)
pieces
 (2.PBArenaPieceInstRpieces$
shop (2.PBArenaShopItemRshop
	talent_id (RtalentId 
mid_event_id (R
midEventId$
mid_event_done (RmidEventDone'
pending_choices (RpendingChoices
	core_slot (RcoreSlot
talisman_id (R
talismanId
active_wish (R
activeWish
streak (Rstreak!
free_refresh (RfreeRefresh

in_endless (R	inEndless#
treasure_done (RtreasureDone*
free_rerolls_left (RfreeRerollsLeft*
pending_r5_choice (RpendingR5Choice#
endless_stage (RendlessStage"Ö
PBArenaReplayFrame
tick (Rtick
ev_type (RevType
src_idx (RsrcIdx
dst_idx (RdstIdx
val (Rval"µ
PBArenaReplayRecord
	replay_id (RreplayId
ts (Rts
round (Rround
winner (Rwinner%
duration_ticks (RdurationTicks
opp_name (	RoppName(
my_pets (2.PBArenaPetSlotRmyPets*
opp_pets (2.PBArenaPetSlotRoppPets+
frames	 (2.PBArenaReplayFrameRframes"*
PBGhostArenaInfoReqCmd
uid (Ruid"ı
PBGhostArenaInfoRspCmd
code (Rcode
error (	Rerror
enabled (Renabled
score (Rscore*
daily_reward_used (RdailyRewardUsed&
weekly_affix_id (RweeklyAffixId-
	run_state (2.PBArenaRunStateRrunState"â
PBGhostArenaStartRunReqCmd
uid (Ruid
pet_uniqids (R
petUniqids
	pet_slots (RpetSlots
	core_slot (RcoreSlot"u
PBGhostArenaStartRunRspCmd
code (Rcode
error (	Rerror-
	run_state (2.PBArenaRunStateRrunState"¡
PBGhostArenaShopOpReqCmd
uid (Ruid
op (Rop
arg1 (Rarg1
arg2 (Rarg2
arg3 (Rarg3
arg4 (Rarg4
inst_id (RinstId
	inst_id_b (RinstIdB"£
PBGhostArenaShopOpRspCmd
code (Rcode
error (	Rerror-
	run_state (2.PBArenaRunStateRrunState.
settled_score_delta (RsettledScoreDelta"´
PBArenaUnitMod
slot_idx (RslotIdx
	config_id (RconfigId
row (Rrow
col (Rcol
quality (Rquality

is_variant (R	isVariant
max_hp (RmaxHp
atk (Ratk
armor	 (Rarmor

atk_spd_pm
 (RatkSpdPm
init_shield (R
initShield

reflect_pm (R	reflectPm!
lifesteal_pm (RlifestealPm

heal_in_pm (RhealInPm
dmg_down_pm (R	dmgDownPm
	cc_red_pm (RccRedPm
	cd_red_pm (RcdRedPm

revive_cnt (R	reviveCnt 
revive_hp_pm (R
reviveHpPm
thunder_pct (R
thunderPct*
thunder_period_ms (RthunderPeriodMs#
poison_stacks (RpoisonStacks"
poison_dps_pm (RpoisonDpsPm
heal_pct (RhealPct$
heal_period_ms (RhealPeriodMs
bind_ms (RbindMs

silence_ms (R	silenceMs'
on_skill_heal_pm (RonSkillHealPm+
on_skill_shield_pm (RonSkillShieldPm-
on_skill_thunder_pm (RonSkillThunderPm
def_flat (RdefFlat%
armor_piercing  (RarmorPiercing!
armor_ignore! (RarmorIgnore
	crit_prob" (RcritProb
crit_dmg# (RcritDmg
crit_res$ (RcritRes 
crit_dmg_res% (R
critDmgRes
wx_atk& (RwxAtk
wx_def' (RwxDef
	final_pct( (RfinalPct
	taken_pct) (RtakenPct&
taken_enemy_pct* (RtakenEnemyPct
exec_pct+ (RexecPct
hp_regen_pm, (R	hpRegenPm&
damage_share_pm- (RdamageSharePm
is_core. (RisCore
race_id/ (RraceId%
personality_id0 (RpersonalityId)
start_hp_loss_pct1 (RstartHpLossPct(
has_revive6_ramp2 (RhasRevive6Ramp"ñ
PBArenaBattleTicket
	ticket_id (RticketId
uid (Ruid
run_id (RrunId
round (Rround(
max_duration_sec (RmaxDurationSec(
frenzy_start_sec (RfrenzyStartSec+
frenzy_dmg_per_sec (RfrenzyDmgPerSec
opp_name (	RoppName*
my_units	 (2.PBArenaUnitModRmyUnits,
	opp_units
 (2.PBArenaUnitModRoppUnits
sign_ts (RsignTs&
is_public_stage (RisPublicStage 
bet_prep_sec (R
betPrepSec
talisman_id (R
talismanId0
extra_talisman_casts (RextraTalismanCasts
qi_speed_pm (R	qiSpeedPm)
fabao_dmg_mult_pm (RfabaoDmgMultPm%
artifacts_json (	RartifactsJson,
opp_artifacts_json (	RoppArtifactsJson0
opp_fabao_dmg_mult_pm (RoppFabaoDmgMultPm&
opp_talisman_id (RoppTalismanId7
opp_extra_talisman_casts (RoppExtraTalismanCasts%
opp_qi_speed_pm (RoppQiSpeedPm

sign_token (	R	signToken"1
PBGhostArenaBattleRoundReqCmd
uid (Ruid"›
PBGhostArenaBattleRoundRspCmd
code (Rcode
error (	Rerror!
run_finished (RrunFinished
score_delta (R
scoreDeltaE
rewards (2+.PBGhostArenaBattleRoundRspCmd.RewardsEntryRrewards,
replay (2.PBArenaReplayRecordRreplay-
	run_state (2.PBArenaRunStateRrunState9
battle_ticket (2.PBArenaBattleTicketRbattleTicket
queued	 (Rqueued
	queue_pos
 (RqueuePos:
RewardsEntry
key (Rkey
value (Rvalue:8"œ
PBGhostArenaSettleSyncCmd
code (Rcode!
run_finished (RrunFinished
score_delta (R
scoreDeltaA
rewards (2'.PBGhostArenaSettleSyncCmd.RewardsEntryRrewards,
replay (2.PBArenaReplayRecordRreplay-
	run_state (2.PBArenaRunStateRrunState:
RewardsEntry
key (Rkey
value (Rvalue:8"I
PBGhostArenaReplayReqCmd
uid (Ruid
	replay_id (RreplayId"n
PBGhostArenaReplayRspCmd
code (Rcode
error (	Rerror(
list (2.PBArenaReplayRecordRlist"∆
PBArenaPublicStageInfo
	ticket_id (RticketId
host_uid (RhostUid
	host_name (	RhostName
opp_name (	RoppName
round (Rround
phase (Rphase 
bet_close_ts (R
betCloseTs

pool_side1 (R	poolSide1

pool_side2	 (R	poolSide2 
bettor_cnt_1
 (R
bettorCnt1 
bettor_cnt_2 (R
bettorCnt2
my_bet_side (R	myBetSide"
my_bet_amount (RmyBetAmount*
my_units (2.PBArenaUnitModRmyUnits,
	opp_units (2.PBArenaUnitModRoppUnits$
daily_bet_used (RdailyBetUsed(
daily_net_profit (RdailyNetProfit"1
PBGhostArenaPublicStageReqCmd
uid (Ruid"¢
PBGhostArenaPublicStageRspCmd
code (Rcode
error (	Rerror
bet_enabled (R
betEnabled6

stage_info (2.PBArenaPublicStageInfoR	stageInfo"s
PBGhostArenaPlaceBetReqCmd
uid (Ruid
	ticket_id (RticketId
side (Rside
tier (Rtier"ñ
PBGhostArenaPlaceBetRspCmd
code (Rcode
error (	Rerror
amount (Ramount6

stage_info (2.PBArenaPublicStageInfoR	stageInfo"Î
PBGhostArenaBetSettleSyncCmd
	ticket_id (RticketId
winner (Rwinner
bet_side (RbetSide

bet_amount (R	betAmount
payout (Rpayout(
host_cheer_bonus (RhostCheerBonus
refunded (Rrefundedbproto3
Ù
guild_war.proto"Ò
PBGuildWarFactionState
camp_num (RcampNum
guild_id (RguildId

guild_name (	R	guildName

badge_char (	R	badgeChar#
control_score (RcontrolScore!
respawn_pool (RrespawnPool
	alive_cnt (RaliveCnt"
PBGuildWarSignupReqCmd"Å
PBGuildWarSignupRspCmd
code (Rcode
error (	Rerror
scale_id (RscaleId"
window_end_ts (RwindowEndTs"7
PBGuildWarJoinBattleReqCmd
match_id (RmatchId"ì
PBGuildWarJoinBattleRspCmd
code (Rcode
error (	Rerror
ds_ip (	RdsIp
ds_port (RdsPort

join_token (	R	joinToken"•
PBGuildWarMatchStateSyncCmd
state (Rstate
match_id (RmatchId
scale_id (RscaleId
camp_num (RcampNum
reward_used (R
rewardUsed"ú
PBGuildWarHudSyncCmd
phase (Rphase

remain_sec (R	remainSec
ring_radius (R
ringRadius*
overlord_guild_id (RoverlordGuildId
my_chips (RmyChips3
factions (2.PBGuildWarFactionStateRfactions2
collective_order_pool (RcollectiveOrderPool"t
PBGuildWarBuyDeployReqCmd
	deploy_id (RdeployId
x (Rx
y (Ry
z (Rz
yaw (Ryaw"h
PBGuildWarBuyDeployRspCmd
code (Rcode
error (	Rerror!
remain_chips (RremainChips"d
PBGuildWarCommandPingReqCmd
	ping_type (RpingType
x (Rx
y (Ry
z (Rz"G
PBGuildWarCommandPingRspCmd
code (Rcode
error (	Rerror"{
PBGuildWarMvpInfo
mvp_type (RmvpType
uid (Ruid
nickname (	Rnickname

stat_value (R	statValue"˛
PBGuildWarSettleSyncCmd
match_id (RmatchId
rank (Rrank
	add_merit (RaddMerit
add_contrib (R
addContrib$
add_guild_fund (RaddGuildFund(
delta_season_pts (RdeltaSeasonPts&
mvps (2.PBGuildWarMvpInfoRmvps"∆
PBDsGuildWarPlayerResult
uid (Ruid
guild_id (RguildId
camp_num (RcampNum!
earned_chips (RearnedChips
kills (Rkills
assists (Rassists
captures (Rcaptures

kicked_afk (R	kickedAfk
	dmg_dealt	 (RdmgDealt
	dmg_taken
 (RdmgTaken
nickname (	Rnickname"î
PBDsGuildWarSettleReqCmd
match_id (RmatchId
scale_id (RscaleId
start_ts (RstartTs
end_ts (RendTs3
factions (2.PBGuildWarFactionStateRfactions3
players (2.PBDsGuildWarPlayerResultRplayers&
mvps (2.PBGuildWarMvpInfoRmvps"D
PBDsGuildWarSettleRspCmd
code (Rcode
error (	Rerrorbproto3
ﬂ

mail.proto
item.proto"≥
PBMailSimpleData
mail_id (RmailId$
mail_config_id (RmailConfigId
	mail_type (RmailType
beg_ts (RbegTs
end_ts (RendTs"
mail_title_id (RmailTitleId

mail_title (	R	mailTitle
is_read (RisRead"
is_have_items	 (RisHaveItems
is_get
 (RisGet"ï

PBMailData2
simple_data (2.PBMailSimpleDataR
simpleData 
mail_icon_id (R
mailIconId&
mail_content_id (RmailContentId!
mail_content (	RmailContent
sign (	Rsign?
items_simple (2.PBMailData.ItemsSimpleEntryRitemsSimple*

item_datas (2.PBItemDataR	itemDatas,
coins (2.PBMailData.CoinsEntryRcoins%
content_params	 (	RcontentParamsM
ItemsSimpleEntry
key (Rkey#
value (2.PBItemSimpleRvalue:8A

CoinsEntry
key (Rkey
value (2.PBCoinRvalue:8"≠
PBUserMailBox-
last_system_mail_id (RlastSystemMailId/
last_trigger_mail_id (RlastTriggerMailId3
last_immediate_mail_id (RlastImmediateMailId<

mails_info (2.PBUserMailBox.MailsInfoEntryR	mailsInfoI
MailsInfoEntry
key (Rkey!
value (2.PBMailDataRvalue:8"{
PBMailSyncCmd 
add_mail_ids (R
addMailIds 
del_mail_ids (R
delMailIds&
update_mail_ids (RupdateMailIds"&
PBGetAllMailReqCmd
uid (Ruid"ç
PBGetAllMailRspCmd
code (Rcode
error (	Rerror
uid (Ruid;
mail_simple_list (2.PBMailSimpleDataRmailSimpleList"D
PBGetMailDetailReqCmd
uid (Ruid
mail_ids (RmailIds"ò
PBGetMailDetailRspCmd
code (Rcode
error (	Rerror
uid (Ruid
mail_ids (RmailIds(
	mail_list (2.PBMailDataRmailList"=
PBReadMailReqCmd
uid (Ruid
mail_id (RmailId"ë
PBReadMailRspCmd
code (Rcode
error (	Rerror
uid (Ruid
mail_id (RmailId(
	mail_data (2.PBMailDataRmailData"@
PBGetRewardReqCmd
uid (Ruid
mail_ids (RmailIds"j
PBGetRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid
mail_ids (RmailIds">
PBDelMailReqCmd
uid (Ruid
mail_ids (RmailIds"h
PBDelMailRspCmd
code (Rcode
error (	Rerror
uid (Ruid
mail_ids (RmailIdsbproto3
˛
Match.proto"ø
PBUserSelectionOpt
op_type (RopType
uid (Ruid
	target_id (RtargetId

target_pos (R	targetPos!
confirm_role (RconfirmRole
ban_roleids (R
banRoleids"‚
PBUserSelection
uid (Ruid
	camp_type (RcampType$
disable_map_id (RdisableMapId(
disable_role_ids (RdisableRoleIds(
selection_map_id (RselectionMapId&
confirm_role_ok (RconfirmRoleOk"î
PBUserSelectionS
	cur_state (RcurState,
human_select_index (RhumanSelectIndex*
human_disable_map (RhumanDisableMap.
human_disable_roles (RhumanDisableRoles*
ghost_disable_map (RghostDisableMap.
ghost_disable_roles (RghostDisableRoles
rand_map_id (R	randMapId&
ghost (2.PBUserSelectionRghost5
humans	 (2.PBUserSelectionS.HumansEntryRhumans1
system_ban_config_ids
 (RsystemBanConfigIdsK
HumansEntry
key (Rkey&
value (2.PBUserSelectionRvalue:8"~
PBMatchCreateRoomReqCmd
uid (Ruid

match_type (R	matchType
	camp_type (RcampType
map_id (RmapId"v
PBMatchReqCmd
uid (Ruid

match_type (R	matchType
	camp_type (RcampType
need_ai (RneedAi"#
PBMatchRspCmd
code (Rcode".
PBNotifyMatchAckCmd
room_id (RroomId"X
PBMatchAckReqCmd
uid (Ruid
room_id (RroomId
is_agree (RisAgree"m
PBMatchSelectionOptReqCmd
uid (Ruid
room_id (RroomId%
opt (2.PBUserSelectionOptRopt"/
PBMatchSelectionOptRspCmd
code (Rcode"b
PBMatchNotifyEnterDSCmd
ds_ip (	RdsIp
ds_port (RdsPort
room_key (	RroomKey"G
PBMatchNotifyGameOverCmd
room_id (RroomId
code (Rcode"@
PBMatchCancelReqCmd
uid (Ruid
room_id (RroomId")
PBMatchCancelRspCmd
code (Rcode"C
PBMatchNotifyFailCmd
room_id (RroomId
code (Rcode"¥
PBMatchNotifyPlayerNumCmd
room_id (RroomId
	human_num (RhumanNum
	ghost_num (RghostNum 
red_team_num (R
redTeamNum"
blue_team_num (RblueTeamNum*ç
PBSelectionOpType
PBSelectionOp_None 
PBSelectionOp_Disable_Map
PBSelectionOp_Disable_Role
PBSelectionOp_Selection_Map 
PBSelectionOp_Selection_Role
PBSelectionOp_Setup_Item
PBSelectionOp_Setup_Skin"
PBSelectionOp_Setup_LRSVieItem*ª
PBSelectionStateType
PBSelectionState_None 
PBSelectionState_Disable
PBSelectionState_Selection
PBSelectionState_Setup
PBSelectionState_Succ
PBSelectionState_Close'
#PBSelectionState_LRS_SelectionGhost#
PBSelectionState_LRS_SetupGhost)
%PBSelectionState_SH_Ghost_Select_Skinbproto3
Á/
mission.proto"¬
PBConditionData
cond_id (RcondId!
target_value (RtargetValue
	now_value (RnowValue
is_complete (R
isComplete
params (Rparams

arr_params (R	arrParams"’
PBMissionData

mission_id (R	missionId!
mission_type (RmissionType#
mission_state (RmissionState
beg_ts (RbegTs
end_ts (RendTs/

cond_datas (2.PBConditionDataR	condDatas"™
PBLinearMissionInfo"
last_check_ts (RlastCheckTsU
now_mission_datas (2).PBLinearMissionInfo.NowMissionDatasEntryRnowMissionDatasH
complete_ids (2%.PBLinearMissionInfo.CompleteIdsEntryRcompleteIdsb
wait_beg_mission_datas (2-.PBLinearMissionInfo.WaitBegMissionDatasEntryRwaitBegMissionDatasR
NowMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8>
CompleteIdsEntry
key (Rkey
value (Rvalue:8V
WaitBegMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8"“
PBPeriodMissionInfo$
last_update_ts (RlastUpdateTs_
now_day_mission_datas (2,.PBPeriodMissionInfo.NowDayMissionDatasEntryRnowDayMissionDatasR
complete_day_ids (2(.PBPeriodMissionInfo.CompleteDayIdsEntryRcompleteDayIdsb
now_week_mission_datas (2-.PBPeriodMissionInfo.NowWeekMissionDatasEntryRnowWeekMissionDatasU
complete_week_ids (2).PBPeriodMissionInfo.CompleteWeekIdsEntryRcompleteWeekIdse
now_month_mission_datas (2..PBPeriodMissionInfo.NowMonthMissionDatasEntryRnowMonthMissionDatasX
complete_month_ids (2*.PBPeriodMissionInfo.CompleteMonthIdsEntryRcompleteMonthIds,
day_total_vitality (RdayTotalVitalityS
day_got_award_ids	 (2(.PBPeriodMissionInfo.DayGotAwardIdsEntryRdayGotAwardIds.
week_total_vitality
 (RweekTotalVitalityV
week_got_award_ids (2).PBPeriodMissionInfo.WeekGotAwardIdsEntryRweekGotAwardIdsU
NowDayMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8A
CompleteDayIdsEntry
key (Rkey
value (Rvalue:8V
NowWeekMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8B
CompleteWeekIdsEntry
key (Rkey
value (Rvalue:8W
NowMonthMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8C
CompleteMonthIdsEntry
key (Rkey
value (Rvalue:8A
DayGotAwardIdsEntry
key (Rkey
value (Rvalue:8B
WeekGotAwardIdsEntry
key (Rkey
value (Rvalue:8"å
PBAchivementMissionInfoY
now_mission_datas (2-.PBAchivementMissionInfo.NowMissionDatasEntryRnowMissionDatasL
complete_ids (2).PBAchivementMissionInfo.CompleteIdsEntryRcompleteIds%
total_vitality (RtotalVitalityM
got_award_ids (2).PBAchivementMissionInfo.GotAwardIdsEntryRgotAwardIdsR
NowMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8>
CompleteIdsEntry
key (Rkey
value (Rvalue:8>
GotAwardIdsEntry
key (Rkey
value (Rvalue:8"∂
PBActivityMissionInfo$
last_update_ts (RlastUpdateTsW
now_mission_datas (2+.PBActivityMissionInfo.NowMissionDatasEntryRnowMissionDatasJ
complete_ids (2'.PBActivityMissionInfo.CompleteIdsEntryRcompleteIdsP
total_vitality (2).PBActivityMissionInfo.TotalVitalityEntryRtotalVitalityK
got_award_ids (2'.PBActivityMissionInfo.GotAwardIdsEntryRgotAwardIds*
target_login_days (RtargetLoginDays/
target_last_login_ts (RtargetLastLoginTs]
mailed_expire_types (2-.PBActivityMissionInfo.MailedExpireTypesEntryRmailedExpireTypes
	season_id	 (RseasonIdR
NowMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8>
CompleteIdsEntry
key (Rkey
value (Rvalue:8@
TotalVitalityEntry
key (Rkey
value (Rvalue:8>
GotAwardIdsEntry
key (Rkey
value (Rvalue:8D
MailedExpireTypesEntry
key (Rkey
value (Rvalue:8"É
PBPlayerMissionInfo5
linear_info (2.PBLinearMissionInfoR
linearInfo5
period_info (2.PBPeriodMissionInfoR
periodInfoA
achivement_info (2.PBAchivementMissionInfoRachivementInfo;
activity_info (2.PBActivityMissionInfoRactivityInfo"¥
PBUpdateMissionSyncCmda
update_mission_datas (2/.PBUpdateMissionSyncCmd.UpdateMissionDatasEntryRupdateMissionDatas^
update_complete_ids (2..PBUpdateMissionSyncCmd.UpdateCompleteIdsEntryRupdateCompleteIdsB
update_period_info (2.PBPeriodMissionInfoRupdatePeriodInfoH
update_activity_info (2.PBActivityMissionInfoRupdateActivityInfod
update_total_vitality (20.PBUpdateMissionSyncCmd.UpdateTotalVitalityEntryRupdateTotalVitalityU
UpdateMissionDatasEntry
key (Rkey$
value (2.PBMissionDataRvalue:8D
UpdateCompleteIdsEntry
key (Rkey
value (Rvalue:8F
UpdateTotalVitalityEntry
key (Rkey
value (Rvalue:8"0
PBGetPlayerMissionInfoReqCmd
uid (Ruid"†
PBGetPlayerMissionInfoRspCmd
code (Rcode
error (	Rerror
uid (RuidD
player_mission_info (2.PBPlayerMissionInfoRplayerMissionInfo"¥
PBGetMissionRewardReqCmd
uid (Ruid

linear_ids (R	linearIds

period_ids (R	periodIds%
achivement_ids (RachivementIds!
activity_ids (RactivityIds"ﬁ
PBGetMissionRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid

linear_ids (R	linearIds

period_ids (R	periodIds%
achivement_ids (RachivementIds!
activity_ids (RactivityIds"Q
PBRrefreshMissionReqCmd
uid (Ruid$
old_mission_id (RoldMissionId"∑
PBRrefreshMissionRspCmd
code (Rcode
error (	Rerror
uid (Ruid8
new_mission_data (2.PBMissionDataRnewMissionData&
new_complete_id (RnewCompleteId"n
PBGetVitalityAwardReqCmd
uid (Ruid#
vitality_type (RvitalityType
	award_ids (RawardIds"ø
PBGetVitalityAwardRspCmd
code (Rcode
error (	Rerror
uid (Ruid#
vitality_type (RvitalityType
	award_ids (RawardIds%
total_vitality (RtotalVitalitybproto3
Í
pvpve_match.proto
item.proto"ú
PBPvpveStartMatchReqCmd
uid (Ruid
chapter (Rchapter

difficulty (R
difficulty

allow_fill (R	allowFill
roomid (Rroomid"∑
PBPvpveStartMatchRspCmd
code (Rcode
error (	Rerror
	ticket_id (	RticketId
pool_id (	RpoolId$
is_newbie_pool (RisNewbiePool
roomid (Rroomid"D
PBPvpveCancelMatchReqCmd
uid (Ruid
roomid (Rroomid"D
PBPvpveCancelMatchRspCmd
code (Rcode
error (	Rerror"ˆ
PBPvpveMatchStateSyncCmd
state (Rstate
pool_id (	RpoolId
wait_sec (RwaitSec#
countdown_sec (RcountdownSec
match_id (RmatchId
squad_id (RsquadId
reason (	Rreason

queue_hint (	R	queueHint"-
PBPvpveGetMatchInfoReqCmd
uid (Ruid"”
PBPvpveGetMatchInfoRspCmd
code (Rcode
error (	Rerror
is_open (RisOpen 
next_open_ts (R
nextOpenTs"
stop_match_ts (RstopMatchTs
	cur_state (RcurState
pool_id (	RpoolId
match_id (RmatchId*
pvpve_grade_score	 (RpvpveGradeScore0
pvpve_matches_played
 (RpvpveMatchesPlayed"â
PBPvpveSafeBoxTierInfo
tier_id (RtierId

max_weight (R	maxWeight
unlocked (Runlocked
	expire_ts (RexpireTs",
PBPvpveSafeBoxInfoReqCmd
uid (Ruid"≠
PBPvpveSafeBoxInfoRspCmd
code (Rcode
error (	Rerror
active_tier (R
activeTier

max_weight (R	maxWeight
used_weight (R
usedWeight4
is_overweight_readonly (RisOverweightReadonly-
tiers (2.PBPvpveSafeBoxTierInfoRtiers!
items (2.PBItemDataRitems"¨
PBPvpveSafeBoxOpReqCmd
uid (Ruid
op_type (RopType
src_bag (	RsrcBag
src_pos (RsrcPos
count (Rcount
target_tier (R
targetTier"ƒ
PBPvpveSafeBoxOpRspCmd
code (Rcode
error (	Rerror
op_type (RopType
active_tier (R
activeTier

max_weight (R	maxWeight
used_weight (R
usedWeight4
is_overweight_readonly (RisOverweightReadonly-
tiers (2.PBPvpveSafeBoxTierInfoRtiers!
items	 (2.PBItemDataRitemsbproto3
©

rank.proto"ñ
RankItemData
id (Rid
name (	Rname
avatar (Ravatar!
avatar_frame (RavatarFrame
guild_id (RguildId

guild_name (	R	guildName
value (Rvalue;

extra_data (2.RankItemData.ExtraDataEntryR	extraData
rank	 (Rrank
update_time
 (R
updateTime!
character_id (RcharacterId'
character_skins (RcharacterSkins
ghost_id (RghostId

ghost_skin (R	ghostSkin!
guild_leader (	RguildLeader

gl_char_id (RglCharId"
gl_char_skins (RglCharSkins
gl_ghost_id (R	glGhostId"
gl_ghost_skin (RglGhostSkin

guild_id64 (R	guildId64(
guild_badge_char (	RguildBadgeChar/
guild_badge_frame_id (RguildBadgeFrameId<
ExtraDataEntry
key (	Rkey
value (	Rvalue:8"s
SubRankInfo
rank_id (RrankId
create_time (R
createTime*
last_refresh_time (RlastRefreshTime"Œ
RankTypeInfo
	rank_type (RrankType
name (	Rname
is_flow (RisFlow)
	sub_ranks (2.SubRankInfoRsubRanks
category (Rcategory
sub_id (RsubId
window (Rwindow"+
PBRankGetAllTypesReqCmd
uid (Ruid"z
PBRankGetAllTypesRspCmd
code (Rcode
error (	Rerror
uid (Ruid#
types (2.RankTypeInfoRtypes"‘
RankData
rank_id (RrankId
	rank_type (RrankType
is_flow (RisFlow,

rank_items (2.RankItemDataR	rankItems
create_time (R
createTime*
last_refresh_time (RlastRefreshTime"ó
PBRankGetInfoReqCmd
uid (Ruid
	rank_type (RrankType
rank_id (RrankId

start_rank (R	startRank
end_rank (RendRank"y
PBRankGetInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid&
	rank_data (2	.RankDataRrankData"E
PBRankGetRewardReqCmd
uid (Ruid
category (Rcategory"O

RankReward
item_id (RitemId
count (Rcount
type (	Rtype"À
PBRankGetRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid
success (Rsuccess#
reward (2.RankRewardRreward
category (Rcategory
	best_rank (RbestRank"⁄
BoardHistoryItem
	rank_type (RrankType
sub_id (RsubId
window (Rwindow
sub_rank_id (R	subRankId
rank (Rrank
value (Rvalue
period (Rperiod
claimed (Rclaimed"K
PBRankGetBoardHistoryReqCmd
uid (Ruid
category (Rcategory"û
PBRankGetBoardHistoryRspCmd
code (Rcode
error (	Rerror
uid (Ruid
category (Rcategory'
items (2.BoardHistoryItemRitems"¯
PBTestRankBoardSettleReqCmd
uid (Ruid
kind (Rkind
sub_id (RsubId

clear_time (R	clearTime
value (Rvalue
times (Rtimes

chapter_id (R	chapterId
tags (Rtags

difficulty	 (R
difficulty"s
PBTestRankBoardSettleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
applied (Rappliedbproto3
∑:

room.proto
user.protoghost.proto"»
PBRoomSearchInfo
roomid (Rroomid
chapter (Rchapter

difficulty (R
difficulty
	playercnt (R	playercnt
	master_id (RmasterId
master_name (	R
masterName
is_open (RisOpen
	needcheck (R	needcheck
needpwd	 (Rneedpwd
describe
 (	Rdescribe
guild_id (RguildId"∆
PBRoomMemberInfo
seat_idx (RseatIdx
is_ready (RisReady&
mem_info (2.PBUserAttrRmemInfo
cityid (Rcityid(
is_early_retreat (RisEarlyRetreatR
story_line_record (2&.PBRoomMemberInfo.StoryLineRecordEntryRstoryLineRecordR
ghost_gate_record (2&.PBRoomMemberInfo.GhostGateRecordEntryRghostGateRecordU
boss_battle_record (2'.PBRoomMemberInfo.BossBattleRecordEntryRbossBattleRecordX
tower_battle_record	 (2(.PBRoomMemberInfo.TowerBattleRecordEntryRtowerBattleRecordR
mode_monster_tags
 (2&.PBRoomMemberInfo.ModeMonsterTagsEntryRmodeMonsterTagsB
StoryLineRecordEntry
key (Rkey
value (Rvalue:8B
GhostGateRecordEntry
key (Rkey
value (Rvalue:8C
BossBattleRecordEntry
key (Rkey
value (Rvalue:8D
TowerBattleRecordEntry
key (Rkey
value (Rvalue:8R
ModeMonsterTagsEntry
key (Rkey$
value (2.PBMonsterTagsRvalue:8"◊

PBRoomInfo
roomid (Rroomid
is_open (RisOpen
	needcheck (R	needcheck
needpwd (Rneedpwd
pwd (	Rpwd
chapter (Rchapter

difficulty (R
difficulty
state (Rstate
describe	 (	Rdescribe
map_id
 (RmapId
boss_id (RbossId
	master_id (RmasterId

ds_address (	R	dsAddress
ds_ip (	RdsIp+
last_start_is_open (RlastStartIsOpen
use_tags (RuseTags
guild_id (RguildId"n
PBRoomApplyInfo
uid (Ruid*

apply_info (2.PBUserAttrR	applyInfo

apply_time (R	applyTime"J
PBRoomInviteInfo

invite_uid (R	inviteUid
mem_uid (RmemUid"ã
PBRoomWholeInfo(
	room_data (2.PBRoomInfoRroomData
	master_id (RmasterId
master_name (	R
masterName+
players (2.PBRoomMemberInfoRplayers/

apply_list (2.PBRoomApplyInfoR	applyList2
invite_list (2.PBRoomInviteInfoR
inviteList"˙
PBCreateRoomReqCmd
uid (Ruid
is_open (RisOpen
	needcheck (R	needcheck
needpwd (Rneedpwd
pwd (	Rpwd
chapter (Rchapter

difficulty (R
difficulty
describe (	Rdescribe
guild_id	 (RguildId"V
PBCreateRoomRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid"ï
PBSearchRoomReqCmd
uid (Ruid
roomid (Rroomid
chapter (Rchapter

difficulty (R
difficulty
	start_idx (RstartIdx"·
PBSearchRoomRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid
chapter (Rchapter

difficulty (R
difficulty
	start_idx (RstartIdx2
search_data (2.PBRoomSearchInfoR
searchData"Ù
PBModRoomReqCmd
uid (Ruid
roomid (Rroomid
is_open (RisOpen
	needcheck (R	needcheck
needpwd (Rneedpwd
pwd (	Rpwd
chapter (Rchapter

difficulty (R
difficulty
describe	 (	Rdescribe"ÿ
PBModRoomRspCmd
code (Rcode
error (	Rerror
is_open (RisOpen
	needcheck (R	needcheck
needpwd (Rneedpwd
pwd (	Rpwd
chapter (Rchapter

difficulty (R
difficulty"⁄
PBRoomSyncCmd
roomid (Rroomid
	sync_type (RsyncType-
	sync_info (2.PBRoomWholeInfoRsyncInfo!
extra_reason (RextraReason#
countdown_sec (RcountdownSec

target_uid (R	targetUid"=
PBApplyRoomReqCmd
uid (Ruid
roomid (Rroomid"U
PBApplyRoomRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid"K
PBDealApplyRoomReqCmd
deal_uid (RdealUid
deal_op (RdealOp"u
PBDealApplyRoomRspCmd
code (Rcode
error (	Rerror
deal_uid (RdealUid
deal_op (RdealOp"I
PBDealApplyRoomSyncCmd
deal_op (RdealOp
roomid (Rroomid"O
PBEnterRoomReqCmd
uid (Ruid
roomid (Rroomid
pwd (	Rpwd"g
PBEnterRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid"`
PBEnterRoomSyncCmd
roomid (Rroomid2
member_data (2.PBRoomMemberInfoR
memberData"<
PBExitRoomReqCmd
uid (Ruid
roomid (Rroomid"f
PBExitRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid"=
PBExitRoomSyncCmd
uid (Ruid
roomid (Rroomid"`
PBKickRoomReqCmd
self_uid (RselfUid
roomid (Rroomid
kick_uid (RkickUid"ä
PBKickRoomRspCmd
code (Rcode
error (	Rerror
self_uid (RselfUid
roomid (Rroomid
kick_uid (RkickUid"F
PBKickRoomSyncCmd
roomid (Rroomid
kick_uid (RkickUid"]
PBInviteRoomReqCmd
uid (Ruid
roomid (Rroomid

invite_uid (R	inviteUid"á
PBInviteRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid

invite_uid (R	inviteUid"ã
PBInviteRoomSyncCmd
roomid (Rroomid
mem_uid (RmemUid
mem_name (	RmemName(
	room_info (2.PBRoomInfoRroomInfo"[
PBDealInviteRoomReqCmd
uid (Ruid
roomid (Rroomid
deal_op (RdealOp"Ö
PBDealInviteRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid
deal_op (RdealOp"Q
PBDealInviteRoomSyncCmd

invite_uid (R	inviteUid
deal_op (RdealOp"X
PBReadyRoomReqCmd
uid (Ruid
roomid (Rroomid
ready_op (RreadyOp"Ç
PBReadyRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid
is_ready (RisReady"Y
PBReadyRoomSyncCmd
uid (Ruid
roomid (Rroomid
is_ready (RisReady"?
PBGetRoomInfoReqCmd
uid (Ruid
roomid (Rroomid"ü
PBGetRoomInfoRspCmd
code (Rcode
error (	Rerror(
	room_data (2.PBRoomInfoRroomData4
member_datas (2.PBRoomMemberInfoRmemberDatas"A
PBStartGameRoomReqCmd
uid (Ruid
roomid (Rroomid"à
PBStartGameRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomid
	error_uid (RerrorUid"b
PBEnterDsRoomSyncCmd
roomid (Rroomid

ds_address (	R	dsAddress
ds_ip (	RdsIp"+
PBCheckReturnRoomReqCmd
uid (Ruid"£
PBCheckReturnRoomRspCmd
code (Rcode
error (	Rerror(
	room_data (2.PBRoomInfoRroomData4
member_datas (2.PBRoomMemberInfoRmemberDatas"a
PBModMasterReqCmd
uid (Ruid
roomid (Rroomid"
mod_master_id (RmodMasterId"y
PBModMasterRspCmd
code (Rcode
error (	Rerror
roomid (Rroomid"
mod_master_id (RmodMasterId"`
PBChangeNeedUseTagsReqCmd
uid (Ruid
roomid (Rroomid
use_tags (RuseTags"`
PBChangeNeedUseTagsRspCmd
code (Rcode
error (	Rerror
use_tags (RuseTags"A
PBRoomKeepAliveReqCmd
uid (Ruid
roomid (Rroomid"k
PBRoomKeepAliveRspCmd
code (Rcode
error (	Rerror(
remain_renew_cnt (RremainRenewCnt"c
PBQuickJoinRoomReqCmd
uid (Ruid
chapter (Rchapter

difficulty (R
difficulty"k
PBQuickJoinRoomRspCmd
code (Rcode
error (	Rerror
uid (Ruid
roomid (Rroomidbproto3
√
seasonpass.proto"l
PBSeasonPassData
pass_id (RpassId
	cost_coin (RcostCoin"
get_reward_id (RgetRewardId"€
PBSeasonPassPlayerData
uid (RuidX
season_pass_infos (2,.PBSeasonPassPlayerData.SeasonPassInfosEntryRseasonPassInfosU
SeasonPassInfosEntry
key (Rkey'
value (2.PBSeasonPassDataRvalue:8"/
PBGetSeasonPassPlayerReqCmd
uid (Ruid"û
PBGetSeasonPassPlayerRspCmd
code (Rcode
error (	Rerror
uid (RuidC
season_pass_datas (2.PBSeasonPassPlayerDataRseasonPassDatas"R
PBUnlockSeasonPassReqCmd
uid (Ruid$
unlock_pass_id (RunlockPassId"ì
PBUnlockSeasonPassRspCmd
code (Rcode
error (	Rerror
uid (Ruid;
season_pass_data (2.PBSeasonPassDataRseasonPassData"Ö
PBGetSeasonPassRewardReqCmd
uid (Ruid
pass_id (RpassId
cur_page_id (R	curPageId
	reward_id (RrewardId"ñ
PBGetSeasonPassRewardRspCmd
code (Rcode
error (	Rerror
uid (Ruid;
season_pass_data (2.PBSeasonPassDataRseasonPassDatabproto3
º/
skintrade.proto"h
PBSkinTradeData!
single_price (RsinglePrice
sale_num (RsaleNum
now_num (RnowNum"Ø
PBSkinTradeProductBaseData"
skin_trade_id (RskinTradeId

seller_uid (R	sellerUid
	config_id (RconfigId
	total_num (RtotalNum
beg_ts (RbegTs
end_ts (RendTs
state (Rstate8
skin_trade_data (2.PBSkinTradeDataRskinTradeData
uniqid	 (Runiqid"·
PBSkinTradeLogData
log_id (RlogId"
skin_trade_id (RskinTradeId
	config_id (RconfigId
deal_num (RdealNum

deal_price (R	dealPrice

seller_uid (R	sellerUid
	buyer_uid (RbuyerUid"
skin_trade_ts (RskinTradeTs$
skin_trade_tax	 (RskinTradeTax
	send_mail
 (RsendMail
uniqid (Runiqid"Û
PBSkinTradeSearchSimpleData
	config_id (RconfigId
	min_price (RminPrice&
last_deal_price (RlastDealPrice*
yes_average_price (RyesAveragePrice"
min_price_num (RminPriceNum"
now_total_num (RnowTotalNum"‰
PBSkinTradeSearchDataK
skin_trade_sim_data (2.PBSkinTradeSearchSimpleDataRskinTradeSimDataA
	price_num (2$.PBSkinTradeSearchData.PriceNumEntryRpriceNum;
PriceNumEntry
key (Rkey
value (Rvalue:8"o
PBSkinPriceAndNum
price (Rprice
now_num (RnowNum+
skin_trade_id_list (RskinTradeIdList"Ø
PBSkinTradeRecordInfo/
skin_trade_config_id (RskinTradeConfigId
sale_num (RsaleNum(
sale_total_price (RsaleTotalPrice&
last_deal_price (RlastDealPrice
	update_ts (RupdateTs 
yes_sale_num (R
yesSaleNum/
yes_sale_total_price (RyesSaleTotalPrice*
yes_average_price (RyesAveragePrice
	min_price	 (RminPrice"
min_price_num
 (RminPriceNumH
price_to_num (2&.PBSkinTradeRecordInfo.PriceToNumEntryR
priceToNumQ
PriceToNumEntry
key (Rkey(
value (2.PBSkinPriceAndNumRvalue:8"Ω
PBSelfSkinTradeInfo!
box_capacity (RboxCapacity$
can_onsale_cnt (RcanOnsaleCnt
	update_ts (RupdateTs$
skin_trade_ids (RskinTradeIds
log_ids (RlogIdsC
focus_id_ts (2#.PBSelfSkinTradeInfo.FocusIdTsEntryR	focusIdTs<
FocusIdTsEntry
key (Rkey
value (Rvalue:8"£
PBSelfSkinTradeData5
simple_info (2.PBSelfSkinTradeInfoR
simpleInfoH
product_list (2%.PBSelfSkinTradeData.ProductListEntryRproductList.
log_list (2.PBSkinTradeLogDataRlogList[
ProductListEntry
key (Rkey1
value (2.PBSkinTradeProductBaseDataRvalue:8",
PBGetSkinTradeInfoReqCmd
uid (Ruid"ª
PBGetSkinTradeInfoRspCmd
code (Rcode
error (	Rerror
uid (RuidE
self_skin_trade_info (2.PBSelfSkinTradeDataRselfSkinTradeInfo

now_sys_ts (RnowSysTs"´
PBSearchSkinTradeProductReqCmd
uid (Ruid

config_ids (R	configIds

condition1 (R
condition1

condition2 (R
condition2

condition3 (R
condition3

condition4 (R
condition4

condition5 (R
condition5
	sort_type (RsortType
	start_idx	 (RstartIdx"£
PBSearchSkinTradeProductRspCmd
code (Rcode
error (	Rerror
uid (RuidE
search_products (2.PBSkinTradeSearchSimpleDataRsearchProducts"Q
 PBGetSingleSkinTradeRecordReqCmd
uid (Ruid
	config_id (RconfigId"¢
 PBGetSingleSkinTradeRecordRspCmd
code (Rcode
error (	Rerror
uid (RuidB
skin_trade_record (2.PBSkinTradeRecordInfoRskinTradeRecord"«
PBSkinTradeSaleReqCmd
uid (Ruid
	config_id (RconfigId
pos (Rpos
sale_num (RsaleNum!
single_price (RsinglePrice
sale_ts (RsaleTs
uniqid (Runiqid"w
PBSkinTradeSaleRspCmd
code (Rcode
error (	Rerror
uid (Ruid"
skin_trade_id (RskinTradeId"Ç
PBSkinTradeBuyReqCmd
uid (Ruid
	config_id (RconfigId
buy_num (RbuyNum"
buy_max_price (RbuyMaxPrice"ì
PBSkinTradeBuyRspCmd
code (Rcode
error (	Rerror
uid (Ruid
buy_num (RbuyNum&
buy_total_price (RbuyTotalPrice"W
PBSkinTradeTakeOffProductReqCmd
uid (Ruid"
skin_trade_id (RskinTradeId"Å
PBSkinTradeTakeOffProductRspCmd
code (Rcode
error (	Rerror
uid (Ruid"
skin_trade_id (RskinTradeId"h
PBSkinTradeChangeFocusIdReqCmd
uid (Ruid
focus_op (RfocusOp
focus_id (RfocusId"Í
PBSkinTradeChangeFocusIdRspCmd
code (Rcode
error (	Rerror
uid (RuidN
focus_id_ts (2..PBSkinTradeChangeFocusIdRspCmd.FocusIdTsEntryR	focusIdTs<
FocusIdTsEntry
key (Rkey
value (Rvalue:8":
&PBSkinTradeGetAllYesAveragePriceReqCmd
uid (Ruid"í
&PBSkinTradeGetAllYesAveragePriceRspCmd
code (Rcode
error (	Rerror
uid (Ruidh
yes_average_price (2<.PBSkinTradeGetAllYesAveragePriceRspCmd.YesAveragePriceEntryRyesAveragePriceB
YesAveragePriceEntry
key (Rkey
value (Rvalue:8"k
PBSkinBuySingle
	config_id (RconfigId
buy_num (RbuyNum"
buy_max_price (RbuyMaxPrice"«
PBSkinTradeBuyComplexReqCmd
uid (RuidG
	buy_prods (2*.PBSkinTradeBuyComplexReqCmd.BuyProdsEntryRbuyProdsM
BuyProdsEntry
key (Rkey&
value (2.PBSkinBuySingleRvalue:8"à
PBSkinTradeBuyComplexRspCmd
code (Rcode
error (	Rerror
uid (RuidH

buy_id_num (2*.PBSkinTradeBuyComplexRspCmd.BuyIdNumEntryRbuyIdNum&
buy_total_price (RbuyTotalPrice;
BuyIdNumEntry
key (Rkey
value (Rvalue:8"±
$PBSearchSkinTradeProductOnSaleReqCmd
uid (Ruid

config_ids (R	configIds

condition1 (R
condition1

condition2 (R
condition2

condition3 (R
condition3

condition4 (R
condition4

condition5 (R
condition5
	sort_type (RsortType
	start_idx	 (RstartIdx"©
$PBSearchSkinTradeProductOnSaleRspCmd
code (Rcode
error (	Rerror
uid (RuidE
search_products (2.PBSkinTradeSearchSimpleDataRsearchProductsbproto3
é

team.proto
user.proto"¢

PBTeamInfo
team_id (RteamId
	master_id (RmasterId(
	user_list (2.PBUserAttrRuserList
is_del (RisDel

match_type (R	matchType"K
PBTeamStatusCmd
team_id (RteamId
team_status (R
teamStatus"+
PBTeamInfoReqCmd
team_id (RteamId"P
PBTeamInfoRspCmd
code (Rcode(
	team_info (2.PBTeamInfoRteamInfo"o
PBTeamCreateReqCmd
uid (Ruid(
	base_data (2.PBUserAttrRbaseData

match_type (R	matchType"A
PBTeamCreateRspCmd
code (Rcode
team_id (RteamId"$
PBTeamExitReqCmd
uid (Ruid"&
PBTeamExitRspCmd
code (Rcode"F
PBTeamKickoutReqCmd
uid (Ruid

target_uid (R	targetUid"H
PBTeamKickoutRspCmd
code (Rcode

target_uid (R	targetUid"Ü
PBTeamJoinReqCmd
uid (Ruid

master_uid (R	masterUid
team_id (RteamId(
	base_data (2.PBUserAttrRbaseData"^
PBTeamJoinRspCmd
code (Rcode

master_uid (R	masterUid
team_id (RteamIdbproto3
¨,
trade.proto"d
PBTradeData!
single_price (RsinglePrice
sale_num (RsaleNum
now_num (RnowNum"˝
PBTradeProductBaseData
trade_id (RtradeId

seller_uid (R	sellerUid
	config_id (RconfigId
	total_num (RtotalNum
beg_ts (RbegTs
end_ts (RendTs
state (Rstate+

trade_data (2.PBTradeDataR	tradeData"™
PBTradeLogData
log_id (RlogId
trade_id (RtradeId
	config_id (RconfigId
deal_num (RdealNum

deal_price (R	dealPrice

seller_uid (R	sellerUid
	buyer_uid (RbuyerUid
trade_ts (RtradeTs
	trade_tax	 (RtradeTax
	send_mail
 (RsendMail"Ô
PBTradeSearchSimpleData
	config_id (RconfigId
	min_price (RminPrice&
last_deal_price (RlastDealPrice*
yes_average_price (RyesAveragePrice"
min_price_num (RminPriceNum"
now_total_num (RnowTotalNum"œ
PBTradeSearchData>
trade_sim_data (2.PBTradeSearchSimpleDataRtradeSimData=
	price_num (2 .PBTradeSearchData.PriceNumEntryRpriceNum;
PriceNumEntry
key (Rkey
value (Rvalue:8"b
PBPriceAndNum
price (Rprice
now_num (RnowNum"
trade_id_list (RtradeIdList"ö
PBTradeRecordInfo&
trade_config_id (RtradeConfigId
sale_num (RsaleNum(
sale_total_price (RsaleTotalPrice&
last_deal_price (RlastDealPrice
	update_ts (RupdateTs 
yes_sale_num (R
yesSaleNum/
yes_sale_total_price (RyesSaleTotalPrice*
yes_average_price (RyesAveragePrice
	min_price	 (RminPrice"
min_price_num
 (RminPriceNumD
price_to_num (2".PBTradeRecordInfo.PriceToNumEntryR
priceToNumM
PriceToNumEntry
key (Rkey$
value (2.PBPriceAndNumRvalue:8"¨
PBSelfTradeInfo!
box_capacity (RboxCapacity$
can_onsale_cnt (RcanOnsaleCnt
	update_ts (RupdateTs
	trade_ids (RtradeIds
log_ids (RlogIds?
focus_id_ts (2.PBSelfTradeInfo.FocusIdTsEntryR	focusIdTs<
FocusIdTsEntry
key (Rkey
value (Rvalue:8"è
PBSelfTradeData1
simple_info (2.PBSelfTradeInfoR
simpleInfoD
product_list (2!.PBSelfTradeData.ProductListEntryRproductList*
log_list (2.PBTradeLogDataRlogListW
ProductListEntry
key (Rkey-
value (2.PBTradeProductBaseDataRvalue:8"(
PBGetTradeInfoReqCmd
uid (Ruid"™
PBGetTradeInfoRspCmd
code (Rcode
error (	Rerror
uid (Ruid8
self_trade_info (2.PBSelfTradeDataRselfTradeInfo

now_sys_ts (RnowSysTs"ß
PBSearchTradeProductReqCmd
uid (Ruid

config_ids (R	configIds

condition1 (R
condition1

condition2 (R
condition2

condition3 (R
condition3

condition4 (R
condition4

condition5 (R
condition5
	sort_type (RsortType
	start_idx	 (RstartIdx"õ
PBSearchTradeProductRspCmd
code (Rcode
error (	Rerror
uid (RuidA
search_products (2.PBTradeSearchSimpleDataRsearchProducts"M
PBGetSingleTradeRecordReqCmd
uid (Ruid
	config_id (RconfigId"ë
PBGetSingleTradeRecordRspCmd
code (Rcode
error (	Rerror
uid (Ruid5
trade_record (2.PBTradeRecordInfoRtradeRecord"´
PBTradeSaleReqCmd
uid (Ruid
	config_id (RconfigId
pos (Rpos
sale_num (RsaleNum!
single_price (RsinglePrice
sale_ts (RsaleTs"j
PBTradeSaleRspCmd
code (Rcode
error (	Rerror
uid (Ruid
trade_id (RtradeId"~
PBTradeBuyReqCmd
uid (Ruid
	config_id (RconfigId
buy_num (RbuyNum"
buy_max_price (RbuyMaxPrice"è
PBTradeBuyRspCmd
code (Rcode
error (	Rerror
uid (Ruid
buy_num (RbuyNum&
buy_total_price (RbuyTotalPrice"J
PBTradeTakeOffProductReqCmd
uid (Ruid
trade_id (RtradeId"t
PBTradeTakeOffProductRspCmd
code (Rcode
error (	Rerror
uid (Ruid
trade_id (RtradeId"d
PBTradeChangeFocusIdReqCmd
uid (Ruid
focus_op (RfocusOp
focus_id (RfocusId"‚
PBTradeChangeFocusIdRspCmd
code (Rcode
error (	Rerror
uid (RuidJ
focus_id_ts (2*.PBTradeChangeFocusIdRspCmd.FocusIdTsEntryR	focusIdTs<
FocusIdTsEntry
key (Rkey
value (Rvalue:8"6
"PBTradeGetAllYesAveragePriceReqCmd
uid (Ruid"ä
"PBTradeGetAllYesAveragePriceRspCmd
code (Rcode
error (	Rerror
uid (Ruidd
yes_average_price (28.PBTradeGetAllYesAveragePriceRspCmd.YesAveragePriceEntryRyesAveragePriceB
YesAveragePriceEntry
key (Rkey
value (Rvalue:8"g
PBBuySingle
	config_id (RconfigId
buy_num (RbuyNum"
buy_max_price (RbuyMaxPrice"ª
PBTradeBuyComplexReqCmd
uid (RuidC
	buy_prods (2&.PBTradeBuyComplexReqCmd.BuyProdsEntryRbuyProdsI
BuyProdsEntry
key (Rkey"
value (2.PBBuySingleRvalue:8"Ä
PBTradeBuyComplexRspCmd
code (Rcode
error (	Rerror
uid (RuidD

buy_id_num (2&.PBTradeBuyComplexRspCmd.BuyIdNumEntryRbuyIdNum&
buy_total_price (RbuyTotalPrice;
BuyIdNumEntry
key (Rkey
value (Rvalue:8"≠
 PBSearchTradeProductOnSaleReqCmd
uid (Ruid

config_ids (R	configIds

condition1 (R
condition1

condition2 (R
condition2

condition3 (R
condition3

condition4 (R
condition4

condition5 (R
condition5
	sort_type (RsortType
	start_idx	 (RstartIdx"°
 PBSearchTradeProductOnSaleRspCmd
code (Rcode
error (	Rerror
uid (RuidA
search_products (2.PBTradeSearchSimpleDataRsearchProductsbproto3
‰
google/protobuf/any.protogoogle.protobuf"6
Any
type_url (	RtypeUrl
value (RvalueBv
com.google.protobufBAnyProtoPZ,google.golang.org/protobuf/types/known/anypb¢GPB™Google.Protobuf.WellKnownTypesbproto3
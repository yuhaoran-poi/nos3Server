# 海外三服合一实施工具箱 (`server/tools/merge/`)

本工具箱用于将 3 个海外服的 **MySQL (`mgame`) + Redis** 离线安全合并为一个全新目标库和目标 Redis，**全程不修改任何原服生产数据**，出现任何异常可 15 分钟内无损回滚。

## 文件清单
| 文件 | 用途 |
|---|---|
| `01_backup.sh` | 停服后对 3 个海外服同时执行 **MySQL (`mysqldump`) + Redis (`--rdb`) 冷备 + SHA256 校验** |
| `02_precheck.sql` | 合服前只读体检（UID 分段、`bill_order` 在途单与分段、赛季一致、公会/市场体量） |
| `merge_config.example.lua` | 合服配置文件模板（复制为 `merge_config.lua` 后修改） |
| `merge_core.lua` | 纯核心合并算法模块（账号仲裁、昵称截断去重、好友清洗、邮件实体化、拍卖四象限分流、排行榜重排） |
| `run_merge.lua` | 主合服执行引擎（基于 Moon 原生 MySQL/Redis/Protobuf 运行，100% 复用 `protocol/proto.pb`） |
| `verify_merge.lua` | 合服后自动化校验闸门（全量核对 MySQL + Protobuf + Redis 一致性，不通过禁止开服） |
| `04_swap_to_s1.lua` | 跨平台 MySQL 原子秒切回 S1 & 1 分钟反向回滚脚本（单条原子 `RENAME TABLE`，约 1 秒完成） |
| `04_swap_to_s1.sh` | Linux S1 生产一键原子切服 & 回滚脚本（联动执行 `04_swap_to_s1.lua` + S1 Redis `dump.rdb` 留底替换） |
| `03_rollback.sh` | 极端情况冷备重建紧急回滚脚本（校验 SHA256 后从 `01_backup.sh` 冷备重建 MySQL/Redis） |
| `test_merge_core.lua` | 离线单元测试（含真实 `protocol/proto.pb` 编解码往返验证） |
| `test_merge_e2e.lua` | 本地全链路真实 MySQL + Redis 集成自测脚本 |

## 涉及的 Redis 数据清单（合服核心组成部分！）
本次合服**强依赖 Redis 数据**，绝不可只合 MySQL 或简单清空 Redis：
1. **仅存 Redis 无 MySQL 备份的数据（必须迁移/合并）**：
   - `rank:<rank_type>` / `rank_reward:<rank_type>` / `rank:refresh_mark`：周榜/总榜合并保留玩家重排并按 1000 人/卷拆卷；上期未领奖快照按期合卷重编 `rid`。
   - `auction_wait_mail<uid>`：拍卖被超退币邮件队列（迁移保留玩家原队列并加 `auction_id` 偏移，同时为“卖家淘汰+买家保留”的拍品写入全额退币记录）。
   - `battle_settle_<uid>` / `battle_return_<uid>` / `battle_report_simple`：未消费离线结算队列与战报简略卡。
2. **必须从合并后 MySQL 强制重建的 Redis 数据**：
   - `friend_relation`（**不重建则玩家首次登录会被 `Friend.DealRelations()` 清空全部好友！**）
   - `trade_product_data` / `auction_product_data` / `skin_trade_product_data`（**因为保留在售商品，而三个 Mgr 启动时不会自动重建这三个 Hash！**）
   - `nickname:uid<nick>` / `user_simple_attr` / `user_attr_<uid>`（保证昵称唯一性、搜人、离线好友名片正常）。

## 标准执行步骤（演练与正式切服完全一致）

### 第 0 步：在合服前先跑一遍本机单元测试
在 `server/` 目录下执行：
```bash
# Linux
./moon/moon tools/merge/test_merge_core.lua
# Windows
.\moon\moon.exe tools/merge/test_merge_core.lua
```

### 第 1 步：优雅停服 & 全量冷备（MySQL + Redis 双备份）
1. 停服前 30 分钟关闭 3 服充值入口，开启软维护（`Auth.SetMaintenance(true, msg, whitelist)`），确认 `bill_order WHERE state IN (0,1)` 全部归零。
2. 优雅关闭 3 服所有游戏进程。
3. 执行冷备脚本（导出 3 服 MySQL `.sql.gz` + Redis `.rdb` + `SHA256SUMS`）：
```bash
S1_SPEC="S1|<host1>|3306|root|<pass1>|mgame|<rhost1>|6379|<rpass1>" \
S2_SPEC="S2|<host2>|3306|root|<pass2>|mgame|<rhost2>|6379|<rpass2>" \
S3_SPEC="S3|<host3>|3306|root|<pass3>|mgame|<rhost3>|6379|<rpass3>" \
bash tools/merge/01_backup.sh
```

### 第 2 步：在临时合服机恢复 3 份只读快照并跑只读预检
将 3 份备份恢复到合服临时机的 `mgame_s1` / `mgame_s2` / `mgame_s3` 与 3 个临时 Redis 实例后，执行：
```bash
mysql -h 127.0.0.1 -u root -p < tools/merge/02_precheck.sql
```
确认：UID 无重复且均 `< 2^32`、`bill_order` 在途单为 `0` 且无重复 `orderid`、`c_guild` 无重复 `guildId`。

### 第 3 步：先干跑（Dry-Run）导出审核，再正式执行合服
1. 复制 `tools/merge/merge_config.example.lua` 为 `tools/merge/merge_config.lua` 并填入地址。
2. 先将 `dry_run = true`，运行：
```bash
./moon/moon tools/merge/run_merge.lua tools/merge/merge_config.lua
```
   审核输出目录 `tools/merge/output/` 下的：
   - `dropped_paid_orders.csv`（**被淘汰 UID 的实付订单明细，交运营后续补偿**）
   - `renamed_players.csv`（重名改名清单，开服后补发改名卡）
3. 将 `dry_run = false`，确保目标库 `mgame_merged` 与目标 Redis 为空，正式运行：
```bash
./moon/moon tools/merge/run_merge.lua tools/merge/merge_config.lua
```

### 第 4 步：执行自动化校验闸门（不通过绝不开服！）
```bash
./moon/moon tools/merge/verify_merge.lua tools/merge/merge_config.lua
```
必须看到 `FAIL=0` 且退出码为 `0`。

### 第 5 步：白名单验收 & 开服放量
1. 启动合服后单一海外集群（指向新 `mgame_merged` 与新目标 Redis），保持 `Auth.SetMaintenance(true, msg, QA_WHITELIST)`。
2. QA 使用冲突大号、被改名号、有好友/在售商品/竞拍退币/未领系统邮件/排行榜的账号实测通过。
3. 切换客户端区服列表/网关入口指向新合服集群，执行 `Auth.SetMaintenance(false)` 正式开服。

### 紧急回滚预案
- **首选回滚（15 分钟无损）**：因原 3 服生产 MySQL 和 Redis 全程未做任何修改，立即停止新合服集群 → 将客户端区服路由切回原 3 服 → 直接拉起原 3 服进程即可。
- **冷备重建回滚**：若某原服发生意外污染，使用 `tools/merge/03_rollback.sh <BACKUP_DIR> <TAG> ...` 经 SHA256 校验后从第 1 步冷备一键还原该服 MySQL 与 Redis。

# 海外三服合一生产执行单（S2 弗吉尼亚 + S3 法兰克福 → S1 新加坡）

> **合服拓扑**：**S1 新加坡服**（主服，承载最终合并业务） ← 合并 **S2 弗吉尼亚服** + **S3 法兰克福服**。
> **核心策略**：全程在 S1 本机通过**独立临时库 `mgame_merged` + 独立临时 Redis `6384`**离线合并，通过 **23 项自动化校验（`PASS=23, FAIL=0`）**后，再通过单条 `RENAME TABLE` + `dump.rdb` 替换原子切入 S1。原 S1 完整留底于 `mgame_s1_bak` 与 `dump.rdb.s1_orig_bak`，**遇任何异常 1 分钟内无损回滚**。

---

## 一、确认口径与涉及脚本清单

### 1.1 已确认业务规则
- **账号去重**：同 SteamID（`account.authkey`）跨服冲突时保留 `account_exp` 最高 UID（平局依次比：已支付总额 → 在线时长 → 最后登录时间 → UID 升序）；封禁时间戳跨服取 `MAX`，`is_demo` 取 `MIN`（正版优先）。
- **淘汰号充值**：导出 `output/dropped_paid_orders.csv` 交运营事后补偿；三服 `bill_order` 全量保留防 Steam `orderid` 撞单。
- **重名处理**：高经验保留原名，其余截断后加 `_1`/`_2` 后缀且保证 UTF-8 长度 `<= 10`（防触发强制改名），导出 `output/renamed_players.csv`。
- **交易行 / 拍卖行（无需提前关服冻结）**：
  - 交易行：保留玩家在售原样继续在售 + ID 偏移；官方托底挂单 `GM_UID=100` 按 `gm_market_mode = "s1_only"` **仅保留 S1 新加坡服官方挂单**（不断货也不叠成 3 倍）。
  - 拍卖行：保留卖家+保留买家继续在拍；保留卖家+淘汰买家置 `TAKE_DOWNING` 退货给卖家（防洗钱）；淘汰卖家+保留买家退全额竞拍币进 `auction_wait_mail`；双淘汰丢弃。
- **榜单与限购**：周榜/总榜合并重排；`shop_server_sale` 全服限购重置清空。
- **系统邮件 & 好友**：未领有效系统邮件实体化进个人邮箱并统一推进 `last_system_mail_id`；清洗好友并强制重建 Redis `friend_relation`（防登录清空好友）。

### 1.2 本次生产合服需上传的脚本清单（均位于 `server/tools/merge/`）

| 目标服务器 | 需上传的文件 | 存放路径 |
|---|---|---|
| **S1 新加坡（主服）** | `00_backup_single.sh`<br>`02_precheck.sql`<br>`03_rollback.sh`<br>`04_swap_to_s1.lua`<br>`04_swap_to_s1.sh`<br>`merge_core.lua`<br>`run_merge.lua`<br>`verify_merge.lua`<br>`test_merge_core.lua` | `<S1_SERVER_DIR>/tools/merge/` |
| **S2 弗吉尼亚** | `00_backup_single.sh` | `<S2_SERVER_DIR>/tools/merge/` |
| **S3 法兰克福** | `00_backup_single.sh` | `<S3_SERVER_DIR>/tools/merge/` |

> 请勿上传演练时用的 `recover_step2_*` 脚本。下文统一假设各服服务端目录为 **`/home/game/nos3/nos3Server/server`**，MySQL 密码为 **`<S1_MY_PASS>`**、Redis 端口为 **`3379`**、密码为 **`<S1_RD_PASS>`**（执行前请核对各服 `serverconf.lua` 替换成真实值，并全程使用 **`root`** 执行）。

---

## 二、阶段 0：合服前准备（停服前 1~24 小时在线执行，零影响）

> 在 **S1 新加坡服（root）** 上提前确认环境、脚本、Redis 路径和磁盘空间，避免维护窗口里临时踩坑。

```bash
cd /home/game/nos3/nos3Server/server
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export LD_LIBRARY_PATH="$PWD/moon:${LD_LIBRARY_PATH:-}"

# 1. 赋权并运行本地单测 + S1 真实 proto.pb 编解码自检（必须 PASS=25, FAIL=0）
chmod +x ./moon/moon tools/merge/*.sh
./moon/moon tools/merge/test_merge_core.lua

# 2. 检查磁盘剩余空间（建议 / 和 /data 均 >= 10GB）与可用内存
df -h
free -h

# 3. 探明 S1 生产 Redis 真实 RDB 路径、AOF 开关与启停服务方式（务必记录输出！）
RD_PASS="<S1_RD_PASS>"
RD_PORT="3379"
ps -ef | grep -i redis | grep -v grep
redis-cli -p "${RD_PORT}" -a "${RD_PASS}" --no-auth-warning CONFIG GET dir
redis-cli -p "${RD_PORT}" -a "${RD_PASS}" --no-auth-warning CONFIG GET dbfilename
redis-cli -p "${RD_PORT}" -a "${RD_PASS}" --no-auth-warning CONFIG GET appendonly
ls -l /etc/init.d/redis 2>/dev/null || systemctl status redis-server --no-pager 2>/dev/null | head -5

# 4. 提前建好 S1 合服工作目录
mkdir -p /data/bak_merge /data/merge_prod /data/merge_redis/{s2,s3,merged}
```

**阶段 0 检查点**：
- [ ] `test_merge_core.lua` 输出 **`PASS=25, FAIL=0`**
- [ ] 记录下 S1 真实 RDB 路径 **`<S1_RDB_PATH>`**（例如 `/www/server/redis/dump.rdb`）、`appendonly` 值（`yes` 或 `no`）以及 Redis 启停命令（例如 `/etc/init.d/redis stop|start`）
- [ ] 在 **S2 弗吉尼亚** 和 **S3 法兰克福** 上传 `00_backup_single.sh` 并 `chmod +x tools/merge/00_backup_single.sh`

---

## 三、阶段 1：三服统一停服 & 全量冷备（维护窗口 T+0 ~ T+5 分钟）

> **铁律**：必须等三服全部彻底停服（`ps -ef | grep moon` 为空）后再执行冷备，确保 MySQL 与 Redis 处于完全静止的同一时间点，且禁止在停服后再次启动任何旧服进程！

### 3.1 同步停服（分别在 S1 新加坡、S2 弗吉尼亚、S3 法兰克福执行）

```bash
cd /home/game/nos3/nos3Server/server
./stop_server.sh
sleep 5
# 必须为空！若仍有残留 moon 进程严禁继续
ps -ef | grep -v grep | grep moon
```

### 3.2 三服各自本地全量冷备（MySQL + Redis RDB + SHA256）

**在 S1 新加坡服执行：**
```bash
cd /home/game/nos3/nos3Server/server
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
./tools/merge/00_backup_single.sh s1 "<S1_MY_PASS>" "<S1_RD_PASS>" 127.0.0.1 3306 root 127.0.0.1 3379
```

**在 S2 弗吉尼亚服执行：**
```bash
cd /home/game/nos3/nos3Server/server
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
./tools/merge/00_backup_single.sh s2 "<S2_MY_PASS>" "<S2_RD_PASS>" 127.0.0.1 3306 root 127.0.0.1 3379
```

**在 S3 法兰克福服执行：**
```bash
cd /home/game/nos3/nos3Server/server
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
./tools/merge/00_backup_single.sh s3 "<S3_MY_PASS>" "<S3_RD_PASS>" 127.0.0.1 3306 root 127.0.0.1 3379
```

### 3.3 汇集冷备到 S1 + 异机留存 S1 兜底副本

**1) 在 S1 新加坡服：把 S1 冷备拷进工作目录，并多 `scp` 一份到 S2（或本地电脑）作为异机终极兜底：**
```bash
cp -a /data/bak_merge/s1.sql.gz /data/bak_merge/s1.rdb /data/bak_merge/s1.sha256 /data/merge_prod/
# 强烈建议：异机留一份 S1 原始冷备（任选传到 S2 或下载到运维本机）
scp /data/bak_merge/s1.sql.gz /data/bak_merge/s1.rdb /data/bak_merge/s1.sha256 root@<S2_IP>:/data/bak_merge/
```

**2) 分别在 S2 弗吉尼亚服、S3 法兰克福服：把冷备传到 S1 新加坡服 `/data/merge_prod/`：**
```bash
# 在 S2 弗吉尼亚执行：
scp /data/bak_merge/s2.sql.gz /data/bak_merge/s2.rdb /data/bak_merge/s2.sha256 root@<S1_IP>:/data/merge_prod/

# 在 S3 法兰克福执行：
scp /data/bak_merge/s3.sql.gz /data/bak_merge/s3.rdb /data/bak_merge/s3.sha256 root@<S1_IP>:/data/merge_prod/
```

**3) 在 S1 新加坡服：校验 6 个文件 SHA256（必须全部 `OK`！）：**
```bash
cd /data/merge_prod
sha256sum -c s1.sha256 s2.sha256 s3.sha256
ls -lh s1.* s2.* s3.*
```

---

## 四、阶段 2：在 S1 搭建隔离合服环境 & 只读预检（T+5 ~ T+8 分钟）

> **红线**：本阶段只新建 `mgame_s2`、`mgame_s3`、`mgame_merged` 和临时 Redis `6382/6383/6384`，**绝不修改 S1 原 `mgame` 库和原 `3379` Redis！**

以下全部在 **S1 新加坡服（root）** 执行：

### 4.1 导入 S2/S3 源库并创建空目标库 `mgame_merged`

```bash
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export MYSQL_PWD="<S1_MY_PASS>"

mysql -h 127.0.0.1 -P 3306 -u root -e "
DROP DATABASE IF EXISTS mgame_s2;     CREATE DATABASE mgame_s2     CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
DROP DATABASE IF EXISTS mgame_s3;     CREATE DATABASE mgame_s3     CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
DROP DATABASE IF EXISTS mgame_merged; CREATE DATABASE mgame_merged CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
"

echo "导入 S2 弗吉尼亚 -> mgame_s2 ..."
zcat /data/merge_prod/s2.sql.gz | mysql -h 127.0.0.1 -P 3306 -u root mgame_s2

echo "导入 S3 法兰克福 -> mgame_s3 ..."
zcat /data/merge_prod/s3.sql.gz | mysql -h 127.0.0.1 -P 3306 -u root mgame_s3
```

### 4.2 启动 3 个临时 Redis（`6382=S2`、`6383=S3`、`6384=空目标`）

```bash
for p in 6382 6383 6384; do redis-cli -p $p SHUTDOWN NOSAVE 2>/dev/null || true; done
mkdir -p /data/merge_redis/{s2,s3,merged}
cp -f /data/merge_prod/s2.rdb /data/merge_redis/s2/dump.rdb
cp -f /data/merge_prod/s3.rdb /data/merge_redis/s3/dump.rdb
rm -f /data/merge_redis/merged/dump.rdb

redis-server --port 6382 --bind 127.0.0.1 --dir /data/merge_redis/s2     --dbfilename dump.rdb --appendonly no --save "" --daemonize yes
redis-server --port 6383 --bind 127.0.0.1 --dir /data/merge_redis/s3     --dbfilename dump.rdb --appendonly no --save "" --daemonize yes
redis-server --port 6384 --bind 127.0.0.1 --dir /data/merge_redis/merged --dbfilename dump.rdb --appendonly no --save "" --daemonize yes

sleep 1
echo -n "S1(3379) DBSIZE="; redis-cli -p 3379 -a "<S1_RD_PASS>" --no-auth-warning DBSIZE
for p in 6382 6383 6384; do echo -n "port $p DBSIZE="; redis-cli -p $p DBSIZE; done
```

### 4.3 执行只读预检（硬闸门）

```bash
cd /home/game/nos3/nos3Server/server
sed 's/mgame_s1/mgame/g' tools/merge/02_precheck.sql | mysql -h 127.0.0.1 -P 3306 -u root
```

**预检硬闸门（任一不满足立即中止）**：
- [ ] 三服 `min_uid ~ max_uid` 互不重叠，且 `uid_over_u32 = 0`
- [ ] 三服 `inflight_bill_orders = 0`（无未完成支付订单；若 > 0 请先查明订单状态）
- [ ] 三服 `bill_order` 的 `min_oid ~ max_oid` 互不重叠
- [ ] 三服 `cur_season_id` 完全一致

---

## 五、阶段 3：Dry-Run 审核 → 正式合并 → 23 项全量校验（T+8 ~ T+11 分钟）

### 5.1 生成 `merge_config.lua`（先 `dry_run = true`）

```bash
cd /home/game/nos3/nos3Server/server
cat > tools/merge/merge_config.lua <<'EOF'
return {
    export_dir = "output",
    require_empty_target = true,
    dry_run = true,
    skip_robot_accounts = false,
    gm_market_mode = "s1_only", -- 仅保留主服 S1 新加坡的 GM_UID=100 官方托底挂单
    id_offset_gap = 1000000,
    uid_auto_inc_gap = 10000,
    batch_size = 500,
    meta_database = "merge_meta",
    sources = {
        { id = 1, tag = "S1", mysql = { host = "127.0.0.1", port = 3306, database = "mgame",    user = "root", password = "<S1_MY_PASS>", auth_plugin = "mysql_native_password", timeout = 30000, max_packet_size = 64*1024*1024 }, redis = { host = "127.0.0.1", port = 3379, db = 0, auth = "<S1_RD_PASS>", timeout = 10000 } },
        { id = 2, tag = "S2", mysql = { host = "127.0.0.1", port = 3306, database = "mgame_s2", user = "root", password = "<S1_MY_PASS>", auth_plugin = "mysql_native_password", timeout = 30000, max_packet_size = 64*1024*1024 }, redis = { host = "127.0.0.1", port = 6382, db = 0, auth = nil,            timeout = 10000 } },
        { id = 3, tag = "S3", mysql = { host = "127.0.0.1", port = 3306, database = "mgame_s3", user = "root", password = "<S1_MY_PASS>", auth_plugin = "mysql_native_password", timeout = 30000, max_packet_size = 64*1024*1024 }, redis = { host = "127.0.0.1", port = 6383, db = 0, auth = nil,            timeout = 10000 } },
    },
    target = {
        mysql = { host = "127.0.0.1", port = 3306, database = "mgame_merged", user = "root", password = "<S1_MY_PASS>", auth_plugin = "mysql_native_password", timeout = 30000, max_packet_size = 64*1024*1024 },
        redis = { host = "127.0.0.1", port = 6384, db = 0, auth = nil, timeout = 10000 },
    },
}
EOF
```

### 5.2 先跑 Dry-Run 审核淘汰订单与改名清单

```bash
export LD_LIBRARY_PATH="$PWD/moon:${LD_LIBRARY_PATH:-}"
./moon/moon tools/merge/run_merge.lua merge_config.lua

wc -l tools/merge/output/dropped_paid_orders.csv tools/merge/output/renamed_players.csv
cat tools/merge/output/dropped_paid_orders.csv
head -n 30 tools/merge/output/renamed_players.csv
```

### 5.3 正式合服（写入 `mgame_merged` + `6384` Redis）+ 23 项全量校验闸门

```bash
sed -i 's/dry_run = true/dry_run = false/' tools/merge/merge_config.lua

time ./moon/moon tools/merge/run_merge.lua merge_config.lua
./moon/moon tools/merge/verify_merge.lua merge_config.lua
cat tools/merge/output/merge_report.json
```

**切服前硬闸门（缺一不可）**：
- [ ] `run_merge.lua` 输出 **`海外三服合一执行成功`**
- [ ] `verify_merge.lua` 输出 **`PASS=23, FAIL=0`**（只要 `FAIL > 0`，**禁止切服**！）
- [ ] `merge_report.json` 中 `unhandled_nonempty_tables` 仅有历史备份表，无正式业务表

---

## 六、阶段 4：原子切入 S1（新加坡）& 验收开服（T+11 ~ T+15 分钟）

### 6.1 目标 Redis 落盘 + 停 S1 生产 Redis

```bash
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export LD_LIBRARY_PATH="$PWD/moon:${LD_LIBRARY_PATH:-}"

redis-cli -p 6384 SAVE
ls -lh /data/merge_redis/merged/dump.rdb

# 停止 S1 生产 Redis（若使用 systemd 则改为 systemctl stop redis-server）
/etc/init.d/redis stop
```

> **如果阶段 0 查到 S1 的 `appendonly = yes`**：停完 Redis 后，把原 AOF 文件（如 `/www/server/redis/appendonly.aof` 或 `appendonlydir/`）`mv` 移到 `/data/bak_merge/s1_aof_orig_bak`，并临时改 `redis.conf` 中 `appendonly no` 再启动，开服前执行一次 `redis-cli ... BGREWRITEAOF` 即可恢复 AOF（如果 `appendonly = no`，直接跳过）。

### 6.2 执行一键 MySQL + Redis 原子切服

```bash
cd /home/game/nos3/nos3Server/server
./tools/merge/04_swap_to_s1.sh swap merge_config.lua \
    /data/merge_redis/merged/dump.rdb \
    /www/server/redis/dump.rdb \
    "chown redis:redis /www/server/redis/dump.rdb 2>/dev/null || true; /etc/init.d/redis start"
```

### 6.3 切服状态核对

```bash
./tools/merge/04_swap_to_s1.sh status merge_config.lua
redis-cli -p 3379 -a "<S1_RD_PASS>" --no-auth-warning DBSIZE
redis-cli -p 6384 DBSIZE
redis-cli -p 3379 -a "<S1_RD_PASS>" --no-auth-warning HLEN trade_product_data
redis-cli -p 3379 -a "<S1_RD_PASS>" --no-auth-warning HLEN friend_relation
ls -lh /www/server/redis/dump.rdb /www/server/redis/dump.rdb.s1_orig_bak
```

### 6.4 启动 S1（新加坡）并验收

```bash
cd /home/game/nos3/nos3Server/server
./start_server.sh
sleep 15
ps -ef | grep -v grep | grep moon

# 排查启动日志（loadshopserversale failed nil 与 load_guildids failed nil 为空表正常日志可忽略）
find log -maxdepth 2 -name "*.log" -mmin -5 -exec grep -inE "error|traceback|failed|unknown column" {} + | head -60
```

**白名单客户端必检 6 项**：
- [ ] **原 S1 / S2 / S3 老号**分别登录：背包、货币、角色、鬼、皮肤、任务、战报完整
- [ ] **跨服同 SteamID 冲突号**：进入经验最高的保留 UID
- [ ] **重名改名号**：显示 `_1` 后缀，未触发“违规昵称”强制改名
- [ ] **交易行 & 拍卖行**：S1 官方托底货架与三服玩家在售/在拍商品正常展示、购买/下架正常
- [ ] **好友 & 邮箱**：好友列表完整未清空；未领系统邮件都在且重登不重复补发
- [ ] **排行榜 & 匹配进局**：周榜/总榜显示正常，主城/开房/结算正常

全部验收通过后：**下线/关闭 S2 弗吉尼亚和 S3 法兰克福入口（引导玩家进入合并后的 S1 新加坡服）**，正式对外开服！

---

## 七、阶段 5：应急回滚预案（发现致命异常随时执行）

### 预案 A（首选，1 分钟秒级原子回滚）

```bash
cd /home/game/nos3/nos3Server/server
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export LD_LIBRARY_PATH="$PWD/moon:${LD_LIBRARY_PATH:-}"

./stop_server.sh
sleep 5
ps -ef | grep -v grep | grep moon
/etc/init.d/redis stop

./tools/merge/04_swap_to_s1.sh rollback merge_config.lua \
    /www/server/redis/dump.rdb \
    "chown redis:redis /www/server/redis/dump.rdb 2>/dev/null || true; /etc/init.d/redis start"

./tools/merge/04_swap_to_s1.sh status merge_config.lua
redis-cli -p 3379 -a "<S1_RD_PASS>" --no-auth-warning DBSIZE
# 随后分别重新启动原 S1 新加坡、S2 弗吉尼亚、S3 法兰克福即可恢复合服前状态
```

### 预案 B（终极兜底，30 秒全量冷备重导）

```bash
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export MYSQL_PWD="<S1_MY_PASS>"

/etc/init.d/redis stop

mysql -h 127.0.0.1 -P 3306 -u root -e "DROP DATABASE IF EXISTS mgame; CREATE DATABASE mgame CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;"
zcat /data/bak_merge/s1.sql.gz | mysql -h 127.0.0.1 -P 3306 -u root mgame

cp -f /data/bak_merge/s1.rdb /www/server/redis/dump.rdb
chown redis:redis /www/server/redis/dump.rdb 2>/dev/null || true
/etc/init.d/redis start
```

---

## 八、阶段 6：开服后运营交接 & 48~72 小时后清理

### 8.1 立刻交付运营的 2 份报表
- `tools/merge/output/dropped_paid_orders.csv`：被淘汰小号的实付充值订单明细（用于对保留 UID 补发）；
- `tools/merge/output/renamed_players.csv`：跨服重名被加后缀的玩家清单（用于公告/补发改名卡）。

### 8.2 线上稳定运行 48~72 小时无异常后，在 S1 清理临时资源

```bash
export PATH="/www/server/redis/src:/www/server/mysql/bin:$PATH"
export MYSQL_PWD="<S1_MY_PASS>"

for p in 6382 6383 6384; do redis-cli -p $p SHUTDOWN NOSAVE 2>/dev/null || true; done
rm -rf /data/merge_redis

mysql -h 127.0.0.1 -P 3306 -u root -e "
DROP DATABASE IF EXISTS mgame_s2;
DROP DATABASE IF EXISTS mgame_s3;
DROP DATABASE IF EXISTS mgame_merged;
DROP DATABASE IF EXISTS mgame_s1_bak;
"
# 保留 merge_meta.uid_decision 审计表，以及 /data/bak_merge/ 原始冷备归档 30 天
```

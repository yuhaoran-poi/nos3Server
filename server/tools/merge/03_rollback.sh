#!/usr/bin/env bash
# ==============================================================================
# 海外三服合服紧急回滚脚本
#
# 说明：
#   正常合服流程采用“离线只读原 3 服快照 -> 合出全新目标库 & 目标 Redis”，
#   因此原 3 服生产 MySQL & Redis 全程零修改！
#   常规回滚只需：
#     1) 停止合服后的新集群
#     2) 将网关/区服列表切回原 3 服
#     3) 直接拉起原 3 服进程（15 分钟内无损恢复）
#
#   本脚本用于“极端情况需要从 01_backup.sh 冷备文件重建回滚某个源服 MySQL + Redis”的场景。
#   用法:
#     ./03_rollback.sh <BACKUP_DIR> <TAG: S1|S2|S3> <MY_HOST> <MY_PORT> <MY_USER> <MY_PASS> <MY_DB> <REDIS_DATA_DIR> <REDIS_SERVICE_CMD>
# ==============================================================================
set -euo pipefail

if [[ $# -lt 7 ]]; then
    echo "用法: $0 <BACKUP_DIR> <TAG> <MY_HOST> <MY_PORT> <MY_USER> <MY_PASS> <MY_DB> [REDIS_RDB_TARGET_PATH]" >&2
    echo "示例: $0 /data/merge_backups/20261228_180000 S1 127.0.0.1 3306 root pass mgame /var/lib/redis/dump.rdb" >&2
    exit 1
fi

BACKUP_DIR="$1"
TAG="$2"
MY_HOST="$3"
MY_PORT="$4"
MY_USER="$5"
MY_PASS="$6"
MY_DB="$7"
REDIS_RDB_TARGET="${8:-}"

SQL_GZ="${BACKUP_DIR}/${TAG}/${TAG}_mgame.sql.gz"
RDB_FILE="${BACKUP_DIR}/${TAG}/${TAG}_redis.rdb"

echo "[ROLLBACK][${TAG}] 1/4 校验冷备文件 SHA256 完整性..."
if [[ -f "${BACKUP_DIR}/SHA256SUMS" ]]; then
    (cd "${BACKUP_DIR}" && grep "${TAG}/" SHA256SUMS | sha256sum -c -)
else
    echo "[WARN] 未找到 SHA256SUMS，仅检查文件存在性"
fi

[[ -s "${SQL_GZ}" ]] || { echo "[FATAL] 缺少 MySQL 备份: ${SQL_GZ}" >&2; exit 1; }
[[ -s "${RDB_FILE}" ]] || { echo "[FATAL] 缺少 Redis RDB 备份: ${RDB_FILE}" >&2; exit 1; }

echo "[ROLLBACK][${TAG}] 2/4 恢复 MySQL (${MY_HOST}:${MY_PORT}/${MY_DB})..."
echo "  请确认该服所有游戏进程均已停止！(等待 5 秒，Ctrl+C 可取消)"
sleep 5

MYSQL_PWD="${MY_PASS}" mysql -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" \
    -e "DROP DATABASE IF EXISTS \`${MY_DB}\`; CREATE DATABASE \`${MY_DB}\` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;"
gunzip -c "${SQL_GZ}" | MYSQL_PWD="${MY_PASS}" mysql -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" "${MY_DB}"

echo "[ROLLBACK][${TAG}] 3/4 核对 MySQL 恢复后表数量..."
MYSQL_PWD="${MY_PASS}" mysql -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" -D "${MY_DB}" -N \
    -e "SELECT COUNT(*) AS restored_tables FROM information_schema.tables WHERE table_schema='${MY_DB}';"

if [[ -n "${REDIS_RDB_TARGET}" ]]; then
    echo "[ROLLBACK][${TAG}] 4/4 恢复 Redis RDB 到 ${REDIS_RDB_TARGET}..."
    echo "  注意：必须在目标 Redis 停止（且若开启 AOF 需先临时关闭 appendonly）后覆盖 dump.rdb 再启动 Redis！"
    cp -f "${RDB_FILE}" "${REDIS_RDB_TARGET}"
    echo "  已复制 ${RDB_FILE} -> ${REDIS_RDB_TARGET}，请启动该服 Redis 并核对 DBSIZE == $(cat "${BACKUP_DIR}/${TAG}/${TAG}_redis_dbsize.txt" 2>/dev/null || echo '见备份目录')"
else
    echo "[ROLLBACK][${TAG}] 4/4 未传入 REDIS_RDB_TARGET，跳过自动覆盖 RDB；如需恢复 Redis 请手动停止 Redis 后复制 ${RDB_FILE} 至其 dump.rdb 路径。"
fi

echo "[ROLLBACK][${TAG}] 恢复步骤完成！请拉起原 ${TAG} 服务并恢复区服路由。"

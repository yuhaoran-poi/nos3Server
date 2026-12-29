#!/usr/bin/env bash
# ==============================================================================
# 单服本地备份脚本（直接在 S1 / S2 / S3 各自本机执行，在线不锁表）
#
# 用法:
#   bash 00_backup_single.sh <TAG: s1|s2|s3> <MYSQL_PASS> [REDIS_PASS] [MYSQL_HOST] [MYSQL_PORT] [MYSQL_USER] [REDIS_HOST] [REDIS_PORT]
#
# 最简示例（本机 127.0.0.1 默认端口、Redis 无密码）:
#   bash 00_backup_single.sh s1 "your_mysql_pass"
#
# Redis 有密码示例:
#   bash 00_backup_single.sh s1 "your_mysql_pass" "your_redis_pass"
#
# 产出目录（可通过 OUT_DIR 环境变量覆盖）:
#   /data/bak_merge/<TAG>.sql.gz
#   /data/bak_merge/<TAG>.rdb
#   /data/bak_merge/<TAG>.sha256
# ==============================================================================
set -euo pipefail

if [[ $# -lt 2 ]]; then
    echo "用法: $0 <s1|s2|s3> <MYSQL_PASS> [REDIS_PASS] [MYSQL_HOST=127.0.0.1] [MYSQL_PORT=3306] [MYSQL_USER=root] [REDIS_HOST=127.0.0.1] [REDIS_PORT=6379]" >&2
    exit 1
fi

TAG="$1"
MY_PASS="$2"
RD_PASS="${3:-}"
MY_HOST="${4:-127.0.0.1}"
MY_PORT="${5:-3306}"
MY_USER="${6:-root}"
RD_HOST="${7:-127.0.0.1}"
RD_PORT="${8:-6379}"
MY_DB="${MY_DB:-mgame}"
OUT_DIR="${OUT_DIR:-/data/bak_merge}"

command -v mysqldump >/dev/null 2>&1 || { echo "[FATAL] 未找到 mysqldump，请先安装 mysql-client" >&2; exit 1; }
command -v redis-cli >/dev/null 2>&1 || { echo "[FATAL] 未找到 redis-cli，请先安装 redis-tools" >&2; exit 1; }

mkdir -p "${OUT_DIR}"
SQL_OUT="${OUT_DIR}/${TAG}.sql.gz"
RDB_OUT="${OUT_DIR}/${TAG}.rdb"
SHA_OUT="${OUT_DIR}/${TAG}.sha256"

echo "=================================================================="
echo "[${TAG}] 开始单服本地备份 -> ${OUT_DIR}"
echo "  MySQL: ${MY_USER}@${MY_HOST}:${MY_PORT}/${MY_DB}"
echo "  Redis: ${RD_HOST}:${RD_PORT}"
echo "=================================================================="

echo "[${TAG}] 1/3 导出 MySQL (--single-transaction --quick 在线不锁表)..."
MYSQL_PWD="${MY_PASS}" mysqldump \
    -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" \
    --single-transaction --quick --routines --triggers --events \
    --hex-blob --set-gtid-purged=OFF --default-character-set=utf8mb4 \
    "${MY_DB}" | gzip -1 > "${SQL_OUT}.tmp"
mv -f "${SQL_OUT}.tmp" "${SQL_OUT}"
[[ -s "${SQL_OUT}" ]] || { echo "[FATAL] MySQL 备份文件为空！" >&2; exit 1; }
echo "[${TAG}] MySQL 导出完成: $(du -h "${SQL_OUT}" | awk '{print $1}')"

echo "[${TAG}] 2/3 检查内存并导出 Redis RDB..."
RD_ARGS=(-h "${RD_HOST}" -p "${RD_PORT}")
if [[ -n "${RD_PASS}" ]]; then
    RD_ARGS+=(-a "${RD_PASS}" --no-auth-warning)
fi

RD_DBSIZE="$(redis-cli "${RD_ARGS[@]}" DBSIZE)"
RD_RSS="$(redis-cli "${RD_ARGS[@]}" INFO memory | awk -F: '/^used_memory_rss_human:/{gsub(/\r/,"",$2); print $2}')"
HOST_AVAIL="$(free -h | awk '/^Mem:/{print $7}')"
echo "[${TAG}] Redis DBSIZE=${RD_DBSIZE}, used_memory_rss=${RD_RSS:-unknown}, 宿主机可用内存=${HOST_AVAIL:-unknown}"

if ! redis-cli "${RD_ARGS[@]}" --rdb "${RDB_OUT}.tmp"; then
    rm -f "${RDB_OUT}.tmp"
    echo "[ERROR] redis-cli --rdb 失败！（若为云托管 Redis 禁用了 SYNC 命令，请直接从云控制台下载 RDB 并重命名为 ${RDB_OUT}）" >&2
    exit 1
fi
mv -f "${RDB_OUT}.tmp" "${RDB_OUT}"
[[ -s "${RDB_OUT}" ]] || { echo "[FATAL] Redis RDB 文件为空！" >&2; exit 1; }
echo "[${TAG}] Redis 导出完成: $(du -h "${RDB_OUT}" | awk '{print $1}')"

echo "[${TAG}] 3/3 生成 SHA256 校验文件..."
(cd "${OUT_DIR}" && sha256sum "${TAG}.sql.gz" "${TAG}.rdb" > "${SHA_OUT}")

echo "=================================================================="
echo "[${TAG}] 备份全部完成！"
ls -lh "${SQL_OUT}" "${RDB_OUT}" "${SHA_OUT}"
echo ""
echo "传到外网测试服命令示例（约限速 10MB/s 防占满线上带宽）："
echo "  scp -l 80000 ${SQL_OUT} ${RDB_OUT} ${SHA_OUT} root@<外网测试服IP>:/data/merge_rehearsal/"
echo "=================================================================="

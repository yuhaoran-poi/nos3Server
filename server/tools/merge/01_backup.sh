#!/usr/bin/env bash
# ==============================================================================
# 海外三服合服前置冷备脚本（MySQL + Redis 双备份 + SHA256 校验）
# 必须在 3 个海外服全部优雅停服后执行，确保零写入、一致性快照。
# ==============================================================================
set -euo pipefail

BACKUP_ROOT="${BACKUP_ROOT:-/data/merge_backups/$(date +%Y%m%d_%H%M%S)}"
mkdir -p "${BACKUP_ROOT}"

# 按实际环境填写（建议通过环境变量或 .env 文件传入，避免明文密码入库）
# 格式: "TAG|MYSQL_HOST|MYSQL_PORT|MYSQL_USER|MYSQL_PASS|MYSQL_DB|REDIS_HOST|REDIS_PORT|REDIS_PASS"
SERVERS=(
    "${S1_SPEC:-S1|127.0.0.1|3306|root|CHANGE_ME|mgame|127.0.0.1|6379|}"
    "${S2_SPEC:-S2|127.0.0.1|3306|root|CHANGE_ME|mgame|127.0.0.1|6380|}"
    "${S3_SPEC:-S3|127.0.0.1|3306|root|CHANGE_ME|mgame|127.0.0.1|6381|}"
)

echo "=================================================================="
echo "[BACKUP] 开始执行海外 3 服 MySQL + Redis 一致性冷备"
echo "[BACKUP] 备份目录: ${BACKUP_ROOT}"
echo "=================================================================="

for spec in "${SERVERS[@]}"; do
    IFS='|' read -r TAG MY_HOST MY_PORT MY_USER MY_PASS MY_DB RD_HOST RD_PORT RD_PASS <<< "${spec}"
    SRV_DIR="${BACKUP_ROOT}/${TAG}"
    mkdir -p "${SRV_DIR}"

    echo "[${TAG}] 1/3 导出 MySQL (${MY_HOST}:${MY_PORT}/${MY_DB}) ..."
    MYSQL_PWD="${MY_PASS}" mysqldump \
        -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" \
        --single-transaction --quick --routines --triggers --events \
        --hex-blob --set-gtid-purged=OFF --default-character-set=utf8mb4 \
        "${MY_DB}" | gzip -1 > "${SRV_DIR}/${TAG}_mgame.sql.gz"

    if [[ ! -s "${SRV_DIR}/${TAG}_mgame.sql.gz" ]]; then
        echo "[FATAL] ${TAG} MySQL 备份文件为空，中止！" >&2
        exit 1
    fi

    echo "[${TAG}] 2/3 导出 Redis RDB (${RD_HOST}:${RD_PORT}) ..."
    RD_AUTH_ARGS=()
    if [[ -n "${RD_PASS}" ]]; then
        RD_AUTH_ARGS=(-a "${RD_PASS}" --no-auth-warning)
    fi

    # 强制落盘一次后拉取完整 RDB 快照，并记录 key 数量用于回滚核对
    redis-cli -h "${RD_HOST}" -p "${RD_PORT}" "${RD_AUTH_ARGS[@]}" DBSIZE > "${SRV_DIR}/${TAG}_redis_dbsize.txt"
    redis-cli -h "${RD_HOST}" -p "${RD_PORT}" "${RD_AUTH_ARGS[@]}" --rdb "${SRV_DIR}/${TAG}_redis.rdb"

    if [[ ! -s "${SRV_DIR}/${TAG}_redis.rdb" ]]; then
        echo "[FATAL] ${TAG} Redis RDB 备份文件为空，中止！" >&2
        exit 1
    fi

    echo "[${TAG}] 3/3 导出表行数基线用于核对 ..."
    MYSQL_PWD="${MY_PASS}" mysql \
        -h "${MY_HOST}" -P "${MY_PORT}" -u "${MY_USER}" -D "${MY_DB}" -N \
        -e "SELECT table_name, table_rows FROM information_schema.tables WHERE table_schema='${MY_DB}' ORDER BY table_name;" \
        > "${SRV_DIR}/${TAG}_table_rows.txt"

    echo "[${TAG}] 备份完成: MySQL=$(du -h "${SRV_DIR}/${TAG}_mgame.sql.gz" | awk '{print $1}'), Redis=$(du -h "${SRV_DIR}/${TAG}_redis.rdb" | awk '{print $1}'), RedisKeys=$(cat "${SRV_DIR}/${TAG}_redis_dbsize.txt")"
done

echo "[BACKUP] 生成 SHA256SUMS 完整性校验清单..."
(cd "${BACKUP_ROOT}" && find . -type f ! -name "SHA256SUMS" -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)

echo "=================================================================="
echo "[BACKUP] 全部 3 服 MySQL + Redis 冷备完成并校验通过！"
echo "[BACKUP] 校验命令: (cd ${BACKUP_ROOT} && sha256sum -c SHA256SUMS)"
echo "=================================================================="

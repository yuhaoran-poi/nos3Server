#!/usr/bin/env bash
# ==============================================================================
# 海外 S1 生产环境一键原子切服 / 1 分钟秒级回滚脚本（MySQL + Redis 联动）
# 用法（在 server/ 目录下执行，操作前请确认 S1 游戏进程已停止）:
#   查看状态: bash tools/merge/04_swap_to_s1.sh status   merge_config.lua
#   切入 S1 : bash tools/merge/04_swap_to_s1.sh swap     merge_config.lua <MERGED_RDB> <S1_RDB_PATH> [REDIS_RESTART_CMD]
#   秒级回滚: bash tools/merge/04_swap_to_s1.sh rollback merge_config.lua <S1_RDB_PATH> [REDIS_RESTART_CMD]
#
# 示例:
#   bash tools/merge/04_swap_to_s1.sh swap merge_config.lua /data/redis_merged/dump.rdb /var/lib/redis/dump.rdb "systemctl restart redis"
#   bash tools/merge/04_swap_to_s1.sh rollback merge_config.lua /var/lib/redis/dump.rdb "systemctl restart redis"
# ==============================================================================
set -euo pipefail

export LD_LIBRARY_PATH="$(pwd)/moon:${LD_LIBRARY_PATH:-}"

ACTION="${1:-status}"
CFG_FILE="${2:-merge_config.lua}"

case "${ACTION}" in
    status)
        ./moon/moon tools/merge/04_swap_to_s1.lua status "${CFG_FILE}"
        ;;
    swap)
        MERGED_RDB="${3:?请传入合并后目标 Redis 的 dump.rdb 路径}"
        S1_RDB="${4:?请传入 S1 生产 Redis 的 dump.rdb 路径}"
        REDIS_RESTART_CMD="${5:-}"
        S1_RDB_BAK="${S1_RDB}.s1_orig_bak"

        [[ -s "${MERGED_RDB}" ]] || { echo "[FATAL] 合并后 RDB 不存在或为空: ${MERGED_RDB}" >&2; exit 1; }
        [[ ! -e "${S1_RDB_BAK}" ]] || { echo "[FATAL] 原 S1 RDB 备份已存在(${S1_RDB_BAK})，请确认避免覆盖！" >&2; exit 1; }

        echo "[1/3] 执行 MySQL 原子 RENAME TABLE 切入 S1..."
        ./moon/moon tools/merge/04_swap_to_s1.lua swap "${CFG_FILE}"

        echo "[2/3] 备份原 S1 Redis RDB 并替换合并后的 RDB..."
        echo "  注意：请确认 S1 Redis 已停止（若开启 AOF 需先临时关闭 appendonly）！"
        if [[ -f "${S1_RDB}" ]]; then
            cp -a "${S1_RDB}" "${S1_RDB_BAK}"
            echo "  已留存原 S1 RDB: ${S1_RDB_BAK}"
        fi
        cp -f "${MERGED_RDB}" "${S1_RDB}"

        if [[ -n "${REDIS_RESTART_CMD}" ]]; then
            echo "[3/3] 启动 S1 Redis: ${REDIS_RESTART_CMD}"
            eval "${REDIS_RESTART_CMD}"
        else
            echo "[3/3] 未传入 REDIS_RESTART_CMD，请手动启动 S1 Redis 后再启动 S1 游戏进程开白名单验收。"
        fi
        echo "[OK] S1 MySQL + Redis 切换完成！"
        ;;
    rollback)
        S1_RDB="${3:?请传入 S1 生产 Redis 的 dump.rdb 路径}"
        REDIS_RESTART_CMD="${4:-}"
        S1_RDB_BAK="${S1_RDB}.s1_orig_bak"

        [[ -s "${S1_RDB_BAK}" ]] || { echo "[FATAL] 找不到原 S1 RDB 留底文件: ${S1_RDB_BAK}" >&2; exit 1; }

        echo "[1/3] 执行 MySQL 原子 RENAME TABLE 恢复原 S1..."
        ./moon/moon tools/merge/04_swap_to_s1.lua rollback "${CFG_FILE}"

        echo "[2/3] 还原原 S1 Redis RDB (${S1_RDB_BAK} -> ${S1_RDB})..."
        cp -f "${S1_RDB_BAK}" "${S1_RDB}"

        if [[ -n "${REDIS_RESTART_CMD}" ]]; then
            echo "[3/3] 启动原 S1 Redis: ${REDIS_RESTART_CMD}"
            eval "${REDIS_RESTART_CMD}"
        else
            echo "[3/3] 未传入 REDIS_RESTART_CMD，请手动启动原 S1 Redis 后拉起原 S1/S2/S3 进程。"
        fi
        echo "[OK] S1 MySQL + Redis 秒级回滚完成！"
        ;;
    *)
        echo "用法: $0 {status|swap|rollback} ..." >&2
        exit 1
        ;;
esac

#!/usr/bin/env bash
# nos3Server Linux 宿主机与游戏服资源巡检脚本
# 特点: 零侵入游戏服进程、不阻塞 Moon 线程、低开销、日志自控体积(<=10MB)、支持提前分级预警与可选 Webhook 通知
#
# 部署方式 (Ubuntu):
#   1. chmod +x /home/game/nos3/nos3Server/server/tools/resource_watch.sh
#   2. 先手动试跑一次验证输出:
#      /home/game/nos3/nos3Server/server/tools/resource_watch.sh --stdout
#   3. 加入 crontab (crontab -e), 每 5 分钟巡检一次:
#      */5 * * * * /home/game/nos3/nos3Server/server/tools/resource_watch.sh >/dev/null 2>&1

set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVER_DIR="${SERVER_DIR:-$(cd "${SCRIPT_DIR}/.." && pwd)}"
LOG_DIR="${LOG_DIR:-${SERVER_DIR}/log}"
WATCH_LOG="${WATCH_LOG:-${LOG_DIR}/resource_watch.log}"

# 告警阈值 (可通过环境变量覆盖)
DISK_WARN="${DISK_WARN:-80}"        # 磁盘使用率 WARN 阈值 (%)
DISK_CRIT="${DISK_CRIT:-90}"        # 磁盘使用率 CRIT 阈值 (%)
INODE_WARN="${INODE_WARN:-80}"      # inode 使用率 WARN 阈值 (%)
INODE_CRIT="${INODE_CRIT:-90}"      # inode 使用率 CRIT 阈值 (%)
MEM_WARN="${MEM_WARN:-85}"          # 物理内存使用率 WARN 阈值 (%)
MEM_CRIT="${MEM_CRIT:-95}"          # 物理内存使用率 CRIT 阈值 (%)
FD_WARN="${FD_WARN:-10000}"         # 单 moon 进程打开文件句柄数 WARN 阈值
LOG_DIR_WARN_MB="${LOG_DIR_WARN_MB:-5120}" # server/log 目录超过 5GB 时 WARN

# 监控日志自保护 (超过上限自动保留最近 2000 行, 防止监控日志本身打满磁盘)
MAX_LOG_BYTES="${MAX_LOG_BYTES:-10485760}" # 10 MB
KEEP_LOG_LINES="${KEEP_LOG_LINES:-2000}"

# 可选 Webhook 告警 (留空则仅写日志; 支持企微/钉钉/飞书 JSON 或通用回调)
# 例如: WEBHOOK_URL="https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=xxxx"
WEBHOOK_URL="${WEBHOOK_URL:-}"
WEBHOOK_TYPE="${WEBHOOK_TYPE:-wecom}" # wecom | dingtalk | feishu
ALERT_COOLDOWN_SEC="${ALERT_COOLDOWN_SEC:-1800}" # 告警冷却 30 分钟
COOLDOWN_FILE="/tmp/nos3_resource_watch.last_alert"

ECHO_STDOUT=0
if [ "${1:-}" = "--stdout" ]; then
    ECHO_STDOUT=1
fi

NOW_STR="$(date '+%Y-%m-%d %H:%M:%S')"
NOW_TS="$(date '+%s')"
HOST_NAME="$(hostname -s 2>/dev/null || hostname)"

LEVEL="OK"
REASONS=()

raise_level() {
    local new_lv="$1"
    local reason="$2"
    REASONS+=("$reason")
    if [ "$new_lv" = "CRIT" ]; then
        LEVEL="CRIT"
    elif [ "$new_lv" = "WARN" ] && [ "$LEVEL" = "OK" ]; then
        LEVEL="WARN"
    fi
}

# 1. 磁盘与 inode 采集 (同时检查 / 与 SERVER_DIR 所在挂载点，自动去重)
DISK_SUMMARY=""
CHECK_MOUNTS=("/")
SRV_MOUNT="$(df -P "$SERVER_DIR" 2>/dev/null | awk 'NR==2 {print $6}')"
if [ -n "$SRV_MOUNT" ] && [ "$SRV_MOUNT" != "/" ]; then
    CHECK_MOUNTS+=("$SRV_MOUNT")
fi

for mnt in "${CHECK_MOUNTS[@]}"; do
    # df -Pk: 1K-blocks Used Available Capacity Mounted-on
    read -r d_pct d_avail_kb <<EOF
$(df -Pk "$mnt" 2>/dev/null | awk 'NR==2 {gsub(/%/, "", $5); print $5, $4}')
EOF
    i_pct="$(df -Pi "$mnt" 2>/dev/null | awk 'NR==2 {gsub(/%/, "", $5); print $5}')"
    d_pct="${d_pct:-0}"
    d_avail_kb="${d_avail_kb:-0}"
    i_pct="${i_pct:-0}"
    d_avail_gb="$(awk -v kb="$d_avail_kb" 'BEGIN {printf "%.1f", kb/1048576}')"

    DISK_SUMMARY="${DISK_SUMMARY}${DISK_SUMMARY:+;}${mnt}(${d_pct}%,${d_avail_gb}G_free,inode=${i_pct}%)"

    if [ "$d_pct" -ge "$DISK_CRIT" ] 2>/dev/null; then
        raise_level "CRIT" "DISK:${mnt}(${d_pct}%>=${DISK_CRIT}%,free=${d_avail_gb}G)"
    elif [ "$d_pct" -ge "$DISK_WARN" ] 2>/dev/null; then
        raise_level "WARN" "DISK:${mnt}(${d_pct}%>=${DISK_WARN}%,free=${d_avail_gb}G)"
    fi

    if [ "$i_pct" -ge "$INODE_CRIT" ] 2>/dev/null; then
        raise_level "CRIT" "INODE:${mnt}(${i_pct}%>=${INODE_CRIT}%)"
    elif [ "$i_pct" -ge "$INODE_WARN" ] 2>/dev/null; then
        raise_level "WARN" "INODE:${mnt}(${i_pct}%>=${INODE_WARN}%)"
    fi
done

# 2. 内存、Swap 与 CPU Load
LOAD_AVG="$(awk '{print $1","$2","$3}' /proc/loadavg 2>/dev/null || echo 'N/A')"
read -r mem_total mem_used mem_avail mem_pct <<EOF
$(free -m 2>/dev/null | awk '/^Mem:/ {
    tot=$2; used=$3; avail=($7!=""?$7:$4);
    pct=(tot>0 ? int((tot-avail)*100/tot) : 0);
    print tot, (tot-avail), avail, pct
}')
EOF
read -r swap_total swap_used <<EOF
$(free -m 2>/dev/null | awk '/^Swap:/ {print $2, $3}')
EOF
mem_total="${mem_total:-0}"
mem_used="${mem_used:-0}"
mem_pct="${mem_pct:-0}"
swap_total="${swap_total:-0}"
swap_used="${swap_used:-0}"

if [ "$mem_pct" -ge "$MEM_CRIT" ] 2>/dev/null; then
    raise_level "CRIT" "MEM(${mem_pct}%>=${MEM_CRIT}%,${mem_used}/${mem_total}MB)"
elif [ "$mem_pct" -ge "$MEM_WARN" ] 2>/dev/null; then
    raise_level "WARN" "MEM(${mem_pct}%>=${MEM_WARN}%,${mem_used}/${mem_total}MB)"
fi

# 3. Moon 游戏服进程 RSS 内存与打开 FD 数
MOON_CNT=0
MOON_RSS_MB=0
MOON_MAX_MB=0
MOON_MAX_FD=0
MOON_MAX_FD_PID=0

while read -r pid rss_kb; do
    [ -z "$pid" ] && continue
    MOON_CNT=$((MOON_CNT + 1))
    rss_mb=$((rss_kb / 1024))
    MOON_RSS_MB=$((MOON_RSS_MB + rss_mb))
    if [ "$rss_mb" -gt "$MOON_MAX_MB" ]; then
        MOON_MAX_MB="$rss_mb"
    fi
    if [ -r "/proc/${pid}/fd" ]; then
        fd_cnt="$(ls -1 "/proc/${pid}/fd" 2>/dev/null | wc -l)"
        if [ "$fd_cnt" -gt "$MOON_MAX_FD" ]; then
            MOON_MAX_FD="$fd_cnt"
            MOON_MAX_FD_PID="$pid"
        fi
    fi
done <<EOF
$(ps -eo pid=,rss=,comm= 2>/dev/null | awk '$3=="moon" {print $1, $2}')
EOF

if [ "$MOON_MAX_FD" -ge "$FD_WARN" ] 2>/dev/null; then
    raise_level "WARN" "MOON_FD(pid=${MOON_MAX_FD_PID},fd=${MOON_MAX_FD}>=${FD_WARN})"
fi

# 4. MySQL 进程存活快速检查 (零侵入、无需密码)
MYSQL_STATUS="down"
if pgrep -x mysqld >/dev/null 2>&1 || pgrep -x mariadbd >/dev/null 2>&1; then
    MYSQL_STATUS="up"
else
    raise_level "CRIT" "MYSQLD_DOWN"
fi

# 5. server/log 目录体积检查
LOG_DIR_MB=0
if [ -d "$LOG_DIR" ]; then
    LOG_DIR_MB="$(du -sm "$LOG_DIR" 2>/dev/null | awk '{print $1}')"
    LOG_DIR_MB="${LOG_DIR_MB:-0}"
    if [ "$LOG_DIR_MB" -ge "$LOG_DIR_WARN_MB" ] 2>/dev/null; then
        raise_level "WARN" "LOG_DIR(${LOG_DIR_MB}MB>=${LOG_DIR_WARN_MB}MB)"
    fi
fi

# 组装主摘要行
REASON_STR="none"
if [ "${#REASONS[@]}" -gt 0 ]; then
    REASON_STR="$(IFS=','; echo "${REASONS[*]}")"
fi

LINE="${NOW_STR} [${LEVEL}] host=${HOST_NAME} load=${LOAD_AVG} disk=${DISK_SUMMARY} mem=${mem_used}/${mem_total}MB(${mem_pct}%) swap=${swap_used}/${swap_total}MB moon=${MOON_CNT}(rss=${MOON_RSS_MB}MB,max=${MOON_MAX_MB}MB,max_fd=${MOON_MAX_FD}) mysqld=${MYSQL_STATUS} log_dir=${LOG_DIR_MB}MB reasons=${REASON_STR}"

DETAIL_LINES=""
# 当触发 WARN/CRIT 时，额外输出占用空间的 Top 文件与常见大目录定位，方便一眼查元凶
if [ "$LEVEL" != "OK" ]; then
    if [ -d "$LOG_DIR" ]; then
        TOP_LOGS="$(du -m "${LOG_DIR}"/*.log 2>/dev/null | sort -rn | head -n 5 | awk '{printf "%sMB:%s ", $1, $2}')"
        [ -n "$TOP_LOGS" ] && DETAIL_LINES="${DETAIL_LINES}\n${NOW_STR} [${LEVEL}] TOP_SERVER_LOGS: ${TOP_LOGS}"
    fi
    DIR_BREAKDOWN=""
    for d in "$LOG_DIR" "/var/lib/mysql" "/var/log" "/tmp"; do
        if [ -d "$d" ] && [ -r "$d" ]; then
            sz="$(du -sh "$d" 2>/dev/null | awk '{print $1}')"
            [ -n "$sz" ] && DIR_BREAKDOWN="${DIR_BREAKDOWN}${d}=${sz} "
        fi
    done
    [ -n "$DIR_BREAKDOWN" ] && DETAIL_LINES="${DETAIL_LINES}\n${NOW_STR} [${LEVEL}] DIR_USAGE: ${DIR_BREAKDOWN}"
fi

# 写入日志并控制单文件大小
mkdir -p "$(dirname "$WATCH_LOG")" 2>/dev/null || true
if [ -f "$WATCH_LOG" ]; then
    cur_sz="$(stat -c%s "$WATCH_LOG" 2>/dev/null || echo 0)"
    if [ "$cur_sz" -ge "$MAX_LOG_BYTES" ] 2>/dev/null; then
        tail -n "$KEEP_LOG_LINES" "$WATCH_LOG" > "${WATCH_LOG}.tmp" 2>/dev/null && mv -f "${WATCH_LOG}.tmp" "$WATCH_LOG" 2>/dev/null || true
    fi
fi

{
    printf '%s\n' "$LINE"
    if [ -n "$DETAIL_LINES" ]; then
        printf '%b\n' "${DETAIL_LINES#\\n}"
    fi
} >> "$WATCH_LOG" 2>/dev/null || true

if [ "$ECHO_STDOUT" -eq 1 ]; then
    printf '%s\n' "$LINE"
    if [ -n "$DETAIL_LINES" ]; then
        printf '%b\n' "${DETAIL_LINES#\\n}"
    fi
fi

# 可选 Webhook 推送 (带冷却时间，避免每 5 分钟刷屏；即使磁盘 100% 满也能正常外发)
if [ "$LEVEL" != "OK" ] && [ -n "$WEBHOOK_URL" ] && command -v curl >/dev/null 2>&1; then
    LAST_ALERT=0
    [ -f "$COOLDOWN_FILE" ] && LAST_ALERT="$(cat "$COOLDOWN_FILE" 2>/dev/null || echo 0)"
    if [ $((NOW_TS - LAST_ALERT)) -ge "$ALERT_COOLDOWN_SEC" ]; then
        MSG="[nos3Server ${LEVEL}] ${LINE}"
        [ -n "$DETAIL_LINES" ] && MSG="${MSG}$(printf '%b' "$DETAIL_LINES")"
        # 转义双引号和换行以构造合法 JSON
        JSON_MSG="$(printf '%s' "$MSG" | sed 's/\\/\\\\/g; s/"/\\"/g' | awk '{printf "%s\\n", $0}')"
        case "$WEBHOOK_TYPE" in
            dingtalk)
                PAYLOAD="{\"msgtype\":\"text\",\"text\":{\"content\":\"${JSON_MSG}\"}}"
                ;;
            feishu)
                PAYLOAD="{\"msg_type\":\"text\",\"content\":{\"text\":\"${JSON_MSG}\"}}"
                ;;
            *)
                PAYLOAD="{\"msgtype\":\"text\",\"text\":{\"content\":\"${JSON_MSG}\"}}"
                ;;
        esac
        if curl -fsS -m 5 -H 'Content-Type: application/json' -d "$PAYLOAD" "$WEBHOOK_URL" >/dev/null 2>&1; then
            printf '%s\n' "$NOW_TS" > "$COOLDOWN_FILE" 2>/dev/null || true
        fi
    fi
fi

exit 0

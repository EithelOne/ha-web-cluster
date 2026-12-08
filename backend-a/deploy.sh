#!/usr/bin/env bash
# 后端 A 部署脚本（郑涵）—— 参数化端口 + /healthz 健康自检 + 进程守护
#
# 用法：
#   ./deploy.sh                  # 部署并启动（默认端口 8081，默认带守护）
#   ./deploy.sh 8091             # 位置参数指定端口
#   ./deploy.sh --port 8091      # 选项方式指定端口
#   ./deploy.sh --no-watch       # 不启用守护（进程被杀即消失，仅供调试对比）
#   ./deploy.sh restart [端口]   # 重启
#   ./deploy.sh status           # 查看守护/服务/健康状态
#   ./deploy.sh stop             # 停止守护与服务
#   ./deploy.sh -h               # 帮助
#
# 环境变量（默认值即 T1 集成约定值）：
#   PORT            监听端口，默认 8081
#   DOCROOT         文档根，默认 /var/www/backend-a
#   PIDFILE         服务 PID 文件，默认 /tmp/backend-a.pid
#   SUP_PIDFILE     守护进程 PID 文件，默认 /tmp/backend-a-supervisor.pid
#   WATCHFLAG       守护旗标文件，默认 /tmp/backend-a.watch
#   LOGFILE         日志文件，默认 /tmp/backend-a.log
#   HEALTH_RETRY    健康自检重试次数，默认 10
#   HEALTH_INTERVAL 健康自检重试间隔（秒），默认 0.5
#   SUPERVISE_PY    守护进程脚本路径，默认与本脚本同目录的 supervise.py
#
# 守护说明（对应 docs/report/4.md §2.2「后端 A 由部署脚本的守护进程自动重启」）：
#   deploy.sh 启动 supervise.py 作为守护进程，后端进程被 kill（含 kill -9）后 0.5 秒内
#   自动拉起；HAProxy 侧此时只需走 rise 2（2×2s ≈ 4s）即可重新标记 web-a 为 UP。
#   实测自愈数据见 README.md 的验证记录。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

NAME="backend-a"
DEFAULT_PORT=8081
HEALTH_PATH="/healthz"
HEALTH_BODY='{"status":"ok"}'
BIND="${BIND:-0.0.0.0}"
DOCROOT="${DOCROOT:-/var/www/${NAME}}"
PIDFILE="${PIDFILE:-/tmp/${NAME}.pid}"
SUP_PIDFILE="${SUP_PIDFILE:-/tmp/${NAME}-supervisor.pid}"
WATCHFLAG="${WATCHFLAG:-/tmp/${NAME}.watch}"
LOGFILE="${LOGFILE:-/tmp/${NAME}.log}"
HEALTH_RETRY="${HEALTH_RETRY:-10}"
HEALTH_INTERVAL="${HEALTH_INTERVAL:-0.5}"
SUPERVISE_PY="${SUPERVISE_PY:-${SCRIPT_DIR}/supervise.py}"
RESTART_INTERVAL="${RESTART_INTERVAL:-0.5}"
NEW_PID=""

log() { printf '[%s] %s\n' "$(date '+%H:%M:%S')" "$*"; }
die() { log "错误：$*"; exit 1; }

usage() {
    sed -n '2,28p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

alive() { kill -0 "$1" 2>/dev/null; }

# 打印某 PID 的命令行；读不到则输出空
pid_cmdline() {
    if [ -r "/proc/$1/cmdline" ]; then
        tr '\0' ' ' < "/proc/$1/cmdline" 2>/dev/null || true
    else
        ps -o args= -p "$1" 2>/dev/null || true
    fi
}

# 兜底：健康自检失败或中途异常退出时，尽量收掉本次启动的进程，避免留下孤儿
cleanup_on_exit() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -n "${NEW_PID:-}" ]; then
    kill "$NEW_PID" 2>/dev/null || true
    rm -f "$PIDFILE"
  fi
}
trap cleanup_on_exit EXIT

# 停服务：只停"确认是我们自己的 http.server"的进程，避免 PID 被系统复用后误杀
# 同时匹配端口和文档根，保证同主机 A/B 双实例互不误伤
stop_server() {
    [ -f "$PIDFILE" ] || return 0
    local old
    old="$(cat "$PIDFILE" 2>/dev/null || true)"
    rm -f "$PIDFILE"

    case "$old" in
        ''|*[!0-9]*) log "服务 PID 文件内容无效（'${old}'），跳过停止"; return 0 ;;
    esac
    if ! alive "$old"; then
        log "服务 PID ${old} 已不存在，无需停止"; return 0
    fi

    local cmdline
    cmdline="$(pid_cmdline "$old")"
    case "$cmdline" in
        *" -m http.server ${PORT} "*"--directory ${DOCROOT}"*) : ;;
        *) log "PID ${old} 不是本服务的 http.server 进程（cmdline: ${cmdline:-不可读}），跳过停止"; return 0 ;;
    esac

    log "停止服务 PID ${old}"
    kill "$old" 2>/dev/null || true
    local i=0
    while alive "$old" && [ "$i" -lt 25 ]; do
        sleep 0.2
        i=$((i + 1))
    done
    if alive "$old"; then
        log "服务 5 秒内未退出，改用 kill -9"
        kill -9 "$old" 2>/dev/null || true
    fi
}

# 停守护：必须先撤旗标并停守护，否则守护会立刻把服务再拉起来
stop_supervisor() {
    [ -f "$SUP_PIDFILE" ] || { rm -f "$WATCHFLAG"; return 0; }

    local sup
    sup="$(cat "$SUP_PIDFILE" 2>/dev/null || true)"
    rm -f "$SUP_PIDFILE"
    rm -f "$WATCHFLAG"          # 撤旗标：守护看到旗标消失会自行收尾退出

    case "$sup" in
        ''|*[!0-9]*) log "守护 PID 文件内容无效（'${sup}'），跳过停止"; return 0 ;;
    esac
    if ! alive "$sup"; then
        log "守护 PID ${sup} 已不存在，无需停止"; return 0
    fi

    log "停止守护 PID ${sup}"
    kill "$sup" 2>/dev/null || true
    local i=0
    while alive "$sup" && [ "$i" -lt 30 ]; do
        sleep 0.2
        i=$((i + 1))
    done
    if alive "$sup"; then
        log "守护 6 秒内未退出，改用 kill -9"
        kill -9 "$sup" 2>/dev/null || true
    fi
}

stop_all() {
    stop_supervisor
    stop_server
    rm -f "$WATCHFLAG"
}

# 端口占用检查：① 先 TCP 探测（能连上=有监听）② 再试 bind（覆盖监听在其它网卡地址的情况）
# 不能只做 bind：Windows 的 SO_REUSEADDR 允许重复绑定端口，只靠 bind 会误判成"空闲"。
port_in_use() {
    python3 - "$1" <<'PY'
import socket
import sys

port = int(sys.argv[1])

probe = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
probe.settimeout(0.5)
try:
    probe.connect(("127.0.0.1", port))
    probe.close()
    sys.exit(0)          # 0 = 被占用
except OSError:
    pass
finally:
    probe.close()

sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
try:
    sock.bind(("0.0.0.0", port))
except OSError:
    sys.exit(0)          # 被占用
finally:
    sock.close()
sys.exit(1)              # 1 = 空闲
PY
}

# 清理可能被整目录 rsync 推进文档根的源码/文档（否则 http://host:port/deploy.sh 可直接下载）
clean_docroot_leaks() {
    local f
    for f in deploy.sh verify.sh supervise.py README.md; do
        if [ -e "${DOCROOT}/${f}" ]; then
            rm -f "${DOCROOT}/${f}"
            log "已移除文档根中的源码/文档文件：${DOCROOT}/${f}（防止被 HTTP 直接下载）"
        fi
    done
    for f in "${DOCROOT}"/verify-report-*.log; do
        [ -e "$f" ] || continue
        rm -f "$f"
        log "已移除文档根中的验证报告：$f"
    done
}

deploy_content() {
    mkdir -p "$DOCROOT"

    if [ -f "${SCRIPT_DIR}/index.html" ]; then
        cp -f "${SCRIPT_DIR}/index.html" "${DOCROOT}/index.html"
        chmod 0644 "${DOCROOT}/index.html"
        log "页面已部署：${SCRIPT_DIR}/index.html -> ${DOCROOT}/index.html"
    else
        cat > "${DOCROOT}/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="UTF-8"><title>Backend A</title></head>
<body><h1>Backend A</h1><p>hello from web-a</p></body></html>
HTML
        log "警告：未找到 ${SCRIPT_DIR}/index.html，已使用内置兜底页面"
    fi

    printf '%s\n' "$HEALTH_BODY" > "${DOCROOT}/healthz"
    chmod 0644 "${DOCROOT}/healthz"
    log "健康检查文件已写入：${DOCROOT}/healthz（${HEALTH_BODY}）"

    clean_docroot_leaks
}

start_service() {
    local remote_python
    remote_python="$(command -v python3)"

    : > "$LOGFILE"

    if [ "$NO_WATCH" = "1" ]; then
        rm -f "$SUP_PIDFILE" "$WATCHFLAG"
        nohup python3 -m http.server "$PORT" --bind "$BIND" --directory "$DOCROOT" \
            >> "$LOGFILE" 2>&1 &
        NEW_PID=$!
        printf '%s\n' "$NEW_PID" > "$PIDFILE"
        log "服务已启动（PID $(cat "$PIDFILE")，端口 ${PORT}，无守护模式）"
        return 0
    fi

    [ -f "$SUPERVISE_PY" ] || die "找不到守护脚本 ${SUPERVISE_PY}（用 SUPERVISE_PY 指定，或用 --no-watch）"

    touch "$WATCHFLAG"
    nohup python3 "$SUPERVISE_PY" \
        --port "$PORT" --docroot "$DOCROOT" \
        --pidfile "$PIDFILE" --flag "$WATCHFLAG" \
        --interval "$RESTART_INTERVAL" --python "$remote_python" \
        >> "$LOGFILE" 2>&1 &
    NEW_PID=$!
    printf '%s\n' "$NEW_PID" > "$SUP_PIDFILE"
    log "守护进程已启动（PID $(cat "$SUP_PIDFILE")，重启间隔 ${RESTART_INTERVAL}s）"
    log "${NAME} 启动中（端口 ${PORT}，文档根 ${DOCROOT}，日志 ${LOGFILE}）"
}

rollback() {
    log "回滚：停止守护与服务"
    stop_all
}

# 健康自检（带重试，避免冷启动误判）
health_check() {
    local url="http://127.0.0.1:${PORT}${HEALTH_PATH}"
    local code="" i=0
    while [ "$i" -lt "$HEALTH_RETRY" ]; do
        i=$((i + 1))
        code="$(curl -s -o /dev/null -w '%{http_code}' "$url" 2>/dev/null || true)"
        [ "$code" = "200" ] && break
        sleep "$HEALTH_INTERVAL"
    done

    if [ "$code" != "200" ]; then
        rollback
        log "健康自检失败：GET ${HEALTH_PATH} -> HTTP ${code:-无响应}（已重试 ${HEALTH_RETRY} 次，间隔 ${HEALTH_INTERVAL}s）"
        if [ -s "$LOGFILE" ]; then
            log "服务日志最后 10 行（${LOGFILE}）："
            tail -n 10 "$LOGFILE" || true
        fi
        return 1
    fi

    local body
    body="$(curl -s "$url" 2>/dev/null || true)"
    if [ "$body" = "$HEALTH_BODY" ]; then
        log "健康自检通过：GET ${HEALTH_PATH} -> ${code} ${body}"
    else
        log "警告：状态码 ${code} 正常，但返回内容与约定不一致：'${body}'（约定 '${HEALTH_BODY}'）"
    fi

    local index_code
    index_code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/" 2>/dev/null || true)"
    if [ "$index_code" = "200" ]; then
        log "页面自检通过：GET / -> 200"
    else
        log "警告：页面自检异常：GET / -> HTTP ${index_code:-无响应}"
    fi
    return 0
}

do_status() {
    local srv_pid="" sup_pid="" code="" body="" rc=0

    if [ -f "$SUP_PIDFILE" ]; then sup_pid="$(cat "$SUP_PIDFILE" 2>/dev/null || true)"; fi
    if [ -f "$PIDFILE" ];   then srv_pid="$(cat "$PIDFILE" 2>/dev/null || true)"; fi

    log "${NAME} 状态："
    if [ -n "$sup_pid" ] && alive "$sup_pid"; then
        printf '  守护进程：运行中（PID %s）\n' "$sup_pid"
    else
        printf '  守护进程：未运行\n'
    fi
    if [ -n "$srv_pid" ] && alive "$srv_pid"; then
        printf '  服务进程：运行中（PID %s）\n' "$srv_pid"
    else
        printf '  服务进程：未运行\n'
        rc=1
    fi

    code="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}${HEALTH_PATH}" 2>/dev/null || true)"
    body="$(curl -s "http://127.0.0.1:${PORT}${HEALTH_PATH}" 2>/dev/null || true)"
    if [ "$code" = "200" ]; then
        printf '  健康检查：%s GET %s -> 200 %s\n' "OK" "$HEALTH_PATH" "$body"
    else
        printf '  健康检查：异常 GET %s -> HTTP %s\n' "$HEALTH_PATH" "${code:-无响应}"
        rc=1
    fi
    return "$rc"
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
ACTION="deploy"
NO_WATCH="0"
PORT="${PORT:-$DEFAULT_PORT}"
POSITIONAL=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        -p|--port)
            [ "$#" -ge 2 ] || die "$1 后面要跟端口号"
            PORT="$2"; shift 2 ;;
        --no-watch)
            NO_WATCH="1"; shift ;;
        -h|--help)
            usage; exit 0 ;;
        stop|status|restart)
            ACTION="$1"; shift ;;
        --)
            shift
            while [ "$#" -gt 0 ]; do POSITIONAL+=("$1"); shift; done ;;
        -*)
            die "未知参数：$1（用 -h 查看用法）" ;;
        *)
            POSITIONAL+=("$1"); shift ;;
    esac
done

if [ "${#POSITIONAL[@]}" -gt 0 ]; then
    PORT="${POSITIONAL[0]}"
fi

case "$PORT" in
    ''|*[!0-9]*) die "端口必须是纯数字，收到：'${PORT}'" ;;
esac
PORT=$((10#$PORT))
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
    die "端口超出范围 1-65535，收到：${PORT}"
fi

case "$ACTION" in
    status)
        do_status || exit 1
        exit 0 ;;
    stop)
        stop_all
        log "已停止 ${NAME}（守护 + 服务）"
        exit 0 ;;
    restart)
        log "准备重启 ${NAME}"
        stop_all
        sleep 0.2 ;;
    deploy)
        : ;;
esac

for dependency in python3 curl tr; do
    command -v "$dependency" >/dev/null 2>&1 || die "${dependency} 未安装（Ubuntu: sudo apt install -y ${dependency}）"
done

deploy_content
stop_all

WAIT=0
while port_in_use "$PORT" && [ "$WAIT" -lt 10 ]; do
    WAIT=$((WAIT + 1))
    sleep 0.2
done
if port_in_use "$PORT"; then
    die "端口 ${PORT} 已被其它进程占用，请先停止它或用 ./deploy.sh <其它端口>（排查：ss -ltnp | grep :${PORT}）"
fi

start_service

health_check || exit 1

# 成功路径：清空 NEW_PID，避免 EXIT trap 在正常退出时误收进程
NEW_PID=""

log "部署完成：http://127.0.0.1:${PORT}/"
if [ "$NO_WATCH" = "1" ]; then
    log "注意：本次为无守护模式，进程被杀后不会自动恢复"
else
    log "守护已生效：服务进程异常退出后 0.5s 内自动拉起（查看：./deploy.sh status）"
fi
log "HAProxy 侧对应配置：server web-a 192.168.10.13:${PORT} check inter 2s fall 3 rise 2"
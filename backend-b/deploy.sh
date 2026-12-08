#!/bin/bash
# 后端 B 部署脚本（梁隽维）
# 用法：./deploy.sh [端口]  默认端口 8082
set -euo pipefail

PORT="${1:-8082}"
NAME="backend-b"
DOCROOT="${DOCROOT:-/var/www/${NAME}}"
PIDFILE="${PIDFILE:-/tmp/${NAME}.pid}"
LOGFILE="${LOGFILE:-/tmp/${NAME}.log}"
BIND="${BIND:-0.0.0.0}"
NEW_PID=""

log() { echo "[$(date '+%H:%M:%S')] $*"; }

cleanup_on_exit() {
  local status=$?
  if [ "$status" -ne 0 ] && [ -n "$NEW_PID" ]; then
    kill "$NEW_PID" 2>/dev/null || true
    rm -f "$PIDFILE"
  fi
}
trap cleanup_on_exit EXIT

if ! [[ "$PORT" =~ ^[0-9]+$ ]] || (( ${#PORT} > 5 )); then
  log "错误：端口必须是 1 到 65535 之间的整数"
  exit 1
fi
PORT=$((10#$PORT))
if (( PORT < 1 || PORT > 65535 )); then
  log "错误：端口必须是 1 到 65535 之间的整数"
  exit 1
fi

for dependency in python3 curl tr; do
  command -v "$dependency" >/dev/null 2>&1 || {
    log "错误：${dependency} 未安装"
    exit 1
  }
done

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
if [ ! -f "$SCRIPT_DIR/index.html" ]; then
  log "错误：找不到页面文件 $SCRIPT_DIR/index.html"
  exit 1
fi

stop_previous_server() {
  if [ ! -f "$PIDFILE" ]; then
    return
  fi

  local old_pid old_cmdline attempt
  read -r old_pid < "$PIDFILE" || old_pid=""
  if ! [[ "$old_pid" =~ ^[0-9]+$ ]]; then
    log "错误：PID 文件格式无效：$PIDFILE"
    return 1
  fi
  if ! kill -0 "$old_pid" 2>/dev/null; then
    rm -f "$PIDFILE"
    return
  fi

  old_cmdline="$(tr '\0' ' ' < "/proc/${old_pid}/cmdline" 2>/dev/null || true)"
  if [[ "$old_cmdline" != *" -m http.server ${PORT} "* ]] \
    || [[ "$old_cmdline" != *"--directory ${DOCROOT}"* ]]; then
    log "错误：PID ${old_pid} 不属于 ${NAME}，为避免误杀进程已停止部署"
    return 1
  fi

  kill "$old_pid"
  for ((attempt = 0; attempt < 20; attempt++)); do
    if ! kill -0 "$old_pid" 2>/dev/null; then
      break
    fi
    sleep 0.1
  done
  if kill -0 "$old_pid" 2>/dev/null; then
    log "错误：旧服务进程 ${old_pid} 未能停止"
    return 1
  fi
  rm -f "$PIDFILE"
}

stop_previous_server
mkdir -p "$DOCROOT"
cp "$SCRIPT_DIR/index.html" "$DOCROOT/index.html"
printf '%s\n' '{"status":"ok"}' > "$DOCROOT/healthz"

# 启动服务；A/B 使用独立根目录、PID 文件和日志文件，可在同一主机运行。
nohup python3 -m http.server "$PORT" --bind "$BIND" --directory "$DOCROOT" \
  </dev/null > "$LOGFILE" 2>&1 &
NEW_PID=$!
printf '%s\n' "$NEW_PID" > "${PIDFILE}.tmp.$$"
mv "${PIDFILE}.tmp.$$" "$PIDFILE"
log "${NAME} 已启动（PID ${NEW_PID}，端口 ${PORT}，目录 ${DOCROOT}）"

# 健康自检：等待启动，并同时校验状态码和接口正文。
CODE=""
BODY=""
for ((attempt = 0; attempt < 20; attempt++)); do
  if ! kill -0 "$NEW_PID" 2>/dev/null; then
    log "健康自检失败：新服务进程已退出，请查看 $LOGFILE"
    exit 1
  fi
  RESPONSE="$(curl --silent --show-error --max-time 2 \
    --noproxy '*' \
    --write-out $'\n%{http_code}' "http://127.0.0.1:${PORT}/healthz" 2>/dev/null || true)"
  CODE="${RESPONSE##*$'\n'}"
  BODY="${RESPONSE%$'\n'*}"
  if [ "$CODE" = "200" ] && [ "$BODY" = '{"status":"ok"}' ]; then
    log "健康自检通过：GET /healthz -> 200，正文符合约定"
    NEW_PID=""
    exit 0
  fi
  sleep 0.5
done

log "健康自检失败：HTTP ${CODE:-无响应}，正文 ${BODY:-无响应}"
exit 1

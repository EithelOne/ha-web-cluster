#!/bin/bash
# 后端 B 部署脚本（梁隽维）
# 用法：./deploy.sh [端口]  默认端口 8082
set -euo pipefail

PORT="${1:-8082}"
NAME="backend-b"
DOCROOT="/var/www/html"
PIDFILE="/tmp/${NAME}.pid"
LOGFILE="/tmp/${NAME}.log"

log() { echo "[$(date '+%H:%M:%S')] $*"; }

command -v python3 >/dev/null 2>&1 || { log "错误：python3 未安装"; exit 1; }
mkdir -p "$DOCROOT"

cat > "$DOCROOT/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="UTF-8"><title>Backend B</title></head>
<body><h1>Backend B</h1><p>hello from web-b</p></body></html>
HTML

cat > "$DOCROOT/healthz" <<'JSON'
{"status":"ok"}
JSON

if [ -f "$PIDFILE" ]; then
  OLD_PID=$(cat "$PIDFILE")
  kill "$OLD_PID" 2>/dev/null || true
  rm -f "$PIDFILE"
fi

nohup python3 -m http.server "$PORT" --directory "$DOCROOT" > "$LOGFILE" 2>&1 &
echo $! > "$PIDFILE"
log "${NAME} 已启动（PID $(cat "$PIDFILE")，端口 ${PORT}）"

sleep 1
CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${PORT}/healthz" || true)
if [ "$CODE" = "200" ]; then
  log "健康自检通过：GET /healthz -> 200"
else
  log "健康自检失败：HTTP ${CODE:-无响应}"; exit 1
fi

#!/bin/bash
# 后端 A 部署脚本（郑涵）
# 用法：./deploy.sh [端口]  默认端口 8081
set -euo pipefail

PORT="${1:-8081}"
NAME="backend-a"
DOCROOT="/var/www/html"
PIDFILE="/tmp/${NAME}.pid"
LOGFILE="/tmp/${NAME}.log"

log() { echo "[$(date '+%H:%M:%S')] $*"; }

command -v python3 >/dev/null 2>&1 || { log "错误：python3 未安装"; exit 1; }
mkdir -p "$DOCROOT"

# 写入页面
cat > "$DOCROOT/index.html" <<'HTML'
<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="UTF-8"><title>Backend A</title></head>
<body><h1>Backend A</h1><p>hello from web-a</p></body></html>
HTML

# 写入健康检查接口
cat > "$DOCROOT/healthz" <<'JSON'
{"status":"ok"}
JSON

# 停止旧进程（幂等）
if [ -f "$PIDFILE" ]; then
  OLD_PID=$(cat "$PIDFILE")
  kill "$OLD_PID" 2>/dev/null || true
  rm -f "$PIDFILE"
fi

# 启动服务
nohup python3 -m http.server "$PORT" --directory "$DOCROOT" > "$LOGFILE" 2>&1 &
echo $! > "$PIDFILE"
log "${NAME} 已启动（PID $(cat "$PIDFILE")，端口 ${PORT}）"

# 健康自检
sleep 1
CODE=$(curl -s -o /dev/null -w "%{http_code}" "http://127.0.0.1:${PORT}/healthz" || true)
if [ "$CODE" = "200" ]; then
  log "健康自检通过：GET /healthz -> 200"
else
  log "健康自检失败：HTTP ${CODE:-无响应}"; exit 1
fi

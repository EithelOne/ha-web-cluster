#!/bin/bash
# 压测与故障注入脚本（黄烨）
# 四类故障：杀后端 / 停 HAProxy / 拔网线 / 打满连接，均记录恢复耗时
set -uo pipefail

VIP="192.168.10.100"
BACKEND_A_HOST="web-a"
HAPROXY_HOST="192.168.10.10"
MASTER_HOST="192.168.10.11"
RESULT_DIR="$(cd "$(dirname "$0")" && pwd)/results"
mkdir -p "$RESULT_DIR"

log() { echo "[$(date '+%H:%M:%S')] $*"; }
now() { date +%s; }

wait_http() {
  # 等待 VIP 恢复 200，返回恢复耗时秒数
  local t0=$1
  local code=""
  local deadline=$(( t0 + 60 ))
  while [ "$(now)" -lt "$deadline" ]; do
    code=$(curl -s -o /dev/null -w "%{http_code}" "http://${VIP}/" || true)
    [ "$code" = "200" ] && { echo $(( $(now) - t0 )); return; }
    sleep 1
  done
  echo -1
}

bench() {
  log "开始压测 VIP"
  wrk -t4 -c16 -d30s "http://${VIP}/" 2>&1 | tee "$RESULT_DIR/wrk.txt"
}

fault_kill_backend() {
  log "故障注入：杀掉后端 A"
  local t0=$(now)
  ssh "$BACKEND_A_HOST" 'pkill -f http.server' 2>/dev/null || true
  local cost=$(wait_http "$t0")
  echo "杀后端A: 恢复耗时 ${cost} 秒" | tee -a "$RESULT_DIR/faults.txt"
}

fault_kill_haproxy() {
  log "故障注入：停主 HAProxy"
  local t0=$(now)
  ssh "$HAPROXY_HOST" 'pkill haproxy' 2>/dev/null || true
  local cost=$(wait_http "$t0")
  echo "停主HAProxy: 恢复耗时 ${cost} 秒" | tee -a "$RESULT_DIR/faults.txt"
}

fault_down_link() {
  log "故障注入：断开主节点网线"
  local t0=$(now)
  ssh "$MASTER_HOST" 'ip link set eth0 down' 2>/dev/null || true
  local cost=$(wait_http "$t0")
  echo "拔网线: 恢复耗时 ${cost} 秒" | tee -a "$RESULT_DIR/faults.txt"
}

fault_flood_conn() {
  log "故障注入：打满连接"
  local t0=$(now)
  ab -n 100000 -c 1000 "http://${VIP}/" > "$RESULT_DIR/ab.txt" 2>&1
  local cost=$(( $(now) - t0 ))
  echo "打满连接: 恢复耗时 ${cost} 秒" | tee -a "$RESULT_DIR/faults.txt"
}

main() {
  bench
  fault_kill_backend
  fault_kill_haproxy
  fault_down_link
  fault_flood_conn
  log "演练完成，结果见 $RESULT_DIR"
}
main "$@"

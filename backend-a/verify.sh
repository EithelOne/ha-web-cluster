#!/usr/bin/env bash
# 后端 A 实机验证脚本（郑涵）
#
# 用途：在 Ubuntu 节点上把「部署 / /healthz 契约 / 幂等 / 守护自愈 / 停止」一把跑完，
#       并把结果写进一份可回传的日志，用来补齐 README 里"待 Ubuntu 实机验证"的部分。
#
# 用法（在 backend-a 目录下）：
#   bash verify.sh                    # 基础验证，不需要 sudo，不需要 HAProxy
#   bash verify.sh --with-haproxy     # 额外验证 HAProxy 摘除/加回与 502 窗口（需先 apt install haproxy）
#   PORT=8091 bash verify.sh          # 换端口（默认 8081）
#
# 说明：
#   * 全程不用 sudo：文档根放在 $HOME/backend-a-verify 下，不碰 /var/www；
#   * 全程不改动仓库文件；
#   * 结束后会自动停掉服务与临时 HAProxy，报告文件保留。
set -uo pipefail    # 故意不用 -e：单项失败也要继续跑完并记录

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${PORT:-8081}"
WORK="${WORK:-$HOME/backend-a-verify}"
STAMP="$(date '+%Y%m%d-%H%M%S')"
REPORT="${REPORT:-$SCRIPT_DIR/verify-report-${STAMP}.log}"
WITH_HAPROXY=0
HAPROXY_PORT="${HAPROXY_PORT:-18080}"

DOCROOT="$WORK/www"
export DOCROOT
export PIDFILE="$WORK/backend-a.pid"
export SUP_PIDFILE="$WORK/backend-a-supervisor.pid"
export WATCHFLAG="$WORK/backend-a.watch"
export LOGFILE="$WORK/backend-a.log"

PASS=0
FAIL=0
SKIP=0

hr() { printf '\n================================================================\n%s\n================================================================\n' "$*" | tee -a "$REPORT"; }
say() { printf '%s\n' "$*" | tee -a "$REPORT"; }
record() {   # record <PASS|FAIL|SKIP> <项目> <细节>
    case "$1" in
        PASS) PASS=$((PASS + 1)) ;;
        FAIL) FAIL=$((FAIL + 1)) ;;
        SKIP) SKIP=$((SKIP + 1)) ;;
    esac
    printf '[%s] %-28s %s\n' "$1" "$2" "$3" | tee -a "$REPORT"
}
nowms() { date +%s%3N; }
hcode() { curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${PORT}/healthz" 2>/dev/null || true; }

wait_200() {   # wait_200 <url> <timeout秒> → 打印耗时毫秒，失败打印 -1
    local url="$1" timeout="${2:-30}" t0 t1
    t0="$(nowms)"
    while [ $(( ($(nowms) - t0) / 1000 )) -lt "$timeout" ]; do
        if [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 "$url" 2>/dev/null || true)" = "200" ]; then
            t1="$(nowms)"
            printf '%s' $(( t1 - t0 ))
            return 0
        fi
        sleep 0.1
    done
    printf '%s' -1
    return 1
}

wait_not_200() {   # wait_not_200 <url> <timeout秒> → 打印"首次非 200"的耗时毫秒与状态码
    local url="$1" timeout="${2:-30}" t0 t1 code=""
    t0="$(nowms)"
    while [ $(( ($(nowms) - t0) / 1000 )) -lt "$timeout" ]; do
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 "$url" 2>/dev/null || true)"
        if [ "$code" != "200" ]; then
            t1="$(nowms)"
            printf '%s %s' $(( t1 - t0 )) "${code:-000}"
            return 0
        fi
        sleep 0.1
    done
    printf '%s 200' -1
    return 1
}

sample_codes() {   # sample_codes <url> <采样秒数> → 打印 "耗时秒 状态码" 序列，用于观察 502→503 变化
    local url="$1" dur="${2:-10}" t0 code
    t0="$(nowms)"
    while [ $(( ($(nowms) - t0) / 1000 )) -lt "$dur" ]; do
        code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 1 "$url" 2>/dev/null || true)"
        printf '  t=%5.2fs  HTTP %s\n' "$(awk -v ms=$(( $(nowms) - t0 )) 'BEGIN{print ms/1000}')" "${code:-000}"
        sleep 0.4
    done
}

cleanup() {
    say "—— 清理：停止服务与临时 HAProxy ——"
    bash "$SCRIPT_DIR/deploy.sh" stop >>"$REPORT" 2>&1 || true
    if [ -n "${HAPROXY_PID:-}" ]; then
        kill "$HAPROXY_PID" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# ---------------------------------------------------------------------------
for arg in "$@"; do
    case "$arg" in
        --with-haproxy) WITH_HAPROXY=1 ;;
        -h|--help) sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "未知参数：$arg（用 -h 看用法）"; exit 1 ;;
    esac
done

mkdir -p "$WORK"
say "后端 A 实机验证报告  生成时间：$(date '+%Y-%m-%d %H:%M:%S')"
say "报告文件：$REPORT"

hr "0. 环境信息"
say "主机名：$(hostname 2>/dev/null || echo '?')"
say "系统：$(uname -srm)"
say "内核发行版：$( (. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME") || echo '?' )"
say "bash：${BASH_VERSION}"
say "python3：$(python3 -V 2>&1 || echo '缺失')"
say "curl：$(curl -V 2>/dev/null | head -1 || echo '缺失')"
say "脚本目录：$SCRIPT_DIR"
say "测试文档根：$DOCROOT"
say "测试端口：$PORT"
if command -v python3 >/dev/null 2>&1 && command -v curl >/dev/null 2>&1; then
    record PASS "依赖检查" "python3 / curl 均可用"
else
    record FAIL "依赖检查" "缺 python3 或 curl，请先 sudo apt install -y python3 curl"
    exit 1
fi

hr "1. 原生部署：bash deploy.sh $PORT"
if bash "$SCRIPT_DIR/deploy.sh" "$PORT" 2>&1 | tee -a "$REPORT"; then
    record PASS "deploy.sh 执行" "退出码 0"
else
    record FAIL "deploy.sh 执行" "见上方输出"
fi

hr "2. /healthz 契约校验"
say "--- curl -i /healthz ---"
curl -s -i "http://127.0.0.1:${PORT}/healthz" 2>&1 | tee -a "$REPORT"
CODE="$(hcode)"
BODY="$(curl -s "http://127.0.0.1:${PORT}/healthz" 2>/dev/null || true)"
[ "$CODE" = "200" ] && record PASS "GET /healthz 状态码" "200" || record FAIL "GET /healthz 状态码" "HTTP ${CODE:-无响应}"
[ "$BODY" = '{"status":"ok"}' ] && record PASS "GET /healthz 响应体" '{"status":"ok"}' || record FAIL "GET /healthz 响应体" "'$BODY'"
say "--- HAProxy 同款请求（HTTP/1.0 无 Host 头）---"
curl -s -i --http1.0 -H 'Host:' "http://127.0.0.1:${PORT}/healthz" 2>&1 | tee -a "$REPORT"
say "--- 首页 ---"
IDX="$(curl -s -o /dev/null -w '%{http_code} %{size_download}' "http://127.0.0.1:${PORT}/" 2>/dev/null || true)"
case "$IDX" in 200*) record PASS "GET / 首页" "$IDX" ;; *) record FAIL "GET / 首页" "$IDX" ;; esac
N404="$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT}/notexist" 2>/dev/null || true)"
[ "$N404" = "404" ] && record PASS "对照组 GET /notexist" "404" || record FAIL "对照组 GET /notexist" "期望 404，实得 ${N404:-无响应}"

hr "3. 幂等：重复执行部署"
OLD_PID="$(cat "$PIDFILE" 2>/dev/null || echo '')"
bash "$SCRIPT_DIR/deploy.sh" "$PORT" >>"$REPORT" 2>&1
NEW_PID="$(cat "$PIDFILE" 2>/dev/null || echo '')"
CODE="$(hcode)"
say "旧服务 PID：${OLD_PID:-无}  新服务 PID：${NEW_PID:-无}"
if [ -n "$NEW_PID" ] && [ "$NEW_PID" != "$OLD_PID" ] && [ "$CODE" = "200" ]; then
    record PASS "重复部署" "PID 已更换且 /healthz 仍 200"
else
    record FAIL "重复部署" "PID: ${OLD_PID:-无}→${NEW_PID:-无}，healthz=${CODE:-无响应}"
fi

hr "4. 守护自愈（对应 docs/report/4.md §2.2）"
say "守护进程 PID：$(cat "$SUP_PIDFILE" 2>/dev/null || echo '无')，服务 PID：$(cat "$PIDFILE" 2>/dev/null || echo '无')"
KILLED="$(cat "$PIDFILE" 2>/dev/null || echo '')"
say "故障注入：kill -9 $KILLED（等价 benchmark.sh 里的 pkill -f http.server）"
CUR="$(nowms)"
kill -9 "$KILLED" 2>/dev/null || true
MS="$(wait_200 "http://127.0.0.1:${PORT}/healthz" 20)"
NEW_PID2="$(cat "$PIDFILE" 2>/dev/null || echo '')"
say "恢复耗时：$(awk -v ms="$MS" 'BEGIN{printf "%.2f", ms/1000}') 秒（毫秒级实测 ${MS}ms）"
say "被杀的 PID：${KILLED}  新 PID：${NEW_PID2:-无}"
if [ "$MS" != "-1" ] && [ -n "$NEW_PID2" ] && [ "$NEW_PID2" != "$KILLED" ]; then
    record PASS "守护自动拉起" "$(awk -v ms="$MS" 'BEGIN{printf "%.2f", ms/1000}')s 后 /healthz 恢复 200，PID ${KILLED}→${NEW_PID2}"
else
    record FAIL "守护自动拉起" "未恢复（healthz=${CODE:-?}），请看 $LOGFILE"
fi
say "--- 守护日志（最后 15 行）---"
tail -n 15 "$LOGFILE" 2>/dev/null | tee -a "$REPORT"

hr "5. 对照：无守护模式不会自愈（--no-watch）"
bash "$SCRIPT_DIR/deploy.sh" "$PORT" --no-watch >>"$REPORT" 2>&1
NW_PID="$(cat "$PIDFILE" 2>/dev/null || echo '')"
say "无守护模式服务 PID：${NW_PID:-无}"
if [ -n "$NW_PID" ]; then
    kill -9 "$NW_PID" 2>/dev/null || true
    sleep 2
    CODE="$(hcode)"
    if [ "$CODE" != "200" ]; then
        record PASS "无守护模式对照" "强杀后 /healthz 未恢复（${CODE:-无响应}），证明守护确实是自愈来源"
    else
        record FAIL "无守护模式对照" "竟然恢复了，说明还有别的守护在跑"
    fi
else
    record SKIP "无守护模式对照" "未取到 PID"
fi
say "恢复守护模式..."
bash "$SCRIPT_DIR/deploy.sh" "$PORT" >>"$REPORT" 2>&1
CODE="$(hcode)"
[ "$CODE" = "200" ] && record PASS "恢复守护模式" "healthz 200" || record FAIL "恢复守护模式" "healthz ${CODE:-无响应}"

hr "6. status / stop"
say "--- ./deploy.sh status ---"
STATUS_OUT="$(bash "$SCRIPT_DIR/deploy.sh" status 2>&1)"
STATUS_RC=$?
printf '%s\n' "$STATUS_OUT" | tee -a "$REPORT"
if [ "$STATUS_RC" = "0" ]; then
    record PASS "deploy.sh status" "退出码 0（服务健康）"
else
    record FAIL "deploy.sh status" "退出码 ${STATUS_RC}"
fi

say "--- ./deploy.sh stop ---"
bash "$SCRIPT_DIR/deploy.sh" stop 2>&1 | tee -a "$REPORT"
sleep 1
LEFT="$(pgrep -f 'http.server' 2>/dev/null | wc -l | tr -d ' ')"
CODE="$(hcode)"
say "残留 http.server 进程数：$LEFT，停止后 healthz：${CODE:-无响应}"
if [ "$LEFT" = "0" ] && [ "$CODE" != "200" ]; then
    record PASS "deploy.sh stop" "进程清空且健康检查不再返回 200"
else
    record FAIL "deploy.sh stop" "残留 ${LEFT} 个进程，healthz=${CODE:-无响应}"
fi

# ---------------------------------------------------------------------------
hr "7. HAProxy 摘除/加回与 502 窗口（可选）"
if [ "$WITH_HAPROXY" != "1" ]; then
    record SKIP "HAProxy 验证" "未加 --with-haproxy，跳过（这属钟艺丹的负载层范围）"
else
    if ! command -v haproxy >/dev/null 2>&1; then
        record SKIP "HAProxy 验证" "本机未安装 haproxy（sudo apt install -y haproxy）"
    else
        CFG="$WORK/haproxy-verify.cfg"
        cat > "$CFG" <<CFGEOF
global
    stats socket $WORK/haproxy-verify.sock mode 600 level admin

defaults
    mode http
    timeout connect 3s
    timeout client 10s
    timeout server 10s

frontend verify_front
    bind *:$HAPROXY_PORT
    default_backend verify_back

backend verify_back
    balance roundrobin
    option httpchk GET /healthz
    server web-a 127.0.0.1:$PORT check inter 2s fall 3 rise 2
CFGEOF
        say "临时 HAProxy 配置：$CFG（监听 ${HAPROXY_PORT}，后端 127.0.0.1:${PORT}）"
        bash "$SCRIPT_DIR/deploy.sh" "$PORT" >>"$REPORT" 2>&1
        haproxy -f "$CFG" -db >>"$REPORT" 2>&1 &
        HAPROXY_PID=$!
        sleep 2
        PROXY_MS="$(wait_200 "http://127.0.0.1:${HAPROXY_PORT}/" 20)"
        say "经 HAProxy 访问首页耗时：${PROXY_MS}ms"
        if [ "$PROXY_MS" != "-1" ]; then
            record PASS "HAProxy 转发" "经 ${HAPROXY_PORT} 访问后端 200"
        else
            record FAIL "HAProxy 转发" "经 ${HAPROXY_PORT} 访问失败，见 $HAPROXY_PORT 日志"
        fi

        say "故障注入：停掉整个后端（含守护），让 HAProxy 走 fall 3 判定"
        bash "$SCRIPT_DIR/deploy.sh" stop >>"$REPORT" 2>&1
        RES="$(wait_not_200 "http://127.0.0.1:${HAPROXY_PORT}/" 30)"
        set -- $RES
        DOWN_MS="$1"; DOWN_CODE="$2"
        if [ "$DOWN_MS" != "-1" ]; then
            say "后端停止后，HAProxy 首个非 200 响应耗时：$(awk -v ms="$DOWN_MS" 'BEGIN{printf "%.2f", ms/1000}')s，状态码 $DOWN_CODE"
            record PASS "后端宕机可见性" "$(awk -v ms="$DOWN_MS" 'BEGIN{printf "%.2f", ms/1000}')s 后出现首个非 200（$DOWN_CODE）"
        else
            record FAIL "后端宕机可见性" "30 秒内始终 200，异常"
        fi
        say "--- 状态码采样（观察 502 → 503 的变化，即 fall 3 判定窗口）---"
        sample_codes "http://127.0.0.1:${HAPROXY_PORT}/" 10 2>&1 | tee -a "$REPORT"
        say "说明：502 = 请求仍被发往已死的后端（fall 3 判定窗口内，报告 4 §2.2 提到的短暂 502）；503 = HAProxy 已把 web-a 摘除、无可用后端。"

        say "恢复后端，等 HAProxy rise 2 重新加回"
        bash "$SCRIPT_DIR/deploy.sh" "$PORT" >>"$REPORT" 2>&1
        UP_MS="$(wait_200 "http://127.0.0.1:${HAPROXY_PORT}/" 30)"
        if [ "$UP_MS" != "-1" ]; then
            say "经 HAProxy 恢复 200 耗时：$(awk -v ms="$UP_MS" 'BEGIN{printf "%.2f", ms/1000}')s（期望 ≈ inter 2s × rise 2 = 4s）"
            record PASS "rise 2 加回时序" "$(awk -v ms="$UP_MS" 'BEGIN{printf "%.2f", ms/1000}')s 后恢复 200"
        else
            record FAIL "rise 2 加回时序" "30 秒内未恢复"
        fi
        if command -v socat >/dev/null 2>&1; then
            say "--- HAProxy stats（web-a 状态）---"
            echo "show stat" | socat stdio "$WORK/haproxy-verify.sock" 2>/dev/null | grep '^web-a' | tee -a "$REPORT" || true
        fi
    fi
fi

hr "汇总"
say "PASS=$PASS  FAIL=$FAIL  SKIP=$SKIP"
say "报告文件：$REPORT"
if [ "$FAIL" = "0" ]; then
    say "结论：全部通过（SKIP 项按说明单独处理）"
    exit 0
else
    say "结论：有 ${FAIL} 项失败，请把本报告回传给郑涵"
    exit 1
fi

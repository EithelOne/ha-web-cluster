#!/usr/bin/env python3
"""后端 A 守护进程（supervisor）—— 后端进程退出后自动拉起。

一般由 deploy.sh 调用，不需要手工运行；手工调试时可这样用：

    python3 supervise.py --port 8081 --docroot /var/www/backend-a \
        --pidfile /tmp/backend-a.pid --flag /tmp/backend-a.watch

行为：
  * 拉起子进程 `python -m http.server <port> --bind 0.0.0.0 --directory <docroot>`，
    并把子进程 PID 写入 --pidfile（deploy.sh 与停止逻辑都依赖这个文件）；
  * 子进程退出（被 kill / kill -9 / 崩溃）后，等待 --interval 秒自动重启；
  * 收到 SIGTERM / SIGINT / SIGBREAK，或 --flag 指定的旗标文件被删除时，
    先停掉子进程再退出，保证不会留下孤儿进程。

对应文档：docs/report/4.md §2.2「后端 A 由部署脚本的守护进程自动重启」，
以及 docs/report/2.md 里程碑 M2「后端 A/B 部署完成，/healthz 可通」的持续可用性要求。
"""

import argparse
import os
import signal
import subprocess
import sys
import time


def log(message):
    print("[%s] [守护] %s" % (time.strftime("%H:%M:%S"), message), flush=True)


def main():
    parser = argparse.ArgumentParser(description="后端 A 守护进程")
    parser.add_argument("--port", type=int, required=True, help="监听端口")
    parser.add_argument("--docroot", required=True, help="文档根")
    parser.add_argument("--pidfile", required=True, help="服务 PID 文件")
    parser.add_argument("--flag", required=True, help="守护旗标文件，删除即表示要停止")
    parser.add_argument("--interval", type=float, default=0.5, help="重启前等待秒数")
    parser.add_argument("--python", default=sys.executable, help="运行 http.server 的解释器")
    args = parser.parse_args()

    state = {"stopping": False}

    def request_stop(signum, _frame):
        state["stopping"] = True
        log("收到信号 %s，准备退出" % signum)

    for sig_name in ("SIGTERM", "SIGINT", "SIGBREAK"):
        sig = getattr(signal, sig_name, None)
        if sig is not None:
            try:
                signal.signal(sig, request_stop)
            except (OSError, ValueError):
                pass

    child = None
    restarts = 0
    log("启动：端口 %s，文档根 %s，重启间隔 %.1fs" % (args.port, args.docroot, args.interval))

    while not state["stopping"]:
        cmd = [
            args.python, "-m", "http.server", str(args.port),
            "--bind", "0.0.0.0", "--directory", args.docroot,
        ]
        child = subprocess.Popen(cmd)          # 标准输出/错误直接继承，交给 deploy.sh 重定向到日志
        with open(args.pidfile, "w") as fh:
            fh.write("%d\n" % child.pid)
        log("服务已启动 PID %d（端口 %d）" % (child.pid, args.port))

        # 监视子进程，同时响应"旗标被删除"这种停止请求
        while not state["stopping"]:
            returncode = child.poll()
            if returncode is not None:
                log("检测到服务 PID %d 退出（returncode=%s），%.1f 秒后重启"
                    % (child.pid, returncode, args.interval))
                restarts += 1
                break
            if not os.path.exists(args.flag):
                state["stopping"] = True
                log("旗标文件已删除，停止服务并退出")
                break
            time.sleep(0.2)

        if state["stopping"]:
            break
        time.sleep(args.interval)

    if child is not None and child.poll() is None:
        child.terminate()
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.kill()
            child.wait()
        log("已停止服务 PID %d" % child.pid)

    try:
        os.remove(args.pidfile)
    except OSError:
        pass

    log("守护退出（本次共重启 %d 次）" % restarts)
    return 0


if __name__ == "__main__":
    sys.exit(main())

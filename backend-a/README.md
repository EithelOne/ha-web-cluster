# 后端 A（web-a）· 部署脚本与健康检查接口文档

| 项 | 值 |
|---|---|
| 负责人 | 郑涵（分支 `feat/backend-a`） |
| 部署节点 | `192.168.10.13`（HAProxy 中别名 `web-a`） |
| 监听端口 | `8081`（集成约定冻结值，脚本支持参数化便于调试） |
| 健康检查路径 | `GET /healthz` |
| 依赖 | **T1 集成约定**：VIP `192.168.10.100/24`、后端端口 8081/8082、`/healthz`、`inter 2s fall 3 rise 2` |
| 上级消费者 | 钟艺丹的 `haproxy/haproxy.cfg`：`server web-a 192.168.10.13:8081 check inter 2s fall 3 rise 2` |

## 1. 文件清单

| 文件 | 作用 |
|---|---|
| `deploy.sh` | 部署脚本：参数化端口 + 部署页面与 `/healthz` + 幂等重启 + 健康自检 + 守护启停（`stop`/`status`/`restart`） |
| `supervise.py` | 守护进程：后端进程退出（含 `kill -9`）后自动拉起，对应报告 4 §2.2 |
| `index.html` | 后端 A 页面，页内实时调用 `/healthz` 展示健康状态 |
| `verify.sh` | **实机验证脚本**（在 Ubuntu 节点上跑，产出可回传的验证报告） |
| `README.md` | 本文档（健康检查接口规范 + 守护说明 + 验证记录） |

## 2. 部署脚本用法

```bash
# 约定端口 8081，部署并启动（默认带守护）
./deploy.sh

# 位置参数指定端口（调试/演练用，例如临时换 8091）
./deploy.sh 8091

# 选项方式
./deploy.sh --port 8091

# 环境变量方式
PORT=8091 ./deploy.sh

# 其他子命令
./deploy.sh status          # 查看守护/服务/健康状态（健康时退出码 0）
./deploy.sh stop            # 停止守护与服务
./deploy.sh restart 8091    # 重启
./deploy.sh --no-watch      # 不启用守护（进程被杀即消失，仅供对比调试）
./deploy.sh -h              # 帮助
```

可覆盖的环境变量（默认值即集成约定值）：

| 变量 | 默认值 | 说明 |
|---|---|---|
| `PORT` | `8081` | 监听端口（命令行参数优先级更高） |
| `DOCROOT` | `/var/www/backend-a` | 文档根。**不再与后端 B 共用 `/var/www/html`** |
| `PIDFILE` | `/tmp/backend-a.pid` | 服务 PID 文件 |
| `SUP_PIDFILE` | `/tmp/backend-a-supervisor.pid` | 守护进程 PID 文件 |
| `WATCHFLAG` | `/tmp/backend-a.watch` | 守护旗标文件，删除即表示要停止守护 |
| `LOGFILE` | `/tmp/backend-a.log` | 服务 + 守护日志 |
| `HEALTH_RETRY` | `10` | 健康自检重试次数 |
| `HEALTH_INTERVAL` | `0.5` | 健康自检重试间隔（秒） |
| `SUPERVISE_PY` | `./supervise.py` | 守护脚本路径 |
| `RESTART_INTERVAL` | `0.5` | 后端被杀后，守护重启前的等待秒数 |

执行流程（9 步，可重复执行）：

1. 解析并校验端口（纯数字、1–65535）；
2. 前置检查 `python3`、`curl` 是否存在；
3. 部署静态内容：把**仓库里的 `index.html`** 拷到 `$DOCROOT`，并写入 `/healthz`；
4. 清理文档根里被整目录 rsync 带进来的源码/文档（`deploy.sh`、`verify.sh`、`supervise.py`、`README.md`、验证报告），防止被 HTTP 直接下载；
5. 幂等停止旧守护与旧服务：只停命令行为 `http.server` 的进程（防 PID 复用误杀），并等待退出；
6. 端口占用检查：先 TCP 探测、再试 bind，并等端口释放；
7. 启动守护 `supervise.py`，由它拉起 `python3 -m http.server` 并写服务 PID；
8. 健康自检（带重试）→ 校验响应体 → 校验首页；
9. 失败则回滚（停守护 + 停服务）并 `exit 1`；成功打印状态与 HAProxy 对应配置。

退出码：`0` 部署成功且 `/healthz` 通过、`status` 表示健康；`1` 参数错误、端口占用、健康自检失败、`status` 发现异常。

### 2.1 守护机制（对应 D2，报告 4 §2.2）

```
deploy.sh  ──启动──►  supervise.py（守护）  ──拉起──►  python3 -m http.server :8081
                          │ 每 0.2s 检查子进程
                          ├─ 子进程退出（kill / kill -9 / 崩溃）→ 0.5s 后重启，日志记一行
                          └─ 旗标文件被删除 / 收到 SIGTERM → 停子进程 → 自己退出（不留孤儿）
```

恢复时间的构成（与报告 F2「恢复 4 秒」的口径对齐）：

| 阶段 | 耗时 | 说明 |
|---|---|---|
| 后端进程重启 | **≈0.7s**（实测 0.88s） | 守护 0.5s 重启间隔 + 0.2s 轮询粒度 |
| HAProxy 重新标记 UP | **≈4s** | `rise 2 × inter 2s`，这就是 F2 记录的 4 秒 |
| 二者之和 | ≈4.7s | 与报告「恢复耗时 4 秒」的同一量级，来源可解释 |

停止顺序很关键：`stop` 会**先删旗标、再停守护、最后停服务**，否则守护会把刚停掉的服务立刻拉起来。

## 3. `/healthz` 接口规范

| 项 | 约定值 |
|---|---|
| 方法 | `GET`（`HEAD` 亦可，`python3 -m http.server` 天然支持） |
| 路径 | `/healthz`（无扩展名，**不要**写成 `/healthz.html` 或 `/health`） |
| 成功状态码 | `200` |
| 响应体 | `{"status":"ok"}`（16 字节，含行尾换行） |
| 失败语义 | 服务不可用时连接被拒（无响应），由 HAProxy 记为一次 check 失败 |
| HAProxy 判定 | `inter 2s`、`fall 3`（连续 3 次失败摘除，≈6s）、`rise 2`（连续 2 次成功加回，≈4s） |

实测响应头（2026-12-08，Python 3.12 内置 `http.server`）：

```
HTTP/1.0 200 OK
Server: SimpleHTTP/0.6 Python/3.12.0
Content-type: application/octet-stream
Content-Length: 16

{"status":"ok"}
```

> ⚠️ **已知且已登记的偏差（D5）**：`Content-type` 实际是 `application/octet-stream`，不是 `application/json`。
> 原因是 `python3 -m http.server` 按文件扩展名推断 MIME，`healthz` 无扩展名即落到默认值。
> 状态码与响应体完全符合约定，HAProxy 的 `option httpchk` 只校验状态码，因此**不影响摘除/加回逻辑**；
> 若有下游按 `Content-Type: application/json` 严格解析，需改为自定义 Python 处理器（当前未实施）。

验证命令：

```bash
# 状态码 + 响应体
curl -i http://127.0.0.1:8081/healthz

# 只要状态码（脚本自检用的写法）
curl -s -o /dev/null -w '%{http_code}\n' http://127.0.0.1:8081/healthz

# HAProxy 同款请求（HTTP/1.0、无 Host 头）
curl -i --http1.0 -H 'Host:' http://127.0.0.1:8081/healthz

# 从负载节点验证（等价于 HAProxy 视角）
curl -s http://192.168.10.13:8081/healthz
```

## 4. 验证记录（2026-12-08）

### 4.1 服务契约与接口（V1–V8，本机 Windows 等价复现）

**验证环境说明（重要）**：本节在 Windows 开发机上完成，本机没有 Linux/`bash`/`wsl`（`bash`、`wsl` 均返回 `E_ACCESSDENIED`），
因此**不是**在 Ubuntu 节点上执行 `./deploy.sh`，而是用与脚本部署/启动/自检完全相同的机制等价复现：
同一份 `index.html` + `healthz` 放进同类文档根，`python -m http.server 8081 --bind 0.0.0.0 --directory <docroot>` 启动，再用 `curl` 探测。
守护自愈见 4.2，Ubuntu 原生执行见 4.3。

| 编号 | 验证项 | 结果 |
|---|---|---|
| V1 | `GET /healthz` 状态码 | **200** |
| V2 | `GET /healthz` 响应体 | `{"status":"ok"}`，`Content-Length: 16` |
| V3 | HAProxy 同款请求（HTTP/1.0、无 Host 头） | **200**，响应体同上 |
| V4 | `GET /` 首页 | **200**，`text/html`，5234 字节（即仓库里那份完整页面） |
| V5 | 不存在的路径（对照组） | **404**（说明 200 不是"什么都返回 200"） |
| V6 | 连续 10 次探测 `/healthz` | 10/10 全 200（覆盖 `fall 3` 判定窗口） |
| V7 | 幂等重部署：停服 → 端口释放 → 重启 | 停服后 `curl` 退出码 7（连接被拒）、端口判定为"空闲"；重启后 V1/V4 再次通过 |
| V8 | 端口占用判定 | 服务在跑时判定"已占用"、空闲端口判定"空闲" |

V1–V3 原始输出：

```text
$ curl -s -i http://127.0.0.1:8081/healthz
HTTP/1.0 200 OK
Server: SimpleHTTP/0.6 Python/3.12.0
Content-type: application/octet-stream
Content-Length: 16

{"status":"ok"}

$ curl -s -i --http1.0 -H "Host:" http://127.0.0.1:8081/healthz
HTTP/1.0 200 OK
Server: SimpleHTTP/0.6 Python/3.12.0
Content-type: application/octet-stream
Content-Length: 16

{"status":"ok"}
```

V4–V6 原始输出：

```text
$ curl -s -o /dev/null -w "code=%{http_code} size=%{size_download} type=%{content_type}\n" http://127.0.0.1:8081/
code=200 size=5234 type=text/html

$ curl -s -o /dev/null -w "code=%{http_code}\n" http://127.0.0.1:8081/notexist
code=404

连续 10 次探测 /healthz：200 200 200 200 200 200 200 200 200 200
```

V7–V8 原始输出（幂等重部署、端口占用判定）：

```text
停服后：curl --max-time 3 http://127.0.0.1:8081/healthz  →  code=000（curl 退出码 7，连接被拒）
端口判定（服务在跑）：exit=0 = 被占用        端口判定（空闲端口）：exit=1 = 空闲
第二次部署后连续 10 次探测 /healthz：200 ×10
```

### 4.2 守护自愈实测（V9–V11，2026-12-08，本机 Windows）

守护进程 `supervise.py` 是用 Python 写的，所以**自愈逻辑可以在本机真实执行**（不是静态审查）：

```text
[09:31:59] [守护] 启动：端口 8081，文档根 ...\www，重启间隔 0.5s
[09:31:59] [守护] 服务已启动 PID 31440（端口 8081）

（故障注入：Stop-Process -Force 强杀 PID 31440，等价于 pkill -f http.server / kill -9）

[09:32:10] [守护] 检测到服务 PID 31440 退出（returncode=4294967295），0.5 秒后重启
[09:32:10] [守护] 服务已启动 PID 30436（端口 8081）

（恢复耗时实测 0.88 秒，PID 31440 → 30436，守护进程存活，/healthz 重新 200）

（模拟 ./deploy.sh stop：删除旗标文件）

[09:32:17] [守护] 旗标文件已删除，停止服务并退出
[09:32:17] [守护] 已停止服务 PID 30436
[09:32:17] [守护] 守护退出（本次共重启 1 次）
```

| 编号 | 验证项 | 结果 |
|---|---|---|
| V9 | 强杀服务进程后是否自动拉起 | **是**，0.88 秒后 `/healthz` 恢复 200，PID 由 31440 变为 30436 |
| V10 | 守护进程自身是否存活 | **是**（强杀的是子进程，守护 PID 30248 一直在） |
| V11 | 停止是否干净（不留孤儿进程） | **是**，删除旗标后守护停子进程并退出，端口释放、`srv.pid` 已清理 |

> 说明：`returncode` 的含义是"子进程退出状态"。Ubuntu 实机实测为 **`-9`**（Python 直接给出信号编号，即被 SIGKILL 杀死）；Windows 上是 `4294967295`（即 -1）。两者语义一致，都是"被强杀"。

### 4.3 Ubuntu 实机验证（2026-12-08，已通过 ）

**环境**：Ubuntu 24.04.4 LTS（`Linux 7.0.0-38-generic x86_64`）、bash 5.2.21、Python 3.12.3、curl 8.5.0，主机 `zh-VirtualBox`；
文档根 `~/backend-a-verify/www`、端口 8081；**全程不需要 sudo**。

**结果**：`PASS=12  FAIL=0  SKIP=1`（SKIP 是可选的第 7 节 HAProxy 验证）。

| 编号 | 验证项 | Ubuntu 实测结果 |
|---|---|---|
| V12 | 原生执行 `bash deploy.sh 8081` | **退出码 0**，守护 PID 3740，1 秒内健康自检 200 |
| V13 | `GET /healthz` | **200**，`{"status":"ok"}`，`Content-Length: 16` |
| V14 | HAProxy 同款请求（HTTP/1.0、无 Host 头） | **200**，响应体同上 |
| V15 | `GET /` 首页 | **200**，5234 字节 |
| V16 | 对照组 `GET /notexist` | **404** |
| V17 | 幂等重部署 | 服务 PID 3747 → 3836，`/healthz` 仍 200 |
| V18 | **守护自愈**：`kill -9` 服务进程 | **0.843 秒**恢复 200，PID 3836 → 3895，守护 PID 3829 存活 |
| V19 | `--no-watch` 对照 | 强杀后 `/healthz` 无响应（curl 000），**不会**自愈 |
| V20 | `./deploy.sh status` | 守护/服务/健康三项正常，退出码 0 |
| V21 | `./deploy.sh stop` | 残留 `http.server` 进程 **0**，`/healthz` 不再 200 |

关键原始日志（Ubuntu 上真实输出，报告文件：`~/backend-a/verify-report-20261208-094155.log`）：

```text
[09:41:56] 守护进程已启动（PID 3740，重启间隔 0.5s）
[09:41:56] 健康自检通过：GET /healthz -> 200 {"status":"ok"}
[09:41:56] 页面自检通过：GET / -> 200

[09:41:58] [守护] 检测到服务 PID 3836 退出（returncode=-9），0.5 秒后重启
[09:41:58] [守护] 服务已启动 PID 3895（端口 8081）
恢复耗时：0.84 秒（毫秒级实测 843ms）

（--no-watch 对照）
[PASS] 无守护模式对照  强杀后 /healthz 未恢复（000），证明守护确实是自愈来源

[09:42:03] 停止守护 PID 3991
[09:42:03] 已停止 backend-a（守护 + 服务）
残留 http.server 进程数：0，停止后 healthz：000
```

**对报告的意义**：报告 4 §2.2 的 F2「停一个后端 → 恢复 4 秒」现在有可解释、可复现的构成——
后端被守护在 **0.84s** 内拉起，再加 HAProxy `rise 2 × inter 2s ≈ 4s`，与 4 秒同量级；
`--no-watch` 对照则坐实了"后端自己回来"这半程确实来自部署脚本的守护进程，而不是别的机制。

**可选补做**（属钟艺丹的负载层范围）：`bash verify.sh --with-haproxy` 会额外采样 `fall 3` 窗口内的 502→503 变化、以及 `rise 2` 的加回耗时，需要先 `sudo apt install -y haproxy socat`。

> 注：跑完之后修了 `verify.sh` 的一处小瑕疵（第 6 节原先会把 `status` 执行两次、日志重复一遍），重跑不会再重复。

## 5. 与工程文档不一致之处的处理状态

编号与动工前的报告一致（详细描述见提交说明）：

| 编号 | 问题 | 处理 |
|---|---|---|
| D1 | 原 `deploy.sh` 用 heredoc 把 `index.html` 覆盖成 3 行极简页，仓库里那份完整页面永远不会被部署 | **已修**：脚本改为拷贝 `$SCRIPT_DIR/index.html`，仅在文件缺失时用兜底页 |
| D2 | 报告 4 §2.2 称"后端 A 由部署脚本的守护进程自动重启"，但原脚本用 `nohup` 启动、**没有任何守护**，进程被杀即服务消失 | **已修**：新增 `supervise.py` 守护进程，`deploy.sh` 默认带守护启动；本机实测强杀后 **0.88s** 自动拉起（见 4.2）。恢复时间的口径已对齐：后端 ≈0.7s + `rise 2`≈4s |
| D3 | 报告 3 §3 的 `rsync -avz backend-a/ root@192.168.10.13:/var/www/html/` 会把 `deploy.sh` 一并同步进文档根，`http://192.168.10.13:8081/deploy.sh` 可被直接下载 | **代码侧已加固**：`DOCROOT` 与源码目录分离，且 `deploy.sh` 每次部署会主动删除文档根里的 `deploy.sh`/`verify.sh`/`supervise.py`/`README.md`/验证报告；**报告 3 §3 那一行命令仍建议由文档负责人改成第 7 节的写法**（属报告范围，我未改他人文档） |
| D4 | 后端 A/B 原脚本共用 `DOCROOT=/var/www/html`，同机部署会互相覆盖 | **已修**（仅 A 侧）：`DOCROOT` 默认改为 `/var/www/backend-a`；B 侧归属梁隽维，未改动 |
| D5 | `/healthz` 的 `Content-Type` 是 `application/octet-stream` 而非 `application/json` | **已登记**（见第 3 节），未改实现 |
| D6 | 原脚本为 CRLF 换行，Ubuntu 上执行会报 `bad interpreter` | **已修**：本次重写为纯 LF |
| D9 | 页面硬编码"监听端口 8081"，脚本参数化端口后显示会不一致 | **已修**：页面改为按 `window.location.port` 动态显示 |

## 6. 运维提示

```bash
# 看服务与守护日志（守护的重启记录也在这里）
tail -f /tmp/backend-a.log

# 看谁在监听（现代写法）
ss -ltnp | grep :8081

# 查看状态 / 停止 / 重启
./deploy.sh status
./deploy.sh stop
./deploy.sh restart

# 只想知道健康与否
curl -s http://127.0.0.1:8081/healthz
```

注意事项：

- `deploy.sh` 需要 **`python3`** 与 **`curl`**，Ubuntu 上：`sudo apt install -y python3 curl`；
- 端口被占用时脚本会直接报错退出，不会静默抢端口；排查用 `ss -ltnp | grep :<端口>`；
- **停止务必用 `./deploy.sh stop`**：直接 `kill <服务PID>` 会被守护在 0.5 秒内重新拉起（这是预期行为）；
- 页面通过 `fetch('/healthz')` 相对路径探测，直连 `:8081` 与经 VIP:80 访问都能工作（经 VIP 时该请求会被 HAProxy 轮询到 A 或 B 任一个后端，属正常现象）。

## 7. 下发到节点的正确方式（D3 修正）

**根源**：报告 3 §3 的 `rsync -avz backend-a/ root@192.168.10.13:/var/www/html/` 把整个源码目录同步进**文档根**，于是 `deploy.sh`、`README.md` 会变成可被 `http://192.168.10.13:8081/deploy.sh` 直接下载的文件。

推荐做法（三种，任选其一，推荐第 1 种）：

```bash
# ① 只下发运行内容：在节点上执行部署脚本，由脚本自己把页面放进文档根
rsync -avz backend-a/ root@192.168.10.13:~/ha-web-cluster/backend-a/
ssh root@192.168.10.13 'cd ~/ha-web-cluster/backend-a && bash deploy.sh 8081'

# ② 真要往文档根 rsync，就排除源码与文档
rsync -avz --exclude 'deploy.sh' --exclude 'supervise.py' --exclude 'verify.sh' \
      --exclude 'README.md' --exclude 'verify-report-*.log' \
      backend-a/index.html root@192.168.10.13:/var/www/backend-a/

# ③ 直接 scp 两个运行文件
scp backend-a/index.html root@192.168.10.13:/var/www/backend-a/index.html
ssh root@192.168.10.13 'printf %s\\n "{\"status\":\"ok\"}" > /var/www/backend-a/healthz'
```

兜底保护：即使有人用旧命令把整个目录推进了文档根，**下一次执行 `deploy.sh` 时会自动删除**文档根里的 `deploy.sh`、`verify.sh`、`supervise.py`、`README.md` 与 `verify-report-*.log`，并打印一行提示。


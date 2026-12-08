# 变更记录

| 日期 | 变更内容 | 操作人 |
|---|---|---|
| 2026-11-25 | 初始化仓库，确定六人分工与目录结构 | 万清心 |
| 2026-11-27 | 冻结集成约定：VIP 192.168.10.100、后端 8081/8082、健康检查 /healthz | 全组 |
| 2026-11-29 | 完成 Keepalived 主备配置与 VIP 漂移验证 | 万清心 |
| 2026-11-30 | 完成 HAProxy 负载均衡与健康检查联调 | 钟艺丹 |
| 2026-12-01 | 完成四类故障注入演练，产出恢复时间数据表 | 黄烨 |
| 2026-12-08 | 完成后端 A 部署脚本（`./deploy.sh [端口]` 参数化、默认 8081）与 `/healthz` 健康自检：实测 `GET /healthz` 连续 10 次均返回 200 且响应体为 `{"status":"ok"}`，首页 200；同时文档根改为 `/var/www/backend-a`（不再与后端 B 共用 `/var/www/html`）、改为部署仓库内完整 `index.html`、脚本转 LF 换行，产出 `backend-a/README.md` 健康检查接口文档与验证记录 | 郑涵 |
| 2026-12-08 | 后端 A 补充：新增 `supervise.py` 守护进程（后端进程被 kill -9 后实测 0.88 秒自动拉起，使报告 4 §2.2「由部署脚本的守护进程自动重启」成立），`deploy.sh` 增加 `stop`/`status`/`restart`/`--no-watch`；文档根加固（部署时自动清理被整目录 rsync 带进去的 `deploy.sh`/`verify.sh`/`supervise.py`/`README.md`，避免被 HTTP 直接下载）；新增 `verify.sh` 实机验证脚本，可在 Ubuntu 节点一键产出验证报告 | 郑涵 |
| 2026-12-08 | 后端 A 在 Ubuntu 24.04.4 LTS 实机验证通过（`PASS=12 FAIL=0 SKIP=1`）：`bash deploy.sh 8081` 原生执行退出码 0、`GET /healthz` 返回 200 且响应体为 `{"status":"ok"}`、幂等重部署 PID 更换后仍 200、`kill -9` 服务进程后 **0.843 秒**被守护自动拉起、`--no-watch` 对照确认无守护时不会自愈、`stop` 后残留进程为 0；实测数据已回填 `backend-a/README.md` §4.3 | 郑涵 |

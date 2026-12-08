# 高可用 Web 服务集群与故障注入演练

课程：小组实验一 · 高可用 Web 服务集群与故障注入演练
语言：markdown ｜ 难度：4★ ｜ 步骤：5

## 目录结构

- keepalived/：Keepalived 主备配置（VIP 192.168.10.100，主备 100/90）
- haproxy/：HAProxy 负载均衡配置（监听 80，分发到 8081/8082）
- backend-a/：后端 A 部署脚本与页面（端口 8081）
- backend-b/：后端 B 部署脚本与页面（端口 8082）
- bench/：压测与故障注入脚本
- docs/：故障演练数据表、变更记录、例会纪要

## 集成约定

- VIP：192.168.10.100/24
- 后端端口：8081（A）、8082（B）
- 健康检查：GET /healthz，inter 2s，fall 3，rise 2
- 错误码：200 正常、502 后端全宕、503 摘除暂态、504 超时

后端部署方式和本地 A/B 验证步骤见 [docs/backend-deployment.md](docs/backend-deployment.md)。

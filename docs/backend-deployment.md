# 后端 A/B 部署与验证

后端 A、B 可部署在两台主机，也可先在同一台 Linux 主机上用不同端口验证。每个脚本默认使用独立目录、PID 文件和日志文件：

| 服务 | 默认端口 | 内容目录 | PID 文件 | 日志文件 |
|---|---:|---|---|---|
| A | 8081 | `/var/www/backend-a` | `/tmp/backend-a.pid` | `/tmp/backend-a.log` |
| B | 8082 | `/var/www/backend-b` | `/tmp/backend-b.pid` | `/tmp/backend-b.log` |

## 两台虚拟机部署

将仓库中的 `backend-a/` 放到 A 所在 VM，将 `backend-b/` 放到 B 所在 VM。Ubuntu 24.04 安装依赖后，在各自仓库目录运行：

```bash
sudo apt update
sudo apt install -y python3 curl
sudo bash backend-a/deploy.sh
```

B 节点对应运行：

```bash
sudo bash backend-b/deploy.sh
```

脚本会部署仓库里的完整页面，并启动监听所有网卡的 HTTP 服务。默认端口保持 A=`8081`、B=`8082`，也可通过第一个参数覆盖。

## 同一台主机验证

```bash
sudo bash backend-a/deploy.sh
sudo bash backend-b/deploy.sh
curl --fail http://127.0.0.1:8081/
curl --fail http://127.0.0.1:8082/
curl --fail http://127.0.0.1:8081/healthz
curl --fail http://127.0.0.1:8082/healthz
```

两个健康接口都应返回 HTTP 200 和 `{"status":"ok"}`。A/B 页面显示各自节点标识；健康接口正文保持一致。

本地自动检查使用临时目录和空闲端口，不覆盖默认部署目录：

```bash
bash tests/backend-deploy-smoke.sh
```

## 注意

- 不要给 A、B 指定相同的内容目录、PID 文件或日志文件。
- 同机运行时，停掉 A 不代表 B 也停止；两个服务分别管理。
- 集群部署前，应在 `haproxy/haproxy.cfg` 中把后端地址改成两台 VM 的实际 IP。`192.168.10.13` 和 `192.168.10.14` 是仓库旧示例地址。
- 本地通过 A/B 健康检查只能验证应用层服务。VIP 漂移和整台 VM 故障切换需要两台 VM 的网络配置完成后单独验证。

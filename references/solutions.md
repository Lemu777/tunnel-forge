# tunnel-forge 方案细则

## 方案对比

| 维度 | bore | cloudflared | rathole | frp | tailscale |
| --- | --- | --- | --- | --- | --- |
| 语言/体积 | Rust 单二进制 ~3MB | Go ~50MB | Rust ~3MB | Go ~12MB×2 | 客户端开源 |
| 需公网VPS | 否(公共服务) | 否 | 是 | 是 | 否 |
| 需域名 | 否 | 是(CF) | 可选 | 可选 | 否 |
| 免注册 | 是 | 需CF账号 | 是 | 是 | 需账号 |
| 流量路径 | 第三方中继 | CF 边缘 | 自有VPS | 自有VPS | P2P/DERP |
| 适用 | 临时调试 | 长期HTTP(S) | 长期低资源 | 长期全协议 | 异地组网 |
| TCP/UDP | TCP | HTTP(S)/TCP | TCP/UDP | TCP/UDP | 全部 |## 配置字段速查

### rathole（v0.5，服务为 map：`[server.services.<名>]`）

```toml
[server]
bind_addr = "0.0.0.0:<控制端口>"      # 客户端握手通道
default_token = "<令牌>"              # 两端必须一致

[server.services.main]
bind_addr = "0.0.0.0:<公网暴露端口>"  # 每服务一个

[client]
remote_addr = "<VPS>:<控制端口>"
default_token = "<令牌>"

[client.services.main]
local_addr = "127.0.0.1:<本地服务端口>"
```

注意：services 是 **map** 不是 `[[array]]`——写成 `[[server.services]]` 会报
`invalid type: sequence, expected a map`（本 skill 的 gen 已按 map 生成并实测）。

### frp（≥0.52 TOML；frps/frpc 分体二进制，`-c` 指定配置）

```toml
# server.toml (frps -c)
bindPort = <控制端口>
[auth]
token = "<令牌>"

# client.toml (frpc -c)
serverAddr = "<VPS>"
serverPort = <控制端口>
[auth]
token = "<令牌>"
[[proxies]]
name = "main"
type = "tcp"
localIP = "127.0.0.1"
localPort = <本地服务端口>
remotePort = <公网暴露端口>
```

坑：frpc 会读 `http_proxy/https_proxy` 环境变量经代理拨号 → 对内网/VPS 直连场景
报 403/refused。`tunnel.sh` 的 run_daemon 已统一剥离代理 env；手动运行时注意 `env -u`。

### cloudflared（需先 `tunnel login`）

```yaml
# tunnel_state/<名>.yml
tunnel: <uuid>                        # tunnel create 输出解析
credentials-file: ~/.cloudflared/<uuid>.json
ingress:
  - hostname: <名>.<域名>
    service: http://localhost:<本地端口>
  - service: http_status:404          # 兜底规则必须有
```

流程：`tunnel create <名>` → `tunnel route dns <名> <名>` → `tunnel --config ... run <名>`。
自定义域名：`route dns` 换成 CNAME `<uuid>.cfargotunnel.com`。

### bore（v0.6）

```
bore server [--min-port 1024 --max-port 65535]   # 中继端
bore local <本地端口> --to <服务器> [--port <指定远端端口>|--port 0 自选]
```

公共服务 bore.pub 仅调试用，无 SLA；生产自建 `bore server` 于 VPS。

## 安全加_HARDENING

1. **frp/rathole 上 TLS**：rathole `[server] tls=true`（自签）+ client 同开；frp
   `transport.tls.enable = true`。
2. **来源限制**：VPS 防火墙（ufw/安全组）只放行控制端口+业务端口；cloudflared 源站
   天然不暴露 IP，再加 CF Access 做身份门槛。
3. **token 轮换**：`gen` 每次随机生成 24 字节；泄漏后重跑 gen 两端同步换。
4. **webhook 调试**：临时用 bore 时记得用完即杀（`tunnel.sh status` 可查 pid）。

## 选型歧义消解

- 「有域名也有 VPS」→ 默认 rathole；若要 HTTP 层特性(CF 缓存/Access/WAF) → cloudflared。
- 「只临时给同事看个 demo」→ bore 一行命令，别搭长期隧道。
- 「两端都是自己的机器且不需要公网入口」→ tailscale，别穿透。
- 「VPS 内存 <512MB 且多隧道」→ rathole（Rust 单二进制，资源占用低于 Go 系方案）。

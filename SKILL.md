---
name: tunnel-forge
description: "内网穿透一键搭建：probe 探测环境 → 决策树选型（cloudflared/rathole/frp/bore/tailscale）→ 生成配置并启动 → verify 端到端验证公网可达。覆盖临时调试、长期稳定、异地组网三类需求，每条路径给出安全红线。何时用：把内网/本机服务暴露公网、远程调试 webhook、异地访问 NAS/家庭服务、VPS 中继搭建、Cloudflare Tunnel 配置。触发词：内网穿透、frp、rathole、cloudflared、ngrok、bore、tailscale、把本地服务暴露公网、远程访问内网、隧道。"
display_name: "tunnel-forge"
visibility: "public"
author: "Lemu777"
homepage: "https://github.com/Lemu777/tunnel-forge"
repository: "https://github.com/Lemu777/tunnel-forge"
version: "1.0.0"
---

# tunnel-forge · 内网穿透一键搭建

> **本质**：穿透 = 找一台双方都可达的机器做中继（或借助打洞/组网直连）。选型只由 4 个事实决定：临时还是长期、有无域名+CF、有无公网 VPS、流量能否过第三方。
> **铁则**：没跑过 `verify` 的隧道不算搭好。配置里的 token/密钥不进 git。

## TL;DR — 30 秒上手

```
① probe      → scripts/tunnel.sh probe（输出环境 JSON，确定选型事实）
② 决策树选型 → 见下表，一行命令出方案
③ 启动       → server / client / cf 子命令生成配置并拉起进程
④ verify     → scripts/tunnel.sh verify <公网URL>（exit 0 才算完成）
```

## 决策树（4 问定方案）

| 场景 | 前提 | 首选 | 备选 | 一句话理由 |
| --- | --- | --- | --- | --- |
| 临时调试几分钟 | 无域名无VPS | `bore` | ngrok（需注册限速） | 开源单二进制，公共服务器免装即用 |
| 长期稳定入口 | 有域名+Cloudflare | `cloudflared` | — | 免费、不暴露源 IP、无需 VPS |
| 长期稳定入口 | 有公网 VPS（+域名） | `rathole` | `frp` | rathole 单二进制低内存；frp 生态文档最全 |
| 异地互访（不公开） | 两端可装客户端 | `tailscale` | wireguard 裸配 | 组网直连，不经公网入口 |

**换首选的理由模板**：流量大且 VPS 带宽好 → rathole/frp；要 TCP+UDP+多协议统一管理 → frp；CF 域名已有但嫌 cloudflared 黑盒 → rathole + VPS。

## 快速路径

### A. bore（临时调试，最快）

```bash
# 内网机器（无需配置文件）
bore local 3000 --to bore.pub --port 0
# 输出形如: forward traffic from bore.pub:41234
# verify:
scripts/tunnel.sh verify http://bore.pub:41234
```

### B. cloudflared（长期，有 CF 域名）

```bash
cloudflared tunnel login                    # 浏览器授权一次
scripts/tunnel.sh cf mytunnel 3000 nas.example.com   # 创建+DNS 路由+运行三合一
#   三个参数: 隧道名  本地端口  完整域名(CF 已托管的 zone 下)
# 产物: https://nas.example.com → localhost:3000
scripts/tunnel.sh verify https://nas.example.com
```

### C. rathole（长期，VPS 中继，推荐默认）

```bash
# 内网端：一条命令生成两端配置（token 随机，只落 tunnel_state/）
scripts/tunnel.sh gen rathole 1.2.3.4 2333 3000 8000
#   server_host=1.2.3.4 控制端口=2333 本地服务=3000 公网暴露=8000
scp tunnel_state/server.toml root@1.2.3.4:~/          # 只拷 server.toml
# VPS 上
scripts/tunnel.sh server rathole ~/server.toml
# 内网端
scripts/tunnel.sh client rathole
scripts/tunnel.sh verify http://1.2.3.4:8000
```

### D. frp（同 C 场景，生态优先时）

```bash
# 内网端
scripts/tunnel.sh gen frp 1.2.3.4 7000 3000 8000      # 生成 frps.toml/frpc.toml 同结构
scp tunnel_state/server.toml root@1.2.3.4:~/
# VPS 上
scripts/tunnel.sh server frp ~/server.toml
# 内网端
scripts/tunnel.sh client frp
scripts/tunnel.sh verify http://1.2.3.4:8000
```

### E. tailscale（组网互访）

```bash
tailscale up                                # 两端各自登录同一账号
tailscale ip -4                             # 取 100.x 地址互访
# 端口默认全通；要收敛用 tailscale serve / ACL
```

## 安装（缺工具时）

```bash
scripts/tunnel.sh install rathole|frp|cloudflared|bore
# 下载官方 release 单二进制 → ~/.local/bin，先探测 arch，校验可执行后落盘
```

## 安全红线（任何路径都适用）

1. **管理端口不出网**：rathole/frp 只暴露 server 监听端口与业务端口；SSH/面板端口绝不加进隧道。
2. **token 不进 git**：配置生成含随机 token；仓库里只留 `*.toml.example`，真实配置写 `tunnel_state/`（.gitignore）。
3. **默认拒绝**：公网暴露的端口加来源限制（防火墙/CF Access），不要裸奔到 0.0.0.0。
4. **verify 才算完**：`verify <URL>` 通过（HTTP 2xx/3xx；可选第二参数校验响应含期望串）才算交付；只看到进程起来不算。verify 会跟随重定向，把它当"可达性判定"用，不要对不信任的 URL 使用。

## 常见故障速查

| 症状 | 先查 | 再查 |
| --- | --- | --- |
| verify 超时 | 本地服务活着吗 `curl 127.0.0.1:3000` | 防火墙放行了公网端口吗 |
| rathole/frp 连不上 | token 两端一致吗 | VPS 安全组放行监听端口了吗 |
| cloudflared 5xx | tunnel 状态 `cloudflared tunnel info` | ingress 的 service 写对了吗 |
| bore 拒绝连接 | 公共服务器可用性 | `--port 0` 让它自选了哪个端口 |

细则与完整配置字段见 `references/solutions.md`。

## 资源索引

| 文件 | 用途 | 何时读 |
| --- | --- | --- |
| `references/solutions.md` | 各方案架构、完整配置字段、性能与安全对比 | 选型犹豫或需要高级配置时 |
| `scripts/tunnel.sh` | probe/install/gen/server/client/cf/verify/status 八个子命令 | 每一步都跑它 |
| `test-prompts.json` | 典型测试 prompt | 验证 skill 是否生效 |

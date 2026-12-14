# tunnel-forge

内网穿透一键搭建 skill：探测环境 → 决策树选型 → 生成配置并启动 → 端到端验证。

## 为什么

内网穿透的教程都在教"某个工具怎么装"，但真正的难点是**选型**：临时调试选 bore、长期入口选 cloudflared/rathole、组网选 tailscale——选错了就要返工。本 skill 把选型压缩成 4 问决策树，把搭建压缩成 8 个子命令，把"完成"定义为 `verify` 通过。

## 快速使用

```bash
scripts/tunnel.sh probe                          # 探测环境
scripts/tunnel.sh gen rathole 1.2.3.4 2333 3000 8000   # 生成两端配置(含随机token)
scripts/tunnel.sh install rathole                # 装二进制(官方release)
scripts/tunnel.sh server rathole ~/server.toml   # VPS 端拉起
scripts/tunnel.sh client rathole                 # 内网端拉起
scripts/tunnel.sh verify http://1.2.3.4:8000     # 端到端验证,exit 0 才算完成
```

## 实测记录

三个方案均在沙箱内用官方 release 二进制跑通端到端（本地 HTTP 服务 → 隧道 → 公网端口 200）：

| 方案 | 结果 | 关键修复 |
| --- | --- | --- |
| rathole v0.5 | E2E PASS | services 是 map 非 `[[array]]` |
| frp 0.6x | E2E PASS | frpc 读代理 env 致 403，run_daemon 剥离之 |
| bore v0.6 | E2E PASS | `--port 0` 由中继自选；要固定端口可显式 `--port N` 便于 verify |

## 安全红线

1. 管理端口(SSH/面板)绝不进隧道
2. token 只落 `tunnel_state/`（自动 gitignore），不进 git
3. 公网端口加来源限制
4. `verify` 不过不算搭好

## 文件

- `SKILL.md` — 决策树 + 各方案快速路径 + 故障速查
- `references/solutions.md` — 方案对比、配置字段速查、加固清单
- `scripts/tunnel.sh` — probe/install/gen/server/client/cf/verify/status
- `test-prompts.json` — 5 条典型场景测试

## License

MIT

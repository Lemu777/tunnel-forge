#!/usr/bin/env bash
# tunnel-forge: 内网穿透一键搭建
# 子命令: probe | install | gen | server | client | cf | verify | status
set -euo pipefail

STATE_DIR="${TUNNEL_STATE:-$PWD/tunnel_state}"
BIN_DIR="${TUNNEL_BIN:-$HOME/.local/bin}"

die() { echo "FATAL: $*" >&2; exit 2; }
need() { command -v "$1" >/dev/null 2>&1 || die "缺少依赖: $1"; }

os_arch() {
  local os arch
  os="$(uname -s)"; arch="$(uname -m)"
  case "$arch" in x86_64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; esac
  echo "$os $arch"
}

# ---------- probe ----------
probe() {
  local os arch root net=false
  read -r os arch <<<"$(os_arch)"
  [ "$(id -u)" = 0 ] && root=true || root=false
  curl -m 5 -sf -o /dev/null https://api.github.com/rate_limit >/dev/null 2>&1 && net=true
  local tools="{}"
  for t in bore rathole frp frps frpc cloudflared tailscale curl; do
    if command -v "$t" >/dev/null 2>&1; then
      tools="$(printf '%s' "$tools" | jq --arg t "$t" '. + {($t): true}' 2>/dev/null || echo "$tools")"
    fi
  done
  cat <<EOF
{"os":"$os","arch":"$arch","root":$root,"net_out":$net,"tools":$tools,"state_dir":"$STATE_DIR","bin_dir":"$BIN_DIR"}
EOF
}

# ---------- install ----------
install_tool() {
  [ $# -eq 1 ] || die "用法: install <bore|rathole|frp|cloudflared>"
  local tool="$1"
  need curl; need jq
  command -v unzip >/dev/null 2>&1 || true  # zip 资产才需要,缺失时仅 zip 路径失败
  local repo asset_re
  case "$tool" in
    bore)        repo=ekzhang/bore;                asset_re='(x86_64|amd64).*linux.*(musl|gnu)\.(tar\.gz|tar\.xz|tgz)$' ;;
    rathole)     repo=rapiz1/rathole;              asset_re='(x86_64|amd64).*linux.*\.(zip|tar\.gz)$' ;;
    frp)         repo=fatedier/frp;                asset_re='linux_(amd64|x86_64)\.tar\.gz$' ;;
    cloudflared) repo=cloudflare/cloudflared;      asset_re='linux-(amd64|x86_64)$' ;;
    *) die "未知工具: $tool" ;;
  esac
  mkdir -p "$BIN_DIR" /tmp/tf-install && local tmp=/tmp/tf-install
  local auth=()
  [ -n "${GH_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GH_TOKEN")
  local os arch arch_re
  read -r os arch <<<"$(os_arch)"
  case "$arch" in amd64) arch_re='x86_64|amd64' ;; arm64) arch_re='aarch64|arm64' ;; *) arch_re='.*' ;; esac
  local urls url
  urls="$(curl -m 30 -sfL "${auth[@]+${auth[@]}}" "https://api.github.com/repos/$repo/releases/latest" \
    | jq -r '.assets[].browser_download_url' | grep -E "$asset_re" | grep -Ei "$arch_re" | head -3 || true)"
  [ -n "$urls" ] || die "未匹配到 $tool 的 release 资产(检查网络/正则 $asset_re/$arch_re；若 API 限流 403，export GH_TOKEN=<pat> 后重试)"
  for url in $urls; do
    local fname
    fname="$tmp/$(basename "$url")"
    curl -m 300 -sfL "$url" -o "$fname" || { echo "下载失败 $url，试下一个"; continue; }
    if [ "$tool" = frp ]; then
      local d="$tmp/extract-frp"; rm -rf "$d"; mkdir -p "$d"; tar -xzf "$fname" -C "$d"
      local ok=1 b
      for b in "$d"/frp*/frps "$d"/frp*/frpc; do
        [ -f "$b" ] || { ok=0; continue; }; install_bin "$(basename "$b")" "$b"
      done
      [ "$ok" = 1 ] && return 0
      continue
    fi
    local exe
    exe="$(extract_and_find "$tool" "$fname")" && { install_bin "$tool" "$exe"; return 0; }
  done
  die "$tool 安装失败"
}

extract_and_find() {
  local tool="$1" f="$2" d
  d="$tmp/extract"; rm -rf "$d"; mkdir -p "$d"
  case "$f" in
    *.tar.gz|*.tgz) tar -xzf "$f" -C "$d" ;;
    *.tar.xz)       tar -xJf "$f" -C "$d" ;;
    *.zip)          unzip -oq "$f" -d "$d" ;;
    *)              cp "$f" "$d/" ;;
  esac
  local hit
  hit="$(find "$d" -type f -name "$tool*" 2>/dev/null | head -1)"
  [ -n "$hit" ] || return 1
  echo "$hit"
}

install_bin() {
  local name="$1" exe="$2"
  chmod +x "$exe"; mv -f "$exe" "$BIN_DIR/$name"
  "$BIN_DIR/$name" --version >/dev/null 2>&1 \
    || echo "警告: $BIN_DIR/$name 执行 --version 失败,可能架构不匹配,请核对 $BIN_DIR/$name file 输出"
  echo "已安装: $BIN_DIR/$name"
}

# ---------- gen（生成两端配置，token 只落盘不进 git）----------
rand_token() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }

gen() {
  [ $# -eq 5 ] || die "用法: gen <rathole|frp> <server_host> <control_port> <local_port> <remote_port>"
  local tool="$1" host="$2" cport="$3" lport="$4" rport="$5" token
  [[ "$tool" == rathole || "$tool" == frp ]] || die "gen 仅支持 rathole|frp"
  mkdir -p "$STATE_DIR"; token="$(rand_token)"

  if [ "$tool" = rathole ]; then
    cat > "$STATE_DIR/server.toml" <<EOF
[server]
bind_addr = "0.0.0.0:$cport"
default_token = "$token"

[server.services.main]
bind_addr = "0.0.0.0:$rport"
EOF
    cat > "$STATE_DIR/client.toml" <<EOF
[client]
remote_addr = "$host:$cport"
default_token = "$token"

[client.services.main]
local_addr = "127.0.0.1:$lport"
EOF
  else
    cat > "$STATE_DIR/server.toml" <<EOF
bindPort = $cport

[auth]
token = "$token"
EOF
    cat > "$STATE_DIR/client.toml" <<EOF
serverAddr = "$host"
serverPort = $cport

[auth]
token = "$token"

[[proxies]]
name = "main"
type = "tcp"
localIP = "127.0.0.1"
localPort = $lport
remotePort = $rport
EOF
  fi
  echo "$token" > "$STATE_DIR/token"
  chmod 600 "$STATE_DIR"/token "$STATE_DIR"/*.toml
  if git rev-parse --git-dir >/dev/null 2>&1; then
    grep -qxF "$(basename "$STATE_DIR")/" .gitignore 2>/dev/null || echo "$(basename "$STATE_DIR")/" >> .gitignore
  fi
  echo "已生成: $STATE_DIR/server.toml(→拷到VPS) + $STATE_DIR/client.toml(留本机)  公网入口: $host:$rport"
  echo "下一步: ① scp $STATE_DIR/server.toml VPS:~/  ② VPS 上: $(basename "$0") server $tool ~/server.toml  ③ 本机: $(basename "$0") client $tool"
}

run_daemon() { # $1=tool $2=role(server|client) $3=config
  local tool="$1" role="$2" cfg="${3:-$STATE_DIR/$2.toml}" bin args
  case "$tool/$role" in
    rathole/*) bin=rathole;       args=("$cfg") ;;
    frp/server)   bin=frps;       args=(-c "$cfg") ;;
    frp/client)   bin=frpc;       args=(-c "$cfg") ;;
    *) die "run_daemon: 不支持 $tool/$role" ;;
  esac
  command -v "$bin" >/dev/null 2>&1 || "$0" install "$tool"
  [ -f "$cfg" ] || die "配置不存在: $cfg (先跑 gen)"
  mkdir -p "$STATE_DIR"
  # 隧道守护进程直连，剥离代理 env（frpc 会读 http_proxy 导致 403）
  env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    nohup "$bin" "${args[@]}" > "$STATE_DIR/$tool-$role.log" 2>&1 &
  echo $! > "$STATE_DIR/$tool-$role.pid"
  sleep 1; kill -0 "$(cat "$STATE_DIR/$tool-$role.pid")" 2>/dev/null \
    || die "$tool $role 启动失败，看日志: $STATE_DIR/$tool-$role.log"
  echo "$tool $role 已启动 pid=$(cat "$STATE_DIR/$tool-$role.pid") log=$STATE_DIR/$tool-$role.log"
}
server_cmd() { [ $# -ge 1 ] || die "用法: server <rathole|frp> [config]"; run_daemon "$1" server "${2:-}"; }
client_cmd() { [ $# -ge 1 ] || die "用法: client <rathole|frp> [config]"; run_daemon "$1" client "${2:-}"; }

# ---------- cf（Cloudflare Tunnel 三合一）----------
cf_cmd() {
  [ $# -eq 3 ] || die "用法: cf <tunnel名> <本地端口> <完整域名如 nas.example.com>"
  local name="$1" lport="$2" dom="$3"
  command -v cloudflared >/dev/null 2>&1 || "$0" install cloudflared
  [ -f "$HOME/.cloudflared/cert.pem" ] || die "先执行: cloudflared tunnel login"
  local out id
  out="$(cloudflared tunnel create "$name")" || die "tunnel create 失败: $out"
  id="$(printf '%s' "$out" | grep -oE '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' | head -1)"
  [ -n "$id" ] || die "未解析到 tunnel id: $out"
  cloudflared tunnel route dns -f "$name" "$dom" >/dev/null
  mkdir -p "$STATE_DIR"
  cat > "$STATE_DIR/$name.yml" <<EOF
tunnel: $id
credentials-file: $HOME/.cloudflared/$id.json

ingress:
  - hostname: $dom
    service: http://localhost:$lport
  - service: http_status:404
EOF
  env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY -u all_proxy -u ALL_PROXY \
    nohup cloudflared tunnel --config "$STATE_DIR/$name.yml" run "$name" \
    > "$STATE_DIR/$name.log" 2>&1 &
  echo $! > "$STATE_DIR/$name.pid"
  echo "隧道已启动: https://$dom → localhost:$lport (pid=$(cat "$STATE_DIR/$name.pid"))"
}

# ---------- verify ----------
verify() {
  [ $# -ge 1 ] || die "用法: verify <URL> [期望包含的字符串]"
  local url="$1" want="${2:-}" code body="$STATE_DIR/.verify-body"
  need curl
  mkdir -p "$STATE_DIR"
  code="$(curl -sS -o "$body" -w '%{http_code}' --max-time 10 -L "$url" 2>/dev/null)" || {
    echo "FAIL: 不可达 $url"; exit 1; }
  if [ "$code" -ge 200 ] 2>/dev/null && [ "$code" -lt 400 ]; then
    if [ -n "$want" ] && ! grep -q "$want" "$body"; then
      echo "FAIL: HTTP $code 但响应不含 [$want]"; exit 1
    fi
    echo "PASS: HTTP $code ← $url"; exit 0
  fi
  echo "FAIL: HTTP $code ← $url"; exit 1
}

# ---------- status ----------
status() {
  local found=0 line
  for p in rathole frps frpc bore cloudflared tailscale; do
    while IFS= read -r line; do
      case "$line" in *tunnel.sh*) continue ;; esac
      echo "$line"; found=1
    done < <(pgrep -af "$p" 2>/dev/null)
  done
  [ "$found" = 1 ] || echo "无运行中的隧道进程"
}

case "${1:-}" in
  probe)   probe ;;
  install) shift; install_tool "$@" ;;
  gen)     shift; gen "$@" ;;
  server)  shift; server_cmd "$@" ;;
  client)  shift; client_cmd "$@" ;;
  cf)      shift; cf_cmd "$@" ;;
  verify)  shift; verify "$@" ;;
  status)  status ;;
  *) die "用法: tunnel.sh <probe|install|gen|server|client|cf|verify|status> ..." ;;
esac

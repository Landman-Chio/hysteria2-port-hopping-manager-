#!/usr/bin/env bash
# Hysteria 2 Port-Hopping Manager v1.4.4
# Ubuntu 22.04/24.04. Dedicated service; does not modify S-UI/Xray.
set -Eeuo pipefail
VERSION="1.8.0"
REPO_RAW_URL="https://raw.githubusercontent.com/Landman-Chio/hysteria2-port-hopping-manager-/main/hysteria2_port_hopping_manager.sh?cache=151unicode"
WATCHDOG_RAW_URL="https://raw.githubusercontent.com/Landman-Chio/hysteria2-port-hopping-manager-/main/hy2-watchdog.sh"
DOWNLOAD_TIMEOUT=30
SERVICE="hysteria2-hop"
BASE="/etc/hysteria2-hop"
CONFIG="$BASE/config.yaml"
CLIENT="$BASE/client.yaml"
LINK="$BASE/node-link.txt"
QR="$BASE/node-qr.png"
LINKS="$BASE/links"
QRS="$BASE/qr"
BIN="/usr/local/bin/hysteria"
UNIT="/etc/systemd/system/${SERVICE}.service"
BACKUP="/root/hysteria2-hop-backups"
MULTI="$BASE/nodes"
SCRIPT_SOURCE="$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")"
MANAGER="/usr/local/sbin/hy2-manager"
COMMAND="/usr/local/bin/hy2"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
info(){ echo -e "${GREEN}[+]${NC} $*"; }
warn(){ echo -e "${YELLOW}[!]${NC} $*"; }
die(){ echo -e "${RED}[x]${NC} $*" >&2; exit 1; }
ask(){ local v; read -r -p "$1${2:+ [$2]}: " v; printf '%s' "${v:-${2:-}}"; }
need_root(){ [[ $EUID -eq 0 ]] || die "请使用 root 运行：sudo bash $0"; }
yaml_quote(){
  local v="$1"
  [[ "$v" != *$'\n'* && "$v" != *$'\r'* ]] || die "配置值不能包含换行"
  v="${v//\\/\\\\}"; v="${v//\"/\\\"}"
  printf '"%s"' "$v"
}
urlencode(){ jq -rn --arg v "$1" '$v|@uri'; }
check_domain(){
  [[ "$1" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?\.[A-Za-z]{2,}$ ]] || die "域名格式不正确"
}
check_range(){
  [[ "$1" =~ ^([0-9]{1,5})-([0-9]{1,5})$ ]] || die "端口范围格式应为 20000-50000"
  PSTART="${BASH_REMATCH[1]}"; PEND="${BASH_REMATCH[2]}"
  (( PSTART >= 1024 && PEND <= 65535 && PSTART < PEND )) || die "端口范围无效"
  (( PEND - PSTART <= 50000 )) || die "端口跨度过大"
}
backup_old(){
  if [[ -d "$BASE" ]]; then
    mkdir -p "$BACKUP"; chmod 700 "$BACKUP"
    cp -a "$BASE" "$BACKUP/config-$(date +%Y%m%d-%H%M%S)"
    info "旧配置及节点链接已备份到 $BACKUP"
  fi
}
install_shortcut(){
  need_root
  local source_path tmp
  source_path="${BASH_SOURCE[0]:-$SCRIPT_SOURCE}"

  # bash <(curl ...) uses a transient /dev/fd source. Fetch a durable copy.
  if [[ -f "$source_path" && -r "$source_path" && "$source_path" != /dev/fd/* ]]; then
    source_path="$(readlink -f "$source_path" 2>/dev/null || printf '%s' "$source_path")"
    if [[ -e "$MANAGER" && "$source_path" -ef "$MANAGER" ]]; then
      chmod 0755 "$MANAGER"
    else
      install -D -m 0755 "$source_path" "$MANAGER"
    fi
  else
    tmp="$(mktemp)"
    if ! curl -fL --retry 3 --connect-timeout 10 --max-time "$DOWNLOAD_TIMEOUT" "$REPO_RAW_URL" -o "$tmp"; then
      rm -f "$tmp"
      die "当前通过在线管道启动，且无法从 GitHub 下载管理器；请检查网络或手动下载脚本"
    fi
    bash -n "$tmp" || { rm -f "$tmp"; die "GitHub 下载的管理器语法检查失败，拒绝安装"; }
    install -D -m 0755 "$tmp" "$MANAGER"
    rm -f "$tmp"
  fi

  ln -sfn "$MANAGER" "$COMMAND"
  info "管理器已安装：输入 hy2 即可打开菜单"
}
remove_shortcut(){
  rm -f "$COMMAND" "$MANAGER"
}
disable_monitoring(){
  # Stop only the monitoring units owned by this manager.
  systemctl disable --now hy2-watchdog.timer hy2-scheduled-restart.timer 2>/dev/null || true
  systemctl stop hy2-watchdog.service hy2-scheduled-restart.service 2>/dev/null || true
  rm -f /etc/systemd/system/hy2-watchdog.timer /etc/systemd/system/hy2-watchdog.service
  rm -f /etc/systemd/system/hy2-scheduled-restart.timer /etc/systemd/system/hy2-scheduled-restart.service
  rm -f /usr/local/sbin/hy2-watchdog
  systemctl daemon-reload
}
purge_everything(){
  need_root
  echo
  echo "即将彻底删除本脚本安装的 Hysteria 2 节点及管理工具："
  echo " - 停止并删除 systemd 服务"
  echo " - 删除 Hysteria 核心程序"
  echo " - 删除 /etc/hysteria2-hop（服务端配置、客户端配置、节点链接、二维码、伪装网页）"
  echo " - 删除 hy2 / hy2-manager 管理命令"
  echo " - 尝试删除本脚本添加的对应 UFW UDP 端口规则"
  echo
  warn "不会删除你自己提供的外部 TLS 证书，也无法自动删除云厂商安全组规则。"
  warn "不会卸载 curl、nftables、iptables、qrencode 等可能被其他程序共用的软件包。"
  read -r -p "确认彻底删除？请输入 PURGE-ALL: " confirm
  [[ "$confirm" == "PURGE-ALL" ]] || { info "已取消，未做任何删除"; return; }

  local range=""
  if [[ -f "$CONFIG" ]]; then
    range="$(sed -n 's/^[[:space:]]*listen:[[:space:]]*["'\''"]*:\([0-9][0-9]*-[0-9][0-9]*\)["'\''"]*[[:space:]]*$/\1/p' "$CONFIG" | head -n1 || true)"
  fi

  disable_monitoring
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  rm -f "$UNIT"
  systemctl daemon-reload

  # Delete only the matching UDP allow rule, never flush shared firewall tables.
  if [[ -n "$range" ]] && command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw --force delete allow "${range}/udp" >/dev/null 2>&1 || true
  fi

  rm -rf "$BASE" /var/lib/hy2-watchdog
  rm -f "$BIN"
  remove_shortcut

  echo
  info "本脚本管理的节点、配置、二维码、分享链接和控制面板命令已删除。"
  warn "如曾在云厂商控制台开放 UDP 端口范围，请手动删除对应安全组规则。"
  warn "如使用 ACME 自动证书，或外部证书，请检查证书存储位置；不会擅自删除可能被其他服务共用的证书。"
  warn "系统依赖包及其他服务的防火墙规则均予以保留。"
}
install_deps(){
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y
  apt-get install -y curl ca-certificates openssl jq qrencode nftables iptables
}
install_binary(){
  local arch asset tmp
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) asset="hysteria-linux-amd64" ;;
    aarch64|arm64) asset="hysteria-linux-arm64" ;;
    *) die "暂不支持 CPU 架构：$arch" ;;
  esac
  tmp="$(mktemp)"
  curl -fL --retry 3 --connect-timeout 15 \
    "https://github.com/apernet/hysteria/releases/latest/download/${asset}" -o "$tmp"
  install -m 0755 "$tmp" "$BIN"
  rm -f "$tmp"
  "$BIN" version || true
}
write_service(){
  cat > "$UNIT" <<EOF
[Unit]
Description=Hysteria 2 Port Hopping Server
Wants=network-online.target
After=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=/root
ExecStart=$BIN server -c $CONFIG
Restart=on-failure
RestartSec=3
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
  chmod 644 "$UNIT"
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null
}
configure_firewall(){
  local start="$1" end="$2" acme="$3"
  if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
    ufw allow "${start}:${end}/udp" comment "Hysteria2 port hopping ${SERVICE}" || warn "UFW 添加 UDP 规则失败，请手动放行"
    if [[ "$acme" == "yes" ]]; then
      ufw allow 80/tcp comment "Hysteria2 ACME ${SERVICE}" || warn "UFW 添加 TCP 80 规则失败"
    fi
  else
    warn "未检测到启用中的 UFW。请在云厂商安全组/防火墙放行 UDP ${start}-${end}。"
    [[ "$acme" != "yes" ]] || warn "ACME HTTP-01 还需要公网 TCP 80 入站。"
  fi
}
make_client_artifacts(){
  local domain="$1" port_range="$2" auth="$3" obfs="$4" obfs_pass="$5" label="$6" hop_interval="$7" artifact_base="${8:-$BASE}"
  local qauth qobfs qlabel base_port common_query ng_uri vn_uri sr_uri
  command -v qrencode >/dev/null 2>&1 || die "缺少 qrencode，无法生成二维码；请执行 apt-get install -y qrencode"
  command -v jq >/dev/null 2>&1 || die "缺少 jq，无法生成安全编码的节点链接；请执行 apt-get install -y jq"
  mkdir -p "$LINKS" "$QRS"
  qauth="$(urlencode "$auth")"
  qlabel="$(urlencode "$label")"
  base_port="${port_range%%-*}"
  common_query="sni=${domain}&insecure=0"
  if [[ "$obfs" == "yes" ]]; then
    qobfs="$(urlencode "$obfs_pass")"
    common_query="${common_query}&obfs=salamander&obfs-password=${qobfs}"
  fi

  # v2rayNG/v2rayN import mport from URI query.
  ng_uri="hysteria2://${qauth}@${domain}:${base_port}/?mport=${port_range}&${common_query}#${qlabel}"
  vn_uri="$ng_uri"

  # Shadowrocket gets the official Hysteria2 multi-port authority form.
  sr_uri="hysteria2://${qauth}@${domain}:${port_range}/?${common_query}#${qlabel}"

  printf '%s\n' "$ng_uri" > "$LINKS/v2rayng.txt"
  printf '%s\n' "$vn_uri" > "$LINKS/v2rayn.txt"
  printf '%s\n' "$sr_uri" > "$LINKS/shadowrocket.txt"
  chmod 600 "$LINKS/"*.txt
  cp "$LINKS/v2rayng.txt" "$LINK"
  chmod 600 "$LINK"

  {
    printf 'server: "%s:%s"\n' "$domain" "$port_range"
    printf 'auth: "%s"\n' "$auth"
    printf 'tls:\n  sni: "%s"\n  insecure: false\n' "$domain"
    if [[ "$obfs" == "yes" ]]; then
      printf 'obfs:\n  type: salamander\n  salamander:\n    password: "%s"\n' "$obfs_pass"
    fi
    printf 'socks5:\n  listen: 127.0.0.1:1080\n'
    printf 'transport:\n  udp:\n    hopInterval: %ss\n' "$hop_interval"
  } > "$CLIENT"
  chmod 600 "$CLIENT"

  {
    printf 'DOMAIN=%q\\n' "$domain"
    printf 'PORT_RANGE=%q\\n' "$port_range"
    printf 'AUTH=%q\\n' "$auth"
    printf 'OBFS=%q\\n' "$obfs"
    printf 'OBFS_PASS=%q\\n' "$obfs_pass"
    printf 'LABEL=%q\\n' "$label"
    printf 'HOP_INTERVAL=%q\\n' "$hop_interval"
  } > "$artifact_base/node.env"
  chmod 600 "$artifact_base/node.env"

  qrencode -o "$QRS/v2rayng.png" -s 8 -m 2 "$ng_uri"
  qrencode -o "$QRS/v2rayn.png" -s 8 -m 2 "$vn_uri"
  qrencode -o "$QRS/shadowrocket.png" -s 8 -m 2 "$sr_uri"
  cp "$QRS/v2rayng.png" "$QR"
  chmod 600 "$QRS/"*.png "$QR"
  [[ -s "$LINKS/v2rayng.txt" && -s "$LINKS/v2rayn.txt" && -s "$LINKS/shadowrocket.txt" ]] || die "节点链接文件生成失败"
  [[ -s "$QRS/v2rayng.png" && -s "$QRS/v2rayn.png" && -s "$QRS/shadowrocket.png" ]] || die "二维码图片生成失败"

  echo
  info "v2rayNG 链接：$LINKS/v2rayng.txt"
  info "v2rayN 链接：$LINKS/v2rayn.txt"
  info "Shadowrocket 链接：$LINKS/shadowrocket.txt"
  info "独立二维码目录：$QRS"
  info "端口跳跃范围：$port_range；客户端间隔：${hop_interval}s"
  echo
  echo "v2rayNG / v2rayN 分享链接："
  cat "$LINKS/v2rayng.txt"
  echo
  echo "Shadowrocket 分享链接："
  cat "$LINKS/shadowrocket.txt"
  echo
  echo "终端二维码（默认显示 v2rayNG/v2rayN 格式）："
  qrencode -t ANSIUTF8 "$ng_uri" || true
}
setup_outbound(){
  # Writes the selected first/default outbound. No ACL is needed for a single default route.
  local mode addr user pass proxy_url
  echo >&2
  echo "选择 Hysteria 服务端出口：" >&2
  echo "1) VPS 本机直连（默认）" >&2
  echo "2) SOCKS5 / SOCKS5H 代理出口（支持 TCP；UDP 取决于代理服务商）" >&2
  echo "3) HTTP / HTTPS 代理出口（仅 TCP；UDP 不支持）" >&2
  mode="$(ask '请选择 [1-3]' '1')"
  case "$mode" in
    1)
      printf 'outbounds:\n  - name: default\n    type: direct\n'
      ;;
    2)
      addr="$(ask 'SOCKS5 地址，格式 host:port')"
      [[ "$addr" =~ ^[A-Za-z0-9.-]+:([0-9]{1,5})$ ]] || die "SOCKS5 地址格式应为 host:port，例如 1.2.3.4:1080"
      local socks_port="${BASH_REMATCH[1]}"
      (( 10#$socks_port >= 1 && 10#$socks_port <= 65535 )) || die "SOCKS5 端口必须为 1-65535"
      user="$(ask 'SOCKS5 用户名（无认证留空）')"
      pass=""
      [[ -z "$user" ]] || pass="$(ask 'SOCKS5 密码')"
      printf 'outbounds:\n  - name: default\n    type: socks5\n    socks5:\n      addr: %s\n' "$(yaml_quote "$addr")"
      if [[ -n "$user" ]]; then
        printf '      username: %s\n      password: %s\n' "$(yaml_quote "$user")" "$(yaml_quote "$pass")"
      fi
      ;;
    3)
      proxy_url="$(ask 'HTTP/HTTPS 代理完整 URL，例如 http://user:pass@host:port')"
      [[ "$proxy_url" =~ ^https?://[^[:space:]]+$ ]] || die "代理 URL 必须以 http:// 或 https:// 开头"
      printf 'outbounds:\n  - name: default\n    type: http\n    http:\n      url: %s\n      insecure: false\n' "$(yaml_quote "$proxy_url")"
      ;;
    *) die "出口类型无效" ;;
  esac
}

install_or_configure(){
  need_root
  install_shortcut
  [[ -r /etc/os-release ]] || die "无法识别系统"
  . /etc/os-release
  [[ "${ID:-}" == "ubuntu" || "${ID_LIKE:-}" == *debian* ]] || warn "本脚本主要面向 Ubuntu 22.04/24.04。"
  install_deps
  install_binary

  local tls_mode domain email cert key range pstart pend
  local obfs_mode obfs_pass masq_mode masq_url web_dir page_text
  local auth label outbound_file
  echo
  echo "TLS 证书方式："
  echo "1) 使用已有证书（推荐，可复用 acme.sh 证书）"
  echo "2) Hysteria 自动申请 Let's Encrypt（HTTP-01，需要 TCP 80）"
  tls_mode="$(ask '请选择 [1/2]' '1')"
  [[ "$tls_mode" == "1" || "$tls_mode" == "2" ]] || die "TLS 选项无效"
  domain="$(ask '节点域名/SNI，例如 hy2.example.com')"; check_domain "$domain"
  email="" cert="" key=""
  if [[ "$tls_mode" == "1" ]]; then
    cert="$(ask '证书 fullchain.pem 绝对路径')"
    key="$(ask '私钥 privkey.pem 绝对路径')"
    [[ -f "$cert" && -f "$key" ]] || die "证书或私钥文件不存在"
    [[ "$cert" == /* && "$key" == /* ]] || die "证书路径必须是绝对路径"
  else
    email="$(ask 'ACME 联系邮箱')"
    [[ "$email" == *@*.* ]] || die "邮箱格式不正确"
  fi

  range="$(ask 'UDP 端口跳跃范围' '20000-50000')"; check_range "$range"
  pstart="$PSTART"; pend="$PEND"
  local hop_interval
  hop_interval="$(ask '客户端端口跳跃间隔（秒，至少 5）' '30')"
  [[ "$hop_interval" =~ ^[0-9]+$ ]] && (( hop_interval >= 5 && hop_interval <= 3600 )) || die "跳跃间隔必须为 5-3600 秒"

  echo
  echo "Salamander 混淆："
  echo "1) 关闭"
  echo "2) 开启（客户端必须使用相同密码）"
  obfs_mode="$(ask '请选择 [1/2]' '1')"
  [[ "$obfs_mode" == "1" || "$obfs_mode" == "2" ]] || die "混淆选项无效"
  obfs_pass=""
  [[ "$obfs_mode" != "2" ]] || obfs_pass="$(openssl rand -hex 24)"

  echo
  echo "HTTP/3 伪装响应："
  echo "1) 反向代理到 HTTPS 网站"
  echo "2) 本地静态网页"
  echo "3) 自定义文本"
  echo "4) 不配置"
  masq_mode="$(ask '请选择 [1-4]' '1')"
  masq_url=""; web_dir="$BASE/www"; page_text=""
  case "$masq_mode" in
    1)
      masq_url="$(ask '伪装目标 HTTPS URL' 'https://www.example.com/')"
      [[ "$masq_url" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[^[:space:]]*)?$ ]] || die "伪装 URL 格式不正确"
      ;;
    2)
      page_text="$(ask '静态网页标题' 'Welcome')"
      ;;
    3)
      page_text="$(ask '伪装返回文本' 'Welcome')"
      ;;
    4) ;;
    *) die "伪装选项无效" ;;
  esac

  echo
  setup_outbound > /tmp/hy2-outbound-$$.yaml
  outbound_file="/tmp/hy2-outbound-$$.yaml"
  auth="$(openssl rand -hex 24)"
  label="$(ask '节点名称' 'Hysteria2-Hop')"

  backup_old
  mkdir -p "$BASE"; chmod 700 "$BASE"
  if [[ "$masq_mode" == "2" ]]; then
    mkdir -p "$web_dir"
    safe="${page_text//&/&amp;}"; safe="${safe//</&lt;}"; safe="${safe//>/&gt;}"
    printf '<!doctype html><html><head><meta charset="utf-8"><title>%s</title></head><body><h1>%s</h1></body></html>\n' "$safe" "$safe" > "$web_dir/index.html"
  fi

  {
    printf 'listen: ":%s-%s"\n' "$pstart" "$pend"
    if [[ "$tls_mode" == "1" ]]; then
      printf 'tls:\n  cert: %s\n  key: %s\n  sniGuard: strict\n' "$(yaml_quote "$cert")" "$(yaml_quote "$key")"
    else
      printf 'acme:\n  domains:\n    - %s\n  email: %s\n' "$(yaml_quote "$domain")" "$(yaml_quote "$email")"
    fi
    printf 'auth:\n  type: password\n  password: %s\n' "$(yaml_quote "$auth")"
    if [[ "$obfs_mode" == "2" ]]; then
      printf 'obfs:\n  type: salamander\n  salamander:\n    password: %s\n' "$(yaml_quote "$obfs_pass")"
    fi
    case "$masq_mode" in
      1) printf 'masquerade:\n  type: proxy\n  proxy:\n    url: %s\n    rewriteHost: true\n' "$(yaml_quote "$masq_url")" ;;
      2) printf 'masquerade:\n  type: file\n  file:\n    dir: %s\n' "$(yaml_quote "$web_dir")" ;;
      3) printf 'masquerade:\n  type: string\n  string:\n    content: %s\n    headers:\n      content-type: "text/plain; charset=utf-8"\n    statusCode: 200\n' "$(yaml_quote "$page_text")" ;;
      4) ;;
    esac
    cat "$outbound_file"
  } > "$CONFIG"
  rm -f "$outbound_file"
  chmod 600 "$CONFIG"

  # Generate client artifacts independently of service startup.
  # This guarantees that the share links and QR images are available for diagnostics
  # even if the daemon later fails to start (e.g. port conflict or certificate issue).
  make_client_artifacts "$domain" "$range" "$auth" "$([[ "$obfs_mode" == "2" ]] && echo yes || echo no)" "$obfs_pass" "$label" "$hop_interval"

  write_service
  configure_firewall "$pstart" "$pend" "$([[ "$tls_mode" == "2" ]] && echo yes || echo no)"
  systemctl restart "$SERVICE"
  sleep 2
  echo
  systemctl --no-pager --full status "$SERVICE" || true
  if ! systemctl is-active --quiet "$SERVICE"; then
    warn "节点链接和二维码已经生成，但服务未正常运行。请查看：journalctl -u ${SERVICE} -n 100 --no-pager"
    warn "修复服务端错误后再连接客户端。"
    exit 1
  fi
  echo
  info "服务端配置：$CONFIG"
  info "客户端 YAML：$CLIENT"
  info "节点链接：$LINK"
  info "二维码 PNG：$QR"
  echo
  warn "节点链接和二维码包含认证凭据，请勿公开发布；文件权限已设为仅 root 可读。"
  warn "SOCKS5 出口是否支持 UDP 取决于上游代理。HTTP/HTTPS 出口不支持 UDP，UDP 请求会失败。"
  warn "Hysteria 分享 URI 支持多端口范围，但跳跃间隔需在客户端配置中设置；分享 URI 不包含客户端本地 hopInterval。"
  warn "请在云厂商安全组放行 UDP ${pstart}-${pend}；使用 ACME HTTP-01 时还需放行 TCP 80。"
}
update_manager(){
  need_root
  local tmp remote_version backup_file
  tmp="$(mktemp)"
  info "正在检查 GitHub 上的管理器版本..."
  if ! curl -fL --retry 3 --connect-timeout 10 --max-time "$DOWNLOAD_TIMEOUT" "$REPO_RAW_URL" -o "$tmp"; then
    rm -f "$tmp"
    die "无法从 GitHub 获取最新脚本，请检查 VPS 网络连接"
  fi
  if ! bash -n "$tmp"; then
    rm -f "$tmp"
    die "远程脚本未通过 bash -n 检查，已取消更新"
  fi
  remote_version="$(sed -n 's/^VERSION="\([0-9][0-9.]*\)"$/\1/p' "$tmp" | head -n1)"
  [[ -n "$remote_version" ]] || { rm -f "$tmp"; die "无法识别远程脚本版本号，已取消更新"; }

  echo "当前运行版本：v$VERSION"
  echo "GitHub 最新版本：v$remote_version"
  if [[ "$remote_version" == "$VERSION" ]]; then
    rm -f "$tmp"
    info "当前已经是 GitHub 上的最新版本。"
    return 0
  fi

  if [[ "$(printf '%s\n%s\n' "$VERSION" "$remote_version" | sort -V | tail -n1)" != "$remote_version" ]]; then
    rm -f "$tmp"
    warn "远程版本低于当前版本，不执行降级。"
    return 0
  fi

  mkdir -p "$(dirname "$MANAGER")"
  if [[ -f "$MANAGER" ]]; then
    backup_file="${MANAGER}.bak.$(date +%Y%m%d-%H%M%S)"
    cp -a "$MANAGER" "$backup_file"
    info "旧管理器已备份：$backup_file"
  fi
  install -m 0755 "$tmp" "$MANAGER"
  rm -f "$tmp"
  ln -sfn "$MANAGER" "$COMMAND"
  info "管理器已更新到 v$remote_version。"
  echo "正在重新启动新版管理器..."
  exec "$MANAGER"
}
certificate_status(){
  need_root
  echo "========== Hysteria 2 证书状态 =========="
  if ! grep -q '^acme:' "$CONFIG"; then
    info "当前配置不是 Hysteria 内置 ACME 模式。"
    return 0
  fi
  local domain acme_dir cert expiry epoch days now found d
  domain="$(awk '/^acme:/{a=1;next} a && /^[^ ]/{a=0} a && /- /{sub(/.*- /,""); gsub(/"/,""); print; exit}' "$CONFIG")"
  acme_dir="$(awk '/^acme:/{a=1;next} a && /^[^ ]/{a=0} a && /dir:/{sub(/.*dir:[ ]*/,""); gsub(/"/,""); print; exit}' "$CONFIG")"
  if [[ -z "$domain" ]]; then warn "无法识别 ACME 域名"; return 1; fi
  if [[ -z "$acme_dir" ]]; then acme_dir="/acme"; fi
  echo "证书域名：$domain"
  echo "ACME 数据目录：$acme_dir"
  if systemctl is-active --quiet "$SERVICE"; then info "Hysteria 服务正在运行"; else warn "服务未运行，自动续期无法由运行中的服务执行"; fi
  found="no"
  for d in "$acme_dir" /acme "$BASE/acme" /root/acme; do
    [[ -d "$d" ]] || continue
    while IFS= read -r -d '' cert; do
      if openssl x509 -in "$cert" -noout -checkhost "$domain" >/dev/null 2>&1; then
        expiry="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2-)"
        epoch="$(date -d "$expiry" +%s 2>/dev/null || true)"
        [[ -n "$epoch" ]] || continue
        now="$(date +%s)"
        days=$(( (epoch-now)/86400 ))
        echo "证书文件：$cert"
        echo "到期时间：$expiry"
        if (( days < 0 )); then warn "证书已过期"
        elif (( days <= 14 )); then warn "证书剩余 $days 天，请检查续期日志"
        else info "证书剩余 $days 天"
        fi
        found="yes"
        break 2
      fi
    done < <(find "$d" -type f -name '*.crt' -print0 2>/dev/null)
  done
  if [[ "$found" != "yes" ]]; then warn "常见 ACME 目录中未找到匹配的 .crt 证书文件；请结合日志检查。"; fi
  echo "最近 ACME 日志："
  journalctl -u "$SERVICE" --since "30 days ago" --no-pager 2>/dev/null | grep -Ei 'acme|certificate|certmagic|renew|obtaining|obtained|challenge|error' | tail -n 60 || true
}

update_core(){
  need_root; install_deps; install_binary
  if systemctl is-active --quiet "$SERVICE"; then systemctl restart "$SERVICE"; info "核心已更新并重启。"; else info "核心已更新，服务当前未运行。"; fi
}
status(){ systemctl --no-pager --full status "$SERVICE" || true; }
logs(){ journalctl -u "$SERVICE" -n 100 --no-pager || true; }
restart(){ need_root; systemctl restart "$SERVICE"; systemctl --no-pager --full status "$SERVICE" || true; }
autostart_settings(){
  need_root
  echo "========== 开机自启动设置 =========="
  if systemctl is-enabled --quiet "$SERVICE"; then echo "当前状态：已启用"; else echo "当前状态：未启用"; fi
  echo "1) 启用开机自启动"
  echo "2) 禁用开机自启动（不停止当前服务）"
  echo "3) 查看服务状态"
  echo "0) 返回"
  read -r -p "请选择 [0-3]: " choice
  case "$choice" in
    1) systemctl enable "$SERVICE" && info "已启用开机自启动" ;;
    2) systemctl disable "$SERVICE" && info "已禁用开机自启动；当前服务不会停止" ;;
    3) systemctl is-enabled "$SERVICE" 2>/dev/null || true; systemctl is-active "$SERVICE" 2>/dev/null || true ;;
    0) return 0 ;;
    *) warn "无效选项" ;;
  esac
}

change_outbound(){
  need_root
  [[ -s "$CONFIG" ]] || die "未找到服务端配置：$CONFIG"
  grep -q '^outbounds:[[:space:]]*$' "$CONFIG" || die "当前配置中没有 outbounds 段，拒绝自动修改以免破坏配置"

  local tmp_out tmp_config backup_file
  tmp_out="$(mktemp)"
  tmp_config="$(mktemp)"
  backup_file="$BACKUP/outbound-before-$(date +%Y%m%d-%H%M%S).yaml"
  mkdir -p "$BACKUP"; chmod 700 "$BACKUP"

  echo
  info "仅修改服务端出站代理；域名、证书、认证密码、端口跳跃和客户端链接保持不变。"
  if ! setup_outbound > "$tmp_out"; then
    rm -f "$tmp_out" "$tmp_config"
    die "出站代理输入未完成，原配置未修改"
  fi

  # 本脚本生成的 outbounds 段始终位于配置文件末尾；先备份，再替换该段。
  cp -a "$CONFIG" "$backup_file"
  awk '/^outbounds:[[:space:]]*$/ { exit } { print }' "$CONFIG" > "$tmp_config"
  cat "$tmp_out" >> "$tmp_config"
  chmod 600 "$tmp_config"
  install -m 0600 "$tmp_config" "$CONFIG"
  rm -f "$tmp_out" "$tmp_config"

  if systemctl restart "$SERVICE"; then
    sleep 2
    if systemctl is-active --quiet "$SERVICE"; then
      info "出站代理已更新，服务运行正常。"
      info "原配置备份：$backup_file"
      return 0
    fi
  fi

  warn "新配置启动失败，正在自动恢复修改前的配置。"
  cp -a "$backup_file" "$CONFIG"
  systemctl restart "$SERVICE" || true
  die "出站代理修改失败，已恢复原配置。请查看 journalctl -u $SERVICE -n 100 --no-pager"
}
backup(){
  need_root
  [[ -d "$BASE" ]] || die "未发现配置目录"
  mkdir -p "$BACKUP"; chmod 700 "$BACKUP"
  tar -czf "$BACKUP/backup-$(date +%Y%m%d-%H%M%S).tar.gz" -C /etc "$(basename "$BASE")"
  info "备份完成：$BACKUP"
}
regenerate_artifacts(){
  need_root
  [[ -f "$BASE/node.env" ]] || die "没有保存节点参数。请先选择安装/重新配置节点，或升级后重新部署一次。"
  # node.env is created by this script with shell-escaped values and mode 600.
  # shellcheck disable=SC1090
  source "$BASE/node.env"
  make_client_artifacts "$DOMAIN" "$PORT_RANGE" "$AUTH" "$OBFS" "$OBFS_PASS" "$LABEL" "$HOP_INTERVAL"
  info "三个客户端的链接和二维码已重新生成。"
}
show_link(){
  [[ -f "$LINK" ]] || die "还没有生成节点链接"
  for f in "$LINKS/v2rayng.txt" "$LINKS/v2rayn.txt" "$LINKS/shadowrocket.txt"; do
    if [[ -f "$f" ]]; then
      echo
      echo "===== $(basename "$f") ====="
      cat "$f"
    fi
  done
  echo
  info "二维码目录：$QRS"
}
uninstall(){
  need_root
  read -r -p "输入 DELETE 确认卸载服务和核心（保留配置及节点链接）: " confirm
  [[ "$confirm" == "DELETE" ]] || { info "已取消"; return; }
  mkdir -p "$BACKUP"; chmod 700 "$BACKUP"
  [[ ! -d "$BASE" ]] || cp -a "$BASE" "$BACKUP/before-uninstall-$(date +%Y%m%d-%H%M%S)"
  disable_monitoring
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  rm -f "$UNIT" "$BIN"
  systemctl daemon-reload
  info "服务和核心已删除；配置备份位于 $BACKUP"
  warn "如需连配置、二维码、节点链接及 hy2 命令一起删除，请使用菜单 9「彻底清理」。"
}
validate_node_id(){
  local value="$1"
  [[ -n "$value" && "${#value}" -le 64 ]] || die "节点标识不能为空，最多 64 个字符"
  printf '%s' "$value" | grep -Pq '\A[\p{Han}A-Za-z0-9./-]+\z' || die "节点标识仅支持中文、英文字母、数字、斜杠 /、小数点 . 和横杠 -"
}
node_key(){
  printf '%s' "$1" | sha256sum | awk '{print substr($1,1,20)}'
}

node_range_available(){
  local wanted="$1" cfg existing a b c d
  check_range "$wanted"; a="$PSTART"; b="$PEND"
  if [[ -f "$CONFIG" ]]; then
    existing="$(awk -F'[:"]' '/^listen:/{gsub(/[^0-9-]/,"",$NF); print $NF; exit}' "$CONFIG")"
    if [[ "$existing" =~ ^[0-9]+-[0-9]+$ ]]; then
      c="$(cut -d- -f1 <<< "$existing")"; d="$(cut -d- -f2 <<< "$existing")"
      (( b < c || a > d )) || die "端口范围与主节点 $existing 冲突"
    fi
  fi
  [[ -d "$MULTI" ]] || return 0
  while IFS= read -r cfg; do
    existing="$(awk -F'[:"]' '/^listen:/{gsub(/[^0-9-]/,"",$NF); print $NF; exit}' "$cfg")"
    if [[ "$existing" =~ ^[0-9]+-[0-9]+$ ]]; then
      c="$(cut -d- -f1 <<< "$existing")"; d="$(cut -d- -f2 <<< "$existing")"
      (( b < c || a > d )) || die "端口范围与已有节点 $cfg（$existing）冲突"
    fi
  done < <(find "$MULTI" -mindepth 2 -maxdepth 2 -type f -name config.yaml 2>/dev/null)
}

add_managed_node(){
  need_root
  [[ -x "$BIN" ]] || { install_deps; install_binary; }
  mkdir -p "$MULTI"; chmod 700 "$MULTI"
  local id node_dir domain tls_mode cert key email range hop_interval obfs_mode obfs_pass
  local masq_mode masq_url page_text web_dir auth label old_service old_config old_unit pstart pend
  echo
  info "创建独立节点：每个节点使用独立配置、systemd 服务和客户端文件。"
  id="$(ask '节点标识（支持中文、斜杠 /、小数点 .、横杠 -，例如 香港/节点.1-备用）')"
  validate_node_id "$id"
  local node_id_key
  node_id_key="$(node_key "$id")"
  node_dir="$MULTI/$node_id_key"
  [[ ! -e "$node_dir" ]] || die "节点 $id 已存在"
  domain="$(ask '节点域名/SNI')"; check_domain "$domain"
  echo "TLS 证书方式："; echo "1) 使用已有证书（推荐）"; echo "2) 自动申请 Let's Encrypt（HTTP-01）"
  tls_mode="$(ask '请选择 [1/2]' '1')"
  [[ "$tls_mode" == "1" || "$tls_mode" == "2" ]] || die "TLS 选项无效"
  cert=""; key=""; email=""
  if [[ "$tls_mode" == "1" ]]; then
    cert="$(ask '证书 fullchain.pem 绝对路径')"; key="$(ask '私钥 privkey.pem 绝对路径')"
    [[ -f "$cert" && -f "$key" && "$cert" == /* && "$key" == /* ]] || die "证书或私钥路径无效"
  else
    email="$(ask 'ACME 联系邮箱')"; [[ "$email" == *@*.* ]] || die "邮箱格式不正确"
    warn "多个 HTTP-01 ACME 实例可能争用 TCP 80，建议优先使用已有证书。"
  fi
  range="$(ask '该节点 UDP 端口跳跃范围' '30000-40000')"
  node_range_available "$range"; pstart="$PSTART"; pend="$PEND"
  hop_interval="$(ask '客户端跳跃间隔（秒）' '30')"
  [[ "$hop_interval" =~ ^[0-9]+$ ]] && (( hop_interval >= 5 && hop_interval <= 3600 )) || die "跳跃间隔必须为 5-3600 秒"
  echo "Salamander 混淆："; echo "1) 关闭"; echo "2) 开启"
  obfs_mode="$(ask '请选择 [1/2]' '1')"
  [[ "$obfs_mode" == "1" || "$obfs_mode" == "2" ]] || die "混淆选项无效"
  obfs_pass=""; [[ "$obfs_mode" != "2" ]] || obfs_pass="$(openssl rand -hex 24)"
  echo "HTTP/3 伪装响应："; echo "1) 反向代理"; echo "2) 本地静态网页"; echo "3) 不配置"
  masq_mode="$(ask '请选择 [1-3]' '1')"; masq_url=""; page_text=""; web_dir="$node_dir/www"
  case "$masq_mode" in
    1) masq_url="$(ask '伪装目标 HTTPS URL' 'https://www.example.com/')"; [[ "$masq_url" =~ ^https://[A-Za-z0-9.-]+(:[0-9]+)?(/[^[:space:]]*)?$ ]] || die "伪装 URL 格式不正确" ;;
    2) page_text="$(ask '静态网页标题' 'Welcome')" ;;
    3) ;;
    *) die "伪装选项无效" ;;
  esac
  old_service="$SERVICE"; old_config="$CONFIG"; old_unit="$UNIT"
  SERVICE="$old_service-n$node_id_key"; CONFIG="$node_dir/config.yaml"; UNIT="/etc/systemd/system/$SERVICE.service"
  mkdir -p "$node_dir"; chmod 700 "$node_dir"
  printf '%s\n' "$id" > "$node_dir/id.txt"; chmod 600 "$node_dir/id.txt"
  setup_outbound > "$node_dir/outbound.yaml"
  auth="$(openssl rand -hex 24)"; label="$(ask '客户端显示名称' "$id")"
  {
    printf 'listen: ":%s-%s"\n' "$pstart" "$pend"
    if [[ "$tls_mode" == "1" ]]; then
      printf 'tls:\n  cert: %s\n  key: %s\n  sniGuard: strict\n' "$(yaml_quote "$cert")" "$(yaml_quote "$key")"
    else
      printf 'acme:\n  domains:\n    - %s\n  email: %s\n' "$(yaml_quote "$domain")" "$(yaml_quote "$email")"
    fi
    printf 'auth:\n  type: password\n  password: %s\n' "$(yaml_quote "$auth")"
    if [[ "$obfs_mode" == "2" ]]; then printf 'obfs:\n  type: salamander\n  salamander:\n    password: %s\n' "$(yaml_quote "$obfs_pass")"; fi
    case "$masq_mode" in
      1) printf 'masquerade:\n  type: proxy\n  proxy:\n    url: %s\n    rewriteHost: true\n' "$(yaml_quote "$masq_url")" ;;
      2)
        mkdir -p "$web_dir"
        printf '<!doctype html><html><head><meta charset="utf-8"><title>%s</title></head><body><h1>%s</h1></body></html>\n' "$page_text" "$page_text" > "$web_dir/index.html"
        printf 'masquerade:\n  type: file\n  file:\n    dir: %s\n' "$(yaml_quote "$web_dir")"
        ;;
      3) ;;
    esac
    cat "$node_dir/outbound.yaml"
  } > "$CONFIG"
  rm -f "$node_dir/outbound.yaml"; chmod 600 "$CONFIG"
  CLIENT="$node_dir/client.yaml"; LINK="$node_dir/node-link.txt"; QR="$node_dir/node-qr.png"
  LINKS="$node_dir/links"; QRS="$node_dir/qr"
  make_client_artifacts "$domain" "$range" "$auth" "$([[ "$obfs_mode" == "2" ]] && echo yes || echo no)" "$obfs_pass" "$label" "$hop_interval" "$node_dir"
  write_service
  configure_firewall "$pstart" "$pend" "$([[ "$tls_mode" == "2" ]] && echo yes || echo no)"
  systemctl restart "$SERVICE"; sleep 2
  if ! systemctl is-active --quiet "$SERVICE"; then
    journalctl -u "$SERVICE" -n 60 --no-pager || true
    die "节点 $id 启动失败；配置保留在 $node_dir，可修复后执行 systemctl restart $SERVICE"
  fi
  info "节点 $id 已创建并运行。"
  echo "服务名：$SERVICE"; echo "配置目录：$node_dir"; echo "链接目录：$LINKS/"; echo "二维码目录：$QRS/"
  warn "请在云安全组放行 UDP $pstart-$pend；ACME HTTP-01 还需 TCP 80。"
}

managed_node_menu(){
  need_root; mkdir -p "$MULTI"
  echo "========== 多节点管理 =========="
  echo "1) 新增节点（独立 SOCKS5 落地出口）"
  echo "2) 查看所有节点状态"
  echo "3) 修改指定节点的 SOCKS5 / HTTP 出站代理"
  echo "4) 重启指定节点"
  echo "5) 删除指定节点"
  echo "0) 返回"
  local choice id cfg node_dir old_service old_config old_unit node_id_key local_node_service
  read -r -p "请选择 [0-5]: " choice
  case "$choice" in
    1) add_managed_node ;;
    2)
      echo "主节点：$(systemctl is-active "$SERVICE" 2>/dev/null || true)（$SERVICE）"
      while IFS= read -r cfg; do
        id="$(cat "$(dirname "$cfg")/id.txt" 2>/dev/null || basename "$(dirname "$cfg")")"
        node_id_key="$(basename "$(dirname "$cfg")")"
        if [[ "$node_id_key" =~ ^[a-f0-9]{20}$ ]]; then local_node_service="$SERVICE-n$node_id_key"; else local_node_service="$SERVICE-$node_id_key"; fi
        echo "$id：$(systemctl is-active "$local_node_service" 2>/dev/null || true)（$local_node_service）"
      done < <(find "$MULTI" -mindepth 2 -maxdepth 2 -type f -name config.yaml 2>/dev/null | sort)
      ;;
    3|4|5)
      id="$(ask '输入节点标识')"; validate_node_id "$id"
      node_id_key="$(node_key "$id")"
      node_dir="$MULTI/$node_id_key"
      if [[ ! -s "$node_dir/config.yaml" && -s "$MULTI/$id/config.yaml" ]]; then node_dir="$MULTI/$id"; node_id_key="$id"; fi
      [[ -s "$node_dir/config.yaml" ]] || die "节点不存在：$id"
      old_service="$SERVICE"; old_config="$CONFIG"; old_unit="$UNIT"
      if [[ "$node_id_key" =~ ^[a-f0-9]{20}$ ]]; then SERVICE="$old_service-n$node_id_key"; else SERVICE="$old_service-$id"; fi
      CONFIG="$node_dir/config.yaml"; UNIT="/etc/systemd/system/$SERVICE.service"
      case "$choice" in
        3) change_outbound ;;
        4) systemctl restart "$SERVICE"; systemctl --no-pager --full status "$SERVICE" || true ;;
        5)
          read -r -p "确认删除节点 $id？请输入 DELETE-$id: " confirm
          [[ "$confirm" == "DELETE-$id" ]] || { info "已取消"; return; }
          systemctl disable --now "$SERVICE" 2>/dev/null || true
          rm -f "$UNIT"; systemctl daemon-reload; rm -rf "$node_dir"
          info "节点 $id 已删除，其他节点不受影响。"
          ;;
      esac
      ;;
    0) return 0 ;;
    *) warn "无效选项" ;;
  esac
  SERVICE="hysteria2-hop"
  CONFIG="$BASE/config.yaml"
  UNIT="/etc/systemd/system/${SERVICE}.service"
}

# -------------------- v1.6.0 全自动节点诊断与安全修复 --------------------
diag_services(){
  printf '%s\n' "$SERVICE"
  find /etc/systemd/system -maxdepth 1 -type f -name "\${SERVICE}-n*.service" -printf '%f\n' 2>/dev/null | sed 's/\.service$//' | sort -u
}
diag_config_for(){
  local svc="$1" key
  if [[ "$svc" == "$SERVICE" ]]; then printf '%s' "$CONFIG"; return; fi
  key="$(printf '%s' "$svc" | sed "s/^\${SERVICE}-n//")"
  [[ -s "$MULTI/$key/config.yaml" ]] && printf '%s' "$MULTI/$key/config.yaml"
}

# v1.6.1 deep diagnostics; never print proxy credentials or full YAML.
diag_extract_range(){
  awk '/^[[:space:]]*listen:[[:space:]]*/ {v=$0;sub(/^[^:]*:[[:space:]]*/,"",v);gsub(/["\047[:space:]]/,"",v);if(match(v,/:?[0-9]+-[0-9]+$/)){x=substr(v,RSTART,RLENGTH);sub(/^:/,"",x);print x;exit}}' "$1"
}
diag_extract_domain(){
  awk '/^acme:/{a=1;t=0;next} /^tls:/{t=1;a=0;next} /^[^ ]/{if($0!~/^acme:/ && $0!~/^tls:/){a=0;t=0}} a && /^[[:space:]]*-[[:space:]]*/{v=$0;sub(/^[[:space:]]*-[[:space:]]*/,"",v);gsub(/["\047]/,"",v);print v;exit} t && /^[[:space:]]*sni:[[:space:]]*/{v=$0;sub(/^[^:]*:[[:space:]]*/,"",v);gsub(/["\047]/,"",v);print v;exit}' "$1"
}
diag_check_cert_pair(){
  local cert="$1" key="$2" domain="$3" cp kp expiry epoch days
  [[ -r "$cert" ]] || { echo "[故障] 证书文件不可读：$cert"; return; }
  [[ -r "$key" ]] || { echo "[故障] 私钥文件不可读：$key"; return; }
  openssl x509 -in "$cert" -noout >/dev/null 2>&1 || { echo "[故障] 证书不是可识别的 X.509 文件"; return; }
  openssl x509 -in "$cert" -noout -checkhost "$domain" >/dev/null 2>&1 && echo "[正常] 证书域名匹配" || echo "[故障] 证书域名不匹配"
  cp="$(openssl x509 -in "$cert" -pubkey -noout 2>/dev/null | openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')"
  kp="$(openssl pkey -in "$key" -pubout -outform DER 2>/dev/null | sha256sum | awk '{print $1}')"
  [[ -n "$cp" && "$cp" == "$kp" ]] && echo "[正常] 证书与私钥匹配" || echo "[故障] 证书与私钥不匹配或私钥不可读"
  expiry="$(openssl x509 -in "$cert" -noout -enddate 2>/dev/null | cut -d= -f2-)"
  epoch="$(date -d "$expiry" +%s 2>/dev/null || echo 0)"
  days=$(( (epoch-$(date +%s))/86400 ))
  echo "证书到期：$expiry（剩余约 $days 天）"
  (( days > 14 )) || echo "[警告] 证书已过期或将在 14 天内到期"
}
# SOCKS5 protocol probe; credentials are never read or printed.
diag_socks5_probe(){
  local host="$1" port="$2"
  command -v python3 >/dev/null 2>&1 || { echo "[提示] 未安装 Python 3，跳过 SOCKS5 协议探测"; return 3; }
  python3 - "$host" "$port" <<'PY'
import socket, struct, sys
host, port = sys.argv[1], int(sys.argv[2])
def exact(s,n):
 d=b""
 while len(d)<n:
  x=s.recv(n-len(d))
  if not x: raise OSError("connection closed")
  d+=x
 return d
try:
 with socket.create_connection((host,port),timeout=4) as s:
  s.settimeout(4); s.sendall(bytes([5,2,0,2])); ver,method=exact(s,2)
  if ver!=5 or method==255: print("[故障] SOCKS5 握手失败"); sys.exit(1)
  if method==2: print("[提示] SOCKS5 要求用户名/密码认证；本探测不会读取或尝试凭据"); sys.exit(2)
  if method!=0: print("[提示] SOCKS5 选择了不支持的认证方式"); sys.exit(2)
  s.sendall(bytes([5,3,0,1,0,0,0,0,0,0])); ver,rep,_,atyp=exact(s,4)
  if atyp==1: addr=socket.inet_ntop(socket.AF_INET,exact(s,4))
  elif atyp==4: addr=socket.inet_ntop(socket.AF_INET6,exact(s,16))
  elif atyp==3: addr=exact(s,exact(s,1)[0]).decode("idna","replace")
  else: raise OSError("invalid relay address type")
  rp=struct.unpack("!H",exact(s,2))[0]
  if rep==0: print("[正常] SOCKS5 UDP ASSOCIATE 请求被接受"); print("[提示] relay=%s:%d；尚未验证真实 UDP 数据转发"%(addr,rp)); sys.exit(0)
  print("[警告] UDP ASSOCIATE 被拒绝，状态码：%d"%rep); sys.exit(1)
except Exception as e: print("[故障] SOCKS5 协议探测失败：%s"%(str(e)[:160])); sys.exit(1)
PY
}
diag_network_checks(){
  local cfg="$1" domain="$2" range="$3" logs="$4" mode addr host port owner nginx_dump dns4 dns6
  dns4="$(getent ahostsv4 "$domain" 2>/dev/null | awk '!seen[$1]++{printf "%s ",$1}' | cut -c1-160)"
  dns6="$(getent ahostsv6 "$domain" 2>/dev/null | awk '!seen[$1]++{printf "%s ",$1}' | cut -c1-160)"
  echo "  [DNS] A：$( [[ -n "$dns4" ]] && echo "$dns4" || echo 无 IPv4 结果 )；AAAA：$( [[ -n "$dns6" ]] && echo "$dns6" || echo 无 IPv6 结果 )"
  if grep -q '^acme:' "$cfg"; then
    if ss -H -ltnp 2>/dev/null | grep -Eq '(:|\])80[[:space:]]'; then
      owner="$(ss -H -ltnp 2>/dev/null | awk '$4 ~ /:80$/ {print $NF}' | head -n1)"
      echo "  [ACME] TCP 80 有监听：$( [[ -n "$owner" ]] && echo "$owner" || echo 进程未知 )；仍需确认 HTTP-01 请求能到达 Hysteria"
      if command -v nginx >/dev/null 2>&1; then
        nginx_dump="$(nginx -T 2>&1 || true)"
        if grep -Fq "$domain" <<<"$nginx_dump"; then echo "  [ACME] Nginx 配置包含该域名；检查其 80 端口 server 的 challenge location/反代目标"
        elif [[ "$owner" == *nginx* ]]; then echo "  [警告] Nginx 占用 TCP 80，但配置中未检索到该域名的 server_name"; fi
      fi
    else echo "  [故障] 本机没有 TCP 80 监听；ACME HTTP-01 可能无法应答（同时检查云防火墙）"; fi
    grep -Eqi 'rateLimited|too many failed authorizations|HTTP 429' <<<"$logs" && echo "  [ACME] CA 已限流：停止重复申请，按 retry-after 时间等待"
  fi
  mode="$(awk '/^outbounds:/{o=1;next} o && /type:/{gsub(/["\047]/,"",$2);print $2;exit}' "$cfg")"
  case "$mode" in
    socks5)
      addr="$(awk '/^[[:space:]]*addr:/{v=$0;sub(/.*addr:[[:space:]]*/,"",v);gsub(/["\047]/,"",v);print v;exit}' "$cfg")"
      echo "  [出口] SOCKS5：$( [[ -n "$addr" ]] && echo "$addr" || echo 地址未识别 )（凭据已隐藏）"
      host="$(sed -E 's/^\[([^]]+)\]:([0-9]+)$/\1/;t; s/:([0-9]+)$//' <<<"$addr")"
      port="$(sed -nE 's/^.*:([0-9]+)$/\1/p' <<<"$addr")"
      if [[ -n "$host" && -n "$port" ]]; then
        diag_socks5_probe "$host" "$port" || true
      else echo "[故障] SOCKS5 地址格式无法解析；检查 host:port"; fi
      ;;
    http) echo "  [出口] HTTP/HTTPS 代理仅支持 TCP；不能作为 Hysteria UDP 转发出口" ;;
    direct) echo "  [出口] direct 直连" ;;
    *) echo "  [出口] 无法识别出站类型；请人工核对配置（不会显示配置正文）" ;;
  esac
  if [[ -n "$range" ]]; then
    echo "  [端口] UDP 监听（范围内最多显示 8 条）："
    ss -H -lunp 2>/dev/null | awk -v lo="$(cut -d- -f1 <<<"$range")" -v hi="$(cut -d- -f2 <<<"$range")" '{v=$4;if(match(v,/[0-9]+$/)){p=substr(v,RSTART,RLENGTH)+0;if(p>=lo && p<=hi)print "    "$0}}' | head -n 8
    if command -v nft >/dev/null 2>&1; then
      nft list ruleset 2>/dev/null | grep -Eq "$range|$(cut -d- -f1 <<<"$range")" && echo "  [防火墙] nftables 有可能相关的规则（需核对方向/协议/链）" || echo "  [防火墙] 未发现明显 nftables 端口文本匹配；不能据此断定放行"
    fi
    if command -v iptables >/dev/null 2>&1 && iptables -S 2>/dev/null | grep -Eq "$range|$(cut -d- -f1 <<<"$range")"; then echo "  [防火墙] iptables 有可能相关的规则（需人工核对）"; fi
  fi
}

diag_one(){
  local svc="$1" cfg active wd domain range first cert expiry epoch days ip logs key
  cfg="$(diag_config_for "$svc")"
  active="$(systemctl is-active "$svc" 2>/dev/null || true)"
  wd="$(systemctl show "$svc" -p WorkingDirectory --value 2>/dev/null || true)"
  echo
  echo "---- $svc ----"
  echo "服务状态：$active；工作目录：\${wd:-未设置（systemd 默认 /）}"
  echo "开机启动：$(systemctl is-enabled "$svc" 2>/dev/null || echo unknown)"
  echo "重启次数：$(systemctl show "$svc" -p NRestarts --value 2>/dev/null || echo unknown)"
  if [[ -z "$cfg" || ! -s "$cfg" ]]; then echo "[故障] 找不到节点配置：$cfg"; return; fi
  domain="$(diag_extract_domain "$cfg")"
  range="$(diag_extract_range "$cfg")"
  echo "配置：$cfg"
  echo "域名/SNI：\${domain:-未识别}；UDP 范围：\${range:-未识别}"
  if [[ -n "$domain" ]]; then
    ip="$(getent ahostsv4 "$domain" 2>/dev/null | awk 'NR==1{print $1}')"
    echo "DNS A 解析：\${ip:-失败/无 IPv4 记录}"
    if grep -q '^acme:' "$cfg"; then
      echo "[提示] ACME 证书由 Hysteria/certmagic 管理；缓存位置取决于 acme.dir 与服务工作目录。"
      echo "       不再假定证书一定存放在 /root/acme；请结合服务日志和菜单 13 核对缓存状态。"
    else
      cert="$(awk '/^[[:space:]]*cert:/{v=$0;sub(/^[^:]*:[[:space:]]*/,"",v);gsub(/["\047]/,"",v);print v;exit}' "$cfg")"
      key="$(awk '/^[[:space:]]*key:/{v=$0;sub(/^[^:]*:[[:space:]]*/,"",v);gsub(/["\047]/,"",v);print v;exit}' "$cfg")"
      if [[ -n "$cert" && -n "$key" ]]; then diag_check_cert_pair "$cert" "$key" "$domain"
      else echo "[故障] 未能从 TLS 配置中识别证书/私钥路径"; fi
    fi
  fi
  if [[ -n "$range" ]]; then
    first="\${range%%-*}"
    if ss -H -lun 2>/dev/null | grep -Eq "[:.]$first$"; then echo "[正常] 检测到首端口 $first/UDP 监听"
    else echo "[故障] 未检测到首端口 $first/UDP 监听"; fi
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q 'Status: active'; then
      ufw status 2>/dev/null | grep -F "$range" >/dev/null && echo "[提示] UFW 中发现端口范围规则，请人工核对 UDP/方向" || echo "[警告] UFW 未发现完全匹配的端口范围规则"
    else echo "[提示] UFW 未启用/未安装；云厂商安全组无法从 VPS 内部验证"; fi
  fi
  logs="$(journalctl -u "$svc" -n 100 --no-pager 2>/dev/null || true)"
  if [[ -n "$domain" ]]; then diag_network_checks "$cfg" "$domain" "$range" "$logs"; fi
  if grep -Eqi 'rateLimited|too many failed authorizations|HTTP 429' <<<"$logs"; then
    echo "[故障] 检测到 Let's Encrypt HTTP 429 限流；不要连续重启/重复申请"
    grep -Ei 'rateLimited|retry after' <<<"$logs" | tail -n 2 | sed 's/^/  /'
  fi
  if grep -Eqi 'challenge.*(failed|error)|authorization.*(invalid|failed)' <<<"$logs"; then echo "[故障] ACME 验证异常：检查 DNS、TCP 80、Nginx challenge 转发"; fi
  if grep -Eqi 'address already in use|failed to listen|bind:' <<<"$logs"; then echo "[故障] 端口绑定失败：检查端口冲突和其他服务"; fi
  if grep -Eqi 'invalid config|yaml:|failed to load server config' <<<"$logs"; then echo "[故障] 配置加载失败：检查 YAML、字段和核心版本"; fi
  if grep -Eqi 'permission denied|no such file' <<<"$logs"; then echo "[故障] 文件路径/权限问题：检查证书、私钥、工作目录"; fi
}
diagnose_all(){
  need_root
  local svc report_dir report
  report_dir="/root/hy2-diagnostics"; mkdir -p "$report_dir"; chmod 700 "$report_dir"
  report="$report_dir/diagnosis-$(date +%Y%m%d-%H%M%S).txt"
  {
    echo "Hysteria 2 Manager v$VERSION 诊断报告 - $(date -Is)"
    . /etc/os-release 2>/dev/null; echo "系统：\${PRETTY_NAME:-unknown}；内核：$(uname -r)；架构：$(uname -m)"
    echo "核心：$("$BIN" version 2>&1 | head -n1 || true)"
    echo "公网 IPv4：$(curl -4fsS --connect-timeout 4 --max-time 6 https://api.ipify.org 2>/dev/null || echo 无法获取)"
    echo "时间同步：$(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo 未知)"
    echo "UFW：$(ufw status 2>/dev/null | head -n1 || echo 未安装/不可用)"
    echo
    echo "========== 节点检查 =========="
    while IFS= read -r svc; do [[ -n "$svc" ]] && diag_one "$svc"; done < <(diag_services)
    echo
    echo "========== 限制说明 =========="
    echo "本机无法确认云厂商安全组、远端网络 UDP 丢包、客户端网络限制及上游 SOCKS5 是否支持 UDP。"
    echo "报告不输出配置正文和认证密码；分享链接、IP、域名和邮箱仍可能属于隐私信息。"
  } 2>&1 | tee "$report"
  chmod 600 "$report"
  info "诊断报告已保存：$report"
}
repair_managed_services(){
  need_root
  local svc dir logs answer
  echo "将为本管理器主节点和多节点设置 WorkingDirectory=/root、启动频率保护。"
  echo "不会修改 Nginx、防火墙规则、云安全组、节点密码或出站代理。"
  read -r -p "确认修复？输入 FIX: " answer
  [[ "$answer" == "FIX" ]] || { info "已取消"; return 0; }
  mkdir -p "$BACKUP"; chmod 700 "$BACKUP"
  while IFS= read -r svc; do
    [[ -n "$svc" ]] || continue
    dir="/etc/systemd/system/$svc.service.d"
    mkdir -p "$dir"
    [[ ! -f "$dir/10-hy2-manager.conf" ]] || cp -a "$dir/10-hy2-manager.conf" "$BACKUP/$svc.dropin.$(date +%Y%m%d-%H%M%S).bak"
    cat > "$dir/10-hy2-manager.conf" <<'EOF'
[Unit]
StartLimitIntervalSec=300
StartLimitBurst=5

[Service]
WorkingDirectory=/root
RestartSec=10
EOF
    chmod 644 "$dir/10-hy2-manager.conf"
    info "$svc：已写入工作目录修复"
  done < <(diag_services)
  systemctl daemon-reload
  while IFS= read -r svc; do
    [[ -n "$svc" ]] || continue
    logs="$(journalctl -u "$svc" -n 100 --no-pager 2>/dev/null || true)"
    if grep -Eqi 'rateLimited|too many failed authorizations|HTTP 429' <<<"$logs"; then
      systemctl stop "$svc" 2>/dev/null || true
      warn "$svc：发现 ACME 429，已停止重试风暴；请按日志 retry after 时间等待后再启动"
    else
      systemctl restart "$svc" || true
      sleep 3
      systemctl is-active --quiet "$svc" && info "$svc：重启后运行正常" || warn "$svc：仍未运行，请重新诊断并查看日志"
    fi
  done < <(diag_services)
  info "修复流程结束；请重新运行全面诊断验证结果。"
}
diagnostics_menu(){
  need_root
  echo "========== 全自动节点诊断与安全修复 =========="
  echo "1) 全面诊断（只读）"
  echo "2) 自动修复安全项目（systemd 工作目录/启动频率保护）"
  echo "3) 重新生成诊断报告（便于分享）"
  echo "0) 返回"
  local choice
  read -r -p "请选择 [0-2]: " choice
  case "$choice" in
    1) diagnose_all ;;
    2) diagnose_all; repair_managed_services ;;
    3) diagnose_all ;;
    0) return 0 ;;
    *) warn "无效选项" ;;
  esac
}

# -------------------- v1.8.0 Telegram monitoring and scheduled restart --------------------
monitoring_setup(){
  need_root
  local token chat interval tmp
  echo 'Telegram 通知配置（Bot Token 和 Chat ID 仅写入 root-only 文件）'
  token="$(ask 'Telegram Bot Token')"
  chat="$(ask 'Telegram Chat ID')"
  [[ "$token" =~ ^[0-9]{5,}:[A-Za-z0-9_-]{20,}$ ]] || die 'Telegram Bot Token 格式不正确'
  [[ "$chat" =~ ^-?[0-9]{5,}$ ]] || die 'Telegram Chat ID 格式不正确'
  echo '定时重启间隔：'
  echo '1) 24 小时（默认）'
  echo '2) 自定义（6-720 小时）'
  local choice
  choice="$(ask '请选择 [1/2]' '1')"
  case "$choice" in
    1) interval=24 ;;
    2) interval="$(ask '输入间隔小时数 [6-720]')"; [[ "$interval" =~ ^[0-9]+$ ]] && (( interval >= 6 && interval <= 720 )) || die '自定义间隔必须为 6-720 小时' ;;
    *) die '无效选项' ;;
  esac
  mkdir -p "$BASE" /var/lib/hy2-watchdog
  chmod 700 "$BASE" /var/lib/hy2-watchdog
  tmp="$(mktemp)"
  if ! curl -fL --retry 3 --connect-timeout 10 --max-time "$DOWNLOAD_TIMEOUT" "$WATCHDOG_RAW_URL" -o "$tmp"; then rm -f "$tmp"; die '无法下载 Telegram 监控组件' ; fi
  bash -n "$tmp" || { rm -f "$tmp"; die '监控组件语法检查失败，拒绝安装'; }
  install -m 0750 "$tmp" /usr/local/sbin/hy2-watchdog
  rm -f "$tmp"
  umask 077
  cat > "$BASE/monitor.env" <<EOF
TELEGRAM_BOT_TOKEN="$token"
TELEGRAM_CHAT_ID="$chat"
RESTART_INTERVAL_HOURS="$interval"
EOF
  chmod 600 "$BASE/monitor.env"
  cat > /etc/systemd/system/hy2-watchdog.service <<'EOF'
[Unit]
Description=Hysteria2 node health watchdog
After=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/hy2-watchdog health
EOF
  cat > /etc/systemd/system/hy2-watchdog.timer <<'EOF'
[Unit]
Description=Run Hysteria2 health watchdog every minute

[Timer]
OnBootSec=2min
OnUnitActiveSec=1min
AccuracySec=15s
Unit=hy2-watchdog.service

[Install]
WantedBy=timers.target
EOF
  cat > /etc/systemd/system/hy2-scheduled-restart.service <<'EOF'
[Unit]
Description=Scheduled restart of manager-owned Hysteria2 nodes

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/hy2-watchdog restart
EOF
  cat > /etc/systemd/system/hy2-scheduled-restart.timer <<EOF
[Unit]
Description=Scheduled Hysteria2 node restart timer

[Timer]
OnBootSec=${interval}h
OnUnitActiveSec=${interval}h
AccuracySec=5min
Unit=hy2-scheduled-restart.service

[Install]
WantedBy=timers.target
EOF
  systemctl daemon-reload
  systemctl enable --now hy2-watchdog.timer hy2-scheduled-restart.timer
  info 'Telegram 故障监控已启用（每分钟检查一次）'
  info "所有受管理节点的定时重启已设置为每 ${interval} 小时一次"
  warn '首次定时重启将在完整间隔后执行；故障通知在检测到状态变化时发送。'
  warn 'ACME HTTP 429 限流期间会跳过该节点的定时重启。'
  warn '请勿分享 /etc/hysteria2-hop/monitor.env；其中包含 Telegram Bot Token。'
}

monitoring_status(){
  echo '========== 监控与定时重启状态 =========='
  systemctl --no-pager status hy2-watchdog.timer hy2-scheduled-restart.timer 2>/dev/null || true
  systemctl list-timers --all 'hy2-*' --no-pager 2>/dev/null || true
  if [[ -r "$BASE/monitor.env" ]]; then
    local interval
    interval="$(awk -F= '/^RESTART_INTERVAL_HOURS=/{gsub(/"/,"",$2);print $2}' "$BASE/monitor.env")"
    echo "定时重启间隔：${interval:-未知} 小时"
    echo 'Telegram Token：已配置（不显示密钥）'
  else echo 'Telegram 通知：尚未配置'; fi
}

monitoring_menu(){
  need_root
  echo '========== 自动监控 / Telegram 通知 / 定时重启 =========='
  echo '1) 配置或修改 Telegram 通知与定时重启'
  echo '2) 查看监控状态'
  echo '3) 立即执行一次健康检查'
  echo '4) 立即执行一次定时重启（会重启全部受管理节点）'
  echo '0) 返回'
  local choice confirm
  read -r -p '请选择 [0-4]: ' choice
  case "$choice" in
    1) monitoring_setup ;;
    2) monitoring_status ;;
    3) /usr/local/sbin/hy2-watchdog health ;;
    4) read -r -p '确认重启所有受管理节点？输入 RESTART-ALL: ' confirm; [[ "$confirm" == RESTART-ALL ]] || { info '已取消'; return 0; }; /usr/local/sbin/hy2-watchdog restart ;;
    0) return 0 ;;
    *) warn '无效选项' ;;
  esac
}

menu(){
  if [[ $EUID -eq 0 ]]; then
    install_shortcut >/dev/null 2>&1 || warn "未能安装 hy2 快捷命令；当前菜单仍可继续使用。"
  fi
  echo "=================================================="
  echo " Hysteria 2 Port-Hopping Manager v${VERSION}"
  echo "=================================================="
  echo "1) 安装 / 重新配置节点"
  echo "2) 更新 Hysteria 核心"
  echo "3) 查看服务状态"
  echo "4) 查看最近日志"
  echo "5) 重启服务"
  echo "6) 备份配置"
  echo "7) 重新生成三个客户端链接和二维码"
  echo "8) 查看节点链接"
  echo "9) 修改 SOCKS5 / HTTP 出站代理（不重建节点）"
  echo "10) 卸载服务和核心（保留配置）"
  echo "11) 彻底清理：删除节点、配置、二维码、链接及 hy2 命令"
  echo "12) 检查并更新管理器（从 GitHub 获取最新版本）"
  echo "13) 查看 TLS / ACME 证书状态"
  echo "14) 开机自启动设置"
  echo "15) 多节点管理（节点标识支持中文、/、.、-）"
  echo "16) 全自动节点诊断与安全修复"
  echo "17) 自动监控 / Telegram 通知 / 定时重启"
  echo "0) 退出"
  read -r -p "请选择 [0-17]: " choice
  case "$choice" in
    1) install_or_configure ;;
    2) update_core ;;
    3) status ;;
    4) logs ;;
    5) restart ;;
    6) backup ;;
    7) regenerate_artifacts ;;
    8) show_link ;;
    9) change_outbound ;;
    10) uninstall ;;
    11) purge_everything ;;
    12) update_manager ;;
    13) certificate_status ;;
    14) autostart_settings ;;
    15) managed_node_menu ;;
    16) diagnostics_menu ;;
    17) monitoring_menu ;;
    0) exit 0 ;;
    *) die "无效选项" ;;
  esac
}
if [[ "${HY2_MANAGER_TEST:-0}" != "1" ]]; then
  menu
fi

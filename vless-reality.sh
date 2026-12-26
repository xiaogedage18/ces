#!/usr/bin/env bash
# Xray VLESS + Vision + REALITY | Debian 12+ / Ubuntu 22.04+ | amd64 / arm64
# bash vless-reality.sh [install|show|status|restart|logs]
# 可选：PORT=8443 SERVER=你的公网地址 TARGET=目标域名 bash vless-reality.sh
# SERVER 支持 IPv4、裸 IPv6 或直连域名。TARGET 留空自动选。配置仅保存在本机。
set -Eeuo pipefail
umask 077
export LC_ALL=C
D=/etc/vless-reality
UNIT=/etc/systemd/system/vless-reality.service
S=vless-reality.service
VER=v26.11.9
work=
pending=0
info(){ printf '\033[1;36m%s\033[0m\n' "$*" >&2; }
fail(){ printf '\033[1;31m错误：%s\033[0m\n' "$*" >&2; exit 1; }
cleanup(){
  local rc=$?
  set +e
  if ((pending)); then
    systemctl disable --now "$S" >/dev/null 2>&1
    rm -f "$UNIT"
    systemctl daemon-reload
    rm -f "$D"/{xray,config.json,node.txt}
    rmdir "$D"
    info "启动未完成，已尝试撤销本次安装。"
  fi
  if [[ -n $work ]]; then rm -rf -- "$work"; fi
  exit "$rc"
}
show(){
  [[ -s $D/node.txt ]] || fail "没有找到节点信息"
  info "以下链接含登录凭据，请勿公开分享"
  cat "$D/node.txt"
}
probe(){
  local h=$1 data t i
  data=$(timeout 8 openssl s_client -connect "$h:443" -servername "$h" -tls1_3 -alpn h2 -verify_hostname "$h" -verify_return_error </dev/null 2>&1) || return 1
  grep -q 'ALPN protocol: h2' <<<"$data" || return 1
  for i in 1 2 3; do
    t=$(curl -q --noproxy '*' --tlsv1.3 --http2 -fsS --connect-timeout 4 --max-time 8 -o /dev/null -w '%{time_starttransfer}' "https://$h/" 2>/dev/null) || return 1
    printf '%s\n' "$t" >> "$work/$h.times"
  done
  printf '%s %s\n' "$(sort -n "$work/$h.times" | sed -n '2p')" "$h" > "$work/$h.ok"
}
choose(){
  local hosts=(www.nvidia.com www.samsung.com www.amd.com) h
  if [[ -n $TARGET ]]; then hosts=("$TARGET"); fi
  for h in "${hosts[@]}"; do (probe "$h" || true) & done
  wait
  compgen -G "$work/*.ok" >/dev/null || fail "没有通过 TLS 1.3、h2 和 HTTPS 检查的目标。请检查网络或指定 TARGET"
  sort -n "$work"/*.ok > "$work/results"
  awk '{printf "  %-28s %.0f ms\n",$2,$1*1000}' "$work/results" >&2
  TARGET=$(awk 'NR==1{print $2}' "$work/results")
}
render(){
cat > "$work/config.json" <<EOF
{
  "log":{"loglevel":"warning"},
  "inbounds":[{
    "listen":"::","port":$PORT,"protocol":"vless",
    "settings":{"clients":[{"id":"$uuid","flow":"xtls-rprx-vision"}],"decryption":"none"},
    "streamSettings":{"network":"raw","security":"reality","realitySettings":{
      "show":false,"target":"$TARGET:443","serverNames":["$TARGET"],
      "privateKey":"$priv","shortIds":["$sid"]
    }}
  }],
  "outbounds":[{"protocol":"freedom"},{"tag":"block","protocol":"blackhole"}],
  "routing":{"domainStrategy":"IPOnDemand","rules":[
    {"type":"field","ip":["0.0.0.0/8","10.0.0.0/8","100.64.0.0/10","127.0.0.0/8","169.254.0.0/16","172.16.0.0/12","192.168.0.0/16","::/128","::1/128","fc00::/7","fe80::/10"],"outboundTag":"block"}
  ]}
}
EOF
cat > "$work/node.txt" <<EOF
VLESS + Vision + REALITY
服务器 $SERVER    TCP $PORT
SNI $TARGET    指纹 chrome
UUID $uuid
公钥 $pub
Short ID $sid

vless://$uuid@$addr:$PORT?encryption=none&security=reality&flow=xtls-rprx-vision&type=tcp&sni=$TARGET&fp=chrome&pbk=$pub&sid=$sid#VLESS-REALITY-$PORT
EOF
}
keys(){
  local pair
  uuid=$("$work/xray" uuid | tr -d '\r')
  sid=$(openssl rand -hex 8)
  pair=$("$work/xray" x25519 | tr -d '\r')
  priv=$(awk '/^PrivateKey:/{print $NF}' <<<"$pair")
  pub=$(awk '/^(Password|PublicKey)/{print $NF}' <<<"$pair")
  [[ $priv =~ ^[a-zA-Z0-9_-]{43}$ && $pub =~ ^[a-zA-Z0-9_-]{43}$ && $uuid =~ ^[0-9a-f-]{36}$ && $sid =~ ^[a-f0-9]{16}$ ]] || fail "密钥生成失败"
}
main(){
  ((EUID==0)) || fail "请以 root 运行"
  info "━━ Xray  ·  VLESS + Vision + REALITY  ·  $VER ━━"
  case ${1:-install} in
    show) show; return;;
    status) systemctl status "$S" --no-pager; return;;
    logs) journalctl -u "$S" -n 60 --no-pager; return;;
    restart) systemctl restart "$S"; systemctl is-active "$S"; return;;
    install) ;;
    *) fail "可用命令 install / show / status / restart / logs";;
  esac
  if [[ -s $D/node.txt && -f $UNIT ]]; then info "已有配置，保留原密钥和端口"; systemctl is-active "$S" || info "服务未运行，请查看 logs"; show; return; fi
  [[ -d /run/systemd/system && -x /usr/bin/apt-get ]] || fail "需要运行 systemd 的 Debian 或 Ubuntu"
  [[ $(systemctl --version | awk 'NR==1{print $2}') -ge 247 ]] || fail "需要 systemd 247 或以上"
  [[ ! -e $D && ! -L $D && ! -e $UNIT && ! -L $UNIT ]] || fail "已有同名文件或目录，未覆盖"
  if systemctl cat "$S" >/dev/null 2>&1; then fail "已有同名服务"; fi
  PORT=${PORT:-443}
  TARGET=${TARGET:-}
  SERVER=${SERVER:-}
  [[ $PORT =~ ^[1-9][0-9]{0,4}$ ]] && ((PORT<=65535)) || fail "端口必须是 1 到 65535"
  case $(uname -m) in
    x86_64) arch=64; sha=b651f7e1d9966ee2c1b1ee1bf8b52c72771824d3065dce96bbc8bcc19ed95f82;;
    aarch64|arm64) arch=arm64-v8a; sha=64ed6858982a7f5eb85d88b811089063bd4f17561f4c8f44e0f1dc8e6f6430be;;
    *) fail "仅支持 x86_64 和 ARM64";;
  esac
  info "[1/5] 检查依赖和 TCP 端口"
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ca-certificates curl unzip openssl iproute2 python3
  used=$(ss -Hltn "sport = :$PORT")
  [[ -z $used ]] || fail "TCP $PORT 已使用，可用 PORT=8443 bash vless-reality.sh 重试"
  if [[ -z $SERVER ]]; then
    SERVER=$(curl -q -4fsS --max-time 8 https://api.ipify.org || curl -q -6fsS --max-time 8 https://api64.ipify.org) || fail "请用 SERVER 指定公网地址"
    python3 -c 'import ipaddress,sys;sys.exit(not ipaddress.ip_address(sys.argv[1]).is_global)' "$SERVER" || fail "未获取到公网 IP"
  fi
  python3 - "$SERVER" "$TARGET" <<'PY'
import sys,ipaddress,re
def domain(s):
    return len(s)<=253 and '.' in s and not s.split('.')[-1].isdigit() and all(re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?',p) for p in s.split('.'))
s,t=sys.argv[1:]
if not domain(s):
    if '%' in s or not ipaddress.ip_address(s).is_global: sys.exit("SERVER 需要公网地址")
if t and not domain(t): sys.exit("TARGET 仅填完整域名")
PY
  addr=$SERVER
  if [[ $SERVER == *:* ]]; then addr="[$SERVER]"; fi
  work=$(mktemp -d /etc/.vless-install.XXXXXXXX)
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP
  info "[2/5] 检查目标站，按 VPS 到目标的首字节时间中位数排序"
  choose
  info "[3/5] 下载并校验 Xray 官方发布包"
  curl -q -fSL --retry 3 --connect-timeout 12 --max-time 180 --proto '=https' "https://github.com/XTLS/Xray-core/releases/download/$VER/Xray-linux-$arch.zip" -o "$work/x.zip"
  printf '%s  %s\n' "$sha" "$work/x.zip" | sha256sum -c -
  unzip -p "$work/x.zip" xray > "$work/xray"
  chmod 755 "$work/xray"
  info "[4/5] 本地生成密钥并检查配置"
  keys
  render
  "$work/xray" run -test -config "$work/config.json"
  cat > "$work/unit" <<EOF
[Unit]
Description=Xray VLESS Vision REALITY
After=network-online.target
Wants=network-online.target
[Service]
DynamicUser=yes
LoadCredential=config.json:$D/config.json
ExecStart=$D/xray run -config %d/config.json
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
PrivateTmp=yes
ProtectSystem=strict
ProtectHome=yes
Restart=on-failure
RestartSec=5
LimitNOFILE=65536
[Install]
WantedBy=multi-user.target
EOF
  info "[5/5] 启用服务并检查监听"
  mkdir -m 755 "$D"
  pending=1
  install -m 755 "$work/xray" "$D/xray"
  install -m 600 "$work/config.json" "$work/node.txt" "$D/"
  install -m 644 "$work/unit" "$UNIT"
  systemctl daemon-reload
  systemctl enable --now "$S"
  sleep 2
  pid=$(systemctl show -p MainPID --value "$S")
  if ! systemctl is-active --quiet "$S" || ! ss -Hlntp "sport = :$PORT" | grep -F "pid=$pid," >/dev/null; then
    journalctl -u "$S" -n 20 --no-pager || true
    fail "未确认 Xray 监听端口"
  fi
  pending=0
  info "本机监听正常。请确认云安全组及主机防火墙允许 TCP $PORT。"
  show
  info "再次查看：bash vless-reality.sh show"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi

#!/usr/bin/env bash
# HY2 | Ubuntu 22.04+ / Debian 12+ | systemd | amd64, arm64
# bash hysteria2.sh [install|show|client|check|preview]
# New hosts only: SERVER=your.entry.example PORT=2944 bash hysteria2.sh
# Existing matching nodes retain both passwords, private key, certificate and UDP port.
# Self-signed TLS: a client MUST enforce pinSHA256. Keep the link private.
set +x
set -Eeuo pipefail
umask 077
export LC_ALL=C
V=2.14.1
S=hysteria-server.service
U=/etc/systemd/system/$S
D=/etc/hysteria
C=$D/config.yaml
K=$D/certs/key.pem
T=$D/certs/cert.pem
Y=/opt/hysteria2_client.yaml
B=/usr/local/bin/hysteria
w='' old=0 changed=0 was_active=0 restart_attempted=0 committed=0
user=hysteria
fresh_files=()
# Keep all terminal decoration away from generated configuration and URI files.
ui_init(){
 RED='' GREEN='' YELLOW='' CYAN='' PURPLE='' WHITE='' RESET='' LINK='' LINK_END=''
 interactive=0
 if [[ -z ${NO_COLOR+x} && ${TERM:-} != dumb ]]; then
   if [[ -t 2 ]]; then
     interactive=1
     RED=$'\033[1;31m'; GREEN=$'\033[1;32m'; YELLOW=$'\033[1;33m'
     CYAN=$'\033[1;36m'; PURPLE=$'\033[1;35m'; WHITE=$'\033[1;37m'; RESET=$'\033[0m'
   fi
   if [[ -t 1 ]]; then LINK=$'\033[1;93;40m'; LINK_END=$'\033[0m'; fi
 fi
}
ui_init
stages=('检查系统与服务' '检查依赖' '确认入口和 UDP 端口' '筛选域名' '检查 Hysteria 内核'
        '准备认证信息及证书' '生成配置和证书指纹' '应用本机配置' '核实 UDP 监听' '检查防火墙')
step=0 total=${#stages[@]} pending=0 live_line=0 fw_note='保持现有规则'
bar_width=22
rule='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
ui_break(){
 if ((live_line)); then printf '\n' >&2; live_line=0; fi
}
say(){ ui_break; printf '%s  • %s%s\n' "$CYAN" "$*" "$RESET" >&2; }
warn(){ ui_break; printf '%s  ! %s%s\n' "$YELLOW" "$*" "$RESET" >&2; }
die(){ ui_break; printf '%s  ✗ %s%s\n' "$RED" "$*" "$RESET" >&2; exit 1; }
banner(){
 local cols=${COLUMNS:-80}
 if ((interactive)) && command -v tput >/dev/null; then cols=$(tput cols 2>/dev/null) || cols=80; fi
 if [[ $cols =~ ^[0-9]{1,3}$ ]] && ((10#$cols < 68)); then
   bar_width=10
   rule='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
 fi
 printf '\n%s%s%s\n' "$CYAN" "$rule" "$RESET" >&2
 printf '  %sHysteria 2%s   %sSalamander%s   %sUDP%s\n' "$YELLOW" "$RESET" "$PURPLE" "$RESET" "$WHITE" "$RESET" >&2
 printf '%s%s%s\n' "$CYAN" "$rule" "$RESET" >&2
}
progress(){
 local n=$1 sign=$2 color=$3 filled empty count
 count=$((n*bar_width/total))
 printf -v filled '%*s' "$count" ''
 printf -v empty '%*s' "$((bar_width-count))" ''
 printf '  %s%s %02d/%02d%s  %s[%s%s%s]%s %3d%%  %s%s%s' \
    "$color" "$sign" "$step" "$total" "$RESET" "$CYAN" "$GREEN" "${filled// /#}" \
    "$CYAN${empty// /-}" "$RESET" "$((100*n/total))" "$WHITE" "${stages[step-1]}" "$RESET" >&2
}
finish_step(){
 if ((pending)); then
   if ((live_line)); then printf '\r\033[2K' >&2; live_line=0; fi
   progress "$step" '✓' "$GREEN"
   printf '\n' >&2
   pending=0
 fi
}
next_step(){
 finish_step
 step=$((step+1))
 pending=1
 if ((interactive)); then
   progress "$((step-1))" '›' "$CYAN"
   live_line=1
 else
   printf '  > %02d/%02d  %s\n' "$step" "$total" "${stages[step-1]}" >&2
 fi
}
print_link(){
 local uri=$1 title=${2:-'节点链接  ·  请复制完整一行，勿公开'}
 if [[ -t 1 ]]; then
   printf '\n%s%s%s\n  %s%s%s\n\n' "$GREEN" "$rule" "$RESET" "$GREEN" "$title" "$RESET" >&2
 fi
 printf '%s%s%s\n' "$LINK" "$uri" "$LINK_END"
 if [[ -t 1 ]]; then printf '\n%s%s%s\n' "$GREEN" "$rule" "$RESET" >&2; fi
}
valid_port(){ [[ $1 =~ ^[1-9][0-9]{3,4}$ ]] && (( $1>=1024 && $1<=65535 )); }
valid_name(){
 local n part
 local -a labels
 n=$1
 [[ $n =~ ^[A-Za-z0-9.-]+$ ]] || return 1
 [[ ${#n} -le 253 && $n == *.* && $n != *. && $n != *..* && $n != .* ]] || return 1
 IFS=. read -ra labels <<<"$n"
 for part in "${labels[@]}"; do
   [[ $part =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || return 1
 done
 [[ ! $n =~ ^[0-9.]+$ ]]
}
valid_ipv4(){
 local q
 local -a parts
 [[ $1 =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || return 1
 IFS=. read -ra parts <<<"$1"
 for q in "${parts[@]}"; do
   [[ $q == 0 || $q != 0* ]] && ((10#$q<=255)) || return 1
 done
 ((10#${parts[0]}>0 && 10#${parts[0]}<224 && 10#${parts[0]}!=127))
}
# A short allowlist, no range discovery. Each sample uses a fresh direct HTTPS
# connection. No credentials are sent. Never follow a redirect to another site.
default_candidates='www.nvidia.com,www.apple.com,www.microsoft.com,www.cloudflare.com'
probe_once(){
 local domain=$1 result rc status version verified elapsed location
 probe_error=''
 if result=$(curl -q -s --noproxy '*' --proto '=https' --tlsv1.3 --tls-max 1.3 \
    --http2 --head --connect-timeout 3 --max-time 5 -o /dev/null \
    -w '%{http_code}|%{http_version}|%{ssl_verify_result}|%{time_appconnect}|%{redirect_url}' \
    "https://$domain/"); then
   :
 else
   rc=$?
   case $rc in
     6) probe_error='DNS 解析失败';;
     7) probe_error='TCP 连接失败';;
     28) probe_error='请求超时';;
     35) probe_error='TLS 1.3 握手失败';;
     60|77) probe_error='证书或 CA 校验失败';;
     *) probe_error="curl 错误 $rc";;
   esac
   return 1
 fi
 IFS='|' read -r status version verified elapsed location <<<"$result"
 [[ $verified == 0 ]] || { probe_error='证书校验失败'; return 1; }
 [[ $version == 2 || $version == 2.0 ]] || { probe_error='未协商 HTTP/2'; return 1; }
 case $status in
   2[0-9][0-9]) ;;
   301|302|303|307|308)
     case "${location,,}" in
       "https://$domain/"*|"https://$domain:443/"*) ;;
       *) probe_error='跨域、非 HTTPS 或无效跳转'; return 1;;
     esac;;
   *) probe_error="HTTP $status"; return 1;;
 esac
 [[ $elapsed =~ ^[0-9]+[.][0-9]+$ ]] || { probe_error='没有有效握手计时'; return 1; }
 sample_us=$(awk -v t="$elapsed" 'BEGIN {printf "%.0f", t*1000000}')
 ((sample_us>0)) || { probe_error='握手计时无效'; return 1; }
 return 0
}
format_ms(){ printf '%d.%03d' "$(($1/1000))" "$(($1%1000))"; }
select_sni(){
 local csv=${SNI_CANDIDATES-$default_candidates} domain seen=',' best='' best_us=0 sample_us=0 probe_error=''
 local -a names
 if [[ ${SNI:-auto} != auto ]]; then
   valid_name "$SNI" || die 'SNI 应为 auto 或单个域名'
   csv=$SNI
 fi
 [[ -n $csv && $csv != ,* && $csv != *, && $csv != *,,* && $csv =~ ^[a-zA-Z0-9.,-]+$ ]] ||
   die '候选域名请用逗号分隔，不要写端口、空格或 URL'
 IFS=, read -ra names <<<"${csv,,}"
 ((${#names[@]} <= 8)) || die '候选列表最多 8 个域名'
 for domain in "${names[@]}"; do
   valid_name "$domain" || die "域名无效：$domain"
 done
 [[ $(curl -q -V 2>/dev/null) == *HTTP2* ]] || die '需要支持 HTTP/2 的 curl'
 say '每站只测一次，选取通过 TLS 1.3、HTTP/2 和证书检查且连接最快的域名。'
 for domain in "${names[@]}"; do
   [[ $seen != *",$domain,"* ]] || continue
   seen+="$domain,"
   if probe_once "$domain"; then
     printf '  %s✓%s %-24s  %s%s ms%s\n' "$GREEN" "$RESET" "$domain" "$WHITE" "$(format_ms "$sample_us")" "$RESET" >&2
     if [[ -z $best ]] || ((sample_us < best_us)); then
       best=$domain
       best_us=$sample_us
     fi
   else
     warn "$domain  $probe_error，跳过"
   fi
 done
 [[ -n $best ]] || die '此次无合格域名，未改动节点'
 sni=$best
 say "选定 $sni，连接耗时 $(format_ms "$best_us") ms"
}
help_text(){
 cat <<'HELP'
bash hysteria2.sh [install|show|client|check|preview]
  install    新装或更新兼容的原版节点。每个候选域名只测一次，选定后固定。
  show       显示带证书指纹的私密链接
  client     输出原生 Hysteria 2 客户端 YAML，含密码
  check      检查服务、UDP 监听、证书及客户端指纹，不输出密码
  preview    离线预览，不执行安装
新装选项：PORT=2944（默认随机可用 UDP 端口） SERVER=公网 IPv4 或域名
通用选项：SNI=auto 或指定一个域名；SNI_CANDIDATES=www.nvidia.com,www.apple.com
自动放行仅限已启用的 UFW，可用 OPEN_UFW=0 关闭。不会自动启用防火墙。
已安装节点保留原端口、两种密码、证书与私钥。改域名会重启 HY2，随后需更新客户端。
仅支持此脚本或兼容原版生成的标准文件；不合并其他自定义部署。
自签名证书通过 pinSHA256 校验。客户端必须支持该字段，不要仅开启跳过校验。
HELP
}
preview(){
 local i
 banner
 warn '演示模式，不联网、不安装'
 for ((i=0;i<total;i++));do next_step;done
 finish_step
 print_link 'hysteria2://DEMO@example.invalid:2944/?sni=example.invalid#HY2-DEMO' '演示链接（不可使用）'
}
# Never source YAML or pass credentials as arguments to external programs.
existing(){
 local x
 for x in "$C" "$T" "$K" "$Y"; do
   [[ -f $x && ! -L $x ]] || die '已有文件不完整或存在符号链接，未覆盖'
 done
 grep -Fxq '  cert: /etc/hysteria/certs/cert.pem' "$C" &&
 grep -Fxq '  key: /etc/hysteria/certs/key.pem' "$C" &&
 grep -Fxq '  type: salamander' "$C" &&
 grep -Fxq '  type: password' "$C" &&
 grep -Fxq '    rewriteHost: true' "$C" || die '非匹配版本的配置，未覆盖'
 port=$(sed -nE 's/^listen: :([0-9]+)$/\1/p' "$C")
 valid_port "$port" || die '原 UDP 端口无法识别'
 auth=$(sed -nE "s/^  password: '?([A-Za-z0-9_-]+)'?$/\1/p" "$C")
 obfs=$(sed -nE "s/^    password: '?([A-Za-z0-9_-]+)'?$/\1/p" "$C")
 [[ $auth =~ ^[A-Za-z0-9_-]+$ && $obfs =~ ^[A-Za-z0-9_-]+$ ]] || die '原密码格式不兼容，不会重置'
 old_sni=$(sed -nE 's|^    url: https://([A-Za-z0-9.-]+)$|\1|p' "$C")
 valid_name "$old_sni" || die '无法识别原域名'
 sni=$old_sni
 host=$(sed -nE "s/^server: ([A-Za-z0-9.-]+):$port$/\1/p" "$Y")
 valid_name "$host" || valid_ipv4 "$host" || die '原客户端入口与 UDP 端口不匹配'
 local client_auth client_obfs
 client_auth=$(sed -nE "s/^auth: '?([A-Za-z0-9_-]+)'?$/\1/p" "$Y")
 client_obfs=$(sed -nE "s/^    password: '?([A-Za-z0-9_-]+)'?$/\1/p" "$Y")
 [[ $auth == "$client_auth" && $obfs == "$client_obfs" ]] || die '服务端与客户端密码不一致，保留原文件'
}
cert_info(){
 local crt=$1 key=$2 pub1 pub2
 openssl x509 -checkend 0 -noout -in "$crt" >/dev/null || die '证书已过期或无法读取，未替换'
 pub1=$(openssl x509 -in "$crt" -pubkey -noout)
 pub2=$(openssl pkey -in "$key" -passin pass: -pubout)
 [[ -n $pub1 && $pub1 == "$pub2" ]] || die '证书和私钥不匹配，未修改'
 pin=$(openssl x509 -in "$crt" -outform DER | sha256sum | awk '{print $1}')
 [[ $pin =~ ^[a-f0-9]{64}$ ]] || die '无法获得证书指纹'
}
show_node(){
 local uri
 uri="hysteria2://$auth@$host:$port/?sni=$sni&obfs=salamander&obfs-password=$obfs&insecure=1&pinSHA256=$pin&up=30&down=100#HY2-$port"
 print_link "$uri"
}
new_credentials(){
 auth=$(openssl rand -hex 24)
 obfs=$(openssl rand -hex 24)
 [[ $auth =~ ^[0-9a-f]{48}$ && $obfs =~ ^[0-9a-f]{48}$ && $auth != "$obfs" ]] || die '随机凭据生成失败'
 # A node-specific certificate is bound by fingerprint, independently of the public site.
 openssl req -new -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
   -keyout "$w/key.pem" -out "$w/cert.pem" -days 3650 -sha256 \
   -subj "/CN=HY2-$(openssl rand -hex 8)" -addext 'basicConstraints=critical,CA:FALSE' \
   -addext 'extendedKeyUsage=serverAuth' >/dev/null 2>&1 || die '生成证书失败'
 cert_info "$w/cert.pem" "$w/key.pem"
}
server_yaml(){
 cat <<EOF
# HY2 local configuration
listen: :$port
tls:
  cert: /etc/hysteria/certs/cert.pem
  key: /etc/hysteria/certs/key.pem
  sniGuard: dns-san
obfs:
  type: salamander
  salamander:
    password: '$obfs'
quic:
  initStreamReceiveWindow: 26843545
  maxStreamReceiveWindow: 26843545
  initConnReceiveWindow: 67108864
  maxConnReceiveWindow: 67108864
  maxIdleTimeout: 30s
  maxIncomingStreams: 1024
  disablePathMTUDiscovery: false
bandwidth:
  up: 1000 mbps
  down: 1000 mbps
ignoreClientBandwidth: true
speedTest: true
disableUDP: false
udpIdleTimeout: 60s
auth:
  type: password
  password: '$auth'
masquerade:
  type: proxy
  proxy:
    url: https://$sni
    rewriteHost: true
    insecure: false
EOF
}
client_yaml(){
 cat <<EOF
server: $host:$port
auth: '$auth'
tls:
  sni: $sni
  insecure: true
  pinSHA256: "$pin"
obfs:
  type: salamander
  salamander:
    password: '$obfs'
fastOpen: true
lazy: true
socks5:
  listen: 127.0.0.1:1080
http:
  listen: 127.0.0.1:1080
EOF
}
stage_configs(){
 if ((old)); then
   # Keep custom speed limits, auth, port, QUIC and client listeners intact.
   sed -E -e "s|^    url: https://[A-Za-z0-9.-]+$|    url: https://$sni|" \
          -e "s|^  sni: [A-Za-z0-9.-]+$|  sni: $sni|" "$C" > "$w/server"
   sed -E -e '/^  pinSHA256:/d' -e "s|^  sni: [A-Za-z0-9.-]+$|  sni: $sni|" \
          -e "s|^  insecure: true$|  insecure: true\\n  pinSHA256: \"$pin\"|" "$Y" > "$w/client"
 else
   server_yaml > "$w/server"
   client_yaml > "$w/client"
 fi
 grep -Fxq "    url: https://$sni" "$w/server" &&
 grep -Fxq "  sni: $sni" "$w/client" &&
 grep -Fxq "  pinSHA256: \"$pin\"" "$w/client" || die '旧文件结构不符合预期，未写入'
}
listen_ok(){
 local pid
 pid=$(systemctl show "$S" -p MainPID --value) || return 1
 [[ $pid =~ ^[1-9][0-9]*$ ]] && systemctl is-active --quiet "$S" &&
   ss -Hlunp "sport = :$port" | grep -F "pid=$pid," >/dev/null
}
wait_service(){
 local n
 for n in {1..10}; do
   if listen_ok; then sleep 1; listen_ok && return 0; fi
   sleep 1
 done
 return 1
}
pick_port(){
 local used i
 port=${PORT:-}
 if [[ -n $port ]]; then
   valid_port "$port" || die '端口范围 1024–65535'
   used=$(ss -Hlun "sport = :$port")
   [[ -z $used ]] || die "UDP $port 已占用"
   return 0
 fi
 for i in {1..60}; do
   port=$((2000+RANDOM%7001))
   used=$(ss -Hlun "sport = :$port")
   [[ -n $used ]] || return 0
 done
 die '无法分配 UDP 端口'
}
get_core(){
 local arch digest meter=-s
 case $(uname -m) in
 x86_64|amd64) arch=amd64; digest=365d2ad2c8c3c5318930ed85f9ed2c204154af4159da327d44253f66fc200115;;
 aarch64|arm64) arch=arm64; digest=01dc94b66fbe0b59e8ccfcc9884bf86436f705aa85d5ad91b41e4392edc2ac18;;
 *) die '新装仅支持 Linux amd64 和 arm64';;
 esac
 if ((interactive)); then meter=--progress-bar; fi
 ui_break
 curl -q -fSL "$meter" --connect-timeout 12 --max-time 240 --retry 3 \
   --proto '=https' --proto-redir '=https' \
   "https://github.com/HyNetworks/hysteria/releases/download/app/v$V/hysteria-linux-$arch" -o "$w/hysteria"
 printf '%s  %s\n' "$digest" "$w/hysteria" | sha256sum -c - >/dev/null || die '官方内核校验失败，停止安装'
}
unit_file(){
 cat <<'UNIT'
[Unit]
Description=Hysteria 2 Server
After=network-online.target
Wants=network-online.target
[Service]
User=hy2-local
Group=hy2-local
ExecStart=/usr/local/bin/hysteria server --disable-update-check -c /etc/hysteria/config.yaml
Restart=on-failure
RestartSec=5
UMask=0077
NoNewPrivileges=yes
ProtectSystem=strict
PrivateTmp=yes
ProtectHome=yes
LimitNOFILE=65536
[Install]
WantedBy=multi-user.target
UNIT
}
# Do not enable UFW, open a range, or change policies, SSH or other rules.
firewall(){
 local state
 if [[ ${OPEN_UFW:-1} == 0 ]] || ! command -v ufw >/dev/null; then
   fw_note="未修改防火墙，请核实 UDP $port"; return 0
 fi
 if ! state=$(ufw status); then fw_note='读取 UFW 失败，请手动确认'; return 0; fi
 if ! grep -q '^Status: active' <<<"$state"; then fw_note='UFW 未启用，保持原状'; return 0; fi
 if grep -Eq "(^|[[:space:]])$port(/udp)?([[:space:]]|$)" <<<"$state"; then
   fw_note="已有规则，请确认 UDP $port 已允许"; return 0
 fi
 if ((old)); then fw_note="已有节点不更改防火墙，请核实 UDP $port"; return 0; fi
 if ufw allow "$port/udp" comment "hy2-local-$port" >/dev/null; then
   fw_note="已放行 UDP $port"
 else
   fw_note="未能自动放行，请检查 UDP $port"
 fi
}
# Write files through a private temporary path on the destination filesystem.
atomic_file(){
 local src=$1 dest=$2 mode=$3 owner=$4 tmp
 tmp=$(mktemp "$dest.tmp.XXXXXXXX") || return 1
 if install -o "$owner" -g root -m "$mode" "$src" "$tmp" && mv -fT -- "$tmp" "$dest"; then
   return 0
 fi
 rm -f -- "$tmp"
 return 1
}
new_file(){
 local src=$1 dest=$2
 [[ ! -e $dest && ! -L $dest ]] || die "文件已存在，未覆盖 $dest"
 atomic_file "$src" "$dest" "$3" "$4"
 fresh_files+=("$dest")
}
prepare_new(){
 local dir
 user=hy2-local
 if ! id -u "$user" >/dev/null 2>&1; then
   useradd --system --user-group -M -d /nonexistent -s /usr/sbin/nologin "$user"
 else
   [[ $(id -un "$user") == "$user" && $(id -gn "$user") == "$user" && $(id -u "$user") != 0 ]] || die '专用服务账户异常'
 fi
 for dir in "$D" "$D/certs" /opt /usr/local/bin; do
   [[ -d $dir ]] || install -d -m755 "$dir"
 done
 new_file "$w/hysteria" "$B" 755 root
 new_file "$w/cert.pem" "$T" 644 root
 new_file "$w/key.pem" "$K" 600 "$user"
 new_file "$w/server" "$C" 600 "$user"
 new_file "$w/client" "$Y" 600 root
 unit_file > "$w/unit"
 new_file "$w/unit" "$U" 644 root
 systemctl daemon-reload
 restart_attempted=1
 systemctl enable --now --quiet "$S"
}
apply_old(){
 # Restrict the original files in place; keep certificate & key bytes identical.
 chmod 600 "$K" "$C" "$Y"
 chown "$user:root" "$K" "$C"
 chown root:root "$Y"
 cp -p -- "$C" "$w/old-server"
 cp -p -- "$Y" "$w/old-client"
 changed=1
 if ! cmp -s "$w/client" "$Y"; then atomic_file "$w/client" "$Y" 600 root; fi
 if ! cmp -s "$w/server" "$C"; then
   atomic_file "$w/server" "$C" 600 "$user"
   restart_attempted=1
   systemctl restart "$S"
 elif (( ! was_active )); then
   restart_attempted=1
   systemctl start "$S"
 fi
}
rollback_old(){
 atomic_file "$w/old-server" "$C" 600 "$user" || return 1
 atomic_file "$w/old-client" "$Y" 600 root || return 1
 if ((restart_attempted)); then
   if ((was_active)); then systemctl restart "$S" && wait_service || return 1
   else systemctl stop "$S" || return 1
   fi
 fi
 return 0
}
cleanup(){
 local rc=$? keep=0 f
 trap - EXIT INT TERM HUP
 set +e
 if ((rc && !committed)); then
   ui_break
   if ((step>0)); then warn "第 $step 步未完成"; fi
   if ((changed)); then
     if rollback_old; then warn '已恢复原配置'
     else keep=1; warn "自动恢复未完成，请检查 $w 下的备份，勿公开"
     fi
   elif (( ! old )); then
     if ((restart_attempted)); then
       systemctl disable --now "$S" >/dev/null 2>&1
       if systemctl is-active --quiet "$S"; then keep=1; warn '服务仍在运行，暂不清理'; fi
     fi
     if (( ! keep && ${#fresh_files[@]} )); then
       for f in "${fresh_files[@]}"; do rm -f -- "$f"; done
       systemctl daemon-reload
     fi
   fi
 fi
 if [[ $keep == 0 && $w == /opt/.hy2local.???????? ]]; then rm -rf -- "$w"; fi
 exit "$rc"
}
inspect_existing(){
 local exec_line
 existing
 cert_info "$T" "$K"
 exec_line=$(systemctl show "$S" -p ExecStart --value)
 [[ $exec_line == *"/usr/local/bin/hysteria server "* && $exec_line == *"/etc/hysteria/config.yaml"* ]] ||
   die '不是原版的标准 HY2 服务，拒绝覆盖'
 user=$(systemctl show "$S" -p User --value)
 user=${user:-root}
 [[ $user =~ ^[a-zA-Z_][a-zA-Z0-9_-]*$ ]] && id -u "$user" >/dev/null || die '无法确认服务账户'
 if systemctl is-active --quiet "$S"; then was_active=1; fi
 if ((was_active)); then listen_ok || die '服务实际端口和文件不符，请检查原节点'; fi
}
install_node(){
 local x
 banner
 next_step
 [[ ${OPEN_UFW:-1} =~ ^[01]$ ]] || die 'OPEN_UFW 仅支持 1 或 0'
 for x in "$D" "$D/certs" "$K" "$T" "$C" "$Y" "$U" "$B"; do
   [[ ! -L $x ]] || die "发现符号链接，拒绝修改 $x"
 done
 if [[ -e $C ]]; then old=1
 else
   for x in "$K" "$T" "$Y" "$U" "$B"; do [[ ! -e $x ]] || die "已有 $x，未覆盖"; done
   if systemctl cat "$S" >/dev/null 2>&1; then die '其他 HY2 服务已存在，未覆盖'; fi
 fi
 next_step
 for x in curl ss openssl sha256sum; do
   if ! command -v "$x" >/dev/null; then
     ui_break
     if command -v apt-get >/dev/null; then
       apt-get update >&2
       DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates iproute2 openssl coreutils >&2
     elif command -v dnf >/dev/null; then
       dnf install -y curl ca-certificates iproute openssl coreutils >&2
     else die "缺少依赖 $x"; fi
     break
   fi
 done
 next_step
 if ((old)); then
   inspect_existing
   say "检测到原 HY2，保留 UDP $port、认证密码、混淆密码和证书。"
   warn '域名变化会重启 HY2。旧链接如已泄露仍可能有效。'
 else
   pick_port
   host=${SERVER:-}
   if [[ -z $host ]]; then
     host=$(curl -q -4fsS --max-time 10 https://api.ipify.org) || die '请指定 SERVER=公网IPv4或域名'
   fi
   valid_ipv4 "$host" || valid_name "$host" || die 'SERVER 应为入口 IPv4 或域名'
 fi
 next_step
 select_sni
 next_step
 if [[ ! -d /opt ]]; then install -d -m755 /opt; fi
 w=$(mktemp -d /opt/.hy2local.XXXXXXXX)
 if ((old)); then [[ -x $B ]] || die '本机 HY2 程序不存在，未修改'
 else get_core; fi
 next_step
 if (( ! old )); then new_credentials; fi
 next_step
 stage_configs
 next_step
 if ((old)); then apply_old; else prepare_new; fi
 next_step
 wait_service || die 'HY2 服务未正常监听，请检查本机服务日志'
 committed=1
 next_step
 firewall
 finish_step
 printf '\n%s%s%s\n' "$GREEN" "$rule" "$RESET" >&2
 say "HY2 已监听 UDP $port · SNI $sni"
 say "$fw_note。请检查云安全组。"
 say "证书 SHA256：$pin"
 say "客户端配置 $Y。仅使用能校验证书指纹的客户端，重新导入以下链接。"
 show_node
}
main(){
 local action=${1:-install}
 case "$action" in -h|--help|help) help_text; return;; preview) preview; return;; esac
 ((EUID==0)) || die '请使用 root 或 sudo bash hysteria2.sh'
 [[ $(uname -s) == Linux && -d /run/systemd/system ]] || die '需要 Linux 和 systemd'
 exec 9>/run/hy2-local-install.lock
 flock -n 9 || die '已有安装任务正在进行'
 trap cleanup EXIT
 trap 'exit 130' INT TERM HUP
 case "$action" in
   install) install_node;;
   show) existing; cert_info "$T" "$K"; show_node;;
   client) existing; cert_info "$T" "$K"; grep -Fxq "  pinSHA256: \"$pin\"" "$Y" || die '请先运行新版安装命令以写入指纹'; cat "$Y";;
   check)
     inspect_existing
     listen_ok || die '未监听'
     grep -Fxq "  pinSHA256: \"$pin\"" "$Y" || die '客户端指纹缺失或不匹配'
     say "本机 UDP $port 已监听，证书与客户端指纹一致，域名 $sni"
     ;;
   *) help_text; exit 2;;
 esac
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi

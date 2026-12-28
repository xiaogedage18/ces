#!/usr/bin/env bash
# AnyTLS + REALITY / sing-box 1.14.10. Independent of VLESS V3, HY2, s-ui and the original AnyTLS installer.
# Ubuntu 22.04+ / Debian 12+, systemd, amd64 or arm64. Run as root.
# bash anytls3.sh install     # select once per explicit install, including re-runs
# Re-running install may restart this service. Do not run it during live trading.
# SNI_CANDIDATES=www.nvidia.com,www.apple.com bash anytls3.sh install
# SNI=www.nvidia.com bash anytls3.sh install   # validate just one choice
# SERVER=your.vps.example PORT=30057 OPEN_UFW=0 bash anytls3.sh install
# bash anytls3.sh preview | show | check | test | coexist | watch 60 | status | uninstall YES
# NO_COLOR=1 disables ANSI output. Redirect show to export the plain URI.
# https://github.com/SagerNet/sing-box/releases/tag/v1.14.10
# https://github.com/alireza0/s-ui/blob/v1.7.0/service/routing.go
# New credentials are generated locally; existing installations are left alone. Do not run with bash -x.
set -Eeuo pipefail
umask 077
export LC_ALL=C
V=1.14.10
D=/opt/sb-anytls-v3
S=sb-anytls-v3.service
U=/etc/systemd/system/$S
workdir='' child='' made=0 unitmade=0 fw_pending=0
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
stages=('检查系统与安装目录' '检查运行依赖' '检查端口与入口地址' '筛选握手域名' '下载 sing-box 内核'
        '核验 SHA256 并解压' '生成密钥与节点配置' '校验服务端和客户端配置'
        '安装文件与注册服务' '启动服务并检查监听' '核对防火墙和服务状态')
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
 printf '  %sAnyTLS V3%s   %sREALITY%s   %ssing-box %s%s\n' "$YELLOW" "$RESET" "$PURPLE" "$RESET" "$WHITE" "$V" "$RESET" >&2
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
show_node(){
 local uri
 IFS= read -r uri < "$D/node.txt" || die '节点文件读取失败'
 [[ $uri == anytls://* && $uri != *[[:cntrl:]]* ]] || die '节点链接格式异常'
 print_link "$uri"
}
summary(){
 local title=${1:-'安装完成 · 本机已监听'}
 printf '\n%s%s%s\n' "$GREEN" "$rule" "$RESET" >&2
 printf '  %s✓ %s%s\n' "$GREEN" "$title" "$RESET" >&2
 printf '  %s入口  %s%s:%s%s   %sTCP · REALITY%s\n' "$CYAN" "$YELLOW" "$host" "$port" "$RESET" "$WHITE" "$RESET" >&2
 printf '  %sSNI   %s%s%s   %s指纹 Chrome%s\n' "$CYAN" "$WHITE" "$sni" "$RESET" "$PURPLE" "$RESET" >&2
 printf '  %sUFW   %s%s%s\n' "$CYAN" "$WHITE" "$fw_note" "$RESET" >&2
}
preview(){
 local i host=example.invalid port=30057 sni=www.nvidia.com fw_note='仅作演示'
 banner
 warn '效果预览 · 不安装、不联网、不读取已有节点'
 for ((i=0; i<total; i++)); do next_step; done
 finish_step
 summary '安装完成示例 · 未执行安装'
 print_link 'anytls://DEMO@example.invalid:30057?security=reality#AnyTLS-V3-DEMO' '示例链接 · 不可用于连接'
}
help_text(){
cat <<'HELP'
使用：bash anytls3.sh [命令]
  preview        只预览终端效果，不读取密钥、不联网、不安装
  install        新装和手动重跑均筛选握手域名。默认端口 30057，使用 Reality
                 已安装节点保留端口、密码和密钥。仅在域名改变时重启并更新链接
  show           输出节点链接（含凭据，不要公开）
  client         输出独立 sing-box 客户端 JSON（含凭据，默认本机端口 10869）
  coexist        只读检查 VLESS V3、HY2、AnyTLS 与 UFW，不需要先安装本节点
  check          检查二进制、服务、配置、监听与 UFW 状态
  status         显示服务状态
  test           从 VPS 回环自测 Reality + AnyTLS + 外部 HTTPS，不重启服务
  watch [秒]     在重新登录 ATAS 时观察本服务 TCP 连接，仅显示状态、端口和数量
  restart        验证配置并重启本服务，将断开该节点现有连接
  uninstall YES  删除本服务及本次创建的 UFW 规则和密钥，不能恢复
安装变量：PORT=30057 SNI=auto OPEN_UFW=1|0
默认候选：www.nvidia.com、www.apple.com、www.microsoft.com、www.cloudflare.com
自定义列表：SNI_CANDIDATES=www.nvidia.com,www.apple.com（最多 8 个，逗号分隔）
只检测指定域名：SNI=www.nvidia.com 优先于候选列表
每次手动运行安装时，每个候选域名仅检测 1 次。选定后不监测、不切换，重启也不筛选。
实盘期间避免运行 install。只想取链接请用 show。已安装节点重新筛选时必须处于运行状态。
SERVER=入口公网 IPv4 或域名；未填写时会通过 api.ipify.org 查询出口 IPv4。
独立服务 sb-anytls-v3，不改动 s-ui、VLESS、HY2、SSH、系统 DNS、MTU 或内核设置。
HELP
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
params(){
 port=${PORT:-30057}
 sni=${SNI:-auto}
 host=${SERVER:-}
 fw=${OPEN_UFW:-1}
 valid_port "$port" || die 'PORT 范围为 1024–65535'
 [[ $sni == auto ]] || valid_name "$sni" || die 'SNI 应为 auto 或单个域名'
 [[ -z $host ]] || valid_name "$host" || valid_ipv4 "$host" || die 'SERVER 应为域名或 IPv4 地址'
 [[ $fw == 1 || $fw == 0 ]] || die 'OPEN_UFW 只能为 0 或 1'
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
asset(){
 case "$1" in
 x86_64|amd64) arch=amd64; hash=735c69efe07748af75f29ab5cb6c75b233980cc8591cb8439b037e2d1d1d00ef;;
 aarch64|arm64) arch=arm64; hash=93eb704158172adbc85b44670a3dc547db43efd4613a99400e84fdc079de7578;;
 *) die '仅支持 Linux amd64 / arm64';;
 esac
 pkg="sing-box-$V-linux-$arch"
}
# Values interpolated below are validated or generated locally.
server_json(){
cat <<EOF
{
  "log":{"level":"warn"},
  "dns":{
    "servers":[{"type":"local","tag":"local"},{"type":"https","tag":"public","server":"1.1.1.1"}],
    "rules":[],"final":"public"
  },
  "inbounds":[{
    "type":"anytls","tag":"anytls-$port","listen":"::","listen_port":$port,
    "users":[{"name":"at3","password":"$password"}],
    "tls":{"enabled":true,"server_name":"$sni",
      "reality":{"enabled":true,"handshake":{"server":"$sni","server_port":443},
        "private_key":"$priv","short_id":["$sid","$sid2","$sid3","$sid4"]}
    }
  }],
  "outbounds":[{"type":"direct","tag":"direct"}],
  "route":{
    "default_domain_resolver":"local",
    "rules":[
      {"action":"sniff"},
      {"protocol":["dns"],"action":"hijack-dns"},
      {"action":"resolve","server":"local"},
      {"ip_is_private":true,"ip_cidr":["100.64.0.0/10","::ffff:100.64.0.0/106"],"action":"reject"}
    ],"final":"direct"
  }
}
EOF
}
# Native sing-box fallback if the client does not import Reality fields from anytls://.
client_json(){
cat <<EOF
{
  "log":{"level":"warn"},
  "dns":{"servers":[{"type":"local","tag":"local"}]},
  "inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":10869}],
  "outbounds":[{"type":"anytls","tag":"proxy","server":"$host","server_port":$port,
    "password":"$password",
    "tls":{"enabled":true,"server_name":"$sni","utls":{"enabled":true,"fingerprint":"chrome"},
      "reality":{"enabled":true,"public_key":"$pub","short_id":"$sid"}}
  }],
  "route":{"default_domain_resolver":"local","final":"proxy"}
}
EOF
}
node_uri(){
 printf 'anytls://%s@%s:%s?security=reality&sni=%s&fp=chrome&pbk=%s&sid=%s#AnyTLS-V3-%s\n' "$password" "$host" "$port" "$sni" "$pub" "$sid" "$port"
}
unit_file(){
cat <<'UNIT'
[Unit]
Description=Standalone sing-box AnyTLS V3
After=network-online.target
Wants=network-online.target
[Service]
DynamicUser=yes
LoadCredential=config.json:/opt/sb-anytls-v3/config.json
ExecStart=/opt/sb-anytls-v3/sing-box run -c ${CREDENTIALS_DIRECTORY}/config.json
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
Restart=on-failure
RestartSec=5
LimitNOFILE=65536
[Install]
WantedBy=multi-user.target
UNIT
}
keygen(){
 local pair
 password=$(openssl rand -hex 24)
 pair=$("$1" generate reality-keypair | tr -d '\r')
 priv=$(awk '/^PrivateKey:/{print $2}' <<<"$pair")
 pub=$(awk '/^PublicKey:/{print $2}' <<<"$pair")
 [[ $password =~ ^[a-f0-9]{48}$ && $priv =~ ^[A-Za-z0-9_-]{43}$ && $pub =~ ^[A-Za-z0-9_-]{43}$ && $pub != "$priv" ]] || die '生成密钥失败'
 sid=$(openssl rand -hex 8)
 sid2=$(openssl rand -hex 4)
 sid3=$(openssl rand -hex 5)
 sid4=$(openssl rand -hex 6)
}
fetch(){
 local meter=-s
 if ((interactive)) && [[ $1 == https://github.com/* ]]; then meter=--progress-bar; fi
 curl -q -fSL "$meter" --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 10 --max-time 150 "$@"
}
# Do not enable UFW, change policies, or replace existing rules.
fw_open(){
 local state
 [[ $fw == 1 ]] || { fw_note="已跳过，请检查 TCP $port"; return 0; }
 if ! command -v ufw >/dev/null; then fw_note='未安装，未修改防火墙'; return 0; fi
 state=$(ufw status)
 if ! grep -q '^Status: active' <<<"$state"; then fw_note='未启用，保持原状'; return 0; fi
 if grep -Eq "(^|[[:space:]])$port(/tcp)?([[:space:]]|$)" <<<"$state"; then
   fw_note="已有规则，未更改。请核实 TCP $port 是否放行"
   return 0
 fi
 marker=sb-at3-$(openssl rand -hex 8)
 printf '%s\n' "$marker" > "$D/ufw-tag"
 fw_pending=1
 ufw allow "$port/tcp" comment "$marker" >/dev/null
 state=$(ufw status)
 grep -Fq "$marker" <<<"$state" || die 'UFW 未确认新规则，请检查已有范围规则或使用 OPEN_UFW=0'
 fw_note="已添加 TCP $port 放行规则"
}
fw_close(){
 local tag lines num i
 [[ -f $D/ufw-tag ]] || return 0
 tag=$(<"$D/ufw-tag")
 [[ $tag =~ ^sb-at3-[a-f0-9]{16}$ ]] || return 1
 command -v ufw >/dev/null || return 1
 for i in 1 2 3; do
   lines=$(ufw status numbered) || return 1
   grep -q '^Status: active' <<<"$lines" || return 1
   num=$(awk -v t="$tag" -v p="$port/tcp" '$NF==t && index($0,p) && /ALLOW/ {sub(/^[[:space:]]*\[[[:space:]]*/, ""); sub(/\].*$/, ""); print;exit}' <<<"$lines")
   if [[ -z $num ]]; then
     if grep -Fq "$tag" <<<"$lines"; then return 1; fi
     return 0
   fi
   [[ $num =~ ^[0-9]+$ ]] || return 1
   ufw --force delete "$num" || return 1
 done
 return 1
}
listens(){
 local pid=$1 p=$2
 [[ $pid =~ ^[1-9][0-9]*$ ]] && ss -Hlntp "sport = :$p" | grep -F "pid=$pid," >/dev/null
}
alive(){
 local pid
 pid=$(systemctl show -p MainPID --value "$S") || return 1
 systemctl is-active --quiet "$S" && listens "$pid" "$port"
}
wait_server(){
 local i
 for i in {1..12}; do
   if alive; then sleep 2; alive && return 0; fi
   sleep 1
 done
 return 1
}
owned(){
 [[ -d $D && ! -L $D && -f $D/anytls-port && ! -L $U && -f $U ]] && cmp -s "$D/unit" "$U" || die '未安装或服务文件被改动，为避免冲突已停止'
 port=$(<"$D/anytls-port")
 valid_port "$port" || die '本地端口记录无效'
}
remove_data(){
 rm -f -- "$D"/{sing-box,config.json,client.json,node.txt,unit,anytls-port,ufw-tag,checksums}
 rmdir "$D" || say '目录中还有其他内容，已保留目录'
}
cleanup(){
 local rc=$?
 trap - EXIT INT HUP TERM
 set +e
 if ((rc && pending)); then
   ui_break
   printf '%s  ✗ %02d/%02d  %s未完成（退出码 %s）%s\n' "$RED" "$step" "$total" "${stages[step-1]}" "$rc" "$RESET" >&2
   if ((made || unitmade || fw_pending)); then warn '正在撤销本次安装的改动'; fi
 fi
 if [[ -n $child ]]; then kill "$child" 2>/dev/null; wait "$child" 2>/dev/null; fi
 if ((switch_pending)); then
   if ! restore_files; then
     warn "自动恢复失败，原配置保存在 $workdir/before，请勿公开其内容"
     exit 1
   fi
 fi
 if ((fw_pending)); then
   fw_close || say "未完全撤销 UFW 规则，请核查标记 $marker"
 fi
 if ((unitmade)); then
   systemctl disable --now "$S" >/dev/null 2>&1
   if systemctl is-active --quiet "$S"; then
     say '仍在运行，保留服务和目录以便排查'
     made=0
   else
     rm -f -- "$U"
     systemctl daemon-reload
   fi
 fi
 if ((made)); then remove_data; fi
 if [[ $workdir == /opt/.sbat3.???????? ]]; then rm -rf -- "$workdir"; fi
 exit "$rc"
}
verify(){
 (cd "$D"; sha256sum -c checksums)
 "$D/sing-box" check -c "$D/config.json"
 "$D/sing-box" check -c "$D/client.json"
}
install_node(){
 local used ver c ip
 banner
 if [[ -f $D/anytls-port && -f $U ]]; then
   refresh_sni
   return 0
 fi
 next_step
 params
 [[ ! -e $D && ! -L $D && ! -e $U && ! -L $U ]] || die '目录或服务已存在，未筛选或覆盖。已有节点请用 show'
 if systemctl cat "$S" &>/dev/null; then die '同名服务已存在'; fi
 ver=$(systemctl --version | awk 'NR==1{print $2}')
 [[ $ver =~ ^[0-9]+$ ]] && ((ver>=247)) || die '需要 systemd 247+'
 asset "$(uname -m)"
 next_step
 for c in curl openssl ss tar gzip sha256sum; do
   if ! command -v "$c" >/dev/null; then
     command -v apt-get >/dev/null || die "缺少依赖 $c"
     ui_break
     apt-get update >&2
     DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates openssl iproute2 tar gzip coreutils >&2
     break
   fi
 done
 next_step
 used=$(ss -Hlnt "sport = :$port")
 [[ -z $used ]] || die "TCP $port 已占用，请用 PORT=其他端口 安装"
 if [[ -r /proc/sys/net/ipv6/conf/all/disable_ipv6 && $(</proc/sys/net/ipv6/conf/all/disable_ipv6) == 1 ]]; then
   die '本配置需要 :: 双栈监听。系统已禁用 IPv6，未改动内核设置'
 fi
 if [[ -r /proc/sys/net/ipv6/bindv6only && $(</proc/sys/net/ipv6/bindv6only) == 1 ]]; then
   warn '主机限制 IPv6 监听，请确认 IPv4 可达性'
 fi
 if [[ -z $host ]]; then
   ip=$(fetch -4 https://api.ipify.org) || die '请手动指定 SERVER=公网IPv4或域名'
   valid_ipv4 "$ip" || die '获取地址失败，请指定 SERVER'
   host=$ip
 fi
 next_step
 select_sni
 workdir=$(mktemp -d /opt/.sbat3.XXXXXXXX)
 next_step
 ui_break
 fetch "https://github.com/SagerNet/sing-box/releases/download/v$V/$pkg.tar.gz" -o "$workdir/core.tgz"
 next_step
 printf '%s  %s\n' "$hash" "$workdir/core.tgz" | sha256sum -c - >/dev/null || die '下载包 SHA256 校验失败'
 tar -xOzf "$workdir/core.tgz" "$pkg/sing-box" > "$workdir/sing-box"
 chmod 700 "$workdir/sing-box"
 next_step
 keygen "$workdir/sing-box"
 server_json > "$workdir/config.json"
 client_json > "$workdir/client.json"
 node_uri > "$workdir/node.txt"
 unit_file > "$workdir/unit"
 next_step
 "$workdir/sing-box" check -c "$workdir/config.json" >&2
 "$workdir/sing-box" check -c "$workdir/client.json" >&2
 next_step
 mkdir -m755 "$D"
 made=1
 install -m755 "$workdir/sing-box" "$D/"
 install -m600 "$workdir"/{config.json,client.json,node.txt,unit} "$D/"
 printf '%s\n' "$port" > "$D/anytls-port"
 (cd "$D"; sha256sum sing-box config.json client.json node.txt unit anytls-port > checksums)
 (set -C; cat "$D/unit" > "$U")
 unitmade=1
 chmod 644 "$U"
 systemctl daemon-reload
 next_step
 if ! systemctl enable --now --quiet "$S" || ! wait_server; then
   ui_break
   journalctl -u "$S" -n 12 --no-pager >&2 || true
   die '启动或监听失败，撤销安装'
 fi
 next_step
 fw_open
 alive || die '服务已停止，正在回滚'
 made=0 unitmade=0 fw_pending=0
 finish_step
 summary
 say "握手域名已固定为 $sni，重启不重新筛选。"
 say '请核实云安全组与 NAT 映射。隧道自测可运行 bash anytls3.sh test'
 say '若软件没有保留 Reality 字段，可用 bash anytls3.sh client 导出原生 sing-box 配置。'
 show_node
}
# Test only our own loopback inbound. Do not restart the server or send account information.
selftest(){
 local lp i used ok=0 url
 alive || die '服务未监听，先运行 check'
 workdir=$(mktemp -d /opt/.sbat3.XXXXXXXX)
 lp=0
 for i in {1..25}; do
   lp=$((20000+RANDOM))
   used=$(ss -Hlnt "sport = :$lp")
   [[ -z $used ]] && break
 done
 [[ -z $used ]] || die '没有空闲的本机测试端口'
 sed -E 's/"server":"[^"]+"/"server":"127.0.0.1"/;s/"listen_port":10869/"listen_port":'"$lp"'/' "$D/client.json" > "$workdir/check.json"
 grep -q '"server":"127.0.0.1"' "$workdir/check.json" || die '无法创建回环测试配置'
 "$D/sing-box" run -c "$workdir/check.json" > "$workdir/result" 2>&1 9>&- &
 child=$!
 for i in {1..30}; do
   if listens "$child" "$lp"; then ok=1; break; fi
   kill -0 "$child" 2>/dev/null || break
   sleep 0.2
 done
 if ((ok)); then
   for url in https://www.example.com/ https://www.cloudflare.com/; do
     if curl -q -sS --noproxy '' --proxy "http://127.0.0.1:$lp" --connect-timeout 10 --max-time 20 -o /dev/null -w 'HTTP %{http_code}\n' "$url"; then
       say '本机 AnyTLS + Reality 隧道及外部 HTTPS 可用。尚未验证公网入站、Windows TUN 或 Rithmic。'
       return 0
     fi
   done
 fi
 tail -n 6 "$workdir/result" >&2
 die '本机测试失败，请检查回环监听、Reality 握手站、服务器 DNS 和 HTTPS 出站'
}
read_sni(){
 local result
 result=$(sed -nE 's/^.*"server_name":"([A-Za-z0-9.-]+)".*$/\1/p' "$D/config.json") || return 1
 valid_name "$result" || return 1
 printf '%s\n' "$result"
}
# Only these four files participate in an SNI change. The binary, port, systemd
# unit, firewall and all other protocols remain untouched.
switch_pending=0
sni_files=(config.json client.json node.txt checksums)
restore_files(){
 local f
 warn '写入或启动未完成，正在恢复原配置'
 for f in "${sni_files[@]}"; do
   cp -p -- "$workdir/before/$f" "$workdir/restore-$f" &&
     mv -f -- "$workdir/restore-$f" "$D/$f" || return 1
 done
 systemctl restart "$S" && wait_server || return 1
 say '已恢复更改前的配置并重新监听，客户端继续使用原链接'
}
refresh_sni(){
 local old pattern f
 stages=('核对已安装的 AnyTLS V3' '重新筛选握手域名' '应用本次选择')
 total=${#stages[@]}
 next_step
 owned
 alive || die '当前服务未正常监听，未改动原节点。请先运行 check'
 verify >&2
 old=$(read_sni) || die '无法识别现有 SNI，未改动原节点'
 say "当前为 $old，保留已安装的 TCP $port、密码、密钥和防火墙规则。"
 warn '若选中不同域名，将重启此节点并更新链接。请避开实盘交易时段。'
 next_step
 select_sni
 next_step
 if [[ $old == "$sni" ]]; then
   finish_step
   say "继续使用 $old，无需重启或重新导入"
   show_node
   return 0
 fi
 say "$old → $sni，验证新配置，保留原密码、密钥、端口及所有路由"
 workdir=$(mktemp -d /opt/.sbat3.XXXXXXXX)
 mkdir "$workdir/before" "$workdir/new"
 for f in "${sni_files[@]}"; do
   [[ -f $D/$f && ! -L $D/$f ]] || die '节点文件异常，未修改'
   cp -p -- "$D/$f" "$workdir/before/$f"
 done
 pattern=${old//./[.]}
 sed -e "s|\"server_name\":\"$pattern\"|\"server_name\":\"$sni\"|" \
     -e "s|\"handshake\":{\"server\":\"$pattern\"|\"handshake\":{\"server\":\"$sni\"|" \
     "$D/config.json" > "$workdir/new/config.json"
 sed "s|\"server_name\":\"$pattern\"|\"server_name\":\"$sni\"|" \
     "$D/client.json" > "$workdir/new/client.json"
 sed "s|&sni=$pattern&|\\&sni=$sni\\&|" "$D/node.txt" > "$workdir/new/node.txt"
 for f in config.json client.json; do
   grep -Fq "\"server_name\":\"$sni\"" "$workdir/new/$f" || die '配置格式与 V3 不匹配，未修改'
   "$D/sing-box" check -c "$workdir/new/$f" >&2
 done
 grep -Fq "\"handshake\":{\"server\":\"$sni\"" "$workdir/new/config.json" || die '握手站未正确更新'
 grep -Fq "&sni=$sni&" "$workdir/new/node.txt" || die '节点链接未正确更新'
 (cd "$workdir/new"; sha256sum config.json client.json node.txt) > "$workdir/new/checksums"
 (cd "$D"; sha256sum sing-box unit anytls-port) >> "$workdir/new/checksums"
 switch_pending=1
 for f in "${sni_files[@]}"; do
   mv -f -- "$workdir/new/$f" "$D/$f"
 done
 verify >&2
 systemctl restart "$S"
 wait_server || die '新配置没有正常监听'
 switch_pending=0
 finish_step
 say "已将 $old 改为 $sni。下次手动运行安装命令前保持固定。请在所有客户端更新链接。"
 show_node
}
# Active sockets are sampled, not captured. No payloads, account names or IPs are printed.
watch_connections(){
 local secs=${1:-60} pid i
 [[ $secs =~ ^[1-9][0-9]{0,2}$ ]] && ((secs<=300)) || die '时长为 1–300 秒'
 alive || die '服务未监听'
 pid=$(systemctl show -p MainPID --value "$S")
 say "请用 AnyTLS V3 重新登录 ATAS。每秒采样本服务 TCP，入站为已建立连接数，出站仅列端口、状态和数量。"
 for ((i=0;i<secs;i++)); do
   ss -Hntap | awk -v id="pid=$pid," -v lp="$port" -v t="$(date -u +%T)" '
     index($0,id) && $1!="LISTEN" {
       n=split($4,l,":"); m=split($5,r,":")
       if(l[n]==lp) { if($1=="ESTAB") incoming++ }
       else conn[r[m]"/"$1]++
     }
     END {printf "%s UTC  in=%d  out:",t,incoming; for (k in conn) printf " %s=%d",k,conn[k];print ""}'
   sleep 1
 done
}
coexist(){
 local service state pid rules rule wanted
 printf '%s服务状态与实际监听端口%s\n' "$CYAN" "$RESET"
 for service in sb-rithmic-v3 hysteria-server sb-anytls-v3; do
   state=$(systemctl is-active "$service.service" 2>/dev/null) || :
   printf '%-22s %s\n' "$service" "${state:-unknown}"
   [[ $state == active ]] || continue
   pid=$(systemctl show -p MainPID --value "$service.service")
   [[ $pid =~ ^[1-9][0-9]*$ ]] || continue
   ss -Hlnutp | awk -v p="pid=$pid," 'index($0,p){n=split($5,a,":");print "   " toupper($1) " " a[n]}' | sort -u
 done
 if command -v ufw >/dev/null; then
   rules=$(ufw status)
   printf 'UFW %s\n' "$(head -n1 <<<"$rules")"
   if grep -q '^Status: active' <<<"$rules"; then
     for wanted in 30056 30057; do
       rule=$(awk -v p="$wanted/tcp" '$1==p{print $2}' <<<"$rules" | sort -u | tr '\n' ' ')
       printf '  TCP %s  %s\n' "$wanted" "${rule:-未找到明确的单端口规则，请核对范围和策略}"
     done
   fi
 fi
 say '此处仅列本机监听和默认端口规则摘要，云安全组与外部连通性需另测。'
}
main(){
 local action=${1:-install}
 case "$action" in -h|--help|help) help_text; return;; preview) preview; return;; esac
 ((EUID==0)) || die '请使用 root 或 sudo bash anytls3.sh'
 [[ -d /run/systemd/system && $(uname -s) == Linux ]] || die '需要 Linux + systemd'
 command -v flock >/dev/null || die '请安装 util-linux'
 if [[ $action == coexist ]]; then coexist; return; fi
 exec 9>/run/sb-anytls-v3.lock
 flock -n 9 || die 'AnyTLS 另一个操作正在执行'
 trap cleanup EXIT
 trap 'exit 130' INT HUP TERM
 case "$action" in
 install) install_node;;
 show) owned; show_node;;
 client) owned; cat "$D/client.json";;
 status) systemctl status "$S" --no-pager;;
 check)
   owned; verify
   alive || die '服务未运行或监听端口不匹配'
   say "本机 TCP $port 正常"
   if command -v ufw >/dev/null; then ufw status | awk -v p="$port" 'NR==1 || index($0,p)'; fi
   say '本机监听不能证明云安全组、客户端或行情连接正常'
   ;;
 test) owned; verify; selftest;;
 watch) owned; watch_connections "${2:-60}";;
 restart) owned; verify; systemctl restart "$S"; wait_server || die '重启后未监听';;
 uninstall)
   [[ ${2:-} == YES ]] || die '将删除本节点及密钥，请用 uninstall YES 确认'
   owned
   if ! fw_close; then die '未能核实或撤销 UFW 标记规则，已保留节点。请检查 ufw status numbered 和 ufw-tag'; fi
   systemctl disable --now "$S"
   rm -f -- "$U"
   systemctl daemon-reload
   remove_data
   say 'AnyTLS V3 已卸载'
   ;;
 *) help_text; exit 2;;
 esac
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi

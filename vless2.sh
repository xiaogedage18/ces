#!/usr/bin/env bash
# Ubuntu 22.04+ / Debian 12+ | root | Xray VLESS TCP REALITY
# SERVER=公网IPv4或域名 PORT=30054 FLOW=none bash vless.sh install
# SERVER 留空时通过 api.ipify.org 查询出口 IPv4；NAT 请手动指定入口。
# FLOW=vision 可选。仅新安装读取参数。不会自动开放端口。
set -Eeuo pipefail
umask 077
export LC_ALL=C
D=/opt/xray-rithmic
S=xray-rithmic.service
U=/etc/systemd/system/$S
die(){ echo "错误：$*" >&2; exit 1; }
usage(){ echo 'bash vless.sh install | show | status | check | logs | restart | uninstall YES'; }
params(){
 port=${PORT:-30054}
 host=${SERVER:-}
 sni=${SNI:-www.nvidia.com}
 flow=${FLOW:-none}
 [[ $port =~ ^[1-9][0-9]{3,4}$ ]] && ((port>=1024 && port<=65535)) || die '端口须为 1024–65535'
 [[ $sni =~ ^[a-zA-Z0-9]([a-zA-Z0-9.-]*[a-zA-Z0-9])?$ && $sni == *.* ]] || die 'SNI 无效'
 [[ -z $host || $host =~ ^[a-zA-Z0-9][a-zA-Z0-9.-]*$ ]] || die 'SERVER 仅支持 IPv4 或域名'
 case "$flow" in
 none) field=''; suffix='';;
 vision) field=',"flow":"xtls-rprx-vision"'; suffix='&flow=xtls-rprx-vision';;
 *) die 'FLOW 只能是 none 或 vision';;
 esac
}
render(){
cat <<EOF
{
 "log":{"loglevel":"warning"},
 "inbounds":[{
  "listen":"0.0.0.0","port":$port,"protocol":"vless",
  "settings":{"clients":[{"id":"$uuid"$field}],"decryption":"none"},
  "streamSettings":{"network":"tcp","security":"reality",
   "realitySettings":{"show":false,"target":"$sni:443","xver":0,
    "serverNames":["$sni"],"privateKey":"$priv","shortIds":["$sid"]}},
  "sniffing":{"enabled":false}
 }],
 "outbounds":[{"protocol":"freedom","tag":"direct","settings":{}},
              {"protocol":"blackhole","tag":"deny","settings":{}}],
 "routing":{"domainStrategy":"IPIfNonMatch","rules":[
  {"type":"field","ip":["geoip:private","100.64.0.0/10","169.254.0.0/16","::1/128","fc00::/7","fe80::/10"],"outboundTag":"deny"}
 ]}
}
EOF
}
link(){
 printf 'vless://%s@%s:%s?encryption=none&security=reality&type=tcp&sni=%s&fp=chrome&pbk=%s&sid=%s%s#XR-Reality-%s\n' "$uuid" "$host" "$port" "$sni" "$pub" "$sid" "$suffix" "$port"
}
unitfile(){
cat <<'UNIT'
[Unit]
Description=Standalone Xray VLESS REALITY
After=network-online.target
Wants=network-online.target
[Service]
DynamicUser=yes
WorkingDirectory=/opt/xray-rithmic
Environment=XRAY_LOCATION_ASSET=/opt/xray-rithmic
LoadCredential=config.json:/opt/xray-rithmic/config.json
ExecStart=/opt/xray-rithmic/xray run -config ${CREDENTIALS_DIRECTORY}/config.json
Restart=on-failure
RestartSec=5
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
LimitNOFILE=65536
[Install]
WantedBy=multi-user.target
UNIT
}
validate(){
 XRAY_LOCATION_ASSET="$1" "$1/xray" run -test -config "$1/config.json"
}
listening(){
 local pid
 pid=$(systemctl show -p MainPID --value "$S") || return 1
 [[ $pid =~ ^[1-9][0-9]*$ ]] && systemctl is-active --quiet "$S" &&
 ss -Hlntp "sport = :$port" | grep -F "pid=$pid," >/dev/null
}
owned(){
 [[ -d $D && ! -L $D && -f $D/.vless-v1 && -f $U && ! -L $U ]] &&
 cmp -s "$D/unit" "$U" || die '未安装，或服务文件已修改，停止操作'
}
remove_files(){
 rm -f -- "$D"/{xray,geoip.dat,config.json,node.txt,unit,.vless-v1,version}
 rmdir "$D" || echo '保留目录中的其他文件'
}
cleanup(){
 local rc=$?
 trap - EXIT INT TERM HUP
 set +e
 if ((created)); then
   systemctl disable --now "$S" >/dev/null 2>&1
   if systemctl is-active --quiet "$S"; then
     echo '服务仍在运行，保留文件，请手动检查' >&2
     made=0
   else
     rm -f -- "$U"
     systemctl daemon-reload
   fi
 fi
 if ((made)); then remove_files; fi
 if [[ $tmp == /opt/.xr-test.* ]]; then rm -rf -- "$tmp"; fi
 exit "$rc"
}
fetch(){ curl -q -fsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 12 --max-time 180 "$@"; }
main(){
 case "${1:-install}" in help|-h|--help) usage; return;; esac
 ((EUID==0)) || die '请使用 root'
 command -v flock >/dev/null || die '需要 util-linux'
 exec 9>/run/xray-rithmic-install.lock
 flock -n 9 || die '另一项操作正在执行'
 case "${1:-install}" in
 status) systemctl status "$S" --no-pager; return;;
 logs) journalctl -u "$S" -n 40 --no-pager; return;;
 show) owned; cat "$D/node.txt"; return;;
 check) owned; validate "$D"; port=$(jq -r '.inbounds[0].port' "$D/config.json"); listening || die '未监听'; echo "TCP $port 正常"; return;;
 restart) owned; validate "$D"; systemctl restart "$S"; return;;
 uninstall)
   [[ ${2:-} == YES ]] || die '卸载将删除本节点密钥，请用 uninstall YES 确认'
   owned
   systemctl disable --now "$S"
   rm -f -- "$U"
   systemctl daemon-reload
   remove_files
   return;;
 install) ;;
 *) usage; exit 2;;
 esac
 params
 [[ ! -e $D && ! -L $D && ! -e $U && ! -L $U ]] || die '同名安装已存在，不覆盖。用 show 查看节点'
 if systemctl cat "$S" &>/dev/null; then die '同名服务已存在'; fi
 [[ -d /run/systemd/system ]] || die '需要 systemd'
 ver=$(systemctl --version | awk 'NR==1{print $2}')
 [[ $ver =~ ^[0-9]+$ ]] && ((ver>=247)) || die '需要 systemd 247+'
 case $(uname -m) in
 x86_64) asset=Xray-linux-64.zip;;
 aarch64|arm64) asset=Xray-linux-arm64-v8a.zip;;
 *) die '仅支持 amd64 / arm64';;
 esac
 for cmd in curl jq openssl unzip ss; do
   if ! command -v "$cmd" >/dev/null; then
     apt-get update
     DEBIAN_FRONTEND=noninteractive apt-get install -y curl jq openssl unzip iproute2 ca-certificates
     break
   fi
 done
 used=$(ss -Hlnt "sport = :$port")
 [[ -z $used ]] || die "TCP $port 已占用，请指定其他 PORT"
 if [[ -z $host ]]; then
   host=$(fetch -4 https://api.ipify.org) || die '请手动指定 SERVER'
   [[ $host =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || die '请手动指定 SERVER'
 fi
 tmp=$(mktemp -d /opt/.xr-test.XXXXXXXX)
 made=0 created=0
 trap cleanup EXIT
 trap 'exit 130' INT TERM HUP
 api=https://api.github.com/repos/XTLS/Xray-core/releases
 release=latest
 if [[ -n ${XRAY_VERSION:-} ]]; then
   [[ $XRAY_VERSION =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'XRAY_VERSION 格式应为 v数字.数字.数字'
   release=tags/$XRAY_VERSION
 fi
 fetch "$api/$release" -o "$tmp/release"
 tag=$(jq -er '.tag_name' "$tmp/release")
 [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || die '版本号异常'
 digest=$(jq -r --arg a "$asset" '.assets[]|select(.name==$a)|.digest' "$tmp/release")
 [[ $digest =~ ^sha256:[0-9a-f]{64}$ ]] || die '未获取官方 SHA256，已停止'
 echo "下载 Xray $tag ($asset)"
 fetch "https://github.com/XTLS/Xray-core/releases/download/$tag/$asset" -o "$tmp/x.zip"
 printf '%s  %s\n' "${digest#sha256:}" "$tmp/x.zip" | sha256sum -c -
 unzip -p "$tmp/x.zip" xray > "$tmp/xray"
 unzip -p "$tmp/x.zip" geoip.dat > "$tmp/geoip.dat"
 chmod 700 "$tmp/xray"
 uuid=$(cat /proc/sys/kernel/random/uuid)
 sid=$(openssl rand -hex 8)
 pair=$("$tmp/xray" x25519)
 priv=$(awk -F: 'tolower($1)~/private/{gsub(/[[:space:]]/,"",$2);print $2;exit}' <<<"$pair")
 pub=$(awk -F: 'tolower($1)~/public|password/{gsub(/[[:space:]]/,"",$2);print $2;exit}' <<<"$pair")
 [[ $priv =~ ^[A-Za-z0-9_-]{43}$ && $pub =~ ^[A-Za-z0-9_-]{43}$ && $priv != "$pub" ]] || die 'Xray 密钥格式异常'
 render > "$tmp/config.json"
 link > "$tmp/node.txt"
 unitfile > "$tmp/unit"
 validate "$tmp"
 mkdir -m755 "$D"
 made=1
 install -m755 "$tmp/xray" "$D/"
 install -m644 "$tmp/geoip.dat" "$D/"
 install -m600 "$tmp"/{node.txt,config.json,unit} "$D/"
 echo "$tag" > "$D/version"
 touch "$D/.vless-v1"
 (set -C; cat "$tmp/unit" > "$U")
 created=1
 chmod 644 "$U"
 systemctl daemon-reload
 if ! systemctl enable --now "$S"; then
   journalctl -u "$S" -n 15 --no-pager || true
   die '启动失败，撤销本次安装'
 fi
 for ((i=0;i<10;i++)); do
   sleep 1
   if listening; then break; fi
 done
 sleep 2
 if ! listening; then
   journalctl -u "$S" -n 15 --no-pager || true
   die '监听验证失败，撤销本次安装'
 fi
 made=0 created=0
 echo "已监听 IPv4 TCP $port，FLOW=$flow。请核对入口 IP、云安全组、主机防火墙。"
 echo '以下链接请保密。监听成功不代表 Rithmic 已连通。'
 cat "$D/node.txt"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi

#!/usr/bin/env bash
# Debian 12+ / Ubuntu 22.04+ | sudo bash anytls.sh install
# Optional: sudo env PORT=30056 SERVER=your.domain bash anytls.sh install
set -Eeuo pipefail
umask 077
export LC_ALL=C
D=/opt/sb-anytls
S=sb-anytls.service
U=/etc/systemd/system/$S
V=1.14.11
fail(){ echo "错误 $*" >&2; exit 1; }
render(){
cat > "$1" <<EOF
{
 "log":{"level":"warn"},
 "inbounds":[{
  "type":"anytls","tag":"anytls-in","listen":"::","listen_port":$port,
  "users":[{"name":"client","password":"$password"}],
  "tls":{"enabled":true,"server_name":"www.nvidia.com",
   "reality":{"enabled":true,
    "handshake":{"server":"www.nvidia.com","server_port":443},
    "private_key":"$priv","short_id":["$sid","$sid2","$sid3","$sid4"]}}
 }],
 "outbounds":[{"type":"direct","tag":"direct"}],
 "route":{"rules":[{"ip_is_private":true,"action":"reject"}],"final":"direct"}
}
EOF
}
client(){
cat > "$1" <<EOF
{
 "inbounds":[{"type":"mixed","listen":"127.0.0.1","listen_port":10868}],
 "outbounds":[{"type":"anytls","server":"$server","server_port":$port,"password":"$password",
 "tls":{"enabled":true,"server_name":"www.nvidia.com","utls":{"enabled":true,"fingerprint":"chrome"},
 "reality":{"enabled":true,"public_key":"$pub","short_id":"$sid"}}}]
}
EOF
}
main(){
[[ $EUID == 0 && -d /run/systemd/system ]] || fail "需要 root 和 systemd"
exec 9>/run/sb-anytls.lock
flock -n 9 || fail "另一个操作正在进行"
case ${1:-install} in
 client) cat "$D/client.json"; exit;;
 show) cat "$D/node.txt"; exit;;
 status) systemctl status "$S" --no-pager; exit;;
 logs) journalctl -u "$S" -n 60 --no-pager; exit;;
 restart) systemctl restart "$S"; exit;;
 check) "$D/sing-box" check -c "$D/config.json"; exit;;
 uninstall)
  [[ ${2:-} == YES && -f $D/sb-anytls-v1 && ! -L $D && ! -L $U ]] || fail "确认删除本节点及密钥请使用 uninstall YES"
  cmp -s "$D/unit" "$U" || fail "服务文件发生变化，停止卸载"
  systemctl disable --now "$S"
  rm -f "$U"
  systemctl daemon-reload
  rm -f "$D"/{sb-anytls-v1,unit,client.json,node.txt,config.json,sing-box}
  rmdir "$D" || echo "保留目录中的其他文件"
  exit;;
 install) ;;
 *) fail "install | client | show | status | logs | check | restart | uninstall YES";;
esac
if [[ -f $D/sb-anytls-v1 && -f $U ]]; then
 echo "已安装，忽略新参数，保留原节点"
 systemctl is-active "$S" || true
 cat "$D/node.txt"; exit
fi
[[ ! -e $D && ! -L $D && ! -e $U && ! -L $U ]] || fail "存在同名文件，未覆盖"
if systemctl cat "$S" &>/dev/null; then fail "服务已存在"; fi
port=${PORT:-30055}
[[ $port =~ ^[1-9][0-9]{3,4}$ ]] && ((port>=1024 && port<=65535)) || fail "端口范围 1024-65535"
case $(uname -m) in
 x86_64) arch=amd64; hash=4ee312005becc6cdb9315508f42238d2908eac62cde895d2000aa278ec7feeec;;
 aarch64|arm64) arch=arm64; hash=ec4d676f4f92b6f75065eb9b8e5ea9a3f4181d0624ba1517b5bebd4409bf4182;;
 *) fail "仅支持 x86_64 和 arm64";;
esac
for bin in curl ss openssl tar python3; do
 if ! command -v "$bin" >/dev/null; then
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates iproute2 openssl tar python3
  break
 fi
done
used=$(ss -Htan "sport = :$port")
[[ -z $used ]] || fail "TCP $port 正在使用，请改用其他端口，如 PORT=30056"
server=${SERVER:-}
if [[ -z $server ]]; then
 server=$(curl -q -4fsS --max-time 8 https://api.ipify.org || curl -q -6fsS --max-time 8 https://api64.ipify.org) || fail "请用 SERVER 指定公网地址"
fi
addr=$(python3 - "$server" <<'PY'
import sys,ipaddress,re
s=sys.argv[1]
try: ip=ipaddress.ip_address(s)
except ValueError:
 if len(s)>253 or '.' not in s or s.split('.')[-1].isdigit() or not all(re.fullmatch('[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?',x) for x in s.split('.')):sys.exit('Invalid SERVER')
 print(s)
else:
 if not ip.is_global or '%' in s:sys.exit('Public IP required')
 print('['+s+']' if ip.version==6 else s)
PY
)
w=$(mktemp -d /opt/.sb-anytls.XXXXXXXX)
own=0; unit=0
cleanup(){
 rc=$?
 set +e
 if ((unit)); then systemctl disable --now "$S"; rm -f "$U"; systemctl daemon-reload; fi
 if ((own)); then rm -f "$D"/{sb-anytls-v1,unit,client.json,node.txt,config.json,sing-box}; rmdir "$D"; fi
 rm -rf -- "$w"
 exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
pkg=sing-box-$V-linux-$arch
curl -q -fSL --retry 2 --max-time 180 --proto '=https' --proto-redir '=https' "https://github.com/SagerNet/sing-box/releases/download/v$V/$pkg.tar.gz" -o "$w/sb.tgz"
printf '%s  %s\n' "$hash" "$w/sb.tgz" | sha256sum -c -
tar -xOzf "$w/sb.tgz" "$pkg/sing-box" > "$w/sing-box"
chmod 700 "$w/sing-box"
password=$(openssl rand -hex 24)
pair=$("$w/sing-box" generate reality-keypair)
priv=$(awk '/^PrivateKey:/{print $2}' <<<"$pair")
pub=$(awk '/^PublicKey:/{print $2}' <<<"$pair")
[[ $priv =~ ^[a-zA-Z0-9_-]{43}$ && $pub =~ ^[a-zA-Z0-9_-]{43}$ ]] || fail "密钥生成失败"
sid=$(openssl rand -hex 4)
sid2=$(openssl rand -hex 5)
sid3=$(openssl rand -hex 6)
sid4=$(openssl rand -hex 8)
client "$w/client.json"
"$w/sing-box" check -c "$w/client.json"
render "$w/config.json"
"$w/sing-box" check -c "$w/config.json"
echo "anytls://$password@$addr:$port?security=reality&sni=www.nvidia.com&fp=chrome&pbk=$pub&sid=$sid#AnyTLS-Reality-$port" > "$w/node.txt"
cat > "$w/unit" <<'UNIT'
[Unit]
Description=Standalone sing-box AnyTLS REALITY
After=network-online.target
Wants=network-online.target
[Service]
DynamicUser=yes
LoadCredential=config.json:/opt/sb-anytls/config.json
ExecStart=/opt/sb-anytls/sing-box run -c %d/config.json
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
mkdir -m755 "$D"
own=1
install -m755 "$w/sing-box" "$D/"
install -m600 "$w"/{client.json,node.txt,config.json,unit} "$D/"
touch "$D/sb-anytls-v1"
( set -C; cat "$w/unit" > "$U" )
unit=1
chmod 644 "$U"
systemctl daemon-reload
systemctl enable --now "$S"
sleep 2
pid=$(systemctl show -p MainPID --value "$S")
if ! systemctl is-active --quiet "$S" || ! ss -Hlntp "sport = :$port" | grep -F "pid=$pid," >/dev/null; then
 journalctl -u "$S" -n 12 --no-pager || true
 fail "监听验证失败，撤销安装"
fi
own=0 unit=0
echo "已监听 TCP $port。请检查云安全组及主机防火墙。以下链接请保密。"
cat "$D/node.txt"
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi


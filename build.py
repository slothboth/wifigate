import os, hashlib
head=r'''#!/bin/sh
# WiFi Gate installer for OpenWrt. Run on the router: sh install-wifigate.sh
# Remove again with: sh install-wifigate.sh remove
set -e
[ "$(id -u)" = 0 ] && [ -f /etc/openwrt_release ] || { echo "Run this on the OpenWrt router as root."; exit 1; }

if [ "$1" = remove ]; then
	service wifigate stop 2>/dev/null || true
	service wifigate disable 2>/dev/null || true
	uci -q delete uhttpd.wifigate || true; uci commit uhttpd
	uci -q del_list dhcp.@dnsmasq[0].address='/my.wifi/10.11.12.1' || true; uci commit dhcp
	rm -f /etc/sysctl.d/90-wifigate.conf /etc/init.d/wifigate /usr/sbin/wifigate /lib/upgrade/keep.d/wifigate /usr/share/wifigate/lib.uc
	rm -f /www-wifigate/index.html /www-wifigate/app.js /www-wifigate/app.css /www-wifigate/admin/index.html /www-wifigate/cgi-bin/api /www-wifigate/cgi-bin/go
	service uhttpd restart; service dnsmasq restart
	echo "Removed. Everyone has internet without a code. Codes are kept in /etc/wifigate."
	exit 0
fi

for c in ucode nft uhttpd sha256sum; do command -v $c >/dev/null || { echo "Missing on this router: $c. Nothing was changed."; exit 1; }; done
ucode -e 'import * as fs from "fs"; let f = fs.open("/tmp/.wgtest", "w"); f.lock("x"); f.close(); fs.unlink("/tmp/.wgtest");' || { echo "This router's ucode is too old. Nothing was changed."; exit 1; }
if [ "$(uci -q get dhcp.lan.ignore)" = 1 ]; then echo "This router is in access point mode (DHCP off). Put it in router mode first. Nothing was changed."; exit 1; fi

echo "Installing..."
mkdir -p /usr/share/wifigate /www-wifigate/cgi-bin /www-wifigate/admin /lib/upgrade/keep.d /etc/wifigate
chmod 700 /etc/wifigate
'''
tail=r'''chmod 755 /usr/sbin/wifigate /etc/init.d/wifigate /www-wifigate/cgi-bin/api /www-wifigate/cgi-bin/go
printf '%s\n' /etc/wifigate/ /etc/sysctl.d/90-wifigate.conf > /lib/upgrade/keep.d/wifigate

if ! grep -q '"role": "owner"' /etc/wifigate/data.json 2>/dev/null; then
	while :; do
		printf 'Choose your admin username (letters and numbers): '; read -r u
		printf 'Choose a password (8 or more characters, nothing shows while typing): '; read -rs p; echo
		printf 'Type it again: '; read -rs p2; echo
		[ "$p" = "$p2" ] || { echo "The passwords are different. Try again."; continue; }
		printf '%s\n' "$p" | /usr/sbin/wifigate owner "$u" && break
	done
fi

uci -q delete uhttpd.wifigate || true
uci set uhttpd.wifigate=uhttpd
uci add_list uhttpd.wifigate.listen_http='0.0.0.0:2080'
uci set uhttpd.wifigate.home='/www-wifigate'
uci set uhttpd.wifigate.cgi_prefix='/cgi-bin'
uci set uhttpd.wifigate.error_page='/cgi-bin/go'
uci set uhttpd.wifigate.no_dirlists='1'
uci set uhttpd.wifigate.max_requests='3'
uci set uhttpd.wifigate.script_timeout='30'
uci set uhttpd.wifigate.network_timeout='30'
uci set uhttpd.wifigate.http_keepalive='0'
uci commit uhttpd
uci -q del_list dhcp.@dnsmasq[0].address='/my.wifi/10.11.12.1' || true
uci add_list dhcp.@dnsmasq[0].address='/my.wifi/10.11.12.1'
uci commit dhcp
# offloaded connections would skip the code check
if [ "$(uci -q get firewall.@defaults[0].flow_offloading)" = 1 ]; then
	uci set firewall.@defaults[0].flow_offloading='0'; uci commit firewall; service firewall restart
fi
# forget unanswered connection attempts sooner, and make sure the connection table is not tiny
printf 'net.netfilter.nf_conntrack_tcp_timeout_syn_sent=20\n' > /etc/sysctl.d/90-wifigate.conf
m="$(cat /proc/sys/net/netfilter/nf_conntrack_max 2>/dev/null || echo 0)"; [ "$m" -ge 16384 ] || m=16384
printf 'net.netfilter.nf_conntrack_max=%s\n' "$m" >> /etc/sysctl.d/90-wifigate.conf
sysctl -q -p /etc/sysctl.d/90-wifigate.conf || true
service uhttpd restart
service dnsmasq restart
service wifigate enable
service wifigate restart
sleep 2
nft list table inet wifigate >/dev/null 2>&1 || { echo "The firewall part did not start. Send me the output of: logread | tail -30"; exit 1; }
echo
echo "Done. New devices now need a code."
echo "Admin page:  http://10.11.12.1/admin/"
echo "User page:   http://my.wifi"
echo "Turn it off: service wifigate stop"
'''
# new address for the script and style after every change, so browsers never mix old and new files
ver=hashlib.sha256(b''.join(open('files/www-wifigate/'+n,'rb').read() for n in('app.js','app.css'))).hexdigest()[:10]
out=head
for r,_,fs in sorted(os.walk('files')):
    for f in sorted(fs):
        p=os.path.join(r,f);s=open(p).read()
        if f.endswith('.html'):s=s.replace('"/app.js"','"/app.js?v=%s"'%ver).replace('"/app.css"','"/app.css?v=%s"'%ver)
        assert 'WG_EOF' not in s and s.endswith('\n')
        out+="cat > '/%s' <<'WG_EOF'\n%sWG_EOF\n"%(os.path.relpath(p,'files'),s)
open('install-wifigate.sh','w',newline='\n').write(out+tail)

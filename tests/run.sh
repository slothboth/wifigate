#!/bin/bash
# Runs the whole system on a simulated network (Linux network namespaces). Use a throwaway machine, as root.
# Needs: ucode, uci, uhttpd, nft, ip, curl, python3. Set UHTTPD to the uhttpd program if it is not in PATH.
cd "$(dirname "$0")"
[ "$WIFIGATE_TEST" = yes ] || { echo "This overwrites /etc/wifigate. On a throwaway machine run: WIFIGATE_TEST=yes $0"; exit 1; }
U="${UHTTPD:-uhttpd}"; F="$(cd ../files && pwd)"; W="$(mktemp -d)"
pkill -f 'wifigate run'; pkill -x uhttpd
for n in R I A B C D; do ip netns del $n 2>/dev/null; done
ip link del wan 2>/dev/null
. ./network.sh
mkdir -p /etc/wifigate /tmp/wifigate /usr/share/wifigate
[ "$F/usr/share/wifigate/lib.uc" -ef /usr/share/wifigate/lib.uc ] || cp "$F/usr/share/wifigate/lib.uc" /usr/share/wifigate/
cp "$F/usr/sbin/wifigate" /usr/sbin/wifigate
echo '{}' > /etc/wifigate/data.json
for f in fails sessions last requests; do echo '{}' > /tmp/wifigate/$f.json; done
rm -f /etc/wifigate/usage.json /tmp/wifigate/use.json
printf '1 02:00:00:00:00:01 192.168.11.101 iPhone *\n1 02:00:00:00:00:02 192.168.11.102 Laptop *\n1 02:00:00:00:00:04 192.168.11.104 * *\n' > /tmp/dhcp.leases
echo INTERNET > "$W/index.html"; echo INTERNET > "$W/generate_204"; head -c 5000000 /dev/zero > "$W/big"
for p in 80 443; do ip netns exec I python3 -m http.server $p -d "$W" >/dev/null 2>&1 & done
[ -e /usr/sbin/uci ] || [ -e /sbin/uci ] || ln -s "$(command -v uci)" /usr/sbin/uci   # the web server only looks in the system folders
# real uci on a throwaway settings file, and a stand-in for the DHCP service that counts reloads
mkdir -p /etc/config /etc/init.d; rm -rf /tmp/.uci /tmp/dnsmasq.reloads
printf "config interface 'lan'\n\toption device 'br-lan'\n" > /etc/config/network
printf "config dhcp 'lan'\n\toption start '100'\n\nconfig host\n\toption name 'Server'\n\toption ip '192.168.11.11'\n\tlist mac '02:00:00:00:0A:01'\n\tlist mac '02:00:00:00:0a:02'\n" > /etc/config/dhcp
printf '#!/bin/sh\necho "$1" >> /tmp/dnsmasq.reloads\n' > /etc/init.d/dnsmasq; chmod +x /etc/init.d/dnsmasq
echo 'ownerpass1' | wifigate owner admin
ip netns exec R wifigate start br-lan
ip netns exec R "$U" -f -h "$F/www-wifigate" -x /cgi-bin -E /cgi-bin/go -D -n 3 -k 0 -T 30 -t 60 -p 0.0.0.0:2080 &
ip netns exec R wifigate run &
sleep 1.5
python3 test.py | tee "$W/out"
kill $(jobs -p) 2>/dev/null
grep -q '^failures: 0$' "$W/out"

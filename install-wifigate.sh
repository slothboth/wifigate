#!/bin/sh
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
cat > '/etc/init.d/wifigate' <<'WG_EOF'
#!/bin/sh /etc/rc.common
START=95
STOP=05
USE_PROCD=1

start_service() {
	local dev="$(uci -q get network.lan.device)"
	/usr/sbin/wifigate start "${dev:-br-lan}" || return 1
	procd_open_instance
	procd_set_param command /usr/sbin/wifigate run
	procd_set_param respawn 3600 5 0
	procd_set_param stderr 1
	procd_close_instance
}

stop_service() {
	/usr/sbin/wifigate stop
}
WG_EOF
cat > '/usr/sbin/wifigate' <<'WG_EOF'
#!/usr/bin/env ucode
import * as fs from 'fs';
import * as g from '/usr/share/wifigate/lib.uc';

const VIP = '10.11.12.1', PORT = 2080;
let cmd = ARGV[0];

function start(dev) {
	if (!match(dev || '', /^[A-Za-z0-9_.-]+$/)) die('bad network device');
	g.init();
	g.account();
	let rc = 1;
	for (let count in [true, false]) {
		fs.writefile(g.RUN + '/rules.nft', g.ruleset(dev, PORT, VIP, count));
		rc = system('nft -f ' + g.RUN + '/rules.nft');
		if (rc == 0) break;
	}
	if (rc == 0) g.recount();
	g.done();
	return rc;
}

function tick(n) {
	// let known devices back in
	let knock = g.members('knock');
	if (length(knock)) {
		let db = g.init();
		let now = time(), used = false;
		for (let m in knock) {
			let d = db.devices[m];
			// store the day of use here too: with daily power cuts the once-a-day save may never run
			if (d && g.admit(m) && now > (d.last || 0) + g.DAY) { d.last = now; used = true; }
		}
		if (used) g.save();
		g.done();
	}
	if (n % 12 == 0) {
		g.init();
		if (n % 360 == 348) g.keeptotals(); else g.account();
		g.done();
		let ingate = g.members('guests');
		if (length(ingate)) {
			let db = g.init(), now = time();
			for (let m in ingate) if (!db.guests[m] || db.guests[m].end <= now) g.nftset('delete', 'guests', m);
			g.done();
		}
		let seen = g.members('seen');
		if (length(seen)) {
			g.init();
			let last = g.lastseen(), now = time();
			for (let m in seen) last[m] = now;
			g.writejson(g.RUN + '/last.json', last);
			g.done();
		}
	}
	if (n % 17280 == 17279) {
		g.init();
		g.forget();
		g.save();
		g.done();
	}
}

switch (cmd) {
case 'start':
	exit(start(ARGV[1]) ? 1 : 0);
case 'run':
	for (let n = 0; ; n++) {
		try { tick(n); } catch (e) { warn('wifigate: ' + e + '\n'); g.done(); }
		sleep(5000);
	}
case 'stop':
	g.init();
	g.keeptotals();
	system('nft delete table inet wifigate 2>/dev/null');
	g.recount();
	g.done();
	exit(0);
case 'owner': {   // password comes on standard input
	let u = lc(ARGV[1] || ''), pw = rtrim(fs.stdin.read('line') || '', '\r\n');
	if (!match(u, /^[a-z0-9_.-]{3,30}$/)) { warn('Username: 3-30 letters or digits.\n'); exit(1); }
	if (length(pw) < 8) { warn('Password: at least 8 characters.\n'); exit(1); }
	let db = g.init();
	for (let k in keys(db.admins)) if (db.admins[k].role == 'owner' && k != u) delete db.admins[k];
	db.admins[u] = { role: 'owner', max: 50 };
	let ok = g.setpw(u, pw, false) && g.save();
	fs.unlink(g.RUN + '/sessions.json');
	fs.unlink(g.RUN + '/fails.json');
	g.done();
	exit(ok ? 0 : 1);
}
case 'allow': {
	let m = lc(ARGV[1] || '');
	if (!g.ismac(m)) { warn('That is not a MAC address.\n'); exit(1); }
	let db = g.init();
	db.always[m] = g.clean(ARGV[2], 40) || m;
	g.save();
	g.nftset('add', 'always', m);
	g.done();
	exit(0);
}
case 'status': {
	let db = g.init();
	printf('Codes: %d  Remembered devices: %d  With a place now: %d  Active: %d  Always allowed: %d\n',
		length(db.codes), length(db.devices), length(g.members('allowed')), length(g.members('seen')), length(db.always));
	g.done();
	exit(0);
}
default:
	print('wifigate status | owner NAME | allow MAC [NAME]\n');
	exit(1);
}
WG_EOF
cat > '/usr/share/wifigate/lib.uc' <<'WG_EOF'
// WiFi Gate: shared logic for the portal API and the background service
import * as fs from 'fs';

const CONF = getenv('WG_CONF') || '/etc/wifigate';
const RUN = getenv('WG_RUN') || '/tmp/wifigate';
const LEASES = getenv('WG_LEASES') || '/tmp/dhcp.leases';
const ARP = '/proc/net/arp';
const MACRE = /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/;
const DAY = 86400;
const IDLE_MIN = 10;
const KEEP = 50;           // devices remembered per person, however few may be online
const FORGET = 180 * DAY;  // a device unused this long is forgotten

let lockfh;
let db;

function sh(cmd) {
	let p = fs.popen(cmd + ' 2>/dev/null', 'r');
	if (!p) return '';
	let out = p.read('all');
	p.close();
	return out || '';
}

function readjson(path, def) {
	let s = fs.readfile(path);
	if (!s) return def;
	try { return json(s); } catch (e) { return def; }
}

function writejson(path, val) {
	let tmp = path + '.new';
	let s = sprintf('%J', val);
	// a full disk must not replace good data with half a file
	if (fs.writefile(tmp, s) != length(s)) { fs.unlink(tmp); return false; }
	fs.chmod(tmp, 0600);
	return fs.rename(tmp, path);
}

function init() {
	fs.mkdir(CONF, 0700);
	fs.mkdir(RUN, 0700);
	lockfh = fs.open(RUN + '/lock', 'w', 0600);
	lockfh.lock('x');
	db = readjson(CONF + '/data.json', null);
	if (type(db) != 'object') {
		// never overwrite a damaged file silently
		if (fs.stat(CONF + '/data.json')?.size)
			fs.rename(CONF + '/data.json', CONF + '/data.broken');
		db = readjson(CONF + '/data.bak', null);
	}
	if (type(db) != 'object') db = {};
	db.codes ??= {};
	db.devices ??= {};
	db.always ??= {};
	db.admins ??= {};
	db.hidden ??= {};
	db.lost ??= {};      // mac -> why a device was taken off a person
	db.guests ??= {};    // mac -> { t: started, end: stops }
	db.guestset ??= { on: true, minutes: 30, wait: 24, max: 5 };
	return db;
}

function save() {
	let cur = fs.readfile(CONF + '/data.json');
	if (cur) { fs.writefile(CONF + '/data.bak', cur); fs.chmod(CONF + '/data.bak', 0600); }
	let ok = writejson(CONF + '/data.json', db);
	system('sync');   // a power cut right after a change must not lose it
	return ok;
}

function done() { lockfh?.lock('u'); lockfh?.close(); lockfh = null; }

function ismac(m) { return type(m) == 'string' && match(m, MACRE) != null; }

// ---------- firewall ----------

function members(set) {
	let r = {};
	for (let m in match(sh('nft list set inet wifigate ' + set), /([0-9a-f]{2}:){5}[0-9a-f]{2}/g) || [])
		r[m[0]] = true;
	return r;
}

// bytes per IP address counted by the firewall
function counted(set) {
	let r = {}, s = sh('nft list set inet wifigate ' + set), at = index(s, 'elements');
	if (at < 0) return r;
	for (let e in split(substr(s, at), ',')) {
		let ip = match(e, /([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/), b = match(e, /bytes ([0-9]+)/);
		if (ip && b) r[ip[1]] = int(b[1]);
	}
	return r;
}

function nftset(op, set, mac) {
	if (!ismac(mac)) return false;
	return system(sprintf('nft %s element inet wifigate %s "{ %s }" 2>/dev/null', op, set, mac)) == 0;
}

// Close connections a removed device still has open
function cut(mac) {
	nftset('delete', 'allowed', mac);
	nftset('delete', 'seen', mac);
}

function ruleset(dev, port, vip, count) {
	let always = keys(db.always), now = time(), guests = [];
	for (let m, v in db.guests) {
		// the clock can be wrong just after a power cut, so never give more than a full visit
		let left = min(v.end - now, db.guestset.minutes * 60);
		if (ismac(m) && left > 0) push(guests, m + ' timeout ' + left + 's');
	}
	return 'table inet wifigate\ndelete table inet wifigate\ntable inet wifigate {\n' +
		' set always { type ether_addr; ' + (length(always) ? 'elements = { ' + join(', ', always) + ' }; ' : '') + '}\n' +
		' set allowed { type ether_addr; }\n' +
		' set guests { type ether_addr; flags timeout; ' + (length(guests) ? 'elements = { ' + join(', ', guests) + ' }; ' : '') + '}\n' +
		' set seen { type ether_addr; flags dynamic,timeout; size 4096; timeout ' + IDLE_MIN + 'm; }\n' +
		' set knock { type ether_addr; flags dynamic,timeout; size 4096; timeout 20s; }\n' +
		' set down { type ipv4_addr; flags dynamic,timeout; size 1024; timeout 1d; }\n' +
		' set up { type ipv4_addr; flags dynamic,timeout; size 1024; timeout 1d; }\n' +
		' set newconn { type ether_addr; flags dynamic,timeout; size 1024; timeout 1m; }\n' +
		' set heldback { type ether_addr; flags dynamic,timeout; size 1024; timeout 10m; }\n' +
		' chain gate_portal {\n  type nat hook prerouting priority dstnat - 10; policy accept;\n' +
		'  iifname != "' + dev + '" return\n' +
		'  ip daddr ' + vip + ' tcp dport 80 redirect to :' + port + '\n' +
		'  ether saddr @always return\n  ether saddr @allowed return\n  ether saddr @guests return\n' +
		'  fib daddr type local return\n' +
		'  tcp dport 80 update @knock { ether saddr } redirect to :' + port + '\n }\n' +
		' chain gate_forward {\n  type filter hook forward priority filter - 10; policy accept;\n' +
		// byte counters per device, for the live usage list
		(!count ? '' : '  iifname != "' + dev + '" oifname "' + dev + '" update @down { ip daddr counter }\n' +
		'  iifname "' + dev + '" oifname != "' + dev + '" update @up { ip saddr counter }\n') +
		'  iifname != "' + dev + '" accept\n' +
		// One device must not fill the router's connection table: after a burst it may open 20 new connections a second
		(!count ? '' : '  tcp flags & (syn | ack) == syn update @newconn { ether saddr limit rate over 20/second burst 300 packets } update @heldback { ether saddr } drop\n') +
		'  ether saddr @always accept\n' +
		'  ether saddr @guests accept\n' +
		'  ether saddr @allowed update @seen { ether saddr } accept\n' +
		'  update @knock { ether saddr }\n' +
		'  meta l4proto tcp reject with tcp reset\n  reject\n }\n}\n';
}

// ---------- guests ----------

function endguest(mac) {
	nftset('delete', 'guests', mac);
	let v = db.guests[mac], now = time();
	if (v && v.end > now) v.end = now;
}

function startguest(mac) {
	let now = time(), secs = db.guestset.minutes * 60;
	for (let m, v in db.guests) if (v.end < now && v.t + db.guestset.wait * 3600 < now) delete db.guests[m];
	db.guests[mac] = { t: now, end: now + secs };
	return system(sprintf('nft add element inet wifigate guests "{ %s timeout %ds }" 2>/dev/null', mac, secs)) == 0;
}

// ---------- devices and codes ----------

function lastseen() { return readjson(RUN + '/last.json', {}); }

function dhcp() {
	let r = {};
	for (let l in split(fs.readfile(LEASES) || '', '\n')) {
		let f = split(l, ' ');
		if (length(f) >= 4 && ismac(f[1])) r[f[1]] = { ip: f[2], host: f[3] == '*' ? '' : f[3] };
	}
	return r;
}

// Current address of each device: live table first, then what DHCP gave out
function addresses() {
	let r = {}, l = dhcp();
	for (let m in l) r[m] = l[m].ip;
	for (let line in split(fs.readfile(ARP) || '', '\n')) {
		let f = split(trim(line), /[ \t]+/);
		if (ismac(f[3]) && f[2] != '0x0' && !(r[f[3]] && l[f[3]])) r[f[3]] = f[0];
	}
	return r;
}

function mac_of(ip) {
	for (let l in split(fs.readfile(ARP) || '', '\n')) {
		let f = split(trim(l), /[ \t]+/);
		if (f[0] == ip && ismac(f[3]) && f[3] != '00:00:00:00:00:00') return f[3];
	}
	return null;
}

function clean(s, max) {
	s = trim(replace(type(s) == 'string' ? s : '', /[[:cntrl:]]/g, ' '));
	// cut on a character boundary, not in the middle of an Arabic letter
	if (length(s) > max) {
		s = substr(s, 0, max);
		while (length(s) && (ord(s, length(s) - 1) & 0xC0) == 0x80) s = substr(s, 0, length(s) - 1);
		if (length(s) && ord(s, length(s) - 1) >= 0xC0) s = substr(s, 0, length(s) - 1);
	}
	return s;
}

function normcode(s) {
	s = type(s) == 'string' ? s : '';
	for (let i = 0; i < 10; i++) {
		s = replace(s, chr(0xD9, 0xA0 + i), '' + i);  // Arabic digits
		s = replace(s, chr(0xDB, 0xB0 + i), '' + i);  // Persian digits
	}
	return lc(replace(s, /[^A-Za-z0-9]/g, ''));
}

function random_bytes(n) {
	let f = fs.open('/dev/urandom', 'r'), s = f.read(n);
	f.close();
	return s;
}

function hex(s) {
	let r = '';
	for (let i = 0; i < length(s); i++) r += sprintf('%02x', ord(s, i));
	return r;
}

function newcode() {
	while (true) {
		let b = random_bytes(16), c = '';
		for (let i = 0; i < 16 && length(c) < 8; i++)
			if (ord(b, i) < 250) c += ord(b, i) % 10;
		if (length(c) == 8 && !length(filter(values(db.codes), x => x.code == c))) return c;
	}
}

function find_code(code) {
	for (let id, c in db.codes) if (c.code == code) return id;
	return null;
}

function bound(id) { return filter(keys(db.devices), m => db.devices[m].code == id); }

// Take a device off its person, and remember why so the owner can see it and put it back
function drop(mac, why, by) {
	let d = db.devices[mac];
	cut(mac);
	if (d && why) {
		db.lost[mac] = { t: time(), id: d.code, who: db.codes[d.code]?.name, name: d.name, why: why, by: by };
		let old = sort(keys(db.lost), (a, b) => db.lost[a].t - db.lost[b].t);
		while (length(old) > 200) delete db.lost[shift(old)];
	}
	delete db.devices[mac];
}

// Give a device a place. Idle devices lose theirs only when somebody needs it.
function admit(mac) {
	let d = db.devices[mac], c = d ? db.codes[d.code] : null;
	if (!c || c.paused) return false;
	let allowed = members('allowed');
	if (allowed[mac]) return true;
	let mine = filter(bound(d.code), m => allowed[m]);
	if (length(mine) >= c.limit) {
		let seen = members('seen'), last = lastseen();
		let idle = sort(filter(mine, m => !seen[m]), (a, b) => (last[a] || 0) - (last[b] || 0));
		while (length(mine) >= c.limit && length(idle)) {
			let gone = shift(idle);
			cut(gone);
			mine = filter(mine, m => m != gone);
		}
		if (length(mine) >= c.limit) return false;
	}
	nftset('add', 'seen', mac);
	return nftset('add', 'allowed', mac);
}

// After a limit is lowered or a code is paused
function enforce(id) {
	let c = db.codes[id], allowed = members('allowed'), seen = members('seen'), last = lastseen();
	let mine = sort(filter(bound(id), m => allowed[m]),
		(a, b) => (seen[a] ? 1 : 0) - (seen[b] ? 1 : 0) || (last[a] || 0) - (last[b] || 0));
	let keep = (!c || c.paused) ? 0 : c.limit;
	while (length(mine) > keep) cut(shift(mine));
}

function bind(mac, id) {
	let old = db.devices[mac];
	if (old?.code != id) {
		cut(mac);
		endguest(mac);
		let c = db.codes[id], now = time();
		db.devices[mac] = { code: id, name: old?.name || db.lost[mac]?.name || clean(dhcp()[mac]?.host, 40), added: now, last: now };
		delete db.lost[mac];
		c.joins = filter(c.joins || [], t => t > now - 30 * DAY);
		push(c.joins, now);
		if (length(c.joins) > 20) shift(c.joins);
		// a very long list loses its longest unused devices, never one that is online
		let mine = bound(id), extra = length(mine) - max(KEEP, c.limit * 2);
		if (extra > 0) {
			let last = lastseen(), allowed = members('allowed');
			let list = sort(filter(mine, m => m != mac && !allowed[m]),
				(a, b) => (last[a] || db.devices[a].last) - (last[b] || db.devices[b].last));
			while (extra-- > 0 && length(list)) drop(shift(list), 'many');
		}
	}
}

// Once a day: store last use, forget what nobody has used for months
function forget() {
	let last = lastseen(), now = time(), allowed = members('allowed');
	for (let m in keys(db.devices)) {
		let d = db.devices[m];
		d.last = allowed[m] ? now : max(d.last || 0, last[m] || 0);
		if (d.last < now - FORGET) drop(m, 'unused');
	}
}

function devlist(id, self) {
	let allowed = members('allowed'), seen = members('seen'), last = lastseen(), ips = addresses(), r = [];
	for (let m in bound(id)) {
		let d = db.devices[m];
		push(r, { mac: m, ip: ips[m], name: d.name, self: m == self, place: !!allowed[m], online: !!(allowed[m] && seen[m]),
			last: last[m] || d.last });
	}
	return sort(r, (a, b) => (b.self - a.self) || (b.online - a.online) || (b.last - a.last));
}

// ---------- reserved addresses ----------
// These are the router's own static leases (/etc/config/dhcp), the same list LuCI shows.

function ipnum(s) {
	let p = type(s) == 'string' ? match(s, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/) : null, n = 0;
	if (!p) return null;
	for (let i = 1; i <= 4; i++) {
		if (+p[i] > 255 || (length(p[i]) > 1 && substr(p[i], 0, 1) == '0')) return null;
		n = n * 256 + int(p[i]);
	}
	return n;
}
function ipstr(n) { return sprintf('%d.%d.%d.%d', n >> 24 & 255, n >> 16 & 255, n >> 8 & 255, n & 255); }

// the home network: { ip: router, first, last }
function lan() {
	let dev = trim(sh('uci -q get network.lan.device')) || 'br-lan';
	if (!match(dev, /^[A-Za-z0-9_.-]+$/)) return null;
	for (let l in split(sh('ip -4 -o addr show dev ' + dev), '\n')) {
		let x = match(l, /inet ([0-9.]+)\/([0-9]+)/), n = ipnum(x?.[1]), bits = int(x?.[2] || 0);
		if (n == null || bits < 8 || bits > 30) continue;
		let size = 1 << (32 - bits), net = n - n % size;
		return { ip: x[1], first: ipstr(net + (n == net + 1 ? 2 : 1)), last: ipstr(net + size - 2) };
	}
	return null;
}

function reserved() {
	let s = {};
	for (let l in split(sh('uci -q -X show dhcp'), '\n')) {
		let x = match(l, /^dhcp\.([A-Za-z0-9_]+)=host$/);
		if (x) { s[x[1]] = { id: x[1], macs: [], ip: '', name: '' }; continue; }
		x = match(l, /^dhcp\.([A-Za-z0-9_]+)\.(mac|ip|name)=(.*)$/);
		if (!x || !s[x[1]]) continue;
		let v = replace(x[3], /'/g, '');
		if (x[2] == 'mac') s[x[1]].macs = filter(split(lc(v), /[ \t]+/), ismac);
		else s[x[1]][x[2]] = v;
	}
	return filter(values(s), h => length(h.macs) && ipnum(h.ip) != null);
}

function dhcpsave(cmds) {
	for (let c in cmds)
		if (system('uci -q ' + c) != 0) { system('uci -q revert dhcp'); return 'bad'; }
	if (system('uci -q commit dhcp') != 0) { system('uci -q revert dhcp'); return 'bad'; }
	system('sync; /etc/init.d/dnsmasq reload >/dev/null 2>&1');
	return null;
}

// Returns null when done, or why not
function reserve(mac, ip, name) {
	let n = ipnum(ip), net = lan(), all = reserved(), old = null;
	if (!ismac(mac)) return 'mac';
	if (!net) return 'bad';
	if (n == null || n < ipnum(net.first) || n > ipnum(net.last) || ip == net.ip) return 'ipbad';
	for (let h in all) if (mac in h.macs) old = h;
	for (let h in all) if (h != old && h.ip == ip) return 'iptaken';
	// the router does not hand out an address that someone else still holds
	for (let m, x in addresses()) if (x == ip && m != mac && !(old && m in old.macs)) return 'ipused';
	if (old) return old.ip == ip ? null : dhcpsave([ sprintf("set dhcp.%s.ip='%s'", old.id, ip) ]);
	if (length(all) >= 250) return 'many';
	let id = trim(sh('uci -q add dhcp host'));
	if (!match(id, /^[A-Za-z0-9_]+$/)) return 'bad';
	// the router needs a plain unique computer name; others (Arabic for example) are left out
	let host = replace(replace(type(name) == 'string' ? name : '', /[^A-Za-z0-9]+/g, '-'), /^-+|-+$/g, '');
	host = replace(substr(host, 0, 30), /-+$/, '');
	let cmds = [ sprintf("set dhcp.%s.mac='%s'", id, mac), sprintf("set dhcp.%s.ip='%s'", id, ip) ];
	if (match(host, /[A-Za-z]/) && !length(filter(all, h => lc(h.name) == lc(host)))) push(cmds, sprintf("set dhcp.%s.name='%s'", id, host));
	return dhcpsave(cmds);
}

function unreserve(mac) {
	for (let h in reserved()) if (mac in h.macs) return dhcpsave([ 'delete dhcp.' + h.id ]);
	return 'gone';
}

// ---------- totals per person ----------
// use.json in memory: { prev: last counter reading, days: { day: { id: [down, up] } }, all: { id: [down, up] }, since }
// id is a person, the MAC of an always allowed device, or "guests". Copied to storage now and then.

function today() { return int((time() + (db.tz || 0) * 60) / DAY); }

function totals() {
	let u = readjson(RUN + '/use.json', null) || readjson(CONF + '/usage.json', null) || {};
	u.prev ??= {};
	u.days ??= {};
	u.all ??= {};
	u.since ??= time();
	return u;
}

function account() {
	let u = totals(), ips = addresses(), at = {}, now = time(), day = '' + today();
	for (let m, ip in ips) at[ip] = m;
	for (let i, set in ['down', 'up']) {
		let cur = counted(set), prev = u.prev[set] || {};
		for (let ip, b in cur) {
			let n = b >= (prev[ip] || 0) ? b - (prev[ip] || 0) : b, m = at[ip];
			if (!n || !m) continue;
			let c = db.devices[m]?.code;
			let id = db.always[m] ? m : db.codes[c] ? c : db.guests[m]?.end > now - 120 ? 'guests' : null;
			if (!id) continue;
			u.days[day] ??= {};
			for (let t in [u.days[day], u.all]) { t[id] ??= [0, 0]; t[id][i] += n; }
		}
		u.prev[set] = cur;
	}
	writejson(RUN + '/use.json', u);
	return u;
}

function keeptotals() {
	let u = account(), old = today() - 31;
	for (let d in keys(u.days)) if (int(d) < old) delete u.days[d];
	for (let t in [u.all, ...values(u.days)])
		for (let id in keys(t)) if (id != 'guests' && !db.codes[id] && !db.always[id]) delete t[id];
	writejson(RUN + '/use.json', u);
	writejson(CONF + '/usage.json', { days: u.days, all: u.all, since: u.since });
	system('sync');
}

// the firewall counters start from zero again
function recount() { let u = totals(); u.prev = {}; writejson(RUN + '/use.json', u); }

function board(days) {
	let u = account(), r = {}, first = today() - days + 1;
	if (!days) return { since: u.since, sum: u.all };
	for (let d, x in u.days)
		if (int(d) >= first) for (let id, v in x) { r[id] ??= [0, 0]; r[id][0] += v[0]; r[id][1] += v[1]; }
	return { since: u.since, sum: r };
}

// ---------- passwords ----------

function hash(salt, pw) {
	let f = RUN + '/h' + hex(random_bytes(8));
	let p = fs.popen('sha256sum > ' + f, 'w');
	p.write(salt + pw);
	p.close();
	let r = substr(fs.readfile(f) || '', 0, 64);
	fs.unlink(f);
	return length(r) == 64 ? r : null;
}

function setpw(user, pw, must) {
	let salt = hex(random_bytes(16)), h = hash(salt, pw);
	if (!h) return false;
	db.admins[user] ??= { role: 'sub', max: 3 };
	db.admins[user].salt = salt;
	db.admins[user].hash = h;
	db.admins[user].must = !!must;
	return true;
}

function checkpw(user, pw) {
	let a = db.admins[user];
	return !!(a?.hash && hash(a.salt, pw) == a.hash);
}

export { CONF, RUN, DAY, init, save, done, readjson, writejson, sh, ismac, members, counted, nftset, cut, ruleset, startguest, endguest,
	lastseen, dhcp, addresses, mac_of, clean, normcode, random_bytes, hex, newcode, find_code, bound, drop, admit,
	enforce, bind, forget, lan, reserved, reserve, unreserve, account, keeptotals, recount, board, devlist, setpw, checkpw };
WG_EOF
cat > '/www-wifigate/app.css' <<'WG_EOF'
:root{color-scheme:light dark;--bg:#f3f5f4;--card:#fff;--ink:#17211d;--mute:#5a6963;--line:#d9e0dd;--main:#0b6b50;--on:#fff;--bad:#b3261e;--soft:#e4f1ec;--warn:#fff3d6;--wink:#5c4300}
@media(prefers-color-scheme:dark){:root{--bg:#101513;--card:#1a211e;--ink:#e8eeeb;--mute:#9fb0a9;--line:#33403b;--main:#5fcaa6;--on:#06251b;--bad:#ff9d94;--soft:#1f342d;--warn:#3b3014;--wink:#ffe2a0}}
*{box-sizing:border-box}[hidden]{display:none!important}
body{margin:0;background:var(--bg);color:var(--ink);font:17px/1.5 system-ui,-apple-system,"Segoe UI",Tahoma,sans-serif}
main{max-width:640px;margin:0 auto;padding:16px 16px 48px}
header{display:flex;justify-content:space-between;align-items:center;gap:8px;min-height:48px}
h1{font-size:24px;line-height:1.3;margin:20px 0 6px}h2{font-size:19px;margin:28px 0 8px}p{margin:6px 0 12px}
.mute{color:var(--mute);font-size:15px}.card{background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px;margin:10px 0}
label{display:block;font-weight:600;margin:12px 0 4px;font-size:15px}
input,select{width:100%;min-height:48px;padding:8px 12px;border:1px solid var(--mute);border-radius:8px;background:var(--card);color:var(--ink);font:inherit}
input.code{font-size:24px;letter-spacing:.08em;text-align:center;direction:ltr}
button{min-height:44px;padding:8px 14px;border:1px solid var(--line);border-radius:8px;background:var(--card);color:var(--ink);font:inherit;font-size:16px;cursor:pointer}
button.main{background:var(--main);border-color:var(--main);color:var(--on);font-weight:600;width:100%;margin-top:14px;min-height:48px}
button.bad{color:var(--bad)}button.link{border:0;background:none;color:var(--main);padding:8px}button:disabled{opacity:.5}
:focus-visible{outline:3px solid var(--main);outline-offset:2px}
.row{display:flex;justify-content:space-between;align-items:center;gap:10px;flex-wrap:wrap}.row>.grow{flex:1 1 140px;min-width:0;overflow-wrap:anywhere}
.acts{display:flex;gap:8px;flex-wrap:wrap;margin-top:10px}.dev{border-top:1px solid var(--line);padding:10px 0}.dev:first-child{border-top:0}
.on{color:var(--main);font-weight:600}.err{color:var(--bad);min-height:1.5em;margin:8px 0 0}.tip{background:var(--warn);color:var(--wink);border-radius:12px;padding:12px 14px;margin:12px 0}
.big{font:600 30px/1.3 ui-monospace,Menlo,Consolas,monospace;direction:ltr;text-align:center;letter-spacing:.06em;user-select:all;overflow-wrap:anywhere}.made{background:var(--soft)}
code{direction:ltr;unicode-bidi:isolate;font:600 17px ui-monospace,Menlo,Consolas,monospace;user-select:all}
.addr{direction:ltr;display:flex;flex-wrap:wrap;gap:0 14px;font:14px/1.5 ui-monospace,Menlo,Consolas,monospace;color:var(--mute);user-select:text}[dir=rtl] .addr{justify-content:flex-end}
input[type=checkbox]{width:24px;min-height:24px;height:24px;margin:0;accent-color:var(--main)}.check{display:flex;align-items:center;gap:10px;min-height:44px}
.ask{position:fixed;inset:0;background:rgba(0,0,0,.55);display:flex;align-items:center;justify-content:center;padding:16px;z-index:9}.ask .card{width:100%;max-width:420px;margin:0;overflow-wrap:anywhere}.ask .acts button{flex:1;margin-top:8px;width:auto}
.num{direction:ltr;unicode-bidi:isolate;font-weight:600;white-space:nowrap}.bar{height:6px;border-radius:3px;background:var(--main);margin-top:6px;min-width:2px}
/* admin tabs */
.admin .err.good{color:var(--main)}
@media(max-width:959px){#al .dev>.grow,#cs .dev>.grow{flex-basis:100%}#al .dev,#cs .dev,#wt .dev{justify-content:flex-start}}
.fixip{font-size:18px}#rb{margin:0 0 4px}#rl .grow{flex-basis:100%}#rl .tip{margin:8px 0;padding:8px 12px;font-size:15px}
@media(max-width:959px){#p_devices[data-s=wait]>section:not(.s_wait),#p_devices[data-s=always]>section:not(.s_always),#p_devices[data-s=res]>section:not(.s_res){display:none}#ds{margin-top:14px}}
[dir=rtl] .fixip{text-align:right}
@media(min-width:960px){#p_devices:not([hidden]){grid-template-rows:auto 1fr}.s_wait{grid-area:1/1}.s_res{grid-area:2/1}.s_always{grid-area:1/2/3/3}.seg.narrow{display:none}#rb{width:auto}#rl .grow{flex-basis:140px}}
#cs .card>.row:first-child{flex-wrap:nowrap}#cs .card>.row:first-child>.grow{flex-basis:0}#wt .grow{flex-basis:100%}#wt .tip{margin:8px 0;padding:8px 12px;font-size:15px}
#tabs{display:flex;gap:2px;position:sticky;top:0;z-index:5;margin:8px -16px 0;padding:0 8px;background:var(--bg);border-bottom:1px solid var(--line);overflow-x:auto}
#tabs button{flex:1 0 auto;border:0;border-bottom:3px solid transparent;border-radius:0;background:none;color:var(--mute);padding:8px 6px;min-height:48px;font-size:15px;white-space:nowrap}#tabs [aria-selected=true]{color:var(--main);border-color:var(--main);font-weight:600}
.badge{display:inline-block;min-width:20px;margin-inline-start:5px;padding:0 5px;border-radius:10px;background:var(--main);color:var(--on);font-size:13px;line-height:20px}
.pane h2{margin:20px 0 8px}h3{font-size:15px;margin:18px 0 0;color:var(--mute)}#cf{display:none}#cf.open{display:block}#q{margin-top:6px}
.seg{display:flex;margin:8px 0;border:1px solid var(--line);border-radius:10px;overflow:hidden;background:var(--card)}.seg button{flex:1;border:0;border-radius:0;background:none;padding:8px 4px;font-size:15px}.seg button+button{border-inline-start:1px solid var(--line)}.seg [aria-pressed=true]{background:var(--main);color:var(--on);font-weight:600}.seg button:focus-visible{outline-offset:-4px}
.rank{display:flex;gap:12px;align-items:flex-start}.rank .grow{flex:1;min-width:0;overflow-wrap:anywhere}.pos{flex:0 0 28px;height:28px;border-radius:14px;text-align:center;line-height:28px;font-weight:600;color:var(--mute)}.pos.top{background:var(--soft);color:var(--main)}.pos:empty{visibility:hidden}.split{display:flex;gap:0 16px;flex-wrap:wrap}
@media(min-width:960px){.admin main{max-width:1240px;padding:16px 32px 64px}.admin #lf,.admin #pf{max-width:440px;margin:0 auto}#tabs{margin:8px 0 0;padding:0}#tabs button{flex:0 0 auto;padding:8px 20px;font-size:16px}
.pane{display:grid;grid-template-columns:minmax(0,1fr) minmax(0,1fr);gap:0 40px;align-items:start}.pane.list{display:block}#p_people #cf.open{display:grid;grid-template-columns:2fr 1fr 2fr auto;gap:0 12px;align-items:end}#cf>*{grid-row:3}#cf strong{grid-area:1/1/2/-1}#cf label{grid-row:2}#cf label[for=n],#cf #n{grid-column:1}#cf label[for=l],#cf #l{grid-column:2}#cf label[for=k],#cf #k{grid-column:3}#cf .main{grid-column:4;width:auto;margin:0}
#cs{display:grid;grid-template-columns:repeat(auto-fill,minmax(360px,1fr));gap:12px;align-items:start;margin-top:12px}#cs .card{margin:0}#cs>p{margin:6px 0}.made .big{text-align:start;margin:4px 0}#made{display:flex;align-items:center;gap:8px 24px;flex-wrap:wrap}}
WG_EOF
cat > '/www-wifigate/app.js' <<'WG_EOF'
var lang='ar';try{lang=localStorage.getItem('wglang')||(/^ar/i.test(navigator.language||'')?'ar':'en')}catch(e){lang=/^ar/i.test(navigator.language||'')?'ar':'en'}
function $(i){return document.getElementById(i)}
function t(k,a,b){var s=(T[k]||[k,k])[lang=='ar'?1:0];return s.replace('{a}',a).replace('{b}',b)}
function el(tag,cls,text){var e=document.createElement(tag);if(cls)e.className=cls;if(text!=null)e.textContent=text;return e}
function btn(text,fn,cls){var b=el('button',cls,text);b.type='button';b.onclick=function(){b.disabled=true;Promise.resolve(fn()).then(function(){b.disabled=false},function(){b.disabled=false})};return b}
function rate(b){var m=b*8/1e6;return'\u2066'+(m>=1?m.toFixed(1)+' Mbit/s':Math.round(m*1000)+' kbit/s')+'\u2069'}
function size(b){return'\u2066'+(b>=1e9?(b/1e9).toFixed(2)+' GB':b>=1e6?(b/1e6).toFixed(1)+' MB':Math.round(b/1e3)+' KB')+'\u2069'}
function dur(s){var m=Math.max(1,Math.ceil(s/60));return m<=90?t('dm',m):t('dh',Math.ceil(m/60))}
function addr(d){var e=el('div','addr');e.appendChild(el('span','','IP '+(d.ip||'-')));e.appendChild(el('span','','MAC '+d.mac));return e}
/* several fields in one window: resolves to {name:value}, 'no' for the red button, or null */
function askform(text,note,fields,o){return new Promise(function(done){var d=el('div','ask'),b=el('form','card'),inp={};d.setAttribute('role','dialog');d.setAttribute('aria-modal','true');d.setAttribute('aria-label',text);
 b.appendChild(el('strong','',text));if(note)b.appendChild(note);
 fields.forEach(function(f){var w=el('div'),l=el('label','',f.label),i=el(f.list?'select':'input');i.id='af_'+f.k;l.htmlFor=i.id;if(f.list)f.list.forEach(function(x){var p=el('option','',x[1]);p.value=x[0];i.appendChild(p)});else{i.value=f.value;i.maxLength=60;i.autocomplete='off';if(f.num){i.type='number';i.min=1;i.max=f.num;i.inputMode='numeric'}}w.appendChild(l);w.appendChild(i);b.appendChild(w);inp[f.k]=i;i.wrap=w});
 if(o.change){inp[o.change[0]].onchange=function(){o.change[1](inp)};o.change[1](inp)}
 function end(v){d.remove();document.removeEventListener('keydown',key);done(v)}function key(e){if(e.key=='Escape')end(null)}
 var r=el('div','acts');r.appendChild(el('button','main',o.ok));if(o.no)r.appendChild(btn(o.no,function(){end('no')},'bad'));r.appendChild(btn(o.later,function(){end(null)}));b.appendChild(r);
 b.onsubmit=function(e){e.preventDefault();var v={};for(var k in inp)v[k]=inp[k].value;end(v)};document.addEventListener('keydown',key);d.appendChild(b);document.body.appendChild(d);var first=inp[fields[0].k];first.focus();if(first.select)first.select()})}
function copyfrom(node,b){var r=document.createRange();r.selectNodeContents(node);var s=getSelection();s.removeAllRanges();s.addRange(r);if(document.execCommand('copy'))b.textContent=t('copied')}
/* question window inside the page: browsers can block their own pop-ups */
function ask(text,o){o=o||{};return new Promise(function(done){var d=el('div','ask'),b=el('form','card'),i,from=document.activeElement;d.setAttribute('role','dialog');d.setAttribute('aria-modal','true');d.setAttribute('aria-label',text);
 b.appendChild(el('p','',text));
 if(o.list){i=el('select');o.list.forEach(function(x){var p=el('option','',x[1]);p.value=x[0];i.appendChild(p)})}else if('value' in o){i=el('input');i.value=o.value==null?'':o.value;i.maxLength=60;i.autocomplete='off'}
 if(i){i.setAttribute('aria-label',text);b.appendChild(i)}
 function end(v){d.remove();document.removeEventListener('keydown',key);if(from&&from.focus)from.focus();done(v)}
 function key(e){if(e.key=='Escape')end(null)}
 var r=el('div','acts'),y=el('button','main',o.ok||t('okb'));r.appendChild(y);r.appendChild(btn(t('cancel'),function(){end(null)}));b.appendChild(r);
 b.onsubmit=function(e){e.preventDefault();end(i?i.value:true)};document.addEventListener('keydown',key);d.appendChild(b);document.body.appendChild(d);(i||y).focus();if(i&&i.select)i.select()})}
function paint(){document.documentElement.lang=lang;document.documentElement.dir=lang=='ar'?'rtl':'ltr';
 document.querySelectorAll('[data-t]').forEach(function(e){e.textContent=t(e.dataset.t)});$('lang').textContent=lang=='ar'?'English':'العربية'}
function api(o){return fetch('/cgi-bin/api',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify(o),credentials:'same-origin'}).then(function(r){return r.json()}).catch(function(){return{error:'net'}})}
function ago(last,now){var s=Math.max(0,now-last);if(s<3600)return t('mins',Math.max(1,Math.round(s/60)));if(s<172800)return t('hours',Math.round(s/3600));return t('days',Math.round(s/86400))}
window.addEventListener('DOMContentLoaded',function(){$('lang').onclick=function(){lang=lang=='ar'?'en':'ar';try{localStorage.setItem('wglang',lang)}catch(e){}paint();if(window.draw)draw()};paint();boot()});
var T={
 net:['No answer from the router. Check that you are on the Wi-Fi, then try again.','لا يوجد رد من الراوتر. تأكد أنك متصل بالواي فاي ثم حاول مرة أخرى.'],
 mins:['{a} min ago','قبل {a} دقيقة'],hours:['{a} h ago','قبل {a} ساعة'],days:['{a} days ago','قبل {a} يوم'],
 online:['Online now','متصل الآن'],idle:['Idle','خامل'],device:['Device','جهاز'],wait:['Too many wrong tries. Wait 15 minutes, then try again.','محاولات خاطئة كثيرة. انتظر 15 دقيقة ثم حاول مرة أخرى.'],
 rename:['Rename','تغيير الاسم'],signout:['Sign out','تسجيل خروج'],remove:['Remove','حذف'],newname:['New name','الاسم الجديد'],bad:['That did not work. Reload the page and try again.','لم تنجح العملية. أعد تحميل الصفحة وحاول مرة أخرى.'],
 /* portal */
 title:['Wi-Fi sign in','تسجيل الدخول إلى الواي فاي'],enter:['Enter your personal code to use the internet.','أدخل رمزك الشخصي لاستخدام الإنترنت.'],code:['Your code','رمزك'],go:['Connect','اتصال'],
 wrong:['That code is not correct. Check it and try again.','الرمز غير صحيح. تأكد منه وحاول مرة أخرى.'],paused:['This code is paused. Ask the person who gave it to you.','هذا الرمز متوقف. راجع الشخص الذي أعطاك إياه.'],
 unknown:['The router cannot recognise this device. Turn Wi-Fi off and on, then try again.','لم يتعرف الراوتر على هذا الجهاز. أطفئ الواي فاي وشغّله ثم حاول مرة أخرى.'],signin:['Enter your code first.','أدخل رمزك أولاً.'],
 hello:['You are online, {a}','أنت متصل، {a}'],always:['This device is always allowed. No code needed.','هذا الجهاز مسموح دائماً ولا يحتاج إلى رمز.'],
 full:['Your code is in use on {a} devices','رمزك مستخدم على {a} من الأجهزة'],fullhelp:['Sign out one device below to use this one.','سجّل خروج أحد الأجهزة أدناه لتستخدم هذا الجهاز.'],
 count:['{a} of {b} places in use','{a} من {b} أماكن مستخدمة'],yours:['Your devices','أجهزتك'],self:['this device','هذا الجهاز'],
 change:['Change my code','تغيير رمزي'],changeask:['Get a new code? The old code stops working and all your other devices are signed out.','هل تريد رمزاً جديداً؟ سيتوقف الرمز القديم ويُسجَّل خروج كل أجهزتك الأخرى.'],
 newis:['Your new code. Write it down:','رمزك الجديد، احفظه:'],
 tip:['Tired of typing your code? On iPhone open Settings > Wi-Fi > (i) > Private Wi-Fi Address and choose Fixed. On Android open this Wi-Fi network\'s settings > Privacy and choose the phone or device MAC.','هل تتعب من كتابة الرمز؟ في الآيفون افتح الإعدادات > Wi-Fi > (i) > عنوان Wi-Fi الخاص واختر «ثابت». في الأندرويد افتح إعدادات هذه الشبكة > الخصوصية واختر عنوان MAC الخاص بالهاتف.'],
 gh:['Just visiting?','زائر فقط؟'],gb:['Continue as guest','الدخول كضيف'],gp:['Internet for {a}. No code needed.','إنترنت لمدة {a} بدون رمز.'],gused:['You already used your guest time. You can be a guest again in {a}.','لقد استخدمت وقت الضيف. يمكنك الدخول كضيف مرة أخرى بعد {a}.'],gfull:['All guest places are in use. Try again later.','كل أماكن الضيوف مستخدمة. حاول لاحقاً.'],gon:['You are online as a guest','أنت متصل كضيف'],gleft:['{a} left. To stay longer, ask for a code at http://my.wifi','بقي {a}. للبقاء مدة أطول اطلب رمزاً من http://my.wifi'],dm:['{a} minutes','{a} دقيقة'],dh:['{a} hours','{a} ساعة'],
 useh:['Using the internet now','من يستخدم الإنترنت الآن'],usep:['Busiest first. Updates every 5 seconds while open.','الأكثر استخداماً أولاً. يتحدث كل 5 ثوانٍ ما دام مفتوحاً.'],show:['Show','إظهار'],stop:['Hide','إخفاء'],measuring:['Measuring...','جارٍ القياس...'],nouse:['No one is using the internet right now.','لا أحد يستخدم الإنترنت الآن.'],alltot:['All devices: {a} down, {b} up','كل الأجهزة: {a} تنزيل، {b} رفع'],dn:['Download','تنزيل'],upl:['Upload','رفع'],sofar:['Used so far: {a}','المستخدم حتى الآن: {a}'],guestk:['Guest','ضيف'],alwaysk:['Always allowed','مسموح دائماً'],nonek:['No code','بدون رمز'],
 guestsh:['Guests now','الضيوف الآن'],noguests:['No guests.','لا يوجد ضيوف.'],left:['{a} left','بقي {a}'],endg:['End','إنهاء'],makep:['Give a code','إعطاء رمز'],gset:['Guest settings','إعدادات الضيوف'],gallow:['Allow guests','السماح بالضيوف'],gmin:['Minutes per visit (5 to 1440)','الدقائق لكل زيارة (5 إلى 1440)'],gwait:['Hours before the same device can be a guest again (0 to 720)','الساعات قبل أن يعود نفس الجهاز كضيف (0 إلى 720)'],gmax:['Most guests at the same time (1 to 50)','أقصى عدد ضيوف في نفس الوقت (1 إلى 50)'],savep:['Save','حفظ'],saved:['Saved.','تم الحفظ.'],gnum:['Check the numbers in the guest settings.','تحقق من الأرقام في إعدادات الضيوف.'],
 askh:['No code yet?','ليس لديك رمز؟'],askp:['Write your name and ask. Keep this page open until you get an answer.','اكتب اسمك واطلب رمزاً. أبقِ هذه الصفحة مفتوحة حتى يصلك الرد.'],yname:['Your name','اسمك'],askb:['Ask for a code','اطلب رمزاً'],waitingp:['Your request was sent. Keep this page open. It moves on by itself when you are accepted.','تم إرسال طلبك. أبقِ هذه الصفحة مفتوحة، وستنتقل تلقائياً عند قبولك.'],refused:['Your request was not accepted. Speak to the person who runs this Wi-Fi.','لم يُقبل طلبك. راجع المسؤول عن هذه الشبكة.'],
 freshh:['You are accepted, {a}. This is your code:','تم قبولك، {a}. هذا رمزك:'],freshp:['Save it now. Take a screenshot or write it down. You need it for your other devices, or if this one asks again.','احفظه الآن. التقط صورة للشاشة أو اكتبه. ستحتاجه لأجهزتك الأخرى أو إذا طُلب منك مرة أخرى.'],savedb:['I saved it, continue','حفظته، متابعة'],
 reqh:['New person on the Wi-Fi','شخص جديد على الواي فاي'],reqs:['Waiting for your answer','بانتظار ردك'],wrote:['They wrote: {a}','كتب: {a}'],nowrote:['They did not write a name','لم يكتب اسماً'],answer:['Answer','رد'],accept:['Accept','قبول'],refuse:['Refuse','رفض'],later:['Later','لاحقاً'],newperson:['New person','شخص جديد'],belongs:['This device belongs to','هذا الجهاز يعود إلى'],gone:['That request is already answered or has expired.','تم الرد على هذا الطلب أو انتهت مدته.'],
 okb:['OK','موافق'],cancel:['Cancel','إلغاء'],
 assign:['Give to a person','إضافة إلى شخص'],who:['Whose device is it?','لمن هذا الجهاز؟'],hide:['Hide','إخفاء'],unhide:['Show hidden ({a})','إظهار المخفي ({a})'],waithelp:['No internet until they enter a code or you allow them. A device that has left can stay here for up to 12 hours.','لا إنترنت لها حتى يُدخل رمز أو تسمح لها. قد يبقى الجهاز الذي غادر هنا حتى 12 ساعة.'],
 addmac:['Add by MAC address','إضافة بعنوان MAC'],mac:['That is not a MAC address. Example: a4:5e:60:12:34:56','هذا ليس عنوان MAC. مثال: a4:5e:60:12:34:56'],macl:['MAC address','عنوان MAC'],dname:['Device name','اسم الجهاز'],nopeople:['Create a code for the person first.','أنشئ رمزاً للشخص أولاً.'],
 cont:['Continue to the internet','متابعة إلى الإنترنت'],
 useit:['Use this device','استخدم هذا الجهاز'],
 /* admin */
 atitle:['Wi-Fi codes','رموز الواي فاي'],user:['Username','اسم المستخدم'],pass:['Password','كلمة المرور'],login:['Sign in','دخول'],alogout:['Sign out','خروج'],
 awrong:['Wrong username or password.','اسم المستخدم أو كلمة المرور غير صحيحة.'],must:['Choose your own password to continue.','اختر كلمة مرور خاصة بك للمتابعة.'],oldpass:['Current password','كلمة المرور الحالية'],newpass:['New password (8 or more characters)','كلمة المرور الجديدة (8 أحرف أو أكثر)'],
 savepass:['Save password','حفظ كلمة المرور'],changepass:['Change my password','تغيير كلمة مروري'],passok:['Password changed.','تم تغيير كلمة المرور.'],
 make:['New code','رمز جديد'],pname:['Person\'s name','اسم الشخص'],limit:['Devices at the same time','عدد الأجهزة في نفس الوقت'],own:['Choose the code yourself (optional)','اختر الرمز بنفسك (اختياري)'],create:['Create code','إنشاء الرمز'],
 madefor:['Code for {a}, {b} devices at the same time','رمز {a}، {b} أجهزة في نفس الوقت'],copy:['Copy','نسخ'],copied:['Copied','تم النسخ'],
 people:['People','الأشخاص'],search:['Search by name or code','بحث بالاسم أو الرمز'],none:['No codes yet. Create the first one above.','لا توجد رموز بعد. أنشئ أول رمز أعلاه.'],nomatch:['No match.','لا توجد نتائج.'],
 using:['{a} of {b} online','{a} من {b} متصل'],by:['Added by {a}','أضافه {a}'],closeit:['You are connected. If this window stays open, you can close it.','أنت متصل. إذا بقيت هذه النافذة مفتوحة فيمكنك إغلاقها.'],tab_people:['People','الأشخاص'],tab_usage:['Usage','الاستخدام'],tab_guests:['Guests','الضيوف'],tab_devices:['Devices','الأجهزة'],tab_settings:['Settings','الإعدادات'],manage:['Manage','إدارة'],close:['Close','إغلاق'],myacc:['My account','حسابي'],
 boardh:['Who used the most','الأكثر استخداماً'],d1:['Today','اليوم'],d7:['7 days','7 أيام'],d30:['30 days','30 يوماً'],d0:['All','الكل'],both:['Both','المجموع'],loading:['Loading...','جارٍ التحميل...'],since:['Counting since {a}. Amounts only, never websites.','العدّ منذ {a}. الكميات فقط، وليس المواقع.'],noboard:['Nothing counted yet for this period.','لم يُحسب شيء لهذه المدة بعد.'],total:['Total: {a}','المجموع: {a}'],unused:['Used nothing: {a}','لم يستخدموا شيئاً: {a}'],others:['Guests and always allowed devices','الضيوف والأجهزة المسموحة دائماً'],
 resh:['Reserved addresses','العناوين المحجوزة'],reshelp:['The router always gives these devices the same IP address. This is the same list as Static Leases in OpenWrt.','يعطي الراوتر هذه الأجهزة نفس عنوان IP دائماً. هذه نفس قائمة Static Leases في OpenWrt.'],resadd:['Reserve an address','حجز عنوان'],resip:['IP address','عنوان IP'],resother:['Another device (type its MAC)','جهاز آخر (اكتب عنوان MAC)'],resrange:['Use an address from {a} to {b}.','استخدم عنواناً من {a} إلى {b}.'],resfor:['Address for {a}','عنوان {a}'],chg:['Change','تغيير'],nores:['No reserved addresses yet.','لا توجد عناوين محجوزة بعد.'],resd:['Reserved','محجوز'],
 resok:['Using it now','يستخدمه الآن'],resmove:['Now on {a}. Moves when it reconnects.','الآن على {a}. ينتقل عند إعادة الاتصال.'],resoff:['Not connected','غير متصل'],resdel:['Remove the reservation {a} for {b}? It keeps its internet, but its address can change.','إزالة حجز {a} للجهاز {b}؟ يبقى الإنترنت يعمل لكن قد يتغير عنوانه.'],respriv:['This device uses a private address. If that changes, the reservation stops working. Turn it off on the device for this Wi-Fi first.','يستخدم هذا الجهاز عنواناً خاصاً. إذا تغيّر يتوقف الحجز. أوقفه على الجهاز لهذه الشبكة أولاً.'],ressaved:['Saved. If the address changed, turn the device\'s Wi-Fi off and on.','تم الحفظ. إذا تغيّر العنوان فأطفئ الواي فاي على الجهاز وشغّله.'],
 ipbad:['That address does not fit this network. Choose one in the range shown.','هذا العنوان لا يناسب الشبكة. اختر عنواناً ضمن النطاق المعروض.'],iptaken:['That address is already reserved for another device.','هذا العنوان محجوز لجهاز آخر.'],ipused:['Another device has that address now. Choose a different one.','جهاز آخر يستخدم هذا العنوان الآن. اختر عنواناً آخر.'],ds_wait:['No code','بدون رمز'],ds_always:['Always allowed','مسموح دائماً'],ds_res:['Reserved','محجوز'],
 heldb:['{a} is opening far too many connections. It is slowed down so that others are not affected. Check its apps, such as torrents.','{a} يفتح اتصالات كثيرة جداً. تم إبطاؤه حتى لا يتأثر الآخرون. تحقق من تطبيقاته مثل التورنت.'],movedto:['Now with {a}.','أصبح الآن مع {a}.'],movedfull:['Now with {a}, but offline: all {b} places are in use. Raise the limit or sign out another device.','أصبح مع {a} لكنه غير متصل: كل الأماكن ({b}) مستخدمة. ارفع الحد أو سجّل خروج جهاز آخر.'],waswith:['Was with {a}.','كان مع {a}.'],putback:['Put back with {a}','إعادة إلى {a}'],private:['Private address: it can change and look like a new device.','عنوان خاص: قد يتغير فيظهر كجهاز جديد.'],
 why_self:['Signed out on the device itself,','سجّل الخروج من الجهاز نفسه،'],why_person:['Signed out from "{a}" with the same code,','سُجّل خروجه من "{a}" بنفس الرمز،'],why_newcode:['The code was changed by "{a}",','غيّر "{a}" الرمز،'],why_deleted:['The person was deleted by "{a}",','حذف "{a}" هذا الشخص،'],why_admin:['Removed by admin "{a}",','أزاله المشرف "{a}"،'],why_many:['Removed because the person has too many devices,','أزيل لكثرة أجهزة هذا الشخص،'],why_unused:['Not used for 6 months,','لم يُستخدم منذ 6 أشهر،'],why_guest:['Was a guest, and the time ended','كان ضيفاً وانتهى وقته'],
 byowner:['Added by the owner','أضافه المالك'],notyours:['You can delete only people you added. You can pause this person instead.','يمكنك حذف من أضفتهم فقط. يمكنك إيقاف هذا الشخص بدلاً من ذلك.'],pausedtag:['Paused','متوقف'],nodev:['No devices yet','لا توجد أجهزة بعد'],
 pause:['Pause','إيقاف'],resume:['Resume','تشغيل'],setlimit:['Change limit','تغيير العدد'],replace:['Replace code','استبدال الرمز'],del:['Delete','حذف'],showdev:['Devices ({a})','الأجهزة ({a})'],
 delask:['Delete the code for {a}? All their devices are cut off.','حذف رمز {a}؟ ستنقطع كل أجهزته.'],repask:['Give {a} a new code? The old one stops working and their devices must sign in again.','إعطاء {a} رمزاً جديداً؟ سيتوقف القديم ويجب أن تسجل أجهزته الدخول من جديد.'],
 subs:['Sub-admins','المشرفون'],addsub:['Add sub-admin','إضافة مشرف'],maxper:['Most devices per code','أقصى عدد أجهزة لكل رمز'],firstpass:['First password (8 or more characters)','كلمة المرور الأولى (8 أحرف أو أكثر)'],subsmax:['Up to {a} devices per code','حتى {a} أجهزة لكل رمز'],resetpass:['Reset password','إعادة تعيين كلمة المرور'],
 subdel:['Remove {a}? Codes they made keep working.','حذف {a}؟ الرموز التي أنشأها تبقى تعمل.'],
 alwaysh:['Always allowed','مسموح دائماً'],alwayshelp:['For TVs, printers, access points and your servers. They never need a code.','للتلفزيونات والطابعات ونقاط الوصول والخوادم. لا تحتاج إلى رمز أبداً.'],waiting:['Connected without a code','متصل بدون رمز'],allow:['Always allow','السماح دائماً'],
 name:['Type a name.','اكتب الاسم.'],elimit:['Choose a smaller number of devices.','اختر عدداً أقل من الأجهزة.'],codeshort:['The code needs 6 to 32 English letters or numbers.','يجب أن يكون الرمز من 6 إلى 32 حرفاً إنجليزياً أو رقماً.'],codeused:['Someone already has that code.','هذا الرمز مستخدم لشخص آخر.'],
 username:['Username: 3 to 30 English letters or numbers.','اسم المستخدم: من 3 إلى 30 حرفاً إنجليزياً أو رقماً.'],userused:['That username is taken.','اسم المستخدم موجود مسبقاً.'],short:['The password needs 8 or more characters.','يجب أن تكون كلمة المرور 8 أحرف أو أكثر.'],many:['The list is full (500 codes). Delete unused ones first.','القائمة ممتلئة (500 رمز). احذف غير المستخدم أولاً.'],denied:['Only the owner can do that.','هذا للمالك فقط.'],refresh:['Refresh','تحديث']
};
WG_EOF
cat > '/www-wifigate/index.html' <<'WG_EOF'
<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Wi-Fi</title><link rel="stylesheet" href="/app.css?v=ff763c1ffc"><script>if(!/^(10\.11\.12\.1|my\.wifi)$/.test(location.hostname))location.replace('http://10.11.12.1/')</script><script src="/app.js?v=ff763c1ffc"></script></head><body><main>
<header><strong data-t="title"></strong><button class="link" id="lang" type="button"></button></header>
<div id="gi" class="card made" hidden><strong data-t="gon"></strong><p id="gl"></p><button type="button" class="main" id="gc" data-t="cont"></button></div>
<form id="f" hidden><h1 data-t="title"></h1><p data-t="enter"></p><label for="c" data-t="code"></label><input id="c" class="code" autocomplete="off" autocapitalize="none" spellcheck="false" inputmode="text" maxlength="40"><button class="main" data-t="go"></button></form>
<form id="rq" class="card" hidden><strong data-t="askh"></strong><p class="mute" data-t="askp"></p><label for="yn" data-t="yname"></label><input id="yn" maxlength="60" autocomplete="name"><button class="main" data-t="askb"></button></form>
<div id="gb" class="card" hidden><strong data-t="gh"></strong><p id="gp" class="mute"></p><button type="button" class="main" id="gg" data-t="gb"></button></div>
<p id="rw" class="tip" role="status" hidden></p>
<section id="fr" hidden><h1 id="frh"></h1><div class="card made"><div class="big" id="frc"></div><div id="frb"></div></div><p data-t="freshp"></p><button type="button" class="main" id="frs" data-t="savedb"></button></section>
<p class="err" id="e" role="alert"></p><p id="ah" class="tip" role="status" data-t="closeit" hidden></p>
<section id="s" hidden><h1 id="h"></h1><p id="n" class="mute"></p><button type="button" class="main" id="go2" data-t="cont" hidden></button><div id="nc" class="card made" hidden><div data-t="newis"></div><div class="big" id="ncv"></div></div><div id="tip" class="tip" data-t="tip" hidden></div><div id="ds" hidden><h2 data-t="yours"></h2><div class="card" id="d"></div><div id="x"></div></div></section>
</main><script>
var st;
/* the sign-in window of iPhones rechecks the internet only when a new page opens */
var ios=/iPhone|iPad|iPod/.test(navigator.userAgent)||(/Macintosh/.test(navigator.userAgent)&&navigator.maxTouchPoints>1),popup=ios&&!/Safari\//.test(navigator.userAgent);
/* Android rechecks when a page opens too, but an empty 204 answer opens nothing, so open this page again */
var droid=/Android/.test(navigator.userAgent),step=+((/[?&]ok=(\d)/.exec(location.search)||[])[1]||0),again;popup=popup||droid;
function leave(){if(droid)location.replace('/?ok='+(step%8+1));else location.href='http://captive.apple.com/hotspot-detect.html'}
/* the first recheck can come too early, so repeat it twice, unless the person is using the page */
function recheck(){if(droid&&step&&step<3&&st&&!st.fresh&&/^(online|guest|always)$/.test(st.state))again=setTimeout(leave,3500)}
document.addEventListener('pointerdown',function(){clearTimeout(again)});
function err(k){$('e').textContent=k?t(k):''}
function show(r){if(r.error){err(r.error);if(r.error=='signin'){st={state:'new'};draw()}return}err('');st=r;draw()}
function run(o){return api(o).then(show)}
function draw(){if(!st)return;var s=st.state,l=st.devices||[];$('ah').hidden=!(droid&&step&&/^(online|guest|always)$/.test(s));var open=s=='new'||s=='guest';$('gi').hidden=s!='guest';if(s=='guest'){$('gl').textContent=t('gleft',dur(st.left));$('gc').hidden=!popup}$('gb').hidden=s!='new'||!st.guest;if(st.guest){$('gp').textContent=st.guest=='yes'?t('gp',dur(st.minutes*60)):st.guest=='used'?t('gused',dur(st.again)):t('gfull');$('gg').hidden=st.guest!='yes'}$('f').hidden=!(open||s=='unknown'||s=='paused');$('s').hidden=!$('f').hidden||!!st.fresh;$('rq').hidden=!open||!!st.ask;$('rw').hidden=!open||!st.ask;if(st.ask)$('rw').textContent=t(st.ask=='refused'?'refused':'waitingp');$('fr').hidden=!st.fresh;poll();if(st.fresh){$('frh').textContent=t('freshh',st.name);$('frc').textContent=st.fresh;$('frb').textContent='';$('frb').appendChild(btn(t('copy'),function(){copyfrom($('frc'),this)}));return}
 if(s=='unknown'||s=='paused')err(s);$('go2').hidden=!popup||s=='new'||s=='full'||s=='unknown'||s=='paused';$('nc').hidden=!st.newcode;$('ncv').textContent=st.newcode||'';$('tip').hidden=!st.tip;$('ds').hidden=!l.length;
 if(s=='always'){$('h').textContent=t('always');$('n').textContent='';return}if(s!='online'&&s!='full')return;
 var used=l.filter(function(d){return d.place}).length;$('h').textContent=s=='online'?t('hello',st.name):t('full',st.limit);$('n').textContent=s=='online'?t('count',used,st.limit):t('fullhelp');
 var box=$('d');box.textContent='';var now=Math.max.apply(0,l.map(function(d){return d.last}));
 var was=s;l.forEach(function(d){var r=el('div','dev row'),g=el('div','grow');g.appendChild(el('strong','',d.name||t('device')));if(d.self)g.appendChild(document.createTextNode(' ('+t('self')+')'));
  g.appendChild(el('div',d.online?'on':'mute',d.online?t('online'):d.place?t('idle'):t('idle')+', '+ago(d.last,st.now||now)));g.appendChild(addr(d));r.appendChild(g);
  r.appendChild(btn(t('rename'),function(){return ask(t('newname'),{value:d.name}).then(function(n){if(n!=null)return run({action:'rename',mac:d.mac,name:n})})}));
  r.appendChild(btn(d.place?t('signout'):t('remove'),function(){return run({action:'signout',mac:d.mac}).then(function(){if(popup&&was=='full'&&st&&st.state=='online')setTimeout(leave,1200)})},'bad'));box.appendChild(r)});
 $('x').textContent='';$('x').appendChild(btn(t('change'),function(){return ask(t('changeask')).then(function(y){if(y)return run({action:'changecode'})})}))}
$('f').onsubmit=function(ev){ev.preventDefault();var b=this.querySelector('.main');b.disabled=true;run({action:'login',code:$('c').value}).then(function(){b.disabled=false;if(popup&&st&&st.state=='online')setTimeout(leave,1200)})};$('go2').onclick=leave;
var timer;function poll(){clearTimeout(timer);var w=st&&(st.state=='new'||st.state=='guest')&&st.ask=='waiting';if(w||st&&st.state=='guest')timer=setTimeout(function(){api({action:'me'}).then(function(r){if(r.error)poll();else show(r)})},w?5000:30000)}
$('gg').onclick=function(){var b=this;b.disabled=true;run({action:'guest'}).then(function(){b.disabled=false;if(popup&&st&&st.state=='guest')setTimeout(leave,1500)})};$('gc').onclick=leave;
$('rq').onsubmit=function(ev){ev.preventDefault();var b=this.querySelector('.main');b.disabled=true;run({action:'ask',name:$('yn').value}).then(function(){b.disabled=false})};
$('frs').onclick=function(){run({action:'saved'}).then(function(){if(popup&&st&&st.state=='online')leave()})};
function boot(){run({action:'me'}).then(recheck)}
</script></body></html>
WG_EOF
cat > '/www-wifigate/admin/index.html' <<'WG_EOF'
<!doctype html><html lang="ar" dir="rtl"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>Wi-Fi codes</title><link rel="stylesheet" href="/app.css?v=ff763c1ffc"><script src="/app.js?v=ff763c1ffc"></script></head><body class="admin"><main>
<header><strong data-t="atitle"></strong><span><button class="link" id="lang" type="button"></button><button class="link" id="out" type="button" data-t="alogout" hidden></button></span></header>
<form id="lf" hidden><h1 data-t="atitle"></h1><label for="u" data-t="user"></label><input id="u" autocomplete="username" autocapitalize="none" dir="ltr"><label for="p" data-t="pass"></label><input id="p" type="password" autocomplete="current-password" dir="ltr"><button class="main" data-t="login"></button></form>
<form id="pf" hidden><h1 data-t="changepass"></h1><p data-t="must" id="mustp"></p><label for="po" data-t="oldpass"></label><input id="po" type="password" autocomplete="current-password" dir="ltr"><label for="pn" data-t="newpass"></label><input id="pn" type="password" autocomplete="new-password" dir="ltr"><button class="main" data-t="savepass"></button></form>
<p class="err" id="e" role="alert"></p>
<div id="app" hidden>
<div id="rqs" class="card made" hidden></div>
<div class="card made" id="made" hidden><div id="mt"></div><div class="big" id="mc" dir="ltr"></div><div id="mb"></div></div>
<nav id="tabs" role="tablist"></nav>
<div class="pane list" id="p_people" role="tabpanel"><section><div class="row"><h2 data-t="people"></h2><span><button type="button" id="rf" data-t="refresh"></button> <button type="button" id="nb" data-t="make" aria-expanded="false"></button></span></div><form class="card" id="cf"><strong data-t="make"></strong><label for="n" data-t="pname"></label><input id="n" maxlength="60" autocomplete="off"><label for="l" data-t="limit"></label><input id="l" type="number" min="1" value="2" inputmode="numeric"><label for="k" data-t="own"></label><input id="k" maxlength="32" autocomplete="off" autocapitalize="none" dir="ltr"><button class="main" data-t="create"></button></form><input id="q" type="search"><div id="cs"></div></section></div>
<div class="pane" id="p_usage" role="tabpanel" hidden><section><h2 data-t="boardh"></h2><div class="seg" id="bd"></div><div class="seg" id="bm"></div><div class="card" id="bl"></div><p class="mute" id="bs"></p></section><section><h2 data-t="useh"></h2><div class="card" id="us"></div></section></div>
<div class="pane" id="p_guests" role="tabpanel" hidden><section><h2 data-t="guestsh"></h2><div class="card" id="gs"></div></section><section class="own" hidden><h2 data-t="gset"></h2><form class="card" id="gf"><label class="check"><input type="checkbox" id="go"><span data-t="gallow"></span></label><label for="gm" data-t="gmin"></label><input id="gm" type="number" min="5" max="1440" inputmode="numeric"><label for="gw" data-t="gwait"></label><input id="gw" type="number" min="0" max="720" inputmode="numeric"><label for="gx" data-t="gmax"></label><input id="gx" type="number" min="1" max="50" inputmode="numeric"><button class="main" data-t="savep"></button></form></section></div>
<div class="pane" id="p_devices" role="tabpanel" hidden data-s="wait"><div class="seg narrow" id="ds"></div><section class="s_wait"><h2 data-t="waiting"></h2><p class="mute" data-t="waithelp"></p><div class="card" id="wt"></div><button type="button" id="uh" hidden></button></section><section class="s_always"><h2 data-t="alwaysh"></h2><p class="mute" data-t="alwayshelp"></p><div class="card" id="al"></div><form class="card" id="mf"><strong data-t="addmac"></strong><label for="mm" data-t="macl"></label><input id="mm" dir="ltr" autocomplete="off" autocapitalize="none" maxlength="17"><label for="mn" data-t="dname"></label><input id="mn" autocomplete="off" maxlength="40"><button class="main" data-t="allow"></button></form></section><section class="s_res"><h2 data-t="resh"></h2><p class="mute" data-t="reshelp"></p><button type="button" id="rb" class="main" data-t="resadd"></button><div class="card" id="rl"></div></section></div>
<div class="pane" id="p_settings" role="tabpanel" hidden><section class="own" hidden><h2 data-t="subs"></h2><div id="as"></div><form class="card" id="af"><strong data-t="addsub"></strong><label for="au" data-t="user"></label><input id="au" autocomplete="off" autocapitalize="none" dir="ltr"><label for="ap" data-t="firstpass"></label><input id="ap" autocomplete="off" autocapitalize="none" dir="ltr"><label for="am" data-t="maxper"></label><input id="am" type="number" min="1" max="50" value="3" inputmode="numeric"><button class="main" data-t="addsub"></button></form></section><section><h2 data-t="myacc"></h2><div class="card"><button type="button" id="cp" data-t="changepass"></button></div></section></div>
</div>
</main><script>
var st,open={},forced=false;function say(m){$('e').textContent=m;$('e').classList.add('good')}function err(k){$('e').classList.remove('good');$('e').textContent=k?t(k=='limit'?'elimit':k):'';if(k)$('e').scrollIntoView({block:'center'})}
function view(v){$('lf').hidden=v!='login';$('pf').hidden=v!='pass';$('app').hidden=v!='app';$('out').hidden=v=='login'}
function run(o){return api(o).then(function(r){if(r.error=='signin'){st=null;view('login');err('');return r}if(r.error=='mustchange'){forced=true;$('mustp').hidden=false;view('pass');err('');return r}if(r.error){err(r.error);return r}err('');if(r.codes){st=r;view('app');draw();incoming(r.requests)}return r})}
function boot(){run({action:'list'})}
var mlast;
function made(m,quiet){mlast=m;$('made').hidden=false;$('mt').textContent=t('madefor',m.name,m.limit);$('mc').textContent=m.code;$('mb').textContent='';$('mb').appendChild(btn(t('copy'),function(){copyfrom($('mc'),$('mb').firstChild)}));if(!quiet)$('made').scrollIntoView({block:'center'})}
function num(q,v){return ask(q,{value:v}).then(function(x){return x==null?null:parseInt(x.replace(/[٠-٩]/g,function(d){return'٠١٢٣٤٥٦٧٨٩'.indexOf(d)}),10)||0})}
function draw(){if(!st)return;drawtabs();drawboard();drawuse();if(mlast&&!$('made').hidden)made(mlast,true);$('l').max=st.max;$('q').placeholder=t('search');$('q').setAttribute('aria-label',t('search'));var f=$('q').value.trim().toLowerCase(),box=$('cs');box.textContent='';
 var list=st.codes.filter(function(c){return!f||c.name.toLowerCase().indexOf(f)>=0||c.code.indexOf(f)>=0}).sort(function(a,b){return b.created-a.created});
 if(!list.length)box.appendChild(el('p','mute',t(st.codes.length?'nomatch':'none')));
 list.forEach(function(c){var k=el('div','card'),r=el('div','row'),g=el('div','grow'),n=c.devices.filter(function(d){return d.online}).length;g.appendChild(el('strong','',c.name));var i=el('div',c.paused?'mute':n?'on':'mute',c.paused?t('pausedtag'):t('using',n,c.limit));g.appendChild(i);if(c.by!=st.user)g.appendChild(el('div','mute',c.by?t('by',c.by):t('byowner')));r.appendChild(g);r.appendChild(el('code','',c.code));k.appendChild(r);
  var mg=btn(t(open[c.id]?'close':'manage'),function(){open[c.id]=!open[c.id];draw()});mg.setAttribute('aria-expanded',!!open[c.id]);r.appendChild(mg);if(!open[c.id]){box.appendChild(k);return}
  var a=el('div','acts');
  a.appendChild(btn(t('setlimit'),function(){return num(t('limit'),c.limit).then(function(v){if(v!=null)return run({action:'update',id:c.id,limit:v})})}));
  a.appendChild(btn(t(c.paused?'resume':'pause'),function(){return run({action:'update',id:c.id,paused:!c.paused})}));
  a.appendChild(btn(t('rename'),function(){return ask(t('newname'),{value:c.name}).then(function(v){if(v!=null)return run({action:'update',id:c.id,name:v})})}));
  a.appendChild(btn(t('replace'),function(){return ask(t('repask',c.name)).then(function(y){if(y)return run({action:'newcode',id:c.id}).then(function(r){if(r.created)made(r.created)})})}));
  if(c.mine)a.appendChild(btn(t('del'),function(){return ask(t('delask',c.name),{ok:t('del')}).then(function(y){if(y)return run({action:'delete',id:c.id})})},'bad'));
  var d=el('div');d.style.marginTop='10px';if(!c.devices.length)d.appendChild(el('p','mute',t('nodev')));c.devices.forEach(function(x){var q=el('div','dev row'),w=el('div','grow');w.appendChild(el('strong','',x.name||t('device')));w.appendChild(el('div',x.online?'on':'mute',x.online?t('online'):t('idle')+', '+ago(x.last,st.now)));w.appendChild(addr(x));q.appendChild(w);if(st.owner)q.appendChild(allowit(x));q.appendChild(btn(t(x.place?'signout':'remove'),function(){return run({action:'kick',mac:x.mac})},'bad'));d.appendChild(q)});k.appendChild(d);k.appendChild(a);
  box.appendChild(k)});
 var gs=$('gs');gs.textContent='';if(!st.guests.length)gs.appendChild(el('span','mute',t('noguests')));st.guests.forEach(function(x){var r=el('div','dev row'),g=el('div','grow');g.appendChild(el('strong','',x.name||t('device')));g.appendChild(el('div','on',t('left',dur(x.left))));g.appendChild(addr(x));r.appendChild(g);r.appendChild(btn(t('makep'),function(){return answer({mac:x.mac,ip:x.ip,host:x.host,name:x.name==x.host?'':x.name,t:0},true)}));r.appendChild(btn(t('endg'),function(){return run({action:'endguest',mac:x.mac})},'bad'));gs.appendChild(r)});
 document.querySelectorAll('.own').forEach(function(e){e.hidden=!st.owner});if(!st.owner)return;
 if(!$('gf').contains(document.activeElement)){$('go').checked=st.guestset.on;$('gm').value=st.guestset.minutes;$('gw').value=st.guestset.wait;$('gx').value=st.guestset.max}
drawres();$('uh').hidden=!st.hidden;$('uh').textContent=t('unhide',st.hidden);
 var as=$('as');as.textContent='';st.admins.forEach(function(x){var k=el('div','card'),a=el('div','acts');k.appendChild(el('strong','',x.user));k.appendChild(el('div','mute',x.paused?t('pausedtag'):t('subsmax',x.max)));
  a.appendChild(btn(t('setlimit'),function(){return num(t('maxper'),x.max).then(function(v){if(v!=null)return run({action:'setadmin',user:x.user,max:v})})}));a.appendChild(btn(t('resetpass'),function(){return ask(t('firstpass'),{value:''}).then(function(v){if(v!=null)return run({action:'setadmin',user:x.user,pass:v})})}));a.appendChild(btn(t(x.paused?'resume':'pause'),function(){return run({action:'setadmin',user:x.user,paused:!x.paused})}));a.appendChild(btn(t('remove'),function(){return ask(t('subdel',x.user),{ok:t('remove')}).then(function(y){if(y)return run({action:'deladmin',user:x.user})})},'bad'));k.appendChild(a);as.appendChild(k)});
 rows('al',st.always,function(x){return[giveto(x),btn(t('rename'),function(){return ask(t('newname'),{value:x.name}).then(function(v){if(v!=null)return run({action:'addalways',mac:x.mac,name:v})})}),btn(t('remove'),function(){return run({action:'delalways',mac:x.mac})},'bad')]});
 function rows(id,l,f,h){var b=$(id);b.textContent='';if(!l.length)b.appendChild(el('span','mute','-'));l.forEach(function(x){var r=el('div','dev row'),g=el('div','grow');g.appendChild(el('strong','',x.name||t('device')));g.appendChild(addr(x));if(h)h(x,g);r.appendChild(g);f(x).forEach(function(z){r.appendChild(z)});b.appendChild(r)})}
 rows('wt',st.waiting,function(x){var o=x.lost,back=o&&o.back?[btn(t('putback',o.who),function(){return run({action:'assign',mac:x.mac,id:o.id})})]:[];return back.concat([allowit(x),
  giveto(x),btn(t('hide'),function(){return run({action:'hide',mac:x.mac})})])},function(x,g){var o=x.lost;if(o)g.appendChild(el('div','tip',(o.who?t('waswith',o.who)+' ':'')+t('why_'+o.why,o.by||'')+' '+ago(o.t,st.now)));if(/^.[26ae]/.test(x.mac))g.appendChild(el('div','mute',t('private')))})}
/* move a device between a person and the always allowed list */
function allowit(x){return btn(t('allow'),function(){return ask(t('dname'),{value:x.name,ok:t('allow')}).then(function(v){if(v!=null)return run({action:'addalways',mac:x.mac,name:v})})})}
function giveto(x){return btn(t('assign'),function(){var l=st.codes.filter(function(c){return!c.paused}).map(function(c){return[c.id,c.name]});if(!l.length){err('nopeople');return}
 return ask(t('who'),{list:l}).then(function(v){if(v)return run({action:'assign',mac:x.mac,id:v}).then(function(r){if(r.moved){if(r.moved.online)say(t('movedto',r.moved.who));else{err('');$('e').textContent=t('movedfull',r.moved.who,r.moved.limit)}}})})})}
/* reserved addresses */
function fixed(m){return(st&&st.reserved||[]).filter(function(h){return h.macs.indexOf(m)>=0})[0]}
var addr0=addr;addr=function(d){var e=addr0(d),h=d.mac&&fixed(d.mac);if(h)e.appendChild(el('span','on',t('resd')+(h.ip==d.ip?'':' '+h.ip)));return e};
var part='wait';
function drawres(){seg('ds',[['wait','ds_wait'],['always','ds_always'],['res','ds_res']],part,function(v){part=v;drawres()});$('p_devices').dataset.s=part;
 var b=$('rl');b.textContent='';if(!st.reserved.length)b.appendChild(el('span','mute',t('nores')));
 st.reserved.slice().sort(function(a,c){return a.ip.localeCompare(c.ip,'en',{numeric:true})}).forEach(function(x){var r=el('div','dev row'),g=el('div','grow');g.appendChild(el('strong','',(x.who?x.who+' - ':'')+(x.name||t('device'))));g.appendChild(el('div','num fixip',x.ip));g.appendChild(el('div',x.now==x.ip?'on':'mute',x.now==x.ip?t('resok'):x.now?t('resmove',x.now):t('resoff')));
  x.macs.forEach(function(m){g.appendChild(el('div','addr','MAC '+m))});if(/^.[26ae]/.test(x.mac))g.appendChild(el('div','tip',t('respriv')));r.appendChild(g);
  r.appendChild(btn(t('chg'),function(){return resform({mac:x.mac,ip:x.ip,name:x.name,edit:true})}));r.appendChild(btn(t('remove'),function(){return ask(t('resdel',x.ip,x.name||t('device')),{ok:t('remove')}).then(function(y){if(y)return run({action:'unreserve',mac:x.mac})})},'bad'));b.appendChild(r)})}
function known(){var l=[],seen={};function add(d,who){if(d.mac&&!seen[d.mac]&&!fixed(d.mac)){seen[d.mac]=1;l.push({mac:d.mac,ip:d.ip||'',name:d.name||'',label:(who?who+' - ':'')+(d.name||t('device'))+(d.ip?' ('+d.ip+')':' ('+d.mac+')')})}}
 st.always.forEach(function(d){add(d)});st.codes.forEach(function(c){c.devices.forEach(function(d){add(d,c.name)})});st.waiting.forEach(function(d){add(d)});return l}
function resform(v,why){var l=known(),note=el('div'),tip=el('p','tip');if(why)note.appendChild(el('p','err',t(why)));if(st.lan)note.appendChild(el('p','mute',t('resrange',st.lan.first,st.lan.last)));tip.hidden=true;tip.textContent=t('respriv');note.appendChild(tip);
 var f=[{k:'ip',label:t('resip'),value:v.ip||''}],o={ok:t('savep'),later:t('cancel')};
 if(!v.edit){f=[{k:'dev',label:t('device'),list:l.map(function(d){return[d.mac,d.label]}).concat([['',t('resother')]])},{k:'mac',label:t('macl'),value:v.mac||''}].concat(f,[{k:'name',label:t('dname'),value:v.name||''}]);
  var first=true;o.change=['dev',function(i){if(first&&why&&v.dev!=null)i.dev.value=v.dev;var d=l.filter(function(z){return z.mac==i.dev.value})[0];i.mac.wrap.hidden=i.name.wrap.hidden=!!d;if(!(first&&why))i.ip.value=d?d.ip:'';first=false;tip.hidden=!(d&&/^.[26ae]/.test(d.mac))}]}
 return askform(v.edit?t('resfor',v.name||t('device')):t('resadd'),note,f,o).then(function(r){if(!r)return;var d=l.filter(function(z){return z.mac==r.dev})[0],q={action:'reserve',mac:v.edit?v.mac:d?d.mac:r.mac.trim(),ip:r.ip.trim(),name:v.edit?'':d?d.name:r.name};
  return run(q).then(function(x){if(x.error&&/^(ip|mac)/.test(x.error)){err('');return resform({mac:q.mac,ip:q.ip,name:v.edit?v.name:r.name,dev:r.dev,edit:v.edit},x.error)}if(!x.error)say(t('ressaved'))})})}
$('rb').onclick=function(){resform({})};
/* live usage: speed is the difference between two readings */
var useon=false,prev=null,last=null,ut;
function useloop(){clearTimeout(ut);if(!useon)return;if(document.hidden||!st){ut=setTimeout(useloop,2000);return}
 api({action:'usage'}).then(function(r){if(r.usage&&useon){prev=last;last=r;drawuse()}if(useon)ut=setTimeout(useloop,prev?5000:2500)})}
function drawuse(){var b=$('us');if(!useon)return;b.textContent='';b.appendChild(el('p','mute',t('usep')));(last&&last.held||[]).forEach(function(x){var p=el('div','tip',t('heldb',(x.who?x.who+' - ':'')+(x.name||t('device'))));p.appendChild(addr(x));b.appendChild(p)});
 if(!prev||!last){b.appendChild(el('p','',t('measuring')));return}
 var dt=Math.max(.5,last.at-prev.at),old={},td=0,tu=0;prev.usage.forEach(function(x){old[x.mac]=x});
 var l=last.usage.map(function(x){var o=old[x.mac]||{down:0,up:0};if(!old[x.mac]&&x.down+x.up>0)o={down:x.down,up:x.up};return{x:x,d:Math.max(0,x.down-o.down)/dt,u:Math.max(0,x.up-o.up)/dt}});
 l.forEach(function(a){td+=a.d;tu+=a.u});l=l.filter(function(a){return a.d+a.u>=1000}).sort(function(a,c){return c.d+c.u-a.d-a.u});
 b.appendChild(el('strong','',t('alltot',rate(td),rate(tu))));if(!l.length)b.appendChild(el('p','mute',t('nouse')));
 var top=l.length?l[0].d+l[0].u:1;l.forEach(function(a){var x=a.x,r=el('div','dev'),g=el('div','row'),n=el('div','grow');
  n.appendChild(el('strong','',x.who||x.name||t('device')));n.appendChild(el('div','mute',(x.who?(x.name||t('device'))+' - ':'')+t('sofar',size(x.down+x.up))+(x.kind=='code'?'':' - '+t(x.kind+'k'))));g.appendChild(n);
  var v=el('div');[['dn',a.d],['upl',a.u]].forEach(function(p){var w=el('div');w.appendChild(el('span','mute',t(p[0])+' '));w.appendChild(el('span','num',rate(p[1])));v.appendChild(w)});g.appendChild(v);r.appendChild(g);
  var bar=el('div','bar');bar.style.width=Math.max(1,Math.round((a.d+a.u)/top*100))+'%';r.appendChild(bar);r.appendChild(addr(x));b.appendChild(r)})}
/* tabs */
var tab='people';try{tab=sessionStorage.getItem('wgtab')||tab}catch(e){}
function drawtabs(){var l=['people','usage','guests'].concat(st.owner?['devices']:[],['settings']),n=$('tabs');if(l.indexOf(tab)<0)tab='people';n.textContent='';
 l.forEach(function(k){var on=k==tab,b=el('button','',t('tab_'+k));b.type='button';b.id='t_'+k;b.setAttribute('role','tab');b.setAttribute('aria-selected',on);b.setAttribute('aria-controls','p_'+k);b.tabIndex=on?0:-1;if(k=='guests'&&st.guests.length)b.appendChild(el('span','badge',st.guests.length));b.onclick=function(){pick(k)};n.appendChild(b)});
 ['people','usage','guests','devices','settings'].forEach(function(k){$('p_'+k).hidden=k!=tab});
 var u=tab=='usage';if(u!=useon){useon=u;prev=last=null;useloop();loadboard()}}
function pick(k){tab=k;try{sessionStorage.setItem('wgtab',k)}catch(e){}err('');draw()}
$('tabs').onkeydown=function(e){var d=e.key=='ArrowRight'?1:e.key=='ArrowLeft'?-1:0;if(!d)return;if(lang=='ar')d=-d;var l=[].slice.call(this.children),i=l.findIndex(function(b){return b.id=='t_'+tab}),b=l[(i+d+l.length)%l.length].id;$(b).click();$(b).focus()};
$('nb').onclick=function(){var o=$('cf').classList.toggle('open');this.setAttribute('aria-expanded',o);if(o)$('n').focus()};
/* who used how much */
var days=7,kind='both',brd=null,bt,asked0=0;
function loadboard(){clearTimeout(bt);if(!useon)return;var n=++asked0;api({action:'board',days:days,tz:-new Date().getTimezoneOffset()}).then(function(r){if(n!=asked0)return;if(r.board){brd=r;drawboard()}if(useon)bt=setTimeout(loadboard,60000)})}
function seg(id,l,cur,fn){var b=$(id);b.textContent='';l.forEach(function(x){var c=el('button','',t(x[1]));c.type='button';c.setAttribute('aria-pressed',x[0]===cur);c.onclick=function(){fn(x[0])};b.appendChild(c)})}
function drawboard(){if(!useon)return;seg('bd',[[1,'d1'],[7,'d7'],[30,'d30'],[0,'d0']],days,function(v){days=v;brd=null;drawboard();loadboard()});seg('bm',[['both','both'],['down','dn'],['up','upl']],kind,function(v){kind=v;drawboard()});
 var b=$('bl');b.textContent='';$('bs').textContent='';if(!brd){b.appendChild(el('p','mute',t('loading')));return}
 var val=function(x){return kind=='both'?x.down+x.up:x[kind]},l=brd.board.filter(function(x){return val(x)>0}).sort(function(a,c){return val(c)-val(a)}),ppl=l.filter(function(x){return x.kind=='code'}),oth=l.filter(function(x){return x.kind!='code'}),sum=0;l.forEach(function(x){sum+=val(x)});
 $('bs').textContent=t('since',new Date(brd.since*1000).toLocaleDateString(lang=='ar'?'ar-IQ':'en-GB',{day:'numeric',month:'long',year:'numeric'}));
 if(!l.length){b.appendChild(el('p','mute',t('noboard')));return}
 b.appendChild(el('strong','',t('total',size(sum))));var top=val(l[0]);
 function put(x,i){var r=el('div','dev rank'),g=el('div','grow'),h=el('div','row');r.appendChild(el('span','pos'+(i<3?' top':''),i==null?'':i+1));h.appendChild(el('strong','grow',x.kind=='guests'?t('tab_guests'):x.name));h.appendChild(el('span','num',size(val(x))));g.appendChild(h);
  if(kind=='both'){var m=el('div','mute split');m.appendChild(el('span','',t('dn')+' '+size(x.down)));m.appendChild(el('span','',t('upl')+' '+size(x.up)));g.appendChild(m)}
  var w=el('div','bar');w.style.width=Math.max(1,Math.round(val(x)/top*100))+'%';g.appendChild(w);r.appendChild(g);b.appendChild(r)}
 ppl.forEach(put);var z=st.codes.length-ppl.length;if(z>0)b.appendChild(el('p','mute',t('unused',z)));if(oth.length){b.appendChild(el('h3','',t('others')));oth.forEach(function(x){put(x,null)})}}
var asked={},title=document.title;
function incoming(l){l=l||[];st.requests=l;document.title=(l.length?'('+l.length+') ':'')+title;var b=$('rqs');b.hidden=!l.length;b.textContent='';if(l.length)b.appendChild(el('strong','',t('reqs')));
 l.forEach(function(x){var r=el('div','dev row'),g=el('div','grow');g.appendChild(el('strong','',x.name||x.host||t('device')));g.appendChild(addr(x));r.appendChild(g);r.appendChild(btn(t('answer'),function(){return answer(x)}));b.appendChild(r)});
 if(document.querySelector('.ask'))return;for(var i=0;i<l.length;i++)if(asked[l[i].mac]!=l[i].t){answer(l[i]);break}}
function answer(x,guest){if(!guest)asked[x.mac]=x.t;var note=el('div');note.appendChild(el('p','',x.name?t('wrote',x.name):t('nowrote')));if(x.host)note.appendChild(el('div','mute',t('device')+': '+x.host));note.appendChild(addr(x));
 var who=[['',t('newperson')]].concat(st.codes.filter(function(c){return!c.paused}).map(function(c){return[c.id,c.name]}));
 return askform(t('reqh'),note,[{k:'name',label:t('pname'),value:x.name},{k:'limit',label:t('limit'),value:Math.min(2,st.max),num:st.max},{k:'id',label:t('belongs'),list:who}],{ok:t('accept'),no:guest?null:t('refuse'),later:t('later'),change:['id',function(i){i.name.wrap.hidden=i.limit.wrap.hidden=!!i.id.value}]}).then(function(v){
  if(v=='no')return run({action:'refuse',mac:x.mac});if(!v){incoming(st.requests);return}
  return run({action:'approve',mac:x.mac,name:v.name,limit:v.limit,id:v.id||null}).then(function(r){if(!guest&&r.error&&r.error!='gone')asked[x.mac]=0;if(r.error=='gone')boot()})})}
setInterval(function(){if(!st||document.hidden||$('app').hidden)return;api({action:'requests'}).then(function(r){if(r.requests&&st)incoming(r.requests);else if(r.error=='signin'){st=null;view('login')}})},8000);
function form(id,fn){$(id).onsubmit=function(ev){ev.preventDefault();var b=this.querySelector('.main');b.disabled=true;fn().then(function(){b.disabled=false})}}
form('gf',function(){return run({action:'guestset',on:$('go').checked,minutes:$('gm').value,wait:$('gw').value,max:$('gx').value}).then(function(r){if(!r.error)say(t('saved'))})});
form('mf',function(){return run({action:'addalways',mac:$('mm').value.trim(),name:$('mn').value}).then(function(r){if(!r.error)$('mm').value=$('mn').value=''})});$('uh').onclick=function(){run({action:'unhide'})};
form('lf',function(){return api({action:'adminlogin',user:$('u').value.trim(),pass:$('p').value}).then(function(r){if(r.error){err(r.error=='wrong'?'awrong':r.error);return}$('po').value=$('p').value;$('p').value='';return run({action:'list'})})});
form('pf',function(){return api({action:'chpass',old:$('po').value,pass:$('pn').value}).then(function(r){if(r.error){err(r.error=='wrong'?'awrong':r.error);return}$('po').value=$('pn').value='';return run({action:'list'}).then(function(){say(t('passok'))})})});
form('cf',function(){return run({action:'create',name:$('n').value,limit:$('l').value,code:$('k').value}).then(function(r){if(r.created){$('n').value=$('k').value='';made(r.created)}})});
form('af',function(){return run({action:'addadmin',user:$('au').value.trim(),pass:$('ap').value,max:$('am').value}).then(function(r){if(!r.error)$('au').value=$('ap').value=''})});
$('q').oninput=draw;$('rf').onclick=boot;$('cp').onclick=function(){$('mustp').hidden=true;view('pass')};$('out').onclick=function(){api({action:'adminlogout'}).then(function(){st=null;$('made').hidden=true;view('login')})};
</script></body></html>
WG_EOF
cat > '/www-wifigate/cgi-bin/api' <<'WG_EOF'
#!/usr/bin/env ucode
import * as fs from 'fs';
import * as g from '/usr/share/wifigate/lib.uc';

const WEEK = 7 * g.DAY;
let setcookie = '';

function reply(o) {
	g.done();
	print('Status: 200 OK\r\nContent-Type: application/json\r\nCache-Control: no-store\r\n' +
		setcookie + '\r\n' + sprintf('%J', o));
	exit(0);
}
function fail(code) { reply({ error: code }); }

if (getenv('REQUEST_METHOD') != 'POST' || index(getenv('CONTENT_TYPE') || '', 'application/json') != 0) {
	print('Status: 400 Bad Request\r\nContent-Type: text/plain\r\n\r\nbad request');
	exit(0);
}
let len = int(getenv('CONTENT_LENGTH') || 0);
let q = null;
if (len > 0 && len <= 4096) try { q = json(fs.stdin.read(len)); } catch (e) {}

let db = g.init();
if (type(q) != 'object') fail('bad');
let mac = g.mac_of(getenv('REMOTE_ADDR'));
let now = time();

// ---------- limit wrong guesses ----------
function tries(key, max, secs) {
	let f = g.readjson(g.RUN + '/fails.json', {});
	for (let k, v in f) if (v.t < now - secs) delete f[k];
	return { blocked: (f[key]?.n || 0) >= max,
		bad: () => { f[key] = { n: (f[key]?.n || 0) + 1, t: now }; g.writejson(g.RUN + '/fails.json', f); },
		good: () => { delete f[key]; g.writejson(g.RUN + '/fails.json', f); } };
}
function str(s, max) { return type(s) == 'string' && length(s) <= max ? s : ''; }

// ---------- people asking for a code ----------
// kept in memory only: mac -> { name, t, seen, id (once approved), no (refused at) }
let reqs = g.readjson(g.RUN + '/requests.json', {});
for (let m, r in reqs)
	if (r.no ? r.no < now - 3600 : r.id ? !db.codes[r.id] || r.t < now - g.DAY : r.seen < now - 900) delete reqs[m];
function putreqs() { g.writejson(g.RUN + '/requests.json', reqs); }

// ---------- people ----------
function me() {
	if (!mac) return { state: 'unknown' };
	if (db.always[mac]) return { state: 'always' };
	let d = db.devices[mac], c = d ? db.codes[d.code] : null;
	if (!c) {
		let r = reqs[mac];
		if (r && !r.no && !r.id && r.seen < now - 20) { r.seen = now; putreqs(); }
		let o = { state: 'new', ask: !r || r.id ? null : r.no ? 'refused' : 'waiting' }, s = db.guestset, v = db.guests[mac];
		if (v && v.end > now) { o.state = 'guest'; o.left = v.end - now; }
		else if (s.on && o.ask != 'refused') {
			o.minutes = s.minutes;
			let again = v ? v.t + s.wait * 3600 - now : 0;
			o.guest = again > 0 ? 'used' : length(filter(values(db.guests), x => x.end > now)) >= s.max ? 'full' : 'yes';
			if (again > 0) o.again = again;
		}
		return o;
	}
	if (c.paused) return { state: 'paused', name: c.name };
	let ok = g.admit(mac);
	return { fresh: reqs[mac]?.id == d.code ? c.code : null, state: ok ? 'online' : 'full', name: c.name, limit: c.limit, devices: g.devlist(d.code, mac),
		tip: length(filter(c.joins || [], t => t > now - 30 * g.DAY)) > c.limit + 2 };
}

let a = str(q.action, 20);

if (a == 'me') reply(me());

if (a == 'login') {
	if (!mac) fail('unknown');
	let t = tries('c' + mac, 10, 600);
	if (t.blocked) fail('wait');
	let id = g.find_code(g.normcode(str(q.code, 100)));
	if (!id) { t.bad(); fail('wrong'); }
	t.good();
	if (db.codes[id].paused) fail('paused');
	g.bind(mac, id);
	g.save();
	reply(me());
}

if (a == 'ask') {
	let m = me();
	if (m.state != 'new' && m.state != 'guest') reply(m);
	if (m.ask) reply(m);
	if (length(reqs) >= 100) fail('wait');
	reqs[mac] = { name: g.clean(str(q.name, 200), 60), t: now, seen: now };
	putreqs();
	reply(me());
}
if (a == 'guest') {
	let m = me();
	if (m.state == 'new' && m.guest == 'yes') {
		if (!g.startguest(mac)) fail('bad');
		g.save();
		m = me();
	}
	reply(m);
}
if (a == 'saved') {
	if (mac && reqs[mac]?.id) { delete reqs[mac]; putreqs(); }
	reply(me());
}

if (a == 'signout' || a == 'rename' || a == 'changecode') {
	let id = mac ? db.devices[mac]?.code : null;
	if (!id || !db.codes[id]) fail('signin');
	if (db.codes[id].paused) fail('paused');
	if (a == 'changecode') {
		for (let m in g.bound(id)) if (m != mac) g.drop(m, 'newcode', db.devices[mac].name);
		db.codes[id].code = g.newcode();
		g.save();
		let r = me();
		r.newcode = db.codes[id].code;
		reply(r);
	}
	if (!g.ismac(q.mac) || db.devices[q.mac]?.code != id) fail('bad');
	if (a == 'signout') g.drop(q.mac, q.mac == mac ? 'self' : 'person', db.devices[mac].name);
	else db.devices[q.mac].name = g.clean(q.name, 40);
	g.save();
	reply(me());
}

// ---------- admins ----------
let sessions = g.readjson(g.RUN + '/sessions.json', {});
let token = match(getenv('HTTP_COOKIE') || '', /wgs=([0-9a-f]{64})/)?.[1];

function putsessions() { g.writejson(g.RUN + '/sessions.json', sessions); }
function endsessions(user, except) {
	for (let k, v in sessions) if (v.user == user && k != except) delete sessions[k];
	putsessions();
}

if (a == 'adminlogin') {
	let user = lc(str(q.user, 30));
	let t = tries('a' + user, 5, 900), t2 = tries('m' + mac, 15, 900);
	if (t.blocked || t2.blocked) fail('wait');
	if (!g.checkpw(user, str(q.pass, 100)) || db.admins[user].paused) {
		t.bad();
		tries('m' + mac, 15, 900).bad();
		fail('wrong');
	}
	t.good();
	for (let k, v in sessions) if (v.exp < now) delete sessions[k];
	token = g.hex(g.random_bytes(32));
	sessions[token] = { user: user, exp: now + WEEK };
	putsessions();
	setcookie = 'Set-Cookie: wgs=' + token + '; Path=/; Max-Age=' + WEEK + '; HttpOnly; SameSite=Strict\r\n';
	reply({ ok: true });
}

let s = token ? sessions[token] : null;
let user = s && s.exp > now ? s.user : null;
let adm = user ? db.admins[user] : null;
if (!adm || adm.paused) fail('signin');
let owner = adm.role == 'owner';

if (a == 'adminlogout') { delete sessions[token]; putsessions(); reply({ ok: true }); }
if (a == 'chpass') {
	let t = tries('a' + user, 5, 900);
	if (t.blocked) fail('wait');
	if (!g.checkpw(user, str(q.old, 100))) { t.bad(); fail('wrong'); }
	if (length(str(q.pass, 100)) < 8) fail('short');
	g.setpw(user, q.pass, false);
	g.save();
	endsessions(user, token);
	reply({ ok: true });
}
if (adm.must) fail('mustchange');

function asking() {
	let r = [], l = g.dhcp();
	for (let m, x in reqs)
		if (!x.id && !x.no && !db.devices[m] && !db.always[m])
			push(r, { mac: m, name: x.name, host: l[m]?.host || '', ip: l[m]?.ip, t: x.t });
	return sort(r, (a, b) => a.t - b.t);
}

function visitors() {
	let r = [], l = g.dhcp(), ips = g.addresses();
	for (let m, v in db.guests)
		if (v.end > now) push(r, { mac: m, ip: ips[m], host: l[m]?.host || '', name: reqs[m]?.name || l[m]?.host || '', left: v.end - now });
	return sort(r, (a, b) => a.left - b.left);
}

function overview() {
	let codes = [];
	for (let id, c in db.codes)   // sub-admins are not told the owner's login name
		push(codes, { id: id, name: c.name, code: c.code, limit: c.limit, paused: !!c.paused, mine: owner || c.by == user,
			by: owner || db.admins[c.by]?.role != 'owner' ? c.by : null, created: c.created, devices: g.devlist(id, null) });
	let r = { user: user, owner: owner, max: owner ? 50 : adm.max, codes: codes, now: now, requests: asking(), guests: visitors() };
	if (owner) {
		r.guestset = db.guestset;
		r.admins = [];
		for (let u, x in db.admins)
			if (x.role != 'owner') push(r.admins, { user: u, max: x.max, paused: !!x.paused });
		r.always = [];
		let ips = g.addresses();
		for (let m, n in db.always) push(r.always, { mac: m, ip: ips[m], name: n });
		r.hidden = length(db.hidden);
		r.lan = g.lan();
		r.reserved = [];
		let names = g.dhcp();
		for (let h in g.reserved()) {
			let m = filter(h.macs, x => ips[x])[0] || h.macs[0];
			push(r.reserved, { mac: h.macs[0], macs: h.macs, ip: h.ip, now: ips[m] || null,
				name: db.always[m] || db.devices[m]?.name || h.name || names[m]?.host || '', who: db.codes[db.devices[m]?.code]?.name });
		}
		r.waiting = [];
		let l = g.dhcp();
		for (let m, x in l)
			if (!db.always[m] && !db.devices[m] && !db.hidden[m] && !(db.guests[m]?.end > now)) {
				let v = db.lost[m], e = db.guests[m];
				if (e && !(v?.t >= e.end)) v = { why: 'guest', t: e.end };
				push(r.waiting, { mac: m, ip: x.ip, name: v?.name || x.host, lost: v ? { ...v, back: !!db.codes[v.id] } : null });
			}
	}
	return r;
}
function lim(v) {
	v = int(v);
	return v >= 1 && v <= (owner ? 50 : adm.max) ? v : null;
}
// every admin can change every person, but a sub-admin deletes only people they added
function person(id) { return type(id) == 'string' ? db.codes[id] : null; }
function finish(extra) { g.save(); let r = overview(); for (let k, v in extra || {}) r[k] = v; reply(r); }

switch (a) {
case 'list':
	reply(overview());
case 'usage': {
	let down = g.counted('down'), up = g.counted('up'), ips = g.addresses(), l = g.dhcp(), r = [], c = clock(true);
	for (let m, ip in ips) {
		let d = db.devices[m], code = d ? db.codes[d.code] : null;
		if (!owner && !code) continue;
		if (!down[ip] && !up[ip]) continue;
		push(r, { mac: m, ip: ip, name: db.always[m] || d?.name || l[m]?.host || '',
			who: code ? code.name : null, kind: code ? 'code' : db.always[m] ? 'always' : db.guests[m]?.end > now ? 'guest' : 'none',
			down: down[ip] || 0, up: up[ip] || 0 });
	}
	let held = [];   // devices that open far too many connections
	for (let m in g.members('heldback')) {
		let d = db.devices[m], code = d ? db.codes[d.code] : null;
		if (owner || code) push(held, { mac: m, ip: ips[m], who: code?.name, name: db.always[m] || d?.name || l[m]?.host || '' });
	}
	reply({ at: c[0] + c[1] / 1000000000.0, usage: r, held: held });
}
case 'board': {   // who used how much: days = 1, 7, 30, or 0 for everything
	let tz = q.tz;   // so that "today" starts at the owner's midnight, whatever the router's time zone
	if (owner && type(tz) == 'int' && tz >= -840 && tz <= 840 && tz != (db.tz || 0)) { db.tz = tz; g.save(); }
	let b = g.board(max(0, min(31, int(q.days) || 0))), r = [];
	for (let id, v in b.sum) {
		let c = db.codes[id], w = db.always[id];
		if (c || id == 'guests' || (w && owner))
			push(r, { id: id, name: c ? c.name : w || '', kind: c ? 'code' : w ? 'always' : 'guests', down: v[0], up: v[1] });
	}
	reply({ board: r, since: b.since });
}
case 'requests':
	reply({ requests: asking() });
case 'approve': {   // name a waiting person, or add the device to someone who has a code
	let r = g.ismac(q.mac) ? reqs[q.mac] : null;
	if (!r && g.ismac(q.mac) && db.guests[q.mac]?.end > now) r = reqs[q.mac] = { name: '', t: now, seen: now };
	if (!r || r.id || r.no || db.devices[q.mac]) fail('gone');
	let id = q.id, c = id ? person(id) : null;
	if (id && !c) fail('bad');
	if (c?.paused) fail('paused');
	if (!c) {
		let name = g.clean(q.name, 60), l = lim(q.limit);
		if (!name) fail('name');
		if (!l) fail('limit');
		if (length(db.codes) >= 500) fail('many');
		id = g.hex(g.random_bytes(6));
		db.codes[id] = { name: name, code: g.newcode(), limit: l, by: user, created: now };
	}
	delete db.hidden[q.mac];
	g.bind(q.mac, id);
	g.admit(q.mac);
	r.id = id;
	r.t = now;
	putreqs();
	finish();
}
case 'refuse':
	if (!g.ismac(q.mac) || !reqs[q.mac] || reqs[q.mac].id) fail('gone');
	reqs[q.mac].no = now;
	if (db.guests[q.mac]?.end > now) { g.endguest(q.mac); g.save(); }
	putreqs();
	reply(overview());
case 'endguest':
	if (!g.ismac(q.mac) || !db.guests[q.mac]) fail('gone');
	g.endguest(q.mac);
	finish();
case 'create': {
	let name = g.clean(q.name, 60), l = lim(q.limit), code = g.normcode(str(q.code, 100));
	if (!name) fail('name');
	if (!l) fail('limit');
	if (length(db.codes) >= 500) fail('many');
	if (code && (length(code) < 6 || length(code) > 32)) fail('codeshort');
	if (code && g.find_code(code)) fail('codeused');
	let id = g.hex(g.random_bytes(6));
	db.codes[id] = { name: name, code: code || g.newcode(), limit: l, by: user, created: now };
	finish({ created: { name: name, code: db.codes[id].code, limit: l } });
}
case 'update': {
	let c = person(q.id);
	if (!c) fail('bad');
	if (exists(q, 'limit')) { let l = lim(q.limit); if (!l) fail('limit'); c.limit = l; }
	if (exists(q, 'name')) { let n = g.clean(q.name, 60); if (!n) fail('name'); c.name = n; }
	if (exists(q, 'paused')) c.paused = !!q.paused;
	g.enforce(q.id);
	finish();
}
case 'newcode': {
	let c = person(q.id);
	if (!c) fail('bad');
	for (let m in g.bound(q.id)) g.drop(m, 'newcode', user);
	c.code = g.newcode();
	finish({ created: { name: c.name, code: c.code, limit: c.limit } });
}
case 'delete':
	if (!person(q.id)) fail('bad');
	if (!owner && db.codes[q.id].by != user) fail('notyours');
	for (let m in g.bound(q.id)) g.drop(m, 'deleted', user);
	delete db.codes[q.id];
	finish();
case 'kick':
	if (!g.ismac(q.mac) || !person(db.devices[q.mac]?.code)) fail('bad');
	g.drop(q.mac, 'admin', user);
	finish();
}

if (!owner) fail('denied');

switch (a) {
case 'guestset': {
	let m = int(q.minutes), w = int(q.wait), x = int(q.max);
	if (!(m >= 5 && m <= 1440 && w >= 0 && w <= 720 && x >= 1 && x <= 50)) fail('gnum');
	db.guestset = { on: !!q.on, minutes: m, wait: w, max: x };
	if (!q.on) for (let k, v in db.guests) if (v.end > now) g.endguest(k);
	finish();
}
case 'addadmin': {
	let u = lc(str(q.user, 30)), m = int(q.max);
	if (!match(u, /^[a-z0-9_.-]{3,30}$/)) fail('username');
	if (exists(db.admins, u)) fail('userused');
	if (length(str(q.pass, 100)) < 8) fail('short');
	if (!(m >= 1 && m <= 50)) fail('limit');
	db.admins[u] = { role: 'sub', max: m };
	g.setpw(u, q.pass, true);
	finish();
}
case 'setadmin': {
	let u = str(q.user, 30), x = db.admins[u];
	if (!x || x.role == 'owner') fail('bad');
	if (exists(q, 'pass')) {
		if (length(str(q.pass, 100)) < 8) fail('short');
		g.setpw(u, q.pass, true);
	}
	if (exists(q, 'max')) { let m = int(q.max); if (!(m >= 1 && m <= 50)) fail('limit'); x.max = m; }
	if (exists(q, 'paused')) x.paused = !!q.paused;
	if (exists(q, 'pass') || q.paused) endsessions(u);
	finish();
}
case 'deladmin': {
	let u = str(q.user, 30);
	if (!db.admins[u] || db.admins[u].role == 'owner') fail('bad');
	delete db.admins[u];
	endsessions(u);
	finish();
}
case 'addalways': {
	let m = lc(replace(str(q.mac, 30), /-/g, ':'));
	if (!g.ismac(m)) fail('mac');
	db.always[m] = g.clean(q.name, 40) || db.devices[m]?.name || g.clean(g.dhcp()[m]?.host, 40) || m;
	delete db.hidden[m];
	g.nftset('add', 'always', m);
	g.drop(m);
	delete db.lost[m];
	g.endguest(m);
	finish();
}
case 'assign': {   // give a device that cannot type a code to a person
	let c = person(q.id);
	if (!g.ismac(q.mac) || !c) fail('bad');
	if (c.paused) fail('paused');
	delete db.hidden[q.mac];
	let was = db.always[q.mac];   // moving it from the always allowed list keeps its name
	g.bind(q.mac, q.id);
	if (was) {
		delete db.always[q.mac];
		if (was != q.mac) db.devices[q.mac].name = was;
	}
	let ok = g.admit(q.mac);      // before closing the old way in, so a call or video is not cut
	if (was) g.nftset('delete', 'always', q.mac);
	finish({ moved: { who: c.name, limit: c.limit, online: !!ok } });
}
case 'reserve': {
	let e = g.reserve(lc(replace(str(q.mac, 30), /-/g, ':')), trim(str(q.ip, 20)), g.clean(q.name, 40));
	if (e) fail(e);
	reply(overview());
}
case 'unreserve': {
	let e = g.unreserve(str(q.mac, 30));
	if (e) fail(e == 'gone' ? 'bad' : e);
	reply(overview());
}
case 'hide':
	if (!g.ismac(q.mac)) fail('mac');
	if (length(db.hidden) < 500) db.hidden[q.mac] = now;
	finish();
case 'unhide':
	db.hidden = {};
	finish();
case 'delalways':
	if (!g.ismac(q.mac)) fail('mac');
	delete db.always[q.mac];
	g.nftset('delete', 'always', q.mac);
	finish();
}
fail('bad');
WG_EOF
cat > '/www-wifigate/cgi-bin/go' <<'WG_EOF'
#!/bin/sh
printf 'Status: 302 Found\r\nLocation: http://10.11.12.1/\r\nCache-Control: no-store\r\nContent-Type: text/html\r\n\r\n<a href="http://10.11.12.1/">Wi-Fi sign in</a>\n'
WG_EOF
chmod 755 /usr/sbin/wifigate /etc/init.d/wifigate /www-wifigate/cgi-bin/api /www-wifigate/cgi-bin/go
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

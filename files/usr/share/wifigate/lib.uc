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

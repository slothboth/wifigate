# WiFi Gate

Personal Wi-Fi codes for small OpenWrt routers. Each person gets one code that works on a set number of devices **at the same time**, so sharing the Wi-Fi password no longer shares the internet.

It is made for a home, a building or a small community. It has no dependencies beyond a standard OpenWrt install, and was written for a router with 64 MB of RAM.

## What it does

- **Codes with a device limit.** Any number of devices can use a code over time, but only the chosen number can be online together.
- **Sign-in page** that opens by itself on phones, in Arabic and English.
- **Ask for a code.** A new person writes their name, and an admin accepts them from a pop-up. Their phone then shows their code.
- **Guests** get internet for a limited time without a code.
- **A page for each person** at `http://my.wifi` to see, rename and sign out their own devices, or change their code.
- **Sub-admins** with their own logins and a maximum number of devices per code. They see and manage everyone, but delete only people they added.
- **Move a device** between a person and the always allowed list, keeping its name.
- **Fair use**: one device cannot fill the router with connections. It is slowed down, and the admin page names it.
- **Reserved addresses**: see, add, change and remove fixed IP addresses for devices (the router's own static leases).
- **Leaderboard**: how much each person downloaded and uploaded today, in 7 days, in 30 days and in total.
- **Live usage**: the speed and data of each device, busiest first. It shows amounts only, never websites.
- **Always allowed** devices, for TVs, printers and servers.

## Requirements

- OpenWrt 25.12 in router mode, with LuCI. Written for and used on a Netgear R6120. Other versions with `ucode`, `nftables` and `uhttpd` may work.
- Other routers can be used as wired **access points**. They must not be in router mode, or everyone behind them looks like one device.

## When a device leaves its person

A person's devices are remembered until someone removes them, the code is replaced, or the device is unused for 6 months. The admin page shows why a device lost its person, with a button to put it back. Phones that use a private Wi-Fi address can still look new after joining a network with another name, so give all access points the same name.

## Install

On the router, as `root` over SSH:

```sh
wget -O /tmp/i.sh https://raw.githubusercontent.com/slothboth/wifigate/main/install-wifigate.sh && sh /tmp/i.sh
```

Without internet on the router, copy the file from a computer instead with `scp -O install-wifigate.sh root@192.168.1.1:/tmp/i.sh`, using your router's own address.

You choose the admin username and password during the install. Then open:

| Page | Address |
|---|---|
| Admin | `http://10.11.12.1/admin/` |
| Users | `http://my.wifi` or `http://10.11.12.1` |

Run the same command again to update. Codes and settings are kept.

## Commands on the router

```sh
wifigate status                     # numbers at a glance
wifigate allow MAC "Name"           # always allow a device
wifigate owner NAME                 # set a new admin login (type the password, then Enter)
service wifigate stop               # open the internet to everyone until the next start
sh /tmp/i.sh remove                 # uninstall (download it again first if needed), codes are kept in /etc/wifigate
```

## Limits and security

- Devices are recognised by MAC address. Someone with the skill to copy an allowed device's MAC address can use its access. This keeps honest people honest; it is not strong security.
- A phone that changes its private address looks new and must enter its code again.
- Blocked devices have no internet, but they are still on the local network and can reach other devices there.
- The pages use `http`. Use a Wi-Fi password, and do not reuse an important password for the admin login.
- Admin passwords are stored salted and hashed. Personal codes are stored readable, because admins need to see them.
- Software flow offloading is turned off by the installer, since offloaded connections would skip the check.

## How it works

An `nftables` table holds the allowed devices and checks forwarded traffic by MAC address. Web requests from unknown devices go to a small `uhttpd` site whose API is one `ucode` script. A background service lets known devices back in when a place is free. Data is one JSON file in `/etc/wifigate`.

## Development

Edit the files under `files/`, then build the installer:

```sh
python3 build.py
```

`tests/run.sh` runs the real code on a simulated network with four devices. Run it as root on a throwaway Linux machine.

## License

MIT

# GL.iNet Bandwidth Script

Per-VLAN QoS for GL.iNet routers running OpenWrt: a WAN-rooted HTB tree with CAKE
leaves, and one class per bridge so LAN, IoT, guest and Tailscale traffic each get
their own share and priority.

Two scripts, no daemon, no dependencies beyond `tc`, `nft` and busybox `sh`.

```
glinet-vlan-qos.sh         the engine: start | stop | restart | status | detect | detect-vlans | uninstall
glinet-vlan-qos-setup.sh   the wizard: writes /etc/gl-qos-vlan.conf, optionally persists it
install.sh                 downloads both, verifies checksums, installs to /usr/local/sbin
```

## What it shapes, and what it does not

It shapes **egress only**. That is the two directions that matter on a router:

- **WAN upload** - HTB on the WAN device, one class per VLAN, CAKE leaf inside each
  class, classified by `fwmark` from an nftables table.
- **Bridge egress towards clients** - HTB plus CAKE on each `br-*` device, capped at
  that VLAN's configured ceiling.

It does **not** shape ingress (download). There is no IFB device and no ingress
qdisc, so a "download limit" would be a number nothing enforces. The wizard
therefore asks only for the upload ceiling, and the `*_BW_DOWN` keys found in
older config files are read and ignored.

## Class map

Classes and marks are derived from the bridge's position in a canonical order, so
they are identical on every boot and match this table:

| Bridge | Position | fwmark | HTB class | Default priority |
|--------|----------|--------|-----------|------------------|
| `br-lan` | 1 | `0x10` | `1:10` | 1 (highest) |
| `br-iot` | 2 | `0x20` | `1:20` | 2 |
| `br-guest` | 3 | `0x30` | `1:30` | 3 |
| `tailscale0` | 4 | `0x40` | `1:40` | 1 |
| any other `br-*` | 5+ | `0x50+` | `1:50+` | 3 |

`*-ifb` devices are skipped: they are egress shapers for mirroring, not client
networks, and counting them used to shift every mark.

## Requirements

| Requirement | Why | Install |
|-------------|-----|---------|
| OpenWrt 21.02+ or GL.iNet firmware 4.x | `tc`, `nft`, busybox `sh` | - |
| `tc-full` | `tc filter ... fw` and HTB classes | `opkg update && opkg install tc-full` |
| `kmod-sched-cake` | the CAKE leaf qdisc | `opkg install kmod-sched-cake` |
| `nftables` | fwmark classification | `opkg install nftables` |
| `sha256sum` | installer verifies every download | busybox provides it |
| `curl`, `wget` or `uclient-fetch` | the installer picks whichever exists | any of them |

The engine refuses to start without `tc` and says which package to install,
rather than failing one `tc` call at a time.

## Install

```sh
# master
wget -qO- https://raw.githubusercontent.com/wickedyoda/Glinet-Bandwidth-script/master/install.sh | sh

# a tagged release (recommended)
wget -qO- https://raw.githubusercontent.com/wickedyoda/Glinet-Bandwidth-script/v1.1.0/install.sh | sh -s -- --ref v1.1.0

# check first, install nothing
sh install.sh --ref v1.1.0 --dry-run
```

The installer resolves one ref, downloads `glinet-vlan-qos.sh`,
`glinet-vlan-qos-setup.sh` and `checksums.txt`, verifies the SHA-256 of each
script, and only then writes to `/usr/local/sbin`. A mismatch stops the install
with nothing changed. Installation is not "install and run": QoS starts when you
tell it to.

Manual equivalent:

```sh
cd /tmp
for f in glinet-vlan-qos.sh glinet-vlan-qos-setup.sh checksums.txt; do
  wget -q "https://raw.githubusercontent.com/wickedyoda/Glinet-Bandwidth-script/v1.1.0/$f"
done
sha256sum -c checksums.txt
install -m 0755 glinet-vlan-qos.sh glinet-vlan-qos-setup.sh /usr/local/sbin/
```

## Configure

```sh
glinet-vlan-qos-setup.sh              # interactive wizard
glinet-vlan-qos-setup.sh --dry-run -y # print the config it would write
```

The wizard asks for the mode (QoS or SQM), the model, whether to persist across
reboots and upgrades, a priority per bridge, and the WAN upload ceiling. Prompts
are printed with `printf` before reading: busybox `read -p` accepts the flag and
prints nothing, so the old wizard asked invisible questions.

Non-interactive values come from the environment:

```sh
QOS_MODE=qos QOS_MODEL=flint3 PERSISTENT=1 WAN_BW_UP=94000 \
  glinet-vlan-qos-setup.sh -y
```

`/etc/gl-qos-vlan.conf`:

```sh
QOS_MODE=qos            # qos = HTB per VLAN, sqm = CAKE diffserv on WAN only
QOS_MODEL=flint3        # flint2, flint3, flint3e, flint4, slate7, slate7pro, beryl7
PERSISTENT=1
WAN_BW_UP=94000         # 94 Mbps of a 100 Mbps line: leave headroom for overhead
QOS_LAN_BW_UP=200000    # per-bridge ceiling, in kbps
QOS_IOT_BW_UP=100000
QOS_GUEST_BW_UP=100000
QOS_TAILSCALE_BW_UP=200000
QOS_PRIO_LAN=1
QOS_PRIO_IOT=2
QOS_PRIO_GUEST=3
CAKE_ENABLE=1
```

A value that is not a whole number is reported and treated as zero instead of
aborting the run with `bad number`.

## Apply and verify

```sh
glinet-vlan-qos.sh start
glinet-vlan-qos.sh status
```

`status` prints the model, WAN device, and for every bridge its fwmark, class,
bandwidth and priority, then the qdiscs. To check by hand:

```sh
tc -s qdisc show dev eth0        # htb root, cake leaves
tc -s class show dev eth0        # 1:10 LAN, 1:20 IoT, ...
nft list table inet gl-qos       # the fwmark rules
```

## Stop and uninstall

```sh
glinet-vlan-qos.sh stop          # remove qdiscs, filters and the nft table
glinet-vlan-qos-setup.sh uninstall   # stop, then remove scripts and persistence hooks
```

`stop` is idempotent and leaves the router exactly as it was before `start`.
`uninstall` removes the `rc.local` stanza, the `gl-switch.d` hook and the
`sysupgrade.conf.d` entry as well as the scripts.

## Supported models

Detection reads `/etc/board.json`; set `QOS_MODEL` to override, or run
`glinet-vlan-qos.sh detect` to see what was found. An unknown model is reported
and shaping still runs - the model only names the hardware.

| Model | Hardware ID | Notes |
|-------|-------------|-------|
| Flint 2 | GL-MT6000 | tested |
| Flint 3 | GL-BE9300 | tested |
| Flint 3e | GL-BE6500 | same SoC family |
| Flint 4 | GL-BE14000 | board strings vary |
| Slate 7 | GL-BE3600 | tested |
| Slate 7 Pro | GL-BE10000 | tested |
| Beryl 7 | GL-MT3600BE | inspected |

## Tests

Everything that can be checked without a router:

```sh
sh tests/smoke.sh
```

24 checks: POSIX syntax, ShellCheck at warning level, checksum manifest, retired
keys, then the scripts themselves inside `openwrt/rootfs` - version, `--help`,
`status`, the wizard non-interactively, a fake bridge tree to prove the config
order and that IFB devices are skipped, model detection against fake
`board.json` files, and the installer against a local mirror including the
tampered-checksum path.

CI runs the same script on two busybox images (24.10 and 23.05) and makes
ShellCheck blocking. The previous workflows ran `sh -n` and a ShellCheck step
that ended in `exit 0`, so nothing could ever fail.

## Licence

GPL-3.0. Copyright (C) 2026 WickedYoda. See [LICENSE](LICENSE) and the current
[security review](SECURITY-REVIEW-2026-12-11.md).

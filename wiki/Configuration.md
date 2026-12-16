# Configuration

`/etc/gl-qos-vlan.conf`, written by the wizard or by hand.

## Main settings

```sh
QOS_MODE=qos          # qos = HTB per bridge, sqm = CAKE on WAN only
QOS_MODEL=flint3      # flint2, flint3, flint3e, flint4, slate7, slate7pro, beryl7
PERSISTENT=1          # 0 = no hooks, 1 = rc.local + gl-switch.d + sysupgrade
WAN_BW_UP=94000       # upload ceiling in kbps
CAKE_ENABLE=1
# QOS_OVERRIDE_VENDOR=1  # replace the vendor SQM/QoS qdiscs on 4.11 instead of refusing
```

`QOS_OVERRIDE_VENDOR=1` is the only way `start` will delete a root qdisc it did
not create. Without it, vendor SQM or QoS on firmware 4.11 makes `start` refuse
and exit non-zero.

## Per-bridge ceilings

```sh
QOS_LAN_BW_UP=200000
QOS_IOT_BW_UP=100000
QOS_GUEST_BW_UP=100000
QOS_TAILSCALE_BW_UP=200000
```

These cap each bridge's egress towards its clients. The matching `*_BW_DOWN` keys
are **not used**: ingress is not shaped, and a value there is read and ignored.

## Priorities

```sh
QOS_PRIO_LAN=1
QOS_PRIO_IOT=2
QOS_PRIO_GUEST=3
QOS_PRIO_TAILSCALE=1
```

1 is highest. A bridge with no priority setting falls back to the table in the
README (LAN and Tailscale 1, IoT 2, everything else 3).

## Classes and marks

| Bridge | fwmark | class |
|--------|--------|-------|
| `br-lan` | `0x10` | `1:10` |
| `br-iot` | `0x20` | `1:20` |
| `br-guest` | `0x30` | `1:30` |
| `tailscale0` | `0x40` | `1:40` |
| other `br-*` | `0x50+` | `1:50+` |

## Apply

```sh
/usr/local/sbin/glinet-vlan-qos.sh restart
/usr/local/sbin/glinet-vlan-qos.sh status
```

`source`-ing the config by hand does nothing to the running system; the engine
reloads it on `restart`.

## Commands

| Command | Effect |
|---------|--------|
| `glinet-vlan-qos.sh status` | model, WAN, per-bridge mark/class/priority, qdiscs |
| `glinet-vlan-qos.sh detect` | model plus the bridges that would be shaped |
| `glinet-vlan-qos.sh detect-vlans` | bridge list only |
| `glinet-vlan-qos.sh start` | apply |
| `glinet-vlan-qos.sh stop` | remove all runtime state |
| `glinet-vlan-qos.sh restart` | stop then apply |
| `glinet-vlan-qos.sh version` | version |
| `glinet-vlan-qos.sh uninstall` | stop and remove scripts and hooks |

# QoS vs SQM

## Choose QoS when

- You have several VLANs or SSIDs with different needs
- One segment should keep its share while another saturates the uplink
- You want hard ceilings per segment
- Tailscale traffic should outrank guest traffic

## Choose SQM when

- You have a single flat network with bufferbloat
- You do not care about per-segment priority
- You want one CAKE instance to handle fairness on its own

## Differences

| Feature | QoS mode | SQM mode |
|---------|----------|----------|
| Architecture | HTB root on WAN, one class per bridge, CAKE leaf per class | one CAKE `diffserv3` qdisc on WAN |
| Priority | class priority 1-3 per bridge | diffserv tin, no per-VLAN classes |
| Classification | nft fwmark to `tc filter fw` | none, CAKE sorts by DSCP/flow |
| Upload shaping | yes, `WAN_BW_UP` | yes, `WAN_BW_UP` |
| Ingress shaping | no | no |
| Client-facing shaping | HTB + CAKE on each bridge | no |
| Best for | multi-VLAN estate | single network, bufferbloat |

Both modes shape egress only.

## Layouts

```
QoS:  WAN (eth0) htb 1:
      |- 1:1  root class
      |- 1:10 LAN        prio 1  + htb/cake on br-lan
      |- 1:20 IoT        prio 2  + htb/cake on br-iot
      |- 1:30 Guest      prio 3  + htb/cake on br-guest
      |- 1:40 Tailscale  prio 1

SQM:  WAN (eth0) cake bandwidth <WAN_BW_UP> ethernet diffserv3
```

CAKE brings its own fairness (per-flow hashing with `triple-isolate`) and a
CoDel-derived AQM. It is not `fq_codel`, and there is no "connection-oriented
data" classifier - the earlier wiki claimed both.

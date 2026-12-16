# Setup Wizard

```sh
glinet-vlan-qos-setup.sh              # interactive
glinet-vlan-qos-setup.sh --dry-run -y # print the config, change nothing
glinet-vlan-qos-setup.sh uninstall    # stop shaping and remove everything
```

## Steps

### Step 0: Traffic shaping mode
- **QoS (default)** - WAN-rooted HTB with one class per bridge, CAKE leaf in each
- **SQM** - a single CAKE diffserv qdisc on WAN, no per-VLAN classes

### Step 1: Router model
Pick the model or let it read `/etc/board.json`. An unknown model is reported and
shaping still runs; the model only names the hardware.

### Step 2: Persistence
- Enable: `rc.local` stanza, `gl-switch.d` hook, `/lib/upgrade/keep.d/glinet-qos`
- Disable: apply manually with `glinet-vlan-qos.sh start`

### Step 3: Bridge priority
1 (highest) to 3 (lowest) per bridge. Defaults: LAN and Tailscale 1, IoT 2,
guest and anything else 3.

### Step 4: WAN upload ceiling
One number, in kbps. Leave headroom: 94000 for a 100 Mbps line. There is no
download prompt because ingress is not shaped.

### Step 5: Write and apply
The wizard writes `/etc/gl-qos-vlan.conf` and, if enabled, the persistence hooks.
It does not apply the rules; run `glinet-vlan-qos.sh start` (the wizard prints the
command).

## Non-interactive

```sh
QOS_MODE=qos QOS_MODEL=flint3 PERSISTENT=1 WAN_BW_UP=94000 \
  glinet-vlan-qos-setup.sh -y
```

## Skipping the wizard

```sh
cat > /etc/gl-qos-vlan.conf <<'EOF'
QOS_MODE=qos
QOS_MODEL=flint3
WAN_BW_UP=94000
QOS_LAN_BW_UP=200000
QOS_PRIO_LAN=1
CAKE_ENABLE=1
EOF
/usr/local/sbin/glinet-vlan-qos.sh start
```

## Uninstall removes

- HTB qdiscs and CAKE leaves on WAN and every bridge
- fw filters and the `inet gl-qos` nft table
- `/etc/gl-switch.d/vlan-qos.sh`
- the `rc.local` stanza, matched from its marker to the closing `fi`
- `/lib/upgrade/keep.d/glinet-qos` (and the old `/etc/sysupgrade.conf.d/glinet-qos.conf` if present)
- both scripts in `/usr/local/sbin`

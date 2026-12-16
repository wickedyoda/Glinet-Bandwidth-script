# Troubleshooting

## Common Issues

### `start` refuses on firmware 4.11: "another shaper already owns the root qdiscs"

GL.iNet 4.11 (OpenWrt 25.12) ships SQM (enabled by default on Flint 4) and
QoS/DIP-QoS, and they own the same root qdiscs this script needs (`1: htb` on
the WAN and bridges, `cake` with a kernel-assigned handle on the WAN).

**Check**:
```sh
uci -q get sqm.@service[0].enabled; uci -q get qos.general.enable
tc qdisc show dev "$(ip -4 route show default | awk '{print $5; exit}')" | head -2
```

**Fix**: Disable SQM and QoS in the GL.iNet UI, then `glinet-vlan-qos.sh start`.
To replace them deliberately, add `QOS_OVERRIDE_VENDOR=1` to
`/etc/gl-qos-vlan.conf`. 1.1.0 did not refuse: it deleted the vendor qdiscs.

---

### Model Detection Fails

**Symptom**: "Unknown model" or warning message

**Check**:
```sh
cat /etc/board.json | grep -E '"model"|"name"'
```

**Fix**: Select your model manually in the wizard (Step 1-7) or set:
```sh
export QOS_MODEL=flint3
```

---

### WAN Egress Not Shaped

**Symptom**: Upload bandwidth not limited

**Check**:
```sh
tc qdisc show dev eth0
tc class show dev eth0
nft list table inet gl-qos
```

**Fix**:
```sh
# Verify WAN interface detected
ip addr show | grep UP
grep WAN_IF /etc/gl-qos-vlan.conf

# Restart QoS
/usr/local/sbin/glinet-vlan-qos.sh restart
```

---

### CAKE Not Attaching

**Symptom**: `tc qdisc show` shows no CAKE leafs

**Check**:
```sh
dmesg | grep -i cake
tc qdisc show dev eth0
```

**Fix**: The script now uses valid `cake ethernet` keyword. If issues persist:
```sh
# Manual CAKE attachment
tc qdisc add dev eth0 parent 1:10 handle 10: cake ethernet besteffort
```

---

### Persistence Not Working

**Symptom**: QoS stops after reboot or upgrade

**Check**:
```sh
# Boot hook
ls -la /etc/rc.local | grep qos

# Network hook
ls -la /etc/gl-switch.d/vlan-qos.sh

# Upgrade protection
cat /lib/upgrade/keep.d/glinet-qos
```

**Fix**: Run setup wizard with persistence enabled or manually:
```sh
echo '# VLAN QoS' >> /etc/rc.local
echo 'if [ -x /usr/local/sbin/glinet-vlan-qos.sh ]; then' >> /etc/rc.local
echo '  /usr/local/sbin/glinet-vlan-qos.sh start' >> /etc/rc.local
echo 'fi' >> /etc/rc.local
```

---

### fwmark/Traffic Classification Not Working

**Symptom**: Wrong traffic gets wrong priority

**Check**:
```sh
nft list table inet gl-qos
tc filter show dev eth0 | grep -E "handle|fwmark"
```

**Fix**: 
```sh
# Flush and restart
nft delete table inet gl-qos 2>/dev/null || true
/usr/local/sbin/glinet-vlan-qos.sh restart

# Verify marks
nft list table inet gl-qos
```

---

## Debugging Commands

```sh
# Full status
/usr/local/sbin/glinet-vlan-qos.sh status

# Model detection
/usr/local/sbin/glinet-vlan-qos.sh detect

# Show all qdiscs
tc qdisc show

# Show all classes
tc class show

# Show nft table
nft list table inet gl-qos

# Router logs
logread | grep gl-qos
```

---

### The wizard asks blank questions

Fixed in 1.1.0. busybox `read -p` accepts the flag and prints nothing, so an
older copy asks invisible questions and looks hung. Update the scripts:

```sh
sh install.sh --ref v1.2.0
```

---

### `tc: not found` / nothing is shaped

```sh
opkg update && opkg install tc-full kmod-sched-cake nftables   # 23.05 / 4.9.x
apk add tc-full kmod-sched-cake nftables                       # 25.12 / 4.11
```

`tc-tiny` has no `fw` filter, so fwmark classification needs `tc-full`. The engine
now checks for `tc` before applying and names the package instead of failing one
command at a time.

---

### `install.sh` says "no downloader available"

Stock OpenWrt has no curl. Install one:

```sh
opkg install uclient-fetch     # or: opkg install wget-ssl / curl
```

The installer tries `curl`, then `wget`, then `uclient-fetch`.

---

### Checksum verification failed

The downloaded file does not match `checksums.txt` at that ref. Nothing was
installed. Check the ref exists and that you are not behind a proxy that rewrites
content:

```sh
sh install.sh --ref v1.2.0 --dry-run
```

---

### Bandwidth looks 1000x too large

Fixed in 1.1.0: the wizard wrote `kbps * 1000`. Check what is on disk:

```sh
grep BW_UP /etc/gl-qos-vlan.conf
```

Values are kbps. `200000` is 200 Mbps; `200000000` is the old bug.

---

### A `*_BW_DOWN` value has no effect

Correct: ingress is not shaped. Those keys are read and ignored. Set the upload
ceiling (`WAN_BW_UP`) and the per-bridge ceilings (`QOS_*_BW_UP`).

---

### Every VLAN gets the wrong priority after adding a bridge

Fixed in 1.1.0: marks followed the glob order and counted IFB devices, so adding
`br-lan-ifb` shifted everything. The order is now canonical and IFB is skipped.
Verify with:

```sh
glinet-vlan-qos.sh status
```

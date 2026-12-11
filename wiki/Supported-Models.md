# Supported Models

Detection reads `/etc/board.json`; `QOS_MODEL` overrides it and
`glinet-vlan-qos.sh detect` prints what was found.

| Model | Hardware ID | Detection string | Status |
|-------|-------------|------------------|--------|
| Flint 2 | GL-MT6000 | `glinet,gl-mt6000` | tested |
| Flint 3 | GL-BE9300 | `glinet,gl-be9300`, or `qcom,ipq5332-ap-mi01.6` / `-mi04.1-v1` | tested |
| Flint 3e | GL-BE6500 | `glinet,gl-be6500` | same SoC family, not applied |
| Flint 4 | GL-BE14000 | `glinet,gl-be14000` | inspected read-only |
| Slate 7 | GL-BE3600 | `glinet,gl-be3600` | tested |
| Slate 7 Pro | GL-BE10000 | `glinet,gl-be10000` | tested |
| Beryl 7 | GL-MT3600BE | `glinet,gl-mt3600be` | inspected read-only |

Two mappings were wrong before 1.1.0: `gl-be3600` (Slate 7) was reported as a
Flint 3 and `gl-be14000` (Flint 4) as a Flint 2. The table above matches the code
and is covered by `tests/smoke.sh`, which feeds fake `board.json` files through
`BOARD_FILE`.

## Unknown models

An unrecognised board prints `Detected model: unknown` and shaping continues. The
model string names the hardware; it does not select a code path.

## Requirements per model

The class map is identical on every model. What varies is which packages the
firmware ships:

```sh
opkg update
opkg install tc-full kmod-sched-cake nftables
```

`tc-tiny` lacks the `fw` filter, so the fwmark classification needs `tc-full`.
The engine checks for `tc` before applying anything and names the package.

## Notes

- WAN device comes from the first IPv4 default route, falling back to `eth0`
- Bridges are read from `/sys/class/net` (`NET_DIR` overrides it for tests)
- `*-ifb` devices are skipped

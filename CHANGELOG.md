# Changelog

## 1.2.0 - 2026-12-16

Flint 4 on firmware 4.11.0 (OpenWrt 25.12) fixes, verified against the router
read-only and against the 4.11.0 firmware image in a network namespace.

### Fixed

- **`tr` has no character classes on 4.11.** Its busybox maps `[:lower:]` and
  `[:upper:]` as literal character sets (`l`->`u`, `o`->`p`), so `br-lan` became
  config key `QOS_uan_BW_UP` and `br-vlan40` became `QOS_vuan40_BW_UP`; every
  priority fell back to 3 because `LAN`/`IOT`/`GUEST` never matched. Case
  conversion now goes through `awk toupper`, which is correct on that busybox.
- **nft marks disagreed with HTB classes.** `setup_nft` walked the raw
  `/sys/class/net/br-*` glob (alphabetical) while the classes used the canonical
  order, so on any router with three or more bridges `br-guest` traffic was
  marked `0x10` and landed in the LAN class. Both now use `list_bridges()`:
  `br-lan` 0x10, `br-iot` 0x20, `br-guest` 0x30, `tailscale0` 0x40, then the
  rest.
- **The script silently destroyed the vendor shaper.** 4.11 ships SQM
  (`cake` on the WAN) and `gl_eqos`/`gl_dpi_qos` (`htb 1:` on the WAN and every
  bridge). `start` deleted those root qdiscs and built its own; `stop` deleted
  any root qdisc it found, vendor included. `start` now refuses, with the
  device and handle named, when vendor SQM/QoS is enabled or a root qdisc it
  did not create is present, and exits non-zero. `QOS_OVERRIDE_VENDOR=1`
  replaces them deliberately. `stop`/`uninstall` only remove this script's own
  handles.
- **A refused start exited 0.** `apply_qos start` was not checked, so cron and
  the rc.local hook recorded success on a no-op. It now exits non-zero.
- **Persistence file was written where sysupgrade does not look.** OpenWrt's
  sysupgrade reads `/etc/sysupgrade.conf` and `/lib/upgrade/keep.d/*`;
  `/etc/sysupgrade.conf.d/` is not read on 4.11, so `/etc/gl-qos-vlan.conf` was
  lost on the next firmware upgrade. The keep file is now
  `/lib/upgrade/keep.d/glinet-qos`.
- **`status` always reported `eth0` as the WAN.** It never called `detect_wan`;
  Flint 4 uploads on `eth2`. `status` now resolves the default route and also
  prints what existing shaping it found.
- **IPv6 was never classified.** The fw filter was `protocol ip` only, so all
  IPv6 fell to the default class. An `ipv6` filter with the same handle is now
  added beside the IPv4 one.
- **Wizard auto-detect wrote the wrong model on a Flint 4.** Its private table
  folded Flint 4, Slate 7 Pro and Beryl 7 into `flint2` and Slate 7 into
  `flint3`; it now matches the engine table and the real 4.11 `board.json`.
- **`-y` with no `WAN_BW_UP` wrote 0**, which `start` then rejected. It defaults
  to 100000 kbps, the same as the interactive wizard.
- **Class rate could exceed its parent ceiling** (default LAN 200000 against a
  100000 WAN); rates are clamped to `WAN_BW_UP`.
- **Missing-`tc` hint named `opkg`** on 25.12, where the package manager is
  `apk`; it now detects which one exists.

### Added

- `QOS_OVERRIDE_VENDOR=1` config key.
- `CONF_FILE` override for testing.
- 7 new smoke checks (31 total): the real 4.11 `board.json`, a `tr` shim that
  reproduces the class bug, a vendor-SQM fixture proving refusal and non-zero
  exit, `status` WAN detection, and the keep file path.

## 1.1.0 - 2026-12-11

Correctness pass over both scripts, and a test suite that can actually fail.

### Fixed

- **The setup wizard died on every bridge.** `get_config_value` returned the status
  of `[ -n ]`, so `x=$(get_config_value ...)` aborted the wizard under `set -e` the
  moment a bridge had no stored value - which is every first run with `br-*`
  devices present.
- **Invisible prompts.** busybox `read -p` accepts the flag and prints nothing, so
  every question in the wizard was blank on the router. Prompts are now printed
  with `printf` before the read.
- **Bandwidth multiplied by 1000.** The wizard wrote `QOS_*_BW_UP=${up_bw}000`,
  turning a 200 Mbps default into 200,000,000 kbps. Values are stored in kbps and
  written as kbps.
- **Unclassified traffic pointed at a class that did not exist.** The HTB default
  was `1:a` while no such class was created; it now points at the root class `1:1`.
- **HTB marks shifted by IFB devices.** `br-lan-ifb` was counted in the loops, so
  every fwmark and class id depended on how many IFB devices existed. IFB is now
  skipped and the ordering is canonical: `br-lan` 0x10 / `1:10`, `br-iot` 0x20,
  `br-guest` 0x30, `tailscale0` 0x40.
- **Two models reported under the wrong name.** `gl-be3600` is a Slate 7, not a
  Flint 3; `gl-be14000` is a Flint 4, not a Flint 2. The table now matches
  `wiki/Supported-Models.md`, and `BOARD_FILE` makes it testable off-device.
- **`install` subcommand copied the installed file onto itself**, so `glinet-vlan-qos.sh
  install` was a no-op with a success message.
- **`uninstall` removed four lines by counting them.** The `rc.local` stanza is now
  removed by matching its marker through the closing `fi`.
- **A `tc`-less router failed one command at a time.** The engine now checks for
  `tc` up front and names the packages to install.
- **A config typo aborted the run** with `bad number`; non-numeric values are
  reported and treated as zero.

### Changed

- **`install.sh` works without curl.** It uses whichever of `curl`, `wget` or
  `uclient-fetch` exists (stock OpenWrt has no curl), verifies `sha256sum -c`
  before touching `/usr/local/sbin`, requires root, cleans up its temp directory,
  and supports `--ref <tag>` and `--dry-run`.
- **Download limits retired.** Nothing ever enforced `*_BW_DOWN`: shaping is
  egress-only. The wizard no longer asks for a download ceiling, the config no
  longer advertises one, and a `*_BW_DOWN` key in an old config is read and
  ignored rather than implied to work.
- **`set -euo pipefail` reduced to `set -eu`.** `pipefail` turned a short reader
  (`ip ... | head -n1`) into a fatal SIGPIPE; the pipeline that needed it now uses
  a single `awk`.
- **Unknown model no longer blocks `start`.** The model only names the hardware.
- Dead code removed: `USE_U32_FILTERS`, `discover_bridges`, duplicate tailscale
  class block, four duplicated bridge loops replaced by `list_bridges`.
- `--help`, `version`, and `--dry-run`/`-y` on both scripts.

### Testing and CI

- `tests/smoke.sh`: 24 checks, including the scripts running inside
  `openwrt/rootfs` with a fake bridge tree and fake `board.json` files, and the
  installer against a local mirror including the tampered-checksum path.
- CI runs the suite on busybox 24.10 and 23.05, and ShellCheck is blocking at
  warning level. The old ShellCheck step always ended in `exit 0`, and `test.yml`
  only listed files.
- `.shellcheckrc` disables SC3043 only, because busybox ash supports `local`.
- Dependabot watches the workflow actions.

### Packaging

- `LICENSE` is now the full GPL-3.0 text, so the repository is detected as
  GPL-3.0 instead of `NOASSERTION`. The scripts already claimed GPLv3.
- `checksums.txt` regenerated; `install.sh` remains outside it by design.

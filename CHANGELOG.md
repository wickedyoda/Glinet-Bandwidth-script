# Changelog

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

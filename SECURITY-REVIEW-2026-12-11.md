# Security review - 2026-12-11

Supersedes `security-report-2026-09-04.md`. Scope: `install.sh`,
`glinet-vlan-qos.sh`, `glinet-vlan-qos-setup.sh`, the two GitHub workflows.

## Findings and status

| # | Finding | Severity | Status |
|---|---------|----------|--------|
| 1 | `install.sh` used `curl` only; on a router without it the install died mid-way with `curl: not found` | Medium (availability) | Fixed: curl/wget/uclient-fetch detection, `set -eu`, temp dir cleanup |
| 2 | Installer downloaded to fixed `/tmp` paths and did not require root before writing | Low | Fixed: `mktemp -d`, root check, `trap` cleanup |
| 3 | Checksum verification existed but the workflow never exercised the failure path | Low | Fixed: smoke test runs a tampered mirror, install aborts with nothing written |
| 4 | `eval` interpolated an interface-derived name into a variable lookup | Low (local attacker with an unusual interface name) | Fixed: name sanitised to `[A-Z0-9_]`, otherwise `CUSTOM` |
| 5 | ShellCheck step ended in `exit 0`, so lint findings could never fail a build | Medium (process) | Fixed: blocking at warning severity, `.shellcheckrc` documents the one exception |
| 6 | `test.yml` ran `ls`, `head` and `cat` only, described as tests | Medium (process) | Fixed: real suite in busybox, matrix on two OpenWrt releases |
| 7 | `uninstall` deleted a fixed number of lines from `/etc/rc.local`; a changed block would corrupt the file | Low | Fixed: marker-to-`fi` filter |
| 8 | Config values reached `[ -gt ]` unchecked; a typo aborted the run | Low | Fixed: validated, reported, treated as zero |
| 9 | Repository licence file was a short notice, reported as `NOASSERTION` | Low (compliance) | Fixed: full GPL-3.0 text |
| 10 | No dependency update automation for workflow actions | Low | Fixed: Dependabot, weekly |

## Verified properties

- The installer verifies SHA-256 for both scripts before writing to
  `/usr/local/sbin`; `install.sh` itself is not in the manifest by design (it is
  the thing doing the verifying) and is fetched over TLS from a pinned ref.
- Downloads are restricted to `raw.githubusercontent.com/wickedyoda/Glinet-Bandwidth-script`;
  the workflow now fails on any other URL in the scripts.
- No credentials, tokens or keys are read, written or logged by either script.
- The scripts run as root on the router (required for `tc`/`nft`) and change only:
  `/usr/local/sbin/glinet-vlan-qos*.sh`, `/etc/gl-qos-vlan.conf`,
  `/etc/rc.local` (only when persistence is enabled), `/etc/gl-switch.d/vlan-qos.sh`,
  `/etc/sysupgrade.conf.d/glinet-qos.conf`, and the runtime qdisc/nft state.
- `stop` and `uninstall` are the reverse of `start` and `install`; both are
  idempotent.

## Not addressed

- No on-device integration test: the suite runs busybox in a container with a fake
  interface tree. Applying qdiscs to a live router is still a manual step.
- Ingress shaping is not implemented, and no download limit is claimed.
- CodeQL does not analyse shell; ShellCheck plus the busybox run are the static and
  dynamic gates.

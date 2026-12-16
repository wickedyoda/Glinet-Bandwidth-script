#!/bin/sh
# tests/smoke.sh - everything that can be checked without a router.
#
# Run it from anywhere: sh tests/smoke.sh
# It uses bash/dash for syntax and, when docker is available, runs the scripts
# inside openwrt/rootfs so busybox ash - the shell that actually runs them - is
# the one under test.

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
IMAGE=${IMAGE:-openwrt/rootfs:x86-64}
FAILED=0
PORT=${PORT:-8971}
MIRROR_PID=""

ok() { printf 'ok   %s\n' "$*"; }
fail() { printf 'FAIL %s\n' "$*"; FAILED=1; }
note() { printf 'note %s\n' "$*"; }

cleanup() {
  [ -n "$MIRROR_PID" ] && kill "$MIRROR_PID" 2>/dev/null && wait "$MIRROR_PID" 2>/dev/null
  return 0
}
trap cleanup EXIT INT TERM

printf 'repo: %s\n\n' "$ROOT"

# --- 1. syntax ------------------------------------------------------------
for f in "$ROOT"/*.sh "$ROOT"/tests/*.sh; do
  [ -f "$f" ] || continue
  if sh -n "$f" 2>/dev/null; then ok "syntax $(basename "$f")"; else fail "syntax $(basename "$f")"; fi
done

# --- 2. shellcheck --------------------------------------------------------
if command -v shellcheck >/dev/null 2>&1; then
  if ( cd "$ROOT" && shellcheck -s sh --severity=warning ./*.sh ./tests/smoke.sh ); then
    ok "shellcheck (warning and above)"
  else
    fail "shellcheck (warning and above)"
  fi
else
  note "shellcheck not installed - skipped"
fi

# --- 3. checksum manifest -------------------------------------------------
if ( cd "$ROOT" && sha256sum -c checksums.txt >/dev/null 2>&1 ); then
  ok "checksums.txt matches the scripts"
else
  fail "checksums.txt does not match the scripts (regenerate it)"
fi

listed=$(awk '{print $2}' "$ROOT/checksums.txt" | sort | tr '\n' ' ')
expected="glinet-vlan-qos-setup.sh glinet-vlan-qos.sh "
if [ "$listed" = "$expected" ]; then
  ok "checksums.txt lists exactly the two installable scripts"
else
  fail "checksums.txt lists [$listed], expected [$expected]"
fi

# --- 4. install-costly mistakes ------------------------------------------
if grep -q 'read -p ' "$ROOT"/*.sh 2>/dev/null; then
  fail "a script still uses 'read -p' (busybox accepts the flag and prints nothing)"
else
  ok "no 'read -p' prompts"
fi

if grep -q '_BW_DOWN=' "$ROOT"/*.sh 2>/dev/null; then
  fail "a script still references the retired *_BW_DOWN keys"
else
  ok "no script references *_BW_DOWN"
fi

if grep -q 'USE_U32_FILTERS' "$ROOT"/*.sh 2>/dev/null; then
  fail "dead USE_U32_FILTERS variable is back"
else
  ok "no dead USE_U32_FILTERS variable"
fi

# every script should agree on the version it claims
for f in "$ROOT"/glinet-vlan-qos.sh "$ROOT"/glinet-vlan-qos-setup.sh "$ROOT"/install.sh; do
  grep -q '^VERSION="' "$f" || fail "$(basename "$f") has no VERSION"
done
versions=$(grep -h '^VERSION="' "$ROOT"/*.sh | sort -u | tr -d '" ' | tr '\n' ' ')
[ "$(printf '%s' "$versions" | wc -w)" -eq 1 ] && ok "one version across scripts: $versions" \
  || fail "scripts disagree on the version: $versions"

# --- 5. run it in busybox ash --------------------------------------------
if ! command -v docker >/dev/null 2>&1; then
  note "docker not available - skipped the openwrt/rootfs runs"
else
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    for attempt in 1 2 3; do
      docker pull -q "$IMAGE" >/dev/null 2>&1 && break
      note "pull attempt $attempt for $IMAGE failed; retrying"
      sleep 10
    done
  fi

  if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
    note "could not obtain $IMAGE - skipped the openwrt/rootfs runs"
  else
    out=$(docker run --rm -v "$ROOT":/s:ro "$IMAGE" sh -c 'sh /s/glinet-vlan-qos.sh version' 2>&1)
    case "$out" in
      "glinet-vlan-qos "* ) ok "engine reports a version in ash ($out)" ;;
      *) fail "engine version in ash: $out" ;;
    esac

    if docker run --rm -v "$ROOT":/s:ro "$IMAGE" sh -c 'sh /s/glinet-vlan-qos.sh --help' >/dev/null 2>&1; then
      ok "--help exits 0"
    else
      fail "--help exits non-zero"
    fi

    if docker run --rm -v "$ROOT":/s:ro "$IMAGE" sh -c 'sh /s/glinet-vlan-qos.sh status' >/dev/null 2>&1; then
      ok "status runs without a router"
    else
      fail "status failed in ash"
    fi

    # the wizard must be usable non-interactively, and must not scale bandwidth by 1000
    conf=$(docker run --rm -e QOS_MODEL=flint3 -e WAN_BW_UP=94000 -e WAN_BW_DOWN=940000 \
      -v "$ROOT":/s:ro "$IMAGE" sh /s/glinet-vlan-qos-setup.sh --dry-run -y 2>&1)
    case "$conf" in
      *_BW_DOWN*) fail "the config still advertises download limits nothing enforces" ;;
      *) ok "no *_BW_DOWN keys are emitted" ;;
    esac
    wrong=""
    for want in "QOS_MODEL=flint3" "WAN_BW_UP=94000"; do
      case "$conf" in *"$want"*) ;; *) wrong="$wrong $want" ;; esac
    done
    if [ -z "$wrong" ]; then ok "--dry-run -y emits the env values unscaled"; else
      fail "--dry-run -y missing:$wrong"
    fi

    # --- fake bridge tree: per-bridge config without a router ------------
    FAKE=$(mktemp -d)
    for br in br-lan br-iot br-guest br-lan-ifb tailscale0; do mkdir -p "$FAKE/$br"; done
    fake=$(docker run --rm -e NET_DIR=/net -e WAN_BW_UP=94000 -e WAN_BW_DOWN=940000 \
      -v "$ROOT":/s:ro -v "$FAKE":/net:ro "$IMAGE" sh /s/glinet-vlan-qos-setup.sh --dry-run -y 2>&1)
    for want in "QOS_LAN_BW_UP=200000" "QOS_IOT_BW_UP=100000" \
                "QOS_GUEST_BW_UP=100000" "QOS_PRIO_LAN=1" "QOS_PRIO_IOT=2" \
                "QOS_PRIO_GUEST=3" "QOS_TAILSCALE_BW_UP=200000"; do
      case "$fake" in *"$want"*) ;; *) fail "fake-net config missing $want" ;; esac
    done
    ok "fake-net config generated for three bridges and tailscale"
    case "$fake" in
      *"IFB"*) fail "the -ifb bridge leaked into the config" ;;
      *"000000"* ) fail "per-bridge bandwidth was multiplied by 1000" ;;
      *) ok "IFB bridge skipped, bandwidth not multiplied" ;;
    esac

    vlans=$(docker run --rm -e NET_DIR=/net -v "$FAKE":/net:ro -v "$ROOT":/s:ro \
      "$IMAGE" sh /s/glinet-vlan-qos.sh detect-vlans 2>&1)
    case "$vlans" in
      *"br-lan (fwmark: 0x10)"*"br-iot (fwmark: 0x20)"*"br-guest (fwmark: 0x30)"*"tailscale0 (fwmark: 0x40)"* )
        ok "detect-vlans lists bridges in the documented order" ;;
      *) fail "detect-vlans output: $(printf '%s' "$vlans" | tr '\n' '|')" ;;
    esac
    case "$vlans" in
      *"ifb"*) fail "detect-vlans shows an IFB device" ;;
      *) ok "detect-vlans hides IFB devices" ;;
    esac
    rm -rf "$FAKE"

    # --- 4.11 regressions -------------------------------------------------
    # GL.iNet 4.11's busybox tr has no [:lower:]/[:upper:] classes: "lan" comes
    # out as "uan". A shim reproduces that so the suite fails if the scripts
    # ever go back to tr for case conversion.
    SHIM=$(mktemp -d)
    cat > "$SHIM/tr" <<'SHIM_EOF'
#!/bin/sh
if [ "$1" = "[:lower:]" ] && [ "$2" = "[:upper:]" ]; then
  sed 's/l/u/g; s/o/p/g; s/w/e/g; s/e/r/g; s/r/:/g'
  exit 0
fi
exec /usr/bin/tr "$@"
SHIM_EOF
    chmod +x "$SHIM/tr"
    FAKE4=$(mktemp -d)
    for br in br-lan br-iot br-guest br-vlan40 br-vlan50 br-lan-ifb tailscale0 eth2; do mkdir -p "$FAKE4/$br"; done
    broken=$(docker run --rm -e NET_DIR=/net -e BOARD_FILE=/b/board.json \
      -e PATH=/shim:/usr/sbin:/usr/bin:/sbin:/bin \
      -v "$ROOT":/s:ro -v "$FAKE4":/net:ro -v "$SHIM":/shim:ro \
      -v "$ROOT/tests/fixtures/board-flint4-4.11.json":/b/board.json:ro \
      "$IMAGE" sh /s/glinet-vlan-qos-setup.sh --dry-run -y 2>&1)
    wrong=""
    for want in "QOS_MODEL=flint4" "QOS_VLAN40_BW_UP=200000" "QOS_PRIO_VLAN50=3" "WAN_BW_UP=100000"; do
      case "$broken" in *"$want"*) ;; *) wrong="$wrong $want" ;; esac
    done
    if [ -z "$wrong" ]; then ok "wizard survives a tr without character classes, on a real 4.11 board"; else
      fail "4.11 broken-tr config missing:$wrong"
    fi
    case "$broken" in
      *vuan*|*QOS_uan*) fail "the tr class bug leaked into the config" ;;
    esac
    grep -q "tr '\[:lower:\]'" "$ROOT"/*.sh 2>/dev/null && fail "a script still calls tr [[:lower:]]" \
      || ok "no script depends on tr character classes"

    m411=$(docker run --rm -e NET_DIR=/net -e BOARD_FILE=/b/board.json \
      -v "$FAKE4":/net:ro -v "$ROOT":/s:ro \
      -v "$ROOT/tests/fixtures/board-flint4-4.11.json":/b/board.json:ro \
      "$IMAGE" sh -c 'sh /s/glinet-vlan-qos.sh detect' 2>&1 | sed -n 's/^Detected model: //p')
    [ "$m411" = "flint4" ] && ok "engine detects flint4 from the real 4.11 board.json" \
      || fail "engine model on 4.11 board.json: ${m411:-none}"

    # status must detect the WAN interface: on 4.11 the default route is on eth2
    SHIM2=$(mktemp -d)
    cat > "$SHIM2/ip" <<'SHIM_EOF'
#!/bin/sh
echo "default via 169.238.136.1 dev eth2 proto static src 169.238.143.131 metric 10"
SHIM_EOF
    cat > "$SHIM2/tc" <<'SHIM_EOF'
#!/bin/sh
case "$1 $2" in
  "qdisc show") echo "qdisc cake 8002: root refcnt 2 bandwidth 90Mbit besteffort triple-isolate" ;;
  *) : ;;
esac
exit 0
SHIM_EOF
    cat > "$SHIM2/uci" <<'SHIM_EOF'
#!/bin/sh
[ "$3" = "sqm.@service[0].enabled" ] && { echo 1; exit 0; }
exit 1
SHIM_EOF
    chmod +x "$SHIM2"/*
    st=$(docker run --rm -e NET_DIR=/net -e CONF_FILE=/s/tests/fixtures/qos-flint4.conf \
      -e PATH=/shim2:/usr/sbin:/usr/bin:/sbin:/bin \
      -v "$ROOT":/s:ro -v "$FAKE4":/net:ro -v "$SHIM2":/shim2:ro \
      "$IMAGE" sh /s/glinet-vlan-qos.sh status 2>&1)
    case "$st" in
      *"WAN: eth2"*) ok "status reports the detected WAN (eth2), not the eth0 default" ;;
      *) fail "status WAN line: $(printf '%s' "$st" | tr '\n' '|')" ;;
    esac
    case "$st" in
      *"Existing shaping: enabled: sqm"*) ok "status names the vendor SQM that owns the qdiscs" ;;
      *) fail "status did not report vendor shaping" ;;
    esac
    if docker run --rm -e NET_DIR=/net -e CONF_FILE=/s/tests/fixtures/qos-flint4.conf \
      -e PATH=/shim2:/usr/sbin:/usr/bin:/sbin:/bin \
      -v "$ROOT":/s:ro -v "$FAKE4":/net:ro -v "$SHIM2":/shim2:ro \
      "$IMAGE" sh /s/glinet-vlan-qos.sh start >/tmp/vendor-start.out 2>&1; then
      fail "start did not refuse when vendor shaping owns the qdiscs"
    else
      if grep -q "another shaper already owns" /tmp/vendor-start.out; then
        ok "start refuses, and exits non-zero, when vendor SQM owns the root qdiscs"
      else
        fail "start failed for the wrong reason: $(head -2 /tmp/vendor-start.out | tr '\n' '|')"
      fi
    fi
    rm -f /tmp/vendor-start.out
    rm -rf "$FAKE4" "$SHIM" "$SHIM2"

    # --- model detection against fake board.json files -------------------
    BOARDS=$(mktemp -d)
    printf '{"model":{"id":"glinet,gl-be9300"}}' > "$BOARDS/flint3.json"
    printf '{"model":{"id":"glinet,gl-mt6000"}}' > "$BOARDS/flint2.json"
    printf '{"model":{"id":"glinet,gl-be3600"}}' > "$BOARDS/slate7.json"
    printf '{"model":{"id":"glinet,gl-be14000"}}' > "$BOARDS/flint4.json"
    printf '{"model":{"id":"glinet,gl-mt3600be"}}' > "$BOARDS/beryl7.json"
    printf '{"model":{"id":"glinet,gl-nosuchmodel"}}' > "$BOARDS/unknown.json"
    model_wrong=""
    for pair in flint3:flint3 flint2:flint2 slate7:slate7 flint4:flint4 beryl7:beryl7 unknown:unknown; do
      file=${pair%%:*}; want=${pair##*:}
      got=$(docker run --rm -e BOARD_FILE="/b/$file.json" -v "$BOARDS":/b:ro -v "$ROOT":/s:ro \
        "$IMAGE" sh -c 'sh /s/glinet-vlan-qos.sh detect' 2>&1 | sed -n 's/^Detected model: //p')
      [ "$got" = "$want" ] || model_wrong="$model_wrong $file->${got:-none}(want $want)"
    done
    if [ -z "$model_wrong" ]; then ok "model detection matches the documented table"; else
      fail "model detection:$model_wrong"
    fi
    rm -rf "$BOARDS"

    # prompts must be visible on busybox (read -p was silently swallowed)
    prompts=$(printf '1\n1\n2\n100000\nn\n' | docker run --rm -i -v "$ROOT":/s:ro \
      "$IMAGE" sh /s/glinet-vlan-qos-setup.sh 2>&1)
    case "$prompts" in
      *"Select mode"*"Select model"*"Select [1-2]"*"WAN upload limit"* ) ok "wizard prompts are printed" ;;
      *) fail "wizard prompts missing on busybox" ;;
    esac

    # persistence must land where sysupgrade actually reads it
    persist=$(docker run --rm -v "$ROOT":/s:ro -e QOS_MODEL=flint4 -e PERSISTENT=1 -e WAN_BW_UP=100000 \
      "$IMAGE" sh -c 'sh /s/glinet-vlan-qos-setup.sh -y >/dev/null 2>&1; cat /lib/upgrade/keep.d/glinet-qos 2>/dev/null')
    case "$persist" in
      *"/etc/gl-qos-vlan.conf"*) ok "wizard writes the sysupgrade keep file to /lib/upgrade/keep.d" ;;
      *) fail "wizard did not write /lib/upgrade/keep.d/glinet-qos" ;;
    esac

    # --- 6. installer against a local mirror -----------------------------
    if command -v python3 >/dev/null 2>&1; then
      ( cd "$ROOT" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 ) &
      MIRROR_PID=$!
      sleep 2
      if docker run --rm --network host -e URL_BASE="http://127.0.0.1:$PORT" -v "$ROOT":/s:ro \
        "$IMAGE" sh -c 'sh /s/install.sh --dry-run' >/dev/null 2>&1; then
        ok "install.sh verifies and refuses to install on --dry-run"
      else
        fail "install.sh --dry-run failed against a local mirror"
      fi

      install=$(docker run --rm --network host -e URL_BASE="http://127.0.0.1:$PORT" -v "$ROOT":/s:ro \
        "$IMAGE" sh -c 'sh /s/install.sh >/dev/null && sh /usr/local/sbin/glinet-vlan-qos.sh version' 2>&1)
      case "$install" in
        "glinet-vlan-qos "*) ok "install.sh installs a runnable engine without curl" ;;
        *) fail "install failed: $install" ;;
      esac
      kill "$MIRROR_PID" 2>/dev/null || true
      wait "$MIRROR_PID" 2>/dev/null || true
      MIRROR_PID=""
    else
      note "python3 not available - skipped the installer mirror test"
    fi
  fi
fi

printf '\n'
if [ "$FAILED" -eq 0 ]; then
  printf 'all checks passed\n'
  exit 0
fi
printf 'some checks failed\n'
exit 1

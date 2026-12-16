#!/bin/sh
# glinet-vlan-qos.sh - Per-VLAN/SSID bandwidth priority for GL.iNet routers
# WAN-rooted HTB + optional bridge shaping + SQM mode
# GPLv3 - see LICENSE

# No pipefail: the pipelines here feed from `ip` into `needle-in-haystack` tools,
# and a short reader closing the pipe would turn a successful query into a fatal
# SIGPIPE. `set -u` catches the unset-variable class of bug that actually bites.
set -eu

VERSION="1.2.0"

MAIN_SCRIPT="/usr/local/sbin/glinet-vlan-qos.sh"
CONF_FILE="${CONF_FILE:-/etc/gl-qos-vlan.conf}"
# Where interfaces come from. Overridable so the tests can present a fake set of
# bridges without a router.
NET_DIR="${NET_DIR:-/sys/class/net}"
LOG_TAG="gl-qos"
MODEL=""
WAN_IF="eth0"
WAN_BW_UP=0
QOS_MODE="qos"
PERSISTENT=0
CAKE_ENABLE=1

usage() {
  cat <<EOF
glinet-vlan-qos $VERSION - per-VLAN QoS for GL.iNet routers

Usage: $0 <command>

Commands:
  start       apply QoS/SQM using /etc/gl-qos-vlan.conf
  stop        remove qdiscs, filters and nft table
  restart     stop then apply
  status      show model, WAN, qdiscs, classes and nft rules
  detect      detect the model and list the bridges that would be shaped
  detect-vlans  list bridges/interfaces without touching traffic
  uninstall   stop shaping and remove persistence hooks and scripts
  version     print the version

Config: $CONF_FILE
EOF
}

log_info() { logger -t "$LOG_TAG" -p info "INFO: $*"; }
log_err() { logger -t "$LOG_TAG" -p err "ERR: $*"; echo "ERR: $*" >&2; }

has_tc() { command -v tc >/dev/null 2>&1; }
has_nft() { command -v nft >/dev/null 2>&1; }

# GL.iNet 4.11's busybox is built without the [:lower:]/[:upper:] classes: tr
# takes the class name as literal characters and maps l->u, o->p, so "lan"
# becomes "uan" and "vlan40" becomes "vuan40". Upper-case through awk, which
# is correct on busybox and on every other shell.
to_upper() { awk '{print toupper($0)}'; }

install_hint() {
  if command -v apk >/dev/null 2>&1; then
    echo "apk add tc-full kmod-sched-cake"
  else
    echo "opkg update && opkg install tc-full kmod-sched-cake"
  fi
}

require_tc() {
  has_tc && return 0
  log_err "tc is not installed; install it first: $(install_hint)"
  return 1
}

# ---------- Existing shaping ----------
# GL.iNet 4.11 firmware ships sqm-scripts, gl_eqos and gl_dpi_qos. They claim
# the root qdisc with handle 1: on the WAN and on the bridges - the same place
# this script needs its HTB root. Two roots cannot coexist, and deleting the
# root would delete the vendor's, so refuse instead of trampling it. Set
# QOS_OVERRIDE_VENDOR=1 in the config to replace it deliberately.
uci_enabled() {
  local v
  v=$(uci -q get "$1" 2>/dev/null) || return 1
  [ "$v" = "1" ]
}

vendor_shaping() {
  local found=""
  if uci_enabled sqm.@service[0].enabled; then found="$found sqm"; fi
  if uci_enabled qos.general.enable; then found="$found gl-qos"; fi
  if uci_enabled gl_dpi_qos.qos.prio_enable; then found="$found gl-dpi-qos"; fi
  [ -n "$found" ] || return 1
  echo "enabled:$found"
}

root_qdisc_handle() {
  tc qdisc show dev "$1" 2>/dev/null | awk 'NR==1 {print $3}'
}

# Describes anything already shaping that is not ours; empty when the devices
# are free or carry only this script's own qdiscs.
foreign_shaping() {
  local dev h ours idx=0 found=""
  found=$(vendor_shaping) || found=""
  for dev in "$WAN_IF" $(list_bridges); do
    h=$(root_qdisc_handle "$dev")
    [ -n "$h" ] || continue
    case "$dev" in
      "$WAN_IF") ours="1:" ;;
      br-*) idx=$((idx + 1)); ours="$((2 + idx)):" ;;
      *) ours="" ;;
    esac
    [ "$h" = "$ours" ] && continue
    case "$h" in 0:*) continue ;; esac
    found="${found:+$found; }$dev root qdisc $h"
  done
  [ -n "$found" ] && printf '%s\n' "$found"
  return 0
}

# ---------- Model detection ----------
detect_model() {
  local board
  if [ -n "${QOS_MODEL:-}" ] && [ "${QOS_MODEL}" != "unknown" ]; then
    MODEL="$QOS_MODEL"
    echo "Configured model: $MODEL"
    return 0
  fi
  # BOARD_FILE is overridable for the tests; the mappings follow the table in
  # wiki/Supported-Models.md. The previous table mixed BE3600 (Slate 7) up with
  # Flint 3 (BE9300), so two models were reported under the wrong name.
  board=$(cat "${BOARD_FILE:-/etc/board.json}" 2>/dev/null || echo '{}')
  case "$board" in
    *'"glinet,gl-be9300"'*) MODEL="flint3" ;;
    *'"glinet,gl-mt6000"'*) MODEL="flint2" ;;
    *'"glinet,gl-be14000"'*) MODEL="flint4" ;;
    *'"glinet,gl-be3600"'*) MODEL="slate7" ;;
    *'"glinet,gl-be10000"'*) MODEL="slate7pro" ;;
    *'"glinet,gl-mt3600be"'*) MODEL="beryl7" ;;
    *'"glinet,gl-be6500"'*) MODEL="flint3e" ;;
    # Boards that only carry the SoC string are Flint 3 hardware.
    *'"qcom,ipq5332-ap-mi01.6"'*|*'"qcom,ipq5332-ap-mi04.1-v1"'*) MODEL="flint3" ;;
    *) MODEL="unknown" ;;
  esac
  echo "Detected model: $MODEL"
}

# ---------- Config loading ----------
load_config() {
  # shellcheck disable=SC1090  # path is fixed above; shellcheck cannot follow a source
  [ -f "$CONF_FILE" ] && . "$CONF_FILE" || true
  : "${WAN_BW_UP:=0}"
  : "${QOS_LAN_BW_UP:=200000}"
  : "${QOS_IOT_BW_UP:=100000}"
  : "${QOS_GUEST_BW_UP:=100000}"
  : "${QOS_TAILSCALE_BW_UP:=200000}"
  : "${QOS_MODE:=qos}"
  : "${CAKE_ENABLE:=1}"
  : "${PERSISTENT:=0}"
  # A hand-edited config with a typo used to reach `[ -gt ]` and abort the run
  # with "bad number"; fall back to zero and say so instead.
  # Only the upload ceiling is enforced: shaping happens on egress (WAN and the
  # bridge towards clients). There is no ingress/IFB path, so the *_BW_DOWN keys
  # in older configs are read and ignored, not silently honoured.
  val=""
  for v in WAN_BW_UP QOS_LAN_BW_UP QOS_IOT_BW_UP QOS_GUEST_BW_UP QOS_TAILSCALE_BW_UP; do
    eval "val=\${$v}"
    case "$val" in
      ''|*[!0-9]*) log_err "$v is not a whole number (\"$val\"); using 0"; eval "$v=0" ;;
    esac
  done
}

# ---------- WAN detection ----------
detect_wan() {
  local def
  # One reader, no `head`: a short reader closes the pipe and `ip` dies of SIGPIPE.
  def=$(ip -4 route show default 2>/dev/null | awk 'NR==1 {print $5}')
  [ -n "$def" ] && WAN_IF="$def"
  [ -d "$NET_DIR/$WAN_IF" ] || WAN_IF="eth0"
  echo "WAN interface: $WAN_IF"
}

# ---------- HTB helpers ----------
add_qdisc_htb() {
  local dev="$1" handle="$2" default="$3"
  tc qdisc add dev "$dev" handle "$handle:" root htb default "$default" 2>/dev/null || \
    tc qdisc change dev "$dev" handle "$handle:" root htb default "$default" 2>/dev/null || \
    log_err "Failed to set HTB qdisc on $dev"
}

add_htb_class() {
  local dev="$1" parent="$2" classid="$3" rate="$4" ceil="$5" burst="$6" prio="$7"
  tc class add dev "$dev" parent "$parent" classid "$classid" htb rate "${rate}kbit" ceil "${ceil}kbit" burst "${burst}" prio "$prio" 2>/dev/null || \
    tc class change dev "$dev" parent "$parent" classid "$classid" htb rate "${rate}kbit" ceil "${ceil}kbit" burst "${burst}" prio "$prio" 2>/dev/null || \
    log_err "Failed to add/change class $classid on $dev"
}

add_cake_leaf() {
  [ "${CAKE_ENABLE}" != "1" ] && return 0
  local dev="$1" parent="$2" handle="$3" args="$4"
  tc qdisc add dev "$dev" parent "$parent" handle "$handle:" cake ethernet $args 2>/dev/null || \
    log_err "Failed to attach CAKE to $dev parent $parent handle $handle"
}

add_fw_filter() {
  local dev="$1" parent="$2" pref="$3" mark="$4" flowid="$5"
  # tc fw filter works on both tc-tiny and tc-full (kernel-level)
  tc filter add dev "$dev" parent "$parent" protocol ip pref "$pref" handle "$mark" fw flowid "$flowid" 2>/dev/null || \
    log_err "Failed to add fw filter mark $mark on $dev"
  # The nft rules mark v4 and v6 alike; without the ipv6 filter all IPv6 would
  # fall through to the default class.
  tc filter add dev "$dev" parent "$parent" protocol ipv6 pref "$pref" handle "$mark" fw flowid "$flowid" 2>/dev/null || true
}

# ---------- nft classification ----------
setup_nft() {
  has_nft || return 0
  nft delete table inet gl-qos 2>/dev/null || true
  nft 'add table inet gl-qos' 2>/dev/null || true

  # prerouting: classify by ingress bridge interface
  nft 'add chain inet gl-qos mangle_prerouting { type filter hook prerouting priority mangle; policy accept; }' 2>/dev/null || true
  nft 'add chain inet gl-qos mangle_forward { type filter hook forward priority mangle; policy accept; }' 2>/dev/null || true

  # Same order as the classes below (br-lan, br-iot, br-guest, tailscale0,
  # then other bridges). The old version walked the raw /sys/class/net/br-*
  # glob, whose alphabetical order gave br-guest mark 0x10 and br-iot 0x20 -
  # the marks and the classes disagreed on every router with three bridges.
  local idx=0 br mark
  for br in $(list_bridges); do
    idx=$((idx + 1))
    mark=$((idx * 16))
    nft "add rule inet gl-qos mangle_prerouting iifname \"$br\" meta mark set $mark" 2>/dev/null || true
    nft "add rule inet gl-qos mangle_forward iifname \"$br\" meta mark set $mark" 2>/dev/null || true
  done

  # output: classify locally generated traffic to WAN
  nft 'add chain inet gl-qos mangle_output { type filter hook output priority mangle; policy accept; }' 2>/dev/null || true
  nft "add rule inet gl-qos mangle_output oifname \"$WAN_IF\" meta mark set 0x10" 2>/dev/null || true
}

# ---------- Stop / cleanup ----------
# Called with "1" only when QOS_OVERRIDE_VENDOR=1: in that case any root qdisc
# is removed. Otherwise only this script's own handles are touched, so a
# vendor qdisc that appeared since we started is left alone.
stop_qos() {
  local force="${1:-0}" dev idx=0 handle
  detect_wan
  for dev in "$WAN_IF" $(list_bridges); do
    case "$dev" in
      "$WAN_IF") handle="1:" ;;
      br-*) idx=$((idx + 1)); handle="$((2 + idx)):" ;;
      *) continue ;;
    esac
    if [ "$force" = "1" ]; then
      tc qdisc del dev "$dev" root 2>/dev/null || true
    elif [ "$(root_qdisc_handle "$dev")" = "$handle" ]; then
      tc qdisc del dev "$dev" root 2>/dev/null || true
    fi
  done
  has_nft && nft delete table inet gl-qos 2>/dev/null || true
  log_info "Stopped QoS on $WAN_IF"
}

# ---------- Bridge list ----------
# Canonical order, so fwmarks and class ids are stable across boots and match the
# documentation: br-lan, br-iot, br-guest, tailscale0, then any other bridge
# alphabetically. IFB devices are egress shapers, not client networks, so they are
# skipped - the old loops counted them and shifted every mark.
list_bridges() {
  for name in br-lan br-iot br-guest tailscale0; do
    [ -d "$NET_DIR/$name" ] || continue
    echo "$name"
  done
  for dir in "$NET_DIR"/br-*; do
    [ -d "$dir" ] || continue
    name=$(basename "$dir")
    case "$name" in
      *-ifb|br-lan|br-iot|br-guest) continue ;;
    esac
    echo "$name"
  done
}

# ---------- Get bandwidth config for a bridge ----------
# Maps bridge names to config variables, with sensible defaults.
# Custom bridges default to lan-like bandwidth.
# Returns: "up_bw priority"
get_bw_config() {
  local br="$1" config_name up_bw prio
  case "$br" in
    br-lan|lan) config_name="LAN" ;;
    br-iot|iot) config_name="IOT" ;;
    br-guest|guest) config_name="GUEST" ;;
    tailscale0|tailscale) config_name="TAILSCALE" ;;
    br-*) config_name=$(printf '%s\n' "${br#br-}" | to_upper | tr '-' '_') ;;
    *) config_name=$(printf '%s\n' "$br" | to_upper | tr '-' '_') ;;
  esac

  # Interface names come from the kernel, which allows characters that would be
  # syntax once the name is interpolated into eval. Keep [A-Z0-9_] only.
  case "$config_name" in
    ''|*[!A-Z0-9_]*) config_name="CUSTOM" ;;
  esac

  eval "up_bw=\${QOS_${config_name}_BW_UP:-}"
  eval "prio=\${QOS_PRIO_${config_name}:-}"

  # Defaults if not set
  [ -z "$up_bw" ] && up_bw=200000
  [ -z "$prio" ] && {
    case "$config_name" in
      LAN|TAILSCALE) prio=1 ;;
      IOT) prio=2 ;;
      *) prio=3 ;;
    esac
  }

  echo "$up_bw $prio"
}

# ---------- WAN-rooted QoS ----------
apply_wan_rooted_qos() {
  local action="$1"
  require_tc || return 1
  [ "$WAN_BW_UP" -gt 0 ] || { log_err "WAN_BW_UP not set; cannot apply WAN-rooted QoS"; return 1; }

  case "$action" in
    start|restart)
      detect_wan
      existing=$(foreign_shaping)
      if [ -n "$existing" ] && [ "${QOS_OVERRIDE_VENDOR:-0}" != "1" ]; then
        log_err "another shaper already owns the root qdiscs: $existing"
        log_err "GL.iNet 4.11 firmware ships SQM and QoS that use handle 1: on the WAN and the bridges, the same handles this script needs."
        log_err "Disable SQM and QoS in the router UI, then start again. Set QOS_OVERRIDE_VENDOR=1 in $CONF_FILE to replace it deliberately."
        return 1
      fi
      stop_qos "${QOS_OVERRIDE_VENDOR:-0}" || true
      log_info "Applying WAN-rooted QoS on $WAN_IF upload=${WAN_BW_UP}kbit mode=$QOS_MODE model=$MODEL"
      setup_nft

      # Root on WAN egress. The default points at the root class (1:1), which
      # exists; pointing it at an undeclared class silently loses unmarked traffic.
      add_qdisc_htb "$WAN_IF" 1 1
      add_htb_class "$WAN_IF" 1: 1:1 "$WAN_BW_UP" "$WAN_BW_UP" 1500 1

      # One ordered pass: fwmark and class id both derive from the position, so
      # br-lan is 0x10 / 1:10, br-iot 0x20 / 1:20, and so on.
      local idx=0
      local br mark bw_data up_bw prio classid bridge_handle
      for br in $(list_bridges); do
        idx=$((idx + 1))
        mark=$((idx * 16))
        bw_data=$(get_bw_config "$br")
        up_bw=$(echo "$bw_data" | awk '{print $1}')
        prio=$(echo "$bw_data" | awk '{print $2}')
        # rate above the parent's ceil is meaningless; clamp to the WAN ceiling
        if [ "$up_bw" -gt "$WAN_BW_UP" ]; then up_bw="$WAN_BW_UP"; fi
        classid=$(printf '1:%x' "$mark")

        add_htb_class "$WAN_IF" 1:1 "$classid" "$up_bw" "$WAN_BW_UP" 1500 "$prio"
        add_fw_filter "$WAN_IF" 1: "$mark" "$mark" "$classid"
        add_cake_leaf "$WAN_IF" "$classid" "$mark" "besteffort triple-isolate"
      done

      # Bridge-level shaping, bridges only (tailscale0 is not a bridge and its
      # egress is already shaped by the WAN class above).
      idx=0
      for br in $(list_bridges); do
        case "$br" in br-*) ;; *) continue ;; esac
        idx=$((idx + 1))
        bw_data=$(get_bw_config "$br")
        up_bw=$(echo "$bw_data" | awk '{print $1}')
        if [ "$up_bw" -gt "$WAN_BW_UP" ]; then up_bw="$WAN_BW_UP"; fi
        bridge_handle=$((2 + idx))
        add_qdisc_htb "$br" "${bridge_handle}:" 1
        add_htb_class "$br" "${bridge_handle}:1" "${bridge_handle}:10" "$up_bw" "$WAN_BW_UP" 1500 1
        add_cake_leaf "$br" "${bridge_handle}:10" 10 "besteffort"
      done
      ;;
    stop)
      stop_qos
      ;;
  esac
}

# ---------- SQM mode ----------
apply_sqm() {
  local action="$1"
  case "$action" in
    start|restart)
      require_tc || return 1
      [ "$WAN_BW_UP" -gt 0 ] || { log_err "WAN_BW_UP not set for SQM"; return 1; }
      detect_wan
      existing=$(foreign_shaping)
      if [ -n "$existing" ] && [ "${QOS_OVERRIDE_VENDOR:-0}" != "1" ]; then
        log_err "another shaper already owns the root qdiscs: $existing"
        log_err "Disable SQM and QoS in the router UI, then start again. Set QOS_OVERRIDE_VENDOR=1 in $CONF_FILE to replace it deliberately."
        return 1
      fi
      stop_qos "${QOS_OVERRIDE_VENDOR:-0}" || true
      log_info "Applying SQM CAKE diffserv on $WAN_IF at $WAN_BW_UP kbit"
      local bw="${WAN_BW_UP}kbit"
      tc qdisc add dev "$WAN_IF" root cake bandwidth "$bw" ethernet diffserv3 2>/dev/null || \
        tc qdisc change dev "$WAN_IF" root cake bandwidth "$bw" ethernet diffserv3 2>/dev/null || \
        log_err "Failed to apply SQM CAKE on $WAN_IF"
      ;;
    stop)
      detect_wan
      # In SQM mode the root is a plain `cake` without our own handle, so the
      # only safe test is whether the vendor is shaping: leave it if so.
      if vendor_shaping >/dev/null 2>&1; then
        log_err "vendor shaping is enabled; leaving its qdisc on $WAN_IF alone"
      else
        tc qdisc del dev "$WAN_IF" root 2>/dev/null || true
        log_info "Stopped SQM on $WAN_IF"
      fi
      ;;
  esac
}

apply_qos() {
  local action="$1"
  case "$QOS_MODE" in
    sqm) apply_sqm "$action" ;;
    qos|*) apply_wan_rooted_qos "$action" ;;
  esac
}

# ---------- Status ----------
status() {
  detect_wan
  echo "=== QoS Status ==="
  echo "Mode: $QOS_MODE"
  echo "Model: $MODEL"
  echo "WAN: $WAN_IF"
  echo "WAN_BW_UP: $WAN_BW_UP kbit"
  echo "Ingress: not shaped (egress only)"
  existing=$(foreign_shaping)
  if [ -n "$existing" ]; then
    echo "Existing shaping: $existing"
  else
    echo "Existing shaping: none"
  fi
  echo "--- tc qdisc ---"
  tc qdisc show dev "$WAN_IF" 2>/dev/null || true
  echo "--- Discovered bridges ---"
  local idx=0 mark
  for br in $(list_bridges); do
    idx=$((idx + 1))
    mark=$((idx * 16))
    bw_data=$(get_bw_config "$br")
    echo "  $br (fwmark: 0x$(printf '%x' "$mark"), class 1:$(printf '%x' "$mark"), $bw_data kbit/prio)"
    tc qdisc show dev "$br" 2>/dev/null || true
  done
  echo "--- nft ---"
  if has_nft; then
    nft list table inet gl-qos 2>/dev/null || echo "nft present, no gl-qos table (QoS not applied)"
  else
    echo "nft not present"
  fi
}

# ---------- Detect VLANs / bridges ----------
detect_vlans() {
  echo "=== Detected Bridges / VLANs ==="
  echo "Discovered via $NET_DIR:"
  local idx=0 found=0 mark
  for br in $(list_bridges); do
    idx=$((idx + 1))
    mark=$((idx * 16))
    echo "  $br (fwmark: 0x$(printf '%x' "$mark"))"
    found=1
  done
  [ "$found" -eq 0 ] && echo "  (no bridges found)"
  echo ""

  echo "=== All network interfaces ==="
  for iface in "$NET_DIR"/*; do
    iface=$(basename "$iface")
    if [ -d "$NET_DIR/$iface/bridge" ] 2>/dev/null; then
      echo "  $iface (bridge)"
    fi
  done | sort -u
}
install() {
  local src
  src="$(dirname "$0")/glinet-vlan-qos.sh"
  if [ "$(readlink -f "$src" 2>/dev/null || echo "$src")" = "$MAIN_SCRIPT" ]; then
    log_info "$MAIN_SCRIPT is already installed; use install.sh from a checkout to update it"
    return 0
  fi
  [ -f "$src" ] || { log_err "no glinet-vlan-qos.sh beside this script; run install.sh instead"; return 1; }
  command install -m 0755 "$src" "$MAIN_SCRIPT"
  log_info "Installed $MAIN_SCRIPT from $src"
}

uninstall() {
  stop_qos || true
  rm -f /usr/local/sbin/glinet-vlan-qos.sh /usr/local/sbin/glinet-vlan-qos-setup.sh
  if [ -f /etc/rc.local ]; then
    # Remove the stanza the wizard wrote: from its marker to the closing `fi`.
    awk '/^# VLAN QoS persistence$/ {skip=1; next} skip && /^fi$/ {skip=0; next} !skip' \
      /etc/rc.local > /etc/rc.local.qos-tmp && mv /etc/rc.local.qos-tmp /etc/rc.local
    chmod 755 /etc/rc.local
  fi
  rm -f /etc/sysupgrade.conf.d/glinet-qos.conf /lib/upgrade/keep.d/glinet-qos /etc/gl-switch.d/vlan-qos.sh
  log_info "Uninstalled glinet-vlan-qos scripts"
}

# ---------- Main ----------
case "${1:-}" in
  start|restart)
    load_config
    detect_model
    [ "$MODEL" = "unknown" ] && log_err "Unknown model; run setup wizard or set QOS_MODEL"
    # propagate failure: a refused or partially applied start must not exit 0
    apply_qos start || exit 1
    ;;
  stop)
    load_config
    detect_wan
    stop_qos
    ;;
  status)
    load_config
    detect_model
    status
    ;;
  detect)
    detect_model
    detect_vlans
    ;;
  detect-vlans)
    detect_vlans
    ;;
  install)
    install
    ;;
  uninstall)
    uninstall
    ;;
  version|--version|-v)
    echo "glinet-vlan-qos $VERSION"
    ;;
  help|--help|-h)
    usage
    ;;
  *)
    usage
    exit 1
    ;;
esac

# shellcheck shell=bash
# SEP / TouchID evidence for the TouchID-on-Apple-Silicon research program
# (omnux-gpu #10). Captures only structure and identifiers that help match
# hardware/firmware — never keys, tickets, nonces, or biometric material.

collect_sep() {
  local dir=sep
  local dt root addr node bus devm

  # --- Devicetree nodes that mention the SEP / mailbox contact --------------
  {
    echo "device-tree nodes (names + reg addresses only):"
    root=$(syspath /proc/device-tree)
    if [[ -d $root ]]; then
      find "$root" -type f -name reg -path '*sep*' -printf '%h\n' 2>/dev/null |
        sed "s|^$root/||" | sort -u | while read -r node; do
          addr=""
          [[ -r "$root/$node/reg" ]] \
            && addr=$(od -An -tx1 "$root/$node/reg" 2>/dev/null | tr -d ' \n')
          printf '%s%s\n' "$node" "$([[ -n $addr ]] && printf ' @ %s' "$addr")"
          addr=""
        done
      echo
      find "$root" -type d -iname '*sep*' -printf '%P\n' 2>/dev/null |
        sort -u | sed '/^$/d'
    else
      echo "no device-tree present"
    fi
    true
  } | collect_write "$dir/device-tree.txt"

  # --- /dev, /sys SEP-related entries (names only) ---------------------------
  {
    echo "bus of interest (platform, pinctrl, i2c, spi):"
    for bus in i2c spi platform; do
      find "$(syspath "/sys/bus/$bus")/devices" -maxdepth 1 -iname '*sep*' \
        -printf '%f\n' 2>/dev/null | sed '/^$/d' | sort | sed "s/^/  $bus: /" || true
    done
    echo
    echo "/dev matches (SEP/TouchID-related):"
    devm=0
    for dt in "$(syspath /dev)"/*; do
      [[ -e $dt ]] || continue
      case "${dt##*/}" in
        *sep*|*touch*|*biometric*|*aes*|*hmac*) printf '  %s\n' "${dt##*/}"; devm=1 ;;
      esac
    done
    (( devm == 1 )) || echo "  (none)"
    true
  } | collect_write "$dir/dev-sys.txt"

  # --- Kernel driver/module presence ------------------------------------------
  {
    if have_cmd lsmod; then
      echo "modules mentioning sep/touch:"
      lsmod 2>/dev/null | awk 'NR==1 || tolower($1) ~ /sep|touch/' || true
    fi
    echo
    echo "modprobe auto-load hints:"
    grep -RiE 'sep|touchid' /etc/modprobe.d/ /etc/modules-load.d/ 2>/dev/null || echo "  (none)"
    true
  } | collect_write "$dir/modules.txt"

  # --- Boot firmware identifiers (useful, not secret) --------------------------
  {
    echo "kernel + device-tree model:"
    uname -r
    cat "$(syspath /proc/device-tree/model)" 2>/dev/null || true
    echo
    echo "firmware node properties (names only):"
    if [[ -d $(syspath /proc/device-tree/chosen) ]]; then
      find "$(syspath /proc/device-tree/chosen)" -maxdepth 1 -type f -printf '%f\n' | sort
    fi
    true
  } | collect_write "$dir/firmware.txt"
}

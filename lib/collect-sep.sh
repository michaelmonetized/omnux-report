# shellcheck shell=bash
# SEP / TouchID evidence for the TouchID-on-Apple-Silicon research program
# (omnux-gpu #10). Captures only structure and identifiers that help match
# hardware/firmware — never keys, tickets, nonces, or biometric material.

collect_sep() {
  local dir=sep
  local dt root addr rel node bus devm mod_dir
  local is_fixture=0
  [[ -n ${RPT_SYSROOT:-} ]] && is_fixture=1

  # --- Devicetree nodes that mention the SEP / mailbox contact --------------
  {
    echo "device-tree nodes (names + reg addresses only):"
    root=$(syspath /proc/device-tree)
    if [[ -d $root ]]; then
      find "$root" -type f -name reg -printf '%P\n' 2>/dev/null |
        sort -u | while IFS= read -r rel; do
          [[ ${rel,,} == *sep* ]] || continue
          if [[ $rel == */reg ]]; then
            node=${rel%/reg}
          else
            node="."
          fi
          addr=""
          [[ -r "$root/$rel" ]] \
            && addr=$(od -An -tx1 -- "$root/$rel" 2>/dev/null | tr -d ' \n')
          printf '%s%s\n' "$node" "$([[ -n $addr ]] && printf ' @ %s' "$addr")"
          addr=""
        done
      echo
      find "$root" -mindepth 1 -type d -iname '*sep*' -printf '%P\n' 2>/dev/null |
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
      if [[ -d "$(syspath "/sys/bus/$bus")/devices" ]]; then
        find "$(syspath "/sys/bus/$bus")/devices" -maxdepth 1 -iname '*sep*' \
          -printf '%f\n' 2>/dev/null | sed '/^$/d' | sort | sed "s/^/  $bus: /" || true
      fi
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
    if (( is_fixture == 0 )) && have_cmd lsmod; then
      echo "modules mentioning sep/touch:"
      lsmod 2>/dev/null | awk 'NR==1 || tolower($1) ~ /sep|touch/' || true
    elif (( is_fixture == 1 )); then
      echo "modules mentioning sep/touch:"
      echo "  (fixture mode: host lsmod omitted)"
    fi
    echo
    echo "modprobe auto-load hints:"
    local found_mod=0 line
    local -a mod_dirs=()
    for mod_dir in "$(syspath /etc/modprobe.d)" "$(syspath /etc/modules-load.d)"; do
      [[ -d $mod_dir ]] && mod_dirs+=("$mod_dir")
    done
    if (( ${#mod_dirs[@]} > 0 )); then
      while IFS= read -r line; do
        printf '%s\n' "${line#"$RPT_SYSROOT"}"
        found_mod=1
      done < <(grep -RiE -- 'sep|touchid' "${mod_dirs[@]}" 2>/dev/null || true)
    fi
    (( found_mod == 1 )) || echo "  (none)"
    true
  } | collect_write "$dir/modules.txt"

  # --- Boot firmware identifiers (useful, not secret) --------------------------
  {
    echo "kernel + device-tree model:"
    if (( is_fixture == 0 )); then
      uname -r
    else
      echo "fixture"
    fi
    printf '%s\n' "$(machine_model)"
    echo
    echo "firmware node properties (names only):"
    if [[ -d $(syspath /proc/device-tree/chosen) ]]; then
      find "$(syspath /proc/device-tree/chosen)" -maxdepth 1 -type f -printf '%f\n' | sort
    fi
    true
  } | collect_write "$dir/firmware.txt"
}

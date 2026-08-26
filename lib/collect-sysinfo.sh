# shellcheck shell=bash
# System architecture data: model, silicon, memory, kernel, firmware,
# disks, displays, USB-C/Type-C, network (redacted later), audio.

collect_sysinfo() {
  local dir=sysinfo entry

  # --- Silicon identity -------------------------------------------------
  if [[ -r $(syspath /proc/device-tree/model) ]]; then
    printf 'model: %s\n' "$(machine_model)" | collect_write "$dir/identity.txt"
    {
      echo "compatible:"
      tr '\0' '\n' <"$(syspath /proc/device-tree/compatible)"
      for entry in chip-revision chip-id; do
        if [[ -r $(syspath "/proc/device-tree/$entry") ]]; then
          printf '%s: %s (raw)\n' "$entry" \
            "$(od -An -tx1 "$(syspath /proc/device-tree/$entry)" | tr -d ' \n')"
        fi
      done
      if [[ -d $(syspath /proc/device-tree/cpus) ]]; then
        printf 'cpu nodes: %s\n' \
          "$(find "$(syspath /proc/device-tree/cpus)" -maxdepth 1 -name 'cpu@*' | wc -l)"
      fi
    } >>"$RPT_BUNDLE/$dir/identity.txt"
  else
    printf 'no device-tree present\n' | collect_write "$dir/identity.txt"
  fi

  # --- CPU / memory / firmware ------------------------------------------
  {
    uname -a
    echo
    cat "$(syspath /proc/cpuinfo)" 2>/dev/null || true
    echo
    grep MemTotal "$(syspath /proc/meminfo)" 2>/dev/null || true
    grep MemAvailable "$(syspath /proc/meminfo)" 2>/dev/null || true
    echo
    for cpufreq in "$(syspath /sys/devices/system/cpu)"/cpu*/cpufreq; do
      [[ -d $cpufreq ]] || continue
      printf '%s: %s kHz .. %s kHz (driver %s)\n' "${cpufreq##*$(syspath /sys/devices/system/cpu)/}" \
        "$(cat "$cpufreq/scaling_min_freq" 2>/dev/null)" \
        "$(cat "$cpufreq/scaling_max_freq" 2>/dev/null)" \
        "$(cat "$cpufreq/scaling_driver" 2>/dev/null)"
    done
    true
  } | collect_write "$dir/cpu-memory-kernel.txt"

  {
    cat "$(syspath /proc/cmdline)" 2>/dev/null || true
    echo
    cat /etc/os-release 2>/dev/null || true
    echo
    for pkg in linux-asahi m1n1 uboot-asahi asahi-scripts mesa; do
      if have_cmd pacman; then pacman -Q "$pkg" 2>/dev/null || true; fi
    done
    echo
    if [[ -f /var/lib/omarchy/asahi-quattro-release ]]; then
      echo "omarchy release marker:"
      cat /var/lib/omarchy/asahi-quattro-release
    fi
    true
  } | collect_write "$dir/software-versions.txt"

  # iBoot / firmware strings from the device tree chosen node (names only).
  if [[ -d $(syspath /proc/device-tree/chosen) ]]; then
    {
      echo "device-tree /chosen property names (values omitted):"
      find "$(syspath /proc/device-tree/chosen)" -maxdepth 1 -type f -printf '%f\n' | sort
    } | collect_write "$dir/firmware-chosen-properties.txt"
  fi

  # --- Storage ------------------------------------------------------------
  if have_cmd lsblk; then
    collect_file "$dir/block-devices.txt" \
      lsblk --output NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,PARTLABEL,PARTTYPENAME
  fi
  {
    for nvme in "$(syspath /sys/class/nvme)"/*; do
      [[ -e $nvme ]] || continue
      printf '%s: model=%s firmware=%s\n' "${nvme##*/}" \
        "$(tr -d ' \0' <"$nvme/model" 2>/dev/null)" \
        "$(tr -d ' \0' <"$nvme/firmware_rev" 2>/dev/null)"
    done
    true
  } | collect_write "$dir/nvme-controllers.txt"

  # --- Displays -----------------------------------------------------------
  {
    for card in "$(syspath /sys/class/drm)"/card*-*; do
      [[ -d $card ]] || continue
      printf '%s: status=%s enabled=%s dpms=%s edid_bytes=%s\n' \
        "${card##*/}" \
        "$(cat "$card/status" 2>/dev/null)" \
        "$(cat "$card/enabled" 2>/dev/null)" \
        "$(cat "$card/dpms" 2>/dev/null)" \
        "$(wc -c <"$card/edid" 2>/dev/null || echo 0)"
    done
    echo
    if have_cmd edid-decode; then
      for card in "$(syspath /sys/class/drm)"/card*-*; do
        [[ -r $card/edid ]] || continue
        [[ -s $card/edid ]] || continue
        echo "== ${card##*/} =="
        edid-decode "$card/edid" 2>&1 || true
      done
    else
      echo "edid-decode not installed; EDID contents not decoded"
    fi
    echo
    for bl in "$(syspath /sys/class/backlight)"/*; do
      [[ -d $bl ]] || continue
      printf 'backlight %s: max=%s current=%s\n' "${bl##*/}" \
        "$(cat "$bl/max_brightness" 2>/dev/null)" \
        "$(cat "$bl/brightness" 2>/dev/null)"
    done
    true
  } | collect_write "$dir/displays.txt"

  # --- USB-C / Type-C -------------------------------------------------------
  {
    for port in "$(syspath /sys/class/typec)"/port*; do
      [[ -d $port ]] || continue
      printf '%s:\n' "${port##*/}"
      for field in data_role power_role preferred_role vconn_source; do
        if [[ -e $port/$field ]]; then
          printf '  %s = %s\n' "$field" "$(cat "$port/$field" 2>/dev/null)"
        fi
      done
    done
    echo
    ls -l "$(syspath /sys/class/udc)" 2>/dev/null || echo "no UDC controllers"
    echo
    for role in "$(syspath /sys/bus/platform/devices)"/*.usb/*/role; do
      if [[ -e $role ]]; then printf '%s = %s\n' "$role" "$(cat "$role")"; fi
    done
    true
  } | collect_write "$dir/typec-usb.txt"

  # --- Network (IPs and SSIDs scrubbed here; global regexes would corrupt
  #     journal timestamps during redaction) ---------------------------------
  {
    if have_cmd ip; then
      ip -brief address | sed -E \
        -e 's/\b([0-9]{1,3}\.){3}[0-9]{1,3}(\/[0-9]+)?\b/a.b.c.d/g' \
        -e 's/\b([0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}\b/v6/g'
    fi
    echo
    rfkill list 2>/dev/null || true
    echo
    iw dev 2>/dev/null | sed -E 's/SSID .*/SSID [scrubbed]/'
    echo
    if have_cmd nmcli; then
      echo "NetworkManager connection profiles (names only):"
      nmcli -g NAME connection show 2>/dev/null
    fi
    true
  } | collect_write "$dir/network.txt"

  # --- Audio ------------------------------------------------------------------
  {
    aplay -l 2>/dev/null || echo "aplay unavailable"
    echo
    if have_cmd pactl; then pactl info 2>/dev/null | sed -n '1,8p' || true; fi
    echo
    pacman -Q speakersafetyd bankstown asahi-audio alsa-ucm-conf-asahi 2>/dev/null || true
    pgrep -a speakersafetyd 2>/dev/null || echo "speakersafetyd not running"
    true
  } | collect_write "$dir/audio.txt"

  # --- DRM render nodes ---------------------------------------------------------
  {
    ls -l /dev/dri/ 2>/dev/null || echo "no /dev/dri"
    echo
    if have_cmd eglinfo; then eglinfo -B 2>/dev/null | sed -n '1,40p' || true; fi
    true
  } | collect_write "$dir/gpu-state.txt"
}

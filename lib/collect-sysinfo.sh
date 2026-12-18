# shellcheck shell=bash
# System architecture data: model, silicon, memory, kernel, firmware,
# disks, displays, USB-C/Type-C, network (redacted at collection + pass), audio.

scrub_ip_brief_stream() {
  awk '
    function is_ip4(tok,   a, n, i, cidr, parts) {
      n = split(tok, parts, "/")
      if (n > 2) return 0
      if (n == 2) {
        if (parts[2] !~ /^[0-9]+$/ || parts[2] + 0 > 32) return 0
      }
      if (split(parts[1], a, ".") != 4) return 0
      for (i = 1; i <= 4; i++) {
        if (a[i] !~ /^[0-9]+$/ || a[i] + 0 > 255) return 0
      }
      return 1
    }
    function is_ip6(tok,   base, p, n, z) {
      n = split(tok, p, "/")
      if (n > 2) return 0
      if (n == 2 && (p[2] !~ /^[0-9]+$/ || p[2] + 0 > 128)) return 0
      split(p[1], z, "%")
      base = z[1]
      if (index(base, ":") == 0) return 0
      if (base !~ /^[0-9A-Fa-f:.]+$/) return 0
      return 1
    }
    {
      out = ""
      for (i = 1; i <= NF; i++) {
        tok = $i
        if (is_ip4(tok)) tok = "a.b.c.d"
        else if (is_ip6(tok)) tok = "v6"
        out = (i == 1 ? tok : out " " tok)
      }
      print out
    }
  '
}

collect_sysinfo() {
  local dir=sysinfo entry compat_path cpu_root udc_dir dri_dir os_rel omarchy_rel
  local is_fixture=0
  [[ -n ${RPT_SYSROOT:-} ]] && is_fixture=1

  # --- Silicon identity -------------------------------------------------
  if [[ -r $(syspath /proc/device-tree/model) ]]; then
    printf 'model: %s\n' "$(machine_model)" | collect_write "$dir/identity.txt"
    {
      compat_path=$(syspath /proc/device-tree/compatible)
      if [[ -r $compat_path ]]; then
        echo "compatible:"
        tr '\0' '\n' <"$compat_path"
      fi
      for entry in chip-revision chip-id; do
        if [[ -r $(syspath "/proc/device-tree/$entry") ]]; then
          printf '%s: %s (raw)\n' "$entry" \
            "$(od -An -tx1 -- "$(syspath "/proc/device-tree/$entry")" | tr -d ' \n')"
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
    if (( is_fixture == 0 )); then
      uname -a
    else
      echo "fixture kernel (host uname omitted)"
    fi
    echo
    [[ -r $(syspath /proc/cpuinfo) ]] && cat -- "$(syspath /proc/cpuinfo)" 2>/dev/null || true
    echo
    [[ -r $(syspath /proc/meminfo) ]] && grep -- MemTotal "$(syspath /proc/meminfo)" 2>/dev/null || true
    [[ -r $(syspath /proc/meminfo) ]] && grep -- MemAvailable "$(syspath /proc/meminfo)" 2>/dev/null || true
    echo
    cpu_root=$(syspath /sys/devices/system/cpu)
    for cpufreq in "$cpu_root"/cpu*/cpufreq; do
      [[ -d $cpufreq ]] || continue
      printf '%s: %s kHz .. %s kHz (driver %s)\n' "${cpufreq#"$cpu_root"/}" \
        "$([[ -r $cpufreq/scaling_min_freq ]] && cat -- "$cpufreq/scaling_min_freq" 2>/dev/null || true)" \
        "$([[ -r $cpufreq/scaling_max_freq ]] && cat -- "$cpufreq/scaling_max_freq" 2>/dev/null || true)" \
        "$([[ -r $cpufreq/scaling_driver ]] && cat -- "$cpufreq/scaling_driver" 2>/dev/null || true)"
    done
    true
  } | collect_write "$dir/cpu-memory-kernel.txt"

  {
    [[ -r $(syspath /proc/cmdline) ]] && cat -- "$(syspath /proc/cmdline)" 2>/dev/null || true
    echo
    os_rel=$(syspath /etc/os-release)
    [[ -r $os_rel ]] && cat -- "$os_rel" 2>/dev/null || true
    echo
    if (( is_fixture == 0 )); then
      for pkg in linux-asahi m1n1 uboot-asahi asahi-scripts mesa; do
        if have_cmd pacman; then pacman -Q "$pkg" 2>/dev/null || true; fi
      done
    fi
    echo
    omarchy_rel=$(syspath /var/lib/omarchy/asahi-quattro-release)
    if [[ -r $omarchy_rel ]]; then
      echo "omarchy release marker:"
      cat -- "$omarchy_rel" 2>/dev/null || true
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
  if (( is_fixture == 0 )) && have_cmd lsblk; then
    collect_file "$dir/block-devices.txt" \
      lsblk --output NAME,SIZE,TYPE,FSTYPE,MOUNTPOINTS,PARTLABEL,PARTTYPENAME
  fi
  {
    for nvme in "$(syspath /sys/class/nvme)"/*; do
      [[ -e $nvme ]] || continue
      printf '%s: model=%s firmware=%s\n' "${nvme##*/}" \
        "$([[ -r $nvme/model ]] && tr -d ' \0' <"$nvme/model" 2>/dev/null || true)" \
        "$([[ -r $nvme/firmware_rev ]] && tr -d ' \0' <"$nvme/firmware_rev" 2>/dev/null || true)"
    done
    true
  } | collect_write "$dir/nvme-controllers.txt"

  # --- Displays -----------------------------------------------------------
  {
    for card in "$(syspath /sys/class/drm)"/card*-*; do
      [[ -d $card ]] || continue
      printf '%s: status=%s enabled=%s dpms=%s edid_bytes=%s\n' \
        "${card##*/}" \
        "$([[ -r $card/status ]] && cat -- "$card/status" 2>/dev/null || true)" \
        "$([[ -r $card/enabled ]] && cat -- "$card/enabled" 2>/dev/null || true)" \
        "$([[ -r $card/dpms ]] && cat -- "$card/dpms" 2>/dev/null || true)" \
        "$([[ -r $card/edid ]] && wc -c <"$card/edid" 2>/dev/null || echo 0)"
    done
    echo
    if have_cmd edid-decode; then
      for card in "$(syspath /sys/class/drm)"/card*-*; do
        [[ -r $card/edid && -s $card/edid ]] || continue
        echo "== ${card##*/} =="
        edid-decode -- "$card/edid" 2>&1 || true
      done
    else
      echo "edid-decode not installed; EDID contents not decoded"
    fi
    echo
    for bl in "$(syspath /sys/class/backlight)"/*; do
      [[ -d $bl ]] || continue
      printf 'backlight %s: max=%s current=%s\n' "${bl##*/}" \
        "$([[ -r $bl/max_brightness ]] && cat -- "$bl/max_brightness" 2>/dev/null || true)" \
        "$([[ -r $bl/brightness ]] && cat -- "$bl/brightness" 2>/dev/null || true)"
    done
    true
  } | collect_write "$dir/displays.txt"

  # --- USB-C / Type-C -------------------------------------------------------
  {
    for port in "$(syspath /sys/class/typec)"/port*; do
      [[ -d $port ]] || continue
      printf '%s:\n' "${port##*/}"
      for field in data_role power_role preferred_role vconn_source; do
        if [[ -r $port/$field ]]; then
          printf '  %s = %s\n' "$field" "$(cat -- "$port/$field" 2>/dev/null || true)"
        fi
      done
    done
    echo
    udc_dir=$(syspath /sys/class/udc)
    if [[ -d $udc_dir ]]; then
      if (( is_fixture == 1 )); then
        find "$udc_dir" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort
      else
        ls -l -- "$udc_dir" 2>/dev/null || echo "no UDC controllers"
      fi
    else
      echo "no UDC controllers"
    fi
    echo
    for role in "$(syspath /sys/bus/platform/devices)"/*.usb/*/role; do
      if [[ -r $role ]]; then
        printf '%s = %s\n' "${role#"$RPT_SYSROOT"}" "$(cat -- "$role" 2>/dev/null || true)"
      fi
    done
    true
  } | collect_write "$dir/typec-usb.txt"

  # --- Network --------------------------------------------------------------
  {
    if (( is_fixture == 1 )); then
      echo "fixture mode: host network omitted"
    else
      if have_cmd ip; then
        if (( ${RPT_REDACT:-1} == 1 )); then
          (ip -brief address 2>/dev/null || true) | scrub_ip_brief_stream
        else
          ip -brief address 2>/dev/null || true
        fi
      fi
      echo
      if have_cmd rfkill; then
        rfkill list 2>/dev/null || true
      fi
      echo
      if have_cmd iw; then
        if (( ${RPT_REDACT:-1} == 1 )); then
          (iw dev 2>/dev/null || true) | sed -E 's/SSID .*/SSID [scrubbed]/'
        else
          iw dev 2>/dev/null || true
        fi
      fi
      echo
      if have_cmd nmcli; then
        if (( ${RPT_REDACT:-1} == 1 )); then
          echo "NetworkManager connection profiles (type/state/device; names scrubbed):"
          nmcli -t -f TYPE,STATE,DEVICE connection show 2>/dev/null || true
        else
          echo "NetworkManager connection profiles (names only):"
          nmcli -g NAME connection show 2>/dev/null || true
        fi
      fi
    fi
    true
  } | collect_write "$dir/network.txt"

  # --- Audio ------------------------------------------------------------------
  {
    if (( is_fixture == 1 )); then
      echo "fixture mode: host audio omitted"
    else
      if have_cmd aplay; then
        aplay -l 2>/dev/null || echo "aplay failed"
      else
        echo "aplay unavailable"
      fi
      echo
      if have_cmd pactl; then pactl info 2>/dev/null | sed -n '1,8p' || true; fi
      echo
      if have_cmd pacman; then
        pacman -Q speakersafetyd bankstown asahi-audio alsa-ucm-conf-asahi 2>/dev/null || true
      fi
      if have_cmd pgrep; then
        pgrep -a speakersafetyd 2>/dev/null || echo "speakersafetyd not running"
      fi
    fi
    true
  } | collect_write "$dir/audio.txt"

  # --- DRM render nodes ---------------------------------------------------------
  {
    dri_dir=$(syspath /dev/dri)
    if [[ -d $dri_dir ]]; then
      if (( is_fixture == 1 )); then
        find "$dri_dir" -mindepth 1 -maxdepth 1 -printf '%f\n' 2>/dev/null | sort
      else
        ls -l -- "$dri_dir" 2>/dev/null || echo "no /dev/dri"
      fi
    else
      echo "no /dev/dri"
    fi
    echo
    if (( is_fixture == 0 )) && have_cmd eglinfo; then
      eglinfo -B 2>/dev/null | sed -n '1,40p' || true
    fi
    true
  } | collect_write "$dir/gpu-state.txt"
}

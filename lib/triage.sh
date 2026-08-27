# shellcheck shell=bash
# Triage: one line per subsystem, PASS/INFO/WARN/FAIL/SKIP. Written to
# summary.txt and echoed at the end. This is the first thing a bug reader
# looks at; keep it honest and boring.

run_triage() {
  : >"$RPT_TRIAGE_FILE"
  printf 'omnux-report %s triage\n\n' "$RPT_VERSION" >>"$RPT_TRIAGE_FILE"

  if is_apple_silicon; then
    triage PASS "machine" "$(machine_model)"
  else
    triage FAIL "machine" "no Apple device tree; bundle is from a non-Apple host"
  fi

  if [[ -n $(ls /dev/dri/renderD* 2>/dev/null) ]]; then
    triage INFO "gpu" "render node present: $(ls /dev/dri/renderD* | head -1) (driver state in sysinfo/gpu-state.txt)"
  else
    triage WARN "gpu" "no DRM render node; display is software-rendered or kernel driver missing"
  fi

  if [[ -d $(syspath /sys/class/backlight) ]] && find "$(syspath /sys/class/backlight)" -mindepth 1 -maxdepth 1 | grep -q .; then
    triage PASS "backlight" "backlight class device present"
  else
    triage WARN "backlight" "no backlight device; brightness keys will not work"
  fi

  if ip -o link show 2>/dev/null | grep -qiE 'wlan|wlp'; then
    if rfkill list wifi 2>/dev/null | grep -q 'Soft blocked: yes'; then
      triage WARN "wifi" "interface present but soft-blocked"
    else
      triage PASS "wifi" "interface present"
    fi
  else
    triage WARN "wifi" "no WiFi interface found (firmware may be missing)"
  fi

  if [[ -f /var/lib/omarchy/asahi-quattro-release ]]; then
    triage INFO "omarchy" "release marker present ($(sed -n 's/^tag=//p' /var/lib/omarchy/asahi-quattro-release))"
  else
    triage INFO "omarchy" "not an installed Omarchy system (live environment?)"
  fi

  if [[ -f $(syspath /sys/power/mem_sleep) ]]; then
    triage INFO "sleep" "mem_sleep states: $(cat "$(syspath /sys/power/mem_sleep)")"
  else
    triage WARN "sleep" "/sys/power/mem_sleep absent; suspend unavailable"
  fi

  if pgrep -x speakersafetyd >/dev/null 2>&1; then
    triage PASS "audio-safety" "speakersafetyd running"
  else
    triage WARN "audio-safety" "speakersafetyd not running; speaker protection inactive"
  fi

  if [[ -d $(syspath /proc/device-tree) ]] && find "$(syspath /proc/device-tree)" -iname '*sep*' | grep -q .; then
    triage INFO "sep" "device-tree SEP-related nodes present (see sep/device-tree.txt)"
  else
    triage INFO "sep" "no SEP-named device-tree node found (SEP may be reachable via a mailbox index)"
  fi

  if [[ -n $RPT_SYSROOT ]]; then
    triage SKIP "mode" "fixture run: logs and benchmarks not collected"
  fi
}

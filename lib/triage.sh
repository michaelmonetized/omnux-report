# shellcheck shell=bash
# Triage: one line per subsystem, PASS/INFO/WARN/FAIL/SKIP. Written to
# summary.txt and echoed at the end. This is the first thing a bug reader
# looks at; keep it honest and boring.

run_triage() {
  local is_fixture=0 dri_dir first_render bl_dir omarchy_rel sleep_file dt_dir
  [[ -n ${RPT_SYSROOT:-} ]] && is_fixture=1

  : >"$RPT_TRIAGE_FILE"
  printf 'omnux-report %s triage\n\n' "$RPT_VERSION" >>"$RPT_TRIAGE_FILE"

  if is_apple_silicon; then
    triage PASS "machine" "$(machine_model)"
  else
    triage FAIL "machine" "no Apple device tree; bundle is from a non-Apple host"
  fi

  dri_dir=$(syspath /dev/dri)
  first_render=""
  for r in "$dri_dir"/renderD*; do
    if [[ -e $r ]]; then
      first_render=${r#"$RPT_SYSROOT"}
      break
    fi
  done
  if [[ -n $first_render ]]; then
    triage INFO "gpu" "render node present: $first_render (driver state in sysinfo/gpu-state.txt)"
  else
    triage WARN "gpu" "no DRM render node; display is software-rendered or kernel driver missing"
  fi

  bl_dir=$(syspath /sys/class/backlight)
  if [[ -d $bl_dir ]] && [[ -n $(find "$bl_dir" -mindepth 1 -maxdepth 1 -print -quit 2>/dev/null) ]]; then
    triage PASS "backlight" "backlight class device present"
  else
    triage WARN "backlight" "no backlight device; brightness keys will not work"
  fi

  if (( is_fixture == 1 )); then
    triage SKIP "wifi" "fixture run: host network not probed"
  elif have_cmd ip && ip -o link show 2>/dev/null | grep -qiE 'wlan|wlp'; then
    if have_cmd rfkill && rfkill list wifi 2>/dev/null | grep -q 'Soft blocked: yes'; then
      triage WARN "wifi" "interface present but soft-blocked"
    else
      triage PASS "wifi" "interface present"
    fi
  else
    triage WARN "wifi" "no WiFi interface found (firmware may be missing)"
  fi

  omarchy_rel=$(syspath /var/lib/omarchy/asahi-quattro-release)
  if [[ -r $omarchy_rel ]]; then
    triage INFO "omarchy" "release marker present ($(sed -n 's/^tag=//p' -- "$omarchy_rel"))"
  else
    triage INFO "omarchy" "not an installed Omarchy system (live environment?)"
  fi

  sleep_file=$(syspath /sys/power/mem_sleep)
  if [[ -r $sleep_file ]]; then
    triage INFO "sleep" "mem_sleep states: $(cat -- "$sleep_file")"
  else
    triage WARN "sleep" "/sys/power/mem_sleep absent; suspend unavailable"
  fi

  if (( is_fixture == 1 )); then
    triage SKIP "audio-safety" "fixture run: host processes not probed"
  elif have_cmd pgrep && pgrep -x speakersafetyd >/dev/null 2>&1; then
    triage PASS "audio-safety" "speakersafetyd running"
  else
    triage WARN "audio-safety" "speakersafetyd not running; speaker protection inactive"
  fi

  dt_dir=$(syspath /proc/device-tree)
  if [[ -d $dt_dir ]] && [[ -n $(find "$dt_dir" -mindepth 1 -iname '*sep*' -print -quit 2>/dev/null) ]]; then
    triage INFO "sep" "device-tree SEP-related nodes present (see sep/device-tree.txt)"
  else
    triage INFO "sep" "no SEP-named device-tree node found (SEP may be reachable via a mailbox index)"
  fi

  if (( is_fixture == 1 )); then
    triage SKIP "mode" "fixture run: host logs and host-only probes skipped"
  fi
}

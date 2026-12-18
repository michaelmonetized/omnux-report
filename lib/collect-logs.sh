# shellcheck shell=bash
# Log collection: severity views for quick triage, with full export opt-in.
#
# RPT_LOG_LEVELS: comma/space list from "full,error,warning,boot,previous"
# (default: error,warning,boot,previous).

parse_log_levels() {
  local raw=${1:-error,warning,boot,previous}
  local level
  local -a parsed=()
  local -a raw_items=()
  IFS=$', \t' read -r -a raw_items <<< "$raw"
  for level in "${raw_items[@]}"; do
    [[ -n $level ]] || continue
    case "$level" in
      full|error|warning|boot|previous)
        parsed+=("$level")
        ;;
      *)
        say "warning: ignoring unknown log level '$level'"
        ;;
    esac
  done
  printf '%s\n' "${parsed[@]+"${parsed[@]}"}"
}

collect_logs() {
  local levels=${RPT_LOG_LEVELS:-error,warning,boot,previous}
  local level
  local -a valid_levels=()
  mapfile -t valid_levels < <(parse_log_levels "$levels")

  if [[ -n ${RPT_SYSROOT:-} ]]; then
    note_skip logs/journal-full.txt "fixture mode: no host journal"
    return 0
  fi

  if ! have_cmd journalctl; then
    note_skip logs/journal-full.txt "journalctl unavailable"
  else
    for level in "${valid_levels[@]+"${valid_levels[@]}"}"; do
      [[ -n $level ]] || continue
      case "$level" in
        full)
          collect_file logs/journal-full.txt \
            journalctl --no-pager --output=short-precise
          ;;
        error)
          collect_file logs/journal-error.txt \
            journalctl --no-pager --priority=err..alert
          ;;
        warning)
          collect_file logs/journal-warning.txt \
            journalctl --no-pager --priority=warning
          ;;
        boot)
          collect_file logs/journal-current-boot.txt \
            journalctl --no-pager --boot --output=short-precise
          ;;
        previous)
          if journalctl --no-pager --boot=-1 --lines=1 >/dev/null 2>&1; then
            collect_file logs/journal-previous-boot.txt \
              journalctl --no-pager --boot=-1 --output=short-precise
          else
            note_skip logs/journal-previous-boot.txt "no previous boot in journal"
          fi
          ;;
      esac
    done
  fi

  if have_cmd dmesg; then
    collect_file logs/dmesg.txt dmesg
  else
    local kmsg
    kmsg=$(syspath /dev/kmsg)
    if [[ -r $kmsg ]]; then
      mkdir -p -- "$RPT_BUNDLE/logs"
      if have_cmd timeout; then
        timeout 2 dd if="$kmsg" iflag=nonblock bs=4096 >"$RPT_BUNDLE/logs/dmesg.txt" 2>/dev/null || true
      else
        dd if="$kmsg" iflag=nonblock bs=4096 >"$RPT_BUNDLE/logs/dmesg.txt" 2>/dev/null || true
      fi
      if [[ ! -s "$RPT_BUNDLE/logs/dmesg.txt" ]]; then
        rm -f -- "$RPT_BUNDLE/logs/dmesg.txt"
        note_skip logs/dmesg.txt "dmesg unavailable and /dev/kmsg empty or unreadable"
      fi
    else
      note_skip logs/dmesg.txt "dmesg unavailable and /dev/kmsg unreadable"
    fi
  fi
}

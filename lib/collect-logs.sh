# shellcheck shell=bash
# Log collection: everything by default, severity views for quick triage.
#
# RPT_LOG_LEVELS: subset of "full,error,warning,boot,previous" (default: all).

# Default view: this boot, the previous one, and the interesting severities.
# All-history export stays opt-in via --logs full: on long-lived installs it
# reaches hundreds of megabytes and no bug reader wants that.
collect_logs() {
  local levels=${RPT_LOG_LEVELS:-error warning boot previous}
  local level

  if [[ -n $RPT_SYSROOT ]]; then
    note_skip logs/journal-full.txt "fixture mode: no host journal"
    return 0
  fi

  if ! have_cmd journalctl; then
    note_skip logs/journal-full.txt "journalctl unavailable"
  else
    for level in $levels; do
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
          if journalctl --list-boots 2>/dev/null | grep -q '\-1 '; then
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
    collect_write logs/dmesg.txt </dev/null
    cat "$(syspath /dev/kmsg)" >"$RPT_BUNDLE/logs/dmesg.txt" 2>/dev/null ||
      note_skip logs/dmesg.txt "dmesg unavailable and /dev/kmsg unreadable"
  fi
}

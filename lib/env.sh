# shellcheck shell=bash
# Shared helpers for omnux-report collectors. Sourced, not executed.
#
# Collectors write plain-text files into $RPT_BUNDLE via collect_file /
# collect_write. Every collector must tolerate missing tools and missing
# paths: a bundle with SKIPPED notes is always better than a crashed run.

# Referenced by bin/omnux-report and lib/triage.sh after sourcing.
# shellcheck disable=SC2034
RPT_VERSION="0.1.0"
RPT_SYSROOT="${RPT_SYSROOT:-}"

RPT_BUNDLE=${RPT_BUNDLE:-}
RPT_TRIAGE_FILE="${RPT_BUNDLE:-/nonexistent}/summary.txt"

say() { printf '%s\n' "$*" >&2; }
die() { say "omnux-report: error: $*"; exit 1; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Read a sysfs/procfs path honoring the fixture root.
syspath() { printf '%s%s' "$RPT_SYSROOT" "$1"; }

collect_write() {
  # collect_write <relpath>  (content on stdin)
  [[ -n $RPT_BUNDLE ]] || die "collect_write called outside a report run"
  local dest="$RPT_BUNDLE/$1"
  mkdir -p "$(dirname "$dest")"
  cat >"$dest"
}

collect_file() {
  # collect_file <relpath> <command...>
  local dest="$RPT_BUNDLE/$1"
  shift
  mkdir -p "$(dirname "$dest")"
  if "$@" >"$dest" 2>"$dest.err"; then
    [[ -s $dest ]] || { printf 'empty output\n' >"$dest"; }
    rm -f "$dest.err"
  else
    {
      printf 'command failed: %s\n' "$*"
      cat "$dest.err" 2>/dev/null
    } >"$dest"
    rm -f "$dest.err"
  fi
}

note_skip() {
  # note_skip <relpath> <reason>  (path flattened into skipped/)
  local flat=${1//\//-}
  printf 'SKIPPED: %s\n' "$2" | collect_write "skipped/$flat"
}

triage() {
  # triage <PASS|INFO|WARN|FAIL|SKIP> <subsystem> <detail>
  printf '%-4s %-12s %s\n' "$1" "$2" "$3" >>"$RPT_TRIAGE_FILE"
}

machine_model() {
  local model=""
  if [[ -r $(syspath /proc/device-tree/model) ]]; then
    model=$(tr -d '\0' <"$(syspath /proc/device-tree/model)")
  fi
  printf '%s' "$model"
}

is_apple_silicon() {
  grep -aq 'apple,' <"$(syspath /proc/device-tree/compatible)" 2>/dev/null
}

# Cap any collected file so a pathological journal cannot produce a bundle
# nobody can download. Keeps the tail (most recent lines) which is what
# matters for triage.
RPT_MAX_FILE_BYTES=$((50 * 1024 * 1024))

cap_large_files() {
  local file size
  while IFS= read -r file; do
    size=$(wc -c <"$file")
    (( size <= RPT_MAX_FILE_BYTES )) && continue
    {
      printf 'TRUNCATED: was %s bytes; kept last %s bytes\n' "$size" "$RPT_MAX_FILE_BYTES"
      tail -c "$RPT_MAX_FILE_BYTES" "$file"
    } >"$file.tmp" && mv "$file.tmp" "$file"
  done < <(find "$RPT_BUNDLE" -type f -size +"${RPT_MAX_FILE_BYTES}c")
}

bundle_name() {
  local model date_stamp
  model=$(machine_model)
  # Keep letters and digits, collapse everything else to single dashes.
  model=$(printf '%s' "$model" | sed -E 's/[^A-Za-z0-9]+/-/g; s/^-+//; s/-+$//')
  date_stamp=$(date +%Y%m%d-%H%M%S)
  printf 'omnux-report-%s-%s' "${model:-unknown}" "$date_stamp"
}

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
RPT_REDACT="${RPT_REDACT:-1}"
RPT_WORK_DIR="${RPT_WORK_DIR:-}"

RPT_BUNDLE=${RPT_BUNDLE:-}
RPT_TRIAGE_FILE="${RPT_BUNDLE:-/nonexistent}/summary.txt"

say() { printf '%s\n' "$*" >&2; }
die() { say "omnux-report: error: $*"; exit 1; }

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Read a sysfs/procfs path honoring the fixture root.
syspath() { printf '%s%s' "$RPT_SYSROOT" "$1"; }

validate_relpath() {
  local rel=${1:-}
  [[ -n $rel ]] || die "empty bundle relative path"
  [[ $rel != /* ]] || die "bundle path must be relative: $rel"
  [[ $rel != */ ]] || die "bundle path must not end with '/': $rel"
  [[ $rel != "." ]] || die "invalid bundle relative path: $rel"
  [[ "/$rel/" != */../* && "/$rel/" != */./* ]] || die "unsafe bundle relative path: $rel"
}

collect_write() {
  # collect_write <relpath>  (content on stdin)
  [[ -n ${RPT_BUNDLE:-} ]] || die "collect_write called outside a report run"
  validate_relpath "${1:-}"
  local dest="$RPT_BUNDLE/$1"
  mkdir -p -- "$(dirname -- "$dest")"
  cat >"$dest"
}

collect_file() {
  # collect_file <relpath> <command...>
  [[ -n ${RPT_BUNDLE:-} ]] || die "collect_file called outside a report run"
  (( $# >= 2 )) || die "collect_file requires <relpath> and <command...>"
  validate_relpath "$1"
  local dest="$RPT_BUNDLE/$1"
  shift
  mkdir -p -- "$(dirname -- "$dest")"
  if "$@" >"$dest" 2>"$dest.err"; then
    [[ -s $dest ]] || { printf 'empty output\n' >"$dest"; }
    rm -f -- "$dest.err"
  else
    {
      printf 'command failed: %s\n' "$*"
      cat -- "$dest.err" 2>/dev/null || true
    } >"$dest"
    rm -f -- "$dest.err"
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
  local model="" p
  p=$(syspath /proc/device-tree/model)
  if [[ -r $p ]]; then
    model=$(tr -d '\0' <"$p")
  fi
  printf '%s' "$model"
}

is_apple_silicon() {
  local p
  p=$(syspath /proc/device-tree/compatible)
  [[ -r $p ]] && grep -aq 'apple,' -- "$p" 2>/dev/null
}

# Cap any collected file so a pathological journal cannot produce a bundle
# nobody can download. Keeps the tail (most recent lines) which is what
# matters for triage, and drops a potentially mid-line-sliced first line so
# secret key prefixes cannot be severed before redaction.
RPT_MAX_FILE_BYTES="${RPT_MAX_FILE_BYTES:-$((50 * 1024 * 1024))}"
[[ $RPT_MAX_FILE_BYTES =~ ^[1-9][0-9]*$ ]] || die "RPT_MAX_FILE_BYTES must be a positive integer (got '$RPT_MAX_FILE_BYTES')"

cap_large_files() {
  local file size header header_len keep tmp tmp_tail tmp_base tail_lines
  local -a oversized=()
  mapfile -d '' oversized < <(find "$RPT_BUNDLE" -type f -size +"${RPT_MAX_FILE_BYTES}c" -print0)
  for file in "${oversized[@]}"; do
    size=$(wc -c <"$file")
    (( size <= RPT_MAX_FILE_BYTES )) && continue

    header=$(printf 'TRUNCATED: was %s bytes; kept last <=%s bytes' "$size" "$RPT_MAX_FILE_BYTES")
    header="${header}"$'\n'
    header_len=$(LC_ALL=C printf '%s' "$header" | wc -c)
    keep=$((RPT_MAX_FILE_BYTES - header_len))
    (( keep > 0 )) || keep=0

    tmp_base="${RPT_WORK_DIR:-$(dirname -- "$file")}"
    tmp=$(mktemp "$tmp_base/.cap.XXXXXXXX")
    tmp_tail=$(mktemp "$tmp_base/.cap-tail.XXXXXXXX")

    if (( keep > 0 )); then
      if ! tail -c "$keep" -- "$file" >"$tmp_tail"; then
        rm -f -- "$tmp" "$tmp_tail"
        return 1
      fi
    else
      : >"$tmp_tail"
    fi

    if ! {
      if (( header_len <= RPT_MAX_FILE_BYTES )); then
        printf '%s' "$header"
      else
        printf '%s' "$header" | head -c "$RPT_MAX_FILE_BYTES"
      fi
      if (( keep > 0 )); then
        tail_lines=$(wc -l <"$tmp_tail")
        if (( tail_lines > 0 )); then
          tail -n +2 -- "$tmp_tail"
        fi
      fi
    } >"$tmp"; then
      rm -f -- "$tmp" "$tmp_tail"
      return 1
    fi

    rm -f -- "$tmp_tail"
    mv -f -- "$tmp" "$file"
  done
}

bundle_name() {
  local model date_stamp
  model=$(machine_model)
  # Keep letters and digits, collapse everything else to single dashes.
  model=$(printf '%s' "$model" | sed -E 's/[^A-Za-z0-9]+/-/g; s/^-+//; s/-+$//')
  date_stamp=$(date +%Y%m%d-%H%M%S)
  printf 'omnux-report-%s-%s' "${model:-unknown}" "$date_stamp"
}

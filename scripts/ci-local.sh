#!/usr/bin/env bash
# Fail-closed, offline, OOM-safe local CI verification suite for omnux-report.
#
# Recommended invocation via fleet-ci:
#   FLEET_CI_STRICT=1 ~/Projects/fleet-ci/run-ci.sh --no-pull <repo>
set -euo pipefail

unset CDPATH GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR \
  GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX \
  DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS \
  GITLEAKS_CONFIG GITLEAKS_CONFIG_TOML

while IFS= read -r _env_var; do
  case "$_env_var" in
    RPT_*) unset "$_env_var" ;;
  esac
done < <(compgen -e)

usage() {
  cat <<'USAGE'
Usage: scripts/ci-local.sh [options]

Run the offline, hermetic, fail-closed local CI suite for omnux-report:
  1. Standing-rules & repo hygiene (zero symlinks, zero junk/.env files,
     zero AUR helpers, zero hardcoded workstation paths, zero gitleaks bypasses)
  2. Bash syntax checks (bin/omnux-report, lib/*.sh, test/*.sh, scripts/*.sh)
     + shellcheck when installed
  3. Offline hermetic fixture & redaction test suite (test/fixture-test.sh)
  4. Fail-closed gitleaks secret scan (full git history + staged superproject files)

Options:
  --strict        Enforce strict mode (default behavior; kept for fleet uniformity)
  -h, --help      Show this help and exit

Environment overrides:
  FLEET_CI_REPO_DIR              Override target repository root (non-symlink)
  FLEET_CI_STRICT=1              Equivalent to --strict
  FLEET_CI_REQUIRE_SHELLCHECK=1  Fail closed if shellcheck is not installed
USAGE
}

die() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 1
}

die_usage() {
  printf 'ERROR [ci-local]: %s\n' "$*" >&2
  exit 2
}

canon_dir() {
  local d="$1"
  while [[ "$d" != "/" && "$d" == */ ]]; do
    d="${d%/}"
  done
  [[ -n "$d" && ! -L "$d" && -d "$d" ]] || return 1
  (cd -P -- "$d" && pwd -P)
}

bootstrap_path() {
  local new_path="" entry
  local -a preferred=(
    "$HOME/.local/bin"
    "$HOME/.cargo/bin"
  )
  for entry in "${preferred[@]}"; do
    if [[ -d "$entry" ]]; then
      case ":${new_path}:" in
        *":$entry:"*) ;;
        *) new_path="${new_path:+$new_path:}$entry" ;;
      esac
    fi
  done
  local -a old_entries=()
  IFS=':' read -r -a old_entries <<< "${PATH:-}"
  for entry in "${old_entries[@]}"; do
    [[ -n "$entry" ]] || continue
    case ":${new_path}:" in
      *":$entry:"*) ;;
      *) new_path="${new_path:+$new_path:}$entry" ;;
    esac
  done
  export PATH="$new_path"
}

STRICT=0
REQ_SHELLCHECK=0
[[ "${FLEET_CI_STRICT:-0}" == "1" ]] && STRICT=1
[[ "${FLEET_CI_REQUIRE_SHELLCHECK:-0}" == "1" ]] && REQ_SHELLCHECK=1

while (( $# > 0 )); do
  case "$1" in
    --strict) STRICT=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die_usage "Unknown option: $1 (use --help for usage)" ;;
  esac
done

bootstrap_path

SCRIPT_SOURCE="${BASH_SOURCE[0]}"
[[ -f "$SCRIPT_SOURCE" && ! -L "$SCRIPT_SOURCE" ]] || die "Refusing missing or symlinked script: $SCRIPT_SOURCE"
SCRIPT_DIR="$(canon_dir "$(dirname -- "$SCRIPT_SOURCE")")" || die "Unable to resolve script directory"

if [[ -n "${FLEET_CI_REPO_DIR:-}" ]]; then
  REPO_DIR="$(canon_dir "$FLEET_CI_REPO_DIR")" || die "FLEET_CI_REPO_DIR must be an existing non-symlink directory: $FLEET_CI_REPO_DIR"
else
  REPO_DIR="$(canon_dir "$SCRIPT_DIR/..")" || die "Unable to resolve repository root"
fi

cd -- "$REPO_DIR"

for tool in bash git find awk sed grep tar sha256sum gitleaks; do
  command -v "$tool" >/dev/null 2>&1 || die "Required tool not found on PATH: $tool"
done

git_top="$(git rev-parse --show-toplevel 2>/dev/null || true)"
[[ -n "$git_top" ]] || die "Fail-closed: $REPO_DIR is not a git repository"
canon_top="$(canon_dir "$git_top")" || die "Unable to canonicalize git toplevel"
[[ "$canon_top" == "$REPO_DIR" ]] || die "Fail-closed: git toplevel '$canon_top' does not match REPO_DIR '$REPO_DIR'"

# Disk-backed private CI_WORK; never delete caller's TMPDIR (fleet-ci stores FIFO/sentinel there).
BASE_TMP=""
if [[ -n "${TMPDIR:-}" ]]; then
  cand_tmp="$TMPDIR"
  while [[ "$cand_tmp" != "/" && "$cand_tmp" == */ ]]; do cand_tmp="${cand_tmp%/}"; done
  if [[ -d "$cand_tmp" && ! -L "$cand_tmp" && -w "$cand_tmp" ]]; then
    BASE_TMP="$(canon_dir "$cand_tmp")"
  fi
fi
if [[ -z "$BASE_TMP" && -n "${HOME:-}" ]]; then
  cand_cache="$HOME/.cache/fleet-ci/work"
  if [[ -d "$cand_cache" && ! -L "$cand_cache" && -w "$cand_cache" ]]; then
    BASE_TMP="$(canon_dir "$cand_cache")"
  fi
fi
[[ -n "$BASE_TMP" ]] || BASE_TMP="/tmp"

CI_WORK=""
CLEANUP_DONE=0
cleanup() {
  local rc=$?
  if (( CLEANUP_DONE == 1 )); then return "$rc"; fi
  CLEANUP_DONE=1
  set +e
  [[ -n "${CI_WORK:-}" && -d "$CI_WORK" ]] && rm -rf -- "$CI_WORK"
  return "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

old_umask="$(umask)"
umask 077
CI_WORK="$(mktemp -d "$BASE_TMP/omnux-report-ci.XXXXXX")"
mkdir -p -m 700 -- "$CI_WORK/tmp" "$CI_WORK/wt-scan" "$CI_WORK/home"
EMPTY_IGNORE="$CI_WORK/empty.gitleaksignore"
: > "$EMPTY_IGNORE"
umask "$old_umask"

export TMPDIR="$CI_WORK/tmp"
export TMP="$CI_WORK/tmp"
export TEMP="$CI_WORK/tmp"

stages_run=0
run_stage() {
  local label="$1"
  shift
  local start_s="$SECONDS"
  printf '\n=== [ci-local] %s ===\n' "$label"
  "$@"
  local elapsed=$((SECONDS - start_s))
  stages_run=$((stages_run + 1))
  printf -- '--- [ci-local] %s OK (%ds) ---\n' "$label" "$elapsed"
}

collect_repo_files() {
  local out_nul="$1"
  : > "$out_nul"
  git ls-files -z --cached --others --exclude-standard > "$out_nul"
}

stage_hygiene() {
  local links junk overrides
  links="$(find . -path './.git' -prune -o -type l -print)"
  [[ -z "$links" ]] || { printf 'Symlinks forbidden:\n%s\n' "$links" >&2; return 1; }

  junk="$(find . -path './.git' -prune -o \( \
    -name '.DS_Store' -o -name 'Thumbs.db' -o -name '*.swp' -o -name '*.bak' \
    -o -name '.env' -o -name '.env.*' -o -name '*.env' -o -name '*.env.*' \
  \) -print)"
  [[ -z "$junk" ]] || { printf 'Disallowed junk/env files found:\n%s\n' "$junk" >&2; return 1; }

  overrides="$(find . -path './.git' -prune -o \( \
    -name '.gitleaks.toml' -o -name '.gitleaksignore' -o -name 'gitleaks.toml' \
  \) -print)"
  [[ -z "$overrides" ]] || { printf 'Disallowed gitleaks override files:\n%s\n' "$overrides" >&2; return 1; }

  local files_nul="$CI_WORK/files.nul"
  collect_repo_files "$files_nul"

  local allow_needle="gitleaks"":allow"
  local aur_re='(^|[^[:alnum:]_])([y]ay|[p]aru|[m]akepkg|[P]KGBUILD|[a]ur\.archlinux\.org)([^[:alnum:]_]|$)'
  local path_re='([/]Users[/]|[/]home[/])[A-Za-z0-9._-]+'
  local rel bad=0

  while IFS= read -r -d '' rel; do
    [[ -f "$rel" && ! -L "$rel" ]] || continue
    if grep -qF -- "$allow_needle" "$rel"; then
      printf 'Disallowed inline gitleaks allow marker in: %s\n' "$rel" >&2
      bad=1
    fi
    if grep -Eq -- "$aur_re" "$rel"; then
      printf 'Disallowed AUR/packaging helper reference in: %s\n' "$rel" >&2
      bad=1
    fi
    if grep -Eq -- "$path_re" "$rel"; then
      printf 'Disallowed hardcoded workstation path in: %s\n' "$rel" >&2
      bad=1
    fi
  done < "$files_nul"

  (( bad == 0 )) || return 1
  printf 'Standing-rules hygiene clean (zero symlinks, junk/.env, AUR refs, workstation paths, or gitleaks bypasses).\n'
}
run_stage "standing-rules & hygiene" stage_hygiene

stage_bash_syntax() {
  local files_nul="$CI_WORK/files.nul"
  collect_repo_files "$files_nul"
  local -a sh_files=()
  local rel first
  while IFS= read -r -d '' rel; do
    [[ -f "$rel" && ! -L "$rel" ]] || continue
    if [[ "$rel" == *.sh ]]; then
      sh_files+=("$rel")
    else
      IFS= read -r first < "$rel" || first=""
      if [[ "$first" == '#!'*bash* || "$first" == '#!'*'/sh'* ]]; then
        sh_files+=("$rel")
      fi
    fi
  done < "$files_nul"

  (( ${#sh_files[@]} > 0 )) || die "No shell scripts discovered"
  [[ -x bin/omnux-report ]] || die "bin/omnux-report must be executable"

  local f
  for f in "${sh_files[@]}"; do
    printf 'bash -n -- %s\n' "$f"
    bash -n -- "$f"
  done

  if command -v shellcheck >/dev/null 2>&1; then
    printf 'shellcheck -- %s\n' "${sh_files[*]}"
    shellcheck -- "${sh_files[@]}"
  elif (( REQ_SHELLCHECK == 1 )); then
    die "shellcheck not installed (required by FLEET_CI_REQUIRE_SHELLCHECK=1)"
  else
    printf 'SKIP: shellcheck not installed (set FLEET_CI_REQUIRE_SHELLCHECK=1 to require)\n'
  fi
}
run_stage "bash syntax checks" stage_bash_syntax

stage_tests() {
  HOME="$CI_WORK/home" TMPDIR="$CI_WORK/tmp" bash -- "$REPO_DIR/test/fixture-test.sh"
}
run_stage "offline hermetic fixture & redaction tests" stage_tests

stage_gitleaks() {
  git rev-parse --verify HEAD >/dev/null 2>&1 || die "Fail-closed: HEAD commit missing"

  printf 'gitleaks git scan (full history, redacted, no allowlist)...\n'
  env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
    gitleaks git --redact --no-banner --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE"

  local files_nul="$CI_WORK/files.nul"
  collect_repo_files "$files_nul"
  local copied=0 rel parent
  while IFS= read -r -d '' rel; do
    [[ -f "$rel" && ! -L "$rel" ]] || continue
    parent="$(dirname -- "$rel")"
    mkdir -p -- "$CI_WORK/wt-scan/$parent"
    cp -P -- "./$rel" "$CI_WORK/wt-scan/$rel"
    copied=$((copied + 1))
  done < "$files_nul"
  (( copied > 0 )) || die "No superproject files staged for gitleaks dir scan"

  printf 'gitleaks dir scan (%d superproject files, redacted, no allowlist)...\n' "$copied"
  env -u GITLEAKS_CONFIG -u GITLEAKS_CONFIG_TOML TMPDIR="$CI_WORK/tmp" \
    gitleaks dir --redact --no-banner --ignore-gitleaks-allow --gitleaks-ignore-path "$EMPTY_IGNORE" \
    -- "$CI_WORK/wt-scan"
}
run_stage "fail-closed gitleaks secret scan" stage_gitleaks

printf '\n[ci-local] ALL STAGES PASSED (%d stages, strict=%d)\n' "$stages_run" "$STRICT"

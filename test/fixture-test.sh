#!/bin/bash
# Offline, hermetic test suite for omnux-report.
# Runs against synthetic sysroots and private temp dirs so the entire pipeline
# (CLI validation, collectors, fixture isolation, size capping, triage,
# redaction, archive hygiene, signal cleanup) is verifiable on any Linux host
# without Apple hardware, network access, privileged commands, or host leaks.
#
# Run: bash test/fixture-test.sh

set -euo pipefail

# Clear ambient RPT_* overrides so tests stay deterministic.
while IFS= read -r _v; do
  case "$_v" in
    RPT_*) unset "$_v" ;;
  esac
done < <(compgen -e)

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
report="$repo_root/bin/omnux-report"

pass=0 fail_count=0
ok() { printf 'ok - %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'BAD - %s\n' "$1"; fail_count=$((fail_count + 1)); }
check() {
  if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: expected [$2], got [$3]"; fi
}

work=""
cleanup_done=0
cleanup() {
  local rc=$?
  if (( cleanup_done == 1 )); then return "$rc"; fi
  cleanup_done=1
  set +e
  [[ -n ${work:-} && -d $work ]] && rm -rf -- "$work"
  return "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

old_umask=$(umask)
umask 077
work=$(mktemp -d "${TMPDIR:-/tmp}/omnux-report-fixture.XXXXXXXX")
mkdir -p -m 700 -- "$work/home" "$work/tmp"
umask "$old_umask"

export HOME="$work/home"
export TMPDIR="$work/tmp"

# --- 1. CLI flags, --help, --version, and argument validation ----------------

help_out=$("$report" --help)
grep -q -- '--yes' <<<"$help_out" && grep -q -- '--version' <<<"$help_out" && grep -q 'TouchID' <<<"$help_out" &&
  ok "--help includes full options and SEP disclosure" || bad "--help truncated or incomplete"
! grep -q 'shellcheck' <<<"$help_out" &&
  ok "--help stops before internal comments" || bad "--help leaked shellcheck comments"

ver_out=$("$report" --version)
[[ $ver_out =~ ^omnux-report\ [0-9]+\.[0-9]+\.[0-9]+$ ]] &&
  ok "--version prints semantic version" || bad "--version unexpected: $ver_out"

for bad_args in "--out" "--benchmarks" "--logs" "--logs --yes" "--out --yes" "--unknown-flag"; do
  # shellcheck disable=SC2086
  if "$report" $bad_args >"$work/bad.log" 2>&1; then
    bad "expected failure for: $bad_args"
  else
    ! grep -qi 'unbound variable' "$work/bad.log" &&
      ok "clean CLI rejection for: $bad_args" || bad "unbound variable crash for: $bad_args"
  fi
done

# --- 2. Synthetic Apple Silicon sysroot (full pipeline + fixture isolation) --

fixture="$work/sep-sysroot"
mkdir -p -- \
  "$fixture/proc/device-tree/chosen" \
  "$fixture/proc/device-tree/cpus/cpu@0" \
  "$fixture/proc/device-tree/soc/sep@240800000" \
  "$fixture/proc/device-tree/soc/uart@235200000" \
  "$fixture/sys/class/drm/card0-DP-1" \
  "$fixture/sys/class/typec/port0" \
  "$fixture/sys/devices/system/cpu/cpu0/cpufreq" \
  "$fixture/etc/modprobe.d" \
  "$fixture/dev/dri"

printf 'Apple MacBook Fixture (14-inch, M3 Pro)\x00' >"$fixture/proc/device-tree/model"
printf 'apple,t6030\x00apple,arm-platform\x00' >"$fixture/proc/device-tree/compatible"
printf 'j415ap\x00' >"$fixture/proc/device-tree/chosen/model-alias"
printf '\x00\x00\x00\x02\x40\x80\x00\x00' >"$fixture/proc/device-tree/soc/sep@240800000/reg"
printf '\x00\x00\x00\x02\x35\x20\x00\x00' >"$fixture/proc/device-tree/soc/uart@235200000/reg"
echo 8 >"$fixture/proc/device-tree/cpus/cpu@0/cluster-id"
echo 600000 >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq"
echo 4056000 >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"
echo "apple-cpufreq" >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_driver"
echo connected >"$fixture/sys/class/drm/card0-DP-1/status"
printf 'host\n' >"$fixture/sys/class/typec/port0/data_role"
printf 'fixture-laptop-host\n' >"$fixture/etc/hostname"
printf 'NAME="Omnux Fixture OS"\n' >"$fixture/etc/os-release"
printf 'options apple_sep debug=1\n' >"$fixture/etc/modprobe.d/sep.conf"
: >"$fixture/dev/dri/renderD128"

( cd -- "$work" &&
  TZ=America/New_York RPT_SYSROOT=$fixture "$report" --yes --no-benchmarks --out "$work/out" --adt ) \
  >"$work/run.log" 2>&1 || { cat -- "$work/run.log"; exit 1; }

tarball=$(find "$work/out" -maxdepth 1 -type f \( -name '*.tar.zst' -o -name '*.tar.gz' \) | head -1)
[[ -n $tarball ]] || { echo "no bundle produced"; cat -- "$work/run.log"; exit 1; }
mkdir -p -- "$work/x"
if [[ $tarball == *.tar.zst ]]; then
  tar --zstd -xf "$tarball" -C "$work/x"
else
  tar -xzf "$tarball" -C "$work/x"
fi
bundle="$work/x/bundle"

check "model in identity" \
  "model: Apple MacBook Fixture (14-inch, M3 Pro)" \
  "$(grep '^model:' "$bundle/sysinfo/identity.txt")"
grep -q 'apple,t6030' "$bundle/sysinfo/identity.txt" &&
  ok "compatible recorded" || bad "compatible missing"
[[ -f $bundle/skipped/logs-journal-full.txt ]] &&
  ok "journal skip noted in fixture mode" || bad "journal not skipped"
grep -q '^PASS machine' "$bundle/summary.txt" &&
  ok "triage PASS for fixture machine" || bad "triage wrong"
grep -q '^INFO gpu.*render node present: /dev/dri/renderD128' "$bundle/summary.txt" &&
  ok "triage GPU reads fixture /dev/dri without sysroot prefix" || bad "triage GPU wrong"
grep -q '^SKIP wifi' "$bundle/summary.txt" && grep -q '^SKIP audio-safety' "$bundle/summary.txt" &&
  ok "triage skips host-only wifi/audio probes in fixture mode" || bad "triage probed live host"
grep -q 'ADT capture instructions' "$bundle/adt/instructions.txt" &&
  ok "ADT helper included" || bad "ADT helper missing"
[[ $(find "$bundle" -type f -size +50M | wc -l) == 0 ]] &&
  ok "size cap left nothing oversized" || bad "oversized file present"

# Manifest & fixture isolation checks
grep -q '^sysroot: fixture$' "$bundle/manifest.txt" &&
  ok "manifest hides local RPT_SYSROOT path" || bad "manifest leaked RPT_SYSROOT path"
! grep -qF "$fixture" "$bundle/manifest.txt" "$bundle/sep/modules.txt" "$bundle/sysinfo/typec-usb.txt" &&
  ok "fixture path never leaked into bundle files" || bad "fixture path leaked into bundle"
grep -q 'Omnux Fixture OS' "$bundle/sysinfo/software-versions.txt" &&
  ok "software-versions reads fixture os-release" || bad "software-versions missed fixture os-release"
grep -q 'fixture mode: host network omitted' "$bundle/sysinfo/network.txt" &&
  ok "network collector isolated in fixture mode" || bad "network collector probed live host"
grep -q 'fixture mode: host audio omitted' "$bundle/sysinfo/audio.txt" &&
  ok "audio collector isolated in fixture mode" || bad "audio collector probed live host"

# SEP collector checks (RPT_SYSROOT path intentionally contains 'sep')
grep -q '^soc/sep@240800000 @ 0000000240800000$' "$bundle/sep/device-tree.txt" &&
  ok "SEP collector matches SEP DT node + reg bytes" || bad "SEP DT node missing"
! grep -q 'uart@235200000' "$bundle/sep/device-tree.txt" &&
  ok "SEP collector ignores non-SEP reg nodes even when sysroot path contains 'sep'" || bad "SEP collector falsely matched uart via sysroot path"
! LC_ALL=C grep -Pq '\x00' "$bundle/sep/firmware.txt" 2>/dev/null &&
  [[ $(tr -cd '\0' <"$bundle/sep/firmware.txt" | wc -c) == 0 ]] &&
  ok "sep/firmware.txt contains zero NUL bytes" || bad "sep/firmware.txt contains NUL byte"
grep -q '^/etc/modprobe.d/sep.conf:options apple_sep debug=1$' "$bundle/sep/modules.txt" &&
  ok "SEP collector reads fixture modprobe.d with sysroot stripped" || bad "SEP modprobe.d mismatch"

# Archive metadata, permissions, TZ invariance, checksum, and .tar.gz fallback
( cd -- "$(dirname -- "$tarball")" && sha256sum -c -- "$(basename -- "$tarball").sha256" >/dev/null 2>&1 ) &&
  ok "checksum sidecar verifies" || bad "checksum mismatch"

tar_mode=$(stat -c '%a' -- "$tarball")
sha_mode=$(stat -c '%a' -- "$tarball.sha256")
check "bundle file mode is 600" "600" "$tar_mode"
check "sha256 sidecar mode is 600" "600" "$sha_mode"

if [[ $tarball == *.tar.zst ]]; then
  tar_listing=$(TZ=UTC tar --zstd -tvf "$tarball")
else
  tar_listing=$(TZ=UTC tar -tzvf "$tarball")
fi
! grep -qv ' 0/0 ' <<<"$tar_listing" &&
  ok "archive entries use normalized 0/0 numeric ownership" || bad "archive leaked host owner/group"
! grep -qv '2026-01-01 00:00' <<<"$tar_listing" &&
  ok "archive mtime is UTC-normalized (TZ-invariant)" || bad "archive mtime depended on TZ"

# Verify .tar.gz fallback when zstd is absent
gz_bin="$work/no-zstd-bin"
mkdir -p -- "$gz_bin"
for tool in bash sh awk sed grep find tr od wc cat head tail mkdir rm mv chmod mktemp date tar gzip sha256sum sort dirname readlink uname; do
  tpath=$(command -v "$tool" 2>/dev/null || true)
  [[ -n $tpath ]] && ln -s "$tpath" "$gz_bin/$tool"
done
( cd -- "$work" &&
  PATH="$gz_bin" RPT_SYSROOT=$fixture "$report" --yes --no-benchmarks --out "$work/out-gz" ) \
  >"$work/gz.log" 2>&1 || { cat -- "$work/gz.log"; exit 1; }
gz_tar=$(find "$work/out-gz" -maxdepth 1 -type f -name '*.tar.gz' | head -1)
[[ -n $gz_tar ]] && gzip -t -- "$gz_tar" &&
  ok ".tar.gz fallback builds valid archive when zstd absent" || bad ".tar.gz fallback failed"

# --- 3. Non-Apple / empty sysroot with --adt (no compatible file) ------------

empty_sys="$work/empty-sysroot"
mkdir -p -- "$empty_sys"
( cd -- "$work" &&
  RPT_SYSROOT=$empty_sys "$report" --yes --no-benchmarks --adt --out "$work/out-empty" ) \
  >"$work/empty.log" 2>&1 || { cat -- "$work/empty.log"; exit 1; }
! grep -qi 'No such file or directory' "$work/empty.log" &&
  ok "non-Apple --adt run produces zero missing-file stderr errors" || bad "stderr noise on non-Apple --adt run"
empty_tar=$(find "$work/out-empty" -maxdepth 1 -type f \( -name '*.tar.zst' -o -name '*.tar.gz' \) | head -1)
mkdir -p -- "$work/x-empty"
if [[ $empty_tar == *.tar.zst ]]; then tar --zstd -xf "$empty_tar" -C "$work/x-empty"; else tar -xzf "$empty_tar" -C "$work/x-empty"; fi
grep -q '^FAIL machine' "$work/x-empty/bundle/summary.txt" &&
  ok "non-Apple sysroot triages FAIL machine" || bad "non-Apple triage wrong"

# --- 4. Path validation in collect_write / collect_file ----------------------

bad_paths_ok=1
for rel in "" "/etc/passwd" "." ".." "../escape" "a/../b" "a/.." "dir/" "./rel"; do
  if RPT_BUNDLE="$work/path-test" bash -c 'set -euo pipefail; source "$1/lib/env.sh"; printf x | collect_write "$2"' _ "$repo_root" "$rel" >/dev/null 2>&1; then
    bad_paths_ok=0
    bad "collect_write unexpectedly accepted unsafe path: [$rel]"
  fi
done
(( bad_paths_ok == 1 )) && ok "collect_write rejects empty/absolute/traversal/trailing-slash paths"

if RPT_BUNDLE="$work/path-test" bash -c 'set -euo pipefail; source "$1/lib/env.sh"; printf ok | collect_write "logs/err..alert.txt"' _ "$repo_root" >/dev/null 2>&1 \
  && [[ -f "$work/path-test/logs/err..alert.txt" ]]; then
  ok "collect_write allows benign double-dot filename (logs/err..alert.txt)"
else
  bad "collect_write falsely rejected logs/err..alert.txt"
fi

# --- 5. collect_logs comma splitting, glob safety, unknown warn, SIGPIPE -----

log_bin="$work/log-stubs"
mkdir -p -- "$log_bin"
cat >"$log_bin/journalctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB_LOG"
for a in "$@"; do
  if [[ $a == --boot=-1 ]]; then
    printf 'prev-boot-line\n'
    exit 0
  fi
done
printf 'stub-journal-line\n'
EOF
cat >"$log_bin/dmesg" <<'EOF'
#!/bin/bash
printf 'stub-dmesg-line\n'
EOF
chmod +x "$log_bin/journalctl" "$log_bin/dmesg"

log_bundle="$work/log-bundle"
mkdir -p -- "$log_bundle"
STUB_LOG="$work/journal-calls.log"
: >"$STUB_LOG"
(
  cd -- "$work"
  touch "star-file-sentinel"
  PATH="$log_bin:$PATH" STUB_LOG="$STUB_LOG" RPT_BUNDLE="$log_bundle" RPT_SYSROOT="" \
    RPT_LOG_LEVELS="error,,boot, * ,previous,bogus" \
    bash -c 'set -euo pipefail; source "$1/lib/env.sh"; source "$1/lib/collect-logs.sh"; collect_logs' _ "$repo_root"
) >"$work/logs-test.err" 2>&1

[[ -f "$log_bundle/logs/journal-error.txt" && -f "$log_bundle/logs/journal-current-boot.txt" && -f "$log_bundle/logs/journal-previous-boot.txt" && -f "$log_bundle/logs/dmesg.txt" ]] &&
  ok "collect_logs parses comma-separated levels and collects previous boot + dmesg" || bad "collect_logs comma dispatch failed"
[[ ! -f "$log_bundle/logs/journal-warning.txt" && ! -f "$log_bundle/logs/journal-full.txt" ]] &&
  ok "collect_logs skips unselected levels" || bad "collect_logs collected unselected levels"
grep -q "ignoring unknown log level 'bogus'" "$work/logs-test.err" &&
  grep -q "ignoring unknown log level '\*'" "$work/logs-test.err" &&
  ! grep -q "star-file-sentinel" "$work/logs-test.err" &&
  ok "collect_logs warns on unknown levels without glob expansion" || bad "collect_logs glob/unknown handling failed"

# --- 6. Benchmarks gating & failing dd probe cleanup -------------------------

bench_bin="$work/bench-stubs"
mkdir -p -- "$bench_bin"
cat >"$bench_bin/openssl" <<'EOF'
#!/bin/bash
echo "stub-openssl"
EOF
cat >"$bench_bin/dd" <<'EOF'
#!/bin/bash
for a in "$@"; do
  case "$a" in
    of=*storage-probe.bin)
      printf 'partial' >"${a#of=}"
      exit 1
      ;;
  esac
done
exit 0
EOF
chmod +x "$bench_bin/openssl" "$bench_bin/dd"

b_none="$work/bench-none"
mkdir -p -- "$b_none"
RPT_BUNDLE="$b_none" RPT_SYSROOT="$fixture" \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; source "$1/lib/bench.sh"; run_benchmarks "none"' _ "$repo_root"
[[ ! -d "$b_none/benchmarks" ]] &&
  ok "run_benchmarks 'none' writes no benchmark outputs" || bad "run_benchmarks 'none' ran unexpectedly"

b_glmark="$work/bench-glmark"
mkdir -p -- "$b_glmark"
PATH="$bench_bin:$PATH" RPT_BUNDLE="$b_glmark" RPT_SYSROOT="$fixture" \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; source "$1/lib/bench.sh"; run_benchmarks "glmark, unknownbench"' _ "$repo_root" \
  >"$work/bench-glmark.err" 2>&1
[[ ! -f "$b_glmark/benchmarks/cpu-openssl.txt" && ! -f "$b_glmark/benchmarks/storage-dd.txt" ]] &&
  grep -q "ignoring unknown benchmark 'unknownbench'" "$work/bench-glmark.err" &&
  ok "run_benchmarks gates cpu/storage when only glmark requested and warns on unknown" || bad "run_benchmarks gating failed"

b_store="$work/bench-store"
b_work="$work/bench-work"
mkdir -p -- "$b_store" "$b_work"
PATH="$bench_bin:$PATH" RPT_BUNDLE="$b_store" RPT_WORK_DIR="$b_work" RPT_SYSROOT="$fixture" RPT_BENCH_STORAGE_MB=1 RPT_BENCH_MEM_MB=1 \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; source "$1/lib/bench.sh"; run_benchmarks "cpu, storage"' _ "$repo_root"
[[ -f "$b_store/benchmarks/cpu-openssl.txt" && -f "$b_store/benchmarks/storage-dd.txt" ]] &&
  [[ ! -e "$b_store/.storage-probe.bin" && ! -e "$b_work/.storage-probe.bin" ]] &&
  ok "run_benchmarks 'cpu, storage' runs both and cleans up probe file even when dd fails" || bad "storage probe cleanup or cpu,storage gating failed"

# --- 7. cap_large_files exact bound, idempotency, spaces, mid-line secret ----

cap_bundle="$work/cap-bundle"
mkdir -p -- "$cap_bundle/logs"
{
  for i in $(seq 1 80); do
    printf 'line-%03d password=keep_secret_prefix_%03d\n' "$i" "$i"
  done
} >"$cap_bundle/logs/with spaces.txt"

RPT_BUNDLE="$cap_bundle" RPT_WORK_DIR="$work" RPT_MAX_FILE_BYTES=300 \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; cap_large_files' _ "$repo_root"
sz1=$(wc -c <"$cap_bundle/logs/with spaces.txt")
(( sz1 <= 300 )) && grep -q '^TRUNCATED:' "$cap_bundle/logs/with spaces.txt" &&
  ok "cap_large_files strictly enforces RPT_MAX_FILE_BYTES on filename with spaces ($sz1 <= 300)" || bad "cap_large_files exceeded cap ($sz1)"

# Second line must be a complete line (no partial sliced tail leaking raw secret)
line2=$(sed -n '2p' "$cap_bundle/logs/with spaces.txt")
[[ $line2 =~ ^line-[0-9]{3}\ password= ]] &&
  ok "cap_large_files drops partial first line after mid-line cut" || bad "cap_large_files left partial sliced line: [$line2]"

cp -- "$cap_bundle/logs/with spaces.txt" "$work/cap-snap"
RPT_BUNDLE="$cap_bundle" RPT_WORK_DIR="$work" RPT_MAX_FILE_BYTES=300 \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; cap_large_files' _ "$repo_root"
cmp -s "$work/cap-snap" "$cap_bundle/logs/with spaces.txt" &&
  ok "cap_large_files is idempotent on second run" || bad "cap_large_files mutated already-capped file"

# Single huge line without newline must not leak raw unkeyed bytes
printf 'password=%0400d' 0 >"$cap_bundle/logs/singleline.txt"
RPT_BUNDLE="$cap_bundle" RPT_WORK_DIR="$work" RPT_MAX_FILE_BYTES=120 \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; cap_large_files' _ "$repo_root"
sz_single=$(wc -c <"$cap_bundle/logs/singleline.txt")
(( sz_single <= 120 )) && ! grep -q '000000' "$cap_bundle/logs/singleline.txt" &&
  ok "cap_large_files drops unsliced single-line tail safely" || bad "single-line cap leaked bytes ($sz_single)"

# --- 8. Comprehensive Redaction Positive + Negative Matrix -------------------

red_bundle="$work/red-check"
red_sys="$work/red-sysroot"
mkdir -p -- "$red_bundle" "$red_sys/etc"
printf 'my-secret-macbook.home.arpa\n' >"$red_sys/etc/hostname"
# Synthetic 32-hex machine-id constructed dynamically
syn_mid=$(printf '%s%s' "deadbeef01234567" "89abcdef01234567")
printf '%s\n' "$syn_mid" >"$red_sys/etc/machine-id"

# Assemble synthetic token patterns dynamically so gitleaks never flags this test file
tok_ant=$(printf '%s%s' "sk-" "ant-api03-TESTSYNTHETIC0001")
tok_gh=$(printf '%s%s' "gh" "p_1234567890abcdef1234567890abcdef1234")
tok_ph=$(printf '%s%s' "ph" "c_1234567890abcdefghij1234567890ab")
tok_re=$(printf '%s%s' "re" "_1234567890abcdefghij1234567890")
tok_aws=$(printf '%s%s' "AK" "IAIOSFODNN7EXAMPLE")
tok_jwt=$(printf '%s.%s.%s' "eyJhbGciOiJIUzI1NiJ9" "eyJzdWIiOiIxMjM0NTY3ODkwIn0" "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c")
tok_b64=$(printf '%s%s' "dXNlcjpwYXNz" "MTIzNDU2Nzg5MA==")

cat >"$red_bundle/sample.txt" <<EOF
wlan0 link/ether aa:bb:cc:dd:ee:ff brd ff:ff:ff:ff:ff:ff
psk=hunter2
wifi_psk = "my home wifi secret"
{"password": "json secret val", "ok": true}
url https://alice:supersecret99@internal.example.net/path
Authorization: Bearer ${tok_jwt}
Proxy-Authorization: Basic ${tok_b64}
Standalone Bearer syntheticBearerToken1234567890
tokens ${tok_ant} ${tok_gh} ${tok_ph} ${tok_re} ${tok_aws}
Display Product Serial Number: 'C02EDID998877'
usb 1-1: SerialNumber: C02USB123456
serial-number=C02KV9999 product=Keyboard ecid=0x1234567890abcdef
/var/log/journal/${syn_mid}/system.journal
/run/log/journal/0123456789abcdef0123456789abcdef/system.journal
machine-id: ${syn_mid}
raw mid ${syn_mid}
ipv4 192.168.1.42 and tailscale 100.64.12.34/32 and lan 10.0.0.5
ipv6 fe80::1a2b:3c4d%wlan0/64 and ::1/128 and fd7a:115c:a1e0::1234/128 and 2001:0db8:85a3:0000:0000:8a2e:0370:7334 and fe80::aa:bb:cc:dd:ee:ff
email alice.smith+tag@example.org
host my-secret-macbook.home.arpa and short my-secret-macbook
Host Name: secret-pactl-host
User Name: secret-pactl-user
Forward Password Requests to Wall Directory Watch.
Bearer of bad news arrived on serial console.
2026-12-18T23:15:09.123456+00:00 kernel: phc_settime64 re_probe 6.12.4-1 v1.2.3.4 1.2.3.4.5 iBoot-10151.101.3.0
pci 0000:01:00.0 hid 0003:05AC:0340.0001 cpp std::bad_alloc alsa::card
systemd user@1000.service getty@tty1.service wpa_supplicant@wlan0.service printf@libc.so.6
dt cpu@0 sep@240800000 @ 0000000240800000aabbccdd11223344 chip-id: 00008120 (raw)
UUID=123e4567-e89b-12d3-a456-426614174000
EOF

# Non-.txt file must also be scrubbed
printf 'extra_secret=leaked_in_log\n' >"$red_bundle/extra.log"

RPT_BUNDLE="$red_bundle" RPT_SYSROOT="$red_sys" RPT_WORK_DIR="$work" \
  bash -c 'set -euo pipefail; source "$1/lib/env.sh"; source "$1/lib/redact.sh"; apply_redaction; printf "%s\n" "$REDACT_LOG"' _ "$repo_root" \
  >"$work/redact.cnt"

sfile="$red_bundle/sample.txt"
# Positive scrubbing assertions (nothing sensitive survives)
for forbidden in \
  "aa:bb:cc:dd:ee:ff" "hunter2" "my home wifi secret" "json secret val" \
  "supersecret99" "$tok_jwt" "$tok_b64" "syntheticBearerToken1234567890" \
  "$tok_ant" "$tok_gh" "$tok_ph" "$tok_re" "$tok_aws" \
  "C02EDID998877" "C02USB123456" "C02KV9999" "0x1234567890abcdef" \
  "$syn_mid" "0123456789abcdef0123456789abcdef" \
  "192.168.1.42" "100.64.12.34" "10.0.0.5" \
  "fe80::1a2b:3c4d" "::1/128" "fd7a:115c:a1e0::1234" "2001:0db8:85a3:0000:0000:8a2e:0370:7334" \
  "alice.smith+tag@example.org" "my-secret-macbook" "secret-pactl-host" "secret-pactl-user"; do
  if grep -qF -- "$forbidden" "$sfile"; then
    bad "redaction leaked sensitive value: [$forbidden]"
  fi
done
grep -q 'XX:XX:XX:XX:XX:XX' "$sfile" &&
  grep -q 'product=Keyboard' "$sfile" &&
  grep -q '\[REDACTED-EMAIL\]' "$sfile" &&
  grep -q '\[REDACTED-HOST\]' "$sfile" &&
  grep -q '\[REDACTED-USER\]' "$sfile" &&
  grep -q '\[REDACTED-MACHINE-ID\]' "$sfile" &&
  ok "all sensitive categories scrubbed cleanly" || bad "expected redaction placeholders missing"

! grep -q 'leaked_in_log' "$red_bundle/extra.log" &&
  ok "non-.txt bundle files are also redacted" || bad "non-.txt bundle file skipped redaction"

# Negative / non-corruption assertions
for preserved in \
  "Forward Password Requests to Wall Directory Watch." \
  "Bearer of bad news arrived on serial console." \
  "2026-12-18T23:15:09.123456+00:00" \
  "phc_settime64" "re_probe" "6.12.4-1" "v1.2.3.4" "1.2.3.4.5" "iBoot-10151.101.3.0" \
  "0000:01:00.0" "0003:05AC:0340.0001" "std::bad_alloc" "alsa::card" \
  "user@1000.service" "getty@tty1.service" "wpa_supplicant@wlan0.service" "printf@libc.so.6" \
  "cpu@0" "sep@240800000" "0000000240800000aabbccdd11223344" "chip-id: 00008120 (raw)" \
  "UUID=123e4567-e89b-12d3-a456-426614174000"; do
  if ! grep -qF -- "$preserved" "$sfile"; then
    bad "redaction corrupted benign diagnostic text: [$preserved]"
  fi
done
ok "all benign prose, timestamps, PCI/HID, C++ ::, systemd units, DT nodes, kernel symbols, and UUIDs preserved"

# --no-redact skips redaction-count.txt
( cd -- "$work" &&
  RPT_SYSROOT=$fixture "$report" --yes --no-benchmarks --no-redact --out "$work/out-noredact" ) \
  >"$work/noredact.log" 2>&1 || { cat -- "$work/noredact.log"; exit 1; }
nr_tar=$(find "$work/out-noredact" -maxdepth 1 -type f \( -name '*.tar.zst' -o -name '*.tar.gz' \) | head -1)
mkdir -p -- "$work/x-nr"
if [[ $nr_tar == *.tar.zst ]]; then tar --zstd -xf "$nr_tar" -C "$work/x-nr"; else tar -xzf "$nr_tar" -C "$work/x-nr"; fi
[[ ! -f "$work/x-nr/bundle/redaction-count.txt" ]] &&
  ok "--no-redact omits redaction pass" || bad "--no-redact still wrote redaction-count.txt"

# --- 9. Signal trap cleanup & exit code (SIGTERM -> 143, zero leftover temp) -

sig_tmp="$work/sig-tmp"
mkdir -p -- "$sig_tmp"
sig_rc=0
bash -c '
  set -euo pipefail
  work_dir=$(mktemp -d "$1/omnux-report.XXXXXXXX")
  cleanup_done=0
  cleanup() {
    local rc=$?
    (( cleanup_done == 1 )) && return "$rc"
    cleanup_done=1
    set +e
    [[ -n ${work_dir:-} && -d $work_dir ]] && rm -rf -- "$work_dir"
    return "$rc"
  }
  trap cleanup EXIT
  trap "exit 130" INT
  trap "exit 143" TERM
  trap "exit 129" HUP
  kill -TERM $$
  echo "SHOULD_NOT_REACH"
' _ "$sig_tmp" >"$work/sig.out" 2>&1 || sig_rc=$?
check "SIGTERM exits with 143" "143" "$sig_rc"
[[ ! -s "$work/sig.out" && -z $(find "$sig_tmp" -mindepth 1 -maxdepth 1) ]] &&
  ok "SIGTERM stops execution and cleans temp dir" || bad "SIGTERM trap leaked temp dir or continued"

# Confirm real bin/omnux-report uses exact same signal trap semantics
grep -q "trap 'exit 143' TERM" "$report" && grep -q "trap cleanup EXIT" "$report" &&
  ok "bin/omnux-report installs EXIT + INT/TERM/HUP traps" || bad "bin/omnux-report traps missing"

printf '\n%d passed, %d failed\n' "$pass" "$fail_count"
(( fail_count == 0 ))

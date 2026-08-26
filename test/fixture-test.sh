#!/bin/bash
# Fixture test: runs omnux-report against a synthetic sysroot so the whole
# pipeline (collection, triage, redaction, archive) is verifiable on any
# Linux host without Apple hardware or a host journal.
#
# Run: bash test/fixture-test.sh

set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
report="$repo_root/bin/omnux-report"

pass=0 fail_count=0
ok() { printf 'ok - %s\n' "$1"; pass=$((pass + 1)); }
bad() { printf 'BAD - %s\n' "$1"; fail_count=$((fail_count + 1)); }
check() {
  if [[ $2 == "$3" ]]; then ok "$1"; else bad "$1: expected [$2], got [$3]"; fi
}

work=$(mktemp -d /tmp/omnux-report-fixture.XXXXXXXX)
trap 'rm -rf "$work" "$fixture"' EXIT

# --- Synthetic Apple Silicon sysroot -----------------------------------------

fixture="$work/sysroot"
mkdir -p "$fixture/proc/device-tree" \
  "$fixture/proc/device-tree/chosen" \
  "$fixture/proc/device-tree/cpus/cpu@0" \
  "$fixture/sys/class/drm/card0-DP-1" \
  "$fixture/sys/class/typec/port0" \
  "$fixture/sys/devices/system/cpu/cpu0/cpufreq"

printf 'Apple MacBook Fixture (14-inch, M3 Pro)\x00' >"$fixture/proc/device-tree/model"
printf 'apple,t6030\x00apple,arm-platform\x00' >"$fixture/proc/device-tree/compatible"
printf 'j415ap\x00' >"$fixture/proc/device-tree/chosen/model-alias"
echo 8 >"$fixture/proc/device-tree/cpus/cpu@0/cluster-id"
echo 600000 >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_min_freq"
echo 4056000 >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"
echo "apple-cpufreq" >"$fixture/sys/devices/system/cpu/cpu0/cpufreq/scaling_driver"
echo connected >"$fixture/sys/class/drm/card0-DP-1/status"
echo 42 >"$fixture/sys/class/drm/card0-DP-1/edid_bytes_placeholder" 2>/dev/null ||
  true
rm -f "$fixture/sys/class/drm/card0-DP-1/edid_bytes_placeholder"
printf 'host\x00' | sed 's/\x00//' >"$fixture/sys/class/typec/port0/data_role"

# --- Run ----------------------------------------------------------------------

( cd "$work" &&
  RPT_SYSROOT=$fixture "$report" --yes --no-benchmarks --out "$work/out" --adt ) \
  >"$work/run.log" 2>&1 || { cat "$work/run.log"; exit 1; }

tarball=$(find "$work/out" -maxdepth 1 -type f -name '*.tar.zst' | head -1)
[[ -n $tarball ]] || { echo "no bundle produced"; cat "$work/run.log"; exit 1; }
mkdir -p "$work/x"
tar --zstd -xf "$tarball" -C "$work/x"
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
grep -q 'ADT capture instructions' "$bundle/adt/instructions.txt" &&
  ok "ADT helper included" || bad "ADT helper missing"
[[ $(find "$bundle" -name '*.txt' -size +50M | wc -l) == 0 ]] &&
  ok "size cap left nothing oversized" || bad "oversized file present"

# --- Redaction unit checks -----------------------------------------------------

mac_bundle="$work/mac-check"
mkdir -p "$mac_bundle"
printf 'wlan0 link/ether aa:bb:cc:dd:ee:ff brd ff:ff:ff:ff:ff:ff\npsk=hunter2\nForward Password Requests to Wall Directory Watch.\n' \
  >"$mac_bundle/sample.txt"
RPT_BUNDLE=$mac_bundle bash -c "source '$repo_root/lib/env.sh'; source '$repo_root/lib/redact.sh'; apply_redaction"
grep -q 'XX:XX:XX:XX:XX:XX' "$mac_bundle/sample.txt" &&
  ok "MAC scrubbed" || bad "MAC survived"
! grep -q 'hunter2' "$mac_bundle/sample.txt" &&
  ok "secret scrubbed" || bad "secret survived"
grep -q 'Forward Password Requests to Wall Directory Watch.' "$mac_bundle/sample.txt" &&
  ok "prose survives secret scrubbing" || bad "prose corrupted by redaction"

# --- Archive verifies ------------------------------------------------------------

( cd "$(dirname "$tarball")" && sha256sum -c "$(basename "$tarball").sha256" >/dev/null 2>&1 ) &&
  ok "checksum sidecar verifies" || bad "checksum mismatch"

printf '\n%d passed, %d failed\n' "$pass" "$fail_count"
(( fail_count == 0 ))

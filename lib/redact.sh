# shellcheck shell=bash
# Redaction pass. Applied to every *.txt in the bundle unless --no-redact.
#
# Rules, chosen so they cannot corrupt log structure:
#   MAC addresses        XX:XX:XX:XX:XX:XX   (identifies machines)
#   inet4/inet6 in network output   scrubbed at collection time
#                        (lib/collect-sysinfo.sh), never via global regex:
#                        timestamp-safe
#   psk=/password= lines [REDACTED]      (backstop; secrets are never
#                                        collected in the first place)
# Kept deliberately: filesystem UUIDs/PARTUUIDs (needed for fstab debugging,
# not identity-bearing) and hostnames (owners can edit bundles before
# attaching if they care).
#
# Serial numbers are never collected in the first place.

# Set by apply_redaction, read by bin/omnux-report.
# shellcheck disable=SC2034
REDACT_LOG=""

apply_redaction() {
  local count=0 file before
  local mac_re='([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}'

  while IFS= read -r file; do
    before=$(grep -Eoc "$mac_re" "$file" 2>/dev/null || true)
    if (( ${before:-0} > 0 )); then
      sed -i -E "s/$mac_re/XX:XX:XX:XX:XX:XX/g" "$file"
      count=$((count + before))
    fi

    # Only key=value/key:value forms; prose like "Forward Password Requests
    # to Wall" must survive untouched.
    before=$(grep -Eic '(psk|password|passphrase)[=:][^ ]' "$file" 2>/dev/null || true)
    if (( ${before:-0} > 0 )); then
      sed -i -E 's/((psk|password|passphrase)[=:])[^ ]+/\1[REDACTED]/Ig' "$file"
      count=$((count + before))
    fi
  done < <(find "$RPT_BUNDLE" -name '*.txt' -type f)

  REDACT_LOG=$count
}

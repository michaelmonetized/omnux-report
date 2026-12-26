# shellcheck shell=bash
# Redaction pass. Applied to every regular file in $RPT_BUNDLE unless --no-redact.
#
# Best-effort pattern-based scrubbing (owners should still review bundles before
# sharing publicly):
#   - MAC addresses                      -> XX:XX:XX:XX:XX:XX
#   - IPv4 / IPv6 addresses              -> a.b.c.d / v6  (timestamp/PCI/HID/C++ safe)
#   - Emails                             -> [REDACTED-EMAIL] (preserves systemd @.service & DT @addr)
#   - Hostname & Host/User Name lines    -> [REDACTED-HOST] / [REDACTED-USER]
#   - Serial numbers, ECID, machine-id   -> [REDACTED] / [REDACTED-MACHINE-ID]
#     (incl. /var/log/journal/<32-hex> and /run/log/journal/<32-hex>)
#   - URL creds, Authorization/Bearer,   -> [REDACTED]
#     key=value / key:value secrets,
#     and known token prefixes
#
# Kept deliberately: filesystem UUIDs/PARTUUIDs, kernel versions, PCI/HID IDs,
# device-tree node@addr & 32-hex reg bytes, journal timestamps, and prose like
# "Forward Password Requests to Wall Directory Watch."

# Set by apply_redaction, read by bin/omnux-report.
# shellcheck disable=SC2034
REDACT_LOG=""

_redact_is_generic_host() {
  local h=${1,,}
  (( ${#h} < 4 )) && return 0
  case "$h" in
    localhost|localhost.localdomain|archiso|omarchy|omnux|linux|arch|live|none|unknown|apple|mac|macbook|asahi|host|root|user|admin)
      return 0
      ;;
  esac
  return 1
}

apply_redaction() {
  local total=0 file tmp count_file tmp_base file_count
  local raw_host="" host_full="" host_short="" machine_id="" mid_path=""
  local -a files=()

  [[ -n ${RPT_BUNDLE:-} && -d $RPT_BUNDLE ]] || die "apply_redaction called without valid RPT_BUNDLE"

  # Collect file list before creating any temp files so find never races.
  mapfile -d '' files < <(find "$RPT_BUNDLE" -type f -print0)

  # Resolve hostname without probing host uname in fixture mode.
  if [[ -n ${RPT_HOSTNAME+x} ]]; then
    raw_host=$RPT_HOSTNAME
  elif [[ -n ${RPT_SYSROOT:-} ]]; then
    if [[ -r $(syspath /etc/hostname) ]]; then
      raw_host=$(head -n 1 -- "$(syspath /etc/hostname)" 2>/dev/null || true)
    fi
  else
    raw_host=$(uname -n 2>/dev/null || hostname 2>/dev/null || true)
  fi
  raw_host=$(printf '%s' "$raw_host" | tr -d '\r\n\t ')
  if [[ -n $raw_host ]]; then
    if ! _redact_is_generic_host "$raw_host"; then
      host_full=$raw_host
    fi
    local candidate_short=${raw_host%%.*}
    if [[ $candidate_short != "$host_full" ]] && ! _redact_is_generic_host "$candidate_short"; then
      host_short=$candidate_short
    fi
  fi

  # Resolve literal machine-id only from sysroot (never host in fixture mode).
  mid_path=$(syspath /etc/machine-id)
  if [[ -r $mid_path ]]; then
    machine_id=$(tr -d '\r\n\t ' <"$mid_path" 2>/dev/null || true)
    [[ $machine_id =~ ^[0-9A-Fa-f]{32}$ ]] || machine_id=""
  fi

  for file in "${files[@]+"${files[@]}"}"; do
    [[ -f $file && ! -L $file ]] || continue
    tmp_base="${RPT_WORK_DIR:-$(dirname -- "$file")}"
    tmp=$(mktemp "$tmp_base/.redact.XXXXXXXX")
    count_file=$(mktemp "$tmp_base/.redact-cnt.XXXXXXXX")

    if LC_ALL=C \
      RPT_REDACT_HOST_FULL="$host_full" \
      RPT_REDACT_HOST_SHORT="$host_short" \
      RPT_REDACT_MACHINE_ID="$machine_id" \
      RPT_REDACT_COUNT_FILE="$count_file" \
      awk '
      BEGIN {
        host_full = tolower(ENVIRON["RPT_REDACT_HOST_FULL"])
        host_short = tolower(ENVIRON["RPT_REDACT_HOST_SHORT"])
        mid_lit = tolower(ENVIRON["RPT_REDACT_MACHINE_ID"])
        cnt_file = ENVIRON["RPT_REDACT_COUNT_FILE"]
        total = 0
      }

      function prev_ch(out, rest, rstart) {
        if (rstart > 1) return substr(rest, rstart - 1, 1)
        if (length(out) > 0) return substr(out, length(out), 1)
        return ""
      }

      function next_ch(rest, rstart, rlen) {
        if (rstart + rlen <= length(rest)) return substr(rest, rstart + rlen, 1)
        return ""
      }

      function valid_ip4_core(s,   a, n, i) {
        n = split(s, a, ".")
        if (n != 4) return 0
        for (i = 1; i <= 4; i++) {
          if (a[i] !~ /^[0-9]+$/) return 0
          if (length(a[i]) > 3) return 0
          if (a[i] + 0 > 255) return 0
        }
        return 1
      }

      function valid_ip4(s,   p, n) {
        n = split(s, p, "/")
        if (n > 2) return 0
        if (n == 2) {
          if (p[2] !~ /^[0-9]+$/ || length(p[2]) > 2 || p[2] + 0 > 32) return 0
        }
        return valid_ip4_core(p[1])
      }

      function valid_ip6(tok, pc, nc,   p, n, z, base, pos, left, right, lg, rg, ln, rn, i, groups) {
        n = split(tok, p, "/")
        if (n > 2) return 0
        if (n == 2) {
          if (p[2] !~ /^[0-9]+$/ || length(p[2]) > 3 || p[2] + 0 > 128) return 0
        }
        if (split(p[1], z, "%") > 2) return 0
        base = z[1]
        if (index(base, ":") == 0) return 0
        if (base !~ /^[0-9A-Fa-f:.]+$/) return 0

        pos = index(base, "::")
        if (pos > 0) {
          if (index(substr(base, pos + 2), "::") > 0) return 0
          if (index(base, ":::") > 0) return 0
          left = substr(base, 1, pos - 1)
          right = substr(base, pos + 2)
          if (left == "" && right == "") {
            return (pc == "[" && nc == "]") ? 1 : 0
          }
          groups = 0
          if (left != "") {
            ln = split(left, lg, ":")
            for (i = 1; i <= ln; i++) {
              if (lg[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
              groups++
            }
          }
          if (right != "") {
            rn = split(right, rg, ":")
            for (i = 1; i <= rn; i++) {
              if (i == rn && index(rg[i], ".") > 0) {
                if (!valid_ip4_core(rg[i])) return 0
                groups += 2
              } else {
                if (rg[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
                groups++
              }
            }
          }
          return (groups >= 1 && groups <= 7) ? 1 : 0
        } else {
          ln = split(base, lg, ":")
          if (ln == 8) {
            for (i = 1; i <= 8; i++) {
              if (lg[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
            }
            return 1
          }
          if (ln == 7 && index(lg[7], ".") > 0) {
            for (i = 1; i <= 6; i++) {
              if (lg[i] !~ /^[0-9A-Fa-f]{1,4}$/) return 0
            }
            return valid_ip4_core(lg[7])
          }
          return 0
        }
      }

      # 1. URL embedded credentials: ://user:pass@
      function scrub_url_creds(line,   out, rest) {
        if (index(line, "://") == 0) return line
        out = ""; rest = line
        while (match(rest, /:\/\/[^\/@[:space:]:]+:[^\/@[:space:]]+@/)) {
          out = out substr(rest, 1, RSTART - 1) "://[REDACTED]@"
          rest = substr(rest, RSTART + RLENGTH)
          total++
        }
        return out rest
      }

      # 2. Authorization / Proxy-Authorization headers and standalone Bearer tokens
      function scrub_auth(line, low,   out, rest, ms, ml, m, mlow, pre_end, pc, nc, val) {
        if (index(low, "authorization") > 0) {
          out = ""; rest = line
          while (match(tolower(rest), /(proxy-)?authorization[[:space:]]*:[[:space:]]*(bearer|basic|token)[[:space:]]+[a-z0-9._~+\/=-]+/)) {
            ms = RSTART; ml = RLENGTH
            pc = prev_ch(out, rest, ms)
            if (pc ~ /[A-Za-z0-9_-]/) {
              out = out substr(rest, 1, ms)
              rest = substr(rest, ms + 1)
              continue
            }
            m = substr(rest, ms, ml)
            mlow = tolower(m)
            match(mlow, /^(proxy-)?authorization[[:space:]]*:[[:space:]]*(bearer|basic|token)[[:space:]]+/)
            pre_end = RLENGTH
            val = substr(m, pre_end + 1)
            if (val == "[REDACTED]") {
              out = out substr(rest, 1, ms + ml - 1)
              rest = substr(rest, ms + ml)
              continue
            }
            out = out substr(rest, 1, ms - 1) substr(m, 1, pre_end) "[REDACTED]"
            rest = substr(rest, ms + ml)
            total++
          }
          line = out rest
        }

        # Standalone Bearer <token>=16+ chars (preserves "Bearer of bad news")
        if (index(low, "bearer") == 0) return line
        out = ""; rest = line
        while (match(tolower(rest), /bearer[[:space:]]+[a-z0-9._~+\/=-]{16,}/)) {
          ms = RSTART; ml = RLENGTH
          pc = prev_ch(out, rest, ms)
          nc = next_ch(rest, ms, ml)
          if (pc ~ /[A-Za-z0-9_-]/ || nc ~ /[A-Za-z0-9._~+\/=-]/) {
            out = out substr(rest, 1, ms)
            rest = substr(rest, ms + 1)
            continue
          }
          m = substr(rest, ms, ml)
          match(tolower(m), /^bearer[[:space:]]+/)
          pre_end = RLENGTH
          out = out substr(rest, 1, ms - 1) substr(m, 1, pre_end) "[REDACTED]"
          rest = substr(rest, ms + ml)
          total++
        }
        return out rest
      }

      # 3. EDID / dmesg to-EOL serial headers
      function scrub_serial_eol(line, low,   out, rest, ms, ml, pc, m, tail) {
        if (index(line, ":") == 0 || index(low, "serial") == 0) return line
        out = ""; rest = line
        if (match(tolower(rest), /((display[[:space:]]+product[[:space:]]+)?serial[[:space:]]+number|serialnumber)[[:space:]]*:[[:space:]]*/)) {
          ms = RSTART; ml = RLENGTH
          pc = prev_ch(out, rest, ms)
          if (pc !~ /[A-Za-z0-9_-]/) {
            m = substr(rest, ms, ml)
            tail = substr(rest, ms + ml)
            if (tail != "" && tail != "[REDACTED]") {
              total++
              return substr(rest, 1, ms - 1) m "[REDACTED]"
            }
          }
        }
        return line
      }

      # 4. Journal machine-id paths: /var/log/journal/<32-hex> or /run/log/journal/<32-hex>
      function scrub_journal_mid(line,   out, rest, ms, ml, m, pre, nc) {
        if (index(line, "/log/journal/") == 0) return line
        out = ""; rest = line
        while (match(rest, /(\/var\/log\/journal\/|\/run\/log\/journal\/)[0-9A-Fa-f]{32}/)) {
          ms = RSTART; ml = RLENGTH
          nc = next_ch(rest, ms, ml)
          if (nc ~ /[0-9A-Fa-f]/) {
            out = out substr(rest, 1, ms)
            rest = substr(rest, ms + 1)
            continue
          }
          m = substr(rest, ms, ml)
          pre = substr(m, 1, length(m) - 32)
          out = out substr(rest, 1, ms - 1) pre "[REDACTED-MACHINE-ID]"
          rest = substr(rest, ms + ml)
          total++
        }
        return out rest
      }

      # 5. Structured Host Name / User Name / hostname lines (e.g. pactl info)
      function scrub_host_user_kv(line, low,   out, rest, ms, ml, pc, m, mlow, pre_end, val, repl) {
        if ((index(line, ":") == 0 && index(line, "=") == 0) || (index(low, "host") == 0 && index(low, "user") == 0)) return line
        out = ""; rest = line
        while (match(tolower(rest), /(host name|user name|hostname)[[:space:]]*[:=][[:space:]]*("[^"]*"|\047[^\047]*\047|[^[:space:],;}"\047]+)/)) {
          ms = RSTART; ml = RLENGTH
          pc = prev_ch(out, rest, ms)
          if (pc ~ /[A-Za-z0-9_.-]/) {
            out = out substr(rest, 1, ms)
            rest = substr(rest, ms + 1)
            continue
          }
          m = substr(rest, ms, ml)
          mlow = tolower(m)
          match(mlow, /^(host name|user name|hostname)[[:space:]]*[:=][[:space:]]*/)
          pre_end = RLENGTH
          val = substr(m, pre_end + 1)
          repl = (substr(mlow, 1, 4) == "user") ? "[REDACTED-USER]" : "[REDACTED-HOST]"
          if (val == repl) {
            out = out substr(rest, 1, ms + ml - 1)
            rest = substr(rest, ms + ml)
            continue
          }
          out = out substr(rest, 1, ms - 1) substr(m, 1, pre_end) repl
          rest = substr(rest, ms + ml)
          total++
        }
        return out rest
      }

      # 6. Key=value / key:value secrets (compound names allowed) & serial/machine-id/ecid (strict boundary)
      function scrub_kv(line, low,   out, rest, ms, ml, pc, m, mlow, pre_end, val) {
        if (index(line, ":") == 0 && index(line, "=") == 0) return line
        # 6a. Secret stems (allow compound prefix like db_password=, wifi_psk=, X-Api-Key:)
        if (index(low, "pass") > 0 || index(low, "psk") > 0 || index(low, "secret") > 0 || index(low, "token") > 0 || index(low, "key") > 0) {
          out = ""; rest = line
          while (match(tolower(rest), /[a-z0-9_.-]*(psk|password|passwd|passphrase|secret|token|api[_-]?key|apikey|access[_-]?token|refresh[_-]?token|auth[_-]?token|client[_-]?secret|private[_-]?key|wpa_passphrase)["\047]?[[:space:]]*[:=][[:space:]]*("[^"]*"|\047[^\047]*\047|[^[:space:],;}"\047]+)/)) {
            ms = RSTART; ml = RLENGTH
            pc = prev_ch(out, rest, ms)
            if (pc ~ /[A-Za-z0-9_.-]/) {
              out = out substr(rest, 1, ms)
              rest = substr(rest, ms + 1)
              continue
            }
            m = substr(rest, ms, ml)
            mlow = tolower(m)
            match(mlow, /^[a-z0-9_.-]*(psk|password|passwd|passphrase|secret|token|api[_-]?key|apikey|access[_-]?token|refresh[_-]?token|auth[_-]?token|client[_-]?secret|private[_-]?key|wpa_passphrase)["\047]?[[:space:]]*[:=][[:space:]]*/)
            pre_end = RLENGTH
            val = substr(m, pre_end + 1)
            if (val == "[REDACTED]" || val == "\"[REDACTED]\"" || val == "\047[REDACTED]\047") {
              out = out substr(rest, 1, ms + ml - 1)
              rest = substr(rest, ms + ml)
              continue
            }
            out = out substr(rest, 1, ms - 1) substr(m, 1, pre_end) "[REDACTED]"
            rest = substr(rest, ms + ml)
            total++
          }
          line = out rest
        }

        # 6b. Serial / machine-id / unique-chip-id / ecid (strict left boundary; keeps chip-id: intact)
        if (index(low, "serial") == 0 && index(low, "machine") == 0 && index(low, "chip") == 0 && index(low, "ecid") == 0) return line
        out = ""; rest = line
        while (match(tolower(rest), /(serial[_-]?number|serial[_-]?no|serial|machine[_ -]?id|unique[_-]?chip[_-]?id|ecid)["\047]?[[:space:]]*[:=][[:space:]]*("[^"]*"|\047[^\047]*\047|[^[:space:],;}"\047]+)/)) {
          ms = RSTART; ml = RLENGTH
          pc = prev_ch(out, rest, ms)
          if (pc ~ /[A-Za-z0-9_.-]/) {
            out = out substr(rest, 1, ms)
            rest = substr(rest, ms + 1)
            continue
          }
          m = substr(rest, ms, ml)
          mlow = tolower(m)
          match(mlow, /^(serial[_-]?number|serial[_-]?no|serial|machine[_ -]?id|unique[_-]?chip[_-]?id|ecid)["\047]?[[:space:]]*[:=][[:space:]]*/)
          pre_end = RLENGTH
          val = substr(m, pre_end + 1)
          if (val == "[REDACTED]" || val == "[REDACTED-MACHINE-ID]") {
            out = out substr(rest, 1, ms + ml - 1)
            rest = substr(rest, ms + ml)
            continue
          }
          out = out substr(rest, 1, ms - 1) substr(m, 1, pre_end) "[REDACTED]"
          rest = substr(rest, ms + ml)
          total++
        }
        return out rest
      }

      # 7. Known credential prefixes & JWTs (strict left boundary; preserves kernel phc_* / re_*)
      function scrub_tokens(line,   out, rest, pc, nc) {
        if (index(line, "sk-") == 0 && index(line, "gh") == 0 && index(line, "github_pat_") == 0 && index(line, "ph") == 0 && index(line, "re_") == 0 && index(line, "AKIA") == 0 && index(line, "eyJ") == 0) return line
        out = ""; rest = line
        while (match(rest, /(sk-ant-[A-Za-z0-9_-]{8,}|sk-(proj-)?[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|ph[cx]_[A-Za-z0-9]{20,}|re_[A-Za-z0-9_]{24,}|AKIA[0-9A-Z]{16}|eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}(\.[A-Za-z0-9_-]{10,})?)/)) {
          pc = prev_ch(out, rest, RSTART)
          nc = next_ch(rest, RSTART, RLENGTH)
          if (pc ~ /[A-Za-z0-9_-]/ || nc ~ /[A-Za-z0-9_-]/) {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
            continue
          }
          out = out substr(rest, 1, RSTART - 1) "[REDACTED]"
          rest = substr(rest, RSTART + RLENGTH)
          total++
        }
        return out rest
      }

      # 8. Exact literal machine-id (only when loaded from sysroot /etc/machine-id)
      function scrub_mid_literal(line, low,   out, rest, rest_low, pos, pc, nc, mlen) {
        if (mid_lit == "" || index(low, mid_lit) == 0) return line
        mlen = length(mid_lit)
        out = ""; rest = line; rest_low = tolower(line)
        while ((pos = index(rest_low, mid_lit)) > 0) {
          pc = prev_ch(out, rest, pos)
          nc = next_ch(rest, pos, mlen)
          if (pc ~ /[0-9A-Fa-f]/ || nc ~ /[0-9A-Fa-f]/) {
            out = out substr(rest, 1, pos)
            rest = substr(rest, pos + 1)
            rest_low = substr(rest_low, pos + 1)
            continue
          }
          out = out substr(rest, 1, pos - 1) "[REDACTED-MACHINE-ID]"
          rest = substr(rest, pos + mlen)
          rest_low = substr(rest_low, pos + mlen)
          total++
        }
        return out rest
      }

      # 9. IPv6 (full 8-group and ::-compressed; preserves HH:MM:SS, PCI, HID, std::bad_alloc, MACs)
      function scrub_ip6(line,   out, rest, pc, nc, tok, has_cc, dot_pos) {
        if (index(line, ":") == 0) return line
        has_cc = (index(line, "::") > 0)
        if (!has_cc && line !~ /[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:[0-9A-Fa-f]+:/) return line
        out = ""; rest = line
        while (match(rest, /[0-9A-Fa-f]*:[0-9A-Fa-f:]*:[0-9A-Fa-f:.]*(%[A-Za-z0-9._-]+)?(\/[0-9]{1,3})?/)) {
          pc = prev_ch(out, rest, RSTART)
          nc = next_ch(rest, RSTART, RLENGTH)
          tok = substr(rest, RSTART, RLENGTH)
          if (pc ~ /[A-Za-z0-9_:-]/ || nc ~ /[A-Za-z0-9_:]/) {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
            continue
          }
          if (valid_ip6(tok, pc, nc)) {
            out = out substr(rest, 1, RSTART - 1) "v6"
            rest = substr(rest, RSTART + RLENGTH)
            total++
          } else {
            dot_pos = index(tok, ".")
            if (dot_pos == 0 || index(substr(tok, dot_pos), ":") == 0) {
              out = out substr(rest, 1, RSTART + RLENGTH - 1)
              rest = substr(rest, RSTART + RLENGTH)
            } else {
              out = out substr(rest, 1, RSTART)
              rest = substr(rest, RSTART + 1)
            }
          }
        }
        return out rest
      }

      # 10. MAC addresses (6 colon-separated hex octets, bounded against adjacent hex/colon)
      function scrub_mac(line,   out, rest, pc, nc) {
        if (index(line, ":") == 0) return line
        out = ""; rest = line
        while (match(rest, /[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]:[0-9A-Fa-f][0-9A-Fa-f]/)) {
          pc = prev_ch(out, rest, RSTART)
          nc = next_ch(rest, RSTART, RLENGTH)
          if (pc ~ /[0-9A-Fa-f:]/ || nc ~ /[0-9A-Fa-f:]/) {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
            continue
          }
          out = out substr(rest, 1, RSTART - 1) "XX:XX:XX:XX:XX:XX"
          rest = substr(rest, RSTART + RLENGTH)
          total++
        }
        return out rest
      }

      # 11. IPv4 addresses (0..255 octets + optional /0..32 CIDR; preserves v1.2.3.4, 1.2.3.4.5, iBoot-...)
      function scrub_ip4(line,   out, rest, pc, nc, tok) {
        if (index(line, ".") == 0) return line
        out = ""; rest = line
        while (match(rest, /[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}(\/[0-9]{1,2})?/)) {
          pc = prev_ch(out, rest, RSTART)
          nc = next_ch(rest, RSTART, RLENGTH)
          tok = substr(rest, RSTART, RLENGTH)
          if (pc ~ /[0-9A-Za-z._-]/ || nc ~ /[0-9A-Za-z._-]/) {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
            continue
          }
          if (valid_ip4(tok)) {
            out = out substr(rest, 1, RSTART - 1) "a.b.c.d"
            rest = substr(rest, RSTART + RLENGTH)
            total++
          } else {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
          }
        }
        return out rest
      }

      # 12. Email addresses (preserves systemd @*.service units, ELF @*.so symbols, DT node@addr)
      function scrub_email(line,   out, rest, pc, nc, tok, tlow) {
        if (index(line, "@") == 0) return line
        out = ""; rest = line
        while (match(rest, /[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}/)) {
          pc = prev_ch(out, rest, RSTART)
          nc = next_ch(rest, RSTART, RLENGTH)
          tok = substr(rest, RSTART, RLENGTH)
          tlow = tolower(tok)
          if (pc ~ /[A-Za-z0-9._%+-]/ || nc ~ /[A-Za-z0-9_-]/) {
            out = out substr(rest, 1, RSTART)
            rest = substr(rest, RSTART + 1)
            continue
          }
          if (tlow ~ /\.(service|socket|target|mount|automount|swap|path|timer|slice|scope|device|so)$/) {
            out = out substr(rest, 1, RSTART + RLENGTH - 1)
            rest = substr(rest, RSTART + RLENGTH)
            continue
          }
          if (tlow ~ /\.so\.[0-9]+$/) {
            out = out substr(rest, 1, RSTART + RLENGTH - 1)
            rest = substr(rest, RSTART + RLENGTH)
            continue
          }
          out = out substr(rest, 1, RSTART - 1) "[REDACTED-EMAIL]"
          rest = substr(rest, RSTART + RLENGTH)
          total++
        }
        return out rest
      }

      # 13. Literal hostname match (case-insensitive, token-bounded, zero regex escaping hazards)
      function scrub_literal_host(line, low, target,   out, rest, rest_low, pos, pc, nc, tlen) {
        if (target == "" || index(low, target) == 0) return line
        tlen = length(target)
        out = ""; rest = line; rest_low = tolower(line)
        while ((pos = index(rest_low, target)) > 0) {
          pc = prev_ch(out, rest, pos)
          nc = next_ch(rest, pos, tlen)
          if (pc ~ /[A-Za-z0-9_-]/ || nc ~ /[A-Za-z0-9_-]/) {
            out = out substr(rest, 1, pos)
            rest = substr(rest, pos + 1)
            rest_low = substr(rest_low, pos + 1)
            continue
          }
          out = out substr(rest, 1, pos - 1) "[REDACTED-HOST]"
          rest = substr(rest, pos + tlen)
          rest_low = substr(rest_low, pos + tlen)
          total++
        }
        return out rest
      }

      {
        line = $0
        low = tolower(line)
        line = scrub_url_creds(line)
        line = scrub_auth(line, low)
        line = scrub_serial_eol(line, low)
        line = scrub_journal_mid(line)
        line = scrub_host_user_kv(line, low)
        line = scrub_kv(line, low)
        line = scrub_tokens(line)
        line = scrub_mid_literal(line, low)
        line = scrub_ip6(line)
        line = scrub_mac(line)
        line = scrub_ip4(line)
        line = scrub_email(line)
        line = scrub_literal_host(line, low, host_full)
        line = scrub_literal_host(line, low, host_short)
        print line
      }

      END {
        if (cnt_file != "") {
          printf "%d\n", total > cnt_file
          close(cnt_file)
        }
      }
    ' <"$file" >"$tmp"; then
      file_count=$(cat -- "$count_file" 2>/dev/null || echo 0)
      [[ $file_count =~ ^[0-9]+$ ]] || file_count=0
      total=$((total + file_count))
      rm -f -- "$count_file"
      mv -f -- "$tmp" "$file"
    else
      rm -f -- "$tmp" "$count_file"
      return 1
    fi
  done

  REDACT_LOG=$total
}

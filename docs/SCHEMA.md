# Bundle schema

What an `omnux-report` bundle contains, how it is redacted, and the rules
that keep numbers comparable across machines. Version 1 (tool 0.1.x).

## Layout

    manifest.txt                      tool version, timestamp, sysroot
    summary.txt                       triage lines (see vocabulary below)
    redaction-count.txt               number of substitutions applied
    logs/
      journal-current-boot.txt        this boot, every severity
      journal-previous-boot.txt       previous boot when present
      journal-error.txt               priority err..alert, all boots kept scoped
      journal-warning.txt             priority warning
      dmesg.txt                       kernel ring buffer
      journal-full.txt                ONLY with --logs full (can be huge)
    sysinfo/
      identity.txt                    model, compatible, chip revision/id
      cpu-memory-kernel.txt           uname, cpuinfo, MemTotal, cpufreq ranges
      software-versions.txt           os-release, key package versions,
                                      omarchy release marker if present
      firmware-chosen-properties.txt  device-tree /chosen property NAMES only
      block-devices.txt               lsblk tree (labels/types, no serials)
      nvme-controllers.txt            controller model+firmware (no serials)
      displays.txt                    connector status, EDID decode, backlight
      typec-usb.txt                   port roles, UDC list, dwc3 role files
      network.txt                     interfaces with addresses scrubbed
      audio.txt                       ALSA cards, PipeWire info, speaker safety
      gpu-state.txt                   /dev/dri nodes, EGL driver strings
    sep/                              SEP/TouchID evidence (structure only, no secrets)
      device-tree.txt                 SEP-related DT nodes: names + reg bytes
      dev-sys.txt                     /dev, /sys BUS matches (names only)
      modules.txt                     lsmod + modprobe.d hints re sep/touch
      firmware.txt                    kernel + model + /chosen names only
    benchmarks/                       only when benchmarks are enabled
      context.txt                     model + kernel + mesa versions
      cpu-openssl.txt                 openssl speed (aes-256-cbc, sha256)
      memory-dd.txt                   dd throughput probe
      storage-dd.txt                  512 MiB sequential write/read
      gpu-glmark2.txt                 opt-in (--benchmarks glmark|all)
      gpu-vulkaninfo.txt              opt-in (--benchmarks vkcube|all)
    adt/instructions.txt              only with --adt
    skipped/<name>                    one line each: what was not collected and why

Any single file larger than 50 MiB is truncated to its last 50 MiB with a
TRUNCATED header line, so a pathological journal cannot produce an
unattachable bundle.

## Redaction rules (default on; `--no-redact` disables)

Scrubbed everywhere, by pattern:
- MAC addresses → `XX:XX:XX:XX:XX:XX`

Scrubbed at collection time (never via global regex, to keep log structure
intact):
- interface addresses in `network.txt` → `a.b.c.d` / `v6`
- WiFi SSIDs → `[scrubbed]`

Never collected at all:
- serial numbers (disk, platform), WiFi/Bluetooth keys, NetworkManager
  secrets, `/etc/machine-id`
- SEP material: enrollment data, biometric templates, keys, tickets,
  nonces, AP/SEP nonces, TSS responses, FDR dictionaries. The `sep/`
  section captures only node names, register addresses, and driver/module
  presence — nothing that could reproduce security state.

Kept deliberately:
- filesystem UUIDs/PARTUUIDs (required for fstab/boot debugging)
- hostname and usernames (owners may edit bundles before attaching)

The prose-safety rule: secret scrubbing matches only `key=value` /
`key:value` forms. Journal sentences like "Forward Password Requests to
Wall" pass through untouched.

## Triage vocabulary

One line per subsystem: `LEVEL SUBSYSTEM detail`.

- `PASS` verified present and sane
- `INFO` neutral fact worth recording
- `WARN` degraded or missing; usually the bug being reported
- `FAIL` bundle is not from a usable state (e.g. non-Apple host)
- `SKIP` collection deliberately omitted (fixture mode, missing tool)

## Comparability rules for benchmarks

A benchmark file is only meaningful together with `benchmarks/context.txt`
(model, kernel release, mesa/linux-asahi package versions). When quoting a
number in an issue, quote the context block too.

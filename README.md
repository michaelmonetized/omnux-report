# omnux-report

One-command diagnostics bundle for Omnux on Apple Silicon.

`omnux-report` collects how a machine actually behaves and produces one
attachable `.tar.zst` + SHA256: logs at every severity, optional
benchmarks, full system architecture data, with owner-controlled redaction.
It runs from an installed Omnux system or the live USB, offline.

## Honest state

This repository contains scaffolding and a spec. It does not yet contain a
working tool. The normative spec is
[omnux#2](https://github.com/michaelmonetized/omnux/issues/2); nothing here
overrides it. No release will claim to work until one has run on real M1/M2/M3
hardware from the live image.

## Planned layout

    bin/omnux-report     the command (bash + busybox-safe core)
    lib/                 collectors: logs, sysinfo, benchmarks, adt-helper
    docs/SCHEMA.md       bundle layout + redaction rules
    test/                bundle-validation tests (run in a container)

## Principles

- Offline first: every collection path must work without a network.
- Consent before collection: print exactly what will be gathered; scrub
  serials, MACs, and keys unless `--no-redact`.
- Evidence over vibes: bundles carry machine context so numbers stay
  comparable across models, firmware, and kernel versions.

## License

MIT.

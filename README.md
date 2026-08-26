# omnux-report

One-command diagnostics bundle for Omnux on Apple Silicon.

`omnux-report` collects how a machine actually behaves and produces one
attachable `.tar.zst` + SHA256: logs at every severity, optional
benchmarks, full system architecture data, with owner-controlled redaction.
It runs from an installed Omnux system or the live USB, offline.

## State

`bin/omnux-report` works: on 2026-08-26 it produced a complete, redacted,
3.5 MB bundle on a real Apple-Silicon Omarchy machine (MacBook Pro 16-inch,
M1 Pro) and passed the synthetic-sysroot fixture test
(`test/fixture-test.sh`, 10 checks). The normative feature spec remains
[omnux#2](https://github.com/michaelmonetized/omnux/issues/2); see
[docs/SCHEMA.md](docs/SCHEMA.md) for the bundle format.

Not yet done: packaging into the mx-mac live image, glmark2/vulkaninfo
benchmarks validated on machines that have them installed, and an
owner-facing release.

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

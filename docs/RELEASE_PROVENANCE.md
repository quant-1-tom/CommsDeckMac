# Release provenance (BASE-05)

Release-mode record checked by [scripts/check-docs-gate.sh](../scripts/check-docs-gate.sh)
against the `VERSION` file and repository HEAD on every `v*` tag build. Task:
**P0 · BASE-05 · Automate documentation release gate**. Owner role: Release.

| Field | Value |
| --- | --- |
| Repo version (`VERSION`) | 0.19.0 |
| HEAD SHA | `3661c4175c01494c7d1fdca90656bf22256ece02` (`3661c41`) |
| HEAD subject | "Version 0.19.0" |
| HEAD commit date | 2026-12-05 16:18:33 +0000 |
| Commit count at capture | 147 |
| Working tree at capture | Dirty — `.github/workflows/self-check.yml`, `docs/adr/core-boundaries.md` and `scripts/ci-self-check.sh` present uncommitted (BASE-01/BASE-04 work); no `Sources/` changes |
| Recorded | 2026-12-05 |

## What this file pins

- The pairing of marketing version `0.19.0` with the exact HEAD commit that the
  capability matrix in [CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md) was
  verified against, extending the pinned record in
  [BASELINE.md](BASELINE.md) (which pinned 0.18.0 / `902bdde`).
- In release mode the gate fails when the `Repo version` row no longer matches
  the `VERSION` file or the `HEAD SHA` row no longer matches
  `git rev-parse HEAD`, so a release cannot ship with stale provenance.

## Update procedure

After each version bump or commit that changes a capability source file:

1. Refresh the `Repo version` and `HEAD SHA` rows above (full SHA from
   `git rev-parse HEAD`, short SHA in parentheses).
2. Refresh the `Verified:` date in [CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md)
   if any capability fact moved, and re-check the role table against
   [PROVIDER_ROLES.md](PROVIDER_ROLES.md).
3. Run `sh scripts/check-docs-gate.sh --release` before tagging `v*`.

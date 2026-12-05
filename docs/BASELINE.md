# Comms Deck — pinned baseline and provenance (BASE-01)

Task: BASE-01 · Priority P0 · Owner role QA · Recorded 2026-12-05T15:32:27Z.

Provenance record for the QuantShell / Comms Deck repository at the moment of
pinning. The source deck's review baseline was 0.17.0 / build 141; this record
pins the current state so later work (BASE-02–BASE-07, SEC-01…) runs against an
identifiable commit and configuration.

## Repository

| Field | Value |
| --- | --- |
| Remote | `https://github.com/quant-1-tom/CommsDeckMac.git` (origin) |
| HEAD SHA | `902bddebbbe08e858cc585b7b91d1bbdaad620db` |
| HEAD subject / author / date | "Version 0.18.0" · quant-1-tom \<quant.1.tom@icloud.com\> · 2026-12-05 15:25:30 +0000 |
| Branch / upstream | `main` → `origin/main`, in sync (no ahead/behind) |
| Dirty flag | Clean — `git status --porcelain` empty at capture |
| Commit count (build number source) | 145 |
| Local tags | stale: newest local tag is `v0.9.0`; `v0.16.x`–`v0.18.0` exist only on GitHub (verified via API, not fetched locally) |

## Version

| Field | Value |
| --- | --- |
| Repo version source (`VERSION`) | 0.18.0 |
| Build number (commit count, per `scripts/make-app.sh`) | 145 |
| Repo-built app `build/CommsDeck.app/Contents/Info.plist` | CFBundleShortVersionString 0.18.0 · CFBundleVersion 145 |
| Installed app under `/Applications` | **Not captured** — `/Applications` is outside this agent's sandbox (read denied). Owner should confirm the installed copy is 0.18.0 (145) or reinstall from the release DMG. |
| Local `dist/CommsDeck-0.18.0.dmg` SHA-256 | `82dbc27dbb79dc7a349f28b5a7300675e20d426ab5f90a10157fe86c39a8da77` |

Build-number caveat (DRIFT-04): the build number is `git rev-list --count
HEAD`, so any checkout of the same SHA reproduces 145, but an untagged rebuild
on another machine with extra local commits can collide or drift. Recording the
SHA plus dirty flag here makes the pairing unambiguous; a durable scheme is
deferred to BASE-05.

## Operating system

| Field | Value |
| --- | --- |
| macOS | 27.3 (Build 26C5047e), arm64 |

## Release

| Field | Value |
| --- | --- |
| Latest release (gh release list) | "Comms Deck 0.18.0" (Latest) · tag `v0.18.0` · published 2026-12-05T15:26:44Z |
| Tag `v0.18.0` commit SHA (GitHub API) | `902bddebbbe08e858cc585b7b91d1bbdaad620db` — **matches HEAD exactly** |
| Release assets | `CommsDeck-0.18.0.dmg`, `CommsDeck-0.18.0.dmg.sha256` |

## Toolchain and CLI versions

| Tool | Version |
| --- | --- |
| swift | Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1), swift-driver 1.168.6, target arm64-apple-macosx27.3.0 |
| xcode-select | `/Library/Developer/CommandLineTools` (Command Line Tools only; `xcodebuild` unavailable — full Xcode not installed) |
| git | 2.54.0 (Apple Git-157) |
| gh | 2.106.1 (2026-12-04) |
| claude | **Missing** — not found on this shell's PATH |
| codex | codex-cli 0.174.0 |
| devin | **Missing** — not found on this shell's PATH |
| grok | **Missing** — not found on this shell's PATH |
| vibe | **Missing** — not found on this shell's PATH (PATH-limited sandbox; usual install paths outside the sandbox could not be probed. HANDOFF.md records a vibe CLI in use, so treat as "not verified" rather than absent.) |

## Exact commands used (2026-12-05, repo `/Users/quant.1.tom/Desktop/GitHub/CommsDeckMac`)

```sh
git rev-parse HEAD
git status --porcelain            # empty output = clean
git branch --show-current
git rev-parse --abbrev-ref --symbolic-full-name '@{upstream}'
git rev-list --count HEAD
git describe --tags
git log -1 --format='%H%n%ci%n%an <%ae>%n%s'
git tag --points-at HEAD
cat VERSION
grep -A1 -E 'CFBundleShortVersionString|CFBundleVersion' build/CommsDeck.app/Contents/Info.plist
shasum -a 256 dist/CommsDeck-0.18.0.dmg
sw_vers ; uname -m
swift --version
xcode-select -p ; xcodebuild -version
git --version ; gh --version
claude --version ; codex --version ; devin --version ; grok --version ; vibe --version
gh release list --repo quant-1-tom/CommsDeckMac --limit 5
gh api repos/quant-1-tom/CommsDeckMac/git/refs/tags/v0.18.0
gh release view v0.18.0 --repo quant-1-tom/CommsDeckMac --json tagName,name,publishedAt,targetCommitish,assets
```

## Mismatches flagged

1. **Review baseline vs repository**: the review deck pinned 0.17.0 / build 141
   with six uncommitted changes; the repository is now 0.17→0.18.0 / build 145
   and clean. This record supersedes the deck numbers as the current baseline.
2. **Installed app version not captured**: `/Applications` is read-blocked for
   this agent, so the installed app's Info.plist could not be compared with the
   repo version (0.18.0 / 145). Listed as not verified above.
3. **Local tags stale**: the clone lacks tags `v0.16.1`–`v0.18.0`; `v0.18.0`
   was verified through the GitHub API only. A `git fetch --tags` by the owner
   would align local provenance checks.
4. **CLI availability**: claude, devin, grok and vibe were not found on this
   shell's PATH, though HANDOFF.md implies vibe and others are installed in
   usual paths outside the sandbox. Provider role verification (BASE-02) must
   re-check these from a full-user shell.
5. **Xcode absent**: only Command Line Tools are installed, so release builds
   rely on the SwiftPM toolchain; `xcodebuild`-based checks cannot run here.

## Acceptance criteria (BASE-01)

| Criterion | Status |
| --- | --- |
| Clean and dirty builds are distinguishable | **Met** — the record captures `git status --porcelain` (clean at capture) alongside HEAD SHA, commit count and build number; a dirty tree at capture time would appear as extra porcelain lines next to the same SHA. |
| Recorded SHA and configuration reproduce the build | **Partially met** — SHA, versions, OS and toolchain are recorded, and the repo-built `build/CommsDeck.app` at this state reports exactly 0.18.0 / 145, but an independent clean-machine rebuild was not executed in this task; full reproduction belongs to CI work (BASE-03 / REL-01). |
| Implementation item: archive redacted screenshots | **Not met (out of scope here)** — no screenshots were captured in this session; screenshot evidence (S1–S7) remains in the review deck. Owner should archive redacted screenshots alongside this record. |

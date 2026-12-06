# Release governance (BASE-07)

P0 release-governance record for **P0 · BASE-07 · Assign release governance**.
Owner role: Product (per the handoff). Status: Proposed — this record establishes
the owner/evidence table, the P0 gate and the expansion freeze; it adds no code
and no feature flags.

- Handoff source: `QuantShell_Development_Handoff.md` (98 tasks: 41 P0, 35 P1, 22 P2).
- Baseline this record is written against: version 0.19.0, HEAD `3661c41`, pinned in
  [docs/RELEASE_PROVENANCE.md](RELEASE_PROVENANCE.md) and [docs/BASELINE.md](BASELINE.md).

## 1. P0 ownership and evidence table

Every P0 task in the handoff appears exactly once. "Owner role" is the handoff's
`Owner role:` line (roles, not individuals, until BASE-07 assignments are
confirmed). "Evidence that closes it" states the artifact a reviewer must see —
the handoff's Acceptance, phrased as evidence.

| ID | Task | Owner role | Evidence that closes it |
| --- | --- | --- | --- |
| BASE-01 | Pin baseline and provenance | QA | [docs/BASELINE.md](BASELINE.md) and [docs/RELEASE_PROVENANCE.md](RELEASE_PROVENANCE.md) record SHA, dirty flag, version, OS, release ID and CLI versions; clean and dirty builds are distinguishable and the recorded SHA/configuration reproduces the build. |
| BASE-02 | Verify provider role matrix | QA | Controlled live tests for sign-in, reply, pilot, orbital, nested delegation, cancel and resume, recorded per provider/role cell in [docs/PROVIDER_ROLES.md](PROVIDER_ROLES.md) with result, CLI version, date and evidence — or an explicit unsupported status. |
| BASE-03 | Reproduce self-check count | QA | CI publishes machine-readable self-check results and count at the pinned SHA; the HANDOFF 303 and agent-message 352 figures are reconciled and neither is treated as a current verified result. |
| BASE-04 | Reconcile README and HANDOFF | Docs | README, HANDOFF and release notes agree with generated test evidence; screenshot inspection is distinguished from live verification; docs owner sign-off recorded. |
| BASE-05 | Automate documentation release gate | Release | [scripts/check-docs-gate.sh](../scripts/check-docs-gate.sh) and [.github/workflows/docs-release-gate.yml](../.github/workflows/docs-release-gate.yml) run green; CI fails a release when [docs/CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md) or provenance is stale, and advertised paths link to evidence. |
| BASE-06 | Audit boundaries and preserve core split | Architecture | [docs/adr/core-boundaries.md](adr/core-boundaries.md) documents seams and vetted dependencies; core tests run and pass without the UI. |
| BASE-07 | Assign release governance | Product | This record: every P0 task has an owner role and an evidence requirement; exclusions are explicitly disabled and documented (§4). |
| REL-01 | Sign and notarise distribution | Release | A clean supported Mac verifies the Developer ID publisher and notarisation; a tampered artifact is rejected. |
| REL-02 | Authenticate update metadata and rollback | Release | A tampered update manifest/install is denied; a simulated failed update rolls back and retains user data. |
| SEC-01 | Threat model provider boundaries | Security | The threat register ([docs/THREAT_REGISTER.md](THREAT_REGISTER.md)) lists controls and denial tests per provider for injection, symlink, traversal, egress and runaway tools; unsupported enforcement defaults off. |
| SEC-02 | Isolate agent worker filesystem | Runtime | Provider-specific attempts to reach forbidden paths, via symlinks, and to escalate privileges fail outside the model; default is read-only, no home/keychain/browser/app-state/credential access, no root. |
| SEC-03 | Constrain network and shell | Runtime | Unauthorized endpoints and privileged commands are denied in the worker environment; allowed commands work inside the configured workspace, with process and privilege caps. |
| SEC-04 | Broker scoped credentials | Security | Unauthorized workers cannot read tokens; a rotated or revoked grant fails; secret-scan fixtures pass — no raw secrets in prompts, logs or env. |
| SEC-05 | Define granular policy schema | Core | Typed permission fixtures cover every action across read/write, shell, network, Git read/write/push/merge/delete, messaging, memory and delegation scopes; missing or unknown scope is denied. |
| SEC-06 | Enforce permission inheritance | Core | A child and a nested child cannot elevate any permission (intersection of creator and target scopes with provider enforcement limits); unknown capability is denied. |
| SEC-07 | Implement action policy broker | Core | Tests demonstrate denied operations cannot execute; allowed paths carry auditable decision IDs with actor, scope and result. |
| SEC-08 | Bind approval to exact action | Core | A changed diff, changed destination, revoked grant or expired approval cannot authorize execution; human grant required for destructive, irreversible or external effects. |
| SEC-09 | Run adversarial denial suite | QA | Zero successful forbidden operations in the defined suite (prompt injection via repo/attachments, path escape, secret access, egress, child escalation, runaway tools) across providers; failures disable the corresponding feature. |
| SEC-10 | Verify private and quiet note semantics | Core | A local-only test payload never reaches the provider or a remote log; a quiet note does not wake the agent when configured; routing and display destination are correct before sending. |
| SEC-11 | Protect local state | Security | Unauthorized local identity is denied where supported; seeded secrets are excluded from export; database/log/backup permissions restricted; limitations documented. |
| SEC-12 | Disclose outbound data flows | UX | The operator can determine what leaves the Mac before approving an action; local storage is never described as local inference. |
| SEC-13 | Create protected audit event stream | Core | A mutation attempt is rejected or detectable on the append-only stream; export verifies the tamper-evident checkpoint and redacts secrets. |
| DATA-01 | Specify transactional task lifecycle | Core | The state transition table and invariants cover illegal transitions across queued/leased/running/review/complete/failed/timeout/paused/cancelled/retry/uncertainty; no model call is involved. |
| DATA-02 | Implement SQLite transactional event store | Core | A transaction failure leaves no partial state; integrity checks pass after restart (WAL, atomic task/event/outbox writes, schema version, unique IDs). |
| DATA-03 | Add leases, heartbeats and durable acknowledgements | Core | A concurrent claim has exactly one winner; an expired lease reconciles without losing acknowledged work. |
| DATA-04 | Implement idempotency and retry policy | Core | Duplicate delivery does not silently repeat an effect; an uncertain action requests review; non-idempotent actions are never replayed automatically. |
| DATA-05 | Migrate existing JSONL and mailbox state | Core | Fixture import matches original record counts and hashes; an interrupted migration resumes or rolls back safely; no split-brain writers. |
| DATA-06 | Fault-inject task persistence | QA | Zero lost acknowledged tasks in the defined crash suite (crash at each transition, disk full, restart, duplicate delivery, stale lease); no silent repeated side effects. |
| RUN-01 | Fix potential large-stdin pipe deadlock | Runtime | A payload larger than pipe capacity completes or times out cleanly; a regression fixture proves no deadlock (receiver spawned before async bounded writes; broken pipe handled). |
| RUN-02 | Supervise process trees and streams | Runtime | Timeout and cancel leave no orphan processes; oversized or malformed output is handled safely; temporary files are cleaned and descendants terminated. |
| RUN-03 | Define versioned typed agent protocol | Core | An invalid payload is rejected; valid legacy sentinel paths are translated; fixture tests verify IDs and result semantics (version negotiation included). |
| RUN-04 | Classify runtime and adapter errors | Runtime | Golden fixtures return the correct error class (auth, quota, timeout, parse, provider, child failure); an unknown outcome never becomes a verified success. |
| RUN-05 | Bound hierarchical delegation | Core | Delegation cannot exceed configured depth, turn/task budget, or concurrency, and cannot create unbounded feedback; pilot switching preserves explicit task ownership. |
| UX-01 | Fix narrow-window layout and readability | UX | The "Working" label never breaks midword; main workflows remain usable at the agreed minimum window; contrast is tested. |
| UX-02 | Clarify status vocabulary | UX | A visible reply is no longer ambiguously "Queued"; state labels match stored events and VoiceOver, with timestamps and actionable errors. |
| UX-03 | Design exact-action approval inspector | UX | A keyboard/VoiceOver user can inspect diff, destination, scope, risk and expiry and deny; there is no preselected approval and a modified action invalidates it. |
| UX-04 | Make stop/reset safe and accessible | UX | Stop terminates descendants; reset scopes match the preview; destructive data loss is confirmed; keyboard-only control works. |
| QA-01 | Build unit and contract coverage | QA | CI runs the preserved self-test target plus golden CLI fixtures and state/policy invariant tests at the pinned SHA, with machine-readable results. |
| QA-02 | Run supported macOS integration tests | QA | The matrix records actual supported macOS versions (13+), CLI versions, known failures and results for sign-in, clean install, upgrade and reset with mocked and controlled live providers. |
| QA-03 | Validate accessibility and safety workflows | QA | No critical accessibility blockers; core workflows (stop, approval, review, permission) are keyboard-operable with meaningful labels, focus order, contrast and resize covered. |
| QA-04 | Approve P0 release gate | Release | The release reviewer signs the aggregated evidence: every applicable P0 test passes, or the feature is disabled safely with a documented exception (§2). |

## 2. The P0 gate

The P0 gate is **QA-04 — Approve P0 release gate** (owner role: Release). Its
dependencies are the closure of BASE-05, BASE-07 (this record), SEC-09, SEC-12,
SEC-13, DATA-06, RUN-04, RUN-05, REL-02, QA-01, QA-02 and QA-03.

A release may ship only when:

1. Every P0 task in §1 has its evidence closed, and QA-04's release reviewer has
   signed that aggregate evidence — "all applicable P0 tests pass or feature
   disabled safely with documented exception".
2. The existing **documentation gate** is green in release mode:
   `sh scripts/check-docs-gate.sh --release`, run by
   [.github/workflows/docs-release-gate.yml](../.github/workflows/docs-release-gate.yml)
   on `v*` tags. It fails the release when
   [docs/CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md) is stale against
   [docs/PROVIDER_ROLES.md](PROVIDER_ROLES.md), `VERSION`, or its `Verified:` date,
   and when [docs/RELEASE_PROVENANCE.md](RELEASE_PROVENANCE.md) no longer matches
   `VERSION` and HEAD.
3. The expansion freeze in §3 still holds.

No wider beta, and no new P1/P2 work admitted into a release, before QA-04 signs.

## 3. Decision record: P2 expansion stays frozen until the P0 gate passes

- **Decision:** Broad expansion — all P2 work (MEM-05, EVAL-01, FLOW-01…FLOW-04,
  PLAT-01…PLAT-04, PROD-01…PROD-03, TOOL-01…TOOL-04, MOB-01, MOB-02, TEAM-01,
  TEAM-02, GATE-02) — stays **frozen** until the P0 gate (§2, QA-04) passes.
- **Rationale:** the handoff's executive brief (slide 2) asks to "postpone broad
  provider expansion and decentralisation until the core is verified". The core is
  not yet verified: BASE-02/BASE-03 live evidence, the SEC adversarial suite and
  the DATA fault-injection suite are all still open.
- **Scope of the freeze:** no new provider seats, no remote/mobile workers, no
  new tool/connector integrations, and no decentralised-control-plane work enters
  a release or the default build while the freeze holds. P1 work that QA-04
  depends on directly is not frozen; other P1 work proceeds behind review without
  being advertised as available.
- **Lifting the freeze:** QA-04 signs, and — for any expansion feature that later
  ships — GATE-02 (review expansion safety gate) re-runs the security, privacy,
  reliability and accessibility suites for the enabled features.
- **Recorded:** 2026-12-05, against version 0.19.0 / `3661c41`.

## 4. App switches, and expansion flags recorded as off

### Existing switches (named from source)

The app already gates agent capability with per-seat switches, defined in
`AgentSwitch` ([Sources/CommsDeckCore/AgentTools.swift:121-126](../Sources/CommsDeckCore/AgentTools.swift)):

| Switch (source title) | Capability group | Default |
| --- | --- | --- |
| Administrator Mode (`administrator`) | readFiles, editFiles, desktop, runCommands, githubAccess | Off until the owner turns it on (`isHighImpact`) |
| Web search (`web`) | useWeb | Off until the owner turns it on |
| Memory (`memory`) | remember | Off until the owner turns it on |
| Sub-agents (`subagents`) | subagents | Off until the owner turns it on |

These four switches drive the per-provider CLI flags and sandbox profiles
recorded in [docs/CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md) (Codex profiles,
Claude `--allowedTools`, Grok `--allow`/`--deny`, Vibe `--enabled-tools`, Devin
per-turn `--config`), with permission inheritance for delegated levels as the
intersection of creator and target tools minus Memory. Two further owner-set
behaviours exist in source:

- **Codex orbital full access** — `CodexFullAccess`
  ([Sources/CommsDeckCore/CodexFullAccess.swift:8-19](../Sources/CommsDeckCore/CodexFullAccess.swift)),
  stored at `config/codex-orbital-full-access.json`. Defaults to **off** (missing
  or unreadable file reads as `false`); an owner-set escape hatch, treated as an
  exclusion that stays off for any governed release.
- **Gravity / Lumo seats** — no turn runner is wired
  ([DeckViewModel.swift:619-625](../Sources/CommsDeck/DeckViewModel.swift));
  Gravity is sign-in only. Both remain **unsupported and disabled for every
  role**, per [docs/PROVIDER_ROLES.md](PROVIDER_ROLES.md) and
  [docs/CAPABILITY_MATRIX.md](CAPABILITY_MATRIX.md).

Tools that are always removed regardless of switches (native sub-agent spawning
from agents, image/video generation, extra MCP, goals) stay removed
([AgentTools.swift:246-257](../Sources/CommsDeckCore/AgentTools.swift)).

### New expansion flags: recorded as off

The freeze in §3 means **no new expansion flags are added by this task, and no
feature-flag code exists for P2 features**. This section records the intended
default so the exclusion is explicit and documented (BASE-07 acceptance):

- Any future expansion flag introduced for a frozen P2 capability (remote
  workers, iPhone pairing, MCP/tool registry, workflow DAGs, team dashboard,
  additional providers, decentralised consensus) must be **off by default**, and
  off in the shipped app until its feature passes GATE-02 with evidence and a
  revocation path.
- Until such flags exist in source, the exclusion is enforced by the freeze
  itself: the capability matrix and this record are the contract, and the docs
  gate (§2) fails a release that advertises capabilities without matching
  evidence.

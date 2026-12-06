# Capability matrix (BASE-05)

Documentation release gate record for **P0 · BASE-05 · Automate documentation
release gate**. Owner role: Release. This matrix is the single advertised
summary of what each provider seat can do; the gate in
[scripts/check-docs-gate.sh](scripts/check-docs-gate.sh) fails a release or
pull request when this file goes stale against the evidence below.

- **Version checked:** 0.19.0
- **Verified:** 2026-12-05 (against HEAD `3661c41`, see
  [docs/RELEASE_PROVENANCE.md](docs/RELEASE_PROVENANCE.md))
- **Evidence:**
  [docs/PROVIDER_ROLES.md](docs/PROVIDER_ROLES.md) (file:line source trace per cell) ·
  [docs/BASELINE.md](docs/BASELINE.md) (pinned repository/OS/toolchain provenance) ·
  [.github/workflows/self-check.yml](.github/workflows/self-check.yml) (the CI suite every claim must survive)

## Role matrix: provider × role

Mirrors the source-verified table in [PROVIDER_ROLES.md](docs/PROVIDER_ROLES.md)
("Role matrix: provider × role"). The gate script compares the two tables and
fails when they disagree.

| Provider | Answer | Pilot | Orbital | Suborbital |
| --- | --- | --- | --- | --- |
| Claude | Yes | Yes | Yes | Yes |
| Codex | Yes | Yes | Yes | Yes |
| Grok | Yes | Yes | Yes | Yes |
| Vibe | Yes | No | Yes | Yes |
| Devin | Yes | No | Yes | Yes |
| Gravity | No | No | No | No |
| Lumo | No | No | No | No |

The pilot is elected from the pilot set (`Seats.swift:187`, codex/claude/grok
only) by quota (`Pilot.swift:42-56`); orbitals and suborbitals are gated by the
creator's and target's Sub-agents switches (`Subagents.swift:685-720`) and nest
exactly one level deep (`Subagents.swift:190-193,704-708`) within budgets of
6 open orbitals, 3 suborbitals per orbital and 9 suborbitals in total
(`OrbitBudget.swift:15-17`).

## Auth, tools and sandbox per provider

| Provider | Auth | Tools and switches | Sandbox | Limitations |
| --- | --- | --- | --- | --- |
| Codex | Owner's OpenAI sign-in via `codex` CLI (`codex/auth.json`) | Four switches (Administrator Mode, Web search, Memory, Sub-agents, `AgentTools.swift:121-126`); `--allow`/`--deny` plus `--disallowed-tools` per policy (`AgentTools.swift:259-286`) | Sandbox **profiles** written to `codex/config.toml` per turn: read / write / network-write / github, each with a `*-desktop` twin; shared denied-path list (`CodexSandbox.swift:99-114`, `AgentSandbox.swift`) covering the other CLI homes (claude, vibe, devin, github), the other seats' `agents/<seat>` work folders and `**/auth.json`/`**/.credentials.json` globs, with `agents/` itself left readable; the list is proven under a real `sandbox-exec` profile (forbidden read, workspace symlink to a denied path, write escape and `sudo` all denied, workspace stays writable — `SandboxEnforcementChecks.swift`) | Orbital/suborbital turns get `fullAccess` when the owner's `config/codex-orbital-full-access.json` flag is true (`CodexFullAccess.swift:8-19`, `Subagents.swift:634-645`) — an owner-set escape hatch, off by default; other orbitals' `agents/subagent-runs/*` folders are not denied |
| Claude | Owner's Claude Code sign-in via `claude` CLI | Same four switches; `--allowedTools` built from the policy (`ClaudeCLI.swift:147-152,181`) | **No OS file sandbox** (HANDOFF open item 16); workdir only | No sandbox is the main gap; Desktop via `--add-dir` only |
| Grok | Owner's xAI sign-in via `grok` CLI (`grok/auth.json`) | Same four switches; `--allow`/`--deny` plus `--disallowed-tools` (`AgentTools.swift:259-286`, applied `GrokTurn.swift:118`) | **Sandbox disabled on every turn** (`GrokTurn.swift:32-34,110`) — the sandbox made Grok's own sign-in file unreadable | No file sandbox; Desktop via `--add-dir` only on a new session (`GrokTurn.swift:113-116`) |
| Vibe | Mistral Vibe sign-in checked by `vibe-acp` (`VibeCLI.swift`) | `--enabled-tools` lists only tools whose switch is on, plus `todo` (`VibeTurn.swift:100,160`) | Workdir confinement by native file rules, `outside_workdir = deny` (`VibeTurn.swift:19-24`); `--approval-policy ask` denies approval-needing calls headlessly (`VibeTurn.swift:157`); `--max-tokens` cap | Not in the pilot set (`Seats.swift:187`); memory/plan usage shows "Usage unavailable" when the account reports no budget |
| Devin | Owner's Cognition sign-in via `devin` CLI | Per-turn `--config` JSON with permission rules `read/grep/glob/edit/exec/Fetch` per switch, workspace-read deny when Desktop is off (`DevinTurn.swift:30-56,107-114`) | `--permission-mode normal` plus the per-tool permission rules; no OS file sandbox; a pre-spawn launch gate refuses the turn before any process starts when the rule set would allow a privileged command, `Fetch(*)`, or a non-allowlisted `https://` host (`DevinTurn.configDenial`, applied `DevinTurn.swift:139-142`) | No Memory switch in the UI (README known issue); not in the pilot set; `curl` inside `exec` is not host-scoped (a host-based `sandbox-exec` network profile is not possible — see `THREAT_REGISTER.md` X16) |
| Gravity | Sign-in only via `SignInSeatDispatcher` (`SignInSeat.swift:12-22`) | None — no runner is wired (`DeckViewModel.swift:624`) | None | Sign-in-only placeholder: connected in Accounts, no turn runner, unsupported for every role |
| Lumo | Catalog seat, pull-only MCP (`Seats.swift:20-24,124`) | Pull-only MCP, no switches | None | No runner wired (`DeckViewModel.swift:619-625`); cannot answer or run turns |

Rules that hold across every provider:

- GitHub access implies shell: `grantsShell` is true when `.githubAccess` is on
  and `gh` is put first on `PATH` (`AgentTools.swift:236,240,288-296`).
- Always-removed tools (native sub-agent spawning, image/video generation,
  extra MCP, goals) apply to all providers regardless of switches
  (`AgentTools.swift:246-257`).
- Permission inheritance for delegated levels is the **intersection** of
  creator and target tools minus Memory; orbitals keep Sub-agents only when
  both sides have it on; suborbitals never keep it (`Subagents.swift:177-193`).
- Shell egress is not host-scoped on any provider: the shared allow-list
  (`AgentSandbox.egressAllowlist`) reaches only the Fetch tool rules and the
  Devin worker launch gate; a host-scoped `sandbox-exec` network profile was
  tested and seatbelt rejects named hosts (`THREAT_REGISTER.md` X16).

## How this file is kept honest

- [scripts/check-docs-gate.sh](scripts/check-docs-gate.sh) verifies this
  matrix exists, carries a `Verified:` date and the current `VERSION`, links
  the three evidence files above, and agrees with the role table in
  [PROVIDER_ROLES.md](docs/PROVIDER_ROLES.md).
- [.github/workflows/docs-release-gate.yml](.github/workflows/docs-release-gate.yml)
  runs that check on pull requests (failing when a capability file changes
  without a matrix update), on `v*` tags (release mode, which also checks
  [RELEASE_PROVENANCE.md](docs/RELEASE_PROVENANCE.md) against `VERSION` and HEAD),
  and on `workflow_dispatch`.
- Capability source files the gate watches: `Sources/CommsDeckCore/Seats.swift`,
  `Subagents.swift`, `SubagentStore.swift`, `AgentTools.swift`,
  `AgentSandbox.swift`, `CodexSandbox.swift`, `OrbitBudget.swift`,
  `GrokTurn.swift`, `CodexTurn.swift`, `ClaudeCLI.swift`, `VibeTurn.swift`,
  `DevinTurn.swift`, `Pilot.swift`, plus `VERSION` and `docs/PROVIDER_ROLES.md`.

## Not verifiable from source

Live sign-in, pilot turn, orbital launch, cancel and resume behaviour per
provider, with CLI versions captured at run time, remains outstanding — the
same live-run list as [PROVIDER_ROLES.md](docs/PROVIDER_ROLES.md). Cell statuses
here are source-verified only.

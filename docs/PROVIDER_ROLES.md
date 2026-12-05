# Provider role matrix (BASE-02)

Record for the handoff task **P0 · BASE-02 · Verify provider role matrix**.
Owner role: QA. Status: source-verified; live-run evidence outstanding (see
“Not verifiable from source”).

- **Provenance:** repository `CommsDeckMac`, branch `main`, commit
  `902bddebbbe08e858cc585b7b91d1bbdaad620db` (v0.18.0, 6 commits after
  `v0.16.2`). Traced 2026-12-05 against the working tree; the dirty files at
  the time (`scripts/make-app.sh`, `Resources/`, staged `docs/BASELINE.md`)
  do not touch any file cited below.
- **Method:** static trace of the Swift source only. No provider sign-ins,
  turns, or live sub-agent runs were started, per the task's Don't rules.
  `DeckViewModel.swift` line references were re-checked against the working
  tree on the trace date, while another agent was adding a task scheduler to
  that file; those refs may drift if it keeps moving. Core-file refs are
  against HEAD `902bdde` and stable.
- Every cell and claim carries a `file:line` reference into
  `Sources/CommsDeckCore` unless another folder is named.

## Role matrix: provider × role

"Answer" = answers notes in the feed. "Pilot" = can hold the pilot role and
run the owner conversation. "Orbital" = can be started by the pilot with
`[[subagent: …]]`. "Suborbital" = can be started one level deep by an orbital.

| Provider | Answer | Pilot | Orbital | Suborbital | Cell source |
| --- | --- | --- | --- | --- | --- |
| Claude | Yes | **Yes** | Yes | Yes | seat `claude` `Seats.swift:109`; pilot set `Seats.swift:187`; its dispatcher owns a `PilotDispatcher` `ClaudeDispatcher.swift:26-27`; turn runner + `SubagentExecutor` `ClaudeDispatcher.swift:4,61,189`; in `Subagents.kinds` `Subagents.swift:80` |
| Codex | Yes | **Yes** | Yes | Yes | seat `codex` `Seats.swift:101`; pilot set `Seats.swift:187`; `PilotDispatcher` `CodexDispatcher.swift:50-51`; turn runner + executor `CodexDispatcher.swift:12,88,226`; kinds `Subagents.swift:80` |
| Grok | Yes | **Yes** | Yes | Yes | seat `grok` `Seats.swift:131`; pilot set `Seats.swift:187`; `PilotDispatcher` `GrokDispatcher.swift:96-97`; turn runner + executor `GrokDispatcher.swift:55,134,243`; kinds `Subagents.swift:80` |
| Vibe | Yes | **No** | Yes | Yes | seat `vibe` `Seats.swift:117`; answers notes `VibeDispatcher.swift:4-5,47,53`; executor `VibeDispatcher.swift:4,120,128`; kinds `Subagents.swift:80`; **not** in the pilot set `Seats.swift:187` and has no `PilotDispatcher` (none in `VibeDispatcher.swift`) |
| Devin | Yes | **No** | Yes | Yes | seat `devin` `Seats.swift:145`; answers notes `DevinDispatcher.swift:6,47`; executor `DevinDispatcher.swift:6,120,128`; kinds `Subagents.swift:80`; not in pilot set `Seats.swift:187`, no `PilotDispatcher` |
| Gravity | **No** | No | No | No | seat `gravity` `Seats.swift:138`; connected via `SignInSeatDispatcher` only, `hasWork() == false` `SignInSeat.swift:12-22`; wired with no executor `DeckViewModel.swift:624`; absent from kinds `Subagents.swift:80` |
| Lumo | No | No | No | No | catalog seat, pull-only MCP, `Seats.swift:124` and `SeatDeliveryMode.pullOnlyMCP` `Seats.swift:20-24`; no runner is wired for it in `DeckViewModel.swift:619-625` |

### Role rules that hold across every provider

- The pilot is **elected**, not hard-coded at runtime: candidates come from
  `Seats.pilotSeats(among:)` (`Seats.swift:190-192`), filtered to the pilot set
  at `Seats.swift:187`, then `PilotElection.select` ranks by remaining quota,
  keeping the incumbent if it can still serve (`Pilot.swift:42-56`). The view
  model feeds it signed-in configured seats only (`DeckViewModel.swift:763-767`,
  election at `DeckViewModel.swift:787`).
- Orbital/suborbital eligibility is gated at each launch, not at sign-in: the
  creator's **Sub-agents switch** and the target's must both be on
  (`Subagents.turnSetup`, `Subagents.swift:685-720`; the same two gates in the
  deterministic orbital picker `OrbitalChoice.swift:103-116`).
- Nested delegation is exactly one level deep: an orbital may start
  suborbitals only if its launch-time policy still has `.subagents` and the
  per-orbital budget is above zero (`Subagents.swift:704-708`); a suborbital's
  role (`SubagentRole.suborbital`, `Subagents.swift:271`) strips `.subagents`
  from its own policy, so it cannot start anything
  (`Subagents.suborbitalPolicy`, `Subagents.swift:190-193`).
- Budgets (defaults, owner-settable and clamped): 6 orbitals open, 3
  suborbitals per orbital, 9 suborbitals in total, and 5 open legacy
  sub-agents per seat (`OrbitBudget.swift:15-17,52-56`; `Subagents.swift:76`;
  enforced at `SubagentStore.swift:634-635,676-680`).
- Permission inheritance: every delegated level's tools are the **intersection**
  of creator and target, minus Memory; orbitals keep Sub-agents only when both
  sides have it on; suborbitals never keep it (`Subagents.swift:177-193`).
- Cancel and handover: a pilot turn is cancelled when the pilot epoch changes
  (`PilotDispatcher.swift:114-121`); an accepted task keeps its requesting
  seat's permissions across a handover (`Subagents.swift:700-702`); a failed
  pilot request is retried when new work or the role arrives
  (`PilotDispatcher.swift:7-8,43`).

## Tools and switches each provider respects

Eight capabilities exist (`AgentCapability`, `AgentTools.swift:28-40`), shown
as four switches on the Accounts card (`AgentSwitch`, `AgentTools.swift:121-126`:
Administrator Mode, Web search, Memory, Sub-agents). Every switch starts off
(`AgentTools.swift:9`). Enforcement differs per CLI:

| Provider | How switches are enforced | Resume / continue | Source |
| --- | --- | --- | --- |
| Grok | `--allow` / `--deny` rules plus `--disallowed-tools` from `AgentToolPolicy.cliArguments` (`AgentTools.swift:259-286`, applied `GrokTurn.swift:118`); `--sandbox disabled` on every turn, so there is **no file sandbox** (`GrokTurn.swift:34,110`); Desktop via `--add-dir` only on a new session (`GrokTurn.swift:113-116`); memory/workflow env vars `AgentTools.swift:288-296` | `-s <uuid>` / `-r <uuid>` session store (`GrokTurn.swift:9-11,47-62`) | `GrokTurn.swift:103-118,240-242` |
| Codex | Sandbox **profiles** written to `codex/config.toml` and chosen per turn from the policy: read / write / network-write / github, each with a `*-desktop` twin (`CodexSandbox.swift:99-114`, install `CodexDispatcher.swift:101,147,244`); denied-path list shared with other CLIs (`AgentSandbox.swift`) | `codex exec resume <id>` (`CodexTurn.swift:12,123`) | `CodexSandbox.swift:53-114` |
| Claude | `--allowedTools` built from the policy (`ClaudeCLI.swift:147-152,181`); Desktop via `--add-dir` (`ClaudeCLI.swift:183`); no OS file sandbox (HANDOFF Open item 16) | `--resume <sessionID>` when the id is a UUID (`ClaudeCLI.swift:175-176`) | `ClaudeCLI.swift:147-183` |
| Vibe | `--enabled-tools` per switch (only tools whose switch is on, plus `todo`; `VibeTurn.swift:100,160`); `--approval-policy ask` denies approval-needing calls headlessly (`VibeTurn.swift:157`); workdir confinement by rules, `outside_workdir = deny` (`VibeTurn.swift:19-24`); Desktop via `--add-dir` (`VibeTurn.swift:159`); `--max-tokens` cap (`VibeTurn.swift:183`) | `--resume <sessionID>` (`VibeTurn.swift:184`) | `VibeTurn.swift:148-161,181-188` |
| Devin | Per-turn `--config` JSON with permission rules `read/grep/glob/edit/exec/Fetch` per switch, and a workspace-read deny when Desktop is off (`DevinTurn.swift:30-47,50-56,107-114`); `--permission-mode normal` (`DevinTurn.swift:62`); no Memory switch in the UI (README Known-issue wording) | `--continue` on the saved conversation (`DevinTurn.swift:68`; saved at `DevinCLI` session store) | `DevinTurn.swift:59-70,89-114` |

Special cases a doc must not lose:

- **Codex orbital/suborbital full access.** When the owner's
  `config/codex-orbital-full-access.json` flag is true, Codex orbital and
  suborbital turns are launched with `fullAccess`, recorded per launch
  (`CodexFullAccess.swift:8-19`; consulted `Subagents.swift:634-645`; threaded
  through `SubagentTurnRequest.fullAccess` `Subagents.swift:647-652`).
- **GitHub access implies shell** on every provider: `grantsShell` is true when
  `.githubAccess` is on, and the gh bin is put first on `PATH`
  (`AgentTools.swift:236,240`; env `AgentTools.swift:288-296`).
- **Always-removed tools** (native sub-agent spawning, image/video generation,
  extra MCP, goals) apply to all providers regardless of switches
  (`AgentTools.swift:246-257`).
- The **Vibe orbital** previously on `feature/vibe-orbital` is merged:
  `VibeDispatcher.swift` and `VibeTurn.swift` are tracked on `main`
  (git log for both files reaches `main`'s HEAD via `5e96e0c`, `5f7ee39`).

## Discrepancies found (for the Docs orbital to fix)

1. **AGENTS.md:24-25** — "Vibe, Gravity, and Devin use
   `SignInSeatDispatcher`… These sign-in-only placeholders … [have] no turn
   runner." Stale: Devin has a real turn runner and executor
   (`DevinDispatcher.swift:6-8,47,120,128`, wired `DeckViewModel.swift:625,631-632`).
   Only Gravity still uses `SignInSeatDispatcher` (`DeckViewModel.swift:624`).
2. **Sources/CommsDeckCore/SignInSeat.swift:6** — header comment says
   "Gravity and Devin use this until a turn runner exists for them." Devin's
   runner now exists (same evidence as above).
3. **Sources/CommsDeckCore/OrbitalChoice.swift:8-12** — header comment says the
   hard-coded kinds list "over-reports executor-less seats such as `devin`."
   Devin now has a registered executor, so the comment is stale (the fallback
   list and the registered list happen to contain the same five seats today).
4. **AGENTS.md:35** — "Both files are currently on the feature branch only"
   (about `VibeDispatcher.swift` / `VibeTurn.swift`). They are merged to
   `main`; the line should be dropped.
5. **HANDOFF.md:203-205** — "Three switches per agent. The Accounts card shows
   `AgentSwitch` (Administrator Mode, Web search, Memory)." There are **four**
   switches since Sub-agents was added (`AgentTools.swift:121-126`); the README
   (line 98) already lists four.
6. **Sources/CommsDeckCore/AgentTools.swift:159** — the Sub-agents switch
   detail text says "start Claude, Codex, Grok or Vibe as sub-agents", but the
   kinds list also includes **Devin** (`Subagents.swift:80`), and Devin can be
   started today. In-app wording, not README/HANDOFF, but owner-visible.
7. **Non-issues confirmed for the record:** README:23 ("Gravity … doesn't
   answer notes yet"), README:52 ("Pilot (Claude, Codex or Grok)"), README:26-28
   (budget 6/3/9) and HANDOFF's five answering agents all **match** the source.

## BASE-02 acceptance criteria not met without a live run

The handoff's acceptance line is: "Each provider/role cell has result, CLI
version, date and evidence or explicit unsupported status," and its
implementation calls for controlled live tests of sign-in, reply, pilot,
orbital, nested delegation, cancel and resume. This record supplies the
**status** half of every cell from source, but cannot supply CLI versions,
dates of live runs or behavioural evidence. Outstanding live checks, matching
the task's "Don't start live provider runs":

- Sign-in and reply for each of the five answering providers, with the CLI
  version captured at run time.
- Pilot turn, handover and epoch-cancel for Claude, Codex and Grok.
- Orbital and suborbital launches per provider, including the Codex
  full-access flag path and Devin as an orbital/suborbital (the newest path).
- Cancel and resume per provider (`--resume`/`-r`/`resume`/`--continue`
  behaviour against the real CLIs).
- Gravity remains "sign-in only, unsupported for every role" until a runner
  exists (`SignInSeat.swift:12-22`) — that part needs no live run.

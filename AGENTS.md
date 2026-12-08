# Comms Deck agent map

[Package.swift](Package.swift) defines the SwiftUI app, the UI-free core, and the
self-check executable. [HANDOFF.md](HANDOFF.md) provides historical context.

## Where to work

Use a worktree when the destination and the clone's Git metadata are both writable.
From that clone, run `git worktree add ../wt-agent-map -b docs/agent-map main`,
substituting your own names and base. Otherwise clone inside your assigned workspace.
See `Sources/CommsDeckCore/SubagentStore.swift:444` (the orbital run folder) and
`Sources/CommsDeckCore/CodexSandbox.swift:58` (the Codex deny list).

Update this map in the same change when behavior moves. Use repository-relative
Markdown links for file paths so the self-check can validate them.

## Where to look

- **Seats and sign-in** — [Seats.swift](Sources/CommsDeckCore/Seats.swift) defines
  seat descriptors and the note-answering set. [AccountsScreen.swift](Sources/CommsDeck/AccountsScreen.swift)
  and [AccountsModel.swift](Sources/CommsDeck/AccountsModel.swift) handle Accounts UI and state.
  [AgentCLI.swift](Sources/CommsDeckCore/AgentCLI.swift) contains shared CLI support.
  [VibeCLI.swift](Sources/CommsDeckCore/VibeCLI.swift) checks ACP auth status.
  [DeckViewModel.swift](Sources/CommsDeck/DeckViewModel.swift) wires the runtimes.
  Gravity uses [SignInSeatDispatcher](Sources/CommsDeckCore/SignInSeat.swift):
  a sign-in-only placeholder that can appear connected in Accounts while having
  no turn runner or orbital executor. Vibe and Devin answer notes through their
  own dispatchers (see below). Plan usage comes from a source per seat in
  [AccountUsageSources.swift](Sources/CommsDeckCore/AccountUsageSources.swift):
  Grok, Codex, Claude, and Vibe each have one. Vibe's comes from `vibe-acp`'s
  `_account/read` (the monthly Vibe Code budget from Mistral's billing API) and
  says "Usage unavailable" when the account reports no budget.
  [AccountUsagePanel.swift](Sources/CommsDeck/AccountUsagePanel.swift) shows plan windows
  only, never context; [AccountUsageChecks.swift](Sources/CommsDeckSelfTest/AccountUsageChecks.swift) checks this.
- **Vibe orbital** — [VibeDispatcher.swift](Sources/CommsDeckCore/VibeDispatcher.swift)
  handles signed-in notes and delegated turns, and [VibeTurn.swift](Sources/CommsDeckCore/VibeTurn.swift)
  runs the headless CLI.
  Enable Sub-agents for the Pilot and Vibe. Use `[[subagent: vibe as Smoke]]`
  followed by the brief. The hub runs it in its orbital workspace and queues the
  result for the Pilot. Use `[[subagent: Smoke]]` to resume the exported session
  and `[[close: Smoke]]` to close it.
  `VibeCLI` finds `vibe` in the usual install paths or PATH, with
  `COMMS_DECK_VIBE_HOME/bin/vibe` as the test override. Its sibling `vibe-acp`
  handles auth. The turn sends the prompt on stdin with `--workdir`,
  `--prompt --output text`, `--system-prompt-file`, `--output-dir`,
  `--time-limit`, and `--approval-policy ask`. It adds cumulative
  `--max-tokens`, `--resume`, and Desktop `--add-dir` when applicable.
  Keep the `--enabled-tools` allowlist nonempty to exclude configured MCP tools
  and Vibe's own subagents. Vibe uses its native file rules and returns final text
  without streaming tool events. Deadlines, token limits, and cancellation surface
  as turn failures. `DeckViewModel` registers the executor, `Subagents.kinds`
  adds `vibe`, and `Seats.answeringAgents` derives from it. The Pilot candidate
  list stays unchanged.
- **Orbital kinds and dispatchers** — [Subagents.swift](Sources/CommsDeckCore/Subagents.swift)
  parses commands and runs the hub. [SubagentStore.swift](Sources/CommsDeckCore/SubagentStore.swift)
  persists crew and results. The view model registers runtimes conforming to
  `DeckSubagentDispatcher`. The hub's `registeredSeats` supplies the kinds in
  [PilotBriefing.swift](Sources/CommsDeckCore/PilotBriefing.swift). Turn runners live in
  [ClaudeDispatcher.swift](Sources/CommsDeckCore/ClaudeDispatcher.swift),
  [CodexDispatcher.swift](Sources/CommsDeckCore/CodexDispatcher.swift),
  [GrokDispatcher.swift](Sources/CommsDeckCore/GrokDispatcher.swift),
  [VibeDispatcher.swift](Sources/CommsDeckCore/VibeDispatcher.swift), and
  [DevinDispatcher.swift](Sources/CommsDeckCore/DevinDispatcher.swift).
  When adding a kind, register its executor and check the hard-coded `Subagents.kinds`
  fallback, `Seats.answeringAgents`, and [SubagentChecks.swift](Sources/CommsDeckSelfTest/SubagentChecks.swift).
- **Orbital choice** — [OrbitalChoice.swift](Sources/CommsDeckCore/OrbitalChoice.swift)
  picks one orbital deterministically, with zero model calls. It filters by
  registered executor and the seat's Sub-agents switch, ranks by fresh quota
  data from `config/account-usage.json` (readings older than 24h count as
  unknown), and breaks ties with the owner's `config/agent-order.json`. Run it
  with `CommsDeck --choose-orbital [--root <folder>] [--kinds codex,claude,...]
  [--json]`; pass the hub's `registeredSeats` as `--kinds` when the deck is live.
  [OrbitalChoiceChecks.swift](Sources/CommsDeckSelfTest/OrbitalChoiceChecks.swift)
  holds the worked examples (fresh, stale, unavailable, unknown usage).
  [QuotaSelectorExplanation.swift](Sources/CommsDeckCore/QuotaSelectorExplanation.swift)
  explains that reading (Accounts no longer shows it as a panel).
  Eligible seats, excluded seats, the reason, and the quota window are the
  selector's own text when a stored usage snapshot can produce them. Live
  dispatch, reserved capacity, and a policy override stay Unknown unless
  stored. It cannot change a seat, a limit, or a budget.
- **Flight Log** — [Subagents.swift](Sources/CommsDeckCore/Subagents.swift) captures
  pilot and orbital requests. [SubagentStore.swift](Sources/CommsDeckCore/SubagentStore.swift)
  records turn outcomes and snapshots step notes (the app supplies each step's
  time and board task; older timestamped notes still read fine).
  [FlightLog.swift](Sources/CommsDeckCore/FlightLog.swift) retains the latest
  100 requests locally. [SecondarySurfaceViews.swift](Sources/CommsDeck/SecondarySurfaceViews.swift)
  displays their status and expandable details.
- **Tasks board** — [CommsTask.swift](Sources/CommsDeckCore/CommsTask.swift) owns
  stages, mutations, and persistence. [SecondarySurfaceViews.swift](Sources/CommsDeck/SecondarySurfaceViews.swift)
  renders the board and routes owner actions through the view model.
  [PilotTasks.swift](Sources/CommsDeckCore/PilotTasks.swift) decodes and applies pilot
  updates. [PilotDispatcher.swift](Sources/CommsDeckCore/PilotDispatcher.swift)
  writes them through the same store. The `tasks-delete-complete` branch
  (`71883d5`) adds Complete and Delete buttons in the task row. Complete uses the
  view model's status setter. Delete confirms in the view model, then removes
  the task by ID through the existing store. [TaskChecks.swift](Sources/CommsDeckSelfTest/TaskChecks.swift)
  covers both transitions with in-memory tasks on that branch.
  Recorded orbital results also update the board without a model call:
  [CommsTaskBoard.applyingResult](Sources/CommsDeckCore/CommsTask.swift), applied in
  `SubagentStore.finish`, records the outcome of a final PASSED result (a successful
  turn without a verdict counts as Completed in the Flight Log) or blockers on
  FAILED or TIMEOUT, while the task's stage never moves — completing it stays the
  pilot's decision. CANCELLED, interim, suborbital, and duplicate results are
  left untouched. A successful orbital launch starts work the other way:
  [CommsTaskBoard.starting](Sources/CommsDeckCore/CommsTask.swift), applied in
  [SubagentStore.recordFlight](Sources/CommsDeckCore/SubagentStore.swift), moves a
  linked To do task to Doing with no model call — never to Completed. On the Tasks
  board, [SecondarySurfaceViews.swift](Sources/CommsDeck/SecondarySurfaceViews.swift)
  makes each allocation's crew path clickable: it opens the crew member's detail
  sheet through `selectedSubagentID`, the same navigation the sidebar and sub-agent
  activity cards use. Each active task row also has a Build button that sends the
  task's ID and brief to the active pilot through the owner note route
  (`DeckViewModel.sendTaskBriefToPilot` → `Mailbox.send`), with per-row queued or
  failed feedback; the row shows the holder without an editing picker, and
  [CommsTaskBoard.brief](Sources/CommsDeckCore/CommsTask.swift) builds the brief
  text, checked in [TaskChecks.swift](Sources/CommsDeckSelfTest/TaskChecks.swift).
- **Pilot handover** — [PilotPickerView.swift](Sources/CommsDeck/PilotPickerView.swift)
  displays the elected pilot and account roster. The view model elects the pilot
  automatically (`Sources/CommsDeck/DeckViewModel.swift:787` and
  `Sources/CommsDeckCore/Pilot.swift:42`).
  [Pilot.swift](Sources/CommsDeckCore/Pilot.swift) persists the epoch and pending
  handover. The pilot dispatcher builds the
  handover through the pilot briefing with the adopted crew, tasks, waiting
  results, and recent pilot conversation. It consumes the pending handover after
  posting a successful reply if the epoch still matches. See
  [PilotChecks.swift](Sources/CommsDeckSelfTest/PilotChecks.swift) and
  [BriefingChecks.swift](Sources/CommsDeckSelfTest/BriefingChecks.swift).
- **Outbound disclosure (SEC-12)** — [OutboundDisclosure.swift](Sources/CommsDeckCore/OutboundDisclosure.swift)
  builds what leaves this Mac for a note (provider cloud, tool destinations, attachment
  previews, local-only state, provider caveats) or a GitHub action.
  [OutboundDisclosureView.swift](Sources/CommsDeck/OutboundDisclosureView.swift) renders it in
  the composer above Send and beside Approve; merge and push show it in their dialog or tooltip.
  App storage is "stored on this Mac", never "local inference";
  [OutboundDisclosureChecks.swift](Sources/CommsDeckSelfTest/OutboundDisclosureChecks.swift) enforces both.
- **Browser source** — [BrowserView.swift](Sources/CommsDeck/BrowserView.swift) is the owner's
  Browser page (address field, back, forward, reload, and a `WKWebView` with a non-persistent
  data store), shown by [SecondarySurfaceViews.swift](Sources/CommsDeck/SecondarySurfaceViews.swift).
  [BrowserAddress.swift](Sources/CommsDeckCore/BrowserAddress.swift) adds `https://` when no scheme
  was typed and loads only http and https. ⌘L in [CommsDeckApp.swift](Sources/CommsDeck/CommsDeckApp.swift)
  focuses the address field only while Browser is selected. No agent drives it.
  [BrowserChecks.swift](Sources/CommsDeckSelfTest/BrowserChecks.swift) covers it.
- **Research Mode source** — [ResearchView.swift](Sources/CommsDeck/ResearchView.swift) is the
  sidebar page after Social Media: a search field and paper results (title, authors, year,
  venue, link) from the OpenAlex works search with no API key, built and parsed in
  [ResearchSearch.swift](Sources/CommsDeckCore/ResearchSearch.swift). `PageSource.research`
  (crew name `Research`) is appended last in [PageAgent.swift](Sources/CommsDeckCore/PageAgent.swift),
  and uses the same page column. In Warp Core, Browser, Social Media, and Research Mode are
  smaller fixed pilots outside the shared crew rings. Browser and Social Media sit left and
  right at the main pilot's height, and Research Mode sits centered below. Each pilot's
  suborbitals circle and link to their own pilot.
  [ResearchChecks.swift](Sources/CommsDeckSelfTest/ResearchChecks.swift) covers it.
- **Composer dictation** — [CommsFeedView.swift](Sources/CommsDeck/CommsFeedView.swift)
  starts or cancels Voxtype from Mission Control and appends finished speech to the draft.
  [Voxtype.swift](Sources/CommsDeckCore/Voxtype.swift) handles file-mode recording and JSON.
  Run [VoxtypeChecks.swift](Sources/CommsDeckSelfTest/VoxtypeChecks.swift) with the self-check executable’s `--voxtype` option.
- **Self-checks** — From the worktree root outside the orbital sandbox, run
  `swift build --disable-sandbox && .build/debug/CommsDeckSelfTest`. The orbital
  sandbox can block build metadata, temporary fixtures, and local Git writes.
  See `HANDOFF.md:177`, `Sources/CommsDeckSelfTest/Harness.swift:96`, and
  `Sources/CommsDeckSelfTest/GitChecks.swift:16`.
  The runner registers checks in
  [main.swift](Sources/CommsDeckSelfTest/main.swift) and assertions live in
  [Harness.swift](Sources/CommsDeckSelfTest/Harness.swift).
  [AgentMapChecks.swift](Sources/CommsDeckSelfTest/AgentMapChecks.swift) checks this map.
  Run without `--if-changed` to bypass the clean-commit cache.
- **Version bumps** — [VERSION](VERSION) holds the marketing version.
  [VersionChange.swift](Sources/CommsDeckCore/VersionChange.swift) defines fix
  (patch) and feature (minor) bumps. On an in-app Push or Publish,
  [GitHubModel.swift](Sources/CommsDeck/GitHubModel.swift) calls
  [GitRepository.swift](Sources/CommsDeckCore/GitRepository.swift) to commit a
  version bump before pushing when a valid version is present. An invalid version
  stops the push. A repository without a version can still push. After a successful
  versioned push to a GitHub remote, the app attempts a release. It attaches the
  disk image and checksum if the executable release script builds them. Release
  failures are reported after the push. See `Sources/CommsDeck/GitHubModel.swift:571`
  and `Sources/CommsDeckCore/GitRepository.swift:124` and `:255`.
  [make-app.sh](scripts/make-app.sh) packages the app and sets the build number
  from the commit count. [build-release.sh](scripts/build-release.sh) makes the
  disk image and checksum. See [VersionChecks.swift](Sources/CommsDeckSelfTest/VersionChecks.swift).

## Never

- Read, print, copy, or store the Grok or Codex sign-in tokens, or any file that holds them
  (`grok/auth.json`, `codex/auth.json`, and similar). Do not paste them into notes, logs, or code.
- Write a sign-in link or one-time code to a log, a note, a file in the repository, or a commit.
- Use the owner's GitHub sign-in to push, force-push, delete a branch, repository or release, change
  repository visibility, or edit settings, unless the owner asked for that action. Never run
  `gh auth token`, `gh auth status --show-token`, or anything else that prints the token.
- Turn on tools for an agent that the owner did not ask for. Tools start off by default.
- Install or run a third-party script or program without the owner's explicit confirmation.
  This includes the installers at `chatgpt.com/codex` and `x.ai/cli`.
- Delete files with wildcards. Name the files.
- Change another worktree, or any folder outside this repository, unless the owner asks.
- Commit build output (`build/`, `dist/`, `.build/`) or local settings (`config/`, the app's data folder).

## Always

- Run the self-checks before reporting a change as done: `swift build --disable-sandbox`, then
  `.build/debug/CommsDeckSelfTest`. Every check must pass.
- Keep the self-checks in step with the code. A changed rule gets a changed check.
- Say which parts you could not verify (for example, the GUI, or a clean Mac install).
- Keep agent-facing wording neutral: a tool or setting should not name one agent unless it only applies to that agent.
- Ask the owner before changing the sandbox, the tool switches' defaults, or what an agent can see.

## Conventions

- Swift 5 language mode, SwiftPM tools 5.9, macOS 13 minimum. Core code has no UI imports.
- New behaviour that can be tested offline gets a check in [Sources/CommsDeckSelfTest](Sources/CommsDeckSelfTest).
  Normal agent CLI checks use fakes and temporary fixtures. Other checks use local
  Git and `hdiutil` on fixtures. Live modes are opt-in. See
  `Sources/CommsDeckSelfTest/GitChecks.swift:16`, `Sources/CommsDeckSelfTest/UpdateChecks.swift:183`,
  and `Sources/CommsDeckSelfTest/main.swift:13`.

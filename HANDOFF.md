# Comms Deck: handoff

This is the working document for whoever develops Comms Deck next, human or agent. Read it first.
Standing rules for agents are in `AGENTS.md`. What each provider seat can do, and the provenance a release must carry, live in [docs/CAPABILITY_MATRIX.md](docs/CAPABILITY_MATRIX.md) and [docs/RELEASE_PROVENANCE.md](docs/RELEASE_PROVENANCE.md), enforced by [.github/workflows/docs-release-gate.yml](.github/workflows/docs-release-gate.yml).

## What it is

A native macOS app (SwiftUI, Swift 5 language mode, macOS 13+). The owner and AI agents exchange
"notes" in one feed. Notes are files on disk in a mailbox. Five agents answer notes today:

- **Grok** through the Grok command-line tool (`grok -p ... --output-format streaming-json`).
- **Codex** through the Codex command-line tool (`codex exec --json`).
- **Claude** through Claude Code (`claude --print --output-format stream-json ...`).
- **Vibe** through Mistral Vibe (`vibe --prompt --output text`, brief on stdin).
- **Devin** through Cognition's Devin command-line tool (`devin -p --prompt-file <file> --config <file>`).

**Gravity** can be signed in on the Accounts screen, but it has no turn runner yet and does not answer
notes. GitHub is an account, not an agent: the Accounts screen can sign in and out of it through `gh`.

Each agent's turn runs in the background and posts its reply back as a note.

## Layout

```
Package.swift
Sources/
  CommsDeckCore/        Mailbox, notes, delivery receipts, the agent CLIs and their turn runners,
                        tool switches (AgentTools), sandbox profiles, dispatchers, MCP server
  CommsDeck/            The SwiftUI app: window, Comms feed, sidebar, Accounts and Settings, view model
  CommsDeckSelfTest/    Self-checks. A plain executable, because Command Line Tools have no XCTest
scripts/
  make-app.sh           Release build, packaged as build/CommsDeck.app (ad-hoc signed)
  build-release.sh      Makes dist/CommsDeck-<version>.dmg with the app, an Applications link,
                        and "Set Up Comms Deck.command"
  setup-dependencies.sh The setup script copied into the disk image. Checks the Mac and installs
                        the Codex, Grok and GitHub CLIs after asking
```

### Key files

- `CommsDeckCore/Mailbox.swift`: send, take, timeline, delivery reports. Notes go to `inbox/`,
  taken notes move to `delivered/`, and every transition is appended to `log/events.jsonl`.
- `CommsDeckCore/AgentCLI.swift`: the protocol both CLIs implement, the process runner, `CLIErrorText`.
- `CommsDeckCore/GrokCLI.swift`, `GrokTurn.swift`, `GrokDispatcher.swift`: Grok sign-in, turn
  arguments and parsing, and the loop that answers notes.
- `CommsDeckCore/CodexCLI.swift`, `CodexTurn.swift`, `CodexSandbox.swift`, `CodexDispatcher.swift`:
  the same for Codex.
- `CommsDeckCore/ClaudeCLI.swift`, `ClaudeDispatcher.swift`, `ClaudeTurnActivity.swift`: the same for
  Claude Code, including the context-usage read from each turn's output.
- `CommsDeckCore/VibeCLI.swift`, `VibeTurn.swift`, `VibeDispatcher.swift`: the Mistral Vibe seat.
  Sign-in goes through `vibe --setup`; account status and sign-out through `vibe-acp`'s
  `_auth/status` and `_auth/signOut`. Each turn writes tool permissions for the switches
  (`VIBE_TOOLS`) and lists enabled tools with `--enabled-tools`.
- `CommsDeckCore/DevinCLI.swift`, `DevinTurn.swift`, `DevinDispatcher.swift`: the Cognition Devin
  seat. Each turn writes a config file that allows only the switched-on tools.
- `CommsDeckCore/GravityCLI.swift`, `SignInSeat.swift`: Gravity sign-in only; a sign-in-only seat has
  no turn runner.
- `CommsDeckCore/Seats.swift`, `Pilot.swift`, `PilotDispatcher.swift`, `PilotTasks.swift`,
  `CommsTask.swift`: seat catalog and pilot election, handover, and the tasks board the pilot keeps.
- `CommsDeckCore/AccountUsage.swift`, `AccountUsageSources.swift`, `ContextUsage.swift`: account plan
  usage per seat (never a model turn) and the context-window readings stored from Claude and Codex
  turns.
- `CommsDeckCore/SubagentStore.swift`, `FlightLog.swift`, `OrbitalChoice.swift`, `AgentOrder.swift`:
  orbital persistence and results, the local flight log, and the deterministic orbital pick.
- `CommsDeckCore/GitHubCLI.swift`, `CommsDeck/GitHubCard.swift`: GitHub sign-in through `gh`. It reuses
  `GrokLoginSession`, which parses the one-time code and link, and every Accounts card (agent CLIs and
  `gh` alike) runs its sign-in through it.
- `CommsDeckCore/GitRunner.swift`, `GitParsing.swift`, `GitRepository.swift`, `RepositoryStore.swift`: the
  GitHub screen's engine. It runs `/usr/bin/git` and `gh`, parses their output, and keeps the list of
  repositories. Pulls are `--ff-only`, pushes are never forced, there is no merge or rebase. For
  network commands only, git is given `gh auth git-credential` as the helper for github.com through
  `-c`, so the user's git config is untouched and the app never sees a token.
- `CommsDeck/GitHubModel.swift`, `GitHubScreen.swift`, `GitHubChangesViews.swift`, `GitHubBranchViews.swift`:
  the screen (Changes, History, Branches, PRs). The GitHub source shows how many files are changed in the
  open repository. State lives in the model, including the text typed into
  sheets, because `@State` is a macro that the Command Line Tools cannot expand.
- `CommsDeckCore/AgentTools.swift`: the tool switches (`AgentCapability`) and the CLI arguments they produce.
- `CommsDeckCore/AgentSandbox.swift`: the list of paths that Codex's sandbox denies, and the
  per-CLI secret files. Grok no longer uses a sandbox profile (see Decisions).
- `CommsDeckCore/NoteAttachment.swift`: files attached to a note (paperclip or drop in the composer).
  The app keeps a copy in `attachments/<noteID>/`, which agents are blocked from like the other message
  folders. When an agent with Read files on takes the note, the files are copied to
  `<workspace>/attachments/<noteID>/` (with a `.gitignore`), and the prompt gives that path. Text files up
  to 32 KB are also quoted in the prompt, so an agent without file tools can review them. Limits: 10 files,
  25 MB each, regular files only (links and Finder aliases are refused, and a link found in the store is
  never read or copied). Each file the app copies into a workspace is recorded in
  `attachments/<noteID>/.delivered` as its file number and real path (links resolved). Nothing is copied when
  `attachments` or the note's folder in the workspace is a link. A copy counts only once
  the record is written; if that fails the copy is taken back. Deleting the note or Start over removes a
  recorded file only if its folder still resolves to the same real path and the same file is there, then
  `rmdir`s the folder (empty only). An agent's own files, a file that replaced the copy, and anything behind a
  link are left alone. A copy that cannot be removed stays recorded; Start over then keeps the attachment store
  so it can be retried. Records are changed under one lock in the app process. A narrow race remains between
  the check and the removal, since macOS has no unlink-by-file-number.
- `CommsDeckCore/Subagents.swift`, `CommsDeck/SubagentDetailView.swift`: sub-agents that work in the
  background and stay open until closed. Tags, on a line of their own and outside ``` blocks (the same rule
  now applies to `[[to: …]]`): `[[subagent: codex as Audit turns 8]]` + task starts one;
  `[[subagent: Audit]]` + task gives it more work in the same conversation; `[[subagent: Audit turns 12]]`
  changes its budget; `[[close: Audit]]` closes it. The creator's turn ends at once. `SubagentHub` runs the
  task in the background in `agents/subagent-runs/<id>/`; the result is stored for the creator
  (`subagents/results/<seat>/`), which makes `hasWork()` true, so the creator wakes, sees the result with the
  turns left, and answers whoever the work was for (`replyTo`). Rules: both agents need the Sub-agents
  switch, checked before every turn; tools are the intersection of both, without memory or sub-agents;
  budget 5 turns by default, the creator may set 1–30; at most 5 open per agent; names are one word, unique
  per creator, never a seat id (one is made from the task if missing). Every open sub-agent is listed in its
  creator's status block with its turns left, and under it in the sidebar; clicking opens its transcript
  and a Close button. Closing removes the record, transcript, folder and waiting results, and a result that
  lands after closing is dropped (all under one lock). The CLI may keep its own log of the conversation.
  Results are answered in batches per recipient (`SubagentHub.turn`): a note being answered decides who,
  and only results for that recipient join it; others wait for their own turn, with the hop count of the
  note that asked for them. A result is deleted only after the reply is posted (`acknowledge`); a failed
  turn keeps it, and after 3 failed tries it is dropped and the recipient told. Accepting a task (name,
  open limit, budget, status) is one locked step in the store, and each task carries a token: a run that
  was closed or replaced before it starts never runs, and a stale result is never recorded.
  Each agent's status block names every kind it can start, its own included (`subagentKindsLine`).
  The Warp Core shows a card below the reactor for each working agent (`TurnActivityCard`, shared with
  the feed) and each working sub-agent (`SubagentActivityCard`, timed from `Subagent.started`); working
  planets pulse and open sub-agents orbit their creator's planet as small diamonds.
  Warp Core and Comms are one screen: a collapsible reactor strip (`WarpCoreReactor`, 240 pt,
  `@AppStorage("warpStripCollapsed")`) with the account-usage panel beside it, above the feed.
  Account usage (`AccountUsage.swift`, `AccountUsageSources.swift`) never runs a model turn: Claude via
  headless `claude -p /usage` (text, parsed), Codex via `codex app-server` JSON-RPC
  `account/rateLimits/read` (rollout files as fallback), Grok via `grok usage --json`, and Vibe via
  `vibe-acp`'s `_account/read` (the monthly Vibe Code budget; it reports "Usage unavailable" when the
  account has no budget). The panel shows plan windows only, never context. Refreshed on
  appear, every 5 minutes, and on demand. The composer sends to every connected agent when none is selected.
  On launch, a sub-agent left working is marked failed. Records live in `subagents/` (blocked for agents,
  cleared by Start over). The CLIs' own sub-agent tools stay removed.
- `CommsDeckCore/AgentWorkspace.swift`: the folder an agent works in (a default under
  `agents/<seat>/workspace/` or the owner's choice; the choice file is `config/workspace-grok.txt`).
- `CommsDeck/DeckViewModel.swift`: owns the mailbox, the turn models for every seat, and the accounts.
- `CommsDeck/AccountsScreen.swift`: one collapsible card per agent (sign-in, tools, folder, reasoning).
- `CommsDeck/SettingsScreen.swift`: Updates and restart, and Start over.

## Data on the Mac

All under `~/Library/Application Support/CommsDeck` (override with `COMMS_DECK_HOME`):
`inbox/`, `delivered/`, `log/messages.jsonl`, `log/events.jsonl`, `log/pilot.jsonl`,
`log/flight-log.json`, `seats/<seat>.json`, `config/tools/<seat>.json`, `config/sessions/<seat>.json`,
`config/workspace-grok.txt`, `config/tasks.json`, `config/pilot.json`, `config/agent-order.json`,
`config/account-usage.json`, `config/orbit-budget.json`, `config/reply-time-limit.txt`,
`config/next-version-change.txt`, `config/claude/`, `config/context/`, `reasoning/<noteID>.json`,
`attachments/<noteID>/`, `subagents/<runID>.json`, `agents/<seat>/workspace/`, and the CLI homes
`grok/`, `codex/`, `vibe/`, `devin/` and `gravity/`.

## Version and reset

- `VERSION` holds the marketing version, bumped by hand for a release. `scripts/make-app.sh` sets the build
  number to the commit count, so each commit is a new build. The sidebar shows both.
- **Start over** (Settings) removes only the items listed in `AppReset.removedItems`. Sign-in folders and tool
  folders are never on that list. A check enforces it. After a reset the app restarts itself. When the
  running app is `build/CommsDeck.app` inside this repository, Reset runs `scripts/make-app.sh` first, so
  the copy that opens includes the latest source. An installed copy only restarts.
- **Updates and restart** (Settings, above Start over). `AppUpdate` (in `CommsDeckCore`) reads
  `releases/latest` from `quant-1-tom/CommsDeckMac`, refuses download links that are not on GitHub over https,
  downloads `CommsDeck-<version>.dmg` and its `.sha256`, checks the digest, mounts the image read-only, checks
  the bundle id and version inside it, copies it beside the running app with `ditto`, and swaps it in with
  `replaceItemAt`. `AppRelauncher` then waits for this process to quit and opens the bundle. The checksum
  catches damaged downloads only. It does not prove who published a release. The app is ad-hoc signed and
  not notarized, so the update path does not change that.
- The update needs a release newer than the running app. It also needs the release to carry both files,
  named exactly as above. `scripts/build-release.sh` makes both.
- **Version on push.** The GitHub tab's version control sets whether the next push is a fix (last number) or a
  feature (middle number, last resets to 0). The owner or an agent can set it. Agents are told about it in the
  status block, and reply with `[[version-change: fix|feature]]`. Pushing commits `VERSION` in its own commit,
  then pushes.

## Agents and the GitHub tab

Each agent's status block lists the repositories in the GitHub tab (`RepositoryContext`): name, GitHub
address, branch, and which one is open. It is read from git's files on every turn, so a change in the tab
reaches agents on their next message. Folder paths are included only for agents that can read files.

## Build, test, package

```sh
swift build --disable-sandbox                       # add --disable-sandbox when run inside another sandbox
.build/debug/CommsDeckSelfTest                      # expect "N passed, 0 failed" (354 at last count)
.build/debug/CommsDeckSelfTest --if-changed         # skips when this clean commit already passed (.build/commsdeck-selfcheck.json)
SWIFTPM_FLAGS="--disable-sandbox" scripts/make-app.sh
SWIFTPM_FLAGS="--disable-sandbox" scripts/build-release.sh
```

Overrides used by the self-checks: `COMMS_DECK_HOME`, `COMMS_DECK_GROK_HOME`, `COMMS_DECK_CODEX_HOME`,
`COMMS_DECK_VIBE_HOME`, `COMMS_DECK_DEVIN_HOME`, `COMMS_DECK_GRAVITY_HOME`.

## Decisions already made

- **Grok runs with `--sandbox disabled`.** Its file sandbox blocked its own sign-in file, so it could
  not start (`Not signed in`). The owner chose to run without the sandbox. Tool switches still apply,
  and the Accounts card explains the trade-off.
- **Codex keeps its sandbox.** Profiles are written to `codex/config.toml`. The sandbox denies the
  `auth.json` sign-in file and the other CLI's home. Its own home stays readable, because the sandbox
  runs a copy of the binary from there. Verified with the real CLI (0.173.0).
- **Each CLI's own folder is not blocked whole.** A blocked folder stops the CLI from starting, so
  only the sign-in files are blocked.
- **The GitHub sign-in is the Mac's own.** `gh` is run with its usual settings and the token stays in the
  keychain, so the card matches Terminal. Signing out in the app signs out there too. The app removes
  `GH_TOKEN` and similar variables from the environment so it only reports the stored login.
- **Agents can write to each other.** A reply may end with `[[to: seat]]` on its own line and a note under it. The block is removed and sent as its own note. The ask and the answer wake the other agent. A further note between agents waits quietly, so two agents cannot loop. The status block says this on every turn, because standing rules are kept from the start of a session.
- **Private notes are never taken by an agent.** They stay in the inbox.
- **Shell commands are approved per command.** A headless turn cannot approve one, so commands with
  `$VAR` or `$(...)` are refused. The app's briefing tells agents to use literal paths.
- **Sign-in links and one-time codes are kept in memory only.** They are never written to logs or messages.

- **Four switches per agent.** The Accounts card shows `AgentSwitch` (Administrator Mode, Web search,
  Memory, Sub-agents). Each turns a group of `AgentCapability` values on or off together. Administrator
  Mode is files, the Desktop, shell and GitHub together. The Desktop is opened
  (`--add-dir` for Claude and Grok, a `*-desktop` Codex profile where `~/Desktop` is `write`; probed with Codex
  0.174.0). Sub-agents lets an agent start and accept background agents: tools are the intersection of
  both agents' switches, minus memory and sub-agents. Settings saved by older versions are read through
  `normalized()`: a group that was only partly in effect loads as off, so the merge never widens access.
  The GitHub card's “allow for all agents” switch was removed.

## Open items

1. **Private notes stay queued forever.** `Keep local / private` writes the note with `private: true`.
   Agents skip private notes, so the inbox keeps them. The Accounts card warns about them
   (`heldPrivateCount`), but nothing can clear them. Planned fix: a Clear button on the Accounts card
   that moves them to `delivered/` with a receipt, or deletes them after confirmation.
2. **Always-approve for Grok shell commands** is still the owner's decision. Without it, Grok cannot
   reliably run `swift build` in a turn.
3. **Grok's sign-in token is readable by Grok** when its file or shell tools are on. This is the cost of
   the sandbox decision above.
4. **Setup script not run on a clean Mac.** It was checked in `--check` mode only. The Codex and Grok
   installer URLs are `https://chatgpt.com/codex/install.sh` and `https://x.ai/cli/unified/install.sh`.
   Whether the Grok installer always places `grok` in `~/.grok/bin` is unverified; the script looks in
   two places and fails with a message otherwise.
5. **Codex MCP seat name.** A Codex connected over MCP as the seat `codex` would have its notes taken
   by the app's dispatcher.
6. **Stale Grok sandbox file.** `grok/sandbox.toml` from before the change is still on the owner's
   Mac. `AgentSandbox.install` is no longer called for Grok, but its code and checks remain.
7. **Update path not run against a published release.** The engine is checked with real `hdiutil` and a
   local release feed (install, checksum refusal, untrusted links). The live GitHub feed and a real download
   need a release newer than the running app.
   **Not checked visually.** Includes the sub-agent rows under each agent in the sidebar, and the attach button, file chips and drag-and-drop in the composer. No one has looked at the window since the Accounts changes, and the whole
   GitHub screen has only been compiled, never seen. Screen Recording permission was not available to
   take a screenshot. Check layout, the diff colours, and the Changes / History / Branches / PRs tabs first.
8. **Not signed or notarized.** The download needs the first-open steps in the README.
9. **Apple silicon only.** Intel Macs are not built or tested.
10. **GitHub sign-in and sign-out not run end to end.** The status check ran against the real `gh`, and
    the start of the real browser sign-in was observed (it prints `! One-time code (XXXX-XXXX) copied to
    clipboard`, then `Open this URL to continue in your web browser: https://github.com/login/device`,
    and also copies the code to the clipboard). Completing a sign-in and the `gh auth logout` call have
    only run against a fake `gh`.
11. **GitHub screen not tried on a real remote.** The engine is checked with real `git` against a local
    bare repository, and `gh` against a fake. A real fetch, pull, push, clone and pull request over
    github.com have not been run. The self-checks that use real git must run outside the agent sandbox
    (it blocks writes inside `.git`).
12. **No merge, rebase, stash, force push, or creating a repository on GitHub.** Left out on purpose or not yet built.
13. **Agents' GitHub full access is not run live.** The switch (`AgentCapability.githubAccess`) adds shell
    commands, puts gh's folder first on PATH, and for Codex uses a `commsdeck-github` profile that can
    read the keychain. The self-checks cover the arguments, the profile file and PATH. Nobody has checked
    that gh can read its keychain token inside Codex's sandbox, or that Grok runs `gh` through Bash.
    Check both by turning the switch on and asking each agent for `gh auth status`.
15. **Background sub-agents not run against the real CLIs.** Checked end to end with a fake Claude Code and
    with fake executors. Still to try live: a Codex and a Grok sub-agent's follow-up resuming its own
    conversation, a Claude sub-agent resuming in its folder, and the sidebar rows and detail sheet on screen
    (the rows sit inside the agent row's drag gesture and claim clicks with a high-priority tap).
16. **Agents' workspaces are not walled off from each other.** Codex's sandbox blocks the app's message
    folders and other CLIs' sign-ins, not `agents/<other seat>/`, and Claude Code and Grok have no file
    sandbox. An agent with Read files can open another agent's workspace, including attachments delivered
    there. Sub-agents no longer add a route (they use their own empty folder), but the direct one remains.
14. **GitHub sign-in is shared with agents.** An agent with shell access can use it. A narrower token or a
    separate machine account would be safer; not built.

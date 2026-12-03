# Comms Deck: handoff

This is the working document for whoever develops Comms Deck next, human or agent. Read it first.
Standing rules for agents are in `AGENTS.md`.

## What it is

A native macOS app (SwiftUI, Swift 5 language mode, macOS 13+). The owner and AI agents exchange
"notes" in one feed. Notes are files on disk in a mailbox. Two agents answer notes today:

- **Grok** through the Grok command-line tool (`grok -p ... --output-format streaming-json`).
- **Codex** through the Codex command-line tool (`codex exec --json`).
- **Claude** through Claude Code (`claude --print --output-format json`).
- **Vibe** through Mistral Vibe (`vibe -p`, prompt on stdin, `--output-dir` for the session id).
- **Devin** through Devin for Terminal (`devin -p --prompt-file`, the local agent, not a cloud session).

GitHub is an account, not an agent: the Accounts screen can sign in and out of it through `gh`.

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
                        the Codex and Grok CLIs after asking
```

### Key files

- `CommsDeckCore/Mailbox.swift`: send, take, timeline, delivery reports. Notes go to `inbox/`,
  taken notes move to `delivered/`, and every transition is appended to `log/events.jsonl`.
- `CommsDeckCore/AgentCLI.swift`: the protocol both CLIs implement, the process runner, `CLIErrorText`.
- `CommsDeckCore/GrokCLI.swift`, `GrokTurn.swift`, `GrokDispatcher.swift`: Grok sign-in, turn
  arguments and parsing, and the loop that answers notes.
- `CommsDeckCore/CodexCLI.swift`, `CodexTurn.swift`, `CodexSandbox.swift`, `CodexDispatcher.swift`:
  the same for Codex.
- `CommsDeckCore/CLISeatDispatcher.swift`: the inbox loop shared by Vibe and Devin. Each seat supplies a
  `SeatTurnEngine` (arguments and output); sessions are saved by `SeatSessionStore`.
- `CommsDeckCore/VibeCLI.swift`, `DevinCLI.swift`: the two engines. Sign-in belongs to each CLI. Vibe's
  `vibe --setup` is interactive, so the Accounts card opens it in Terminal and Vibe has no sign-out. Devin
  uses `devin auth login|status|logout`. Neither seat offers the memory switch; the status block lists it
  as not available (`AgentBriefing.supportedCapabilities`). Their status block does not claim a workspace
  limit (`limitsWorkspace: false`), because nothing enforces one for these CLIs.
- `CommsDeckCore/GitHubCLI.swift`, `CommsDeck/GitHubCard.swift`: GitHub sign-in through `gh`. It reuses
  `GrokLoginSession`, which parses the one-time code and link for all three CLIs.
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
- `CommsDeckCore/AgentWorkspace.swift`: the folder Grok works in (default or the owner's choice).
- `CommsDeck/DeckViewModel.swift`: owns the mailbox, both turn models, and the accounts.
- `CommsDeck/AccountsScreen.swift`: one collapsible card per agent (sign-in, tools, folder, reasoning).
- `CommsDeck/SettingsScreen.swift`: Updates and restart, and Start over.

## Data on the Mac

All under `~/Library/Application Support/CommsDeck` (override with `COMMS_DECK_HOME`):
`inbox/`, `delivered/`, `log/messages.jsonl`, `log/events.jsonl`, `seats/<seat>.json`,
`config/tools/<seat>.json`, `config/sessions/<seat>.json`, `config/workspace-grok.txt`,
`reasoning/<noteID>.json`, `agents/<seat>/workspace/`, and the CLI homes `grok/` and `codex/`.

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
.build/debug/CommsDeckSelfTest                      # expect "N passed, 0 failed" (135 at last count)
SWIFTPM_FLAGS="--disable-sandbox" scripts/make-app.sh
SWIFTPM_FLAGS="--disable-sandbox" scripts/build-release.sh
```

Overrides used by the self-checks: `COMMS_DECK_HOME`, `COMMS_DECK_GROK_HOME`, `COMMS_DECK_CODEX_HOME`.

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

## Open items

1. **Private notes stay queued forever.** `Keep local / private` writes the note with `private: true`.
   Agents skip private notes, so the inbox keeps them. The sidebar badge counts them, and the Accounts
   card warns about them, but nothing can clear them. Planned fix: a Clear button on the Accounts card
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
   **Not checked visually.** No one has looked at the window since the Accounts changes, and the whole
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
15. **Vibe and Devin not run live.** Neither CLI was installed when the seats were written. The arguments
    and parsing follow the official docs and the Vibe source (github.com/mistralai/mistral-vibe), and are
    checked against fake CLIs. Check with real accounts: Vibe's keychain detection (`security
    find-generic-password -s ai.mistral.vibe -a MISTRAL_API_KEY`, which may not cover a Mistral-account
    OIDC sign-in), `--resume` with `-p`; Devin's `auth status` wording and exit code, whether `auth login`
    prints a link the sign-in parser can show, whether `--config` permission rules (including `Fetch(*)`
    and `mcp__*`) are honoured in print mode, and how print mode handles a tool that would need approval.
14. **GitHub sign-in is shared with agents.** An agent with shell access can use it. A narrower token or a
    separate machine account would be safer; not built.

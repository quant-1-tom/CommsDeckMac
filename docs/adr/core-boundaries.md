# ADR: Core boundaries, storage and runner seams

- Status: Proposed (BASE-06). Documentation only; nothing here is implemented yet.
- Inventoried at: commit `3661c41` (Version 0.19.0), from `Package.swift` and `Sources/`.
- Scope: keep the existing `CommsDeckCore` / `CommsDeck` split, and name the places
  where the core should take storage and runners by injection instead of reaching
  for the disk, the environment or a concrete CLI on its own.

## 1. Targets

| Target | Kind | Depends on | Files | Imports (whole target) |
| --- | --- | --- | --- | --- |
| `CommsDeckCore` | library | none | 73 | `Foundation`, `Darwin`, `CoreGraphics` (`WarpOrbitLayout.swift`), `CryptoKit` (`AppUpdate.swift`) |
| `CommsDeck` | executable (app + `--mcp`, `--choose-orbital`) | `CommsDeckCore` | 32 | `SwiftUI`, `AppKit`, `Combine`, `ServiceManagement`, `Foundation`, `CommsDeckCore` |
| `CommsDeckSelfTest` | executable (plain self-checks, not XCTest) | `CommsDeckCore` | 41 | `Foundation`, `Darwin`, `CoreGraphics` (`WarpCoreChecks.swift`), `CommsDeckCore` |

Platform: macOS 13 (`.macOS(.v13)`). Only product: `CommsDeck`.

### Does the core build without SwiftUI?

Yes, by declaration and by import:

- `Package.swift` gives `CommsDeckCore` no dependencies and `CommsDeckSelfTest`
  depends only on `CommsDeckCore`. Neither depends on the `CommsDeck` target.
- No file in `Sources/CommsDeckCore` or `Sources/CommsDeckSelfTest` imports
  `SwiftUI`, `AppKit`, `Combine` or `ServiceManagement`.
- `rg SwiftUI Sources/CommsDeckCore Sources/CommsDeckSelfTest` finds 3 lines, all comments:
  - `Seats.swift:8` says the core stays free of AppKit/SwiftUI imports.
  - `Seats.swift:39` says `SeatAccent` is turned into `SwiftUI.Color` in the UI layer.
  - `DeliveryReceipt.swift:125` says an `id` exists for SwiftUI list diffing.
  None of these is an import or a use of the type.
- The self-checks therefore already leave out the UI. They still need Apple-only
  frameworks: `Darwin` (`flock`, `rename`), `CoreGraphics` (layout geometry) and `CryptoKit`
  (update checksum). So they are UI-free but not portable beyond Apple platforms.

This pass did not run a build to confirm it, as instructed: SelfCheck is building this tree.

## 2. Storage inventory

Everything lives under one root, `Mailbox.defaultRoot()`:
`~/Library/Application Support/CommsDeck`, or `COMMS_DECK_HOME` when that is set
(`Mailbox.swift:75`). The app (`CommsDeckApp.swift:29`, `main.swift:29`) and
`OrbitalChoiceCommand` (`OrbitalChoice.swift:247`) call `defaultRoot()`. Every store
below is a value type built from `root: URL` and uses `FileManager.default` directly.

### Notes (the mailbox)

`Mailbox` (`Mailbox.swift`) has no in-memory cache. The app and every stdio MCP child
process share the folder:

| Path | Contents | Write discipline |
| --- | --- | --- |
| `log/messages.jsonl` | append-only log of every note | `JsonLinesStore` with an `flock(2)` per line |
| `log/events.jsonl` | per-recipient delivery transitions | same |
| `inbox/<seat>/<id>.json` | notes waiting for a seat | written on `send` |
| `delivered/<seat>/<id>.json` | notes a seat has taken | `rename(2)` from inbox (exactly-once take) |
| `seats/<seat>.json` | presence, status text, draft flag | overwrite |
| `attachments/` | copied attachments (`NoteAttachment.swift`) | copy-in |

### Task state and other app state

| Path | Owner type | Notes |
| --- | --- | --- |
| `config/tasks.json` | `CommsTaskStore` (`CommsTask.swift:188`) | Tasks board. In-process `NSLock` only; `update(_:)` does read-transform-write |
| `subagents/open/`, `retired/`, `closed-memory/`, `results/…` | `SubagentStore` | Orbital/suborbital records, transcripts and result queues, under one lock |
| `config/pilot.json`, `log/pilot.jsonl` | `PilotStore` (`Pilot.swift:74`) | Pilot role, handover and events |
| `config/orbit-budget.json` | `OrbitBudget` | Crew limits |
| `config/agent-order.json` | `AgentOrder` | Owner's seat order |
| `config/account-usage.json` | `AccountUsageStore` (`StandingState.swift:192`) | Quota meters |
| `config/github-repos.json` | `RepositoryStore` | Repo paths for the GitHub screen |
| `config/workspace-grok.txt` | `AgentWorkspace` | Grok's working folder |
| `config/reply-time-limit.txt`, `config/next-version-change.txt`, `config/codex-orbital-full-access.json` | `ReplyTimeLimit`, `VersionChange`, `CodexFullAccess` | Small settings |
| `config/sessions/{claude,codex}.json`, `config/sessions/devin-continue` | dispatchers | CLI session continuity |
| `config/tools`, `config/context`, `config/claude/…/memory` | `AgentTools`, `ContextUsage`, `OrbitalMemory` | Tool switches, context use, shared memory docs |
| `log/flight-log.json` | `FlightLog` | Turn history |
| `agents/subagent-runs/<id>/` | `Subagents` | Per-orbital workspaces |
| SelfCheck cache folder | `SelfCheckCache` (`StandingState.swift:169`) | Last self-check record per commit |
| `<repo>/.commsdeck-notes/<name>.md` | orbital agents (`PilotBriefing.orbitalNotesFolder`) | Step logs in the repo the orbital works in; ignored by git and by `StandingState` |

`AppReset.swift` has its own hard-coded list of these paths for Start Over.

## 3. Runner inventory and selection

### Protocols that already exist

- `AgentCLI` (`AgentCLI.swift:14`): finds an agent CLI, builds a `Process`, sign-in status,
  sign-out, and a blocking `run(...)` that writes to temporary files. Conformers:
  `GrokCLI`, `CodexCLI`, `ClaudeCLI`, `VibeCLI`, `DevinCLI`, `GravityCLI`, `GitHubCLI`.
- `SeatTurnDispatcher` (`GrokDispatcher.swift:35`): one seat's inbox → one headless turn.
- `SubagentExecutor` (`Subagents.swift:333`): one orbital/suborbital turn from a
  `SubagentTurnRequest` (role, name, task, `AgentToolPolicy`, workspace, session, cancellation).
- `AccountUsageSource` (`AccountUsage.swift:84`): quota read per seat.
- `ProcessRunner` (`GitRunner.swift:50`, internal enum) and `GitRunner`: `git` and `gh`,
  with `gh auth git-credential` passed per command.

### How a runner is chosen

1. **Wiring is in the UI target.** `DeckViewModel.swift:662` builds a fixed list of
   (CLI, dispatcher, usage source) for grok, codex, claude, vibe, gravity and devin. It
   makes a `SubagentHub(root:)` and calls `hub.register(_:)` for each dispatcher that
   conforms to the private `DeckSubagentDispatcher` protocol (`DeckViewModel.swift:112`).
2. **Pilot.** `PilotElection.select` (`Pilot.swift:43`) keeps the current pilot if it is
   ready and has quota. If not, it picks the ready seat with the most remaining quota.
   `PilotDispatcher` then runs the owner conversation through that seat.
3. **Orbitals.** A `[[subagent: <kind> as <Name>]]` tag names the kind. `SubagentHub`
   looks up `executors[kind]` and refuses kinds that are not registered. With no
   model call, `OrbitalChoiceSelector.choose` ranks registered seats with sub-agents on
   by fresh quota, then `config/agent-order.json`, then catalog order.
4. **CLI location.** Each CLI's home is `<root>/<kind>` or a `COMMS_DECK_<KIND>_HOME`
   override, read straight from `ProcessInfo` (`GrokCLI.swift:71`, `CodexCLI.swift:33`, …).
   The self-tests point these overrides at fake CLIs.

## 4. Dependencies and vetting

- **Swift packages:** there are none. `Package.swift` declares no `dependencies:` and there is
  no `Package.resolved`. Only Apple SDK frameworks are linked.
- **External binaries at runtime** are not vetted by the app:
  - Agent CLIs come from `curl … | bash` install scripts (`CLIInstallCommands.swift`):
    claude.ai, chatgpt.com/codex, x.ai, mistral.ai, cli.devin.ai. The app pins no version
    and checks no hash or signature. The owner runs the command in Terminal.
  - `git` is `/usr/bin/git`. `gh` is the app-owned install under `<root>/github`.
- **App update** is the one vetted download. `AppUpdate.swift` fetches the latest GitHub
  release, needs `CommsDeck-<version>.dmg.sha256` and checks it with CryptoKit `SHA256`
  before it installs. That catches a damaged file. It does not prove who published it,
  because the checksum comes from the same release as the image.
- Sandboxing of agent processes is written in `AgentSandbox.swift` and `CodexSandbox.swift`,
  which are in scope for SEC-02/SEC-03.

## 5. Seams found

| # | Seam | Where the core reaches out today |
| --- | --- | --- |
| S1 | Root location | `Mailbox.defaultRoot()` reads `COMMS_DECK_HOME` and Application Support |
| S2 | Note store | `Mailbox` + `JsonLinesStore` use `FileManager`, `flock` and `rename` directly |
| S3 | Board/state stores | `CommsTaskStore`, `SubagentStore`, `PilotStore`, `AccountUsageStore` … each builds `root/config/*.json` itself |
| S4 | CLI discovery | `*CLI.appOwned()` / home lookups read `ProcessInfo.environment` and Application Support |
| S5 | Process execution | `AgentCLI.run`, `ProcessRunner`, each `*Turn` builds `Process` directly |
| S6 | Executor registry | the seat list is hard-coded in the UI (`DeckViewModel.swift:662`), so headless hosts (`--mcp`, self-tests) wire their own |
| S7 | Clock/scheduling | `SubagentHub(schedule:)` is already injectable. `now: Date` parameters exist on many calls |
| S8 | Reset list | `AppReset` duplicates the storage layout |

## 6. Proposed injected interfaces (not implemented)

The core should accept these at construction time. Today's file-backed types become
the default conformers, so behaviour and on-disk layout stay the same.

```swift
/// S1/S3/S8 — where state lives, as named locations rather than string paths.
public protocol DeckStorageLayout: Sendable {
    var root: URL { get }
    func url(for location: DeckStorageLocation) -> URL   // .messagesLog, .tasks, .pilot, .subagents, …
    var resettableLocations: [DeckStorageLocation] { get } // replaces AppReset's copy
}

/// S2 — the mailbox's durable primitives, keeping its invariants explicit.
public protocol NoteStorage: Sendable {
    func appendLine<T: Encodable>(_ value: T, to location: DeckStorageLocation) throws   // locked append
    func readLines<T: Decodable>(_ type: T.Type, from location: DeckStorageLocation) throws -> [T]
    func enqueue(_ note: Note, for seat: String) throws                                  // inbox write
    func take(noteID: String, for seat: String) throws -> Note?                          // exactly-once move
    func pending(for seat: String) -> [Note]
}

/// S3 — one small typed store, replacing each per-file struct.
public protocol StateStore<Value>: Sendable {
    associatedtype Value: Codable & Sendable
    func load() -> Value
    func update(_ transform: (Value) throws -> Value) throws -> Value  // must be atomic across processes
}
// e.g. StateStore<[CommsTask]> for config/tasks.json, StateStore<PilotState> for config/pilot.json

/// S4/S5 — start and supervise processes; the only place that touches Process.
public protocol CommandRunner: Sendable {
    func run(_ command: CommandSpec, timeout: TimeInterval,
             cancellation: TurnCancellation?, onStdoutLines: (([String]) -> Void)?) -> CommandOutput
}
public struct CommandSpec: Sendable {   // executable, arguments, workingDirectory, environment, sandbox profile
    public var executable: URL; public var arguments: [String]
    public var workingDirectory: URL?; public var environment: [String: String]
    public var sandboxProfile: String?
}

/// S4 — resolves an agent CLI without reading ProcessInfo inside the core.
public protocol AgentCLIResolver: Sendable {
    func cli(for seat: String) -> (any AgentCLI)?
}

/// S6 — the set of runnable seats, built once by any host (app, --mcp, self-tests).
public protocol RunnerRegistry: Sendable {
    var seats: [String] { get }
    func dispatcher(for seat: String) -> (any SeatTurnDispatcher)?
    func executor(for seat: String) -> (any SubagentExecutor)?
    func usageSource(for seat: String) -> (any AccountUsageSource)?
}
```

Notes on the design:

- `SubagentExecutor`, `SeatTurnDispatcher` and `AccountUsageSource` already work as
  runner seams. `RunnerRegistry` moves the list of seats out of `DeckViewModel`. It does
  not replace these protocols.
- `StateStore.update` must keep cross-process safety. Today `CommsTaskStore` locks
  only within one process, but the app and MCP children share `config/`. The
  file-backed default should use the same `flock` approach as `JsonLinesStore`.
- `CommandRunner` is where SEC-02/SEC-03 (filesystem, network and shell limits) and
  SEC-04 (scoped credentials in `environment`) can be enforced in one place.
- Environment overrides (`COMMS_DECK_HOME`, `COMMS_DECK_<KIND>_HOME`) move to the hosts.
  Each host reads them once and passes a `DeckStorageLayout` and an `AgentCLIResolver`.

## 7. Boundary rules to keep

1. `CommsDeckCore` imports no `SwiftUI`, `AppKit`, `Combine` or `ServiceManagement`. Visual
   identity stays as semantic tokens (`SeatAccent`, SF Symbol names).
2. `CommsDeckSelfTest` depends only on `CommsDeckCore`, never on `CommsDeck`.
3. New stores and runners enter the core through the interfaces above. No new
   `FileManager.default.urls(for: .applicationSupportDirectory…)` or
   `ProcessInfo.processInfo.environment[...]` reads in the core outside the default conformers.
4. Possible CI check, not added this pass:
   `rg -n '^\s*import (SwiftUI|AppKit|Combine)' Sources/CommsDeckCore Sources/CommsDeckSelfTest` must print nothing.

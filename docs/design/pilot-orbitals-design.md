# Design: pilot, orbitals and suborbitals

Status: design only, not built. Written against version 0.11.2 (`b3bfca7`).

Sources read: `HANDOFF.md`, `Subagents.swift`, `AgentBriefing.swift`, the three `*Dispatcher.swift`, `Mailbox.swift`,
`DeckViewModel.swift`, `CommsFeedView.swift`, `WarpCoreView.swift`, plus `AgentTurnModel`, `AgentCLI`, `Note`,
`DeliveryReceipt`, `Seats`, `AppReset`, `TurnActivityViews`.

Two facts shaped the design:

- **No running turn can be cancelled today.** `AgentProcessRunner` only kills a process when its timeout runs out.
- **All three dispatchers repeat the same turn flow** (take notes, pick a batch, run, post, acknowledge).

## Assumptions

From the task:

- **A1.** The pilot's replies to the owner still show in Comms. Agent-to-agent notes, sub-agent results and reasoning
  are hidden; working agents show only the three-dot cards.
- **A2.** Non-pilot seats no longer take owner notes directly; they only work as orbitals started by the pilot.
- **A3.** On a hot-swap, the new pilot adopts every running orbital, and a handover briefing lists the whole tree.
  The old pilot becomes an ordinary seat.
- **A4.** Depth is capped at 2: orbitals can start suborbitals, suborbitals cannot start more.

Added here:

- **A5.** Open orbitals survive a restart, parked and idle. "Zero agents running" means no pilot and nothing working,
  not that everything is closed.
- **A6.** The pilot's replies to the owner are plain notes. They no longer carry `[[to: seat]]` notes to other seats;
  the pilot works through orbitals.

---

## 1. The main design choice: "pilot" is a role, not a seat

Owner notes and orbitals attach to the **pilot role**, not to a specific seat:

- Owner notes go to a virtual mailbox seat, `pilot` (`inbox/pilot/`).
- Orbitals have `parent = "pilot"`.
- Their results wait in `subagents/results/pilot/`.

Whichever seat is pilot reads from those places. So in a hot-swap nothing moves on disk: the new pilot simply starts
reading the same inbox and result queue. The only per-swap work is the handover briefing and a new session.

## 2. Data model

### 2.1 Pilot store (new file `CommsDeckCore/Pilot.swift`)

```swift
public struct PilotState: Codable, Equatable, Sendable {
    public var seat: String?                  // nil = no pilot (always nil at launch)
    public var epoch: Int                     // +1 on every choose, swap or clear
    public var since: TimeInterval?
    public var lastSeat: String?              // pre-selected in the picker after a restart
    public var handoverPendingFor: String?    // seat whose next turn gets the handover briefing
}

public enum PilotEventKind: String, Codable, Sendable { case chosen, swapped, cleared }

public struct PilotEvent: Codable, Equatable, Sendable {
    public let kind: PilotEventKind
    public let from: String?
    public let to: String?
    public let epoch: Int
    public let time: TimeInterval
    public let reason: String?                // "owner", "signed out", "app started"
    public let adoptedOrbitals: Int
    public let adoptedSuborbitals: Int
}

/// `config/pilot.json`; events appended to `log/pilot.jsonl`. Every change goes through one static lock.
public struct PilotStore: Sendable {
    public init(root: URL)
    public func load() -> PilotState
    public func currentSeat() -> String?
    public func choose(_ seat: String, reason: String, tree: SubagentTreeCounts) -> PilotEvent
    public func clear(reason: String) -> PilotEvent?
    /// True once for `seat` after it became pilot; clears `handoverPendingFor`.
    public func consumeHandover(for seat: String) -> Bool
    public func events() -> [PilotEvent]
    /// seat = nil, keeps lastSeat, logs `.cleared("app started")` if a pilot was set.
    public func resetOnLaunch()
}

public struct SubagentTreeCounts: Sendable { public let orbitals: Int; public let suborbitals: Int }
```

**Recommendation: no pilot at startup, but remember the last one.** `resetOnLaunch()` sets `seat` to nil, keeps
`lastSeat`, and logs the event. The core then shows "Choose pilot" with the last pilot pre-selected, so restoring it is
one click. This matches "zero agents running" and avoids silently spending a turn at launch.

### 2.2 Virtual seat `pilot`

Changes in `Seats.swift`, `Mailbox.swift` and `DeliveryReceipt.swift`:

- Add `Seats.pilot = "pilot"` with a descriptor whose display name is "Pilot".
- `Recipients.resolve` accepts `pilot`.
- `configuredSeatIDs()` filters out `pilot`, like `owner`.
- `timeline()` already scans `Seats.known` inboxes; `pilot` must be in `known` for that (and for `delivered/pilot`).
- `buildReport` maps the recipient `pilot` to the state of `PilotStore(root:).currentSeat()`. New
  `WaitReason.noPilot` when it is nil.
- `DeliveryEvent` gets an optional `takenBy: String?` (decoded if present), so a receipt shows
  "Delivered to Pilot (Claude)". `Mailbox.take(for:takenBy:)` records it.
- Name clash: `SeatDescriptor.isPrimaryPilotSeat` already exists with an unrelated meaning. Rename it to
  `isPrimarySeat`.
- `Subagents.isValidName` already rejects every `Seats.known` id, so "pilot" can never be a sub-agent name.

### 2.3 Note

Add `via: String?` to `Note`. It is `"pilot"` on owner→pilot notes and on the pilot's replies. Add it to the custom
`init(from:)` with `decodeIfPresent`, to the memberwise init, and to `Mailbox.send(... via:)`. The feed filter and the
pilot's earlier-notes history both use it.

### 2.4 Sub-agent tree (in `Subagents.swift`)

`Subagent` keeps `parent: String` so old records still decode, but its meaning changes:

| `parent` value       | `level` | Meaning                          |
|----------------------|---------|----------------------------------|
| `"pilot"`            | 1       | Orbital                          |
| `"sub:<orbitalID>"`  | 2       | Suborbital                       |
| a seat id            | —       | Legacy record, before migration  |

New fields, all decoded with `decodeIfPresent` and defaults:

```swift
public var level: Int                  // 1 or 2 (legacy: 1)
public var requestedBy: String         // seat that gave the current task: the pilot seat, or the orbital's target
public var adoptedEpoch: Int           // pilot epoch it was last adopted under (shown in the handover)
public var lastResultPreview: String?  // first 300 characters of the last result, for the status tree and handover

public enum SubagentParent: Hashable, Sendable {
    case pilot
    case orbital(String)               // orbital id
    case legacySeat(String)
}
public var parentRef: SubagentParent { get }   // computed from `parent`
public var path: String                // "Audit" or "Audit/Lint"; the orbital's name is looked up for level 2
```

A tree view for callers:

```swift
public struct OrbitNode: Identifiable, Equatable, Sendable {
    public let agent: Subagent
    public let children: [OrbitNode]   // empty for suborbitals
    public var id: String { agent.id }
}
```

Result queues become `results/<queueKey>/`, where `queueKey` is `"pilot"` or `"sub-<orbitalID>"`. Replace
`AgentToolStore.isSafeSeatID` in `resultFiles` with `SubagentStore.isSafeQueueKey` (letters, digits, `-`, `_`).

`SubagentResult` gains:

```swift
public let level: Int
public let path: String
public let wakes: Bool                 // false for interim results
public let kind: SubagentResultKind
public enum SubagentResultKind: String, Codable, Sendable {
    case final        // an answer for whoever is above
    case interim      // the orbital started suborbitals; it will report again
    case interrupted  // the app quit mid-task
    case bubbled      // a suborbital result passed up because its orbital could not take it
}
```

New store API:

```swift
func children(of orbitalID: String) -> [Subagent]
public func tree() -> [OrbitNode]
func closeCascade(id: String) -> (closed: [Subagent], children: Int)
/// Renames waking result files into `results/pilot/.claimed/<seat>/` (atomic), plus any interim ones.
func claimBatch(queue: String, by seat: String) -> SubagentResultBatch
/// Puts claimed files back in the queue. On a failed turn and at launch.
func releaseClaims(seat: String?)
func adopt(epoch: Int) -> SubagentTreeCounts
func hasWakingResults(queue: String) -> Bool
```

A rename is atomic, so a draining old pilot and a new pilot can never take the same result.

## 3. How a suborbital's result reaches its orbital

An orbital is not a mailbox seat, so `SubagentHub` itself wakes it.

**When an orbital's run ends** (in `launch`, after the executor returns, in this order):

1. If `isCurrent(id, token)` is false, drop the output, as today.
2. Run `Subagents.extract` on the output and apply its commands with `caller: .orbital(id)`, so suborbitals start
   while the orbital is still marked `.working`. (For a suborbital, tags are stripped and a notice is added to the
   result: "Suborbitals cannot start agents.")
3. Call `finish(...)`. If the orbital now has working children, record the result as `kind: .interim, wakes: false`.
   Otherwise record it as `.final, wakes: true`. It goes to `results/pilot/`.
4. Call `pump(orbitalID:)`.

**When a suborbital finishes,** its result goes to `results/sub-<orbitalID>/`, and then `pump(orbitalID:)` runs.

**`pump(orbitalID:)`** works in one locked store step:

- Do nothing unless the orbital is open, is not `.working`, has no working children, and has waiting results.
- **If it has turns left** (and the crew budget allows): accept a wake task. The task text is
  `AgentBriefing.orbitalWakeSection(results)`. Use one turn and a new token, take the results out of the queue, and
  launch. The orbital's reply becomes its `.final` result for the pilot.
- **If it is out of turns, or the crew budget is used up:** move the child results to `results/pilot/` as
  `.bubbled` with `wakes: true`, adding a line saying "Audit had no turns left to read Lint's result". The pilot sees
  them directly.

Hub API:

```swift
public enum SubagentCaller: Sendable { case pilot(seat: String); case orbital(id: String) }
public func handle(reply: String, caller: SubagentCaller, callerPolicy: AgentToolPolicy) -> (text: String, notices: [String])
func pump(orbitalID: String)
```

Decisions:

- **Wake turns do use the orbital's turns.** Each one is a real, paid CLI turn. The orbital rules say so, so orbitals
  budget for it.
- **If the orbital is busy,** results wait. Every `finish` of the orbital calls `pump` again.
- **Waiting for all children** (no working child before a wake) keeps it to one wake per wave of suborbitals. Every
  child finishes or hits `ReplyTimeLimit`, so no starvation timer is needed.
- **If the pilot gives an idle orbital a new task while child results wait,** `accept` folds those results into the
  task text and removes them from the queue. That saves a turn.
- **Interim results do not wake the pilot.** They are added to the pilot's next turn (taken from the queue with that
  batch) and appear in its status tree as "Audit: waiting on 2 suborbitals".
- **`replyTo` / `hops`** are no longer needed for routing: everything at level 1 answers the pilot, and the pilot
  answers the owner. Keep the fields for decoding; set `replyTo = "owner"`, `hops = 0`.

## 4. Budgets and limits

New file `CommsDeckCore/OrbitBudget.swift`, stored in `config/orbit-budget.json` and edited by the owner in
Settings → Crew:

```swift
public struct OrbitBudget: Codable, Equatable, Sendable {
    public var maxOrbitals = 6
    public var orbitalTurnsDefault = 5
    public var orbitalTurnsMax = 30
    public var maxSuborbitalsPerOrbital = 3
    public var maxSuborbitalsTotal = 9
    public var suborbitalTurnsDefault = 3
    public var suborbitalTurnsMax = 10
    public var treeTurnLimit = 150            // every orbital and suborbital turn, wakes included
}
public struct OrbitBudgetStore: Sendable {
    public init(root: URL)
    public func load() -> OrbitBudget
    public func save(_ budget: OrbitBudget) throws      // clamps to sane ranges
}
public struct CrewTurnCounter: Codable, Equatable, Sendable {    // subagents/budget.json
    public var treeTurnsUsed: Int
    public var since: TimeInterval
}
```

The running counter lives in `subagents/budget.json`:

- It resets at app launch and when the owner clicks "Reset counter" in Settings or in the core's hover card.
- Every accept (start, task or wake) checks and increments it, in the same lock as today's checks.
- When it is used up, the start or task is refused with: "The crew's turn budget (150) is used up. Ask the owner to
  raise it."
- A wake that is refused for budget is passed up to the pilot (`.bubbled`).

What each party can change:

- **Pilot:** `turns N` on its orbitals, up to `orbitalTurnsMax`, and on suborbitals by path
  (`[[subagent: Audit/Lint turns 4]]`), up to `suborbitalTurnsMax`. It can close any node: `[[close: Audit/Lint]]`.
  The pilot may not give a suborbital a task by path (only budget and close); work goes through the orbital.
- **Orbital:** only its own suborbitals, with plain names.
- **Owner:** only the owner changes the caps. The pilot can ask in its reply.

The pilot sees all of it in its status block (§8). The owner sees a gauge in the core's hover card
("Crew turns 23/150 · orbitals 3/6 · suborbitals 2/9").

`Subagents.defaultTurns`, `maxTurns` and `maxOpen` become reads of `OrbitBudget`; the store takes the budget as a
parameter so checks can inject one.

`SubagentCommand` parsing: the header's first word may be a path `Name/Child`. `parse` returns
`.message(name: "Audit/Lint", ...)` and `.close(name: "Audit/Lint")`; the hub resolves paths only for a
`.pilot` caller.

## 5. Routing

- The composer always targets the pilot: `mailbox.send(from: owner, to: "pilot", via: "pilot", …)`. The recipient
  chips are removed. `composerRecipients`, `toggleComposerRecipient` and `Seats.composerRecipients` are deleted.
  `toggleSidebarSeat` no longer sets recipients.
- **No pilot:**
  - `canSendDraft` is false.
  - The field's placeholder reads "Choose a pilot: click the core above".
  - The Send button's help text says the same.
  - Clicking the disabled area (or ⌘↩) pulses the core.
  - The draft is kept.
- **Dispatchers:** `hasWork()` is true only when `pilot.currentSeat() == seatID` and either a live note is in
  `inbox/pilot` or a waking result is in `results/pilot`. `processInbox` takes notes from `Seats.pilot`. Non-pilot
  seats never run owner turns (A2); they only run `runSubagentTurn`.
- **Old seat inboxes:** notes in `inbox/<seat>` are never taken. Migration handles them (§12).
- **Pilot replies** go only to `owner`. `AgentNotes.plan` gets `allowAgentNotes: false`. A `[[to:]]` block is removed
  and the reply gets the notice "[Comms Deck: notes to other agents are off; use an orbital.]".
- **MCP:** external clients may send to `pilot`. Notes they send to concrete seats wait unanswered, the same as Lumo
  today. Flag for the owner.

## 6. The feed

`DeckViewModel.filteredEntries` becomes `feedItems: [FeedItem]`:

```swift
enum FeedItem: Identifiable, Equatable {
    case note(TimelineEntry)
    case pilotEvent(PilotEvent)
}
```

Under **All** (the default) it shows:

- owner→pilot notes and pilot→owner replies (`via == "pilot"`)
- `PilotEvent` rows ("Pilot: Claude → Codex. Codex adopted 3 orbitals, 2 suborbitals"), merged by time from
  `log/pilot.jsonl`
- `[Comms Deck]` failure notices to the owner

Hidden:

- legacy agent-to-agent notes
- reasoning panels: traces are still saved, but the reply card shows no expander (A1)
- sub-agent traffic, which was never notes

The filter decision is a pure function in Core so it can be checked: `FeedFilter.visible(note:filter:) -> Bool`.

Working state is one tree at the bottom of the feed, replacing today's separate `GrokTurnRow`s and
`SubagentActivityCard`s. It is a new `CrewActivityTree` in `TurnActivityViews.swift`:

- a pilot card with the three animated dots and elapsed time (`TurnActivityCard` with a `compact` style)
- one indented card per working orbital
- suborbitals indented under their orbital

A non-working parent with working children still shows as a thin label row, so the tree reads correctly. A draining
former pilot shows as "Claude (handing over)".

Hidden traffic stays inspectable in four places:

- **A new "Crew" filter pill** (`CommsFilter.crew`). It shows everything the All filter hides (legacy and
  agent-to-agent notes) with reasoning expanders.
- **The Delivery Inspector.** It keeps "Show reasoning" for any reply that has a trace.
- **`SubagentDetailView`.** It gains:
  - its path and level
  - its children, each clickable
  - the full transcript, with wake turns marked "Woken with results from Lint, Fmt"
  - interim and bubbled results
  - Close, which cascades and asks first
- **Sidebar.** Orbitals are listed under a "Pilot" header, with suborbitals indented, rather than under each seat.

## 7. Hot-swap

`DeckViewModel.choosePilot(_ seat:)`, from the picker:

1. **Check readiness.** The seat must be configured and signed in. If its Sub-agents switch is off, offer
   "Turn on Sub-agents and continue" or "Pilot without orbitals".
2. **If the current pilot A is mid-turn,** show a dialog:
   - "Switch now: Claude's answer will still be posted" (the default)
   - "Switch when Claude finishes", which stores `pendingSwapSeat`; `AgentTurnModel.finished` applies it
   - "Cancel"

   I do not recommend killing the turn: it may be halfway through editing files, and the runner has no cancel. A
   "Stop turn" option is optional work (§13).
3. **`PilotStore.choose(B)`, in one lock:**
   - `epoch += 1`
   - `seat = B`, `handoverPendingFor = B`, `lastSeat = B`
   - append a `PilotEvent` with tree counts
   - `SubagentStore.adopt(epoch:)` sets `adoptedEpoch` on every open node
   - **Reparenting is a no-op:** parents are `"pilot"` or `"sub:<id>"`, so no record changes owner.

   `requestedBy` stays as history. Future launches use B's policy, because `launch` loads the caller policy from
   `requestedBy` = the current pilot at accept time, not from `agent.parent`.
4. **Sessions:** becoming pilot always starts a fresh session. Call `sessions.clear(seat: B)` (Claude:
   `ClaudeSessionStore`; Codex: thread store; Grok: `sessions.clear(seat:)`) and `ContextUsageStore.clear(seat: B)`.
   Do it in the dispatcher at the start of the handover turn (`PilotTurn.prepare` sees `consumeHandover == true`),
   so the app layer does not need each CLI's session store. The first turn's `earlier` comes from
   `AgentBriefing.pilotHistory(timeline)`: every `via == "pilot"` note, from any pilot, within today's 40-note /
   60k-character limits. Leave A's session alone; it is cleared if A becomes pilot again.
5. **If A is draining (switched mid-turn):**
   - A's dispatcher captured `turnEpoch` at the start.
   - It still posts its reply to the owner (`via: pilot`, labelled "Claude (former pilot)").
   - Its tags still act on the tree; the parent is the role.
   - Its claimed batch is acknowledged on success, or returned to the pool on failure, so B picks it up.
   - The dispatcher appends an FYI line to B's handover ("Claude's last answer, posted after the swap: …" plus the
     first 1,500 characters) by writing `config/pilot-handover-addendum.json`.
6. **First turn for B:** do not spend a turn just to brief. If owner notes or waking results are waiting, B runs at
   once. Otherwise the handover briefing goes in front of B's next turn (`consumeHandover(for: B)`).
7. **Old pilot A** becomes an ordinary seat: it is not drawn at the core and only works as an orbital or suborbital
   kind.

## 8. Briefing text

New functions in `AgentBriefing.swift` plus a new `PilotBriefing.swift`.

### 8.1 Pilot rules (`pilotRules()`, which replace `rules()` for the pilot)

> You are {Name}, the **pilot** of Comms Deck, a local macOS app. The owner talks only to you. Other agents work for
> you as **orbitals**: background agents you start, give work to, and close. Orbitals may start **suborbitals** of
> their own (one level, no deeper).
> - Each message starts with a status block from the app: your tools, your crew (every orbital and suborbital, its
>   task, turns left, and last result), and the crew's budget. Trust the newest status block over anything earlier,
>   including your own replies.
> - Your plain-text reply goes to the owner. Do not address or sign it. Keep it short unless asked for detail. Your
>   working notes, orbitals and results are not shown to the owner, so report what matters in your reply.
> - Delegate by default: when a request needs real work (building or changing code, research, reviews, anything
>   longer than a quick answer), start one or more orbitals and reply at once with who is doing what. You stay free
>   to coordinate, review their results and check them before reporting. Do it yourself only for quick answers and
>   small edits, or when an orbital cannot, and say why. Give parallel orbitals separate files.
> - Orbital tags, on a line of their own at the end of your reply: `[[subagent: codex as Audit turns 8]]` with the
>   task under it; `[[subagent: Audit]]` with a follow-up; `[[subagent: Audit turns 12]]`; `[[close: Audit]]`. For an
>   orbital's suborbitals: `[[subagent: Audit/Lint turns 4]]` and `[[close: Audit/Lint]]`.
> - The pilot can change. If a message begins with a handover, you have taken over from another pilot: the crew is
>   now yours, and the earlier notes show the conversation so far.
> - You cannot message other agents directly. Use an orbital.
> - Do not try a tool the status block lists as OFF; say so. Do not use a tool to ask the owner a question; put it in
>   your reply. Never ask for or repeat passwords, tokens, or sign-in links.

### 8.2 Pilot status block (`pilotStatusBlock()`)

Tools, repositories and version as today, then:

```
Crew (12 of 150 crew turns used; orbitals 2 of 6; suborbitals 1 of 9, at most 3 per orbital):
- Audit (Codex), working 3m on: "Review Subagents.swift for…", 2 of 8 turns left
  - Lint (Grok), idle, 1 of 3 turns left. Last result: "No issues in…"
- Docs (Claude), idle, waiting on 0 suborbitals, 4 of 5 turns left. Last result: "Updated HANDOFF…"
Interim: Audit started 1 suborbital and will report when it finishes.
```

Tasks are cut to 120 characters, previews to 160. With Sub-agents OFF it reads "Orbitals: OFF (the owner can switch
Sub-agents on in Accounts)" and lists the crew anyway.

### 8.3 Handover (`handoverSection(event:tree:addendum:)`, in front of the first turn)

> [Handover] You are now the pilot. You took over from {Old} at {time}. The owner chose this. You have adopted every
> running orbital listed in the status block. Each one keeps its conversation, so give it follow-ups by name. Results
> already waiting are included below. The earlier notes are the conversation between the owner and the pilot so far.
> {Addendum: Old's last answer, if it was posted after the swap.} Tell the owner in one line that you have taken over,
> then carry on with what was in progress.

If there was no earlier pilot (first pick after launch), the first sentence becomes "You were chosen as pilot at
{time}." The rest still lists any parked orbitals and interrupted results.

### 8.4 Orbital rules (`orbitalRules()`; prompt `orbitalPrompt(task:pilotSeat:)`)

> You are {Name}, an **orbital** working for the pilot of Comms Deck. Your answer goes to the pilot, not the owner.
> The pilot can change between tasks; each task names the current one.
> - Only your final message reaches the pilot. Anything earlier in the turn is lost, so put the whole answer
>   (findings, file changes, test results, anything unfinished) in that last message.
> - Nobody can answer questions during your turn; make reasonable assumptions and say what they were.
> - Your working folder is yours until you are closed, then it is deleted.
> - Do not try a tool the task lists as OFF. Never ask for or repeat passwords, tokens, or sign-in links.
> - {if the orbital's Sub-agents switch is on} You can start up to {3} suborbitals, background agents that do parts of
>   your task: `[[subagent: grok as Lint turns 3]]` with the task under it, `[[subagent: Lint]]`, `[[close: Lint]]`.
>   Suborbitals cannot start their own. If you start any, the answer from this turn is held as interim. You will be
>   woken with their results in a later task, which uses one of your turns. Your answer then goes to the pilot. Keep
>   a turn for that.
> - You cannot message other agents. `[[to: …]]` is ignored.

Each task prompt starts with `[Comms Deck orbital task] Pilot: {Name}. You: {path}, {n} of {m} turns left.`, then the
tools (`accessLines()` without the pilot's crew section), then the task. A wake task reads
"Your suborbitals finished:" followed by `resultsSection`-style blocks, then "Answer the pilot with the combined
result. Give more work or close suborbitals as needed."

### 8.5 Suborbital rules (`suborbitalRules(orbital:)`)

Today's `subagentRules`, naming "orbital {Name} ({Kind}), part of the pilot's crew" as the caller. They say it cannot
start agents, and its answer goes to that orbital.

### 8.6 Executor API change

Replace `runSubagentTurn(task:caller:policy:workspace:sessionID:)` with:

```swift
public enum SubagentRole: Equatable, Sendable {
    case orbital(pilotSeat: String, canLaunch: Bool, kinds: [String], suborbitalLimit: Int)
    case suborbital(orbitalPath: String, orbitalKind: String)
}

public struct SubagentTurnRequest: Sendable {
    public let role: SubagentRole
    public let name: String
    public let task: String
    public let policy: AgentToolPolicy
    public let workspace: URL
    public let sessionID: String?
    public let turnsLeft: Int
    public let turnLimit: Int
}

public protocol SubagentExecutor: AnyObject, Sendable {
    var seatID: String { get }
    func runSubagentTurn(_ request: SubagentTurnRequest) -> Result<SubagentTurnOutput, SubagentFailure>
}
```

The dispatcher builds the rules and prompt from `role` (`AgentBriefing.orbitalRules` / `suborbitalRules` and the
matching prompts). Policies:

```swift
// Orbital: pilot ∩ target, never memory; keeps .subagents only when both have it.
static func orbitalPolicy(pilot: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy
// Suborbital: orbital's effective policy ∩ target, minus .subagents and .remember.
static func suborbitalPolicy(orbital: AgentToolPolicy, target: AgentToolPolicy) -> AgentToolPolicy
```

`launch` computes the policy at run time from `requestedBy` (pilot seat for orbitals) and, for suborbitals, the
orbital's recomputed effective policy; the switches are still checked before every turn.

## 9. Edge cases

| Case | Behaviour |
|---|---|
| Pilot's Sub-agents switch off | The pilot can still answer. Tags get today's notice. The status block says "Orbitals: OFF". The picker warns first. Turning it off mid-flight: running orbitals finish, new tasks are refused per launch (as now). |
| Pilot's other switches off | Affects only the pilot's own work, plus the orbital intersection for future tasks. |
| Pilot signs out (`disconnectSeat`) or its seat is removed | `PilotStore.clear(reason: "signed out")`, a feed row, and the composer is disabled with the hint. Orbitals keep working (they may be other kinds; one of the pilot's kind fails its next launch with "not available"). Results wait in `results/pilot`. Claims are released. |
| Pilot's turns keep failing | Today's 3-attempt rule applies to the batch. After 2 failed pilot turns in a row, a banner says "Codex can't answer; click the core to switch pilot". |
| Closing an orbital that has suborbitals | `closeCascade(id:)` in one lock: children first (record, transcript, folder, queued results), then the orbital, its `sub-<id>` queue, and its results in `results/pilot` and `.claimed`. Running processes are not killed; their results are dropped by the token check. The owner's ✕ asks "Close Audit and its 2 suborbitals?". The pilot's `[[close: Audit]]` cascades and adds "(and 2 suborbitals)" to the notices. |
| A suborbital closes while its orbital waits on it | `pump(orbitalID)` runs after every close. |
| An orbital's target signs out | Its next launch fails with "not available" (existing path); the failure result goes to the pilot. |
| App restarts mid-work | `recoverInterrupted()` marks each working node `.failed` and writes an `.interrupted` result to its parent's queue ("Interrupted when the app quit"), so the orbital wakes or the pilot hears. `releaseClaims(seat: nil)` runs. `PilotStore.resetOnLaunch()` clears the pilot, and owner notes wait in `inbox/pilot`. The crew counter resets. On the first pick, the handover lists parked orbitals and the interrupted results. |
| Start over | Add `config/pilot.json`, `config/orbit-budget.json` and `config/pilot-handover-addendum.json` (and the migration marker) to `AppReset.removedItems`; `log/` already covers `pilot.jsonl`. `subagents/` (budget counter included) is already listed. Update `ResetChecks`. |
| Same kind as pilot and orbital | Fine. Sub-agent turns are separate processes outside the dispatcher's lock. |
| Swap to the current pilot, or pick with none connected | No-op. The picker lists only signed-in, configured seats and links to Accounts when the list is empty. |
| Two pilots at once (A draining, B new) | Inbox `take` and `claimBatch` are both renames, so no double handling. Tags from both apply to one tree under one lock. |
| Private notes | Still never taken; they stay in `inbox/pilot`. |
| `pendingSwapSeat` target signs out before A finishes | The pending swap is dropped with a banner. |

## 10. Warp Core

Files: `WarpCoreView.swift`, `WarpCoreScene.swift`, and a new `PilotPickerView.swift`.

**The core:**

- With no pilot it is dim and pulses slowly, labelled "Choose pilot".
- With a pilot it has a ring in the pilot's seat colour, the pilot's symbol in the centre, and a fast pulse while the
  pilot works.
- Tap test: `layout.isCore(location)`, within `coreRadius * 1.6`.
- Clicking opens a popover (`PilotPickerView`): connected seats with a sign-in dot and a Sub-agents switch badge, the
  current pilot ticked, `lastSeat` pre-selected after a restart, a "No pilot" row, and the crew gauge with
  "Reset counter".

**Bodies:**

- Planets become **orbitals**: coloured by `target`, with Kepler orbits as today, laid out by `OrbitNode` order.
  `WarpCoreScene` takes `[OrbitNode]` instead of seats.
- Suborbitals are the existing diamonds orbiting their orbital.
- Connected seats that are not pilot are not drawn (A2).
- Clicking an orbital or suborbital opens `SubagentDetailView`; hovering shows path, kind, status, turns and task.
- A working node pulses with today's working ring.

**Launch animation.** A new `OrbitalTransitions` in Core keeps it testable:

```swift
public struct OrbitalTransitions: Equatable, Sendable {
    public private(set) var firstSeen: [String: TimeInterval]
    public private(set) var departing: [String: (node: OrbitNode, since: TimeInterval)]  // Equatable by id
    public mutating func update(ids: Set<String>, nodes: [OrbitNode], now: TimeInterval, isLaunch: Bool)
    public func birthProgress(_ id: String, now: TimeInterval) -> Double          // 0...1
    public func departureProgress(_ id: String, now: TimeInterval) -> Double?
    public static let birth: TimeInterval = 1.2, subBirth: TimeInterval = 0.8, departure: TimeInterval = 0.5
}
```

Updated in `DeckViewModel.refresh`. Nodes present at launch count as already born (no animation storm).

- **Birth (1.2 s):** the body leaves the core centre on an outward spiral. Its radius follows `easeOutBack(t)` toward
  the target orbit, while it grows from 0 to full size. A ring flash starts at the core, 0.4 s, in the orbital's
  colour.
- **Suborbital birth:** the same from the orbital's centre, 0.8 s.
- **Close:** 0.5 s, shrinking and fading. A cascade runs children first.
- **Reduce Motion:** a 0.3 s fade.

## 11. Changes outside the view layer

- **`PilotTurn.swift` (new).** It holds the shared pilot turn steps so the three dispatchers stop duplicating them:

  ```swift
  public struct PreparedPilotTurn {
      public let seat: String
      public let epoch: Int
      public let notes: [Note]
      public let batch: SubagentResultBatch
      public let isHandover: Bool          // caller clears its session first
      public let earlier: [Note]
      public let prompt: String            // handover + status block + notes + results
      public let briefing: AgentBriefing
  }
  public enum PilotTurn {
      public static func prepare(seat: String, mailbox: Mailbox, hub: SubagentHub, pilot: PilotStore,
                                 makeBriefing: () -> AgentBriefing) -> PreparedPilotTurn?
      public static func complete(reply: String, prepared: PreparedPilotTurn, mailbox: Mailbox,
                                  hub: SubagentHub, pilot: PilotStore, trace: GrokTurnTrace?) -> DispatchOutcome
      public static func fail(_ message: String, prepared: PreparedPilotTurn, mailbox: Mailbox,
                              hub: SubagentHub) -> DispatchOutcome
  }
  ```

  - `prepare` takes the notes, claims the batch, records `turnEpoch`, and builds `earlier`, handover and results.
  - `complete` applies tags with `caller: .pilot(seat)`, plans with `allowAgentNotes: false`, posts with
    `via: "pilot"`, saves the trace, acknowledges, and writes the handover addendum if `epoch` is no longer current.
  - `fail` returns the batch to the pool and sends the failure notice.

  Each dispatcher keeps only its CLI-specific run, session and retry code.
- **`DeckViewModel`:**
  - `pilotSeat`, `pilotCandidates`, `choosePilot(_:)`, `pendingSwapSeat`
  - `orbitTree: [OrbitNode]`, replacing `subagentsByParent`
  - `feedItems`
  - `crewBudget`, `crewCounter`, `resetCrewCounter()`
  - `orbitalTransitions`, `openSubagent(id:)`
  - `closeSubagent` cascades with confirmation
  - `disconnectSeat` clears the pilot
  - init calls, in order: `PilotMigration.run`, `SubagentStore.migrateLegacy`, `recoverInterrupted`,
    `releaseClaims(nil)`, `PilotStore.resetOnLaunch`, counter reset.

## 12. Migration from today's model

`PilotMigration.run(root:)` in `Pilot.swift`. Called once from `DeckViewModel.init` before `recoverInterrupted`, it
is idempotent and writes the marker `config/pilot-migration-v1`.

1. **Open sub-agents** (parent = a seat id) become orbitals: `parent = "pilot"`, `level = 1`, `requestedBy` = the old
   parent. Name clashes across seats get suffixes (Audit, Audit2), and the renames are listed in a one-time banner.
   If there are more than `maxOrbitals`, keep them all and block new starts until the count is under the cap. Never
   close automatically. (Implemented as `SubagentStore.migrateLegacy()` in WP2, called by `PilotMigration`.)
2. **Waiting results** in `results/<seat>/` move to `results/pilot/` (rename; names stay time-sortable), with
   `replyTo` set to the owner, `kind = .final`, `wakes = true`.
3. **Live notes still in `inbox/<seat>`:**
   - From the owner: shown once in a banner, "3 earlier notes to Grok were never answered. **Forward to pilot** /
     **Archive**". Forward sends one quoting note to `pilot`; both choices move the originals to `delivered/` with an
     event. API: `PilotMigration.strandedOwnerNotes(mailbox:) -> [Note]`,
     `forward(_:)`, `archive(_:)`.
   - Between agents: archived silently (moved, with a `delivered` event and `takenBy: "migration"`).
4. **Sessions** are untouched; becoming pilot clears them.
5. **Old notes stay in history;** their lack of `via` puts them under the Crew pill.
6. **Docs:** `HANDOFF.md` gets a "Pilot and orbitals" section, replacing the sub-agent paragraph and the composer line
   ("sends to every connected agent when none is selected"). Add an open item for MCP notes to concrete seats.

## 13. Build plan

Each package lists the files only it may change, what it depends on, and its checks. The cross-package contracts are
the type signatures in §2, §4, §8.6 and §11: freeze them before parallel work starts. The quickest way is for WP1 and
WP2 to land their public type declarations first, even with stubbed bodies.

### WP1: pilot role and mailbox (Core). No dependencies.

- **Files:** new `Pilot.swift` (PilotState/Store/Event, PilotMigration), `Seats.swift`, `Mailbox.swift`, `Note.swift`,
  `DeliveryReceipt.swift`, the file holding `Recipients`, `AppReset.swift`; new `CommsDeckSelfTest/PilotChecks.swift`;
  `ResetChecks.swift`, `MailboxChecks.swift`.
- **Checks:**
  - choose, swap and clear increase the epoch and append events
  - `resetOnLaunch` keeps `lastSeat`
  - `send(to: "pilot")` lands in `inbox/pilot` and never in `configuredSeatIDs`
  - a receipt shows `takenBy` and `.noPilot`
  - old `Note` and `DeliveryEvent` JSON still decode
  - reset removes the new files
  - migration steps 3–4 on a fixture are idempotent

### WP2: sub-agent tree, budgets and wake (Core). No dependencies.

- **Files:** `Subagents.swift` (you may split the store into a new `SubagentStore.swift`), new `OrbitBudget.swift`,
  `SubagentChecks.swift`.
- **Contents:** `parentRef`, `level`, path parsing (`Audit/Lint`), queues, `claimBatch` and `releaseClaims`,
  `closeCascade`, `pump`, interim and bubbled results, `recoverInterrupted` writing interrupted results,
  `SubagentTurnRequest` and `SubagentRole`, the new executor protocol, the crew counter, and migration steps 1–2 as
  `SubagentStore.migrateLegacy()`.
- **Checks**, using fake executors and an immediate scheduler:
  - depth 2 is refused
  - per-orbital and total caps, and tree-turn exhaustion
  - an orbital with children records interim, and is woken exactly once after the last child
  - a wake uses a turn; with 0 turns left the result bubbles to the pilot
  - a busy orbital is woken after its own finish
  - a new task to an idle orbital folds in waiting child results
  - a cascade close drops late results
  - two claimants never share a file; released claims return
  - interrupted results unwind the tree
  - legacy records decode and migrate, with clashing names renamed

### WP3: briefings (Core). Depends on WP1 and WP2 types.

- **Files:** `AgentBriefing.swift`, new `PilotBriefing.swift`, new `CommsDeckSelfTest/BriefingChecks.swift`.
- **Contents:** `pilotRules`, `pilotStatusBlock` (tree and budget), `handoverSection`, `pilotHistory`, orbital and
  suborbital rules and prompts, `orbitalWakeSection`, the two policy functions if not placed in WP2.
- **Checks:**
  - the status tree renders nested nodes and budget numbers
  - the handover lists every node and the addendum
  - orbital rules show suborbital tags only when allowed; suborbital rules forbid them
  - `pilotHistory` picks only `via == "pilot"` notes, across seats

### WP4: dispatchers and the pilot turn (Core). Depends on WP1–WP3.

- **Files:** new `PilotTurn.swift`, `ClaudeDispatcher.swift`, `CodexDispatcher.swift`, `GrokDispatcher.swift`,
  `AgentNotes.swift` (`allowAgentNotes`), `DispatchChecks.swift`, `ClaudeChecks.swift`, `CodexChecks.swift`,
  `GrokChecks.swift`.
- **Optional:** a cancel token in `AgentCLI.swift` for a later "Stop turn".
- **Checks**, with fake CLIs:
  - a non-pilot `hasWork()` is false even with notes in its own inbox
  - the pilot takes from `inbox/pilot`
  - replies are posted with `via` to the owner, and `[[to:]]` is removed with a notice
  - a swap during a turn: the old reply is still posted, the addendum written, and the new pilot gets the handover
    once with a cleared session
  - a failed turn returns the claimed results
  - `runSubagentTurn(request)` uses the right rules per role

### WP5: app state and feed (app). Depends on WP1 and WP2 (and WP3 for previews); runs alongside WP4.

- **Files:** `DeckViewModel.swift`, `AgentTurnModel.swift` (`pendingSwapSeat` hook, pilot-aware `tick`),
  `CommsFeedView.swift` (composer always to the pilot, no-pilot state, Crew pill, `FeedItem.pilotEvent` rows, no
  reasoning expander under All), `TurnActivityViews.swift` (`CrewActivityTree`), `SubagentDetailView.swift`,
  `SidebarView.swift` (Pilot section, nested orbitals), `SettingsScreen.swift` (Crew budget, migration banner).
- **Owns the view-model API** WP6 uses: `pilotSeat`, `pilotCandidates`, `choosePilot`, `orbitTree`, `crewBudget`,
  `orbitalTransitions`, `openSubagent(id:)`.
- **Checks:**
  - `swift build`
  - pure helpers in Core, checked in `PilotChecks`: `FeedFilter.visible(note:filter:)` and
    `canSend(pilot:text:attachments:)` (place them in `Pilot.swift` by agreement with WP1, or a new
    `FeedFilter.swift` owned by WP5)
  - by hand: send with and without a pilot, the swap dialog, the three-dot tree

### WP6: Warp Core and picker (app plus a small Core piece). Depends on WP2 types and the WP5 model API (agree a stub first).

- **Files:** `WarpCoreView.swift`, `WarpCoreScene.swift` (bodies from `OrbitNode`), new `PilotPickerView.swift`, new
  `CommsDeckCore/OrbitalTransitions.swift`, `WarpCoreChecks.swift`.
- **Checks:**
  - scene layout from a tree
  - core tap test
  - transition progress (birth 0→1 over 1.2 s, eased; departing removed after 0.5 s; Reduce Motion gives a fade;
    nodes present at launch are not animated)
  - by hand: click the core, pick, swap, watch an orbital spiral out

### Order and final checks

WP1 ∥ WP2 → WP3 → WP4, with WP5 ∥ WP6 starting once WP1 and WP2 have landed. Finish with the full
`.build/debug/CommsDeckSelfTest` (235 checks today, plus the new ones), `SWIFTPM_FLAGS="--disable-sandbox"
scripts/make-app.sh`, `HANDOFF.md` updated, and a live run: pick Claude, have it start a Codex orbital that starts a
Grok suborbital, swap to Codex mid-turn, close the orbital.

### Optional work (not needed for the first build)

- **Stop turn.** A cancel token in `AgentProcessRunner` (`AgentCLI.swift`), passed through each CLI's run and
  `processInbox`, so the swap dialog can offer "Stop Claude's turn and switch". Without it, "Switch now" drains.
- **Starvation timer** for orbital wakes. Not needed while every child is bounded by `ReplyTimeLimit`.
- **Seats drawn as a faint hangar** at the edge of the core, if the owner wants to see idle connected seats.

## Points for the owner to confirm

- A1–A4 from the task.
- **Parked orbitals after a restart (A5):** recommended. The alternative is closing everything at launch.
- **"Switch now" lets the old pilot's turn finish and post its answer, rather than killing it.** Killing would need the
  optional Stop turn work.
- **Wake turns use the orbital's turns,** and there is an owner-set crew turn limit (150 by default) that resets at
  launch.
- **No pilot is restored automatically at startup;** the last one is one click away.
- **Notes to non-pilot seats** (old inboxes, MCP) are no longer answered, apart from a one-time Forward/Archive at
  migration.

//
//  DeckViewModel.swift
//  CommsDeck
//
//  Single source of UI state for the three-column macOS app and MenuBarExtra.
//
//  Architectural note:
//  All view state—navigation selection, filter pills, selected message, and
//  composer draft—is modeled here with `@Published` properties rather than
//  view-local `@State` macros. That keeps views declarative, makes state easy
//  to reason about, and allows compilation with standalone macOS Command Line Tools.
//

import AppKit
import Combine
import CommsDeckCore
import SwiftUI

/// Primary navigation destinations in the left sidebar (Slides 01, 04, 05, 06).
enum DeckSection: String, CaseIterable, Identifiable {
    case comms = "Comms"
    case research = "Research Mode"
    case tasks = "Tasks"
    case flightLog = "Flight Log"
    case system = "System"
    case github = "GitHub"
    case memory = "Memory"
    case browser = "Browser"
    case socialMedia = "Social Media"
    case accounts = "Accounts"
    case settings = "Settings"
    case inspire = "Inspire"
    case agentSandbox = "Agent Sandbox"
    case systemsArchitect = "Systems Architect"
    case intelligenceRefinery = "Intelligence Refinery"
    case nodeExplorer = "Node Explorer"
    case agentArena = "Agent Arena"
    case memoryAtlas = "Memory Atlas"
    case networkObservatory = "Network Observatory"
    case securityOperations = "Security Operations Centre"
    case computeFoundry = "Compute Foundry"
    case contextInspector = "Context Inspector"
    case consensusChamber = "Consensus Chamber"
    case economicEngine = "Economic Engine"
    case timeMachine = "Time Machine"
    case toolForge = "Tool Forge"
    case automationStudio = "Automation Studio"

    var id: String { rawValue }

    /// The name the owner sees in the sidebar, page title, and command palette.
    /// `comms` keeps its internal name; its destination is Mission Control, which hosts the Warp Core.
    var title: String {
        self == .comms ? "Mission Control" : rawValue
    }

    /// SF Symbol matching the sidebar iconography in the product mockups.
    var symbolName: String {
        switch self {
        case .comms:
            return "atom"
        case .tasks:
            return "checkmark.square.fill"
        case .flightLog:
            return "book.closed.fill"
        case .system:
            return "gauge"
        case .github:
            return "arrow.triangle.branch"
        case .memory:
            return "books.vertical"
        case .browser:
            return "globe"
        case .socialMedia:
            return "bubble.left.and.bubble.right"
        case .research:
            return "graduationcap"
        case .accounts:
            return "key.fill"
        case .settings:
            return "gearshape.fill"
        case .inspire:
            return "sparkles"
        case .agentSandbox:
            return "square.grid.2x2"
        case .systemsArchitect:
            return "point.3.connected.trianglepath.dotted"
        case .intelligenceRefinery:
            return "doc.text.magnifyingglass"
        case .nodeExplorer:
            return "circle.hexagongrid"
        case .agentArena:
            return "chart.bar"
        case .memoryAtlas:
            return "map"
        case .networkObservatory:
            return "network"
        case .securityOperations:
            return "shield.lefthalf.filled"
        case .computeFoundry:
            return "server.rack"
        case .contextInspector:
            return "chart.bar.doc.horizontal"
        case .consensusChamber:
            return "person.3"
        case .economicEngine:
            return "sterlingsign.circle"
        case .timeMachine:
            return "clock.arrow.circlepath"
        case .toolForge:
            return "wrench.and.screwdriver"
        case .automationStudio:
            return "arrow.triangle.branch"
        }
    }

    var demoGroup: String? {
        switch self {
        case .agentSandbox, .systemsArchitect, .consensusChamber, .timeMachine:
            return "Operations"
        case .intelligenceRefinery, .nodeExplorer, .agentArena, .memoryAtlas, .contextInspector:
            return "Intelligence"
        case .networkObservatory, .computeFoundry, .economicEngine:
            return "Infrastructure"
        case .securityOperations:
            return "Security"
        case .toolForge:
            return "Development"
        case .automationStudio:
            return "Automation"
        default:
            return nil
        }
    }
}

/// Persists the Sources order and appends newly available sections in case order.
enum SidebarOrder {
    static let storageKey = "CommsDeck.sidebarOrder"

    static func load(defaults: UserDefaults = .standard) -> [DeckSection] {
        let visible = DeckSection.allCases.filter { $0 != .system && $0 != .accounts }
        let saved = defaults.stringArray(forKey: storageKey) ?? []
        var seen = Set<DeckSection>()
        let restored = saved.compactMap(DeckSection.init(rawValue:))
            .filter { visible.contains($0) && seen.insert($0).inserted }
        return restored + visible.filter { !seen.contains($0) }
    }

    static func save(_ order: [DeckSection], defaults: UserDefaults = .standard) {
        defaults.set(order.map(\.rawValue), forKey: storageKey)
    }
}

/// One agent row following the pointer. The list stays in `originIDs` until the drag settles.
struct AgentDrag: Equatable {
    let seatID: String
    let originIDs: [String]
    let originIndex: Int
    /// Pointer movement when the drag passed the click threshold. Subtracting it keeps the grab point.
    var translationOrigin: CGSize
    var translation: CGSize
    var landingIndex: Int
    var isOutside: Bool
    var isSettling: Bool

    /// Movement since the row was picked up. Zero at the moment the drag starts, so the row does not jump.
    var visualTranslation: CGSize {
        CGSize(
            width: translation.width - translationOrigin.width,
            height: translation.height - translationOrigin.height
        )
    }
}

/// Combined snapshot of one agent seat for sidebar rows and inspectors.
struct SeatSnapshot: Identifiable, Equatable {
    let descriptor: SeatDescriptor
    let state: SeatState
    let pendingCount: Int

    var id: String { descriptor.id }
}

/// Pairs one chronological `Note` with its live `NoteDeliveryReport`.
struct TimelineEntry: Identifiable, Equatable {
    let note: Note
    let report: NoteDeliveryReport

    var id: String { note.id }
}

/// The account and turn model for one built-in agent.
struct AgentRuntime {
    let seat: String
    let turn: AgentTurnModel
    let accounts: AccountsModel
    let usage: AccountUsageSource?
}

private protocol DeckSubagentDispatcher: SubagentExecutor {
    var subagentHub: SubagentHub? { get set }
}

extension GrokDispatcher: DeckSubagentDispatcher {}
extension CodexDispatcher: DeckSubagentDispatcher {}
extension ClaudeDispatcher: DeckSubagentDispatcher {}
extension VibeDispatcher: DeckSubagentDispatcher {}
extension DevinDispatcher: DeckSubagentDispatcher {}

/// Coordinates disk polling, Comms filtering, message composition, and delivery inspection.
@MainActor
final class DeckViewModel: ObservableObject {

    /// Disk polling cadence while the window or menu bar extra is running.
    static let refreshInterval: TimeInterval = 1.5

    // MARK: - Navigation & Split-Pane Layout State

    @Published private(set) var sidebarSections = SidebarOrder.load()

    func moveSidebarSection(_ section: DeckSection, to target: DeckSection) -> Bool {
        guard let sourceIndex = sidebarSections.firstIndex(of: section),
              let targetIndex = sidebarSections.firstIndex(of: target),
              sourceIndex != targetIndex else { return false }

        var order = sidebarSections
        order.remove(at: sourceIndex)
        order.insert(section, at: targetIndex)
        sidebarSections = order
        SidebarOrder.save(order)
        return true
    }

    /// UserDefaults keys for the pane widths, so a dragged layout survives relaunch (UI-11).
    nonisolated static let sidebarWidthKey = "CommsDeck.sidebarWidth"
    nonisolated static let inspectorWidthKey = "CommsDeck.inspectorWidth"
    nonisolated static let sidebarWidthRange: ClosedRange<CGFloat> = 175...300
    nonisolated static let inspectorWidthRange: ClosedRange<CGFloat> = 240...420

    /// Saved width for `key`, clamped to `range`; `fallback` when nothing valid is stored.
    nonisolated static func storedWidth(_ key: String, fallback: CGFloat, range: ClosedRange<CGFloat>,
                                        defaults: UserDefaults = .standard) -> CGFloat {
        guard let value = defaults.object(forKey: key) as? Double, value.isFinite else { return fallback }
        return min(max(CGFloat(value), range.lowerBound), range.upperBound)
    }

    /// User-adjustable width of the left navigation sidebar (clamped during drag, restored on launch).
    @Published var sidebarWidth: CGFloat = DeckViewModel.storedWidth(
        DeckViewModel.sidebarWidthKey, fallback: 215, range: DeckViewModel.sidebarWidthRange)
    private var sidebarDragStartWidth: CGFloat?

    /// User-adjustable width of the right Delivery Inspector (clamped during drag, restored on launch).
    @Published var inspectorWidth: CGFloat = DeckViewModel.storedWidth(
        DeckViewModel.inspectorWidthKey, fallback: 300, range: DeckViewModel.inspectorWidthRange)
    private var inspectorDragStartWidth: CGFloat?

    /// Whether the command palette sheet is open (⌘K).
    @Published var isCommandPaletteVisible = false

    /// Bumped to move keyboard focus to the sidebar (⌥⌘1, or when the palette closes).
    @Published var sidebarFocusRequest = 0

    /// Bumped to move keyboard focus to the Browser address field (⌘L while Browser is selected).
    @Published var browserAddressFocusRequest = 0

    /// The Social Media source: one local store for its views, filters and selection.
    /// Local records only; nothing here contacts X.
    @Published var socialMedia = SocialMediaStore.sample()
    /// Research Mode's query and results, kept here so they survive leaving the page.
    let research = ResearchPageModel()
    /// The Browser page and its one web view, kept here so the page, address and back/forward
    /// list survive leaving the sidebar. Its data store stays non-persistent; nothing survives quit.
    let browser = BrowserPage()

    /// Whether the left sidebar is visible.
    @Published var isSidebarVisible: Bool = true

    /// Whether the right inspector is visible.
    @Published var isInspectorVisible: Bool = true

    /// Updates `sidebarWidth` smoothly while dragging the left splitter, clamped to `175...300`.
    func dragSidebarSplitter(translationX: CGFloat) {
        let base = sidebarDragStartWidth ?? sidebarWidth
        sidebarDragStartWidth = base
        sidebarWidth = min(max(base + translationX, Self.sidebarWidthRange.lowerBound), Self.sidebarWidthRange.upperBound)
    }

    /// Commits the completed sidebar splitter drag and saves the width for the next launch.
    func endSidebarSplitterDrag() {
        sidebarDragStartWidth = nil
        UserDefaults.standard.set(Double(sidebarWidth), forKey: Self.sidebarWidthKey)
    }

    /// True while Reset is rebuilding the copy in the project folder.
    @Published private(set) var isRebuilding = false

    /// This copy is `build/CommsDeck.app` inside the repository, so Reset rebuilds it first.
    var resetRebuildsFromSource: Bool {
        DevAppRebuild.sourceRoot(for: Bundle.main.bundleURL) != nil
    }

    /// Asks first, then clears the app's own data and restarts the app. Sign-ins and tools are kept.
    /// The copy in the project folder is rebuilt from source first, so the app that opens is current.
    func confirmAndResetComms() {
        guard !isRebuilding else { return }
        let rebuilds = resetRebuildsFromSource
        let question = NSAlert()
        question.messageText = "Reset Comms Deck?"
        question.informativeText = rebuilds
            ? "This rebuilds Comms Deck from the project folder, clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, then restarts. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept. Your project folders are not touched. This cannot be undone."
            : "This clears every message, the saved replies and reasoning, the agents\u{2019} switches and workspaces, then restarts the app. Your Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub sign-ins and installed tools are kept. Your project folders are not touched. This cannot be undone."
        question.alertStyle = .warning
        question.addButton(withTitle: rebuilds ? "Rebuild, Reset and Restart" : "Reset and Restart")
        question.addButton(withTitle: "Cancel")
        guard question.runModal() == .alertFirstButtonReturn else { return }

        let bundle = Bundle.main.bundleURL
        let source = DevAppRebuild.sourceRoot(for: bundle)
        isRebuilding = source != nil
        Task {
            do {
                if let source {
                    try await Task.detached { try DevAppRebuild.rebuild(sourceRoot: source) }.value
                }
                try AppReset.run(root: mailbox.root)
                restartComms(afterReset: true)
            } catch {
                isRebuilding = false
                let failed = NSAlert()
                failed.messageText = "Could not reset Comms Deck"
                failed.informativeText = error.localizedDescription
                failed.alertStyle = .critical
                failed.runModal()
            }
        }
    }

    /// Seats that can hold a task: the owner, connected agents, and anyone already holding one.
    var taskHolders: [String] {
        var ids = [Seats.owner] + mailbox.configuredSeatIDs()
        for task in tasks where !ids.contains(task.holder) {
            ids.append(task.holder)
        }
        return ids
    }

    /// Adds the draft as a to-do held by the owner.
    func addTask() {
        let id = UUID().uuidString.lowercased()
        let timestamp = Mailbox.timestamp(for: Date())
        guard storeTasks({ tasks in
            CommsTaskBoard.adding(title: newTaskTitle, detail: newTaskDetail, holder: Seats.owner,
                                  id: id, updated: timestamp, to: tasks) ?? tasks
        }) else { return }
        newTaskTitle = ""
        newTaskDetail = ""
    }

    /// Gives a task to one seat. The previous holder is replaced.
    func assignTask(_ id: String, to holder: String) {
        storeTasks { CommsTaskBoard.assigning(holder, to: id, in: $0, updated: Mailbox.timestamp(for: Date())) }
    }

    // MARK: - Task filters, dependencies, bulk assign

    /// Search text, holder, and stage the Tasks board is narrowed to.
    @Published var taskFilter = CommsTaskFilter()

    /// Task IDs ticked for a bulk handoff.
    @Published var bulkSelection: Set<String> = []

    /// The holder chosen for the next bulk handoff.
    @Published var bulkHolder: String = Seats.owner

    /// The task whose prerequisites are being edited, and the draft ID list.
    @Published var editingDependenciesFor: String?
    @Published var dependencyDraft = ""

    /// The bulk handoff shown for review; nothing is applied until the owner confirms it.
    @Published private(set) var bulkAssignReview: CommsTaskBulkAssignReview?

    /// Opens the review for the ticked tasks, listing their IDs in board order.
    func reviewBulkAssign() {
        let ordered = tasks.map(\.id).filter { bulkSelection.contains($0) }
        bulkAssignReview = CommsTaskBoard.reviewingBulkAssign(ordered, to: bulkHolder, in: tasks)
    }

    /// Applies the reviewed handoff (only the IDs the review listed) and clears it.
    func confirmBulkAssign() {
        guard let review = bulkAssignReview else { return }
        let stamp = Mailbox.timestamp(for: Date())
        if storeTasks({ CommsTaskBoard.applyingBulkAssign(review.confirmed(), in: $0, updated: stamp) }) {
            bulkSelection.subtract(review.taskIDs)
        }
        bulkAssignReview = nil
    }

    func cancelBulkAssign() {
        bulkAssignReview = nil
    }

    /// Replaces a task's prerequisites from a comma-separated ID list. Unknown IDs and
    /// cycles are refused and leave the board unchanged.
    func setTaskDependencies(_ id: String, from text: String) {
        let ids = text.split(separator: ",").map { String($0) }
        let stamp = Mailbox.timestamp(for: Date())
        var refused = false
        storeTasks { current in
            guard let next = CommsTaskBoard.settingDependencies(ids, of: id, in: current, updated: stamp) else {
                refused = true
                return current
            }
            return next
        }
        if refused {
            statusBanner = "Dependencies not saved: an ID is not on the board or the links would form a cycle."
            statusIsError = true
        }
    }

    /// Moves a task between To do, Doing, and Completed.
    func setTaskStatus(_ id: String, _ status: TaskStage) {
        storeTasks { CommsTaskBoard.setting(status, of: id, in: $0, updated: Mailbox.timestamp(for: Date())) }
    }

    /// Confirms before removing a task from the board.
    func confirmAndDeleteTask(_ task: CommsTask) {
        let question = NSAlert()
        question.messageText = "Delete this task?"
        question.informativeText = "“\(task.title)” will be removed from the Tasks board."
        question.alertStyle = .warning
        let cancel = question.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\u{1b}"
        let delete = question.addButton(withTitle: "Delete")
        delete.keyEquivalent = ""
        delete.hasDestructiveAction = true
        guard question.runModal() == .alertSecondButtonReturn else { return }

        storeTasks { CommsTaskBoard.removing(task.id, from: $0) }
    }

    /// Delivery feedback for a task row's Build button, keyed by task ID.
    enum TaskBriefDelivery: Equatable {
        case queued
        case failed(String)
    }

    @Published var taskBriefDeliveries: [String: TaskBriefDelivery] = [:]

    /// Sends a task's ID and brief to the active pilot through the same owner →
    /// pilot note route as the composer's Send (`Mailbox.send`). The route queues
    /// the note locally; the per-row feedback shows queued or failed.
    func sendTaskBriefToPilot(_ task: CommsTask) {
        let open = CommsTaskBoard.openPrerequisites(of: task, in: tasks)
        guard open.isEmpty else {
            let reason = "Waiting on \(open.joined(separator: ", ")) to be Completed."
            taskBriefDeliveries[task.id] = .failed(reason)
            statusBanner = "Not sent: “\(task.title)” — \(reason)"
            statusIsError = true
            return
        }
        queueTaskBriefNote(
            text: CommsTaskBoard.brief(task),
            tasks: [task],
            queuedBanner: "Queued “\(task.title)” for Pilot."
        )
    }

    /// Sends one Hyperdrive batch message to the active pilot through the same
    /// owner → pilot note route as the Build button: a header, then each task's
    /// full Build brief, then the start-and-parallelize instruction. Every task
    /// in the batch gets the same per-row queued or failed feedback.
    func sendTaskBriefBatchToPilot(_ batch: [CommsTask]) {
        let batch = batch.filter { CommsTaskBoard.canDispatch($0, in: tasks) }
        guard let first = batch.first else { return }
        let banner = batch.count == 1
            ? "Queued “\(first.title)” for Pilot."
            : "Queued \(batch.count) tasks for Pilot."
        queueTaskBriefNote(text: TaskScheduler.batchBrief(batch), tasks: batch, queuedBanner: banner)
    }

    /// The one pilot note route behind the Build button and the Hyperdrive
    /// scheduler: queues `text` to the pilot and marks each task's row feedback.
    private func queueTaskBriefNote(text: String, tasks: [CommsTask], queuedBanner: String) {
        guard activePilotSeat != nil else {
            for task in tasks {
                taskBriefDeliveries[task.id] = .failed("No active pilot to receive the brief.")
            }
            statusBanner = "No active pilot to receive the task brief."
            statusIsError = true
            return
        }
        do {
            let note = try enqueuePilotNote(text)
            for task in tasks {
                taskBriefDeliveries[task.id] = .queued
            }
            statusBanner = queuedBanner
            statusIsError = false
            refresh()
            selectedNoteID = note.id
        } catch {
            for task in tasks {
                taskBriefDeliveries[task.id] = .failed(error.localizedDescription)
            }
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    /// The owner → pilot note route shared by the Build button, Hyperdrive and the
    /// Social Media Accounts helper request: `Mailbox.send` queues the note locally.
    private func enqueuePilotNote(_ text: String) throws -> Note {
        try mailbox.send(from: Seats.owner, to: Seats.pilot, text: text)
    }

    /// Gives a Social Media helper request to the standing SocialMedia orbital on the same crew
    /// route as `sendPageNote`. Its task (`SocialManager.orbitalHelperTask`) tells it to end with
    /// `helperTag`, so the helper is its suborbital. When the orbital's final answer lands, the
    /// text goes to Drafts or Strategy notes for the owner to review; nothing is posted.
    func queueSocialHelperRequest(manager: SocialManager, kind: SocialHelperKind, job: SocialHelperJob,
                                  account: SocialAccount, brief: String) {
        let task = manager.orbitalHelperTask(kind: kind, job: job, account: account, brief: brief)
        let baseline = PageAgent.orbital(.socialMedia, store: subagentHub.store)
            .map { subagentHub.store.transcript(id: $0.id).count } ?? 0
        do {
            let message = try PageAgent.crewMessage(task, source: .socialMedia)
            if let problem = givePageOrbital(.socialMedia, message: message) {
                statusBanner = problem
                socialMedia.reportHelperRequest(problem)
                statusIsError = true
                return
            }
            if let orbital = PageAgent.orbital(.socialMedia, store: subagentHub.store) {
                pendingSocialHelpers.append(PendingSocialHelper(
                    orbitalID: orbital.id, baseline: baseline, kind: kind, job: job,
                    accountID: account.id, identity: manager.identity))
            }
            statusBanner = "Gave a \(kind.displayName) helper request to the SocialMedia orbital. Nothing is posted."
            socialMedia.reportHelperRequest(statusBanner)
            statusIsError = false
            refresh()
        } catch {
            socialMedia.reportHelperRequest(error.localizedDescription)
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    /// A helper request the SocialMedia orbital is working on, and where its answer lands.
    struct PendingSocialHelper: Equatable {
        let orbitalID: String
        /// The orbital's transcript length before the request; later final exchanges are the answer.
        let baseline: Int
        let kind: SocialHelperKind
        let job: SocialHelperJob
        let accountID: String
        let identity: String
    }

    private var pendingSocialHelpers: [PendingSocialHelper] = []

    /// Lands the SocialMedia orbital's final answer with the store methods that already exist:
    /// `addHelperDraft` for a post, `addStrategyNote` for a strategy note. The owner still
    /// submits for review and approves; nothing is posted.
    private func landSocialHelperResults(orbital: Subagent?, exchanges: [SubagentExchange]) {
        guard let pending = pendingSocialHelpers.first else { return }
        guard let orbital, orbital.id == pending.orbitalID else {
            pendingSocialHelpers.removeAll { $0.orbitalID != orbital?.id }
            return
        }
        guard let answer = exchanges.dropFirst(pending.baseline).first(where: { ($0.kind ?? .final) != .interim }) else { return }
        pendingSocialHelpers.removeFirst()
        let text = PageAgent.answerText(answer.result)
        guard answer.succeeded, !text.isEmpty else {
            socialMedia.reportHelperRequest("The SocialMedia orbital did not return \(pending.job.rawValue.lowercased()) text.")
            return
        }
        switch pending.job {
        case .draftPost:
            _ = socialMedia.addHelperDraft(accountID: pending.accountID, helper: pending.kind,
                                           title: "\(pending.kind.displayName) draft", text: text)
        case .strategyNote:
            socialMedia.addStrategyNote(identity: pending.identity, helper: pending.kind, text: text)
        }
    }

    // MARK: - Task Scheduler

    /// UserDefaults keys for the Tasks panel's Hyperdrive toggle and the task IDs it has sent.
    private static let schedulerEnabledKey = "tasks.scheduler.enabled"
    private static let schedulerSentKey = "tasks.scheduler.sentTaskIDs"

    /// When on, Hyperdrive sends one batch of up to three To do tasks to the
    /// pilot through the same route as the Build button whenever the pilot has
    /// been idle long enough and nothing is running. Off by default; the choice
    /// persists.
    @Published var isSchedulerEnabled: Bool {
        didSet {
            guard oldValue != isSchedulerEnabled else { return }
            UserDefaults.standard.set(isSchedulerEnabled, forKey: Self.schedulerEnabledKey)
        }
    }

    /// The scheduler's carried-over state: sent task IDs, the idle clock, and
    /// the one-batch-per-idle-period flag.
    private var schedulerState = TaskSchedulerState()

    /// One line under the Hyperdrive toggle: what Hyperdrive is doing right now.
    @Published private(set) var schedulerStatus: String = ""

    /// The title of the task Hyperdrive sent most recently, for the status line.
    private var schedulerLastSentTitle: String?

    /// How many tasks Hyperdrive offered in that most recent batch.
    private var schedulerLastOfferedCount = 0

    /// One Hyperdrive tick: reads the live idle signals, asks the pure
    /// `TaskScheduler` what to do, and sends at most one batch message through
    /// `sendTaskBriefBatchToPilot` — exactly the Build button's route. Runs on
    /// every refresh, which is frequent enough for the five-second idle hold.
    private func runSchedulerTick(now: Date = Date()) {
        guard isSchedulerEnabled else {
            schedulerStatus = ""
            return
        }
        guard let pilotSeat = activePilotSeat else {
            schedulerStatus = "No active pilot"
            return
        }
        var state = schedulerState
        let decision = TaskScheduler.decide(
            TaskSchedulerInputs(
                isEnabled: isSchedulerEnabled,
                isPilotInTurn: workingSeats.contains(pilotSeat),
                hasQueuedPilotMessage: mailbox.pendingCount(for: pilotSeat) > 0,
                isCrewWorking: subagentsByParent.values.contains { agents in agents.contains { $0.status == .working } },
                now: now
            ),
            tasks: tasks,
            state: &state
        )
        schedulerState = state
        switch decision {
        case .off:
            schedulerStatus = ""
        case .busy, .waitingForIdle:
            schedulerStatus = "Waiting for idle"
        case .holding:
            schedulerStatus = schedulerSentStatusText() ?? "Waiting for idle"
        case .nothingToSend:
            schedulerStatus = "Nothing to send"
        case .send(let taskIDs):
            let batch = taskIDs.compactMap { id in tasks.first { $0.id == id } }
            guard let first = batch.first else {
                schedulerStatus = "Nothing to send"
                return
            }
            sendTaskBriefBatchToPilot(batch)
            if taskBriefDeliveries[first.id] == .queued {
                // Committed only once the batch is actually queued, so a failed
                // send is retried on a later idle period. Only the batch's first
                // task is marked sent; the offered rest stay eligible.
                TaskScheduler.commitSent(first.id, state: &schedulerState)
                schedulerLastSentTitle = first.title
                schedulerLastOfferedCount = batch.count
                schedulerStatus = schedulerSentStatusText()!
                UserDefaults.standard.set(Array(schedulerState.sentTaskIDs).sorted(), forKey: Self.schedulerSentKey)
            } else {
                schedulerStatus = "Could not send \(first.title)"
            }
        }
    }

    /// The "Sent …" status line: the batch's first task, plus how many extra
    /// tasks the same message offered, e.g. "Sent P0 · BASE-03 · … (+2 offered)".
    private func schedulerSentStatusText() -> String? {
        guard let title = schedulerLastSentTitle else { return nil }
        let extras = schedulerLastOfferedCount - 1
        return extras > 0 ? "Sent \(title) (+\(extras) offered)" : "Sent \(title)"
    }

    @discardableResult
    private func storeTasks(_ update: ([CommsTask]) -> [CommsTask]) -> Bool {
        do {
            tasks = try taskStore.update(update)
            return true
        } catch {
            statusBanner = "Could not save tasks."
            statusIsError = true
            return false
        }
    }

    /// Saves the longest a reply may take. Applies from the next reply.
    func setReplyTimeLimit(_ minutes: Int?) {
        do {
            try ReplyTimeLimit.save(minutes, root: mailbox.root)
            replyTimeLimit = minutes
        } catch {
            let failed = NSAlert()
            failed.messageText = "Could not save the reply time limit"
            failed.informativeText = error.localizedDescription
            failed.alertStyle = .critical
            failed.runModal()
        }
    }

    /// Rebuilds the project copy from source, then restarts. Messages, sign-ins and settings are kept.
    func rebuildAndRestart() {
        guard !isRebuilding, let source = DevAppRebuild.sourceRoot(for: Bundle.main.bundleURL) else { return }
        let question = NSAlert()
        question.messageText = "Rebuild and restart Comms Deck?"
        question.informativeText = "This builds the app from the project folder, then restarts it. Messages, sign-ins and settings are kept. A reply still being written may be cut off."
        question.addButton(withTitle: "Rebuild and Restart")
        question.addButton(withTitle: "Cancel")
        guard question.runModal() == .alertFirstButtonReturn else { return }

        isRebuilding = true
        Task {
            do {
                try await Task.detached { try DevAppRebuild.rebuild(sourceRoot: source) }.value
                restartComms()
            } catch {
                isRebuilding = false
                let failed = NSAlert()
                failed.messageText = "Could not rebuild Comms Deck"
                failed.informativeText = error.localizedDescription
                failed.alertStyle = .critical
                failed.runModal()
            }
        }
    }

    /// Restarts Comms Deck. Messages, sign-ins and settings are kept.
    func restartComms() {
        restartComms(afterReset: false)
    }

    private func restartComms(afterReset: Bool) {
        guard AppRelauncher.restart(bundle: Bundle.main.bundleURL) else {
            // Not running from an app bundle (for example `swift run`), so there is nothing to reopen.
            let done = NSAlert()
            done.messageText = afterReset ? "Comms Deck was reset" : "Comms Deck cannot restart from here"
            done.informativeText = "Quit and start Comms Deck again."
            done.runModal()
            return
        }
    }

    // MARK: - Diagnostics and Safe Mode (OPS-02)

    /// Whether the next launches start in safe mode. This launch keeps its mode until restart.
    @Published private(set) var safeModeSetting = UserDefaults.standard.bool(forKey: SafeMode.settingKey)

    /// Saves the safe-mode setting. It applies from the next launch.
    func setSafeModeSetting(_ isOn: Bool) {
        UserDefaults.standard.set(isOn, forKey: SafeMode.settingKey)
        safeModeSetting = isOn
    }

    /// A redacted health snapshot of this Mac's Comms Deck state. Reads only.
    func healthSnapshotText() -> String {
        HealthSnapshot.capture(mailbox: mailbox, appVersion: AppVersion.label, safeMode: workerGate.safeMode).rendered()
    }

    /// The health snapshot shown on the Settings card, or `nil` when hidden.
    @Published private(set) var shownHealthSnapshot: String?

    /// Shows a fresh health snapshot, or hides the one shown.
    func toggleHealthSnapshot() {
        shownHealthSnapshot = shownHealthSnapshot == nil ? healthSnapshotText() : nil
    }

    /// Copies the redacted health snapshot to the clipboard.
    func copyHealthSnapshot() {
        let text = healthSnapshotText()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        statusBanner = "Health snapshot copied (secrets removed)."
        statusIsError = false
    }

    /// Asks for a folder, then writes redacted logs and a health snapshot into a new folder in it.
    func exportDiagnostics() {
        let panel = NSOpenPanel()
        panel.message = "Choose where to save a redacted diagnostics folder. Message text is not included."
        panel.prompt = "Export Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        let stamp = Mailbox.timestamp(for: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = parent.appendingPathComponent("CommsDeck-diagnostics-\(stamp)", isDirectory: true)
        do {
            let health = HealthSnapshot.capture(mailbox: mailbox, appVersion: AppVersion.label, safeMode: workerGate.safeMode)
            let report = try LogExport.run(mailbox: mailbox, to: destination, health: health)
            statusBanner = "Exported \(report.written.count) redacted files to \(destination.lastPathComponent)."
            statusIsError = false
            NSWorkspace.shared.activateFileViewerSelecting([destination])
        } catch {
            statusBanner = "Could not export diagnostics: \(error)"
            statusIsError = true
        }
    }

    /// Asks first, then revokes brokered grants and signs every agent and GitHub out.
    /// Messages, settings and project folders are kept. Never runs on its own.
    func confirmAndClearCredentials() {
        let question = NSAlert()
        question.messageText = "Sign out of every agent and GitHub?"
        question.informativeText = "This signs Grok, Codex, Claude, Vibe, Gravity, Devin and GitHub out through their own tools and revokes any credentials Comms Deck has handed to agents. Messages, settings and your project folders are kept. You will need to sign in again."
        question.alertStyle = .warning
        question.addButton(withTitle: "Sign Out Everywhere")
        question.addButton(withTitle: "Cancel")
        guard question.runModal() == .alertFirstButtonReturn else { return }
        let clis = signInCLIs
        Task {
            let report = await Task.detached { CredentialClear.run(clis: clis) }.value
            statusBanner = report.failed.isEmpty
                ? "Signed out (\(report.signedOut.count) tools, \(report.revokedGrants.count) grants revoked)."
                : "Some tools did not sign out: \(report.failed.joined(separator: ", "))."
            statusIsError = !report.failed.isEmpty
            if workerGate.allows(.accountCheck) {
                for runtime in runtimes { runtime.accounts.refresh() }
                githubAccounts.refresh()
            }
        }
    }

    // MARK: - Retention (OPS-03)

    /// How many days operational records are kept, or `nil` to keep everything.
    @Published private(set) var retentionDays: Int?

    /// What the sweep at this launch removed.
    @Published private(set) var lastRetentionReport = RetentionReport()

    /// Saves the retention window. It is applied at the next launch, before any turn starts.
    func setRetentionDays(_ days: Int?) {
        do {
            try RetentionPolicy.save(days, root: mailbox.root)
            retentionDays = days
        } catch {
            statusBanner = "Could not save the retention setting."
            statusIsError = true
        }
    }

    // MARK: - Backup and restore (OPS-01, UI-10)

    /// What the last backup or restore in this session did, for the Settings card.
    @Published private(set) var backupStatus = "No backup or restore in this session."
    /// True while a backup, verify or restore runs.
    @Published private(set) var isBackupBusy = false

    /// Asks where to save, and for an optional passphrase, then writes a verified snapshot of
    /// Comms Deck's own state. Sign-ins and agent workspaces are not included. Writes nothing live.
    func backUpNow() {
        guard !isBackupBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a folder outside Comms Deck\u{2019}s data folder for the backup. Sign-ins and agent workspaces are not included."
        panel.prompt = "Back Up Here"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        guard let passphrase = askBackupPassphrase(
            title: "Encrypt this backup?",
            detail: "Enter a passphrase to seal every file with AES-256-GCM, or leave it blank for an unencrypted backup readable only by your macOS account. A lost passphrase cannot be recovered.",
            confirm: "Back Up") else { return }
        let stamp = Mailbox.timestamp(for: Date()).replacingOccurrences(of: ":", with: "-")
        let destination = parent.appendingPathComponent("CommsDeck-backup-\(stamp)", isDirectory: true)
        let root = mailbox.root
        isBackupBusy = true
        backupStatus = "Backing up\u{2026}"
        Task {
            do {
                let manifest = try await Task.detached {
                    try BackupSnapshot.create(root: root, at: destination,
                                              passphrase: passphrase.isEmpty ? nil : passphrase)
                }.value
                // Prove the snapshot reads back before calling it a backup.
                _ = try await Task.detached {
                    try BackupRestore.verify(snapshot: destination, passphrase: passphrase.isEmpty ? nil : passphrase)
                }.value
                backupStatus = "Backed up and verified \(manifest.entries.count) files\(passphrase.isEmpty ? "" : ", encrypted") to \(destination.lastPathComponent)."
                statusBanner = backupStatus
                statusIsError = false
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                backupStatus = "Backup failed: \(error). Nothing live was changed."
                statusBanner = backupStatus
                statusIsError = true
            }
            isBackupBusy = false
        }
    }

    /// Verifies a chosen snapshot, shows exactly what would be added or replaced, and asks.
    /// Only after the owner confirms does it save a safety backup of the current state beside
    /// the chosen one, write the changed files, and restart. Files the snapshot does not hold
    /// are kept; nothing is deleted.
    func restoreFromBackup() {
        guard !isBackupBusy else { return }
        let panel = NSOpenPanel()
        panel.message = "Choose a Comms Deck backup folder (it holds manifest.json). It is checked before anything is shown or written."
        panel.prompt = "Check Backup"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let snapshot = panel.url else { return }
        let root = mailbox.root
        isBackupBusy = true
        backupStatus = "Checking the backup\u{2026}"
        Task {
            defer { isBackupBusy = false }
            var passphrase: String?
            let backup: VerifiedBackup
            do {
                do {
                    backup = try await Task.detached { try BackupRestore.verify(snapshot: snapshot) }.value
                } catch BackupError.passphraseRequired {
                    guard let entered = askBackupPassphrase(
                        title: "This backup is encrypted",
                        detail: "Enter the passphrase it was made with.",
                        confirm: "Check Backup"), !entered.isEmpty else {
                        backupStatus = "Restore cancelled. Nothing was changed."
                        return
                    }
                    passphrase = entered
                    backup = try await Task.detached { try BackupRestore.verify(snapshot: snapshot, passphrase: entered) }.value
                }
            } catch {
                backupStatus = "The backup did not pass its checks: \(error). Nothing was changed."
                statusBanner = backupStatus
                statusIsError = true
                return
            }

            let preview = BackupRestore.preview(backup, root: root)
            guard !preview.willWrite.isEmpty else {
                backupStatus = "This backup already matches the current state. Nothing to restore."
                return
            }
            let stamp = Mailbox.timestamp(for: Date()).replacingOccurrences(of: ":", with: "-")
            let safety = snapshot.deletingLastPathComponent()
                .appendingPathComponent("CommsDeck-before-restore-\(stamp)", isDirectory: true)
            let lines = preview.summary.components(separatedBy: "\n")
            let shown = lines.count > 13 ? Array(lines.prefix(12)) + ["\u{2026} and \(lines.count - 13) more", lines.last ?? ""] : lines

            let question = NSAlert()
            question.messageText = "Restore \(preview.willWrite.count) item(s) from the backup made \(Mailbox.timestamp(for: backup.manifest.createdAt))?"
            question.informativeText = shown.joined(separator: "\n")
                + "\n\nFiles the backup does not hold are kept; nothing is deleted. A safety backup of the current state is saved first to \(safety.lastPathComponent), beside the chosen backup\(passphrase == nil ? "" : ", sealed with the same passphrase"). Sign-ins, installed tools and agent workspaces are not touched. Comms Deck restarts afterward."
            question.alertStyle = .warning
            question.addButton(withTitle: "Restore and Restart")
            question.addButton(withTitle: "Cancel")
            guard question.runModal() == .alertFirstButtonReturn else {
                backupStatus = "Restore cancelled. Nothing was changed."
                return
            }
            do {
                let report = try BackupRestore.apply(preview, from: backup, safetySnapshotAt: safety,
                                                     safetyPassphrase: passphrase)
                backupStatus = "Restored \(report.written.count) item(s). Safety backup: \(report.safetySnapshot?.lastPathComponent ?? "none")."
                statusBanner = backupStatus
                statusIsError = false
                restartComms()
            } catch {
                backupStatus = "Restore stopped: \(error). Check \(safety.lastPathComponent) if it was written."
                statusBanner = backupStatus
                statusIsError = true
            }
        }
    }

    /// An alert with a secure text field. Returns nil when cancelled, "" when left blank.
    private func askBackupPassphrase(title: String, detail: String, confirm: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.setAccessibilityLabel("Backup passphrase")
        alert.accessoryView = field
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    /// Updates `inspectorWidth` smoothly while dragging the right splitter, clamped to `240...420`.
    func dragInspectorSplitter(translationX: CGFloat) {
        let base = inspectorDragStartWidth ?? inspectorWidth
        inspectorDragStartWidth = base
        inspectorWidth = min(max(base - translationX, Self.inspectorWidthRange.lowerBound), Self.inspectorWidthRange.upperBound)
    }

    /// Commits the completed inspector splitter drag and saves the width for the next launch.
    func endInspectorSplitterDrag() {
        inspectorDragStartWidth = nil
        UserDefaults.standard.set(Double(inspectorWidth), forKey: Self.inspectorWidthKey)
    }

    /// Currently active top-level section in the left sidebar. Defaults to `.comms` for Milestone 1.
    /// Accounts lives inside Settings, so choosing Accounts opens Settings.
    @Published var selectedSection: DeckSection = .comms {
        didSet { if selectedSection == .accounts { selectedSection = .settings } }
    }

    /// Bumped when Comms is chosen, so the feed scrolls to the latest note.
    @Published var commsScrollRequest = 0

    /// Opens a source. Choosing Comms also asks the feed to show the latest note.
    func selectSection(_ section: DeckSection) {
        focusedSeatID = nil
        selectedSection = section
        if section == .comms {
            commsScrollRequest += 1
        }
    }

    /// Optional seat filter when the owner clicks an agent in the left sidebar (`nil` shows all seats).
    @Published var focusedSeatID: String? = nil

    /// Planet under the pointer on the Warp Core, if any.
    @Published var hoveredWarpSeatID: String?

    /// Records the hovered planet. Unchanged values are ignored so the pointer does not republish.
    func hoverWarpSeat(_ id: String?) {
        guard id != hoveredWarpSeatID else { return }
        hoveredWarpSeatID = id
    }

    // MARK: - Comms Feed & Inspector State

    /// Chronological entries loaded from `Mailbox`.
    @Published private(set) var entries: [TimelineEntry] = []

    /// Live operational snapshots for every agent seat.
    @Published private(set) var seatSnapshots: [SeatSnapshot] = []

    /// Sub-agent runs to list under the agent that started them, by that agent's seat id.
    @Published private(set) var flightLogEntries: [FlightLogEntry] = []
    @Published private(set) var subagentsByParent: [String: [Subagent]] = [:]

    /// The sub-agent whose details are open, if any.
    @Published var selectedSubagentID: String?

    /// The Warp Core node picked in the orbit graph (a `WarpOrbitGraph` node ID), if any.
    /// Selecting only highlights; the task sheet opens from the selection bar or Return.
    @Published var warpSelectedNodeID: String?

    private let subagentHub: SubagentHub

    /// Pending notes addressed to `owner`.
    @Published private(set) var ownerPendingCount: Int = 0

    /// Identifier of the note currently open in the right-hand Delivery Inspector.
    @Published var selectedNoteID: String? = nil

    /// Replies that have saved reasoning, so their cards can be opened.
    @Published private(set) var traceNoteIDs: Set<String> = []

    /// Replies whose reasoning is open right now.
    @Published private(set) var expandedNoteIDs: Set<String> = []

    // MARK: - Composer State ("Compose with intent" — Slide 05)

    /// Selected recipients in order. An empty selection addresses every connected agent.
    @Published var composerRecipients: [String] = []

    /// Draft message body in the composer.
    @Published var draftText: String = ""

    /// Marks the outgoing note as a non-waking FYI (`quiet: true`).
    @Published var draftQuiet: Bool = false

    /// Marks the outgoing note as private / local-only (`private: true`).
    @Published var draftPrivate: Bool = false

    /// Files attached to the draft, in the order they were added. Copied when the note is sent.
    @Published var draftAttachments: [URL] = []

    /// Short feedback banner shown after sending or running an inspector action.
    @Published private(set) var statusBanner: String = ""

    /// Whether the most recent user action succeeded (controls banner tint).
    @Published private(set) var statusIsError: Bool = false

    // MARK: - Backing Services

    /// On-disk relay root path displayed in Flight Log and tooltips.
    let mailboxPath: String

    /// Live CPU, memory, disk, network, and ping readings for the System screen.
    /// Held here so the history survives switching between sections.
    let system = SystemMonitorModel()

    /// Checks GitHub for a newer Comms Deck and installs it.
    let updates = AppUpdateModel()

    /// Whether Comms Deck opens when you log in.
    let loginItem = LoginItemModel()

    /// The longest one reply may take, in minutes, or `nil` for no limit.
    @Published private(set) var replyTimeLimit: Int?

    /// Staged changes and to-dos. Each one has a single holder.
    @Published var showCompletedTasks = false
    @Published private(set) var tasks: [CommsTask] = []

    /// The title and notes for a task the owner is adding.
    @Published var newTaskTitle = ""
    @Published var newTaskDetail = ""

    private let taskStore: CommsTaskStore

    /// GitHub sign-in. Not an agent: it has no seat, only an account.
    let githubAccounts: AccountsModel

    /// The GitHub screen: repositories, changes, history, branches and pull requests.
    let github: GitHubModel

    /// Built-in agents in display order.
    let runtimes: [AgentRuntime]

    /// OPS-02: whether this launch may start workers. Off in safe mode.
    let workerGate: WorkerGate

    /// The running deck, for the Settings diagnostics card. `SettingsView` is built in a
    /// file outside OPS-02's scope, so the card finds the model here instead of a parameter.
    private(set) static weak var current: DeckViewModel?

    /// Jobs an earlier launch left running, reconciled at this launch.
    @Published private(set) var reconciledJobs = StaleJobReport()

    /// Every CLI with a sign-in, for the explicit credential clear.
    private let signInCLIs: [any AgentCLI]

    /// Seats currently answering notes.
    @Published private(set) var workingSeats: Set<String> = []
    private var workingSeatObservation: AnyCancellable?

    /// The persisted Pilot assignment, published for the composer and Warp Core.
    @Published private(set) var activePilotSeat: String?
    private let pilotStore: PilotStore
    private let mailbox: Mailbox
    private let traces: TurnTraceStore
    private let agentOrderStore: AgentOrderStore
    /// Saved sidebar order, including agents that are not connected right now.
    private var agentOrder: [String]
    /// Row being reordered. The list stays in the order it had when the drag started until the row settles.
    @Published private(set) var agentDrag: AgentDrag?
    /// Bumped when a drag is cancelled out from under its settle animation, so that animation cannot save.
    private var agentDragGeneration = 0

    /// Measured height of each agent row, so a drag can open a gap the same size.
    @Published var agentRowHeights: [String: CGFloat] = [:]

    /// Width and height of the agent list, so a drag can tell a release inside the list from one outside it.
    @Published var agentListSize: CGSize = .zero

    /// Space between agent rows. The list and the gap math both use this.
    static let agentRowSpacing: CGFloat = 6
    private var traceCache: [String: GrokTurnTrace] = [:]
    private var timer: Timer?

    init(mailbox: Mailbox) {
        self.mailbox = mailbox
        let pilotStore = PilotStore(root: mailbox.root)
        pilotStore.resetOnLaunch()
        self.pilotStore = pilotStore
        self.mailboxPath = mailbox.root.path
        self.traces = TurnTraceStore(root: mailbox.root)
        let orderStore = AgentOrderStore(root: mailbox.root)
        self.agentOrderStore = orderStore
        self.agentOrder = orderStore.load()
        let grokCLI = GrokCLI.appOwned()
        let codexCLI = CodexCLI.appOwned()
        let claudeCLI = ClaudeCLI.appOwned(root: mailbox.root)
        let vibeCLI = VibeCLI.appOwned()
        let gravityCLI = GravityCLI.appOwned()
        let devinCLI = DevinCLI.appOwned()
        let githubCLI = GitHubCLI.appOwned()
        self.signInCLIs = [grokCLI, codexCLI, claudeCLI, vibeCLI, gravityCLI, devinCLI, githubCLI]
        let gate = WorkerGate.forLaunch()
        self.workerGate = gate
        self.githubAccounts = AccountsModel(cli: githubCLI)
        self.github = GitHubModel(root: mailbox.root)
        self.github.start()

        let agents: [(cli: any AgentCLI, dispatcher: any SeatTurnDispatcher, usage: AccountUsageSource?)] = [
            (grokCLI, GrokDispatcher(mailbox: mailbox, cli: grokCLI), GrokUsageSource(cli: grokCLI)),
            (codexCLI, CodexDispatcher(mailbox: mailbox, cli: codexCLI), CodexUsageSource(cli: codexCLI)),
            (claudeCLI, ClaudeDispatcher(mailbox: mailbox, cli: claudeCLI), ClaudeUsageSource(cli: claudeCLI)),
            (vibeCLI, VibeDispatcher(mailbox: mailbox, cli: vibeCLI), VibeUsageSource(cli: vibeCLI)),
            (gravityCLI, SignInSeatDispatcher(seatID: "gravity"), nil),
            (devinCLI, DevinDispatcher(mailbox: mailbox, cli: devinCLI), nil)
        ]

        let hub = SubagentHub(root: mailbox.root)
        for agent in agents {
            if let executor = agent.dispatcher as? any DeckSubagentDispatcher {
                executor.subagentHub = hub
                hub.register(executor)
            }
        }
        // Finishes sub-agents left working and seats left active, in safe mode too.
        let reconciled = StaleJobReconciler.reconcile(mailbox: mailbox)
        // OPS-03: apply the owner's retention window once, before any turn can write a log.
        self.retentionDays = RetentionPolicy.days(root: mailbox.root)
        self.lastRetentionReport = (try? RetentionSweep.run(mailbox: mailbox)) ?? RetentionReport()
        self.subagentHub = hub
        self.runtimes = agents.map { agent in
            AgentRuntime(
                seat: agent.dispatcher.seatID,
                turn: AgentTurnModel(mailbox: mailbox, dispatcher: agent.dispatcher),
                accounts: AccountsModel(cli: agent.cli),
                usage: agent.usage
            )
        }
        let taskStore = CommsTaskStore(root: mailbox.root)
        self.taskStore = taskStore
        self.tasks = taskStore.load()
        self.replyTimeLimit = ReplyTimeLimit.minutes(root: mailbox.root)
        self.reconciledJobs = reconciled
        // The Hyperdrive toggle and the set of already-sent task IDs persist across restarts.
        self.isSchedulerEnabled = UserDefaults.standard.object(forKey: Self.schedulerEnabledKey) as? Bool ?? false
        self.schedulerState.sentTaskIDs = Set(UserDefaults.standard.stringArray(forKey: Self.schedulerSentKey) ?? [])
        workingSeatObservation = Publishers.MergeMany(runtimes.map { runtime in
            runtime.turn.$isWorking.removeDuplicates().map { (runtime.seat, $0) }
        }).sink { [weak self] seat, isWorking in
            guard let self else { return }
            if isWorking {
                self.workingSeats.insert(seat)
            } else if self.workingSeats.contains(seat) {
                self.workingSeats.remove(seat)
            }
        }

        refresh()
        for runtime in runtimes {
            runtime.turn.start()
            runtime.turn.onTurnFinished = { [weak self] in
                self?.refreshAccountUsage()
                self?.refresh()
            }

            // Signing in to an agent sets up its seat; signing out removes it.
            let seat = runtime.seat
            let name = Seats.descriptor(for: seat).displayName
            runtime.accounts.onSignedIn = { [weak self] in self?.connectSeat(seat, displayName: name) }
            runtime.accounts.onSignedOut = { [weak self] in self?.disconnectSeat(seat, displayName: name) }
        }
        // Catch accounts that were already signed in before this launch. Safe mode runs no agent CLI.
        if gate.allows(.accountCheck) {
            for runtime in runtimes {
                runtime.accounts.refresh()
            }
            githubAccounts.refresh()
        }
        if gate.safeMode {
            statusBanner = "Safe mode: no agents will start. Turn it off in Settings and restart."
        }

        DeckViewModel.current = self
        timer = Timer.scheduledTimer(withTimeInterval: DeckViewModel.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refresh()
            }
        }
    }

    // MARK: - Derived Views

    /// Total notes waiting across all agent seats (surfaced on the Comms badge and MenuBarExtra).
    var totalWaitingNotes: Int {
        seatSnapshots.reduce(0) { $0 + $1.pendingCount }
    }

    /// Number of seats currently reporting `.active` or `.idle` (i.e. reachable on this Mac).
    var onlineSeatCount: Int {
        seatSnapshots.filter { $0.state.presence == .active || $0.state.presence == .idle }.count
    }

    /// Chronological entries shown in the center Comms feed: every note, narrowed only by `focusedSeatID`.
    var filteredEntries: [TimelineEntry] {
        guard let seat = focusedSeatID else { return entries }
        return entries.filter { entry in
            entry.note.from == seat || entry.note.recipientSeats.contains(seat)
        }
    }

    /// Currently selected `TimelineEntry` for the right-hand Delivery Inspector.
    var selectedEntry: TimelineEntry? {
        if let id = selectedNoteID, let match = entries.first(where: { $0.id == id }) {
            return match
        }
        return filteredEntries.last ?? entries.last
    }

    /// Snapshot for `focusedSeatID`, if an agent is selected in the sidebar.
    var focusedSeatSnapshot: SeatSnapshot? {
        guard let id = focusedSeatID else { return nil }
        return seatSnapshots.first(where: { $0.id == id })
    }

    /// Whether the composer has content and a Pilot is available.
    var canSendDraft: Bool {
        let hasText = !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return (hasText || !draftAttachments.isEmpty) && activePilotSeat != nil
    }

    /// What leaves this Mac if the owner presses Send now (SEC-12): the pilot's cloud,
    /// its tool destinations, each attachment's preview, what stays local, and the provider caveat.
    var draftDisclosure: OutboundDisclosure? {
        guard let seat = activePilotSeat else { return nil }
        let policy = AgentToolStore(root: mailbox.root).load(seat: seat)
        return OutboundDisclosure.note(
            to: seat,
            policy: policy,
            attachments: draftAttachments.map { AttachmentPreview.make(file: $0, policy: policy) },
            isPrivate: draftPrivate
        )
    }

    /// Whether any agent has been set up yet. Drives the empty states.
    var hasConfiguredSeats: Bool {
        !seatSnapshots.isEmpty
    }

    // MARK: - Account Usage

    @Published var accountUsage: [String: AccountUsage] = [:]
    @Published var isRefreshingUsage = false
    var usageSources: [AccountUsageSource] { runtimes.compactMap(\.usage) }
    private(set) var usageRefreshFinishedAt: Date?
    private var readyPilotSeats: [String] = []
    private var pilotReadinessGeneration = 0

    private func refreshPilotReadiness(configured: [String]) {
        // Wait for the launch checks so the first account to answer does not win by timing.
        guard runtimes.allSatisfy({ $0.accounts.status != nil }) else { return }
        let ready = Seats.pilotSeats(among: runtimes.compactMap { runtime -> String? in
            guard configured.contains(runtime.seat), case .signedIn = runtime.accounts.status else { return nil }
            return runtime.seat
        })
        if ready != readyPilotSeats {
            let removed = Set(readyPilotSeats).subtracting(ready)
            for seat in removed {
                accountUsage.removeValue(forKey: seat)
            }
            readyPilotSeats = ready
            pilotReadinessGeneration += 1
            usageRefreshFinishedAt = nil
            if !removed.isEmpty {
                reconcilePilot()
            }
        }
        guard !ready.isEmpty else { return }
        if usageRefreshFinishedAt.map({ Date().timeIntervalSince($0) >= 300 }) ?? true {
            refreshAccountUsage()
        }
    }

    private func reconcilePilot() {
        let current = pilotStore.currentSeat()
        let next = PilotElection.select(current: current, readySeats: readyPilotSeats, usage: accountUsage)
        if next != current {
            if let next {
                let reason = current == nil ? "automatic selection" : "pilot unavailable or out of quota"
                let event = pilotStore.choose(next, reason: reason, tree: subagentHub.store.counts())
                if pilotStore.currentSeat() == next {
                    subagentHub.store.adopt(epoch: event.epoch)
                }
            } else {
                pilotStore.clear(reason: "no ready pilot with remaining quota")
            }
        }
        let persisted = pilotStore.currentSeat()
        if activePilotSeat != persisted {
            activePilotSeat = persisted
        }
    }

    /// Fetches account usage without blocking the main thread.
    func refreshAccountUsage(force: Bool = false) {
        let now = Date()
        guard !isRefreshingUsage, workerGate.allows(.accountCheck) else { return }
        if !force, let finished = usageRefreshFinishedAt, now.timeIntervalSince(finished) < 60 {
            return
        }

        isRefreshingUsage = true
        let sources = usageSources
        let readinessGeneration = pilotReadinessGeneration
        Task { [weak self] in
            let results = await withTaskGroup(of: AccountUsage.self) { group in
                for source in sources {
                    group.addTask {
                        await withCheckedContinuation { continuation in
                            DispatchQueue.global(qos: .utility).async {
                                continuation.resume(returning: source.fetch(now: now))
                            }
                        }
                    }
                }

                var usageBySeat: [String: AccountUsage] = [:]
                for await usage in group {
                    usageBySeat[usage.seat] = usage
                }
                return usageBySeat
            }
            guard let self else { return }
            self.isRefreshingUsage = false
            guard self.pilotReadinessGeneration == readinessGeneration else { return }
            self.usageRefreshFinishedAt = Date()
            self.accountUsage = results
            // Saved for the pilot's status block, so agents see the same meters.
            try? AccountUsageStore(root: self.mailbox.root).save(Array(results.values))
            self.reconcilePilot()
        }
    }

    // MARK: - Refreshing State from Disk

    /// Reloads seat snapshots, chronological notes, and delivery reports from `Mailbox`.
    func refresh() {
        if selectedSection == .flightLog { refreshFlightLog() }
        let board = taskStore.load()
        if board != tasks { tasks = board }
        // Only agents that have been set up appear. The rest of the catalog stays hidden
        // until it checks in over MCP or is connected from the Accounts screen.
        let configured = mailbox.configuredSeatIDs()
        let ordered = AgentOrder.applying(configured, preferred: agentOrder)
        let next = ordered.map { seatID in
            SeatSnapshot(
                descriptor: Seats.descriptor(for: seatID),
                state: mailbox.seatState(for: seatID),
                pendingCount: mailbox.pendingCount(for: seatID)
            )
        }
        if next != seatSnapshots {
            seatSnapshots = next
        }
        if let drag = agentDrag, ordered != drag.originIDs {
            agentDragGeneration += 1
            agentDrag = nil
        }
        ownerPendingCount = mailbox.pendingCount(for: Seats.owner)

        expireLiveCrew()
        let runs = Dictionary(grouping: subagentHub.store.all(), by: \.parent)
        if runs != subagentsByParent {
            subagentsByParent = runs
        }

        // Which replies have reasoning to show. Cheap, since it only lists a folder.
        let traceIDs = traces.noteIDs()
        if traceIDs != traceNoteIDs {
            traceNoteIDs = traceIDs
            traceCache = traceCache.filter { traceIDs.contains($0.key) }
            if !expandedNoteIDs.isSubset(of: traceIDs) {
                expandedNoteIDs.formIntersection(traceIDs)
            }
        }

        // Drop selections that point at a seat that is no longer set up. Each is guarded so
        // an unchanged value does not republish.
        if composerRecipients.contains(where: { !configured.contains($0) }) {
            composerRecipients.removeAll { !configured.contains($0) }
        }
        if let focused = focusedSeatID, !configured.contains(focused) {
            focusedSeatID = nil
        }

        if workerGate.allows(.pilotElection) {
            refreshPilotReadiness(configured: configured)
        }

        // A note waiting for an answering agent is answered here, once its account is signed in.
        for runtime in runtimes where Seats.answeringAgents.contains(runtime.seat) {
            let isSignedIn: Bool
            if case .signedIn = runtime.accounts.status {
                isSignedIn = true
            } else {
                isSignedIn = false
            }
            runtime.turn.tick(isSignedIn: workerGate.mayStartTurn(isSignedIn: isSignedIn))
        }

        let notes = mailbox.timeline()
        let reports = mailbox.deliveryReports(for: notes)

        // The page agent column keeps its own thread; its notes to its seat stay out of the feed.
        entries = notes.filter(PageAgent.showsInMissionControl).compactMap { note in
            guard let report = reports[note.id] else { return nil }
            return TimelineEntry(note: note, report: report)
        }
        reconcilePageOrbitals(timeline: notes, reports: reports)

        // Keep selection valid, defaulting to the newest note when the feed first populates.
        if selectedNoteID == nil || !entries.contains(where: { $0.id == selectedNoteID }) {
            selectedNoteID = entries.last?.id
        }

        // The Tasks panel's Hyperdrive: offer the next To do batch when idle long enough.
        if workerGate.allows(.scheduler) {
            runSchedulerTick()
        }
    }

    // MARK: - User Actions

    /// Whether a reply has saved reasoning that can be opened.
    func hasTrace(_ noteID: String) -> Bool {
        traceNoteIDs.contains(noteID)
    }

    /// Whether a reply's reasoning is open.
    func isExpanded(_ noteID: String) -> Bool {
        expandedNoteIDs.contains(noteID)
    }

    /// Opens or closes a reply's reasoning. Does nothing if it has none.
    func toggleExpanded(_ noteID: String) {
        guard hasTrace(noteID) else { return }
        if expandedNoteIDs.contains(noteID) {
            expandedNoteIDs.remove(noteID)
        } else {
            expandedNoteIDs.insert(noteID)
        }
    }

    /// The reply whose reasoning was just copied, so its button can say "Copied" for a moment.
    @Published private(set) var copiedNoteID: String?

    /// Copies a reply's steps and reasoning to the clipboard as plain text.
    func copyReasoning(_ noteID: String) {
        guard let trace = trace(for: noteID) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(trace.plainText, forType: .string)
        copiedNoteID = noteID
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if self?.copiedNoteID == noteID { self?.copiedNoteID = nil }
        }
    }

    /// The message whose text was just copied, so its button can say "Copied" for a moment.
    @Published private(set) var copiedMessageID: String?

    /// Copies a message's text to the clipboard.
    func copyMessage(_ noteID: String) {
        guard let entry = entries.first(where: { $0.id == noteID }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(entry.note.text, forType: .string)
        copiedMessageID = noteID
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            if self?.copiedMessageID == noteID { self?.copiedMessageID = nil }
        }
    }

    /// Asks first, then removes one message from this Mac's history, with its saved reasoning.
    func confirmAndDeleteMessage(_ noteID: String) {
        let question = NSAlert()
        question.messageText = "Delete this message?"
        question.informativeText = "It is removed from this Mac\u{2019}s history, with its saved reasoning if it has any. An agent that already read it keeps its own memory of it. This cannot be undone."
        question.alertStyle = .warning
        question.addButton(withTitle: "Delete")
        question.addButton(withTitle: "Cancel")
        question.buttons.first?.hasDestructiveAction = true
        guard question.runModal() == .alertFirstButtonReturn else { return }

        do {
            try mailbox.deleteNote(id: noteID)
            traces.delete(noteID: noteID)
            traceCache[noteID] = nil
            expandedNoteIDs.remove(noteID)
            refresh()
        } catch {
            let failed = NSAlert()
            failed.messageText = "Could not delete the message"
            failed.informativeText = error.localizedDescription
            failed.alertStyle = .critical
            failed.runModal()
        }
    }

    /// The saved reasoning for a reply. Read from disk once, then kept.
    func trace(for noteID: String) -> GrokTurnTrace? {
        if let cached = traceCache[noteID] { return cached }
        guard let loaded = traces.load(noteID: noteID) else { return nil }
        traceCache[noteID] = loaded
        return loaded
    }

    /// Toggles a seat chip in the composer's recipient bar.
    func toggleComposerRecipient(_ seatID: String) {
        if let idx = composerRecipients.firstIndex(of: seatID) {
            composerRecipients.remove(at: idx)
        } else {
            composerRecipients.append(seatID)
        }
    }

    /// Records the list's measured size. Unchanged values are ignored so layout does not republish.
    func setAgentListSize(_ size: CGSize) {
        guard size != agentListSize else { return }
        agentListSize = size
    }

    /// Starts a drag. `translation` is the pointer movement so far, and becomes the grab point so the row does not jump.
    func beginAgentDrag(_ seatID: String, translation: CGSize) {
        guard agentDrag == nil else { return }
        let ids = seatSnapshots.map(\.id)
        guard let index = ids.firstIndex(of: seatID) else { return }
        agentDragGeneration += 1
        agentDrag = AgentDrag(
            seatID: seatID,
            originIDs: ids,
            originIndex: index,
            translationOrigin: translation,
            translation: translation,
            landingIndex: index,
            isOutside: false,
            isSettling: false
        )
    }

    /// Tracks the pointer. Neighboring rows animate when the landing gap changes. The dragged row does not.
    func updateAgentDrag(translation: CGSize, landingIndex: Int, isOutside: Bool) {
        guard var drag = agentDrag, !drag.isSettling else { return }
        let landingChanged = drag.landingIndex != landingIndex
        drag.translation = translation
        drag.landingIndex = min(max(landingIndex, 0), max(drag.originIDs.count - 1, 0))
        drag.isOutside = isOutside
        if landingChanged {
            withAnimation(.easeInOut(duration: 0.18)) {
                agentDrag = drag
            }
        } else {
            agentDrag = drag
        }
    }

    /// Drops the row into the gap, or puts it back if the pointer is outside the list.
    func endAgentDrag() {
        guard let drag = agentDrag, !drag.isSettling else { return }
        if drag.isOutside {
            cancelAgentDrag()
            return
        }
        settle(drag, landing: drag.landingIndex, visualY: gapOffset(for: drag))
    }

    /// Puts the row back where it was. Escape and a release outside the list both come here.
    func cancelAgentDrag() {
        guard let drag = agentDrag, !drag.isSettling else { return }
        settle(drag, landing: drag.originIndex, visualY: 0)
    }

    private func gapOffset(for drag: AgentDrag) -> CGFloat {
        let heights = drag.originIDs.map { Double(agentRowHeights[$0] ?? 44) }
        let offsets = AgentOrder.gapOffsets(
            from: drag.originIndex,
            landing: drag.landingIndex,
            heights: heights,
            spacing: Double(Self.agentRowSpacing)
        )
        guard drag.originIndex < offsets.count else { return 0 }
        return CGFloat(offsets[drag.originIndex])
    }

    /// Animates the row to `visualY`, then saves the order if it landed somewhere new.
    private func settle(_ drag: AgentDrag, landing: Int, visualY: CGFloat) {
        var next = drag
        next.landingIndex = landing
        next.translation = CGSize(width: drag.translationOrigin.width, height: drag.translationOrigin.height + visualY)
        next.isOutside = false
        next.isSettling = true
        let generation = agentDragGeneration
        withAnimation(.easeInOut(duration: 0.2)) {
            agentDrag = next
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            self?.finishSettling(generation: generation)
        }
    }

    private func finishSettling(generation: Int) {
        guard agentDragGeneration == generation, let drag = agentDrag, drag.isSettling else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if drag.landingIndex != drag.originIndex {
                commitAgentOrder(drag)
            }
            if agentDragGeneration == generation {
                agentDrag = nil
            }
        }
    }

    private func commitAgentOrder(_ drag: AgentDrag) {
        let moved = AgentOrder.moving(drag.seatID, in: drag.originIDs, to: drag.landingIndex)
        guard moved != drag.originIDs else { return }
        let byID = Dictionary(uniqueKeysWithValues: seatSnapshots.map { ($0.id, $0) })
        let reordered = moved.compactMap { byID[$0] }
        guard reordered.count == moved.count else { return }
        seatSnapshots = reordered
        agentOrder = AgentOrder.replacingVisible(agentOrder, with: moved)
        agentOrderStore.save(agentOrder)
    }

    func toggleSidebarSeat(_ seatID: String) {
        if focusedSeatID == seatID {
            focusedSeatID = nil
        } else {
            focusedSeatID = seatID
            selectedSection = .comms
            // Also make sure this seat is included in composer targets for quick messaging.
            if !composerRecipients.contains(seatID) {
                composerRecipients = [seatID]
            }
        }
    }

    // MARK: - Page Orbitals

    /// Each source's lasting orbital (Browser, Social Media, Research Mode), read from the crew store.
    @Published private(set) var pageOrbitals: [PageSource: Subagent] = [:]

    /// Each source's own thread. Separate from `entries`, the Mission Control feed, and from
    /// the other source.
    @Published private(set) var pageThreads: [PageSource: [PageThreadItem]] = [:]

    /// Delivery state for the mailbox notes on the page threads, by note id.
    @Published private(set) var pageNoteDelivered: [String: Bool] = [:]

    /// Each column's draft and last send result.
    @Published var pageDrafts: [PageSource: String] = [:]
    @Published private(set) var pageStatus: [PageSource: String] = [:]

    /// The ready seats the owner may give a page orbital: the same list `PilotElection` uses.
    var pageAgentSeatChoices: [String] { readyPilotSeats }

    /// The source whose orbital replaces the inspector on `section`, if any.
    static func pageSource(for section: DeckSection) -> PageSource? {
        switch section {
        case .browser: return .browser
        case .socialMedia: return .socialMedia
        case .research: return .research
        default: return nil
        }
    }

    /// Account Usage shows only on Mission Control and Settings.
    static func showsAccountUsage(on section: DeckSection) -> Bool {
        section == .comms || section == .settings
    }

    /// The seat a source's orbital uses, or would get if it is not created yet.
    func pageSeat(_ source: PageSource) -> String? {
        pageOrbitals[source]?.target ?? PageAgent.seat(
            chosen: UserDefaults.standard.string(forKey: source.seatDefaultsKey),
            readySeats: readyPilotSeats, activePilot: activePilotSeat, usage: accountUsage)
    }

    /// Lets the owner move a source's orbital to another ready seat. The choice persists.
    func choosePageSeat(_ seat: String, for source: PageSource) {
        UserDefaults.standard.set(seat, forKey: source.seatDefaultsKey)
        if let orbital = pageOrbitals[source], orbital.target != seat {
            if subagentHub.store.retarget(id: orbital.id, to: seat) == nil {
                reportPage(source, "\(source.title) is working; its seat changes when it finishes.", isError: true)
            }
        }
        refresh()
    }

    /// Creates any missing page orbital through the crew store (idle and pinned, so no turn starts
    /// and changing page never removes it), applies a remembered seat once the orbital is idle,
    /// and rebuilds both threads.
    private func reconcilePageOrbitals(timeline: [Note], reports: [String: NoteDeliveryReport]) {
        let store = subagentHub.store
        var orbitals: [PageSource: Subagent] = [:]
        var threads: [PageSource: [PageThreadItem]] = [:]
        var exchanges: [PageSource: [SubagentExchange]] = [:]
        for source in PageSource.allCases {
            var orbital = PageAgent.orbital(source, store: store)
            if orbital == nil || orbital?.pinned == false,
               let seat = orbital?.target ?? pageSeat(source) {
                orbital = PageAgent.ensureOrbital(source, seat: seat, pilotSeat: activePilotSeat, store: store)
            }
            if let current = orbital, current.status != .working,
               let chosen = UserDefaults.standard.string(forKey: source.seatDefaultsKey),
               chosen != current.target, readyPilotSeats.contains(chosen) {
                orbital = store.retarget(id: current.id, to: chosen) ?? current
            }
            if let orbital { orbitals[source] = orbital }
            let transcript = orbital.map { store.transcript(id: $0.id) } ?? []
            exchanges[source] = transcript
            threads[source] = PageAgent.thread(timeline, for: source, orbital: orbital, exchanges: transcript)
        }
        if orbitals != pageOrbitals { pageOrbitals = orbitals }
        if threads != pageThreads { pageThreads = threads }
        applyBrowserResult(orbital: orbitals[.browser], exchanges: exchanges[.browser] ?? [])
        landSocialHelperResults(orbital: orbitals[.socialMedia], exchanges: exchanges[.socialMedia] ?? [])
        let delivered = Dictionary(uniqueKeysWithValues: threads.values.joined().compactMap { item -> (String, Bool)? in
            guard item.kind == .note, let report = reports[item.id] else { return nil }
            return (item.id, report.isFullyDelivered)
        })
        if delivered != pageNoteDelivered { pageNoteDelivered = delivered }
    }

    /// How many Browser orbital answers the page has already acted on, by orbital id. The first
    /// sight of an orbital counts its old answers as seen, so relaunching moves nothing.
    private var browserResultsSeen: [String: Int] = [:]

    /// Moves the page the owner already has from the Browser orbital's newest final answer:
    /// a web address loads through `BrowserPage.load`; back, forward and reload are the buttons'
    /// own calls. The orbital and its suborbitals never touch the web view themselves.
    private func applyBrowserResult(orbital: Subagent?, exchanges: [SubagentExchange]) {
        guard let orbital else { return }
        guard let seen = browserResultsSeen[orbital.id] else {
            browserResultsSeen[orbital.id] = exchanges.count
            return
        }
        guard exchanges.count > seen else { return }
        browserResultsSeen[orbital.id] = exchanges.count
        guard let newest = exchanges.dropFirst(seen).last(where: { ($0.kind ?? .final) != .interim }),
              newest.succeeded, let action = PageAgent.browserAction(from: newest.result) else { return }
        switch action {
        case .load(let url): browser.load(url.absoluteString)
        case .back: browser.goBack()
        case .forward: browser.goForward()
        case .reload: browser.reload()
        }
    }

    /// Hands a source's draft to its standing orbital as the pilot's crew message
    /// (`[[subagent: Browser]]` or `[[subagent: SocialMedia]]` with the draft under it). The hub
    /// gives the task to the idle orbital `ensureStandingOrbital` created and launches it, so that
    /// orbital can start its own suborbitals. Its task and answer show on the column thread.
    func sendPageNote(_ source: PageSource) {
        do {
            if let problem = try givePageOrbital(source, draft: pageDrafts[source] ?? "") {
                reportPage(source, problem, isError: true)
                return
            }
            pageDrafts[source] = ""
            let seat = pageOrbitals[source]?.target ?? pageSeat(source)
            let name = seat.map { Seats.descriptor(for: $0).displayName } ?? source.orbitalName
            reportPage(source, "Gave the task to the \(source.title) orbital (\(name)).", isError: false)
            refresh()
        } catch {
            reportPage(source, error.localizedDescription, isError: true)
        }
    }

    private func givePageOrbital(_ source: PageSource, draft: String) throws -> String? {
        let workerSeat: String?
        if source == .socialMedia {
            workerSeat = nil
        } else {
            let standingSeat = PageAgent.orbital(source, store: subagentHub.store)?.target ?? pageSeat(source)
            guard let standingSeat else { return "No ready seat for \(source.title)." }
            let tools = AgentToolStore(root: mailbox.root)
            let executors = Set(subagentHub.registeredSeats)
            let readyWorkers = readyPilotSeats.filter {
                executors.contains($0) && tools.load(seat: $0).isEnabled(.subagents)
            }
            workerSeat = PageAgent.workerSeat(standingSeat: standingSeat, readySeats: readyWorkers, usage: accountUsage)
        }
        let message = try PageAgent.crewMessage(draft, source: source, workerSeat: workerSeat)
        return givePageOrbital(source, message: message)
    }

    /// The one route from a page to its standing orbital: `SubagentHub.reply` as the active pilot,
    /// with that pilot's tool policy. Returns what the hub could not do, or nil when it started.
    private func givePageOrbital(_ source: PageSource, message: String) -> String? {
        guard let pilotSeat = activePilotSeat else { return "No active pilot to give \(source.title) its task." }
        if PageAgent.orbital(source, store: subagentHub.store) == nil {
            guard let seat = pageSeat(source),
                  PageAgent.ensureOrbital(source, seat: seat, pilotSeat: pilotSeat, store: subagentHub.store) != nil
            else { return "No ready seat for \(source.title)." }
        }
        let policy = AgentToolStore(root: mailbox.root).load(seat: pilotSeat)
        let reply = SubagentHub.reply(message, hub: subagentHub, caller: .pilot(seat: pilotSeat), callerPolicy: policy)
        let problem = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return problem.isEmpty ? nil : problem
    }

    /// Queues a source's draft to the pilot inbox, labelled with the source name, so it shows in
    /// Mission Control.
    func sendPageNoteToPilot(_ source: PageSource) {
        guard activePilotSeat != nil else {
            reportPage(source, "No active pilot to receive the note.", isError: true)
            return
        }
        do {
            try PageAgent.sendToPilot(pageDrafts[source] ?? "", source: source, seat: pageSeat(source), mailbox: mailbox)
            pageDrafts[source] = ""
            reportPage(source, "Queued for Pilot in Mission Control.", isError: false)
            refresh()
        } catch {
            reportPage(source, error.localizedDescription, isError: true)
        }
    }

    private func reportPage(_ source: PageSource, _ message: String, isError: Bool) {
        pageStatus[source] = message
        statusBanner = message
        statusIsError = isError
    }

    /// Sends the composed message as `owner` and selects the newly created note in the inspector.
    func sendDraft() {
        guard canSendDraft else { return }
        do {
            let note = try mailbox.send(
                from: Seats.owner,
                to: Seats.pilot,
                text: draftText,
                quiet: draftQuiet,
                isPrivate: draftPrivate,
                attachments: draftAttachments
            )
            draftText = ""
            draftAttachments = []
            statusBanner = ""
            statusIsError = false
            refresh()
            selectedNoteID = note.id
        } catch {
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    func refreshFlightLog() {
        let entries = subagentHub.store.flightLog.entries()
        if entries != flightLogEntries { flightLogEntries = entries }
    }

    // MARK: - Sub-agents

    /// The open sub-agent with `id`, read fresh from disk.
    func subagentProgress(id: String) -> OrbitalProgress? {
        subagentHub.progress(id: id)
    }

    struct SubagentNotes: Identifiable {
        let file: URL
        let text: String
        var id: URL { file }
    }

    var memoryRoot: URL { mailbox.root }

    func subagentNotes(_ agent: Subagent) -> [SubagentNotes] {
        let name = OrbitalMemoryRun.notesName(for: agent.path)
        let folders = [subagentHub.store.workFolder(id: agent.id)]
            + RepositoryStore(root: mailbox.root).load().paths.map { URL(fileURLWithPath: $0) }
        return folders.compactMap { folder in
            let file = folder.appendingPathComponent(AgentBriefing.orbitalNotesFolder)
                .appendingPathComponent(name + ".md")
            guard let document = MemoryDocument(file: file), let text = document.read(), !text.isEmpty else { return nil }
            return SubagentNotes(file: file, text: text)
        }
    }

    func subagent(id: String) -> Subagent? {
        subagentHub.store.get(id: id)
    }

    /// Everything a sub-agent was asked and answered, oldest first.
    func subagentTranscript(id: String) -> [SubagentExchange] {
        subagentHub.store.transcript(id: id)
    }

    /// Drops idle agents whose grace has elapsed, then republishes the live crew.
    /// Working, failed, pinned, and dependency-blocked agents stay.
    func expireLiveCrew(now: Date = Date()) {
        let retired = subagentHub.store.expire(now: now)
        guard !retired.isEmpty else { return }
        subagentHub.pruneProgress()
        if let selected = selectedSubagentID, retired.contains(where: { $0.id == selected }) {
            selectedSubagentID = nil
        }
        let runs = Dictionary(grouping: subagentHub.store.all(), by: \.parent)
        if runs != subagentsByParent {
            subagentsByParent = runs
        }
    }

    /// Pins or unpins a live agent. Pinning survives restart and pilot handover.
    func setSubagentPinned(id: String, pinned: Bool) {
        guard subagentHub.setPinned(id: id, pinned: pinned) else { return }
        let name = subagentHub.store.get(id: id)?.name ?? "The agent"
        statusBanner = pinned ? "\(name) is pinned." : "\(name) can leave the crew when it is idle."
        statusIsError = false
        refresh()
    }

    func stopSubagent(id: String) {
        subagentHub.cancel(id: id)
    }

    /// Closes a sub-agent: its conversation, folder and any result still waiting.
    func closeSubagent(id: String) {
        let name = subagentHub.store.get(id: id)?.name ?? "The sub-agent"
        subagentHub.close(id: id)
        if selectedSubagentID == id { selectedSubagentID = nil }
        statusBanner = "\(name) was closed."
        statusIsError = false
        refresh()
    }

    // MARK: - Draft Attachments

    /// Adds files to the draft. Folders and files already attached are skipped. The limits are
    /// checked here, so the owner hears about them before sending.
    func addDraftAttachments(_ urls: [URL]) {
        var added = draftAttachments
        for url in urls.map(\.standardizedFileURL) where !added.contains(url) {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                statusBanner = AttachmentError.notAFile(name: url.lastPathComponent).localizedDescription
                statusIsError = true
                continue
            }
            added.append(url)
        }
        do {
            try AttachmentStore.validate(added)
            draftAttachments = added
        } catch {
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    /// Removes one file from the draft.
    func removeDraftAttachment(_ url: URL) {
        draftAttachments.removeAll { $0 == url }
    }

    /// Opens a file picker and attaches what the owner chooses.
    func chooseDraftAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        panel.message = "Choose files for the agents to review."
        guard panel.runModal() == .OK else { return }
        addDraftAttachments(panel.urls)
    }

    /// Shows the app's copy of an attached file in Finder.
    func revealAttachment(_ attachment: NoteAttachment, noteID: String) {
        guard let url = AttachmentStore(root: mailbox.root).file(attachment, noteID: noteID),
              FileManager.default.fileExists(atPath: url.path) else {
            statusBanner = "\(attachment.name) is no longer on this Mac."
            statusIsError = true
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Simulates or triggers inbox pickup for `seatID` from the inspector so the owner
    /// can test `Queued -> Delivered` receipt transitions directly on this Mac.
    func markInboxDelivered(for seatID: String) {
        do {
            let taken = try mailbox.take(for: seatID)
            if taken.isEmpty {
                statusBanner = "No waiting notes for \(Seats.descriptor(for: seatID).displayName)."
            } else {
                statusBanner = "\(Seats.descriptor(for: seatID).displayName) took \(taken.count) note(s)."
            }
            statusIsError = false
            refresh()
        } catch {
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    /// Updates a seat's operational state or draft flag (useful for testing wait-reason diagnostics
    /// before external CLI hooks are attached in Milestone 3).
    func setSeatPresence(_ seatID: String, presence: SeatPresence, hasUnsentDraft: Bool? = nil) {
        do {
            try mailbox.updateSeatState(
                for: seatID,
                presence: presence,
                hasUnsentDraft: hasUnsentDraft
            )
            statusBanner = "\(Seats.descriptor(for: seatID).displayName) marked \(presence.label)."
            statusIsError = false
            refresh()
        } catch {
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    /// Toggles whether `seatID` currently reports an unsent terminal draft.
    func toggleUnsentDraft(for seatID: String) {
        let current = mailbox.seatState(for: seatID).hasUnsentDraft
        setSeatPresence(seatID, presence: mailbox.seatState(for: seatID).presence, hasUnsentDraft: !current)
    }

    /// Seeds the Slide 05 sprint-plan walkthrough into the local mailbox so a fresh pilot
    /// install can immediately inspect multi-hop notes, delivery receipts, and wait reasons.
    func seedSampleSprintFlow() {
        do {
            // Set Claude to Active (busy) so the third note demonstrates a live wait reason.
            try mailbox.updateSeatState(
                for: "codex",
                presence: .idle,
                statusText: .some("Drafted sprint-plan.md")
            )
            try mailbox.updateSeatState(
                for: "claude",
                presence: .active,
                statusText: .some("Reviewing architecture risks")
            )
            // The walkthrough also addresses Lumo, so it has to be set up to appear.
            try mailbox.updateSeatState(for: "lumo", presence: .idle)

            let base = Date().addingTimeInterval(-240)
            _ = try mailbox.send(
                from: Seats.owner,
                to: "codex",
                text: "Spin up a plan for the next sprint and hand it to Claude for review.",
                now: base
            )
            _ = try mailbox.take(for: "codex", now: base.addingTimeInterval(12))

            _ = try mailbox.send(
                from: "codex",
                to: "claude",
                text: "Here's the sprint plan draft with scope, tasks, and risks. Please review and share feedback.",
                now: base.addingTimeInterval(90)
            )
            _ = try mailbox.take(for: "claude", now: base.addingTimeInterval(110))

            let queuedNote = try mailbox.send(
                from: Seats.owner,
                to: "claude, lumo",
                text: "Capture review feedback on the local relay spec and flag any missing adapter checks.",
                quiet: false,
                isPrivate: true,
                now: base.addingTimeInterval(180)
            )

            statusBanner = "Loaded sample crew flow."
            statusIsError = false
            refresh()
            selectedNoteID = queuedNote.id
        } catch {
            statusBanner = error.localizedDescription
            statusIsError = true
        }
    }

    // MARK: - Connecting Agents

    /// The turn model for an agent seat that answers notes itself, if there is one.
    /// The folder Grok works in, with the actions the Accounts card uses to change it.
    func grokFolderState() -> AgentFolder {
        AgentFolder(
            path: AgentWorkspace.grokFolder(root: mailbox.root).path,
            isDefault: AgentWorkspace.isDefaultGrokFolder(root: mailbox.root),
            choose: { [weak self] in self?.chooseGrokFolder() },
            reset: { [weak self] in self?.resetGrokFolder() }
        )
    }

    /// Asks for the folder Grok works in and saves it on this Mac.
    func chooseGrokFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Use This Folder"
        panel.message = "Choose the folder Grok works in when its file or shell tools are on."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? AgentWorkspace.setGrokFolder(url, root: mailbox.root)
        objectWillChange.send()
    }

    /// Goes back to Grok's own folder.
    func resetGrokFolder() {
        try? AgentWorkspace.setGrokFolder(nil, root: mailbox.root)
        objectWillChange.send()
    }

    func turnModel(for seat: String) -> AgentTurnModel? {
        runtimes.first { $0.seat == seat }?.turn
    }

    /// The Warp Core graph from data the deck already holds: the pilot seat and its turn
    /// clock, and the live crew. Nothing here is fetched or estimated.
    func warpOrbitGraph(now: Date = Date()) -> WarpOrbitGraph {
        let pilotSeat = activePilotSeat
        let working = pilotSeat.map { workingSeats.contains($0) } ?? false
        let started = pilotSeat.flatMap { turnModel(for: $0)?.turnStartedAt }?.timeIntervalSince1970
        return WarpOrbitGraph(
            pilot: .init(name: pilotSeat.map { Seats.descriptor(for: $0).displayName },
                         working: working, turnStarted: started),
            crew: WarpOrbitLayout.crewNodes(groups: subagentsByParent),
            now: now.timeIntervalSince1970
        )
    }

    /// The UI-02 inspector for the Warp Core selection (`warpSelectedNodeID`), from records
    /// the deck already keeps: the crew, the saved tool switches, the pilot seat's stored
    /// context reading, and the Flight Log read fresh from disk. Nil when nothing is selected.
    func warpInspector(graph: WarpOrbitGraph, now: Date = Date()) -> WarpInspector? {
        let root = mailbox.root
        let toolStore = AgentToolStore(root: root)
        let contextStore = ContextUsageStore(root: root)
        let pilotSeat = activePilotSeat
        return WarpInspector.snapshot(
            graph: graph, selected: warpSelectedNodeID,
            agents: subagentsByParent.values.flatMap { $0 },
            pilotSeat: pilotSeat,
            pilotPendingNotes: pilotSeat.flatMap { seat in seatSnapshots.first { $0.id == seat }?.pendingCount },
            context: { contextStore.load(seat: $0) },
            tools: { toolStore.load(seat: $0) },
            flightLog: subagentHub.store.flightLog.entries(),
            now: now.timeIntervalSince1970
        )
    }

    /// Sets up an agent's seat once its CLI is signed in. An existing record is left alone,
    /// so an agent's live presence and status are not overwritten on every launch.
    private func connectSeat(_ seat: String, displayName: String) {
        guard !mailbox.isConfigured(seat) else { return }
        do {
            try mailbox.updateSeatState(
                for: seat,
                presence: .idle,
                statusText: .some(Seats.answeringAgents.contains(seat) ? "Ready for notes" : "Signed in")
            )
            refresh()
        } catch {
            statusBanner = "Could not add \(displayName) to the deck: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    /// Removes an agent's seat after its CLI signs out. Notes already queued for it are kept.
    private func disconnectSeat(_ seat: String, displayName: String) {
        do {
            try mailbox.removeSeatState(for: seat)
            refresh()
        } catch {
            statusBanner = "Could not remove \(displayName) from the deck: \(error.localizedDescription)"
            statusIsError = true
        }
    }

    /// Brings the main Comms Deck window to the foreground when triggered from `MenuBarExtra`.
    func activateMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        for window in NSApplication.shared.windows where window.canBecomeMain {
            window.makeKeyAndOrderFront(nil)
        }
    }
}

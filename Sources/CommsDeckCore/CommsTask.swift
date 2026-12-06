//
//  CommsTask.swift
//  CommsDeckCore
//
//  The Tasks board: one staged change or to-do, held by one seat.
//  Saved in `config/tasks.json`. Handing a task to someone else replaces the holder.
//

import Foundation

/// Where a task sits on the board.
public enum TaskStage: String, Codable, CaseIterable, Identifiable, Sendable {
    case todo
    case doing
    case done

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .todo: return "To do"
        case .doing: return "Doing"
        case .done: return "Completed"
        }
    }
}

/// One staged change or to-do. `holder` is the only seat accountable for it.
public struct CommsTask: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var detail: String
    public var holder: String
    public var status: TaskStage
    public var updated: String
    public var allocations: [String]?
    public var blockers: String?
    public var nextStep: String?
    public var outcome: String?
    /// IDs of tasks that must be Completed before this one may be dispatched by Build or
    /// Hyperdrive. Optional so a `tasks.json` written before dependencies still loads.
    public var dependsOn: [String]?

    public init(id: String, title: String, detail: String, holder: String, status: TaskStage, updated: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.holder = holder
        self.status = status
        self.updated = updated
    }
}

/// Changes to the board that do not touch disk, so they can be checked on their own.
public enum CommsTaskBoard {

    /// Puts a new to-do at the front, held by `holder`. An empty title is refused.
    public static func adding(title: String, detail: String, holder: String, id: String, updated: String, to tasks: [CommsTask]) -> [CommsTask]? {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let seat = holder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty, !seat.isEmpty else { return nil }
        let task = CommsTask(
            id: id,
            title: trimmed,
            detail: detail.trimmingCharacters(in: .whitespacesAndNewlines),
            holder: seat,
            status: .todo,
            updated: updated
        )
        return [task] + tasks
    }

    /// Gives the task to one seat. The previous holder is replaced.
    public static func assigning(_ holder: String, to id: String, in tasks: [CommsTask], updated: String) -> [CommsTask] {
        let seat = holder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !seat.isEmpty else { return tasks }
        return tasks.map { task in
            guard task.id == id else { return task }
            var updatedTask = task
            updatedTask.holder = seat
            updatedTask.updated = updated
            return updatedTask
        }
    }

    /// Removes the task with this ID, leaving the other tasks in order.
    public static func removing(_ id: String, from tasks: [CommsTask]) -> [CommsTask] {
        tasks.filter { $0.id != id }
    }

    /// Moves a task between To do, Doing, and Done.
    public static func setting(_ status: TaskStage, of id: String, in tasks: [CommsTask], updated: String) -> [CommsTask] {
        tasks.map { task in
            guard task.id == id else { return task }
            var updatedTask = task
            if task.status == .done && status != .done { updatedTask.outcome = nil }
            updatedTask.status = status
            updatedTask.updated = updated
            return updatedTask
        }
    }

    /// Moves a linked To do task to Doing when its orbital launches: work has begun, so the
    /// board shows it. A task already Doing or Completed is untouched, the holder and every
    /// other task stay as they are, and a launch never completes a task — that stays the
    /// pilot's decision.
    public static func starting(_ id: String, in tasks: [CommsTask], updated: String) -> [CommsTask] {
        guard !id.isEmpty else { return tasks }
        return tasks.map { task in
            guard task.id == id, task.status == .todo else { return task }
            var started = task
            started.status = .doing
            started.updated = updated
            return started
        }
    }

    /// Builds the brief the Tasks board sends to the active pilot when the owner
    /// presses Build on a task row. Deterministic text that always carries the
    /// task's ID and title, plus every field that holds content — checked in
    /// `TaskChecks.swift` so the pilot always receives the same, complete brief.
    public static func brief(_ task: CommsTask) -> String {
        var lines = [
            "Build request",
            "Task ID: \(task.id)",
            "Title: \(task.title)",
            "Stage: \(task.status.title)",
            "Holder: \(Seats.descriptor(for: task.holder).displayName)",
        ]
        let detail = task.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !detail.isEmpty {
            lines += ["", detail]
        }
        let allocations = task.allocations ?? []
        if !allocations.isEmpty {
            lines += ["", "Allocations:"]
            for allocation in allocations {
                lines.append("- \(allocation)")
            }
        }
        if let dependsOn = task.dependsOn, !dependsOn.isEmpty {
            lines += ["", "Depends on: \(dependsOn.joined(separator: ", "))"]
        }
        if let blockers = nonEmpty(task.blockers) {
            lines += ["", "Blockers: \(blockers)"]
        }
        if let nextStep = nonEmpty(task.nextStep) {
            lines += ["", "Next step: \(nextStep)"]
        }
        if task.status == .done, let outcome = nonEmpty(task.outcome) {
            lines += ["", "Outcome: \(outcome)"]
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Filters

    /// Narrows the board by search text, holder, and stage. The result is a subset of
    /// `tasks` in board order with every task returned exactly as stored, so actions taken
    /// on a filtered row always reach the original task ID.
    public static func filtering(_ tasks: [CommsTask], filter: CommsTaskFilter) -> [CommsTask] {
        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let holder = filter.holder?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return tasks.filter { task in
            if let status = filter.status, task.status != status { return false }
            if let holder, !holder.isEmpty, task.holder != holder { return false }
            guard !query.isEmpty else { return true }
            return [task.id, task.title, task.detail].contains { $0.lowercased().contains(query) }
        }
    }

    // MARK: - Dependencies

    /// Prerequisite IDs of `task` that are not Completed yet. A prerequisite missing from
    /// the board counts as open, so a deleted or mistyped link never unblocks dispatch.
    public static func openPrerequisites(of task: CommsTask, in tasks: [CommsTask]) -> [String] {
        (task.dependsOn ?? []).filter { id in
            tasks.first { $0.id == id }?.status != .done
        }
    }

    /// Build and Hyperdrive may only dispatch a task whose prerequisites are all Completed.
    public static func canDispatch(_ task: CommsTask, in tasks: [CommsTask]) -> Bool {
        openPrerequisites(of: task, in: tasks).isEmpty
    }

    /// True when following `dependsOn` links from any task leads back to itself.
    public static func hasDependencyCycle(in tasks: [CommsTask]) -> Bool {
        var edges: [String: [String]] = [:]
        for task in tasks { edges[task.id] = task.dependsOn ?? [] }
        var finished = Set<String>()
        var onPath = Set<String>()
        func visit(_ id: String) -> Bool {
            if onPath.contains(id) { return true }
            if finished.contains(id) { return false }
            onPath.insert(id)
            for next in edges[id] ?? [] where visit(next) { return true }
            onPath.remove(id)
            finished.insert(id)
            return false
        }
        return tasks.contains { visit($0.id) }
    }

    /// Replaces a task's prerequisites. Returns `nil` (refused, board unchanged) when the
    /// task does not exist, a prerequisite is not on the board, or the links would form a
    /// cycle — including a task depending on itself. An empty list clears the links.
    public static func settingDependencies(_ ids: [String], of id: String, in tasks: [CommsTask], updated: String) -> [CommsTask]? {
        guard tasks.contains(where: { $0.id == id }) else { return nil }
        var seen = Set<String>()
        let cleaned = ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        let known = Set(tasks.map(\.id))
        guard cleaned.allSatisfy({ known.contains($0) }) else { return nil }
        let result = tasks.map { task -> CommsTask in
            guard task.id == id else { return task }
            var changed = task
            changed.dependsOn = cleaned.isEmpty ? nil : cleaned
            changed.updated = updated
            return changed
        }
        return hasDependencyCycle(in: result) ? nil : result
    }

    // MARK: - Bulk assign

    /// Prepares a bulk handoff for review. Only IDs on the board are kept, in the order
    /// given; nothing changes until the review is confirmed and applied.
    public static func reviewingBulkAssign(_ ids: [String], to holder: String, in tasks: [CommsTask]) -> CommsTaskBulkAssignReview? {
        let seat = holder.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let known = Set(tasks.map(\.id))
        var seen = Set<String>()
        let kept = ids.filter { known.contains($0) && seen.insert($0).inserted }
        guard !seat.isEmpty, !kept.isEmpty else { return nil }
        return CommsTaskBulkAssignReview(taskIDs: kept, holder: seat)
    }

    /// Applies a reviewed bulk handoff: only a confirmed review changes the board, and only
    /// the task IDs it lists get the new holder. No review, or an unconfirmed one, does nothing.
    public static func applyingBulkAssign(_ review: CommsTaskBulkAssignReview?, in tasks: [CommsTask], updated: String) -> [CommsTask] {
        guard let review, review.isConfirmed else { return tasks }
        let ids = Set(review.taskIDs)
        return tasks.map { task in
            guard ids.contains(task.id), task.holder != review.holder else { return task }
            var changed = task
            changed.holder = review.holder
            changed.updated = updated
            return changed
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    /// Applies a recorded turn result to its board task without a model decision, while
    /// keeping the parent task open: a final PASSED result (or a successful turn that gave
    /// no verdict) records the outcome, FAILED or TIMEOUT records a blocker, and the stage
    /// itself never moves — completing the task stays the pilot's decision. CANCELLED and
    /// non-final results change nothing. A task that is already Completed, fields that
    /// already hold an edit, and duplicate results are all left untouched.
    public static func applyingResult(
        _ report: ResultWord?, succeeded: Bool, final: Bool, to taskID: String,
        in tasks: [CommsTask], updated: String, outcome: String? = nil, blockers: String? = nil
    ) -> [CommsTask] {
        guard final, !taskID.isEmpty else { return tasks }
        return tasks.map { task in
            guard task.id == taskID, task.status != .done else { return task }
            var updatedTask = task
            var changed = false
            if succeeded, report == nil || report == .passed {
                if (updatedTask.outcome ?? "").isEmpty, let outcome, !outcome.isEmpty {
                    updatedTask.outcome = outcome
                    changed = true
                }
            } else if report == .failed || report == .timeout {
                if (updatedTask.blockers ?? "").isEmpty, let blockers, !blockers.isEmpty {
                    updatedTask.blockers = blockers
                    changed = true
                }
            }
            if changed { updatedTask.updated = updated }
            return updatedTask
        }
    }
}

/// What the Tasks board is narrowed to. `nil` holder or status means any.
public struct CommsTaskFilter: Equatable, Sendable {
    public var query: String
    public var holder: String?
    public var status: TaskStage?

    public init(query: String = "", holder: String? = nil, status: TaskStage? = nil) {
        self.query = query
        self.holder = holder
        self.status = status
    }
}

/// A bulk handoff waiting for the owner's review: the exact task IDs and the new holder.
/// It is created unconfirmed; `confirmed()` marks that the owner reviewed it.
public struct CommsTaskBulkAssignReview: Equatable, Sendable {
    public let taskIDs: [String]
    public let holder: String
    public private(set) var isConfirmed = false

    public init(taskIDs: [String], holder: String) {
        self.taskIDs = taskIDs
        self.holder = holder
    }

    public func confirmed() -> CommsTaskBulkAssignReview {
        var copy = self
        copy.isConfirmed = true
        return copy
    }

    /// The text shown for review: every selected ID and the new holder.
    public var summary: String {
        let name = Seats.descriptor(for: holder).displayName
        let noun = taskIDs.count == 1 ? "task" : "tasks"
        return (["Assign \(taskIDs.count) \(noun) to \(name):"] + taskIDs.map { "- \($0)" }).joined(separator: "\n")
    }
}

/// Reads and writes the board under `config/tasks.json`.
public struct CommsTaskStore: Sendable {
    private static let lock = NSLock()
    public let fileURL: URL

    public init(root: URL) {
        fileURL = root.appendingPathComponent("config/tasks.json")
    }

    public func load() -> [CommsTask] {
        (try? read()) ?? []
    }

    private func read() throws -> [CommsTask] {
        do {
            return try JSONDecoder().decode([CommsTask].self, from: Data(contentsOf: fileURL))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return []
        }
    }

    /// Applies changes to the latest board, including concurrent owner edits.
    @discardableResult
    public func update(_ transform: ([CommsTask]) -> [CommsTask]) throws -> [CommsTask] {
        try Self.lock.withLock {
            let current = try read()
            let updated = transform(current)
            if updated != current { try write(updated) }
            return updated
        }
    }

    public func save(_ tasks: [CommsTask]) throws {
        try Self.lock.withLock { try write(tasks) }
    }

    private func write(_ tasks: [CommsTask]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(tasks)
        try data.write(to: fileURL, options: .atomic)
    }
}

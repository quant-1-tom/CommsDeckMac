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
        case .done: return "Done"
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

    /// Moves a task between To do, Doing, and Done.
    public static func setting(_ status: TaskStage, of id: String, in tasks: [CommsTask], updated: String) -> [CommsTask] {
        tasks.map { task in
            guard task.id == id else { return task }
            var updatedTask = task
            updatedTask.status = status
            updatedTask.updated = updated
            return updatedTask
        }
    }
}

/// Why the board file could not be used.
public enum CommsTaskStoreError: Error, Equatable, LocalizedError {
    /// The file exists but could not be read or is not a board. `copy` is where it was kept, if it could be.
    case unreadable(copy: URL?)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let copy):
            let kept = copy.map { " A copy was kept at \($0.path)." } ?? ""
            return "The task board file could not be read, so nothing will be saved over it.\(kept)"
        }
    }
}

/// Reads and writes the board under `config/tasks.json`.
public struct CommsTaskStore: Sendable {
    public let fileURL: URL

    public init(root: URL) {
        fileURL = root.appendingPathComponent("config/tasks.json")
    }

    /// The board, or an error when the file exists but cannot be used. A missing file is an
    /// empty board. A damaged file is copied beside itself first, so nothing is lost.
    public func read() throws -> [CommsTask] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        if let data = try? Data(contentsOf: fileURL),
           let tasks = try? JSONDecoder().decode([CommsTask].self, from: data) {
            return tasks
        }
        throw CommsTaskStoreError.unreadable(copy: keepDamagedCopy())
    }

    /// For read-only use, such as a status block: a board that cannot be read is empty.
    /// Never save the result of this; use `read()` for anything that writes.
    public func load() -> [CommsTask] {
        guard let data = try? Data(contentsOf: fileURL),
              let tasks = try? JSONDecoder().decode([CommsTask].self, from: data) else { return [] }
        return tasks
    }

    public func save(_ tasks: [CommsTask]) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(tasks)
        try data.write(to: fileURL, options: .atomic)
    }

    /// Moves an unreadable board file aside so a new board can be saved without losing it.
    /// Returns where it went, or nil when there was nothing to move.
    @discardableResult
    public func setAside() throws -> URL? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let destination = fileURL.deletingLastPathComponent()
            .appendingPathComponent("tasks.set-aside-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8)).json")
        try FileManager.default.moveItem(at: fileURL, to: destination)
        return destination
    }

    private func keepDamagedCopy() -> URL? {
        let stamp = Int(Date().timeIntervalSince1970)
        let copy = fileURL.deletingLastPathComponent()
            .appendingPathComponent("tasks.damaged-\(stamp)-\(UUID().uuidString.prefix(8)).json")
        do {
            try FileManager.default.copyItem(at: fileURL, to: copy)
            return copy
        } catch {
            return nil
        }
    }
}

// MARK: - Telling agents

public extension CommsTaskBoard {

    /// Tasks `seat` holds that are not done, in board order.
    static func openTasks(for seat: String, in tasks: [CommsTask]) -> [CommsTask] {
        let normalized = seat.lowercased()
        return tasks.filter { $0.holder == normalized && $0.status != .done }
    }

    /// The note sent to a seat that was just given a task.
    static func assignmentNote(for task: CommsTask) -> String {
        var lines = ["[Tasks] You now hold this task: \(task.title)"]
        if !task.detail.isEmpty { lines.append(task.detail) }
        lines.append("Status: \(task.status.title). It is listed in your status block until it is done.")
        return lines.joined(separator: "\n")
    }

    /// Whether handing `task` from `previousHolder` should wake the new holder with a note:
    /// only an agent seat that is not the person assigning, and only when the holder changed.
    static func shouldNotify(_ task: CommsTask, previousHolder: String?, assignedBy: String) -> Bool {
        task.holder != previousHolder && task.holder != assignedBy && task.holder != Seats.owner
            && task.status != .done
    }

    /// Lines for an agent's status block. Empty when the seat holds no open task.
    static func statusLines(_ tasks: [CommsTask]) -> [String] {
        guard !tasks.isEmpty else { return [] }
        var lines = ["Your open tasks on the Tasks board (the owner manages the board in the app):"]
        for task in tasks.prefix(10) {
            let detail = task.detail.isEmpty ? "" : " \u{2014} " + (task.detail.count > 300 ? String(task.detail.prefix(300)) + "\u{2026}" : task.detail)
            lines.append("- [\(task.status.title)] \(task.title)\(detail)")
        }
        if tasks.count > 10 { lines.append("- and \(tasks.count - 10) more on the board.") }
        return lines
    }
}

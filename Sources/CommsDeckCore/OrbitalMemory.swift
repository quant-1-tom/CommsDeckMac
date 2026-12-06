import Darwin
import Foundation

/// A step's position in the original file, with optional metadata from the note line.
public struct OrbitalNoteLine: Equatable, Sendable {
    public let number: Int
    public let text: String
    public let timestamp: Date?
    public let taskID: String?

    /// Accepts plain text and Markdown lists, plus [ISO-8601] and [task: board-id] prefixes.
    public static func parse(_ markdown: String) -> [Self] {
        let iso = ISO8601DateFormatter()
        let fractionalISO = ISO8601DateFormatter()
        fractionalISO.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var fence: String?
        var steps: [Self] = []
        for (index, line) in lines(in: markdown).enumerated() {
            var step = line.trimmingCharacters(in: .whitespaces)
            let marker = step.hasPrefix("~~~") ? "~~~" : "```"
            if step.hasPrefix(marker) {
                if fence == marker { fence = nil } else if fence == nil { fence = marker }
                continue
            }
            guard fence == nil, !step.hasPrefix("#") else { continue }
            if let bullet = step.range(of: #"^(?:[-*+]|\d+[.)])[ \t]+"#, options: .regularExpression) {
                step.removeSubrange(bullet)
            }
            var timestamp: Date?
            var taskID: String?
            while step.hasPrefix("["), let close = step.firstIndex(of: "]") {
                let value = String(step[step.index(after: step.startIndex)..<close])
                if timestamp == nil, let date = iso.date(from: value) ?? fractionalISO.date(from: value) {
                    timestamp = date
                } else if taskID == nil, value.hasPrefix("task:"),
                          let id = validTaskID(String(value.dropFirst(5))) {
                    taskID = id
                } else {
                    break
                }
                step = step[step.index(after: close)...].trimmingCharacters(in: .whitespaces)
            }
            guard !step.isEmpty else { continue }
            steps.append(Self(number: index + 1, text: step, timestamp: timestamp, taskID: taskID))
        }
        return steps
    }

    public static func lines(in markdown: String) -> [Substring] {
        markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    }

    static func validTaskID(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespaces)
        return id.range(of: #"\A[A-Za-z0-9_-]{1,100}\z"#, options: .regularExpression) == nil ? nil : id
    }
}

/// Metadata for one brief. Closed runs keep this summary after their conversations are deleted.
public struct OrbitalMemoryRun: Codable, Equatable, Sendable {
    public let path: String
    public let seat: String
    public let started: TimeInterval
    public let ended: TimeInterval?
    public let closed: Bool
    public let report: ResultWord?
    public let taskID: String?
    /// Whether the app recorded the run as a success. Nil in runs saved before this existed.
    public let succeeded: Bool?

    public init(path: String, seat: String, started: TimeInterval, ended: TimeInterval?,
                closed: Bool, report: ResultWord?, taskID: String?, succeeded: Bool? = nil) {
        self.path = path
        self.seat = seat
        self.started = started
        self.ended = ended
        self.closed = closed
        self.report = report
        self.taskID = taskID
        self.succeeded = succeeded
    }

    /// A run that ended without any word is flagged, unless the app recorded it as a
    /// successful completion: a finished turn without a verdict displays as Completed.
    public var endedWithoutReport: Bool { (closed || ended != nil) && report == nil && succeeded != true }

    public static func notesName(for path: String) -> String {
        path.replacingOccurrences(of: "/", with: "-")
    }

    /// Prefer an explicit board ID in the brief, then a unique allocation to the crew path.
    static func taskID(for brief: String, path: String, tasks: [CommsTask]) -> String? {
        for line in brief.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: ":", maxSplits: 1)
            if fields.count == 2, fields[0].trimmingCharacters(in: .whitespaces).lowercased() == "task id",
               let id = OrbitalNoteLine.validTaskID(String(fields[1])), tasks.contains(where: { $0.id == id }) {
                return id
            }
        }
        let allocated = tasks.filter { task in
            (task.allocations ?? []).contains { allocation in
                guard let name = allocation.split(separator: ":", maxSplits: 1).first else { return false }
                return name.trimmingCharacters(in: .whitespaces).lowercased() == path.lowercased()
            }
        }
        let active = allocated.filter { $0.status != .done }
        let candidates = active.isEmpty ? allocated : active
        return candidates.count == 1 ? candidates.first?.id : nil
    }
}

/// Read-only access shared by the detail sheet and Memory.
public struct MemoryDocument: Equatable, Identifiable, Sendable {
    public let file: URL
    public let modified: Date?
    public var id: URL { file }

    public init?(file: URL) {
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        self.file = file
        modified = values.contentModificationDate
    }

    public func read() -> String? {
        let directory = Darwin.open(file.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { Darwin.close(directory) }
        let descriptor = openat(directory, file.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var attributes = stat()
        guard fstat(descriptor, &attributes) == 0,
              attributes.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              let data = try? handle.readToEnd() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func markdownFiles(in directory: URL) -> [Self] {
        directoryContents(directory)
            .filter { $0.pathExtension.lowercased() == "md" }
            .compactMap { Self(file: $0) }
    }

    public static func directoryContents(_ directory: URL) -> [URL] {
        guard isDirectory(directory) else { return [] }
        return (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil,
                                                              options: [.skipsHiddenFiles])) ?? []
    }

    public static func isDirectory(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        return values.isDirectory == true && values.isSymbolicLink != true
    }
}

/// A line in a loaded repository's orbital log and its best available attribution.
public struct OrbitalMemoryEntry: Identifiable, Sendable {
    public struct ID: Hashable, Sendable {
        public let file: URL
        public let line: Int
    }

    public let document: MemoryDocument
    public let step: OrbitalNoteLine
    public let run: OrbitalMemoryRun?
    public let taskID: String?
    public var id: ID { ID(file: document.file, line: step.number) }
    public var orbital: String { run?.path ?? document.file.deletingPathExtension().lastPathComponent }
    public var date: Date? { step.timestamp ?? document.modified }
}

/// What the memory browser is asking to see. Search compares note text only.
public struct MemoryCardQuery: Equatable, Sendable {
    public var text: String
    public var orbital: String?
    public var taskID: String?
    public var showClosed: Bool

    public init(text: String = "", orbital: String? = nil, taskID: String? = nil, showClosed: Bool = false) {
        self.text = text
        self.orbital = orbital
        self.taskID = taskID
        self.showClosed = showClosed
    }
}

/// One card built from a step note or a shared file `MemorySnapshot` already loaded.
/// Confidence, type, and revision are not stored on those files, so each is the word Unknown.
public struct MemoryCard: Equatable, Identifiable, Sendable {
    public static let unknown = "Unknown"

    public let id: String
    public let orbital: String
    public let task: String
    public let taskID: String?
    public let timestamp: Date?
    /// True when `timestamp` is the step's own prefix. False when it is the file's modification time.
    public let timestampIsStepTime: Bool
    public let sourceFile: String
    public let sourceLine: Int?
    /// The loaded note, or the shared file body. Search reads this and nothing else.
    public let note: String
    public let confidence: String
    public let type: String
    public let revision: String
    public let closed: Bool
    public let endedWithoutReport: Bool
    public let document: MemoryDocument
    public let line: Int?

    /// The source line, or Unknown when the card is a whole file with no line.
    public var sourceLineLabel: String { sourceLine.map(String.init) ?? Self.unknown }

    init(step entry: OrbitalMemoryEntry, tasks: [CommsTask]) {
        self.init(id: "step:\(entry.document.file.path):\(entry.step.number)", orbital: entry.orbital,
                  taskID: entry.taskID, tasks: tasks, timestamp: entry.date,
                  timestampIsStepTime: entry.step.timestamp != nil, sourceFile: entry.document.file.path,
                  sourceLine: entry.step.number, note: entry.step.text, closed: entry.run?.closed == true,
                  endedWithoutReport: entry.run?.endedWithoutReport == true, document: entry.document,
                  line: entry.step.number)
    }

    init(shared document: MemoryDocument, note: String) {
        self.init(id: "shared:\(document.file.path)", orbital: "", taskID: nil, tasks: [],
                  timestamp: document.modified, timestampIsStepTime: false, sourceFile: document.file.path,
                  sourceLine: nil, note: note, closed: false, endedWithoutReport: false, document: document,
                  line: nil)
    }

    private init(id: String, orbital: String, taskID: String?, tasks: [CommsTask], timestamp: Date?,
                 timestampIsStepTime: Bool, sourceFile: String, sourceLine: Int?, note: String,
                 closed: Bool, endedWithoutReport: Bool, document: MemoryDocument, line: Int?) {
        self.id = id
        self.orbital = orbital.isEmpty ? Self.unknown : orbital
        self.taskID = taskID
        self.task = Self.taskLabel(id: taskID, tasks: tasks)
        self.timestamp = timestamp
        self.timestampIsStepTime = timestampIsStepTime
        self.sourceFile = sourceFile
        self.sourceLine = sourceLine
        self.note = note
        self.confidence = Self.unknown
        self.type = Self.unknown
        self.revision = Self.unknown
        self.closed = closed
        self.endedWithoutReport = endedWithoutReport
        self.document = document
        self.line = line
    }

    /// Board title when the note names a task, otherwise the id, otherwise Unknown.
    private static func taskLabel(id: String?, tasks: [CommsTask]) -> String {
        guard let id, !id.isEmpty else { return unknown }
        let title = tasks.first { $0.id == id }?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !title.isEmpty else { return id }
        return title == id ? id : "\(title) (\(id))"
    }

    /// Orbital, task, and closed apply to step cards. Shared files have none of those, so they
    /// only honor the note-text search. The scan is the loaded string, not a full-text index.
    func included(in query: MemoryCardQuery, noteSearchOnly: Bool) -> Bool {
        if !noteSearchOnly {
            if !query.showClosed && closed { return false }
            if let orbital = query.orbital, self.orbital != orbital { return false }
            if let taskID = query.taskID, self.taskID != taskID { return false }
        }
        let needle = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return true }
        return note.localizedStandardContains(needle)
    }
}

public struct MemorySnapshot: Sendable {
    public let steps: [OrbitalMemoryEntry]
    public let shared: [MemoryDocument]
    public let tasks: [CommsTask]
    /// Step notes as cards, in the same order as `steps`.
    public let stepCards: [MemoryCard]
    /// Shared files as cards, in the same order as `shared`.
    public let sharedCards: [MemoryCard]

    public init(steps: [OrbitalMemoryEntry] = [], shared: [MemoryDocument] = [], tasks: [CommsTask] = []) {
        self.steps = steps
        self.shared = shared
        self.tasks = tasks
        stepCards = steps.map { MemoryCard(step: $0, tasks: tasks) }
        sharedCards = shared.map { MemoryCard(shared: $0, note: $0.read() ?? "") }
    }

    public static func load(root: URL) -> Self {
        let tasks = CommsTaskStore(root: root).load()
        let taskIDs = Set(tasks.map(\.id))
        let runs = SubagentStore(root: root).memoryRuns(tasks: tasks)
        let runsByFile = Dictionary(grouping: runs) {
            OrbitalMemoryRun.notesName(for: $0.path).lowercased()
        }.mapValues { $0.sorted { $0.started > $1.started } }
        let folders = Set(RepositoryStore(root: root).load().paths.map {
            URL(fileURLWithPath: $0, isDirectory: true).standardizedFileURL
        })
        let documents = folders.flatMap { repository in
            MemoryDocument.markdownFiles(in: repository.appendingPathComponent(AgentBriefing.orbitalNotesFolder))
        }
        let steps = documents.flatMap { document -> [OrbitalMemoryEntry] in
            guard let text = document.read() else { return [] }
            let name = document.file.deletingPathExtension().lastPathComponent.lowercased()
            let matching = runsByFile[name] ?? []
            return OrbitalNoteLine.parse(text).map { step in
                let time = (step.timestamp ?? document.modified)?.timeIntervalSince1970
                let run = time.flatMap { time in
                    matching.first { $0.started.rounded(.down) <= time }
                }
                let taskID = step.taskID.flatMap { taskIDs.contains($0) ? $0 : nil } ?? run?.taskID
                return OrbitalMemoryEntry(document: document, step: step, run: run, taskID: taskID)
            }
        }.sorted { lhs, rhs in
            let lhsDate = lhs.date ?? .distantPast
            let rhsDate = rhs.date ?? .distantPast
            if lhsDate != rhsDate { return lhsDate > rhsDate }
            if lhs.document.file != rhs.document.file { return lhs.document.file.path < rhs.document.file.path }
            return lhs.step.number > rhs.step.number
        }

        let config = root.appendingPathComponent("config")
        let claude = config.appendingPathComponent("claude")
        let projects = claude.appendingPathComponent("projects")
        let projectFolders = MemoryDocument.isDirectory(config) && MemoryDocument.isDirectory(claude)
            ? MemoryDocument.directoryContents(projects) : []
        let shared = projectFolders
            .filter { MemoryDocument.isDirectory($0) }
            .flatMap { MemoryDocument.markdownFiles(in: $0.appendingPathComponent("memory")) }
            .sorted {
                let lhs = $0.modified ?? .distantPast
                let rhs = $1.modified ?? .distantPast
                return lhs == rhs ? $0.file.path < $1.file.path : lhs > rhs
            }
        return Self(steps: steps, shared: shared, tasks: tasks)
    }

    /// Step cards narrowed by orbital, task, closed runs, and the loaded note text.
    public func stepCards(matching query: MemoryCardQuery) -> [MemoryCard] {
        stepCards.filter { $0.included(in: query, noteSearchOnly: false) }
    }

    /// Shared files stay listed under an orbital or task filter. Search still uses their text.
    public func sharedCards(matching query: MemoryCardQuery) -> [MemoryCard] {
        sharedCards.filter { $0.included(in: query, noteSearchOnly: true) }
    }
}

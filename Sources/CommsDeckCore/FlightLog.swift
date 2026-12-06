import Foundation

public struct FlightLogEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Status: String, Codable, Sendable {
        case accepted = "Accepted"
        case launched = "Launched"
        case declined = "Declined"
        case completed = "Completed"
        case passed = "PASSED"
        case failed = "FAILED"
        case timeout = "TIMEOUT"
        case cancelled = "CANCELLED"
        case interrupted = "Interrupted"

        init(report: ResultWord?) {
            switch report {
            case .passed: self = .passed
            case .failed: self = .failed
            case .timeout: self = .timeout
            case .cancelled: self = .cancelled
            case nil: self = .completed
            }
        }

        var pending: Bool { self == .accepted || self == .launched }
    }

    public let id: String
    public let requester: String
    public let destination: String
    public let task: String
    public let requestedAt: Date
    public internal(set) var status: Status
    public internal(set) var detail: String?
    public internal(set) var steps: [String] = []
}

/// Local, newest-first history independent of the lifetime of the crew.
public struct FlightLogStore: Sendable {
    public static let capacity = 100
    private static let lock = NSLock()
    private let file: URL

    public init(root: URL) {
        file = root.appendingPathComponent("log/flight-log.json")
    }

    public func entries() -> [FlightLogEntry] {
        Self.lock.withLock { read() }
    }

    func append(_ entry: FlightLogEntry) {
        Self.lock.withLock {
            var entries = read()
            entries.insert(Self.scrubbed(entry), at: 0)
            write(Array(entries.prefix(Self.capacity)))
        }
    }

    func update(id: String, status: FlightLogEntry.Status, detail: String? = nil,
                steps: () -> [String] = { [] }) {
        Self.lock.withLock {
            var entries = read()
            guard let index = entries.firstIndex(where: { $0.id == id }),
                  entries[index].status.pending else { return }
            entries[index].status = status
            entries[index].detail = detail.map(Self.safeText)
            entries[index].steps = steps().map(CredentialBroker.redacted)
            write(entries)
        }
    }

    func recoverInterrupted() {
        Self.lock.withLock {
            var entries = read()
            let pending = entries.indices.filter { entries[$0].status.pending }
            guard !pending.isEmpty else { return }
            for index in pending {
                entries[index].status = .interrupted
                entries[index].detail = "The app quit before the turn finished."
            }
            write(entries)
        }
    }

    /// SEC-11: the flight log is the record the app keeps and shows (and the one a
    /// Flight Log export would read), so every free-text field goes through the secret
    /// scan before it is stored. A seeded token in a task or step never reaches disk.
    static func scrubbed(_ entry: FlightLogEntry) -> FlightLogEntry {
        FlightLogEntry(id: entry.id, requester: entry.requester, destination: entry.destination,
                       task: CredentialBroker.redacted(entry.task), requestedAt: entry.requestedAt,
                       status: entry.status, detail: entry.detail.map(safeText),
                       steps: entry.steps.map(CredentialBroker.redacted))
    }

    /// Flight-log text with raw credentials removed (SEC-04 secret scan) before links
    /// are masked, tabs flattened and the length capped.
    public static func safeText(_ text: String) -> String {
        String(CredentialBroker.redacted(text).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
            GrokTurnProgress.redact($0.replacingOccurrences(of: "\t", with: " "))
        }.joined(separator: "\n").prefix(12_000))
    }

    private func read() -> [FlightLogEntry] {
        // SEC-11: an existing flight log (and `log/`) is tightened on read too.
        LocalStateProtection.restrictExisting(file)
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([FlightLogEntry].self, from: data)) ?? []
    }

    /// SEC-11: written 0600 in a 0700 `log/` folder through `LocalStateProtection`.
    private func write(_ entries: [FlightLogEntry]) {
        try? LocalStateProtection.ensureFolder(file.deletingLastPathComponent(), tighten: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? LocalStateProtection.writePrivate(data, to: file)
    }
}

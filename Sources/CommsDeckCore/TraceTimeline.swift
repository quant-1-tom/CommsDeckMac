import Foundation

/// UI-06: a read-only timeline built only from `FlightLogEntry` values.
///
/// The Flight Log does not store a parent, attempt, evidence, cost, or tool, so each of
/// those is the word Unknown. This type does not replay a run, export the log, or invent links.
public struct TraceTimeline: Equatable, Sendable {
    /// Shown wherever the Flight Log has no value for that fact.
    public static let unknown = "Unknown"

    /// Status filter names, in `FlightLogEntry.Status` declaration order.
    public static let statusNames: [String] = [
        FlightLogEntry.Status.accepted.rawValue,
        FlightLogEntry.Status.launched.rawValue,
        FlightLogEntry.Status.declined.rawValue,
        FlightLogEntry.Status.completed.rawValue,
        FlightLogEntry.Status.passed.rawValue,
        FlightLogEntry.Status.failed.rawValue,
        FlightLogEntry.Status.timeout.rawValue,
        FlightLogEntry.Status.cancelled.rawValue,
        FlightLogEntry.Status.interrupted.rawValue,
    ]

    /// One labelled fact, in the order a selected row is read.
    public struct Line: Equatable, Sendable, Identifiable {
        public let id: String
        public let label: String
        public let value: String
    }

    /// One Flight Log entry prepared for the timeline. Missing facts stay Unknown.
    public struct Row: Equatable, Sendable, Identifiable {
        public let id: String
        public let status: FlightLogEntry.Status
        public let time: Date
        public let timeText: String
        public let requester: String
        public let destination: String
        public let task: String
        /// The entry's detail, or an empty string when the entry has none.
        public let detail: String
        public let steps: [String]
        public let parent: String
        public let attempt: String
        public let evidence: String
        public let cost: String
        public let tool: String
        /// Status, time, requester, destination, task, detail, steps in order, then the
        /// facts the Flight Log does not store.
        public let lines: [Line]

        init(entry: FlightLogEntry) {
            let timeText = TraceTimeline.timeText(entry.requestedAt)
            let detail = entry.detail ?? ""
            id = entry.id
            status = entry.status
            time = entry.requestedAt
            self.timeText = timeText
            requester = entry.requester
            destination = entry.destination
            task = entry.task
            self.detail = detail
            steps = entry.steps
            parent = TraceTimeline.unknown
            attempt = TraceTimeline.unknown
            evidence = TraceTimeline.unknown
            cost = TraceTimeline.unknown
            tool = TraceTimeline.unknown

            var built = [
                Line(id: "status", label: "Status", value: entry.status.rawValue),
                Line(id: "time", label: "Time", value: timeText),
                Line(id: "requester", label: "Requester", value: entry.requester),
                Line(id: "destination", label: "Destination", value: entry.destination),
                Line(id: "task", label: "Task", value: entry.task),
                Line(id: "detail", label: "Detail", value: detail.isEmpty ? "No detail recorded." : detail),
            ]
            if entry.steps.isEmpty {
                built.append(Line(id: "steps", label: "Steps", value: "No recorded steps."))
            } else {
                for (index, step) in entry.steps.enumerated() {
                    built.append(Line(id: "step-\(index)", label: "Steps", value: step))
                }
            }
            built.append(Line(id: "parent", label: "Parent", value: TraceTimeline.unknown))
            built.append(Line(id: "attempt", label: "Attempt", value: TraceTimeline.unknown))
            built.append(Line(id: "evidence", label: "Evidence", value: TraceTimeline.unknown))
            built.append(Line(id: "cost", label: "Cost", value: TraceTimeline.unknown))
            built.append(Line(id: "tool", label: "Tool", value: TraceTimeline.unknown))
            lines = built
        }
    }

    /// Narrows which entries are listed. Nil leaves that field unfiltered.
    public struct Filter: Equatable, Sendable {
        /// A `FlightLogEntry.Status` raw value, or nil for every status.
        public var status: String?
        /// An entry destination, matched exactly, or nil for every destination.
        public var destination: String?
        public init(status: String? = nil, destination: String? = nil) {
            self.status = status
            self.destination = destination
        }
    }

    /// Destinations on the unfiltered entries, first-seen order, with duplicates removed.
    public let destinations: [String]
    /// Entries that match `filter`, in the same order they were given.
    public let rows: [Row]

    public init(entries: [FlightLogEntry], filter: Filter = Filter()) {
        var seen = Set<String>()
        var destinations: [String] = []
        for entry in entries where seen.insert(entry.destination).inserted {
            destinations.append(entry.destination)
        }
        self.destinations = destinations
        let wantedStatus = filter.status
        let wantedDestination = filter.destination
        rows = entries.filter { entry in
            if let wantedStatus, entry.status.rawValue != wantedStatus { return false }
            if let wantedDestination, entry.destination != wantedDestination { return false }
            return true
        }.map(Row.init(entry:))
    }

    /// The listed row with this id, if the current filter still shows it.
    public func row(id: String) -> Row? {
        rows.first { $0.id == id }
    }

    /// Clock time in UTC, so a selected row reads the same on every Mac.
    public static func timeText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss 'UTC'"
        return formatter.string(from: date)
    }
}

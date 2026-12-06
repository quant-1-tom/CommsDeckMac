//
//  TraceTimelineChecks.swift
//  CommsDeckSelfTest
//
//  UI-06: the Flight Log timeline is built only from FlightLogEntry values.
//  Parent, attempt, evidence, cost, and tool are Unknown. Filters keep entry order.
//  The view is read-only: no replay, export, or invented link.
//

import CommsDeckCore
import Foundation

private func timelineEntry(id: String, requester: String = "Grok", destination: String = "Audit",
                           task: String = "Review the diff", requestedAt: Double = 0,
                           status: String = "Launched", detail: String? = nil,
                           steps: [String] = []) throws -> FlightLogEntry {
    var record: [String: Any] = [
        "id": id, "requester": requester, "destination": destination, "task": task,
        "requestedAt": requestedAt, "status": status, "steps": steps,
    ]
    if let detail { record["detail"] = detail }
    return try JSONDecoder().decode(FlightLogEntry.self, from: JSONSerialization.data(withJSONObject: record))
}

private func timelineSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    do {
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    } catch {
        throw CheckFailure(message: "cannot read \(path) from the package root")
    }
}

/// Source with line comments removed, so a note that names a forbidden control is not a control.
private func timelineCode(_ source: String) -> String {
    source.components(separatedBy: "\n").map { line in
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }.joined(separator: "\n")
}

private func timelineRegion(_ source: String, from start: String, to end: String?) throws -> String {
    guard let range = source.range(of: start) else {
        throw CheckFailure(message: "source region \(start) not found")
    }
    if let end, let stop = source.range(of: end, range: range.upperBound..<source.endIndex) {
        return String(source[range.lowerBound..<stop.lowerBound])
    }
    return String(source[range.lowerBound...])
}

let traceTimelineChecks: [Check] = [
    Check(name: "UI-06: a selected row keeps the entry and shows steps in order") {
        let entry = try timelineEntry(id: "run-1", requester: "Pilot", destination: "Lint",
                                      task: "Read the log", requestedAt: 0, status: "PASSED",
                                      detail: "Two findings", steps: ["read diff", "wrote notes"])
        let row = try {
            guard let row = TraceTimeline(entries: [entry]).row(id: "run-1") else {
                throw CheckFailure(message: "row missing")
            }
            return row
        }()
        try expectEqual(row.status, .passed, "status")
        try expectEqual(row.time, Date(timeIntervalSinceReferenceDate: 0), "time")
        try expectEqual(row.timeText, "2001-01-01 00:00:00 UTC", "time text")
        try expectEqual(row.requester, "Pilot", "requester")
        try expectEqual(row.destination, "Lint", "destination")
        try expectEqual(row.task, "Read the log", "task")
        try expectEqual(row.detail, "Two findings", "detail")
        try expectEqual(row.steps, ["read diff", "wrote notes"], "steps stay in order")
        try expectEqual(row.lines.map(\.label), [
            "Status", "Time", "Requester", "Destination", "Task", "Detail", "Steps", "Steps",
            "Parent", "Attempt", "Evidence", "Cost", "Tool",
        ], "selection order")
        try expectEqual(row.lines.map(\.value), [
            "PASSED", "2001-01-01 00:00:00 UTC", "Pilot", "Lint", "Read the log", "Two findings",
            "read diff", "wrote notes", "Unknown", "Unknown", "Unknown", "Unknown", "Unknown",
        ], "selection values")
        for label in ["Parent", "Attempt", "Evidence", "Cost", "Tool"] {
            let value = row.lines.first { $0.label == label }?.value
            try expectEqual(value, TraceTimeline.unknown, label)
            try expectEqual(value, "Unknown", "\(label) is the word Unknown")
        }
        try expect(!row.evidence.contains("/"), "evidence is not a path")
        try expect(!row.evidence.contains(":"), "evidence is not a link")
    },

    Check(name: "UI-06: missing detail and steps stay explicit, and unknown facts stay Unknown") {
        let entry = try timelineEntry(id: "run-2", status: "Accepted")
        guard let row = TraceTimeline(entries: [entry]).row(id: "run-2") else {
            throw CheckFailure(message: "row missing")
        }
        try expectEqual(row.detail, "", "a missing detail is not invented")
        try expectEqual(row.steps, [], "a missing step list is empty")
        try expectEqual(row.parent, "Unknown", "parent")
        try expectEqual(row.attempt, "Unknown", "attempt")
        try expectEqual(row.evidence, "Unknown", "evidence")
        try expectEqual(row.cost, "Unknown", "cost")
        try expectEqual(row.tool, "Unknown", "tool")
        try expectEqual(row.lines.first { $0.label == "Detail" }?.value, "No detail recorded.", "detail line")
        try expectEqual(row.lines.first { $0.label == "Steps" }?.value, "No recorded steps.", "steps line")
        let unknowns = row.lines.filter { $0.value == "Unknown" }.map(\.label)
        try expectEqual(unknowns, ["Parent", "Attempt", "Evidence", "Cost", "Tool"], "only the missing facts are Unknown")
    },

    Check(name: "UI-06: status and destination filters keep the given order") {
        let entries = [
            try timelineEntry(id: "a", destination: "Lint", requestedAt: 20, status: "Launched"),
            try timelineEntry(id: "b", destination: "Audit", requestedAt: 10, status: "FAILED"),
            try timelineEntry(id: "c", destination: "Lint", requestedAt: 30, status: "PASSED"),
            try timelineEntry(id: "d", destination: "Audit", requestedAt: 5, status: "Launched"),
        ]
        let all = TraceTimeline(entries: entries)
        try expectEqual(all.rows.map(\.id), ["a", "b", "c", "d"], "unfiltered order is the entry order")
        try expectEqual(all.destinations, ["Lint", "Audit"], "destinations stay in first-seen order")
        let launched = TraceTimeline(entries: entries, filter: .init(status: "Launched"))
        try expectEqual(launched.rows.map(\.id), ["a", "d"], "status filter")
        try expectEqual(launched.destinations, ["Lint", "Audit"], "status filter does not drop destination choices")
        let lint = TraceTimeline(entries: entries, filter: .init(destination: "Lint"))
        try expectEqual(lint.rows.map(\.id), ["a", "c"], "destination filter is exact")
        let both = TraceTimeline(entries: entries, filter: .init(status: "Launched", destination: "Audit"))
        try expectEqual(both.rows.map(\.id), ["d"], "both filters")
        let none = TraceTimeline(entries: entries, filter: .init(status: "Declined"))
        try expectEqual(none.rows.map(\.id), [], "a status with no entries shows nothing")
        try expect(none.row(id: "a") == nil, "a hidden row is not selected")
        let otherCase = TraceTimeline(entries: entries, filter: .init(destination: "lint"))
        try expectEqual(otherCase.rows.map(\.id), [], "destination match is case sensitive")
        try expectEqual(TraceTimeline.statusNames, [
            "Accepted", "Launched", "Declined", "Completed", "PASSED", "FAILED", "TIMEOUT", "CANCELLED", "Interrupted",
        ], "every stored status can be filtered")
    },

    Check(name: "UI-06: the Flight Log timeline view is read-only") {
        let view = try timelineSource("Sources/CommsDeck/TraceTimelineView.swift")
        let lowered = timelineCode(view).lowercased()
        for banned in ["replay", "export", "sharelink", "fileexporter", "navigationlink", "link("] {
            try expect(!lowered.contains(banned), "view must not contain \(banned)")
        }
        try expect(!view.contains("http://") && !view.contains("https://"), "view must not invent a link")
        try expect(view.contains("Filter by status"), "status filter is labelled")
        try expect(view.contains("Filter by destination"), "destination filter is labelled")
        try expect(view.contains("ForEach(row.lines)"), "selection follows the entry line order")
        try expect(view.contains("statusBadge(row.status)"), "selection shows the status badge")
        try expect(view.contains("TraceTimeline.Filter"), "the view filters through the timeline")
        try expect(!view.contains("flightLog.append") && !view.contains("refreshFlightLog"), "the view does not write the log")

        let surfaces = try timelineSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        let flightLog = timelineCode(try timelineRegion(surfaces, from: "// MARK: - Flight Log", to: nil))
        try expect(flightLog.contains("TraceTimelineView(entries: model.flightLogEntries)"), "Flight Log shows the timeline")
        try expect(!flightLog.lowercased().contains("replay"), "Flight Log section has no replay")
        try expect(!flightLog.lowercased().contains("export"), "Flight Log section has no export")
        try expect(flightLog.contains("model.refreshFlightLog()"), "opening the log still reloads stored entries")
    },
]

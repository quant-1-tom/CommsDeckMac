//
//  TurnTrace.swift
//  CommsDeckCore
//
//  How an agent got to a reply: its reasoning and the tool steps it took. It is
//  saved next to the reply so the feed can show it when the reply is opened.
//
//  Design notes
//  ------------
//  * Saved in `reasoning/<note id>.json`, one file per reply, on this Mac only.
//    The folder is on the sandbox block list (see `AgentSandbox`), so the agent
//    cannot read its own or another agent's earlier reasoning.
//  * Reasoning can quote files the agent read. It is capped in size and any web
//    link in it is replaced, as with error messages and the live view.
//  * Nothing here is sent anywhere. A way to delete it all is part of the store.
//

import Foundation

// MARK: - Model

/// One tool step an agent took.
public struct TurnStep: Codable, Equatable, Sendable {

    /// What the step was, for example "Reading hello.txt".
    public var label: String

    /// `completed` or `failed`; `nil` when the output never said.
    public var outcome: String?

    /// Why a step failed, when the output said.
    public var detail: String?

    public init(label: String, outcome: String? = nil, detail: String? = nil) {
        self.label = label
        self.outcome = outcome
        self.detail = detail
    }

    public var didFail: Bool { outcome == "failed" }
}

/// The reasoning and steps behind one reply.
public struct GrokTurnTrace: Codable, Equatable, Sendable {

    /// The agent's reasoning, in order, as it wrote it.
    public var reasoning: String

    /// Whether the reasoning was longer than `maxReasoningCharacters` and was cut.
    public var isReasoningCut: Bool

    /// The tool steps, in order.
    public var steps: [TurnStep]

    /// How long the turn took, in seconds.
    public var seconds: Double

    public init(reasoning: String = "", isReasoningCut: Bool = false, steps: [TurnStep] = [], seconds: Double = 0) {
        self.reasoning = reasoning
        self.isReasoningCut = isReasoningCut
        self.steps = steps
        self.seconds = seconds
    }

    /// Reasoning longer than this is cut, so one turn cannot fill the disk.
    public static let maxReasoningCharacters = 24_000

    /// Whether there is anything worth showing.
    public var hasContent: Bool {
        !reasoning.isEmpty || !steps.isEmpty
    }

    /// For example "2 steps, 12 s". Steps are left out when there are none.
    public var summaryLine: String {
        var parts: [String] = []
        if !steps.isEmpty { parts.append("\(steps.count) step\(steps.count == 1 ? "" : "s")") }
        parts.append("\(max(0, Int(seconds.rounded()))) s")
        return parts.joined(separator: ", ")
    }

    /// Everything as plain text, for copying.
    public var plainText: String {
        var lines: [String] = []
        if !steps.isEmpty {
            lines.append("Steps")
            for step in steps {
                let mark = step.didFail ? "failed" : (step.outcome ?? "unknown")
                lines.append("- \(step.label) (\(mark))" + (step.detail.map { ": \($0)" } ?? ""))
            }
            lines.append("")
        }
        if !reasoning.isEmpty {
            lines.append("Reasoning")
            lines.append(reasoning)
            if isReasoningCut { lines.append("[Cut: longer than the saved limit.]") }
        }
        return lines.joined(separator: "\n")
    }

    /// Reads a finished turn's streamed output. Lines that are not JSON are ignored. Pure.
    public static func from(stdout: String, seconds: Double = 0) -> GrokTurnTrace {
        var reasoning = ""
        var steps: [TurnStep] = []
        var stepIDs: [String?] = []
        var breakBeforeNextThought = false

        for line in stdout.split(whereSeparator: \.isNewline) {
            guard let data = line.data(using: .utf8),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let type = object["type"] as? String else { continue }

            switch type {
            case "thought":
                if let chunk = object["data"] as? String, !chunk.isEmpty {
                    // Thinking that resumes after a tool step starts a new paragraph.
                    if breakBeforeNextThought, !reasoning.isEmpty { reasoning += "\n\n" }
                    breakBeforeNextThought = false
                    reasoning += chunk
                }

            case "tool_call":
                let name = (object["toolName"] as? String) ?? (object["title"] as? String) ?? "tool"
                let label = GrokTurnProgress.describe(tool: name, input: object["rawInput"] as? [String: Any])
                steps.append(TurnStep(label: label))
                stepIDs.append(object["toolCallId"] as? String)
                breakBeforeNextThought = true

            case "tool_call_update":
                guard let status = object["status"] as? String, status == "completed" || status == "failed" else { continue }
                // Match by id; if the output carries none, it is the newest step still open.
                let id = object["toolCallId"] as? String
                let index: Int? = id.flatMap { id in stepIDs.lastIndex(where: { $0 == id }) }
                    ?? steps.lastIndex(where: { $0.outcome == nil })
                guard let index else { continue }
                steps[index].outcome = status
                if status == "failed" {
                    steps[index].detail = failureText(in: object["content"])
                }

            default:
                break
            }
        }

        let isCut = reasoning.count > maxReasoningCharacters
        let kept = isCut ? String(reasoning.prefix(maxReasoningCharacters)) : reasoning
        return GrokTurnTrace(
            reasoning: redactLinks(kept.trimmingCharacters(in: .whitespacesAndNewlines)),
            isReasoningCut: isCut,
            steps: steps,
            seconds: seconds
        )
    }

    /// Replaces words that hold a web link, line by line so line breaks survive.
    static func redactLinks(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { GrokTurnProgress.redact(String($0)) }
            .joined(separator: "\n")
    }

    /// The first piece of text in a tool update's content, shortened, with links hidden.
    private static func failureText(in content: Any?) -> String? {
        guard let items = content as? [[String: Any]] else { return nil }
        for item in items {
            let inner = item["content"] as? [String: Any]
            if let text = inner?["text"] as? String, !text.isEmpty {
                let flat = GrokTurnProgress.redact(text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text)
                return flat.count > 160 ? String(flat.prefix(160)) + "\u{2026}" : flat
            }
        }
        return nil
    }
}

// MARK: - Storage

/// Saves each reply's trace under `<root>/reasoning/`.
public struct TurnTraceStore: Sendable {

    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// The folder holding the files. It is also on the agent sandbox block list.
    public var folder: URL {
        root.appendingPathComponent("reasoning", isDirectory: true)
    }

    /// Note ids are `<digits>-<digits>`. Anything else is refused, since the id becomes a file name.
    public static func isSafeNoteID(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 64 else { return false }
        return id.unicodeScalars.allSatisfy { ($0.value >= 48 && $0.value <= 57) || $0 == "-" }
    }

    private func file(for noteID: String) -> URL? {
        guard Self.isSafeNoteID(noteID) else { return nil }
        return folder.appendingPathComponent("\(noteID).json")
    }

    /// Saves the trace for a reply. Does nothing if it has no content.
    public func save(_ trace: GrokTurnTrace, noteID: String) throws {
        guard trace.hasContent else { return }
        guard let url = file(for: noteID) else { throw CocoaError(.fileWriteInvalidFileName) }
        // SEC-11: owner-only folder and 0600 file.
        try LocalStateProtection.ensureFolder(folder, tighten: true)
        try LocalStateProtection.writePrivate(try JSONEncoder().encode(trace), to: url)
    }

    /// The saved trace for a reply, if there is one.
    public func load(noteID: String) -> GrokTurnTrace? {
        guard let url = file(for: noteID) else { return nil }
        // SEC-11: an existing trace (and `reasoning/`) is tightened on read too.
        LocalStateProtection.restrictExisting(url)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(GrokTurnTrace.self, from: data)
    }

    /// The ids of every reply that has a saved trace. Cheap: it only lists the folder.
    public func noteIDs() -> Set<String> {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return Set(files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent })
    }

    /// Deletes the saved trace for one reply. Returns whether there was one to delete.
    @discardableResult
    public func delete(noteID: String) -> Bool {
        guard let url = file(for: noteID), FileManager.default.fileExists(atPath: url.path) else { return false }
        return (try? FileManager.default.removeItem(at: url)) != nil
    }

    /// Deletes every saved trace and returns how many were removed.
    @discardableResult
    public func deleteAll() -> Int {
        var removed = 0
        for id in noteIDs() {
            if let url = file(for: id), (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }
}

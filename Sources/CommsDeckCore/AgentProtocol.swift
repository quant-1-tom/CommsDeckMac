//
//  AgentProtocol.swift
//  CommsDeckCore
//
//  RUN-03 — the versioned typed agent protocol.
//
//  A payload is one JSON object. It carries `version` plus `task_id`, `parent_id`,
//  `run_id`, `intent`, `scope`, `status`, `evidence` and `error`. Only
//  `AgentProtocol.currentVersion` is accepted. A missing version, an unknown
//  version, or a payload that does not match this shape is rejected. Negotiation
//  looks at the version before the rest of the object, so a bad version is not
//  reported as a merely invalid body.
//
//  Legacy text still arrives as a delegation tag (`[[subagent: …]]`, `[[close: …]]`)
//  or as a reply whose last line is a result word (PASSED, FAILED, TIMEOUT,
//  CANCELLED). `translateDelegation` (one tag), `translateDelegations` (every tag
//  in a reply, one payload each) and `translateResult` are the compatibility
//  adapter: they call `Subagents.extract` and `ResultWord.parse` and copy the
//  ids and the result word onto a current-version payload. They do not change
//  those parsers. The result word becomes `status`; a legacy word carries no
//  error class.
//
//  RUN-05: a payload may carry `bounds`, the delegation limits it was issued under:
//  `{"max_depth", "max_turns_per_agent", "max_tasks_per_tree", "max_concurrent",
//  "max_feedback_rounds"}`. Every key is required and each is an integer from 1 to
//  its ceiling, so a missing, zero, negative or huge limit (an unbounded one) is
//  rejected. Top-level `depth`, `budget` or `concurrency` keys stay invalid.
//  `DelegationBounds.admit` is the one admission rule; `SubagentHub` applies it to
//  every crew start and follow-up. `DelegationOwnership` keeps an explicit task
//  holder across a pilot switch.
//
//  RUN-04: `error` is null or an object `{"class": …, "detail": …}`. The class is
//  one of `AgentErrorClass` (auth, quota, timeout, parse, provider, child_failure);
//  `detail` is an optional non-empty string. A bare string, an unknown class or an
//  extra key is rejected. Status and class must agree: PASSED, CANCELLED and
//  delegated carry no error, and the timeout class goes only with TIMEOUT, so a
//  cancel is never read as a timeout and an error is never read as success.
//  `AgentErrorClassifier` (beside this file) produces the class from a run.
//
//  The wire format is only `encode` / `decode`, so a caller cannot skip negotiation.
//

import CoreFoundation
import Foundation

/// The version this build speaks, and the two translations from legacy text.
public enum AgentProtocol {
    /// The only payload version `decode` accepts.
    public static let currentVersion = 1

    /// Reads one payload. Missing and unknown versions are rejected before the
    /// other fields are judged.
    public static func decode(_ data: Data) throws -> AgentProtocolMessage {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw AgentProtocolRejection.invalidPayload
        }
        guard let fields = object as? [String: Any] else {
            throw AgentProtocolRejection.invalidPayload
        }
        switch readVersion(fields["version"], keyPresent: fields.keys.contains("version")) {
        case .missing:
            throw AgentProtocolRejection.missingVersion
        case .unknown(let found):
            throw AgentProtocolRejection.unknownVersion(found)
        case .current:
            break
        }
        return try message(from: fields)
    }

    /// Reads one payload from UTF-8 JSON text.
    public static func decode(_ json: String) throws -> AgentProtocolMessage {
        try decode(Data(json.utf8))
    }

    /// Writes one payload. Every field is present; an absent parent or error is null.
    /// `bounds` is written only when the payload carries it.
    public static func encode(_ message: AgentProtocolMessage) throws -> Data {
        var object: [String: Any] = [
            "version": message.version,
            "task_id": message.taskID,
            "parent_id": message.parentID ?? NSNull(),
            "run_id": message.runID,
            "intent": message.intent,
            "scope": message.scope,
            "status": message.status.rawValue,
            "evidence": message.evidence,
            "error": message.error.map(errorObject) ?? NSNull(),
        ]
        if let bounds = message.bounds { object["bounds"] = bounds.wireObject }
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    /// Translates one legacy delegation tag into a current-version payload.
    /// Ids written on their own lines (`Task ID`, `Board task ID`, `Parent ID`,
    /// `Run ID`) win; otherwise `ids` are copied through unchanged. A reply with
    /// more than one tag is refused here; use `translateDelegations` for it.
    public static func translateDelegation(_ text: String, ids: AgentProtocolIdentity) throws -> AgentProtocolMessage {
        let extracted = Subagents.extract(from: text)
        guard extracted.problems.isEmpty, extracted.commands.count == 1 else {
            throw AgentProtocolRejection.untranslatable
        }
        let command = extracted.commands[0]
        let resolved = identity(in: contentLines(text), base: ids)
        guard !resolved.taskID.isEmpty, !resolved.runID.isEmpty else {
            throw AgentProtocolRejection.untranslatable
        }
        let intent = try intent(of: command)
        return AgentProtocolMessage(
            version: currentVersion,
            taskID: resolved.taskID,
            parentID: resolved.parentID,
            runID: resolved.runID,
            intent: intent,
            scope: [PolicyScope.delegation.rawValue],
            status: .delegated,
            evidence: [sentinelLine(in: text, command: command)],
            error: nil
        )
    }

    /// Translates every legacy delegation tag in one reply, one payload per command
    /// `Subagents.extract` returns, in the same order. There is no cap on the count.
    ///
    /// A reply with one tag gives exactly what `translateDelegation` gives. With more
    /// than one tag, id lines outside every tag block (the text `extract` keeps) apply
    /// to all tags, and id lines inside one tag's block apply to that tag only, so a
    /// `Task ID` in one brief cannot overwrite another tag's id. Each tag keeps its
    /// own intent and its own tag line as evidence.
    ///
    /// A reply with no tag, or one that `extract` reports problems for, is untranslatable.
    public static func translateDelegations(_ text: String, ids: AgentProtocolIdentity) throws -> [AgentProtocolMessage] {
        let extracted = Subagents.extract(from: text)
        guard extracted.problems.isEmpty, !extracted.commands.isEmpty else {
            throw AgentProtocolRejection.untranslatable
        }
        if extracted.commands.count == 1 {
            return [try translateDelegation(text, ids: ids)]
        }
        let lines = contentLines(text)
        let shared = identity(in: contentLines(extracted.text), base: ids)
        var cursor = 0
        var messages: [AgentProtocolMessage] = []
        for command in extracted.commands {
            let found = sentinelIndex(in: lines, from: cursor, command: command)
            let evidence = found.map { lines[$0] } ?? sentinelLine(in: "", command: command)
            if let found { cursor = found + 1 }
            let own: [String]
            switch command {
            case .start(_, _, _, let task):
                own = contentLines(task)
            case .message(_, _, let task):
                own = contentLines(task ?? "")
            case .close:
                // `extract` drops a close tag's body, so read it from the reply: the
                // lines after this tag, up to the next tag line.
                own = found.map { blockLines(in: lines, after: $0) } ?? []
            }
            let resolved = identity(in: own, base: shared)
            guard !resolved.taskID.isEmpty, !resolved.runID.isEmpty else {
                throw AgentProtocolRejection.untranslatable
            }
            messages.append(AgentProtocolMessage(
                version: currentVersion,
                taskID: resolved.taskID,
                parentID: resolved.parentID,
                runID: resolved.runID,
                intent: try intent(of: command),
                scope: [PolicyScope.delegation.rawValue],
                status: .delegated,
                evidence: [evidence],
                error: nil
            ))
        }
        return messages
    }

    /// Translates a reply that ends in a legacy result word. The word becomes
    /// `status` and is repeated in `evidence`. `error` stays empty: the word is
    /// the result, not an error class. Ids are kept the same way as a delegation.
    public static func translateResult(_ text: String, ids: AgentProtocolIdentity) throws -> AgentProtocolMessage {
        guard let word = ResultWord.parse(text) else {
            throw AgentProtocolRejection.untranslatable
        }
        let lines = contentLines(text)
        guard lines.last != nil else { throw AgentProtocolRejection.untranslatable }
        let head = Array(lines.dropLast())
        let resolved = identity(in: head, base: ids)
        guard !resolved.taskID.isEmpty, !resolved.runID.isEmpty else {
            throw AgentProtocolRejection.untranslatable
        }
        let body = head.filter { idField($0) == nil }
        return AgentProtocolMessage(
            version: currentVersion,
            taskID: resolved.taskID,
            parentID: resolved.parentID,
            runID: resolved.runID,
            intent: body.isEmpty ? "report" : body.joined(separator: "\n"),
            scope: [],
            status: AgentProtocolStatus(word),
            evidence: body + [word.rawValue],
            error: nil
        )
    }
}

/// Why a payload or a legacy text was refused.
public enum AgentProtocolRejection: Error, Equatable, Sendable {
    /// The object has no `version`, or `version` is null.
    case missingVersion
    /// `version` is present and is not `AgentProtocol.currentVersion`.
    /// The associated value is the token that arrived, for the fixture report.
    case unknownVersion(String)
    /// The version is current, but the object is not a payload of this shape,
    /// or its status and error class disagree.
    case invalidPayload
    /// The text was not one valid delegation tag, or not a reply with a result word,
    /// or it named no task id and no run id.
    case untranslatable
}

/// The ids a payload must keep. Empty `taskID` or `runID` means "not supplied";
/// a legacy id line can still fill it. `parentID` may stay nil.
public struct AgentProtocolIdentity: Equatable, Sendable {
    public var taskID: String
    public var parentID: String?
    public var runID: String

    public init(taskID: String, parentID: String?, runID: String) {
        self.taskID = taskID
        self.parentID = parentID
        self.runID = runID
    }
}

/// One accepted payload. `status` is the result meaning. `error` is the classified
/// runtime or adapter error, or nil.
public struct AgentProtocolMessage: Equatable, Sendable {
    public var version: Int
    public var taskID: String
    public var parentID: String?
    public var runID: String
    public var intent: String
    public var scope: [String]
    public var status: AgentProtocolStatus
    public var evidence: [String]
    public var error: AgentProtocolError?
    /// The delegation limits this payload was issued under, when recorded (RUN-05).
    public var bounds: DelegationBounds?

    public init(
        version: Int = AgentProtocol.currentVersion,
        taskID: String,
        parentID: String? = nil,
        runID: String,
        intent: String,
        scope: [String],
        status: AgentProtocolStatus,
        evidence: [String],
        error: AgentProtocolError? = nil,
        bounds: DelegationBounds? = nil
    ) {
        self.version = version
        self.taskID = taskID
        self.parentID = parentID
        self.runID = runID
        self.intent = intent
        self.scope = scope
        self.status = status
        self.evidence = evidence
        self.error = error
        self.bounds = bounds
    }
}

/// The statuses this version speaks. The four result words keep the legacy spelling
/// so a translation does not rename a result. `delegated` is a tag, not a result.
public enum AgentProtocolStatus: String, Equatable, Sendable, CaseIterable {
    case delegated
    case passed = "PASSED"
    case failed = "FAILED"
    case timeout = "TIMEOUT"
    case cancelled = "CANCELLED"

    /// The status that means the same thing as this result word.
    public init(_ word: ResultWord) {
        switch word {
        case .passed: self = .passed
        case .failed: self = .failed
        case .timeout: self = .timeout
        case .cancelled: self = .cancelled
        }
    }
}

// MARK: - Version negotiation

private enum VersionRead {
    case missing
    case current
    case unknown(String)
}

private func readVersion(_ value: Any?, keyPresent: Bool) -> VersionRead {
    guard keyPresent, let value, !(value is NSNull) else { return .missing }
    if isJSONBoolean(value) {
        return .unknown((value as? NSNumber)?.boolValue == true ? "true" : "false")
    }
    if let number = value as? NSNumber {
        // `Int(exactly:)` returns nil for a fraction, NaN, infinity or a value outside
        // `Int`'s range (1e300, a 20-digit integer), so nothing here can trap.
        // `Int(_:)` on such a Double would crash the process instead of rejecting.
        if let int = Int(exactly: number.doubleValue) {
            if int == AgentProtocol.currentVersion { return .current }
            return .unknown(String(int))
        }
        return .unknown(number.stringValue)
    }
    if let text = value as? String { return .unknown(text) }
    if value is [Any] { return .unknown("array") }
    if value is [String: Any] { return .unknown("object") }
    return .unknown("unreadable")
}

/// JSON `true` / `false` bridge as `NSNumber`. They are not version integers.
private func isJSONBoolean(_ value: Any) -> Bool {
    guard let number = value as? NSNumber else { return false }
    return CFGetTypeID(number) == CFBooleanGetTypeID()
}

// MARK: - Payload shape

private let payloadKeys: Set<String> = [
    "version", "task_id", "parent_id", "run_id", "intent", "scope", "status", "evidence", "error", "bounds",
]

private func message(from fields: [String: Any]) throws -> AgentProtocolMessage {
    guard Set(fields.keys).isSubset(of: payloadKeys) else {
        throw AgentProtocolRejection.invalidPayload
    }
    guard let taskID = requiredText(fields["task_id"]),
          let runID = requiredText(fields["run_id"]),
          let intent = requiredText(fields["intent"]),
          let scope = stringList(fields["scope"]),
          let statusText = fields["status"] as? String,
          let status = AgentProtocolStatus(rawValue: statusText),
          let evidence = stringList(fields["evidence"]),
          let parentID = optionalText(fields, "parent_id"),
          let error = optionalError(fields["error"]),
          let bounds = optionalBounds(fields["bounds"]),
          statusAgrees(status, error) else {
        throw AgentProtocolRejection.invalidPayload
    }
    return AgentProtocolMessage(
        version: AgentProtocol.currentVersion,
        taskID: taskID,
        parentID: parentID,
        runID: runID,
        intent: intent,
        scope: scope,
        status: status,
        evidence: evidence,
        error: error,
        bounds: bounds
    )
}

/// The `bounds` field. Absent and null are both nil. Otherwise every limit must be
/// present and in range; anything else is an unbounded or invalid record.
private func optionalBounds(_ value: Any?) -> DelegationBounds?? {
    guard let value, !(value is NSNull) else { return .some(nil) }
    guard let object = value as? [String: Any],
          Set(object.keys) == DelegationBounds.wireKeys else { return nil }
    func limit(_ key: String) -> Int? {
        guard let raw = object[key], !isJSONBoolean(raw), let number = raw as? NSNumber,
              let int = Int(exactly: number.doubleValue) else { return nil }
        return int
    }
    guard let depth = limit("max_depth"), let turns = limit("max_turns_per_agent"),
          let tasks = limit("max_tasks_per_tree"), let concurrent = limit("max_concurrent"),
          let feedback = limit("max_feedback_rounds"),
          let bounds = DelegationBounds(maxDepth: depth, maxTurnsPerAgent: turns, maxTasksPerTree: tasks,
                                        maxConcurrent: concurrent, maxFeedbackRounds: feedback) else { return nil }
    return .some(bounds)
}

/// A required string field. Missing, null, empty or a non-string is refused.
private func requiredText(_ value: Any?) -> String? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    return text
}

/// An optional string. Absent and null are both nil. A present non-string, or an
/// empty string, is refused (`nil` return from this function means invalid, so the
/// outer optional distinguishes "valid nil" from "invalid").
private func optionalText(_ fields: [String: Any], _ key: String) -> String?? {
    guard fields.keys.contains(key) else { return .some(nil) }
    guard let value = fields[key], !(value is NSNull) else { return .some(nil) }
    guard let text = value as? String, !text.isEmpty else { return nil }
    return .some(text)
}

/// The `error` field. Absent and null are both nil. Otherwise it must be an object
/// with a known `class` and an optional non-empty `detail`, and nothing else.
private func optionalError(_ value: Any?) -> AgentProtocolError?? {
    guard let value, !(value is NSNull) else { return .some(nil) }
    guard let object = value as? [String: Any],
          Set(object.keys).isSubset(of: ["class", "detail"]),
          let name = object["class"] as? String,
          let errorClass = AgentErrorClass(rawValue: name) else { return nil }
    var detail: String?
    if let raw = object["detail"], !(raw is NSNull) {
        guard let text = raw as? String, !text.isEmpty else { return nil }
        detail = text
    }
    return .some(AgentProtocolError(errorClass, detail: detail))
}

/// PASSED, CANCELLED and delegated carry no error. The timeout class goes only
/// with TIMEOUT. FAILED may carry any other class; TIMEOUT may carry none.
private func statusAgrees(_ status: AgentProtocolStatus, _ error: AgentProtocolError?) -> Bool {
    switch status {
    case .passed, .cancelled, .delegated: return error == nil
    case .timeout: return error == nil || error?.errorClass == .timeout
    case .failed: return error?.errorClass != .timeout
    }
}

private func errorObject(_ error: AgentProtocolError) -> [String: Any] {
    var object: [String: Any] = ["class": error.errorClass.rawValue]
    if let detail = error.detail { object["detail"] = detail }
    return object
}

/// A JSON array of non-empty strings. An empty array is allowed.
private func stringList(_ value: Any?) -> [String]? {
    if let strings = value as? [String] {
        return strings.allSatisfy { !$0.isEmpty } ? strings : nil
    }
    guard let items = value as? [Any] else { return nil }
    var strings: [String] = []
    for item in items {
        guard let text = item as? String, !text.isEmpty else { return nil }
        strings.append(text)
    }
    return strings
}

// MARK: - Legacy text

private func contentLines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
}

/// An id line is `Key: value` on its own, with a single token as the value.
/// Prose that merely mentions an id ("Board task ID: RUN-03. The app…") is left alone.
private func idField(_ line: String) -> (key: String, value: String)? {
    let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let key = parts[0].trimmingCharacters(in: .whitespaces).lowercased()
    switch key {
    case "task id", "board task id", "parent id", "run id":
        break
    default:
        return nil
    }
    let value = parts[1].trimmingCharacters(in: .whitespaces)
    guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { return nil }
    return (key, value)
}

/// Task-id line, then board-task-id line, then the supplied id. Parent and run
/// lines replace the supplied id. Nothing is lowercased or trimmed beyond the line.
private func identity(in lines: [String], base: AgentProtocolIdentity) -> AgentProtocolIdentity {
    var explicitTask: String?
    var boardTask: String?
    var parentID = base.parentID.flatMap { $0.isEmpty ? nil : $0 }
    var runID = base.runID.isEmpty ? nil : base.runID
    for line in lines {
        guard let field = idField(line) else { continue }
        switch field.key {
        case "task id": explicitTask = field.value
        case "board task id": boardTask = field.value
        case "parent id": parentID = field.value
        case "run id": runID = field.value
        default: break
        }
    }
    let taskID = explicitTask ?? boardTask ?? (base.taskID.isEmpty ? nil : base.taskID) ?? ""
    return AgentProtocolIdentity(taskID: taskID, parentID: parentID, runID: runID ?? "")
}

private func prose(in text: String) -> String {
    contentLines(text).filter { idField($0) == nil }.joined(separator: "\n")
}

private func intent(of command: SubagentCommand) throws -> String {
    switch command {
    case .start(_, _, _, let task):
        let body = prose(in: task)
        guard !body.isEmpty else { throw AgentProtocolRejection.untranslatable }
        return body
    case .message(_, _, let task):
        guard let task else { throw AgentProtocolRejection.untranslatable }
        let body = prose(in: task)
        guard !body.isEmpty else { throw AgentProtocolRejection.untranslatable }
        return body
    case .close(let name):
        return "close \(name)"
    }
}

private func sentinelNeedles(_ command: SubagentCommand) -> [String] {
    switch command {
    case .start(let target, let name, _, _):
        return ["subagent:", target] + (name.map { [$0] } ?? [])
    case .message(let name, _, _):
        return ["subagent:", name]
    case .close(let name):
        return ["close:", name]
    }
}

private func isTagLine(_ line: String) -> Bool {
    line.hasPrefix("[[") && line.contains("]]")
}

private func matchesSentinel(_ line: String, _ needles: [String]) -> Bool {
    let folded = line.lowercased()
    guard isTagLine(folded) else { return false }
    return needles.allSatisfy { folded.contains($0.lowercased()) }
}

/// The first line at or after `start` that is this command's tag line.
private func sentinelIndex(in lines: [String], from start: Int, command: SubagentCommand) -> Int? {
    guard start < lines.count else { return nil }
    let needles = sentinelNeedles(command)
    return lines[start...].firstIndex { matchesSentinel($0, needles) }
}

/// The lines after the tag line at `index`, up to the next tag line.
private func blockLines(in lines: [String], after index: Int) -> [String] {
    var block: [String] = []
    for line in lines[(index + 1)...] {
        if isTagLine(line) { break }
        block.append(line)
    }
    return block
}

private func sentinelLine(in text: String, command: SubagentCommand) -> String {
    let lines = contentLines(text)
    if let index = sentinelIndex(in: lines, from: 0, command: command) {
        return lines[index]
    }
    switch command {
    case .start(let target, let name, _, _):
        if let name { return "[[subagent: \(target) as \(name)]]" }
        return "[[subagent: \(target)]]"
    case .message(let name, _, _):
        return "[[subagent: \(name)]]"
    case .close(let name):
        return "[[close: \(name)]]"
    }
}

// MARK: - Delegation bounds (RUN-05)

/// The limits a crew start or follow-up is admitted under. Every limit is finite and
/// at least 1: the failable initialiser refuses zero, negative and over-ceiling values,
/// so an unbounded record cannot be built or decoded.
public struct DelegationBounds: Equatable, Sendable {
    /// Deepest level a new agent may sit at: 1 is an orbital, 2 a suborbital.
    public let maxDepth: Int
    /// Turn budget: most turns one agent may run (start, follow-ups and wakes).
    public let maxTurnsPerAgent: Int
    /// Task budget: most turns one orbital tree may run, the orbital's plus its suborbitals'.
    public let maxTasksPerTree: Int
    /// Most crew agents working at once.
    public let maxConcurrent: Int
    /// Most consecutive wakes by suborbital results, with no pilot task in between,
    /// after which the orbital may not start or follow up a suborbital again.
    public let maxFeedbackRounds: Int

    /// Hard ceilings. A larger value is treated as unbounded and refused.
    public static let ceilings = (depth: 2, turns: 500, tasks: 1_000, concurrent: 71, feedback: 50)

    /// The limits used when the owner has configured none. Concurrency matches the
    /// default crew budget (6 orbitals and 9 suborbitals).
    public static let standard = DelegationBounds(maxDepth: 2, maxTurnsPerAgent: 50, maxTasksPerTree: 100,
                                                  maxConcurrent: 15, maxFeedbackRounds: 8)!

    static let wireKeys: Set<String> = [
        "max_depth", "max_turns_per_agent", "max_tasks_per_tree", "max_concurrent", "max_feedback_rounds",
    ]

    public init?(maxDepth: Int, maxTurnsPerAgent: Int, maxTasksPerTree: Int, maxConcurrent: Int, maxFeedbackRounds: Int) {
        let c = Self.ceilings
        guard (1...c.depth).contains(maxDepth), (1...c.turns).contains(maxTurnsPerAgent),
              (1...c.tasks).contains(maxTasksPerTree), (1...c.concurrent).contains(maxConcurrent),
              (1...c.feedback).contains(maxFeedbackRounds) else { return nil }
        self.maxDepth = maxDepth
        self.maxTurnsPerAgent = maxTurnsPerAgent
        self.maxTasksPerTree = maxTasksPerTree
        self.maxConcurrent = maxConcurrent
        self.maxFeedbackRounds = maxFeedbackRounds
    }

    var wireObject: [String: Int] {
        ["max_depth": maxDepth, "max_turns_per_agent": maxTurnsPerAgent, "max_tasks_per_tree": maxTasksPerTree,
         "max_concurrent": maxConcurrent, "max_feedback_rounds": maxFeedbackRounds]
    }

    /// The one admission rule. Nil admits; otherwise the first limit the step would pass.
    public func admit(_ step: DelegationStep, usage: DelegationUsage) -> DelegationRefusal? {
        if usage.callerFeedbackRounds >= maxFeedbackRounds {
            return .feedback(rounds: usage.callerFeedbackRounds, limit: maxFeedbackRounds)
        }
        switch step {
        case .start(let level):
            if level > maxDepth { return .depth(level: level, limit: maxDepth) }
        case .followUp:
            if usage.agentTurns >= maxTurnsPerAgent { return .turnBudget(used: usage.agentTurns, limit: maxTurnsPerAgent) }
        }
        // An orbital's child reports back by waking it, which is one more orbital turn.
        if usage.callerTurns >= maxTurnsPerAgent { return .turnBudget(used: usage.callerTurns, limit: maxTurnsPerAgent) }
        if usage.treeTasks >= maxTasksPerTree { return .taskBudget(used: usage.treeTasks, limit: maxTasksPerTree) }
        if usage.working >= maxConcurrent { return .concurrency(working: usage.working, limit: maxConcurrent) }
        return nil
    }
}

/// What is being admitted.
public enum DelegationStep: Equatable, Sendable {
    /// A new agent at `level` (1 orbital, 2 suborbital).
    case start(level: Int)
    /// More work for an existing agent.
    case followUp
}

/// The counts a step is judged against, read from the crew just before it.
public struct DelegationUsage: Equatable, Sendable {
    /// Turns the target agent has run or is running (0 for a start).
    public var agentTurns: Int
    /// Turns the calling orbital has run, including the one it is in (0 for the pilot).
    public var callerTurns: Int
    /// Turns run in the tree the step adds to (0 for a pilot start: a new tree).
    public var treeTasks: Int
    /// Crew agents working now.
    public var working: Int
    /// Consecutive wakes the calling orbital is in, counting this turn (0 for the pilot).
    public var callerFeedbackRounds: Int

    public init(agentTurns: Int = 0, callerTurns: Int = 0, treeTasks: Int = 0, working: Int = 0, callerFeedbackRounds: Int = 0) {
        self.agentTurns = agentTurns
        self.callerTurns = callerTurns
        self.treeTasks = treeTasks
        self.working = working
        self.callerFeedbackRounds = callerFeedbackRounds
    }
}

/// Why a step was refused. `message` is what the caller is told.
public enum DelegationRefusal: Equatable, Sendable {
    case depth(level: Int, limit: Int)
    case turnBudget(used: Int, limit: Int)
    case taskBudget(used: Int, limit: Int)
    case concurrency(working: Int, limit: Int)
    case feedback(rounds: Int, limit: Int)

    public var message: String {
        switch self {
        case .depth(let level, let limit):
            return "Not started: level \(level) is deeper than the crew allows (\(limit))."
        case .turnBudget(let used, let limit):
            return "Not started: the turn budget is spent (\(used) of \(limit) turns)."
        case .taskBudget(let used, let limit):
            return "Not started: this orbital's task budget is spent (\(used) of \(limit) tasks)."
        case .concurrency(let working, let limit):
            return "Not started: \(working) agents are working and the most at once is \(limit). Wait for one to finish."
        case .feedback(let rounds, let limit):
            return "Not started: this orbital has been woken by its suborbitals \(rounds) times in a row (the most is \(limit)). Report to the pilot instead."
        }
    }
}

/// Task ownership across a pilot switch.
public enum DelegationOwnership {
    /// The board after the pilot changes. A task that already has a holder keeps it,
    /// whoever that is (the owner, a seat, the outgoing pilot's seat, or the pilot role).
    /// Only a task with no holder is given to the pilot role, which follows the switch.
    public static func afterPilotSwitch(_ tasks: [CommsTask]) -> [CommsTask] {
        tasks.map { task in
            guard task.holder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return task }
            var adopted = task
            adopted.holder = Seats.pilot
            return adopted
        }
    }

    /// The holders that changed between two boards, by task id. Empty when every
    /// explicitly held task kept its holder.
    public static func droppedHolders(before: [CommsTask], after: [CommsTask]) -> [String] {
        let now = Dictionary(after.map { ($0.id, $0.holder) }, uniquingKeysWith: { first, _ in first })
        return before.compactMap { task in
            let held = task.holder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !held.isEmpty, let current = now[task.id], current != task.holder else { return nil }
            return task.id
        }
    }
}

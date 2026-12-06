//
//  AgentErrorClassifier.swift
//  CommsDeckCore
//
//  RUN-04 — sorts what a runtime or adapter saw at the end of a turn into one
//  outcome: verified success, an agent-reported failure, cancellation, one of six
//  error classes (auth, quota, timeout, parse, provider, child failure), or
//  unknown.
//
//  Rules that the self-checks hold:
//  - Only `.passed` is verified success. It needs a known zero exit, a clean
//    stream (when one was read), a PASSED last line and no failed or silent child.
//    Anything else, including an empty reply or a missing exit status, is not success.
//  - Cancellation is not an error class and is never folded into timeout. A runner
//    cancel wins over every other signal, including timeout text.
//  - The legacy result words stay statuses (`AgentProtocolStatus`); this file only
//    adds the error class beside them on the payload's `error` field.
//  - Reply text is not searched for error words: a reply may talk about quotas.
//    Only stderr and stream error events are, and only when the run failed.
//
//  It does not record depth, turn budget or concurrency, and it does not change
//  `CLIErrorText`; it uses `CLIErrorText.reason` for the detail line.
//

import Foundation

/// The six error classes the protocol's `error` field may carry.
public enum AgentErrorClass: String, Equatable, Sendable, CaseIterable {
    /// Not signed in, an expired or rejected key, or a 401/403.
    case auth
    /// A usage limit, rate limit, 429 or exhausted credits.
    case quota
    /// The runner's time limit, or a provider deadline.
    case timeout
    /// Output the adapter could not read: a malformed or truncated stream.
    case parse
    /// The CLI or provider failed for another reason: overload, 5xx, a lost session.
    case provider
    /// A suborbital this turn started failed, timed out or gave no result word.
    case childFailure = "child_failure"
}

/// The classified error on a payload: a class and an optional one-line detail.
public struct AgentProtocolError: Equatable, Sendable {
    public var errorClass: AgentErrorClass
    public var detail: String?

    public init(_ errorClass: AgentErrorClass, detail: String? = nil) {
        self.errorClass = errorClass
        self.detail = detail.flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// What a runtime or adapter observed for one turn.
public struct AgentRunEvidence: Equatable, Sendable {
    /// The final reply text (the agent's last message).
    public var reply: String
    /// The CLI's stderr.
    public var stderr: String
    /// The process exit status. Nil when the runner never saw the process exit.
    public var exitStatus: Int32?
    /// The runner's own word when it stopped the turn (TIMEOUT or CANCELLED).
    public var runner: ResultWord?
    /// Raw JSON-lines stdout, for streaming adapters. Empty when not streamed.
    public var streamLines: [String]
    /// Whether the adapter saw its stream's terminal event. Defaults to true, so a
    /// non-streaming run leaves it alone. An explicit false is always a parse fault,
    /// even when no stream lines were captured.
    public var streamEnded: Bool
    /// The result word of each suborbital this turn started; nil for one that gave none.
    public var childResults: [ResultWord?]

    public init(
        reply: String,
        stderr: String = "",
        exitStatus: Int32?,
        runner: ResultWord? = nil,
        streamLines: [String] = [],
        streamEnded: Bool = true,
        childResults: [ResultWord?] = []
    ) {
        self.reply = reply
        self.stderr = stderr
        self.exitStatus = exitStatus
        self.runner = runner
        self.streamLines = streamLines
        self.streamEnded = streamEnded
        self.childResults = childResults
    }
}

/// One classified turn.
public enum AgentOutcome: Equatable, Sendable {
    /// Verified success. The only outcome that counts as PASSED.
    case passed
    /// The agent ended FAILED and the runtime saw no fault of its own.
    case reportedFailure
    /// Stopped by the owner or pilot. Not an error, not a timeout.
    case cancelled
    /// A runtime or adapter fault.
    case failure(AgentProtocolError)
    /// Not enough evidence to say: no exit status, or no result word. Never success.
    case unknown

    public var isVerifiedSuccess: Bool { self == .passed }

    /// The status this outcome is written with. Unknown is FAILED, never PASSED.
    public var status: AgentProtocolStatus {
        switch self {
        case .passed: return .passed
        case .cancelled: return .cancelled
        case .failure(let error) where error.errorClass == .timeout: return .timeout
        case .reportedFailure, .failure, .unknown: return .failed
        }
    }

    public var error: AgentProtocolError? {
        if case .failure(let error) = self { return error }
        return nil
    }
}

public enum AgentErrorClassifier {

    public static func classify(_ run: AgentRunEvidence) -> AgentOutcome {
        // The runner's own stop wins, and a cancel is never a timeout.
        switch run.runner {
        case .cancelled?: return .cancelled
        case .timeout?: return .failure(AgentProtocolError(.timeout, detail: "the runner's time limit"))
        default: break
        }

        let errorEvents = run.streamLines.filter(isErrorEvent)
        let exitFailed = run.exitStatus.map { $0 != 0 } ?? false
        if exitFailed || !errorEvents.isEmpty {
            let faultText = ([TerminalText.stripANSI(run.stderr)] + errorEvents).joined(separator: "\n")
            let detail = CLIErrorText.reason(in: faultText)
            if matches(faultText, cancelPatterns) { return .cancelled }
            if let found = textClass(faultText) {
                return .failure(AgentProtocolError(found, detail: detail))
            }
            // A failed run with nothing to read is unknown, not a guessed class.
            guard let detail else { return .unknown }
            return .failure(AgentProtocolError(.provider, detail: detail))
        }

        // No exit status means the runner cannot vouch for the turn.
        guard run.exitStatus != nil else { return .unknown }

        // A malformed line is the more specific fault, so it is reported first.
        if let bad = run.streamLines.first(where: { !isJSONObjectLine($0) }) {
            return .failure(AgentProtocolError(.parse, detail: "unreadable stream line: \(bad.prefix(80))"))
        }
        // An explicit unfinished stream is never success, even with no lines captured.
        if !run.streamEnded {
            return .failure(AgentProtocolError(.parse, detail: "the stream ended before its result event"))
        }

        let failedChildren = run.childResults.filter { $0 == nil || $0 == .failed || $0 == .timeout }
        switch ResultWord.parse(run.reply) {
        case nil:
            return .unknown
        case .passed?:
            if !failedChildren.isEmpty { return childFailure(failedChildren) }
            return .passed
        case .failed?:
            if !failedChildren.isEmpty { return childFailure(failedChildren) }
            return .reportedFailure
        case .timeout?:
            return .failure(AgentProtocolError(.timeout, detail: "the agent reported TIMEOUT"))
        case .cancelled?:
            return .cancelled
        }
    }

    // MARK: - Text

    private static func childFailure(_ children: [ResultWord?]) -> AgentOutcome {
        let words = children.map { $0?.rawValue ?? "no result" }.joined(separator: ", ")
        return .failure(AgentProtocolError(.childFailure, detail: "suborbital: \(words)"))
    }

    /// Order matters: a 401 inside a rate-limit page is still auth, and a quota
    /// message that mentions a retry deadline is still quota.
    private static func textClass(_ text: String) -> AgentErrorClass? {
        if matches(text, authPatterns) { return .auth }
        if matches(text, quotaPatterns) { return .quota }
        if matches(text, timeoutPatterns) { return .timeout }
        if matches(text, parsePatterns) { return .parse }
        if matches(text, providerPatterns) { return .provider }
        return nil
    }

    private static let cancelPatterns = [
        #"\bcancel+ed by (the )?user\b"#, #"\binterrupted by (the )?user\b"#, #"\baborted by (the )?user\b"#,
        #"\bturn was cancel+ed\b"#,
    ]
    private static let authPatterns = [
        #"\bnot (signed|logged) in\b"#, #"\bauthentication[_ ](error|failed|required)\b"#,
        #"\bunauthori[sz]ed\b"#, #"\binvalid[_ ](api[_ ]?key|x-api-key|token|credentials)\b"#,
        #"\b(api key|token|credentials?|session token) (has )?(expired|revoked|is invalid)\b"#,
        #"\b(please|run) [a-z]+ login\b"#, #"\b(http |status |code )?401\b"#, #"\bpermission_error\b"#,
        #"\b403 forbidden\b"#,
    ]
    private static let quotaPatterns = [
        #"\bquota\b"#, #"\brate[_ ]?limit"#, #"\b(http |status |code )?429\b"#,
        #"\busage limit\b"#, #"\btoo many requests\b"#, #"\binsufficient[_ ](credits|quota|balance|funds)\b"#,
        #"\bcredit balance is too low\b"#, #"\bbilling\b"#,
    ]
    private static let timeoutPatterns = [
        #"\btimed out\b"#, #"\btime ?out\b"#, #"\bdeadline exceeded\b"#, #"\bso the turn was stopped\.?"#,
    ]
    private static let parsePatterns = [
        #"\b(failed|unable) to (parse|decode)\b"#, #"\binvalid json\b"#, #"\bunexpected (token|end of (json|input))\b"#,
        #"\bmalformed\b"#,
    ]
    private static let providerPatterns = [
        #"\boverloaded"#, #"\b(internal server error|service unavailable|bad gateway)\b"#,
        #"\b5\d\d\b"#, #"\bapi_error\b"#, #"\bno (conversation|session) found\b"#,
        #"\b(could not|failed to|cannot) resume\b"#, #"\bconnection (reset|refused|closed)\b"#,
    ]

    private static func matches(_ text: String, _ patterns: [String]) -> Bool {
        patterns.contains {
            text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    // MARK: - Stream

    private static func jsonObject(_ line: String) -> [String: Any]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func isJSONObjectLine(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty || jsonObject(line) != nil
    }

    /// A stream event that reports a failure: `"type"` naming an error, a
    /// non-null top-level `"error"`, or `"is_error": true`.
    private static func isErrorEvent(_ line: String) -> Bool {
        guard let object = jsonObject(line) else { return false }
        if let type = object["type"] as? String, type.lowercased().contains("error") { return true }
        if let flag = object["is_error"] as? Bool, flag { return true }
        if let error = object["error"], !(error is NSNull) { return true }
        return false
    }
}

extension AgentProtocol {
    /// Writes a classified turn as a current-version payload. The status comes
    /// from the outcome, so an unknown outcome is FAILED and never PASSED.
    public static func translateOutcome(
        _ outcome: AgentOutcome,
        ids: AgentProtocolIdentity,
        intent: String = "report",
        evidence: [String] = []
    ) throws -> AgentProtocolMessage {
        guard !ids.taskID.isEmpty, !ids.runID.isEmpty else { throw AgentProtocolRejection.untranslatable }
        let marker: [String] = outcome == .unknown ? ["unknown outcome"] : []
        return AgentProtocolMessage(
            version: currentVersion,
            taskID: ids.taskID,
            parentID: ids.parentID.flatMap { $0.isEmpty ? nil : $0 },
            runID: ids.runID,
            intent: intent.isEmpty ? "report" : intent,
            scope: [],
            status: outcome.status,
            evidence: evidence.filter { !$0.isEmpty } + marker + [outcome.status.rawValue],
            error: outcome.error
        )
    }

    /// True only for a PASSED payload with no error class.
    public static func isVerifiedSuccess(_ message: AgentProtocolMessage) -> Bool {
        message.status == .passed && message.error == nil
    }
}

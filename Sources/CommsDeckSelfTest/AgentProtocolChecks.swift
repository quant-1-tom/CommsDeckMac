//
//  AgentProtocolChecks.swift
//  CommsDeckSelfTest
//
//  RUN-03 fixtures for the versioned typed agent protocol. They reject a missing
//  version, an unknown version and an invalid payload; they accept the current
//  version; and they translate one legacy delegation tag and one legacy result
//  word, checking that ids and result meaning survive. No model calls.
//
//  RUN-04 fixtures: the `error` field carries one of six classes, and the
//  classifier sorts auth, quota, timeout, parse, provider and child-failure runs
//  (including streaming, resume and cancellation samples). Cancellation stays
//  apart from timeout, and an unknown or empty outcome is never success.
//

import CommsDeckCore
import Foundation

private let runIDs = AgentProtocolIdentity(taskID: "RUN-03", parentID: "pilot", runID: "run-7")

private let currentPayload = """
{"version":1,"task_id":"RUN-03","parent_id":"pilot","run_id":"run-7","intent":"Review the parser.","scope":["agent.delegate"],"status":"delegated","evidence":["[[subagent: codex as Audit]]"],"error":null}
"""

private let minimalPayload = """
{"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":["agent.delegate"],"status":"delegated","evidence":["[[subagent: codex as Audit]]"]}
"""

private func expectRejection(_ json: String, _ expected: AgentProtocolRejection, _ name: String) throws {
    try expectThrows(expected, name) {
        _ = try AgentProtocol.decode(json)
    }
}

let agentProtocolChecks: [Check] = [
    Check(name: "agent protocol: a missing version is rejected") {
        try expectRejection("{}", .missingVersion, "an empty object has no version")
        try expectRejection(
            """
            {"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]}
            """,
            .missingVersion,
            "a payload with every other field still needs a version")
        try expectRejection(
            """
            {"version":null,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]}
            """,
            .missingVersion,
            "a null version is missing")
    },

    Check(name: "agent protocol: an unknown version is rejected") {
        let body = """
        "task_id":"RUN-03","parent_id":"pilot","run_id":"run-7","intent":"Review the parser.","scope":["agent.delegate"],"status":"delegated","evidence":["tag"],"error":null
        """
        try expectRejection("{\"version\":2,\(body)}", .unknownVersion("2"), "version 2")
        try expectRejection("{\"version\":0,\(body)}", .unknownVersion("0"), "version 0")
        try expectRejection("{\"version\":-1,\(body)}", .unknownVersion("-1"), "a negative version")
        try expectRejection("{\"version\":\"1\",\(body)}", .unknownVersion("1"), "a version string is not the integer")
        try expectRejection("{\"version\":true,\(body)}", .unknownVersion("true"), "a boolean is not a version")
        try expectRejection("{\"version\":1.5,\(body)}", .unknownVersion("1.5"), "a fractional version")
        try expectRejection("{\"version\":2.0,\(body)}", .unknownVersion("2"), "a whole-number 2.0 is still version 2")
        // The version is judged first, even when the rest of the object is also unusable.
        try expectRejection("{\"version\":2}", .unknownVersion("2"), "an unknown version wins over a short body")
    },

    // Before the fix, readVersion called Int(_:) on these Doubles and trapped,
    // killing the whole self-test process instead of rejecting the payload.
    Check(name: "agent protocol: an out-of-range numeric version is rejected, not a crash") {
        let body = """
        "task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]
        """
        let huge = [
            "1e300", "-1e300", "1.7976931348623157e308",
            "9223372036854775807", "9223372036854775808", "-9223372036854775809",
            "18446744073709551617", "100000000000000000000000000000",
        ]
        for token in huge {
            do {
                _ = try AgentProtocol.decode("{\"version\":\(token),\(body)}")
                throw CheckFailure(message: "version \(token) was accepted")
            } catch AgentProtocolRejection.unknownVersion {
                // rejected as an unknown version, as required
            } catch let failure as CheckFailure {
                throw failure
            } catch {
                throw CheckFailure(message: "version \(token) threw \(error), not unknownVersion")
            }
        }
        try expectEqual(
            try AgentProtocol.decode("{\"version\":1.0,\(body)}").version,
            AgentProtocol.currentVersion, "JSON 1.0 is still version 1")
        try expectEqual(
            try AgentProtocol.decode("{\"version\":1,\(body)}").version,
            AgentProtocol.currentVersion, "version 1 still decodes")
    },

    Check(name: "agent protocol: the current version is accepted") {
        let full = try AgentProtocol.decode(currentPayload)
        try expectEqual(full.version, AgentProtocol.currentVersion, "version")
        try expectEqual(full.taskID, "RUN-03", "task_id")
        try expectEqual(full.parentID, "pilot", "parent_id")
        try expectEqual(full.runID, "run-7", "run_id")
        try expectEqual(full.intent, "Review the parser.", "intent")
        try expectEqual(full.scope, ["agent.delegate"], "scope")
        try expectEqual(full.status, AgentProtocolStatus.delegated, "status")
        try expectEqual(full.evidence, ["[[subagent: codex as Audit]]"], "evidence")
        try expectEqual(full.error, nil, "a null error")

        let minimal = try AgentProtocol.decode(minimalPayload)
        try expectEqual(minimal.parentID, nil, "an omitted parent is none")
        try expectEqual(minimal.error, nil, "an omitted error is none")
        try expectEqual(minimal.version, AgentProtocol.currentVersion, "the minimal payload is current")

        let noted = try AgentProtocol.decode(
            """
            {"version":1,"task_id":"RUN-03","parent_id":null,"run_id":"run-7","intent":"Review the parser.","scope":[],"status":"FAILED","evidence":["FAILED"],"error":{"class":"provider","detail":"disk full"}}
            """)
        try expectEqual(noted.status, .failed, "FAILED is a status")
        try expectEqual(noted.error, AgentProtocolError(.provider, detail: "disk full"), "the error class and detail are kept")
        try expectEqual(noted.scope, [], "an empty scope list is valid")
        try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(noted)), noted, "an error class round-trips")

        let wire = String(decoding: try AgentProtocol.encode(full), as: UTF8.self)
        for key in ["version", "task_id", "parent_id", "run_id", "intent", "scope", "status", "evidence", "error"] {
            try expect(wire.contains("\"\(key)\""), "the wire format names \(key)")
        }
        try expectEqual(try AgentProtocol.decode(wire), full, "a current payload round-trips")
    },

    Check(name: "agent protocol: an invalid payload is rejected") {
        try expectRejection("", .invalidPayload, "empty input")
        try expectRejection("not json", .invalidPayload, "text that is not JSON")
        try expectRejection("[1,2,3]", .invalidPayload, "a JSON array")
        try expectRejection("{\"version\":1}", .invalidPayload, "a version with no fields")
        try expectRejection(
            """
            {"version":1,"run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]}
            """,
            .invalidPayload,
            "a missing task_id")
        try expectRejection(
            """
            {"version":1,"task_id":"","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]}
            """,
            .invalidPayload,
            "an empty task_id")
        try expectRejection(
            """
            {"version":1,"task_id":1,"run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[]}
            """,
            .invalidPayload,
            "a numeric task_id")
        try expectRejection(
            """
            {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":"agent.delegate","status":"delegated","evidence":[]}
            """,
            .invalidPayload,
            "scope must be an array")
        try expectRejection(
            """
            {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[""],"status":"delegated","evidence":[]}
            """,
            .invalidPayload,
            "an empty scope entry")
        try expectRejection(
            """
            {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":"tag"}
            """,
            .invalidPayload,
            "evidence must be an array")
        // These names are not statuses of this protocol, and they are not error classes.
        for status in ["auth", "quota", "timeout", "parse", "provider", "child-failure", "passed"] {
            try expectRejection(
                """
                {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"\(status)","evidence":[]}
                """,
                .invalidPayload,
                "status \(status) is not a payload status")
        }
        let errorBody = """
        "version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"evidence":[]
        """
        let badErrors: [(String, String, String)] = [
            ("FAILED", "\"disk full\"", "a bare string error has no class"),
            ("FAILED", "{\"class\":\"oops\"}", "an unknown error class"),
            ("FAILED", "{\"class\":\"child-failure\"}", "child failure is spelled child_failure"),
            ("FAILED", "{\"detail\":\"x\"}", "an error object needs a class"),
            ("FAILED", "{\"class\":\"auth\",\"depth\":1}", "an error object has only class and detail"),
            ("FAILED", "{\"class\":\"auth\",\"detail\":\"\"}", "an empty detail"),
            ("PASSED", "{\"class\":\"provider\"}", "PASSED with an error class is not success"),
            ("delegated", "{\"class\":\"auth\"}", "a delegation carries no error"),
            ("CANCELLED", "{\"class\":\"timeout\"}", "a cancel is not a timeout"),
            ("FAILED", "{\"class\":\"timeout\"}", "the timeout class goes with TIMEOUT"),
            ("TIMEOUT", "{\"class\":\"quota\"}", "TIMEOUT carries only the timeout class"),
        ]
        for (status, error, name) in badErrors {
            try expectRejection("{\(errorBody),\"status\":\"\(status)\",\"error\":\(error)}", .invalidPayload, name)
        }
        try expectRejection(
            """
            {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[],"depth":1}
            """,
            .invalidPayload,
            "depth is not a field of this protocol")
        try expectRejection(
            """
            {"version":1,"task_id":"RUN-03","run_id":"run-7","intent":"Review the parser.","scope":[],"status":"delegated","evidence":[],"budget":2,"concurrency":3}
            """,
            .invalidPayload,
            "budget and concurrency are not fields of this protocol")
    },

    Check(name: "agent protocol: a legacy delegation tag translates with its ids") {
        let named = """
        [[subagent: codex as Audit]]
        Review the parser.
        """
        let copied = try AgentProtocol.translateDelegation(named, ids: runIDs)
        try expectEqual(copied.version, AgentProtocol.currentVersion, "translation speaks the current version")
        try expectEqual(copied.taskID, "RUN-03", "supplied task id")
        try expectEqual(copied.parentID, "pilot", "supplied parent id")
        try expectEqual(copied.runID, "run-7", "supplied run id")
        try expectEqual(copied.intent, "Review the parser.", "the task is the intent")
        try expectEqual(copied.scope, [PolicyScope.delegation.rawValue], "delegation scope")
        try expectEqual(copied.status, .delegated, "a tag is a delegation, not a result")
        try expectEqual(copied.evidence, ["[[subagent: codex as Audit]]"], "the tag is the evidence")
        try expectEqual(copied.error, nil, "a tag carries no error")
        try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(copied)), copied, "the translation is a valid payload")

        let written = """
        [[subagent: codex as Audit]]
        Board task ID: BOARD-1
        Task ID: RUN-03
        Parent ID: sub:Audit
        Run ID: run-7
        Review the parser.
        """
        let preserved = try AgentProtocol.translateDelegation(
            written, ids: AgentProtocolIdentity(taskID: "WRONG", parentID: "nope", runID: "nope"))
        try expectEqual(preserved.taskID, "RUN-03", "the Task ID line wins over the board line and the supplied id")
        try expectEqual(preserved.parentID, "sub:Audit", "the parent id is copied with its colon")
        try expectEqual(preserved.runID, "run-7", "the run id line wins")
        try expectEqual(preserved.intent, "Review the parser.", "id lines are not part of the intent")

        let boardOnly = """
        [[subagent: codex as Audit]]
        Board task ID: RUN-03
        Review the parser.
        """
        let fromBoard = try AgentProtocol.translateDelegation(
            boardOnly, ids: AgentProtocolIdentity(taskID: "", parentID: "pilot", runID: "run-7"))
        try expectEqual(fromBoard.taskID, "RUN-03", "a board task id line supplies the task id")

        let followUp = """
        [[subagent: Audit]]
        Keep going.
        """
        let followed = try AgentProtocol.translateDelegation(followUp, ids: runIDs)
        try expectEqual(followed.intent, "Keep going.", "a follow-up tag")
        try expectEqual(followed.evidence, ["[[subagent: Audit]]"], "the follow-up tag")
        try expectEqual(followed.taskID, runIDs.taskID, "follow-up task id")
        try expectEqual(followed.parentID, runIDs.parentID, "follow-up parent id")
        try expectEqual(followed.runID, runIDs.runID, "follow-up run id")

        let close = """
        [[close: Audit]]
        Task ID: RUN-03
        Parent ID: pilot
        Run ID: run-7
        """
        let closed = try AgentProtocol.translateDelegation(
            close, ids: AgentProtocolIdentity(taskID: "", parentID: nil, runID: ""))
        try expectEqual(closed.intent, "close Audit", "a close tag")
        try expectEqual(closed.taskID, "RUN-03", "close task id")
        try expectEqual(closed.parentID, "pilot", "close parent id")
        try expectEqual(closed.runID, "run-7", "close run id")
        try expectEqual(closed.status, .delegated, "close is still a delegation")

        let fenced = """
        ```
        [[subagent: codex as Audit]]
        Review the parser.
        ```
        """
        try expectThrows(AgentProtocolRejection.untranslatable, "a tag inside a code fence is not a delegation") {
            _ = try AgentProtocol.translateDelegation(fenced, ids: runIDs)
        }
    },

    Check(name: "agent protocol: every legacy tag in one reply translates in order") {
        let two = """
        Task ID: SHARED-1
        [[subagent: codex as Audit]]
        Task ID: RUN-03
        Review the parser.
        [[subagent: grok as Lint]]
        Lint the checks.
        """
        let pair = try AgentProtocol.translateDelegations(two, ids: runIDs)
        try expectEqual(pair.count, 2, "two tags give two payloads")
        try expectEqual(pair.map(\.intent), ["Review the parser.", "Lint the checks."], "each tag keeps its own intent, in order")
        try expectEqual(pair.map(\.evidence), [["[[subagent: codex as Audit]]"], ["[[subagent: grok as Lint]]"]], "each tag is its own evidence")
        try expectEqual(pair[0].taskID, "RUN-03", "the Task ID line in the first brief applies to the first tag")
        try expectEqual(pair[1].taskID, "SHARED-1", "the first brief's Task ID does not overwrite the second tag")
        for message in pair {
            try expectEqual(message.runID, "run-7", "supplied run id")
            try expectEqual(message.parentID, "pilot", "supplied parent id")
            try expectEqual(message.status, .delegated, "a tag is a delegation")
            try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(message)), message, "each payload is valid")
        }

        let three = """
        Done with the first pass.
        [[subagent: Audit]]
        Keep going.
        [[close: Lint]]
        Task ID: CLOSE-9
        [[subagent: vibe as Probe]]
        Board task ID: PROBE-2
        Run ID: run-8
        Probe the edges.
        """
        let trio = try AgentProtocol.translateDelegations(three, ids: runIDs)
        try expectEqual(trio.count, 3, "three tags give three payloads")
        try expectEqual(trio.map(\.intent), ["Keep going.", "close Lint", "Probe the edges."], "intents in reply order")
        try expectEqual(trio.map(\.taskID), ["RUN-03", "CLOSE-9", "PROBE-2"], "each tag's id lines stay with that tag")
        try expectEqual(trio.map(\.runID), ["run-7", "run-7", "run-8"], "a run id line in one brief stays in that brief")
        try expectEqual(trio.map(\.evidence), [["[[subagent: Audit]]"], ["[[close: Lint]]"], ["[[subagent: vibe as Probe]]"]], "tag evidence")

        // No cap at three.
        let many = (1...5).map { "[[subagent: Worker\($0)]]\nStep \($0)." }.joined(separator: "\n")
        let five = try AgentProtocol.translateDelegations(many, ids: runIDs)
        try expectEqual(five.map(\.intent), (1...5).map { "Step \($0)." }, "five tags give five payloads in order")

        // A one-tag reply gives the same payload as translateDelegation, with today's id precedence.
        let single = """
        [[subagent: codex as Audit]]
        Board task ID: BOARD-1
        Task ID: RUN-03
        Review the parser.
        """
        try expectEqual(
            try AgentProtocol.translateDelegations(single, ids: runIDs),
            [try AgentProtocol.translateDelegation(single, ids: runIDs)],
            "one tag matches the single-tag translation")

        let broken = """
        [[subagent: codex as Audit]]
        Review the parser.
        [[subagent: codex as]]
        Lint the checks.
        """
        try expectThrows(AgentProtocolRejection.untranslatable, "a reply extract marks with a problem stays untranslatable") {
            _ = try AgentProtocol.translateDelegations(broken, ids: runIDs)
        }
        try expectThrows(AgentProtocolRejection.untranslatable, "a reply with no tag") {
            _ = try AgentProtocol.translateDelegations("Nothing to delegate.", ids: runIDs)
        }
        try expectThrows(AgentProtocolRejection.untranslatable, "translateDelegation still takes one tag only") {
            _ = try AgentProtocol.translateDelegation(two, ids: runIDs)
        }
    },

    Check(name: "agent protocol: a legacy result word translates with its meaning and ids") {
        let meanings: [(String, AgentProtocolStatus)] = [
            ("PASSED", .passed),
            ("FAILED", .failed),
            ("TIMEOUT", .timeout),
            ("CANCELLED", .cancelled),
        ]
        for (word, status) in meanings {
            let text = """
            Reviewed the parser.
            \(word)
            """
            let message = try AgentProtocol.translateResult(text, ids: runIDs)
            try expectEqual(message.version, AgentProtocol.currentVersion, "\(word) version")
            try expectEqual(message.taskID, "RUN-03", "\(word) task id")
            try expectEqual(message.parentID, "pilot", "\(word) parent id")
            try expectEqual(message.runID, "run-7", "\(word) run id")
            try expectEqual(message.status, status, "\(word) keeps its result meaning")
            try expectEqual(message.intent, "Reviewed the parser.", "\(word) report")
            try expectEqual(message.evidence, ["Reviewed the parser.", word], "\(word) evidence keeps the word")
            try expectEqual(message.error, nil, "\(word) is a status, not an error class")
            try expectEqual(message.scope, [], "\(word) does not grant a scope")
            try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(message)), message, "\(word) round-trips")
        }

        let written = """
        Task ID: RUN-03
        Parent ID: sub:Audit
        Run ID: run-7
        Reviewed the parser.
        FAILED
        """
        let preserved = try AgentProtocol.translateResult(
            written, ids: AgentProtocolIdentity(taskID: "WRONG", parentID: "nope", runID: "nope"))
        try expectEqual(preserved.taskID, "RUN-03", "the result keeps the written task id")
        try expectEqual(preserved.parentID, "sub:Audit", "the result keeps the written parent id")
        try expectEqual(preserved.runID, "run-7", "the result keeps the written run id")
        try expectEqual(preserved.status, .failed, "FAILED still means failed when ids are written in the reply")
        try expectEqual(preserved.error, nil, "FAILED does not become an error class")
        try expectEqual(preserved.intent, "Reviewed the parser.", "id lines stay out of the report")

        let bare = try AgentProtocol.translateResult("TIMEOUT", ids: runIDs)
        try expectEqual(bare.status, .timeout, "a bare TIMEOUT")
        try expectEqual(bare.intent, "report", "a bare word still has an intent")
        try expectEqual(bare.evidence, ["TIMEOUT"], "the word is the evidence")
        try expectEqual(bare.taskID, runIDs.taskID, "bare word task id")
        try expectEqual(bare.runID, runIDs.runID, "bare word run id")

        try expectThrows(AgentProtocolRejection.untranslatable, "a reply with no result word") {
            _ = try AgentProtocol.translateResult("Reviewed the parser.", ids: runIDs)
        }
    },
] + agentErrorClassChecks


// MARK: - RUN-04 error classes

private func expectOutcome(
    _ run: AgentRunEvidence, _ expected: AgentOutcome, _ name: String,
    file: String = #fileID, line: Int = #line
) throws {
    let outcome = AgentErrorClassifier.classify(run)
    try expectEqual(outcome, expected, name, file: file, line: line)
    let message = try AgentProtocol.translateOutcome(outcome, ids: runIDs)
    try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(message)), message, "\(name) round-trips", file: file, line: line)
    try expectEqual(AgentProtocol.isVerifiedSuccess(message), expected == .passed, "\(name) success flag", file: file, line: line)
}

/// The class of `run`, failing when it is not a classified failure.
private func expectClass(
    _ run: AgentRunEvidence, _ expected: AgentErrorClass, _ name: String,
    file: String = #fileID, line: Int = #line
) throws {
    let outcome = AgentErrorClassifier.classify(run)
    try expectEqual(outcome.error?.errorClass, expected, name, file: file, line: line)
    try expect(!outcome.isVerifiedSuccess, "\(name) is not success", file: file, line: line)
    let message = try AgentProtocol.translateOutcome(outcome, ids: runIDs)
    try expectEqual(message.error?.errorClass, expected, "\(name) payload class", file: file, line: line)
    try expectEqual(message.status, expected == .timeout ? .timeout : .failed, "\(name) payload status", file: file, line: line)
    try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(message)), message, "\(name) round-trips", file: file, line: line)
}

private let resultLine = #"{"type":"result","subtype":"success","is_error":false,"result":"Done.\nPASSED"}"#

let agentErrorClassChecks: [Check] = [
    Check(name: "agent errors: every class is accepted on the error field") {
        try expectEqual(AgentErrorClass.allCases.map(\.rawValue),
                        ["auth", "quota", "timeout", "parse", "provider", "child_failure"], "the six class names")
        for errorClass in AgentErrorClass.allCases {
            let status = errorClass == .timeout ? "TIMEOUT" : "FAILED"
            let decoded = try AgentProtocol.decode(
                """
                {"version":1,"task_id":"RUN-04","run_id":"run-7","intent":"report","scope":[],"status":"\(status)","evidence":[],"error":{"class":"\(errorClass.rawValue)"}}
                """)
            try expectEqual(decoded.error, AgentProtocolError(errorClass), "\(errorClass.rawValue) decodes")
            try expectEqual(AgentProtocol.isVerifiedSuccess(decoded), false, "\(errorClass.rawValue) is not success")
        }
    },

    Check(name: "agent errors: auth samples") {
        try expectClass(AgentRunEvidence(reply: "", stderr: "warning: old config\nError: Not signed in. Run grok login.\n", exitStatus: 1),
                        .auth, "Grok not signed in")
        try expectClass(AgentRunEvidence(
            reply: "", exitStatus: 1,
            streamLines: [#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#],
            streamEnded: false), .auth, "a streamed authentication_error event")
        try expectClass(AgentRunEvidence(reply: "", stderr: "HTTP 401 Unauthorized", exitStatus: 2), .auth, "a 401")
        try expectClass(AgentRunEvidence(reply: "", stderr: "\u{1B}[31mError: token has expired, please codex login\u{1B}[0m", exitStatus: 1),
                        .auth, "an expired token behind colour codes")
    },

    Check(name: "agent errors: quota samples") {
        try expectClass(AgentRunEvidence(reply: "", stderr: "Error: 429 Too Many Requests", exitStatus: 1), .quota, "a 429")
        try expectClass(AgentRunEvidence(reply: "", stderr: "You've hit your usage limit. Try again at 4pm.", exitStatus: 1), .quota, "a usage limit")
        try expectClass(AgentRunEvidence(
            reply: "", exitStatus: 0,
            streamLines: [#"{"type":"system"}"#, #"{"type":"result","is_error":true,"result":"Credit balance is too low"}"#]),
            .quota, "a streamed result error with a zero exit")
    },

    Check(name: "agent errors: timeout and cancellation stay apart") {
        try expectClass(AgentRunEvidence(reply: "Half done", exitStatus: nil, runner: .timeout), .timeout, "the runner's time limit")
        try expectClass(AgentRunEvidence(reply: "", stderr: "Codex did not answer in 10 minutes, so the turn was stopped.", exitStatus: 1),
                        .timeout, "the runner's timeout message")
        try expectClass(AgentRunEvidence(reply: "", stderr: "request timed out", exitStatus: 1), .timeout, "a provider timeout")
        try expectClass(AgentRunEvidence(reply: "Ran out of time.\nTIMEOUT", exitStatus: 0), .timeout, "a self-reported TIMEOUT")

        try expectOutcome(AgentRunEvidence(reply: "", exitStatus: nil, runner: .cancelled), .cancelled, "a runner cancel")
        try expectOutcome(AgentRunEvidence(reply: "", stderr: "request timed out", exitStatus: 1, runner: .cancelled),
                          .cancelled, "a cancel wins over timeout text")
        try expectOutcome(AgentRunEvidence(reply: "", stderr: "Turn cancelled by user", exitStatus: 130), .cancelled, "a cancel reported on stderr")
        try expectOutcome(AgentRunEvidence(
            reply: "", exitStatus: 0, streamLines: [#"{"type":"system"}"#, #"{"type":"error","message":"interrupted by user"}"#], streamEnded: false),
            .cancelled, "a streamed interrupt")
        let cancelled = try AgentProtocol.translateOutcome(.cancelled, ids: runIDs)
        try expectEqual(cancelled.status, .cancelled, "a cancel is CANCELLED")
        try expectEqual(cancelled.error, nil, "a cancel carries no error class, so it is never a timeout")
    },

    Check(name: "agent errors: streaming parse samples") {
        try expectClass(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: 0,
                                         streamLines: [#"{"type":"system"}"#, #"{"type":"assistant","message":{"con"#], streamEnded: false),
                        .parse, "a stream cut mid-line is not PASSED")
        try expectClass(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: 0,
                                         streamLines: [#"{"type":"system"}"#, #"{"type":"assistant"}"#], streamEnded: false),
                        .parse, "a stream with no result event is not PASSED")
        try expectClass(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: 0, streamLines: [], streamEnded: false),
                        .parse, "an unfinished stream with zero captured lines is not PASSED")
        try expectOutcome(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: 0),
                          .passed, "a non-streaming run with PASSED and exit 0 stays verified")
        try expectClass(AgentRunEvidence(reply: "", stderr: "Error: failed to parse response body", exitStatus: 1), .parse, "an adapter parse error")
        try expectOutcome(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: 0,
                                           streamLines: [#"{"type":"system"}"#, "", resultLine], streamEnded: true),
                          .passed, "a clean stream with PASSED is verified")
    },

    Check(name: "agent errors: provider and resume samples") {
        try expectClass(AgentRunEvidence(reply: "", exitStatus: 1,
                                         streamLines: [#"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#], streamEnded: false),
                        .provider, "an overloaded provider")
        try expectClass(AgentRunEvidence(reply: "", stderr: "Error: 503 Service Unavailable", exitStatus: 1), .provider, "a 503")
        try expectClass(AgentRunEvidence(reply: "", stderr: "Error: No conversation found with session ID: 4f1c", exitStatus: 1),
                        .provider, "a resume of a lost session")
        try expectClass(AgentRunEvidence(reply: "", stderr: "could not resume thread", exitStatus: 1), .provider, "a resume that fails")
        try expectClass(AgentRunEvidence(reply: "", stderr: "segfault in helper", exitStatus: 139), .provider, "an unrecognised CLI failure")
        try expectOutcome(AgentRunEvidence(reply: "Resumed and finished.\nPASSED", exitStatus: 0,
                                           streamLines: [#"{"type":"system","subtype":"init","session_id":"4f1c"}"#, resultLine]),
                          .passed, "a resumed turn that ends PASSED")
    },

    Check(name: "agent errors: child failure samples") {
        try expectClass(AgentRunEvidence(reply: "All good.\nPASSED", exitStatus: 0, childResults: [.passed, .failed]),
                        .childFailure, "a parent PASSED over a FAILED child is not success")
        try expectClass(AgentRunEvidence(reply: "All good.\nPASSED", exitStatus: 0, childResults: [nil]),
                        .childFailure, "a child with no result word is not success")
        try expectClass(AgentRunEvidence(reply: "Child broke.\nFAILED", exitStatus: 0, childResults: [.timeout]),
                        .childFailure, "a child timeout under a FAILED parent")
        try expectOutcome(AgentRunEvidence(reply: "All good.\nPASSED", exitStatus: 0, childResults: [.passed, .cancelled]),
                          .passed, "a closed (cancelled) child does not fail the parent")
    },

    Check(name: "agent errors: an unknown or empty outcome is never success") {
        try expectOutcome(AgentRunEvidence(reply: "", exitStatus: 0), .unknown, "an empty reply")
        try expectOutcome(AgentRunEvidence(reply: "I think it worked.", exitStatus: 0), .unknown, "no result word")
        try expectOutcome(AgentRunEvidence(reply: "Done.\nPASSED", exitStatus: nil), .unknown, "PASSED with no exit status")
        try expectOutcome(AgentRunEvidence(reply: "", stderr: "", exitStatus: 1), .unknown, "a failed exit with nothing to read")
        let unknown = try AgentProtocol.translateOutcome(.unknown, ids: runIDs)
        try expectEqual(unknown.status, .failed, "unknown is written FAILED")
        try expect(unknown.status != .passed && !AgentProtocol.isVerifiedSuccess(unknown), "unknown is not success")
        try expectEqual(unknown.evidence, ["unknown outcome", "FAILED"], "the payload says it was unknown")
        // A quota word in a successful reply is not an error: replies are not scanned.
        try expectOutcome(AgentRunEvidence(reply: "Checked the quota code.\nPASSED", stderr: "warning: rate limit header", exitStatus: 0),
                          .passed, "error words in a clean run")
        try expectOutcome(AgentRunEvidence(reply: "Could not finish.\nFAILED", exitStatus: 0), .reportedFailure, "an agent FAILED")
        try expectEqual(AgentOutcome.reportedFailure.status, .failed, "reported failure status")
        try expectEqual(AgentOutcome.reportedFailure.error, nil, "a reported FAILED keeps the legacy word without a class")
    },

    Check(name: "RUN-05: bounds are recorded on the versioned payload and an unbounded record is refused") {
        let body = """
        "version":1,"task_id":"RUN-05","run_id":"run-9","intent":"Bound it.","scope":[],"status":"delegated","evidence":[]
        """
        let good = """
        {"max_depth":2,"max_turns_per_agent":5,"max_tasks_per_tree":9,"max_concurrent":3,"max_feedback_rounds":2}
        """
        let decoded = try AgentProtocol.decode("{\(body),\"bounds\":\(good)}")
        try expectEqual(decoded.bounds, DelegationBounds(maxDepth: 2, maxTurnsPerAgent: 5, maxTasksPerTree: 9,
                                                         maxConcurrent: 3, maxFeedbackRounds: 2), "bounds are read")
        try expectEqual(try AgentProtocol.decode(try AgentProtocol.encode(decoded)), decoded, "bounds round-trip")
        try expectEqual(try AgentProtocol.decode("{\(body)}").bounds, nil, "a payload without bounds is still current")
        let plain = String(decoding: try AgentProtocol.encode(try AgentProtocol.decode(currentPayload)), as: UTF8.self)
        try expect(!plain.contains("bounds"), "no bounds key is written when none are recorded")
        let bad: [(String, String)] = [
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":3}", "no feedback limit is unbounded feedback"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":3,\"max_feedback_rounds\":0}", "a zero feedback limit"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":3,\"max_feedback_rounds\":null}", "a null feedback limit"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":-1,\"max_tasks_per_tree\":9,\"max_concurrent\":3,\"max_feedback_rounds\":2}", "a negative turn budget"),
            ("{\"max_depth\":3,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":3,\"max_feedback_rounds\":2}", "depth past the ceiling"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":1e300,\"max_concurrent\":3,\"max_feedback_rounds\":2}", "a huge task budget"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":true,\"max_feedback_rounds\":2}", "a boolean concurrency"),
            ("{\"max_depth\":2,\"max_turns_per_agent\":5,\"max_tasks_per_tree\":9,\"max_concurrent\":3,\"max_feedback_rounds\":2,\"x\":1}", "an extra key"),
            ("\"unbounded\"", "a string"),
        ]
        for (bounds, name) in bad {
            try expectRejection("{\(body),\"bounds\":\(bounds)}", .invalidPayload, name)
        }
        try expectEqual(DelegationBounds(maxDepth: 2, maxTurnsPerAgent: 5, maxTasksPerTree: 9, maxConcurrent: 3,
                                         maxFeedbackRounds: 0), nil, "unbounded feedback cannot be built")
        try expectEqual(DelegationBounds(maxDepth: 2, maxTurnsPerAgent: Int.max, maxTasksPerTree: 9, maxConcurrent: 3,
                                         maxFeedbackRounds: 2), nil, "an unbounded turn budget cannot be built")
    },

    Check(name: "RUN-05: admission refuses depth, turn, task, concurrency and feedback past their limits") {
        guard let b = DelegationBounds(maxDepth: 1, maxTurnsPerAgent: 3, maxTasksPerTree: 4, maxConcurrent: 2,
                                       maxFeedbackRounds: 2) else { throw CheckFailure(message: "fixture bounds") }
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage()), nil, "an orbital start within limits")
        try expectEqual(b.admit(.start(level: 2), usage: DelegationUsage()), .depth(level: 2, limit: 1), "over depth")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(agentTurns: 2)), nil, "turn 3 of 3")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(agentTurns: 3)), .turnBudget(used: 3, limit: 3), "turn 4 of 3")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(callerTurns: 3)), .turnBudget(used: 3, limit: 3),
                        "a caller out of turns cannot start a child that must wake it")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(treeTasks: 3)), nil, "task 4 of 4")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(treeTasks: 4)), .taskBudget(used: 4, limit: 4), "task 5 of 4")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(treeTasks: 4)), .taskBudget(used: 4, limit: 4), "a follow-up spends the tree too")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(working: 1)), nil, "second at once")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(working: 2)), .concurrency(working: 2, limit: 2), "third at once")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(working: 2)), .concurrency(working: 2, limit: 2), "a follow-up waits too")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(callerFeedbackRounds: 1)), nil, "feedback round 2 may continue")
        try expectEqual(b.admit(.followUp, usage: DelegationUsage(callerFeedbackRounds: 2)), .feedback(rounds: 2, limit: 2), "the loop ends")
        try expectEqual(b.admit(.start(level: 1), usage: DelegationUsage(callerFeedbackRounds: 2)), .feedback(rounds: 2, limit: 2),
                        "a new child cannot extend the loop either")
        for refusal in [DelegationRefusal.depth(level: 2, limit: 1), .turnBudget(used: 3, limit: 3), .taskBudget(used: 4, limit: 4),
                        .concurrency(working: 2, limit: 2), .feedback(rounds: 2, limit: 2)] {
            try expect(refusal.message.hasPrefix("Not started:"), "\(refusal) explains itself")
        }
    },

    Check(name: "RUN-05: a pilot switch keeps every explicitly held task with its holder") {
        let board = [
            CommsTask(id: "a", title: "A", detail: "", holder: "claude", status: .doing, updated: "t"),
            CommsTask(id: "b", title: "B", detail: "", holder: Seats.owner, status: .todo, updated: "t"),
            CommsTask(id: "c", title: "C", detail: "", holder: Seats.pilot, status: .doing, updated: "t"),
            CommsTask(id: "d", title: "D", detail: "", holder: "", status: .todo, updated: "t"),
        ]
        let after = DelegationOwnership.afterPilotSwitch(board)
        try expectEqual(after.map(\.holder), ["claude", Seats.owner, Seats.pilot, Seats.pilot], "only the unheld task moves")
        try expectEqual(DelegationOwnership.droppedHolders(before: board, after: after), [], "nothing explicit dropped")
        let stolen = CommsTaskBoard.assigning("grok", to: "a", in: board, updated: "u")
        try expectEqual(DelegationOwnership.droppedHolders(before: board, after: stolen), ["a"],
                        "a switch that hands Claude's task to the new pilot is caught")
    },
]

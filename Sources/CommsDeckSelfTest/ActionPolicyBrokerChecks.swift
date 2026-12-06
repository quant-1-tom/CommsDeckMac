//
//  ActionPolicyBrokerChecks.swift
//  CommsDeckSelfTest
//
//  Worked examples for the action policy broker (SEC-07). An action runs only with
//  a permit; a permit exists only on allow; every allow and deny is logged with a
//  unique decision ID. SEC-08: an approval binds a run to
//  one exact action, and destructive or external actions need a human grant. Pure code: no files, no network, no model calls.
//

import CommsDeckCore
import Foundation

private let allScopeNames = PolicyScope.allCases.map(\.rawValue)

/// A root agent whose own grant and effective scopes are exactly `scopes`.
private func brokerAgent(_ scopes: [String]) -> (PolicyGrant, PolicyInheritanceResult) {
    (PolicyGrant(rawScopes: scopes), PolicyInheritance.root(granted: scopes, providerLimit: allScopeNames))
}

/// Counts every turn it is asked to run, so a check can show a denied start never ran.
private final class CountingExecutor: SubagentExecutor, @unchecked Sendable {
    let seatID: String
    private let lock = NSLock()
    private var count = 0
    var runs: Int { lock.withLock { count } }

    init(seat: String) { self.seatID = seat }

    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        lock.withLock { count += 1 }
        return .success(SubagentTurnOutput(text: "ran: \(task)", sessionID: nil))
    }
}

/// A broker on a clock the check can move, and an approval for `git.push` by Lint.
private final class ApprovalClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private func pushApproval(expiresIn seconds: TimeInterval = 600, from clock: ApprovalClock,
                          human: Bool = true, action: PolicyAction = .gitPush,
                          diff: String? = "sha256:abc", destination: String? = "origin/main") -> ActionApproval {
    ActionApproval(actor: "Lint", action: action, diffFingerprint: diff, destination: destination,
                   grantID: "grant-1", expiresAt: clock.now.addingTimeInterval(seconds), human: human)
}

let actionPolicyBrokerChecks: [Check] = [
    Check(name: "action broker: allow issues a permit carrying decision ID, actor, action, scope and result") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read"])
        let decision = broker.decide(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited)
        try expectEqual(decision.result, .allowed, "result")
        guard let permit = decision.permit else { throw CheckFailure(message: "allow has a permit") }
        try expectEqual(permit.decisionID, decision.decisionID, "permit decision ID")
        try expect(!permit.decisionID.isEmpty, "decision ID is not empty")
        try expectEqual(permit.actor, "Lint", "permit actor")
        try expectEqual(permit.action, .readFile, "permit action")
        try expectEqual(permit.scope, .fileRead, "permit scope")
        try expectEqual(permit.result, .allowed, "permit result")
        try expect(broker.verify(permit, actor: "Lint", action: .readFile), "permit verifies")
    },

    Check(name: "action broker: missing scope denies with no permit and is logged") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read"])
        let decision = broker.decide(actor: "Lint", rawAction: "shell.run", grant: grant, inheritance: inherited)
        try expectEqual(decision.result, .denied(.schema(.missingScope(.shell))), "result")
        try expect(decision.permit == nil, "deny has no permit")
        try expectEqual(broker.decisions.count, 1, "deny logged")
        try expect(!broker.verify(nil, actor: "Lint", action: .runCommand), "no permit does not verify")
    },

    Check(name: "action broker: unknown action denies with no permit and is logged by raw name") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(allScopeNames)
        for raw in ["", "*", "FILE.READ", "file.read ", "shell.exec", "rm -rf"] {
            let decision = broker.decide(actor: "Lint", rawAction: raw, grant: grant, inheritance: inherited)
            try expectEqual(decision.result, .denied(.schema(.unknownAction(raw))), "unknown \"\(raw)\"")
            try expect(decision.permit == nil, "unknown \"\(raw)\" has no permit")
            try expectEqual(decision.rawAction, raw, "raw action logged")
            try expect(decision.action == nil && decision.scope == nil, "no typed action or scope")
        }
    },

    Check(name: "action broker: unknown or wildcard scope names grant nothing") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["*", "File.Read", "file.read.all"])
        let decision = broker.decide(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited)
        try expect(!decision.result.isAllowed, "denied")
        try expect(decision.permit == nil, "no permit")
    },

    Check(name: "action broker: inheritance deny wins even when the own grant allows") {
        let broker = ActionPolicyBroker()
        let parent = PolicyInheritance.root(granted: ["file.read"], providerLimit: allScopeNames)
        let child = parent.child(requesting: ["file.read", "shell.exec"], providerLimit: allScopeNames)
        let grant = PolicyGrant(rawScopes: ["file.read", "shell.exec"])
        let decision = broker.decide(actor: "Child", rawAction: "shell.run", grant: grant, inheritance: child)
        try expectEqual(decision.schemaDecision, .allow(.shell), "schema alone allows")
        try expectEqual(decision.result, .denied(.inheritance(.elevation(.shell))), "elevation denies")
        try expect(decision.permit == nil, "no permit")
    },

    Check(name: "action broker: empty actor denies with no permit") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read"])
        let decision = broker.decide(actor: "", rawAction: "file.read", grant: grant, inheritance: inherited)
        try expectEqual(decision.result, .denied(.missingActor), "missing actor")
        try expect(decision.permit == nil, "no permit")
    },

    Check(name: "action broker: every allow and deny is logged with a unique decision ID") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read", "git.read"])
        var asked = 0
        for action in PolicyAction.allCases {
            broker.decide(actor: "Lint", rawAction: action.rawValue, grant: grant, inheritance: inherited)
            asked += 1
        }
        broker.decide(actor: "Lint", rawAction: "nope", grant: grant, inheritance: inherited)
        asked += 1
        let log = broker.decisions
        try expectEqual(log.count, asked, "every decision logged")
        try expectEqual(Set(log.map(\.decisionID)).count, log.count, "decision IDs unique")
        for entry in log {
            try expectEqual(entry.permit != nil, entry.result.isAllowed, "permit only on allow (\(entry.rawAction))")
            try expectEqual(broker.decision(id: entry.decisionID), entry, "lookup by ID")
        }
        try expect(log.contains { $0.result.isAllowed }, "log has allows")
        try expect(log.contains { !$0.result.isAllowed }, "log has denies")
    },

    Check(name: "action broker: repeated ID source still gives unique decision IDs") {
        let broker = ActionPolicyBroker(makeID: { "dec-fixed" })
        let (grant, inherited) = brokerAgent(["file.read"])
        let a = broker.decide(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited)
        let b = broker.decide(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited)
        try expect(a.decisionID != b.decisionID, "IDs differ")
    },

    Check(name: "action broker: a permit does not verify for another actor, action or broker") {
        let broker = ActionPolicyBroker()
        let other = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read"])
        let permit = broker.permit(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited)
        try expect(permit != nil, "allow gives permit")
        try expect(!broker.verify(permit, actor: "Other", action: .readFile), "other actor")
        try expect(!broker.verify(permit, actor: "Lint", action: .listDirectory), "other action")
        try expect(!other.verify(permit, actor: "Lint", action: .readFile), "other broker")
    },

    Check(name: "action broker: broker agrees with PolicySchema fixtures when inheritance is equal") {
        let broker = ActionPolicyBroker()
        for fixture in PolicySchema.fixtures {
            let (grant, inherited) = brokerAgent(fixture.scopes)
            let decision = broker.decide(actor: "Lint", rawAction: fixture.action, grant: grant, inheritance: inherited)
            try expectEqual(decision.schemaDecision, fixture.expected, "fixture \"\(fixture.name)\" schema")
            if !fixture.expected.isAllowed {
                try expect(decision.permit == nil, "fixture \"\(fixture.name)\" deny has no permit")
            }
        }
    },

    Check(name: "action broker: gate never calls a denied or unknown action, and calls an allowed one once") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(["file.read"])
        var ran: [String] = []
        for raw in ["shell.run", "file.write", "agent.start", "agent.spawn", "", "*", "FILE.READ"] {
            let outcome = broker.run(actor: "Lint", rawAction: raw, grant: grant, inheritance: inherited) { _ in ran.append(raw) }
            try expect(!outcome.didRun, "\"\(raw)\" denied")
        }
        let empty = broker.run(actor: "", rawAction: "file.read", grant: grant, inheritance: inherited) { _ in ran.append("empty actor") }
        try expect(!empty.didRun, "empty actor denied")
        try expectEqual(ran, [], "no denied or unknown action ran")
        let allowed = broker.run(actor: "Lint", rawAction: "file.read", grant: grant, inheritance: inherited) { permit -> String in
            ran.append("file.read"); return permit.decisionID
        }
        guard case .ran(let id, let permit) = allowed else { throw CheckFailure(message: "allowed action runs") }
        try expectEqual(id, permit.decisionID, "ran under its permit")
        try expectEqual(ran, ["file.read"], "allowed action ran exactly once")
        try expectEqual(broker.decisions.count, 9, "every gate call logged")
    },

    Check(name: "action broker: denied agent.start through SubagentHub.handle never runs the sub-agent") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-broker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        for seat in ["grok", "codex"] { try AgentToolStore(root: root).save(on, seat: seat) }
        let hub = SubagentHub(root: root, schedule: { $0() })
        let codex = CountingExecutor(seat: "codex")
        hub.register(codex)

        // Every switch but Sub-agents on: the grant lacks agent.delegate, so no permit.
        var noDelegation = AgentToolPolicy(enabled: Set(AgentCapability.allCases))
        noDelegation.set(AgentCapability.subagents, to: false)
        let denied = hub.handle(reply: "Hi\n[[subagent: codex as Lint]]\nreview it", caller: .pilot(seat: "grok"), callerPolicy: noDelegation)
        try expectEqual(codex.runs, 0, "denied start: executor never ran")
        try expect(hub.store.all().isEmpty, "denied start: no sub-agent record was created")
        try expect(denied.notices.first?.contains("Sub-agents are off") == true, "caller is told")
        guard let deny = hub.actionBroker.decisions.last else { throw CheckFailure(message: "deny logged") }
        try expectEqual(deny.rawAction, "agent.start", "logged action")
        try expectEqual(deny.result, .denied(.schema(.missingScope(.delegation))), "deny reason")
        try expect(deny.permit == nil, "no permit")

        // Legacy seat path is gated the same way.
        _ = hub.handle(reply: "[[subagent: codex as Lint]]\nreview it", caller: "grok", callerPolicy: noDelegation, replyTo: "owner")
        try expectEqual(codex.runs, 0, "legacy denied start: executor never ran")
        try expect(hub.store.all().isEmpty, "legacy denied start: nothing created")

        // Control: with agent.delegate granted the same command gets a permit and runs.
        _ = hub.handle(reply: "[[subagent: codex as Lint]]\nreview it", caller: .pilot(seat: "grok"), callerPolicy: on)
        try expectEqual(codex.runs, 1, "allowed start ran once")
        try expect(hub.actionBroker.decisions.last?.permit != nil, "allowed start had a permit")
    },
    Check(name: "action broker: denied agent.followup and agent.close through SubagentHub.handle change nothing") {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-broker-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var on = AgentToolPolicy.allOff
        on.set(AgentCapability.subagents, to: true)
        for seat in ["grok", "codex"] { try AgentToolStore(root: root).save(on, seat: seat) }
        let hub = SubagentHub(root: root, schedule: { $0() })
        let codex = CountingExecutor(seat: "codex")
        hub.register(codex)
        _ = hub.handle(reply: "[[subagent: codex as Lint]]\nreview it", caller: .pilot(seat: "grok"), callerPolicy: on)
        try expectEqual(codex.runs, 1, "setup start ran once")
        try expectEqual(hub.store.all().count, 1, "setup: Lint exists")

        var noDelegation = AgentToolPolicy(enabled: Set(AgentCapability.allCases))
        noDelegation.set(AgentCapability.subagents, to: false)
        _ = hub.handle(reply: "[[subagent: Lint]]\nmore work", caller: .pilot(seat: "grok"), callerPolicy: noDelegation)
        try expectEqual(codex.runs, 1, "denied follow-up: executor did not run again")
        try expectEqual(hub.actionBroker.decisions.last?.rawAction, "agent.followup", "follow-up decision logged")
        try expectEqual(hub.actionBroker.decisions.last?.result, .denied(.schema(.missingScope(.delegation))), "follow-up denied")
        _ = hub.handle(reply: "[[close: Lint]]", caller: .pilot(seat: "grok"), callerPolicy: noDelegation)
        try expectEqual(hub.store.all().count, 1, "denied close: Lint is still open")
        try expectEqual(hub.actionBroker.decisions.last?.rawAction, "agent.close", "close decision logged")
        try expect(hub.actionBroker.decisions.last?.permit == nil, "close had no permit")
    },

    Check(name: "action broker: denied message.reply and message.send in AgentReplyPoster post nothing") {
        try withTemporaryMailbox { mailbox in
            let broker = ActionPolicyBroker()
            let plan = AgentReplyPlan(reply: "answer", replyIsQuiet: false, hops: 1,
                                      notes: [AddressedNote(recipient: "codex", text: "side note", isQuiet: false)])
            do {
                _ = try AgentReplyPoster.post(plan, from: "claude", replyTarget: Seats.owner, mailbox: mailbox,
                                              broker: broker, grant: brokerAgent(["file.read", "shell.exec"]),
                                              replyGrant: brokerAgent(["file.read", "shell.exec"]))
                throw CheckFailure(message: "a denied post must throw")
            } catch let denied as ActionGateDenied {
                try expectEqual(denied.decision.rawAction, "message.reply", "first deny is the reply")
            }
            try expectEqual(mailbox.timeline(), [], "nothing was posted")
            try expectEqual(mailbox.pending(for: "codex"), [], "addressed note was not sent")
            try expectEqual(broker.decisions.map(\.rawAction), ["message.reply", "message.send"], "both decisions logged")
            try expect(broker.decisions.allSatisfy { $0.result == .denied(.schema(.missingScope(.messaging))) }, "both denied for message.send scope")
        }
    },

    Check(name: "action broker: denied Pilot reply posts nothing to the owner") {
        try withTemporaryMailbox { mailbox in
            let broker = ActionPolicyBroker()
            do {
                _ = try AgentReplyPoster.postPilotReply("All done.", from: "grok", mailbox: mailbox,
                                                        broker: broker, grant: brokerAgent([]))
                throw CheckFailure(message: "a denied Pilot reply must throw")
            } catch let denied as ActionGateDenied {
                try expectEqual(denied.decision.actor, "grok", "deny names the actor")
                try expectEqual(denied.decision.rawAction, "message.reply", "deny names the action")
            }
            try expectEqual(mailbox.timeline(), [], "no Pilot reply was posted")
        }
    },

    Check(name: "action broker: denied MCP send_message queues no note") {
        try withTemporaryMailbox { mailbox in
            let broker = ActionPolicyBroker()
            let server = MCPServer(mailbox: mailbox, seat: "claude", actionBroker: broker,
                                   messagingGrant: brokerAgent(["network.access"]))
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 7, "method": "tools/call",
                                          "params": ["name": "send_message", "arguments": ["to": "codex", "text": "hi"]]]
            let line = String(data: try JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
            guard let reply = server.handle(line: line),
                  let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
                  let result = object["result"] as? [String: Any] else { throw CheckFailure(message: "tool reply") }
            try expectEqual(result["isError"] as? Bool, true, "denied send is an error")
            try expectEqual(mailbox.pending(for: "codex"), [], "no note was queued")
            try expectEqual(mailbox.timeline(), [], "timeline is empty")
            try expectEqual(broker.decisions.last?.rawAction, "message.send", "deny logged")
            try expect(broker.decisions.last?.permit == nil, "no permit")
        }
    },

    Check(name: "action broker: allowed agent reply posts once and logs decision ID, actor, scope and result") {
        try withTemporaryMailbox { mailbox in
            let broker = ActionPolicyBroker(makeID: { "dec-fixed" })
            let plan = AgentReplyPlan(reply: "answer", replyIsQuiet: false, hops: 1, notes: [])
            let posted = try AgentReplyPoster.post(plan, from: "claude", replyTarget: Seats.owner, mailbox: mailbox,
                                                   broker: broker)
            try expectEqual(mailbox.timeline().count, 1, "reply posted exactly once")
            try expectEqual(posted.permits.count, 1, "one permit")
            try expectEqual(broker.decisions.count, 1, "one decision logged")
            guard let logged = broker.decisions.first, let permit = posted.permits.first else {
                throw CheckFailure(message: "decision logged")
            }
            try expectEqual(logged.decisionID, "dec-fixed", "decision ID")
            try expectEqual(permit.decisionID, logged.decisionID, "permit carries the decision ID")
            try expectEqual(logged.actor, "claude", "actor")
            try expectEqual(logged.scope, .messaging, "scope")
            try expectEqual(logged.result, .allowed, "result")
            try expectEqual(broker.decision(id: "dec-fixed")?.permit, permit, "lookup by decision ID")
        }
    },

    Check(name: "approval gate: a matching human approval runs git.push once under a permit naming the grant") {
        let clock = ApprovalClock()
        let broker = ActionPolicyBroker(now: { clock.now })
        let (grant, inherited) = brokerAgent(allScopeNames)
        var ran = 0
        let outcome = broker.run(actor: "Lint", rawAction: "git.push", grant: grant, inheritance: inherited,
                                 approval: pushApproval(from: clock),
                                 diffFingerprint: "sha256:abc", destination: "origin/main") { _ in ran += 1 }
        guard case .ran(_, let permit) = outcome else { throw CheckFailure(message: "matching approval runs") }
        try expectEqual(ran, 1, "ran once")
        try expectEqual(permit.approvalGrantID, "grant-1", "permit names the approval grant")
        try expectEqual(broker.decisions.count, 1, "one decision logged")
    },

    Check(name: "approval gate: changed diff, destination, actor or action denies and never runs") {
        let clock = ApprovalClock()
        let broker = ActionPolicyBroker(now: { clock.now })
        let (grant, inherited) = brokerAgent(allScopeNames)
        var ran = 0
        let cases: [(String, ActionApproval, String?, String?, ActionApprovalDenial)] = [
            ("changed diff", pushApproval(from: clock), "sha256:evil", "origin/main", .diffMismatch),
            ("diff dropped", pushApproval(from: clock), nil, "origin/main", .diffMismatch),
            ("changed destination", pushApproval(from: clock), "sha256:abc", "evil/main", .destinationMismatch),
            ("destination dropped", pushApproval(from: clock), "sha256:abc", nil, .destinationMismatch),
            ("other action", pushApproval(from: clock, action: .gitMerge), "sha256:abc", "origin/main", .actionMismatch),
        ]
        for (label, approval, diff, destination, reason) in cases {
            let outcome = broker.run(actor: "Lint", rawAction: "git.push", grant: grant, inheritance: inherited,
                                     approval: approval, diffFingerprint: diff, destination: destination) { _ in ran += 1 }
            guard case .denied(let decision) = outcome else { throw CheckFailure(message: "\(label) denies") }
            try expectEqual(decision.result, .denied(.approval(reason)), label)
            try expect(decision.permit == nil, "\(label): no permit")
        }
        let other = broker.run(actor: "Other", rawAction: "git.push", grant: grant, inheritance: inherited,
                               approval: pushApproval(from: clock), diffFingerprint: "sha256:abc",
                               destination: "origin/main") { _ in ran += 1 }
        try expectEqual(other.didRun, false, "other actor denied")
        try expectEqual(broker.decisions.last?.result, .denied(.approval(.actorMismatch)), "actor mismatch logged")
        try expectEqual(ran, 0, "nothing ran")
    },

    Check(name: "approval gate: a revoked grant denies and never runs, even for a non-human action") {
        let clock = ApprovalClock()
        let broker = ActionPolicyBroker(now: { clock.now })
        let (grant, inherited) = brokerAgent(allScopeNames)
        broker.revoke(grantID: "grant-1")
        try expect(broker.isRevoked(grantID: "grant-1"), "revoked")
        var ran = 0
        let push = broker.run(actor: "Lint", rawAction: "git.push", grant: grant, inheritance: inherited,
                              approval: pushApproval(from: clock), diffFingerprint: "sha256:abc",
                              destination: "origin/main") { _ in ran += 1 }
        try expectEqual(push.didRun, false, "revoked push denied")
        try expectEqual(broker.decisions.last?.result, .denied(.approval(.revoked("grant-1"))), "revoke logged")
        let write = broker.run(actor: "Lint", rawAction: "file.write", grant: grant, inheritance: inherited,
                               approval: pushApproval(from: clock, human: false, action: .writeFile, diff: "d", destination: "/tmp/x"),
                               diffFingerprint: "d", destination: "/tmp/x") { _ in ran += 1 }
        try expectEqual(write.didRun, false, "revoked write approval denied")
        try expectEqual(ran, 0, "nothing ran")
    },

    Check(name: "approval gate: an expired approval denies at and after expiry and never runs") {
        let clock = ApprovalClock()
        let broker = ActionPolicyBroker(now: { clock.now })
        let (grant, inherited) = brokerAgent(allScopeNames)
        let approval = pushApproval(expiresIn: 60, from: clock)
        var ran = 0
        for advance in [60.0, 3600.0] {
            clock.now = approval.expiresAt.addingTimeInterval(advance - 60)
            let outcome = broker.run(actor: "Lint", rawAction: "git.push", grant: grant, inheritance: inherited,
                                     approval: approval, diffFingerprint: "sha256:abc",
                                     destination: "origin/main") { _ in ran += 1 }
            try expectEqual(outcome.didRun, false, "expired +\(advance - 60)s denied")
            try expectEqual(broker.decisions.last?.result, .denied(.approval(.expired)), "expiry logged")
        }
        try expectEqual(ran, 0, "nothing ran")
    },

    Check(name: "approval gate: destructive, irreversible and external actions need a human grant") {
        let clock = ApprovalClock()
        let broker = ActionPolicyBroker(now: { clock.now })
        let (grant, inherited) = brokerAgent(allScopeNames)
        let required: [PolicyAction] = [.deleteFile, .gitPush, .gitMerge, .mergePullRequest,
                                        .gitDeleteBranch, .gitDeleteTag, .gitDeleteRemoteRef, .fetchURL, .webSearch]
        try expectEqual(PolicyAction.humanApprovalRequired, Set(required), "the human-required set")
        var ran: [PolicyAction] = []
        for action in required {
            let none = broker.run(actor: "Lint", rawAction: action.rawValue, grant: grant, inheritance: inherited) { _ in ran.append(action) }
            try expectEqual(none.didRun, false, "\(action.rawValue) without approval denied")
            try expectEqual(broker.decisions.last?.result, .denied(.approval(.humanRequired(action))), "\(action.rawValue) reason")
            let model = broker.run(actor: "Lint", rawAction: action.rawValue, grant: grant, inheritance: inherited,
                                   approval: pushApproval(from: clock, human: false, action: action, diff: nil, destination: "x"),
                                   destination: "x") { _ in ran.append(action) }
            try expectEqual(model.didRun, false, "\(action.rawValue) with non-human approval denied")
        }
        try expectEqual(ran, [], "no human-required action ran without a human grant")
        for action in required {
            let human = broker.run(actor: "Lint", rawAction: action.rawValue, grant: grant, inheritance: inherited,
                                   approval: pushApproval(from: clock, action: action, diff: nil, destination: "x"),
                                   destination: "x") { _ in ran.append(action) }
            try expect(human.didRun, "\(action.rawValue) with matching human approval runs")
        }
        try expectEqual(ran, required, "each ran once with a human grant")
    },

    Check(name: "approval gate: file.write, git.status, messaging and delegation need no human grant") {
        let broker = ActionPolicyBroker()
        let (grant, inherited) = brokerAgent(allScopeNames)
        let free: [PolicyAction] = [.writeFile, .gitStatus, .replyToNote, .sendMessage,
                                    .startSubagent, .followUpSubagent, .closeSubagent]
        var ran: [PolicyAction] = []
        for action in free {
            try expect(!action.requiresHumanApproval, "\(action.rawValue) is not human-required")
            let outcome = broker.run(actor: "Lint", rawAction: action.rawValue, grant: grant, inheritance: inherited) { _ in ran.append(action) }
            try expect(outcome.didRun, "\(action.rawValue) runs without an approval")
        }
        try expectEqual(ran, free, "each ran once")
    },
]

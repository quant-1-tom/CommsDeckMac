//
//  ActionGateChecks.swift
//  CommsDeckSelfTest
//
//  SEC-07 in-app gates beyond agent start/follow-up/close and replies: model-directed
//  version and Tasks writes (file.write), the briefing's git status (git.status), and
//  the seat's messaging actions (message.send, message.read, seat.status.read/write)
//  on the seat's own grant. Each gate has a denial check that leaves the effect unrun.
//

import CommsDeckCore
import Foundation

private let everyScope = PolicyScope.allCases.map(\.rawValue)
private let allButMessaging = everyScope.filter { $0 != PolicyScope.messaging.rawValue }

private func rootGrant(_ scopes: [String]) -> (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
    (PolicyGrant(rawScopes: scopes), PolicyInheritance.root(granted: scopes, providerLimit: everyScope))
}

/// The grant names messaging but the inherited effective scopes do not.
private func inheritanceWithoutMessaging() -> (grant: PolicyGrant, inheritance: PolicyInheritanceResult) {
    (PolicyGrant(rawScopes: everyScope), PolicyInheritance.root(granted: allButMessaging, providerLimit: everyScope))
}

/// Calls one MCP tool and returns (text, isError).
private func callTool(_ server: MCPServer, _ name: String, _ arguments: [String: Any] = [:]) throws -> (String, Bool) {
    let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                  "params": ["name": name, "arguments": arguments]]
    let line = String(data: try JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
    guard let reply = server.handle(line: line),
          let object = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any],
          let result = object["result"] as? [String: Any],
          let content = result["content"] as? [[String: Any]] else { throw CheckFailure(message: "tool reply") }
    return (content.first?["text"] as? String ?? "", result["isError"] as? Bool ?? false)
}

let actionGateChecks: [Check] = [
    Check(name: "action gate: schema has 30 actions; message.read and seat status need the messaging scope") {
        try expectEqual(PolicyAction.allCases.count, 30, "27 existing actions plus 3 messaging actions")
        try expectEqual(PolicyScope.allCases.count, 12, "no new scope")
        for raw in ["message.read", "seat.status.read", "seat.status.write"] {
            guard let action = PolicyAction(rawValue: raw) else { throw CheckFailure(message: "\(raw) exists") }
            try expectEqual(action.requiredScope, .messaging, "\(raw) needs message.send")
        }
        try expectEqual(PolicySchema.actions(requiring: .messaging).count, 5, "five messaging actions")
    },

    Check(name: "action gate: every switch off still grants only messaging to a root seat") {
        let policy = AgentToolPolicy.allOff
        try expectEqual(policy.policyScopeNames, ["message.send"], "messaging is the only scope")
        let (grant, inheritance) = policy.brokerGrant
        let broker = ActionPolicyBroker()
        for action in PolicyAction.allCases {
            let allowed = broker.decide(actor: "grok", rawAction: action.rawValue, grant: grant, inheritance: inheritance).permit != nil
            try expectEqual(allowed, action.requiredScope == .messaging, "\(action.rawValue) with all switches off")
        }
    },

    Check(name: "action gate: denied version tag writes no file; allow logs ID, actor, scope and result") {
        try withTemporaryMailbox { mailbox in
            let store = VersionChangeStore(root: mailbox.root)
            let broker = ActionPolicyBroker(makeID: { "dec-version" })
            let denied = store.save(.feature, actor: "claude", grant: AgentToolPolicy.allOff.brokerGrant, broker: broker)
            try expect(!denied.didRun, "denied")
            try expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "no file written")
            try expectEqual(broker.decisions.last?.result, .denied(.schema(.missingScope(.fileWrite))), "deny logged")

            let allowed = store.save(.feature, actor: "claude",
                                     grant: AgentToolPolicy(enabled: [.editFiles]).brokerGrant, broker: broker)
            guard case .ran(true, let permit) = allowed else { throw CheckFailure(message: "allowed save ran") }
            try expectEqual(store.load(), .feature, "saved")
            let logged = broker.decision(id: permit.decisionID)
            try expectEqual(logged?.actor, "claude", "actor")
            try expectEqual(logged?.scope, .fileWrite, "scope")
            try expectEqual(logged?.result, .allowed, "result")
        }
    },

    Check(name: "action gate: denied Tasks update never calls the transform and writes nothing") {
        try withTemporaryMailbox { mailbox in
            let store = CommsTaskStore(root: mailbox.root)
            let broker = ActionPolicyBroker()
            var calls = 0
            let outcome = try store.update(actor: "grok", grant: rootGrant(allButMessaging.filter { $0 != "file.write" }),
                                           broker: broker) { tasks in
                calls += 1
                return tasks + [CommsTask(id: "x", title: "X", detail: "", holder: "pilot", status: .todo, updated: "")]
            }
            try expect(!outcome.didRun, "denied")
            try expectEqual(calls, 0, "transform not called")
            try expect(!FileManager.default.fileExists(atPath: store.fileURL.path), "no board file")

            let allowed = try store.update(actor: "grok", grant: rootGrant(["file.write"]), broker: broker) { tasks in
                calls += 1
                return tasks + [CommsTask(id: "x", title: "X", detail: "", holder: "pilot", status: .todo, updated: "")]
            }
            try expect(allowed.didRun, "allowed")
            try expectEqual(store.load().map(\.id), ["x"], "saved")
        }
    },

    Check(name: "action gate: denied briefing git status runs no git and keeps the rest of the context") {
        try withTemporaryMailbox { mailbox in
            let repo = mailbox.root.appendingPathComponent("repo", isDirectory: true)
            try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
            try "ref: refs/heads/main\n".write(to: repo.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
            RepositoryStore(root: mailbox.root).save(RepositoryList(paths: [repo.path], selected: repo.path))
            let broker = ActionPolicyBroker()
            var runs = 0
            let reader: (String) -> GitStatusSummary? = { _ in runs += 1; return GitStatusSummary() }

            let denied = RepositoryContext.load(root: mailbox.root, actor: "codex",
                                                grant: AgentToolPolicy.allOff.brokerGrant, broker: broker, readStatus: reader)
            try expectEqual(runs, 0, "git status did not run")
            try expectEqual(denied.count, 1, "repository still listed")
            try expectEqual(denied.first?.branch, "main", "metadata still read")
            try expect(denied.first?.git == nil, "no git summary")
            try expectEqual(broker.decisions.last?.rawAction, "git.status", "deny logged")
            try expect(broker.decisions.last?.permit == nil, "no permit")

            let allowed = RepositoryContext.load(root: mailbox.root, actor: "codex",
                                                 grant: AgentToolPolicy(enabled: [.githubAccess]).brokerGrant,
                                                 broker: broker, readStatus: reader)
            try expectEqual(runs, 1, "git status ran once under a permit")
            try expect(allowed.first?.git != nil, "summary present")
            try expectEqual(broker.decisions.last?.scope, .gitRead, "scope")
        }
    },

    Check(name: "action gate: delegated Claude denies briefing git status despite the saved grant") {
        try withTemporaryMailbox { mailbox in
            let scratch = mailbox.root.appendingPathComponent("scratch", isDirectory: true)
            try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
            RepositoryStore(root: mailbox.root).save(RepositoryList(paths: [scratch.path], selected: scratch.path))
            try AgentToolStore(root: mailbox.root).save(AgentToolPolicy(enabled: AgentSwitch.administrator.capabilities), seat: "claude")
            try CommsTaskStore(root: mailbox.root).save([
                CommsTask(id: "sec-07", title: "Verify delegated briefing", detail: "",
                          holder: "claude", status: .doing, updated: "")
            ])

            let executable = mailbox.root.appendingPathComponent("claude")
            let script = """
            #!/bin/sh
            /bin/cat > prompt.txt
            printf '%s\\n' '{"type":"result","subtype":"success","is_error":false,"result":"Briefed"}'
            """
            try expect(FileManager.default.createFile(
                atPath: executable.path, contents: Data(script.utf8), attributes: [.posixPermissions: 0o700]
            ), "create fake Claude Code")

            var runs = 0
            let dispatcher = ClaudeDispatcher(
                mailbox: mailbox, cli: ClaudeCLI(home: mailbox.root, executableURL: executable),
                readGitStatus: { _ in runs += 1; return GitStatusSummary() }
            )
            let reply = try dispatcher.runSubagentTurn(task: "Inspect the board", caller: "grok", policy: .allOff,
                                                       workspace: scratch, sessionID: nil).get()
            try expectEqual(runs, 0, "delegated briefing git status runs")
            try expectEqual(reply.text, "Briefed", "Claude returns a reply")
            let prompt = try String(contentsOf: scratch.appendingPathComponent("prompt.txt"), encoding: .utf8)
            try expect(prompt.contains("Verify delegated briefing"), "briefing still includes the Tasks board")
            try expect(prompt.contains("Inspect the board"), "briefing still includes the delegated task")

            _ = dispatcher.currentBriefing()
            try expectEqual(runs, 1, "saved Claude grant permits one status read")
        }
    },

    Check(name: "action gate: MCP tools deny without messaging in the grant and leave state untouched") {
        try withTemporaryMailbox { mailbox in
            _ = try mailbox.send(from: Seats.owner, to: "claude", text: "waiting note")
            try mailbox.updateSeatState(for: "claude", presence: .idle, statusText: .some("before"))
            for grant in [rootGrant(allButMessaging), inheritanceWithoutMessaging()] {
                let broker = ActionPolicyBroker()
                let server = MCPServer(mailbox: mailbox, seat: "claude", actionBroker: broker, messagingGrant: grant)
                let read = try callTool(server, "read_messages")
                try expect(read.1, "read_messages denied")
                try expectEqual(mailbox.pending(for: "claude").count, 1, "note not taken")
                let set = try callTool(server, "set_status", ["text": "after"])
                try expect(set.1, "set_status denied")
                try expectEqual(mailbox.seatState(for: "claude").statusText, "before", "status unchanged")
                let team = try callTool(server, "team_status")
                try expect(team.1, "team_status denied")
                try expect(!team.0.contains("waiting"), "no team lines")
                let send = try callTool(server, "send_message", ["to": "codex", "text": "hi"])
                try expect(send.1, "send_message denied")
                try expectEqual(mailbox.pending(for: "codex"), [], "nothing sent")
                try expectEqual(broker.decisions.map(\.rawAction),
                                ["message.read", "seat.status.write", "seat.status.read", "message.send"], "each tool decided")
                try expect(broker.decisions.allSatisfy { $0.permit == nil }, "all denied")
            }
        }
    },

    Check(name: "action gate: MCP tools run on the seat's own grant with every switch off") {
        try withTemporaryMailbox { mailbox in
            _ = try mailbox.send(from: Seats.owner, to: "claude", text: "waiting note")
            let broker = ActionPolicyBroker()
            let server = MCPServer(mailbox: mailbox, seat: "claude", actionBroker: broker)
            let readResult = try callTool(server, "read_messages")
            try expect(!readResult.1, "read allowed")
            try expectEqual(mailbox.pending(for: "claude"), [], "note taken")
            let setResult = try callTool(server, "set_status", ["text": "busy"])
            try expect(!setResult.1, "set allowed")
            try expectEqual(mailbox.seatState(for: "claude").statusText, "busy", "status set")
            let teamResult = try callTool(server, "team_status")
            try expect(!teamResult.1, "team allowed")
            let sendResult = try callTool(server, "send_message", ["to": "codex", "text": "hi"])
            try expect(!sendResult.1, "send allowed")
            try expectEqual(mailbox.pending(for: "codex").count, 1, "sent")
            try expect(broker.decisions.allSatisfy { $0.result == .allowed && $0.actor == "claude" && $0.scope == .messaging },
                       "every allow logged with actor, scope and result")
        }
    },

    Check(name: "action gate: addressed note denied by the seat grant while the baseline reply still posts") {
        try withTemporaryMailbox { mailbox in
            let broker = ActionPolicyBroker()
            let plan = AgentReplyPlan(reply: "answer", replyIsQuiet: false, hops: 1,
                                      notes: [AddressedNote(recipient: "codex", text: "side", isQuiet: false)])
            let posted = try AgentReplyPoster.post(plan, from: "claude", replyTarget: Seats.owner, mailbox: mailbox,
                                                   broker: broker, grant: inheritanceWithoutMessaging())
            try expect(posted.reply != nil, "reply posted on the reply-only baseline")
            try expectEqual(posted.notes, [], "addressed note not sent")
            try expectEqual(mailbox.pending(for: "codex"), [], "codex inbox empty")
            try expectEqual(posted.denials.map(\.rawAction), ["message.send"], "send denied")
            try expectEqual(posted.denials.first?.result, .denied(.inheritance(.missingScope(.messaging))), "inheritance deny")
        }
    },
]

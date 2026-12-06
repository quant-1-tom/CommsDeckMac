import CommsDeckCore
import Foundation

/// A fake `devin` in `<root>/devin-home/bin`, picked up through `COMMS_DECK_DEVIN_HOME`.
private struct FakeDevinTurn {
    let root: URL
    let dispatcher: DevinDispatcher
    let mailbox: Mailbox

    init(status: Int = 0) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-devin-check-\(UUID())")
        let home = root.appendingPathComponent("devin-home", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        printf '%s\\n' "$@" > ./arguments
        /bin/pwd -P > ./folder
        config=
        prompt=
        cont=
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --config) config="$2"; shift ;;
                --prompt-file) prompt="$2"; shift ;;
                --continue) cont=1 ;;
            esac
            shift
        done
        /bin/cat "$config" > ./config
        /bin/cat "$prompt" > ./prompt
        if [ -n "$cont" ] && /usr/bin/grep -q STALE_MARKER "$prompt"; then
            echo "Error: no previous session found in this folder" >&2
            exit 1
        fi
        if [ \(status) -ne 0 ]; then
            echo "Error: something broke, see https://example.com/login?token=abc" >&2
            exit \(status)
        fi
        if [ -n "$cont" ]; then printf 'Devin continued.\\nPASSED\\n'; else printf 'Devin did the work.\\nPASSED\\n'; fi
        """
        let executable = bin.appendingPathComponent("devin")
        try script.write(to: executable, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        setenv("COMMS_DECK_DEVIN_HOME", home.path, 1)
        let mailbox = Mailbox(root: root)
        self.root = root
        self.mailbox = mailbox
        self.dispatcher = DevinDispatcher(mailbox: mailbox, cli: DevinCLI.appOwned())
    }

    func cleanup() {
        unsetenv("COMMS_DECK_DEVIN_HOME")
        try? FileManager.default.removeItem(at: root)
    }

    func read(_ file: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }

    func permissions(in folder: URL) throws -> [String: [String]] {
        let data = try Data(contentsOf: folder.appendingPathComponent("config"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["permissions"] as? [String: [String]] ?? [:]
    }
}

let devinChecks: [Check] = [
    Check(name: "devin rules: every switch that is off is denied, and MCP always") {
        let desktop = URL(fileURLWithPath: "/Users/someone/Desktop")
        let off = DevinCLI.permissions(for: .allOff, desktop: desktop)
        try expectEqual(off.allow, [], "nothing allowed")
        try expectEqual(off.deny, ["read", "grep", "glob", "edit", "exec", "Fetch(*)",
                                   "Read(/Users/someone/Desktop/**)", "Write(/Users/someone/Desktop/**)", "mcp__*"],
                        "everything denied")
        let some = DevinCLI.permissions(for: AgentToolPolicy(enabled: [.readFiles, .githubAccess, .remember, .desktop]),
                                        desktop: desktop)
        try expectEqual(some.allow, ["read", "grep", "glob", "exec"], "read tools and the shell for GitHub")
        try expectEqual(some.deny, ["edit"] + AgentSandbox.privilegedDenyRules(tool: "exec") + ["Fetch(*)", "mcp__*"],
                        "the rest stays denied; Desktop allowed; privileged commands denied with the shell on")
        try expect(!DevinCLI.supportedCapabilities.contains(.remember), "no long-term memory switch")

        let args = DevinCLI.turnArguments(configFile: URL(fileURLWithPath: "/tmp/c.json"),
                                          promptFile: URL(fileURLWithPath: "/tmp/p.md"), continuing: false)
        try expect(args.contains("--permission-mode") && args.contains("normal"), "rules decide")
        try expect(!args.contains("dangerous") && !args.contains("autonomous") && !args.contains("--sandbox"), "never bypass")
        try expect(!args.contains("--continue") && args.last == "-p", "first turn is fresh print mode")
        try expect(DevinCLI.turnArguments(configFile: URL(fileURLWithPath: "/c"), promptFile: URL(fileURLWithPath: "/p"),
                                          continuing: true).contains("--continue"), "later turns continue")
    },

    Check(name: "devin kinds: a Devin orbital takes a brief, replies, and continues its folder") {
        let fake = try FakeDevinTurn()
        defer { fake.cleanup() }
        try expect(Subagents.kinds.contains("devin"), "Devin is an orbital kind")
        try expect(Seats.answeringAgents.contains("devin"), "Devin can take notes")
        try expect(Seats.pilotSeats(among: ["devin"]).isEmpty, "Devin is never pilot")
        var policy = AgentToolPolicy.allOff
        policy.set(AgentCapability.subagents, to: true)
        for seat in ["claude", "devin"] { try AgentToolStore(root: fake.root).save(policy, seat: seat) }
        let hub = SubagentHub(root: fake.root, schedule: { $0() })
        fake.dispatcher.subagentHub = hub
        defer { fake.dispatcher.subagentHub = nil }
        hub.register(fake.dispatcher)
        try expectEqual(hub.registeredSeats, ["devin"], "Devin registers as an executor")
        let reply = hub.handle(reply: "[[subagent: devin as Smoke]]\nCheck a greeting.",
                               caller: .pilot(seat: "claude"), callerPolicy: policy)
        try expectEqual(reply.notices, [], "Pilot's Devin tag accepted")
        let result = hub.store.waitingResults(queue: SubagentStore.pilotQueue).first
        try expectEqual(result?.result, "Devin did the work.\nPASSED", "headless reply captured")
        try expectEqual(result?.word, .passed, "result word recorded")
        guard let run = hub.store.node(path: "Smoke") else { throw CheckFailure(message: "Devin orbital was not stored") }
        try expectEqual(run.sessionID, DevinCLI.continueMarker, "continue marker saved")
        let folder = hub.store.workFolder(id: run.id)
        let startedIn = URL(fileURLWithPath: try fake.read("folder", in: folder).trimmingCharacters(in: .newlines))
        try expectEqual(startedIn.resolvingSymlinksInPath().path, folder.resolvingSymlinksInPath().path,
                        "process started in the orbital folder")
        let prompt = try fake.read("prompt", in: folder)
        try expect(prompt.contains("Check a greeting.") && prompt.contains("orbital"), "brief and orbital rules in the prompt file")
        let rules = try fake.permissions(in: folder)
        try expectEqual(rules["allow"] ?? ["?"], [], "switched-off tools are not allowed")
        try expect(rules["deny"]?.contains("exec") == true && rules["deny"]?.contains("edit") == true
                   && rules["deny"]?.contains("mcp__*") == true, "switched-off tools and MCP denied")
        let args = try fake.read("arguments", in: folder)
        try expect(!args.contains("--continue"), "first brief starts fresh")

        _ = hub.handle(reply: "[[subagent: Smoke]]\nFollow up.", caller: .pilot(seat: "claude"), callerPolicy: policy)
        let followup = try fake.read("arguments", in: folder)
        try expect(followup.contains("--continue\n"), "follow-up continues the folder's conversation")
    },

    Check(name: "devin dispatch: live notes get a reply, a lost conversation is restarted") {
        let fake = try FakeDevinTurn()
        defer { fake.cleanup() }
        let folder = fake.root.appendingPathComponent("agents/devin/workspace")
        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "Private context", isPrivate: true)
        try expect(!fake.dispatcher.hasWork(), "private notes do not wake Devin")
        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "hello")
        try expectEqual(fake.dispatcher.processInbox(), .replied(recipient: "owner"), "answered the sender")
        try expectEqual(fake.mailbox.pending(for: "owner").map(\.text), ["Devin did the work.\nPASSED"], "first turn is fresh")
        try expectEqual(fake.mailbox.pending(for: "devin").map(\.text), ["Private context"], "private note stays queued")
        _ = try fake.mailbox.take(for: "owner", where: { _ in true })

        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "again")
        try expectEqual(fake.dispatcher.processInbox(), .replied(recipient: "owner"), "second reply")
        let second = try fake.read("arguments", in: folder)
        try expect(second.contains("--continue\n"), "second note continues")
        _ = try fake.mailbox.take(for: "owner", where: { _ in true })

        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "STALE_MARKER")
        try expectEqual(fake.dispatcher.processInbox(), .replied(recipient: "owner"), "recovered")
        try expectEqual(fake.mailbox.pending(for: "owner").map(\.text), ["Devin did the work.\nPASSED"],
                        "fresh conversation after a lost one")
    },

    Check(name: "devin dispatch: a failed turn posts no links or tokens") {
        let fake = try FakeDevinTurn(status: 3)
        defer { fake.cleanup() }
        _ = try fake.mailbox.send(from: "owner", to: "devin", text: "hello")
        guard case .failed(let message) = fake.dispatcher.processInbox() else {
            throw CheckFailure(message: "Expected a failed turn")
        }
        try expect(message.contains("status 3"), "exit status reported")
        let posted = fake.mailbox.pending(for: "owner").map(\.text).joined(separator: "\n")
        try expect(!posted.contains("://") && !posted.contains("token"), "no sign-in link or token in notes")
    },
]

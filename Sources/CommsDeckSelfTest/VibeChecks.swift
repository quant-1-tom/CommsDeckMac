import CommsDeckCore
import Foundation

private struct FakeVibeTurn {
    let root: URL
    let dispatcher: VibeDispatcher
    let mailbox: Mailbox

    init(outcome: String = "finished", status: Int = 0) throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-vibe-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appendingPathComponent("vibe")
        let script = """
        #!/bin/sh
        set -eu
        printf '%s\\n' "$@" > ./arguments
        /bin/pwd -P > ./folder
        printf '%s' "${VIBE_TOOLS:-}" > ./vibe-tools
        printf '%s' "${VIBE_OUTSIDE_WORKDIR:-}" > ./vibe-outside
        /bin/cat > ./prompt
        rules=
        export_dir=
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --system-prompt-file) rules="$2"; shift ;;
                --output-dir) export_dir="$2"; shift ;;
            esac
            shift
        done
        /bin/cat "$rules" > ./rules
        printf '%s\\n' '{"outcome":"\(outcome)","session_id":"fake-session"}' > "$export_dir/export.json"
        printf 'Vibe did the work.\\nPASSED\\n'
        exit \(status)
        """
        try script.write(to: executable, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let mailbox = Mailbox(root: root)
        self.root = root
        self.mailbox = mailbox
        self.dispatcher = VibeDispatcher(mailbox: mailbox, cli: VibeCLI(home: root.appendingPathComponent("home"), executableURL: executable))
    }

    func read(_ file: String, in folder: URL) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(file), encoding: .utf8)
    }
}

let vibeChecks: [Check] = [
    Check(name: "vibe permissions: each switch maps to Vibe tool permissions, off stays blocked") {
        let desktop = URL(fileURLWithPath: "/Users/someone/Desktop", isDirectory: true)
        let switchTools: [AgentCapability: [String]] = [
            .readFiles: ["read_file"], .editFiles: ["edit", "write_file"],
            .runCommands: ["bash"], .useWeb: ["web_search", "web_fetch"],
        ]
        let allSwitchTools = Set(switchTools.values.flatMap { $0 })
        let everyPolicy: [AgentToolPolicy] = [.allOff] + AgentCapability.allCases.map { AgentToolPolicy(enabled: [$0]) }
            + [AgentToolPolicy(enabled: Set(AgentCapability.allCases))]
        for policy in everyPolicy {
            let permissions = VibeCLI.toolPermissions(for: policy)
            let enabled = VibeCLI.enabledTools(for: policy)
            for name in Set(permissions.keys).union(enabled) {
                try expect(VibeCLI.builtinToolNames.contains(name), "\(name) is spelled as Vibe spells it")
            }
            try expect(Set(permissions.values).isSubset(of: ["always", "never"]), "only always or never, never ask")
            for tool in allSwitchTools {
                try expect(permissions[tool] != nil, "\(tool) always gets an explicit permission")
            }
            for (capability, tools) in switchTools {
                let isOn = capability == .runCommands ? policy.grantsShell : policy.isEnabled(capability)
                for tool in tools {
                    try expectEqual(permissions[tool], isOn ? "always" : "never", "\(tool) follows \(capability.rawValue)")
                    try expectEqual(enabled.contains(tool), isOn, "\(tool) is offered only when \(capability.rawValue) is on")
                }
            }
            for tool in ["task", "skill", "git_bash", "powershell", "ask_user_question"] {
                try expectEqual(permissions[tool], "never", "\(tool) has no switch and stays off")
                try expect(!enabled.contains(tool), "\(tool) is never offered")
            }
            try expect(enabled.contains("todo"), "the to-do list is always there")

            let environment = VibeCLI.configEnvironment(for: policy)
            let decoded = try JSONSerialization.jsonObject(with: Data((environment["VIBE_TOOLS"] ?? "").utf8))
                as? [String: [String: Any]]
            try expectEqual(decoded?.mapValues { ($0["permission"] as? String) ?? "" }, permissions, "VIBE_TOOLS is the same map")
            // Vibe's bash rules ask about a recursive read while this list has entries,
            // and a headless turn refuses every ask: an on shell sends it empty.
            let sensitive = decoded?["bash"]?["sensitive_file_patterns"] as? [String]
            try expectEqual(sensitive, policy.grantsShell ? [] : nil, "recursive grep is not refused when the shell is on")
            try expect(decoded?.keys.contains("grep") == false && !enabled.contains("grep"),
                       "Vibe has no separate grep tool; it searches through bash")
            let rules = VibeCLI.turnRules("BASE", policy: policy)
            try expect(rules.hasPrefix("BASE"), "the app's rules come first")
            try expectEqual(rules.contains("tee -a .commsdeck-notes/"), policy.grantsShell,
                            "the shell advice (tee, not redirection) is added only when the shell is on")
            try expectEqual(environment["VIBE_OUTSIDE_WORKDIR"], "deny", "outside paths refused")
            try expectEqual(environment["VIBE_BYPASS_TOOL_PERMISSIONS"], "false", "no bypass")
            try expectEqual(environment["VIBE_ENABLE_AUTO_APPROVE"], "false", "auto-approve unavailable")
            try expectEqual(environment["VIBE_ENABLE_MCP"], "false", "no MCP servers")
            try expectEqual(environment["VIBE_ENABLE_CONNECTORS"], "false", "no connectors")
            try expectEqual(environment["VIBE_ENABLE_SUBAGENTS"], "false", "no Vibe-native subagents")

            let args = VibeCLI.turnArguments(workspace: URL(fileURLWithPath: "/tmp/w"), rulesFile: URL(fileURLWithPath: "/tmp/r"),
                                             outputDirectory: URL(fileURLWithPath: "/tmp/o"), seconds: 30,
                                             policy: policy, desktop: desktop)
            try expect(args.contains("--approval-policy") && args[args.firstIndex(of: "--approval-policy")! + 1] == "ask",
                       "approval policy is ask")
            try expect(!args.contains("--auto-approve") && !args.contains("--yolo") && !args.contains("--trust"), "no bypass flags")
            try expectEqual(args.contains(desktop.path), policy.isEnabled(.desktop), "Desktop is added only when its switch is on")
            let offered = args.indices.filter { args[$0] == "--enabled-tools" }.map { args[$0 + 1] }
            try expectEqual(offered, enabled, "--enabled-tools matches the switches")
        }
        try expectEqual(VibeCLI.toolPermissions(for: AgentToolPolicy(enabled: [.githubAccess]))["bash"], "always",
                        "GitHub access brings shell commands, as for the other agents")
        try expectEqual(VibeCLI.toolPermissions(for: .allOff).values.filter { $0 == "always" }.count, 0,
                        "everything off grants nothing")
        try expect(!VibeCLI.supportedCapabilities.contains(.remember), "no long-term memory switch")
    },

    Check(name: "vibe kinds: a Vibe orbital is offered and its result reaches the Pilot") {
        let fake = try FakeVibeTurn()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        try expectEqual(Subagents.kinds, ["claude", "codex", "grok", "vibe", "devin"], "orbital kinds in briefs")
        try expect(Seats.answeringAgents.contains("vibe"), "Vibe can take notes")
        var policy = AgentToolPolicy.allOff
        policy.set(AgentCapability.subagents, to: true)
        for seat in ["claude", "vibe"] { try AgentToolStore(root: fake.root).save(policy, seat: seat) }
        let hub = SubagentHub(root: fake.root, schedule: { $0() })
        fake.dispatcher.subagentHub = hub
        defer { fake.dispatcher.subagentHub = nil }
        hub.register(fake.dispatcher)
        try expectEqual(hub.registeredSeats, ["vibe"], "Vibe registers as an executor")
        let reply = hub.handle(reply: "[[subagent: vibe as Smoke]]\nCheck a greeting.\nTime budget seconds: 17\nToken budget: 12345",
                               caller: .pilot(seat: "claude"), callerPolicy: policy)
        try expectEqual(reply.notices, [], "Pilot's Vibe tag accepted")
        let result = hub.store.waitingResults(queue: SubagentStore.pilotQueue).first
        try expectEqual(result?.result, "Vibe did the work.\nPASSED", "headless reply captured")
        try expectEqual(result?.word, .passed, "result word recorded")
        guard let run = hub.store.node(path: "Smoke") else { throw CheckFailure(message: "Vibe orbital was not stored") }
        try expectEqual(run.sessionID, "fake-session", "the export provides the session")
        let folder = hub.store.workFolder(id: run.id)
        let args = try fake.read("arguments", in: folder)
        try expect(args.contains("--prompt\n--output\ntext\n"), "headless text output")
        let replyLimit = Int(ReplyTimeLimit.seconds(root: fake.root))
        try expect(args.contains("--time-limit\n\(replyLimit)\n"), "the app's reply time limit, not a brief line, is passed to Vibe")
        try expect(!args.contains("--max-tokens"), "no token cap is passed to Vibe")
        try expect(args.contains("--workdir\n\(folder.path)\n"), "explicit orbital working directory")
        // Resolve both sides: `pwd -P` reports /private/var, while Foundation's
        // resolvingSymlinksInPath() maps /private/var back to /var.
        let startedIn = URL(fileURLWithPath: try fake.read("folder", in: folder).trimmingCharacters(in: .newlines))
        try expectEqual(startedIn.resolvingSymlinksInPath().path,
                        folder.resolvingSymlinksInPath().path, "process started in the orbital folder")
        try expect(!args.contains("\nbash\n") && !args.contains("\nread_file\n") && !args.contains("\ntask\n"),
                   "off-policy tools and native delegation stay disabled")
        try expect(args.contains("--approval-policy\nask\n") && !args.contains("accept-edits")
                   && !args.contains("auto-approve") && !args.contains("--yolo"),
                   "the approval policy grants nothing; the per-turn permissions decide")
        let toolsJSON = try fake.read("vibe-tools", in: folder)
        let sent = try JSONSerialization.jsonObject(with: Data(toolsJSON.utf8)) as? [String: [String: String]]
        try expectEqual(sent?["bash"]?["permission"], "never", "the turn's environment carries an off shell switch")
        try expectEqual(try fake.read("vibe-outside", in: folder), "deny", "paths outside the workspace are refused")
        let prompt = try fake.read("prompt", in: folder)
        try expect(prompt.contains("Check a greeting."), "brief sent over stdin")
        let rules = try fake.read("rules", in: folder)
        try expect(rules.contains("orbital"), "orbital rules supplied to Vibe")
        try expect(!rules.contains(VibeCLI.shellRules), "no shell advice when the shell switch is off")

        _ = hub.handle(reply: "[[subagent: Smoke]]\nFollow up.", caller: .pilot(seat: "claude"), callerPolicy: policy)
        let followupArgs = try fake.read("arguments", in: folder)
        try expect(followupArgs.contains("--resume\nfake-session\n"), "follow-up resumes the exported session")
    },

    Check(name: "vibe dispatch: FYI and private notes wait, then a live note gets a reply") {
        let fake = try FakeVibeTurn()
        defer { try? FileManager.default.removeItem(at: fake.root) }
        _ = try fake.mailbox.send(from: "owner", to: "vibe", text: "Quiet context", quiet: true)
        _ = try fake.mailbox.send(from: "owner", to: "vibe", text: "Private context", isPrivate: true)
        try expect(!fake.dispatcher.hasWork(), "private and FYI do not wake Vibe")
        try expectEqual(fake.dispatcher.processInbox(), .nothingToDo(heldPrivate: 1), "private note is held")
        _ = try fake.mailbox.send(from: "owner", to: "vibe", text: "Please answer.")
        try expect(fake.dispatcher.hasWork(), "live note wakes Vibe")
        try expectEqual(fake.dispatcher.processInbox(), .replied(recipient: "owner"), "answered the sender")
        try expectEqual(fake.mailbox.pending(for: "vibe").map(\.text), ["Private context"], "private note remains queued")
        let folder = fake.root.appendingPathComponent("agents/vibe/workspace")
        let prompt = try fake.read("prompt", in: folder)
        try expect(prompt.contains("Quiet context") && !prompt.contains("Private context"), "only deliverable notes reach Vibe")
    },

    Check(name: "vibe dispatch: CLI deadline, token limit and cancellation are reported") {
        for (outcome, word, budget) in [("deadline", ResultWord.timeout as ResultWord?, "time"),
                                        ("token_limit", nil, "token")] {
            let fake = try FakeVibeTurn(outcome: outcome, status: 3)
            defer { try? FileManager.default.removeItem(at: fake.root) }
            let cancellation = TurnCancellation()
            let request = SubagentTurnRequest(
                role: .suborbital(orbitalPath: "Audit", orbitalKind: "claude"), name: "Audit/Smoke",
                task: "Check the budget.", policy: .allOff, workspace: fake.root.appendingPathComponent("work"),
                sessionID: nil, cancellation: cancellation
            )
            guard case .failure(let failure) = fake.dispatcher.runSubagentTurn(request) else {
                throw CheckFailure(message: "Expected Vibe to report its \(budget) limit")
            }
            try expectEqual(failure.word, word, "runner result word")
            try expect(failure.message.contains("\(budget) budget"), "which limit ended the turn")
            cancellation.cancel()
            guard case .failure(let cancelled) = fake.dispatcher.runSubagentTurn(request) else {
                throw CheckFailure(message: "Expected cancellation")
            }
            try expectEqual(cancelled.word, .cancelled, "cancelled turn")
        }
    },
]

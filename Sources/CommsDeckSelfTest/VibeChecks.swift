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
        let prompt = try fake.read("prompt", in: folder)
        try expect(prompt.contains("Check a greeting."), "brief sent over stdin")
        let rules = try fake.read("rules", in: folder)
        try expect(rules.contains("orbital"), "orbital rules supplied to Vibe")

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

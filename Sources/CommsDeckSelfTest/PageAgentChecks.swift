//
//  PageAgentChecks.swift
//  CommsDeckSelfTest
//
//  The lasting Browser, Social Media and Research Mode orbitals. Crew records, threads and send routes are
//  tested on a temporary mailbox; the views live in the app target, so they are read as source.
//

import CommsDeckCore
import Foundation

private func pageAgentSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
        throw CheckFailure(message: "cannot read \(path); run the self-checks from the package root")
    }
    return text.components(separatedBy: "\n").map { line -> String in
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }.joined(separator: "\n")
}

private func expectThrowsAny(_ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw CheckFailure(message: "expected an error")
}

let pageAgentChecks: [Check] = [

    Check(name: "page orbitals: Browser, Social Media and Research Mode each show their own orbital; other pages keep the inspector") {
        let content = try pageAgentSource("Sources/CommsDeck/ContentView.swift")
        try expect(content.contains("if let source = DeckViewModel.pageSource(for: model.selectedSection)"), "ContentView does not route by source")
        try expect(content.contains("PageAgentColumnView(model: model, source: source)"), "ContentView does not show the source's column")
        try expect(content.contains("DeliveryInspectorView(model: model)"), "ContentView dropped the inspector")
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("case .browser: return .browser"), "Browser does not map to its orbital")
        try expect(model.contains("case .socialMedia: return .socialMedia"), "Social Media does not map to its orbital")
        try expect(model.contains("case .research: return .research"), "Research Mode does not map to its orbital")
        try expect(model.contains("default: return nil"), "other pages would show a page orbital")
        try expectEqual(PageSource.allCases.map(\.title), ["Browser", "Social Media", "Research Mode"],
                        "three sources, Research Mode appended last")
        try expectEqual(PageSource.allCases.map(\.orbitalName), ["Browser", "SocialMedia", "Research"], "crew names")
    },

    Check(name: "page orbitals: the column starts no CLI and Social Media has no agent-start code") {
        let view = try pageAgentSource("Sources/CommsDeck/PageAgentColumnView.swift")
        for banned in ["Process(", "spawn", ".turn.", "subagentHub", "AgentCLI", "Dispatcher", "launch", "ensureOrbital"] {
            try expect(!view.contains(banned), "the column view contains \(banned)")
        }
        try expect(view.contains("model.sendPageNote(source)"), "Send does not use the model route")
        try expect(view.contains("model.sendPageNoteToPilot(source)"), "Send to pilot does not use the model route")
        let social = try pageAgentSource("Sources/CommsDeck/SocialMediaView.swift")
        try expect(!social.contains("PageAgent") && !social.contains("PageSource"), "SocialMediaView holds page orbital code")
        let research = try pageAgentSource("Sources/CommsDeck/ResearchView.swift")
        try expect(!research.contains("PageAgent") && !research.contains("PageSource"), "ResearchView holds page orbital code")
    },

    Check(name: "page orbitals: seat prefers a ready non-pilot seat, and the owner's ready choice wins") {
        let ready = ["codex", "claude", "grok"]
        let seat = PageAgent.seat(chosen: nil, readySeats: ready, activePilot: "codex", usage: [:])
        try expect(seat != nil && seat != "codex", "the orbital took the pilot seat while another was ready")
        try expectEqual(PageAgent.seat(chosen: "grok", readySeats: ready, activePilot: "codex", usage: [:]), "grok", "owner choice")
        try expectEqual(PageAgent.seat(chosen: "vibe", readySeats: ["claude"], activePilot: "codex", usage: [:]), "claude", "an unready choice falls back")
        try expectEqual(PageAgent.seat(chosen: nil, readySeats: ["codex"], activePilot: "codex", usage: [:]), "codex", "falls back to the only seat")
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("var pageAgentSeatChoices: [String] { readyPilotSeats }"), "seat menu does not use the pilot's ready seats")
        try expect(model.contains("UserDefaults.standard.set(seat, forKey: source.seatDefaultsKey)"), "the owner's choice is not remembered")
        try expectEqual(Set(PageSource.allCases.map(\.seatDefaultsKey)).count, PageSource.allCases.count, "each source remembers its own seat")
        try expectEqual(Set(PageSource.allCases.map(\.via)).count, PageSource.allCases.count, "each source has its own thread mark")
    },

    Check(name: "page orbitals: two lasting orbitals by source name, idle, pinned, and kept across expiry and page changes") {
        try withTemporaryMailbox { mailbox in
            let store = SubagentStore(root: mailbox.root)
            let browser = try expectSome(PageAgent.ensureOrbital(.browser, seat: "claude", pilotSeat: "codex", store: store), "Browser created")
            let social = try expectSome(PageAgent.ensureOrbital(.socialMedia, seat: "grok", pilotSeat: "codex", store: store), "Social Media created")
            try expectEqual(store.orbitals().map(\.name).sorted(), ["Browser", "SocialMedia"], "two orbitals named for their sources")
            try expect(browser.pinned && social.pinned, "both are pinned")
            try expect(browser.status == .idle && browser.token == nil, "no turn was started")
            try expectEqual(store.flightLog.entries().count, 0, "nothing was launched")
            let again = PageAgent.ensureOrbital(.browser, seat: "codex", pilotSeat: "codex", store: store)
            try expectEqual(again?.id, browser.id, "a second ensure keeps the same orbital")
            try expectEqual(again?.target, "claude", "a second ensure keeps the seat")
            store.expire(now: Date().addingTimeInterval(86_400))
            try expectEqual(PageAgent.orbital(.browser, store: store)?.id, browser.id, "Browser outlives expiry")
            try expectEqual(PageAgent.orbital(.socialMedia, store: store)?.id, social.id, "Social Media outlives expiry")
            let moved = store.retarget(id: browser.id, to: "codex")
            try expectEqual(moved?.target, "codex", "the owner can move the seat")
            try expectEqual(moved?.id, browser.id, "moving the seat keeps the orbital")
            let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
            try expect(!model.contains("closeSubagent(id: orbital") && !model.contains("store.close"), "the model never closes a page orbital")
        }
    },

    Check(name: "page orbitals: each thread is separate from Mission Control and from the other source") {
        try withTemporaryMailbox { mailbox in
            let browserNote = try PageAgent.send("Check this tab", source: .browser, to: "claude", mailbox: mailbox)
            try expectEqual(mailbox.pending(for: "claude"), [browserNote], "queued in the seat inbox")
            try expect(browserNote.text.hasPrefix("[Browser]"), "the note names its source")
            let socialNote = try PageAgent.send("Draft a post", source: .socialMedia, to: "claude", mailbox: mailbox)
            let feedNote = try mailbox.send(from: Seats.owner, to: Seats.pilot, text: "mission control")
            let timeline = mailbox.timeline()
            let browser = PageAgent.thread(timeline, for: .browser, orbital: nil, exchanges: [])
            let social = PageAgent.thread(timeline, for: .socialMedia, orbital: nil, exchanges: [])
            try expectEqual(browser.map(\.id), [browserNote.id], "Browser thread holds only Browser notes")
            try expectEqual(social.map(\.id), [socialNote.id], "Social Media thread holds only Social Media notes")
            let feed = timeline.filter(PageAgent.showsInMissionControl)
            try expectEqual(feed.map(\.id), [feedNote.id], "neither thread is the Mission Control feed")
            try expectThrowsAny { _ = try PageAgent.send("  ", source: .browser, to: "claude", mailbox: mailbox) }
        }
    },

    Check(name: "page orbitals: Send to pilot reaches the pilot inbox labelled with the source name") {
        try withTemporaryMailbox { mailbox in
            let note = try PageAgent.sendToPilot("Need a decision", source: .socialMedia, seat: "claude", mailbox: mailbox)
            try expectEqual(mailbox.pending(for: Seats.pilot), [note], "queued in the pilot inbox")
            try expect(note.text.hasPrefix("From the Social Media orbital (Claude):"), "labelled with the source")
            try expect(PageAgent.showsInMissionControl(note), "shows in Mission Control")
            try expectEqual(PageAgent.source(of: note), .socialMedia, "also on the Social Media thread")
        }
    },

    Check(name: "page orbitals: a pilot note addressed to a source shows on its thread without @page-agent") {
        try withTemporaryMailbox { mailbox in
            let toBrowser = try mailbox.send(from: "grok", to: Seats.owner, via: Seats.pilot, text: "Browser: go ahead")
            let toSocial = try mailbox.send(from: "grok", to: Seats.owner, via: Seats.pilot, text: "@Social Media hold the post")
            let plain = try mailbox.send(from: "grok", to: Seats.owner, via: Seats.pilot, text: "Browser-based tools look fine")
            let timeline = mailbox.timeline()
            try expectEqual(PageAgent.thread(timeline, for: .browser, orbital: nil, exchanges: []).map(\.id), [toBrowser.id], "Browser reply")
            try expectEqual(PageAgent.thread(timeline, for: .socialMedia, orbital: nil, exchanges: []).map(\.id), [toSocial.id], "Social Media reply")
            try expect(PageAgent.showsInMissionControl(plain), "an ordinary pilot note stays in the feed")
            try expect(!PageAgent.showsInMissionControl(toBrowser), "an addressed note stays on its thread")

            let store = SubagentStore(root: mailbox.root)
            let orbital = try expectSome(PageAgent.ensureOrbital(.browser, seat: "claude", pilotSeat: "grok", store: store), "Browser created")
            let exchange = SubagentExchange(task: "Summarise the open tab", result: "Done.", succeeded: true,
                                            time: Date().timeIntervalSince1970 + 5, started: Date().timeIntervalSince1970 + 1)
            let thread = PageAgent.thread(timeline, for: .browser, orbital: orbital, exchanges: [exchange])
            try expectEqual(thread.map(\.text), ["Browser: go ahead", "Summarise the open tab", "Done."], "crew work joins the thread in order")
            try expectEqual(thread[1].from, "grok", "the task is from the pilot")
            let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
            try expect(model.contains("notes.filter(PageAgent.showsInMissionControl)"), "the feed does not exclude page threads")
            try expect(model.contains("PageAgent.thread(timeline, for: source"), "the model does not build per-source threads")
        }
    },

    Check(name: "page orbitals: each has a Memory page entry with its own step notes") {
        try withTemporaryMailbox { mailbox in
            let store = SubagentStore(root: mailbox.root)
            let browser = try expectSome(PageAgent.ensureOrbital(.browser, seat: "claude", pilotSeat: "grok", store: store), "Browser created")
            _ = PageAgent.ensureOrbital(.socialMedia, seat: "codex", pilotSeat: "grok", store: store)
            let notes = store.workFolder(id: browser.id).appendingPathComponent(AgentBriefing.orbitalNotesFolder)
            try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
            try "Opened the tab\n".write(to: notes.appendingPathComponent("Browser.md"), atomically: true, encoding: .utf8)
            let memory = PageAgent.memory(root: mailbox.root)
            try expectEqual(memory.map(\.source), [.browser, .socialMedia, .research], "one Memory entry per source")
            try expectEqual(memory[0].orbital?.id, browser.id, "Browser's entry is its orbital")
            try expectEqual(memory[0].documents.map(\.file.lastPathComponent), ["Browser.md"], "Browser's own notes")
            try expect(memory[1].documents.isEmpty, "Social Media does not show Browser's notes")
            try expect(memory[2].documents.isEmpty && memory[2].orbital == nil, "Research Mode has no orbital or notes yet")
            try expect(store.memoryRuns(tasks: []).contains { $0.path == "Browser" }, "Browser has a memory run")
            let view = try pageAgentSource("Sources/CommsDeck/MemoryView.swift")
            try expect(view.contains("PageAgent.memory(root: root)") && view.contains("heading(\"Page orbitals\")"), "Memory page lists page orbitals")
        }
    },

    Check(name: "page orbitals: Research Mode has its own lasting Research orbital and thread") {
        try withTemporaryMailbox { mailbox in
            let store = SubagentStore(root: mailbox.root)
            _ = PageAgent.ensureOrbital(.browser, seat: "claude", pilotSeat: "codex", store: store)
            _ = PageAgent.ensureOrbital(.socialMedia, seat: "grok", pilotSeat: "codex", store: store)
            let research = try expectSome(PageAgent.ensureOrbital(.research, seat: "claude", pilotSeat: "codex", store: store), "Research created")
            try expectEqual(research.name, "Research", "crew name is Research")
            try expect(research.pinned && research.status == .idle && research.token == nil, "pinned, idle, no turn started")
            try expectEqual(PageSource.standing(research), .research, "it is a standing page orbital")
            try expectEqual(store.orbitals().map(\.name).sorted(), ["Browser", "Research", "SocialMedia"], "three orbitals")
            let note = try PageAgent.send("Find fMRI reviews", source: .research, to: "claude", mailbox: mailbox)
            try expect(note.text.hasPrefix("[Research Mode]"), "the note names its source")
            let reply = try mailbox.send(from: "grok", to: Seats.owner, via: Seats.pilot, text: "Research: start with 2020 onwards")
            let plain = try mailbox.send(from: "grok", to: Seats.owner, via: Seats.pilot, text: "Researchers agree")
            let timeline = mailbox.timeline()
            try expectEqual(PageAgent.thread(timeline, for: .research, orbital: nil, exchanges: []).map(\.id), [note.id, reply.id],
                            "Research thread holds its note and the addressed reply")
            try expect(PageAgent.thread(timeline, for: .browser, orbital: nil, exchanges: []).isEmpty, "Browser thread unchanged")
            try expect(PageAgent.showsInMissionControl(plain), "an ordinary note stays in the feed")
            let toPilot = try PageAgent.sendToPilot("Shortlist ready", source: .research, seat: "claude", mailbox: mailbox)
            try expect(toPilot.text.hasPrefix("From the Research Mode orbital (Claude):"), "labelled with the source")
        }
    },

    Check(name: "page orbitals: Account Usage shows only on Mission Control and Settings") {
        try expectEqual(DeliveryInspectorLayout.panels(onComms: false, showsUsage: false, hasFocusedSeat: true), [], "no usage elsewhere")
        try expectEqual(DeliveryInspectorLayout.panels(onComms: true, showsUsage: true, hasFocusedSeat: false), [.accountUsage], "usage on Mission Control")
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("section == .comms || section == .settings"), "usage is not limited to Mission Control and Settings")
        let inspector = try pageAgentSource("Sources/CommsDeck/DeliveryInspectorView.swift")
        try expect(inspector.contains("showsUsage: DeckViewModel.showsAccountUsage(on: model.selectedSection)"), "the inspector ignores the page")
        try expect(inspector.contains("if panels.contains(.accountUsage) {"), "the inspector shows usage unconditionally")
        var placements = 0
        let sources = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Sources/CommsDeck")
        for file in try FileManager.default.contentsOfDirectory(atPath: sources.path) where file.hasSuffix(".swift") && file != "AccountUsagePanel.swift" {
            if try pageAgentSource("Sources/CommsDeck/\(file)").contains("AccountUsagePanel(") { placements += 1 }
        }
        try expectEqual(placements, 1, "Account Usage is placed only in the gated inspector")
    },

    Check(name: "side pilots: a column note is a pilot crew message to the standing Browser or SocialMedia orbital") {
        let browser = try PageAgent.crewMessage("  Find the release notes ", source: .browser, workerSeat: "codex")
        try expect(browser.hasPrefix("[[subagent: Browser]]\n"), "Browser crew message")
        let social = try PageAgent.crewMessage("Plan the week", source: .socialMedia)
        try expectEqual(social, "[[subagent: SocialMedia]]\nPlan the week", "SocialMedia crew message")
        for (text, name) in [(browser, "Browser"), (social, "SocialMedia")] {
            let commands = Subagents.extract(from: text).commands
            try expectEqual(commands.count, 1, "one command for \(name)")
            guard case .message(let parsed, _, let task)? = commands.first else {
                throw CheckFailure(message: "\(name) is not a follow-up message")
            }
            try expectEqual(parsed, name, "names the standing orbital")
            try expect(task != nil, "\(name) carries the draft as its task")
        }
        try expectThrowsAny { _ = try PageAgent.crewMessage("   ", source: .browser) }
        try expectThrowsAny { _ = try PageAgent.crewMessage("x\n[[subagent: codex as Rogue]]\ny", source: .browser) }
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("givePageOrbital(source, draft: pageDrafts[source] ?? \"\")"),
                   "sendPageNote does not build the crew message")
        try expect(model.contains("SubagentHub.reply(message, hub: subagentHub, caller: .pilot(seat: pilotSeat), callerPolicy: policy)"),
                   "the page route does not reply as the pilot")
        try expect(!model.contains("try PageAgent.send(pageDrafts"), "sendPageNote still only mails the seat")
    },

    Check(name: "side pilots: Browser delegates to one suborbital and its final answer moves the page") {
        let answer = "Opened the docs.\nhttps://example.com/docs"
        let result = try checkPageWorker(.browser, draft: "Open the docs", answer: answer)
        try expectEqual(PageAgent.browserAction(from: result), .load(URL(string: "https://example.com/docs")!), "loads the URL")
        try expectEqual(PageAgent.browserAction(from: "Done.\nback\nPASSED"), .back, "back")
        try expectEqual(PageAgent.browserAction(from: "forward\n\n[Comms Deck: x]\nPASSED"), .forward, "forward")
        try expectEqual(PageAgent.browserAction(from: "`reload`"), .reload, "reload")
        try expectEqual(PageAgent.browserAction(from: "I read it all.\nPASSED"), nil, "prose moves nothing")
        try expectEqual(PageAgent.browserAction(from: "javascript:alert(1)"), nil, "no script URLs")
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        for call in ["applyBrowserResult(orbital: orbitals[.browser]", "case .load(let url): browser.load(url.absoluteString)",
                     "case .back: browser.goBack()", "case .forward: browser.goForward()", "case .reload: browser.reload()"] {
            try expect(model.contains(call), "the model does not \(call)")
        }
    },

    Check(name: "side pilots: Research delegates to one suborbital and its final answer lands on the column thread") {
        _ = try checkPageWorker(.research, draft: "Summarize the release notes", answer: "The release adds export.")
    },

    Check(name: "side pilots: a Social Media helper is a suborbital of SocialMedia and its answer lands as a draft") {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("comms-deck-side-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try sidePilotTools(root: root, seats: ["grok", "claude", "codex"])
        let store = SocialMediaStore.sample()
        guard let manager = store.manager(for: "@Quantshell"), let account = store.accounts.first else {
            throw CheckFailure(message: "no @Quantshell manager")
        }
        let task = manager.orbitalHelperTask(kind: .codex, job: .draftPost, account: account, brief: "December recap")
        let tag = manager.helperTag(kind: .codex, job: .draftPost, account: account, brief: "December recap")
        let message = try PageAgent.crewMessage(task, source: .socialMedia)
        try expectEqual(Subagents.extract(from: message).commands.count, 1, "the fenced helper tag does not start a pilot orbital")
        let hub = SubagentHub(root: root, schedule: { $0() })
        hub.register(ScriptedSeat(seat: "claude") { _, count in count == 1 ? tag : "Our December recap is live.\nPASSED" })
        hub.register(ScriptedSeat(seat: "codex") { _, _ in "Our December recap is live.\nPASSED" })
        let social = try expectSome(PageAgent.ensureOrbital(.socialMedia, seat: "claude", pilotSeat: "grok", store: hub.store), "SocialMedia")
        _ = SubagentHub.reply(message, hub: hub, caller: .pilot(seat: "grok"),
                              callerPolicy: AgentToolStore(root: root).load(seat: "grok"))
        try expectEqual(hub.store.orbitals().map(\.id), [social.id], "the helper took no orbital slot")
        let helper = try expectSome(hub.store.all().first { $0.name == manager.helperName(for: .draftPost) }, "helper started")
        try expectEqual(helper.parent, SubagentStore.parentValue(forOrbital: social.id), "the helper is SocialMedia's suborbital")
        let transcript = hub.store.transcript(id: social.id)
        try expectEqual(transcript.map { $0.kind ?? .final }, [.interim, .final], "interim, then woken with the helper's result")
        try expectEqual(PageAgent.answerText(transcript[1].result), "Our December recap is live.", "the answer text lands without the result word")
        let model = try pageAgentSource("Sources/CommsDeck/DeckViewModel.swift")
        for call in ["manager.orbitalHelperTask(kind: kind, job: job, account: account, brief: brief)",
                     "givePageOrbital(.socialMedia, message: message)", "socialMedia.addHelperDraft(accountID: pending.accountID",
                     "socialMedia.addStrategyNote(identity: pending.identity"] {
            try expect(model.contains(call), "the model is missing \(call)")
        }
        for banned in ["publish(", "URLSession"] {
            try expect(!model.contains(banned), "the model contains \(banned)")
        }
    },
]

private func checkPageWorker(_ source: PageSource, draft: String, answer: String) throws -> String {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("comms-deck-side-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let tools = AgentToolStore(root: root)
    let fullPolicy = AgentToolPolicy(enabled: [.subagents, .useWeb, .runCommands, .githubAccess])
    for seat in ["grok", "claude", "codex"] { try tools.save(fullPolicy, seat: seat) }
    let hub = SubagentHub(root: root, schedule: { $0() })
    let workerName = "\(source.orbitalName)Work"
    let workerSeat = PageAgent.workerSeat(standingSeat: "claude", readySeats: ["claude", "codex"], usage: [:])
    try expectEqual(workerSeat, "codex", "the standing seat cannot be elected")
    try expectEqual(PageAgent.workerSeat(standingSeat: "claude", readySeats: ["claude"], usage: [:]), nil,
                    "no fallback to the standing seat")
    do {
        _ = try PageAgent.crewMessage(draft, source: source)
        throw CheckFailure(message: "dispatch built a message without a worker seat")
    } catch PageAgent.PageCrewError.noWorkerSeat(source) {}
    let tag = "[[subagent: codex as \(workerName)]]"
    let message = try PageAgent.crewMessage(draft, source: source, workerSeat: workerSeat)
    try expect(message.contains("```\n\(tag)\n```"), "the worker tag is fenced")
    try expectEqual(Subagents.extract(from: message).commands.count, 1, "one pilot command")
    hub.register(ScriptedSeat(seat: "claude") { task, count in
        if count == 1, task.contains(tag), task.hasSuffix(draft) { return "\(tag)\n\(draft)" }
        if task.hasPrefix(Subagents.wakeTaskHeader), task.contains("\nResult:\n\(answer)") {
            return "\(answer)\nPASSED"
        }
        return "Invalid coordinator task.\nFAILED"
    })
    hub.register(ScriptedSeat(seat: "codex", checkPolicy: { policy in
        !policy.isEnabled(.useWeb) && !policy.grantsShell && !policy.grantsGitHub
    }) { task, _ in task == draft ? "\(answer)\nPASSED" : "Wrong worker task.\nFAILED" })
    let orbital = try expectSome(PageAgent.ensureOrbital(source, seat: "claude", pilotSeat: "grok", store: hub.store),
                                 source.orbitalName)
    let reply = SubagentHub.reply(message, hub: hub, caller: .pilot(seat: "grok"), callerPolicy: fullPolicy)
    try expectEqual(reply, "", "the hub accepted the task")
    try expectEqual(hub.store.orbitals().map(\.id), [orbital.id], "only the standing orbital is at pilot level")
    let workers = hub.store.all().filter { $0.parent == SubagentStore.parentValue(forOrbital: orbital.id) }
    try expectEqual(workers.map(\.name), [workerName], "exactly one worker belongs to the standing orbital")
    try expectEqual(workers.first?.target, workerSeat, "the worker used the elected seat")
    let transcript = hub.store.transcript(id: orbital.id)
    try expectEqual(transcript.map { $0.kind ?? .final }, [.interim, .final], "interim dispatch and final relay")
    let thread = PageAgent.thread([], for: source, orbital: orbital, exchanges: transcript)
    let final = try expectSome(thread.last, "column thread result")
    try expectEqual(final.kind, .result(succeeded: true), "the final relay succeeded")
    try expectEqual(PageAgent.answerText(final.text), answer, "the final relay carries the worker answer")
    return final.text
}

/// Sub-agents on for each seat, so the pilot and the orbital may give work.
private func sidePilotTools(root: URL, seats: [String]) throws {
    var on = AgentToolPolicy.allOff
    on.set(AgentCapability.subagents, to: true)
    for seat in seats { try AgentToolStore(root: root).save(on, seat: seat) }
}

/// Answers each turn with a scripted reply: (task, turn number from 1).
private final class ScriptedSeat: SubagentExecutor, @unchecked Sendable {
    let seatID: String
    private let lock = NSLock()
    private var count = 0
    private let answer: (String, Int) -> String
    private let checkPolicy: (AgentToolPolicy) -> Bool

    init(seat: String, checkPolicy: @escaping (AgentToolPolicy) -> Bool = { _ in true },
         answer: @escaping (String, Int) -> String) {
        seatID = seat
        self.answer = answer
        self.checkPolicy = checkPolicy
    }

    func runSubagentTurn(task: String, caller: String, policy: AgentToolPolicy, workspace: URL,
                         sessionID: String?) -> Result<SubagentTurnOutput, SubagentFailure> {
        guard checkPolicy(policy) else { return .failure(SubagentFailure("Unexpected worker tool policy.")) }
        let turn: Int = lock.withLock { count += 1; return count }
        return .success(SubagentTurnOutput(text: answer(task, turn), sessionID: "s-\(turn)"))
    }
}

private func expectSome<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil") }
    return value
}

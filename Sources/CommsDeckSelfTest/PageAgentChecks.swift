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
]

private func expectSome<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil") }
    return value
}

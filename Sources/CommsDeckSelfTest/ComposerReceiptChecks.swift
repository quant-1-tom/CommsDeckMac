//
//  ComposerReceiptChecks.swift
//  CommsDeckSelfTest
//
//  UI-03: before Send the owner sees the attachment preview, the collapsed note of what
//  leaves this Mac, and Copy; Return sends (no Send button, To: row or Quiet/Private switches); delivery receipts show only for the selected Comms note and never
//  on unrelated sections. The layout and wording are driven through `DeliveryInspectorLayout`
//  and `ComposerDestination` (CommsDeckCore); the view wiring is read as source, so run the
//  suite from the package root. Each source check fails if a required route is removed.
//

import CommsDeckCore
import Foundation

/// The file's text with `//` comments removed, so a comment cannot satisfy a check.
private func composerSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
        throw CheckFailure(message: "cannot read \(path); run the self-checks from the package root")
    }
    return text.components(separatedBy: "\n").map { line -> String in
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }.joined(separator: "\n")
}

private func composerRegion(_ source: String, from start: String, to end: String) throws -> Substring {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else {
        throw CheckFailure(message: "source region \(start) … \(end) not found")
    }
    return source[a.lowerBound..<b.lowerBound]
}

private func requireRoutes(_ region: Substring, _ routes: [String], in place: String) throws {
    for route in routes {
        try expect(region.contains(route), "\(place) is missing required route: \(route)")
    }
}

let composerReceiptChecks: [Check] = [
    Check(name: "UI-03: inspector shows account usage, and the seat state only on Comms") {
        let other = DeliveryInspectorLayout.panels(onComms: false, hasFocusedSeat: true)
        try expectEqual(other, [.accountUsage], "non-Comms sections keep account usage only")
        let comms = DeliveryInspectorLayout.panels(onComms: true, hasFocusedSeat: false)
        try expectEqual(comms, [.accountUsage], "Comms with no focused seat shows account usage only")
        let seat = DeliveryInspectorLayout.panels(onComms: true, hasFocusedSeat: true)
        try expectEqual(seat, [.accountUsage, .seatState], "Comms with a focused seat adds its state")
        try expectEqual(InspectorPanel.allCases, [.accountUsage, .seatState], "no delivery panels remain")
    },

    Check(name: "UI-03: composer destination names the agent or says it stays on this Mac") {
        let sent = ComposerDestination.summary(agentName: "Grok", isPrivate: false, quiet: false)
        try expect(sent.contains("Grok") && !sent.contains("this Mac"), "a normal draft names its agent: \(sent)")
        let quiet = ComposerDestination.summary(agentName: "Grok", isPrivate: false, quiet: true)
        try expect(quiet.contains("Grok") && quiet.contains("does not wake"), "quiet draft says it does not wake: \(quiet)")
        let held = ComposerDestination.summary(agentName: "Grok", isPrivate: true, quiet: false)
        try expect(held.contains("this Mac") && held.contains("does not receive"), "private draft stays local: \(held)")
        let noPilot = ComposerDestination.summary(agentName: nil, isPrivate: false, quiet: false)
        try expect(noPilot.contains("No pilot"), "no pilot is said plainly: \(noPilot)")
        try expect(ComposerDestination.symbol(isPrivate: true) != ComposerDestination.symbol(isPrivate: false),
                   "private and sent drafts use different icons")
    },

    Check(name: "UI-03: composer keeps attachment preview, disclosure, Return-to-send and Copy, without a Send button, To:, Quiet or Private") {
        let feed = try composerSource("Sources/CommsDeck/CommsFeedView.swift")
        let panel = try composerRegion(feed, from: "private var composerPanel", to: "private enum WarpCoreSplit")
        try requireRoutes(panel, [
            "draftAttachmentsRow",
            "OutboundDisclosureView(disclosure:",
            "isDraftDisclosureExpanded",
            "model.chooseDraftAttachments()",
            "$model.draftText",
            ".onSubmit",
            "sendToPilot()",
            ".frame(minHeight: ComposerMetrics.lineHeight)",
        ], in: "composerPanel")
        for send in ["Label(\"Send\"", "Text(\"Send\")", "Button(\"Send\"", "\"arrow.up.circle.fill\"", ".keyboardShortcut(.defaultAction)"] {
            try expect(!panel.contains(send), "the composer has no Send button: found \(send)")
        }
        for gone in ["composerRoute", "Text(\"To:\")", "$model.draftQuiet", "$model.draftPrivate", "Goes to"] {
            try expect(!feed.contains(gone), "the composer no longer shows \(gone)")
        }
        let warp = try composerSource("Sources/CommsDeck/WarpCoreView.swift")
        let strip = try composerRegion(warp, from: "struct WarpCoreStrip", to: "private struct WarpHyperdriveControl")
        try expect(!strip.contains("Text(\"Warp Core\")"), "the Warp Core title row is gone")
        try expect(!strip.contains("HStack(alignment: .top"), "no outer Hyperdrive column beside the drawing")
        try requireRoutes(strip, [".overlay(alignment: .topLeading)", "WarpHyperdriveControl(model: model)"],
                          in: "WarpCoreStrip (Hyperdrive inside the drawing)")
        try requireRoutes(Substring(warp), ["$model.isSchedulerEnabled", "model.schedulerStatus"],
                          in: "WarpHyperdriveControl")
        let card = try composerRegion(feed, from: "private func noteCard", to: "private func reasoningHint")
        try requireRoutes(card, ["model.copyMessage(entry.id)", "model.selectedNoteID = entry.id"], in: "noteCard")
        let model = try composerSource("Sources/CommsDeck/DeckViewModel.swift")
        try requireRoutes(Substring(model), ["AttachmentPreview.make(file:", "isPrivate: draftPrivate"],
                          in: "DeckViewModel.draftDisclosure")
    },

    Check(name: "UI-03: attachment preview names each file before Send, and private drafts send nothing") {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ui03-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plan.txt")
        try "Ship the composer first.".write(to: file, atomically: true, encoding: .utf8)
        let policy = AgentToolPolicy(enabled: [.readFiles])
        let preview = AttachmentPreview.make(file: file, policy: policy)
        let sent = OutboundDisclosure.note(to: "grok", policy: policy, attachments: [preview], isPrivate: false)
        try expect(sent.lines(.attachment).contains { $0.text.contains("plan.txt") }, "attachment named before Send")
        let held = OutboundDisclosure.note(to: "grok", policy: policy, attachments: [preview], isPrivate: true)
        try expect(held.lines(.cloudInference).isEmpty, "a private draft has no cloud line")
    },

    Check(name: "UI-03: inspector keeps account usage and builds no delivery panels") {
        let view = try composerSource("Sources/CommsDeck/DeliveryInspectorView.swift")
        try requireRoutes(Substring(view), [
            "DeliveryInspectorLayout.panels(",
            "onComms: model.selectedSection == .comms",
            "AccountUsagePanel(model: model)",
            "model.refreshAccountUsage()",
            "panels.contains(.seatState)",
        ], in: "DeliveryInspectorView")
        for gone in ["\"DELIVERY\"", "\"DELIVERY HISTORY\"", "Select any note", "\"Delivery Inspector\"",
                     "recipientsSection", "noteInspectorHeader", "emptyInspectorState"] {
            try expect(!view.contains(gone), "the inspector no longer builds \(gone)")
        }
        let content = try composerSource("Sources/CommsDeck/ContentView.swift")
        try requireRoutes(Substring(content), [
            "if model.selectedSection == .comms",
            "CommsFeedView(model: model)",
            "DeliveryInspectorView(model: model)",
        ], in: "ContentView")
    },
]

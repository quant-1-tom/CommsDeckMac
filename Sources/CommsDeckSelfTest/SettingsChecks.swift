//
//  SettingsChecks.swift
//  CommsDeckSelfTest
//
//  UI-10: operations settings. Settings is grouped; restore and update recovery are reachable
//  from it; Reset shows a preview of what it removes before its final confirmation; restore
//  verifies, previews and asks before writing; and the existing safe-mode, retention, health,
//  log-export and sign-out controls are still there. The views live in the app target, so
//  they are read as source (comments stripped); restore behavior is driven through Core.
//

import CommsDeckCore
import Foundation

private func settingsSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    do {
        let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        return text.components(separatedBy: "\n").map { line -> String in
            guard let range = line.range(of: "//") else { return line }
            return String(line[..<range.lowerBound])
        }.joined(separator: "\n")
    } catch {
        throw CheckFailure(message: "cannot read \(path) from the package root")
    }
}

private func settingsRegion(_ source: String, from start: String, to end: String) throws -> Substring {
    guard let a = source.range(of: start), let b = source.range(of: end, range: a.upperBound..<source.endIndex) else {
        throw CheckFailure(message: "source region \(start) … \(end) not found")
    }
    return source[a.lowerBound..<b.lowerBound]
}

/// Index of `needle` in `text`, failing the check when it is missing.
private func position(_ needle: String, in text: Substring, _ what: String) throws -> String.Index {
    guard let range = text.range(of: needle) else { throw CheckFailure(message: "\(what): missing \(needle)") }
    return range.lowerBound
}

let settingsChecks: [Check] = [

    Check(name: "settings: operations are grouped, with destructive actions last") {
        let screen = try settingsSource("Sources/CommsDeck/SettingsScreen.swift")
        let body = try settingsRegion(screen, from: "struct SettingsView", to: "struct SettingsGroupHeader")
        let groups = ["Updates and recovery", "Backup and restore", "Diagnostics and safe mode",
                      "Retention and time limits", "Destructive actions"]
        var last = body.startIndex
        for group in groups {
            let at = try position("SettingsGroupHeader(title: \"\(group)\")", in: body, "group")
            try expect(at > last, "group out of order: \(group)")
            last = at
        }
        for card in ["UpdateAndRestartCard(", "BackupRestoreCard(", "DiagnosticsCard(", "RetentionCard(", "ReplyTimeLimitCard("] {
            let at = try position(card, in: body, "card")
            try expect(at < last, "\(card) sits above Destructive actions")
        }
        for card in ["StartOverCard(", "SignOutCard("] {
            let at = try position(card, in: body, "card")
            try expect(at > last, "\(card) sits under Destructive actions")
        }
        try expect(screen.contains(".accessibilityAddTraits(.isHeader)"), "group headers are headings for VoiceOver")
    },

    Check(name: "settings: accounts are one collapsed dropdown per agent and GitHub, and Accounts opens Settings") {
        let screen = try settingsSource("Sources/CommsDeck/SettingsScreen.swift")
        let body = try settingsRegion(screen, from: "struct SettingsView", to: "struct SettingsGroupHeader")
        try expect(body.contains("Text(\"Settings\")"), "the page keeps its Settings title")
        try expect(!body.contains("Choose an agent"), "the subtitle no longer points at a menu")
        let header = try position("SettingsGroupHeader(title: \"Accounts\")", in: body, "group")
        let group = try position("AccountsSettingsGroup(", in: body, "group")
        try expect(header < group, "the Accounts group sits under its header")
        let accounts = try settingsSource("Sources/CommsDeck/AccountsScreen.swift")
        let list = try settingsRegion(accounts, from: "struct AccountsSettingsGroup", to: "private static func signInNote")
        try expect(!list.contains("Picker("), "no account picker")
        try expect(!list.contains(".pickerStyle(.menu)"), "accounts are not chosen from a menu")
        try expect(list.contains("ForEach(runtimes, id: \\.seat)"), "every agent is listed")
        try expect(list.components(separatedBy: "AgentAccountCard(").count == 2
                   && list.components(separatedBy: "GitHubAccountCard(").count == 2,
                   "one card per agent, plus GitHub")
        try expect(!list.contains("QuotaSelectorExplanationView"), "the quota panel is not on Accounts")
        let github = try settingsSource("Sources/CommsDeck/GitHubCard.swift")
        for (file, source) in [("AccountsScreen", accounts), ("GitHubCard", github)] {
            try expect(source.contains("DisclosureGroup(isExpanded: $disclosure.isExpanded)"), "\(file) is a native disclosure")
            try expect(source.contains("@StateObject private var disclosure = AccountDisclosureState()"), "\(file) starts collapsed")
        }
        try expect(!accounts.contains("struct AccountsView"), "no separate Accounts page")
        let card = "RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04))"
        try expect(accounts.contains(card) && accounts.contains(".padding(14)"), "agent card uses the Settings card style")
        try expect(github.contains(card) && github.contains(".padding(14)"), "GitHub card uses the Settings card style")
        let model = try settingsSource("Sources/CommsDeck/DeckViewModel.swift")
        try expect(model.contains("didSet { if selectedSection == .accounts { selectedSection = .settings } }"),
                   "a stored Accounts selection opens Settings")
        let surfaces = try settingsSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        try expect(surfaces.contains("case .accounts, .settings:"), "the content routes Accounts to Settings")
    },

    Check(name: "settings: restore and update recovery are reachable from Settings") {
        let surfaces = try settingsSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        let call = try settingsRegion(surfaces, from: "SettingsView(", to: "case .comms")
        try expect(call.contains("onRestoreBackup: { model.restoreFromBackup() }"), "Settings is wired to restore")
        try expect(call.contains("onBackUp: { model.backUpNow() }"), "Settings is wired to backup")
        try expect(call.contains("dataRoot:"), "Settings gets the data folder for the reset preview")

        let screen = try settingsSource("Sources/CommsDeck/SettingsScreen.swift")
        let card = try settingsRegion(screen, from: "struct BackupRestoreCard", to: "private struct BackupStatusLine")
        try expect(card.contains("Button(\"Restore from Backup\\u{2026}\") { onRestoreBackup?() }"), "restore button on the backup card")
        try expect(card.contains("Button(\"Back Up Now\\u{2026}\") { onBackUp?() }"), "backup button on the backup card")
        try expect(screen.contains("onRestoreBackup: onRestoreBackup\n"), "update card receives the restore action")

        let update = try settingsSource("Sources/CommsDeck/UpdateAndRestartCard.swift")
        let recovery = try settingsRegion(update, from: "private var recovery", to: "\n}\n")
        try expect(recovery.contains("Text(\"Update recovery\")"), "update recovery section")
        try expect(recovery.contains("Button(\"Try Again\")"), "retry after a failed update")
        try expect(recovery.contains("NSWorkspace.shared.open(Self.releasesPage)"), "earlier releases reachable")
        try expect(recovery.contains("Button(\"Restore from Backup\\u{2026}\", action: onRestoreBackup)"), "restore reachable from recovery")
        try expect(update.contains("This copy of Comms Deck was not changed."), "a failed update says the app was kept")
        try expect(update.contains("\n            recovery\n"), "recovery section is shown")
    },

    Check(name: "settings: restore verifies, previews and confirms before writing") {
        let model = try settingsSource("Sources/CommsDeck/DeckViewModel.swift")
        let restore = try settingsRegion(model, from: "func restoreFromBackup()", to: "private func askBackupPassphrase")
        let verify = try position("BackupRestore.verify(", in: restore, "restore")
        let preview = try position("BackupRestore.preview(", in: restore, "restore")
        let ask = try position("guard question.runModal() == .alertFirstButtonReturn else", in: restore, "restore")
        let apply = try position("BackupRestore.apply(", in: restore, "restore")
        try expect(verify < preview && preview < ask && ask < apply, "verify, then preview, then confirm, then apply")
        try expect(restore.contains("preview.summary"), "the confirmation shows the preview")
        try expect(restore.contains("safetySnapshotAt: safety"), "a safety backup is written first")
        try expect(restore.contains("question.addButton(withTitle: \"Cancel\")"), "the confirmation can be cancelled")
        try expect(!restore.contains("removeItem"), "restore deletes nothing")
    },

    Check(name: "settings: reset shows a preview and an accessible confirmation before deleting") {
        let card = try settingsSource("Sources/CommsDeck/StartOverCard.swift")
        let start = try settingsRegion(card, from: "struct StartOverCard", to: "struct ResetPreviewSheet")
        try expect(start.contains("Button(\"Review Reset\\u{2026}\", role: .destructive) { preview.items = nil; preview.showing = true }"),
                   "the reset button opens the preview")
        try expect(!start.contains("action: onReset"), "no button runs the reset directly")
        try expect(start.contains("DispatchQueue.main.async(execute: onReset)"), "only Continue reaches the reset")
        try expect(start.contains(".sheet(isPresented: $preview.showing)"), "the preview is a sheet")

        let sheet = try settingsRegion(card, from: "struct ResetPreviewSheet", to: "private var rows")
        try expect(sheet.contains("ForEach(rows)"), "every item is listed")
        try expect(card.contains("AppReset.removedItems.map"), "the list is AppReset's own")
        try expect(sheet.contains("Text(\"Kept\")"), "what is kept is shown")
        try expect(sheet.contains("not a secure erase"), "no secure-wipe claim")
        let cancel = try position("Button(\"Cancel\", action: onCancel)", in: sheet, "sheet")
        let escape = try position(".keyboardShortcut(.cancelAction)", in: sheet, "sheet")
        let proceed = try position("Button(\"Continue to Reset\\u{2026}\", role: .destructive, action: onContinue)", in: sheet, "sheet")
        try expect(cancel < escape && escape < proceed, "Cancel carries Escape; Continue does not")
        try expect(!sheet.contains(".defaultAction"), "Return does not continue a reset")
        try expect(sheet.contains(".accessibilityLabel(\"Reset preview\")"), "the preview is labelled")
        try expect(sheet.contains(".accessibilityElement(children: .combine)"), "each row reads as one element")
        try expect(sheet.contains(".accessibilityHint(\"Opens a final confirmation."), "Continue says it only opens the confirmation")

        let model = try settingsSource("Sources/CommsDeck/DeckViewModel.swift")
        let reset = try settingsRegion(model, from: "func confirmAndResetComms()", to: "var taskHolders")
        let ask = try position("guard question.runModal() == .alertFirstButtonReturn else { return }", in: reset, "reset")
        let run = try position("AppReset.run(", in: reset, "reset")
        try expect(ask < run, "the final confirmation comes before anything is removed")
        try expect(reset.contains("This cannot be undone."), "the confirmation states the consequence")
    },

    Check(name: "settings: safe mode, retention, health, log export and sign-out are kept") {
        let screen = try settingsSource("Sources/CommsDeck/SettingsScreen.swift")
        for needle in ["Toggle(\"Start in safe mode next time\"", "model.setSafeModeSetting($0)",
                       "model.toggleHealthSnapshot()", "model.copyHealthSnapshot()", "model.exportDiagnostics()",
                       "model.setRetentionDays($0)", "model.lastRetentionReport.summary",
                       "Button(\"Sign Out Everywhere\\u{2026}\", role: .destructive) { model.confirmAndClearCredentials() }"] {
            try expect(screen.contains(needle), "still present: \(needle)")
        }
        let model = try settingsSource("Sources/CommsDeck/DeckViewModel.swift")
        let signOut = try settingsRegion(model, from: "func confirmAndClearCredentials()", to: "CredentialClear.run")
        try expect(signOut.contains("guard question.runModal() == .alertFirstButtonReturn else { return }"), "sign-out still asks")
        for status in ["Safe mode: on now", "Now: \\(RetentionPolicy.label", "model.backupStatus"] {
            try expect(screen.contains(status), "status shown: \(status)")
        }
        let limit = try settingsSource("Sources/CommsDeck/ReplyTimeLimitCard.swift")
        try expect(limit.contains("Now: \\(ReplyTimeLimit.label(for: minutes))"), "reply time limit shows its status")
    },

    Check(name: "settings: a restore preview writes nothing until applied, and apply keeps a safety backup") {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("ui10-restore-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: base) }
        let root = base.appendingPathComponent("app", isDirectory: true)
        let message = root.appendingPathComponent("log/messages.jsonl")
        try fm.createDirectory(at: message.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("before\n".utf8).write(to: message)
        let snapshot = base.appendingPathComponent("backup", isDirectory: true)
        try BackupSnapshot.create(root: root, at: snapshot, defaultsDomain: nil)

        try Data("after\n".utf8).write(to: message)
        let backup = try BackupRestore.verify(snapshot: snapshot)
        let preview = BackupRestore.preview(backup, root: root)
        try expectEqual(preview.willWrite.map(\.path), ["log/messages.jsonl"], "the preview names the changed file")
        try expectEqual(try String(contentsOf: message, encoding: .utf8), "after\n", "previewing wrote nothing")

        let safety = base.appendingPathComponent("safety", isDirectory: true)
        let report = try BackupRestore.apply(preview, from: backup, safetySnapshotAt: safety)
        try expectEqual(try String(contentsOf: message, encoding: .utf8), "before\n", "restored")
        try expectEqual(report.safetySnapshot, safety, "a safety backup was written")
        let kept = try BackupRestore.verify(snapshot: safety)
        try expectEqual(kept.contents["log/messages.jsonl"], Data("after\n".utf8), "the safety backup holds the pre-restore state")
    },
]

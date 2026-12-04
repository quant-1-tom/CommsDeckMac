//
//  AttachmentChecks.swift
//  CommsDeckSelfTest
//
//  Files attached to notes: kept by the app, shown in the prompt, copied to the agent's
//  workspace only when it can read files, blocked for agents, and removed with the note.
//

import CommsDeckCore
import Foundation

private func attachmentTempRoot() -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-attach-\(UUID().uuidString)", isDirectory: true)
}

private func makeFile(_ name: String, in folder: URL, contents: String) throws -> URL {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent(name)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    return url
}

private func expectNotNil<T>(_ value: T?, _ message: String, file: String = #fileID, line: Int = #line) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil (\(file):\(line))") }
    return value
}

let attachmentChecks: [Check] = [

    Check(name: "attachments: a note keeps copies of its files, with safe unique names, and survives the log") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let a = try makeFile("notes.txt", in: source, contents: "first")
        let b = try makeFile("notes.txt", in: source.appendingPathComponent("other"), contents: "second")
        let hidden = try makeFile(".env.sample", in: source, contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))

        let note = try mailbox.send(from: "owner", to: "grok", text: "Please review", attachments: [a, b, hidden])
        try expectEqual(note.attachments.map(\.name), ["notes.txt", "notes 2.txt", "env.sample"], "names")
        try expectEqual(note.attachments.first?.size, 5, "size")

        let store = AttachmentStore(root: mailbox.root)
        let copy = try expectNotNil(store.file(note.attachments[1], noteID: note.id), "copy url")
        try expectEqual(try String(contentsOf: copy, encoding: .utf8), "second", "second file copied")

        let reread = try expectNotNil(mailbox.timeline().first, "note in the log")
        try expectEqual(reread.attachments, note.attachments, "attachments read back from the log")
        try expectEqual(mailbox.pending(for: "grok").first?.attachments, note.attachments, "and from the inbox")
    },

    Check(name: "attachments: files alone make a note; folders, too many and nothing are refused") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let file = try makeFile("a.log", in: source, contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))

        let note = try mailbox.send(from: "owner", to: "grok", text: "  ", attachments: [file])
        try expectEqual(note.text, "", "empty text is fine with a file")

        try expectThrows(MailboxError.emptyNote, "no text and no files") {
            _ = try mailbox.send(from: "owner", to: "grok", text: " ")
        }
        try expectThrows(AttachmentError.notAFile(name: "source"), "a folder") {
            _ = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [source])
        }
        let many = Array(repeating: file, count: AttachmentStore.maxFiles + 1)
        try expectThrows(AttachmentError.tooMany(limit: AttachmentStore.maxFiles), "too many") {
            _ = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: many)
        }
        try expectEqual(mailbox.timeline().count, 1, "refused notes were not sent")
    },

    Check(name: "attachments: an old note without the field reads as no attachments, and none is written") {
        let json = #"{"kind":"message","id":"1","from":"owner","to":"grok","time":"t","machine":"m","quiet":false,"private":false,"text":"hi"}"#
        let note = try JSONDecoder().decode(Note.self, from: Data(json.utf8))
        try expectEqual(note.attachments, [], "no attachments")
        let encoded = String(decoding: try JSONEncoder().encode(note), as: UTF8.self)
        try expect(!encoded.contains("attachments"), "field left out when empty")
    },

    Check(name: "attachments: the prompt quotes small text files, and gives a workspace path only with file tools") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let text = try makeFile("plan.md", in: source, contents: "Step one\nStep two")
        let binary = source.appendingPathComponent("blob.bin")
        try Data([0, 1, 2, 3]).write(to: binary)
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let note = try mailbox.send(from: "owner", to: "grok", text: "Look", attachments: [text, binary])
        let workspace = root.appendingPathComponent("ws", isDirectory: true)

        let off = AgentBriefing(seat: "grok", otherAgents: [], policy: .allOff, workspacePath: workspace.path,
                                attachmentRoot: mailbox.root)
        let offPrompt = off.turnPrompt(notes: [note])
        try expect(offPrompt.contains("- plan.md ("), "name listed")
        try expect(offPrompt.contains("Step one\nStep two"), "text quoted")
        try expect(offPrompt.contains("You cannot open this file"), "binary explained when tools are off")
        try expect(!offPrompt.contains(workspace.path + "/attachments"), "no path without file tools")
        off.deliverAttachments([note])
        try expect(!FileManager.default.fileExists(atPath: workspace.path), "nothing copied without file tools")

        let on = AgentBriefing(seat: "grok", otherAgents: [], policy: AgentToolPolicy(enabled: [.readFiles]),
                               workspacePath: workspace.path, attachmentRoot: mailbox.root)
        on.deliverAttachments([note])
        let delivered = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: workspace)
        try expectEqual(try String(contentsOf: delivered, encoding: .utf8), "Step one\nStep two", "copied to the workspace")
        let ignore = workspace.appendingPathComponent("attachments/.gitignore")
        try expect(FileManager.default.fileExists(atPath: ignore.path), "kept out of git")
        let onPrompt = on.turnPrompt(notes: [note])
        try expect(onPrompt.contains(delivered.path), "path given")
        try expect(!onPrompt.contains("You cannot open this file"), "no warning with file tools")

        let earlier = AgentBriefing.notesSection([note], header: "Earlier")
        try expect(earlier.contains("Attached files: plan.md, blob.bin"), "earlier notes list names only")
        try expect(!earlier.contains("Step one"), "and do not repeat contents")
    },

    Check(name: "attachments: blocked for agents, removed with the note, and cleared by Start over") {
        try expect(AgentSandbox.protectedAppFolders.contains(AttachmentStore.folderName), "blocked for agents")
        try expect(AppReset.removedItems.contains(AttachmentStore.folderName), "cleared by Start over")

        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let note = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        let folder = try expectNotNil(AttachmentStore(root: mailbox.root).folder(for: note.id), "folder")
        try expect(FileManager.default.fileExists(atPath: folder.path), "stored")
        try mailbox.deleteNote(id: note.id)
        try expect(!FileManager.default.fileExists(atPath: folder.path), "removed with the note")
        try expect(FileManager.default.fileExists(atPath: file.path), "the original is untouched")
        try expect(AttachmentStore(root: mailbox.root).folder(for: "../x") == nil, "unsafe ids refused")
    },

    Check(name: "attachments: links are refused, and a stored link is never read or delivered") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let secret = try makeFile("secret.txt", in: source, contents: "token")
        let link = source.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        try expectThrows(AttachmentError.link(name: "innocent.txt"), "link refused") {
            _ = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [link])
        }
        try expectEqual(mailbox.timeline().count, 0, "nothing sent")

        // A link that appears in the store later, by any route, is skipped.
        let plain = try makeFile("plain.txt", in: source, contents: "fine")
        let note = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [plain])
        let store = AttachmentStore(root: mailbox.root)
        let stored = try expectNotNil(store.file(note.attachments[0], noteID: note.id), "stored")
        try FileManager.default.removeItem(at: stored)
        try FileManager.default.createSymbolicLink(at: stored, withDestinationURL: secret)
        try expect(store.inlineText(note.attachments[0], noteID: note.id) == nil, "link not read")
        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        store.deliver([note], to: workspace)
        let target = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: workspace)
        try expect(!FileManager.default.fileExists(atPath: target.path), "link not delivered")
    },

    Check(name: "attachments: deleting the note or Start over also removes copies delivered to workspaces") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let store = AttachmentStore(root: mailbox.root)
        // One workspace inside the app folder, one outside it, like a custom Grok folder.
        let inside = mailbox.root.appendingPathComponent("agents/codex/workspace", isDirectory: true)
        let outside = root.appendingPathComponent("project", isDirectory: true)
        let keep = try makeFile("keep.txt", in: outside.appendingPathComponent("attachments"), contents: "mine")

        let first = try mailbox.send(from: "owner", to: "grok+codex", text: "x", attachments: [file])
        store.deliver([first], to: inside)
        store.deliver([first], to: outside)
        let copyIn = AttachmentStore.workspaceFile(first.attachments[0], noteID: first.id, workspace: inside)
        let copyOut = AttachmentStore.workspaceFile(first.attachments[0], noteID: first.id, workspace: outside)
        try expect(FileManager.default.fileExists(atPath: copyIn.path), "delivered inside")
        try expect(FileManager.default.fileExists(atPath: copyOut.path), "delivered outside")
        try mailbox.deleteNote(id: first.id)
        try expect(!FileManager.default.fileExists(atPath: copyIn.deletingLastPathComponent().path), "inside copy removed")
        try expect(!FileManager.default.fileExists(atPath: copyOut.deletingLastPathComponent().path), "outside copy removed")

        let second = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        store.deliver([second], to: outside)
        let copy = AttachmentStore.workspaceFile(second.attachments[0], noteID: second.id, workspace: outside)
        try expect(FileManager.default.fileExists(atPath: copy.path), "delivered again")
        try AppReset.run(root: mailbox.root)
        try expect(!FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path), "Start over removed it")
        try expect(FileManager.default.fileExists(atPath: keep.path), "other files in the workspace are kept")
        try expect(FileManager.default.fileExists(atPath: file.path), "the original is untouched")
    },

    Check(name: "attachments: a delete removes only files the app delivered, and retries one it could not remove") {
        let root = attachmentTempRoot()
        defer {
            // Undo the read-only folder below so the temporary folder can go.
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("b").path)
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let file = try makeFile("a.txt", in: source, contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let store = AttachmentStore(root: mailbox.root)
        let wsA = root.appendingPathComponent("a", isDirectory: true)
        let wsB = root.appendingPathComponent("b", isDirectory: true)

        let note = try mailbox.send(from: "owner", to: "grok+codex", text: "x", attachments: [file])
        store.deliver([note], to: wsA)
        store.deliver([note], to: wsB)
        try expectEqual(store.deliveredCopies(noteID: note.id).count, 2, "both deliveries recorded")
        let copyA = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: wsA)
        let agentFile = try makeFile("review.md", in: copyA.deletingLastPathComponent(), contents: "notes")

        // Workspace b's note folder cannot be changed, so its copy cannot be removed yet.
        let lockedFolder = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: wsB).deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedFolder.path)
        try mailbox.deleteNote(id: note.id)
        try expect(!FileManager.default.fileExists(atPath: copyA.path), "delivered copy removed")
        try expect(FileManager.default.fileExists(atPath: agentFile.path), "the agent's own file is kept")
        try expectEqual(store.deliveredCopies(noteID: note.id).map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["a.txt"], "the failed copy stays recorded")
        try expect(store.file(note.attachments[0], noteID: note.id).map { FileManager.default.fileExists(atPath: $0.path) } == false, "the app's copy is gone")

        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedFolder.path)
        try expectEqual(try store.removeAll(), AttachmentStore.RemovalSummary(notes: 1, complete: true), "Start over retries it")
        try expect(!FileManager.default.fileExists(atPath: lockedFolder.path), "now removed, with its empty folder")
        try expect(!FileManager.default.fileExists(atPath: store.folder(for: note.id)!.path), "and the record")
    },

    Check(name: "attachments: a file already in the agent's folder is not overwritten or claimed") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "new")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let store = AttachmentStore(root: mailbox.root)
        let ws = root.appendingPathComponent("ws", isDirectory: true)
        let note = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        let target = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: ws)
        _ = try makeFile("a.txt", in: target.deletingLastPathComponent(), contents: "theirs")
        store.deliver([note], to: ws)
        try expectEqual(try String(contentsOf: target, encoding: .utf8), "theirs", "not overwritten")
        try expectEqual(store.deliveredCopies(noteID: note.id), [], "not recorded")
        try mailbox.deleteNote(id: note.id)
        try expect(FileManager.default.fileExists(atPath: target.path), "not removed")
    },

    Check(name: "attachments: a Finder alias is refused, and a record cannot point a delete elsewhere") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let original = try makeFile("real.txt", in: source, contents: "x")
        let alias = source.appendingPathComponent("real alias")
        let bookmark = try original.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(bookmark, to: alias)
        try expectThrows(AttachmentError.link(name: "real alias"), "alias refused") {
            try AttachmentStore.validate([alias])
        }

        try expect(AttachmentStore.isDeliveredCopyPath(URL(fileURLWithPath: "/w/attachments/1-2/a.txt"), noteID: "1-2"), "a real copy path")
        try expect(!AttachmentStore.isDeliveredCopyPath(URL(fileURLWithPath: "/w/project/a.txt"), noteID: "1-2"), "elsewhere refused")
        try expect(!AttachmentStore.isDeliveredCopyPath(URL(fileURLWithPath: "/w/attachments/9-9/a.txt"), noteID: "1-2"), "another note refused")
        try expect(!AttachmentStore.isDeliveredCopyPath(URL(fileURLWithPath: "/w/attachments/1-2/.git"), noteID: "1-2"), "unsafe name refused")
    },

    Check(name: "attachments: a delete leaves a file that replaced the delivered one, and never follows a linked folder") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let store = AttachmentStore(root: mailbox.root)

        // Replaced: the agent deleted the copy and wrote its own file under the same name.
        let ws = root.appendingPathComponent("ws", isDirectory: true)
        let first = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        store.deliver([first], to: ws)
        let copy = AttachmentStore.workspaceFile(first.attachments[0], noteID: first.id, workspace: ws)
        try FileManager.default.removeItem(at: copy)
        try "agent's work".write(to: copy, atomically: false, encoding: .utf8)
        try mailbox.deleteNote(id: first.id)
        try expectEqual(try String(contentsOf: copy, encoding: .utf8), "agent's work", "replacement kept")

        // Linked folder: the note's folder in the workspace is swapped for a link elsewhere.
        let elsewhere = root.appendingPathComponent("elsewhere", isDirectory: true)
        let second = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        store.deliver([second], to: ws)
        let noteFolder = AttachmentStore.workspaceFile(second.attachments[0], noteID: second.id, workspace: ws).deletingLastPathComponent()
        let victim = try makeFile("a.txt", in: elsewhere, contents: "precious")
        try FileManager.default.removeItem(at: noteFolder)
        try FileManager.default.createSymbolicLink(at: noteFolder, withDestinationURL: elsewhere)
        try mailbox.deleteNote(id: second.id)
        try expect(FileManager.default.fileExists(atPath: victim.path), "nothing removed through the link")
        try expect(store.folder(for: second.id).map { FileManager.default.fileExists(atPath: $0.path) } == false, "the note's store is gone")
    },

    Check(name: "attachments: Start over keeps the store when a delivered copy could not be removed") {
        let root = attachmentTempRoot()
        let ws = root.appendingPathComponent("ws", isDirectory: true)
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let note = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        let store = AttachmentStore(root: mailbox.root)
        store.deliver([note], to: ws)
        let noteFolder = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: ws).deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: noteFolder.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: noteFolder.path)
        let removed = try AppReset.run(root: mailbox.root)
        try expect(!removed.contains(AttachmentStore.folderName), "attachments not cleared")
        try expectEqual(store.deliveredCopies(noteID: note.id).count, 1, "the record survives for a retry")
        try expect(removed.contains("log"), "the rest of Start over still ran")
    },

    Check(name: "attachments: a copy whose record cannot be written is taken back") {
        let root = attachmentTempRoot()
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let note = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        let store = AttachmentStore(root: mailbox.root)
        let storeFolder = try expectNotNil(store.folder(for: note.id), "folder")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: storeFolder.path)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: storeFolder.path)
        let ws = root.appendingPathComponent("ws", isDirectory: true)
        store.deliver([note], to: ws)
        let copy = AttachmentStore.workspaceFile(note.attachments[0], noteID: note.id, workspace: ws)
        try expect(!FileManager.default.fileExists(atPath: copy.path), "unrecorded copy removed")
        try expectEqual(store.deliveredCopies(noteID: note.id), [], "nothing recorded")
    },

    Check(name: "attachments: nothing is delivered through a linked attachments folder or note folder") {
        let root = attachmentTempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = try makeFile("a.txt", in: root.appendingPathComponent("source"), contents: "x")
        let mailbox = Mailbox(root: root.appendingPathComponent("app"))
        let store = AttachmentStore(root: mailbox.root)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        // `attachments` itself is a link.
        let wsA = root.appendingPathComponent("a", isDirectory: true)
        try FileManager.default.createDirectory(at: wsA, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: wsA.appendingPathComponent("attachments"), withDestinationURL: outside)
        let first = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        store.deliver([first], to: wsA)
        try expectEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [], "nothing written through the link")
        try expectEqual(store.deliveredCopies(noteID: first.id), [], "nothing recorded")

        // The note's folder is a link.
        let wsB = root.appendingPathComponent("b", isDirectory: true)
        let second = try mailbox.send(from: "owner", to: "grok", text: "x", attachments: [file])
        try FileManager.default.createDirectory(at: wsB.appendingPathComponent("attachments"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: wsB.appendingPathComponent("attachments/\(second.id)"), withDestinationURL: outside)
        store.deliver([second], to: wsB)
        try expectEqual(try FileManager.default.contentsOfDirectory(atPath: outside.path), [], "nothing written through the note's link")
        try expectEqual(store.deliveredCopies(noteID: second.id), [], "nothing recorded")

        // A workspace that is itself reached through a link still works.
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        let linked = root.appendingPathComponent("linked")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: real)
        store.deliver([second], to: linked)
        try expectEqual(store.deliveredCopies(noteID: second.id).count, 1, "delivered and recorded")
        try expect(FileManager.default.fileExists(atPath: real.appendingPathComponent("attachments/\(second.id)/a.txt").path), "in the real folder")
    },
]

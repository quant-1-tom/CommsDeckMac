//
//  NoteAttachment.swift
//  CommsDeckCore
//
//  Files the owner attaches to a note for agents to review.
//
//  The app keeps its own copy in `attachments/<noteID>/` under the app folder, so the note
//  still shows its files after the originals move. That folder is blocked for agents like
//  the other message folders. When an agent with file tools takes the note, the files are
//  copied into `<workspace>/attachments/<noteID>/`, so each agent only sees what was sent
//  to it. Small text files are also quoted in the prompt, so an agent without file tools
//  can still review them.
//
//  Only regular files are accepted, never links. Deleting a note, or Start over, removes the
//  app's copy and every copy it delivered, using the list kept in `.delivered`.
//

import Foundation

/// One file attached to a note. The file itself is in `AttachmentStore`.
public struct NoteAttachment: Codable, Equatable, Hashable, Sendable {
    /// The file name, unique within its note.
    public let name: String
    /// Size in bytes.
    public let size: Int64

    public init(name: String, size: Int64) {
        self.name = name
        self.size = size
    }

    /// For example `12 KB`.
    public var sizeText: String {
        ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
}

/// Why files could not be attached.
public enum AttachmentError: Error, LocalizedError, Equatable {
    case tooMany(limit: Int)
    case tooLarge(name: String, limit: Int64)
    case notAFile(name: String)
    case link(name: String)

    public var errorDescription: String? {
        switch self {
        case .tooMany(let limit):
            return "A note can carry at most \(limit) files."
        case .tooLarge(let name, let limit):
            return "\(name) is larger than \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)), the limit for one file."
        case .notAFile(let name):
            return "\(name) is not a file that can be attached. Folders are not supported."
        case .link(let name):
            return "\(name) is a link or alias. Attach the original file instead."
        }
    }
}

/// The app's copies of attached files, and their delivery to agents.
public struct AttachmentStore {

    /// Folder under the app root. Listed in `AgentSandbox.protectedAppFolders` and `AppReset.removedItems`.
    public static let folderName = "attachments"
    /// Most files on one note.
    public static let maxFiles = 10
    /// Largest single file.
    public static let maxFileBytes: Int64 = 25 * 1024 * 1024
    /// A text file up to this size is quoted in the prompt.
    public static let inlineByteLimit = 32 * 1024
    /// Quoted text in one prompt stops growing after this many bytes.
    public static let inlineTurnBudget = 96 * 1024

    public let root: URL
    private let fileManager: FileManager

    public init(root: URL, fileManager: FileManager = .default) {
        self.root = root
        self.fileManager = fileManager
    }

    /// The app's folder for one note's files. `nil` for an id that is not a note id.
    public func folder(for noteID: String) -> URL? {
        guard TurnTraceStore.isSafeNoteID(noteID) else { return nil }
        return root.appendingPathComponent(Self.folderName, isDirectory: true)
            .appendingPathComponent(noteID, isDirectory: true)
    }

    /// The app's copy of one attached file.
    public func file(_ attachment: NoteAttachment, noteID: String) -> URL? {
        guard let folder = folder(for: noteID), Self.isSafeName(attachment.name) else { return nil }
        return folder.appendingPathComponent(attachment.name)
    }

    /// Checks `files` before anything is written. Only regular files are accepted: a link
    /// would be copied as a link and later read with the app's permissions, so it is refused.
    public static func validate(_ files: [URL], fileManager: FileManager = .default) throws {
        guard files.count <= maxFiles else { throw AttachmentError.tooMany(limit: maxFiles) }
        for url in files {
            let name = url.lastPathComponent
            // `attributesOfItem` does not follow a link, so the type is the item's own.
            guard let attributes = try? fileManager.attributesOfItem(atPath: url.path) else {
                throw AttachmentError.notAFile(name: name)
            }
            let type = attributes[.type] as? FileAttributeType
            if type == .typeSymbolicLink { throw AttachmentError.link(name: name) }
            guard type == .typeRegular else { throw AttachmentError.notAFile(name: name) }
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            guard size <= maxFileBytes else { throw AttachmentError.tooLarge(name: name, limit: maxFileBytes) }
        }
    }

    /// Whether `url` is a regular file, not a link, folder or anything else.
    func isRegularFile(_ url: URL) -> Bool {
        (try? fileManager.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular
    }

    /// Copies `files` into the note's folder. Names are made safe and unique.
    public func save(_ files: [URL], noteID: String) throws -> [NoteAttachment] {
        guard !files.isEmpty else { return [] }
        try Self.validate(files, fileManager: fileManager)
        guard let folder = folder(for: noteID) else { throw CocoaError(.fileWriteInvalidFileName) }
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var used: Set<String> = []
        var saved: [NoteAttachment] = []
        do {
            for url in files {
                let name = Self.uniqueName(Self.safeName(url.lastPathComponent), used: &used)
                let target = folder.appendingPathComponent(name)
                try fileManager.copyItem(at: url, to: target)
                let size = (try? fileManager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? 0
                saved.append(NoteAttachment(name: name, size: size))
            }
        } catch {
            try? fileManager.removeItem(at: folder)
            throw error
        }
        return saved
    }

    /// Removes one note's files: the app's copy and every copy delivered to an agent's
    /// workspace. Returns whether there were any.
    @discardableResult
    public func remove(noteID: String) throws -> Bool {
        guard let folder = folder(for: noteID), fileManager.fileExists(atPath: folder.path) else { return false }
        for workspace in deliveredWorkspaces(noteID: noteID) {
            let copies = workspace.appendingPathComponent(Self.folderName, isDirectory: true)
                .appendingPathComponent(noteID, isDirectory: true)
            if fileManager.fileExists(atPath: copies.path) { try? fileManager.removeItem(at: copies) }
        }
        try fileManager.removeItem(at: folder)
        return true
    }

    /// Removes every note's files and their delivered copies, for Start over. Each note
    /// folder is named, not matched with a wildcard. Returns how many notes had files.
    @discardableResult
    public func removeAll() throws -> Int {
        let base = root.appendingPathComponent(Self.folderName, isDirectory: true)
        let ids = ((try? fileManager.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter { TurnTraceStore.isSafeNoteID($0) }
        var count = 0
        for id in ids {
            if try remove(noteID: id) { count += 1 }
        }
        return count
    }

    /// The record of which workspaces have copies of a note's files. Its name starts with a
    /// dot, so it can never collide with an attached file.
    private func deliveryRecord(noteID: String) -> URL? {
        folder(for: noteID)?.appendingPathComponent(".delivered")
    }

    /// Workspaces the note's files were copied to.
    func deliveredWorkspaces(noteID: String) -> [URL] {
        guard let record = deliveryRecord(noteID: noteID),
              let text = try? String(contentsOf: record, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").map { URL(fileURLWithPath: String($0), isDirectory: true) }
    }

    private func recordDelivery(noteID: String, workspace: URL) {
        guard let record = deliveryRecord(noteID: noteID) else { return }
        let path = workspace.standardizedFileURL.path
        var paths = deliveredWorkspaces(noteID: noteID).map(\.path)
        guard !paths.contains(path) else { return }
        paths.append(path)
        try? (paths.joined(separator: "\n") + "\n").write(to: record, atomically: true, encoding: .utf8)
    }

    /// Where an agent finds a note's files: `<workspace>/attachments/<noteID>/<name>`.
    public static func workspaceFile(_ attachment: NoteAttachment, noteID: String, workspace: URL) -> URL {
        workspace.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(noteID, isDirectory: true)
            .appendingPathComponent(attachment.name)
    }

    /// Copies the files of `notes` into the agent's workspace. Call it only when the agent's
    /// file tools are on. The folder gets a `.gitignore`, so files attached to an agent
    /// working in a repository never show up as changes. Files already there are kept.
    public func deliver(_ notes: [Note], to workspace: URL) {
        let base = workspace.appendingPathComponent(Self.folderName, isDirectory: true)
        for note in notes where !note.attachments.isEmpty {
            for attachment in note.attachments {
                guard let source = file(attachment, noteID: note.id), isRegularFile(source) else { continue }
                let target = Self.workspaceFile(attachment, noteID: note.id, workspace: workspace)
                if fileManager.fileExists(atPath: target.path) { continue }
                try? fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                recordDelivery(noteID: note.id, workspace: workspace)
                try? fileManager.copyItem(at: source, to: target)
            }
            let ignore = base.appendingPathComponent(".gitignore")
            if !fileManager.fileExists(atPath: ignore.path) {
                try? "# Files attached to notes in Comms Deck.\n*\n".write(to: ignore, atomically: true, encoding: .utf8)
            }
        }
    }

    /// The file's text, when it is a small UTF-8 text file. Only the app's own regular copy
    /// is read, never a link, so this cannot reach outside the attachment store.
    public func inlineText(_ attachment: NoteAttachment, noteID: String) -> String? {
        guard attachment.size <= Int64(Self.inlineByteLimit),
              let url = file(attachment, noteID: noteID),
              isRegularFile(url),
              let data = try? Data(contentsOf: url),
              data.count <= Self.inlineByteLimit,
              !data.contains(0),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    // MARK: Names

    /// A name that stays inside its folder: no path separators, no leading dot, not empty.
    static func safeName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        name = String(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        while name.hasPrefix(".") { name.removeFirst() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "file" }
        if name.utf8.count > 200 { name = String(name.prefix(120)) }
        return name
    }

    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && safeName(name) == name
    }

    private static func uniqueName(_ name: String, used: inout Set<String>) -> String {
        var candidate = name
        var counter = 2
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        while used.contains(candidate.lowercased()) {
            candidate = ext.isEmpty ? "\(stem) \(counter)" : "\(stem) \(counter).\(ext)"
            counter += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}

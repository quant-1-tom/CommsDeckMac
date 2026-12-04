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
//  Only regular files are accepted, never links or Finder aliases. Deleting a note, or Start
//  over, removes the app's copy and each file it delivered, from the list kept in `.delivered`.
//  Files an agent added next to them are kept.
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
            // A Finder alias is a regular file that points elsewhere.
            if (try? url.resourceValues(forKeys: [.isAliasFileKey]))?.isAliasFile == true {
                throw AttachmentError.link(name: name)
            }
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

    /// Serializes changes to delivery records, so two agents taking the same note, or a
    /// delete during a delivery, cannot lose an entry.
    private static let recordLock = NSLock()

    /// One file the app copied into a workspace: its real path (no links in it) and its
    /// file number, so a file put in its place later is never mistaken for it.
    public struct DeliveredCopy: Equatable, Sendable {
        public let path: String
        public let fileNumber: UInt64
    }

    /// What a cleanup left behind.
    public struct RemovalSummary: Equatable, Sendable {
        /// Notes that had files.
        public var notes: Int
        /// Whether every delivered copy was dealt with. When false, the records of what is
        /// left are kept so a later delete or Start over can try again.
        public var complete: Bool

        public init(notes: Int, complete: Bool) {
            self.notes = notes
            self.complete = complete
        }
    }

    /// Removes one note's files: the app's copy, and each file it delivered to an agent's
    /// workspace. Only the very files the app created are removed: a recorded path whose
    /// folder now resolves elsewhere (for example through a link), or that holds a
    /// different file, is left alone and forgotten. The note's folder in the workspace is
    /// removed only if empty. A copy that cannot be removed keeps its entry, and the record
    /// is kept, so a later delete or Start over tries again. Returns whether there was anything.
    @discardableResult
    public func remove(noteID: String) throws -> Bool {
        try removeNote(noteID).existed
    }

    private func removeNote(_ noteID: String) throws -> (existed: Bool, complete: Bool) {
        guard let folder = folder(for: noteID), fileManager.fileExists(atPath: folder.path) else { return (false, true) }
        Self.recordLock.lock()
        defer { Self.recordLock.unlock() }

        var failed: [DeliveredCopy] = []
        for copy in deliveredCopies(noteID: noteID) {
            let url = URL(fileURLWithPath: copy.path)
            let parent = url.deletingLastPathComponent().path
            // The folder must still be the one the copy was made in, reached without any link.
            guard Self.isDeliveredCopyPath(url, noteID: noteID), Self.realPath(parent) == parent else { continue }
            switch Self.fileIdentity(copy.path) {
            case .some(let number) where number == copy.fileNumber:
                if Darwin.unlink(copy.path) != 0 { failed.append(copy); continue }
            default:
                break   // already gone, or something else is there now: not the app's to remove
            }
            _ = Darwin.rmdir(parent)   // removes the folder only when it is empty
        }

        if failed.isEmpty {
            try fileManager.removeItem(at: folder)
            return (true, true)
        }
        try writeRecord(failed, noteID: noteID)
        for name in (try? fileManager.contentsOfDirectory(atPath: folder.path)) ?? [] where name != ".delivered" {
            try? fileManager.removeItem(at: folder.appendingPathComponent(name))
        }
        return (true, false)
    }

    /// Removes every note's files and their delivered copies, for Start over. Each note
    /// folder is named, not matched with a wildcard.
    @discardableResult
    public func removeAll() throws -> RemovalSummary {
        let base = root.appendingPathComponent(Self.folderName, isDirectory: true)
        let ids = ((try? fileManager.contentsOfDirectory(atPath: base.path)) ?? [])
            .filter { TurnTraceStore.isSafeNoteID($0) }
        var summary = RemovalSummary(notes: 0, complete: true)
        for id in ids {
            let result = try removeNote(id)
            if result.existed { summary.notes += 1 }
            if !result.complete { summary.complete = false }
        }
        return summary
    }

    /// The record of the files the app copied into workspaces for a note: one
    /// `<file number> <path>` a line. Its name starts with a dot, so it can never collide
    /// with an attached file.
    private func deliveryRecord(noteID: String) -> URL? {
        folder(for: noteID)?.appendingPathComponent(".delivered")
    }

    /// Files the app copied into workspaces for the note.
    public func deliveredCopies(noteID: String) -> [DeliveredCopy] {
        guard let record = deliveryRecord(noteID: noteID),
              let text = try? String(contentsOf: record, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let space = line.firstIndex(of: " "), let number = UInt64(line[..<space]) else { return nil }
            return DeliveredCopy(path: String(line[line.index(after: space)...]), fileNumber: number)
        }
    }

    private func writeRecord(_ copies: [DeliveredCopy], noteID: String) throws {
        guard let record = deliveryRecord(noteID: noteID) else { throw CocoaError(.fileWriteInvalidFileName) }
        let text = copies.map { "\($0.fileNumber) \($0.path)" }.joined(separator: "\n") + "\n"
        try text.write(to: record, atomically: true, encoding: .utf8)
    }

    /// The path with every link resolved, or `nil` if it does not exist.
    static func realPath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The file number of a regular file at `path`, not following a link. `nil` for anything else.
    static func fileIdentity(_ path: String) -> UInt64? {
        var info = stat()
        guard Darwin.lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        return UInt64(info.st_ino)
    }

    /// Whether `url` has the shape of a delivered copy: `…/attachments/<noteID>/<safe name>`.
    /// A record edited by hand cannot make a delete reach anything else.
    public static func isDeliveredCopyPath(_ url: URL, noteID: String) -> Bool {
        let parent = url.deletingLastPathComponent()
        return isSafeName(url.lastPathComponent)
            && parent.lastPathComponent == noteID
            && parent.deletingLastPathComponent().lastPathComponent == folderName
    }

    /// Where an agent finds a note's files: `<workspace>/attachments/<noteID>/<name>`.
    public static func workspaceFile(_ attachment: NoteAttachment, noteID: String, workspace: URL) -> URL {
        workspace.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(noteID, isDirectory: true)
            .appendingPathComponent(attachment.name)
    }

    /// Copies the files of `notes` into the agent's workspace. Call it only when the agent's
    /// file tools are on. The folder gets a `.gitignore`, so files attached to an agent
    /// working in a repository never show up as changes. Anything already at a target is
    /// left alone, and nothing is copied if `attachments` or the note's folder is a link. A copy counts as delivered only once it is recorded; if the record
    /// cannot be written, the copy is taken back.
    public func deliver(_ notes: [Note], to workspace: URL) {
        let base = workspace.appendingPathComponent(Self.folderName, isDirectory: true)
        try? fileManager.createDirectory(at: base, withIntermediateDirectories: true)
        // The workspace itself may be reached through a link, but `attachments` and each note's
        // folder in it must be real folders: one that is a link could send copies anywhere.
        guard let realWorkspace = Self.realPath(workspace.path),
              Self.realPath(base.path) == realWorkspace + "/" + Self.folderName else { return }
        for note in notes where !note.attachments.isEmpty {
            let noteFolder = base.appendingPathComponent(note.id, isDirectory: true)
            try? fileManager.createDirectory(at: noteFolder, withIntermediateDirectories: true)
            let expected = realWorkspace + "/" + Self.folderName + "/" + note.id
            guard let realFolder = Self.realPath(noteFolder.path), realFolder == expected else { continue }
            for attachment in note.attachments {
                guard let source = file(attachment, noteID: note.id), isRegularFile(source) else { continue }
                let target = realFolder + "/" + attachment.name
                var info = stat()
                if Darwin.lstat(target, &info) == 0 { continue }   // not the app's
                Self.recordLock.lock()
                defer { Self.recordLock.unlock() }
                guard (try? fileManager.copyItem(atPath: source.path, toPath: target)) != nil,
                      let number = Self.fileIdentity(target) else { continue }
                var copies = deliveredCopies(noteID: note.id)
                copies.append(DeliveredCopy(path: target, fileNumber: number))
                do {
                    try writeRecord(copies, noteID: note.id)
                } catch {
                    _ = Darwin.unlink(target)
                    _ = Darwin.rmdir(realFolder)
                }
            }
            _ = Darwin.rmdir(noteFolder.path)   // nothing was delivered: leave no empty folder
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

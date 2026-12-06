//
//  JsonLinesStore.swift
//  CommsDeckCore
//
//  Concurrency-safe append-only JSON Lines (`.jsonl`) file helper.
//
//  Multiple processes (the Comms Deck macOS app and stdio MCP servers spawned
//  by Claude Code, Codex, Vibe, etc.) read and append to `log/messages.jsonl`
//  and `log/events.jsonl` in the same folder. Using POSIX `flock(2)` around
//  each single-line write ensures records never interleave across processes.
//

import Darwin
import Foundation

/// Reads and appends newline-delimited JSON records on disk with advisory file locking.
enum JsonLinesStore {

    private static func withStorage<T>(
        for file: URL, write: Bool, _ body: (EventStore?) throws -> T
    ) throws -> T {
        let folder = file.deletingLastPathComponent()
        guard folder.lastPathComponent == "log",
              MailboxMigration.logs.contains("log/" + file.lastPathComponent) else {
            return try body(nil)
        }
        return try MailboxMigration.withStorage(root: folder.deletingLastPathComponent(), write: write, body)
    }

    private static func logPath(_ file: URL) -> String { "log/" + file.lastPathComponent }

    static func append<T: Encodable>(
        _ value: T, to fileURL: URL, fileManager: FileManager = .default
    ) throws {
        try withStorage(for: fileURL, write: true) {
            try append(value, to: fileURL, fileManager: fileManager, store: $0)
        }
    }

    static func readAll<T: Decodable>(_ type: T.Type, from fileURL: URL) -> [T] {
        (try? withStorage(for: fileURL, write: false) {
            try readAll(type, from: fileURL, store: $0)
        }) ?? []
    }

    /// Appends a single `Encodable` value as one compact JSON line to `fileURL`,
    /// creating parent directories and the file itself if needed.
    static func append<T: Encodable>(
        _ value: T,
        to fileURL: URL,
        fileManager: FileManager = .default,
        store: EventStore?
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lineData = try encoder.encode(value)
        if let store {
            try store.appendMailboxRecord(logPath(fileURL), lineData)
            return
        }
        let folder = fileURL.deletingLastPathComponent()
        // SEC-11: the log folder is owner-only (0700).
        try LocalStateProtection.ensureFolder(folder, tighten: true)

        lineData.append(0x0A) // '\n'

        // An exclusive advisory lock keeps concurrent MCP processes from interleaving partial
        // lines. The lock is taken on the file that is on disk now: if a rewrite replaced the
        // file while this waited, it reopens the new one, so a note is never written to a
        // file that no longer exists.
        let fd = try lockedDescriptor(for: fileURL, flags: O_WRONLY | O_APPEND)
        defer { unlockAndClose(fd) }

        try lineData.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fd, baseAddress.advanced(by: written), rawBuffer.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
                written += result
            }
        }
    }

    /// `Darwin` exports both `struct flock` and `func flock(_:_:)`; binding the function
    /// signature disambiguates cleanly.
    private static let flockFile: (Int32, Int32) -> Int32 = flock

    /// Opens `fileURL` (creating it if needed), takes the exclusive lock, and returns the
    /// descriptor once it is certain to refer to the file currently at that path.
    private static func lockedDescriptor(for fileURL: URL, flags: Int32) throws -> Int32 {
        while true {
            // SEC-11: created 0600, and an older 0644 log is tightened to 0600 here.
            let fd = Darwin.open(fileURL.path, flags | O_CREAT | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
            guard fd >= 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            _ = fchmod(fd, LocalStateProtection.fileMode)
            _ = flockFile(fd, LOCK_EX)
            var held = Darwin.stat()
            var onDisk = Darwin.stat()
            if Darwin.fstat(fd, &held) == 0,
               lstat(fileURL.path, &onDisk) == 0,
               held.st_ino == onDisk.st_ino, held.st_dev == onDisk.st_dev {
                return fd
            }
            // The file was replaced while waiting for the lock. Try again on the new one.
            _ = flockFile(fd, LOCK_UN)
            Darwin.close(fd)
        }
    }

    private static func unlockAndClose(_ fd: Int32) {
        _ = flockFile(fd, LOCK_UN)
        Darwin.close(fd)
    }

    /// Removes every line for which `shouldRemove` is true, and returns how many were removed.
    ///
    /// Lines that cannot be read are kept untouched. The rest are written to a new file that
    /// replaces the old one in a single step, while the lock is held, so a reader sees either
    /// the old file or the new one and never half of it.
    @discardableResult
    static func removeLines(
        from fileURL: URL,
        fileManager: FileManager = .default,
        store: EventStore?,
        where shouldRemove: (Data) -> Bool
    ) throws -> Int {
        if let store {
            var removed = 0
            let path = logPath(fileURL)
            for record in try store.mailboxRecords(path) where shouldRemove(record.payload) {
                removed += try store.removeMailboxRecords(path, ordinal: record.ordinal)
            }
            return removed
        }
        guard fileManager.fileExists(atPath: fileURL.path) else { return 0 }
        let fd = try lockedDescriptor(for: fileURL, flags: O_RDWR)
        defer { unlockAndClose(fd) }

        let contents = try Data(contentsOf: fileURL)
        var kept = Data()
        var removed = 0
        for line in contents.split(separator: 0x0A, omittingEmptySubsequences: true) {
            let lineData = Data(line)
            if shouldRemove(lineData) {
                removed += 1
            } else {
                kept.append(lineData)
                kept.append(0x0A)
            }
        }
        guard removed > 0 else { return 0 }

        let temporary = fileURL.deletingLastPathComponent()
            .appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            try kept.write(to: temporary)
            try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            guard Darwin.rename(temporary.path, fileURL.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
        return removed
    }

    /// Reads and decodes all valid JSON lines from `fileURL` in file order.
    ///
    /// Returns an empty array if the file does not exist yet. Malformed lines
    /// (for instance after a hard power loss) are skipped so one corrupt line
    /// never bricks the chronological view.
    static func readAll<T: Decodable>(_ type: T.Type, from fileURL: URL, store: EventStore?) throws -> [T] {
        if let store {
            let decoder = JSONDecoder()
            return try store.mailboxRecords(logPath(fileURL)).compactMap { try? decoder.decode(type, from: $0.payload) }
        }
        // SEC-11: an existing log (and its folder) is tightened on read, not only on append.
        LocalStateProtection.restrictExisting(fileURL)
        guard let rawData = try? Data(contentsOf: fileURL),
              let content = String(data: rawData, encoding: .utf8) else {
            return []
        }
        let decoder = JSONDecoder()
        var results: [T] = []
        content.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { return }
            if let decoded = try? decoder.decode(T.self, from: data) {
                results.append(decoded)
            }
        }
        return results
    }
}

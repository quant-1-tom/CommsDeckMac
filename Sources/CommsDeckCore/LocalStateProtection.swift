//
//  LocalStateProtection.swift
//  CommsDeckCore
//
//  SEC-11 — Protect local state.
//
//  * `LocalStateProtection.writePrivate` writes a file the owner alone can read:
//    a temporary file is created `O_EXCL | O_NOFOLLOW` with mode 0600 and renamed
//    over the target, so there is no moment when the content sits in a file with
//    the process umask's wider mode. The flight log, the reasoning traces and the
//    revocation ledgers are written this way; the JSON Lines logs (`messages`,
//    `events`, `pilot`) are opened 0600 and tightened to 0600 on every append.
//    Existing logs and traces (and their folders) are also tightened when read,
//    through `restrictExisting`, so an older 0644 file does not wait for a write.
//  * `RevocationLedger` keeps the ids of revoked or rotated credential grants and
//    revoked approval grants on disk, never a token (an id the secret scan flags is
//    refused and kept in memory only), so a broker loaded after the
//    app restarts still refuses them. A ledger that exists but cannot be read
//    fails closed: every grant is treated as revoked.
//
//  What this cannot prove is listed in `docs/THREAT_REGISTER.md` (X21).
//

import Darwin
import Foundation

public enum LocalStateProtection {

    /// Mode for every file this module writes: owner read and write only.
    public static let fileMode: mode_t = 0o600

    /// Mode for a folder this module creates: owner only.
    public static let folderMode: Int = 0o700

    /// Creates `folder` with mode 0700 when it is missing. An existing folder keeps
    /// its mode unless `tighten` is true, in which case group and other access is
    /// removed (only for a real folder, never through a link).
    public static func ensureFolder(_ folder: URL, tighten: Bool = false) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folder.path) {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: folderMode])
            return
        }
        guard tighten else { return }
        var info = Darwin.stat()
        guard lstat(folder.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == getuid() else { return }
        if info.st_mode & 0o077 != 0 { _ = chmod(folder.path, mode_t(folderMode)) }
    }

    /// Writes `data` to `url` as a 0600 file, replacing what was there in one rename.
    /// The temporary file is created exclusively and never through a link.
    public static func writePrivate(_ data: Data, to url: URL) throws {
        try ensureFolder(url.deletingLastPathComponent())
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        let fd = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, fileMode)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var failure: Error?
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var written = 0
            while written < raw.count {
                let result = Darwin.write(fd, base.advanced(by: written), raw.count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    return
                }
                written += result
            }
        }
        // umask cannot widen a mode given to open, but set it explicitly anyway.
        if failure == nil, fchmod(fd, fileMode) != 0 { failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        Darwin.close(fd)
        if failure == nil, Darwin.rename(temporary.path, url.path) != 0 {
            failure = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        if let failure {
            _ = unlink(temporary.path)
            throw failure
        }
    }

    /// Removes group and other access from an existing regular file at `url`. A link
    /// or a file owned by someone else is left alone.
    public static func restrict(_ url: URL) {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == getuid(), info.st_mode & 0o077 != 0 else { return }
        _ = chmod(url.path, fileMode)
    }

    /// SEC-11 read-time tighten: when `url` already exists, removes group and other
    /// access from it and from its folder, without writing to the file and without
    /// creating anything. A legacy 0644 log or trace becomes 0600 on its first read.
    public static func restrictExisting(_ url: URL) {
        let folder = url.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: folder.path) {
            try? ensureFolder(folder, tighten: true)
        }
        restrict(url)
    }

    /// The permission bits of `url` (for example `0o600`), or nil when it is missing.
    public static func mode(of url: URL) -> Int? {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Int(info.st_mode & 0o777)
    }

    /// Points the credential broker's live store and the shared action broker at the
    /// revocation ledgers under `root`, loading what they hold. The app calls this
    /// once at launch, before any grant or approval is used.
    public static func attachRevocationLedgers(root: URL) {
        CredentialBroker.attachLedger(.credentials(root: root))
        ActionPolicyBroker.shared.attachRevocationLedger(.approvals(root: root))
    }
}

/// Revoked and rotated grant ids on disk (SEC-11). Holds ids, states and times only,
/// never a token, in a 0600 file.
public struct RevocationLedger: Sendable {

    public struct Entry: Codable, Equatable, Sendable {
        public let id: String
        /// `revoked` or `rotated`.
        public let state: String
        public let at: Date

        public init(id: String, state: String, at: Date) {
            self.id = id
            self.state = state
            self.at = at
        }
    }

    /// What a load found.
    public enum Contents: Equatable, Sendable {
        /// The newest state per id. Empty when the file does not exist yet.
        case entries([String: String])
        /// The file exists but could not be read or decoded. Callers fail closed.
        case unreadable
    }

    /// The most entries kept. Older ones are dropped first; see THREAT_REGISTER X21.
    public static let capacity = 5_000
    private static let lock = NSLock()

    public let file: URL

    public init(file: URL) { self.file = file }

    /// `<root>/config/credential-revocations.json`.
    public static func credentials(root: URL) -> RevocationLedger {
        RevocationLedger(file: root.appendingPathComponent("config/credential-revocations.json"))
    }

    /// `<root>/config/approval-revocations.json`.
    public static func approvals(root: URL) -> RevocationLedger {
        RevocationLedger(file: root.appendingPathComponent("config/approval-revocations.json"))
    }

    public func load() -> Contents {
        Self.lock.withLock { readLocked() }
    }

    /// Thrown by `record` when the id itself looks like a credential.
    public struct CredentialInID: Error, Equatable, Sendable {
        /// The secret-scan rule names that matched (never the id itself).
        public let kinds: [String]
    }

    /// Adds one entry and rewrites the file at 0600.
    ///
    /// Refuses (throws `CredentialInID`, file untouched) when the secret scan finds a
    /// credential in `id`, so a token passed as a grant id never reaches disk. Callers
    /// keep their in-memory revocation either way.
    public func record(id: String, state: String, at: Date = Date()) throws {
        let kinds = CredentialBroker.foundSecrets(in: id)
        guard kinds.isEmpty else { throw CredentialInID(kinds: kinds) }
        try Self.lock.withLock {
            var list: [Entry] = []
            if FileManager.default.fileExists(atPath: file.path) {
                guard let data = try? Data(contentsOf: file),
                      let decoded = try? JSONDecoder().decode([Entry].self, from: data) else {
                    // Never overwrite an unreadable ledger: it may hold revocations.
                    throw CocoaError(.fileReadCorruptFile)
                }
                list = decoded
            }
            list.append(Entry(id: id, state: state, at: at))
            if list.count > Self.capacity { list.removeFirst(list.count - Self.capacity) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try LocalStateProtection.writePrivate(try encoder.encode(list), to: file)
        }
    }

    private func readLocked() -> Contents {
        guard FileManager.default.fileExists(atPath: file.path) else { return .entries([:]) }
        guard let data = try? Data(contentsOf: file),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return .unreadable }
        var states: [String: String] = [:]
        for entry in list { states[entry.id] = entry.state }
        return .entries(states)
    }
}

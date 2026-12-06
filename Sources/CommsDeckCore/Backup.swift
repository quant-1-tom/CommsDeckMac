//
//  Backup.swift
//  CommsDeckCore
//
//  OPS-01 — Verified backup and restore of Comms Deck's own state and settings.
//
//  * `BackupScope` names what a snapshot holds: the app's own folders under the app
//    root (`log`, `inbox`, `delivered`, `seats`, `reasoning`, `subagents`,
//    `attachments`, `config`) and the orbital memory notes under
//    `config/claude/projects/*/memory`. Sign-in and tool folders (`grok`, `codex`,
//    `github`, `devin`, `vibe`, `config/tools`, the rest of `config/claude`), agent
//    workspaces (`agents`, which can hold copies of project files) and anything outside
//    the app root are never read or written. Links are never followed.
//  * `BackupSnapshot.create` writes a snapshot folder: `manifest.json`, its SHA-256 in
//    `manifest.sha256`, and one blob per file under `blobs/`. Each file is read until
//    two reads agree on size and modification time; the SQLite event store is copied
//    with `VACUUM INTO`, so a live WAL cannot leave a torn copy. The app's settings
//    (the `local.commsdeck.mac` defaults domain) are stored as one binary plist entry.
//  * With a passphrase, every blob is sealed with AES-256-GCM and the manifest is
//    signed with HMAC-SHA256; keys come from PBKDF2-SHA256 over the passphrase and a
//    random salt kept in the manifest. Without one, files are 0600 in a 0700 folder.
//  * `BackupRestore.verify` checks the manifest digest (and signature), every blob's
//    SHA-256, every decrypted file's SHA-256, every path against the scope, and that
//    the snapshot holds no file the manifest does not list. Any mismatch throws.
//  * `BackupRestore.preview` compares a verified snapshot with the live state and writes
//    nothing. `BackupRestore.apply` takes that preview, refuses if any target changed
//    since it was made, can write a safety snapshot first, and then writes only the
//    added or changed files, each through `LocalStateProtection.writePrivate`, never
//    through a link and never outside the scope. Live files the snapshot does not hold
//    are left in place.
//
//  Restore while the app is closed: open stores are not told about replaced files.
//

import CommonCrypto
import CryptoKit
import Darwin
import Foundation
import SQLite3

// MARK: - Errors

public enum BackupError: Error, Equatable, CustomStringConvertible {
    case destinationNotEmpty(String)
    case destinationInsideRoot
    case manifestMissing
    case manifestUnreadable(String)
    case manifestDigestMismatch
    case manifestSignatureMismatch
    case unsupportedFormat(String)
    case passphraseRequired
    case unsafePath(String)
    case outOfScope(String)
    case duplicatePath(String)
    case blobMissing(String)
    case checksumMismatch(String)
    case decryptFailed(String)
    case unexpectedFile(String)
    case targetChangedSincePreview(String)
    case unsafeTarget(String)
    case io(String)

    public var description: String {
        switch self {
        case .destinationNotEmpty(let p): return "backup destination is not empty: \(p)"
        case .destinationInsideRoot: return "backup destination is inside the app folder"
        case .manifestMissing: return "snapshot has no manifest"
        case .manifestUnreadable(let m): return "manifest cannot be read: \(m)"
        case .manifestDigestMismatch: return "manifest does not match its SHA-256"
        case .manifestSignatureMismatch: return "manifest signature does not match (wrong passphrase or tampered)"
        case .unsupportedFormat(let f): return "unsupported snapshot format: \(f)"
        case .passphraseRequired: return "snapshot is encrypted; a passphrase is required"
        case .unsafePath(let p): return "unsafe path in manifest: \(p)"
        case .outOfScope(let p): return "path outside backup scope: \(p)"
        case .duplicatePath(let p): return "path listed twice: \(p)"
        case .blobMissing(let p): return "blob missing for \(p)"
        case .checksumMismatch(let p): return "checksum mismatch for \(p)"
        case .decryptFailed(let p): return "cannot decrypt \(p)"
        case .unexpectedFile(let p): return "snapshot holds a file the manifest does not list: \(p)"
        case .targetChangedSincePreview(let p): return "live file changed since the preview: \(p)"
        case .unsafeTarget(let p): return "restore target is a link or not a plain file/folder: \(p)"
        case .io(let m): return "I/O error: \(m)"
        }
    }
}

// MARK: - Scope

/// What a snapshot may hold, as paths relative to the app root.
public struct BackupScope: Sendable {
    /// Top-level folders (or files) included, recursively.
    public var included: [String]
    /// Prefixes never included, even under an included folder.
    public var excluded: [String]
    /// Under this prefix, only files inside a `memory` folder one level down are included.
    public var memoryPrefix: String?

    public init(included: [String], excluded: [String], memoryPrefix: String?) {
        self.included = included
        self.excluded = excluded
        self.memoryPrefix = memoryPrefix
    }

    /// The app's own state and settings.
    public static let appState = BackupScope(
        included: ["log", "inbox", "delivered", "seats", "reasoning", "subagents", "attachments", "config"],
        excluded: ["config/tools", "config/claude", "agents", "grok", "codex", "github", "devin", "vibe"],
        memoryPrefix: "config/claude/projects"
    )

    /// File names never copied: SQLite side files and in-flight temporary files.
    static func isTransient(_ name: String) -> Bool {
        name.hasSuffix("-wal") || name.hasSuffix("-shm") || name.hasSuffix("-journal")
            || (name.hasPrefix(".") && name.hasSuffix(".tmp")) || name == ".DS_Store"
    }

    /// True when `path` (already checked by `isSafeRelativePath`) may be backed up or restored.
    public func contains(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last, !BackupScope.isTransient(name) else { return false }
        if let memoryPrefix, path.hasPrefix(memoryPrefix + "/") {
            let rest = path.dropFirst(memoryPrefix.count + 1).split(separator: "/")
            return rest.count >= 3 && rest[1] == "memory"
        }
        for prefix in excluded where path == prefix || path.hasPrefix(prefix + "/") { return false }
        return included.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Relative, no `.`/`..`/empty components, no NUL, no backslash tricks.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\0"), !path.contains("\\") else { return false }
        for part in path.split(separator: "/", omittingEmptySubsequences: false) {
            if part.isEmpty || part == "." || part == ".." { return false }
        }
        return true
    }
}

// MARK: - Manifest

public struct BackupEntry: Codable, Equatable, Sendable {
    /// Path relative to the app root, or `BackupManifest.defaultsPath` for settings.
    public var path: String
    /// Blob file inside the snapshot, `blobs/NNNNNN`.
    public var blob: String
    /// Size of the restored (plaintext) file.
    public var size: Int
    /// SHA-256 of the restored (plaintext) file, hex.
    public var sha256: String
    /// SHA-256 of the stored blob (ciphertext when encrypted), hex.
    public var blobSHA256: String
}

public struct BackupKDF: Codable, Equatable, Sendable {
    public var algorithm: String
    public var salt: String
    public var iterations: Int
}

public struct BackupManifest: Codable, Equatable, Sendable {
    public static let formatName = "commsdeck-backup"
    public static let formatVersion = 1
    /// Manifest path used for the settings (defaults domain) entry.
    public static let defaultsPath = "@settings/defaults.plist"

    public var format: String
    public var version: Int
    public var createdAt: Date
    public var defaultsDomain: String?
    public var encryption: String?
    public var kdf: BackupKDF?
    public var entries: [BackupEntry]
    /// Paths seen but not copied, with the reason (link, not a plain file, unstable, too large).
    public var skipped: [String: String]
}

/// A snapshot that passed every check, with its plaintext held in memory.
public struct VerifiedBackup {
    public let manifest: BackupManifest
    /// Plaintext by manifest path.
    public let contents: [String: Data]
}

// MARK: - Crypto helpers

enum BackupCrypto {
    static func hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    /// PBKDF2-SHA256 → 64 bytes: the first 32 seal blobs, the last 32 sign the manifest.
    static func keys(passphrase: String, salt: Data, iterations: Int) throws -> (seal: SymmetricKey, mac: SymmetricKey) {
        let password = Array(passphrase.utf8)
        var derived = [UInt8](repeating: 0, count: 64)
        let status = salt.withUnsafeBytes { saltRaw in
            password.withUnsafeBufferPointer { pw in
                pw.baseAddress!.withMemoryRebound(to: Int8.self, capacity: max(password.count, 1)) { pwPtr in
                    CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pwPtr, password.count,
                                         saltRaw.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                         CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                                         &derived, derived.count)
                }
            }
        }
        guard status == kCCSuccess else { throw BackupError.io("key derivation failed (\(status))") }
        return (SymmetricKey(data: derived[0..<32]), SymmetricKey(data: derived[32..<64]))
    }
}

// MARK: - Snapshot

public enum BackupSnapshot {
    /// The app's settings domain (see `scripts/make-app.sh`).
    public static let appDefaultsDomain = "local.commsdeck.mac"
    public static let defaultIterations = 310_000
    public static let maxFileBytes = 256 * 1024 * 1024

    /// Writes a snapshot of `root` (limited to `scope`) into `destination`, which must be
    /// missing or empty and outside `root`. Returns the manifest that was written.
    @discardableResult
    public static func create(root: URL, at destination: URL, scope: BackupScope = .appState,
                              defaultsDomain: String? = appDefaultsDomain,
                              passphrase: String? = nil, iterations: Int = defaultIterations,
                              now: Date = Date()) throws -> BackupManifest {
        let fm = FileManager.default
        let rootPath = resolved(root)
        let destPath = resolved(destination)
        if destPath == rootPath || destPath.hasPrefix(rootPath + "/") { throw BackupError.destinationInsideRoot }
        if fm.fileExists(atPath: destination.path),
           !((try? fm.contentsOfDirectory(atPath: destination.path)) ?? ["?"]).isEmpty {
            throw BackupError.destinationNotEmpty(destination.path)
        }
        try LocalStateProtection.ensureFolder(destination, tighten: true)
        let blobs = destination.appendingPathComponent("blobs", isDirectory: true)
        try LocalStateProtection.ensureFolder(blobs)

        var keys: (seal: SymmetricKey, mac: SymmetricKey)?
        var kdf: BackupKDF?
        if let passphrase {
            let salt = BackupCrypto.randomBytes(16)
            keys = try BackupCrypto.keys(passphrase: passphrase, salt: salt, iterations: iterations)
            kdf = BackupKDF(algorithm: "PBKDF2-SHA256", salt: salt.base64EncodedString(), iterations: iterations)
        }

        var skipped: [String: String] = [:]
        var collected: [(String, Data)] = []
        for (path, url) in enumerate(root: root, scope: scope, skipped: &skipped) {
            if url.lastPathComponent == EventStore.fileName {
                do { collected.append((path, try sqliteCopy(url))) } catch { skipped[path] = "sqlite copy failed: \(error)" }
                continue
            }
            switch stableRead(url) {
            case .success(let data): collected.append((path, data))
            case .failure(let reason): skipped[path] = reason
            }
        }
        if let defaultsDomain, let domain = UserDefaults.standard.persistentDomain(forName: defaultsDomain) {
            let data = try PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0)
            collected.append((BackupManifest.defaultsPath, data))
        }

        var entries: [BackupEntry] = []
        for (index, item) in collected.sorted(by: { $0.0 < $1.0 }).enumerated() {
            let (path, plain) = item
            let blobName = String(format: "blobs/%06d", index + 1)
            var stored = plain
            if let keys {
                guard let sealed = try AES.GCM.seal(plain, using: keys.seal,
                                                    authenticating: Data(path.utf8)).combined else {
                    throw BackupError.io("seal failed for \(path)")
                }
                stored = sealed
            }
            try LocalStateProtection.writePrivate(stored, to: destination.appendingPathComponent(blobName))
            entries.append(BackupEntry(path: path, blob: blobName, size: plain.count,
                                       sha256: BackupCrypto.hex(plain), blobSHA256: BackupCrypto.hex(stored)))
        }

        let manifest = BackupManifest(format: BackupManifest.formatName, version: BackupManifest.formatVersion,
                                      createdAt: now, defaultsDomain: defaultsDomain,
                                      encryption: keys == nil ? nil : "AES-256-GCM", kdf: kdf,
                                      entries: entries, skipped: skipped)
        let manifestData = try encoder.encode(manifest)
        try LocalStateProtection.writePrivate(manifestData, to: destination.appendingPathComponent("manifest.json"))
        try LocalStateProtection.writePrivate(Data(BackupCrypto.hex(manifestData).utf8),
                                              to: destination.appendingPathComponent("manifest.sha256"))
        if let keys {
            let mac = Data(HMAC<SHA256>.authenticationCode(for: manifestData, using: keys.mac))
            try LocalStateProtection.writePrivate(Data(mac.base64EncodedString().utf8),
                                                  to: destination.appendingPathComponent("manifest.seal"))
        }
        return manifest
    }

    /// `url` with links resolved in its deepest existing ancestor (the rest may not exist yet).
    static func resolved(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var path = existing.resolvingSymlinksInPath().path
        for part in rest { path += (path.hasSuffix("/") ? "" : "/") + part }
        return path
    }

    static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    /// Plain files under `root` in `scope`, never following a link.
    static func enumerate(root: URL, scope: BackupScope, skipped: inout [String: String]) -> [(String, URL)] {
        var found: [(String, URL)] = []
        func walk(_ folder: URL, _ relative: String) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
            for name in names.sorted() {
                let path = relative.isEmpty ? name : relative + "/" + name
                let url = folder.appendingPathComponent(name)
                var info = Darwin.stat()
                guard lstat(url.path, &info) == 0 else { continue }
                let kind = info.st_mode & S_IFMT
                if kind == S_IFDIR {
                    // Descend only where something in scope could live.
                    if couldContain(scope: scope, folder: path) { walk(url, path) }
                } else if scope.contains(path) {
                    if kind == S_IFREG {
                        if info.st_size > maxFileBytes { skipped[path] = "larger than \(maxFileBytes) bytes" }
                        else { found.append((path, url)) }
                    } else if kind == S_IFLNK {
                        skipped[path] = "link (not followed)"
                    } else {
                        skipped[path] = "not a plain file"
                    }
                }
            }
        }
        walk(root, "")
        return found
    }

    static func couldContain(scope: BackupScope, folder: String) -> Bool {
        if let m = scope.memoryPrefix, folder == m || folder.hasPrefix(m + "/") || m.hasPrefix(folder + "/") {
            return true
        }
        for prefix in scope.excluded where folder == prefix || folder.hasPrefix(prefix + "/") { return false }
        return scope.included.contains { folder == $0 || folder.hasPrefix($0 + "/") || $0.hasPrefix(folder + "/") }
    }

    enum ReadResult { case success(Data), failure(String) }

    /// Reads `url` until two reads agree on size and modification time (at most 5 tries).
    static func stableRead(_ url: URL) -> ReadResult {
        func signature() -> (Int64, Int, Int)? {
            var info = Darwin.stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
            return (Int64(info.st_size), info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        }
        for _ in 0..<5 {
            guard let before = signature() else { return .failure("vanished or not a plain file") }
            guard let data = try? Data(contentsOf: url) else { return .failure("unreadable") }
            guard let after = signature() else { return .failure("vanished while reading") }
            if before == after, Int64(data.count) == after.0 { return .success(data) }
            usleep(20_000)
        }
        return .failure("kept changing while being read")
    }

    /// A transactionally consistent copy of an SQLite database (`VACUUM INTO`).
    static func sqliteCopy(_ url: URL) throws -> Data {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-backup-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: temp) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw BackupError.io(message)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 5_000)
        let escaped = temp.path.replacingOccurrences(of: "'", with: "''")
        guard sqlite3_exec(db, "VACUUM INTO '\(escaped)'", nil, nil, nil) == SQLITE_OK else {
            throw BackupError.io(String(cString: sqlite3_errmsg(db)))
        }
        return try Data(contentsOf: temp)
    }
}

// MARK: - Restore

public struct RestorePreview: Equatable {
    public enum Change: String, Codable, Equatable { case add, replace, unchanged }

    public struct Item: Equatable {
        public let path: String
        public let change: Change
        /// SHA-256 of the live file when the preview was made (nil when missing).
        public let liveSHA256: String?
        public let snapshotSHA256: String
    }

    public let root: URL
    public let items: [Item]
    /// Live files in scope that the snapshot does not hold. Restore leaves them in place.
    public let keptLiveOnly: [String]

    public var willWrite: [Item] { items.filter { $0.change != .unchanged } }

    /// One line per change, for showing the owner before anything is written.
    public var summary: String {
        var lines = items.filter { $0.change != .unchanged }.map { "\($0.change.rawValue.uppercased())  \($0.path)" }
        lines.append("\(items.filter { $0.change == .add }.count) to add, "
                     + "\(items.filter { $0.change == .replace }.count) to replace, "
                     + "\(items.filter { $0.change == .unchanged }.count) unchanged, "
                     + "\(keptLiveOnly.count) live-only kept")
        return lines.joined(separator: "\n")
    }
}

public struct RestoreReport: Equatable {
    public let written: [String]
    public let safetySnapshot: URL?
}

public enum BackupRestore {

    /// Checks every part of the snapshot at `snapshot` and returns its plaintext.
    public static func verify(snapshot: URL, passphrase: String? = nil,
                              scope: BackupScope = .appState) throws -> VerifiedBackup {
        let fm = FileManager.default
        let manifestURL = snapshot.appendingPathComponent("manifest.json")
        guard let manifestData = try? readPlain(manifestURL) else { throw BackupError.manifestMissing }
        guard let digest = try? readPlain(snapshot.appendingPathComponent("manifest.sha256")),
              String(decoding: digest, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == BackupCrypto.hex(manifestData) else { throw BackupError.manifestDigestMismatch }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: BackupManifest
        do { manifest = try decoder.decode(BackupManifest.self, from: manifestData) }
        catch { throw BackupError.manifestUnreadable("\(error)") }
        guard manifest.format == BackupManifest.formatName, manifest.version == BackupManifest.formatVersion else {
            throw BackupError.unsupportedFormat("\(manifest.format) v\(manifest.version)")
        }

        var keys: (seal: SymmetricKey, mac: SymmetricKey)?
        if manifest.encryption != nil {
            guard manifest.encryption == "AES-256-GCM", let kdf = manifest.kdf, kdf.algorithm == "PBKDF2-SHA256",
                  kdf.iterations >= 1, kdf.iterations <= 10_000_000, let salt = Data(base64Encoded: kdf.salt) else {
                throw BackupError.unsupportedFormat("encryption parameters")
            }
            guard let passphrase else { throw BackupError.passphraseRequired }
            let derived = try BackupCrypto.keys(passphrase: passphrase, salt: salt, iterations: kdf.iterations)
            guard let sealText = try? readPlain(snapshot.appendingPathComponent("manifest.seal")),
                  let mac = Data(base64Encoded: String(decoding: sealText, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)),
                  HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: manifestData, using: derived.mac) else {
                throw BackupError.manifestSignatureMismatch
            }
            keys = derived
        }

        var seenPaths = Set<String>()
        var expectedFiles: Set<String> = ["manifest.json", "manifest.sha256"]
        if keys != nil { expectedFiles.insert("manifest.seal") }
        var contents: [String: Data] = [:]
        for entry in manifest.entries {
            if entry.path == BackupManifest.defaultsPath {
                guard manifest.defaultsDomain != nil else { throw BackupError.outOfScope(entry.path) }
            } else {
                guard BackupScope.isSafeRelativePath(entry.path) else { throw BackupError.unsafePath(entry.path) }
                guard scope.contains(entry.path) else { throw BackupError.outOfScope(entry.path) }
            }
            guard seenPaths.insert(entry.path).inserted else { throw BackupError.duplicatePath(entry.path) }
            guard entry.blob.range(of: #"^blobs/[0-9]{6}$"#, options: .regularExpression) != nil,
                  expectedFiles.insert(entry.blob).inserted else { throw BackupError.unsafePath(entry.blob) }
            guard let stored = try? readPlain(snapshot.appendingPathComponent(entry.blob)) else {
                throw BackupError.blobMissing(entry.path)
            }
            guard BackupCrypto.hex(stored) == entry.blobSHA256 else { throw BackupError.checksumMismatch(entry.path) }
            var plain = stored
            if let keys {
                do {
                    plain = try AES.GCM.open(AES.GCM.SealedBox(combined: stored), using: keys.seal,
                                             authenticating: Data(entry.path.utf8))
                } catch { throw BackupError.decryptFailed(entry.path) }
            }
            guard plain.count == entry.size, BackupCrypto.hex(plain) == entry.sha256 else {
                throw BackupError.checksumMismatch(entry.path)
            }
            contents[entry.path] = plain
        }

        // Nothing extra: a planted file is a sign of tampering.
        let base = snapshot.standardizedFileURL.path
        if let walker = fm.enumerator(atPath: base) {
            while let rel = walker.nextObject() as? String {
                var info = Darwin.stat()
                guard lstat(base + "/" + rel, &info) == 0 else { continue }
                if (info.st_mode & S_IFMT) == S_IFDIR, rel == "blobs" { continue }
                if !expectedFiles.contains(rel) { throw BackupError.unexpectedFile(rel) }
            }
        }
        return VerifiedBackup(manifest: manifest, contents: contents)
    }

    /// Compares `backup` with the live state under `root`. Writes nothing.
    public static func preview(_ backup: VerifiedBackup, root: URL, scope: BackupScope = .appState) -> RestorePreview {
        var items: [RestorePreview.Item] = []
        for entry in backup.manifest.entries {
            let domain = backup.manifest.defaultsDomain
            let liveHash = liveHash(entry.path, root: root, domain: domain)
            let wanted = entry.path == BackupManifest.defaultsPath
                ? backup.contents[entry.path].flatMap(settingsHash) : entry.sha256
            let change: RestorePreview.Change = liveHash == nil ? .add : (liveHash == wanted ? .unchanged : .replace)
            items.append(.init(path: entry.path, change: change, liveSHA256: liveHash, snapshotSHA256: entry.sha256))
        }
        var skipped: [String: String] = [:]
        let held = Set(backup.manifest.entries.map(\.path))
        let liveOnly = BackupSnapshot.enumerate(root: root, scope: scope, skipped: &skipped)
            .map(\.0).filter { !held.contains($0) }.sorted()
        return RestorePreview(root: root, items: items, keptLiveOnly: liveOnly)
    }

    /// Writes the added and changed files from `preview`. Refuses if any target changed since
    /// the preview. With `safetySnapshotAt`, first snapshots the live state there.
    @discardableResult
    public static func apply(_ preview: RestorePreview, from backup: VerifiedBackup,
                             safetySnapshotAt: URL? = nil, safetyPassphrase: String? = nil,
                             scope: BackupScope = .appState) throws -> RestoreReport {
        let root = preview.root
        let domain = backup.manifest.defaultsDomain
        // Re-check every target before the first write.
        for item in preview.willWrite {
            if item.path != BackupManifest.defaultsPath {
                guard BackupScope.isSafeRelativePath(item.path), scope.contains(item.path) else {
                    throw BackupError.outOfScope(item.path)
                }
                try checkTarget(item.path, root: root)
            }
            let now = liveHash(item.path, root: root, domain: domain)
            guard now == item.liveSHA256 else { throw BackupError.targetChangedSincePreview(item.path) }
            guard backup.contents[item.path].map(BackupCrypto.hex) == item.snapshotSHA256 else {
                throw BackupError.checksumMismatch(item.path)
            }
        }
        var safety: URL?
        if let safetySnapshotAt, !preview.willWrite.isEmpty {
            try BackupSnapshot.create(root: root, at: safetySnapshotAt, scope: scope, defaultsDomain: domain,
                                      passphrase: safetyPassphrase)
            safety = safetySnapshotAt
        }
        var written: [String] = []
        for item in preview.willWrite {
            guard let data = backup.contents[item.path] else { continue }
            if item.path == BackupManifest.defaultsPath {
                guard let domain,
                      let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                    throw BackupError.io("settings entry is not a dictionary")
                }
                UserDefaults.standard.setPersistentDomain(plist, forName: domain)
            } else {
                try checkTarget(item.path, root: root)
                let target = root.appendingPathComponent(item.path)
                try createFolders(for: item.path, root: root)
                if target.lastPathComponent == EventStore.fileName {
                    // A stale WAL would be replayed onto the restored database.
                    for side in ["-wal", "-shm"] { _ = unlink(target.path + side) }
                }
                try LocalStateProtection.writePrivate(data, to: target)
            }
            written.append(item.path)
        }
        return RestoreReport(written: written, safetySnapshot: safety)
    }

    // MARK: helpers

    static func readPlain(_ url: URL) throws -> Data {
        var info = Darwin.stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw BackupError.unsafeTarget(url.lastPathComponent)
        }
        return try Data(contentsOf: url)
    }

    /// Hash used to compare live state: file bytes, or a key-order-independent hash of the
    /// settings (binary plist bytes vary with dictionary order).
    static func liveHash(_ path: String, root: URL, domain: String?) -> String? {
        guard let data = liveData(path, root: root, domain: domain) else { return nil }
        return path == BackupManifest.defaultsPath ? settingsHash(data) : BackupCrypto.hex(data)
    }

    static func settingsHash(_ plistData: Data) -> String? {
        guard let object = try? PropertyListSerialization.propertyList(from: plistData, format: nil) else { return nil }
        return BackupCrypto.hex(Data(canonical(object).utf8))
    }

    static func canonical(_ object: Any) -> String {
        switch object {
        case let dict as [String: Any]:
            return "{" + dict.keys.sorted().map { "\($0.debugDescription):\(canonical(dict[$0]!))" }.joined(separator: ",") + "}"
        case let array as [Any]: return "[" + array.map(canonical).joined(separator: ",") + "]"
        case let data as Data: return "d:" + data.base64EncodedString()
        case let date as Date: return "t:\(date.timeIntervalSinceReferenceDate)"
        case let string as String: return "s:" + string.debugDescription
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "b:\(number.boolValue)" : "n:\(number)"
        default: return "?:\(object)"
        }
    }

    static func liveData(_ path: String, root: URL, domain: String?) -> Data? {
        if path == BackupManifest.defaultsPath {
            guard let domain, let dict = UserDefaults.standard.persistentDomain(forName: domain) else { return nil }
            return try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
        }
        guard BackupScope.isSafeRelativePath(path) else { return nil }
        let url = root.appendingPathComponent(path)
        if url.lastPathComponent == EventStore.fileName, FileManager.default.fileExists(atPath: url.path) {
            // With no pending WAL the file itself is the whole database: compare its bytes
            // without opening it (no -shm write). Otherwise take a consistent copy.
            let wal = (try? FileManager.default.attributesOfItem(atPath: url.path + "-wal"))?[.size] as? Int ?? 0
            if wal > 0 { return try? BackupSnapshot.sqliteCopy(url) }
        }
        return try? readPlain(url)
    }

    /// Every existing component under `root` must be a real folder, and the target, if it
    /// exists, a plain file: a link planted anywhere on the way stops the restore.
    static func checkTarget(_ path: String, root: URL) throws {
        let parts = path.split(separator: "/").map(String.init)
        var current = root
        for (index, part) in parts.enumerated() {
            current = current.appendingPathComponent(part)
            var info = Darwin.stat()
            guard lstat(current.path, &info) == 0 else { return }
            let kind = info.st_mode & S_IFMT
            let isLast = index == parts.count - 1
            if isLast ? kind != S_IFREG : kind != S_IFDIR { throw BackupError.unsafeTarget(path) }
        }
    }

    static func createFolders(for path: String, root: URL) throws {
        var current = root
        for part in path.split(separator: "/").dropLast() {
            current = current.appendingPathComponent(String(part))
            if !FileManager.default.fileExists(atPath: current.path) {
                try LocalStateProtection.ensureFolder(current)
            }
        }
    }
}

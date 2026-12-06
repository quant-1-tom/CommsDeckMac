import CryptoKit
import Darwin
import Foundation

/// Imports the legacy mailbox and publishes its authority marker in the same SQLite transaction.
public enum MailboxMigration {
    static let version = 1
    static let logs = ["log/messages.jsonl", "log/events.jsonl", "log/pilot.jsonl"]

    public struct Source: Codable, Equatable, Sendable {
        public let path: String
        public let count: Int
        /// SHA-256 over records, each preceded by its big-endian UInt64 byte count.
        public let sha256: String
    }

    public struct Manifest: Codable, Equatable, Sendable {
        public let version: Int
        public let sources: [Source]
    }

    /// Keep the mailbox store under the log directory cleared by AppReset.
    public static func storeFolder(in root: URL) -> URL {
        root.appendingPathComponent("log", isDirectory: true)
    }

    @discardableResult
    public static func migrate(root: URL) throws -> Manifest {
        try withRootLock(root, create: true) {
            let store = try EventStore(folder: storeFolder(in: root))
            return try store.withMailboxTransaction {
                if let manifest = try store.mailboxManifest() { return manifest }

                let sources = try sourcePaths(in: root).map { path in
                    let bytes = try Data(contentsOf: root.appendingPathComponent(path))
                    let records = logs.contains(path) ? bytes.split(separator: 0x0A) : [bytes]
                    var digest = SHA256()
                    for record in records {
                        withUnsafeBytes(of: UInt64(record.count).bigEndian) { digest.update(bufferPointer: $0) }
                        digest.update(data: record)
                        try store.appendMailboxRecord(path, record)
                    }
                    return Source(path: path, count: records.count,
                                  sha256: digest.finalize().map { String(format: "%02x", $0) }.joined())
                }
                let manifest = Manifest(version: version, sources: sources)
                try store.finishMailboxImport(manifest)
                return manifest
            }
        }
    }

    /// Every participating writer takes the root lock before choosing a backend.
    static func withStorage<T>(root: URL, write: Bool, _ body: (EventStore?) throws -> T) throws -> T {
        try withRootLock(root, create: write) {
            let folder = storeFolder(in: root)
            guard try kind(of: folder.appendingPathComponent(EventStore.fileName)) != nil else {
                return try body(nil)
            }
            let store = try EventStore(folder: folder)
            return try store.withMailboxTransaction {
                let active = try store.mailboxManifest() != nil
                return try body(active ? store : nil)
            }
        }
    }

    private static func withRootLock<T>(_ root: URL, create: Bool, _ body: () throws -> T) throws -> T {
        if create { try LocalStateProtection.ensureFolder(root) }
        let descriptor = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            if !create && errno == ENOENT { return try body() }
            throw posixError()
        }
        defer { Darwin.close(descriptor) }
        while flockFile(descriptor, LOCK_EX) != 0 {
            if errno != EINTR { throw posixError() }
        }
        return try body()
    }

    private static let flockFile: (Int32, Int32) -> Int32 = flock

    private static func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private static func kind(of url: URL) throws -> Int32? {
        var info = Darwin.stat()
        if lstat(url.path, &info) == 0 { return Int32(info.st_mode & S_IFMT) }
        if errno == ENOENT { return nil }
        throw posixError()
    }

    private static func children(of root: URL, _ path: String) throws -> [String] {
        let url = root.appendingPathComponent(path)
        guard let type = try kind(of: url) else { return [] }
        guard type == S_IFDIR else { throw CocoaError(.fileReadUnsupportedScheme) }
        return try FileManager.default.contentsOfDirectory(atPath: url.path)
            .filter { !$0.hasPrefix(".") }
            .map { path + "/" + $0 }
    }

    private static func sourcePaths(in root: URL) throws -> [String] {
        var paths = logs + (try children(of: root, "seats").filter { $0.hasSuffix(".json") })
        for base in ["inbox", "delivered"] {
            for directory in try children(of: root, base) {
                let type = try kind(of: root.appendingPathComponent(directory))
                guard type != Int32(S_IFREG) else { continue }
                paths += try children(of: root, directory).filter { $0.hasSuffix(".json") }
            }
        }
        return try paths.sorted().filter { path in
            guard let type = try kind(of: root.appendingPathComponent(path)) else { return false }
            guard type == S_IFREG else { throw CocoaError(.fileReadUnsupportedScheme) }
            return true
        }
    }
}

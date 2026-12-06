//
//  BackupChecks.swift
//  CommsDeckSelfTest
//
//  OPS-01 — verified backup and restore: round trip, encryption, tamper rejection,
//  preview without writes, and project files never touched.
//

import CommsDeckCore
import CryptoKit
import Darwin
import Foundation
import SQLite3

private let fastIterations = 1_000

private func tempFolder(_ label: String) -> URL {
    FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-backup-\(label)-\(UUID().uuidString)", isDirectory: true)
}

private func put(_ text: String, _ relative: String, in root: URL) throws {
    let url = root.appendingPathComponent(relative)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

private func read(_ relative: String, in root: URL) -> String? {
    (try? Data(contentsOf: root.appendingPathComponent(relative))).map { String(decoding: $0, as: UTF8.self) }
}

/// Path → (content hash, size, mtime, kind) for everything under `folder`, never following links.
private func fingerprint(_ folder: URL) -> [String: String] {
    var result: [String: String] = [:]
    let base = folder.path
    guard let walker = FileManager.default.enumerator(atPath: base) else { return result }
    while let rel = walker.nextObject() as? String {
        let path = base + "/" + rel
        var info = Darwin.stat()
        guard lstat(path, &info) == 0 else { continue }
        let kind = info.st_mode & S_IFMT
        var line = "kind=\(kind) mode=\(info.st_mode & 0o777) mtime=\(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
        if kind == S_IFREG, let data = FileManager.default.contents(atPath: path) {
            line += " sha=" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        } else if kind == S_IFLNK {
            line += " link=" + ((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "?")
        }
        result[rel] = line
    }
    return result
}

/// A small app root: in-scope state, sign-in/tool folders and an agent workspace.
private func makeAppRoot() throws -> URL {
    let root = tempFolder("root")
    try put("{\"m\":1}\n", "log/messages.jsonl", in: root)
    try put("{\"n\":1}", "inbox/grok/a.json", in: root)
    try put("seat", "seats/grok.json", in: root)
    try put("pilot", "config/pilot.json", in: root)
    try put("tasks", "config/tasks.json", in: root)
    try put("session", "config/sessions/grok.json", in: root)
    try put("# note", "config/claude/projects/p1/memory/fact.md", in: root)
    try put("transcript", "config/claude/projects/p1/t.jsonl", in: root)
    try put("secret", "config/claude/.credentials.json", in: root)
    try put("tool", "config/tools/grok.json", in: root)
    try put("auth", "codex/auth.json", in: root)
    try put("gh", "github/bin/gh", in: root)
    try put("work", "agents/grok/workspace/project.swift", in: root)
    try put("junk", "log/other.sqlite3-wal", in: root)
    return root
}

private func makeEventStore(in root: URL, rows: Int) throws {
    let url = root.appendingPathComponent("log/\(EventStore.fileName)")
    var db: OpaquePointer?
    guard sqlite3_open(url.path, &db) == SQLITE_OK else { throw CheckFailure(message: "sqlite open") }
    defer { sqlite3_close(db) }
    sqlite3_exec(db, "PRAGMA journal_mode=WAL; CREATE TABLE IF NOT EXISTS t(v INTEGER);", nil, nil, nil)
    for i in 0..<rows { sqlite3_exec(db, "INSERT INTO t VALUES(\(i));", nil, nil, nil) }
}

private func countRows(in root: URL) -> Int {
    let url = root.appendingPathComponent("log/\(EventStore.fileName)")
    var db: OpaquePointer?
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, "SELECT count(*) FROM t", -1, &stmt, nil) == SQLITE_OK else { return -1 }
    defer { sqlite3_finalize(stmt) }
    return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : -1
}

private func expectBackupError(_ expected: BackupError, _ message: String, _ body: () throws -> Void) throws {
    do { try body() } catch let error as BackupError {
        try expectEqual(error, expected, message)
        return
    }
    throw CheckFailure(message: "\(message): nothing was thrown")
}

/// Rewrites the manifest with `edit` and fixes `manifest.sha256`, as a tamperer would.
private func rewriteManifest(_ snapshot: URL, _ edit: (inout [String: Any]) -> Void) throws {
    let url = snapshot.appendingPathComponent("manifest.json")
    var json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    edit(&json)
    let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    try data.write(to: url)
    let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    try Data(hex.utf8).write(to: snapshot.appendingPathComponent("manifest.sha256"))
}

let backupChecks: [Check] = [

    Check(name: "backup: scope holds app state and memory notes, never sign-ins, tools or workspaces") {
        let scope = BackupScope.appState
        for path in ["log/messages.jsonl", "inbox/grok/a.json", "config/pilot.json", "config/sessions/grok.json",
                     "config/claude/projects/p1/memory/fact.md", "log/events.sqlite3"] {
            try expect(scope.contains(path), "in scope: \(path)")
        }
        for path in ["config/claude/.credentials.json", "config/claude/projects/p1/t.jsonl", "config/tools/grok.json",
                     "codex/auth.json", "github/bin/gh", "agents/grok/workspace/project.swift",
                     "log/events.sqlite3-wal", "config/.pilot.json.ABC.tmp", "Documents/x", "unknown.txt"] {
            try expect(!scope.contains(path), "out of scope: \(path)")
        }
        for bad in ["../x", "/etc/passwd", "log/../../x", "log//x", "./log/x", ""] {
            try expect(!BackupScope.isSafeRelativePath(bad), "unsafe path refused: \(bad)")
        }
    },

    Check(name: "backup: round trip restores files, settings and the event store with matching checksums") {
        let root = try makeAppRoot()
        let snap = tempFolder("snap")
        let domain = "local.commsdeck.selftest.backup.\(UUID().uuidString)"
        defer {
            try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: snap)
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        try makeEventStore(in: root, rows: 3)
        UserDefaults.standard.setPersistentDomain(["hyperdrive": true, "sent": ["T1"]], forName: domain)

        let manifest = try BackupSnapshot.create(root: root, at: snap, defaultsDomain: domain)
        let paths = Set(manifest.entries.map(\.path))
        try expectEqual(paths, ["log/messages.jsonl", "inbox/grok/a.json", "seats/grok.json", "config/pilot.json",
                                "config/tasks.json", "config/sessions/grok.json",
                                "config/claude/projects/p1/memory/fact.md", "log/events.sqlite3",
                                BackupManifest.defaultsPath], "snapshot holds exactly the app state")
        try expectEqual(LocalStateProtection.mode(of: snap.appendingPathComponent("manifest.json")), 0o600, "manifest is 0600")

        // Live state drifts: edits, a deletion, more rows, a settings change.
        try put("changed", "config/pilot.json", in: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("seats/grok.json"))
        try makeEventStore(in: root, rows: 4)
        UserDefaults.standard.setPersistentDomain(["hyperdrive": false], forName: domain)
        try put("new", "inbox/grok/b.json", in: root)

        let verified = try BackupRestore.verify(snapshot: snap)
        let preview = BackupRestore.preview(verified, root: root)
        let changes = Dictionary(uniqueKeysWithValues: preview.items.map { ($0.path, $0.change) })
        try expectEqual(changes["config/pilot.json"], .replace, "edited file previewed as replace")
        try expectEqual(changes["seats/grok.json"], .add, "deleted file previewed as add")
        try expectEqual(changes["log/messages.jsonl"], .unchanged, "untouched file previewed as unchanged")
        try expectEqual(changes["log/events.sqlite3"], .replace, "event store previewed as replace")
        try expectEqual(changes[BackupManifest.defaultsPath], .replace, "settings previewed as replace")
        try expectEqual(preview.keptLiveOnly, ["inbox/grok/b.json"], "live-only file reported and kept")
        try expect(preview.summary.contains("REPLACE  config/pilot.json"), "summary lists the change")

        let report = try BackupRestore.apply(preview, from: verified)
        try expectEqual(Set(report.written), Set(preview.willWrite.map(\.path)), "wrote exactly the previewed changes")
        try expectEqual(read("config/pilot.json", in: root), "pilot", "file restored")
        try expectEqual(read("seats/grok.json", in: root), "seat", "deleted file restored")
        try expectEqual(read("inbox/grok/b.json", in: root), "new", "live-only file kept")
        try expectEqual(countRows(in: root), 3, "event store restored to snapshot rows")
        try expectEqual(UserDefaults.standard.persistentDomain(forName: domain)?["hyperdrive"] as? Bool, true, "settings restored")
        for entry in manifest.entries where entry.path != BackupManifest.defaultsPath && entry.path != "log/events.sqlite3" {
            let data = try Data(contentsOf: root.appendingPathComponent(entry.path))
            let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try expectEqual(hex, entry.sha256, "restored checksum matches manifest: \(entry.path)")
        }
        let again = BackupRestore.preview(try BackupRestore.verify(snapshot: snap), root: root)
        try expect(again.willWrite.isEmpty, "a second preview after restore shows nothing to change: \(again.willWrite.map(\.path))")
    },

    Check(name: "backup: encrypted snapshot hides content, needs the passphrase and round-trips") {
        let root = try makeAppRoot()
        let snap = tempFolder("enc")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: snap) }
        try put("TOP-SECRET-MESSAGE", "log/messages.jsonl", in: root)
        let manifest = try BackupSnapshot.create(root: root, at: snap, defaultsDomain: nil,
                                                 passphrase: "correct horse", iterations: fastIterations)
        try expectEqual(manifest.encryption, "AES-256-GCM", "manifest records encryption")
        for entry in manifest.entries {
            let blob = try Data(contentsOf: snap.appendingPathComponent(entry.blob))
            try expect(!String(decoding: blob, as: UTF8.self).contains("TOP-SECRET"), "blob is not plaintext")
        }
        try expectBackupError(.passphraseRequired, "no passphrase") { _ = try BackupRestore.verify(snapshot: snap) }
        try expectBackupError(.manifestSignatureMismatch, "wrong passphrase") {
            _ = try BackupRestore.verify(snapshot: snap, passphrase: "wrong")
        }
        try put("overwritten", "log/messages.jsonl", in: root)
        let verified = try BackupRestore.verify(snapshot: snap, passphrase: "correct horse")
        try BackupRestore.apply(BackupRestore.preview(verified, root: root), from: verified)
        try expectEqual(read("log/messages.jsonl", in: root), "TOP-SECRET-MESSAGE", "encrypted round trip")
    },

    Check(name: "backup: tampered or corrupt snapshots are rejected") {
        let root = try makeAppRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        func fresh(_ passphrase: String? = nil) throws -> URL {
            let snap = tempFolder("tamper")
            try BackupSnapshot.create(root: root, at: snap, defaultsDomain: nil, passphrase: passphrase,
                                      iterations: fastIterations)
            return snap
        }
        var made: [URL] = []
        defer { for url in made { try? FileManager.default.removeItem(at: url) } }

        // A flipped byte in a blob.
        let s1 = try fresh(); made.append(s1)
        let m1 = try BackupRestore.verify(snapshot: s1).manifest
        let entry = m1.entries.first { $0.path == "config/pilot.json" }!
        try Data("pilоt".utf8).write(to: s1.appendingPathComponent(entry.blob))
        try expectBackupError(.checksumMismatch("config/pilot.json"), "flipped blob") {
            _ = try BackupRestore.verify(snapshot: s1)
        }

        // Manifest edited without fixing its digest.
        let s2 = try fresh(); made.append(s2)
        let manifestURL = s2.appendingPathComponent("manifest.json")
        var text = try String(contentsOf: manifestURL, encoding: .utf8)
        let original = text
        text = text.replacingOccurrences(of: "config/pilot.json", with: "config/pilot.jsoN")
        try expect(text != original, "fixture edited the manifest")
        try text.write(to: manifestURL, atomically: true, encoding: .utf8)
        try expectBackupError(.manifestDigestMismatch, "edited manifest") { _ = try BackupRestore.verify(snapshot: s2) }

        // Blob and manifest hashes both rewritten for new content: plaintext hash still disagrees.
        let s3 = try fresh(); made.append(s3)
        try rewriteManifest(s3) { json in
            var entries = json["entries"] as! [[String: Any]]
            let i = entries.firstIndex { $0["path"] as? String == "config/pilot.json" }!
            let evil = Data("evil".utf8)
            try? evil.write(to: s3.appendingPathComponent(entries[i]["blob"] as! String))
            entries[i]["blobSHA256"] = SHA256.hash(data: evil).map { String(format: "%02x", $0) }.joined()
            json["entries"] = entries
        }
        try expectBackupError(.checksumMismatch("config/pilot.json"), "rewritten blob") {
            _ = try BackupRestore.verify(snapshot: s3)
        }

        // Path escape and out-of-scope targets, with a consistent digest.
        let s4 = try fresh(); made.append(s4)
        try rewriteManifest(s4) { json in
            var entries = json["entries"] as! [[String: Any]]
            entries[0]["path"] = "../../project/main.swift"
            json["entries"] = entries
        }
        try expectBackupError(.unsafePath("../../project/main.swift"), "path escape") {
            _ = try BackupRestore.verify(snapshot: s4)
        }
        let s5 = try fresh(); made.append(s5)
        try rewriteManifest(s5) { json in
            var entries = json["entries"] as! [[String: Any]]
            entries[0]["path"] = "codex/auth.json"
            json["entries"] = entries
        }
        try expectBackupError(.outOfScope("codex/auth.json"), "sign-in target") {
            _ = try BackupRestore.verify(snapshot: s5)
        }

        // A planted extra file and a missing blob.
        let s6 = try fresh(); made.append(s6)
        try Data("x".utf8).write(to: s6.appendingPathComponent("blobs/999999"))
        try expectBackupError(.unexpectedFile("blobs/999999"), "planted file") { _ = try BackupRestore.verify(snapshot: s6) }
        let s7 = try fresh(); made.append(s7)
        try FileManager.default.removeItem(at: s7.appendingPathComponent("blobs/000001"))
        do { _ = try BackupRestore.verify(snapshot: s7); throw CheckFailure(message: "missing blob accepted") }
        catch let error as BackupError {
            guard case .blobMissing = error else { throw CheckFailure(message: "missing blob: \(error)") }
        }

        // Encrypted: a consistent-digest edit still fails the signature.
        let s8 = try fresh("pw"); made.append(s8)
        try rewriteManifest(s8) { json in json["defaultsDomain"] = "x" }
        try expectBackupError(.manifestSignatureMismatch, "signed manifest edit") {
            _ = try BackupRestore.verify(snapshot: s8, passphrase: "pw")
        }
        let s9 = tempFolder("missing"); made.append(s9)
        try expectBackupError(.manifestMissing, "no manifest") { _ = try BackupRestore.verify(snapshot: s9) }
    },

    Check(name: "backup: preview writes nothing, and a stale preview is refused") {
        let root = try makeAppRoot()
        let snap = tempFolder("preview")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: snap) }
        try makeEventStore(in: root, rows: 2)
        try BackupSnapshot.create(root: root, at: snap, defaultsDomain: nil)
        try put("drift", "config/pilot.json", in: root)
        try FileManager.default.removeItem(at: root.appendingPathComponent("inbox"))
        let rootBefore = fingerprint(root)
        let snapBefore = fingerprint(snap)
        let verified = try BackupRestore.verify(snapshot: snap)
        let preview = BackupRestore.preview(verified, root: root)
        try expect(!preview.willWrite.isEmpty, "preview has changes to show")
        try expectEqual(fingerprint(root), rootBefore, "preview left the live folder byte-for-byte unchanged")
        try expectEqual(fingerprint(snap), snapBefore, "verify and preview left the snapshot unchanged")

        try put("drift again", "config/pilot.json", in: root)
        try expectBackupError(.targetChangedSincePreview("config/pilot.json"), "stale preview") {
            try BackupRestore.apply(preview, from: verified)
        }
        try expectEqual(read("config/pilot.json", in: root), "drift again", "nothing written after refusal")
        try expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("inbox").path),
                   "refusal happened before any write")
    },

    Check(name: "backup: project files, links and workspaces are never read into or written by a restore") {
        let root = try makeAppRoot()
        let project = tempFolder("project")
        let snap = tempFolder("proj-snap")
        let safety = tempFolder("safety")
        defer { for u in [root, project, snap, safety] { try? FileManager.default.removeItem(at: u) } }
        try put("let x = 1", "Sources/main.swift", in: project)
        try put("pilot-in-project", "config/pilot.json", in: project)
        // Links inside the app root pointing into the project.
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("subagents"),
                                                   withDestinationURL: project)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("config/link.json"),
                                                   withDestinationURL: project.appendingPathComponent("Sources/main.swift"))
        let projectBefore = fingerprint(project)
        let workspaceBefore = fingerprint(root.appendingPathComponent("agents"))

        let manifest = try BackupSnapshot.create(root: root, at: snap, defaultsDomain: nil)
        try expect(!manifest.entries.contains { $0.path.hasPrefix("subagents") || $0.path == "config/link.json" },
                   "links not followed into the project")
        try expectEqual(manifest.skipped["config/link.json"], "link (not followed)", "link reported as skipped")
        try expect(!manifest.entries.contains { $0.path.hasPrefix("agents/") }, "workspace not backed up")

        // Restore after `config` becomes a link to the project: refused before writing.
        try put("changed", "config/pilot.json", in: root)
        let verified = try BackupRestore.verify(snapshot: snap)
        let preview = BackupRestore.preview(verified, root: root)
        try FileManager.default.moveItem(at: root.appendingPathComponent("config"),
                                         to: root.appendingPathComponent("config-moved"))
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("config"),
                                                   withDestinationURL: project.appendingPathComponent("config"))
        do { try BackupRestore.apply(preview, from: verified); throw CheckFailure(message: "restore through link accepted") }
        catch let error as BackupError {
            guard case .unsafeTarget = error else { throw CheckFailure(message: "link target: \(error)") }
        }
        try FileManager.default.removeItem(at: root.appendingPathComponent("config"))
        try FileManager.default.moveItem(at: root.appendingPathComponent("config-moved"),
                                         to: root.appendingPathComponent("config"))

        // Clean restore with a safety snapshot first.
        let report = try BackupRestore.apply(BackupRestore.preview(verified, root: root), from: verified,
                                             safetySnapshotAt: safety)
        try expectEqual(report.safetySnapshot, safety, "safety snapshot written")
        try expectEqual(try BackupRestore.verify(snapshot: safety).contents["config/pilot.json"].map {
            String(decoding: $0, as: UTF8.self) }, "changed", "safety snapshot holds the pre-restore state")
        try expectEqual(read("config/pilot.json", in: root), "pilot", "restored")
        try expectEqual(fingerprint(project), projectBefore, "project folder untouched")
        try expectEqual(fingerprint(root.appendingPathComponent("agents")), workspaceBefore, "workspace untouched")
        try expectEqual(read("codex/auth.json", in: root), "auth", "sign-in untouched")
    },

    Check(name: "backup: destination inside the app folder or not empty is refused") {
        let root = try makeAppRoot()
        let busy = tempFolder("busy")
        defer { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: busy) }
        try expectBackupError(.destinationInsideRoot, "inside root") {
            try BackupSnapshot.create(root: root, at: root.appendingPathComponent("backups/one"), defaultsDomain: nil)
        }
        try put("x", "keep.txt", in: busy)
        try expectBackupError(.destinationNotEmpty(busy.path), "non-empty destination") {
            try BackupSnapshot.create(root: root, at: busy, defaultsDomain: nil)
        }
        try expectEqual(read("keep.txt", in: busy), "x", "existing destination content untouched")
    },
]

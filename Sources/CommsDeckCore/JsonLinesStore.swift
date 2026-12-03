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

    /// Appends a single `Encodable` value as one compact JSON line to `fileURL`,
    /// creating parent directories and the file itself if needed.
    static func append<T: Encodable>(
        _ value: T,
        to fileURL: URL,
        fileManager: FileManager = .default
    ) throws {
        let folder = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var lineData = try encoder.encode(value)
        lineData.append(0x0A) // '\n'

        let fd = Darwin.open(fileURL.path, O_CREAT | O_WRONLY | O_APPEND, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(fd) }

        // Acquire an exclusive advisory lock before writing so concurrent MCP processes
        // never interleave partial lines. Note: `Darwin` exports both `struct flock`
        // and `func flock(_:_:)` — binding the function signature disambiguates cleanly.
        let flockFile: (Int32, Int32) -> Int32 = flock
        _ = flockFile(fd, LOCK_EX)
        defer { _ = flockFile(fd, LOCK_UN) }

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

    /// Reads and decodes all valid JSON lines from `fileURL` in file order.
    ///
    /// Returns an empty array if the file does not exist yet. Malformed lines
    /// (for instance after a hard power loss) are skipped so one corrupt line
    /// never bricks the chronological view.
    static func readAll<T: Decodable>(_ type: T.Type, from fileURL: URL) -> [T] {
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

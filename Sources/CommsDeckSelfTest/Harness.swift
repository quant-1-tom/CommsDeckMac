//
//  Harness.swift
//  CommsDeckSelfTest
//
//  A minimal test harness: named checks, assertion helpers, and a runner that
//  reports results. It needs no framework, so it runs with the Command Line Tools.
//

import CommsDeckCore
import Foundation

/// Thrown by a failed assertion. It stops the check that raised it and is reported.
struct CheckFailure: Error, CustomStringConvertible {
    /// What went wrong, with the file and line of the assertion.
    let message: String

    var description: String { message }
}

/// Fails the current check unless `condition` is true.
///
/// - Parameters:
///   - condition: The value that must be true.
///   - message: What was being checked, shown on failure.
func expect(
    _ condition: @autoclosure () -> Bool,
    _ message: String,
    file: String = #fileID,
    line: Int = #line
) throws {
    guard condition() else {
        throw CheckFailure(message: "\(message) (\(file):\(line))")
    }
}

/// Fails the current check unless `actual` equals `expected`.
func expectEqual<T: Equatable>(
    _ actual: T,
    _ expected: T,
    _ message: String,
    file: String = #fileID,
    line: Int = #line
) throws {
    guard actual == expected else {
        throw CheckFailure(message: "\(message): expected \(expected), got \(actual) (\(file):\(line))")
    }
}

/// Fails the current check unless `body` throws exactly `expected`.
func expectThrows<E: Error & Equatable>(
    _ expected: E,
    _ message: String,
    file: String = #fileID,
    line: Int = #line,
    _ body: () throws -> Void
) throws {
    do {
        try body()
    } catch let error as E where error == expected {
        return
    } catch {
        throw CheckFailure(message: "\(message): threw \(error), expected \(expected) (\(file):\(line))")
    }
    throw CheckFailure(message: "\(message): expected \(expected), but nothing was thrown (\(file):\(line))")
}

/// One named check.
struct Check {
    /// The name printed in the report.
    let name: String

    /// The code that runs the check. It throws `CheckFailure` on failure.
    let run: () throws -> Void
}

/// Runs every check, prints one line per check, and returns the number that failed.
func runChecks(_ checks: [Check]) -> Int {
    var failed = 0
    for check in checks {
        do {
            try check.run()
            print("PASS  \(check.name)")
        } catch {
            failed += 1
            print("FAIL  \(check.name)\n      \(error)")
        }
    }
    let passed = checks.count - failed
    print("\n\(passed) passed, \(failed) failed, \(checks.count) total")
    return failed
}

/// Runs `body` with a new, empty mailbox in a temporary folder, then deletes the folder.
///
/// Each check gets its own folder, so checks cannot see each other's notes.
func withTemporaryMailbox<T>(_ body: (Mailbox) throws -> T) rethrows -> T {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("comms-deck-selftest-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    return try body(Mailbox(root: root))
}

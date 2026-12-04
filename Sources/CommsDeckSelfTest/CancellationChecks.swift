import CommsDeckCore
import Darwin
import Foundation

let cancellationChecks = [
    Check(name: "Cancelling a turn stops the agent and its child") {
        try withCancellationCLI(script: """
            (trap '' TERM; exec /bin/sleep 30) &
            printf '%s %s\\n' "$$" "$!"
            wait
            """) { cli in
            let registry = TurnCancellationRegistry()
            let token = registry.begin("test")
            defer { registry.end("test") }
            var pids: [pid_t] = []
            var stoppedAt: TimeInterval?
            let output = cli.run([], timeout: 5, cancellation: token) { lines in
                guard pids.isEmpty, let line = lines.first else { return }
                pids = line.split(separator: " ").compactMap { pid_t(String($0)) }
                guard pids.count == 2, pids.allSatisfy({ $0 > 1 }) else { return }
                stoppedAt = ProcessInfo.processInfo.systemUptime
                registry.cancel("test")
            }
            guard let stoppedAt else { throw CheckFailure(message: "The fake CLI did not report both PIDs.") }
            let deadline = stoppedAt + 3
            while pids.contains(where: isCancellationTestProcessAlive),
                  ProcessInfo.processInfo.systemUptime < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            try expect(output.cancelled, "The command reports cancellation")
            try expect(!output.timedOut, "Cancellation is distinct from a timeout")
            try expect(ProcessInfo.processInfo.systemUptime < deadline, "Cancellation finishes within three seconds")
            try expect(!pids.contains(where: isCancellationTestProcessAlive), "The agent and child have exited")
        }
    },
    Check(name: "A CLI command can still time out") {
        try withCancellationCLI(script: "exec /bin/sleep 30") { cli in
            let output = cli.run([], timeout: 0.1)
            try expect(output.timedOut, "The command reports a timeout")
            try expect(!output.cancelled, "A timeout is distinct from cancellation")
            try expect(output.status != 0, "The timed-out command failed")
        }
    },
    Check(name: "A CLI command still passes input, output, arguments and status") {
        try withCancellationCLI(script: """
            IFS= read -r line
            printf '%s %s\\n' "$1" "$line"
            printf '%s\\n' "$PWD|$TEST_VALUE" >&2
            exit 7
            """) { cli in
            let work = cli.home.appendingPathComponent("work with spaces")
            var lines: [String] = []
            let output = cli.run(
                ["hello world"], environment: ["TEST_VALUE": "custom"], input: "input\n", workingDirectory: work
            ) { lines.append(contentsOf: $0) }
            try expectEqual(output.status, 7, "The runner preserves the exit status")
            try expectEqual(output.stdout, "hello world input\n", "The runner preserves arguments and stdin")
            try expectEqual(lines, ["hello world input"], "The runner streams stdout")
            // The shell may report /private/var for /var; compare without that prefix.
            let reported = output.stderr.hasPrefix("/private/") ? String(output.stderr.dropFirst("/private".count)) : output.stderr
            try expectEqual(reported, "\(work.resolvingSymlinksInPath().path)|custom\n", "The runner preserves the working directory and environment")
            try expect(!output.cancelled && !output.timedOut, "A normal exit reports neither stop reason")
        }
    },
    Check(name: "The stale CLI temp sweep removes only old matching files") {
        let files = FileManager.default
        let stamp = UUID().uuidString
        let directory = files.temporaryDirectory
        let stale = directory.appendingPathComponent("commsdeck-cli-\(stamp).in")
        let fresh = directory.appendingPathComponent("commsdeck-cli-\(stamp).out")
        let unrelated = directory.appendingPathComponent("commsdeck-test-\(stamp).out")
        let matchingDirectory = directory.appendingPathComponent("commsdeck-cli-\(stamp)")
        defer {
            for path in [stale, fresh, unrelated, matchingDirectory] { try? files.removeItem(at: path) }
        }
        try files.createDirectory(at: matchingDirectory, withIntermediateDirectories: false)
        for path in [stale, fresh, unrelated] { try Data().write(to: path) }
        for path in [stale, unrelated, matchingDirectory] {
            try files.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)], ofItemAtPath: path.path)
        }
        GrokCLI.sweepStaleTempFiles()
        try expect(!files.fileExists(atPath: stale.path), "The sweep removes the old CLI file")
        for path in [fresh, unrelated, matchingDirectory] {
            try expect(files.fileExists(atPath: path.path), "The sweep preserves \(path.lastPathComponent)")
        }
    },
]

private func withCancellationCLI(script: String, _ body: (GrokCLI) throws -> Void) throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("commsdeck-cancel-test-\(UUID())")
    let cli = GrokCLI(home: home)
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(at: cli.executableURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try ("#!/bin/sh\n" + script + "\n").write(to: cli.executableURL, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.executableURL.path)
    try body(cli)
}

private func isCancellationTestProcessAlive(_ pid: pid_t) -> Bool {
    kill(pid, 0) == 0 || errno == EPERM
}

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
    Check(name: "Timeout and cancellation terminate a setsid descendant and drains both streams") {
        try withCancellationCLI(script: """
            /usr/bin/perl -MPOSIX -e '
                POSIX::setsid() >= 0 or die "setsid failed";
                $SIG{TERM} = "IGNORE";
                syswrite STDERR, "detached stderr";
                syswrite STDOUT, "$$\\n";
                sleep 30;
            ' &
            wait
            """) { cli in
            let registry = TurnCancellationRegistry()
            let token = registry.begin("detached")
            defer { registry.end("detached") }
            for cancel in [false, true] {
                let output = cli.run([], timeout: 1, cancellation: token, onStdoutLines: { _ in
                    if cancel { registry.cancel("detached") }
                }, overPipes: true)
                try expectEqual(output.timedOut, !cancel, "Only the deadline reports a timeout")
                try expectEqual(output.cancelled, cancel, "Only cancellation reports a cancellation")
                try expectEqual(output.stderr, "detached stderr", "The stderr tail was drained")
                guard let pid = pid_t(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1 else {
                    throw CheckFailure(message: "The setsid child did not report its PID.")
                }
                let deadline = ProcessInfo.processInfo.systemUptime + 0.5
                while isCancellationTestProcessAlive(pid), ProcessInfo.processInfo.systemUptime < deadline {
                    Thread.sleep(forTimeInterval: 0.01)
                }
                try expect(!isCancellationTestProcessAlive(pid), "The setsid child exited")
            }
        }
    },
    Check(name: "Timeout kills a reparented double-fork descendant with fd 3 closed") {
        try checkClosedLineageOrphan(cancel: false, forceStartTimeSignals: false)
    },
    Check(name: "Cancellation kills a reparented double-fork descendant with fd 3 closed") {
        try checkClosedLineageOrphan(cancel: true, forceStartTimeSignals: false)
    },
    Check(name: "Timeout kills the close-fd orphan with macOS 13 signaling") {
        try checkClosedLineageOrphan(cancel: false, forceStartTimeSignals: true)
    },
    Check(name: "Cancellation kills the close-fd orphan with macOS 13 signaling") {
        try checkClosedLineageOrphan(cancel: true, forceStartTimeSignals: true)
    },
    Check(name: "The No limit setting has a hard CLI deadline") {
        try withCancellationCLI(script: "exec /bin/sleep 30") { cli in
            let setting = ReplyTimeLimit.settingFile(root: cli.home)
            try FileManager.default.createDirectory(at: setting.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "none".write(to: setting, atomically: false, encoding: .utf8)
            let configured = ReplyTimeLimit.seconds(root: cli.home)
            let duration = GrokCLI.supervisedDuration(configured)
            try expectEqual(duration, 3600, "No limit is bounded by the one-hour ceiling")
            try expectEqual(GrokCLI.supervisedDuration(.infinity), duration, "Infinity uses the same ceiling")
            let registry = TurnCancellationRegistry()
            let token = registry.begin("unlimited")
            defer { registry.end("unlimited") }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(150)) {
                registry.cancel("unlimited")
            }
            let output = cli.run([], timeout: configured, cancellation: token)
            try expect(output.cancelled && !output.timedOut, "The No limit setting remains cancellable")
        }
    },
    Check(name: "Both CLI output streams have a byte cap") {
        try withCancellationCLI(script: """
            if [ "$1" = stderr ]; then exec 1>&2; fi
            exec /usr/bin/yes
            """) { cli in
            for stream in ["stdout", "stderr"] {
                let output = cli.run([stream], timeout: 10, overPipes: stream == "stdout")
                try expect(output.status != 0 && !output.timedOut, "The \(stream) flood fails before the deadline")
                try expect(output.stderr.contains("16 MiB stream limit"), "The failure identifies the output cap")
                try expect(output.stdout.utf8.count <= 16 * 1024 * 1024, "Captured stdout stays within the cap")
            }
        }
    },
    Check(name: "Malformed CLI output fails and temporary input is removed") {
        let files = FileManager.default
        func tempFiles() throws -> Set<String> {
            Set(try files.contentsOfDirectory(atPath: files.temporaryDirectory.path)
                .filter { $0.hasPrefix("commsdeck-cli-") })
        }
        let before = try tempFiles()
        try withCancellationCLI(script: """
            IFS= read -r line
            if [ "$1" = stderr ]; then exec 1>&2; fi
            printf '\\377\\n'
            """) { cli in
            for stream in ["stdout", "stderr"] {
                var lines: [String] = []
                let output = cli.run([stream], input: "input\n") { lines.append(contentsOf: $0) }
                try expect(output.status != 0, "Invalid UTF-8 on \(stream) fails the command")
                try expect(output.stderr.contains("valid UTF-8"), "The failure identifies the encoding")
                try expect(output.stdout.isEmpty, "Malformed output invalidates the response")
                try expect(lines.isEmpty, "Malformed lines never reach the callback")
                try expectEqual(try tempFiles(), before, "The CLI left no temporary files")
            }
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

private func checkClosedLineageOrphan(cancel: Bool, forceStartTimeSignals: Bool) throws {
    try withCancellationCLI(script: """
        exec /usr/bin/perl -MPOSIX -e '
            my $root = $$;
            syswrite STDOUT, "ready\\n";
            while (!-e "fork-go") { select undef, undef, undef, 0.001; }
            my $parent = fork() // die "first fork failed";
            if ($parent) {
                waitpid $parent, 0;
                sleep 30;
                exit;
            }
            my $orphan = fork() // die "second fork failed";
            POSIX::_exit(0) if $orphan;
            POSIX::setsid() >= 0 or die "setsid failed";
            $SIG{TERM} = "IGNORE";
            POSIX::close(3) == 0 or die "could not close lineage descriptor";
            while (getppid() != 1) { select undef, undef, undef, 0.001; }
            syswrite STDOUT, "$root $$\\n";
            close STDOUT;
            close STDERR;
            open my $ack, ">", "fork-done" or die "could not acknowledge reparenting";
            close $ack;
            sleep 30;
        '
        """) { cli in
        let registry = TurnCancellationRegistry()
        let trigger = cli.home.appendingPathComponent("fork-go")
        let reparented = cli.home.appendingPathComponent("fork-done")
        defer {
            try? FileManager.default.removeItem(at: trigger)
            try? FileManager.default.removeItem(at: reparented)
        }
        let token = registry.begin("orphan")
        defer { registry.end("orphan") }
        var pids: [pid_t] = []
        var bothAlive = false
        var reparentedBetweenPolls = false
        let output = cli.run([], timeout: 2, workingDirectory: cli.home, cancellation: token, onStdoutLines: { lines in
            guard let line = lines.first else { return }
            if line == "ready" {
                // Pause supervision across both forks and the intermediate exit.
                guard (try? Data().write(to: trigger)) != nil else { return }
                let deadline = ProcessInfo.processInfo.systemUptime + 1
                while ProcessInfo.processInfo.systemUptime < deadline {
                    if FileManager.default.fileExists(atPath: reparented.path) {
                        reparentedBetweenPolls = true
                        break
                    }
                    Thread.sleep(forTimeInterval: 0.001)
                }
                return
            }
            pids = line.split(separator: " ").compactMap { pid_t(String($0)) }
            guard pids.count == 2, pids.allSatisfy({ $0 > 1 }) else { return }
            bothAlive = pids.allSatisfy(isCancellationTestProcessAlive)
            if cancel { registry.cancel("orphan") }
        }, overPipes: true, forceStartTimeSignals: forceStartTimeSignals)
        try expect(reparentedBetweenPolls, "The fixture closed fd 3 and reparented before the next process poll")
        try expect(bothAlive, "The agent and the reparented descendant were alive before shutdown")
        try expectEqual(output.timedOut, !cancel, "Only the deadline reports a timeout")
        try expectEqual(output.cancelled, cancel, "Only cancellation reports a cancellation")
        let deadline = ProcessInfo.processInfo.systemUptime + 0.5
        while pids.contains(where: isCancellationTestProcessAlive),
              ProcessInfo.processInfo.systemUptime < deadline {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try expect(!pids.contains(where: isCancellationTestProcessAlive), "The agent and reparented descendant are gone")
    }
}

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

//
//  StdinPipeChecks.swift
//  CommsDeckSelfTest
//
//  RUN-01: a stdin payload larger than the pipe buffer must complete, and the
//  receiver must be spawned before any write. Writing that payload first blocks
//  forever: on this kernel a pipe with no reader accepts `BIG_PIPE_SIZE` (64 KiB)
//  and then the next byte waits. The deadline below fails the check in that case
//  instead of hanging the suite. A receiver that closes the pipe must come back
//  as a broken pipe, not as SIGPIPE.
//

import CommsDeckCore
import Foundation

// Larger than Darwin's 64 KiB pipe buffer. A pre-spawn write fills the
// pipe and trips the independent watchdog below.
private let largeStdinBytes = 256 * 1024
private let stdinPipeDeadline: TimeInterval = 8

let stdinPipeChecks: [Check] = [
    Check(name: "Large piped stdin reaches the spawned receiver") {
        let payload = String(repeating: "a", count: largeStdinBytes)
        try withStdinPipeCLI(script: "/usr/bin/head -c \"$1\" | /usr/bin/wc -c") { cli in
            let output = try runStdinPipe(cli, arguments: [String(largeStdinBytes)], input: payload, timeout: 5)
            try expect(!output.timedOut && !output.cancelled, "the large payload completes")
            try expectEqual(output.status, 0, "the receiver exits after reading")
            try expectEqual(output.stdout.trimmingCharacters(in: .whitespacesAndNewlines),
                            String(largeStdinBytes), "the receiver read every byte")
        }
    },
    Check(name: "Piped stdin tolerates a receiver that closes stdin") {
        let payload = String(repeating: "b", count: largeStdinBytes)
        try withStdinPipeCLI(script: "exec 0<&-; /bin/sleep 1; exit 3") { cli in
            let output = try runStdinPipe(cli, arguments: [], input: payload, timeout: 5)
            try expect(!output.timedOut && !output.cancelled, "the broken pipe returns")
            try expectEqual(output.status, 3, "the receiver's exit status is preserved")
        }
    },
    Check(name: "Large piped stdin times out when the receiver never reads") {
        let payload = String(repeating: "c", count: largeStdinBytes)
        try withStdinPipeCLI(script: "exec /bin/sleep 30") { cli in
            let output = try runStdinPipe(cli, arguments: [], input: payload, timeout: 0.5)
            try expect(output.timedOut, "the command deadline applies while the pipe is full")
        }
    },
]

/// Runs `overPipes` off this thread and fails if it does not return.
///
/// `run`'s own timeout never starts if the payload is written before `spawnAgent`,
/// because that write blocks once the pipe is full. This deadline is what makes the
/// fixture fail instead of stalling the suite.
private func runStdinPipe(
    _ cli: GrokCLI,
    arguments: [String],
    input: String,
    environment: [String: String] = [:],
    timeout: TimeInterval
) throws -> CommandOutput {
    let box = StdinPipeBox()
    let thread = Thread {
        box.output = cli.run(
            arguments, timeout: timeout, environment: environment, input: input, overPipes: true
        )
        box.done.signal()
    }
    thread.name = "stdin-pipe-check"
    thread.start()
    guard box.done.wait(timeout: .now() + stdinPipeDeadline) == .success, let output = box.output else {
        throw CheckFailure(message: "stdin write did not finish within \(stdinPipeDeadline)s; a payload larger than the pipe buffer deadlocks when it is written before the receiver exists")
    }
    return output
}

private func withStdinPipeCLI(script: String, _ body: (GrokCLI) throws -> Void) throws {
    let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("commsdeck-stdin-pipe-\(UUID().uuidString)", isDirectory: true)
    let cli = GrokCLI(home: home)
    defer { try? FileManager.default.removeItem(at: home) }
    try FileManager.default.createDirectory(
        at: cli.executableURL.deletingLastPathComponent(), withIntermediateDirectories: true
    )
    try ("#!/bin/sh\n" + script + "\n").write(to: cli.executableURL, atomically: false, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.executableURL.path)
    try body(cli)
}

private final class StdinPipeBox {
    let done = DispatchSemaphore(value: 0)
    var output: CommandOutput?
}

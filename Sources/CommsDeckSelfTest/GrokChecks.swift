//
//  GrokChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the Grok sign-in code. A small shell script stands in for the real
//  `grok` binary, so these run offline and never touch a real account.
//

import CommsDeckCore
import Foundation

// MARK: - Fake CLI

/// A temporary `grok` home whose `bin/grok` is a shell script.
///
/// `login` prints a sign-in link the way the real CLI does, runs `loginBody`, and
/// (on success) creates a `signed-in` marker. `whoami` and `logout` follow that marker.
private struct FakeGrok {
    let cli: GrokCLI
    private let root: URL

    init(loginBody: String) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakegrok-\(UUID().uuidString)", isDirectory: true)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)

        let script = """
        #!/bin/sh
        case "$1" in
          login)
            echo "Open this URL in a browser to sign in:" >&2
            echo "" >&2
            echo "  https://example.com/login?challenge=abc123&surface=test" >&2
            echo "" >&2
            echo "Waiting for the sign-in to finish..." >&2
            \(loginBody)
            ;;
          whoami)
            if [ -f "$GROK_HOME/signed-in" ]; then echo "Signed in as tester@example.com"; else echo "Not logged in"; fi
            ;;
          logout)
            rm -f "$GROK_HOME/signed-in"
            ;;
        esac
        """
        let executable = bin.appendingPathComponent("grok")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = GrokCLI(home: root)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// Collects the states a `GrokLoginSession` reports and lets a check wait for one.
private final class StateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [GrokLoginState] = []

    func record(_ state: GrokLoginState) {
        lock.lock()
        recorded.append(state)
        lock.unlock()
    }

    var states: [GrokLoginState] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    /// Waits until `condition` holds for the recorded states, or `timeout` passes.
    func wait(timeout: TimeInterval = 10, until condition: ([GrokLoginState]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition(states) { return true }
            Thread.sleep(forTimeInterval: 0.02)
        }
        return condition(states)
    }
}

private func isTerminal(_ state: GrokLoginState) -> Bool {
    switch state {
    case .signedIn, .failed, .cancelled: return true
    default: return false
    }
}

private let signInLink = URL(string: "https://example.com/login?challenge=abc123&surface=test")!

// MARK: - Checks

let grokChecks: [Check] = [

    Check(name: "whoami: 'Not logged in' means signed out, even with exit status 0") {
        let status = GrokCLI.parseWhoami(CommandOutput(status: 0, stdout: "Not logged in\n", stderr: ""))
        try expectEqual(status, .signedOut, "signed-out output")
    },

    Check(name: "whoami: any account line means signed in") {
        let status = GrokCLI.parseWhoami(CommandOutput(status: 0, stdout: "\nSigned in as a@b.com\nPlan: Pro\n", stderr: ""))
        try expectEqual(status, .signedIn(summary: "Signed in as a@b.com"), "first non-empty line is the summary")
    },

    Check(name: "whoami: failures and timeouts are 'unknown', never signed in") {
        let failed = GrokCLI.parseWhoami(CommandOutput(status: 2, stdout: "", stderr: "network unreachable\n"))
        guard case .unknown = failed else { throw CheckFailure(message: "non-zero exit should be unknown, got \(failed)") }

        let slow = GrokCLI.parseWhoami(CommandOutput(status: -1, stdout: "", stderr: "", timedOut: true))
        guard case .unknown = slow else { throw CheckFailure(message: "timeout should be unknown, got \(slow)") }

        let empty = GrokCLI.parseWhoami(CommandOutput(status: 0, stdout: "  \n", stderr: ""))
        guard case .unknown = empty else { throw CheckFailure(message: "empty output should be unknown, got \(empty)") }
    },

    Check(name: "sign-in link: only https links are picked up") {
        let line = "  https://cursor.com/api/auth/login?redirect_uri=%2Fx&uuid=1  "
        try expectEqual(
            GrokLoginSession.firstHTTPSURL(in: line)?.host,
            "cursor.com",
            "https link host"
        )
        try expect(GrokLoginSession.firstHTTPSURL(in: "http://insecure.example.com") == nil, "plain http ignored")
        try expect(GrokLoginSession.firstHTTPSURL(in: "file:///etc/passwd") == nil, "file link ignored")
        try expect(GrokLoginSession.firstHTTPSURL(in: "Waiting for the sign-in to finish...") == nil, "text without a link")
    },

    Check(name: "cli missing: status says so and sign-in fails with a clear message") {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-nogrok-\(UUID().uuidString)", isDirectory: true)
        let cli = GrokCLI(home: empty)
        try expectEqual(cli.authStatus(), .cliMissing, "status without a binary")

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends")
        guard case .failed(let message) = recorder.states.last else {
            throw CheckFailure(message: "expected failure, got \(recorder.states)")
        }
        try expect(message.contains("not installed"), "message explains the CLI is missing: \(message)")
    },

    Check(name: "sign-in: link is surfaced, then the account is verified") {
        let fake = try FakeGrok(loginBody: #"sleep 0.3; touch "$GROK_HOME/signed-in"; exit 0"#)
        defer { fake.cleanup() }

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends")

        let states = recorder.states
        try expectEqual(states.first, .starting, "begins by starting")
        try expect(states.contains(.awaitingBrowser(signInLink, code: nil)), "link surfaced to the app: \(states)")
        try expect(states.contains(.verifying), "verifies with whoami before declaring success")
        try expectEqual(states.last, .signedIn(summary: "Signed in as tester@example.com"), "ends signed in")
    },

    Check(name: "sign-in: exit 0 without an account is a failure, not a success") {
        // The script exits cleanly but never creates the signed-in marker.
        let fake = try FakeGrok(loginBody: "exit 0")
        defer { fake.cleanup() }

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends")
        guard case .failed = recorder.states.last else {
            throw CheckFailure(message: "expected failure, got \(String(describing: recorder.states.last))")
        }
    },

    Check(name: "sign-in: a CLI error is reported without leaking the sign-in link") {
        let fake = try FakeGrok(loginBody: #"echo "error: access denied" >&2; exit 1"#)
        defer { fake.cleanup() }

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends")
        try expectEqual(recorder.states.last, .failed("error: access denied"), "failure carries the reason")
        if case .failed(let message)? = recorder.states.last {
            try expect(!message.contains("https://"), "failure message holds no link")
            try expect(!message.contains("challenge"), "failure message holds no login challenge")
        }
    },

    Check(name: "sign-in: cancel stops the CLI and reports cancelled") {
        let fake = try FakeGrok(loginBody: "sleep 30")
        defer { fake.cleanup() }

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(.awaitingBrowser(signInLink, code: nil)) }, "reaches the browser step")
        session.cancel()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends after cancel")
        try expectEqual(recorder.states.last, .cancelled, "ends cancelled")
    },

    Check(name: "sign-in: no answer in time ends the attempt") {
        let fake = try FakeGrok(loginBody: "sleep 30")
        defer { fake.cleanup() }

        let recorder = StateRecorder()
        let session = GrokLoginSession(cli: fake.cli, timeout: 0.5, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminal) }, "attempt ends on its own")
        try expectEqual(recorder.states.last, .failed("Sign-in timed out. Try again."), "timeout message")
    },

    Check(name: "sign out: asks the CLI to log out, and status follows") {
        let fake = try FakeGrok(loginBody: "exit 0")
        defer { fake.cleanup() }

        FileManager.default.createFile(atPath: fake.cli.home.appendingPathComponent("signed-in").path, contents: Data())
        try expectEqual(fake.cli.authStatus(), .signedIn(summary: "Signed in as tester@example.com"), "starts signed in")
        try expect(fake.cli.signOut(), "logout succeeds")
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out afterwards")
    },
]

// MARK: - Configured Seats

let seatConfigurationChecks: [Check] = [

    Check(name: "seats: nothing is configured until an agent checks in") {
        try withTemporaryMailbox { mailbox in
            try expectEqual(mailbox.configuredSeatIDs(), [], "fresh mailbox has no seats")
            try expect(!mailbox.isConfigured("claude"), "claude not configured")
        }
    },

    Check(name: "seats: a state record configures a seat; the owner is never listed") {
        try withTemporaryMailbox { mailbox in
            try mailbox.updateSeatState(for: "grok", presence: .idle)
            try mailbox.updateSeatState(for: Seats.owner, presence: .active)
            try expectEqual(mailbox.configuredSeatIDs(), ["grok"], "only grok is listed")
            try expect(mailbox.isConfigured("Grok"), "lookup ignores case")
        }
    },

    Check(name: "seats: configured seats are ordered catalog-first, custom names after") {
        try withTemporaryMailbox { mailbox in
            for seat in ["zeta", "grok", "codex", "alpha"] {
                try mailbox.updateSeatState(for: seat, presence: .idle)
            }
            try expectEqual(mailbox.configuredSeatIDs(), ["codex", "grok", "alpha", "zeta"], "display order")
        }
    },

    Check(name: "seats: removing a record un-configures the seat and keeps queued notes") {
        try withTemporaryMailbox { mailbox in
            try mailbox.updateSeatState(for: "grok", presence: .idle)
            _ = try mailbox.send(from: Seats.owner, to: "grok", text: "hello")
            let removed = try mailbox.removeSeatState(for: "grok")
            try expect(removed, "a record was removed")
            try expectEqual(mailbox.configuredSeatIDs(), [], "no longer listed")
            try expectEqual(mailbox.pendingCount(for: "grok"), 1, "queued note is still waiting")
            let removedAgain = try mailbox.removeSeatState(for: "grok")
            try expect(!removedAgain, "removing again reports nothing to remove")
        }
    },
]

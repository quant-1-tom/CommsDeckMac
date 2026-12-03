//
//  GitHubChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the GitHub sign-in: reading `gh auth status`, the one-time code and link
//  (the real tool prints the code before the link), the environment it runs in, and
//  sign-out. A shell script stands in for the real `gh` and prints what the real one prints.
//

import CommsDeckCore
import Foundation

// MARK: - Fake CLI

/// A temporary GitHub home whose `bin/gh` answers `auth status`, `auth login` and `auth logout`.
private struct FakeGitHub {
    let home: URL
    let cli: GitHubCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakegh-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = #"""
        #!/bin/sh
        ROOT="$(cd "$(dirname "$0")/.." && pwd)"
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          if [ -f "$ROOT/signed-in" ]; then
            echo "github.com"
            echo "  ✓ Logged in to github.com account octocat (keyring)"
            echo "  - Active account: true"
            echo "  - Git operations protocol: https"
            echo "  - Token: gho_************************************"
            exit 0
          fi
          echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2
          exit 1
        fi
        if [ "$1" = "auth" ] && [ "$2" = "login" ]; then
          echo "${GH_TOKEN:-none}|$GH_PROMPT_DISABLED|${GH_CONFIG_DIR:-default}" > "$ROOT/env"
          printf '%s\n' "$@" > "$ROOT/login-args"
          echo ""
          echo "! One-time code (ABCD-1234) copied to clipboard"
          echo "Open this URL to continue in your web browser: https://github.com/login/device"
          sleep 0.3; touch "$ROOT/signed-in"; exit 0
        fi
        if [ "$1" = "auth" ] && [ "$2" = "logout" ]; then rm -f "$ROOT/signed-in"; exit 0; fi
        exit 2
        """#
        let executable = bin.appendingPathComponent("gh")
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        cli = GitHubCLI(home: home)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: home)
    }
}

private final class GitHubStateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [GrokLoginState] = []

    func record(_ state: GrokLoginState) {
        lock.lock(); recorded.append(state); lock.unlock()
    }

    var states: [GrokLoginState] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func wait(timeout: TimeInterval = 20, until done: ([GrokLoginState]) -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if done(states) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return done(states)
    }
}

private func isGitHubTerminal(_ state: GrokLoginState) -> Bool {
    switch state {
    case .signedIn, .failed, .cancelled: return true
    default: return false
    }
}

// MARK: - Checks

let githubChecks: [Check] = [

    Check(name: "github status: a signed-in account shows who, and never a token line") {
        let output = CommandOutput(
            status: 0,
            stdout: """
            github.com
              ✓ Logged in to github.com account octocat (keyring)
              - Active account: true
              - Token: gho_************************************
              - Token scopes: 'repo', 'read:org'
            """,
            stderr: ""
        )
        let status = GitHubCLI.parseAuthStatus(output)
        try expectEqual(status, .signedIn(summary: "Logged in to github.com account octocat"), "summary")
        if case .signedIn(let summary) = status {
            try expect(!summary.contains("gho_") && !summary.lowercased().contains("token"), "no token text: \(summary)")
        }
    },

    Check(name: "github status: not logged in is signed out, and other failures are unknown") {
        let out = GitHubCLI.parseAuthStatus(CommandOutput(
            status: 1, stdout: "", stderr: "You are not logged into any GitHub hosts. To log in, run: gh auth login\n"
        ))
        try expectEqual(out, .signedOut, "signed out")

        let failed = GitHubCLI.parseAuthStatus(CommandOutput(status: 4, stdout: "", stderr: "network unreachable\n"))
        guard case .unknown(let message) = failed else {
            throw CheckFailure(message: "expected unknown, got \(failed)")
        }
        try expect(message.contains("network unreachable"), "reason kept: \(message)")

        let timedOut = GitHubCLI.parseAuthStatus(CommandOutput(status: 0, stdout: "", stderr: "", timedOut: true))
        guard case .unknown = timedOut else { throw CheckFailure(message: "timeout should be unknown") }
    },

    Check(name: "github status: a missing binary says cli missing") {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-nogh-\(UUID().uuidString)", isDirectory: true)
        try expectEqual(GitHubCLI(home: empty).authStatus(), .cliMissing, "status without a binary")
    },

    // MARK: One-time code

    Check(name: "one-time code: found in the line the real gh prints, before or after the link") {
        try expectEqual(
            GrokLoginSession.oneTimeCode(in: "! One-time code (ABCD-1234) copied to clipboard"),
            "ABCD-1234", "gh's line"
        )
        try expectEqual(GrokLoginSession.oneTimeCode(in: "First copy your one-time code: WXYZ-9876"), "WXYZ-9876", "colon form")
        try expectEqual(GrokLoginSession.oneTimeCode(in: "GQOJ-1EWOS"), "GQOJ-1EWOS", "a line that is only the code")
        try expect(GrokLoginSession.oneTimeCode(in: "Open this URL to continue in your web browser") == nil, "no code in plain text")
        try expect(GrokLoginSession.oneTimeCode(in: "Use the build ABCD-1234 for tests") == nil, "a code-like word alone is not enough")
    },

    // MARK: Sign-in flow

    Check(name: "github sign-in: the code that arrives before the link is shown with the link, then the account is verified") {
        let fake = try FakeGitHub()
        defer { fake.cleanup() }
        setenv("GH_TOKEN", "should-not-reach-gh", 1)
        defer { unsetenv("GH_TOKEN") }

        let recorder = GitHubStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isGitHubTerminal) }, "attempt ends")

        let states = recorder.states
        let link = URL(string: "https://github.com/login/device")!
        try expect(states.contains(.awaitingBrowser(link, code: "ABCD-1234")), "link and code together: \(states)")
        try expectEqual(
            states.last,
            .signedIn(summary: "Logged in to github.com account octocat"),
            "ends signed in after the status check"
        )

        let env = (try? String(contentsOf: fake.home.appendingPathComponent("env"), encoding: .utf8)) ?? ""
        try expect(env.hasPrefix("none|1|"), "no token from the environment, prompts off: \(env)")
        try expect(env.contains("|default"), "the usual GitHub settings are used, so it matches Terminal: \(env)")
    },

    Check(name: "github sign-in: the command asks for the browser flow and never prompts") {
        let arguments = GitHubCLI(home: URL(fileURLWithPath: "/tmp/gh-home")).loginArguments
        for needed in ["auth", "login", "--web", "--skip-ssh-key"] {
            try expect(arguments.contains(needed), "\(needed) is passed: \(arguments)")
        }
        try expect(!arguments.contains("--with-token"), "never reads a token from the app")
        try expectEqual(
            Array(arguments.drop { $0 != "--hostname" }.prefix(2)),
            ["--hostname", "github.com"],
            "github.com only"
        )
        try expectEqual(CodexCLI(home: URL(fileURLWithPath: "/tmp/c")).loginArguments, ["login", "--device-auth"], "Codex keeps its own")
        try expectEqual(GrokCLI(home: URL(fileURLWithPath: "/tmp/g")).loginArguments, ["login", "--device-auth"], "Grok keeps its own")
    },

    Check(name: "github sign-out: the tool removes the login and the status then reads signed out") {
        let fake = try FakeGitHub()
        defer { fake.cleanup() }
        try "".write(to: fake.home.appendingPathComponent("signed-in"), atomically: true, encoding: .utf8)
        try expectEqual(
            fake.cli.authStatus(),
            .signedIn(summary: "Logged in to github.com account octocat"),
            "signed in before"
        )
        try expect(fake.cli.signOut(), "the tool reported success")
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out after")
    },
]

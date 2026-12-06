//
//  AccountSignInChecks.swift
//  CommsDeckSelfTest
//
//  Sign-in for Vibe, Gravity, and Devin. Shell scripts stand in for the real tools
//  and print the lines those tools print. Nothing here calls a real CLI or reads a token.
//

import CommsDeckCore
import Foundation

// MARK: - Fakes

private struct FakeVibe {
    let home: URL
    let cli: VibeCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakevibe-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let setup = #"""
        #!/bin/sh
        ROOT="$(cd "$(dirname "$0")/.." && pwd)"
        if [ "$1" = "--setup" ]; then
          printf 'VIBE_HOME=%s\nMISTRAL=%s\n' "${VIBE_HOME:-}" "${MISTRAL_API_KEY:-unset}" > "$ROOT/env"
          count=0
          while [ "$count" -lt 4 ]; do
            IFS= read -r _ || break
            count=$((count + 1))
          done
          echo "$count" > "$ROOT/enters"
          echo "https://auth.mistral.ai/device?user_code=WDJB-MJHT"
          echo "Check it shows this code WDJB-MJHT"
          sleep 0.3
          touch "$ROOT/signed-in"
          exit 0
        fi
        exit 2
        """#
        let acp = #"""
        #!/usr/bin/perl
        # Like the real vibe-acp: stdout must be a pipe, auth methods are extensions named with a leading underscore,
        # requests are answered a moment after they arrive, and at end of input it quits
        # without answering, so a caller must keep stdin open until it has its answer.
        use strict; use warnings; use IO::Select; use File::Basename;
        $| = 1;
        # The real one crashes at start when stdout is a file rather than a pipe.
        unless (-p STDOUT || -S STDOUT) {
            print STDERR "ValueError: Pipe transport is only for pipes, sockets and character devices\n";
            exit 1;
        }
        my $root = dirname(dirname(__FILE__));
        my $select = IO::Select->new(\*STDIN);
        my ($buffer, @pending) = ('');
        while (1) {
            if ($select->can_read(0.3)) {
                my $read = sysread(STDIN, my $chunk, 4096);
                exit 0 unless $read;
                $buffer .= $chunk;
                push @pending, $1 while $buffer =~ s/^(.*)\n//;
                next;
            }
            for my $line (@pending) {
                if ($line =~ /"_auth\/signOut"/) {
                    unlink "$root/signed-in";
                    print qq({"jsonrpc":"2.0","id":2,"result":{}}\n);
                } elsif ($line =~ /"_auth\/status"/) {
                    my $in = -e "$root/signed-in" ? 'true,"authState":"os_keyring","signOutAvailable":true'
                                                  : 'false,"authState":"signed_out","signOutAvailable":false';
                    print qq({"jsonrpc":"2.0","id":2,"result":{"authenticated":$in}}\n);
                } elsif ($line =~ /"auth\//) {
                    print qq({"jsonrpc":"2.0","id":2,"error":{"code":-32601,"message":"Method not found"}}\n);
                }
            }
            @pending = ();
        }
        """#
        try writeExecutable(setup, bin.appendingPathComponent("vibe"))
        try writeExecutable(acp, bin.appendingPathComponent("vibe-acp"))
        cli = VibeCLI(home: home, executableURL: bin.appendingPathComponent("vibe"))
    }

    func cleanup() { try? FileManager.default.removeItem(at: home) }
}

private struct FakeGravity {
    let home: URL
    let cli: GravityCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakegravity-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = #"""
        #!/bin/sh
        ROOT="$(cd "$(dirname "$0")/.." && pwd)"
        if [ "$1" = "whoami" ]; then
          if [ -f "$ROOT/signed-in" ]; then
            echo "  ✓ ada@gravity.example  builder"
            echo "  ✓ Gateway token  valid until 2099"
            exit 0
          fi
          echo "You are not signed in"
          echo "Run gravity login, or set GRAVITY_API_TOKEN."
          exit 1
        fi
        if [ "$1" = "login" ]; then
          printf 'DIR=%s\nAPI=%s\nDEV=%s\n' "${GRAVITY_CONFIG_DIR:-}" "${GRAVITY_API_TOKEN:-unset}" "${GRAVITY_DEV_TOKEN:-unset}" > "$ROOT/env"
          printf '%s\n' "$@" > "$ROOT/login-args"
          echo "Open this page https://auth.gravity.example/device"
          echo "Check it shows this code ABCD-1234"
          sleep 0.3
          touch "$ROOT/signed-in"
          exit 0
        fi
        if [ "$1" = "logout" ]; then rm -f "$ROOT/signed-in"; exit 0; fi
        exit 2
        """#
        let executable = bin.appendingPathComponent("gravity")
        try writeExecutable(script, executable)
        setenv("COMMS_DECK_GRAVITY_HOME", home.path, 1)
        cli = GravityCLI.appOwned()
    }

    func cleanup() {
        unsetenv("COMMS_DECK_GRAVITY_HOME")
        try? FileManager.default.removeItem(at: home)
    }
}

private struct FakeDevin {
    let home: URL
    let cli: DevinCLI

    init() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-fakedevin-\(UUID().uuidString)", isDirectory: true)
        let bin = home.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let script = #"""
        #!/bin/sh
        ROOT="$(cd "$(dirname "$0")/.." && pwd)"
        if [ "$1" = "auth" ] && [ "$2" = "status" ]; then
          if [ -f "$ROOT/signed-in" ]; then
            echo "Status: logged in"
            echo "User: jsmith"
            echo "Token expires at 2099-01-01"
            exit 0
          fi
          echo "Error: Not logged in. Run \`devin auth login\` to authenticate." >&2
          exit 1
        fi
        if [ "$1" = "auth" ] && [ "$2" = "login" ]; then
          printf 'DATA=%s\nCFG=%s\n' "${XDG_DATA_HOME:-}" "${XDG_CONFIG_HOME:-}" > "$ROOT/env"
          IFS= read -r choice || true
          printf '%s' "$choice" > "$ROOT/choice"
          echo "Opening your browser..."
          echo "If the browser does not open, visit: https://app.devin.ai/auth/cli/continue"
          sleep 0.3
          echo "Login successful! Credentials stored."
          touch "$ROOT/signed-in"
          exit 0
        fi
        if [ "$1" = "auth" ] && [ "$2" = "logout" ]; then rm -f "$ROOT/signed-in"; exit 0; fi
        exit 2
        """#
        let executable = bin.appendingPathComponent("devin")
        try writeExecutable(script, executable)
        setenv("COMMS_DECK_DEVIN_HOME", home.path, 1)
        cli = DevinCLI.appOwned()
    }

    func cleanup() {
        unsetenv("COMMS_DECK_DEVIN_HOME")
        try? FileManager.default.removeItem(at: home)
    }
}

private func writeExecutable(_ script: String, _ url: URL) throws {
    try script.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
}

private final class AccountStateRecorder: @unchecked Sendable {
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

private func isTerminalLogin(_ state: GrokLoginState) -> Bool {
    switch state {
    case .signedIn, .failed, .cancelled: return true
    default: return false
    }
}

private func showedCode(_ states: [GrokLoginState], host: String, code: String?) -> Bool {
    states.contains { state in
        guard case .awaitingBrowser(let url, let shown) = state else { return false }
        return url.host == host && shown == code
    }
}

// MARK: - Checks

let accountSignInChecks: [Check] = [

    Check(name: "terminal reader: rows drawn with cursor moves become lines, frames and colours are dropped") {
        var reader = TerminalLineReader()
        let screen = "\u{1B}[?1049h\u{1B}]0;Vibe\u{07}\u{1B}[2;1H┌────────┐\u{1B}[3;1H│ \u{1B}[1mWelcome\u{1B}[0m │"
            + "\u{1B}[5;3Hhttps://auth.example/device?user_code=ABCD-1234\u{1B}[6;3H│ ABCD-1234 │\u{1B}[7;1H"
        var lines: [String] = []
        // Split mid-sequence, as reads from a terminal can be.
        let bytes = Array(screen.utf8)
        let cut = bytes.count / 2
        lines += reader.feed(Data(bytes[..<cut]))
        lines += reader.feed(Data(bytes[cut...]))
        try expect(lines.contains("Welcome"), "text inside a frame: \(lines)")
        try expect(lines.contains("https://auth.example/device?user_code=ABCD-1234"), "the link on its row: \(lines)")
        try expect(lines.contains("ABCD-1234"), "the code alone, without the frame: \(lines)")
        try expect(!lines.contains { $0.contains("\u{1B}") || $0.contains("Vibe") }, "no escapes or titles: \(lines)")

        var hyperlink = TerminalLineReader()
        let linked = hyperlink.feed(Data("\u{1B}]8;;https://auth.example/x\u{1B}\\Open\u{1B}]8;;\u{1B}\\\r\n".utf8))
        try expect(linked.contains("https://auth.example/x"), "an OSC 8 link is kept: \(linked)")
    },

    Check(name: "vibe sign-in: a full-screen setup gets a real terminal size and its keys after it settles") {
        let fake = try FakeVibe()
        defer { fake.cleanup() }
        // Like the real setup: draws nothing in a 0×0 terminal, places text with cursor moves
        // and no newlines, and drops keys typed while its welcome text animates.
        let screen = #"""
        #!/bin/bash
        ROOT="$(cd "$(dirname "$0")/.." && pwd)"
        [ "$1" = "--setup" ] || exit 2
        stty size > "$ROOT/size"
        if [ "$(stty size)" = "0 0" ]; then sleep 30; exit 1; fi
        for word in Welcome to the setup; do printf '\033[3;5H%s' "$word"; sleep 0.3; done
        early=0
        while IFS= read -r -t 0.05 _; do early=$((early + 1)); done
        echo "$early" > "$ROOT/early"
        count=0
        while [ "$count" -lt 4 ]; do
          IFS= read -r _ || break
          count=$((count + 1))
          printf '\033[3;5HStep %s' "$count"
        done
        echo "$count" > "$ROOT/enters"
        printf '\033[5;3H\342\224\202 https://auth.mistral.ai/device?user_code=WDJB-MJHT \342\224\202\033[6;3H\342\224\202 WDJB-MJHT \342\224\202'
        sleep 0.3
        touch "$ROOT/signed-in"
        exit 0
        """#
        try writeExecutable(screen, fake.home.appendingPathComponent("bin/vibe"))

        let recorder = AccountStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait(timeout: 30) { $0.contains(where: isTerminalLogin) }, "attempt ends: \(recorder.states)")
        let size = (try? String(contentsOf: fake.home.appendingPathComponent("size"), encoding: .utf8)) ?? ""
        try expect(size.trimmingCharacters(in: .whitespacesAndNewlines) != "0 0", "a real terminal size: \(size)")
        try expect(showedCode(recorder.states, host: "auth.mistral.ai", code: "WDJB-MJHT"), "page and code from a drawn screen: \(recorder.states)")
        let early = (try? String(contentsOf: fake.home.appendingPathComponent("early"), encoding: .utf8)) ?? ""
        try expectEqual(early.trimmingCharacters(in: .whitespacesAndNewlines), "0", "no key typed while the screen was animating")
        let enters = (try? String(contentsOf: fake.home.appendingPathComponent("enters"), encoding: .utf8)) ?? ""
        try expectEqual(enters.trimmingCharacters(in: .whitespacesAndNewlines), "4", "all four enters reached the wizard")
        try expectEqual(recorder.states.last, .signedIn(summary: "Signed in to Vibe"), "ends signed in")
    },

    Check(name: "vibe status: a key in the tool's answer never reaches the summary") {
        let signedIn = VibeCLI.parseAuthStatus(CommandOutput(
            status: 15,
            stdout: #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":true,"authState":"os_keyring","apiKey":"sk-should-not-appear"}}"#,
            stderr: ""
        ))
        try expectEqual(signedIn, .signedIn(summary: "Signed in to Vibe"), "keyring")
        if case .signedIn(let summary) = signedIn {
            try expect(!summary.contains("sk-") && !summary.contains("{"), "no key or json: \(summary)")
        }

        let throughEnv = VibeCLI.parseAuthStatus(CommandOutput(
            status: 0,
            stdout: #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":true,"authState":"process_env"}}"#,
            stderr: ""
        ))
        try expectEqual(throughEnv, .signedIn(summary: "Signed in to Vibe through the environment"), "environment")

        let localOnly = VibeCLI.parseAuthStatus(CommandOutput(
            status: 0,
            stdout: #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":true,"authState":"auth_not_required"}}"#,
            stderr: ""
        ))
        try expectEqual(localOnly, .signedOut, "a keyless local setup is not an account")

        let signedOut = VibeCLI.parseAuthStatus(CommandOutput(
            status: 0,
            stdout: #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":false,"authState":"signed_out"}}"#,
            stderr: ""
        ))
        try expectEqual(signedOut, .signedOut, "signed out")
    },

    Check(name: "gravity status: the gateway token line is not the account") {
        let output = CommandOutput(
            status: 0,
            stdout: "  ✓ ada@gravity.example  builder\n  ✓ Gateway token  valid until 2099\n",
            stderr: ""
        )
        let status = GravityCLI.parseWhoami(output)
        try expectEqual(status, .signedIn(summary: "ada@gravity.example  builder"), "identity")
        if case .signedIn(let summary) = status {
            try expect(!summary.lowercased().contains("token") && !summary.contains("http"), "no token line: \(summary)")
        }

        let signedOut = GravityCLI.parseWhoami(CommandOutput(
            status: 1, stdout: "You are not signed in\n", stderr: ""
        ))
        try expectEqual(signedOut, .signedOut, "not signed in")
    },

    Check(name: "devin status: the account name is kept and the token line is not") {
        let status = DevinCLI.parseAuthStatus(CommandOutput(
            status: 0,
            stdout: "Status: logged in\nUser: jsmith\nToken expires at 2099-01-01\n",
            stderr: ""
        ))
        try expectEqual(status, .signedIn(summary: "Signed in as jsmith"), "user line")
        if case .signedIn(let summary) = status {
            try expect(!summary.lowercased().contains("token") && !summary.contains("http"), "no token: \(summary)")
        }

        let via = DevinCLI.parseAuthStatus(CommandOutput(
            status: 0,
            stdout: "Logged in as jsmith via https://app.devin.ai\n",
            stderr: ""
        ))
        try expectEqual(via, .signedIn(summary: "Signed in as jsmith"), "address dropped")

        let signedOut = DevinCLI.parseAuthStatus(CommandOutput(
            status: 1,
            stdout: "",
            stderr: "Error: Not logged in. Run `devin auth login` to authenticate.\n"
        ))
        try expectEqual(signedOut, .signedOut, "not logged in")
    },

    Check(name: "sign-in commands: device page for gravity, setup for vibe, browser for devin") {
        try expectEqual(VibeCLI(home: URL(fileURLWithPath: "/tmp/v"), executableURL: URL(fileURLWithPath: "/tmp/v/bin/vibe")).loginArguments, ["--setup"], "vibe setup")
        let gravity = GravityCLI.loginArguments(for: URL(fileURLWithPath: "/tmp/g/bin/gravity"))
        try expect(gravity.contains("login") && gravity.contains("--no-browser"), "gravity device page: \(gravity)")
        try expect(!gravity.contains("--token"), "gravity never prints a token")
        let agy = GravityCLI.loginArguments(for: URL(fileURLWithPath: "/tmp/g/.local/bin/agy"))
        try expectEqual(agy, [], "agy has no login subcommand; it signs in when started with no arguments")
        let devin = DevinCLI(home: URL(fileURLWithPath: "/tmp/d")).loginArguments
        try expectEqual(devin, ["auth", "login"], "devin browser login")
        try expect(!devin.contains("--force-manual-token-flow"), "devin never asks this app for a token")
        try expectEqual(GrokCLI(home: URL(fileURLWithPath: "/tmp/grok")).loginArguments, ["login", "--device-auth"], "grok unchanged")
        try expectEqual(CodexCLI(home: URL(fileURLWithPath: "/tmp/codex")).loginArguments, ["login", "--device-auth"], "codex unchanged")
    },

    Check(name: "one-time code: a line that names this code or a user code is a code") {
        try expectEqual(GrokLoginSession.oneTimeCode(in: "Check it shows this code ABCD-1234"), "ABCD-1234", "this code")
        try expectEqual(GrokLoginSession.oneTimeCode(in: "user code: WDJB-MJHT"), "WDJB-MJHT", "user code")
        try expect(GrokLoginSession.oneTimeCode(in: "Use the build ABCD-1234 for tests") == nil, "a code-like word alone is not enough")
        let link = URL(string: "https://auth.mistral.ai/device?user_code=WDJB-MJHT")!
        try expectEqual(GrokLoginSession.userCode(in: link), "WDJB-MJHT", "code on the page link")
    },

    Check(name: "pilot: vibe, gravity, and devin are never candidates") {
        try expectEqual(
            Seats.pilotSeats(among: ["vibe", "grok", "devin", "gravity", "claude"]),
            ["grok", "claude"],
            "order kept, the three left out"
        )
        try expect(SignInSeatDispatcher(seatID: "gravity").hasWork() == false, "gravity takes no notes")
        try expect(Seats.answeringAgents.contains("devin"), "devin answers notes")
    },

    Check(name: "vibe sign-in: the page and code are shown, then the account is verified") {
        let fake = try FakeVibe()
        defer { fake.cleanup() }
        setenv("MISTRAL_API_KEY", "sk-should-not-reach-vibe", 1)
        defer { unsetenv("MISTRAL_API_KEY") }

        let recorder = AccountStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminalLogin) }, "attempt ends: \(recorder.states)")
        try expect(showedCode(recorder.states, host: "auth.mistral.ai", code: "WDJB-MJHT"), "page and code: \(recorder.states)")
        try expectEqual(recorder.states.last, .signedIn(summary: "Signed in to Vibe"), "ends signed in")

        let enters = (try? String(contentsOf: fake.home.appendingPathComponent("enters"), encoding: .utf8)) ?? ""
        try expect(enters.trimmingCharacters(in: .whitespacesAndNewlines) == "4", "four enters accepted the wizard defaults: \(enters)")
        let env = (try? String(contentsOf: fake.home.appendingPathComponent("env"), encoding: .utf8)) ?? ""
        try expect(env.contains("VIBE_HOME=\(fake.home.path)"), "files stay in the app folder: \(env)")
        try expect(env.contains("MISTRAL=unset"), "an environment key is not the account: \(env)")

        try expect(fake.cli.signOut(), "sign-out ran")
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out after")
    },

    Check(name: "gravity sign-in: the page and code are shown, and token variables are removed") {
        let fake = try FakeGravity()
        defer { fake.cleanup() }
        setenv("GRAVITY_API_TOKEN", "should-not-reach-gravity", 1)
        setenv("GRAVITY_DEV_TOKEN", "should-not-reach-gravity", 1)
        defer {
            unsetenv("GRAVITY_API_TOKEN")
            unsetenv("GRAVITY_DEV_TOKEN")
        }

        let recorder = AccountStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminalLogin) }, "attempt ends: \(recorder.states)")
        try expect(showedCode(recorder.states, host: "auth.gravity.example", code: "ABCD-1234"), "page and code: \(recorder.states)")
        try expectEqual(recorder.states.last, .signedIn(summary: "ada@gravity.example  builder"), "ends signed in")

        let args = (try? String(contentsOf: fake.home.appendingPathComponent("login-args"), encoding: .utf8)) ?? ""
        try expect(args.contains("login") && args.contains("--no-browser") && !args.contains("--token"), "device page, no token flag: \(args)")
        let env = (try? String(contentsOf: fake.home.appendingPathComponent("env"), encoding: .utf8)) ?? ""
        try expect(env.contains("DIR=\(fake.home.path)"), "config stays in the app folder: \(env)")
        try expect(env.contains("API=unset") && env.contains("DEV=unset"), "token variables removed: \(env)")

        try expect(fake.cli.signOut(), "sign-out ran")
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out after")
    },

    Check(name: "devin sign-in: the browser choice is typed, then the account name is shown") {
        let fake = try FakeDevin()
        defer { fake.cleanup() }

        let recorder = AccountStateRecorder()
        let session = GrokLoginSession(cli: fake.cli, onChange: { recorder.record($0) })
        session.start()
        try expect(recorder.wait { $0.contains(where: isTerminalLogin) }, "attempt ends: \(recorder.states)")
        try expect(showedCode(recorder.states, host: "app.devin.ai", code: nil), "page without a code: \(recorder.states)")
        try expectEqual(recorder.states.last, .signedIn(summary: "Signed in as jsmith"), "ends signed in")

        let choice = (try? String(contentsOf: fake.home.appendingPathComponent("choice"), encoding: .utf8)) ?? ""
        try expectEqual(choice, "", "one enter takes the menu's first choice, the browser")
        let env = (try? String(contentsOf: fake.home.appendingPathComponent("env"), encoding: .utf8)) ?? ""
        let share = fake.home.appendingPathComponent("share").path
        let config = fake.home.appendingPathComponent("config").path
        try expect(env.contains("DATA=\(share)") && env.contains("CFG=\(config)"), "credential folder is the app's: \(env)")

        try expect(fake.cli.signOut(), "sign-out ran")
        try expectEqual(fake.cli.authStatus(), .signedOut, "signed out after")
    },

    Check(name: "missing tools: vibe, gravity, and devin say the command-line tool is missing") {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("comms-deck-nocli-\(UUID().uuidString)", isDirectory: true)
        try expectEqual(
            VibeCLI(home: empty, executableURL: empty.appendingPathComponent("bin/vibe")).authStatus(),
            .cliMissing,
            "vibe"
        )
        setenv("COMMS_DECK_GRAVITY_HOME", empty.path, 1)
        defer { unsetenv("COMMS_DECK_GRAVITY_HOME") }
        try expectEqual(GravityCLI.appOwned().authStatus(), .cliMissing, "gravity")
        unsetenv("COMMS_DECK_GRAVITY_HOME")
        setenv("COMMS_DECK_DEVIN_HOME", empty.path, 1)
        defer { unsetenv("COMMS_DECK_DEVIN_HOME") }
        try expectEqual(DevinCLI.appOwned().authStatus(), .cliMissing, "devin")

        let vibeOnly = empty.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: vibeOnly, withIntermediateDirectories: true)
        let vibe = vibeOnly.appendingPathComponent("vibe")
        try writeExecutable("#!/bin/sh\nexit 0\n", vibe)
        let partial = VibeCLI(home: empty, executableURL: vibe).authStatus()
        guard case .unknown(let reason) = partial else {
            throw CheckFailure(message: "expected unknown without vibe-acp, got \(partial)")
        }
        try expect(reason.contains("vibe-acp"), "says the status tool is missing: \(reason)")
    },
]

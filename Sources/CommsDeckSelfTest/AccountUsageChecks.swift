import CommsDeckCore
import Foundation

private let usageNow = Date(timeIntervalSince1970: 1_796_371_200)

let accountUsageChecks: [Check] = [
    Check(name: "account usage: panel shows plan usage only, no context") {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let panel = try String(
            contentsOf: root.appendingPathComponent("Sources/CommsDeck/AccountUsagePanel.swift"), encoding: .utf8)
        // Context belongs on the crew cards; the Account usage panel shows plan windows only.
        for marker in ["ContextUsage", "contextUsage", "contextRow", "Text(\"Context\")", "windowTokens", "usedTokens"] {
            try expect(!panel.contains(marker), "AccountUsagePanel.swift still references \(marker)")
        }
    },
    Check(name: "account usage: Grok reports plan, window and pay-as-you-go spend") {
        let json = #"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":91.41,"resetsAt":"2026-12-05T16:13:06Z","payAsYouGo":{"mode":"unlimited","usedCents":0},"partialFailure":null}"#
        let usage = GrokUsageSource.parse(data: Data(json.utf8), now: usageNow)
        try expectEqual(usage.state, .ok, "state")
        try expectEqual(usage.plan, "Premium", "plan")
        try expectEqual(usage.windows.first?.label, "Weekly", "window label")
        try expectEqual(usage.windows.first?.usedPercent, 91.41, "used percent")
        try expectEqual(usage.windows.first?.resetsAt, ISO8601DateFormatter().date(from: "2026-12-05T16:13:06Z"), "reset")
        try expectEqual(usage.detail, "Pay as you go: unlimited, $0.00 used", "pay-as-you-go detail")
        try expectEqual(usage.fetched, usageNow, "fetch time")
    },
    Check(name: "account usage: Grok distinguishes signed out, team-managed and garbage") {
        for (text, state): (String, AccountUsage.State) in [
            ("Not logged in", .signedOut),
            (#"{"message":"You are signed out"}"#, .signedOut),
            (#"{"status":"managedByTeam"}"#, .unsupported),
            (#"{"status":"apiKey"}"#, .unsupported),
            (#"{"status":"noBillingData"}"#, .unsupported),
            ("garbage", .failed),
        ] {
            let usage = GrokUsageSource.parse(data: Data(text.utf8), now: usageNow)
            try expectEqual(usage.state, state, text)
            try expect(usage.windows.isEmpty, "no windows")
        }
    },
    Check(name: "account usage: Codex prefers the codex entry in the limit map") {
        let json = #"{"id":1,"result":{"rateLimits":{"primary":{"usedPercent":1}},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":45,"windowDurationMins":10080},"secondary":{"usedPercent":20,"windowDurationMins":300}}}}}"#
        let usage = CodexUsageSource.parse(rpcResult: Data(json.utf8), now: usageNow)
        try expectEqual(usage.state, .ok, "state")
        try expectEqual(usage.windows.map(\.label), ["Weekly", "5 hours"], "labels follow durations")
        try expectEqual(usage.windows.map(\.usedPercent), [45, 20], "usage from codex entry")
    },
    Check(name: "account usage: Codex reads legacy limits and tolerates missing windows") {
        let json = #"{"id":1,"result":{"rateLimits":{"primary":null,"secondary":{"usedPercent":23,"windowDurationMins":1440,"resetsAt":1796371200}}}}"#
        let usage = CodexUsageSource.parse(rpcResult: Data(json.utf8), now: usageNow)
        try expectEqual(usage.state, .ok, "state")
        try expectEqual(usage.windows, [UsageWindow(label: "Daily", usedPercent: 23, resetsAt: usageNow)], "secondary only")
        let empty = #"{"id":1,"result":{"rateLimits":{}}}"#
        try expect(CodexUsageSource.parse(rpcResult: Data(empty.utf8), now: usageNow).windows.isEmpty, "neither window")
    },
    Check(name: "account usage: Codex distinguishes authentication and other RPC errors") {
        let auth = #"{"id":1,"error":{"code":-32000,"message":"Login required"}}"#
        let failure = #"{"id":1,"error":{"code":-32000,"message":"Service unavailable"}}"#
        try expectEqual(CodexUsageSource.parse(rpcResult: Data(auth.utf8), now: usageNow).state, .signedOut, "auth error")
        let usage = CodexUsageSource.parse(rpcResult: Data(failure.utf8), now: usageNow)
        try expectEqual(usage.state, .failed, "service error")
        try expectEqual(usage.detail, "Service unavailable", "error detail")
    },
    Check(name: "account usage: Codex reads the snake-case rollout rate limits") {
        let line = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":{"primary":{"used_percent":30,"window_minutes":300,"resets_at":1796371200},"secondary":null}}}"#
        let usage = CodexUsageSource.parseRollout(line: line, now: usageNow)
        try expectEqual(usage?.state, .ok, "state")
        try expectEqual(usage?.windows, [UsageWindow(label: "5 hours", usedPercent: 30, resetsAt: usageNow)], "rollout window")
        try expectEqual(usage?.detail, "From the last Codex turn", "rollout detail")
        let missing = #"{"type":"event_msg","payload":{"type":"token_count","rate_limits":null}}"#
        try expect(CodexUsageSource.parseRollout(line: missing, now: usageNow) == nil, "null limits are skipped")
    },
    Check(name: "account usage: window labels and remaining percentage") {
        try expectEqual(UsageWindow.label(minutes: 300), "5 hours", "300 minutes")
        try expectEqual(UsageWindow.label(minutes: 10_080), "Weekly", "10080 minutes")
        try expectEqual(UsageWindow.label(minutes: 1_440), "Daily", "1440 minutes")
        let used = [125.0, -5.0, 25.0]
        let remaining = used.map { UsageWindow(label: "Daily", usedPercent: $0, resetsAt: nil).remainingPercent }
        try expectEqual(remaining, [0, 100, 75], "remaining is clamped")
    },

    Check(name: "usage: Claude's /usage text becomes a 5-hour and a weekly window with reset times") {
        let text = "You are currently using your subscription to power your Claude Code usage\n\nCurrent session: 13% used · resets Dec 4 at 5:20am (America/Los_Angeles)\nCurrent week (all models): 10% used · resets Dec 10 at 6pm (America/Los_Angeles)\nCurrent week (Opus): 2.5% used\n\nLast 24h · 259 requests"
        let now = ISO8601DateFormatter().date(from: "2026-12-04T08:30:00Z")!
        let usage = ClaudeUsageSource.parse(usageText: text, now: now)
        try expectEqual(usage.state, .ok, "read")
        try expectEqual(usage.windows.map(\.label), ["5 hours", "Weekly", "Weekly (Opus)"], "labels")
        try expectEqual(usage.windows.map(\.usedPercent), [13, 10, 2.5], "percent used")
        try expectEqual(usage.windows[0].resetsAt, ISO8601DateFormatter().date(from: "2026-12-04T13:20:00Z"), "5:20am Los Angeles is 13:20 UTC")
        try expectEqual(usage.windows[1].resetsAt, ISO8601DateFormatter().date(from: "2026-12-11T02:00:00Z"), "6pm Los Angeles on Dec 10")
        try expect(usage.windows[2].resetsAt == nil, "no reset given")
        try expectEqual(ClaudeUsageSource.parse(usageText: "Something else", now: now).state, .failed, "unreadable")
    },

    Check(name: "account usage: Vibe reads the monthly Vibe Code budget from _account/read") {
        let json = #"{"jsonrpc":"2.0","id":4,"result":{"status":"ready","plan":{"kind":"chat","name":"FREE","title":"Free"},"apiKey":{"preview":"sk-TEST"},"budget":{"usagePercentage":4.39,"resetAt":"2027-01-01T00:00:00Z","paygEnabled":false}}}"#
        let usage = VibeUsageSource.parse(rpcResult: Data(json.utf8), now: usageNow)
        try expectEqual(usage.seat, "vibe", "seat")
        try expectEqual(usage.state, .ok, "state")
        try expectEqual(usage.plan, "Free", "plan title")
        try expectEqual(usage.windows.count, 1, "one window")
        try expectEqual(usage.windows.first?.label, "Monthly", "window label")
        try expectEqual(usage.windows.first?.usedPercent, 4.39, "used percent")
        try expectEqual(usage.windows.first?.resetsAt, ISO8601DateFormatter().date(from: "2027-01-01T00:00:00Z"), "reset")
        try expect(usage.detail == nil, "no pay-as-you-go line")
        try expect(!"\(usage)".contains("sk-TEST"), "the key preview is never kept")

        let payg = #"{"id":4,"result":{"status":"ready","plan":{"name":"PRO"},"budget":{"usagePercentage":120.5,"resetAt":"2027-01-01T00:00:00.000Z","paygEnabled":true}}}"#
        let paid = VibeUsageSource.parse(rpcResult: Data(payg.utf8), now: usageNow)
        try expectEqual(paid.plan, "Pro", "plan name without title")
        try expectEqual(paid.windows.first?.remainingPercent, 0, "over the allowance")
        try expect(paid.windows.first?.resetsAt != nil, "fractional reset")
        try expectEqual(paid.detail, "Pay as you go past the allowance", "pay-as-you-go line")
    },
    Check(name: "account usage: Vibe says usage is unavailable rather than inventing numbers") {
        let noBudget = VibeUsageSource.parse(rpcResult: Data(#"{"id":4,"result":{"status":"ready","plan":{"name":"FREE","title":"Free"},"budget":null}}"#.utf8), now: usageNow)
        try expectEqual(noBudget.state, .unsupported, "no budget")
        try expect(noBudget.detail?.contains("Usage unavailable") == true, "no budget says unavailable")
        try expect(noBudget.windows.isEmpty, "no budget has no windows")
        try expectEqual(noBudget.lowestRemainingPercent, nil as Double?, "no summary percentage")
        try expectEqual(noBudget.plan, "Free", "plan still shown")

        for (json, state): (String, AccountUsage.State) in [
            (#"{"id":4,"result":{"status":"unavailable","plan":null}}"#, .unsupported),
            (#"{"id":4,"result":{"status":"missing_key"}}"#, .signedOut),
            (#"{"id":4,"result":{"status":"unauthorized"}}"#, .signedOut),
            (#"{"id":4,"error":{"code":-32602,"message":"Unknown session"}}"#, .failed),
            ("not json", .failed),
        ] {
            let usage = VibeUsageSource.parse(rpcResult: Data(json.utf8), now: usageNow)
            try expectEqual(usage.state, state, json)
            try expect(usage.windows.isEmpty, "\(json) has no windows")
        }
        let unavailable = VibeUsageSource.unavailable(now: usageNow)
        try expect(unavailable.detail?.hasPrefix("Usage unavailable") == true, "default detail")
        try expectEqual(unavailable.fetched, usageNow, "fetch time")
    },
    Check(name: "account usage: Vibe distinguishes a missing CLI and a signed-out account") {
        let missing = VibeCLI(home: URL(fileURLWithPath: "/nonexistent-commsdeck-vibe"),
                              executableURL: URL(fileURLWithPath: "/nonexistent-commsdeck-vibe/bin/vibe"))
        try expectEqual(VibeUsageSource(cli: missing).fetch(now: usageNow).state, .notInstalled, "missing CLI")

        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("commsdeck-vibe-usage-check-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let executable = root.appendingPathComponent("vibe")
        try "placeholder".write(to: executable, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        // No vibe-acp next to the executable, so the account cannot be checked.
        let installed = VibeCLI(home: root.appendingPathComponent("home"), executableURL: executable)
        try expectEqual(VibeUsageSource(cli: installed).fetch(now: usageNow).state, .unsupported, "installed, account unchecked")

        // A fake vibe-acp answers line by line, as the real one does; it never sees a key.
        let acp = root.appendingPathComponent("vibe-acp")
        func fakeACP(authenticated: Bool) throws {
            let auth = authenticated
                ? #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":true,"authState":"os_keyring"}}"#
                : #"{"jsonrpc":"2.0","id":2,"result":{"authenticated":false,"authState":"signed_out"}}"#
            try """
            #!/bin/sh
            while IFS= read -r line; do
              case "$line" in
                *'"id":1'*) printf '%s\\n' '{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":1}}' ;;
                *'"id":2'*) printf '%s\\n' '\(auth)' ;;
                *'"id":3'*) printf '%s\\n' '{"jsonrpc":"2.0","id":3,"result":{"sessionId":"check-session"}}' ;;
                *'check-session'*) printf '%s\\n' '{"jsonrpc":"2.0","method":"session/update","params":{}}' '{"jsonrpc":"2.0","id":4,"result":{"status":"ready","plan":{"name":"PRO","title":"Pro"},"budget":{"usagePercentage":37.5,"resetAt":"2027-01-01T00:00:00Z","paygEnabled":false}}}' ;;
              esac
            done
            """.write(to: acp, atomically: false, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: acp.path)
        }
        try fakeACP(authenticated: false)
        try expectEqual(VibeUsageSource(cli: installed).fetch(now: usageNow).state, .signedOut, "signed out")

        try fakeACP(authenticated: true)
        let signedIn = VibeUsageSource(cli: installed).fetch(now: usageNow)
        try expectEqual(signedIn.state, .ok, "signed in")
        try expectEqual(signedIn.plan, "Pro", "plan")
        try expectEqual(signedIn.windows.first?.usedPercent, 37.5, "used percent from vibe-acp")
    },

    Check(name: "usage console: one card per provider with auth state and read time") {
        let grok = GrokUsageSource.parse(data: Data(#"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":91.41,"resetsAt":"2026-12-05T16:13:06Z"}"#.utf8), now: usageNow)
        let codex = CodexUsageSource.parse(rpcResult: Data(#"{"id":1,"error":{"code":-32000,"message":"Login required"}}"#.utf8), now: usageNow)
        let vibe = AccountUsage(seat: "vibe", state: .notInstalled, fetched: usageNow)
        let console = CapabilityConsole.make(from: [grok, codex, vibe], now: usageNow)
        try expectEqual(console.cards.map(\.seat), ["grok", "codex", "vibe"], "one card per provider, in seat order")
        try expectEqual(console.cards.map(\.authState), ["Signed in", "Signed out", "Not installed"], "auth state per card")
        try expect(console.cards.allSatisfy { $0.readAt == usageNow }, "each card keeps when its reading was taken")
        try expectEqual(console.cards[0].plan, "Premium", "plan name carried over")
        try expectEqual(console.cards[0].quotas.map(\.label), ["Weekly"], "the reported window keeps its label")
        try expectEqual(console.cards[0].quotas.map(\.remainingText), ["9% left"], "remaining clamped from the stored percent")
    },

    Check(name: "usage console: missing or unknown quota is Unknown, never zero") {
        // No windows at all: one Unknown quota row, never a zero.
        let signedOut = AccountUsage(seat: "grok", state: .signedOut, fetched: usageNow)
        let console = CapabilityConsole.make(from: [signedOut], now: usageNow)
        try expectEqual(console.cards[0].quotas.count, 1, "one quota row")
        try expectEqual(console.cards[0].quotas[0].remaining, nil as String?, "no remaining is stored")
        try expectEqual(console.cards[0].quotas[0].remainingText, CapabilityConsole.unknownWord, "shown as Unknown")
        try expectEqual(console.cards[0].quotas[0].resetsAt, nil as Date?, "no reset is stored")
        try expect(!console.cards[0].quotas[0].remainingText.contains("0"), "the word Unknown never hides a zero")

        // A window without a reset time shows an Unknown reset, and the known quota still shows.
        let claude = ClaudeUsageSource.parse(usageText: "Current session: 13% used\nCurrent week (all models): 10% used", now: usageNow)
        let withWindows = CapabilityConsole.make(from: [claude], now: usageNow)
        try expectEqual(withWindows.cards[0].quotas.map(\.remainingText), ["87% left", "90% left"], "known quotas still show")
        try expect(withWindows.cards[0].quotas.allSatisfy { $0.resetsAt == nil }, "no reset given")
        // A percent the account should not have reported counts as Unknown too.
        let wild = AccountUsage(seat: "claude", state: .ok, windows: [UsageWindow(label: "Daily", usedPercent: -5, resetsAt: nil)], fetched: usageNow)
        try expectEqual(CapabilityConsole.make(from: [wild], now: usageNow).cards[0].quotas[0].remainingText, CapabilityConsole.unknownWord, "out-of-range percent is Unknown")
    },

    Check(name: "usage console: role, scope, inherited limit and blocked permission stay Unknown") {
        let usage = GrokUsageSource.parse(data: Data(#"{"status":"ok","plan":"Premium","period":"weekly","usedPercent":91.41,"resetsAt":"2026-12-05T16:13:06Z"}"#.utf8), now: usageNow)
        let card = CapabilityConsole.make(from: [usage], now: usageNow).cards[0]
        try expectEqual(card.role, nil as String?, "no role on the stored usage")
        try expectEqual(card.scope, nil as String?, "no scope on the stored usage")
        try expectEqual(card.inheritedLimit, nil as String?, "no inherited limit on the stored usage")
        try expectEqual(card.blockedPermission, nil as String?, "no blocked permission on the stored usage")
    },

    Check(name: "usage console: the view is read-only; the inspector shows Account Usage, not the console") {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let view = try String(
            contentsOf: root.appendingPathComponent("Sources/CommsDeck/CapabilityConsoleView.swift"), encoding: .utf8)
        let inspector = try String(
            contentsOf: root.appendingPathComponent("Sources/CommsDeck/DeliveryInspectorView.swift"), encoding: .utf8)
        try expect(inspector.contains("AccountUsagePanel(model: model)"), "the inspector shows Account Usage")
        try expect(!inspector.contains("CapabilityConsoleView"), "the inspector no longer shows the capability console")
        // The console reads the stored usage; it must carry no control that changes a limit.
        for marker in ["refreshAccountUsage(force:", "setUsage", "raiseLimit", "Slider", "Stepper", "TextField", "Toggle"] {
            try expect(!view.contains(marker), "CapabilityConsoleView.swift must not contain \(marker)")
        }
        try expect(view.contains("unknownWord"), "the view shows the shared Unknown word")
    },
]

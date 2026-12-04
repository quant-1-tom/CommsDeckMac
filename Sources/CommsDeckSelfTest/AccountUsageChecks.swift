import CommsDeckCore
import Foundation

private let usageNow = Date(timeIntervalSince1970: 1_796_371_200)

let accountUsageChecks: [Check] = [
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
]

import CommsDeckCore
import Foundation

private let contextNow = Date(timeIntervalSince1970: 1_796_371_200)

let contextUsageChecks: [Check] = [
    Check(name: "context usage: Claude uses the last message and its own model's window") {
        let lines = [
            #"{"type":"assistant","message":{"model":"other","usage":{"input_tokens":10,"output_tokens":5}}}"#,
            #"{"type":"assistant","message":{"model":"claude-test","usage":{"input_tokens":2,"cache_creation_input_tokens":1171,"cache_read_input_tokens":279926,"output_tokens":378}}}"#,
            #"{"type":"result","modelUsage":{"other":{"contextWindow":1000000},"claude-test":{"contextWindow":300000}}}"#,
        ]
        let reading = ContextUsage.fromClaude(lines: lines, now: contextNow)
        try expectEqual(reading, ContextUsage(seat: "claude", usedTokens: 281477, windowTokens: 300000,
                                              model: "claude-test", updated: contextNow), "last call")
        let fallback = Array(lines.prefix(2)) + [#"{"type":"result","modelUsage":{"other":{"contextWindow":1000000}}}"#]
        try expectEqual(ContextUsage.fromClaude(lines: fallback)?.windowTokens, 1000000, "largest reported window")
    },
    Check(name: "context usage: Codex uses the last token count's per-call total") {
        let lines = [
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"total_tokens":12},"model_context_window":475000}}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":497000},"last_token_usage":{"input_tokens":83815,"cached_input_tokens":83584,"cache_write_input_tokens":0,"output_tokens":313,"reasoning_output_tokens":0,"total_tokens":84128},"last_usage_includes_reasoning":true,"model_context_window":475000}}}"#,
            "incomplete JSON",
        ]
        let reading = ContextUsage.fromCodexRollout(lines: lines, now: contextNow)
        try expectEqual(reading?.usedTokens, 84128, "per-call usage")
        try expectEqual(reading?.windowTokens, 475000, "window")
        try expectEqual(reading?.fraction, 84128.0 / 475000, "window fraction")
    },
    Check(name: "context usage: Grok skips aggregate end totals") {
        let lines = [
            #"{"type":"usage","input_tokens":30,"output_tokens":7,"total_tokens":37}"#,
            #"{"type":"usage","data":{"usage":{"input_tokens":47,"output_tokens":6,"totalTokens":"53"},"model":"grok-test"}}"#,
            #"{"type":"end","usage":{"input_tokens":77,"cache_read_input_tokens":0,"cache_creation_input_tokens":0,"output_tokens":13,"reasoning_tokens":0,"total_tokens":90}}"#,
        ]
        let reading = ContextUsage.fromGrok(lines: lines, now: contextNow)
        try expectEqual(reading, ContextUsage(seat: "grok", usedTokens: 53, windowTokens: nil,
                                              model: "grok-test", updated: contextNow), "last response")
        try expectEqual(ContextUsage.fromGrok(lines: Array(lines.suffix(1))), nil, "end only")
        let noTotal = lines + [#"{"type":"usage","input_tokens":12}"#]
        try expectEqual(ContextUsage.fromGrok(lines: noTotal), nil, "last usage without a total")
        let withWindow = lines + [#"{"type":"end","context_limit":131072}"#]
        try expectEqual(ContextUsage.fromGrok(lines: withWindow)?.windowTokens, 131072, "reported limit")
    },
    Check(name: "context usage: store round-trips, clears, and checks seat IDs") {
        try withTemporaryMailbox { mailbox in
            let store = ContextUsageStore(root: mailbox.root)
            let reading = ContextUsage(seat: "codex", usedTokens: 84128, windowTokens: 475000,
                                       model: nil, updated: contextNow)
            try store.save(reading)
            try expectEqual(store.load(seat: "Codex"), reading, "saved reading")
            try expectEqual(store.load(seat: "grok"), nil, "different seat")
            store.clear(seat: "codex")
            try expectEqual(store.load(seat: "codex"), nil, "cleared reading")

            var unsafe = reading
            unsafe.seat = "../escape"
            do {
                try store.save(unsafe)
                try expect(false, "unsafe seat should be rejected")
            } catch let error as CocoaError {
                try expectEqual(error.code, .fileWriteInvalidFileName, "unsafe seat error")
            }
        }
    },
]

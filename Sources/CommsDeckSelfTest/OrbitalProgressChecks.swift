import CommsDeckCore

let orbitalProgressChecks: [Check] = [
    Check(name: "orbital progress: four identical commands count starts and completions only once") {
        var progress = OrbitalProgress(budget: OrbitalTurnBudget(brief: ""))
        for index in 1...4 {
            progress.apply(#"{"type":"item.started","item":{"id":"\#(index)","type":"command_execution","command":"git status"}}"#, seat: "codex")
            progress.apply(#"{"type":"item.completed","item":{"id":"\#(index)","type":"command_execution","command":"git status","exit_code":0}}"#, seat: "codex")
            try expect((progress.warning != nil) == (index == 4), "warn on the fourth command")
        }
        progress.apply(#"{"type":"item.started","item":{"id":"next","type":"command_execution","command":"git diff"}}"#, seat: "codex")
        try expect(progress.warning == nil, "a different command clears the streak")
    },

    Check(name: "orbital progress: reads compare the path and display the file name") {
        var progress = OrbitalProgress(budget: OrbitalTurnBudget(brief: ""))
        for index in 1...4 {
            progress.apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(index)","name":"Read","input":{"file_path":"/src/StatusBlock.swift"}}]}}"#, seat: "claude")
        }
        try expect(progress.warning?.contains("same file read 4 times") == true, "warn on the fourth read")
        try expect(progress.activity == "read StatusBlock.swift", "activity names the file")
        progress.apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"other","name":"Read","input":{"file_path":"/test/StatusBlock.swift"}}]}}"#, seat: "claude")
        try expect(progress.warning == nil, "a different path with the same basename is a different file")
    },

    Check(name: "orbital progress: third failed build warns across intervening edits") {
        var progress = OrbitalProgress(budget: OrbitalTurnBudget(brief: ""))
        for index in 1...3 {
            progress.apply(#"{"type":"tool_call","toolCallId":"build\#(index)","toolName":"run_terminal_command","rawInput":{"command":"swift build"}}"#, seat: "grok")
            progress.apply(#"{"type":"tool_call_update","toolCallId":"build\#(index)","status":"failed"}"#, seat: "grok")
            progress.apply(#"{"type":"tool_call","toolName":"edit","rawInput":{"path":"StatusBlock.swift"}}"#, seat: "grok")
            try expect((progress.warning != nil) == (index == 3), "warn on the third failure")
        }
        progress.apply(#"{"type":"tool_call","toolCallId":"fixed","toolName":"run_terminal_command","rawInput":{"command":"swift build"}}"#, seat: "grok")
        progress.apply(#"{"type":"tool_call_update","toolCallId":"fixed","status":"completed"}"#, seat: "grok")
        try expect(progress.warning == nil, "a successful build clears the failure streak")
    },

    Check(name: "orbital progress: usage is unknown until reported") {
        let budget = OrbitalTurnBudget(brief: "")
        var codex = OrbitalProgress(budget: budget)
        try expect(codex.tokens == nil, "no usage yet")
        codex.apply(#"{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":9,"output_tokens":5}}"#, seat: "codex")
        try expect(codex.tokens == 15, "Codex cached input is included in input tokens")

        var claude = OrbitalProgress(budget: budget)
        let message = #"{"type":"assistant","message":{"id":"one","usage":{"input_tokens":10,"cache_read_input_tokens":90,"output_tokens":5}}}"#
        claude.apply(message, seat: "claude")
        claude.apply(message, seat: "claude")
        try expect(claude.tokens == 105, "Claude message snapshots with the same ID count once")

        var grok = OrbitalProgress(budget: budget)
        grok.apply(#"{"type":"usage","data":{"total_tokens":25}}"#, seat: "grok")
        grok.apply(#"{"type":"usage","data":{"total_tokens":35}}"#, seat: "grok")
        try expect(grok.tokens == 60, "Grok reports per-response usage")
    },

    Check(name: "orbital budget: time limit wraps once and cancels after a full grace period") {
        let budget = OrbitalTurnBudget(brief: "Time budget seconds: 3\nToken budget: 50")
        try expect(budget.seconds == 3 && budget.tokens == 50, "brief overrides")
        var watch = OrbitalBudgetWatch()
        try expect(watch.update(elapsed: 2, tokens: nil, budget: budget) == nil, "unknown usage is allowed")
        try expect(watch.update(elapsed: 3, tokens: nil, budget: budget) == .wrapUp, "time limit triggers wrap-up")
        try expect(watch.update(elapsed: 32, tokens: 51, budget: budget) == nil, "token limit does not repeat the message")
        try expect(watch.update(elapsed: 33, tokens: nil, budget: budget) == .cancel, "grace has elapsed")
        try expect(watch.update(elapsed: 34, tokens: nil, budget: budget) == nil, "cancel only once")
    },

    Check(name: "orbital budget: reported tokens trigger wrap-up before the time limit") {
        let budget = OrbitalTurnBudget(brief: "Time budget seconds: -1\nToken budget: 50")
        try expect(budget.seconds == 600, "invalid override uses the default")
        var watch = OrbitalBudgetWatch()
        try expect(watch.update(elapsed: 1, tokens: 49, budget: budget) == nil, "below the cap")
        try expect(watch.update(elapsed: 2, tokens: 50, budget: budget) == .wrapUp, "at the token cap")
        try expect(watch.update(elapsed: 32, tokens: 50, budget: budget) == .cancel, "same grace for token limit")
    },
]

import Foundation
import CommsDeckCore

let orbitalProgressChecks: [Check] = [
    Check(name: "orbital progress: four identical commands count starts and completions only once") {
        var progress = OrbitalProgress()
        for index in 1...4 {
            progress.apply(#"{"type":"item.started","item":{"id":"\#(index)","type":"command_execution","command":"git status"}}"#, seat: "codex")
            progress.apply(#"{"type":"item.completed","item":{"id":"\#(index)","type":"command_execution","command":"git status","exit_code":0}}"#, seat: "codex")
            try expect((progress.warning != nil) == (index == 4), "warn on the fourth command")
        }
        progress.apply(#"{"type":"item.started","item":{"id":"next","type":"command_execution","command":"git diff"}}"#, seat: "codex")
        try expect(progress.warning == nil, "a different command clears the streak")
    },

    Check(name: "orbital progress: reads compare the path and display the file name") {
        var progress = OrbitalProgress()
        for index in 1...4 {
            progress.apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"\#(index)","name":"Read","input":{"file_path":"/src/StatusBlock.swift"}}]}}"#, seat: "claude")
        }
        try expect(progress.warning?.contains("same file read 4 times") == true, "warn on the fourth read")
        try expect(progress.activity == "read StatusBlock.swift", "activity names the file")
        progress.apply(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"other","name":"Read","input":{"file_path":"/test/StatusBlock.swift"}}]}}"#, seat: "claude")
        try expect(progress.warning == nil, "a different path with the same basename is a different file")
    },

    Check(name: "orbital progress: third failed build warns across intervening edits") {
        var progress = OrbitalProgress()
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
        var codex = OrbitalProgress()
        try expect(codex.tokens == nil, "no usage yet")
        codex.apply(#"{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":9,"output_tokens":5}}"#, seat: "codex")
        try expect(codex.tokens == 15, "Codex cached input is included in input tokens")

        var claude = OrbitalProgress()
        let message = #"{"type":"assistant","message":{"id":"one","usage":{"input_tokens":10,"cache_read_input_tokens":90,"output_tokens":5}}}"#
        claude.apply(message, seat: "claude")
        claude.apply(message, seat: "claude")
        try expect(claude.tokens == 105, "Claude message snapshots with the same ID count once")

        var grok = OrbitalProgress()
        grok.apply(#"{"type":"usage","data":{"total_tokens":25}}"#, seat: "grok")
        grok.apply(#"{"type":"usage","data":{"total_tokens":35}}"#, seat: "grok")
        try expect(grok.tokens == 60, "Grok reports per-response usage")
    },

    Check(name: "orbital briefs: no time or token budget is added, parsed or enforced") {
        var policy = AgentToolPolicy.allOff
        policy.set(AgentCapability.readFiles, to: true)
        policy.set(AgentCapability.editFiles, to: true)
        let briefing = AgentBriefing(seat: "claude", otherAgents: [], policy: policy, workspacePath: "/work")
        let request = SubagentTurnRequest(
            role: .suborbital(orbitalPath: "Audit", orbitalKind: "claude"), name: "Audit/Lint",
            task: "Check the build.\nTime budget seconds: 1\nToken budget: 1", policy: policy,
            workspace: URL(fileURLWithPath: "/work"), sessionID: nil)
        let prompt = briefing.subagentPrompt(for: request)
        try expect(!prompt.contains("Crew brief budget") && !prompt.contains("wrap-up"), "no budget or wrap-up text in the brief")
        try expect(!briefing.pilotRules().contains("Time budget seconds"), "pilot rules do not offer budget lines")
        var progress = OrbitalProgress()
        progress.apply(#"{"type":"turn.completed","usage":{"input_tokens":5000000,"output_tokens":1}}"#, seat: "codex")
        try expect(progress.tokens == 5_000_001, "a large token count is only displayed")
    }
]

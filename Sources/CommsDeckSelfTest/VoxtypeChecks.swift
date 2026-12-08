import CommsDeckCore
import Foundation

let voxtypeChecks: [Check] = [
    Check(name: "Voxtype uses file output and the documented recording commands") {
        let file = URL(fileURLWithPath: "/tmp/Comms Deck/dictation.txt")
        try expectEqual(Voxtype.statusArguments, ["status", "--format", "json"], "status arguments")
        try expectEqual(Voxtype.startArguments(file: file),
                        ["record", "start", "--file=/tmp/Comms Deck/dictation.txt",
                         "--no-auto-submit", "--no-smart-auto-submit"], "start arguments")
        try expectEqual(Voxtype.stopArguments, ["record", "stop", "--wait", "--json"], "stop arguments")
        try expectEqual(Voxtype.cancelArguments, ["record", "cancel"], "cancel arguments")
    },
    Check(name: "Voxtype parses daemon states and rejects unsuccessful status probes") {
        for state in [Voxtype.DaemonState.idle, .recording, .streaming, .transcribing, .stopped] {
            let json = "{\"text\":\"\",\"alt\":\"\(state.rawValue)\",\"class\":\"\(state.rawValue)\"}"
            try expectEqual(Voxtype.daemonState(CommandOutput(status: 0, stdout: json, stderr: "")),
                            state, "known state")
        }
        for output in [
            CommandOutput(status: 1, stdout: #"{"alt":"idle"}"#, stderr: ""),
            CommandOutput(status: 0, stdout: #"{"alt":"idle"}"#, stderr: "", timedOut: true),
            CommandOutput(status: 0, stdout: #"{"alt":"unknown"}"#, stderr: ""),
            CommandOutput(status: 0, stdout: "not JSON", stderr: "")
        ] {
            try expectEqual(Voxtype.daemonState(output), nil, "unusable status")
        }
    },
    Check(name: "Voxtype decodes the stop reply and appends it to the current draft") {
        let output = CommandOutput(status: 0, stdout: #"{"status":"ok","text":" café\n你好 ","chars":9,"message":null}"#, stderr: "")
        let text = try Voxtype.transcript(output)
        try expectEqual(text, "café\n你好", "transcript")
        try expectEqual(Voxtype.appending(text, to: ""), text, "empty draft")
        try expectEqual(Voxtype.appending(text, to: "Draft"), "Draft " + text, "existing draft")
        try expectEqual(Voxtype.appending(text, to: "Draft\n"), "Draft\n" + text, "existing separator")
        try expectEqual(Voxtype.appending("", to: "Draft"), "Draft", "empty transcript")
    },
    Check(name: "Voxtype rejects failed and inconsistent stop replies") {
        let cases: [(Int32, String, Voxtype.Failure)] = [
            (3, #"{"status":"empty","text":null}"#, .empty),
            (4, #"{"status":"timeout","text":null}"#, .timeout),
            (1, #"{"status":"error","message":"write failed"}"#, .stop),
            (1, #"{"status":"ok","text":"unexpected"}"#, .stop),
            (0, #"{"status":"ok","text":"  "}"#, .empty),
            (0, #"{"status":"ok"}"#, .stop),
            (0, "not JSON", .stop)
        ]
        for (status, json, error) in cases {
            try expectThrows(error, "failed stop reply") {
                _ = try Voxtype.transcript(CommandOutput(status: status, stdout: json, stderr: ""))
            }
        }
        try expectThrows(Voxtype.Failure.timeout, "CLI timeout") {
            _ = try Voxtype.transcript(CommandOutput(status: -1, stdout: "", stderr: "", timedOut: true))
        }
    }
]

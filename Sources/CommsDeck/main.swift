//
//  main.swift
// Test change: staged by pilot for owner build/commit check (2026-12-05).
//  CommsDeck
//
//  Entry point. Three modes:
//
//    CommsDeck                 opens the app window
//    CommsDeck --mcp           runs the MCP server on stdin and stdout (started by an agent)
//    CommsDeck --choose-orbital
//                              prints a deterministic orbital recommendation from
//                              the local config files, with zero model calls
//
//  The seat name for --mcp comes from the COMMS_DECK_SEAT environment variable.
//

import CommsDeckCore
import Foundation

if CommandLine.arguments.contains("--choose-orbital") {
    let arguments = CommandLine.arguments.dropFirst().filter { $0 != "--choose-orbital" }
    let outcome = OrbitalChoiceCommand.run(Array(arguments))
    exit(outcome.choiceRecommended ? 0 : 1)
}

// SEC-11: credential and approval revocations from earlier runs are loaded before any
// grant or approval can be used, in the app and in the MCP server alike.
LocalStateProtection.attachRevocationLedgers(root: Mailbox.defaultRoot())

if CommandLine.arguments.contains("--mcp") {
    let seat = ProcessInfo.processInfo.environment["COMMS_DECK_SEAT"] ?? "unknown"
    let server = MCPServer(
        mailbox: Mailbox.open(),
        seat: seat,
        log: { message in
            // stderr, never stdout: stdout carries the MCP protocol.
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
    )
    server.run()
    exit(0)
}

CommsDeckApp.main()

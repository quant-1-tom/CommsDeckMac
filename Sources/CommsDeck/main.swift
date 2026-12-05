//
//  main.swift
// Test change: staged by pilot for owner build/commit check (2026-12-05).
//  CommsDeck
//
//  Entry point. Two modes:
//
//    CommsDeck           opens the app window
//    CommsDeck --mcp     runs the MCP server on stdin and stdout (started by an agent)
//
//  The seat name for --mcp comes from the COMMS_DECK_SEAT environment variable.
//

import CommsDeckCore
import Foundation

if CommandLine.arguments.contains("--mcp") {
    let seat = ProcessInfo.processInfo.environment["COMMS_DECK_SEAT"] ?? "unknown"
    let server = MCPServer(
        mailbox: Mailbox(root: Mailbox.defaultRoot()),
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

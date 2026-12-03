//
//  MCPChecks.swift
//  CommsDeckSelfTest
//
//  Checks for the stdio MCP server (`send_message`, `read_messages`,
//  `set_status`, `team_status`, and JSON-RPC framing).
//

import CommsDeckCore
import Foundation

/// Sends one request line to a server and returns the parsed reply object.
private func call(_ server: MCPServer, _ request: [String: Any]) throws -> [String: Any] {
    let data = try JSONSerialization.data(withJSONObject: request)
    guard let line = String(data: data, encoding: .utf8) else {
        throw CheckFailure(message: "could not encode the request as UTF-8")
    }
    guard let reply = server.handle(line: line) else {
        throw CheckFailure(message: "expected a reply, got none")
    }
    guard let parsed = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
        throw CheckFailure(message: "the reply is not a JSON object: \(reply)")
    }
    return parsed
}

/// Builds a `tools/call` JSON-RPC request.
private func toolCall(_ name: String, _ arguments: [String: Any], id: Int) -> [String: Any] {
    ["jsonrpc": "2.0", "id": id, "method": "tools/call",
     "params": ["name": name, "arguments": arguments]]
}

/// Extracts `result` from a JSON-RPC reply.
private func resultObject(_ reply: [String: Any]) throws -> [String: Any] {
    guard let result = reply["result"] as? [String: Any] else {
        throw CheckFailure(message: "the reply has no result: \(reply)")
    }
    return result
}

/// Extracts the text payload from an MCP `tools/call` reply.
private func toolText(_ reply: [String: Any]) throws -> String {
    let result = try resultObject(reply)
    guard let content = result["content"] as? [[String: Any]],
          let text = content.first?["text"] as? String else {
        throw CheckFailure(message: "the tool result has no text: \(reply)")
    }
    return text
}

/// Runs `body` with an `MCPServer` bound to `seat` over an isolated temporary mailbox.
private func withServer<T>(seat: String = "claude", _ body: (MCPServer) throws -> T) rethrows -> T {
    try withTemporaryMailbox { mailbox in
        try body(MCPServer(mailbox: mailbox, seat: seat))
    }
}

/// Every MCP protocol and tool check.
let mcpChecks: [Check] = [

    Check(name: "mcp initialize: reports the server name and the tools capability") {
        try withServer { server in
            let reply = try call(server, [
                "jsonrpc": "2.0", "id": 1, "method": "initialize",
                "params": ["protocolVersion": "2025-06-18"],
            ])
            let result = try resultObject(reply)

            try expectEqual(result["protocolVersion"] as? String, "2025-06-18", "protocol version")
            try expect(result["capabilities"] as? [String: Any] != nil, "capabilities present")
            let info = result["serverInfo"] as? [String: Any]
            try expectEqual(info?["name"] as? String, "comms-deck", "server name")
        }
    },

    Check(name: "mcp tools/list: offers send_message, read_messages, set_status, and team_status") {
        try withServer { server in
            let reply = try call(server, ["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
            let tools = try resultObject(reply)["tools"] as? [[String: Any]] ?? []

            try expectEqual(
                tools.compactMap { $0["name"] as? String },
                ["send_message", "read_messages", "set_status", "team_status"],
                "tool names"
            )
        }
    },

    Check(name: "mcp notification: a request with no id gets no reply") {
        try withServer { server in
            let line = #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
            try expect(server.handle(line: line) == nil, "no reply to a notification")
        }
    },

    Check(name: "mcp errors: an unknown method returns -32601") {
        try withServer { server in
            let reply = try call(server, ["jsonrpc": "2.0", "id": 3, "method": "nope"])
            let error = reply["error"] as? [String: Any]
            try expectEqual(error?["code"] as? Int, -32601, "error code")
        }
    },

    Check(name: "mcp errors: invalid JSON returns a parse error") {
        try withServer { server in
            guard let reply = server.handle(line: "{not json"),
                  let parsed = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] else {
                throw CheckFailure(message: "expected a JSON error reply")
            }
            let error = parsed["error"] as? [String: Any]
            try expectEqual(error?["code"] as? Int, -32700, "error code")
        }
    },

    Check(name: "mcp tools: a note sent by one seat is read by another and updates receipts") {
        try withTemporaryMailbox { mailbox in
            let sender = MCPServer(mailbox: mailbox, seat: "owner")
            let receiver = MCPServer(mailbox: mailbox, seat: "codex")

            let sent = try call(sender, toolCall("send_message", ["to": "codex", "text": "ping"], id: 4))
            try expectEqual(try resultObject(sent)["isError"] as? Bool, false, "send succeeded")

            let text = try toolText(try call(receiver, toolCall("read_messages", [:], id: 5)))
            try expect(text.contains("From owner"), "the sender is shown")
            try expect(text.contains("ping"), "the text is shown")

            let logged = try {
                guard let first = mailbox.timeline().first else {
                    throw CheckFailure(message: "expected note in timeline")
                }
                return first
            }()
            try expect(mailbox.deliveryReport(for: logged).isFullyDelivered, "receipt marked delivered")
        }
    },

    Check(name: "mcp tools: set_status updates active presence and team_status surfaces it") {
        try withTemporaryMailbox { mailbox in
            let codex = MCPServer(mailbox: mailbox, seat: "codex")
            let claude = MCPServer(mailbox: mailbox, seat: "claude")
            // Lumo is set up (it is pull-only, so it never checks in by itself here).
            try mailbox.updateSeatState(for: "lumo", presence: .idle)

            _ = try call(codex, toolCall("set_status", ["text": "drafting sprint-plan.md"], id: 10))
            try expectEqual(mailbox.seatState(for: "codex").presence, .active, "codex active")

            let summary = try toolText(try call(claude, toolCall("team_status", [:], id: 11)))
            try expect(summary.contains("codex: active"), "team_status shows codex active")
            try expect(summary.contains("drafting sprint-plan.md"), "team_status shows status text")
            try expect(summary.contains("lumo: idle [Pull MCP]"), "team_status surfaces pull-only capability")
            try expect(!summary.contains("devin"), "team_status leaves out seats that are not set up")

            // Clearing status returns seat to idle.
            _ = try call(codex, toolCall("set_status", ["text": ""], id: 12))
            try expectEqual(mailbox.seatState(for: "codex").presence, .idle, "codex returned to idle")
        }
    },

    Check(name: "mcp tools: team_status says so when no agent has checked in") {
        try withTemporaryMailbox { mailbox in
            let server = MCPServer(mailbox: mailbox, seat: "owner")
            let text = try toolText(try call(server, toolCall("team_status", [:], id: 13)))
            try expectEqual(text, "No agents have checked in yet.", "empty team message")
        }
    },

    Check(name: "mcp tools: read_messages says so when nothing is waiting") {
        try withServer { server in
            let text = try toolText(try call(server, toolCall("read_messages", [:], id: 6)))
            try expectEqual(text, "No notes waiting.", "empty inbox message")
        }
    },

    Check(name: "mcp tools: send_message without text is a tool error, not a protocol error") {
        try withServer { server in
            let reply = try call(server, toolCall("send_message", ["to": "grok"], id: 7))
            try expectEqual(try resultObject(reply)["isError"] as? Bool, true, "tool error flag")
        }
    },

    Check(name: "mcp tools: an unknown tool name is a tool error") {
        try withServer { server in
            let reply = try call(server, toolCall("launch_rockets", [:], id: 8))
            try expectEqual(try resultObject(reply)["isError"] as? Bool, true, "tool error flag")
        }
    },
]

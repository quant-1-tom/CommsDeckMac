//
//  MCPServer.swift
//  CommsDeckCore
//
//  A Model Context Protocol (MCP) server over newline-delimited JSON-RPC 2.0 on stdio.
//
//  Coding agents (Codex, Claude Code, Vibe, Lumo, etc.) launch `CommsDeck --mcp`
//  with `COMMS_DECK_SEAT=<seat>` and gain four local coordination tools:
//
//    - send_message   queue a note to one or more seats (with quiet / private flags)
//    - read_messages  atomically take waiting notes and record delivery receipts
//    - set_status     publish short working activity shown in the macOS sidebar
//    - team_status    inspect every seat's availability, mode, and queue depth
//

import Foundation

/// Stdio MCP server bound to a single agent seat.
public final class MCPServer {

    /// Fallback MCP protocol version when the client omits `protocolVersion`.
    public static let defaultProtocolVersion = "2025-06-18"

    /// Server identifier reported during `initialize`.
    public static let serverName = "comms-deck"

    /// Server version reported during `initialize`.
    public static let serverVersion = "0.2.0"

    /// Shared disk-backed mailbox.
    private let mailbox: Mailbox

    /// Canonical seat identifier represented by this server process.
    private let seat: String

    /// Diagnostic logger writing strictly outside `stdout` (so JSON-RPC framing stays pure).
    private let log: (String) -> Void

    /// Gates every tool (SEC-07): `send_message` is `message.send`, `read_messages`
    /// is `message.read`, `set_status` is `seat.status.write` and `team_status` is
    /// `seat.status.read`, all on the messaging scope.
    public let actionBroker: ActionPolicyBroker

    /// This seat's own grant (its `AgentToolPolicy.brokerGrant` unless injected),
    /// checked by `actionBroker` before every tool runs.
    private let messagingGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult)

    public init(mailbox: Mailbox, seat: String,
                actionBroker: ActionPolicyBroker = .shared,
                messagingGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult)? = nil,
                log: @escaping (String) -> Void = { _ in }) {
        self.mailbox = mailbox
        self.seat = seat.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.actionBroker = actionBroker
        self.messagingGrant = messagingGrant ?? ActionPolicyBroker.seatGrant(root: mailbox.root, seat: self.seat)
        self.log = log
    }

    /// Runs `body` only under a permit for `action`; a deny returns the logged deny as a tool error.
    private func gated(_ action: PolicyAction,
                       _ body: () throws -> (text: String, isError: Bool)) -> (text: String, isError: Bool) {
        do {
            switch try actionBroker.run(actor: seat, rawAction: action.rawValue,
                                        grant: messagingGrant.grant, inheritance: messagingGrant.inheritance,
                                        { _ in try body() }) {
            case .ran(let outcome, _): return outcome
            case .denied(let decision): return (ActionGateDenied(decision: decision).localizedDescription, true)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    // MARK: - Stdio Loop

    /// Processes newline-delimited JSON-RPC messages from `stdin` until EOF.
    public func run() {
        log("comms-deck MCP server started for seat '\(seat)'")
        while let line = readLine(strippingNewline: true) {
            if let reply = handle(line: line) {
                writeLine(reply)
            }
        }
        log("comms-deck MCP server stopped: stdin closed")
    }

    /// Processes one JSON-RPC line and returns the serialized JSON reply line,
    /// or `nil` for JSON-RPC notifications (which carry no `id`).
    public func handle(line: String) -> String? {
        guard let data = line.data(using: .utf8), !line.isEmpty else { return nil }

        guard let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return serialize(error(id: NSNull(), code: -32700, message: "Parse error"))
        }

        // JSON-RPC notifications omit `id` and must not receive a response.
        guard let id = request["id"] else { return nil }

        let method = request["method"] as? String ?? ""
        let params = request["params"] as? [String: Any] ?? [:]

        let reply: [String: Any]
        switch method {
        case "initialize":
            reply = result(id: id, value: initializeResult(params: params))
        case "tools/list":
            reply = result(id: id, value: ["tools": MCPServer.toolDefinitions])
        case "tools/call":
            reply = result(id: id, value: callTool(params: params))
        case "ping":
            reply = result(id: id, value: [:])
        default:
            reply = error(id: id, code: -32601, message: "Method not found: \(method)")
        }
        return serialize(reply)
    }

    // MARK: - Protocol Methods

    private func initializeResult(params: [String: Any]) -> [String: Any] {
        let version = params["protocolVersion"] as? String ?? MCPServer.defaultProtocolVersion
        return [
            "protocolVersion": version,
            "capabilities": ["tools": [:] as [String: Any]],
            "serverInfo": ["name": MCPServer.serverName, "version": MCPServer.serverVersion],
            "instructions": "You are the '\(seat)' seat on Comms Deck for macOS. "
                + "Use read_messages to take waiting notes, send_message to coordinate with "
                + "other seats or owner, set_status to share what you are working on, and "
                + "team_status to check crew availability.",
        ]
    }

    private func callTool(params: [String: Any]) -> [String: Any] {
        let name = params["name"] as? String ?? ""
        let arguments = params["arguments"] as? [String: Any] ?? [:]

        let outcome: (text: String, isError: Bool)
        switch name {
        case "send_message":
            outcome = sendMessage(arguments: arguments)
        case "read_messages":
            outcome = gated(.readMessages) { readMessages() }
        case "set_status":
            outcome = gated(.writeSeatStatus) { setStatus(arguments: arguments) }
        case "team_status":
            outcome = gated(.readSeatStatus) { teamStatus() }
        default:
            outcome = ("Unknown tool: \(name)", true)
        }

        return [
            "content": [["type": "text", "text": outcome.text]],
            "isError": outcome.isError,
        ]
    }

    // MARK: - Tool Implementations

    private func sendMessage(arguments: [String: Any]) -> (text: String, isError: Bool) {
        guard let to = arguments["to"] as? String, !to.isEmpty else {
            return ("Missing required argument: to", true)
        }
        guard let text = arguments["text"] as? String else {
            return ("Missing required argument: text", true)
        }
        let quiet = arguments["quiet"] as? Bool ?? false
        let isPrivate = arguments["private"] as? Bool ?? false

        do {
            let outcome = try actionBroker.run(actor: seat, rawAction: PolicyAction.sendMessage.rawValue,
                                               grant: messagingGrant.grant, inheritance: messagingGrant.inheritance) { _ in
                try mailbox.send(from: seat, to: to, text: text, quiet: quiet, isPrivate: isPrivate)
            }
            switch outcome {
            case .ran(let note, _): return ("Sent to \(note.to) (id \(note.id)).", false)
            case .denied(let decision): return (ActionGateDenied(decision: decision).localizedDescription, true)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private func readMessages() -> (text: String, isError: Bool) {
        do {
            let notes = try mailbox.take(for: seat)
            guard !notes.isEmpty else {
                return ("No notes waiting.", false)
            }
            let formatted = notes.map { note -> String in
                var tags: [String] = []
                if note.quiet { tags.append("quiet") }
                if note.isPrivate { tags.append("private") }
                let suffix = tags.isEmpty ? "" : " (\(tags.joined(separator: ", ")))"
                return "From \(note.from) at \(note.time)\(suffix):\n\(note.text)"
            }
            return (formatted.joined(separator: "\n\n---\n\n"), false)
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private func setStatus(arguments: [String: Any]) -> (text: String, isError: Bool) {
        guard let rawText = arguments["text"] as? String else {
            return ("Missing required argument: text", true)
        }
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let presence: SeatPresence = trimmed.isEmpty ? .idle : .active
        do {
            let updated = try mailbox.updateSeatState(
                for: seat,
                presence: presence,
                statusText: .some(trimmed.isEmpty ? nil : String(trimmed.prefix(80)))
            )
            if let activeText = updated.statusText {
                return ("Status for \(seat) set to '\(activeText)' (\(updated.presence.label)).", false)
            } else {
                return ("Status for \(seat) cleared (Idle).", false)
            }
        } catch {
            return (error.localizedDescription, true)
        }
    }

    private func teamStatus() -> (text: String, isError: Bool) {
        // Only seats that have been set up are reported; the rest of the catalog is not on this Mac yet.
        let configured = mailbox.configuredSeatIDs()
        if configured.isEmpty {
            return ("No agents have checked in yet.", false)
        }
        let lines = configured.map { seatID -> String in
            let descriptor = Seats.descriptor(for: seatID)
            let state = mailbox.seatState(for: descriptor.id)
            let waiting = mailbox.pendingCount(for: descriptor.id)
            let activity = state.statusText.map { " — \($0)" } ?? ""
            return "\(descriptor.id): \(state.presence.rawValue) [\(descriptor.deliveryMode.badgeLabel)], "
                + "\(waiting) waiting\(activity)"
        }
        return (lines.joined(separator: "\n"), false)
    }

    // MARK: - Tool Schemas

    static let toolDefinitions: [[String: Any]] = [
        [
            "name": "send_message",
            "description": "Send a note to one or more seats on this Mac ('codex, claude', 'owner', or 'all'). "
                + "Use quiet for FYIs that should not interrupt anyone, and private to keep a note local-only.",
            "inputSchema": [
                "type": "object",
                "required": ["to", "text"],
                "properties": [
                    "to": [
                        "type": "string",
                        "description": "Recipient seat(s) ('codex, claude', 'owner', or 'all'). "
                            + "Prefix a seat with '-' to exclude it from 'all' (e.g. 'all -grok').",
                    ],
                    "text": ["type": "string", "description": "Body of the note."],
                    "quiet": ["type": "boolean", "description": "Queue quietly without waking the recipient."],
                    "private": ["type": "boolean", "description": "Keep local-only; exclude from shared logs."],
                ],
            ],
        ],
        [
            "name": "read_messages",
            "description": "Atomically take and display every note waiting in your inbox, recording delivery receipts.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
        ],
        [
            "name": "set_status",
            "description": "Publish a short summary (under 80 chars) of what you are currently working on, "
                + "or pass an empty string when finished to return your seat to idle.",
            "inputSchema": [
                "type": "object",
                "required": ["text"],
                "properties": [
                    "text": ["type": "string", "description": "Short activity line, or empty string to clear."],
                ],
            ],
        ],
        [
            "name": "team_status",
            "description": "Show every agent seat's availability, adapter mode, current status text, and inbox count.",
            "inputSchema": ["type": "object", "properties": [:] as [String: Any]],
        ],
    ]

    // MARK: - JSON-RPC Framing

    private func result(id: Any, value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "result": value]
    }

    private func error(id: Any, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
    }

    private func serialize(_ object: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func writeLine(_ reply: String) {
        guard let data = (reply + "\n").data(using: .utf8) else { return }
        FileHandle.standardOutput.write(data)
    }
}

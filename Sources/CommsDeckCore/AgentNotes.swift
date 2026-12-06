//
//  AgentNotes.swift
//  CommsDeckCore
//
//  An agent's reply always goes back to whoever wrote the note. The agent can also
//  write to someone else by ending the reply with a block:
//
//      [[to: codex]]
//      the note
//
//  The block is removed before the reply is posted, and sent as its own note.
//  The ask (hop 1) and the answer (hop 2) wake the other agent. A further note
//  between agents waits quietly, so two agents cannot keep waking each other.
//

import Foundation

/// One note pulled out of a reply, addressed to a single seat.
public struct AddressedNote: Equatable, Sendable {
    public var recipient: String
    public var text: String
    public var isQuiet: Bool

    public init(recipient: String, text: String, isQuiet: Bool) {
        self.recipient = recipient
        self.text = text
        self.isQuiet = isQuiet
    }
}

/// What to post after one reply: the answer to the sender, plus any notes to other seats.
public struct AgentReplyPlan: Equatable, Sendable {
    public var reply: String
    public var replyIsQuiet: Bool
    public var hops: Int
    public var notes: [AddressedNote]

    public init(reply: String, replyIsQuiet: Bool, hops: Int, notes: [AddressedNote]) {
        self.reply = reply
        self.replyIsQuiet = replyIsQuiet
        self.hops = hops
        self.notes = notes
    }

    /// Cuts each body so one runaway answer cannot flood the feed. The wording matches the dispatchers.
    public func truncated(to limit: Int) -> AgentReplyPlan {
        func cut(_ text: String) -> String {
            guard text.count > limit else { return text }
            return String(text.prefix(limit)) + "\n\n[Reply cut: it was longer than \(limit) characters.]"
        }
        return AgentReplyPlan(
            reply: cut(reply),
            replyIsQuiet: replyIsQuiet,
            hops: hops,
            notes: notes.map { AddressedNote(recipient: $0.recipient, text: cut($0.text), isQuiet: $0.isQuiet) }
        )
    }
}

public enum AgentNotes {

    /// An agent is woken for the ask and the answer. The next handoff waits.
    public static let lastWakingHop = 2

    private static let tagPattern = #"\[\[\s*to\s*:\s*([A-Za-z0-9_-]+)\s*\]\]"#

    /// Hop count on the live note being answered. FYI notes do not count. A missing note is 0.
    public static func incomingHops(in notes: [Note], excluding seat: String) -> Int {
        notes.last(where: { !$0.quiet && $0.from != seat })?.hops ?? 0
    }

    /// The owner is always woken. Another agent is woken through hop 2.
    public static func wakes(hops: Int, recipient: String) -> Bool {
        if recipient == Seats.owner { return true }
        return hops <= lastWakingHop
    }

    /// Splits a reply into the part that goes back to `replyTarget` and notes for other seats.
    ///
    /// A block addressed to the sender, or to the person already getting the reply, is folded
    /// back into the reply so the words are not dropped. An unknown seat is left in the reply,
    /// tag and all, so the miss stays visible.
    public static func plan(text: String, sender: String, replyTarget: String, incomingHops: Int) -> AgentReplyPlan {
        let hops = incomingHops + 1
        let senderID = sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let targetID = replyTarget.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let split = splitBlocks(in: text)
        var replyParts: [String] = []
        if !split.reply.isEmpty { replyParts.append(split.reply) }
        var notes: [AddressedNote] = []
        for block in split.blocks {
            let seat = block.recipient.lowercased()
            let body = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            if Seats.known.contains(seat), seat != senderID, seat != targetID {
                notes.append(AddressedNote(
                    recipient: seat,
                    text: body,
                    isQuiet: !wakes(hops: hops, recipient: seat)
                ))
            } else if Seats.known.contains(seat) {
                replyParts.append(body)
            } else {
                replyParts.append("[[to: \(block.recipient)]]\n\(body)")
            }
        }
        let reply = replyParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentReplyPlan(
            reply: reply,
            replyIsQuiet: !wakes(hops: hops, recipient: targetID),
            hops: hops,
            notes: notes
        )
    }

    /// Removes the `[[to:]]` markers but keeps every word, including text and tags after them.
    static func removingAddressedNotes(_ text: String) -> String {
        let split = splitBlocks(in: text)
        return ([split.reply] + split.blocks.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) })
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }

    private static func splitBlocks(in text: String) -> (reply: String, blocks: [(recipient: String, text: String)]) {
        guard let regex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        // Only a tag at the start of a line and outside ``` blocks counts, so a tag quoted in a
        // sentence or a code sample is never sent.
        _ = whole
        let matches = Subagents.tagMatches(regex, in: text)
        guard let first = matches.first else {
            return (text.trimmingCharacters(in: .whitespacesAndNewlines), [])
        }
        var blocks: [(recipient: String, text: String)] = []
        let reply = ns.substring(with: NSRange(location: 0, length: first.range.location))
        for (index, match) in matches.enumerated() {
            let nameRange = match.range(at: 1)
            guard nameRange.location != NSNotFound else { continue }
            let name = ns.substring(with: nameRange)
            let bodyStart = match.range.location + match.range.length
            let bodyEnd = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: bodyStart, length: max(0, bodyEnd - bodyStart)))
            blocks.append((name, body))
        }
        return (reply.trimmingCharacters(in: .whitespacesAndNewlines), blocks)
    }
}

/// Posts a planned reply and its notes. The reply is first, then each note, in order.
/// Every post is gated by the action policy broker (SEC-07).
public enum AgentReplyPoster {

    public struct Posted: Equatable, Sendable {
        public var reply: Note?
        public var notes: [Note]
        /// The broker permit for each message that was posted, in posting order.
        public var permits: [ActionExecutionPermit] = []
        /// The logged deny for each message the broker refused; those were not posted.
        public var denials: [ActionBrokerDecision] = []

        /// Where to keep the turn's reasoning: the reply, or the first note if the reply was empty.
        public var traceNoteID: String? { reply?.id ?? notes.first?.id }
    }

    /// Posts a planned reply and its notes. The reply is `message.reply` on the
    /// reply-only baseline `replyGrant`; each addressed note is `message.send` on the
    /// seat's own `grant` (its `AgentToolPolicy.brokerGrant`, read from `mailbox.root`
    /// when omitted). Each runs through `broker` first and a denied one is not sent. If
    /// nothing was posted because of a deny, throws `ActionGateDenied`.
    public static func post(
        _ plan: AgentReplyPlan,
        from seat: String,
        replyTarget: String,
        mailbox: Mailbox,
        broker: ActionPolicyBroker = .shared,
        grant seatGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult)? = nil,
        replyGrant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult) = ActionPolicyBroker.seatReplyGrant
    ) throws -> Posted {
        let grant = seatGrant ?? ActionPolicyBroker.seatGrant(root: mailbox.root, seat: seat)
        var posted = Posted(reply: nil, notes: [])
        if !plan.reply.isEmpty {
            switch try broker.run(actor: seat, rawAction: PolicyAction.replyToNote.rawValue,
                                  grant: replyGrant.grant, inheritance: replyGrant.inheritance, { _ in
                try mailbox.send(from: seat, to: replyTarget, text: plan.reply,
                                 quiet: plan.replyIsQuiet, hops: plan.hops)
            }) {
            case .ran(let note, let permit): posted.reply = note; posted.permits.append(permit)
            case .denied(let decision): posted.denials.append(decision)
            }
        }
        for note in plan.notes {
            switch try broker.run(actor: seat, rawAction: PolicyAction.sendMessage.rawValue,
                                  grant: grant.grant, inheritance: grant.inheritance, { _ in
                try mailbox.send(from: seat, to: note.recipient, text: note.text,
                                 quiet: note.isQuiet, hops: plan.hops)
            }) {
            case .ran(let sent, let permit): posted.notes.append(sent); posted.permits.append(permit)
            case .denied(let decision): posted.denials.append(decision)
            }
        }
        if posted.reply == nil && posted.notes.isEmpty {
            if let deny = posted.denials.first { throw ActionGateDenied(decision: deny) }
            throw MailboxError.emptyNote
        }
        return posted
    }

    /// Posts the Pilot's answer to the owner in the shared conversation, as
    /// `message.reply` through `broker`. A deny sends nothing and throws `ActionGateDenied`.
    public static func postPilotReply(
        _ text: String,
        from seat: String,
        mailbox: Mailbox,
        broker: ActionPolicyBroker = .shared,
        grant: (grant: PolicyGrant, inheritance: PolicyInheritanceResult) = ActionPolicyBroker.seatReplyGrant
    ) throws -> (note: Note, permit: ActionExecutionPermit) {
        switch try broker.run(actor: seat, rawAction: PolicyAction.replyToNote.rawValue,
                              grant: grant.grant, inheritance: grant.inheritance, { _ in
            try mailbox.send(from: seat, to: Seats.owner, via: Seats.pilot, text: text)
        }) {
        case .ran(let note, let permit): return (note, permit)
        case .denied(let decision): throw ActionGateDenied(decision: decision)
        }
    }
}

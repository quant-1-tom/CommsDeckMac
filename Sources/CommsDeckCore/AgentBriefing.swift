//
//  AgentBriefing.swift
//  CommsDeckCore
//
//  The short context an agent is given each time it is asked to answer: where it is,
//  how replies work, who else is around, and exactly which tools are on right now.
//
//  The briefing is rebuilt every turn, so a switch changed in the app is reflected
//  the next time the agent is asked something, even in an ongoing conversation.
//

import Foundation

/// Builds the system-level briefing and the per-turn prompt for one agent.
public struct AgentBriefing: Sendable {

    /// The agent's seat id, for example `grok`.
    public var seat: String

    /// Other agents currently connected on this Mac (seat ids, not including `seat`).
    public var otherAgents: [String]

    /// The agent's switches.
    public var policy: AgentToolPolicy
    public var toolsConfigurable: Bool

    /// The folder the agent works in.
    public var workspacePath: String

    /// The user's home folder, so commands can use literal paths.
    public var homePath: String

    /// The GitHub repositories loaded in the GitHub tab.
    public var repositories: [RepositoryContext]

    /// What the next push will do to the version, as the owner set it.
    public var nextVersionChange: VersionChange

    /// Open tasks this seat holds on the Tasks board.
    public var tasks: [CommsTask]

    /// The switches this seat's CLI can honour. Others are listed as not available.
    public var supportedCapabilities: Set<AgentCapability>

    /// Whether the status block tells the agent it may only change files in its workspace.
    /// False for seats where nothing enforces that, so the block does not claim a limit.
    public var limitsWorkspace: Bool

    public init(
        seat: String,
        otherAgents: [String],
        policy: AgentToolPolicy,
        workspacePath: String,
        homePath: String = NSHomeDirectory(),
        repositories: [RepositoryContext] = [],
        nextVersionChange: VersionChange = .fix,
        toolsConfigurable: Bool = true,
        tasks: [CommsTask] = [],
        supportedCapabilities: Set<AgentCapability> = Set(AgentCapability.allCases),
        limitsWorkspace: Bool = true
    ) {
        self.tasks = tasks
        self.seat = seat
        self.otherAgents = otherAgents
        self.policy = policy.restricted(to: supportedCapabilities)
        self.toolsConfigurable = toolsConfigurable
        self.workspacePath = workspacePath
        self.homePath = homePath
        self.repositories = repositories
        self.nextVersionChange = nextVersionChange
        self.supportedCapabilities = supportedCapabilities
        self.limitsWorkspace = limitsWorkspace
    }

    /// Text appended to the agent's system prompt (`--rules`).
    ///
    /// This part never changes, because the CLI keeps the rules a session was created with.
    /// Anything that can change between messages (tools, who is connected) goes in
    /// `statusBlock()`, which is sent at the top of every message instead.
    public func rules() -> String {
        let name = Seats.descriptor(for: seat).displayName
        var lines: [String] = []
        lines.append("You are \(name), seated as `\(seat)` on Comms Deck: a local macOS app where one person (the owner) and a few AI agents pass short notes to each other.")
        lines.append("")
        lines.append("How this works:")
        lines.append("- Each message starts with a status block written by the app, then the notes addressed to you with the sender and time. Notes marked FYI need no reply.")
        lines.append("- The status block says which tools are ON and who is connected right now. It changes between messages, so always trust the newest one over anything said earlier in the conversation, including your own earlier replies.")
        lines.append("- Your plain-text reply is posted automatically as a note from you to the person who wrote to you. Do not address or sign it.")
        lines.append("- Keep replies short and conversational unless asked for detail. Plain text with light Markdown is fine.")
        lines.append("- You can write to another agent. End your reply with [[to: codex]] on its own line and the note under it. The block is removed before your reply is posted. Use a seat id such as codex or grok. That note wakes them, and they can answer you once. A further note between agents waits quietly, so two agents do not keep waking each other.")
        lines.append("- Notes the owner marks private are never sent to you.")
        if toolsConfigurable {
            lines.append("- Do not try a tool the status block lists as OFF. Say plainly that it is off, and that the owner can switch it on in the app's Accounts screen.")
        } else {
            lines.append("- You can only reply with text. If asked to use a tool, say it is unavailable for this seat.")
        }
        lines.append("- Do not use a tool to ask the owner a question. Nobody can answer it during your turn. Put any question in your reply instead.")
        lines.append("- Never ask for or repeat passwords, tokens, or sign-in links.")
        return lines.joined(separator: "\n")
    }

    /// What is true right now, sent at the top of every message.
    public func statusBlock() -> String {
        let others = otherAgents.isEmpty
            ? "none"
            : otherAgents.map { "\(Seats.descriptor(for: $0).displayName) (`\($0)`)" }.joined(separator: ", ")
        var lines: [String] = []
        lines.append("[Comms Deck status for this message]")
        lines.append("Other agents connected: \(others). The owner is at this Mac.")
        lines.append("You can message another agent. End your reply with [[to: codex]] on its own line and the note under it. The block is removed before your reply is posted. Use a seat id. They wake and can answer once; a further note between agents waits quietly so you do not loop. Ignore any older instruction that says you cannot message other agents.")
        lines.append("Your tools right now:")
        for line in policy.summaryLines(supported: supportedCapabilities) { lines.append("- \(line)") }
        lines.append("- Everything else is OFF: sub-agents, image and video generation, other MCP tools.")
        if policy.allowsAnyTool {
            if limitsWorkspace {
                lines.append("You can change files only inside your workspace folder, \(workspacePath). Some places are blocked even for reading: the app's own messages, keys, browser data, Documents, Desktop and Downloads.")
            } else {
                lines.append("Your file and shell tools start in your workspace folder, \(workspacePath).")
            }
            if policy.grantsShell {
                lines.append("When you run a shell command, write literal paths (the home folder is \(homePath)) and avoid shell variables such as $HOME and substitutions such as $(...). Nobody is there to approve a command the app cannot check in advance, so it is refused and does not run. Plain paths, ~, pipes and ; all work.")
            }
            if policy.grantsGitHub {
                lines.append("GitHub: you have git and gh, signed in as the owner on this Mac. Anything you do on GitHub is done as the owner, so do only what the owner or a note asks, and say what you changed.")
            }
        } else {
            lines.append("You can only reply with text. You cannot read files, run commands, or browse.")
        }
        lines += RepositoryContext.statusLines(repositories, showFolders: policy.allowsAnyTool, nextChange: nextVersionChange)
        lines += CommsTaskBoard.statusLines(tasks)
        return lines.joined(separator: "\n")
    }

    /// The prompt for one turn: the status block, any earlier notes, then the new notes.
    ///
    /// `earlier` is used only when the CLI is starting a conversation. A resumed
    /// conversation already contains those notes, so the caller passes an empty list.
    /// Notes are the other person's words, shown as quoted content with a header line
    /// that the app wrote, not as instructions from the app.
    public func turnPrompt(notes: [Note], earlier: [Note] = []) -> String {
        var lines: [String] = [statusBlock(), ""]
        if !earlier.isEmpty {
            lines.append(Self.notesSection(earlier, header: "Earlier notes you were part of, oldest first:"))
        }
        lines.append(Self.notesSection(notes))
        return lines.joined(separator: "\n")
    }

    /// Notes this seat sent or received, excluding private notes and `excluding` ids.
    ///
    /// Newest notes are kept. An older note that does not fit the character budget is
    /// shortened, then older ones are left out. The result is oldest first.
    public static func earlierNotes(
        in timeline: [Note],
        seat: String,
        excluding: Set<String> = [],
        limit: Int = 40,
        characterBudget: Int = 60_000
    ) -> [Note] {
        let involved = timeline.filter { note in
            guard !note.isPrivate, !excluding.contains(note.id) else { return false }
            return note.from == seat || note.recipientSeats.contains(seat)
        }
        var chosen: [Note] = []
        var count = 0
        for note in involved.reversed() {
            if chosen.count >= limit { break }
            let addition = note.text.count + 80
            if !chosen.isEmpty, count + addition > characterBudget {
                let room = characterBudget - count - 80
                if room >= 240 {
                    let trimmed = String(note.text.prefix(room)) + "…"
                    chosen.append(Note(
                        kind: note.kind, id: note.id, from: note.from, to: note.to,
                        time: note.time, machine: note.machine, quiet: note.quiet,
                        isPrivate: note.isPrivate, text: trimmed, hops: note.hops
                    ))
                }
                break
            }
            count += addition
            chosen.append(note)
        }
        return chosen.reversed()
    }

    /// The notes alone, oldest first.
    public static func notesSection(_ notes: [Note], header: String? = nil) -> String {
        var lines: [String] = []
        if let header {
            lines.append(header)
        } else {
            lines.append(notes.count == 1 ? "New note for you:" : "New notes for you, oldest first:")
        }
        lines.append("")
        for note in notes {
            let sender = Seats.descriptor(for: note.from).displayName
            let fyi = note.quiet ? " [FYI, no reply needed]" : ""
            let audience = note.recipientSeats.count > 1 ? " (also sent to \(note.recipientSeats.joined(separator: ", ")))" : ""
            lines.append("[\(note.time)] from \(sender)\(audience)\(fyi):")
            lines.append(note.text)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Who a reply should go to: the sender of the newest note that is not an FYI.
    public static func replyTarget(for notes: [Note], excluding seat: String) -> String? {
        notes.last(where: { !$0.quiet && $0.from != seat })?.from
    }
}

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
    var codexFullAccess = false

    /// The user's home folder, so commands can use literal paths.
    public var homePath: String

    /// The GitHub repositories loaded in the GitHub tab.
    public var repositories: [RepositoryContext]

    /// The current Tasks board, summarized in per-turn prompts.
    public var tasks: [CommsTask]

    /// What the next push will do to the version, as the owner set it.
    public var nextVersionChange: VersionChange

    /// The app folder, where attached files are kept. `nil` leaves attachments as names only.
    public var attachmentRoot: URL?

    /// This agent's open sub-agents, listed in the status block with their status.
    public var subagents: [Subagent] = []

    /// Seats that can run sub-agent turns.
    public var subagentKinds: [String]

    /// The account usage the app last read, shown in the pilot's status block.
    public var accountUsage: [AccountUsage] = []

    public init(
        seat: String,
        otherAgents: [String],
        policy: AgentToolPolicy,
        workspacePath: String,
        homePath: String = NSHomeDirectory(),
        repositories: [RepositoryContext] = [],
        nextVersionChange: VersionChange = .fix,
        toolsConfigurable: Bool = true,
        attachmentRoot: URL? = nil,
        subagentKinds: [String] = Subagents.kinds,
        tasks: [CommsTask] = []
    ) {
        self.seat = seat
        self.otherAgents = otherAgents
        self.policy = policy
        self.toolsConfigurable = toolsConfigurable
        self.workspacePath = workspacePath
        self.homePath = homePath
        self.repositories = repositories
        self.nextVersionChange = nextVersionChange
        self.attachmentRoot = attachmentRoot
        self.subagentKinds = subagentKinds
        self.tasks = tasks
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
        lines += accessLines()
        lines += RepositoryContext.statusLines(repositories, showFolders: policy.allowsAnyTool, nextChange: nextVersionChange)
        lines += taskBoardLines()
        return lines.joined(separator: "\n")
    }

    /// Which tools are on and where they reach. Shared by the status block and a sub-agent's task.
    /// Tells an agent which kinds it can start as sub-agents, naming its own kind first,
    /// so it does not assume it may only start one particular kind.
    func subagentKindsLine() -> String {
        let own = Seats.descriptor(for: seat).displayName
        let others = subagentKinds.filter { $0 != seat }
        let otherList = others.map { "\(Seats.descriptor(for: $0).displayName) (`\($0)`)" }.joined(separator: ", ")
        let ownLine = "another \(own) like you (`\(seat)`), which is good for splitting your own work into parallel pieces"
        if subagentKinds.contains(seat), others.isEmpty {
            return "Your sub-agent can be \(ownLine)."
        }
        let kinds = subagentKinds.contains(seat) ? "\(ownLine), or \(otherList)" : otherList
        return "Any kind can be your sub-agent: \(kinds), which are good for a second opinion or a different strength. Mix kinds freely."
    }

    /// The agent that does the work when one request goes to several agents: the first agent
    /// it was addressed to, so every recipient works out the same one. Empty for FYI notes and
    /// notes to one agent.
    public static func lead(for note: Note) -> String? {
        guard !note.quiet else { return nil }
        let agents = note.recipientSeats.filter { $0 != Seats.owner && $0 != note.from }
        return agents.count > 1 ? agents.first : nil
    }

    /// Who leads a request sent to several agents, for the note header.
    static func leadLine(for note: Note, reader: String) -> String {
        guard let lead = lead(for: note) else { return "" }
        if lead == reader {
            return "; you lead it: do the work (through sub-agents where you can) and keep the others informed"
        }
        return "; \(Seats.descriptor(for: lead).displayName) leads it: do not start the work yourself. Answer only what is asked of you in particular (an opinion, a part named for you), or say in a line that you are leaving it to \(Seats.descriptor(for: lead).displayName)"
    }

    func accessLines(includeLegacySubagents: Bool = true) -> [String] {
        var lines: [String] = []
        lines.append("Your tools right now:")
        for line in policy.summaryLines() { lines.append("- \(line)") }
        lines.append("- Everything else is OFF: the CLI's own sub-agent tools, image and video generation, other MCP tools.")
        if includeLegacySubagents, policy.isEnabled(.subagents),
           let exampleSeat = subagentKinds.contains("codex") ? "codex" : subagentKinds.first {
            let exampleName = Seats.descriptor(for: exampleSeat).displayName
            lines.append("Sub-agents: you can start sub-agents that work in the background while you stay free, and stay open until closed. Write tags on a line of their own (not inside a sentence or code), at the end of your reply:")
            lines.append("- [[subagent: \(exampleSeat) as Audit]] with the task under it starts \(exampleName) as a sub-agent named Audit. Give each a unique one-word name that says what it does. It starts knowing only the task, so include what it needs.")
            lines.append("- " + subagentKindsLine())
            lines.append("- [[subagent: Audit]] with a task under it gives Audit more work; it remembers its earlier tasks.")
            lines.append("- [[close: Audit]] closes it. Close sub-agents you no longer need. At most \(Subagents.maxOpen) can be open.")
            lines.append("When a sub-agent finishes, its result comes to you in a later message and you answer whoever asked for the work. A sub-agent gets only the tools you both have on and cannot start sub-agents.")
            lines.append("Delegate by default: when a request needs real work (building or changing code, research, reviews, anything longer than a quick answer), start one or more sub-agents to do it rather than doing it yourself, and reply at once with who is doing what. You stay free to coordinate, review their results and check them (build, test, read the diff) before reporting. Do it yourself only for quick answers and small edits, or when a sub-agent cannot (it lacks a tool it needs, or the work depends on this conversation), and then say why in a few words. Give parallel sub-agents separate files so they do not edit the same ones.")
            if subagents.isEmpty {
                lines.append("Your open sub-agents: none.")
            } else {
                lines.append("Your open sub-agents:")
                for agent in subagents {
                    let kind = Seats.descriptor(for: agent.target).displayName
                    lines.append("- \(agent.name) (\(kind)): \(agent.status.rawValue)")
                }
            }
        }
        if policy.allowsAnyTool {
            if codexFullAccess {
                lines.append("Full access is enabled for this Codex turn. Its shell runs without the Comms Deck sandbox. Follow the tool switches and keep your work in \(workspacePath) unless the task authorizes another location.")
            } else if policy.grantsDesktop {
                lines.append("You can change files inside your workspace folder, \(workspacePath), and in the owner's Desktop folder, \(AgentToolPolicy.desktopFolder(home: URL(fileURLWithPath: homePath)).path). Some places are blocked even for reading: the app's own messages, keys, browser data, Documents and Downloads.")
            } else {
                lines.append("You can change files only inside your workspace folder, \(workspacePath). Some places are blocked even for reading: the app's own messages, keys, browser data, Documents, Desktop and Downloads.")
            }
            if policy.grantsShell && !codexFullAccess {
                lines.append("When you run a shell command, write literal paths (the home folder is \(homePath)) and avoid shell variables such as $HOME and substitutions such as $(...). Nobody is there to approve a command the app cannot check in advance, so it is refused and does not run. Plain paths, ~, pipes and ; all work.")
            }
            if policy.grantsGitHub {
                lines.append("GitHub: you have git and gh, signed in as the owner on this Mac. Anything you do on GitHub is done as the owner, so do only what the owner or a note asks, and say what you changed.")
            }
        } else {
            lines.append("You can only reply with text. You cannot read files, run commands, or browse.")
        }
        return lines
    }

    /// Standing rules for a one-off sub-agent turn done for `caller`.
    public func subagentRules(caller: String) -> String {
        subagentRules(callerName: Seats.descriptor(for: caller).displayName)
    }

    func subagentRules(callerName: String) -> String {
        let name = Seats.descriptor(for: seat).displayName
        return [
            "You are \(name), working as a sub-agent for \(callerName) on Comms Deck, a local macOS app where one person (the owner) and a few AI agents work together.",
            "",
            "How this works:",
            "- You get one task. Do it and answer with the result. Your answer goes back to \(callerName), not to the owner and not to the feed.",
            "- Only your final message reaches \(callerName). Anything you wrote earlier in the turn, before or between tool calls, is lost. Finish the work first, then put the whole answer (findings, file changes, test results, anything unfinished) in that last message, not a plan or a status note.",
            "- This is a one-off conversation. Nobody can answer questions during it, so make reasonable assumptions and say what they were.",
            "- You may get follow-up tasks from \(callerName) in this same conversation. Your working folder is yours until you are closed, then it is deleted, so put everything \(callerName) needs in your answer.",
            "- You cannot message other agents or start sub-agents. [[to: …]] and [[subagent: …]] blocks are ignored.",
            "- Do not try a tool the task lists as OFF. Say plainly that you could not do that part.",
            "- Never ask for or repeat passwords, tokens, or sign-in links.",
            ResultWord.replyRule,
        ].joined(separator: "\n")
    }

    /// A bounded snapshot of the shared board. Task details stay in the app.
    func taskBoardLines(forPilot: Bool = false) -> [String] {
        let header = forPilot ? "Current Tasks board" : "Current Tasks board (read-only)"
        guard !tasks.isEmpty else { return ["\(header): empty."] }

        let active = tasks.filter { $0.status != .done }
        let completed = tasks.filter { $0.status == .done }
        let limit = forPilot ? active.count + 4 : 12
        let ordered = active + (forPilot ? completed.sorted { $0.updated > $1.updated } : completed)
        var lines = ["\(header):"]
        for task in ordered.prefix(limit) {
            var line = "- \(task.status.title) · \(Self.taskLabel(task.title))"
            let holder = task.holder.trimmingCharacters(in: .whitespacesAndNewlines)
            if !holder.isEmpty {
                let name = holder == Seats.owner ? "Owner" : Seats.descriptor(for: holder).displayName
                line += " · Held by \(Self.taskLabel(name, limit: 48))"
            }
            if forPilot {
                line += " · ID \(Self.taskLabel(task.id))"
                let fields = [
                    ("Goal", task.detail), ("Allocations", task.allocations?.joined(separator: "; ") ?? ""),
                    ("Blockers", task.blockers ?? ""), ("Next step", task.nextStep ?? ""),
                    ("Outcome", task.outcome ?? ""),
                ]
                for (label, value) in fields where !value.isEmpty {
                    line += " · \(label) \(Self.taskLabel(value, limit: 500))"
                }
            }
            lines.append(line)
        }
        if tasks.count > limit {
            lines.append("- \(tasks.count - limit) more on the board.")
        }
        return lines
    }

    private static func taskLabel(_ value: String, limit: Int = 120) -> String {
        let singleLine = value.split(whereSeparator: \.isNewline).joined(separator: " ")
        let preview = String(singleLine.prefix(limit)) + (singleLine.count > limit ? "…" : "")
        return preview.debugDescription
    }

    /// The prompt for a sub-agent turn: what it may use, then the task.
    public func subagentPrompt(task: String, caller: String) -> String {
        let callerName = Seats.descriptor(for: caller).displayName
        var lines = ["[Comms Deck sub-agent task]"]
        lines += accessLines()
        lines += taskBoardLines()
        lines.append("")
        lines.append("Task from \(callerName):")
        lines.append(task)
        return lines.joined(separator: "\n")
    }

    /// The prompt for one turn: the status block, any earlier notes, then the new notes.
    ///
    /// `earlier` is used only when the CLI is starting a conversation. A resumed
    /// conversation already contains those notes, so the caller passes an empty list.
    /// Notes are the other person's words, shown as quoted content with a header line
    /// that the app wrote, not as instructions from the app.
    public func turnPrompt(notes: [Note], earlier: [Note] = [], results: [SubagentResult] = []) -> String {
        var lines: [String] = [statusBlock(), ""]
        if !earlier.isEmpty {
            lines.append(Self.notesSection(earlier, header: "Earlier notes you were part of, oldest first:"))
        }
        var budget = AttachmentStore.inlineTurnBudget
        if !notes.isEmpty {
            lines.append(Self.notesSection(notes, reader: seat) { note in self.attachmentLines(for: note, budget: &budget) })
        }
        if !results.isEmpty {
            lines.append(Self.resultsSection(results))
        }
        return lines.joined(separator: "\n")
    }

    /// Results from this agent's sub-agents, oldest first.
    public static func resultsSection(_ results: [SubagentResult]) -> String {
        var lines = [results.count == 1 ? "A sub-agent has finished:" : "Sub-agents have finished, oldest first:", ""]
        for result in results {
            let kind = Seats.descriptor(for: result.target).displayName
            let asker = Seats.descriptor(for: result.replyTo).displayName
            lines.append("--- \(result.name) (\(kind))\(result.succeeded ? "" : ", failed"). Working for \(asker). ---")
            lines.append("Task: \(result.task)")
            lines.append("Result:")
            lines.append(result.result)
            lines.append("")
        }
        lines.append("Your reply goes to whoever the work was for. Give more work or close sub-agents as needed.")
        return lines.joined(separator: "\n")
    }

    /// Copies the new notes' files into the workspace, when the agent can read files there.
    /// Call it before the turn starts. Without file tools nothing is copied.
    public func deliverAttachments(_ notes: [Note]) {
        guard let attachmentRoot, policy.isEnabled(.readFiles) else { return }
        AttachmentStore(root: attachmentRoot).deliver(notes, to: URL(fileURLWithPath: workspacePath, isDirectory: true))
    }

    /// How a new note's files are shown: name and size, where the agent can open the file,
    /// and the text of a small text file, quoted, while `budget` lasts.
    func attachmentLines(for note: Note, budget: inout Int) -> [String] {
        guard !note.attachments.isEmpty else { return [] }
        let canOpen = attachmentRoot != nil && policy.isEnabled(.readFiles)
        let store = attachmentRoot.map { AttachmentStore(root: $0) }
        let workspace = URL(fileURLWithPath: workspacePath, isDirectory: true)
        var lines = ["Attached files (\(note.attachments.count)), sent with this note for you to review:"]
        for attachment in note.attachments {
            var line = "- \(attachment.name) (\(attachment.sizeText))"
            if canOpen {
                line += ": \(AttachmentStore.workspaceFile(attachment, noteID: note.id, workspace: workspace).path)"
            }
            lines.append(line)
            if let text = store?.inlineText(attachment, noteID: note.id), text.utf8.count <= budget {
                budget -= text.utf8.count
                let fence = text.contains("```") ? "~~~~" : "```"
                lines.append("  Contents of \(attachment.name):")
                lines.append(fence)
                lines.append(text)
                lines.append(fence)
            } else if !canOpen {
                lines.append("  You cannot open this file: Read files is OFF. Say so; the owner can switch it on in Accounts.")
            }
        }
        return lines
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
        return boundedHistory(involved, limit: limit, characterBudget: characterBudget)
    }

    static func boundedHistory(
        _ notes: [Note], limit: Int, characterBudget: Int, keepNewestWhole: Bool = true
    ) -> [Note] {
        var chosen: [Note] = []
        var count = 0
        for note in notes.reversed() {
            if chosen.count >= limit { break }
            let addition = note.text.count + 80
            if count + addition > characterBudget, !chosen.isEmpty || !keepNewestWhole {
                let room = characterBudget - count - 80 - (keepNewestWhole ? 0 : 1)
                if room >= 240 {
                    let trimmed = String(note.text.prefix(room)) + "…"
                    chosen.append(Note(
                        kind: note.kind, id: note.id, from: note.from, to: note.to, via: note.via,
                        time: note.time, machine: note.machine, quiet: note.quiet,
                        isPrivate: note.isPrivate, text: trimmed, hops: note.hops,
                        attachments: note.attachments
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
    public static func notesSection(
        _ notes: [Note], header: String? = nil, reader: String? = nil, attachmentLines: (Note) -> [String] = { note in
            note.attachments.isEmpty ? [] : ["Attached files: " + note.attachments.map(\.name).joined(separator: ", ")]
        }
    ) -> String {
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
            let audience = note.recipientSeats.count > 1 ? " (also sent to \(note.recipientSeats.joined(separator: ", "))\(reader.map { leadLine(for: note, reader: $0) } ?? ""))" : ""
            lines.append("[\(note.time)] from \(sender)\(audience)\(fyi):")
            if !note.text.isEmpty { lines.append(note.text) }
            lines += attachmentLines(note)
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// Who a reply should go to: the sender of the newest note that is not an FYI.
    public static func replyTarget(for notes: [Note], excluding seat: String) -> String? {
        notes.last(where: { !$0.quiet && $0.from != seat })?.from
    }
}

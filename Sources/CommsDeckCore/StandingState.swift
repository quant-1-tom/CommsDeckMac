//
//  StandingState.swift
//  CommsDeckCore
//
//  State the app hands the pilot in every status block, so a pilot (or a new pilot after a
//  handover) does not have to send an orbital to find it out: each loaded repository's git
//  state, the account usage meters, and whether the self-checks already passed on this code.
//

import Foundation

// MARK: - Git status

/// One repository's branch and working-tree state, from `git status --porcelain=v2 --branch`.
public struct GitStatusSummary: Codable, Equatable, Sendable {
    /// Scratch notes agents keep in a repository. Never counted as a change.
    public static let ignoredPrefixes = [".commsdeck-notes/"]

    /// The commit checked out, or `nil` before the first commit.
    public var commit: String?
    /// The branch, or `detached`.
    public var branch: String?
    public var upstream: String?
    public var ahead: Int
    public var behind: Int
    /// Tracked files with staged or unstaged changes, including conflicts.
    public var changed: Int
    public var untracked: Int

    public init(commit: String? = nil, branch: String? = nil, upstream: String? = nil,
                ahead: Int = 0, behind: Int = 0, changed: Int = 0, untracked: Int = 0) {
        self.commit = commit
        self.branch = branch
        self.upstream = upstream
        self.ahead = ahead
        self.behind = behind
        self.changed = changed
        self.untracked = untracked
    }

    public var uncommitted: Int { changed + untracked }
    public var isClean: Bool { uncommitted == 0 }
    public var shortCommit: String? { commit.map { String($0.prefix(7)) } }

    /// Parses porcelain v2 output with branch headers. Pure, so it is unit-checked.
    public static func parse(_ output: String) -> GitStatusSummary? {
        var summary = GitStatusSummary()
        var sawHeader = false
        for raw in output.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("# ") {
                let parts = line.dropFirst(2).split(separator: " ", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                sawHeader = true
                switch parts[0] {
                case "branch.oid": summary.commit = parts[1] == "(initial)" ? nil : parts[1]
                case "branch.head": summary.branch = parts[1] == "(detached)" ? "detached" : parts[1]
                case "branch.upstream": summary.upstream = parts[1]
                case "branch.ab":
                    for field in parts[1].split(separator: " ") {
                        if field.hasPrefix("+") { summary.ahead = Int(field.dropFirst()) ?? 0 }
                        if field.hasPrefix("-") { summary.behind = Int(field.dropFirst()) ?? 0 }
                    }
                default: break
                }
                continue
            }
            let fields: Int
            switch line.first {
            case "1": fields = 9
            case "2": fields = 10
            case "u": fields = 11
            case "?": fields = 2
            default: continue
            }
            let split = line.split(separator: " ", maxSplits: fields - 1, omittingEmptySubsequences: false)
            guard split.count == fields else { continue }
            var path = String(split[fields - 1])
            if let tab = path.firstIndex(of: "\t") { path = String(path[..<tab]) }
            if path.hasPrefix("\"") { path.removeFirst() }
            if ignoredPrefixes.contains(where: { path.hasPrefix($0) }) { continue }
            if line.first == "?" { summary.untracked += 1 } else { summary.changed += 1 }
        }
        return sawHeader ? summary : nil
    }

    /// Runs one `git status` in `folder`. Returns `nil` on any failure or after `timeout`.
    public static func read(
        folder: String, git: URL = URL(fileURLWithPath: "/usr/bin/git"), timeout: TimeInterval = 2
    ) -> GitStatusSummary? {
        guard FileManager.default.fileExists(atPath: URL(fileURLWithPath: folder).appendingPathComponent(".git").path),
              FileManager.default.isExecutableFile(atPath: git.path) else { return nil }
        let process = Process()
        process.executableURL = git
        process.arguments = ["-C", folder, "status", "--porcelain=v2", "--branch"]
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        let output = ProcessRunner.run(process, timeout: timeout)
        guard !output.timedOut, output.status == 0 else { return nil }
        return parse(output.stdout)
    }

    /// One line for the status block.
    public var statusText: String {
        var parts = ["git: branch \(branch ?? "unknown")"]
        if let short = shortCommit { parts.append("at \(short)") }
        if isClean {
            parts.append("clean")
        } else {
            var text = "\(uncommitted) uncommitted \(uncommitted == 1 ? "file" : "files")"
            if untracked > 0 { text += " (\(untracked) untracked)" }
            parts.append(text)
        }
        if let upstream {
            if ahead == 0, behind == 0 {
                parts.append("up to date with \(upstream)")
            } else {
                parts.append("\(ahead) ahead, \(behind) behind \(upstream)")
            }
        } else {
            parts.append("no upstream")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Self-check cache

/// The outcome of one self-check run, keyed by the commit it ran on and whether the tree was clean.
public struct SelfCheckRecord: Codable, Equatable, Sendable {
    public var commit: String
    public var clean: Bool
    public var passed: Int
    public var failed: Int
    public var time: TimeInterval

    public init(commit: String, clean: Bool, passed: Int, failed: Int, time: TimeInterval = Date().timeIntervalSince1970) {
        self.commit = commit
        self.clean = clean
        self.passed = passed
        self.failed = failed
        self.time = time
    }

    public var succeeded: Bool { failed == 0 && passed > 0 }

    /// Whether this run covers the code as it is now: same commit, both trees clean, all passed.
    public func covers(_ status: GitStatusSummary?) -> Bool {
        guard let status, succeeded, clean, status.isClean else { return false }
        return status.commit == commit
    }

    /// One line for the status block, or `nil` when there is no record.
    public static func statusText(_ record: SelfCheckRecord?, current: GitStatusSummary?) -> String? {
        guard let record else { return nil }
        let short = String(record.commit.prefix(7))
        if record.covers(current) {
            return "self-checks passed at \(short) (\(record.passed) checks); no need to rerun until the code changes"
        }
        let tree = record.clean ? "" : " with uncommitted changes"
        return "self-checks last ran at \(short)\(tree): \(record.passed) passed, \(record.failed) failed; the code has changed since or the run was not clean, so rerun them to confirm"
    }
}

/// Where a repository keeps its last self-check result: `.build/commsdeck-selfcheck.json`,
/// which git ignores along with the rest of `.build/`.
public struct SelfCheckCache: Sendable {
    public let folder: URL

    public init(folder: URL) {
        self.folder = folder
    }

    public var file: URL { folder.appendingPathComponent(".build/commsdeck-selfcheck.json") }

    public func load() -> SelfCheckRecord? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(SelfCheckRecord.self, from: data)
    }

    public func save(_ record: SelfCheckRecord) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(record).write(to: file, options: .atomic)
    }
}

// MARK: - Account usage

/// The last account usage the app read, saved so agents' status blocks can show it.
public struct AccountUsageStore: Sendable {
    public static let path = "config/account-usage.json"
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    private var file: URL { root.appendingPathComponent(Self.path) }

    public func load() -> [AccountUsage] {
        guard let data = try? Data(contentsOf: file),
              let usage = try? JSONDecoder().decode([AccountUsage].self, from: data) else { return [] }
        return usage.sorted { $0.seat < $1.seat }
    }

    public func save(_ usage: [AccountUsage]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(usage.sorted { $0.seat < $1.seat }).write(to: file, options: .atomic)
    }

    /// Lines for the pilot's status block. Empty when nothing has been read yet.
    public static func statusLines(
        _ usage: [AccountUsage], now: Date = Date(), calendar: Calendar = .current
    ) -> [String] {
        guard !usage.isEmpty else { return [] }
        var lines = ["Account usage (as the app last read it):"]
        for account in usage {
            let name = Seats.descriptor(for: account.seat).displayName
            var line = "- \(name)"
            if let plan = account.plan { line += " (\(plan))" }
            switch account.state {
            case .ok where !account.windows.isEmpty:
                let windows = account.windows.map { window -> String in
                    var text = "\(window.label) \(Int(window.usedPercent.rounded()))% used"
                    if let reset = window.resetsAt {
                        text += ", resets " + timeText(reset, now: now, calendar: calendar)
                    }
                    return text
                }
                line += ": " + windows.joined(separator: "; ")
            case .ok: line += ": no usage windows reported"
            case .signedOut: line += ": signed out"
            case .unsupported: line += ": does not report plan usage"
            case .failed: line += ": could not read usage"
            case .notInstalled: line += ": not installed"
            }
            let age = now.timeIntervalSince(account.fetched)
            if age >= 3_600 { line += " (read \(Int(age / 3_600))h ago)" }
            lines.append(line + ".")
        }
        return lines
    }

    static func timeText(_ date: Date, now: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: now) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}

/// Loop warnings for crew members in the pilot's status block.
enum OrbitalStandingState {
    static func warningLines(tree: [OrbitNode], progress: [String: OrbitalProgress]) -> [String] {
        let agents = tree.flatMap { [$0.agent] + $0.children.map(\.agent) }
        return agents.compactMap { agent in
            progress[agent.id]?.warning.map { "- \(agent.path): \($0)." }
        }
    }
}

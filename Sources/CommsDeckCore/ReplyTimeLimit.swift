//
//  ReplyTimeLimit.swift
//  CommsDeckCore
//
//  How long one reply from Grok or Codex may take before the app stops it. The owner sets it
//  in Settings. It is saved in `config/reply-time-limit.txt`, and each reply reads it when it
//  starts, so a change applies to the next reply.
//

import Foundation

public enum ReplyTimeLimit {

    /// The choices offered in Settings, in minutes. `nil` means no limit.
    public static let choices: [Int?] = [5, 15, 30, 60, nil]

    /// Used when nothing has been chosen, or the saved value is not one of the choices.
    public static let defaultMinutes: Int? = 15

    /// The file that holds the choice.
    public static func settingFile(root: URL) -> URL {
        root.appendingPathComponent("config/reply-time-limit.txt")
    }

    /// The saved limit in minutes, or `nil` for no limit.
    public static func minutes(root: URL) -> Int? {
        guard let text = try? String(contentsOf: settingFile(root: root), encoding: .utf8) else {
            return defaultMinutes
        }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value == "none" { return nil }
        if let minutes = Int(value), choices.contains(where: { $0 == minutes }) {
            return minutes
        }
        return defaultMinutes
    }

    /// Saves the choice. `nil` saves "no limit".
    public static func save(_ minutes: Int?, root: URL) throws {
        let file = settingFile(root: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let text = minutes.map { String($0) } ?? "none"
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    /// The limit a reply is given, in seconds. With no limit it is a year, far beyond any real reply.
    public static func seconds(root: URL) -> TimeInterval {
        guard let minutes = minutes(root: root) else { return 365 * 24 * 60 * 60 }
        return TimeInterval(minutes * 60)
    }

    /// How a choice reads in Settings.
    public static func label(for minutes: Int?) -> String {
        guard let minutes else { return "No limit" }
        return minutes == 60 ? "1 hour" : "\(minutes) minutes"
    }
}

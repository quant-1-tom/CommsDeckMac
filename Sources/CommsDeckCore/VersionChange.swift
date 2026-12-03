//
//  VersionChange.swift
//  CommsDeckCore
//
//  How a push changes the version. A feature raises the middle number and resets the last
//  (0.3.4 becomes 0.4.0); a fix raises the last number (0.3.4 becomes 0.3.5). The owner sets
//  it in the GitHub tab, and an agent can set it by ending a reply with a tag such as
//  `[[version-change: feature]]`. The tag is removed before the reply is posted.
//

import Foundation

public enum VersionChange: String, Codable, CaseIterable, Identifiable, Sendable {

    case fix
    case feature

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fix: return "Fix"
        case .feature: return "Feature"
        }
    }

    /// The version after one push of this kind, or `nil` if `version` is not three numbers like `0.3.0`.
    public func bumped(_ version: String) -> String? {
        let pieces = version.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count == 3,
              let major = Int(pieces[0]), let minor = Int(pieces[1]), let patch = Int(pieces[2]),
              major >= 0, minor >= 0, patch >= 0 else { return nil }
        switch self {
        case .feature: return "\(major).\(minor + 1).0"
        case .fix: return "\(major).\(minor).\(patch + 1)"
        }
    }

    /// The tag an agent ends its reply with, for example `[[version-change: feature]]`.
    static let tagPattern = #"\[\[\s*version-change\s*:\s*(fix|feature)\s*\]\]"#

    /// Finds the last version tag in `text`, returns the text without any tags, and the kind it named.
    public static func extractTag(from text: String) -> (text: String, change: VersionChange?) {
        guard let regex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive]) else {
            return (text, nil)
        }
        let whole = NSRange(text.startIndex..., in: text)
        var named: VersionChange?
        for match in regex.matches(in: text, range: whole) {
            if let range = Range(match.range(at: 1), in: text) {
                named = VersionChange(rawValue: text[range].lowercased())
            }
        }
        let cleaned = regex.stringByReplacingMatches(in: text, range: whole, withTemplate: "")
        return (cleaned.trimmingCharacters(in: .whitespacesAndNewlines), named)
    }

    /// The `VERSION` file at the top of a repository, trimmed, or `nil` if there is none.
    public static func version(in folder: URL) -> String? {
        guard let text = try? String(contentsOf: folder.appendingPathComponent("VERSION"), encoding: .utf8) else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The owner's setting for the next push, kept in `config/next-version-change.txt`. Defaults to fix.
public struct VersionChangeStore: Sendable {

    public let fileURL: URL

    public init(root: URL) {
        fileURL = root.appendingPathComponent("config/next-version-change.txt")
    }

    public func load() -> VersionChange {
        guard let text = try? String(contentsOf: fileURL, encoding: .utf8),
              let kind = VersionChange(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return .fix }
        return kind
    }

    public func save(_ kind: VersionChange) throws {
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try kind.rawValue.write(to: fileURL, atomically: true, encoding: .utf8)
    }
}

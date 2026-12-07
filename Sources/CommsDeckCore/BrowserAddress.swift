//
//  BrowserAddress.swift
//  CommsDeckCore
//
//  Turns what the owner types in the Browser address field into a URL to load.
//  Kept UI-free so the self-checks can exercise it.
//

import Foundation

public enum BrowserAddress {

    /// Schemes the Browser page will load. Anything else (file:, javascript:, …) is refused.
    public static let allowedSchemes: Set<String> = ["http", "https"]

    /// The URL to load for `typed`, adding `https://` when no scheme was typed.
    /// Returns nil for empty input, unsupported schemes, or text that is not a URL with a host.
    public static func url(from typed: String) -> URL? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: { $0.isWhitespace }) else { return nil }
        let withScheme = hasScheme(text) ? text : "https://" + text
        guard let url = URL(string: withScheme),
              let scheme = url.scheme?.lowercased(), allowedSchemes.contains(scheme),
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    /// True when the text starts with `scheme://`. A bare `host:port` (e.g. `localhost:8080`)
    /// does not count as a scheme.
    static func hasScheme(_ text: String) -> Bool {
        guard let range = text.range(of: "://") else { return false }
        let scheme = text[..<range.lowerBound]
        guard let first = scheme.first, first.isLetter else { return false }
        return scheme.allSatisfy { $0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == "." }
    }
}

import Foundation

let agentMapChecks: [Check] = [
    Check(name: "agent map: repository-relative Markdown links exist") {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let map = try String(contentsOf: root.appendingPathComponent("AGENTS.md"), encoding: .utf8)
        // The map uses inline Markdown links for repository paths.
        let links = try NSRegularExpression(pattern: #"\[[^\]\n]+\]\(([^)\n]+)\)"#)
        let paths = links.matches(in: map, range: NSRange(map.startIndex..., in: map)).compactMap { match -> String? in
            guard let range = Range(match.range(at: 1), in: map) else { return nil }
            return String(map[range])
        }.filter { !$0.contains("://") && !$0.hasPrefix("#") }
        try expect(!paths.isEmpty, "AGENTS.md must link to repository paths")

        let missing = Set(paths.filter {
            $0.hasPrefix("/") || $0.split(separator: "/").contains("..") ||
                !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path)
        }).sorted()
        try expect(missing.isEmpty, "AGENTS.md has invalid paths: \(missing.joined(separator: ", "))")
    },
]

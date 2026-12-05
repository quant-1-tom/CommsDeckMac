import Foundation

/// The owner's permission for upcoming Codex orbital and suborbital turns.
public struct CodexFullAccess {
    private let file: URL

    public init(root: URL) {
        file = root.appendingPathComponent("config/codex-orbital-full-access.json")
    }

    public func load() -> Bool {
        guard let data = try? Data(contentsOf: file) else { return false }
        return (try? JSONDecoder().decode(Bool.self, from: data)) ?? false
    }

    public func save(_ enabled: Bool) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(enabled).write(to: file, options: .atomic)
    }
}

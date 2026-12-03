//
//  RepositoryStore.swift
//  CommsDeckCore
//
//  The repositories the owner has added to the GitHub screen, and which one is open.
//  Only folder paths are kept, in `config/github-repos.json` in the app folder.
//

import Foundation

public struct RepositoryList: Codable, Equatable, Sendable {

    public var paths: [String] = []
    public var selected: String?

    public init(paths: [String] = [], selected: String? = nil) {
        self.paths = paths
        self.selected = selected
    }

    public mutating func add(_ path: String) {
        if !paths.contains(path) { paths.append(path) }
        selected = path
    }

    /// Takes a repository off the list (the folder itself is not touched).
    public mutating func remove(_ path: String) {
        paths.removeAll { $0 == path }
        if selected == path { selected = paths.first }
    }

    public mutating func select(_ path: String) {
        if paths.contains(path) { selected = path }
    }
}

public struct RepositoryStore: Sendable {

    public let fileURL: URL

    public init(root: URL) {
        fileURL = root.appendingPathComponent("config/github-repos.json")
    }

    public func load() -> RepositoryList {
        guard let data = try? Data(contentsOf: fileURL),
              var list = try? JSONDecoder().decode(RepositoryList.self, from: data) else { return RepositoryList() }
        if let selected = list.selected, !list.paths.contains(selected) { list.selected = list.paths.first }
        return list
    }

    public func save(_ list: RepositoryList) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(list).write(to: fileURL, options: .atomic)
        } catch {
            // The list is a convenience; failing to save it must not stop the screen.
        }
    }
}

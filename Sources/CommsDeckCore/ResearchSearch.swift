//
//  ResearchSearch.swift
//  CommsDeckCore
//
//  Research Mode: academic paper search through the OpenAlex works API
//  (https://docs.openalex.org). No API key and no account; only the owner's typed query is sent.
//  Nothing here starts an agent turn or a CLI.
//

import Foundation

/// One paper in a Research Mode result list.
public struct ResearchPaper: Codable, Equatable, Identifiable, Sendable {
    /// The OpenAlex work id, such as `https://openalex.org/W2111312937`.
    public let id: String
    public let title: String
    public let authors: [String]
    public let year: Int?
    public let venue: String?
    /// A real link to the paper: its DOI, else its landing page, else its OpenAlex record.
    public let link: URL

    public init(id: String, title: String, authors: [String], year: Int?, venue: String?, link: URL) {
        self.id = id
        self.title = title
        self.authors = authors
        self.year = year
        self.venue = venue
        self.link = link
    }

    /// Authors for one line: up to three names, then "et al.".
    public var authorLine: String {
        guard !authors.isEmpty else { return "Unknown authors" }
        return authors.count > 3 ? authors.prefix(3).joined(separator: ", ") + " et al." : authors.joined(separator: ", ")
    }
}

/// The papers saved in Research Mode, in the order they were added.
public struct ResearchReadingDock {
    private static let defaultsKey = "researchReadingDock"
    public private(set) var papers: [ResearchPaper]
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([ResearchPaper].self, from: $0) } ?? []
        var seen = Set<String>()
        papers = stored.filter { seen.insert($0.id).inserted }
    }

    @discardableResult
    public mutating func add(_ paper: ResearchPaper) -> Bool {
        guard !papers.contains(where: { $0.id == paper.id }) else { return false }
        papers.append(paper)
        save()
        return true
    }

    public mutating func remove(id: String) {
        guard let index = papers.firstIndex(where: { $0.id == id }) else { return }
        papers.remove(at: index)
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(papers) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}

public enum ResearchSearchError: LocalizedError, Equatable {
    case emptyQuery
    case badResponse(Int)
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .emptyQuery: return "Type a search first."
        case .badResponse(let code): return "OpenAlex answered with HTTP \(code)."
        case .unreadable: return "OpenAlex sent a reply Research Mode could not read."
        }
    }
}

public enum ResearchSearch {

    /// The OpenAlex works endpoint.
    public static let endpoint = URL(string: "https://api.openalex.org/works")!

    /// Results per search.
    public static let pageSize = 25

    /// The fields Research Mode reads, so the reply stays small.
    static let fields = "id,display_name,publication_year,authorships,primary_location,doi"

    /// The search URL for `query`, or nil for an empty query. No key and no contact details.
    public static func url(for query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "search", value: trimmed),
            URLQueryItem(name: "per-page", value: String(pageSize)),
            URLQueryItem(name: "select", value: fields),
        ]
        return components.url
    }

    /// Reads an OpenAlex works reply. Works without a title or any usable link are skipped.
    public static func parse(_ data: Data) throws -> [ResearchPaper] {
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw ResearchSearchError.unreadable }
        return reply.results.compactMap { work in
            guard let title = work.display_name?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
                  let link = [work.doi, work.primary_location?.landing_page_url, work.id]
                    .compactMap({ $0.flatMap(webURL) }).first else { return nil }
            let authors = (work.authorships ?? []).compactMap { $0.author?.display_name }.filter { !$0.isEmpty }
            let venue = work.primary_location?.source?.display_name.flatMap { $0.isEmpty ? nil : $0 }
            return ResearchPaper(id: work.id ?? link.absoluteString, title: title, authors: authors,
                                 year: work.publication_year, venue: venue, link: link)
        }
    }

    /// Searches OpenAlex for `query`.
    public static func search(_ query: String, session: URLSession = .shared) async throws -> [ResearchPaper] {
        guard let url = url(for: query) else { throw ResearchSearchError.emptyQuery }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ResearchSearchError.badResponse(http.statusCode)
        }
        return try parse(data)
    }

    /// Only http and https links are shown.
    static func webURL(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host != nil else { return nil }
        return url
    }

    // MARK: Reply shape

    private struct Reply: Decodable { let results: [Work] }
    private struct Work: Decodable {
        let id: String?
        let display_name: String?
        let publication_year: Int?
        let doi: String?
        let authorships: [Authorship]?
        let primary_location: Location?
    }
    private struct Authorship: Decodable { let author: Named? }
    private struct Named: Decodable { let display_name: String? }
    private struct Location: Decodable {
        let landing_page_url: String?
        let source: Named?
    }
}

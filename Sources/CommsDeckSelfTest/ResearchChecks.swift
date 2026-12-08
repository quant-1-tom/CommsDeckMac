//
//  ResearchChecks.swift
//  CommsDeckSelfTest
//
//  The Research Mode sidebar source. The OpenAlex request and reply parsing are tested offline;
//  views live in the app target, so they are read as source with comments stripped.
//

import CommsDeckCore
import Foundation

private func researchSource(_ path: String) throws -> String {
    let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    guard let text = try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) else {
        throw CheckFailure(message: "cannot read \(path); run the self-checks from the package root")
    }
    return text.components(separatedBy: "\n").map { line -> String in
        guard let range = line.range(of: "//") else { return line }
        return String(line[..<range.lowerBound])
    }.joined(separator: "\n")
}

private let sampleReply = """
{"meta":{"count":3},"results":[
 {"id":"https://openalex.org/W1","display_name":"Levels of emotional awareness and autism: An fMRI study",
  "publication_year":2008,"doi":"https://doi.org/10.1080/17470910701577020",
  "authorships":[{"author":{"display_name":"Giorgia Silani"}},{"author":{"display_name":"Geoffrey Bird"}},
                 {"author":{"display_name":"Rachel Brindley"}},{"author":{"display_name":"Tania Singer"}}],
  "primary_location":{"landing_page_url":"https://example.org/paper","source":{"display_name":"Social Neuroscience"}}},
 {"id":"https://openalex.org/W2","display_name":"No DOI preprint","publication_year":null,"doi":null,
  "authorships":[],"primary_location":{"landing_page_url":"https://arxiv.org/abs/1234.5678","source":null}},
 {"id":"https://openalex.org/W3","display_name":"Only an OpenAlex record","publication_year":2020,"doi":null,
  "authorships":[{"author":{"display_name":"A. Author"}}],"primary_location":null},
 {"id":"https://openalex.org/W4","display_name":"","publication_year":2021,"doi":"https://doi.org/10.1/x"}
]}
"""

let researchChecks: [Check] = [

    Check(name: "research: the reading dock adds by ID, restores in order and saves removals") {
        let suite = "CommsDeckSelfTest.ReadingDock.\(UUID().uuidString)"
        let defaults = try graphUnwrapResearch(UserDefaults(suiteName: suite), "reading dock defaults")
        defer { defaults.removePersistentDomain(forName: suite) }

        let papers = try ResearchSearch.parse(Data(sampleReply.utf8))
        let first = papers[0]
        let duplicate = ResearchPaper(id: first.id, title: "A different title", authors: [],
                                      year: nil, venue: nil, link: first.link)
        var dock = ResearchReadingDock(defaults: defaults)
        try expectEqual(dock.papers, [], "empty on first load")
        try expect(dock.add(first), "adds a new paper")
        try expect(!dock.add(duplicate), "rejects a duplicate ID")
        try expect(dock.add(papers[1]), "adds a second paper")
        try expectEqual(dock.papers, Array(papers.prefix(2)), "order and original details are preserved")

        var restored = ResearchReadingDock(defaults: defaults)
        try expectEqual(restored.papers, dock.papers, "restores paper details and order")
        restored.remove(id: first.id)
        try expectEqual(restored.papers, [papers[1]], "removes only the selected paper")
        try expectEqual(ResearchReadingDock(defaults: defaults).papers, [papers[1]], "restores after removal")
    },

    Check(name: "research: Research Mode is the second sidebar source, right after Mission Control and before Tasks") {
        let model = try researchSource("Sources/CommsDeck/DeckViewModel.swift")
        guard let comms = model.range(of: "case comms = \"Comms\""),
              let research = model.range(of: "case research = \"Research Mode\""),
              let tasks = model.range(of: "case tasks = \"Tasks\"") else {
            throw CheckFailure(message: "DeckSection is missing Comms, Research Mode or Tasks")
        }
        try expect(!model[comms.upperBound..<research.lowerBound].contains("case "), "Research Mode is not right after Mission Control")
        try expect(!model[research.upperBound..<tasks.lowerBound].contains("case "), "Tasks is not right after Research Mode")
        let order = ["case comms = ", "case research = ", "case tasks = ", "case flightLog = ", "case system = ",
                     "case github = ", "case memory = ", "case browser = ", "case socialMedia = ", "case accounts = ",
                     "case settings = "]
        var cursor = model.startIndex
        for item in order {
            guard let found = model.range(of: item, range: cursor..<model.endIndex) else {
                throw CheckFailure(message: "DeckSection order is off at \(item)(want Mission Control, Research Mode, Tasks, …)")
            }
            cursor = found.upperBound
        }
        let center = try researchSource("Sources/CommsDeck/SecondarySurfaceViews.swift")
        guard let socialView = center.range(of: "section == .socialMedia"),
              let researchView = center.range(of: "section == .research") else {
            throw CheckFailure(message: "the center view does not route Research Mode")
        }
        try expect(socialView.lowerBound < researchView.lowerBound, "the center view checks Research Mode before Social Media")
        try expect(center.contains("ResearchView(model: model, research: model.research)"), "the center view does not show ResearchView")
        try expect(model.contains("let research = ResearchPageModel()"), "the model does not keep Research Mode's search")
    },

    Check(name: "research: the view has a search field and shows title, authors, year, venue and a real link") {
        let view = try researchSource("Sources/CommsDeck/ResearchView.swift")
        for part in ["TextField(\"Search academic papers\"", ".onSubmit { research.search() }", "ResearchSearch.search(text)",
                     "paper.title", "paper.authorLine", "paper.year", "paper.venue", "Link(destination: paper.link)"] {
            try expect(view.contains(part), "ResearchView is missing \(part)")
        }
        for banned in ["Process(", "subagentHub", "AgentCLI", "Dispatcher", "api_key", "mailto"] {
            try expect(!view.contains(banned), "ResearchView contains \(banned)")
        }
    },

    Check(name: "research: the OpenAlex works search URL has the query and no key or contact details") {
        let url = try graphUnwrapResearch(ResearchSearch.url(for: "  fMRI autism & ADHD  "), "a URL for a real query")
        let parts = try graphUnwrapResearch(URLComponents(url: url, resolvingAgainstBaseURL: false), "components")
        try expectEqual(parts.scheme, "https", "https only")
        try expectEqual(parts.host, "api.openalex.org", "OpenAlex host")
        try expectEqual(parts.path, "/works", "works endpoint")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        try expectEqual(items["search"], "fMRI autism & ADHD", "trimmed query is sent as search")
        try expectEqual(items["per-page"], String(ResearchSearch.pageSize), "page size")
        for name in ["api_key", "mailto", "email"] {
            try expect(items[name] == nil, "the request carries \(name)")
        }
        try expect(ResearchSearch.url(for: "   ") == nil, "an empty query builds no request")
        let core = try researchSource("Sources/CommsDeckCore/ResearchSearch.swift")
        try expect(!core.contains("api_key") && !core.contains("mailto"), "the core adds a key or contact")
    },

    Check(name: "research: OpenAlex replies parse to title, authors, year, venue and a DOI, landing or record link") {
        let papers = try ResearchSearch.parse(Data(sampleReply.utf8))
        try expectEqual(papers.map(\.id), ["https://openalex.org/W1", "https://openalex.org/W2", "https://openalex.org/W3"],
                        "untitled works are skipped")
        let first = papers[0]
        try expectEqual(first.title, "Levels of emotional awareness and autism: An fMRI study", "title")
        try expectEqual(first.authors.count, 4, "all authors read")
        try expectEqual(first.authorLine, "Giorgia Silani, Geoffrey Bird, Rachel Brindley et al.", "author line")
        try expectEqual(first.year, 2008, "year")
        try expectEqual(first.venue, "Social Neuroscience", "venue")
        try expectEqual(first.link.absoluteString, "https://doi.org/10.1080/17470910701577020", "DOI link first")
        try expectEqual(papers[1].link.absoluteString, "https://arxiv.org/abs/1234.5678", "landing page without a DOI")
        try expect(papers[1].year == nil && papers[1].venue == nil, "missing year and venue stay empty")
        try expectEqual(papers[1].authorLine, "Unknown authors", "no authors")
        try expectEqual(papers[2].link.absoluteString, "https://openalex.org/W3", "OpenAlex record as the last resort")
        do {
            _ = try ResearchSearch.parse(Data("not json".utf8))
            throw CheckFailure(message: "an unreadable reply parsed")
        } catch let error as ResearchSearchError {
            try expectEqual(error, .unreadable, "unreadable reply")
        }
    },

    Check(name: "research: the Research Mode column uses the shared page column with its own icon") {
        let column = try researchSource("Sources/CommsDeck/PageAgentColumnView.swift")
        try expect(column.contains("case .research: return \"graduationcap\""), "the column has no Research Mode icon")
        try expect(column.contains("case .browser: return \"globe\"") &&
                   column.contains("case .socialMedia: return \"bubble.left.and.bubble.right\""), "Browser or Social Media icon changed")
    },
]

private func graphUnwrapResearch<T>(_ value: T?, _ message: String) throws -> T {
    guard let value else { throw CheckFailure(message: "\(message): was nil") }
    return value
}

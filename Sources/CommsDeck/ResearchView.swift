//
//  ResearchView.swift
//  CommsDeck
//
//  The Research Mode sidebar source: a search field and a list of academic papers from the
//  OpenAlex works search (no API key). Each result shows title, authors, year, venue and a
//  link that opens in the default browser. The owner searches; no agent drives this page.
//  Its lasting orbital is the shared page column (`PageAgentColumnView`).
//

import CommsDeckCore
import SwiftUI

/// Research Mode's query, results, status and dock. Held by the view model so a search survives
/// leaving the page. Kept in an object because this toolchain has no `@State` macro plugin.
@MainActor
final class ResearchPageModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var papers: [ResearchPaper] = []
    @Published private(set) var isSearching = false
    @Published private(set) var problem: String?
    /// The query the shown results are for.
    @Published private(set) var searchedQuery: String?

    @Published private(set) var readingDock = ResearchReadingDock()

    private var task: Task<Void, Never>?

    @discardableResult
    func addToReadingDock(_ paper: ResearchPaper) -> Bool {
        readingDock.add(paper)
    }

    func removeFromReadingDock(id: String) {
        readingDock.remove(id: id)
    }

    /// Searches OpenAlex for the typed query, replacing any search still running.
    func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            problem = ResearchSearchError.emptyQuery.errorDescription
            return
        }
        task?.cancel()
        isSearching = true
        problem = nil
        task = Task { [weak self] in
            do {
                let found = try await ResearchSearch.search(text)
                guard !Task.isCancelled else { return }
                self?.finish(text, papers: found, problem: nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finish(text, papers: [], problem: "Search failed: \(error.localizedDescription)")
            }
        }
    }

    private func finish(_ text: String, papers: [ResearchPaper], problem: String?) {
        self.papers = papers
        self.problem = problem
        searchedQuery = text
        isSearching = false
    }
}

/// Center view for the Research Mode source.
struct ResearchView: View {

    @ObservedObject var model: DeckViewModel
    @ObservedObject var research: ResearchPageModel
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search academic papers", text: $research.query)
                    .textFieldStyle(.roundedBorder)
                    .focused($isSearchFocused)
                    .onSubmit { research.search() }
                    .accessibilityLabel("Search papers")
                Button("Search") { research.search() }
                    .disabled(research.isSearching)
                if research.isSearching {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            if let problem = research.problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            Divider().overlay(DeckTheme.subtleBorder)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if research.papers.isEmpty {
                        Text(emptyText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .padding(.top, 24)
                    }
                    ForEach(research.papers) { paper in
                        paperRow(paper)
                    }
                    Text("Results from OpenAlex (openalex.org). Only the search text is sent.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.top, 6)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider().overlay(DeckTheme.subtleBorder)
            readingDock
        }
        .onAppear { isSearchFocused = true }
    }

    private var readingDock: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Reading Dock").font(.headline)
            if research.readingDock.papers.isEmpty {
                Text("Drag a paper here or click Add on a search result.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(research.readingDock.papers) { paper in
                            HStack {
                                Link(destination: paper.link) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(paper.title).font(.callout)
                                        Text("\(paper.authorLine) · \(paper.year.map(String.init) ?? "Year unknown")")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .multilineTextAlignment(.leading)
                                    .contentShape(Rectangle())
                                }
                                Button {
                                    research.removeFromReadingDock(id: paper.id)
                                } label: {
                                    Image(systemName: "xmark.circle")
                                }
                                .accessibilityLabel("Remove \(paper.title) from Reading Dock")
                                .help("Remove from Reading Dock")
                            }
                        }
                    }
                }
                .frame(height: 100)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckTheme.cardBackground)
        .contentShape(Rectangle())
        .dropDestination(for: String.self) { items, _ in
            var added = false
            for paper in research.papers where items.contains(paper.id) {
                if research.addToReadingDock(paper) { added = true }
            }
            return added
        }
    }

    private var emptyText: String {
        if research.isSearching { return "Searching…" }
        if let searched = research.searchedQuery { return "No papers found for “\(searched)”." }
        return "Search OpenAlex for papers by topic, title or author."
    }

    private func paperRow(_ paper: ResearchPaper) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Link(destination: paper.link) {
                Text(paper.title)
                    .font(.headline)
                    .multilineTextAlignment(.leading)
            }
            .help(paper.link.absoluteString)
            Text(paper.authorLine)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Text(paper.year.map(String.init) ?? "Year unknown")
                if let venue = paper.venue {
                    Text("·")
                    Text(venue).italic()
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            HStack {
                Link(paper.link.absoluteString, destination: paper.link)
                    .font(.caption)
                Spacer()
                Button("Add") { research.addToReadingDock(paper) }
                    .accessibilityLabel("Add \(paper.title) to Reading Dock")
                    .disabled(research.readingDock.papers.contains { $0.id == paper.id })
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeckTheme.subtleBorder))
        .contentShape(Rectangle())
        .draggable(paper.id)
    }
}

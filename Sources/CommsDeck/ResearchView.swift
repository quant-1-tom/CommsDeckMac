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

/// Research Mode's query, results and status. Held by the view model so a search survives
/// leaving the page. Kept in an object because this toolchain has no `@State` macro plugin.
@MainActor
final class ResearchPageModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var papers: [ResearchPaper] = []
    @Published private(set) var isSearching = false
    @Published private(set) var problem: String?
    /// The query the shown results are for.
    @Published private(set) var searchedQuery: String?

    private var task: Task<Void, Never>?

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
        }
        .onAppear { isSearchFocused = true }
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
            Link(paper.link.absoluteString, destination: paper.link)
                .font(.caption)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DeckTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(DeckTheme.subtleBorder))
        .accessibilityElement(children: .combine)
    }
}

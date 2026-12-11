import SwiftUI

struct SearchView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if !trimmedQuery.isEmpty && !model.searchResults.isEmpty {
                    resultsList
                } else if !trimmedQuery.isEmpty && !model.isSearching {
                    ContentUnavailableView {
                        Label("No text matches", systemImage: "text.magnifyingglass")
                    } description: {
                        Text(
                            "If you can see this text in a screenshot, open Library and re-index that screenshot. Apple Photos text search is not used here."
                        )
                    }
                } else if model.isSearching {
                    ProgressView("Searching indexed text…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    searchPrompt
                }
            }
            .navigationTitle("Search")
            .searchable(
                text: $model.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search text inside screenshots"
            )
            .task(id: model.query) {
                if trimmedQuery.isEmpty {
                    model.search("")
                    return
                }
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                model.search(model.query)
            }
        }
    }

    private var trimmedQuery: String {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resultsList: some View {
        List {
            Section {
                ForEach(model.searchResults) { hit in
                    NavigationLink {
                        AssetDetailView(assetID: hit.assetID)
                    } label: {
                        SearchResultRow(hit: hit, query: trimmedQuery)
                    }
                }
            } header: {
                Text(
                    model.searchResults.count == 1
                        ? "1 screenshot"
                        : "\(model.searchResults.count) screenshots"
                )
                .accessibilityIdentifier("search.resultsHeader")
            }
        }
        .listStyle(.plain)
    }

    private var searchPrompt: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "text.magnifyingglass")
                    .font(.system(size: 44))
                    .foregroundStyle(.secondary)
                    .padding(.top, 60)

                VStack(spacing: 6) {
                    Text("Search what you see")
                        .font(.title3.weight(.semibold))
                    Text("Every indexed screenshot is searched on-device, character by character.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Try")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    FlowLayout(spacing: 8) {
                        ForEach(["duolingo", "streak", "XP", "知识库", "order", "18 min"], id: \.self) { term in
                            Button(term) { model.query = term }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
            }
            .padding(.horizontal, 20)
        }
        .background(Color(.systemGroupedBackground))
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit
    let query: String

    var body: some View {
        HStack(spacing: 12) {
            AssetThumbnail(assetID: hit.assetID, size: CGSize(width: 52, height: 72))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(hit.filename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                highlighted(hit.snippet, query: query)
                    .font(.subheadline)
                    .lineLimit(3)
                if hit.matchCount > 1 {
                    Text("\(hit.matchCount) matching lines")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
    }

    private func highlighted(_ text: String, query: String) -> Text {
        let term = query
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? query
        guard !term.isEmpty,
              let range = text.range(
                of: term,
                options: [.caseInsensitive, .diacriticInsensitive]
              ) else {
            return Text(text)
        }
        return Text(text[..<range.lowerBound])
            + Text(text[range]).bold().foregroundColor(.accentColor)
            + Text(text[range.upperBound...])
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxX: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxX, height: y + rowHeight)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

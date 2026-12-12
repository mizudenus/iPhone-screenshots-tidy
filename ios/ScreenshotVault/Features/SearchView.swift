import SwiftUI
import UIKit

struct SearchView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        NavigationStack {
            Group {
                if trimmedQuery.isEmpty {
                    searchPrompt
                } else if model.searchFailed {
                    searchFailure
                } else if !model.searchResults.isEmpty {
                    resultsList
                } else if model.isSearching {
                    if model.showsSearchProgress {
                        ProgressView("Searching indexed text…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityIdentifier("search.state.loading")
                    } else {
                        // Fast searches resolve before the 150 ms spinner threshold.
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                } else {
                    noMatches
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
            // One VoiceOver announcement per settled, non-failed, non-empty search.
            .onChange(of: model.isSearching) { _, isSearching in
                guard !isSearching,
                      !trimmedQuery.isEmpty,
                      !model.searchFailed else { return }
                let count = model.searchResults.count
                let message: String
                if count == 0 {
                    message = "No screenshots match"
                } else if count == 1 {
                    message = "1 screenshot matches"
                } else {
                    message = "\(count) screenshots match"
                }
                UIAccessibility.post(notification: .announcement, argument: message)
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
                        AssetDetailView(assetID: hit.assetID, allowsCapture: false)
                    } label: {
                        SearchResultRow(hit: hit, query: trimmedQuery)
                    }
                }
            } header: {
                resultsHeader
            } footer: {
                resultsFooter
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("search.state.results")
    }

    private var resultsHeaderText: String {
        let count = model.searchResults.count
        if count >= 50 {
            return "50+ screenshots"
        }
        if count == 1 {
            return "1 screenshot"
        }
        return "\(count) screenshots"
    }

    /// S2: keep the list visible and show inline progress while refining.
    @ViewBuilder
    private var resultsHeader: some View {
        if model.isSearching {
            HStack(spacing: 6) {
                Text("Searching…")
                ProgressView()
                    .controlSize(.small)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("search.resultsHeader")
        } else {
            Text(resultsHeaderText)
                .accessibilityIdentifier("search.resultsHeader")
        }
    }

    /// Footers below the last row: partial index (S3f) and provenance.
    private var resultsFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.stats.pending > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Still scanning — \(model.stats.pending) screenshots aren't searchable yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("View scan") {
                        model.selectedTab = 2
                    }
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("search.partialIndex")
            }

            Text("Matches come from this iPhone's own index.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("search.provenance")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var noMatches: some View {
        ContentUnavailableView {
            Label("No text matches", systemImage: "text.magnifyingglass")
        } description: {
            VStack(spacing: 8) {
                Text(
                    "No indexed screenshot contains “\(trimmedQuery)”. If you can see this text in a screenshot, it may not be scanned yet."
                )
                if model.stats.pending > 0 {
                    Text("\(model.stats.pending) screenshots are still waiting to be scanned.")
                }
                if trimmedQuery.count <= 2 {
                    Text("Short terms match more loosely; try a full word.")
                }
            }
        } actions: {
            Button("Open Library") {
                model.selectedTab = 0
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("search.openLibrary")

            Button("Search again") {
                model.search(model.query)
            }
        }
        .accessibilityIdentifier("search.state.noResults")
    }

    /// S5: a read failure is not emptiness. No error string, query, or filename is shown.
    private var searchFailure: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("Search is unavailable", systemImage: "exclamationmark.magnifyingglass")
            } description: {
                Text("The on-device index couldn’t be read. Your screenshots and text are unchanged.")
            } actions: {
                Button("Try Again") {
                    model.search(model.query)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("search.retry")
            }

            Text("Search runs locally; nothing was uploaded.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("search.state.error")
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
                    Text("Every scanned screenshot is searched on this iPhone, in its own on-device index.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Try a search")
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

                Text("Apple Photos search is not involved. Nothing leaves this iPhone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, 20)
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("search.state.empty")
    }
}

private struct SearchResultRow: View {
    let hit: SearchHit
    let query: String

    var body: some View {
        HStack(spacing: 12) {
            AssetThumbnail(assetID: hit.assetID, size: CGSize(width: 52, height: 72))
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                if let dateText {
                    Text(dateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier("search.resultRow")
    }

    /// User-meaningful creation date. No filename is ever shown or announced.
    private var dateText: String? {
        hit.createdAt?.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private var accessibilityLabel: String {
        var label = "Match in screenshot"
        if let createdAt = hit.createdAt {
            label += ", " + createdAt.formatted(.dateTime.day().month(.wide).year())
        }
        label += ". " + hit.snippet
        if hit.matchCount > 1 {
            label += ". \(hit.matchCount) matching lines"
        }
        return label + ". Double-tap to open."
    }

    /// Highlights every occurrence of every whitespace-separated query token,
    /// case- and diacritic-insensitively, including prefix matches.
    private func highlighted(_ text: String, query: String) -> Text {
        let tokens = query
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return Text(text) }

        let source = text as NSString
        var matches: [NSRange] = []
        for token in tokens {
            var searchRange = NSRange(location: 0, length: source.length)
            while searchRange.length > 0 {
                let found = source.range(
                    of: token,
                    options: [.caseInsensitive, .diacriticInsensitive],
                    range: searchRange
                )
                guard found.location != NSNotFound else { break }
                matches.append(found)
                let next = found.location + max(found.length, 1)
                searchRange = NSRange(location: next, length: source.length - next)
            }
        }
        guard !matches.isEmpty else { return Text(text) }

        matches.sort { $0.location < $1.location }
        var merged: [NSRange] = []
        for match in matches {
            if let last = merged.last, match.location <= last.location + last.length {
                let end = max(last.location + last.length, match.location + match.length)
                merged[merged.count - 1] = NSRange(
                    location: last.location, length: end - last.location
                )
            } else {
                merged.append(match)
            }
        }

        var result = Text("")
        var cursor = 0
        for match in merged {
            if match.location > cursor {
                result = result + Text(
                    source.substring(
                        with: NSRange(location: cursor, length: match.location - cursor)
                    )
                )
            }
            result = result + Text(source.substring(with: match))
                .fontWeight(.semibold)
                .underline()
                .foregroundColor(.accentColor)
            cursor = match.location + match.length
        }
        if cursor < source.length {
            result = result + Text(source.substring(from: cursor))
        }
        return result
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

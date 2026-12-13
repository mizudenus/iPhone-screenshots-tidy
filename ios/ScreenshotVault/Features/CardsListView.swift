import SwiftUI

/// X1 — the saved-cards screen (spec §3.1). Pushed from the Library toolbar; it
/// is a screen, never a fifth tab. Lists every saved card newest first, opens
/// the existing C2 card screen, and offers explicit multi-select capped at 50
/// for batch export. No Select All, no export-all, no background export.
struct CardsListView: View {
    @EnvironmentObject private var model: AppModel

    @State private var cards: [CaptureCard] = []
    @State private var loadState: LoadState = .loading
    @State private var isSelecting = false
    /// Selection order is the batch numbering order (C-EXPORT-12/18). A plain
    /// array keeps the tap order that a Set would lose.
    @State private var selectedIDs: [String] = []
    @State private var exportRoute: ExportRoute?
    #if DEBUG
    @State private var previewApplied = false
    #endif

    private enum LoadState {
        case loading
        case ready
        case failed
    }

    /// One presentation: N = 1 keeps the X0 single-card sheet; N ≥ 2 opens the
    /// batch sheet. The id is fresh per presentation and never a card id.
    private struct ExportRoute: Identifiable {
        let id = UUID()
        let cards: [CaptureCard]
    }

    var body: some View {
        Group {
            switch loadState {
            case .loading:
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed:
                failedState
            case .ready:
                if cards.isEmpty {
                    emptyState
                } else {
                    cardList
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Cards")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if loadState == .ready, !cards.isEmpty {
                    Button(isSelecting ? "Done" : "Select") {
                        setSelecting(!isSelecting)
                    }
                    .accessibilityIdentifier("cards.select")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                bottomBar
            }
        }
        .task { await load() }
        .onAppear {
            // Returning from C2 may show an edited title or a deleted card.
            Task { await refreshIfLoaded() }
        }
        .sheet(item: $exportRoute) { route in
            if route.cards.count == 1, let card = route.cards.first {
                // N = 1 stays exactly today's X0 sheet and filename.
                CardExportSheet(content: CardExportContent(card))
            } else {
                CardExportBatchSheet(cards: route.cards)
            }
        }
        .accessibilityIdentifier("cards.screen")
    }

    // MARK: - States

    private var cardList: some View {
        List {
            Section {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    row(card)
                }
            } footer: {
                if isSelecting {
                    Text(
                        selectedIDs.count >= CardExport.maxBatchCount
                            ? "You can export up to \(CardExport.maxBatchCount) cards at a time."
                            : "Select the cards to export. Up to \(CardExport.maxBatchCount)."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cards.footer")
                }
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("cards.list")
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No saved cards", systemImage: "rectangle.stack")
        } description: {
            Text("Save a card from a screenshot, then find it here.")
        }
        .accessibilityIdentifier("cards.state.empty")
    }

    private var failedState: some View {
        ContentUnavailableView {
            Label("Couldn't load your cards", systemImage: "rectangle.stack.badge.exclamationmark")
        } description: {
            Text("Nothing was changed. Your screenshots are unchanged.")
        } actions: {
            Button("Try Again") {
                Task { await load(force: true) }
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("cards.retry")
        }
        .accessibilityIdentifier("cards.state.error")
    }

    // MARK: - Rows

    @ViewBuilder
    private func row(_ card: CaptureCard) -> some View {
        if isSelecting {
            let selected = selectedIDs.contains(card.id)
            let canSelect = selected || selectedIDs.count < CardExport.maxBatchCount
            Button {
                toggleSelection(card)
            } label: {
                HStack(spacing: 10) {
                    selectionMark(selected)
                    rowContent(card)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canSelect)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityIdentifier("cards.row")
        } else {
            NavigationLink {
                CardScreenView(cardID: card.id)
            } label: {
                rowContent(card)
            }
            .accessibilityIdentifier("cards.row")
        }
    }

    private func rowContent(_ card: CaptureCard) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(displayTitle(card))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
            Text(card.createdAt.formatted(.dateTime.day().month(.abbreviated).year()))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 4)
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }

    private func displayTitle(_ card: CaptureCard) -> String {
        let trimmed = card.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return card.kind.label }
        return trimmed
    }

    // MARK: - Selection

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Text(selectionCountText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cards.selectionCount")
            Spacer(minLength: 8)
            Button {
                startExport()
            } label: {
                Text("Export \(selectedIDs.count)…")
                    .font(.headline)
                    .frame(minHeight: 44)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(.borderedProminent)
            .disabled(selectedIDs.isEmpty)
            .accessibilityIdentifier("cards.export")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var selectionCountText: String {
        selectedIDs.count == 1 ? "1 selected" : "\(selectedIDs.count) selected"
    }

    private var selectedCards: [CaptureCard] {
        selectedIDs.compactMap { id in cards.first(where: { $0.id == id }) }
    }

    private func toggleSelection(_ card: CaptureCard) {
        if let index = selectedIDs.firstIndex(of: card.id) {
            selectedIDs.remove(at: index)
        } else if selectedIDs.count < CardExport.maxBatchCount {
            selectedIDs.append(card.id)
        }
    }

    private func setSelecting(_ selecting: Bool) {
        isSelecting = selecting
        if !selecting {
            selectedIDs.removeAll()
        }
    }

    /// Snapshots the selection in tap order. One card keeps X0; 2…50 opens the
    /// batch sheet. Preparation re-checks the cap before any file exists
    /// (C-EXPORT-17).
    private func startExport() {
        let selected = selectedCards
        guard !selected.isEmpty, selected.count <= CardExport.maxBatchCount else {
            return
        }
        exportRoute = ExportRoute(cards: selected)
    }

    // MARK: - Data

    private func load(force: Bool = false) async {
        if !force, loadState != .loading { return }
        if force {
            loadState = .loading
        }
        if let loaded = await model.recentCards() {
            apply(loaded)
            loadState = .ready
            #if DEBUG
            applyPreviewArgumentsIfNeeded()
            #endif
        } else {
            loadState = .failed
        }
    }

    /// Re-reads the list without tearing it down, so returning from C2 keeps
    /// the scroll position.
    private func refreshIfLoaded() async {
        guard loadState == .ready else { return }
        if let loaded = await model.recentCards() {
            apply(loaded)
            loadState = .ready
        }
    }

    private func apply(_ loaded: [CaptureCard]) {
        cards = loaded
        // A card may have been deleted while this screen was covered.
        let existing = Set(cards.map(\.id))
        selectedIDs = selectedIDs.filter { existing.contains($0) }
    }

    #if DEBUG
    /// Evidence hook: `-cards-select-preview` opens select mode with the three
    /// synthetic cards RootView made; `-batch-export-preview` also runs the
    /// batch route; `-cards-single-export-preview` selects one and runs the
    /// single route so X0 and its filename are visible; `-cards-cap-preview`
    /// selects the 50-card maximum. Inert without the flag.
    private func applyPreviewArgumentsIfNeeded() {
        guard !previewApplied else { return }
        let arguments = ProcessInfo.processInfo.arguments
        let single = arguments.contains("-cards-single-export-preview")
        let select = arguments.contains("-cards-select-preview")
        let export = arguments.contains("-batch-export-preview")
        let cap = arguments.contains("-cards-cap-preview")
        guard select || export || single || cap else { return }
        previewApplied = true
        isSelecting = true
        let limit = cap ? CardExport.maxBatchCount : (single ? 1 : 3)
        selectedIDs = Array(cards.prefix(limit)).map(\.id)
        if export || single {
            startExport()
        }
    }
    #endif
}

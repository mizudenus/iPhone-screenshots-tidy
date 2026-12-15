import SwiftUI
import UIKit

/// R1/R2 — the Review surface (spec §3.3), the app's only C0 entry.
///
/// A decision is a label only; this screen never deletes, moves, archives, or
/// hides a screenshot. R2 makes Review the Photos-like C0 grid:
///
/// - a 3-column, newest-first, keyset-paged grid of reviewable screenshots
///   (the tiles change nothing about eligibility);
/// - five single-select tag chips over the stored decision — All, Unreviewed
///   (default), Keep, Needs a look, Not useful — whose counts come from SQL and
///   partition the reviewable library, with zero-content screenshots reachable
///   only through the "N have no text to review." entry;
/// - browse tap → select mode + that tile checked + T1 opened for it;
/// - select mode reuses the shipped R1 in-memory selection (50-cap, exact
///   counts, no silent growth), the R1 bounded Select All walk per chip in the
///   toolbar, and the bar Keep / Export N… / Review N…;
/// - Export N… writes one combined Markdown file of the selected screenshots'
///   OCR text and saved cards (see ContentExportSheet); it touches no vault row,
///   no PhotoKit asset, and deletes nothing;
/// - Review N… opens the existing text-review flow with exactly those items.
///   The deletion guardrails (C-DEL-1…7) are unchanged and live in
///   CleanupPhotoLibrary/Cleanup, not here.
///
/// First paint reads counts and one 200-tile page, not the whole queue: the old
/// `reviewRows(5_000)` snapshot read is gone from this screen.
struct ReviewView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    #if DEBUG
    /// UI-evidence fixture: synthetic rows only, no PhotoKit read, no real OCR
    /// text, no user card. Inert in Release.
    private var preview: ReviewPreview?
    #endif

    private struct BatchUndo {
        let decision: ReviewDecision
        let count: Int
        let previous: [(assetID: String, decision: ReviewDecision?)]
    }

    /// One combined content-export presentation. The id is fresh per
    /// presentation and never an asset identifier.
    private struct ContentExportRoute: Identifiable {
        let id = UUID()
        let assetIDs: [String]
    }

    /// C0 state table (spec §3.3). No running/result state lives here; that is
    /// T1/T2 inside Cleanup.
    private enum Phase: Equatable {
        case loading
        case ready
        case empty
        case emptyFilter
        case emptyNoContent
        case failed
        case blockedScan
        case blockedAccess
        case blockedInterrupted
    }

    @State private var phase: Phase = .loading
    @State private var chip: ReviewChip = .default
    /// The "No text to review" group reached from the caption entry. It is not
    /// a chip: no tag chip is highlighted while it is open.
    @State private var showsNoContent = false
    @State private var sort: ReviewSort = .default
    @State private var tiles: [CleanupCandidate] = []
    @State private var cursor: CleanupPageCursor?
    @State private var hasMore = false
    @State private var loadingNextPage = false
    @State private var pageFailed = false
    @State private var counts: ReviewSelectionCounts?
    @State private var countsFailed = false
    @State private var loadGeneration = 0
    @State private var selectMode = false
    @State private var selection = CleanupSelection()
    @State private var selectingAll = false
    @State private var selectAllGeneration = 0
    @State private var pendingBatch: ReviewDecision?
    @State private var batchUndo: BatchUndo?
    @State private var undoTask: Task<Void, Never>?
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var showsCleanup = false
    @State private var cleanupSeedIDs: [String] = []
    @State private var exportRoute: ContentExportRoute?
    @State private var previewApplied = false

    init() {
        #if DEBUG
        preview = nil
        #endif
    }

    #if DEBUG
    init(preview: ReviewPreview) {
        self.preview = preview
    }
    #endif

    var body: some View {
        NavigationStack {
            Group {
                if previewT1 {
                    seededT1
                } else {
                    switch phase {
                    case .blockedAccess: blockedAccessState
                    case .blockedInterrupted: interruptedState
                    case .blockedScan: blockedScanState
                    case .empty: emptyState
                    case .emptyNoContent: emptyNoContentState
                    case .failed: failedState
                    case .loading, .ready, .emptyFilter: screenContent
                    }
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
            .navigationDestination(isPresented: $showsCleanup) {
                CleanupView(seededIDs: cleanupSeedIDs)
            }
            .sheet(item: $exportRoute) { route in
                ContentExportSheet(assetIDs: route.assetIDs)
                    .environmentObject(model)
            }
            .safeAreaInset(edge: .bottom) {
                if phase == .ready && selectMode {
                    actionBar
                }
            }
            .task { await start() }
            .onChange(of: model.stats.indexed) { _, _ in
                guard !isPreview else { return }
                Task { await load() }
            }
            .onChange(of: model.authorization) { _, _ in
                guard !isPreview else { return }
                Task { await load() }
            }
            .onChange(of: model.scanState) { _, _ in
                guard !isPreview else { return }
                revalidateEnvironment()
            }
            .onChange(of: model.cleanupMarkerPending) { _, _ in
                guard !isPreview else { return }
                Task { await load() }
            }
            .onChange(of: model.reviewCounts) { _, _ in
                // A decision changed somewhere else (T1, another surface). Chip
                // counts are live after every change; the group is re-read when
                // the user is not holding a selection.
                guard !isPreview, !selectMode else { return }
                Task { await loadFirstPage() }
            }
            .onChange(of: model.selectedTab) { _, tab in
                if tab != 1 { backOut() }
            }
            .accessibilityIdentifier("cleanup.screen")
        }
    }

    private var navigationTitle: String {
        if phase == .ready && selectMode {
            return CleanupCopy.selectedTitle(selection.count)
        }
        return "Review"
    }

    // MARK: - Toolbar

    /// Select is present but disabled outside a loaded grid (spec §3.3 loading,
    /// scanning, and empty-group rows) and hidden with the grid for the access
    /// and interrupted blocks.
    private var showsToolbar: Bool {
        switch phase {
        case .ready, .loading, .emptyFilter, .blockedScan: true
        case .empty, .emptyNoContent, .failed, .blockedAccess, .blockedInterrupted: false
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if showsToolbar {
            ToolbarItem(placement: .topBarTrailing) {
                HStack(spacing: 8) {
                    if selectMode {
                        Button(selectAllTitle) { runSelectAll() }
                            .frame(minHeight: 44)
                            .disabled(!selectAllEnabled)
                            .accessibilityIdentifier("cleanup.toolbar.selectAll")
                            .accessibilityHint(selectAllHint)

                        Menu {
                            ForEach(
                                [ReviewDecision.keep, .review, .discard], id: \.rawValue
                            ) { tag in
                                Button(ReviewCopy.actionLabel(tag)) {
                                    guard !selection.isEmpty else { return }
                                    pendingBatch = tag
                                }
                            }
                        } label: {
                            Image(systemName: "tag")
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityIdentifier("cleanup.toolbar.tag")
                        .accessibilityLabel("Tag selection")

                        Button(CleanupCopy.done) { backOut() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("cleanup.toolbar.done")
                    } else {
                        Button(CleanupCopy.select) { selectMode = true }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("cleanup.toolbar.select")
                    }
                }
                .disabled(phase != .ready)
            }
        }
    }

    // MARK: - Screen (loading / ready / empty filter)

    private var screenContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                chipsRow(enabled: phase != .loading)
                sortRow(enabled: phase != .loading)
                if showsNoContent {
                    Text(CleanupCopy.noContentFilterCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cleanup.nocontent.caption")
                }

                if phase == .loading {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(CleanupCopy.loadingText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("cleanup.state.loading")
                } else if phase == .emptyFilter {
                    emptyFilterBlock
                } else {
                    grid
                }

                if pageFailed || countsFailed {
                    failureLine
                }
                if !selectMode {
                    footer
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CleanupCopy.header)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let counts {
                Text(
                    CleanupCopy.countCaption(
                        ready: counts.reviewable, cards: counts.savedCards
                    )
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cleanup.counts")

                if counts.noContent > 0 {
                    noContentEntry(counts.noContent)
                }
            }

            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cleanup.notice")
            }
        }
    }

    /// The R2 no-content entry: informational caption and the only way into the
    /// no-content group. Announced as a button; zero-content is never hidden.
    private func noContentEntry(_ count: Int) -> some View {
        Button {
            enterNoContentGroup()
        } label: {
            Text(CleanupCopy.noContentCaption(count))
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cleanup.filter.nocontent")
    }

    // MARK: - Chips

    private var chipCounts: ReviewChipCounts {
        guard let counts else { return ReviewChipCounts() }
        return ReviewChipCounts(review: counts)
    }

    private func chipsRow(enabled: Bool) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(ReviewChip.allCases) { item in
                    chipButton(item, enabled: enabled)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("cleanup.filters")
    }

    private func chipButton(_ item: ReviewChip, enabled: Bool) -> some View {
        let selected = !showsNoContent && chip == item
        let count = chipCounts.count(for: item)
        return Button {
            changeChip(item)
        } label: {
            Text(ReviewCopy.chipLabel(item.title, count: count))
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(
                    selected ? Color.accentColor : Color(.secondarySystemFill),
                    in: Capsule()
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(item.identifier)
        .accessibilityLabel(
            ReviewCopy.chipVoiceOver(item.title, count: count, selected: selected)
        )
    }

    // MARK: - Grid

    /// The sort menu is retained from the shipped Review surface: it reorders
    /// only the tiles already loaded inside the active chip. It never changes a
    /// chip's membership or count, the newest-first keyset read order, or
    /// eligibility.
    private func sortRow(enabled: Bool) -> some View {
        HStack {
            Spacer()
            Menu {
                ForEach(ReviewSort.allCases) { option in
                    Button {
                        sort = option
                    } label: {
                        if option == sort {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Label(sort.label, systemImage: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .disabled(!enabled)
            .accessibilityIdentifier("cleanup.sort")
        }
    }

    /// Tiles in display order. Paging stays in keyset order; only the rendered
    /// order changes.
    private var displayedTiles: [CleanupCandidate] {
        sort == .newest ? tiles : ReviewChipFiltering.ordered(tiles, sort: sort)
    }


    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 8),
            count: gridColumnCount
        )
    }

    /// 3 columns to AX2, 2 at AX3+ (shipped rule, unchanged).
    private var gridColumnCount: Int {
        switch dynamicTypeSize {
        case .accessibility3, .accessibility4, .accessibility5: 2
        default: 3
        }
    }

    private var grid: some View {
        LazyVGrid(columns: gridColumns, spacing: 8) {
            ForEach(displayedTiles) { tile in
                CleanupGridTile(
                    candidate: tile,
                    selectMode: selectMode,
                    selected: selection.contains(tile.assetID),
                    usesPreviewThumbnail: isPreview,
                    onTap: { tapTile(tile) },
                    onToggle: { toggleSelection(tile) }
                )
                .onAppear {
                    guard tile.assetID == displayedTiles.last?.assetID else { return }
                    Task { await loadNextPage() }
                }
            }
        }
        .accessibilityIdentifier("cleanup.list")
    }

    /// Empty group: the empty-group copy where the grid would be. Every chip and
    /// the caption stay reachable, so the group is never a dead end.
    private var emptyFilterBlock: some View {
        ContentUnavailableView {
            Label(CleanupCopy.emptyFilterTitle, systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text(CleanupCopy.emptyFilterBody)
        }
        .accessibilityIdentifier("cleanup.state.emptyFilter")
    }

    private var failureLine: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.failedBody)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(CleanupCopy.tryAgain) {
                Task { await retryCurrent() }
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
            .accessibilityIdentifier("cleanup.retry")
        }
        .accessibilityIdentifier("cleanup.state.error")
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CleanupCopy.browseFooterLine)
            Text(CleanupCopy.footer)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cleanup.footer")
    }

    // MARK: - States

    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(CleanupCopy.header)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ContentUnavailableView {
                    Label(CleanupCopy.emptyTitle, systemImage: "photo.stack")
                } description: {
                    Text(CleanupCopy.emptyBody)
                } actions: {
                    Button("Open Scan") { model.showsScanSheet = true }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("cleanup.state.empty")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    /// C0-empty-nocontent: indexed screenshots exist but none is reviewable.
    /// Chips and the no-content caption stay enabled so nothing is hidden.
    private var emptyNoContentState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                chipsRow(enabled: true)
                ContentUnavailableView {
                    Label(CleanupCopy.emptyNoContentTitle, systemImage: "text.badge.xmark")
                } description: {
                    Text(CleanupCopy.emptyNoContentBody)
                }
                .accessibilityIdentifier("cleanup.state.emptyNoContent")
                footer
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var failedState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                chipsRow(enabled: false)
                ContentUnavailableView {
                    Label(CleanupCopy.failedTitle, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(CleanupCopy.failedBody)
                } actions: {
                    Button(CleanupCopy.tryAgain) {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("cleanup.retry")
                }
                .accessibilityIdentifier("cleanup.state.error")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var blockedScanState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                chipsRow(enabled: false)
                ContentUnavailableView {
                    Label(
                        CleanupCopy.blockedScanTitle,
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                } description: {
                    Text(CleanupCopy.blockedScanBody)
                } actions: {
                    Button(CleanupCopy.tryAgain) {
                        Task { await load() }
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("cleanup.state.blocked")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var blockedAccessState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(CleanupCopy.header)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ContentUnavailableView {
                    Label(CleanupCopy.blockedAccessTitle, systemImage: "lock")
                } description: {
                    Text(CleanupCopy.blockedAccessBody)
                } actions: {
                    if model.authorization == .notDetermined {
                        Button(CleanupCopy.allowAccess) {
                            Task {
                                model.authorization = await PhotoLibrary.requestAuthorization()
                                await load()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                    } else {
                        Button(CleanupCopy.openSettings) {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.openSettings")
                    }
                }
                .accessibilityIdentifier("cleanup.state.blocked")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    private var interruptedState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(CleanupCopy.header)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ContentUnavailableView {
                    Label(
                        CleanupCopy.blockedInterruptedTitle,
                        systemImage: "clock.arrow.circlepath"
                    )
                } description: {
                    Text(CleanupCopy.blockedInterruptedBody)
                } actions: {
                    Button(CleanupCopy.tryAgain) {
                        Task {
                            await model.reconcileCleanupMarkerIfNeeded()
                            await load()
                        }
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("cleanup.retry")
                }
                .accessibilityIdentifier("cleanup.state.blocked")
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - Bottom bar (select mode)

    private var actionBar: some View {
        VStack(spacing: 10) {
            if let batch = pendingBatch {
                VStack(alignment: .leading, spacing: 10) {
                    Text(ReviewCopy.batchQuestion(batch, count: selection.count))
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button(ReviewCopy.batchConfirm(batch, count: selection.count)) {
                            applyBatch(batch)
                        }
                        .buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.batch.confirm")
                        Button(CleanupCopy.cancel) {
                            pendingBatch = nil
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14)
                )
                .accessibilityIdentifier("cleanup.batch")
            }

            if let batchUndo {
                HStack(spacing: 12) {
                    Text(ReviewCopy.batchToast(batchUndo.decision, count: batchUndo.count))
                        .font(.subheadline)
                    Spacer()
                    Button("Undo") { undoBatch(batchUndo) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.undo")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14)
                )
            }

            if pendingBatch == nil {
                ReviewSelectionBar(
                    selectionCount: selection.count,
                    exportTitle: ContentExportCopy.exportButton(selection.count),
                    exportEnabled: ReviewCleanupAction.isEnabled(selection.count),
                    reviewEnabled: ReviewCleanupAction.isEnabled(selection.count),
                    onKeep: { backOut() },
                    onExport: { openExport() },
                    onReview: { openCleanup() }
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Paging and counts

    private func load() async {
        if isPreview {
            applyPreview()
            return
        }
        if model.cleanupMarkerPending {
            phase = .blockedInterrupted
            return
        }
        if model.isScanning {
            phase = .blockedScan
            return
        }
        guard model.hasFullPhotoAccess else {
            phase = .blockedAccess
            return
        }
        await loadFirstPage()
    }

    /// Reload the environment gate only; a scan or access change re-evaluates
    /// whether this surface may read at all.
    private func revalidateEnvironment() {
        guard !isPreview else { return }
        if model.isScanning { phase = .blockedScan; return }
        if !model.hasFullPhotoAccess { phase = .blockedAccess; return }
        if model.cleanupMarkerPending { phase = .blockedInterrupted; return }
        Task { await load() }
    }

    private func loadFirstPage() async {
        loadGeneration += 1
        let generation = loadGeneration
        let requestedChip = chip
        let requestedNoContent = showsNoContent
        if tiles.isEmpty { phase = .loading }

        async let countsResult = model.loadReviewSelectionCounts()
        async let pageResult: CleanupPage? = requestedNoContent
            ? model.loadCleanupPage(filter: .noContent, after: nil)
            : model.loadReviewChipPage(chip: requestedChip, after: nil)
        let loadedCounts = await countsResult
        let loadedPage = await pageResult
        guard generation == loadGeneration,
              requestedChip == chip,
              requestedNoContent == showsNoContent else { return }

        counts = loadedCounts
        countsFailed = loadedCounts == nil
        guard let loadedPage else {
            pageFailed = true
            cursor = nil
            hasMore = false
            // A never-scanned vault has no readable database yet; that is the
            // empty state, not a failure.
            phase = (loadedCounts == nil && model.stats.indexed == 0) ? .empty : .failed
            return
        }
        tiles = loadedPage.candidates
        cursor = loadedPage.nextCursor
        hasMore = loadedPage.hasMore
        pageFailed = false
        reconcileSelection()
        updatePhase()
    }

    private func loadNextPage() async {
        guard hasMore, !loadingNextPage, !pageFailed, let cursor else { return }
        loadingNextPage = true
        defer { loadingNextPage = false }
        let generation = loadGeneration
        let requestedChip = chip
        let requestedNoContent = showsNoContent
        let requestedCursor = cursor
        let page: CleanupPage? = requestedNoContent
            ? await model.loadCleanupPage(filter: .noContent, after: requestedCursor)
            : await model.loadReviewChipPage(chip: requestedChip, after: requestedCursor)
        guard generation == loadGeneration,
              requestedChip == chip,
              requestedNoContent == showsNoContent,
              self.cursor == requestedCursor else { return }
        guard let page else {
            pageFailed = true
            return
        }
        let existing = Set(tiles.map(\.assetID))
        tiles.append(contentsOf: page.candidates.filter { !existing.contains($0.assetID) })
        self.cursor = page.nextCursor
        hasMore = page.hasMore
        pageFailed = false
        reconcileSelection()
    }

    private func retryCurrent() async {
        pageFailed = false
        countsFailed = false
        if tiles.isEmpty {
            await loadFirstPage()
        } else if hasMore, let cursor {
            let generation = loadGeneration
            let requestedChip = chip
            let requestedNoContent = showsNoContent
            let page: CleanupPage? = requestedNoContent
                ? await model.loadCleanupPage(filter: .noContent, after: cursor)
                : await model.loadReviewChipPage(chip: requestedChip, after: cursor)
            guard generation == loadGeneration,
                  requestedChip == chip,
                  requestedNoContent == showsNoContent else { return }
            if let page {
                let existing = Set(tiles.map(\.assetID))
                tiles.append(contentsOf: page.candidates.filter { !existing.contains($0.assetID) })
                self.cursor = page.nextCursor
                hasMore = page.hasMore
            } else {
                pageFailed = true
            }
        } else {
            await loadFirstPage()
        }
    }

    private func updatePhase() {
        guard let counts else {
            phase = .failed
            return
        }
        guard counts.indexed > 0 else {
            phase = .empty
            return
        }
        let total = showsNoContent ? counts.noContent : counts.reviewable(for: chip)
        if total == 0 {
            if !showsNoContent && counts.reviewable == 0 && counts.noContent > 0 {
                phase = .emptyNoContent
            } else {
                phase = .emptyFilter
            }
            return
        }
        phase = .ready
    }

    // MARK: - Group changes

    /// A chip change in select mode clears the selection and acks and shows the
    /// shipped list-changed notice; outside select mode it is silent.
    private func changeChip(_ newChip: ReviewChip) {
        guard showsNoContent || chip != newChip else { return }
        let wasSelecting = selectMode
        showsNoContent = false
        chip = newChip
        resetGroup(notify: wasSelecting)
    }

    private func enterNoContentGroup() {
        guard !showsNoContent else { return }
        let wasSelecting = selectMode
        showsNoContent = true
        resetGroup(notify: wasSelecting)
    }

    private func resetGroup(notify: Bool) {
        clearSelection()
        pendingBatch = nil
        if notify { showNotice(CleanupCopy.listChangedNotice) }
        tiles = []
        cursor = nil
        hasMore = false
        pageFailed = false
        countsFailed = false
        phase = .loading
        Task { await loadFirstPage() }
    }

    // MARK: - Selection

    private func tapTile(_ tile: CleanupCandidate) {
        guard tile.hasContent else { return }
        if !selectMode {
            // Browse tap always lands on the text that must be read before
            // deleting: enter select mode, check this tile, open T1 for it.
            selectMode = true
            let change = selection.toggle(tile)
            if change.refused { showNotice(CleanupCopy.capNotice) }
            openCleanup(seeded: [tile.assetID])
            return
        }
        toggleSelection(tile)
    }

    private func toggleSelection(_ tile: CleanupCandidate) {
        guard tile.hasContent else { return }
        let change = selection.toggle(tile)
        if change.refused { showNotice(CleanupCopy.capNotice) }
    }

    /// Leaving select mode is in-memory only: no PhotoKit call, no vault write.
    private func backOut() {
        clearSelection()
        selectMode = false
        pendingBatch = nil
        noticeTask?.cancel()
        notice = nil
    }

    private func clearSelection() {
        selection.clear()
        selectAllGeneration += 1
        selectingAll = false
    }

    /// R1-5 no silent growth: a loaded tile whose decision or content changed is
    /// unchecked, its ack cleared, and the list-changed notice is shown.
    private func reconcileSelection() {
        let change = selection.reconcile(loaded: tiles)
        if change.changed { showNotice(CleanupCopy.listChangedNotice) }
    }

    private var effectiveCounts: ReviewSelectionCounts? {
        if let previewCounts { return previewCounts }
        return counts
    }

    private var selectAllTitle: String {
        if showsNoContent { return CleanupCopy.selectAll }
        guard let counts = effectiveCounts else { return CleanupCopy.selectAll }
        return ReviewChipSelectAll.title(chip: chip, counts: counts, selection: selection)
    }

    private var selectAllEnabled: Bool {
        if showsNoContent { return false }
        guard let counts = effectiveCounts else { return false }
        return ReviewChipSelectAll.isEnabled(chip: chip, counts: counts, selection: selection)
    }

    private var selectAllHint: String {
        if showsNoContent {
            return "No screenshots can be selected in this group."
        }
        if selectAllTitle == CleanupCopy.deselectAll {
            return "Clears the selection. Nothing is deleted."
        }
        return "Selects up to 50 reviewable screenshots in this chip."
    }

    private func runSelectAll() {
        if showsNoContent { return }
        guard let counts = effectiveCounts else { return }
        let activeChip = chip
        if selection.isComplete(
            filterCount: counts.reviewable(for: activeChip),
            filterKeptCount: counts.kept(for: activeChip)
        ) {
            _ = selection.deselectAll()
            return
        }

        // Newest is the shipped keyset order, so the bounded R1 walk covers the
        // whole chip. A non-default sort is display-only, so the fill comes from
        // the tiles the grid renders (still capped and still in-memory).
        if sort != .newest {
            let ordered = ReviewChipFiltering.ordered(
                tiles.filter(\.hasContent), sort: sort
            )
            let plan = CleanupSelectAll.Plan(
                candidates: ordered, stop: .exhausted, pagesRead: 1
            )
            handleSelectionChange(
                ReviewChipSelectAll.apply(
                    plan: plan, chip: activeChip, counts: counts, selection: &selection
                )
            )
            return
        }

        if isPreview {
            let plan = CleanupSelectAll.Plan(
                candidates: tiles.filter(\.hasContent), stop: .exhausted, pagesRead: 1
            )
            handleSelectionChange(
                ReviewChipSelectAll.apply(
                    plan: plan, chip: activeChip, counts: counts, selection: &selection
                )
            )
            return
        }

        guard !selectingAll else { return }
        selectingAll = true
        selectAllGeneration += 1
        let generation = selectAllGeneration
        Task { @MainActor in
            let plan = await CleanupSelectAll.walk(
                exactFilterCount: counts.reviewable(for: activeChip),
                room: Cleanup.maxSelectionCount - selection.count,
                alreadySelected: selection.identifiers,
                scope: { activeChip.includes($0.decision) }
            ) { cursor in
                await model.loadReviewChipPage(chip: activeChip, after: cursor)
            }
            guard generation == selectAllGeneration, chip == activeChip, selectMode else {
                return
            }
            selectingAll = false
            guard plan.stop == .cap || plan.stop == .exhausted else {
                // A failed or stalled read never grows or clears the selection.
                showNotice(CleanupCopy.failedBody)
                return
            }
            handleSelectionChange(
                ReviewChipSelectAll.apply(
                    plan: plan, chip: activeChip, counts: counts, selection: &selection
                )
            )
        }
    }

    private func handleSelectionChange(_ change: CleanupSelectionChange) {
        if let text = change.noticeText { showNotice(text) }
    }

    // MARK: - Tag updates

    private func applyBatch(_ decision: ReviewDecision) {
        let ids = selection.identifiers
        pendingBatch = nil
        guard !ids.isEmpty else { return }
        guard !isPreview else {
            clearSelection()
            selectMode = false
            return
        }
        var previous: [(assetID: String, decision: ReviewDecision?)] = []
        var leavesChip = false
        for id in ids {
            let current = tiles.first { $0.assetID == id }?.decision
            previous.append((id, current))
            if current != decision, !chip.includes(decision) { leavesChip = true }
            model.setDecision(decision, forAssetID: id)
        }
        let undo = BatchUndo(decision: decision, count: ids.count, previous: previous)
        clearSelection()
        selectMode = false
        showUndo(undo)
        // Chip counts and the active group are live after every change; a row
        // that left the chip is gone, never a stale tile.
        Task { await loadFirstPage() }
        if leavesChip { showNotice(CleanupCopy.listChangedNotice) }
    }

    private func undoBatch(_ undo: BatchUndo) {
        for entry in undo.previous {
            if let decision = entry.decision {
                model.setDecision(decision, forAssetID: entry.assetID)
            } else {
                model.clearDecision(forAssetID: entry.assetID)
            }
        }
        clearUndo()
        Task { await loadFirstPage() }
    }

    private func showUndo(_ undo: BatchUndo) {
        undoTask?.cancel()
        withAnimation(reduceMotion ? nil : .default) { batchUndo = undo }
        undoTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .default) { batchUndo = nil }
        }
    }

    private func clearUndo() {
        undoTask?.cancel()
        undoTask = nil
        withAnimation(reduceMotion ? nil : .default) { batchUndo = nil }
    }

    // MARK: - Cleanup and content-export handoff

    /// One combined Markdown file of the selected screenshots' text and saved
    /// cards. Read-only: no PhotoKit call, no vault write, no deletion.
    private func openExport() {
        guard ReviewCleanupAction.isEnabled(selection.count) else { return }
        let ids = orderedSelectionIDs()
        guard !ids.isEmpty else { return }
        exportRoute = ContentExportRoute(assetIDs: ids)
    }

    /// F6.15: open the existing text-review flow with exactly the selection.
    private func openCleanup(seeded ids: [String]? = nil) {
        guard ReviewCleanupAction.isEnabled(selection.count) else { return }
        cleanupSeedIDs = ids ?? orderedSelectionIDs()
        guard !cleanupSeedIDs.isEmpty else { return }
        showsCleanup = true
    }

    private func orderedSelectionIDs() -> [String] {
        var ids = tiles.map(\.assetID).filter { selection.contains($0) }
        ids += selection.identifiers.subtracting(ids).sorted()
        return ids
    }

    private func showNotice(_ text: String) {
        noticeTask?.cancel()
        withAnimation(reduceMotion ? nil : .default) { notice = text }
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .default) { notice = nil }
        }
    }

    private func start() async {
        if isPreview {
            applyPreview()
            return
        }
        await load()
    }

    // MARK: - Preview

    private var previewT1: Bool {
        #if DEBUG
        return preview?.screen == .t1Review
        #else
        return false
        #endif
    }

    /// F7: the `-review-cleanup-preview` evidence route renders the
    /// deterministic seeded T1 text-review screen (synthetic fixture inside
    /// CleanupView), not the select bar.
    @ViewBuilder
    private var seededT1: some View {
        #if DEBUG
        CleanupView(preview: CleanupPreview(screen: .review))
        #else
        EmptyView()
        #endif
    }

    #if DEBUG
    private var isPreview: Bool { preview != nil }
    private var previewCounts: ReviewSelectionCounts? {
        preview.map { _ in ReviewPreviewFixtures.selectionCounts }
    }

    private func applyPreview() {
        guard let preview, !previewApplied else { return }
        previewApplied = true
        sort = .newest
        counts = ReviewPreviewFixtures.selectionCounts
        switch preview.screen {
        case .list:
            chip = .default
            tiles = ReviewPreviewFixtures.group(.default)
        case .select:
            chip = .default
            tiles = ReviewPreviewFixtures.group(.default)
            selectMode = true
            selection.replaceSelection(
                ReviewPreviewFixtures.candidates(ReviewPreviewFixtures.selectIDs)
            )
        case .t1Review:
            break
        case .noContent:
            showsNoContent = true
            tiles = ReviewPreviewFixtures.noContentTiles
        }
        phase = .ready
    }
    #else
    private var isPreview: Bool { false }
    private var previewCounts: ReviewSelectionCounts? { nil }
    private func applyPreview() {}
    #endif
}

#if DEBUG
/// Preview route selector for the R2 review states. Synthetic rows only; never
/// reads PhotoKit, the vault, or real OCR text.
struct ReviewPreview: Identifiable, Equatable {
    enum Screen: String {
        /// Default Unreviewed chip on the paged grid.
        case list
        /// Select mode with a two-item selection and the three-slot bar.
        case select
        /// Seeded T1 text-review screen (the real CleanupView fixture).
        case t1Review
        /// The no-content group reached from the caption entry.
        case noContent
    }

    let screen: Screen
    var id: String { screen.rawValue }
}

enum ReviewPreviewFixtures {
    private static let base = Date(timeIntervalSince1970: 1_767_369_600)

    /// Eight synthetic tiles: four Unreviewed (one card-only), one Keep, one
    /// Needs a look, one Not useful, and one zero-content.
    static let tiles: [CleanupCandidate] = [
        CleanupCandidate(
            assetID: "synthetic-01", createdAt: base, score: 0.82, decision: nil,
            lineCount: 12, cardCount: 0, hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-02", createdAt: base.addingTimeInterval(-86_400),
            score: 0.55, decision: nil, lineCount: 5, cardCount: 0,
            hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-03", createdAt: base.addingTimeInterval(-172_800),
            score: 0.61, decision: nil, lineCount: 0, cardCount: 1,
            hasOCRText: false, hasCardContent: true
        ),
        CleanupCandidate(
            assetID: "synthetic-04", createdAt: base.addingTimeInterval(-259_200),
            score: 0.18, decision: nil, lineCount: 3, cardCount: 0,
            hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-05", createdAt: base.addingTimeInterval(-345_600),
            score: 0.91, decision: .keep, lineCount: 8, cardCount: 0,
            hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-06", createdAt: base.addingTimeInterval(-432_000),
            score: 0.42, decision: .review, lineCount: 3, cardCount: 0,
            hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-07", createdAt: base.addingTimeInterval(-518_400),
            score: 0.09, decision: .discard, lineCount: 2, cardCount: 0,
            hasOCRText: true, hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-08", createdAt: base.addingTimeInterval(-604_800),
            score: 0.04, decision: nil, lineCount: 0, cardCount: 0,
            hasOCRText: false, hasCardContent: false
        ),
    ]

    static let selectionCounts = ReviewSelectionCounts(
        reviewable: 7,
        reviewableUnreviewed: 4,
        reviewableKeep: 1,
        reviewableReview: 1,
        reviewableNotUseful: 1,
        savedCards: 1,
        noContent: 2
    )

    static let selectIDs = ["synthetic-01", "synthetic-03"]

    /// The zero-content tiles the no-content caption entry opens.
    static let noContentTiles: [CleanupCandidate] = [
        tiles[7],
        CleanupCandidate(
            assetID: "synthetic-09", createdAt: base.addingTimeInterval(-691_200),
            score: nil, decision: nil, lineCount: 0, cardCount: 0,
            hasOCRText: false, hasCardContent: false
        ),
    ]

    static func group(_ chip: ReviewChip) -> [CleanupCandidate] {
        tiles.filter { $0.hasContent && chip.includes($0.decision) }
    }

    static func candidates(_ ids: [String]) -> [CleanupCandidate] {
        ids.compactMap { id in tiles.first { $0.assetID == id } }
    }
}
#endif

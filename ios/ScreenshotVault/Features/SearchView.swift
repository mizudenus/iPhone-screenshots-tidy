import SwiftUI
import UIKit

/// Library search results: the rebuilt "Use case 01 — Search screenshots.
/// Review. Act." surface. A compact four-column thumbnail grid with sort/filter
/// chips in browse mode; Select mode (toolbar Select, or long-press a card)
/// turns cards into checkable tiles with tap or drag-to-select, `Export content`
/// (the combined plain-text half-sheet), and `Delete` (the existing text-review
/// deletion flow, never a direct delete). Tapping a card in browse mode opens
/// its detail screen with Previous/Next. Selection is in-memory through
/// `CleanupSelection` (50-cap, Kept rule).
///
/// LibraryView owns the system search bar, the debounce, and the settled
/// VoiceOver announcement; this view renders the result states and owns its
/// selection chrome. No filename or asset identifier is rendered or announced.
struct SearchResultsScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectMode = false
    @State private var selection = CleanupSelection()
    @State private var details: [String: SearchResultDetail] = [:]
    @State private var hydratedIDs: [String] = []
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var manualCheck: ManualCheckTarget?
    @State private var exportRoute: SearchExportRoute?
    @State private var showsCleanup = false
    @State private var cleanupSeedIDs: [String] = []
    @State private var tileFrames: [String: CGRect] = [:]
    @State private var sweep: SweepState?
    @State private var newestFirst = true
    @State private var sourceFilter: String?

    private static let gridSpace = "search.grid"

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    private struct ManualCheckTarget: Identifiable, Hashable {
        let context: ManualCheckContext
        var id: String { context.startID + "|" + context.query }
    }

    private struct SearchExportRoute: Identifiable {
        let id = UUID()
        let assetIDs: [String]
    }

    private struct SweepState {
        let mode: SearchSweepMode
        var visited: Set<String>
        var lastPoint: CGPoint
    }

    var body: some View {
        Group {
            if model.searchFailed {
                searchFailure
            } else if !model.searchResults.isEmpty {
                if visibleHits.isEmpty {
                    filteredEmpty
                } else {
                    resultsGrid
                }
            } else if model.isSearching {
                loadingState
            } else {
                noMatches
            }
        }
        .navigationTitle(SearchCopy.screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if selectMode && !visibleHits.isEmpty && !model.searchFailed {
                selectBar
            }
        }
        .navigationDestination(item: $manualCheck) { target in
            AssetDetailView(
                assetID: target.context.startID,
                manualCheck: target.context
            )
        }
        .navigationDestination(isPresented: $showsCleanup) {
            CleanupView(seededIDs: cleanupSeedIDs)
        }
        .sheet(item: $exportRoute) { route in
            ContentExportSheet(assetIDs: route.assetIDs)
        }
        .task(id: resultIDs) {
            await hydrateDetails(for: resultIDs)
        }
        .onChange(of: trimmedQuery) { _, _ in
            exitSelectMode()
            if sourceFilter != nil { sourceFilter = nil }
        }
        .onChange(of: newestFirst) { _, _ in
            exitSelectMode()
        }
        .onChange(of: sourceFilter) { _, _ in
            exitSelectMode()
        }
        .onChange(of: selectMode) { _, _ in
            sweep = nil
        }
        .onChange(of: manualCheck) { _, target in
            guard target == nil, !model.searchResults.isEmpty else { return }
            // Labels may have changed in Manual check; refresh the card meta.
            Task { await hydrateDetails(for: resultIDs, force: true) }
        }
        .onChange(of: showsCleanup) { _, showing in
            guard !showing else { return }
            Task { await refreshAfterCleanup() }
        }
        #if DEBUG
        .task { await runDebugPreviewIfRequested() }
        #endif
    }

    // MARK: - Derived state

    private var trimmedQuery: String {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resultIDs: [String] {
        model.searchResults.map(\.assetID)
    }

    private var visibleHits: [SearchHit] {
        SearchSelectionRules.orderedHits(
            model.searchResults,
            details: details,
            newestFirst: newestFirst,
            sourceApp: sourceFilter
        )
    }

    private var visibleIDs: [String] {
        visibleHits.map(\.assetID)
    }

    private var availableSources: [String] {
        SearchSelectionRules.availableSources(hits: model.searchResults, details: details)
    }

    private var orderedCandidates: [CleanupCandidate] {
        SearchSelectionRules.candidates(hits: visibleHits, details: details)
    }

    private func tileID(at point: CGPoint) -> String? {
        visibleIDs.first { tileFrames[$0]?.contains(point) == true }
    }

    // MARK: - States

    @ViewBuilder
    private var loadingState: some View {
        if model.showsSearchProgress {
            ProgressView("Searching indexed text…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("search.state.loading")
        } else {
            // Fast searches resolve before the 150 ms spinner threshold.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var resultsGrid: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                chipsRow
                resultsMeta
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(visibleHits) { hit in
                        SearchResultCard(
                            hit: hit,
                            detail: details[hit.assetID],
                            selectMode: selectMode,
                            selected: selection.contains(hit.assetID),
                            onTap: { handleTap(hit) },
                            onLongPress: {
                                if !selectMode { enterSelectMode() }
                            }
                        )
                        .background(
                            GeometryReader { proxy in
                                Color.clear.preference(
                                    key: SearchTileFramesKey.self,
                                    value: [hit.assetID: proxy.frame(in: .named(Self.gridSpace))]
                                )
                            }
                        )
                    }
                }
                .accessibilityIdentifier("search.state.results")
                resultsFooter
            }
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, selectMode ? 12 : 24)
            .coordinateSpace(name: Self.gridSpace)
            .onPreferenceChange(SearchTileFramesKey.self) { frames in
                if tileFrames != frames { tileFrames = frames }
            }
            .background(
                SweepPanRecognizer(
                    isActive: selectMode,
                    onBegan: { handleSweepBegan(at: $0) },
                    onMoved: { handleSweepMoved(to: $0) },
                    onEnded: { handleSweepEnded() }
                )
            )
        }
        .background(Color(.systemGroupedBackground))
        .animation(.snappy(duration: 0.22), value: selectMode)
    }

    // MARK: - Sort / filter chips

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chipLabel(icon: "square.grid.2x2", text: SearchCopy.chipsScreenshots, active: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("search.chip.screenshots")

                Menu {
                    Button {
                        newestFirst = true
                    } label: {
                        sortMenuLabel(SearchCopy.chipsNewest, selected: newestFirst)
                    }
                    Button {
                        newestFirst = false
                    } label: {
                        sortMenuLabel(SearchCopy.chipsOldest, selected: !newestFirst)
                    }
                } label: {
                    chipLabel(
                        icon: nil,
                        text: newestFirst ? SearchCopy.chipsNewest : SearchCopy.chipsOldest,
                        active: false,
                        trailingChevron: true
                    )
                }
                .accessibilityIdentifier("search.chip.sort")

                Menu {
                    Button {
                        sourceFilter = nil
                    } label: {
                        sortMenuLabel(SearchCopy.filtersAllSources, selected: sourceFilter == nil)
                    }
                    ForEach(availableSources, id: \.self) { app in
                        Button {
                            sourceFilter = app
                        } label: {
                            sortMenuLabel(app, selected: sourceFilter == app)
                        }
                    }
                } label: {
                    chipLabel(
                        icon: "line.3.horizontal.decrease",
                        text: SearchCopy.filtersChip(activeCount: sourceFilter == nil ? 0 : 1),
                        active: sourceFilter != nil
                    )
                }
                .accessibilityIdentifier("search.chip.filters")
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder
    private func sortMenuLabel(_ text: String, selected: Bool) -> some View {
        if selected {
            Label(text, systemImage: "checkmark")
        } else {
            Text(text)
        }
    }

    private func chipLabel(
        icon: String?,
        text: String,
        active: Bool,
        trailingChevron: Bool = false
    ) -> some View {
        HStack(spacing: 5) {
            if let icon {
                Image(systemName: icon)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(.semibold))
            if trailingChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
            }
        }
        .foregroundStyle(active ? Color.accentColor : Color.primary)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(minHeight: 32)
        .background(
            active ? Color.accentColor.opacity(0.14) : Color(.secondarySystemGroupedBackground),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    active ? Color.accentColor.opacity(0.5) : Color(.separator).opacity(0.5),
                    lineWidth: 1
                )
        }
    }

    private var resultsMeta: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if model.isSearching {
                HStack(spacing: 6) {
                    Text(SearchCopy.header(count: visibleHits.count, query: trimmedQuery))
                        .font(.subheadline.weight(.semibold))
                    ProgressView()
                        .controlSize(.mini)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("search.resultsHeader")
            } else {
                Text(SearchCopy.header(count: visibleHits.count, query: trimmedQuery))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("search.resultsHeader")
            }
            Spacer(minLength: 8)
            Text(selectMode ? SearchCopy.resultsMetaSelect : SearchCopy.resultsMetaBrowse)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("search.resultsMeta")
        }
        .padding(.top, 2)
    }

    /// Footers below the last card: partial index (S3f) and provenance.
    private var resultsFooter: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.stats.pending > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Still scanning — \(model.stats.pending) screenshots aren't searchable yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("View scan") {
                        model.showsScanSheet = true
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
        .padding(.top, 4)
    }

    private var filteredEmpty: some View {
        ContentUnavailableView {
            Label("No results from this source", systemImage: "line.3.horizontal.decrease.circle")
        } description: {
            Text("No screenshot in these results is labeled “\(sourceFilter ?? "")”.")
        } actions: {
            Button("Show all sources") {
                sourceFilter = nil
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("search.filter.clear")
        }
        .accessibilityIdentifier("search.state.filteredEmpty")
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
            Button("Clear Search") {
                model.query = ""
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("search.clear")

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

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if !visibleHits.isEmpty && !model.searchFailed {
            if selectMode {
                ToolbarItem(placement: .topBarLeading) {
                    Button(SearchCopy.cancel) {
                        exitSelectMode()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("search.select.cancel")
                }
                ToolbarItem(placement: .principal) {
                    Text(SearchCopy.selectionTitle(selection.count))
                        .font(.headline)
                        .accessibilityIdentifier("search.select.title")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(
                        SearchSelectionRules.middleTitle(
                            selection: selection, ordered: orderedCandidates
                        )
                    ) {
                        toggleSelectAll()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("search.select.all")
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(SearchCopy.select) {
                        enterSelectMode()
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("search.select")
                    .accessibilityHint("Select several results to export content or review deletion. Touch and hold a card to start selecting.")
                }
            }
        }
    }

    // MARK: - Select bar

    private var selectBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("search.select.notice")
            }
            HStack(alignment: .center, spacing: 12) {
                Text(SearchCopy.selectedOf(selection.count, total: visibleHits.count))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("search.select.count")
                Spacer(minLength: 8)
            }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    exportButton
                    deleteButton
                }
            } else {
                HStack(spacing: 12) {
                    exportButton
                    deleteButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
        .accessibilityIdentifier("search.select.bar")
    }

    private var exportButton: some View {
        Button {
            openExport()
        } label: {
            Text(SearchCopy.exportAction)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selection.isEmpty)
        .accessibilityIdentifier("search.select.export")
        .accessibilityHint("Opens the export sheet for the selected screenshots' recognized text as one file. Nothing is deleted.")
    }

    private var deleteButton: some View {
        Button {
            openDelete()
        } label: {
            Text(SearchCopy.deleteAction)
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .disabled(selection.isEmpty)
        .accessibilityIdentifier("search.select.delete")
        .accessibilityHint(SearchCopy.deleteHint)
    }

    // MARK: - Drag to select

    private func handleSweepBegan(at point: CGPoint) {
        guard selectMode, !model.isSearching else { return }
        guard let startID = tileID(at: point),
              orderedCandidates.contains(where: { $0.assetID == startID }) else { return }
        let mode = SearchSelectionRules.sweepMode(
            startSelected: selection.contains(startID)
        )
        sweep = SweepState(mode: mode, visited: [startID], lastPoint: point)
        applySweep(to: [startID], mode: mode)
    }

    private func handleSweepMoved(to point: CGPoint) {
        guard selectMode, !model.isSearching, var state = sweep else { return }
        let ids = SearchSelectionRules.tileIDs(
            alongFrom: state.lastPoint,
            to: point,
            frames: tileFrames,
            ordered: visibleIDs
        ).filter { !state.visited.contains($0) }
        if !ids.isEmpty {
            state.visited.formUnion(ids)
            applySweep(to: ids, mode: state.mode)
        }
        state.lastPoint = point
        sweep = state
    }

    private func handleSweepEnded() {
        sweep = nil
    }

    private func applySweep(to ids: [String], mode: SearchSweepMode) {
        guard !ids.isEmpty else { return }
        var updated = selection
        let change = SearchSelectionRules.sweep(
            selection: &updated,
            ordered: orderedCandidates,
            mode: mode,
            visiting: Set(ids)
        )
        selection = updated
        if let text = change.noticeText { showNotice(text) }
    }

    // MARK: - Actions

    private func handleTap(_ hit: SearchHit) {
        if selectMode {
            guard let candidate = orderedCandidates.first(where: { $0.assetID == hit.assetID }) else {
                return
            }
            var updated = selection
            let change = updated.toggle(candidate)
            selection = updated
            if let text = change.noticeText { showNotice(text) }
            return
        }
        openManual(for: hit.assetID, cameFromSelect: false)
    }

    private func enterSelectMode() {
        guard !visibleHits.isEmpty else { return }
        model.recordRecentSearch(trimmedQuery)
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
        )
        selectMode = true
    }

    private func exitSelectMode() {
        selectMode = false
        _ = selection.deselectAll()
        clearNotice()
        sweep = nil
    }

    private func toggleSelectAll() {
        let ordered = orderedCandidates
        if SearchSelectionRules.middleTitle(selection: selection, ordered: ordered)
            == SearchCopy.clearAll {
            _ = selection.deselectAll()
            clearNotice()
            return
        }
        var updated = selection
        let change = SearchSelectionRules.selectAll(selection: &updated, ordered: ordered)
        selection = updated
        if let text = change.noticeText { showNotice(text) }
    }

    private func openManual(for id: String, cameFromSelect: Bool) {
        model.recordRecentSearch(trimmedQuery)
        let ids = visibleIDs.isEmpty || !visibleIDs.contains(id) ? [id] : visibleIDs
        manualCheck = ManualCheckTarget(
            context: ManualCheckContext(
                assetIDs: ids,
                startID: id,
                query: trimmedQuery,
                cameFromSelect: cameFromSelect
            )
        )
    }

    private func openExport() {
        let ids = SearchSelectionRules.selectedIDs(
            selection: selection, ordered: orderedCandidates
        )
        guard !ids.isEmpty else { return }
        exportRoute = SearchExportRoute(assetIDs: ids)
    }

    private func openDelete() {
        let ids = SearchSelectionRules.selectedIDs(
            selection: selection, ordered: orderedCandidates
        )
        guard !ids.isEmpty else { return }
        cleanupSeedIDs = ids
        showsCleanup = true
    }

    private func refreshAfterCleanup() async {
        exitSelectMode()
        model.search(model.query)
        for _ in 0..<50 where model.isSearching {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard !resultIDs.isEmpty else { return }
        await hydrateDetails(for: resultIDs, force: true)
    }

    private func showNotice(_ text: String) {
        noticeTask?.cancel()
        withAnimation { notice = text }
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { notice = nil }
        }
    }

    private func clearNotice() {
        noticeTask?.cancel()
        noticeTask = nil
        notice = nil
    }

    // MARK: - Details

    private func hydrateDetails(for ids: [String], force: Bool = false) async {
        guard !ids.isEmpty else {
            if hydratedIDs.isEmpty || !details.isEmpty {
                details = [:]
                hydratedIDs = []
            }
            return
        }
        if !force, ids == hydratedIDs, details.count >= ids.count { return }
        if !hydratedIDs.isEmpty, hydratedIDs != ids {
            exitSelectMode()
        }
        if let loaded = await model.loadSearchResultDetails(for: ids) {
            guard ids == resultIDs else { return }
            details = Dictionary(uniqueKeysWithValues: loaded.map { ($0.assetID, $0) })
        }
        guard ids == resultIDs else { return }
        hydratedIDs = ids
    }

    // MARK: - DEBUG previews

    #if DEBUG
    /// `-search-select-preview`, `-search-single-preview`,
    /// `-search-manual-preview`, `-search-export-preview`, and
    /// `-search-delete-preview` drive the rebuilt states over the simulator's
    /// own index (RootView sets the query). Evidence only; no deletion runs
    /// without a person confirming.
    private func runDebugPreviewIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        let modes = [
            "-search-select-preview", "-search-single-preview",
            "-search-manual-preview", "-search-export-preview",
            "-search-delete-preview",
        ]
        guard modes.contains(where: { arguments.contains($0) }) else { return }

        var waited = 0
        while (model.searchResults.isEmpty || details.count < model.searchResults.count)
            && waited < 80 {
            try? await Task.sleep(nanoseconds: 250_000_000)
            waited += 1
        }
        guard !model.searchResults.isEmpty else { return }

        if arguments.contains("-search-manual-preview") {
            openManual(for: model.searchResults[0].assetID, cameFromSelect: false)
            return
        }

        enterSelectMode()
        let ordered = orderedCandidates
        let count = arguments.contains("-search-select-preview")
            ? min(4, ordered.count) : min(1, ordered.count)
        var updated = selection
        for candidate in ordered.prefix(count) {
            _ = updated.toggle(candidate)
        }
        selection = updated

        if arguments.contains("-search-export-preview") { openExport() }
        if arguments.contains("-search-delete-preview") { openDelete() }
    }
    #endif
}

/// Horizontal-only pan recognizer for drag-select. A SwiftUI `DragGesture`
/// inside the scroll view swallows vertical pans on device, so this attaches a
/// UIKit pan to the enclosing `UIScrollView` that begins only for horizontal
/// drags; vertical drags stay with the scroll view's own pan, keeping scroll.
/// The probe fills the grid VStack, so `location(in: probe)` is already in the
/// `search.grid` coordinate space used by the tile frames.
private struct SweepPanRecognizer: UIViewRepresentable {
    let isActive: Bool
    let onBegan: (CGPoint) -> Void
    let onMoved: (CGPoint) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.coordinator = context.coordinator
        context.coordinator.probe = view
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isActive = isActive
        coordinator.onBegan = onBegan
        coordinator.onMoved = onMoved
        coordinator.onEnded = onEnded
        coordinator.installIfNeeded()
    }

    static func dismantleUIView(_ uiView: ProbeView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class ProbeView: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            coordinator?.installIfNeeded()
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            coordinator?.installIfNeeded()
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isActive = false
        var onBegan: ((CGPoint) -> Void)?
        var onMoved: ((CGPoint) -> Void)?
        var onEnded: (() -> Void)?
        weak var probe: ProbeView?
        private var recognizer: UIPanGestureRecognizer?

        func installIfNeeded() {
            guard recognizer == nil, let probe else { return }
            var ancestor: UIView? = probe.superview
            while let current = ancestor, !(current is UIScrollView) {
                ancestor = current.superview
            }
            guard let scrollView = ancestor as? UIScrollView else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delaysTouchesBegan = false
            pan.delegate = self
            scrollView.addGestureRecognizer(pan)
            recognizer = pan
        }

        func uninstall() {
            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isActive, let pan = gestureRecognizer as? UIPanGestureRecognizer else {
                return false
            }
            var translation = pan.translation(in: pan.view)
            if abs(translation.x) + abs(translation.y) < 1 {
                let velocity = pan.velocity(in: pan.view)
                translation = CGPoint(x: velocity.x / 100, y: velocity.y / 100)
            }
            let horizontal = abs(translation.x)
            let vertical = abs(translation.y)
            return horizontal > vertical * 1.5 && horizontal > 6
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }

        @objc private func handle(_ pan: UIPanGestureRecognizer) {
            guard let probe else { return }
            let point = pan.location(in: probe)
            switch pan.state {
            case .began:
                onBegan?(point)
            case .changed:
                onMoved?(point)
            case .ended, .cancelled, .failed:
                onEnded?()
            default:
                break
            }
        }
    }
}

private struct SearchTileFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// One compact thumbnail card in the three-column grid: screenshot thumbnail,
/// source-app label (never a filename), and date. In select mode the same tap
/// toggles the in-memory selection and the thumbnail shows a check ring.
private struct SearchResultCard: View {
    let hit: SearchHit
    let detail: SearchResultDetail?
    let selectMode: Bool
    let selected: Bool
    let onTap: () -> Void
    let onLongPress: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 3) {
                thumbnail
                Text(SearchCopy.cardCaption(sourceApp: detail?.sourceApp, date: hit.createdAt))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                onLongPress()
            }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(
            selectMode ? (selected ? SearchCopy.selectedValue : SearchCopy.notSelectedValue) : ""
        )
        .accessibilityHint(selectMode ? SearchCopy.toggleHint : SearchCopy.browseHint)
        .accessibilityAddTraits(selected && selectMode ? .isSelected : [])
        .accessibilityIdentifier("search.resultCard")
    }

    private var thumbnail: some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .overlay {
                GeometryReader { proxy in
                    AssetThumbnail(assetID: hit.assetID, size: proxy.size)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected && selectMode ? Color.accentColor : Color.black.opacity(0.06),
                        lineWidth: selected && selectMode ? 2.5 : 1
                    )
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                if selectMode {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 18, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            Color.white,
                            selected ? Color.accentColor : Color.black.opacity(0.45)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
    }

    private var accessibilityLabel: String {
        var label = SearchCopy.cardAccessibilityLabel(date: hit.createdAt, snippet: hit.snippet)
        if hit.matchCount > 1 {
            label += ". \(hit.matchCount) matching lines"
        }
        return label
    }
}

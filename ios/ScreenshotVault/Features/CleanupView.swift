import SwiftUI
import UIKit

/// C0/T1/T2/C1/C2 — Phase 4 reviewed deletion (spec §3, C-DEL-1…7).
///
/// R1: the screen is a Photos-like grid over every reviewable screenshot, not
/// a two-class list. The decision and score never grant or deny eligibility;
/// only non-whitespace OCR text or a non-empty saved card does. Selection is
/// in-memory and capped at 50. Nothing is deleted automatically. The single
/// `performChanges` call lives in `PhotoLibrary.deleteConfirmedAssets`.
struct CleanupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    #if DEBUG
    /// UI-evidence fixture: synthetic candidates and cards only, no PhotoKit
    /// read, no real OCR, no vault row. Inert in Release.
    var preview: CleanupPreview? = nil
    #endif

    /// R2 (F6.15): Review seeds the flow with exactly those selected
    /// identifiers and opens text review directly. Nil keeps the R1 grid entry.
    /// The seed is a list of internal identifiers only — no content, no
    /// decision, and nothing persisted.
    var seededIDs: [String]? = nil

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
        case running(Int)
        case result
    }

    @State private var phase: Phase = .loading
    @State private var filter: CleanupFilter = .all
    @State private var candidates: [CleanupCandidate] = []
    @State private var counts: CleanupGridCounts?
    @State private var cursor: CleanupPageCursor?
    @State private var hasMore = false
    @State private var loadingNextPage = false
    @State private var pageFailed = false
    @State private var countsFailed = false
    @State private var selectMode = false
    /// In-memory, session-only selection + acknowledgements. Cleared on
    /// deselect, filter change, back-out, and relaunch (C-DEL-2).
    @State private var selection = CleanupSelection()
    /// True while a tapped Select All walks the filter's pages (Sentinel O-1).
    /// In-memory only; it never deletes or persists anything.
    @State private var selectingAll = false
    /// Bumped by every filter change, back-out, and Select All tap so a stale
    /// page walk can never apply onto a different filter or a cleared selection.
    @State private var selectAllGeneration = 0
    @State private var preparingReview = false
    @State private var batch: CleanupBatch?
    @State private var showReview = false
    /// The reviewed snapshot the confirmation alert names. The run re-checks
    /// this same snapshot after the alert (C4-1).
    @State private var confirmBatch: CleanupBatch?
    @State private var confirmCount = 0
    @State private var showConfirm = false
    @State private var summary: CleanupRunSummary?
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var loadGeneration = 0
    @State private var previewApplied = false
    @State private var didAutoConfirm = false
    @State private var seededApplied = false

    /// True when Review pushed this flow with an explicit selection.
    private var isSeeded: Bool {
        if let seededIDs { return !seededIDs.isEmpty }
        return false
    }

    var body: some View {
        Group {
            switch phase {
            case .loading:
                loadingState
            case .ready:
                readyContent
            case .empty:
                messageState(
                    title: CleanupCopy.emptyTitle,
                    body: CleanupCopy.emptyBody,
                    symbol: "photo.on.rectangle",
                    identifier: "cleanup.state.empty",
                    filtersEnabled: false,
                    showFilters: false
                )
            case .emptyFilter:
                messageState(
                    title: CleanupCopy.emptyFilterTitle,
                    body: CleanupCopy.emptyFilterBody,
                    symbol: "line.3.horizontal.decrease.circle",
                    identifier: "cleanup.state.emptyFilter",
                    filtersEnabled: true,
                    showFilters: true
                )
            case .emptyNoContent:
                messageState(
                    title: CleanupCopy.emptyNoContentTitle,
                    body: CleanupCopy.emptyNoContentBody,
                    symbol: "text.badge.xmark",
                    identifier: "cleanup.state.emptyNoContent",
                    filtersEnabled: true,
                    showFilters: true
                )
            case .failed:
                failedState
            case .blockedScan:
                blockedScanState
            case .blockedAccess:
                blockedAccessState
            case .blockedInterrupted:
                interruptedState
            case .running(let count):
                runningState(count)
            case .result:
                resultState
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemGroupedBackground))
        .navigationTitle(navigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isRunning)
        .toolbar {
            if phase == .ready {
                ToolbarItem(placement: .topBarTrailing) {
                    if selectMode {
                        Button(CleanupCopy.done) {
                            backOut()
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.toolbar.done")
                    } else {
                        Button(CleanupCopy.select) {
                            selectMode = true
                        }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.toolbar.select")
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if phase == .ready && selectMode {
                bottomBar
            }
        }
        .task { await load() }
        .onChange(of: model.scanState) { _, _ in revalidateEnvironment() }
        .onChange(of: model.authorization) { _, _ in revalidateEnvironment() }
        .onChange(of: model.cleanupMarkerPending) { _, _ in revalidateEnvironment() }
        .sheet(isPresented: $showReview) {
            reviewSheet
        }
        .accessibilityIdentifier("cleanup.screen")
    }

    private var isRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    private var navigationTitle: String {
        if phase == .ready && selectMode {
            return CleanupCopy.selectedTitle(selection.count)
        }
        return CleanupCopy.screenTitle
    }

    private var gridColumns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 8),
            count: gridColumnCount
        )
    }

    private var gridColumnCount: Int {
        switch dynamicTypeSize {
        case .accessibility3, .accessibility4, .accessibility5:
            return 2
        default:
            return 3
        }
    }

    // MARK: - C0 chrome

    private var readyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                filterRow(enabled: true)
                if filter == .noContent {
                    Text(CleanupCopy.noContentFilterCaption)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                LazyVGrid(columns: gridColumns, spacing: 8) {
                    ForEach(candidates) { candidate in
                        gridTile(candidate)
                            .onAppear {
                                if candidate.assetID == candidates.last?.assetID {
                                    Task { await loadNextPage() }
                                }
                            }
                    }
                }
                .accessibilityIdentifier("cleanup.list")

                if pageFailed || countsFailed {
                    failureLine
                }

                if hasMore && !pageFailed {
                    HStack {
                        Spacer()
                        ProgressView()
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .onAppear {
                        Task { await loadNextPage() }
                    }
                }

                if !selectMode {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(CleanupCopy.browseFooterLine)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(CleanupCopy.footer)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 4)
                    .accessibilityIdentifier("cleanup.footer.line")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .accessibilityIdentifier("cleanup.list")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CleanupCopy.header)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let counts {
                if filter == .noContent {
                    Text(CleanupCopy.noContentCaption(counts.total(for: filter)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("cleanup.counts")
                } else {
                    Text(CleanupCopy.countCaption(
                        ready: counts.total(for: filter),
                        cards: counts.savedCardScreenshots(for: filter)
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleanup.counts")
                    if counts.noContent > 0 {
                        Text(CleanupCopy.noContentCaption(counts.noContent))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("cleanup.notice")
            }
        }
    }

    private func filterRow(enabled: Bool) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(CleanupFilter.allCases, id: \.rawValue) { item in
                    Button {
                        changeFilter(to: item)
                    } label: {
                        Text(item.title)
                            .font(.subheadline.weight(filter == item ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .frame(minHeight: 44)
                            .foregroundStyle(filter == item ? Color.white : Color.primary)
                            .background(
                                filter == item ? Color.accentColor : Color(.secondarySystemFill),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!enabled)
                    .accessibilityIdentifier(item.identifier)
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.hidden)
    }

    private func gridTile(_ candidate: CleanupCandidate) -> some View {
        let selected = selection.contains(candidate.assetID)
        let isNoContent = !candidate.hasContent
        return ZStack(alignment: .topTrailing) {
            Button {
                tapTile(candidate)
            } label: {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        GeometryReader { proxy in
                            thumbnail(candidate.assetID, size: proxy.size)
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        tileBadges(candidate, isNoContent: isNoContent)
                            .padding(6)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .disabled(isNoContent)
            .accessibilityIdentifier(
                isNoContent ? "cleanup.grid.tile.nocontent" : "cleanup.grid.tile"
            )
            .accessibilityLabel(tileLabel(candidate, isNoContent: isNoContent))
            .accessibilityValue(
                selectMode && !isNoContent
                    ? (selected ? "Selected" : "Not selected")
                    : ""
            )
            .accessibilityHint(
                isNoContent
                    ? ""
                    : (selectMode
                        ? "Double-tap to select or deselect."
                        : "Double-tap to review.")
            )

            if selectMode && !isNoContent {
                Button {
                    toggleTile(candidate)
                } label: {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(
                            Color.white,
                            selected ? Color.accentColor : Color.black.opacity(0.4)
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(2)
                .accessibilityIdentifier("cleanup.grid.tile.select")
                .accessibilityLabel(selected ? "Deselect screenshot" : "Select screenshot")
                .accessibilityValue(selected ? "Selected" : "Not selected")
            }
        }
    }

    @ViewBuilder
    private func tileBadges(
        _ candidate: CleanupCandidate, isNoContent: Bool
    ) -> some View {
        HStack(spacing: 4) {
            if isNoContent {
                badge(CleanupCopy.noContentBadge)
            } else {
                if candidate.hasCardContent {
                    badge(CleanupCopy.cardBadge)
                }
                if candidate.isKept {
                    badge(CleanupCopy.keptBadge)
                }
            }
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(.thinMaterial, in: Capsule())
    }

    private func tileLabel(
        _ candidate: CleanupCandidate, isNoContent: Bool
    ) -> String {
        if isNoContent {
            return "\(dateText(candidate.createdAt)). No text to review. Not available."
        }
        var parts = ["\(dateText(candidate.createdAt)).", candidate.decisionLabel + "."]
        if candidate.hasCardContent {
            parts.append(CleanupCopy.cardBadge + ".")
        }
        if candidate.isKept {
            parts.append(CleanupCopy.keptBadge + ".")
        }
        parts.append(selectMode ? "Reviewable." : "Reviewable. Double-tap to review.")
        return parts.joined(separator: " ")
    }

    private func dateText(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "No date"
    }

    @ViewBuilder
    private func thumbnail(_ assetID: String, size: CGSize) -> some View {
        if usesPreviewFixtures {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(.tertiarySystemFill))
                .frame(width: size.width, height: size.height)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
        } else {
            AssetThumbnail(assetID: assetID, size: size)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    // MARK: - Bottom action bar

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.selectionCount(selection.count))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cleanup.selectionCount")

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    keepButton
                    middleButton
                    reviewButton
                }
            } else {
                HStack(spacing: 12) {
                    keepButton
                    Spacer(minLength: 4)
                    middleButton
                    Spacer(minLength: 4)
                    reviewButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityIdentifier("cleanup.bottombar")
    }

    private var keepButton: some View {
        Button(CleanupCopy.keep) {
            backOut()
        }
        .frame(minHeight: 44)
        .accessibilityIdentifier("cleanup.bottombar.keep")
        .accessibilityHint("Clears the selection. Nothing is deleted.")
    }

    private var middleButton: some View {
        Button(middleButtonTitle) {
            middleAction()
        }
        .frame(minHeight: 44)
        .disabled(!canUseMiddleButton)
        .accessibilityIdentifier("cleanup.bottombar.selectAll")
        .accessibilityHint(middleButtonHint)
    }

    private var reviewButton: some View {
        Button {
            Task { await openReview() }
        } label: {
            Text(CleanupCopy.reviewButton(selection.count))
                .font(.headline)
                .frame(minHeight: 44)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selection.isEmpty || preparingReview)
        .accessibilityIdentifier("cleanup.bottombar.review")
    }

    private var middleButtonTitle: String {
        guard let counts else { return CleanupCopy.selectAll }
        return selection.middleActionTitle(
            filterCount: counts.total(for: filter),
            filterKeptCount: counts.keptCount(for: filter)
        )
    }

    private var canUseMiddleButton: Bool {
        guard !preparingReview, !selectingAll else { return false }
        if let counts,
           selection.isComplete(
               filterCount: counts.total(for: filter),
               filterKeptCount: counts.keptCount(for: filter)
           ) {
            return true
        }
        guard filter != .noContent, let counts,
              !countsFailed, !pageFailed else { return false }
        return counts.eligibleNonKept(for: filter) > 0
    }

    private var middleButtonHint: String {
        if middleButtonTitle == CleanupCopy.deselectAll {
            return "Clears the selection. Nothing is deleted."
        }
        if filter == .noContent {
            return "No screenshots can be selected in this filter."
        }
        return "Selects up to 50 reviewable screenshots in this filter."
    }

    private func middleAction() {
        guard let counts else { return }
        if selection.isComplete(
            filterCount: counts.total(for: filter),
            filterKeptCount: counts.keptCount(for: filter)
        ) {
            _ = selection.deselectAll()
            return
        }
        let requestedFilter = filter
        let exactCount = counts.total(for: requestedFilter)
        let exactKept = counts.keptCount(for: requestedFilter)

        // Preview fixtures are already in memory; no database read.
        if usesPreviewFixtures {
            let change = selection.selectAll(
                candidates,
                filter: requestedFilter,
                exactFilterCount: exactCount,
                exactFilterKeptCount: exactKept
            )
            handleSelectionChange(change)
            return
        }

        guard !selectingAll else { return }
        selectingAll = true
        selectAllGeneration += 1
        let generation = selectAllGeneration
        // Sentinel O-1: a Kept-dense first page must not under-fill while
        // claiming the cap. Walk the filter's shipped order until the cap or
        // the end. Still in-memory selection only: no PhotoKit, no vault write,
        // no marker.
        Task { @MainActor in
            let plan = await CleanupSelectAll.walk(
                filter: requestedFilter,
                exactFilterCount: exactCount,
                room: Cleanup.maxSelectionCount - selection.count,
                alreadySelected: selection.identifiers
            ) { cursor in
                await model.loadCleanupPage(filter: requestedFilter, after: cursor)
            }
            guard generation == selectAllGeneration,
                  filter == requestedFilter, selectMode else { return }
            selectingAll = false
            // Spec §3.3.5: a failed page read keeps the loaded tiles and the
            // current selection and shows the failure line with Try Again. It
            // never applies a partial set. A stalled walk is the same story.
            guard plan.stop == .cap || plan.stop == .exhausted else {
                pageFailed = true
                return
            }
            let change = selection.selectAll(
                plan.candidates,
                filter: requestedFilter,
                exactFilterCount: exactCount,
                exactFilterKeptCount: exactKept
            )
            handleSelectionChange(change)
        }
    }

    private var failureLine: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(CleanupCopy.failedBody)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(CleanupCopy.tryAgain) {
                Task { await retryCurrent() }
            }
            .frame(minHeight: 44)
            .accessibilityIdentifier("cleanup.retry")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10)
        )
    }

    // MARK: - States

    private var loadingState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                filterRow(enabled: false)
                VStack(spacing: 12) {
                    ProgressView()
                    Text(CleanupCopy.loadingText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 44)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
        .accessibilityElement(children: .contain)
    }

    private func messageState(
        title: String,
        body: String,
        symbol: String,
        identifier: String,
        filtersEnabled: Bool,
        showFilters: Bool
    ) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if showFilters {
                    filterRow(enabled: filtersEnabled)
                }
                ContentUnavailableView {
                    Label(title, systemImage: symbol)
                } description: {
                    Text(body)
                }
                .accessibilityIdentifier(identifier)
                .padding(.top, 12)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
        }
    }

    private var failedState: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            filterRow(enabled: false)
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
        .padding(.top, 12)
    }

    private var blockedScanState: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            filterRow(enabled: false)
            ContentUnavailableView {
                Label(CleanupCopy.blockedScanTitle, systemImage: "arrow.triangle.2.circlepath")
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
        .padding(.top, 12)
    }

    private var blockedAccessState: some View {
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

    private var interruptedState: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(CleanupCopy.header)
                .font(.footnote)
                .foregroundStyle(.secondary)
            ContentUnavailableView {
                Label(CleanupCopy.blockedInterruptedTitle, systemImage: "clock.arrow.circlepath")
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

    private func runningState(_ count: Int) -> some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(CleanupCopy.running(count))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cleanup.progress")
    }

    @ViewBuilder
    private var resultState: some View {
        if let summary {
            let copy = CleanupCopy.result(summary)
            ScrollView {
                VStack(spacing: 14) {
                    Image(systemName: resultSymbol(summary))
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text(copy.title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    if let body = copy.body {
                        Text(body)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if copy.retryStayed {
                        Button(CleanupCopy.tryAgain) {
                            Task { await retryStayed(summary) }
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.result.retry")
                    }
                    if copy.retryIndex {
                        Button(CleanupCopy.tryAgain) {
                            Task { await retryIndex(summary) }
                        }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("cleanup.result.retry")
                    }
                    Button("Done") {
                        Task { await resetToList() }
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(minHeight: 44)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("cleanup.result")
        }
    }

    private func resultSymbol(_ summary: CleanupRunSummary) -> String {
        if summary.accessDenied || summary.markerWriteFailed || summary.requestFailed
            || summary.markerBlocked || summary.markerClearFailed || summary.reviewStale {
            return "exclamationmark.triangle"
        }
        if summary.counts.unverified > 0 { return "questionmark.circle" }
        if summary.counts.stayed > 0 { return "exclamationmark.circle" }
        return "checkmark.circle"
    }

    // MARK: - T1 review

    private var reviewSheet: some View {
        NavigationStack {
            Group {
                if let batch, !batch.items.isEmpty {
                    reviewList(batch)
                } else {
                    ContentUnavailableView(
                        "Nothing selected", systemImage: "checkmark.circle"
                    )
                }
            }
            .navigationTitle(reviewTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(CleanupCopy.cancel) {
                        showReview = false
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("cleanup.review.cancel")
                }
            }
            .alert(
                CleanupCopy.confirmTitle(confirmCount),
                isPresented: $showConfirm
            ) {
                Button(CleanupCopy.confirmAction(confirmCount), role: .destructive) {
                    let confirmed = confirmBatch
                    confirmBatch = nil
                    if let confirmed {
                        Task { await runDeletion(confirmed) }
                    }
                }
                .accessibilityIdentifier("cleanup.confirm.delete")

                Button(CleanupCopy.cancel, role: .cancel) {
                    confirmBatch = nil
                }
                .accessibilityIdentifier("cleanup.confirm.cancel")
            } message: {
                Text(CleanupCopy.confirmBody)
            }
        }
        .accessibilityIdentifier("cleanup.review.sheet")
        .onAppear(perform: handlePreviewAutoConfirm)
    }

    private var reviewTitle: String {
        let count = batch?.items.count ?? 0
        return count == 0 ? "Review" : "Review \(count) before deleting"
    }

    private func reviewList(_ batch: CleanupBatch) -> some View {
        List {
            ForEach(batch.items) { item in
                Section {
                    reviewItem(item)
                }
            }
        }
        .listStyle(.insetGrouped)
        .safeAreaInset(edge: .bottom) {
            reviewFooter(batch)
        }
        .accessibilityIdentifier("cleanup.review.list")
    }

    private func reviewItem(_ item: CleanupBatchItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                thumbnail(item.assetID, size: CGSize(width: 56, height: 78))
                VStack(alignment: .leading, spacing: 4) {
                    Text(reviewItemDate(item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(item.decisionLabel)
                            .font(.subheadline.weight(.semibold))
                        if item.hasSavedCard {
                            Text(CleanupCopy.cardBadge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(Color(.secondarySystemFill), in: Capsule())
                        }
                    }
                    if item.isKept {
                        Text(CleanupCopy.keptStatusLine)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cleanup.review.kept")
                    }
                }
            }

            if CleanupBatchRules.hasReviewableContent(item) {
                Text(CleanupCopy.recognizedTextTitle)
                    .font(.subheadline.weight(.semibold))
                if item.ocrLines.isEmpty {
                    Text(CleanupCopy.noText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text(item.ocrLines.joined(separator: "\n"))
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("cleanup.review.text")
                }

                ForEach(item.cards) { card in
                    cardBlock(card)
                }

                Text(CleanupCopy.savedCardsStays(item.cards.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Toggle(
                    CleanupCopy.ackTitle,
                    isOn: ackBinding(for: item)
                )
                .frame(minHeight: 44)
                .accessibilityIdentifier("cleanup.review.ack")

                Button(CleanupCopy.keepInPhotos) {
                    keepInPhotos(item)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityIdentifier("cleanup.review.keep")
            } else {
                Text(CleanupCopy.noReviewContent)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(CleanupCopy.keepInPhotos) {
                    keepInPhotos(item)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
                .accessibilityIdentifier("cleanup.review.keep")
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("cleanup.review.item")
    }

    private func reviewItemDate(_ item: CleanupBatchItem) -> String {
        let all = candidates + previewCandidates
        guard let candidate = all.first(where: { $0.assetID == item.assetID }) else {
            return "Screenshot"
        }
        return dateText(candidate.createdAt)
    }

    private func cardBlock(_ card: CaptureCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(CleanupCopy.savedCardTitle): \(card.kind.label)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let title = card.title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            if !card.body.isEmpty {
                Text(card.body)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(CardFields.order.filter { card.fields[$0] != nil }, id: \.self) { key in
                if let value = card.fields[key] {
                    Text("\(CardFields.label(key)): \(value)")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 10)
        )
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cleanup.review.card")
    }

    private func ackBinding(for item: CleanupBatchItem) -> Binding<Bool> {
        Binding(
            get: { selection.isAcknowledged(item.assetID) },
            set: { isOn in
                selection.setAcknowledged(isOn, for: item.assetID)
            }
        )
    }

    private func reviewFooter(_ batch: CleanupBatch) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await requestConfirm() }
            } label: {
                Text(CleanupCopy.deleteButton(batch.items.count))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(!allReviewed)
            .accessibilityIdentifier("cleanup.review.delete")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var allReviewed: Bool {
        guard let batch, !batch.items.isEmpty, batch.isReviewable else { return false }
        return batch.items.allSatisfy { selection.isAcknowledged($0.assetID) }
    }

    // MARK: - Selection

    private func tapTile(_ candidate: CleanupCandidate) {
        guard candidate.hasContent else { return }
        if !selectMode {
            selectMode = true
            let change = selection.toggle(candidate)
            handleSelectionChange(change)
            Task { await openReview() }
            return
        }
        let change = selection.toggle(candidate)
        handleSelectionChange(change)
    }

    private func toggleTile(_ candidate: CleanupCandidate) {
        let change = selection.toggle(candidate)
        handleSelectionChange(change)
    }

    private func handleSelectionChange(_ change: CleanupSelectionChange) {
        if let text = change.noticeText {
            showNotice(text)
        }
    }

    /// Keep, Done, and every back-out share this path: clear the selection and
    /// acknowledgements, leave select mode, show no alert, and touch neither
    /// PhotoKit nor the vault.
    private func backOut() {
        selection.clear()
        selectMode = false
        selectingAll = false
        selectAllGeneration += 1
        batch = nil
        confirmBatch = nil
        showReview = false
        noticeTask?.cancel()
        notice = nil
    }

    private func orderedSelectedIDs() -> [String] {
        var ids = candidates.map(\.assetID).filter(selection.contains)
        var seen = Set(ids)
        for id in selection.items.keys.sorted() where !seen.contains(id) {
            ids.append(id)
            seen.insert(id)
        }
        return ids
    }

    private func openReview() async {
        guard !selection.isEmpty, !preparingReview else { return }
        preparingReview = true
        defer { preparingReview = false }

        if usesPreviewFixtures {
            guard let prepared = previewBatchForSelection() else {
                showNotice(CleanupCopy.listChangedNotice)
                return
            }
            batch = prepared
            showReview = true
            return
        }

        let ids = orderedSelectedIDs()
        guard !ids.isEmpty else { return }
        let previous = batch
        guard let prepared = await model.prepareCleanupBatch(ids: ids) else {
            // C4-2: a snapshot that no longer verifies keeps no batch and no
            // acknowledgement alive. The selection is removed visibly.
            batch = nil
            selection.clear()
            showNotice(CleanupCopy.listChangedNotice)
            await loadFirstPage()
            return
        }
        // Reuse an acknowledgement only for an item whose content is unchanged.
        let keptAcks = CleanupBatchRules.retainedAcknowledgements(
            acknowledged: selection.acknowledged,
            previous: previous,
            next: prepared
        )
        selection.setAcknowledgements(keptAcks)
        batch = prepared
        showReview = true
    }

    private func keepInPhotos(_ item: CleanupBatchItem) {
        _ = selection.remove(item.assetID)
        guard let current = batch else { return }
        let remaining = current.items.filter { $0.assetID != item.assetID }
        batch = remaining.isEmpty ? nil : CleanupBatch(items: remaining)
        // Keep in Photos returns to the grid, not to the next item.
        showReview = false
    }

    // MARK: - Confirm and run

    private func requestConfirm() async {
        guard let batch, allReviewed else { return }
        guard model.hasFullPhotoAccess || usesPreviewFixtures else {
            summary = CleanupRunSummary(
                selected: batch.identifiers.count,
                accessDenied: true
            )
            showReview = false
            phase = .result
            return
        }
        if !usesPreviewFixtures {
            guard await model.verifyCleanupBatch(batch) else {
                // The candidate set, OCR lines, or a reviewed card changed.
                showReview = false
                self.batch = nil
                selection.clear()
                selectMode = false
                showNotice(CleanupCopy.listChangedNotice)
                await load()
                return
            }
        }
        confirmBatch = batch
        confirmCount = batch.items.count
        showConfirm = true
    }

    private func runDeletion(_ confirmed: CleanupBatch) async {
        let ids = confirmed.identifiers
        guard !ids.isEmpty else { return }
        showReview = false
        phase = .running(ids.count)
        let result: CleanupRunSummary
        if usesPreviewFixtures {
            var buckets: [String: CleanupBucket] = [:]
            for id in ids { buckets[id] = .moved }
            result = CleanupRunSummary(
                selected: ids.count,
                counts: CleanupCounts(buckets),
                buckets: buckets
            )
        } else {
            result = await model.runCleanupDeletion(batch: confirmed)
        }
        summary = result
        selection.clear()
        batch = nil
        confirmBatch = nil
        selectMode = false
        phase = .result
    }

    private func retryStayed(_ summary: CleanupRunSummary) async {
        let stayed = summary.buckets
            .filter { $0.value == .stayed }
            .keys
            .sorted()
        guard !stayed.isEmpty else { return }
        let previous = batch
        let prepared: CleanupBatch?
        if usesPreviewFixtures {
            prepared = previewBatch(ids: stayed)
        } else {
            prepared = await model.prepareCleanupBatch(ids: stayed)
        }
        guard let prepared else {
            showNotice(CleanupCopy.listChangedNotice)
            self.summary = nil
            await load()
            return
        }
        let keptAcks = CleanupBatchRules.retainedAcknowledgements(
            acknowledged: selection.acknowledged,
            previous: previous,
            next: prepared
        )
        let retryCandidates: [CleanupCandidate]
        if usesPreviewFixtures {
            let known = candidates + previewCandidates
            retryCandidates = stayed.compactMap { id in
                known.first(where: { $0.assetID == id })
            }
        } else {
            // Load the stayed items' live candidates so the acknowledgements
            // bind to real items, including in the Review-seeded flow.
            var loaded: [CleanupCandidate] = []
            for id in stayed {
                if let candidate = await model.loadCleanupCandidate(assetID: id) {
                    loaded.append(candidate)
                }
            }
            retryCandidates = loaded
        }
        selection.replaceSelection(retryCandidates, acknowledged: keptAcks)
        batch = prepared
        self.summary = nil
        phase = .ready
        selectMode = true
        showReview = true
    }

    private func retryIndex(_ summary: CleanupRunSummary) async {
        let ids = summary.pendingIndexIdentifiers
        guard !ids.isEmpty else { return }
        if usesPreviewFixtures {
            var updated = summary
            updated.indexUpdateFailed = false
            self.summary = updated
            return
        }
        let removal = await model.retryCleanupIndexUpdate(ids)
        guard removal.isComplete else { return }
        var updated = summary
        updated.indexUpdateFailed = false
        updated.pendingIndexIdentifiers = []
        self.summary = updated
    }

    private func resetToList() async {
        summary = nil
        notice = nil
        selection.clear()
        batch = nil
        selectMode = false
        if usesPreviewFixtures {
            phase = .ready
            return
        }
        if isSeeded {
            // Done after a Review-seeded run returns to Review; there is no
            // grid behind this flow to go back to.
            dismiss()
            return
        }
        phase = .loading
        await load()
    }

    // MARK: - Loading and paging

    private func load() async {
        if usesPreviewFixtures {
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
        phase = .loading
        await loadFirstPage()
        await applySeedIfNeeded()
    }

    /// R2: hydrate exactly the identifiers Review selected from live
    /// candidates, then open text review. A missing or zero-content identifier
    /// is never silently dropped: the existing list-changed notice is shown and
    /// no batch opens.
    private func applySeedIfNeeded() async {
        guard let seededIDs, !seededIDs.isEmpty, !seededApplied else { return }
        seededApplied = true
        var loaded: [CleanupCandidate] = []
        for id in seededIDs {
            guard let candidate = await model.loadCleanupCandidate(assetID: id),
                  candidate.hasContent else {
                showNotice(CleanupCopy.listChangedNotice)
                return
            }
            loaded.append(candidate)
        }
        guard loaded.count == seededIDs.count else {
            showNotice(CleanupCopy.listChangedNotice)
            return
        }
        selection.replaceSelection(loaded)
        selectMode = true
        await openReview()
    }

    private func loadFirstPage() async {
        loadGeneration += 1
        let generation = loadGeneration
        let requestedFilter = filter
        async let countsResult = model.loadCleanupCounts()
        async let pageResult = model.loadCleanupPage(
            filter: requestedFilter, after: nil
        )
        let loadedCounts = await countsResult
        let loadedPage = await pageResult
        guard generation == loadGeneration, filter == requestedFilter else { return }

        counts = loadedCounts
        countsFailed = loadedCounts == nil
        guard let loadedPage else {
            pageFailed = true
            cursor = nil
            hasMore = false
            phase = candidates.isEmpty ? .failed : .ready
            return
        }
        candidates = loadedPage.candidates
        cursor = loadedPage.nextCursor
        hasMore = loadedPage.hasMore
        pageFailed = false
        reconcileSelection()
        await reconcileUnloadedSelection(
            generation: generation, requestedFilter: requestedFilter
        )
        guard generation == loadGeneration, filter == requestedFilter else { return }
        updatePhase()
    }

    private func loadNextPage() async {
        guard hasMore, !loadingNextPage, !pageFailed, let cursor else { return }
        let generation = loadGeneration
        let requestedFilter = filter
        let requestedCursor = cursor
        loadingNextPage = true
        defer { loadingNextPage = false }

        guard let page = await model.loadCleanupPage(
            filter: requestedFilter, after: requestedCursor
        ) else {
            guard generation == loadGeneration, filter == requestedFilter else { return }
            pageFailed = true
            return
        }
        guard generation == loadGeneration,
              filter == requestedFilter,
              self.cursor == requestedCursor else { return }

        let existing = Set(candidates.map(\.assetID))
        let appended = page.candidates.filter { !existing.contains($0.assetID) }
        candidates.append(contentsOf: appended)
        self.cursor = page.nextCursor
        hasMore = page.hasMore
        pageFailed = false
        reconcileSelection()
        updatePhase()
    }

    /// R1-5: a later page never adds selections. A changed or vanished selected
    /// tile is unchecked and its acknowledgement removed, with the shipped
    /// list-changed notice.
    private func reconcileSelection() {
        let change = selection.reconcile(loaded: candidates)
        if change.changed {
            showNotice(CleanupCopy.listChangedNotice)
        }
    }

    /// R1-5: a selected tile from an unloaded page can still disappear or change
    /// between a full reload. Re-read only the selected identifiers that the
    /// loaded page does not cover (never the full library, never OCR text) and
    /// uncheck any that vanished, lost their text/card content, or changed
    /// decision. Loaded-page reconciliation already did this for visible tiles.
    private func reconcileUnloadedSelection(
        generation: Int, requestedFilter: CleanupFilter
    ) async {
        guard !usesPreviewFixtures, !selection.isEmpty else { return }
        let loadedIDs = Set(candidates.map(\.assetID))
        let unloaded = selection.items.values.filter {
            !loadedIDs.contains($0.assetID)
        }
        guard !unloaded.isEmpty else { return }
        var removed = false
        for selected in unloaded {
            let current = await model.loadCleanupCandidate(assetID: selected.assetID)
            guard generation == loadGeneration, filter == requestedFilter else {
                return
            }
            guard selection.contains(selected.assetID) else { continue }
            guard let current, current.hasContent,
                  current.selectionFingerprint == selected.selectionFingerprint else {
                _ = selection.remove(selected.assetID)
                removed = true
                continue
            }
        }
        if removed {
            showNotice(CleanupCopy.listChangedNotice)
        }
    }

    private func updatePhase() {
        guard let counts else {
            phase = candidates.isEmpty ? .failed : .ready
            return
        }
        if counts.indexed == 0 {
            phase = .empty
            return
        }
        let total = counts.total(for: filter)
        guard total == 0 else {
            phase = .ready
            return
        }
        if filter == .noContent {
            phase = .emptyFilter
        } else if filter == .all && counts.ready == 0 && counts.noContent > 0 {
            phase = .emptyNoContent
        } else {
            phase = .emptyFilter
        }
    }

    private func retryCurrent() async {
        if candidates.isEmpty {
            await load()
            return
        }
        if countsFailed {
            counts = await model.loadCleanupCounts()
            countsFailed = counts == nil
        }
        if pageFailed {
            pageFailed = false
            await loadNextPage()
        }
    }

    private func changeFilter(to newFilter: CleanupFilter) {
        guard newFilter != filter else { return }
        let wasSelecting = selectMode
        filter = newFilter
        selection.clear()
        selectingAll = false
        selectAllGeneration += 1
        batch = nil
        confirmBatch = nil
        if wasSelecting {
            showNotice(CleanupCopy.listChangedNotice)
        }
        candidates = []
        counts = nil
        cursor = nil
        hasMore = false
        pageFailed = false
        countsFailed = false
        if usesPreviewFixtures {
            applyPreviewFilter()
            return
        }
        phase = .loading
        Task { await loadFirstPage() }
    }

    private func revalidateEnvironment() {
        switch phase {
        case .result, .running:
            return
        default:
            break
        }
        Task { await load() }
    }

    private func showNotice(_ text: String) {
        noticeTask?.cancel()
        notice = text
        noticeTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            notice = nil
        }
    }

    // MARK: - Preview fixtures (DEBUG only)

    private var usesPreviewFixtures: Bool {
        #if DEBUG
        return preview != nil
        #else
        return false
        #endif
    }

    private var previewCandidates: [CleanupCandidate] {
        #if DEBUG
        return CleanupPreviewFixtures.candidates
        #else
        return []
        #endif
    }

    private func previewBatchForSelection() -> CleanupBatch? {
        #if DEBUG
        guard preview != nil else { return nil }
        let ids = Set(candidates.prefix(50).map(\.assetID)).intersection(selection.identifiers)
        let items = CleanupPreviewFixtures.batch.items.filter {
            ids.contains($0.assetID)
        }
        return items.isEmpty ? nil : CleanupBatch(items: items)
        #else
        return nil
        #endif
    }

    private func previewBatch(ids: [String]) -> CleanupBatch? {
        #if DEBUG
        guard preview != nil else { return nil }
        let items = CleanupPreviewFixtures.batch.items.filter {
            ids.contains($0.assetID)
        }
        return items.isEmpty ? nil : CleanupBatch(items: items)
        #else
        return nil
        #endif
    }

    private func handlePreviewAutoConfirm() {
        #if DEBUG
        guard preview?.screen == .confirm, !didAutoConfirm else { return }
        didAutoConfirm = true
        // Let the sheet finish presenting before raising the alert; synthetic
        // evidence only, no state is confirmed and no deletion can run.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard showReview, let batch else { return }
            confirmBatch = batch
            confirmCount = batch.items.count
            showConfirm = true
        }
        #endif
    }

    private func applyPreview() {
        #if DEBUG
        guard let preview, !previewApplied else { return }
        previewApplied = true
        counts = CleanupPreviewFixtures.counts
        candidates = CleanupPreviewFixtures.candidates
        batch = CleanupPreviewFixtures.batch
        selectMode = false
        switch preview.screen {
        case .list:
            phase = .ready
        case .select:
            selectMode = true
            let selected = candidates.filter { $0.hasContent && !$0.isKept }.prefix(2)
            selection.replaceSelection(Array(selected))
            phase = .ready
        case .review:
            let selected = Array(candidates.filter { !$0.isKept }.prefix(2))
            selection.replaceSelection(selected)
            batch = CleanupPreviewFixtures.batch
            phase = .ready
            showReview = true
        case .confirm:
            let selected = Array(candidates.filter { !$0.isKept }.prefix(2))
            selection.replaceSelection(selected)
            selection.setAcknowledgements(Set(selected.map(\.assetID)))
            batch = CleanupPreviewFixtures.batch
            phase = .ready
            showReview = true
        case .kept:
            selectMode = true
            let kept = candidates.filter(\.isKept)
            selection.replaceSelection(kept)
            batch = CleanupPreviewFixtures.keptBatch
            phase = .ready
            showReview = true
        case .noContent:
            filter = .noContent
            candidates = CleanupPreviewFixtures.noContentCandidates
            selectMode = true
            phase = .ready
        case .emptyFilter:
            filter = .notUseful
            counts = CleanupPreviewFixtures.emptyFilterCounts
            candidates = []
            phase = .emptyFilter
        case .emptyNoContent:
            counts = CleanupPreviewFixtures.emptyNoContentCounts
            candidates = []
            phase = .emptyNoContent
        case .pageFailure:
            candidates = Array(candidates.prefix(4))
            pageFailed = true
            hasMore = true
            phase = .ready
        case .progress:
            phase = .running(2)
        case .result:
            let buckets: [String: CleanupBucket] = [
                candidates[0].assetID: .moved,
                candidates[1].assetID: .moved,
                candidates[2].assetID: .stayed,
            ]
            summary = CleanupRunSummary(
                selected: 3,
                counts: CleanupCounts(buckets),
                buckets: buckets
            )
            phase = .result
        case .indexFailed:
            // C4-5: the local index update failed after PhotoKit removed the
            // originals. Synthetic identifiers only; nothing ran.
            let buckets: [String: CleanupBucket] = [
                candidates[0].assetID: .moved,
                candidates[1].assetID: .moved,
            ]
            var failed = CleanupRunSummary(
                selected: 2,
                counts: CleanupCounts(buckets),
                buckets: buckets
            )
            failed.indexUpdateFailed = true
            failed.pendingIndexIdentifiers = [candidates[2].assetID]
            summary = failed
            phase = .result
        case .empty:
            counts = CleanupPreviewFixtures.emptyCounts
            candidates = []
            phase = .empty
        case .error:
            phase = .failed
        case .blockedAccess:
            phase = .blockedAccess
        case .blockedScan:
            phase = .blockedScan
        case .blockedInterrupted:
            phase = .blockedInterrupted
        }
        #endif
    }

    private func applyPreviewFilter() {
        #if DEBUG
        guard preview != nil else { return }
        counts = CleanupPreviewFixtures.counts
        batch = nil
        if filter == .noContent {
            candidates = CleanupPreviewFixtures.noContentCandidates
        } else {
            candidates = CleanupPreviewFixtures.candidates.filter { filter.matches($0) }
        }
        updatePhase()
        #endif
    }
}

#if DEBUG
/// Preview route selector for the cleanup screens. Renders synthetic fixtures
/// only; never reads PhotoKit, the vault, or real OCR text.
struct CleanupPreview: Identifiable, Equatable {
    enum Screen: String {
        case list
        case select
        case review
        case confirm
        case kept
        case noContent
        case emptyFilter
        case emptyNoContent
        case pageFailure
        case progress
        case result
        case indexFailed
        case empty
        case error
        case blockedAccess
        case blockedScan
        case blockedInterrupted
    }

    let screen: Screen
    var id: String { screen.rawValue }
}

enum CleanupPreviewFixtures {
    private static let baseDate = Date(timeIntervalSince1970: 1_767_369_600)

    static let cards: [CaptureCard] = [
        CaptureCard(
            id: "synthetic-cleanup-card-01",
            assetID: "synthetic-cleanup-02",
            kind: .receipt,
            title: "Synthetic receipt",
            body: "",
            fields: ["merchant": "Example Merchant", "total": "12.34"],
            sourceDate: baseDate,
            sourceApp: nil,
            createdAt: baseDate,
            updatedAt: baseDate
        ),
        CaptureCard(
            id: "synthetic-cleanup-card-02",
            assetID: "synthetic-cleanup-03",
            kind: .note,
            title: "Synthetic note",
            body: "Synthetic saved card body.",
            fields: [:],
            sourceDate: baseDate.addingTimeInterval(-86_400),
            sourceApp: nil,
            createdAt: baseDate,
            updatedAt: baseDate
        ),
    ]

    static let candidates: [CleanupCandidate] = [
        CleanupCandidate(
            assetID: "synthetic-cleanup-01",
            createdAt: baseDate,
            score: 0.2,
            decision: .discard,
            lineCount: 2,
            cardCount: 0,
            hasOCRText: true,
            hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-02",
            createdAt: baseDate.addingTimeInterval(-86_400),
            score: 0.3,
            decision: .discard,
            lineCount: 1,
            cardCount: 1,
            hasOCRText: true,
            hasCardContent: true
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-03",
            createdAt: baseDate.addingTimeInterval(-172_800),
            score: 0.9,
            decision: nil,
            lineCount: 2,
            cardCount: 1,
            hasOCRText: true,
            hasCardContent: true
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-04",
            createdAt: baseDate.addingTimeInterval(-259_200),
            score: 0.8,
            decision: nil,
            lineCount: 0,
            cardCount: 1,
            hasOCRText: false,
            hasCardContent: true
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-05",
            createdAt: baseDate.addingTimeInterval(-345_600),
            score: 0.7,
            decision: .keep,
            lineCount: 1,
            cardCount: 0,
            hasOCRText: true,
            hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-06",
            createdAt: baseDate.addingTimeInterval(-432_000),
            score: 0.6,
            decision: nil,
            lineCount: 1,
            cardCount: 0,
            hasOCRText: true,
            hasCardContent: false
        ),
    ]

    static let noContentCandidates: [CleanupCandidate] = [
        CleanupCandidate(
            assetID: "synthetic-cleanup-07",
            createdAt: baseDate.addingTimeInterval(-518_400),
            score: 0.1,
            decision: nil,
            lineCount: 0,
            cardCount: 0,
            hasOCRText: false,
            hasCardContent: false
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-08",
            createdAt: baseDate.addingTimeInterval(-604_800),
            score: 0.1,
            decision: .keep,
            lineCount: 0,
            cardCount: 0,
            hasOCRText: false,
            hasCardContent: false
        ),
    ]

    static let counts: CleanupGridCounts = {
        var counts = CleanupGridCounts()
        counts.indexed = 8
        counts.ready = 6
        counts.savedCards = 3
        counts.notUseful = 2
        counts.notUsefulCards = 1
        counts.inCard = 3
        counts.inCardKept = 0
        counts.kept = 1
        counts.noContent = 2
        return counts
    }()

    static let emptyFilterCounts: CleanupGridCounts = {
        var counts = CleanupGridCounts()
        counts.indexed = 8
        counts.ready = 6
        counts.savedCards = 3
        counts.kept = 1
        counts.noContent = 2
        return counts
    }()

    static let emptyNoContentCounts: CleanupGridCounts = {
        var counts = CleanupGridCounts()
        counts.indexed = 3
        counts.noContent = 3
        return counts
    }()

    static let emptyCounts = CleanupGridCounts()

    static let batch: CleanupBatch = CleanupBatch(items: [
        CleanupBatchItem(
            assetID: "synthetic-cleanup-01",
            decision: .discard,
            reasons: [.markedNotUseful],
            lineCount: 2,
            cardCount: 0,
            ocrLines: [
                "Synthetic recognized line one.",
                "Synthetic recognized line two.",
            ],
            cards: []
        ),
        CleanupBatchItem(
            assetID: "synthetic-cleanup-02",
            decision: .discard,
            reasons: [.markedNotUseful, .savedInCard],
            lineCount: 1,
            cardCount: 1,
            ocrLines: ["Synthetic receipt line."],
            cards: [cards[0]]
        ),
    ])

    static let keptBatch: CleanupBatch = CleanupBatch(items: [
        CleanupBatchItem(
            assetID: "synthetic-cleanup-05",
            decision: .keep,
            reasons: [],
            lineCount: 1,
            cardCount: 0,
            ocrLines: ["Synthetic kept line."],
            cards: []
        ),
    ])
}
#endif

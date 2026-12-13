import SwiftUI

/// R0/R2 — the review queue (spec §6, F6.12–F6.15). A decision is a label
/// only; this screen never deletes, moves, archives, or hides a screenshot.
///
/// R2: the tag chips on top group by the stored decision (Keep / Needs a look /
/// Not useful / Unreviewed) with exact counts. Select mode reuses the R1
/// in-memory selection (50-cap, exact counts, no silent growth) and the R1
/// bounded Select All walk per chip. Cleanup is an action on that selection and
/// opens the existing text-review flow with exactly those items; the deletion
/// guardrails (C-DEL-1…7) are unchanged.
struct ReviewView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

    @State private var chip: ReviewChip = .default
    @State private var sort: ReviewSort = .default
    @State private var selectMode = false
    @State private var selection = CleanupSelection()
    @State private var selectionCounts: ReviewSelectionCounts?
    @State private var selectingAll = false
    @State private var selectAllGeneration = 0
    @State private var pendingBatch: ReviewDecision?
    @State private var batchUndo: BatchUndo?
    @State private var undoTask: Task<Void, Never>?
    @State private var notice: String?
    @State private var noticeTask: Task<Void, Never>?
    @State private var showsCleanup = false
    @State private var cleanupSeedIDs: [String] = []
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
                if isPreview {
                    queueContent
                } else if model.reviewLoadState == .failed {
                    failedState
                } else if model.reviewLoadState != .ready && model.reviewRows.isEmpty {
                    loadingState
                } else if model.reviewCounts.indexed == 0 {
                    noScreenshotsState
                } else if !model.reviewRows.contains(where: { $0.isScored }) {
                    scoringState
                } else {
                    queueContent
                }
            }
            .navigationTitle("Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if canSelect {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(selectMode ? "Done" : CleanupCopy.select) {
                            setSelectMode(!selectMode)
                        }
                        .accessibilityIdentifier("review.select")
                    }
                }
            }
            .navigationDestination(isPresented: $showsCleanup) {
                CleanupView(seededIDs: cleanupSeedIDs)
            }
            .task { await start() }
            .onChange(of: model.stats.indexed) { _, _ in
                guard !isPreview else { return }
                Task { await model.loadReview() }
            }
            .onChange(of: model.reviewRows) { _, rows in
                guard !isPreview else { return }
                handleRowsChanged(rows)
            }
            .onChange(of: model.reviewCounts) { _, _ in
                refreshSelectionCountsAfterChange()
            }
            .onChange(of: model.selectedTab) { _, tab in
                if tab != 3 { setSelectMode(false) }
            }
        }
    }

    private var canSelect: Bool {
        guard !filtered.isEmpty else { return false }
        if isPreview { return true }
        return model.reviewLoadState == .ready && rows.contains(where: { $0.isScored })
    }

    private var rows: [ReviewRow] { previewRows ?? model.reviewRows }

    private var chipCounts: ReviewChipCounts {
        if let previewChipCounts { return previewChipCounts }
        return ReviewChipCounts(queue: model.reviewCounts)
    }

    private var filtered: [ReviewRow] {
        ReviewChipFiltering.ordered(rows, chip: chip, sort: sort)
    }

    private var scoredCount: Int {
        rows.filter { $0.isScored }.count
    }

    private var effectiveSelectionCounts: ReviewSelectionCounts? {
        if let previewSelectionCounts { return previewSelectionCounts }
        return selectionCounts
    }

    // MARK: Queue

    private var queueContent: some View {
        VStack(spacing: 0) {
            header
            List {
                if filtered.isEmpty {
                    emptyQueueSection
                } else {
                    Section {
                        ForEach(filtered) { row in
                            rowLink(row)
                        }
                    } footer: {
                        footer
                    }
                }
            }
            .listStyle(.plain)
            .accessibilityIdentifier("review.list")
        }
        .safeAreaInset(edge: .bottom) {
            if selectMode || pendingBatch != nil || batchUndo != nil || notice != nil {
                bottomBar
            }
        }
    }

    @ViewBuilder
    private func rowLink(_ row: ReviewRow) -> some View {
        if selectMode {
            let reviewable = row.isReviewable
            Button {
                toggleSelection(row)
            } label: {
                HStack(spacing: 10) {
                    selectionMark(row, enabled: reviewable)
                    ReviewRowView(
                        row: row,
                        selecting: true,
                        reviewable: reviewable,
                        showsThumbnail: !isPreview
                    )
                }
            }
            .buttonStyle(.plain)
            .disabled(!reviewable)
            .accessibilityIdentifier("review.row")
        } else if isPreview {
            ReviewRowView(
                row: row, reviewable: row.isReviewable, showsThumbnail: false
            )
            .accessibilityIdentifier("review.row")
        } else {
            NavigationLink {
                ReviewItemView(assetID: row.assetID)
            } label: {
                ReviewRowView(row: row, selecting: false, reviewable: row.isReviewable)
            }
            .accessibilityIdentifier("review.row")
        }
    }

    private func selectionMark(_ row: ReviewRow, enabled: Bool) -> some View {
        let symbol: String
        if !enabled {
            symbol = "circle.dashed"
        } else {
            symbol = selection.contains(row.assetID) ? "checkmark.circle.fill" : "circle"
        }
        return Image(systemName: symbol)
            .font(.title3)
            .foregroundStyle(
                enabled && selection.contains(row.assetID) ? Color.accentColor : Color.secondary
            )
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(ReviewCopy.headerLine)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(countCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("review.counts")

            chipsRow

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
                }
                .accessibilityIdentifier("review.sort")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var countCaption: String {
        "\(chipCounts.unreviewed) to review · \(chipCounts.indexed) total"
    }

    /// F6.12: five chips, each with its exact stored-decision count.
    private var chipsRow: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(ReviewChip.allCases) { item in
                    chipButton(item)
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("review.chips")
    }

    private func chipButton(_ item: ReviewChip) -> some View {
        let selected = chip == item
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
        .accessibilityIdentifier(item.identifier)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(ReviewCopy.footerLine)
            Text(ReviewCopy.footerPrivacy)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.footer")
    }

    private var emptyQueueSection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: chip == .unreviewed ? "checkmark.seal" : "line.3.horizontal.decrease.circle")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(chip == .unreviewed ? "Nothing to review." : CleanupCopy.emptyFilterTitle)
                    .font(.headline)
                Text(
                    chip == .unreviewed
                        ? "Decisions are saved on this iPhone. You can revisit any screenshot under All screenshots."
                        : CleanupCopy.emptyFilterBody
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                if chip != .all {
                    Button(ReviewCopy.chipAll) {
                        changeChip(.all)
                    }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
            .accessibilityIdentifier("review.state.empty")
        } footer: {
            footer
        }
    }

    // MARK: States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Loading review…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.state.loading")
    }

    private var scoringState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Working out what's useful — on this iPhone.")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text("Scoring \(scoredCount) of \(chipCounts.indexed)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(ReviewCopy.footerPrivacy)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.state.loading")
    }

    private var noScreenshotsState: some View {
        ContentUnavailableView {
            Label("No screenshots to review yet", systemImage: "photo.stack")
        } description: {
            Text("Scan screenshots first; usefulness is scored after indexing.")
        } actions: {
            Button("Open Scan") { model.selectedTab = 2 }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("review.state.noScreenshots")
    }

    private var failedState: some View {
        ContentUnavailableView {
            Label("Review is unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text(
                "The on-device vault couldn't be read. Your screenshots and decisions are unchanged."
            )
        } actions: {
            Button("Try Again") {
                Task { await model.loadReview() }
            }
            .buttonStyle(.borderedProminent)
            .frame(minHeight: 44)
            .accessibilityIdentifier("review.retry")
        }
        .accessibilityIdentifier("review.state.error")
    }

    // MARK: Chips

    /// A chip change is a new group. In select mode the current selection and
    /// acks no longer apply, so they are cleared and the existing list-changed
    /// notice says so; outside select mode the change is silent.
    private func changeChip(_ newChip: ReviewChip) {
        guard newChip != chip else { return }
        let wasSelecting = selectMode
        withAnimation(reduceMotion ? nil : .default) { chip = newChip }
        clearSelection()
        if let text = ReviewChipChange.notice(wasSelecting: wasSelecting) {
            showNotice(text)
        }
    }

    // MARK: Selection and batch

    private func setSelectMode(_ enabled: Bool) {
        if !enabled {
            clearSelection()
        }
        selectMode = enabled
        if enabled, !isPreview, selectionCounts == nil {
            Task { await loadSelectionCounts() }
        }
    }

    private func clearSelection() {
        selection.clear()
        selectAllGeneration += 1
        selectingAll = false
        pendingBatch = nil
    }

    private func toggleSelection(_ row: ReviewRow) {
        guard row.isReviewable else { return }
        let change = selection.toggle(row.cleanupCandidate)
        if change.refused { showNotice(CleanupCopy.capNotice) }
    }

    /// R1-5: a refreshed row whose label or content changed is unselected, and
    /// a selected screenshot that is gone from a complete snapshot is dropped.
    /// Neither can leave an invisible stale item in a Cleanup batch.
    private func handleRowsChanged(_ rows: [ReviewRow]) {
        var changed = selection.reconcile(loaded: rows.map(\.cleanupCandidate)).changed
        if model.reviewLoadState == .ready, rows.count < AppModel.reviewRowsLimit {
            let live = Set(rows.map(\.assetID))
            for id in selection.identifiers where !live.contains(id) {
                _ = selection.remove(id)
                changed = true
            }
        }
        if changed { showNotice(CleanupCopy.listChangedNotice) }
    }

    private func loadSelectionCounts() async {
        guard !isPreview else { return }
        selectionCounts = await model.loadReviewSelectionCounts()
    }

    /// Exact per-chip counts change with every label change; reload them only
    /// while the counts are visible in the action bar.
    private func refreshSelectionCountsAfterChange() {
        guard !isPreview, selectMode else { return }
        selectionCounts = nil
        Task { await loadSelectionCounts() }
    }

    private func runSelectAll() {
        guard let counts = effectiveSelectionCounts else { return }
        let activeChip = chip
        if selection.isComplete(
            filterCount: counts.reviewable(for: activeChip),
            filterKeptCount: counts.kept(for: activeChip)
        ) {
            _ = selection.deselectAll()
            return
        }
        if isPreview {
            let plan = CleanupSelectAll.Plan(
                candidates: filtered.filter(\.isReviewable).map(\.cleanupCandidate),
                stop: .exhausted,
                pagesRead: 1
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

    private var selectAllTitle: String {
        guard let counts = effectiveSelectionCounts else { return CleanupCopy.selectAll }
        return ReviewChipSelectAll.title(chip: chip, counts: counts, selection: selection)
    }

    private var selectAllEnabled: Bool {
        guard let counts = effectiveSelectionCounts else { return false }
        return ReviewChipSelectAll.isEnabled(chip: chip, counts: counts, selection: selection)
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if let notice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("review.notice")
            }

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
                        .accessibilityIdentifier("review.batch.confirm")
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
                .accessibilityIdentifier("review.batch")
            }

            if let batchUndo {
                HStack(spacing: 12) {
                    Text(ReviewCopy.batchToast(batchUndo.decision, count: batchUndo.count))
                        .font(.subheadline)
                    Spacer()
                    Button("Undo") { undoBatch(batchUndo) }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("review.undo")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 14)
                )
            }

            if selectMode && pendingBatch == nil {
                selectBar
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var selectBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(CleanupCopy.selectionCount(selection.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("review.selectionCount")
                Spacer(minLength: 8)
                Button(selectAllTitle) { runSelectAll() }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .disabled(!selectAllEnabled)
                    .accessibilityIdentifier("review.selectAll")
            }

            actionRow

            Button {
                openCleanup()
            } label: {
                Text(ReviewCleanupAction.title(selection.count))
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!ReviewCleanupAction.isEnabled(selection.count))
            .accessibilityIdentifier("review.cleanup.action")
        }
    }

    /// Same three label actions as R0, plus Cancel; the Cleanup action below
    /// them is the only destructive-adjacent path and still opens text review.
    @ViewBuilder
    private var actionRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                batchButton(.keep)
                batchButton(.review)
                batchButton(.discard)
                Button(CleanupCopy.cancel) { setSelectMode(false) }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("review.batch.cancel")
            }
        } else {
            HStack(spacing: 8) {
                batchButton(.keep)
                batchButton(.review)
                batchButton(.discard)
                Button(CleanupCopy.cancel) { setSelectMode(false) }
                    .buttonStyle(.bordered)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("review.batch.cancel")
            }
        }
    }

    private func batchButton(_ decision: ReviewDecision) -> some View {
        Button(ReviewCopy.actionLabel(decision)) {
            guard !selection.isEmpty else { return }
            pendingBatch = decision
        }
        .buttonStyle(.bordered)
        .frame(minHeight: 44)
        .accessibilityIdentifier("review.batch.\(decision.rawValue)")
    }

    private func applyBatch(_ decision: ReviewDecision) {
        let ids = selection.identifiers
        guard !ids.isEmpty, !isPreview else {
            pendingBatch = nil
            return
        }
        var previous: [(assetID: String, decision: ReviewDecision?)] = []
        for id in ids {
            previous.append((id, model.reviewRows.first { $0.assetID == id }?.decision))
            model.setDecision(decision, forAssetID: id)
        }
        let undo = BatchUndo(decision: decision, count: ids.count, previous: previous)
        pendingBatch = nil
        clearSelection()
        selectMode = false
        showUndo(undo)
    }

    /// F6.15: open the existing text-review flow with exactly the selection.
    private func openCleanup() {
        guard ReviewCleanupAction.isEnabled(selection.count) else { return }
        cleanupSeedIDs = orderedSelectionIDs()
        showsCleanup = true
    }

    private func orderedSelectionIDs() -> [String] {
        var ids = filtered.map(\.assetID).filter { selection.contains($0) }
        ids += selection.identifiers.subtracting(ids).sorted()
        return ids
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
        if model.reviewLoadState == .idle { await model.loadReview() }
    }

    // MARK: Preview fixtures

    #if DEBUG
    private var isPreview: Bool { preview != nil }
    private var previewRows: [ReviewRow]? {
        preview.map { _ in ReviewPreviewFixtures.rows }
    }
    private var previewChipCounts: ReviewChipCounts? {
        preview.map { _ in ReviewPreviewFixtures.chipCounts }
    }
    private var previewSelectionCounts: ReviewSelectionCounts? {
        preview.map { _ in ReviewPreviewFixtures.selectionCounts }
    }

    private func applyPreview() {
        guard let preview, !previewApplied else { return }
        previewApplied = true
        sort = .newest
        switch preview.screen {
        case .list:
            chip = .unreviewed
        case .select:
            chip = .unreviewed
            selectMode = true
            selection.replaceSelection(
                ReviewPreviewFixtures.candidates(ReviewPreviewFixtures.selectIDs)
            )
            selectionCounts = ReviewPreviewFixtures.selectionCounts
        case .cleanup:
            chip = .unreviewed
            selectMode = true
            selection.replaceSelection(
                ReviewPreviewFixtures.candidates(ReviewPreviewFixtures.cleanupIDs)
            )
            selectionCounts = ReviewPreviewFixtures.selectionCounts
        }
    }
    #else
    private var isPreview: Bool { false }
    private var previewRows: [ReviewRow]? { nil }
    private var previewChipCounts: ReviewChipCounts? { nil }
    private var previewSelectionCounts: ReviewSelectionCounts? { nil }
    private func applyPreview() {}
    #endif
}

/// One R0 row: thumbnail, date + badge, one reason, band label. Rendered as a
/// single VoiceOver element; the band is always text, never color alone.
struct ReviewRowView: View {
    let row: ReviewRow
    var selecting = false
    /// R2: false for a zero-content row, which is listed but never selectable.
    var reviewable = true
    var showsThumbnail = true

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if showsThumbnail {
                AssetThumbnail(assetID: row.assetID, size: CGSize(width: 56, height: 78))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(dateText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    bandLabel
                }
                HStack(spacing: 6) {
                    SourceAppBadge(label: row.sourceApp)
                    if !reviewable {
                        Text(CleanupCopy.noContentBadge)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.tertiarySystemFill), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(ReviewCopy.reasonSentence(row.reason))
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review.row.reason")
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var dateText: String {
        row.createdAt?.formatted(.dateTime.day().month(.abbreviated).year())
            ?? "No date"
    }

    private var bandText: String {
        row.band?.label ?? "Not scored yet"
    }

    private var bandLabel: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(bandColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(bandText)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .fixedSize()
        .accessibilityIdentifier("review.row.band")
    }

    private var bandColor: Color {
        switch row.band {
        case .likely: .green
        case .look: .orange
        case .notUseful: .secondary
        case nil: .secondary
        }
    }

    private var accessibilityLabel: String {
        var parts = ["\(dateText).", ReviewCopy.reasonSentence(row.reason), "\(bandText)."]
        if !reviewable {
            parts.append(CleanupCopy.noContentBadge + ".")
        }
        if let app = row.sourceApp.app {
            if row.sourceApp.corrected {
                parts.append("Source app: \(app), set by you.")
            } else {
                parts.append("Source app guess: \(app), \(row.sourceApp.band.confidenceWord).")
            }
        }
        parts.append(selecting ? ReviewCopy.selectHint : ReviewCopy.openHint)
        return parts.joined(separator: " ")
    }
}

#if DEBUG
/// Preview route selector for the R2 review states. Synthetic rows only; never
/// reads PhotoKit, the vault, or real OCR text.
struct ReviewPreview: Identifiable, Equatable {
    enum Screen: String {
        /// Chips row with the default Unreviewed group.
        case list
        /// Select mode with a two-item selection and the action bar.
        case select
        /// Select mode with a full-chip selection so Cleanup shows its count.
        case cleanup
    }

    let screen: Screen
    var id: String { screen.rawValue }
}

enum ReviewPreviewFixtures {
    private static let base = Date(timeIntervalSince1970: 1_767_369_600)

    static let rows: [ReviewRow] = [
        ReviewRow(
            assetID: "synthetic-01", createdAt: base, score: 0.82,
            reason: "dense text", decision: nil, sourceApp: .none,
            ocrLineCount: 12, hasOCRText: true, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-02", createdAt: base.addingTimeInterval(-86_400),
            score: 0.55, reason: "short lines only", decision: nil, sourceApp: .none,
            ocrLineCount: 5, hasOCRText: true, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-03", createdAt: base.addingTimeInterval(-172_800),
            score: 0.61, reason: "contains a link", decision: nil, sourceApp: .none,
            ocrLineCount: 0, hasOCRText: false, cardCount: 1
        ),
        ReviewRow(
            assetID: "synthetic-04", createdAt: base.addingTimeInterval(-259_200),
            score: 0.18, reason: "looks like a status bar", decision: nil, sourceApp: .none,
            ocrLineCount: 0, hasOCRText: false, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-05", createdAt: base.addingTimeInterval(-345_600),
            score: 0.91, reason: "dense text", decision: .keep, sourceApp: .none,
            ocrLineCount: 8, hasOCRText: true, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-06", createdAt: base.addingTimeInterval(-432_000),
            score: 0.42, reason: "low text coverage", decision: .review, sourceApp: .none,
            ocrLineCount: 3, hasOCRText: true, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-07", createdAt: base.addingTimeInterval(-518_400),
            score: 0.09, reason: "navigation chrome only", decision: .discard,
            sourceApp: .none, ocrLineCount: 2, hasOCRText: true, cardCount: 0
        ),
        ReviewRow(
            assetID: "synthetic-08", createdAt: base.addingTimeInterval(-604_800),
            score: 0.04, reason: "looks like the status bar", decision: .discard,
            sourceApp: .none, ocrLineCount: 0, hasOCRText: false, cardCount: 0
        ),
    ]

    static let chipCounts = ReviewChipCounts(
        keep: 1, review: 1, notUseful: 2, unreviewed: 4
    )

    static let selectionCounts = ReviewSelectionCounts(
        reviewable: 6,
        reviewableUnreviewed: 3,
        reviewableKeep: 1,
        reviewableReview: 1,
        reviewableNotUseful: 1
    )

    static let selectIDs = ["synthetic-01", "synthetic-03"]
    static let cleanupIDs = ["synthetic-01", "synthetic-02", "synthetic-03"]

    static func candidates(_ ids: [String]) -> [CleanupCandidate] {
        ids.compactMap { id in
            rows.first { $0.assetID == id }?.cleanupCandidate
        }
    }
}
#endif

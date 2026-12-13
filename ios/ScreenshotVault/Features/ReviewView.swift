import SwiftUI

/// R0 — the review queue (spec §6). A decision is a label only; this screen
/// never deletes, moves, archives, or hides a screenshot.
struct ReviewView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Segment: String {
        case needsReview
        case all

        var label: String {
            switch self {
            case .needsReview: "Needs review"
            case .all: "All screenshots"
            }
        }
    }

    private struct BatchUndo {
        let decision: ReviewDecision
        let count: Int
        let previous: [(assetID: String, decision: ReviewDecision?)]
    }

    @State private var segment: Segment = .needsReview
    @State private var sort: ReviewSort = .suggested
    @State private var selectMode = false
    @State private var selection: Set<String> = []
    @State private var pendingBatch: ReviewDecision?
    @State private var batchUndo: BatchUndo?
    @State private var undoTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Group {
                if model.reviewLoadState == .failed {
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
                        Button(selectMode ? "Done" : "Select") {
                            setSelectMode(!selectMode)
                        }
                        .accessibilityIdentifier("review.select")
                    }
                }
            }
            .task {
                if model.reviewLoadState == .idle { await model.loadReview() }
            }
            .onChange(of: model.stats.indexed) { _, _ in
                Task { await model.loadReview() }
            }
            .onChange(of: segment) { _, _ in
                selection.removeAll()
            }
            .onChange(of: model.selectedTab) { _, tab in
                if tab != 3 {
                    setSelectMode(false)
                    selection.removeAll()
                }
            }
        }
    }

    private var canSelect: Bool {
        model.reviewLoadState == .ready
            && !filtered.isEmpty
            && model.reviewRows.contains(where: { $0.isScored })
    }

    private var filtered: [ReviewRow] {
        let base = segment == .needsReview
            ? model.reviewRows.filter { $0.decision == nil }
            : model.reviewRows
        return ReviewSorting.sorted(base, by: sort)
    }

    private var scoredCount: Int {
        model.reviewRows.filter { $0.isScored }.count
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
                cleanupSection
            }
            .listStyle(.plain)
            .accessibilityIdentifier("review.list")
        }
        .safeAreaInset(edge: .bottom) {
            if selectMode || pendingBatch != nil || batchUndo != nil {
                bottomBar
            }
        }
    }

    @ViewBuilder
    private func rowLink(_ row: ReviewRow) -> some View {
        if selectMode {
            Button {
                toggleSelection(row.assetID)
            } label: {
                HStack(spacing: 10) {
                    selectionMark(row.assetID)
                    ReviewRowView(row: row, selecting: true)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("review.row")
        } else {
            NavigationLink {
                ReviewItemView(assetID: row.assetID)
            } label: {
                ReviewRowView(row: row, selecting: false)
            }
            .accessibilityIdentifier("review.row")
        }
    }

    private func selectionMark(_ id: String) -> some View {
        Image(systemName: selection.contains(id) ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(selection.contains(id) ? Color.accentColor : Color.secondary)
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

            segmentControl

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
        "\(model.reviewCounts.undecided) to review · \(model.reviewCounts.indexed) total"
    }

    private var segmentControl: some View {
        HStack(spacing: 0) {
            segmentButton(.needsReview, id: "review.segment.review")
            segmentButton(.all, id: "review.segment.all")
        }
        .padding(2)
        .background(Color(.secondarySystemBackground), in: Capsule())
        .overlay(Capsule().strokeBorder(Color(.separator), lineWidth: 0.5))
    }

    private func segmentButton(_ value: Segment, id: String) -> some View {
        let selected = segment == value
        return Button {
            withAnimation(reduceMotion ? nil : .default) { segment = value }
        } label: {
            Text(value.label)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background {
                    if selected {
                        Capsule().fill(Color(.systemBackground))
                            .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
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

    /// Phase 4 entry (spec §3.1): the Cleanup flow lives in the Review footer
    /// area, not in a tab and not in the Library toolbar. It only pushes C0;
    /// nothing is deleted from this screen.
    private var cleanupSection: some View {
        Section {
            NavigationLink {
                CleanupView()
            } label: {
                Label("Cleanup", systemImage: "trash")
                    .frame(minHeight: 44)
            }
            .accessibilityIdentifier("review.cleanup")
        }
    }

    private var emptyQueueSection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text("Nothing to review.")
                    .font(.headline)
                Text(
                    "Decisions are saved on this iPhone. You can revisit any screenshot under All screenshots."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                if segment == .needsReview {
                    Button("Show all screenshots") {
                        withAnimation(reduceMotion ? nil : .default) { segment = .all }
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
            Text("Scoring \(scoredCount) of \(model.reviewCounts.indexed)")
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

    // MARK: Selection and batch

    private func setSelectMode(_ enabled: Bool) {
        selectMode = enabled
        if !enabled { selection.removeAll() }
    }

    private func toggleSelection(_ id: String) {
        if selection.contains(id) {
            selection.remove(id)
        } else {
            selection.insert(id)
        }
    }

    private var bottomBar: some View {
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
                        .accessibilityIdentifier("review.batch.confirm")
                        Button("Cancel") {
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
                HStack(spacing: 8) {
                    batchButton(.keep)
                    batchButton(.review)
                    batchButton(.discard)
                    Button("Cancel") { setSelectMode(false) }
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("review.batch.cancel")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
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
        let ids = selection
        guard !ids.isEmpty else { return }
        var previous: [(assetID: String, decision: ReviewDecision?)] = []
        for id in ids {
            previous.append((id, model.reviewRows.first { $0.assetID == id }?.decision))
            model.setDecision(decision, forAssetID: id)
        }
        let undo = BatchUndo(decision: decision, count: ids.count, previous: previous)
        pendingBatch = nil
        selection.removeAll()
        selectMode = false
        showUndo(undo)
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
}

/// One R0 row: thumbnail, date + badge, one reason, band label. Rendered as a
/// single VoiceOver element; the band is always text, never color alone.
struct ReviewRowView: View {
    let row: ReviewRow
    var selecting = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AssetThumbnail(assetID: row.assetID, size: CGSize(width: 56, height: 78))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)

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
                SourceAppBadge(label: row.sourceApp)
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
        if let app = row.sourceApp.app {
            if row.sourceApp.corrected {
                parts.append("Source app: \(app), set by you.")
            } else {
                parts.append("Source app guess: \(app), \(row.sourceApp.band.confidenceWord).")
            }
        }
        parts.append("Double-tap to open.")
        return parts.joined(separator: " ")
    }
}

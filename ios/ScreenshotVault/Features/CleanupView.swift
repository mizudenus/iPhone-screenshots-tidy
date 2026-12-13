import SwiftUI
import UIKit

/// C0/T1/T2/C1/C2 — Phase 4 reviewed deletion (spec §3, C-DEL-1…7).
///
/// Pushed from the Review footer; never a tab. The screen offers only the two
/// candidate classes, requires a per-item "I reviewed this" acknowledgement,
/// shows one destructive alert, then reports only what PhotoKit evidence
/// supports. Nothing is deleted automatically, on a timer, or from any other
/// screen. The single `performChanges` call lives in
/// `PhotoLibrary.deleteConfirmedAssets`.
struct CleanupView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.openURL) private var openURL

    #if DEBUG
    /// UI-evidence fixture: synthetic candidates and cards only, no PhotoKit
    /// read, no real OCR, no vault row. Inert in Release.
    var preview: CleanupPreview? = nil
    #endif

    private enum Phase: Equatable {
        case loading
        case ready
        case empty
        case failed
        case blockedScan
        case blockedAccess
        case blockedInterrupted
        case running(Int)
        case result
    }

    @State private var phase: Phase = .loading
    @State private var candidates: [CleanupCandidate] = []
    @State private var selection: Set<String> = []
    /// In-memory, session-only acknowledgements. Cleared on deselection and on
    /// relaunch (C-DEL-2).
    @State private var reviewed: Set<String> = []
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
    @State private var previewApplied = false
    @State private var didAutoConfirm = false

    var body: some View {
        Group {
            switch phase {
            case .loading:
                loadingState
            case .ready:
                readyContent
            case .empty:
                emptyState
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
        .navigationTitle(CleanupCopy.screenTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isRunning)
        .safeAreaInset(edge: .bottom) {
            if phase == .ready {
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

    // MARK: - C0

    private var discardCandidates: [CleanupCandidate] {
        candidates.filter { $0.isMarkedNotUseful }
    }

    private var cardCandidates: [CleanupCandidate] {
        candidates.filter { $0.isSavedInCard && !$0.isMarkedNotUseful }
    }

    private var totalSavedCards: Int {
        candidates.reduce(0) { $0 + $1.cardCount }
    }

    private var readyContent: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(CleanupCopy.header)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(CleanupCopy.countCaption(
                        ready: candidates.count, cards: totalSavedCards
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("cleanup.counts")
                    if let notice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("cleanup.notice")
                    }
                }
            }

            if !discardCandidates.isEmpty {
                Section {
                    ForEach(discardCandidates) { candidate in
                        row(candidate)
                    }
                } header: {
                    sectionHeader(
                        title: CleanupCopy.sectionDiscardTitle,
                        caption: CleanupCopy.sectionDiscardCaption,
                        identifier: "cleanup.section.discard"
                    )
                }
            }

            if !cardCandidates.isEmpty {
                Section {
                    ForEach(cardCandidates) { candidate in
                        row(candidate)
                    }
                } header: {
                    sectionHeader(
                        title: CleanupCopy.sectionCardsTitle,
                        caption: CleanupCopy.sectionCardsCaption,
                        identifier: "cleanup.section.cards"
                    )
                }
            }
        }
        .listStyle(.plain)
        .accessibilityIdentifier("cleanup.list")
    }

    private func sectionHeader(
        title: String, caption: String, identifier: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .accessibilityIdentifier(identifier)
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textCase(nil)
    }

    private func row(_ candidate: CleanupCandidate) -> some View {
        HStack(alignment: .top, spacing: 10) {
            selectButton(candidate)
            Button {
                openReview(for: candidate)
            } label: {
                rowContent(candidate)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("cleanup.row")
            .accessibilityLabel(accessibilityLabel(candidate))
            .accessibilityHint("Double-tap to review.")
        }
        .padding(.vertical, 4)
    }

    private func selectButton(_ candidate: CleanupCandidate) -> some View {
        let selected = selection.contains(candidate.assetID)
        return Button {
            toggleSelection(candidate)
        } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("cleanup.row.select")
        .accessibilityLabel(selected ? "Selected" : "Not selected")
    }

    private func rowContent(_ candidate: CleanupCandidate) -> some View {
        HStack(alignment: .top, spacing: 12) {
            thumbnail(candidate.assetID, size: CGSize(width: 56, height: 78))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(dateText(candidate.createdAt))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(candidate.reasonLabel)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text(candidate.snippet ?? "No text preview.")
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                HStack(spacing: 10) {
                    if candidate.cardCount > 0 {
                        Label(
                            candidate.cardCount == 1
                                ? "Saved card"
                                : "Saved card (\(candidate.cardCount))",
                            systemImage: "rectangle.stack"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    if reviewed.contains(candidate.assetID) {
                        Text("Reviewed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .accessibilityIdentifier("cleanup.row.reviewed")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func accessibilityLabel(_ candidate: CleanupCandidate) -> String {
        var parts = [
            "\(dateText(candidate.createdAt)).",
            candidate.reasonLabel + ".",
        ]
        if let snippet = candidate.snippet {
            parts.append(snippet + ".")
        }
        parts.append(reviewed.contains(candidate.assetID) ? "Reviewed." : "Not reviewed.")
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

    private var bottomBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.footer)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("cleanup.footer.line")
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    selectionCountText
                    reviewButton
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(spacing: 12) {
                    selectionCountText
                    Spacer(minLength: 8)
                    reviewButton
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var selectionCountText: some View {
        Text(selection.count == 1 ? "1 selected" : "\(selection.count) selected")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityIdentifier("cleanup.selectionCount")
    }

    private var reviewButton: some View {
        Button {
            openReview(for: nil)
        } label: {
            Text(CleanupCopy.reviewButton(selection.count))
                .font(.headline)
                .frame(minHeight: 44)
                .padding(.horizontal, 8)
        }
        .buttonStyle(.borderedProminent)
        .disabled(selection.isEmpty)
        .accessibilityIdentifier("cleanup.footer.review")
    }

    // MARK: - States

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text(CleanupCopy.loadingText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(CleanupCopy.emptyTitle, systemImage: "checkmark.seal")
        } description: {
            Text(CleanupCopy.emptyBody)
        }
        .accessibilityIdentifier("cleanup.state.empty")
    }

    private var failedState: some View {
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

    private var blockedScanState: some View {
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

    private var blockedAccessState: some View {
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

    private var interruptedState: some View {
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
        }
        .accessibilityIdentifier("cleanup.state.blocked")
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
                    Text(item.reasons.contains(.markedNotUseful)
                        ? "Marked not useful"
                        : "Saved in a card")
                    .font(.subheadline.weight(.semibold))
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
            } else {
                Text(CleanupCopy.noReviewContent)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("cleanup.review.item")
    }

    private func reviewItemDate(_ item: CleanupBatchItem) -> String {
        guard let candidate = candidates.first(where: { $0.assetID == item.assetID })
            ?? previewCandidates.first(where: { $0.assetID == item.assetID }) else {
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
            get: { reviewed.contains(item.assetID) },
            set: { isOn in
                if isOn {
                    reviewed.insert(item.assetID)
                } else {
                    reviewed.remove(item.assetID)
                }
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
        guard let batch, !batch.items.isEmpty else { return false }
        return batch.items.allSatisfy { reviewed.contains($0.assetID) }
            && batch.isReviewable
    }

    // MARK: - Selection

    private func toggleSelection(_ candidate: CleanupCandidate) {
        if selection.contains(candidate.assetID) {
            selection.remove(candidate.assetID)
            reviewed.remove(candidate.assetID)
        } else {
            guard selection.count < Cleanup.maxSelectionCount else {
                showNotice(CleanupCopy.capNotice)
                return
            }
            selection.insert(candidate.assetID)
        }
    }

    private func openReview(for candidate: CleanupCandidate?) {
        if let candidate, !selection.contains(candidate.assetID) {
            guard selection.count < Cleanup.maxSelectionCount else {
                showNotice(CleanupCopy.capNotice)
                return
            }
            selection.insert(candidate.assetID)
        }
        guard !selection.isEmpty else { return }
        if usesPreviewFixtures {
            guard let prepared = previewBatchForSelection() else {
                showNotice(CleanupCopy.listChangedNotice)
                return
            }
            batch = prepared
            showReview = true
            return
        }
        Task {
            let previous = batch
            guard let prepared = await model.prepareCleanupBatch(ids: Array(selection)) else {
                // C4-2: a snapshot that no longer verifies keeps no batch and
                // no acknowledgement alive.
                let cleared = CleanupBatchRules.snapshotFailedState()
                batch = cleared.batch
                reviewed = cleared.acknowledged
                showNotice(CleanupCopy.listChangedNotice)
                await load()
                return
            }
            batch = prepared
            reviewed = CleanupBatchRules.retainedAcknowledgements(
                acknowledged: reviewed, previous: previous, next: prepared
            )
            showReview = true
        }
    }

    private func keepInPhotos(_ item: CleanupBatchItem) {
        selection.remove(item.assetID)
        reviewed.remove(item.assetID)
        guard let current = batch else { return }
        let remaining = current.items.filter { $0.assetID != item.assetID }
        batch = remaining.isEmpty ? nil : CleanupBatch(items: remaining)
        if remaining.isEmpty { showReview = false }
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
                reviewed = []
                selection = []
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
        selection = []
        reviewed = []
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
        // Reuse an acknowledgement only for an item whose content is unchanged.
        let keptAcks = CleanupBatchRules.retainedAcknowledgements(
            acknowledged: reviewed, previous: previous, next: prepared
        )
        batch = prepared
        selection = Set(prepared.identifiers)
        reviewed = keptAcks
        self.summary = nil
        phase = .ready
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
        if usesPreviewFixtures {
            phase = .ready
            return
        }
        phase = .loading
        await load()
    }

    // MARK: - Loading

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
        guard let loaded = await model.loadCleanupCandidates() else {
            phase = .failed
            return
        }
        candidates = loaded
        let existing = Set(loaded.map(\.assetID))
        selection = selection.filter { existing.contains($0) }
        // C4-2: an acknowledgement survives a reload only while the candidate's
        // own content counts still match the reviewed item.
        reviewed = CleanupBatchRules.retainedAcknowledgements(
            acknowledged: reviewed, previous: batch, candidates: loaded
        )
        phase = loaded.isEmpty ? .empty : .ready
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
        let items = CleanupPreviewFixtures.batch.items.filter {
            selection.contains($0.assetID)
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
        confirmBatch = batch
        confirmCount = batch?.items.count ?? 0
        showConfirm = true
        #endif
    }

    private func applyPreview() {
        #if DEBUG
        guard let preview, !previewApplied else { return }
        previewApplied = true
        candidates = CleanupPreviewFixtures.candidates
        batch = CleanupPreviewFixtures.batch
        switch preview.screen {
        case .list:
            selection = Set(candidates.prefix(2).map(\.assetID))
            phase = .ready
        case .review:
            selection = Set(candidates.prefix(2).map(\.assetID))
            reviewed = [candidates[0].assetID]
            phase = .ready
            showReview = true
        case .confirm:
            selection = Set(candidates.prefix(2).map(\.assetID))
            reviewed = selection
            phase = .ready
            showReview = true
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
            candidates = []
            phase = .empty
        case .error:
            phase = .failed
        case .blockedAccess:
            phase = .blockedAccess
        case .blockedScan:
            phase = .blockedScan
        }
        #endif
    }
}

#if DEBUG
/// Preview route selector for the cleanup screens. Renders synthetic fixtures
/// only; never reads PhotoKit, the vault, or real OCR text.
struct CleanupPreview: Identifiable, Equatable {
    enum Screen: String {
        case list
        case review
        case confirm
        case progress
        case result
        case indexFailed
        case empty
        case error
        case blockedAccess
        case blockedScan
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
            reasons: [.markedNotUseful],
            snippet: "Synthetic screenshot line one. Synthetic line two."
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-02",
            createdAt: baseDate.addingTimeInterval(-86_400),
            score: 0.3,
            decision: .discard,
            lineCount: 1,
            cardCount: 1,
            reasons: [.markedNotUseful, .savedInCard],
            snippet: "Synthetic receipt line."
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-03",
            createdAt: baseDate.addingTimeInterval(-172_800),
            score: 0.9,
            decision: nil,
            lineCount: 2,
            cardCount: 1,
            reasons: [.savedInCard],
            snippet: "Synthetic article line one. Synthetic line two."
        ),
        CleanupCandidate(
            assetID: "synthetic-cleanup-04",
            createdAt: baseDate.addingTimeInterval(-259_200),
            score: 0.8,
            decision: nil,
            lineCount: 0,
            cardCount: 1,
            reasons: [.savedInCard],
            snippet: nil
        ),
    ]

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
}
#endif

import SwiftUI
import UIKit

/// C0 — asset detail with the capture entry and the Captured cards section.
/// The navigation title uses the screenshot date, never a filename, and no
/// surface here exposes a local identifier.
///
/// When opened from Library search results, `manualCheck` switches the chrome
/// to the wireframe's "Manual check" screen: a Results back button, a position
/// counter, Prev/Next paging that wraps through the ordered results, status
/// pills, and a Flag | Confirm bar. Flag and Confirm toggle existing
/// `ReviewDecision` labels only (Needs a look / Keep); nothing is deleted or
/// uploaded here.
struct AssetDetailView: View {
    let assetID: String
    /// Kept for previews; every live entry point offers capture today.
    var allowsCapture = true
    /// Search-results pager context. Nil keeps the Library detail unchanged.
    var manualCheck: ManualCheckContext? = nil

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var activeID: String?
    @State private var asset: VaultAsset?
    @State private var lines: [OCRLine] = []
    @State private var preview: UIImage?
    @State private var previewID: String?
    @State private var cards: [CaptureCard] = []
    @State private var sourceLabel: SourceAppLabel = .none
    @State private var decision: ReviewDecision?
    @State private var labelError = false
    @State private var showCapture = false
    @State private var showCorrection = false
    @State private var showExportText = false
    @State private var savedBannerCard: CaptureCard?
    @State private var bannerTask: Task<Void, Never>?

    private var isManualCheck: Bool { manualCheck != nil }

    /// The screenshot this screen currently shows. Paging changes it inside
    /// one Manual check screen; everywhere else it is the initial asset.
    private var currentID: String {
        activeID ?? manualCheck?.startID ?? assetID
    }

    private var manualIndex: Int {
        guard let manualCheck else { return 0 }
        return manualCheck.assetIDs.firstIndex(of: currentID) ?? 0
    }

    private var manualTotal: Int {
        manualCheck?.assetIDs.count ?? 1
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let savedBannerCard {
                    savedBanner(savedBannerCard)
                }
                previewCard
                if isManualCheck {
                    manualChrome
                } else {
                    metadata
                }
                if let asset, asset.state == .failed {
                    failureCard(asset)
                }
                ocrCard
                cardsSection
                if isManualCheck {
                    Text(SearchCopy.manualHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("manual.hint")
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(isManualCheck ? SearchCopy.position(index: manualIndex, total: manualTotal) : detailTitle)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isManualCheck)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isManualCheck {
                manualBar
            }
        }
        .task { load() }
        .onChange(of: model.scanState) { _, _ in load() }
        .sheet(isPresented: $showCapture, onDismiss: load) {
            CaptureSheet(assetID: currentID) { card in
                showSavedBanner(card)
            }
        }
        .sheet(isPresented: $showCorrection, onDismiss: load) {
            SourceAppCorrectionSheet(assetID: currentID)
        }
        .sheet(isPresented: $showExportText) {
            ContentExportSheet(assetIDs: [currentID])
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isManualCheck {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    dismiss()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "chevron.left")
                        Text(SearchCopy.backToResults)
                    }
                }
                .frame(minHeight: 44)
                .accessibilityIdentifier("manual.back")
            }
            ToolbarItem(placement: .principal) {
                Text(SearchCopy.position(index: manualIndex, total: manualTotal))
                    .font(.headline.monospacedDigit())
                    .accessibilityLabel(
                        "Screenshot, \(SearchCopy.counter(index: manualIndex, total: manualTotal))"
                    )
                    .accessibilityIdentifier("manual.position")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                exportTextToolbarButton
                if allowsCapture { captureToolbarButton }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                exportTextToolbarButton
                if allowsCapture { captureToolbarButton }
            }
        }
    }

    private var exportTextToolbarButton: some View {
        Button {
            showExportText = true
        } label: {
            Label("Export text", systemImage: "square.and.arrow.up")
        }
        .disabled(lines.isEmpty && cards.isEmpty)
        .accessibilityIdentifier("detail.exportText")
    }

    private var captureToolbarButton: some View {
        Button {
            showCapture = true
        } label: {
            Label("Save as card", systemImage: "note.text.badge.plus")
        }
        .disabled(asset == nil)
        .accessibilityIdentifier("detail.captureButton")
    }

    private var detailTitle: String {
        guard let createdAt = asset?.createdAt else { return "Screenshot" }
        return createdAt.formatted(.dateTime.day().month(.abbreviated).year())
    }

    // MARK: - Manual check chrome

    private var manualChrome: some View {
        VStack(alignment: .leading, spacing: 12) {
            pagerRow
            statusRow
            metaStrip
        }
    }

    private var pagerRow: some View {
        HStack(spacing: 10) {
            Button {
                step(-1)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("Prev")
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(manualTotal <= 1)
            .accessibilityIdentifier("manual.prev")

            Spacer(minLength: 4)
            Text(SearchCopy.counter(index: manualIndex, total: manualTotal))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("manual.counter")
            Spacer(minLength: 4)

            Button {
                step(1)
            } label: {
                HStack(spacing: 4) {
                    Text("Next")
                    Image(systemName: "chevron.right")
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(manualTotal <= 1)
            .accessibilityIdentifier("manual.next")
        }
    }

    private var statusRow: some View {
        HStack(spacing: 8) {
            statusPill(SearchCopy.statusPrimary(decision), active: decision == .keep)
                .accessibilityIdentifier("manual.status.primary")
            statusPill(SearchCopy.statusFlag(decision), active: decision == .review)
                .accessibilityIdentifier("manual.status.flag")
            Spacer(minLength: 4)
            if let asset, asset.state != .indexed {
                stateChip(asset.state)
            }
        }
    }

    private func statusPill(_ text: String, active: Bool) -> some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                active ? Color.accentColor.opacity(0.16) : Color(.tertiarySystemFill),
                in: Capsule()
            )
            .foregroundStyle(active ? Color.accentColor : Color.secondary)
    }

    private var metaStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            metaRow(SearchCopy.metaCaptured, value: capturedText)
            HStack(alignment: .center, spacing: 10) {
                Text(SearchCopy.metaSourceApp)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 76, alignment: .leading)
                if sourceLabel.app != nil {
                    Button {
                        showCorrection = true
                    } label: {
                        SourceAppBadge(label: sourceLabel)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("detail.sourceApp")
                } else {
                    Text(SearchCopy.sourceAppUnknown)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("detail.sourceAppUnknown")
                }
                Spacer(minLength: 0)
            }
            metaRow(
                SearchCopy.metaText,
                value: SearchCopy.lineText(asset?.lineCount ?? lines.count)
                    + " · " + cardsText
            )
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 12)
        )
        .accessibilityIdentifier("manual.meta")
    }

    private func metaRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 76, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var capturedText: String {
        guard let createdAt = asset?.createdAt else { return "No date" }
        return createdAt.formatted(date: .abbreviated, time: .shortened)
    }

    private var cardsText: String {
        cards.count == 1 ? "1 card" : "\(cards.count) cards"
    }

    private var manualBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            if labelError {
                Text(SearchCopy.labelFailed)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("manual.error")
            }
            HStack(spacing: 12) {
                Button {
                    toggleDecision(.flag)
                } label: {
                    Label(
                        SearchCopy.flag,
                        systemImage: decision == .review ? "flag.fill" : "flag"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .tint(decision == .review ? .orange : nil)
                .accessibilityIdentifier("manual.flag")
                .accessibilityValue(
                    decision == .review ? SearchCopy.flagged : SearchCopy.notFlagged
                )
                .accessibilityHint("Toggles the Needs a look label. Nothing is deleted.")

                Button {
                    toggleDecision(.confirm)
                } label: {
                    Label(
                        decision == .keep ? SearchCopy.checked : SearchCopy.confirm,
                        systemImage: decision == .keep
                            ? "checkmark.circle.fill" : "checkmark.circle"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("manual.confirm")
                .accessibilityValue(
                    decision == .keep ? SearchCopy.checked : SearchCopy.unreviewed
                )
                .accessibilityHint("Toggles the Keep label. Nothing is deleted.")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .accessibilityIdentifier("manual.bar")
    }

    private func step(_ delta: Int) {
        guard let manualCheck,
              let next = SearchSelectionRules.step(
                  from: manualIndex, by: delta, total: manualCheck.assetIDs.count
              ) else { return }
        activeID = manualCheck.assetIDs[next]
        labelError = false
        load()
    }

    private func toggleDecision(_ action: ManualDecisionAction) {
        let id = currentID
        let next = SearchSelectionRules.nextDecision(current: decision, action: action)
        let ok: Bool
        if let next {
            ok = model.setDecision(next, forAssetID: id)
        } else {
            ok = model.clearDecision(forAssetID: id)
        }
        labelError = !ok
        if ok {
            decision = model.reviewRow(assetID: id)?.decision ?? next
        }
    }

    // MARK: - Existing detail

    private var previewCard: some View {
        ZStack {
            Color(.secondarySystemBackground)
            if let preview {
                Image(uiImage: preview)
                    .resizable()
                    .scaledToFit()
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isManualCheck ? 420 : 360)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var metadata: some View {
        if let asset {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    stateChip(asset.state)
                    if sourceLabel.app != nil {
                        Button {
                            showCorrection = true
                        } label: {
                            SourceAppBadge(label: sourceLabel)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("detail.sourceApp")
                    }
                    Spacer()
                    if let createdAt = asset.createdAt {
                        Text(createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(asset.lineCount) OCR lines")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func failureCard(_ asset: VaultAsset) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Indexing failed", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.red)
            Text("This screenshot couldn't be indexed. Retry to try again.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button {
                model.retry(asset.id)
            } label: {
                Label("Retry This Screenshot", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isScanning)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var ocrCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Recognized text")
                    .font(.headline)
                Spacer()
                if let asset {
                    Button {
                        model.retry(asset.id)
                    } label: {
                        Label("Re-index", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                    .disabled(model.isScanning)
                }
            }

            if lines.isEmpty {
                Text(
                    asset?.state == .indexed
                        ? "No text was recognized in this screenshot."
                        : "This screenshot has not been indexed yet."
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(line.text)
                                .font(.subheadline)
                                .textSelection(.enabled)
                            Spacer(minLength: 4)
                            Text("\(Int(line.confidence * 100))%")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var cardsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Captured cards")
                    .font(.headline)
                Spacer()
                if allowsCapture {
                    Button {
                        showCapture = true
                    } label: {
                        Label("Save as card", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                    }
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("detail.saveCard")
                }
            }

            if cards.isEmpty {
                Text("No cards yet.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.cardsEmpty")
            } else {
                ForEach(cards) { card in
                    NavigationLink {
                        CardScreenView(cardID: card.id)
                    } label: {
                        CardRow(card: card)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("detail.cardsSection")
    }

    private func savedBanner(_ card: CaptureCard) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("Card saved. The screenshot is still in Photos.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            NavigationLink {
                CardScreenView(cardID: card.id)
            } label: {
                Text("View card")
                    .font(.subheadline.weight(.semibold))
            }
            .frame(minHeight: 44)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.saved.banner")
    }

    private func showSavedBanner(_ card: CaptureCard) {
        bannerTask?.cancel()
        withAnimation { savedBannerCard = card }
        cards = model.cards(assetID: currentID)
        bannerTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation { savedBannerCard = nil }
        }
    }

    private func stateChip(_ state: AssetState) -> some View {
        let (label, color): (String, Color) = switch state {
        case .indexed: ("Indexed", .green)
        case .failed: ("Failed", .red)
        case .indexing: ("Indexing", .blue)
        case .pending: ("Queued", .orange)
        }
        return Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func load() {
        let id = currentID
        asset = model.asset(id: id)
        lines = model.lines(for: id)
        cards = model.cards(assetID: id)
        sourceLabel = model.sourceLabel(assetID: id) ?? .none
        decision = model.reviewRow(assetID: id)?.decision
        savedBannerCard = nil
        guard previewID != id else { return }
        preview = nil
        previewID = id
        Task {
            let image = await PhotoLibrary().preview(assetID: id)
            guard currentID == id else { return }
            preview = image
        }
    }
}

private struct CardRow: View {
    let card: CaptureCard

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.title ?? card.kind.label)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(card.body.isEmpty ? card.kind.label : snippet)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var icon: String {
        switch card.kind {
        case .note: "note.text"
        case .quote: "quote.opening"
        case .link: "link"
        case .receipt: "doc.text"
        case .translation: "character.bubble"
        }
    }

    private var snippet: String {
        let collapsed = card.body
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(collapsed.prefix(80))
    }

    private var accessibilityLabel: String {
        let title = card.title ?? card.kind.label
        return "\(title), \(card.kind.label) card. Double-tap to open."
    }
}

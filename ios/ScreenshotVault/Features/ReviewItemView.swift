import SwiftUI
import UIKit

/// R1 — one review item (spec §6.3). Shows the screenshot context, the full
/// reason, Keep / Review / Not useful, a 5-second undo, and a Capture card
/// entry. "Not useful" is a label; nothing here deletes a screenshot.
struct ReviewItemView: View {
    let assetID: String

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct SingleUndo {
        let previous: ReviewDecision?
        let applied: ReviewDecision
    }

    @State private var row: ReviewRow?
    @State private var lines: [OCRLine] = []
    @State private var loadFailed = false
    @State private var undo: SingleUndo?
    @State private var undoTask: Task<Void, Never>?
    @State private var showCapture = false
    @State private var showCorrection = false
    @State private var savedCard: CaptureCard?

    var body: some View {
        Group {
            if let row {
                content(row)
            } else if loadFailed {
                failedState
            } else {
                loadingState
            }
        }
        .navigationTitle("Review")
        .navigationBarTitleDisplayMode(.inline)
        .task { load() }
        .sheet(isPresented: $showCapture, onDismiss: load) {
            CaptureSheet(assetID: assetID) { card in
                savedCard = card
            }
        }
        .sheet(isPresented: $showCorrection, onDismiss: load) {
            SourceAppCorrectionSheet(assetID: assetID)
        }
        .safeAreaInset(edge: .bottom) {
            if let undo {
                HStack(spacing: 12) {
                    Text(ReviewCopy.appliedToast(undo.applied))
                        .font(.subheadline)
                    Spacer()
                    Button("Undo") { undoDecision(undo) }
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
                .padding(12)
            }
        }
    }

    private func content(_ row: ReviewRow) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 14) {
                    AssetThumbnail(assetID: assetID, size: CGSize(width: 120, height: 168))
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 8) {
                        Text(row.createdAt?.formatted(
                            .dateTime.day().month(.wide).year()
                        ) ?? "Screenshot")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                        Button {
                            showCorrection = true
                        } label: {
                            if row.sourceApp.app != nil {
                                SourceAppBadge(label: row.sourceApp)
                            } else {
                                Text("Source app unknown")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(row.sourceApp.app == nil)

                        HStack(spacing: 5) {
                            Circle()
                                .fill(.secondary)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                            Text(row.band?.label ?? "Not scored yet")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                }

                Text(ReviewCopy.reasonSentence(row.reason))
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("review.item.reason")

                whyDisclosure(row)

                decisionControl(row)

                Text(ReviewCopy.labelOnly)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Button {
                    showCapture = true
                } label: {
                    Label("Capture card", systemImage: "note.text.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("review.capture")

                if let savedCard {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Card saved. The screenshot is still in Photos.")
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        NavigationLink {
                            CardScreenView(cardID: savedCard.id)
                        } label: {
                            Text("View card")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(minHeight: 44)
                    }
                    .padding(12)
                    .background(
                        Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("capture.saved.banner")
                    .id(savedCard.id)
                }

                ocrPreview
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityIdentifier("review.item")
    }

    private func whyDisclosure(_ row: ReviewRow) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text(ReviewCopy.whyScored)
                Text(ReviewCopy.reasonSentence(row.reason))
                Text(ReviewCopy.whyOverride)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
        } label: {
            Text(ReviewCopy.whyTitle)
                .font(.subheadline.weight(.semibold))
        }
        .accessibilityIdentifier("review.why")
    }

    private func decisionControl(_ row: ReviewRow) -> some View {
        let options = ReviewDecision.allCases
        return Group {
            if dynamicTypeSize >= .accessibility3 {
                VStack(spacing: 8) {
                    ForEach(options, id: \.rawValue) { decision in
                        decisionButton(decision, selected: row.decision)
                    }
                }
            } else {
                HStack(spacing: 8) {
                    ForEach(options, id: \.rawValue) { decision in
                        decisionButton(decision, selected: row.decision)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("review.decisions")
    }

    private func decisionButton(
        _ decision: ReviewDecision, selected: ReviewDecision?
    ) -> some View {
        let isSelected = selected == decision
        return Button {
            apply(decision)
        } label: {
            Text(ReviewCopy.actionLabel(decision))
                .font(.subheadline.weight(isSelected ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .buttonStyle(.bordered)
        .tint(isSelected ? .accentColor : nil)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.accentColor.opacity(0.12))
            }
        }
        .accessibilityIdentifier("review.decision.\(decision.rawValue)")
        .accessibilityLabel(ReviewCopy.actionLabel(decision))
        .accessibilityValue(isSelected ? "selected" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var ocrPreview: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recognized text")
                .font(.headline)
            if lines.isEmpty {
                Text("No text was recognized in this screenshot.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lines) { line in
                    Text(line.text)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(.secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 14)
        )
    }

    private var loadingState: some View {
        VStack(spacing: 12) {
            ProgressView()
            Text("Opening screenshot…")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("review.item.state.loading")
    }

    private var failedState: some View {
        ContentUnavailableView {
            Label("Couldn't open this screenshot", systemImage: "exclamationmark.triangle")
        } description: {
            Text("Nothing was changed. You can try again or go back.")
        } actions: {
            Button("Try Again") { load() }
                .buttonStyle(.borderedProminent)
                .frame(minHeight: 44)
            Button("Back") { dismiss() }
                .frame(minHeight: 44)
        }
        .accessibilityIdentifier("review.item.state.error")
    }

    private func load() {
        row = model.reviewRow(assetID: assetID)
        loadFailed = row == nil
        lines = model.lines(for: assetID)
    }

    private func apply(_ decision: ReviewDecision) {
        guard let row else { return }
        let previous = row.decision
        guard model.setDecision(decision, forAssetID: assetID) else { return }
        self.row = model.reviewRow(assetID: assetID) ?? row.with(decision: decision)
        showUndo(SingleUndo(previous: previous, applied: decision))
    }

    private func undoDecision(_ undo: SingleUndo) {
        if let previous = undo.previous {
            model.setDecision(previous, forAssetID: assetID)
        } else {
            model.clearDecision(forAssetID: assetID)
        }
        self.row = model.reviewRow(assetID: assetID) ?? self.row
        clearUndo()
    }

    private func showUndo(_ undo: SingleUndo) {
        undoTask?.cancel()
        withAnimation(reduceMotion ? nil : .default) { self.undo = undo }
        undoTask = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .default) { self.undo = nil }
        }
    }

    private func clearUndo() {
        undoTask?.cancel()
        undoTask = nil
        withAnimation(reduceMotion ? nil : .default) { undo = nil }
    }
}

import SwiftUI

/// Shared C0 chrome for the two Review-modal surfaces (R2 spec §3.3).
///
/// Cleanup and Review both open a 3-column Photos-like grid of reviewable
/// screenshots with the same tile, the same badges, the same 44 pt checkmark
/// overlay, the same accessibility identifiers, and the same three-slot bottom
/// bar. They live here so the two surfaces can never drift apart in hit target,
/// copy, or identifier. This file is view-only: no PhotoKit mutation, no vault
/// write, no network. All actions arrive as closures owned by the caller.
///
/// Cleanup's behaviour is unchanged by the extraction: the tile and bar below
/// are the shipped R1 implementations, moved verbatim.

/// One square grid tile. Browse tap opens review; select-mode tap toggles the
/// in-memory selection; a zero-content tile is never selectable and never shows
/// a checkmark.
struct CleanupGridTile: View {
    let candidate: CleanupCandidate
    let selectMode: Bool
    let selected: Bool
    /// Preview fixtures draw a placeholder instead of a PhotoKit thumbnail.
    let usesPreviewThumbnail: Bool
    let onTap: () -> Void
    let onToggle: () -> Void

    private var isNoContent: Bool { !candidate.hasContent }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onTap) {
                Color.clear
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        GeometryReader { proxy in
                            thumbnail(size: proxy.size)
                                .frame(width: proxy.size.width, height: proxy.size.height)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(alignment: .bottomLeading) {
                        badges
                            .padding(6)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .disabled(isNoContent)
            .accessibilityIdentifier(
                isNoContent ? "cleanup.grid.tile.nocontent" : "cleanup.grid.tile"
            )
            .accessibilityLabel(
                CleanupCopy.tileLabel(
                    date: dateText,
                    decision: candidate.decision,
                    hasCard: candidate.hasCardContent,
                    hasContent: !isNoContent
                )
            )
            .accessibilityValue(
                CleanupCopy.tileValue(
                    selectMode: selectMode,
                    selected: selected,
                    hasContent: !isNoContent
                )
            )
            .accessibilityHint(
                CleanupCopy.tileHint(selectMode: selectMode, hasContent: !isNoContent)
            )

            if selectMode && !isNoContent {
                Button(action: onToggle) {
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
                .accessibilityLabel(CleanupCopy.selectOverlayLabel)
                .accessibilityValue(
                    selected ? CleanupCopy.checkedValue : CleanupCopy.notCheckedValue
                )
                .accessibilityHint(CleanupCopy.tileToggleHint)
            }
        }
    }

    /// R2: visual badges are only Card (a readable saved card) and Kept (the
    /// stored Keep tag). No OCR text, date, score, filename, or identifier is
    /// rendered on a tile.
    @ViewBuilder
    private var badges: some View {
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

    private var dateText: String { CleanupChrome.dateText(candidate.createdAt) }

    @ViewBuilder
    private func thumbnail(size: CGSize) -> some View {
        if usesPreviewThumbnail {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(.tertiarySystemFill))
                .frame(width: size.width, height: size.height)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
                .accessibilityHidden(true)
        } else {
            AssetThumbnail(assetID: candidate.assetID, size: size)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
        }
    }
}

/// The exact three-slot C0 bottom bar: Keep, Select All / Deselect All, and the
/// Cleanup action. Keep clears the in-memory selection and nothing else. The
/// action title stays visible at zero and is disabled there.
struct CleanupActionBar: View {
    let selectionCount: Int
    let middleTitle: String
    let middleEnabled: Bool
    let middleHint: String
    let reviewEnabled: Bool
    let onKeep: () -> Void
    let onMiddle: () -> Void
    let onReview: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.selectionCount(selectionCount))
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
        Button(CleanupCopy.keep, action: onKeep)
            .frame(minHeight: 44)
            .accessibilityIdentifier("cleanup.bottombar.keep")
            .accessibilityHint("Clears the selection. Nothing is deleted.")
    }

    private var middleButton: some View {
        Button(middleTitle, action: onMiddle)
            .frame(minHeight: 44)
            .disabled(!middleEnabled)
            .accessibilityIdentifier("cleanup.bottombar.selectAll")
            .accessibilityHint(middleHint)
    }

    private var reviewButton: some View {
        Button(action: onReview) {
            Text(CleanupCopy.reviewButton(selectionCount))
                .font(.headline)
                .frame(minHeight: 44)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!reviewEnabled)
        .accessibilityIdentifier("cleanup.bottombar.review")
    }
}

/// The Review tab's select-mode bar: Keep, Export N…, and Review N…. Select
/// All / Deselect All lives in the Review toolbar while selecting. Keep clears
/// the in-memory selection and nothing else; Export opens the combined content
/// export sheet; Review opens the text-review flow. Both action titles stay
/// visible at zero and are disabled there.
struct ReviewSelectionBar: View {
    let selectionCount: Int
    let exportTitle: String
    let exportEnabled: Bool
    let reviewEnabled: Bool
    let onKeep: () -> Void
    let onExport: () -> Void
    let onReview: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(CleanupCopy.selectionCount(selectionCount))
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("cleanup.selectionCount")

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    keepButton
                    exportButton
                    reviewButton
                }
            } else {
                HStack(spacing: 12) {
                    keepButton
                    Spacer(minLength: 4)
                    exportButton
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
        Button(CleanupCopy.keep, action: onKeep)
            .frame(minHeight: 44)
            .accessibilityIdentifier("cleanup.bottombar.keep")
            .accessibilityHint("Clears the selection. Nothing is deleted.")
    }

    private var exportButton: some View {
        Button(exportTitle, action: onExport)
            .frame(minHeight: 44)
            .disabled(!exportEnabled)
            .accessibilityIdentifier("cleanup.bottombar.export")
            .accessibilityHint("Exports the selected screenshots' text and saved cards as one file. Nothing is deleted.")
    }

    private var reviewButton: some View {
        Button(action: onReview) {
            Text(CleanupCopy.reviewButton(selectionCount))
                .font(.headline)
                .frame(minHeight: 44)
                .padding(.horizontal, 6)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!reviewEnabled)
        .accessibilityIdentifier("cleanup.bottombar.review")
    }
}

/// Chrome-only formatting shared by the tile and the T1 item row.
enum CleanupChrome {
    static func dateText(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "No date"
    }
}

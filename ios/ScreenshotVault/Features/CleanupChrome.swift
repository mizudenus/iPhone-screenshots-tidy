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
            .accessibilityLabel(label)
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
                .accessibilityLabel(selected ? "Deselect screenshot" : "Select screenshot")
                .accessibilityValue(selected ? "Selected" : "Not selected")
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

    private var label: String {
        if isNoContent {
            return "\(CleanupChrome.dateText(candidate.createdAt)). "
                + "No text to review. Not available."
        }
        var parts = [
            "\(CleanupChrome.dateText(candidate.createdAt)).",
            candidate.decisionLabel + "."
        ]
        if candidate.hasCardContent {
            parts.append(CleanupCopy.cardBadge + ".")
        }
        if candidate.isKept {
            parts.append(CleanupCopy.keptBadge + ".")
        }
        parts.append(selectMode ? "Reviewable." : "Reviewable. Double-tap to review.")
        return parts.joined(separator: " ")
    }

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

/// Chrome-only formatting shared by the tile and the T1 item row.
enum CleanupChrome {
    static func dateText(_ date: Date?) -> String {
        date?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "No date"
    }
}

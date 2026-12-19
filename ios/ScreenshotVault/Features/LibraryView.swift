import SwiftUI
import UIKit

/// The Library tab: one grid of indexed screenshots with the search bar on top
/// and a tappable scan-status pill (opens the Scan sheet). Typing in the search
/// bar replaces the grid with search results; clearing it returns to the grid.
struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedID: String?
    @State private var editingRecents = false

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        NavigationStack {
            Group {
                if trimmedQuery.isEmpty {
                    libraryScroll
                        .navigationTitle("Screenshot Vault")
                        .navigationBarTitleDisplayMode(.large)
                } else {
                    SearchResultsScreen()
                        .background(Color(.systemGroupedBackground))
                }
            }
            .searchable(
                text: $model.query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search text inside screenshots"
            )
            .task(id: model.query) {
                if trimmedQuery.isEmpty {
                    model.search("")
                    return
                }
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard !Task.isCancelled else { return }
                model.search(model.query)
            }
            .onSubmit(of: .search) {
                model.recordRecentSearch(model.query)
            }
            .sheet(isPresented: $editingRecents) {
                RecentSearchesEditSheet()
            }
            #if DEBUG
            .task {
                if ProcessInfo.processInfo.arguments.contains("-library-recents-edit-preview") {
                    editingRecents = true
                }
            }
            #endif
            // One VoiceOver announcement per settled, non-failed, non-empty search.
            .onChange(of: model.isSearching) { _, isSearching in
                guard !isSearching,
                      !trimmedQuery.isEmpty,
                      !model.searchFailed else { return }
                let count = model.searchResults.count
                let message: String
                if count == 0 {
                    message = "No screenshots match"
                } else if count == 1 {
                    message = "1 screenshot matches"
                } else {
                    message = "\(count) screenshots match"
                }
                UIAccessibility.post(notification: .announcement, argument: message)
            }
            .refreshable { model.refresh() }
            .navigationDestination(item: $selectedID) { id in
                AssetDetailView(assetID: id)
            }
        }
    }

    private var trimmedQuery: String {
        model.query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var libraryScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !model.recentSearches.isEmpty { recentSearchesSection }
                header
                if showsStatusPill { statusPill }
                if model.isScanning { scanBanner }
                content
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
        .background(Color(.systemGroupedBackground))
    }

    /// Top-five cached searches under the search bar; tapping one runs it
    /// immediately. Edit opens the manual edit sheet (rename, remove, clear).
    private var recentSearchesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(RecentSearchesCopy.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(RecentSearchesCopy.edit) {
                    editingRecents = true
                }
                .font(.caption.weight(.semibold))
                .frame(minHeight: 44)
                .accessibilityIdentifier("library.recents.edit")
                .accessibilityHint("Change or remove your recent searches.")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.recentSearches, id: \.self) { text in
                        Button {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil, from: nil, for: nil
                            )
                            model.useRecentSearch(text)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text(text)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                            .background(
                                Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(Color(.separator).opacity(0.4), lineWidth: 1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("library.recents.chip")
                        .accessibilityHint(RecentSearchesCopy.chipHint)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("library.recents")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.stats.total == 0 {
                Text("Index screenshots to search the text inside them.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text(
                    "\(model.stats.indexed) of \(model.stats.total) screenshots indexed · \(model.stats.lines) text lines"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }

            if model.bannerError != nil {
                Text("Couldn't load your library. Your screenshots are unchanged.")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("library.error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The scan is now a background service rather than a tab: this pill is
    /// its always-visible state and opens the Scan sheet for details, retry,
    /// and pause/resume.
    private var showsStatusPill: Bool {
        model.hasPhotoAccess && (model.stats.total > 0 || model.isScanning)
    }

    private var statusPill: some View {
        Button {
            model.showsScanSheet = true
        } label: {
            HStack(spacing: 8) {
                if model.isScanning {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Scanning \(model.processed) of \(model.queueCount) · \(Int(model.progress * 100))%")
                } else if model.showsDiskWarning {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                    Text("Storage is low — scanning is paused")
                } else if model.stats.failed > 0 {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text("\(model.stats.failed) couldn't be read")
                } else if model.stats.pending > 0 {
                    Image(systemName: "clock")
                        .foregroundStyle(.orange)
                    Text("\(model.stats.pending) queued to scan")
                } else {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("All \(model.stats.indexed) screenshots indexed")
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.scanStatus")
        .accessibilityHint("Shows scan status and controls.")
    }

    private var scanBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(scanTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(Int(model.progress * 100))%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: model.progress)
            if let filename = model.currentFilename {
                Text(filename)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var scanTitle: String {
        switch model.scanState {
        case .requestingAccess: "Requesting photo access…"
        case .enumerating: "Finding screenshots…"
        case .indexing: "Reading text on device…"
        default: "Working…"
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.hasPhotoAccess {
            ContentUnavailableView {
                Label("Photos access needed", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("Screenshot Vault reads screenshots on this device. Nothing is uploaded.")
            } actions: {
                Button("Allow Photos Access") { model.requestAccessAndScan() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 40)
        } else if model.assets.isEmpty {
            ContentUnavailableView {
                Label("No screenshots yet", systemImage: "photo.stack")
            } description: {
                Text("Take a screenshot, then run a scan to make its text searchable.")
            } actions: {
                Button("Scan Screenshots") { model.requestAccessAndScan() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(.top, 30)
        } else {
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(model.assets) { asset in
                    Button {
                        selectedID = asset.id
                    } label: {
                        LibraryCell(asset: asset)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private struct LibraryCell: View {
    let asset: VaultAsset

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            AssetThumbnail(assetID: asset.id, size: CGSize(width: 104, height: 150))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    stateBadge
                        .padding(6)
                }
                .overlay(alignment: .bottomLeading) {
                    if asset.lineCount > 0 {
                        Text("\(asset.lineCount) lines")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(6)
                    }
                }

            Text(asset.filename)
                .font(.caption2)
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var stateBadge: some View {
        switch asset.state {
        case .indexed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.white, .green)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.white, .red)
        case .indexing:
            ProgressView()
                .controlSize(.mini)
                .padding(4)
                .background(.ultraThinMaterial, in: Circle())
        case .pending:
            Image(systemName: "clock.fill")
                .foregroundStyle(.white, .orange)
        }
    }
}

/// Manual edit sheet for the cached recent searches: rename inline, remove a
/// row, or clear the list. Saving trims, drops blanks/duplicates, and caps at
/// five; everything stays on this iPhone.
struct RecentSearchesEditSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var drafts: [Draft] = []

    private struct Draft: Identifiable, Equatable {
        let id = UUID()
        var text: String
    }

    var body: some View {
        NavigationStack {
            List {
                if drafts.isEmpty {
                    Text(RecentSearchesCopy.empty)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .accessibilityIdentifier("recents.edit.empty")
                } else {
                    Section {
                        ForEach($drafts) { $draft in
                            HStack(spacing: 8) {
                                TextField(RecentSearchesCopy.fieldPlaceholder, text: $draft.text)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                    .submitLabel(.done)
                                    .accessibilityIdentifier("recents.edit.field")
                                Button(role: .destructive) {
                                    drafts.removeAll { $0.id == draft.id }
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                        .frame(width: 44, height: 44)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(RecentSearchesCopy.removeLabel)
                                .accessibilityIdentifier("recents.edit.remove")
                            }
                            .frame(minHeight: 44)
                        }
                    } footer: {
                        Text(RecentSearchesCopy.footer)
                    }
                }
            }
            .navigationTitle(RecentSearchesCopy.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(RecentSearchesCopy.cancel) { dismiss() }
                        .accessibilityIdentifier("recents.edit.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(RecentSearchesCopy.done) {
                        model.applyRecentSearchEdits(drafts.map(\.text))
                        dismiss()
                    }
                    .font(.body.weight(.semibold))
                    .accessibilityIdentifier("recents.edit.done")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            drafts = model.recentSearches.map { Draft(text: $0) }
        }
        .accessibilityIdentifier("recents.edit.sheet")
    }
}

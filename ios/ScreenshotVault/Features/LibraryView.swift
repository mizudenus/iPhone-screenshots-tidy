import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @State private var selectedID: String?

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 10)]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if model.isScanning { scanBanner }
                    content
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Screenshot Vault")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                // X1: saved cards are a screen off the Library toolbar, never
                // a fifth tab (spec §3.1). Tabs stay Library/Search/Review/Scan.
                ToolbarItem(placement: .topBarLeading) {
                    NavigationLink {
                        CardsListView()
                    } label: {
                        Text("Cards")
                    }
                    .accessibilityIdentifier("library.cards")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    if model.isScanning {
                        Button("Pause") { model.pauseScan() }
                    } else {
                        Button {
                            model.requestAccessAndScan()
                        } label: {
                            Label("Scan", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }
            }
            .refreshable { model.refresh() }
            .navigationDestination(item: $selectedID) { id in
                AssetDetailView(assetID: id)
            }
        }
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

            HStack(spacing: 12) {
                if model.stats.pending > 0 {
                    Label("\(model.stats.pending) queued", systemImage: "clock")
                }
                if model.stats.failed > 0 {
                    Button {
                        model.retryFailed()
                    } label: {
                        Label("\(model.stats.failed) failed · Retry", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                    }
                }
            }
            .font(.caption)

            if model.bannerError != nil {
                Text("Couldn't load your library. Your screenshots are unchanged.")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .accessibilityIdentifier("library.error")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

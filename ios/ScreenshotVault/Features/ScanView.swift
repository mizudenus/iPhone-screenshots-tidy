import Photos
import SwiftUI

struct ScanView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    hero
                    if model.showsDiskWarning && !model.isScanning { diskWarning }
                    statsGrid
                    if model.isScanning { progressCard }
                    controls
                    if let message = resultMessage { messageCard(message) }
                    failures
                    privacyNote
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Scan")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("scan.done")
                }
            }
            .refreshable { model.refresh() }
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 30))
                    .foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Find any screenshot by its words")
                        .font(.headline)
                    Text("Screenshots only. Vision OCR runs on this iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text(
                "Scanning reads the text inside each screenshot and builds a local full-text index. The original image stays in Photos; this app stores text, boxes, and a thumbnail reference."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private var statsGrid: some View {
        LazyVGrid(
            columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
            spacing: 10
        ) {
            StatCard(title: "Indexed", value: model.stats.indexed, tint: .green, identifier: "stat.indexed")
            StatCard(title: "Queued", value: model.stats.pending, tint: .orange, identifier: "stat.pending")
            StatCard(title: "Failed", value: model.stats.failed, tint: .red, identifier: "stat.failed")
            StatCard(title: "Text lines", value: model.stats.lines, tint: .blue, identifier: "stat.lines")
        }
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(progressTitle)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(model.processed)/\(model.queueCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: model.progress)
            if let current = model.currentFilename {
                Text(current)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var progressTitle: String {
        switch model.scanState {
        case .requestingAccess: "Waiting for Photos permission"
        case .enumerating: "Collecting screenshots"
        case .indexing: "Recognizing text"
        default: "Working"
        }
    }

    /// Blocking preflight for a nearly full disk. Scanning briefly downloads
    /// iCloud originals; below the threshold those fetches fail (CPL:1005 on
    /// device) and screenshots land in the failed state.
    private var diskWarning: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Free up space before scanning", systemImage: "externaldrive.badge.exclamationmark")
                .font(.headline)
                .foregroundStyle(.orange)
            Text(
                "Scanning briefly downloads screenshots that live in iCloud. With only \(model.freeDiskGB) GB free, those downloads fail and screenshots are marked failed. Free up at least \(AppModel.minimumFreeDiskGB) GB (Settings > General > iPhone Storage), then scan."
            )
            .font(.subheadline)
            .foregroundStyle(.secondary)
            Button {
                model.acknowledgeDiskWarningAndScan()
            } label: {
                Label("Continue Anyway", systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("scan.disk-continue")
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("scan.disk-warning")
    }

    @ViewBuilder
    private var controls: some View {
        if model.isScanning {
            Button {
                model.pauseScan()
            } label: {
                Label("Pause Scan", systemImage: "pause.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        } else if !model.showsDiskWarning {
            Button {
                model.requestAccessAndScan()
            } label: {
                Label(scanButtonTitle, systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .accessibilityIdentifier("scan.button")

            if model.stats.failed > 0 {
                Button {
                    model.retryFailed()
                } label: {
                    Label("Retry \(model.stats.failed) Failed", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private var scanButtonTitle: String {
        if model.authorization == .notDetermined {
            return "Allow Photos & Scan"
        }
        if model.stats.total == 0 {
            return "Scan Screenshots"
        }
        if model.stats.pending > 0 {
            return "Continue Scan (\(model.stats.pending))"
        }
        return "Scan Again"
    }

    private func messageCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: resultIsFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(resultIsFailure ? .red : .green)
            Text(message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private var resultIsFailure: Bool {
        if case .failed = model.scanState { return true }
        return false
    }

    private var resultMessage: String? {
        switch model.scanState {
        case .finished(let message): message
        case .failed(let message): message
        default: nil
        }
    }

    @ViewBuilder
    private var failures: some View {
        let failed = model.assets.filter { $0.state == .failed }
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Needs attention")
                    .font(.headline)
                ForEach(failed.prefix(5)) { asset in
                    HStack(alignment: .top) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(asset.filename)
                                .font(.caption.weight(.semibold))
                            Text("Couldn't be indexed. Retry to try again.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        Spacer()
                        Button("Retry") { model.retry(asset.id) }
                            .font(.caption)
                    }
                }
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var privacyNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("On-device by default", systemImage: "lock.shield")
                .font(.subheadline.weight(.semibold))
            Text(
                "No uploads, no analytics, and no automatic deletion. The vault stores OCR text and links to Photos assets; deleting screenshots is a separate reviewed step."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct StatCard: View {
    let title: String
    let value: Int
    let tint: Color
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(value)")
                .font(.title2.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .accessibilityIdentifier(identifier)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}

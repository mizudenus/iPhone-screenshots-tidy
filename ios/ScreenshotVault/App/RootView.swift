import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    #if DEBUG
    /// UI-evidence helper for `-export-preview` (X0 has no tap automation on
    /// this host). Never reachable in a Release build.
    @State private var previewCard: PreviewCard?
    /// UI-evidence helper for the X1 cards screens (`-cards-preview`,
    /// `-cards-select-preview`, `-cards-single-export-preview`,
    /// `-batch-export-preview`, `-cards-cap-preview`).
    @State private var previewCards = false
    /// UI-evidence helper for the Phase 4 cleanup screens
    /// (`-cleanup-preview` and its per-state variants). Synthetic fixtures
    /// only: no PhotoKit read, no vault row, no real OCR text.
    @State private var previewCleanup: CleanupPreview?
    /// UI-evidence helper for the R2 review states (`-review-preview`,
    /// `-review-select-preview`, `-review-cleanup-preview`). Synthetic rows
    /// only: no PhotoKit read, no vault row, no real OCR or card content.
    @State private var previewReview: ReviewPreview?
    #endif

    var body: some View {
        LibraryView()
            .onAppear {
            model.refresh()
            model.autoScanIfNeeded()
        }
        .sheet(isPresented: $model.showsScanSheet) {
            ScanView()
        }
        #if DEBUG
        .task { await runGateIfRequested() }
        .task { await presentExportPreviewIfRequested() }
        .task { await presentCardsPreviewIfRequested() }
        .task { presentCleanupPreviewIfRequested() }
        .task { presentReviewPreviewIfRequested() }
        .task { await prepareSearchPreviewIfRequested() }
        .fullScreenCover(item: $previewCard) { item in
            NavigationStack {
                CardScreenView(cardID: item.id)
            }
        }
        .fullScreenCover(isPresented: $previewCards) {
            NavigationStack {
                CardsListView()
            }
        }
        .fullScreenCover(item: $previewCleanup) { item in
            NavigationStack {
                CleanupView(preview: item)
            }
        }
        .fullScreenCover(item: $previewReview) { item in
            ReviewView(preview: item)
        }
        #endif
    }

    #if DEBUG
    private struct PreviewCard: Identifiable, Equatable {
        let id: String
    }

    /// `simctl launch ... -card-preview|-export-preview` opens real C2 on a
    /// synthetic card; `-export-preview` also lets C2 open X0, so the export
    /// screens can be captured without taps. The card text is synthetic; the
    /// export sheet writes no file until a person taps Share….
    private func presentExportPreviewIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-card-preview") || arguments.contains("-export-preview") else {
            return
        }

        model.refresh()
        var waited = 0
        while model.assets.isEmpty && waited < 240 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            model.refresh()
            waited += 1
        }
        guard let assetID = model.assets.first?.id else { return }

        // Reuse only a card this route created; never surface a user card in
        // evidence screenshots (C-EXPORT-8).
        if let existing = model.cards(assetID: assetID).first(where: { $0.title == "Synthetic export card" }) {
            previewCard = PreviewCard(id: existing.id)
            return
        }
        let card = try? model.createCard(
            assetID: assetID,
            kind: .receipt,
            title: "Synthetic export card",
            body: "Synthetic first paragraph.\n\nSynthetic second paragraph with a * and an _underscore_.",
            fields: ["merchant": "Example Merchant", "total": "12.34", "currency": "USD"]
        )
        if let card {
            previewCard = PreviewCard(id: card.id)
        }
    }

    /// `simctl launch ... -cards-preview|-cards-select-preview|
    /// -cards-single-export-preview|-batch-export-preview|-cards-cap-preview`
    /// seeds synthetic cards and opens the Cards screen. The select/single/
    /// batch flags also select cards and run the matching export route inside
    /// the screen; the cap flag selects all 50 to show the selection limit.
    /// Synthetic text only; no existing user card is shown, and no file is
    /// written until a person taps Share….
    private func presentCardsPreviewIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-cards-preview")
            || arguments.contains("-cards-select-preview")
            || arguments.contains("-cards-single-export-preview")
            || arguments.contains("-batch-export-preview")
            || arguments.contains("-cards-cap-preview") else {
            return
        }

        model.refresh()
        var waited = 0
        while model.assets.isEmpty && waited < 240 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            model.refresh()
            waited += 1
        }
        guard let assetID = model.assets.first?.id else { return }

        let specs: [(kind: CardKind, title: String, body: String, fields: [String: String])] = [
            (
                .note,
                "Synthetic batch card A",
                "Synthetic note body.",
                [:]
            ),
            (
                .quote,
                "Synthetic batch card B",
                "Synthetic quoted line.",
                ["attribution": "Synthetic attribution"]
            ),
            (
                .receipt,
                "Synthetic batch card C",
                "",
                ["merchant": "Example Merchant", "total": "12.34", "currency": "USD"]
            ),
        ]
        var wanted = specs
        if arguments.contains("-cards-cap-preview") {
            // 50 synthetic cards so the selection cap is visible without taps.
            wanted = (1...CardExport.maxBatchCount).map { index in
                (
                    .note,
                    String(format: "Synthetic cap card %02d", index),
                    "Synthetic cap body.",
                    [:]
                )
            }
        }
        let existing = model.cards(assetID: assetID)
        for spec in wanted where !existing.contains(where: { $0.title == spec.title }) {
            _ = try? model.createCard(
                assetID: assetID,
                kind: spec.kind,
                title: spec.title,
                body: spec.body,
                fields: spec.fields
            )
        }
        previewCards = true
    }

    /// `simctl launch ... -cleanup-preview|-cleanup-select-preview|
    /// -cleanup-review-preview|-cleanup-confirm-preview|-cleanup-kept-preview|
    /// -cleanup-nocontent-preview|-cleanup-empty-filter-preview|
    /// -cleanup-empty-nocontent-preview|-cleanup-page-failure-preview|
    /// -cleanup-progress-preview|-cleanup-result-preview|
    /// -cleanup-index-failed-preview|-cleanup-empty-preview|-cleanup-error-preview|
    /// -cleanup-blocked-access-preview|-cleanup-blocked-scan-preview|
    /// -cleanup-blocked-interrupted-preview`
    /// opens the matching cleanup state on synthetic fixtures. No PhotoKit
    /// read, no vault row, no real OCR or card content, and no deletion.
    private func presentCleanupPreviewIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        let routes: [(argument: String, screen: CleanupPreview.Screen)] = [
            ("-cleanup-preview", .list),
            ("-cleanup-select-preview", .select),
            ("-cleanup-review-preview", .review),
            ("-cleanup-confirm-preview", .confirm),
            ("-cleanup-kept-preview", .kept),
            ("-cleanup-nocontent-preview", .noContent),
            ("-cleanup-empty-filter-preview", .emptyFilter),
            ("-cleanup-empty-nocontent-preview", .emptyNoContent),
            ("-cleanup-page-failure-preview", .pageFailure),
            ("-cleanup-progress-preview", .progress),
            ("-cleanup-result-preview", .result),
            ("-cleanup-index-failed-preview", .indexFailed),
            ("-cleanup-empty-preview", .empty),
            ("-cleanup-error-preview", .error),
            ("-cleanup-blocked-access-preview", .blockedAccess),
            ("-cleanup-blocked-scan-preview", .blockedScan),
            ("-cleanup-blocked-interrupted-preview", .blockedInterrupted),
        ]
        guard let route = routes.first(where: { arguments.contains($0.argument) }) else {
            return
        }
        previewCleanup = CleanupPreview(screen: route.screen)
    }

    /// `simctl launch ... -review-preview|-review-select-preview|
    /// -review-cleanup-preview|-review-nocontent-preview` opens the matching R2
    /// Review state on synthetic rows. `-review-cleanup-preview` renders the
    /// seeded T1 text-review screen (the real CleanupView fixture), not the
    /// select bar; `-review-nocontent-preview` opens the no-content group. No
    /// PhotoKit read, no vault row, no real OCR or card content.
    private func presentReviewPreviewIfRequested() {
        let arguments = ProcessInfo.processInfo.arguments
        let routes: [(argument: String, screen: ReviewPreview.Screen)] = [
            ("-review-preview", .list),
            ("-review-select-preview", .select),
            ("-review-cleanup-preview", .t1Review),
            ("-review-nocontent-preview", .noContent),
        ]
        guard let route = routes.first(where: { arguments.contains($0.argument) }) else {
            return
        }
        previewReview = ReviewPreview(screen: route.screen)
    }

    /// `-search-select-preview|-search-single-preview|-search-manual-preview|
    /// -search-export-preview|-search-delete-preview` runs the `duolingo`
    /// search so the rebuilt results screen can render its select states.
    /// SearchResultsScreen applies the mode once results and details load.
    /// Simulator index only; no deletion runs without a person confirming.
    private func prepareSearchPreviewIfRequested() async {
        let arguments = ProcessInfo.processInfo.arguments
        let modes = [
            "-search-select-preview", "-search-single-preview",
            "-search-manual-preview", "-search-export-preview",
            "-search-delete-preview",
        ]
        guard modes.contains(where: { arguments.contains($0) }) else { return }
        model.refresh()
        model.query = "duolingo"
        model.search("duolingo")
    }
    #endif

    #if DEBUG
    // Headless simulator evidence: `simctl launch ... -gate` scans, searches
    // "duolingo", then writes Documents/gate.json for the host to collect.
    private func runGateIfRequested() async {
        guard ProcessInfo.processInfo.arguments.contains("-gate") else { return }

        model.refresh()
        model.requestAccessAndScan()

        var started = false
        let deadline = Date().addingTimeInterval(gateTimeout)
        while Date() < deadline {
            if model.isScanning || isTerminal(model.scanState) {
                started = true
            }
            if started && !model.isScanning { break }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }

        model.query = "duolingo"
        model.search("duolingo")
        for _ in 0..<100 where model.isSearching {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        let latency = await model.benchmarkSearch(
            ["duolingo", "streak", "XP", "olingo", "翻译"]
        )

        model.selectedTab = 0
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        writeGateReport(latency: latency)
    }

    private var gateTimeout: TimeInterval {
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-gate-timeout"),
           index + 1 < args.count,
           let value = TimeInterval(args[index + 1]) {
            return value
        }
        return 180
    }

    private func isTerminal(_ state: AppModel.ScanState) -> Bool {
        switch state {
        case .finished, .failed: true
        default: false
        }
    }

    /// Stable case name for gate evidence: never the associated message text.
    private func scanStateName(_ state: AppModel.ScanState) -> String {
        switch state {
        case .idle: "idle"
        case .requestingAccess: "requestingAccess"
        case .enumerating: "enumerating"
        case .indexing: "indexing"
        case .finished: "finished"
        case .failed: "failed"
        }
    }

    private func writeGateReport(latency: [String: [String: Double]]) {
        var info: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()),
            "scanState": scanStateName(model.scanState),
            "authorization": Int(model.authorization.rawValue),
            "total": model.stats.total,
            "indexed": model.stats.indexed,
            "failed": model.stats.failed,
            "pending": model.stats.pending,
            "lines": model.stats.lines,
            "query": "duolingo",
            "searchHits": model.searchResults.count,
            "latencyMs": latency,
            "failBuckets": model.failureBuckets,
            "failDomains": model.failDomains,
            "failCodes": model.failCodes,
            "failCloud": model.failCloud,
            "fallbackAttempted": model.fallbackAttempted,
            "fallbackSucceeded": model.fallbackSucceeded,
            "failProbe": model.failProbe,
            "freeDiskGB": model.freeDiskGB,
        ]
        // Boolean only: proves the backup exclusion ran, without exposing any path.
        if let backupExcluded = model.backupExcluded {
            info["backupExcluded"] = backupExcluded
        }
        guard let data = try? JSONSerialization.data(
            withJSONObject: info, options: [.prettyPrinted, .sortedKeys]
        ) else { return }

        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? data.write(to: documents.appendingPathComponent("gate.json"))
        print("GATE_JSON \(String(decoding: data, as: UTF8.self))")
    }
    #endif
}

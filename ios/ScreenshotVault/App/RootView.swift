import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            LibraryView()
                .tag(0)
                .tabItem { Label("Library", systemImage: "photo.on.rectangle") }

            SearchView()
                .tag(1)
                .tabItem { Label("Search", systemImage: "magnifyingglass") }

            // Review is the third tab visually, tag 3 (spec §4). Scan keeps
            // tag 2 so the DEBUG tab-selection contract does not shift.
            ReviewView()
                .tag(3)
                .tabItem { Label("Review", systemImage: "checklist") }

            ScanView()
                .tag(2)
                .tabItem { Label("Scan", systemImage: "arrow.triangle.2.circlepath") }
        }
        .onAppear { model.refresh() }
        #if DEBUG
        .task { await runGateIfRequested() }
        #endif
    }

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

        model.selectedTab = 1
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

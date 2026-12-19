import Foundation
import Photos
import SwiftUI
import UIKit

/// Cross-thread mirror of "a scan owns the database queue". The detached
/// re-derivation reads it without hopping to the main actor, and `scanState`'s
/// observer keeps it in sync. Holds one bool; never any asset data.
private final class ScanActivity: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set(_ active: Bool) {
        lock.lock()
        value = active
        lock.unlock()
    }

    var isActive: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

@MainActor
final class AppModel: ObservableObject {
    enum ScanState: Equatable {
        case idle
        case requestingAccess
        case enumerating
        case indexing
        case finished(String)
        case failed(String)
    }

    /// Loading state for the Review tab. `failed` is message-free; the view
    /// shows its own copy so no error string or filename reaches the screen.
    enum ReviewLoadState: Equatable {
        case idle
        case loading
        case ready
        case failed
    }

    @Published var authorization: PHAuthorizationStatus
    @Published var stats = VaultStats.empty
    @Published var scanState: ScanState = .idle {
        didSet { scanActivity.set(isScanning) }
    }
    @Published var progress = 0.0
    @Published var processed = 0
    @Published var queueCount = 0
    @Published var currentFilename: String?
    @Published var assets: [VaultAsset] = []
    @Published var searchResults: [SearchHit] = []
    @Published var query = ""
    /// Top five previous searches, newest first. Plain user-entered text kept
    /// in this app's own defaults; never logged, synced, or sent anywhere.
    @Published var recentSearches: [String] = []
    @Published var isSearching = false
    /// True only once a search has run for 150 ms without finishing (S1).
    @Published var showsSearchProgress = false
    /// True when the last search could not read the on-device index.
    /// Message-free on purpose: the UI never shows the thrown error or the query.
    @Published var searchFailed = false
    /// Retained for ReviewView and the headless gate; the root shell is
    /// Library-only and no longer presents tabs.
    @Published var selectedTab = 0
    /// Presented as a sheet from Library's scan-status pill and from Review's
    /// "Open Scan" action; Scan is no longer a tab.
    @Published var showsScanSheet = false
    @Published var bannerError: String?
    /// Review queue snapshot and aggregate counts (never per-asset content).
    @Published var reviewRows: [ReviewRow] = []
    @Published var reviewCounts = VaultDatabase.ReviewQueueCounts()
    @Published var reviewLoadState: ReviewLoadState = .idle
    /// Review's snapshot bound, shared with the R2 selection prune: a snapshot
    /// shorter than this is complete, so a selected identifier missing from it
    /// really is gone.
    nonisolated static let reviewRowsLimit = 5_000
    /// Whole-GB free space on the app volume, refreshed on launch, refresh, and
    /// scan start. Gate evidence reports this integer.
    @Published private(set) var freeDiskGB = 0
    /// Set by the one-tap continue on the low-disk warning. Re-armed whenever
    /// free space recovers past the threshold so a new low disk warns again.
    @Published private(set) var diskWarningAcknowledged = false
    /// Aggregate-only progress of the one-time entity/score re-derivation
    /// (C-REDERIVE-5): considered / applied / skipped / failed / retries.
    /// Counts only; never an asset id, text, or per-asset output, and never a
    /// gate key.
    @Published private(set) var entityRescoreStats = EntityRescore.Stats()

    /// Below this much free space, PhotoKit's iCloud-original fetches fail with
    /// CloudPhotoLibraryErrorDomain:1005 (observed on device at under 1 GB).
    /// `nonisolated` so the off-main re-derivation can share the predicate.
    nonisolated static let minimumFreeDiskGB = 2

    private let database: VaultDatabase?
    private let photoLibrary = PhotoLibrary()
    /// Mirrors `isScanning` for the detached re-derivation task (see `ScanActivity`).
    private let scanActivity = ScanActivity()
    private let scanLimit = AppModel.intArgument(after: "-scan-limit").flatMap {
        $0 > 0 ? $0 : nil
    } ?? Int.max
    private let ocrConcurrency = max(1, AppModel.intArgument(after: "-ocr-concurrency") ?? 3)
    #if DEBUG
    /// DEBUG-only `-fail-inject <n>`: deterministically fail the first n assets
    /// of every scan attempt before any image fetch or OCR. Zero unless passed.
    private let injectedFailureCount = max(
        0, AppModel.intArgument(after: "-fail-inject") ?? 0
    )
    #endif
    private var scanTask: Task<Void, Never>?
    private var didAutoScan = false
    private var searchTask: Task<Void, Never>?
    private var searchProgressTask: Task<Void, Never>?
    /// One-time entity/score re-derivation over already-indexed assets. Runs
    /// the active (v3) generation on every launch; a completed generation is a
    /// no-op.
    private var entityRescoreTask: Task<Void, Never>?

    #if DEBUG
    /// Aggregate-only failure classification for the device gate. Fixed buckets;
    /// no error strings are stored or exported. MainActor-isolated, so concurrent
    /// indexing tasks update it safely.
    enum FailureBucket: String, CaseIterable {
        case cancelled
        case photoKitNetwork
        case imageUnavailable
        case photoMissing
        case database
        case vision
        case other
    }

    private var failureCounts: [FailureBucket: Int] = [:]
    private var failureDomains: [String: Int] = [:]
    private var failureCodes: [String: Int] = [:]
    private var failureCloud = 0
    private var fallbackAttemptedCount = 0
    private var fallbackSucceededCount = 0
    private var probeCounts = ["inCloud": 0, "local": 0, "unknown": 0]

    /// Read-only snapshot for gate.json: fixed camelCase names, integers only.
    var failureBuckets: [String: Int] {
        var counts: [String: Int] = [:]
        for bucket in FailureBucket.allCases {
            counts[bucket.rawValue] = failureCounts[bucket, default: 0]
        }
        return counts
    }

    /// NSError domains only (e.g. NSCocoaErrorDomain); no messages.
    var failDomains: [String: Int] { failureDomains }
    /// "<domain>:<numeric code>" keys only.
    var failCodes: [String: Int] { failureCodes }
    /// Failing image fetches where PhotoKit reported PHImageResultIsInCloudKey.
    var failCloud: Int { failureCloud }

    /// Original-resource fallback outcome for the current scan.
    var fallbackAttempted: Int { fallbackAttemptedCount }
    var fallbackSucceeded: Int { fallbackSucceededCount }

    /// Cheap local-probe classification of final image-fetch failures.
    var failProbe: [String: Int] { probeCounts }

    private func recordFailure(_ bucket: FailureBucket, error: Error? = nil) {
        failureCounts[bucket, default: 0] += 1
        guard let error else { return }

        let nsError: NSError
        if let imageError = error as? PhotoImageError {
            nsError = imageError.underlying
            if imageError.inCloud { failureCloud += 1 }
        } else if let resourceError = error as? OriginalResourceError {
            nsError = resourceError.underlying
        } else if let injected = error as? InjectedFailureError {
            nsError = injected.underlying
        } else if error is PhotoLibraryError || error is OCRError
                    || error is DatabaseError || error is CancellationError {
            // Our own Swift error types are not meaningful NSError domains.
            nsError = NSError(domain: "swift", code: 0)
        } else {
            nsError = error as NSError
        }
        failureDomains[nsError.domain, default: 0] += 1
        failureCodes["\(nsError.domain):\(nsError.code)", default: 0] += 1
    }

    private func bucket(for error: Error) -> FailureBucket {
        if let imageError = error as? PhotoImageError {
            return imageError.underlying.domain == PHPhotosErrorDomain
                ? .photoKitNetwork
                : .other
        }
        if let resourceError = error as? OriginalResourceError {
            return resourceError.underlying.domain == PHPhotosErrorDomain
                ? .photoKitNetwork
                : .other
        }
        if error is CancellationError { return .cancelled }
        if let photoError = error as? PhotoLibraryError {
            switch photoError {
            case .imageUnavailable: return .imageUnavailable
            case .assetMissing: return .photoMissing
            case .accessDenied: return .other
            }
        }
        if error is DatabaseError { return .database }
        if error is OCRError { return .vision }
        if (error as NSError).domain == PHPhotosErrorDomain { return .photoKitNetwork }
        return .other
    }
    #endif

    private nonisolated static func intArgument(after flag: String) -> Int? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else {
            return nil
        }
        return Int(args[index + 1])
    }

    init() {
        #if DEBUG
        // UI-evidence helper (-initial-tab 0|1|2); out-of-range or missing
        // values keep the default Library tab. Tags are stable: 0 Library,
        // 1 Review, 2 Cards. Never starts a scan by itself.
        if let tab = Self.intArgument(after: "-initial-tab"), (0...2).contains(tab) {
            selectedTab = tab
        }
        #endif

        authorization = PhotoLibrary.authorizationStatus
        recentSearches = RecentSearches.applyEdit(
            UserDefaults.standard.stringArray(forKey: Self.recentSearchesStorageKey) ?? []
        )
        #if DEBUG
        // UI-evidence helper: synthetic recent searches, in memory only, never
        // persisted over the real list.
        if ProcessInfo.processInfo.arguments.contains("-library-recents-preview")
            || ProcessInfo.processInfo.arguments.contains("-library-recents-edit-preview") {
            recentSearches = ["duolingo", "streak", "translation"]
        }
        #endif
        do {
            database = try VaultDatabase()
        } catch {
            database = nil
            // CF-20: fixed copy only. A localizedDescription can carry a path
            // or filename, so it is never stored for display.
            bannerError = "The vault couldn't be opened. Your screenshots are unchanged."
        }
        updateDiskSpace()
        refresh()
        startEntityRescore()
        // C-DEL-6: reconcile a pending-batch marker left by a killed cleanup.
        refreshCleanupMarkerState()
        startCleanupReconciliation()

        #if DEBUG
        // Evidence helper: `-mark-pending <n>` returns the n newest indexed
        // assets to pending so the forced-failure retry test can run on a small
        // set without resetting the whole index. Never starts a scan by itself.
        if let count = AppModel.intArgument(after: "-mark-pending"), count > 0,
           let database {
            try? database.markPendingNewest(limit: count)
        }
        // Evidence helper: `-retry-failed` drives the same path as the Retry
        // Failed button so the forced-failure test can prove recovery headlessly.
        // Never starts a scan unless the argument is passed.
        if ProcessInfo.processInfo.arguments.contains("-retry-failed"),
           database != nil {
            retryFailed()
        }
        #endif
    }

    var hasPhotoAccess: Bool {
        authorization == .authorized || authorization == .limited
    }

    var isScanning: Bool {
        scanState == .enumerating || scanState == .indexing || scanState == .requestingAccess
    }

    /// Free space in whole GB, from the volume's important-usage capacity.
    /// DEBUG `-disk-free-gb <n>` overrides it for UI screenshots only.
    /// `nonisolated` so the off-main re-derivation can read it (C-REDERIVE-5).
    nonisolated static func currentFreeDiskGB() -> Int {
        #if DEBUG
        if let override = intArgument(after: "-disk-free-gb"), override >= 0 {
            return override
        }
        #endif
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ), let bytes = values.volumeAvailableCapacityForImportantUsage else {
            return 0
        }
        return max(0, Int(bytes / 1_000_000_000))
    }

    /// Free space in bytes from the same important-usage source as
    /// `currentFreeDiskGB`, without the whole-GB rounding. Used only by the
    /// one-time re-derivation's byte-level floor (C-REDERIVE-5a). The DEBUG
    /// `-disk-free-gb <n>` override is honoured in bytes for UI/sim tests only;
    /// unavailable capacity reads as 0, which pauses the pass.
    nonisolated static func currentFreeDiskBytes() -> Int64 {
        #if DEBUG
        if let override = intArgument(after: "-disk-free-gb"), override >= 0 {
            return Int64(override) * 1_000_000_000
        }
        #endif
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? home.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey]
        ), let bytes = values.volumeAvailableCapacityForImportantUsage else {
            return 0
        }
        return max(0, bytes)
    }

    func updateDiskSpace() {
        let gigabytes = Self.currentFreeDiskGB()
        freeDiskGB = gigabytes
        // Re-arm the warning once space is healthy again, so a later drop warns.
        if gigabytes >= Self.minimumFreeDiskGB {
            diskWarningAcknowledged = false
        }
    }

    var isDiskTight: Bool {
        freeDiskGB < Self.minimumFreeDiskGB
    }

    /// Capacity predicate for off-main callers (the re-derivation), which may
    /// not read the main-actor `freeDiskGB` mirror. Mirrors `isDiskTight` and
    /// honours the DEBUG `-disk-free-gb` override.
    nonisolated static func diskIsTight() -> Bool {
        currentFreeDiskGB() < minimumFreeDiskGB
    }

    /// Capacity predicate for the one-time re-derivation only: its own 512 MB
    /// byte floor (C-REDERIVE-5a), not the 2 GB PhotoKit/scan floor. Never used
    /// to justify an image fetch or an index run.
    nonisolated static func entityRescoreDiskIsTight() -> Bool {
        EntityRescore.isDiskTight(freeBytes: currentFreeDiskBytes())
    }

    /// Drives ScanView's blocking preflight warning.
    var showsDiskWarning: Bool {
        isDiskTight && !diskWarningAcknowledged
    }

    /// One-tap continue: acknowledges this low-disk state and starts scanning.
    func acknowledgeDiskWarningAndScan() {
        diskWarningAcknowledged = true
        requestAccessAndScan()
    }

    func refresh() {
        authorization = PhotoLibrary.authorizationStatus
        updateDiskSpace()
        guard let database else { return }
        if let freshStats = try? database.stats() {
            stats = freshStats
        }
        if let freshAssets = try? database.recentAssets(limit: 120) {
            assets = freshAssets
        }
    }

    /// Kicks the one-time entity/score re-derivation (EntityRescore) after the
    /// vault opens, on the active generation's keys (v3 today). Detached at
    /// utility priority; it pauses while a scan runs and while free space is
    /// tight (C-REDERIVE-5), so indexing and search keep the database queue.
    /// Aggregate counts are published as each batch lands. A kill mid-pass
    /// resumes from the stored cursor and retry list on the next launch and the
    /// pass is idempotent, so this is started unconditionally at launch. The
    /// completed v2 keys are left in `meta` untouched.
    private func startEntityRescore() {
        guard let database else { return }
        let scanActivity = self.scanActivity
        entityRescoreTask = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            let publish: @Sendable (EntityRescore.Stats) -> Void = { stats in
                Task { @MainActor in
                    self.entityRescoreStats = stats
                }
            }
            let stats = await EntityRescore.runAll(
                database: database,
                shouldPause: { scanActivity.isActive },
                isDiskTight: { AppModel.entityRescoreDiskIsTight() },
                onProgress: publish
            )
            await MainActor.run {
                self.entityRescoreStats = stats
            }
        }
    }

    func requestAccessAndScan() {
        guard scanTask == nil else { return }
        scanTask = Task { [weak self] in
            guard let self else { return }
            await self.performScan()
            self.scanTask = nil
        }
    }

    /// Automatic incremental indexing once per launch, only with access already
    /// granted and only when scanning is safe (no low-disk warning). It never
    /// prompts for permission: the first-run access request stays the explicit
    /// button. DEBUG gate and preview routes opt out so their flows stay
    /// deterministic.
    func autoScanIfNeeded() {
        guard !didAutoScan else { return }
        didAutoScan = true
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-gate")
            || arguments.contains("-no-auto-scan")
            || arguments.contains(where: { $0.hasSuffix("preview") }) {
            return
        }
        #endif
        guard hasPhotoAccess, database != nil, !isScanning, !showsDiskWarning else { return }
        requestAccessAndScan()
    }

    func pauseScan() {
        scanTask?.cancel()
    }

    func retry(_ assetID: String) {
        guard let database else { return }
        try? database.resetForRetry(assetID)
        requestAccessAndScan()
    }

    func retryFailed() {
        guard let database else { return }
        if let ids = try? database.failedIDs(limit: 500) {
            for id in ids {
                try? database.resetForRetry(id)
            }
        }
        requestAccessAndScan()
    }

    private static let recentSearchesStorageKey = "search.recentSearches.v1"

    /// Records a settled query as the newest recent search (deduped, capped 5)
    /// and persists the list to this app's own defaults.
    func recordRecentSearch(_ text: String) {
        let updated = RecentSearches.recording(text, into: recentSearches)
        guard updated != recentSearches else { return }
        persistRecentSearches(updated)
    }

    /// Applies the manual edit sheet's rows: trimmed, blanks and duplicates
    /// dropped, capped at 5.
    func applyRecentSearchEdits(_ edited: [String]) {
        persistRecentSearches(RecentSearches.applyEdit(edited))
    }

    func removeRecentSearch(_ text: String) {
        persistRecentSearches(RecentSearches.removing(text, from: recentSearches))
    }

    /// Tapping a cached search moves it to the front and runs it immediately.
    func useRecentSearch(_ text: String) {
        let trimmed = RecentSearches.normalized(text)
        guard !trimmed.isEmpty else { return }
        recordRecentSearch(trimmed)
        query = trimmed
        search(trimmed)
    }

    private func persistRecentSearches(_ list: [String]) {
        recentSearches = list
        if list.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.recentSearchesStorageKey)
        } else {
            UserDefaults.standard.set(list, forKey: Self.recentSearchesStorageKey)
        }
    }

    func search(_ query: String) {
        searchTask?.cancel()
        searchProgressTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            searchResults = []
            isSearching = false
            searchFailed = false
            showsSearchProgress = false
            return
        }
        guard let database else {
            // A database that failed to open leaves every query in the failure state.
            searchResults = []
            isSearching = false
            searchFailed = true
            showsSearchProgress = false
            return
        }

        isSearching = true
        searchFailed = false
        showsSearchProgress = false

        // S1: do not flash a spinner for searches that finish quickly.
        searchProgressTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 150_000_000)
            guard !Task.isCancelled, let self, self.isSearching else { return }
            self.showsSearchProgress = true
        }

        searchTask = Task { [weak self] in
            let hits: [SearchHit]
            let failed: Bool
            do {
                hits = try await Task.detached(priority: .userInitiated) {
                    try database.search(trimmed)
                }.value
                failed = false
            } catch {
                hits = []
                failed = true
            }
            guard !Task.isCancelled, let self else { return }
            self.searchProgressTask?.cancel()
            self.showsSearchProgress = false
            self.searchResults = hits
            self.searchFailed = failed
            self.isSearching = false
        }
    }

    /// Non-PII boolean for DEBUG gate evidence; nil when no default path is used.
    var backupExcluded: Bool? {
        database?.backupExcluded
    }

    func asset(id: String) -> VaultAsset? {
        guard let database else { return nil }
        return try? database.asset(id: id)
    }

    func lines(for assetID: String) -> [OCRLine] {
        guard let database else { return [] }
        return (try? database.lines(assetID: assetID)) ?? []
    }

    /// Display and selection facts for the current search hits, read off the
    /// main actor in hit order. Nil only when the vault is unavailable; a hit
    /// with no asset row is skipped and the view falls back to its SearchHit.
    func loadSearchResultDetails(
        for assetIDs: [String]
    ) async -> [SearchResultDetail]? {
        guard let database, !assetIDs.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) {
            () -> [SearchResultDetail]? in
            var result: [SearchResultDetail] = []
            result.reserveCapacity(assetIDs.count)
            for id in assetIDs {
                guard let asset = try? database.asset(id: id) else { continue }
                let candidate: CleanupCandidate
                if let live = (try? database.cleanupCandidate(assetID: id)) ?? nil {
                    candidate = live
                } else {
                    candidate = CleanupCandidate(
                        assetID: id,
                        createdAt: asset.createdAt,
                        score: nil,
                        decision: nil,
                        lineCount: asset.lineCount,
                        cardCount: 0,
                        hasOCRText: true,
                        hasCardContent: false
                    )
                }
                let label: SourceAppLabel? = try? database.sourceLabel(assetID: id)
                result.append(
                    SearchResultDetail(
                        candidate: candidate,
                        sourceApp: label?.app,
                        indexed: asset.state == .indexed
                    )
                )
            }
            return result
        }.value
    }

    // MARK: - Review queue (Phase 2 Stage C1)

    /// Loads the review snapshot off the main actor. On failure the state is
    /// `failed` and the view shows fixed copy; no thrown text is surfaced.
    func loadReview() async {
        guard let database else {
            reviewLoadState = .failed
            return
        }
        if reviewLoadState == .idle { reviewLoadState = .loading }
        let snapshot: (rows: [ReviewRow], counts: VaultDatabase.ReviewQueueCounts)? =
            await Task.detached(priority: .userInitiated) {
                guard let rows = try? database.reviewRows(limit: AppModel.reviewRowsLimit),
                      let counts = try? database.decisionCounts() else {
                    return nil
                }
                return (rows, counts)
            }.value
        if let snapshot {
            reviewRows = snapshot.rows
            reviewCounts = snapshot.counts
            reviewLoadState = .ready
        } else {
            reviewLoadState = .failed
        }
    }

    func reviewRow(assetID: String) -> ReviewRow? {
        guard let database else { return nil }
        return try? database.reviewRow(assetID: assetID)
    }

    /// One keyset page for a Review tag chip (R2 Select All). Nil means the
    /// vault read failed; the caller keeps the selection it already has.
    func loadReviewChipPage(
        chip: ReviewChip,
        after cursor: CleanupPageCursor? = nil,
        limit: Int = Cleanup.pageSize
    ) async -> CleanupPage? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.reviewChipPage(chip: chip, after: cursor, limit: limit)
        }.value
    }

    /// Exact per-chip reviewable counts for Select All (R2). Nil on a failed
    /// read, so the view never mistakes zero for "nothing to select".
    func loadReviewSelectionCounts() async -> ReviewSelectionCounts? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.reviewSelectionCounts()
        }.value
    }

    /// Applies one review label. A label only: no PhotoKit change is requested.
    @discardableResult
    func setDecision(_ decision: ReviewDecision, forAssetID id: String) -> Bool {
        guard let database, (try? database.setDecision(decision, forAsset: id)) != nil else {
            return false
        }
        updateLocalDecision(id, decision: decision)
        return true
    }

    @discardableResult
    func clearDecision(forAssetID id: String) -> Bool {
        guard let database, (try? database.clearDecision(forAsset: id)) != nil else {
            return false
        }
        updateLocalDecision(id, decision: nil)
        return true
    }

    private func updateLocalDecision(_ id: String, decision: ReviewDecision?) {
        if let index = reviewRows.firstIndex(where: { $0.assetID == id }) {
            reviewRows[index] = reviewRows[index].with(decision: decision)
        }
        if let database, let counts = try? database.decisionCounts() {
            reviewCounts = counts
        }
    }

    // MARK: - Source-app correction (Phase 2 Stage C1)

    func sourceLabel(assetID: String) -> SourceAppLabel? {
        guard let database else { return nil }
        return try? database.sourceLabel(assetID: assetID)
    }

    func sourceGuess(assetID: String) -> String? {
        guard let database else { return nil }
        return try? database.sourceGuess(assetID: assetID)
    }

    /// "Yes, that's right": confirms the heuristic category as a per-app label.
    /// Stored on-device only; never derived from OCR text in this method.
    @discardableResult
    func confirmSourceAppGuess(assetID: String) -> Bool {
        guard let database, let guess = sourceGuess(assetID: assetID) else { return false }
        let label = SourceAppDisplay.name(forGuess: guess)
        guard (try? database.setAppRule(guess: guess, label: label)) != nil else {
            return false
        }
        refreshSourceInRows(assetID: assetID)
        return true
    }

    /// "Choose app…": stores the user's label for this heuristic category.
    @discardableResult
    func chooseSourceApp(assetID: String, label: String) -> Bool {
        guard let database, let guess = sourceGuess(assetID: assetID) else { return false }
        guard (try? database.setAppRule(guess: guess, label: label)) != nil else {
            return false
        }
        refreshSourceInRows(assetID: assetID)
        return true
    }

    /// "Use the guess": drops the per-app rule and any per-asset override so the
    /// automatic heuristic label returns.
    @discardableResult
    func useSourceAppGuess(assetID: String) -> Bool {
        guard let database else { return false }
        if let guess = sourceGuess(assetID: assetID) {
            try? database.clearAppRule(guess: guess)
        }
        try? database.clearSourceOverride(assetID)
        refreshSourceInRows(assetID: assetID)
        return true
    }

    private func refreshSourceInRows(assetID: String) {
        guard let label = sourceLabel(assetID: assetID),
              let index = reviewRows.firstIndex(where: { $0.assetID == assetID }) else {
            return
        }
        let row = reviewRows[index]
        reviewRows[index] = ReviewRow(
            assetID: row.assetID,
            createdAt: row.createdAt,
            score: row.score,
            reason: row.reason,
            decision: row.decision,
            sourceApp: label,
            ocrLineCount: row.ocrLineCount,
            hasOCRText: row.hasOCRText,
            cardCount: row.cardCount
        )
    }

    // MARK: - Capture cards (Phase 2 Stage C1)

    func cards(assetID: String) -> [CaptureCard] {
        guard let database else { return [] }
        return (try? database.cards(assetID: assetID)) ?? []
    }

    /// Builds the allowlisted content-export items for the selected assets, in
    /// the given order, off the main actor. Nil when the vault or any selected
    /// asset cannot be read, so export never silently writes a partial file.
    func loadContentExportItems(for assetIDs: [String]) async -> [ContentExportItem]? {
        guard let database, !assetIDs.isEmpty else { return nil }
        return await Task.detached(priority: .userInitiated) {
            var items: [ContentExportItem] = []
            items.reserveCapacity(assetIDs.count)
            for id in assetIDs {
                guard let asset = try? database.asset(id: id) else { return nil }
                let lines = (try? database.lines(assetID: id)) ?? []
                let cards = (try? database.cards(assetID: id)) ?? []
                let label: SourceAppLabel? = try? database.sourceLabel(assetID: id)
                items.append(
                    ContentExportItem(
                        createdAt: asset.createdAt,
                        sourceApp: label,
                        ocrLines: lines.map(\.text),
                        cards: cards.map(CardExportContent.init)
                    )
                )
            }
            return items.isEmpty ? nil : items
        }.value
    }

    /// Every saved card, newest first, for the Cards screen (X1). A high bound
    /// keeps this one query; cards are small and the screen scrolls the result.
    /// Queried off the main actor so opening Cards never blocks the UI.
    nonisolated static let recentCardsLimit = 5_000

    func recentCards() async -> [CaptureCard]? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.recentCards(limit: AppModel.recentCardsLimit)
        }.value
    }

    func card(id: String) -> CaptureCard? {
        guard let database else { return nil }
        return try? database.card(id: id)
    }

    @discardableResult
    func createCard(
        assetID: String,
        kind: CardKind,
        title: String?,
        body: String,
        fields: [String: String]
    ) throws -> CaptureCard {
        guard let database else {
            throw DatabaseError(message: "The on-device vault is unavailable.")
        }
        return try database.createCard(
            assetID: assetID, kind: kind, title: title, body: body, fields: fields
        )
    }

    @discardableResult
    func updateCard(
        id: String, title: String?, body: String, fields: [String: String]
    ) throws -> CaptureCard {
        guard let database else {
            throw DatabaseError(message: "The on-device vault is unavailable.")
        }
        return try database.updateCard(id: id, title: title, body: body, fields: fields)
    }

    func deleteCard(id: String) throws {
        guard let database else {
            throw DatabaseError(message: "The on-device vault is unavailable.")
        }
        try database.deleteCard(id: id)
    }

    /// "Update source app": re-snapshots the label from the current effective
    /// label. Only the user's tap calls this; nothing rewrites a card silently.
    @discardableResult
    func updateCardSourceApp(id: String) throws -> CaptureCard {
        guard let database else {
            throw DatabaseError(message: "The on-device vault is unavailable.")
        }
        return try database.updateCardSourceApp(id: id)
    }

    /// True when the card's snapshot differs from the asset's current label, so
    /// C2 can offer Update source app. A missing asset returns false.
    func cardSourceAppDiffers(_ card: CaptureCard) -> Bool {
        guard let current = sourceLabel(assetID: card.assetID) else { return false }
        return CardSourceApp(current) != card.sourceApp
    }

    // MARK: - Cleanup (Phase 4, C-DEL-1…7)

    /// A pending-batch marker exists and has not been reconciled, so a new
    /// cleanup batch is blocked (C-DEL-6). Boolean only; the marker's
    /// identifiers never leave the protected file.
    @Published private(set) var cleanupMarkerPending = false
    private(set) var cleanupReconciling = false
    private let cleanupMarkerFile = CleanupMarkerFile(url: CleanupMarkerFile.defaultURL)
    private var cleanupReconcileTask: Task<Void, Never>?

    /// Cleanup needs full access; `.limited` cannot compare the whole library.
    var hasFullPhotoAccess: Bool {
        authorization == .authorized
    }

    /// Exact C0 counts (reviewable, saved-card, and filter splits) or nil when
    /// the vault read failed. The screen shows a failure state, never zero
    /// content, when this is nil.
    func loadCleanupCounts() async -> CleanupGridCounts? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.cleanupCounts()
        }.value
    }

    /// One keyset page for the active filter. Nil means the vault read failed;
    /// the view keeps its loaded tiles and disables Select All.
    func loadCleanupPage(
        filter: CleanupFilter,
        after cursor: CleanupPageCursor? = nil,
        limit: Int = Cleanup.pageSize
    ) async -> CleanupPage? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.cleanupPage(filter: filter, after: cursor, limit: limit)
        }.value
    }

    /// One live candidate for T1 preparation/verification. Nil when the asset
    /// is no longer indexed.
    func loadCleanupCandidate(assetID: String) async -> CleanupCandidate? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            try? database.cleanupCandidate(assetID: assetID)
        }.value
    }

    /// T1 content: full OCR lines in reading order plus non-empty saved cards.
    /// A damaged card row is skipped, never fatal: `readableCards` drops a row
    /// that will not decode, so a damaged card contributes nothing while the
    /// readable cards and every OCR line still show (C4-9). Nil only when the
    /// lines themselves cannot be read.
    func cleanupReviewContent(
        assetID: String
    ) async -> (lines: [OCRLine], cards: [CaptureCard])? {
        guard let database else { return nil }
        return await Task.detached(priority: .userInitiated) {
            () -> (lines: [OCRLine], cards: [CaptureCard])? in
            guard let lines = try? database.lines(assetID: assetID) else { return nil }
            let cards = (try? database.readableCards(assetID: assetID)) ?? []
            return (lines, cards.filter(Cleanup.cardHasContent))
        }.value
    }

    /// Snapshots the reviewed batch after re-reading each item's live content.
    /// Nil when any selected item disappeared, repeats an identifier, or
    /// exceeds the cap (C4-7). A legacy zero-content item is still snapshotted
    /// so T1 can show the approved block copy; `CleanupBatch.isReviewable` and
    /// the run gate keep it from reaching a mutation.
    func prepareCleanupBatch(ids: [String]) async -> CleanupBatch? {
        guard !ids.isEmpty, ids.count <= Cleanup.maxSelectionCount,
              Set(ids).count == ids.count else { return nil }
        var items: [CleanupBatchItem] = []
        for id in ids {
            guard let candidate = await loadCleanupCandidate(assetID: id),
                  let content = await cleanupReviewContent(assetID: id),
                  let item = CleanupBatchRules.make(
                      candidate: candidate,
                      lines: content.lines,
                      cards: content.cards
                  ) else {
                return nil
            }
            items.append(item)
        }
        let batch = CleanupBatch(items: items)
        return batch.isWellFormed && !batch.items.isEmpty ? batch : nil
    }

    /// Re-checks the snapshot against live data before T2 and again inside
    /// `runCleanupDeletion` before `performChanges`. Any difference discards the
    /// batch instead of deleting content the user did not review (C-DEL-2).
    func verifyCleanupBatch(_ batch: CleanupBatch) async -> Bool {
        guard batch.isWellFormed, !batch.items.isEmpty else { return false }
        for item in batch.items {
            guard let candidate = await loadCleanupCandidate(assetID: item.assetID),
                  let content = await cleanupReviewContent(assetID: item.assetID),
                  CleanupBatchRules.isCurrent(
                      item,
                      candidate: candidate,
                      lines: content.lines,
                      cards: content.cards
                  ) else {
                return false
            }
        }
        return true
    }

    /// Runs one confirmed batch. The reviewed snapshot is the argument, so the
    /// content the user approved is what gets re-checked after the alert and
    /// before any mutation (C4-1). The ordered steps live in
    /// `CleanupDeletion.run`, which the harness drives with recording fakes:
    /// access, marker guard, fresh snapshot check, marker write, presence, the
    /// single PhotoKit adapter call, classification, row removal, then the
    /// marker clear only where evidence and removal both completed.
    func runCleanupDeletion(batch: CleanupBatch) async -> CleanupRunSummary {
        guard database != nil else {
            return CleanupRunSummary(
                selected: min(batch.identifiers.count, Cleanup.maxSelectionCount)
            )
        }
        let environment = CleanupRunEnvironment(
            accessGranted: { PhotoLibrary.authorizationStatus == .authorized },
            markerExists: { self.cleanupMarkerFile.exists },
            verifySnapshot: { await self.verifyCleanupBatch(batch) },
            writeMarker: { identifiers in
                try self.cleanupMarkerFile.save(CleanupMarker(identifiers: identifiers))
                self.cleanupMarkerPending = true
            },
            presence: { identifiers in await self.cleanupPresence(identifiers) },
            delete: { identifiers in
                do {
                    try await PhotoLibrary.deleteConfirmedAssets(identifiers)
                    return .deleted
                } catch CleanupPhotoError.accessDenied {
                    // No mutation happened; treated as unverified.
                    return .accessDenied
                } catch {
                    return .failed
                }
            },
            removeRows: { identifiers in
                guard let database = self.database else {
                    return CleanupRowRemoval(failedIDs: identifiers)
                }
                // C4-10: `removeDeletedAssets` serializes on `queue.sync`, so
                // the vault work runs detached (as the launch reconciliation
                // and index-only retry already do) instead of blocking the
                // main actor. The handle is `@unchecked Sendable` and the
                // identifiers are value types.
                return await Task.detached(priority: .userInitiated) {
                    database.removeDeletedAssets(identifiers)
                }.value
            },
            clearMarker: { self.clearCleanupMarker() }
        )
        let summary = await CleanupDeletion.run(batch: batch, env: environment)
        refresh()
        await loadReview()
        return summary
    }

    /// Index-only retry for a confirmed batch whose row removal failed. It never
    /// re-runs PhotoKit and never touches a stayed asset.
    func retryCleanupIndexUpdate(_ ids: [String]) async -> CleanupRowRemoval {
        guard let database, !ids.isEmpty else {
            return CleanupRowRemoval(failedIDs: ids)
        }
        let removal = await Task.detached(priority: .userInitiated) {
            database.removeDeletedAssets(ids)
        }.value
        if removal.isComplete { _ = clearCleanupMarker() }
        refresh()
        await loadReview()
        return removal
    }

    /// Marker-scoped launch reconciliation (C-DEL-6). Only the confirmed
    /// identifiers are re-fetched: absent ones lose their index rows, present
    /// ones stay, unverified ones keep the marker. No PhotoKit deletion, no
    /// broad PhotoKit-missing sweep, no background work, no retry loop.
    ///
    /// The marker is cleared only through `CleanupMarkerDecision`, which keeps
    /// it when a database is missing or a removal was incomplete (C4-4), and
    /// only after a clear that actually removed the file (C4-3).
    func reconcileCleanupMarkerIfNeeded() async {
        guard !cleanupReconciling else { return }
        cleanupReconciling = true
        defer { cleanupReconciling = false }

        guard cleanupMarkerFile.exists else {
            cleanupMarkerPending = false
            return
        }
        let marker: CleanupMarker?
        do {
            marker = try cleanupMarkerFile.load()
        } catch {
            cleanupMarkerPending = true
            return
        }
        guard let marker else {
            cleanupMarkerPending = false
            return
        }
        cleanupMarkerPending = true
        guard PhotoLibrary.authorizationStatus == .authorized else { return }

        let presence = await cleanupPresence(marker.identifiers)
        let plan = CleanupReconcilePlan(identifiers: marker.identifiers, presence: presence)
        var removal: CleanupRowRemoval?
        if !plan.absent.isEmpty, let database {
            removal = await Task.detached(priority: .userInitiated) {
                database.removeDeletedAssets(plan.absent)
            }.value
        }
        guard CleanupMarkerDecision.clearAfterReconcile(
            plan: plan,
            databaseAvailable: database != nil,
            removal: removal
        ) else { return }
        guard clearCleanupMarker() else { return }
        refresh()
        await loadReview()
    }

    /// Startup hook: reconciles a marker left by a killed batch, once.
    func startCleanupReconciliation() {
        guard cleanupReconcileTask == nil else { return }
        cleanupReconcileTask = Task { [weak self] in
            await self?.reconcileCleanupMarkerIfNeeded()
        }
    }

    /// Reads only whether a marker file exists; its contents stay in the file.
    func refreshCleanupMarkerState() {
        cleanupMarkerPending = cleanupMarkerFile.exists
    }

    private func cleanupPresence(_ ids: [String]) async -> [String: Bool]? {
        await Task.detached(priority: .userInitiated) {
            PhotoLibrary.presenceMap(ids)
        }.value
    }

    /// Attempts the marker clear and reports whether the file is gone. The
    /// in-memory flag follows the file, so a failed delete can never report the
    /// marker gone and the flow stays blocked (C4-3).
    @discardableResult
    private func clearCleanupMarker() -> Bool {
        let cleared = cleanupMarkerFile.clear()
        cleanupMarkerPending = cleanupMarkerFile.exists
        return cleared
    }

    #if DEBUG
    func benchmarkSearch(
        _ queries: [String], iterations: Int = 20
    ) async -> [String: [String: Double]] {
        guard let database else { return [:] }
        var report: [String: [String: Double]] = [:]
        for query in queries {
            _ = try? await Task.detached(priority: .userInitiated) {
                try database.search(query)
            }.value
            var samples: [Double] = []
            samples.reserveCapacity(iterations)
            for _ in 0..<iterations {
                let start = CFAbsoluteTimeGetCurrent()
                _ = try? await Task.detached(priority: .userInitiated) {
                    try database.search(query)
                }.value
                samples.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
            }
            samples.sort()
            report[query] = [
                "p50": samples[samples.count / 2],
                "p95": samples[Int(Double(samples.count - 1) * 0.95)],
            ]
        }
        return report
    }
    #endif

    private func performScan() async {
        bannerError = nil
        updateDiskSpace()
        #if DEBUG
        // Each gate run reports only its own failures.
        failureCounts.removeAll()
        failureDomains.removeAll()
        failureCodes.removeAll()
        failureCloud = 0
        fallbackAttemptedCount = 0
        fallbackSucceededCount = 0
        probeCounts = ["inCloud": 0, "local": 0, "unknown": 0]
        #endif

        if authorization == .notDetermined {
            scanState = .requestingAccess
            authorization = await PhotoLibrary.requestAuthorization()
        }

        guard hasPhotoAccess else {
            scanState = .failed("Allow Photos access in Settings to index screenshots.")
            return
        }
        guard let database else {
            scanState = .failed(bannerError ?? "Database unavailable.")
            return
        }

        #if DEBUG
        // Deterministic gate runs: wipe text/FTS and re-enqueue every known
        // asset. Identity rows (PhotoKit IDs, filenames) are kept.
        if ProcessInfo.processInfo.arguments.contains("-reset-index") {
            do {
                try database.resetIndex()
            } catch {
                scanState = .failed("Could not reset the local index.")
                return
            }
            refresh()
        }
        #endif

        scanState = .enumerating
        processed = 0
        progress = 0
        currentFilename = nil
        UIApplication.shared.isIdleTimerDisabled = true
        defer { UIApplication.shared.isIdleTimerDisabled = false }

        let metas = await photoLibrary.scanMetas(limit: scanLimit)
        do {
            try database.register(metas)
        } catch {
            // CF-20: fixed copy; an error string can carry a path or filename.
            scanState = .failed("Could not list your screenshots. Nothing was lost. Try again.")
            return
        }
        refresh()

        let ids: [String]
        do {
            ids = try database.pendingIDs(limit: scanLimit)
        } catch {
            scanState = .failed("Could not continue the scan. Nothing was lost. Try again.")
            return
        }

        queueCount = ids.count
        guard !ids.isEmpty else {
            scanState = .finished("Everything is already indexed.")
            refresh()
            return
        }

        scanState = .indexing
        var failures = 0
        var processedCount = 0
        var cancelled = false

        await withTaskGroup(of: IndexOutcome.self) { group in
            var next = 0

            while next < ids.count, next < ocrConcurrency {
                let assetID = ids[next]
                let ordinal = next
                next += 1
                group.addTask { await self.index(assetID, ordinal: ordinal) }
            }

            while let outcome = await group.next() {
                processedCount += 1
                switch outcome {
                case .indexed: break
                case .failed: failures += 1
                case .cancelled:
                    cancelled = true
                    group.cancelAll()
                }

                if Task.isCancelled {
                    cancelled = true
                    group.cancelAll()
                }

                await MainActor.run {
                    self.processed = processedCount
                    self.progress = Double(processedCount) / Double(ids.count)
                    if processedCount % 5 == 0 || processedCount == ids.count {
                        self.refresh()
                    }
                }

                if next < ids.count, !Task.isCancelled {
                    let assetID = ids[next]
                    let ordinal = next
                    next += 1
                    group.addTask { await self.index(assetID, ordinal: ordinal) }
                }
            }
        }

        currentFilename = nil
        refresh()

        if cancelled {
            scanState = .finished("Paused after \(processedCount) of \(ids.count) screenshots.")
        } else if failures > 0 {
            scanState = .finished(
                "Indexed \(processedCount - failures) of \(ids.count); \(failures) failed and can be retried."
            )
        } else {
            scanState = .finished("Indexed \(processedCount) screenshots.")
        }
    }

    #if DEBUG
    /// Cheap, network-free classification of a final image-fetch failure.
    /// Runs entirely off the main actor; returns "inCloud", "local", or "unknown".
    private func probeImage(_ assetID: String) async -> String {
        await Task.detached(priority: .utility) { () -> String in
            guard let asset = PHAsset.fetchAssets(
                withLocalIdentifiers: [assetID], options: nil
            ).firstObject else {
                return "unknown"
            }
            let options = PHImageRequestOptions()
            options.deliveryMode = .fastFormat
            options.resizeMode = .fast
            options.version = .current
            options.isNetworkAccessAllowed = false
            options.isSynchronous = true
            var outcome = "unknown"
            PhotoLibrary.imageManager.requestImage(
                for: asset,
                targetSize: CGSize(width: 8, height: 8),
                contentMode: .aspectFit,
                options: options
            ) { image, info in
                if (info?[PHImageResultIsInCloudKey] as? Bool) == true {
                    outcome = "inCloud"
                } else if image != nil {
                    outcome = "local"
                }
            }
            return outcome
        }.value
    }
    #endif

    private func index(_ assetID: String, ordinal: Int) async -> IndexOutcome {
        if Task.isCancelled { return .cancelled }
        guard let database else { return .failed }

        #if DEBUG
        // `-fail-inject <n>`: the first n assets of this attempt fail before any
        // image fetch or OCR, through the same recordFailure + markFailed path a
        // real outage uses. Aggregate output shows domain InjectedFailure.
        if ordinal < injectedFailureCount {
            let error = InjectedFailureError()
            recordFailure(.other, error: error)
            try? database.markFailed(assetID, error: error.localizedDescription)
            return .failed
        }
        #endif

        guard let photo = photoLibrary.asset(id: assetID) else {
            try? database.markFailed(assetID, error: "Screenshot is no longer in Photos.")
            #if DEBUG
            recordFailure(.photoMissing)
            #endif
            return .failed
        }

        currentFilename = photoLibrary.meta(for: photo).filename

        do {
            try database.markIndexing(assetID)

            let image: CGImage
            do {
                image = try await photoLibrary.image(for: photo)
            } catch is CancellationError {
                try? database.resetForRetry(assetID)
                return .cancelled
            } catch {
                // The fast path failed (typically a CloudPhotoLibrary resource
                // error). Try the original photo resource exactly once.
                #if DEBUG
                fallbackAttemptedCount += 1
                #endif
                do {
                    image = try await photoLibrary.originalImage(for: assetID)
                    #if DEBUG
                    fallbackSucceededCount += 1
                    #endif
                } catch is CancellationError {
                    try? database.resetForRetry(assetID)
                    return .cancelled
                } catch {
                    #if DEBUG
                    let outcome = await probeImage(assetID)
                    probeCounts[outcome, default: 0] += 1
                    recordFailure(bucket(for: error), error: error)
                    #endif
                    try? database.markFailed(assetID, error: error.localizedDescription)
                    return .failed
                }
            }

            if Task.isCancelled { throw CancellationError() }
            let result = try await Task.detached(priority: .userInitiated) {
                try VisionOCR().recognize(image)
            }.value
            let savedLines = try database.saveOCR(
                assetID: assetID,
                lines: result.lines.map {
                    ($0.text, $0.confidence, $0.x, $0.y, $0.width, $0.height)
                },
                engine: "vision",
                languages: result.languages
            )

            // Phase 2: entities, the source-app guess, and the usefulness score
            // run off-main after the text lands, over stored lines only. No image
            // is read here and no raw text leaves this task.
            let extractionInput = savedLines.map {
                EntityExtractor.Line(text: $0.text, lineID: $0.lineID)
            }
            let lineTexts = savedLines.map(\.text)
            // saveOCR stores the same non-empty lines in order, so the pairing is
            // positional; boxes come from Vision with origin at the top-left.
            let recognized = result.lines.filter {
                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            let scoringInput = zip(savedLines, recognized).map { saved, line in
                UsefulnessInput(
                    text: saved.text,
                    box: UsefulnessBox(
                        x: line.x, y: line.y, width: line.width, height: line.height
                    )
                )
            }
            let analysis = await Task.detached(priority: .utility) {
                let entities = EntityExtractor.extract(from: extractionInput)
                let guess = SourceAppHeuristic.guess(from: lineTexts)
                let usefulness = UsefulnessScorer.assess(
                    lines: scoringInput,
                    entityKinds: Set(entities.map(\.kind))
                )
                return (entities: entities, guess: guess, usefulness: usefulness)
            }.value
            try database.markIndexed(
                assetID,
                entities: analysis.entities,
                sourceGuess: analysis.guess.guess.rawValue,
                sourceConfidence: analysis.guess.confidence,
                usefulnessScore: analysis.usefulness.score,
                usefulnessReason: analysis.usefulness.primaryReason
            )
            return .indexed
        } catch is CancellationError {
            try? database.resetForRetry(assetID)
            return .cancelled
        } catch {
            #if DEBUG
            // Classify the same error handed to markFailed; never store its text.
            recordFailure(bucket(for: error), error: error)
            #endif
            try? database.markFailed(assetID, error: error.localizedDescription)
            return .failed
        }
    }
}

private enum IndexOutcome {
    case indexed
    case failed
    case cancelled
}

#if DEBUG
/// DEBUG-only simulated failure for `-fail-inject`. The dedicated NSError
/// domain keeps it distinguishable in aggregate failDomains/failCodes output;
/// the message is constant and on-device only.
struct InjectedFailureError: LocalizedError {
    let underlying = NSError(
        domain: "InjectedFailure",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Simulated failure for retry testing."]
    )

    var errorDescription: String? { underlying.localizedDescription }
}
#endif

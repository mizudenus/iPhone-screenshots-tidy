import Foundation

/// Phase 4 reviewed deletion — pure, harness-testable pieces (C-DEL-1…7).
///
/// Foundation only: no PhotoKit, SwiftUI, or network API lives here, so the
/// macOS harness exercises the exact eligibility, snapshot, marker, and result
/// logic the app ships. Every type carries PhotoKit identifiers only as
/// internal keys; nothing here logs, displays, or exports one.
///
/// Nothing in this file deletes anything. The single `performChanges` call site
/// is `PhotoLibrary.deleteConfirmedAssets` in the ingestion layer, reached only
/// from the Cleanup flow after the user confirms one batch.
enum Cleanup {
    /// C-DEL-1: a selection is capped at 50. Enforced at selection and again
    /// before the snapshot.
    static let maxSelectionCount = 50

    /// Upper bound for the candidate read; the list may hold more than one
    /// selection's worth. Never a hidden per-day limit.
    static let candidateLimit = 500

    /// A card counts as saved content only when it carries body text or at
    /// least one non-empty field (spec §3.2). Card validation already drops
    /// empty values, so only legacy or damaged rows can fail this.
    ///
    /// C4-6: this is the one content rule. The candidate query only narrows by
    /// card-row existence and then counts with this function, and the review
    /// snapshot filters with it too, so `candidate.cardCount` and
    /// `item.cards.count` can never disagree.
    static func cardHasContent(_ card: CaptureCard) -> Bool {
        cardTextHasContent(body: card.body, fields: card.fields)
    }

    /// The body/field rule on raw column values, shared by every caller that
    /// has to decide card content without a decoded card.
    static func cardTextHasContent(body: String, fields: [String: String]) -> Bool {
        if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return fields.values.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

/// The two candidate classes (spec §3.2, C-DEL-1). Order is display order:
/// "Marked not useful" section first, then "Saved in cards".
enum CleanupReason: String, CaseIterable, Equatable {
    case markedNotUseful
    case savedInCard
}

/// One eligible cleanup candidate. `assetID` is the internal key; it is never
/// rendered, announced, logged, or exported (C-DEL-3).
struct CleanupCandidate: Identifiable, Equatable {
    let assetID: String
    let createdAt: Date?
    let score: Double?
    let decision: ReviewDecision?
    let lineCount: Int
    let cardCount: Int
    let reasons: [CleanupReason]
    /// The screenshot's own text, first lines only, for the row's two-line
    /// snippet. Nil when the asset has no OCR lines.
    let snippet: String?

    var id: String { assetID }
    var isMarkedNotUseful: Bool { reasons.contains(.markedNotUseful) }
    var isSavedInCard: Bool { reasons.contains(.savedInCard) }
    var band: ReviewBand? { ReviewBand.from(score: score) }

    /// Fixed reason wording for the section and VoiceOver (never a filename).
    var reasonLabel: String {
        if isMarkedNotUseful { return "Marked not useful" }
        return "Saved in a card"
    }
}

/// Eligibility rules from C-DEL-1. Pure; the database query narrows with the
/// same decision/index predicates and this decides the two classes.
enum CleanupEligibility {
    struct Input: Equatable {
        var indexed: Bool
        var decision: ReviewDecision?
        var lineCount: Int
        var nonEmptyCardCount: Int
        var score: Double?
    }

    /// Empty when the asset is not a candidate. Keep wins over card linkage;
    /// unscored card-only assets are held until scoring.
    static func reasons(_ input: Input) -> [CleanupReason] {
        guard input.indexed else { return [] }
        guard input.decision != .keep, input.decision != .review else { return [] }

        let hasText = input.lineCount > 0
        let hasCard = input.nonEmptyCardCount > 0
        guard hasText || hasCard else { return [] }

        var reasons: [CleanupReason] = []
        if input.decision == .discard, hasText || hasCard {
            reasons.append(.markedNotUseful)
        }
        if hasCard, input.score != nil {
            reasons.append(.savedInCard)
        }
        return reasons
    }
}

/// One reviewed item snapshotted before T2 (spec §3.5, C-DEL-2). The snapshot
/// holds the content the user saw; if the candidate, OCR lines, or a card
/// changes, the batch is discarded and rebuilt.
struct CleanupBatchItem: Equatable, Identifiable {
    let assetID: String
    let decision: ReviewDecision?
    let reasons: [CleanupReason]
    let lineCount: Int
    let cardCount: Int
    /// Full OCR lines in reading order (the text review content).
    let ocrLines: [String]
    /// Non-empty saved cards only.
    let cards: [CaptureCard]

    var id: String { assetID }
}

struct CleanupBatch: Equatable {
    let items: [CleanupBatchItem]

    var identifiers: [String] { items.map(\.assetID) }
    var cardCount: Int { items.reduce(0) { $0 + $1.cardCount } }
    var isWithinCap: Bool { items.count <= Cleanup.maxSelectionCount }
    /// C4-7: no identifier appears twice. Nothing on the deletion path assumes
    /// the query gives unique rows.
    var hasUniqueIdentifiers: Bool { Set(identifiers).count == identifiers.count }
    /// The snapshot the run may act on: capped and duplicate-free.
    var isWellFormed: Bool { isWithinCap && hasUniqueIdentifiers }
    /// T1 can only delete when every item has something to review.
    var isReviewable: Bool {
        !items.isEmpty && items.allSatisfy(CleanupBatchRules.hasReviewableContent)
    }

    /// Saved cards across the batch, for the "What stays after deletion" line.
    var savedCardCount: Int { cardCount }
}

enum CleanupBatchRules {
    static func hasReviewableContent(_ item: CleanupBatchItem) -> Bool {
        !item.ocrLines.isEmpty || !item.cards.isEmpty
    }

    /// Snapshots one candidate with the content shown in T1. Nil when the
    /// candidate is no longer eligible or has nothing to review.
    static func make(
        candidate: CleanupCandidate,
        lines: [OCRLine],
        cards: [CaptureCard]
    ) -> CleanupBatchItem? {
        guard !candidate.reasons.isEmpty else { return nil }
        let contentCards = cards.filter(Cleanup.cardHasContent)
        let item = CleanupBatchItem(
            assetID: candidate.assetID,
            decision: candidate.decision,
            reasons: candidate.reasons,
            lineCount: candidate.lineCount,
            cardCount: contentCards.count,
            ocrLines: lines.map(\.text),
            cards: contentCards
        )
        guard hasReviewableContent(item) else { return nil }
        return item
    }

    /// True when the live data still matches what the user reviewed. Any
    /// difference discards the batch instead of deleting stale content.
    static func isCurrent(
        _ item: CleanupBatchItem,
        candidate: CleanupCandidate?,
        lines: [OCRLine],
        cards: [CaptureCard]
    ) -> Bool {
        guard let candidate else { return false }
        guard candidate.reasons == item.reasons else { return false }
        guard candidate.decision == item.decision else { return false }
        guard candidate.lineCount == item.ocrLines.count else { return false }
        guard candidate.cardCount == item.cards.count else { return false }
        let contentCards = cards.filter(Cleanup.cardHasContent)
        guard contentCards == item.cards else { return false }
        guard lines.map(\.text) == item.ocrLines else { return false }
        return true
    }

    /// First-wins identifier index (C4-7). Never traps on a duplicate, so a
    /// changed query or join cannot crash the deletion path.
    static func byIdentifier(_ candidates: [CleanupCandidate]) -> [String: CleanupCandidate] {
        var map: [String: CleanupCandidate] = [:]
        map.reserveCapacity(candidates.count)
        for candidate in candidates where map[candidate.assetID] == nil {
            map[candidate.assetID] = candidate
        }
        return map
    }

    /// Acknowledgements that may survive a new batch (C4-2). Only an item whose
    /// identifier *and* content are identical to the item the user just
    /// reviewed keeps its "I reviewed this"; a changed line, card, decision, or
    /// reason drops it.
    static func retainedAcknowledgements(
        acknowledged: Set<String>,
        previous: CleanupBatch?,
        next: CleanupBatch
    ) -> Set<String> {
        guard !acknowledged.isEmpty, let previous else { return [] }
        var previousByID: [String: CleanupBatchItem] = [:]
        previousByID.reserveCapacity(previous.items.count)
        for item in previous.items where previousByID[item.assetID] == nil {
            previousByID[item.assetID] = item
        }
        var kept: Set<String> = []
        for item in next.items where acknowledged.contains(item.assetID) {
            if previousByID[item.assetID] == item { kept.insert(item.assetID) }
        }
        return kept
    }

    /// Coarse acknowledgement retention for a candidate reload, where only the
    /// candidate's own content counts are available. The exact item-equality
    /// check runs again when the review sheet is reopened (C4-2).
    static func retainedAcknowledgements(
        acknowledged: Set<String>,
        previous: CleanupBatch?,
        candidates: [CleanupCandidate]
    ) -> Set<String> {
        guard !acknowledged.isEmpty, let previous else { return [] }
        let byID = byIdentifier(candidates)
        var kept: Set<String> = []
        for item in previous.items where acknowledged.contains(item.assetID) {
            guard let candidate = byID[item.assetID] else { continue }
            guard candidate.reasons == item.reasons,
                  candidate.decision == item.decision,
                  candidate.lineCount == item.lineCount,
                  candidate.cardCount == item.cardCount else { continue }
            kept.insert(item.assetID)
        }
        return kept
    }

    /// Review state the sheet falls back to when the prepared batch no longer
    /// matches live data (C4-2): no batch, no acknowledgement. Shared so the
    /// decision is pinned off-device instead of living only in the view.
    struct ReviewState: Equatable {
        var batch: CleanupBatch?
        var acknowledged: Set<String>
    }

    static func snapshotFailedState() -> ReviewState {
        ReviewState(batch: nil, acknowledged: [])
    }
}

// MARK: - Deletion result classification (C-DEL-3)

/// Exactly one bucket per confirmed identifier; the four counts always sum to
/// the confirmed selection (spec §4, no silent skips).
enum CleanupBucket: String, CaseIterable, Equatable {
    case moved
    case stayed
    case alreadyGone
    case unverified
}

enum CleanupDeletion {
    /// Classifies the confirmed selection from PhotoKit evidence only.
    /// - `alreadyGone`: identifiers missing before the change; never passed to
    ///   PhotoKit and never counted as a success.
    /// - `presentAfter`: the re-fetched identifiers, or nil when the re-fetch
    ///   itself failed (then no item is claimed as moved).
    /// - `requestFailed`: `performChanges` threw; absent items are `unverified`,
    ///   present items `stayed`, and nothing is counted as moved.
    ///
    /// C4-8: `.unverified` is a *claim* bucket, not a row-retention bucket. A
    /// failed request plus a successful after-fetch that reports an identifier
    /// absent still removes that asset's rows, because row removal follows the
    /// absence evidence, not the request outcome. When the after-fetch itself
    /// fails, only `.alreadyGone` rows are removed. Do not "fix" this by tying
    /// row retention to the request result.
    static func classify(
        confirmed: [String],
        alreadyGone: Set<String>,
        presentAfter: Set<String>?,
        requestFailed: Bool
    ) -> [String: CleanupBucket] {
        var buckets: [String: CleanupBucket] = [:]
        buckets.reserveCapacity(confirmed.count)
        for identifier in confirmed {
            if alreadyGone.contains(identifier) {
                buckets[identifier] = .alreadyGone
                continue
            }
            guard let presentAfter else {
                buckets[identifier] = .unverified
                continue
            }
            if presentAfter.contains(identifier) {
                buckets[identifier] = .stayed
            } else {
                buckets[identifier] = requestFailed ? .unverified : .moved
            }
        }
        return buckets
    }

    /// Rows may be removed only for identifiers with PhotoKit evidence that
    /// they are absent. A failed re-fetch leaves rows in place (C-DEL-6/7).
    static func removableIdentifiers(
        confirmed: [String],
        alreadyGone: Set<String>,
        presentAfter: Set<String>?
    ) -> [String] {
        guard let presentAfter else { return confirmed.filter(alreadyGone.contains) }
        return confirmed.filter { !presentAfter.contains($0) }
    }
}

// MARK: - One confirmed batch (C-DEL-1…7)

/// Outcome of the single PhotoKit delete request, mapped to fixed cases so no
/// raw error text reaches a screen or a log (C-DEL-3).
enum CleanupDeleteOutcome: Equatable {
    case notAttempted
    case deleted
    case accessDenied
    case failed
}

/// The side effects one confirmed batch needs. The app injects PhotoKit, the
/// marker file, and the vault; the harness injects recording fakes, so the
/// order of operations and every no-mutation gate are testable off-device
/// (C4-1, C4-3, C4-4). Nothing here reads, stores, or returns card or OCR text.
///
/// C4-10: `run` is `@MainActor`, and every closure that touches main-actor
/// state (the marker flag, the vault handle) is typed `@MainActor` too, so the
/// orchestrator never sends a main-actor value across an isolation boundary.
/// Row removal is `async` so it can hop to a detached task instead of running
/// the vault's synchronous `queue.sync` on the UI thread.
struct CleanupRunEnvironment {
    /// Full Photos access right now (the app also requires a readable vault).
    var accessGranted: () -> Bool
    /// A marker from an earlier batch is still present.
    var markerExists: @MainActor () -> Bool
    /// Re-reads live content and compares it with the reviewed snapshot.
    var verifySnapshot: @MainActor () async -> Bool
    /// Writes the marker; throws when it cannot be written.
    var writeMarker: @MainActor ([String]) throws -> Void
    /// Identifier -> present map, or nil when access is not full.
    var presence: ([String]) async -> [String: Bool]?
    /// The single PhotoKit change request.
    var delete: ([String]) async -> CleanupDeleteOutcome
    /// Vault row removal for confirmed-absent identifiers, off the main actor.
    var removeRows: @MainActor ([String]) async -> CleanupRowRemoval
    /// Attempts the marker clear and reports whether the file is gone.
    var clearMarker: @MainActor () -> Bool
}

extension CleanupDeletion {
    /// Runs one confirmed batch through the injected environment. Order of
    /// operations (C-DEL-1/2/3/5/6/7): access, an existing-marker guard, a
    /// fresh snapshot check, the marker write, presence, the one delete, the
    /// after-fetch, classification, row removal for confirmed-absent
    /// screenshots, then the marker clear only where the after-fetch succeeded
    /// and every row removal completed.
    ///
    /// Every failing gate returns a no-mutation summary: no PhotoKit call, no
    /// row removal, and no marker clear happen past it.
    ///
    /// C4-10: the orchestrator stays on the main actor because the marker flag
    /// and the vault handle it touches are main-actor state. The long waits
    /// (snapshot re-read, presence, the PhotoKit request, row removal) are
    /// async, and the app's row-removal closure runs the vault work in a
    /// detached task, so nothing blocks the UI thread.
    @MainActor
    static func run(
        batch: CleanupBatch,
        env: CleanupRunEnvironment
    ) async -> CleanupRunSummary {
        let confirmed = batch.identifiers
        var summary = CleanupRunSummary(
            selected: min(confirmed.count, Cleanup.maxSelectionCount)
        )
        // C4-9 defense in depth: a snapshot with nothing to review can only
        // reach a mutation through a bug, so refuse it here as well as in the
        // UI. No marker write, no PhotoKit call, no row removal.
        guard !batch.items.isEmpty, batch.isWellFormed, batch.isReviewable else {
            return summary
        }

        guard env.accessGranted() else {
            summary.accessDenied = true
            return summary
        }
        // A marker from a batch that never finished blocks a new one, even if
        // the screen somehow offered it (C-DEL-6).
        guard !env.markerExists() else {
            summary.markerBlocked = true
            return summary
        }

        // C4-1 (C-DEL-2): the reviewed snapshot is re-read after the
        // confirmation alert and before the marker write or any PhotoKit call.
        guard await env.verifySnapshot() else {
            summary.reviewStale = true
            return summary
        }

        // C-DEL-6: the marker is written before any PhotoKit call; if it cannot
        // be written, no PhotoKit call is made.
        do {
            try env.writeMarker(confirmed)
        } catch {
            summary.markerWriteFailed = true
            return summary
        }

        guard let presenceBefore = await env.presence(confirmed) else {
            // Access changed between the check and the read. Nothing was
            // deleted; the marker is cleared only if it actually went away
            // (C4-3).
            summary.accessDenied = true
            if !env.clearMarker() { summary.markerClearFailed = true }
            return summary
        }
        let presentBefore = Set(presenceBefore.filter { $0.value }.keys)
        let alreadyGone = Set(confirmed).filter { !presentBefore.contains($0) }
        let toDelete = confirmed.filter { presentBefore.contains($0) }

        let outcome = toDelete.isEmpty ? .notAttempted : await env.delete(toDelete)
        summary.accessDenied = outcome == .accessDenied
        summary.requestFailed = outcome == .failed

        let presenceAfter = await env.presence(confirmed)
        let presentAfter = presenceAfter.map { map in
            Set(map.filter { $0.value }.keys)
        }
        let buckets = CleanupDeletion.classify(
            confirmed: confirmed,
            alreadyGone: alreadyGone,
            presentAfter: presentAfter,
            requestFailed: summary.requestFailed
        )
        summary.buckets = buckets
        summary.counts = CleanupCounts(buckets)

        // Rows leave only where PhotoKit evidence says the asset is absent; a
        // failed re-fetch leaves them in place (C-DEL-7).
        let removable = CleanupDeletion.removableIdentifiers(
            confirmed: confirmed,
            alreadyGone: alreadyGone,
            presentAfter: presentAfter
        )
        let removal = removable.isEmpty
            ? CleanupRowRemoval()
            : await env.removeRows(removable)
        summary.indexUpdateFailed = !removal.isComplete
        summary.pendingIndexIdentifiers = summary.indexUpdateFailed ? removal.failedIDs : []

        if CleanupMarkerDecision.clearAfterRun(
            presentAfterKnown: presentAfter != nil,
            removalComplete: removal.isComplete
        ), !env.clearMarker() {
            summary.markerClearFailed = true
        }
        return summary
    }
}

struct CleanupCounts: Equatable {
    var moved = 0
    var stayed = 0
    var alreadyGone = 0
    var unverified = 0

    init() {}

    init(_ buckets: [String: CleanupBucket]) {
        for bucket in buckets.values {
            switch bucket {
            case .moved: moved += 1
            case .stayed: stayed += 1
            case .alreadyGone: alreadyGone += 1
            case .unverified: unverified += 1
            }
        }
    }

    var total: Int { moved + stayed + alreadyGone + unverified }
}

/// In-memory outcome of one confirmed batch. Nothing here is persisted: no
/// per-asset deletion log, history, or tombstone (C-DEL-3).
struct CleanupRunSummary: Equatable {
    var selected = 0
    var counts = CleanupCounts()
    var requestFailed = false
    var accessDenied = false
    var markerWriteFailed = false
    var indexUpdateFailed = false
    /// The reviewed snapshot no longer matched live data, so nothing ran
    /// (C4-1). Points at the existing "this list changed" copy.
    var reviewStale = false
    /// A marker from an earlier batch was still present, so nothing ran (C4-3
    /// hardening). Points at the existing interrupted-cleanup copy.
    var markerBlocked = false
    /// The marker clear failed and the file is still present, so the flow stays
    /// blocked (C4-3). Also points at the interrupted-cleanup copy; it never
    /// claims the marker is gone.
    var markerClearFailed = false
    /// In-memory bucket per confirmed identifier, for a Try Again of the stayed
    /// items only. Never persisted, logged, or exported (C-DEL-3).
    var buckets: [String: CleanupBucket] = [:]
    /// Identifiers whose index rows still need removal by a Try Again that
    /// never re-runs PhotoKit.
    var pendingIndexIdentifiers: [String] = []
}

/// Outcome of the vault-side row removal for confirmed-absent screenshots.
/// One transaction (savepoint) per asset; a failed asset keeps its rows and the
/// marker stays so the index update can be retried without re-running PhotoKit
/// (C-DEL-7).
struct CleanupRowRemoval: Equatable {
    var removed = 0
    var failedIDs: [String] = []

    var isComplete: Bool { failedIDs.isEmpty }
}

// MARK: - Interrupted-batch marker (C-DEL-6)

/// Transient pending-batch state: the confirmed PhotoKit identifiers only.
/// No OCR text, card content, filename, or history. Cleared on terminal
/// reconciliation; never logged, reported, or sent anywhere.
struct CleanupMarker: Equatable {
    static let currentVersion = 1
    var identifiers: [String]

    func encoded() throws -> Data {
        let payload: [String: Any] = [
            "version": Self.currentVersion,
            "identifiers": identifiers,
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    static func decode(_ data: Data) throws -> CleanupMarker {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any],
              let version = dictionary["version"] as? Int,
              version == currentVersion,
              let raw = dictionary["identifiers"] as? [String],
              !raw.isEmpty,
              raw.allSatisfy({ !$0.isEmpty }) else {
            throw CleanupMarkerError.invalid
        }
        return CleanupMarker(identifiers: raw)
    }
}

enum CleanupMarkerError: Error, Equatable {
    case invalid
    case unreadable
    case unwritable
}

/// Protected, backup-excluded, atomic file for the pending-batch marker. The
/// app-support vault directory is already excluded from backup; the file is
/// set explicitly too, so it never enters device backup or evidence.
struct CleanupMarkerFile {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    /// Default location inside the existing backup-excluded vault directory.
    /// No new table or column; the marker is a transient file (C-DEL-6).
    static var defaultURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        )[0].appendingPathComponent("ScreenshotVault", isDirectory: true)
        return base.appendingPathComponent("cleanup-pending.json", isDirectory: false)
    }

    // iOS-only protection attributes; macOS has no data-protection classes
    // (see CardExportFile for the same platform split).
    #if os(iOS)
    private static let directoryAttributes: [FileAttributeKey: Any] = [
        .protectionKey: FileProtectionType.complete,
    ]
    private static let writeOptions: Data.WritingOptions = [
        .atomic, .completeFileProtection,
    ]
    #else
    private static let directoryAttributes: [FileAttributeKey: Any] = [:]
    private static let writeOptions: Data.WritingOptions = [.atomic]
    #endif

    func load() throws -> CleanupMarker? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        guard let data = try? Data(contentsOf: url) else {
            throw CleanupMarkerError.unreadable
        }
        do {
            return try CleanupMarker.decode(data)
        } catch {
            throw CleanupMarkerError.unreadable
        }
    }

    /// Writes the marker atomically. Throws when it cannot be written; the
    /// caller must make no PhotoKit call then (C-DEL-6).
    func save(_ marker: CleanupMarker) throws {
        let manager = FileManager.default
        let directory = url.deletingLastPathComponent()
        do {
            if !manager.fileExists(atPath: directory.path) {
                try manager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: Self.directoryAttributes
                )
            }
            var directoryValues = URLResourceValues()
            directoryValues.isExcludedFromBackup = true
            var directoryURL = directory
            try? directoryURL.setResourceValues(directoryValues)

            let data = try marker.encoded()
            try data.write(to: url, options: Self.writeOptions)
            var fileValues = URLResourceValues()
            fileValues.isExcludedFromBackup = true
            var fileURL = url
            try? fileURL.setResourceValues(fileValues)
        } catch {
            throw CleanupMarkerError.unwritable
        }
    }

    /// Removes the marker. Reports whether the file is actually gone: a failed
    /// delete leaves it in place, so the caller can never report the marker
    /// gone (C4-3). An already-absent file counts as cleared.
    @discardableResult
    func clear() -> Bool {
        try? FileManager.default.removeItem(at: url)
        return !exists
    }

    /// Whether a marker is present. Never reads or returns its contents.
    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }
}

/// Partition of marker identifiers at launch. Only absent identifiers lose
/// their index rows; present ones stay and unverified ones keep the marker.
struct CleanupReconcilePlan: Equatable {
    var absent: [String] = []
    var stayed: [String] = []
    var unverified: [String] = []

    init(identifiers: [String], presence: [String: Bool]?) {
        for identifier in identifiers {
            switch presence?[identifier] {
            case .some(true): stayed.append(identifier)
            case .some(false): absent.append(identifier)
            case .none: unverified.append(identifier)
            }
        }
    }

    /// Terminal once every identifier is resolved; the marker can be cleared.
    var isTerminal: Bool { unverified.isEmpty }
}

/// Clear / keep decisions for the marker (C-DEL-6/7, C4-3, C4-4). Pure, so a
/// failed clear or a missing database can never be mistaken for a resolved
/// batch.
enum CleanupMarkerDecision {
    /// End of a run: clear only when the after-fetch succeeded and every
    /// confirmed-absent row was removed. A nil after-fetch keeps the marker.
    static func clearAfterRun(presentAfterKnown: Bool, removalComplete: Bool) -> Bool {
        presentAfterKnown && removalComplete
    }

    /// Launch reconciliation: clear only when every identifier is resolved and,
    /// when any identifier was absent, a database existed and removed every
    /// such row. A nil database never clears (C4-4).
    static func clearAfterReconcile(
        plan: CleanupReconcilePlan,
        databaseAvailable: Bool,
        removal: CleanupRowRemoval?
    ) -> Bool {
        guard plan.isTerminal else { return false }
        guard !plan.absent.isEmpty else { return true }
        guard databaseAvailable, let removal else { return false }
        return removal.isComplete
    }
}

// MARK: - Fixed copy (spec §3, C-DEL-4)

/// Every string on the cleanup surfaces. Centralized so QA can assert exact
/// copy and no string ever interpolates OCR text, a card value, a filename, or
/// an identifier. No day count appears anywhere (C-DEL-4).
enum CleanupCopy {
    static let screenTitle = "Cleanup"
    static let header = "Reviewed deletion only. Nothing is removed automatically."
    static let sectionDiscardTitle = "Marked not useful"
    static let sectionDiscardCaption =
        "You labeled these Not useful. Check the text before deleting."
    static let sectionCardsTitle = "Saved in cards"
    static let sectionCardsCaption =
        "The content is saved in a card. The screenshot can go."
    /// C4-5: the exact approved Recently Deleted explanation, unchanged.
    static let footer =
        "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them."
    static let screenFooter = footer
    static let capNotice = "You can review up to 50 screenshots at a time."
    static let listChangedNotice = "This list changed. Review the screenshots again."
    static let thumbnailPlaceholder = "Preview unavailable"
    static let recognizedTextTitle = "Recognized text"
    static let noText = "No text was read from this screenshot."
    static let savedCardTitle = "Saved card"
    static let noReviewContent =
        "This screenshot has no text and no saved card, so there is nothing to review. It can't be deleted here."
    static let ackTitle = "I reviewed this"
    static let keepInPhotos = "Keep in Photos"

    static let emptyTitle = "Nothing to clean up."
    static let emptyBody =
        "Screenshots you mark Not useful, or whose content you save in a card, will appear here for review."
    static let loadingText = "Checking what's ready…"
    static let failedTitle = "Cleanup is unavailable."
    static let failedBody = "The on-device vault couldn't be read. Nothing was deleted."
    static let blockedScanTitle = "Finish scanning first."
    static let blockedScanBody = "Cleanup needs an up-to-date index. Nothing was deleted."
    static let blockedAccessTitle = "Photos access is off or limited."
    static let blockedAccessBody =
        "Cleanup needs full access to compare the library. Nothing was deleted."
    static let openSettings = "Open Settings"
    static let allowAccess = "Allow Photos Access"
    static let blockedInterruptedTitle = "Finish the interrupted cleanup first."
    static let blockedInterruptedBody =
        "An earlier cleanup was interrupted. Nothing was deleted automatically."
    static let tryAgain = "Try Again"
    static let accessChangedTitle = "Photos access changed."
    static let accessChangedBody = "Nothing was deleted."
    static let markerFailedTitle = "Cleanup couldn't start."
    static let markerFailedBody = "Nothing was deleted. Try again."

    static func countCaption(ready: Int, cards: Int) -> String {
        "\(ready) ready to review · \(cards) saved \(cards == 1 ? "card" : "cards")"
    }

    static func reviewButton(_ count: Int) -> String {
        "Review \(count)…"
    }

    static func deleteButton(_ count: Int) -> String {
        "Delete \(screenshotNoun(count))…"
    }

    static func confirmTitle(_ count: Int) -> String {
        "Delete \(screenshotNoun(count))?"
    }

    /// C-DEL-4 approved T2 body. Three lines, no day count.
    static let confirmBody = """
    They'll move to Recently Deleted in Photos.
    You can restore them there for a limited time.
    Cards and their text stay in this app. Thumbnails may disappear.
    """

    static func confirmAction(_ count: Int) -> String {
        count == 1 ? "Delete 1 Screenshot" : "Delete \(count) Screenshots"
    }

    static let cancel = "Cancel"

    static func savedCardsStays(_ count: Int) -> String {
        "Saved cards: \(count). Their text stays in this app. Thumbnails may disappear."
    }

    static func running(_ count: Int) -> String {
        "Deleting \(screenshotNoun(count))…"
    }

    static let restoreSentence =
        "Cards and their text are still here. To restore a screenshot, open Recently Deleted in Photos."
    static let unverified =
        "Photos reported the request completed. Check Recently Deleted in Photos to confirm."
    static let indexUpdateFailedTitle =
        "The screenshots moved to Recently Deleted, but this app couldn't update its list."
    /// C4-5 (spec §8 ruling 14): exactly the approved Recently Deleted
    /// explanation, nothing else. The failed list update is named by the title
    /// and the action sits on the Try Again button, so the body adds no hint.
    static let indexUpdateFailedBody =
        "Photos keeps deleted items in Recently Deleted. Open Recently Deleted in Photos to restore them."

    static func screenshotNoun(_ count: Int) -> String {
        count == 1 ? "1 screenshot" : "\(count) screenshots"
    }

    struct Result: Equatable {
        let title: String
        let body: String?
        let retryStayed: Bool
        let retryIndex: Bool
    }

    /// C2 copy selection from the in-memory summary only. Counts always sum to
    /// the confirmed selection; no claim outruns PhotoKit evidence.
    static func result(_ summary: CleanupRunSummary) -> Result {
        // Nothing ran because the reviewed snapshot changed after the alert
        // (C4-1): reuse the existing list-changed copy.
        if summary.reviewStale {
            return Result(
                title: listChangedNotice,
                body: nil,
                retryStayed: false,
                retryIndex: false
            )
        }
        // The marker is still present, so the flow stays blocked. The approved
        // interrupted-cleanup copy is reused; nothing claims the marker is gone
        // (C4-3).
        if summary.markerBlocked || summary.markerClearFailed {
            return Result(
                title: blockedInterruptedTitle,
                body: blockedInterruptedBody,
                retryStayed: false,
                retryIndex: false
            )
        }
        if summary.accessDenied {
            return Result(
                title: accessChangedTitle,
                body: accessChangedBody,
                retryStayed: false,
                retryIndex: false
            )
        }
        if summary.markerWriteFailed {
            return Result(
                title: markerFailedTitle,
                body: markerFailedBody,
                retryStayed: false,
                retryIndex: false
            )
        }
        let counts = summary.counts
        if summary.requestFailed {
            let partial = counts.moved + counts.unverified > 0
            return Result(
                title: "Photos couldn't delete these screenshots.",
                body: partial
                    ? "Photos reported an error. Check Recently Deleted before retrying."
                    : "Your screenshots are still in Photos.",
                retryStayed: counts.stayed > 0,
                retryIndex: false
            )
        }
        if counts.unverified > 0 {
            return Result(
                title: unverified,
                body: nil,
                retryStayed: false,
                retryIndex: false
            )
        }
        if summary.indexUpdateFailed {
            return Result(
                title: indexUpdateFailedTitle,
                body: indexUpdateFailedBody,
                retryStayed: false,
                retryIndex: true
            )
        }
        if counts.moved == 0 && counts.stayed == 0 && counts.alreadyGone > 0 {
            return Result(
                title: "None moved. \(counts.alreadyGone) were already gone.",
                body: "They were no longer in Photos.",
                retryStayed: false,
                retryIndex: false
            )
        }
        if counts.moved > 0 && counts.alreadyGone > 0 && counts.stayed == 0 {
            return Result(
                title: "\(counts.moved) moved to Recently Deleted. \(counts.alreadyGone) were already gone from Photos.",
                body: restoreSentence,
                retryStayed: false,
                retryIndex: false
            )
        }
        if counts.moved > 0 && counts.stayed > 0 {
            return Result(
                title: "\(counts.moved) of \(summary.selected) moved to Recently Deleted. \(counts.stayed) stayed in Photos.",
                body: restoreSentence,
                retryStayed: true,
                retryIndex: false
            )
        }
        if counts.moved == 0 {
            return Result(
                title: "Nothing was deleted.",
                body: "Photos didn't complete the request. Your screenshots are still in Photos.",
                retryStayed: counts.stayed > 0,
                retryIndex: false
            )
        }
        return Result(
            title: "\(counts.moved) moved to Recently Deleted.",
            body: restoreSentence,
            retryStayed: false,
            retryIndex: false
        )
    }
}

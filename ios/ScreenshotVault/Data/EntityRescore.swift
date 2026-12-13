import Foundation

/// One stored OCR line reduced for the v2 re-derivation. `box` is nil when any
/// of the four stored coordinates is missing, so scoring falls back to the
/// character-count coverage proxy over text alone, exactly like the Python
/// reference.
struct RescoreLine: Equatable {
    let lineID: Int64
    let text: String
    let box: UsefulnessBox?
}

/// Everything the re-derivation reads for one indexed asset: its stored lines
/// and the `ocr_at` they were read under. The timestamp is the write guard, so
/// a concurrent re-index wins over a stale rebuild.
struct RescoreInput: Equatable {
    let assetID: String
    let ocrAt: Double?
    let lines: [RescoreLine]
}

/// A rebuilt entity set plus score for one asset, ready to write.
struct RescoreUpdate {
    let input: RescoreInput
    let entities: [ExtractedEntity]
    let score: Double
    let reason: String?
}

/// Per-asset outcomes of one re-derivation write transaction. Asset ids stay
/// inside the vault and the caller that retries them; they are never printed,
/// logged, or shown.
struct RescoreApplyResult: Equatable {
    /// Assets whose entities and score were written.
    var applied = 0
    /// Assets dropped by the `state`/`ocr_at` guard because a concurrent
    /// re-index already wrote fresh data.
    var skipped = 0
    /// Assets rolled back alone on a constraint failure. The caller retries
    /// these in a bounded sweep instead of leaving them behind the cursor.
    var failedIDs: [String] = []
}

/// One-time re-derivation of stored entities and usefulness scores.
///
/// The Phase 2 Stage A extractor stored times of day as dates and bare digit
/// runs as phones, and assets indexed before it have no score at all. Their
/// `asset_entity` rows and `usefulness_score` values therefore disagree with
/// the corrected rules in `EntityExtractor`/`UsefulnessScorer`. This pass
/// rebuilds both from the stored OCR lines for every indexed asset, then
/// records its generation's done marker in `meta` so it runs once per vault
/// and generation.
///
/// Generation `v2` corrected the validators. Generation `v3` corrects candidate
/// *generation* (reference regexes instead of detector spans, per
/// `benchmarks/usefulness/ENTITY-RESIDUALS-2026-12-13.md`), which makes every
/// row the v2 pass wrote stale again, so it runs its own pass over the same
/// vault. The v2 done/cursor/retry keys stay in `meta` untouched: v3 reads and
/// writes only its own keys, and a v2 done marker never short-circuits v3.
///
/// Pure with respect to the outside world: it reads only `ocr_line` rows in the
/// vault, never an image, the network, or the clock (the score has no clock
/// input). Values never leave the device and never reach a log. Batches are
/// small so search and scanning keep the database queue, writes pause while the
/// volume is nearly full, and a kill mid-pass is safe: the cursor and the
/// bounded retry list in `meta` resume on the next launch and every write is
/// guarded, so re-running a batch is a no-op. No screenshot is deleted or
/// changed by a score; the band is only a queue position.
enum EntityRescore {
    /// The three `meta` keys one generation of this pass owns.
    struct Keys: Equatable {
        /// Set once every indexed asset has been re-derived and every bounded
        /// retry has been settled.
        let done: String
        /// Last asset id written, so a killed pass resumes instead of restarting.
        let cursor: String
        /// Constraint-failed assets wait here (id → failed write attempts) until
        /// a sweep retries them. Local ids only; never shown, logged, or reported.
        let retry: String
    }

    /// Generation 2 (validators). Kept readable and never reset, rewritten, or
    /// deleted: it is the record of the first pass.
    static let v2Keys = Keys(
        done: "entities_rescored_v2",
        cursor: "entities_rescored_v2_cursor",
        retry: "entities_rescored_v2_retry"
    )

    /// Generation 3 (candidate generation). Same envelope, fresh keys, so a
    /// completed v2 pass does not hide the stale rows it left behind.
    static let v3Keys = Keys(
        done: "entities_rescored_v3",
        cursor: "entities_rescored_v3_cursor",
        retry: "entities_rescored_v3_retry"
    )

    /// The generation production runs: indexing and re-indexing now write v3
    /// entities, so v3 is the pass that brings older rows into line.
    static let activeKeys = v3Keys
    /// Assets per write transaction. Well under the 200-asset ceiling.
    static let batchLimit = 50
    /// A constraint-failed asset gets at most this many write attempts; the
    /// sweep then drops it and counts it failed for the pass.
    static let maxAttempts = 3
    /// Write-only free-space floor for this pass alone (C-REDERIVE-5a): 512 MB
    /// in bytes, because the pass issues only bounded `UPDATE`/entity rewrites
    /// and never fetches, reads, or writes an image. The 2 GB PhotoKit/scan
    /// floor is a separate constant and is unchanged.
    static let diskFloorBytes: Int64 = 512_000_000

    /// Pure floor predicate so the boundary is testable: strictly below the
    /// floor pauses, exactly at it may write. Re-checked before every batch.
    static func isDiskTight(freeBytes: Int64) -> Bool {
        freeBytes < diskFloorBytes
    }

    struct BatchResult: Equatable {
        /// Indexed assets the forward selection considered this batch.
        var selected = 0
        var applied = 0
        /// Assets left alone because a re-index already healed them.
        var skipped = 0
        /// Assets that used up `maxAttempts` without a successful write.
        var failed = 0
        /// Retry-sweep write attempts made this batch.
        var retries = 0
        /// True when no candidate or retry remains and the done marker is set.
        var finished = false
    }

    /// Aggregate outcome of one `runAll` pass. Integers only: no asset ids, no
    /// entity values, no per-asset data.
    struct Stats: Equatable {
        var considered = 0
        var applied = 0
        var skipped = 0
        var failed = 0
        var retries = 0

        mutating func add(_ batch: BatchResult) {
            considered += batch.selected
            applied += batch.applied
            skipped += batch.skipped
            failed += batch.failed
            retries += batch.retries
        }
    }

    /// One batch: pick up to `limit` indexed assets, rebuild entities and the
    /// usefulness score from their stored lines, and write both in one
    /// transaction. Records the done marker once the forward selection drains
    /// and the bounded retry sweep is settled. Constraint-failed assets are
    /// remembered in the generation's retry key and swept once the selection
    /// drains, so the cursor never hides one permanently.
    static func runBatch(
        database: VaultDatabase,
        limit: Int = EntityRescore.batchLimit,
        keys: Keys = EntityRescore.activeKeys
    ) throws -> BatchResult {
        try advance(database: database, limit: limit, keys: keys, prepare: rescore)
    }

    /// The batch driver with an injectable update builder. Production always
    /// goes through `runBatch` (identity `rescore`); the harness uses the seam
    /// to force a constraint and prove the retry bookkeeping, and passes an
    /// explicit `keys` generation to prove v2 and v3 never share a marker.
    /// `limit` bounds both halves: the forward selection and the retry sweep, so
    /// one invocation never writes more than one batch.
    static func advance(
        database: VaultDatabase,
        limit: Int = EntityRescore.batchLimit,
        keys: Keys = EntityRescore.activeKeys,
        prepare: (RescoreInput) -> RescoreUpdate
    ) throws -> BatchResult {
        let ids = try database.entityRescoreCandidates(keys: keys, limit: limit)
        if !ids.isEmpty {
            return try forward(database: database, ids: ids, keys: keys, prepare: prepare)
        }
        return try sweep(database: database, limit: limit, keys: keys, prepare: prepare)
    }

    /// Forward selection: every selected id moves the cursor past itself. The
    /// state-guard skips are healed by the concurrent re-index; constraint
    /// failures are not, so they go to the retry list. The retry list is saved
    /// before the cursor moves: a kill or write error between the two leaves
    /// the cursor where it was, so the next launch re-runs the batch
    /// idempotently (a re-attempt is correctly one more attempt) instead of
    /// losing a failed id behind the cursor.
    private static func forward(
        database: VaultDatabase,
        ids: [String],
        keys: Keys,
        prepare: (RescoreInput) -> RescoreUpdate
    ) throws -> BatchResult {
        var updates: [RescoreUpdate] = []
        updates.reserveCapacity(ids.count)
        var skipped = 0
        for id in ids {
            // Nil when the asset left `indexed` between selection and read; its
            // next index writes correct data, so it is skipped as healed.
            guard let input = try database.rescoreInput(assetID: id) else {
                skipped += 1
                continue
            }
            updates.append(prepare(input))
        }

        let result = try database.applyRescore(updates)
        var retry = try loadRetry(database, keys)
        for id in result.failedIDs {
            retry[id] = (retry[id] ?? 0) + 1
        }
        // Persist the retry list first. If this throws, the cursor stays put
        // and the batch is re-run on the next launch (C-REDERIVE-3/5).
        try saveRetry(database, keys, retry)
        if let last = ids.last {
            try database.setMetaValue(keys.cursor, last)
        }
        return BatchResult(
            selected: ids.count,
            applied: result.applied,
            skipped: skipped + result.skipped,
            failed: 0,
            retries: 0,
            finished: false
        )
    }

    /// Retry sweep: one bounded attempt per remembered id, at most `limit` ids
    /// per sweep so the transaction never grows past a normal batch. Success
    /// (or a guard drop after a fresh re-index) removes the id; repeated
    /// constraint failures count up to `maxAttempts`, then the id is dropped
    /// and counted failed. Ids beyond the cap wait in the retry list for the
    /// next sweep. The done marker is written only once the retry list is
    /// empty, so a kill mid-sweep resumes with the leftover ids.
    private static func sweep(
        database: VaultDatabase,
        limit: Int,
        keys: Keys,
        prepare: (RescoreInput) -> RescoreUpdate
    ) throws -> BatchResult {
        var retry = try loadRetry(database, keys)
        guard !retry.isEmpty else {
            try database.setMetaValue(keys.done, "1")
            return BatchResult(finished: true)
        }

        var attempted: [String] = []
        var updates: [RescoreUpdate] = []
        var skipped = 0
        for id in retry.keys.sorted().prefix(limit) {
            guard let input = try database.rescoreInput(assetID: id) else {
                // Re-indexed or retried since the failure; healed elsewhere.
                retry[id] = nil
                skipped += 1
                continue
            }
            attempted.append(id)
            updates.append(prepare(input))
        }

        let result = try database.applyRescore(updates)
        skipped += result.skipped
        let failedIDs = Set(result.failedIDs)
        var failed = 0
        for id in attempted {
            if failedIDs.contains(id) {
                let attempts = (retry[id] ?? 0) + 1
                if attempts >= maxAttempts {
                    retry[id] = nil
                    failed += 1
                } else {
                    retry[id] = attempts
                }
            } else {
                // Applied, or guard-dropped after a fresh re-index.
                retry[id] = nil
            }
        }

        try saveRetry(database, keys, retry)
        let finished = retry.isEmpty
        if finished {
            try database.setMetaValue(keys.done, "1")
        }
        return BatchResult(
            selected: 0,
            applied: result.applied,
            skipped: skipped,
            failed: failed,
            retries: attempted.count,
            finished: finished
        )
    }

    /// The retry list is internal JSON; a malformed value is an error rather
    /// than a silent skip so a broken pass cannot mark itself done.
    private static func loadRetry(
        _ database: VaultDatabase,
        _ keys: Keys
    ) throws -> [String: Int] {
        guard let raw = try database.metaValue(keys.retry) else { return [:] }
        guard let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            throw DatabaseError(message: "The re-derivation retry list is unreadable.")
        }
        return decoded
    }

    private static func saveRetry(
        _ database: VaultDatabase,
        _ keys: Keys,
        _ retry: [String: Int]
    ) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(retry),
              let raw = String(data: data, encoding: .utf8) else {
            throw DatabaseError(message: "The re-derivation retry list could not be stored.")
        }
        try database.setMetaValue(keys.retry, raw)
    }

    /// Rebuilds entities and the score for one stored asset. The pairing is the
    /// same as index time: one stored `ocr_line` row per saved line, in order,
    /// each with its own box.
    static func rescore(_ input: RescoreInput) -> RescoreUpdate {
        let extraction = input.lines.map {
            EntityExtractor.Line(text: $0.text, lineID: $0.lineID)
        }
        let entities = EntityExtractor.extract(from: extraction)
        let scoring = input.lines.map { UsefulnessInput(text: $0.text, box: $0.box) }
        let assessment = UsefulnessScorer.assess(
            lines: scoring, entityKinds: Set(entities.map(\.kind))
        )
        return RescoreUpdate(
            input: input,
            entities: entities,
            score: assessment.score,
            reason: assessment.primaryReason
        )
    }

    /// Runs batches until the pass is recorded. Pauses between batches while
    /// `shouldPause` is true (a scan owns the database queue) and while
    /// `isDiskTight` is true (C-REDERIVE-5: never write into a nearly full
    /// volume; resume when space recovers instead of aborting), and stops on
    /// cancellation with the cursor and retry list left for the next launch.
    /// `onProgress` receives aggregate-only counts after every batch. A
    /// database error ends this run but is counted in `failed`; the next launch
    /// resumes from the stored cursor. Only the passed generation's keys are
    /// read or written, so running v3 never resets the v2 record. Nothing
    /// per-asset is ever logged.
    static func runAll(
        database: VaultDatabase,
        keys: Keys = EntityRescore.activeKeys,
        shouldPause: @escaping @Sendable () async -> Bool = { false },
        isDiskTight: @escaping @Sendable () async -> Bool = { false },
        onProgress: @escaping @Sendable (Stats) -> Void = { _ in }
    ) async -> Stats {
        var stats = Stats()
        while !Task.isCancelled {
            while await shouldPause() {
                if Task.isCancelled { return stats }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            while await isDiskTight() {
                if Task.isCancelled { return stats }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let batch: BatchResult
            do {
                batch = try runBatch(database: database, keys: keys)
            } catch {
                // Count the failed batch (aggregate only) and let the stored
                // cursor resume on the next launch. No error text is logged.
                stats.failed += 1
                onProgress(stats)
                return stats
            }
            stats.add(batch)
            onProgress(stats)
            if batch.finished { return stats }
            await Task.yield()
        }
        return stats
    }
}

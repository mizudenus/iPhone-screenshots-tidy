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

/// One-time v2 re-derivation of stored entities and usefulness scores.
///
/// The Phase 2 Stage A extractor stored times of day as dates and bare digit
/// runs as phones, and assets indexed before it have no score at all. Their
/// `asset_entity` rows and `usefulness_score` values therefore disagree with
/// the corrected rules in `EntityExtractor`/`UsefulnessScorer`. This pass
/// rebuilds both from the stored OCR lines for every indexed asset, then
/// records `entities_rescored_v2` in `meta` so it runs once per vault.
///
/// Pure with respect to the outside world: it reads only `ocr_line` rows in the
/// vault, never an image, the network, or the clock (the score has no clock
/// input). Values never leave the device and never reach a log. Batches are
/// small so search and scanning keep the database queue, and a kill mid-pass is
/// safe: the cursor in `meta` resumes on the next launch and every write is
/// guarded, so re-running a batch is a no-op. No screenshot is deleted or
/// changed by a score; the band is only a queue position.
enum EntityRescore {
    /// Set once every indexed asset has been re-derived.
    static let doneKey = "entities_rescored_v2"
    /// Last asset id written, so a killed pass resumes instead of restarting.
    static let cursorKey = "entities_rescored_v2_cursor"
    /// Assets per write transaction. Well under the 200-asset ceiling.
    static let batchLimit = 50

    struct BatchResult: Equatable {
        var selected = 0
        var applied = 0
        /// True when no candidate remains and the done marker is recorded.
        var finished = false
    }

    /// One batch: pick up to `limit` indexed assets, rebuild entities and the
    /// usefulness score from their stored lines, and write both in one
    /// transaction. Records the done marker when the selection is empty.
    static func runBatch(
        database: VaultDatabase,
        limit: Int = EntityRescore.batchLimit
    ) throws -> BatchResult {
        let ids = try database.entityRescoreCandidates(limit: limit)
        guard !ids.isEmpty else {
            try database.setMetaValue(doneKey, "1")
            return BatchResult(selected: 0, applied: 0, finished: true)
        }

        var updates: [RescoreUpdate] = []
        updates.reserveCapacity(ids.count)
        for id in ids {
            // Nil when the asset left `indexed` between selection and read; its
            // next index writes correct data, so it is skipped silently here.
            guard let input = try database.rescoreInput(assetID: id) else { continue }
            updates.append(rescore(input))
        }

        let applied = try database.applyRescore(updates)
        if let last = ids.last {
            try database.setMetaValue(cursorKey, last)
        }
        return BatchResult(selected: ids.count, applied: applied, finished: false)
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
    /// `shouldPause` is true (a scan owns the database queue) and stops on
    /// cancellation with the cursor left for the next launch. Returns the number
    /// of assets rescored in this run. Any database error ends the run quietly;
    /// the next launch resumes from the cursor.
    static func runAll(
        database: VaultDatabase,
        shouldPause: @escaping @Sendable () async -> Bool = { false }
    ) async -> Int {
        var total = 0
        while !Task.isCancelled {
            while await shouldPause() {
                if Task.isCancelled { return total }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let batch: BatchResult
            do {
                batch = try runBatch(database: database)
            } catch {
                return total
            }
            total += batch.applied
            if batch.finished { return total }
            await Task.yield()
        }
        return total
    }
}

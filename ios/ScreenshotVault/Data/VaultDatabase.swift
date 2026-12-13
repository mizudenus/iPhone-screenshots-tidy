import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct DatabaseError: LocalizedError {
    let message: String
    /// Primary SQLite result code captured when the failing call ran; nil when
    /// the error did not come from SQLite. Statement cleanup between the
    /// failure and the caller's catch resets `sqlite3_errcode`, so callers that
    /// classify a failure (the re-derivation's per-asset constraint rollback)
    /// read this instead.
    let code: Int32?

    init(message: String, code: Int32? = nil) {
        self.message = message
        self.code = code
    }

    var errorDescription: String? { message }
}

final class VaultDatabase: @unchecked Sendable {
    private let handle: OpaquePointer
    private let backupDirectoryURL: URL?
    private let queue = DispatchQueue(label: "com.deechiang.ScreenshotVault.database")

    init(url: URL? = nil) throws {
        let databaseURL: URL
        if let url {
            backupDirectoryURL = nil
            databaseURL = url
        } else {
            let base = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            )[0].appendingPathComponent("ScreenshotVault", isDirectory: true)
            do {
                try FileManager.default.createDirectory(
                    at: base,
                    withIntermediateDirectories: true
                )
                // The OCR index holds filenames and local PhotoKit identifiers.
                // Keep it out of iCloud/iTunes backup; never copy it off-device.
                var excludedBase = base
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try excludedBase.setResourceValues(values)
            } catch {
                throw DatabaseError(message: "Cannot prepare the local index.")
            }
            backupDirectoryURL = base
            databaseURL = base.appendingPathComponent("vault.sqlite")
        }

        var opened: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &opened, flags, nil) == SQLITE_OK,
              let opened else {
            throw DatabaseError(message: "Cannot open the local index.")
        }
        handle = opened

        try exec("PRAGMA journal_mode = WAL;")
        try exec("PRAGMA synchronous = NORMAL;")
        try exec("PRAGMA foreign_keys = ON;")
        try createSchema()
        try exec("UPDATE asset SET state = 'pending', error = NULL WHERE state = 'indexing';")
    }

    deinit {
        sqlite3_close(handle)
    }

    /// Whether the default vault directory is excluded from device backup.
    /// Nil for explicit-URL databases (tests), which have no app-support directory.
    var backupExcluded: Bool? {
        guard let backupDirectoryURL else { return nil }
        return (try? backupDirectoryURL.resourceValues(
            forKeys: [.isExcludedFromBackupKey]
        ))?.isExcludedFromBackup
    }

    // MARK: - Ingestion

    func register(_ metas: [AssetMeta]) throws {
        try queue.sync {
            let statement = try prepare(
                """
                INSERT INTO asset
                  (id, filename, created_at, pixel_width, pixel_height, state, updated_at)
                VALUES (?, ?, ?, ?, ?, 'pending', ?)
                ON CONFLICT(id) DO UPDATE SET
                  filename = excluded.filename,
                  created_at = excluded.created_at,
                  pixel_width = excluded.pixel_width,
                  pixel_height = excluded.pixel_height
                """
            )
            defer { sqlite3_finalize(statement) }

            let now = Date().timeIntervalSince1970
            for meta in metas {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                bind(statement, 1, meta.id)
                bind(statement, 2, meta.filename)
                if let createdAt = meta.createdAt {
                    sqlite3_bind_double(statement, 3, createdAt.timeIntervalSince1970)
                } else {
                    sqlite3_bind_null(statement, 3)
                }
                sqlite3_bind_int(statement, 4, Int32(meta.pixelWidth))
                sqlite3_bind_int(statement, 5, Int32(meta.pixelHeight))
                sqlite3_bind_double(statement, 6, now)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw lastError()
                }
            }
        }
    }

    func pendingIDs(limit: Int) throws -> [String] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id FROM asset
                WHERE state = 'pending'
                ORDER BY created_at DESC
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))
            var ids: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                ids.append(text(statement, 0))
            }
            return ids
        }
    }

    /// Returns the n newest indexed assets to pending. Used only by the
    /// DEBUG `-mark-pending` evidence hook to re-run a few assets without
    /// resetting the whole index.
    @discardableResult
    func markPendingNewest(limit: Int) throws -> Int {
        guard limit > 0 else { return 0 }
        return try queue.sync {
            let statement = try prepare(
                """
                UPDATE asset SET state = 'pending', error = NULL
                WHERE id IN (
                  SELECT id FROM asset
                  WHERE state = 'indexed'
                  ORDER BY created_at DESC
                  LIMIT ?
                )
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw DatabaseError(message: "Could not mark assets for retry.")
            }
            return Int(sqlite3_changes(handle))
        }
    }

    func markIndexing(_ assetID: String) throws {
        try queue.sync {
            let statement = try prepare(
                "UPDATE asset SET state = 'indexing', error = NULL, updated_at = ? WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970)
            bind(statement, 2, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Marks an asset indexed and, in the same transaction, replaces its
    /// extracted entities, source-app guess, and usefulness labels. Keeps
    /// ingest at two write transactions per asset: OCR, then this.
    ///
    /// A user-confirmed source-app label (`source_override`) is never touched
    /// here: uncorrected assets keep following the heuristic guess, corrected
    /// ones keep their confirmed label (Sentinel C-ENTITY-2/C-SRC-3).
    func markIndexed(
        _ assetID: String,
        entities: [ExtractedEntity] = [],
        sourceGuess: String? = nil,
        sourceConfidence: Double? = nil,
        usefulnessScore: Double? = nil,
        usefulnessReason: String? = nil
    ) throws {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                try replaceEntities(assetID: assetID, entities: entities)

                let statement = try prepare(
                    """
                    UPDATE asset
                    SET state = 'indexed', error = NULL, ocr_at = ?, updated_at = ?,
                        source_guess = ?, source_confidence = ?,
                        usefulness_score = ?, usefulness_reason = ?
                    WHERE id = ?
                    """
                )
                defer { sqlite3_finalize(statement) }
                let now = Date().timeIntervalSince1970
                sqlite3_bind_double(statement, 1, now)
                sqlite3_bind_double(statement, 2, now)
                if let sourceGuess {
                    bind(statement, 3, sourceGuess)
                } else {
                    sqlite3_bind_null(statement, 3)
                }
                if let sourceConfidence {
                    sqlite3_bind_double(statement, 4, sourceConfidence)
                } else {
                    sqlite3_bind_null(statement, 4)
                }
                bindOptionalDouble(statement, 5, usefulnessScore)
                if let usefulnessReason {
                    bind(statement, 6, usefulnessReason)
                } else {
                    sqlite3_bind_null(statement, 6)
                }
                bind(statement, 7, assetID)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }

                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    func markFailed(_ assetID: String, error: String) throws {
        try queue.sync {
            let statement = try prepare(
                "UPDATE asset SET state = 'failed', error = ?, updated_at = ? WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
            bind(statement, 1, String(error.prefix(500)))
            bind(statement, 3, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Inserts OCR lines and FTS rows in one transaction. Returns the stored
    /// line IDs and trimmed text in insertion order so entity extraction can
    /// point at real `ocr_line` rows without a second read.
    @discardableResult
    func saveOCR(
        assetID: String,
        lines: [(text: String, confidence: Float, x: Double, y: Double, width: Double, height: Double)],
        engine: String,
        languages: String
    ) throws -> [(lineID: Int64, text: String)] {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            var saved: [(lineID: Int64, text: String)] = []
            do {
                try deleteIndexedLines(assetID: assetID)

                let insertLine = try prepare(
                    """
                    INSERT INTO ocr_line
                      (asset_id, line_index, text, normalized, confidence, x, y, width, height)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """
                )
                defer { sqlite3_finalize(insertLine) }

                let insertWord = try prepare(
                    "INSERT INTO search_fts (rowid, text, asset_id) VALUES (?, ?, ?)"
                )
                defer { sqlite3_finalize(insertWord) }

                let insertTrigram = try prepare(
                    "INSERT INTO search_trigram (rowid, text, asset_id) VALUES (?, ?, ?)"
                )
                defer { sqlite3_finalize(insertTrigram) }

                for (index, line) in lines.enumerated() {
                    let trimmed = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }

                    sqlite3_reset(insertLine)
                    sqlite3_clear_bindings(insertLine)
                    bind(insertLine, 1, assetID)
                    sqlite3_bind_int(insertLine, 2, Int32(index))
                    bind(insertLine, 3, trimmed)
                    bind(insertLine, 4, Self.normalize(trimmed))
                    sqlite3_bind_double(insertLine, 5, Double(line.confidence))
                    sqlite3_bind_double(insertLine, 6, line.x)
                    sqlite3_bind_double(insertLine, 7, line.y)
                    sqlite3_bind_double(insertLine, 8, line.width)
                    sqlite3_bind_double(insertLine, 9, line.height)
                    guard sqlite3_step(insertLine) == SQLITE_DONE else { throw lastError() }

                    let rowID = sqlite3_last_insert_rowid(handle)
                    saved.append((lineID: rowID, text: trimmed))
                    for statement in [insertWord, insertTrigram] {
                        sqlite3_reset(statement)
                        sqlite3_clear_bindings(statement)
                        sqlite3_bind_int64(statement, 1, rowID)
                        bind(statement, 2, trimmed)
                        bind(statement, 3, assetID)
                        guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
                    }
                }

                let update = try prepare(
                    """
                    UPDATE asset
                    SET ocr_engine = ?, ocr_language = ?, updated_at = ?
                    WHERE id = ?
                    """
                )
                defer { sqlite3_finalize(update) }
                bind(update, 1, engine)
                bind(update, 2, languages)
                sqlite3_bind_double(update, 3, Date().timeIntervalSince1970)
                bind(update, 4, assetID)
                guard sqlite3_step(update) == SQLITE_DONE else { throw lastError() }

                try exec("COMMIT")
                return saved
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    func resetForRetry(_ assetID: String) throws {
        try queue.sync {
            try deleteIndexedLines(assetID: assetID)
            let statement = try prepare(
                """
                UPDATE asset
                SET state = 'pending', error = NULL, ocr_engine = NULL,
                    ocr_language = NULL, source_guess = NULL, source_confidence = NULL,
                    usefulness_score = NULL, usefulness_reason = NULL,
                    updated_at = ?
                WHERE id = ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970)
            bind(statement, 2, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// DEBUG gate helper: clear every OCR line and FTS row, then reset all
    /// asset rows to pending. Asset identity rows are kept (PhotoKit local IDs
    /// and filenames survive) so the next scan re-enqueues them. Never touches
    /// Photos.
    ///
    /// This is a whole-vault reindex, so derived heuristics (source guess,
    /// usefulness) and the DEBUG-mutable review decisions are cleared too.
    /// User-confirmed source labels are also cleared here for deterministic
    /// gate runs; cards are durable user content and are kept.
    func resetIndex() throws {
        try queue.sync {
            try exec("BEGIN IMMEDIATE")
            do {
                for table in [
                    "asset_decision", "source_app_rule", "asset_entity", "search_fts",
                    "search_trigram", "ocr_line",
                ] {
                    let statement = try prepare("DELETE FROM \(table)")
                    defer { sqlite3_finalize(statement) }
                    guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
                }

                let statement = try prepare(
                    """
                    UPDATE asset
                    SET state = 'pending', error = NULL, ocr_engine = NULL,
                        ocr_language = NULL, ocr_at = NULL, source_guess = NULL,
                        source_confidence = NULL, source_override = NULL,
                        source_override_at = NULL, usefulness_score = NULL,
                        usefulness_reason = NULL, updated_at = ?
                    """
                )
                defer { sqlite3_finalize(statement) }
                sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970)
                guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }

                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    // MARK: - Entity/score re-derivation (v2/v3)

    /// Tiny `meta` accessors (the table predates this pass). Keys and values are
    /// internal constants; nothing user-authored is stored here.
    func metaValue(_ key: String) throws -> String? {
        try queue.sync { try metaValueLocked(key) }
    }

    func setMetaValue(_ key: String, _ value: String) throws {
        try queue.sync {
            let statement = try prepare(
                """
                INSERT INTO meta (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, key)
            bind(statement, 2, value)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func metaValueLocked(_ key: String) throws -> String? {
        let statement = try prepare("SELECT value FROM meta WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, key)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return text(statement, 0)
    }

    /// Indexed assets the one-time re-derivation generation `keys` has not
    /// reached yet, in stable id order after that generation's stored cursor.
    /// Empty once that generation's done marker is recorded. Pending, indexing,
    /// and failed rows never participate, and another generation's markers are
    /// never read: a v2 done marker does not short-circuit the v3 pass.
    func entityRescoreCandidates(
        keys: EntityRescore.Keys = EntityRescore.activeKeys,
        limit: Int
    ) throws -> [String] {
        guard limit > 0 else { return [] }
        return try queue.sync {
            guard try metaValueLocked(keys.done) == nil else { return [] }
            let cursor = (try metaValueLocked(keys.cursor)) ?? ""
            let statement = try prepare(
                """
                SELECT id FROM asset
                WHERE state = 'indexed' AND id > ?
                ORDER BY id
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, cursor)
            sqlite3_bind_int64(statement, 2, Int64(limit))
            var ids: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                ids.append(text(statement, 0))
            }
            return ids
        }
    }

    /// Stored OCR lines for one indexed asset plus the `ocr_at` the lines were
    /// read under. Nil when the asset is no longer indexed. A line whose four
    /// stored coordinates are missing keeps `box = nil`, so the scorer falls
    /// back to the character-count coverage proxy over text alone.
    func rescoreInput(assetID: String) throws -> RescoreInput? {
        try queue.sync {
            let assetStatement = try prepare(
                "SELECT ocr_at FROM asset WHERE id = ? AND state = 'indexed'"
            )
            defer { sqlite3_finalize(assetStatement) }
            bind(assetStatement, 1, assetID)
            guard sqlite3_step(assetStatement) == SQLITE_ROW else { return nil }
            let ocrAt = optionalDouble(assetStatement, 0)

            let lineStatement = try prepare(
                """
                SELECT id, text, x, y, width, height
                FROM ocr_line
                WHERE asset_id = ?
                ORDER BY line_index
                """
            )
            defer { sqlite3_finalize(lineStatement) }
            bind(lineStatement, 1, assetID)

            var lines: [RescoreLine] = []
            while sqlite3_step(lineStatement) == SQLITE_ROW {
                let hasBox = (2...5).allSatisfy {
                    sqlite3_column_type(lineStatement, Int32($0)) != SQLITE_NULL
                }
                let box = hasBox
                    ? UsefulnessBox(
                        x: sqlite3_column_double(lineStatement, 2),
                        y: sqlite3_column_double(lineStatement, 3),
                        width: sqlite3_column_double(lineStatement, 4),
                        height: sqlite3_column_double(lineStatement, 5)
                    )
                    : nil
                lines.append(
                    RescoreLine(
                        lineID: sqlite3_column_int64(lineStatement, 0),
                        text: text(lineStatement, 1),
                        box: box
                    )
                )
            }
            return RescoreInput(assetID: assetID, ocrAt: ocrAt, lines: lines)
        }
    }

    /// Replaces one batch's entities and scores in a single transaction. Each
    /// asset is guarded by `state = 'indexed'` and the `ocr_at` its lines were
    /// read under, so a concurrent re-index wins and the stale write is
    /// dropped; a foreign-key failure (lines replaced under the same
    /// `ocr_at`) rolls that asset back alone and keeps the batch, reporting it
    /// in `failedIDs` so the caller can retry it instead of hiding it behind
    /// the cursor (C-REDERIVE-3).
    ///
    /// Never touches `state`, `ocr_at`, `updated_at`, `source_guess`,
    /// `source_confidence`, `source_override`, `source_override_at`, the FTS
    /// rows, or the review label. Callers pass at most 200 updates.
    func applyRescore(_ updates: [RescoreUpdate]) throws -> RescoreApplyResult {
        guard !updates.isEmpty else { return RescoreApplyResult() }
        return try queue.sync {
            try exec("BEGIN IMMEDIATE")
            var result = RescoreApplyResult()
            do {
                for update in updates {
                    try exec("SAVEPOINT rescore_asset")
                    do {
                        let statement = try prepare(
                            """
                            UPDATE asset
                            SET usefulness_score = ?, usefulness_reason = ?
                            WHERE id = ? AND state = 'indexed'
                              AND (ocr_at = ? OR (ocr_at IS NULL AND ? IS NULL))
                            """
                        )
                        defer { sqlite3_finalize(statement) }
                        sqlite3_bind_double(statement, 1, update.score)
                        bindOptional(statement, 2, update.reason)
                        bind(statement, 3, update.input.assetID)
                        bindOptionalDouble(statement, 4, update.input.ocrAt)
                        bindOptionalDouble(statement, 5, update.input.ocrAt)
                        guard sqlite3_step(statement) == SQLITE_DONE else {
                            throw lastError()
                        }
                        guard sqlite3_changes(handle) > 0 else {
                            // Re-indexed since the lines were read; its fresh
                            // entities and score are already correct.
                            try exec("ROLLBACK TO rescore_asset")
                            try exec("RELEASE rescore_asset")
                            result.skipped += 1
                            continue
                        }
                        try replaceEntities(
                            assetID: update.input.assetID, entities: update.entities
                        )
                        try exec("RELEASE rescore_asset")
                        result.applied += 1
                    } catch {
                        // Statement cleanup between the failure and this catch
                        // resets the connection error code, so classify from the
                        // code the throw captured (low byte = primary code).
                        let code = (error as? DatabaseError)?.code ?? sqlite3_errcode(handle)
                        let isConstraint = (code & 0xFF) == SQLITE_CONSTRAINT
                        try? exec("ROLLBACK TO rescore_asset")
                        try? exec("RELEASE rescore_asset")
                        guard isConstraint else { throw error }
                        result.failedIDs.append(update.input.assetID)
                    }
                }
                try exec("COMMIT")
                return result
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    // MARK: - Source-app correction

    /// Stores a user-confirmed source-app label for one screenshot. It lives in
    /// its own columns, so `markIndexed`, `resetForRetry`, and re-indexing only
    /// ever update the heuristic guess and never overwrite a correction.
    func setSourceOverride(_ assetID: String, label: String) throws {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100 else {
            throw DatabaseError(message: "That source app name can't be saved.")
        }
        try queue.sync {
            let statement = try prepare(
                "UPDATE asset SET source_override = ?, source_override_at = ? WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, trimmed)
            sqlite3_bind_double(statement, 2, Date().timeIntervalSince1970)
            bind(statement, 3, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
            guard sqlite3_changes(handle) > 0 else {
                throw DatabaseError(message: "The screenshot could not be found.")
            }
        }
    }

    /// Reverts the asset to the automatic heuristic label.
    func clearSourceOverride(_ assetID: String) throws {
        try queue.sync {
            let statement = try prepare(
                "UPDATE asset SET source_override = NULL, source_override_at = NULL WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Effective label plus band. Precedence: per-app confirmed label, then the
    /// per-asset override, then the heuristic guess. The raw confidence only
    /// picks the band and is never returned (Sentinel C-SRC-2).
    func sourceLabel(assetID: String) throws -> SourceAppLabel {
        try queue.sync {
            let statement = try prepare(
                "SELECT source_guess, source_confidence, source_override FROM asset WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return .none }
            let guess = optionalText(statement, 0)
            return SourceAppLabel.effective(
                guess: guess,
                confidence: optionalDouble(statement, 1),
                override: optionalText(statement, 2),
                appRule: try appRuleLocked(guess: guess)
            )
        }
    }

    /// The heuristic category behind an asset's label, if it is a real guess.
    /// Only the category name is returned; no score or OCR text.
    func sourceGuess(assetID: String) throws -> String? {
        try queue.sync {
            let statement = try prepare("SELECT source_guess FROM asset WHERE id = ?")
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return SourceAppLabel.ruleKey(forGuess: optionalText(statement, 0))
        }
    }

    // MARK: - Per-app confirmed labels

    /// Stores a user-confirmed label for one heuristic category. The category
    /// must be a real guess; empty and `unknown` cannot seed a rule (C-SRC-5).
    func setAppRule(guess rawGuess: String, label: String) throws {
        guard let guess = SourceAppLabel.ruleKey(forGuess: rawGuess) else {
            throw DatabaseError(message: "This screenshot has no source app to correct.")
        }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 100 else {
            throw DatabaseError(message: "That source app name can't be saved.")
        }
        try queue.sync {
            let statement = try prepare(
                """
                INSERT INTO source_app_rule (guess, label, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(guess) DO UPDATE SET
                  label = excluded.label,
                  updated_at = excluded.updated_at
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, guess)
            bind(statement, 2, trimmed)
            sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    func clearAppRule(guess rawGuess: String) throws {
        guard let guess = SourceAppLabel.ruleKey(forGuess: rawGuess) else { return }
        try queue.sync {
            let statement = try prepare("DELETE FROM source_app_rule WHERE guess = ?")
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, guess)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Read-only lookup used by the correction sheet to describe the current
    /// rule without exposing any stored score.
    func appRule(guess rawGuess: String) throws -> String? {
        try queue.sync { try appRuleLocked(guess: rawGuess) }
    }

    private func appRuleLocked(guess rawGuess: String?) throws -> String? {
        guard let guess = SourceAppLabel.ruleKey(forGuess: rawGuess) else { return nil }
        let statement = try prepare("SELECT label FROM source_app_rule WHERE guess = ?")
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, guess)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return optionalText(statement, 0)
    }

    // MARK: - Review decisions

    /// Aggregate review-queue counts over indexed screenshots. `undecided` is
    /// the "Needs review" segment: no label has been chosen yet.
    struct ReviewQueueCounts: Equatable {
        var keep = 0
        var review = 0
        var discard = 0
        var undecided = 0

        var indexed: Int { keep + review + discard + undecided }
    }

    /// Upserts a per-asset review label. Survives re-index, retry,
    /// `resetForRetry`, and relaunch; only the DEBUG `resetIndex` clears it.
    func setDecision(_ decision: ReviewDecision, forAsset assetID: String) throws {
        try queue.sync {
            let statement = try prepare(
                """
                INSERT INTO asset_decision (asset_id, decision, updated_at)
                VALUES (?, ?, ?)
                ON CONFLICT(asset_id) DO UPDATE SET
                  decision = excluded.decision,
                  updated_at = excluded.updated_at
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            bind(statement, 2, decision.rawValue)
            sqlite3_bind_double(statement, 3, Date().timeIntervalSince1970)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    /// Removes the label so the screenshot returns to "Needs review".
    func clearDecision(forAsset assetID: String) throws {
        try queue.sync {
            let statement = try prepare("DELETE FROM asset_decision WHERE asset_id = ?")
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    func decision(forAsset assetID: String) throws -> ReviewDecision? {
        try queue.sync {
            let statement = try prepare(
                "SELECT decision FROM asset_decision WHERE asset_id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return ReviewDecision(rawValue: text(statement, 0))
        }
    }

    func decisionCounts() throws -> ReviewQueueCounts {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT
                  SUM(CASE WHEN d.decision = 'keep' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN d.decision = 'review' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN d.decision = 'discard' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN d.decision IS NULL THEN 1 ELSE 0 END)
                FROM asset a
                LEFT JOIN asset_decision d ON d.asset_id = a.id
                WHERE a.state = 'indexed'
                """
            )
            defer { sqlite3_finalize(statement) }
            var counts = ReviewQueueCounts()
            if sqlite3_step(statement) == SQLITE_ROW {
                counts.keep = Int(sqlite3_column_int(statement, 0))
                counts.review = Int(sqlite3_column_int(statement, 1))
                counts.discard = Int(sqlite3_column_int(statement, 2))
                counts.undecided = Int(sqlite3_column_int(statement, 3))
            }
            return counts
        }
    }

    // MARK: - Review queue reads

    /// One pass over the indexed screenshots for R0. Returns band/reason/date
    /// and the effective source-app label; never OCR text or a raw confidence.
    /// `assetID` rides along only as the internal navigation key.
    func reviewRows(limit: Int = 5_000) throws -> [ReviewRow] {
        try queue.sync {
            let rules = try appRuleMapLocked()
            let cardAssets = try contentCardAssetsLocked()
            let statement = try prepare(
                """
                SELECT a.id, a.created_at, a.usefulness_score, a.usefulness_reason,
                  d.decision, a.source_guess, a.source_confidence, a.source_override,
                  (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id),
                  \(cleanupHasOCRTextSQL)
                FROM asset a
                LEFT JOIN asset_decision d ON d.asset_id = a.id
                WHERE a.state = 'indexed'
                ORDER BY a.created_at DESC
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))

            var rows: [ReviewRow] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let guess = optionalText(statement, 5)
                let label = SourceAppLabel.effective(
                    guess: guess,
                    confidence: optionalDouble(statement, 6),
                    override: optionalText(statement, 7),
                    appRule: SourceAppLabel.ruleKey(forGuess: guess).flatMap { rules[$0] }
                )
                let assetID = text(statement, 0)
                rows.append(
                    ReviewRow(
                        assetID: assetID,
                        createdAt: date(statement, 1),
                        score: optionalDouble(statement, 2),
                        reason: optionalText(statement, 3),
                        decision: optionalText(statement, 4).flatMap { ReviewDecision(rawValue: $0) },
                        sourceApp: label,
                        ocrLineCount: Int(sqlite3_column_int(statement, 8)),
                        hasOCRText: sqlite3_column_int(statement, 9) != 0,
                        cardCount: cardAssets[assetID]?.cardCount ?? 0
                    )
                )
            }
            return rows
        }
    }

    func reviewRow(assetID: String) throws -> ReviewRow? {
        try queue.sync {
            let rules = try appRuleMapLocked()
            let statement = try prepare(
                """
                SELECT a.created_at, a.usefulness_score, a.usefulness_reason,
                  d.decision, a.source_guess, a.source_confidence, a.source_override,
                  (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id),
                  \(cleanupHasOCRTextSQL),
                  \(cleanupHasCardRowSQL)
                FROM asset a
                LEFT JOIN asset_decision d ON d.asset_id = a.id
                WHERE a.id = ?
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            let guess = optionalText(statement, 4)
            let cardCount = sqlite3_column_int(statement, 9) != 0
                ? try contentCardCountLocked(assetID: assetID)
                : 0
            return ReviewRow(
                assetID: assetID,
                createdAt: date(statement, 0),
                score: optionalDouble(statement, 1),
                reason: optionalText(statement, 2),
                decision: optionalText(statement, 3).flatMap { ReviewDecision(rawValue: $0) },
                sourceApp: SourceAppLabel.effective(
                    guess: guess,
                    confidence: optionalDouble(statement, 5),
                    override: optionalText(statement, 6),
                    appRule: SourceAppLabel.ruleKey(forGuess: guess).flatMap { rules[$0] }
                ),
                ocrLineCount: Int(sqlite3_column_int(statement, 7)),
                hasOCRText: sqlite3_column_int(statement, 8) != 0,
                cardCount: cardCount
            )
        }
    }

    private func appRuleMapLocked() throws -> [String: String] {
        let statement = try prepare("SELECT guess, label FROM source_app_rule")
        defer { sqlite3_finalize(statement) }
        var map: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            map[text(statement, 0)] = text(statement, 1)
        }
        return map
    }

    // MARK: - Capture cards

    /// Saves a new card derived from an existing asset. The source screenshot's
    /// creation date and effective source-app label are snapshotted for display;
    /// no image or filename is stored, and the PhotoKit identifier lives only in
    /// the internal `asset_id` column, never in UI, accessibility, logs, errors,
    /// `fields_json`, or export. Validation runs before any write.
    @discardableResult
    func createCard(
        assetID: String,
        kind: CardKind,
        title: String? = nil,
        body: String = "",
        fields: [String: String] = [:]
    ) throws -> CaptureCard {
        let prepared = try CardRules.prepare(
            kind: kind, title: title, body: body, fields: fields
        )
        return try queue.sync {
            let lookup = try prepare(
                """
                SELECT created_at, source_guess, source_confidence, source_override
                FROM asset WHERE id = ?
                """
            )
            defer { sqlite3_finalize(lookup) }
            bind(lookup, 1, assetID)
            guard sqlite3_step(lookup) == SQLITE_ROW else { throw CardError.assetMissing }
            let sourceDate = date(lookup, 0)
            let effective = SourceAppLabel.effective(
                guess: optionalText(lookup, 1),
                confidence: optionalDouble(lookup, 2),
                override: optionalText(lookup, 3),
                appRule: try appRuleLocked(guess: optionalText(lookup, 1))
            )
            let snapshot = CardSourceApp(effective)

            let id = UUID().uuidString
            let now = Date().timeIntervalSince1970
            let statement = try prepare(
                """
                INSERT INTO card
                  (id, asset_id, kind, title, body, fields_json, source_date,
                   source_app_label, source_app_band, source_app_corrected,
                   source_app_scope, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, id)
            bind(statement, 2, assetID)
            bind(statement, 3, kind.rawValue)
            bindOptional(statement, 4, prepared.title)
            bind(statement, 5, prepared.body)
            bind(statement, 6, try Self.encodeFields(prepared.fields))
            bindOptionalDouble(statement, 7, sourceDate?.timeIntervalSince1970)
            bindOptional(statement, 8, snapshot?.label)
            bindOptional(statement, 9, snapshot?.band.rawValue)
            sqlite3_bind_int(statement, 10, snapshot?.corrected == true ? 1 : 0)
            bindOptional(statement, 11, snapshot?.scope.rawValue)
            sqlite3_bind_double(statement, 12, now)
            sqlite3_bind_double(statement, 13, now)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }

            return CaptureCard(
                id: id,
                assetID: assetID,
                kind: kind,
                title: prepared.title,
                body: prepared.body,
                fields: prepared.fields,
                sourceDate: sourceDate,
                sourceApp: snapshot,
                createdAt: Date(timeIntervalSince1970: now),
                updatedAt: Date(timeIntervalSince1970: now)
            )
        }
    }

    /// Re-snapshots the source-app label from the screenshot's current effective
    /// label. Only ever called when the user taps Update source app (C-UI-5);
    /// nothing rewrites a saved card automatically.
    func updateCardSourceApp(id: String) throws -> CaptureCard {
        try queue.sync {
            guard let existing = try cardLocked(id: id) else { throw CardError.cardMissing }
            let lookup = try prepare(
                """
                SELECT source_guess, source_confidence, source_override
                FROM asset WHERE id = ?
                """
            )
            defer { sqlite3_finalize(lookup) }
            bind(lookup, 1, existing.assetID)
            guard sqlite3_step(lookup) == SQLITE_ROW else { throw CardError.assetMissing }
            let guess = optionalText(lookup, 0)
            let effective = SourceAppLabel.effective(
                guess: guess,
                confidence: optionalDouble(lookup, 1),
                override: optionalText(lookup, 2),
                appRule: try appRuleLocked(guess: guess)
            )
            let snapshot = CardSourceApp(effective)

            let statement = try prepare(
                """
                UPDATE card SET source_app_label = ?, source_app_band = ?,
                  source_app_corrected = ?, source_app_scope = ?, updated_at = ?
                WHERE id = ?
                """
            )
            defer { sqlite3_finalize(statement) }
            bindOptional(statement, 1, snapshot?.label)
            bindOptional(statement, 2, snapshot?.band.rawValue)
            sqlite3_bind_int(statement, 3, snapshot?.corrected == true ? 1 : 0)
            bindOptional(statement, 4, snapshot?.scope.rawValue)
            sqlite3_bind_double(statement, 5, Date().timeIntervalSince1970)
            bind(statement, 6, id)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
            guard let updated = try cardLocked(id: id) else { throw CardError.cardMissing }
            return updated
        }
    }

    /// Edits a saved card. Kind, source, and creation time never change; only
    /// text, fields, and `updated_at` move. Deleting a card never touches an asset.
    func updateCard(
        id: String,
        title: String?,
        body: String,
        fields: [String: String]
    ) throws -> CaptureCard {
        try queue.sync {
            guard let existing = try cardLocked(id: id) else { throw CardError.cardMissing }
            let prepared = try CardRules.prepare(
                kind: existing.kind, title: title, body: body, fields: fields
            )
            let statement = try prepare(
                "UPDATE card SET title = ?, body = ?, fields_json = ?, updated_at = ? WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bindOptional(statement, 1, prepared.title)
            bind(statement, 2, prepared.body)
            bind(statement, 3, try Self.encodeFields(prepared.fields))
            sqlite3_bind_double(statement, 4, Date().timeIntervalSince1970)
            bind(statement, 5, id)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
            guard let updated = try cardLocked(id: id) else { throw CardError.cardMissing }
            return updated
        }
    }

    /// Deletes a card row only. The screenshot and any decision are untouched.
    func deleteCard(id: String) throws {
        try queue.sync {
            let statement = try prepare("DELETE FROM card WHERE id = ?")
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, id)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }
        }
    }

    func card(id: String) throws -> CaptureCard? {
        try queue.sync { try cardLocked(id: id) }
    }

    /// Cards captured from one screenshot, newest first.
    func cards(assetID: String) throws -> [CaptureCard] {
        try queue.sync { try cardsLocked(assetID: assetID) }
    }

    /// The same read as `cards(assetID:)`, on the open connection, so callers
    /// already inside `queue.sync` (the candidate query) never re-enter it.
    private func cardsLocked(assetID: String) throws -> [CaptureCard] {
        let statement = try prepare(
            """
            SELECT id, asset_id, kind, title, body, fields_json, source_date,
              created_at, updated_at, source_app_label, source_app_band,
              source_app_corrected, source_app_scope
            FROM card
            WHERE asset_id = ?
            ORDER BY created_at DESC, rowid DESC
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, assetID)
        var cards: [CaptureCard] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            cards.append(try captureCard(from: statement))
        }
        return cards
    }

    /// Cleanup's per-screenshot card read: only cards that decode (C4-9).
    ///
    /// A card row that cannot be decoded — an unknown kind, an unreadable
    /// timestamp, or a malformed `fields_json` — is skipped here instead of
    /// throwing. One damaged row must never abort the whole candidate read: it
    /// carries no reviewable content, so skipping it can only leave the
    /// screenshot judged on its OCR lines, never make it eligible through card
    /// content. The strict `cards(assetID:)` read keeps failing loudly for the
    /// card screens, where a damaged row is a visible error, not a list outage.
    func readableCards(assetID: String) throws -> [CaptureCard] {
        try queue.sync { try readableCardsLocked(assetID: assetID) }
    }

    /// The same read as `readableCards(assetID:)`, on the open connection, so
    /// callers already inside `queue.sync` (the candidate query) never re-enter
    /// it. Only a statement failure throws; a decode failure skips one row.
    private func readableCardsLocked(assetID: String) throws -> [CaptureCard] {
        let statement = try prepare(
            """
            SELECT id, asset_id, kind, title, body, fields_json, source_date,
              created_at, updated_at, source_app_label, source_app_band,
              source_app_corrected, source_app_scope
            FROM card
            WHERE asset_id = ?
            ORDER BY created_at DESC, rowid DESC
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, assetID)
        var cards: [CaptureCard] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let card = try? captureCard(from: statement) { cards.append(card) }
        }
        return cards
    }

    /// How many of one screenshot's readable cards carry saved content, using
    /// the same decoding and the same rule as the review snapshot (C4-6).
    /// Damaged rows are dropped before the rule runs (C4-9), so this can never
    /// count a card the reviewer could not see.
    private func contentCardCountLocked(assetID: String) throws -> Int {
        try readableCardsLocked(assetID: assetID).filter(Cleanup.cardHasContent).count
    }

    /// Most recently captured cards across the vault.
    func recentCards(limit: Int) throws -> [CaptureCard] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id, asset_id, kind, title, body, fields_json, source_date,
                  created_at, updated_at, source_app_label, source_app_band,
                  source_app_corrected, source_app_scope
                FROM card
                ORDER BY created_at DESC, rowid DESC
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))
            var cards: [CaptureCard] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                cards.append(try captureCard(from: statement))
            }
            return cards
        }
    }

    private func cardLocked(id: String) throws -> CaptureCard? {
        let statement = try prepare(
            """
            SELECT id, asset_id, kind, title, body, fields_json, source_date,
              created_at, updated_at, source_app_label, source_app_band,
              source_app_corrected, source_app_scope
            FROM card
            WHERE id = ?
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, id)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return try captureCard(from: statement)
    }

    private func captureCard(from statement: OpaquePointer) throws -> CaptureCard {
        guard let kind = CardKind(rawValue: text(statement, 2)),
              let createdAt = date(statement, 7),
              let updatedAt = date(statement, 8) else {
            throw DatabaseError(message: "A card could not be read.")
        }
        let snapshot: CardSourceApp?
        if let label = optionalText(statement, 9) {
            snapshot = CardSourceApp(
                label: label,
                band: optionalText(statement, 10)
                    .flatMap { SourceAppBand(rawValue: $0) } ?? .none,
                corrected: sqlite3_column_int(statement, 11) != 0,
                scope: optionalText(statement, 12)
                    .flatMap { SourceAppScope(rawValue: $0) } ?? .heuristic
            )
        } else {
            snapshot = nil
        }
        return CaptureCard(
            id: text(statement, 0),
            assetID: text(statement, 1),
            kind: kind,
            title: optionalText(statement, 3),
            body: text(statement, 4),
            fields: try Self.decodeFields(text(statement, 5)),
            sourceDate: date(statement, 6),
            sourceApp: snapshot,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    // MARK: - Cleanup (Phase 4, C-DEL-1/7, R1)

    /// SQL character set matching Swift's `.whitespacesAndNewlines`. `trim(X,Y)`
    /// removes any leading/trailing character present in Y; listing the full
    /// Unicode set keeps the SQL "non-whitespace" predicate identical to
    /// `CleanupContent.textHasContent`.
    private static let cleanupWhitespaceSQL = """
        ' ' || char(9) || char(10) || char(11) || char(12) || char(13) \
        || char(133) || char(160) || char(5760) || char(8192) || char(8193) \
        || char(8194) || char(8195) || char(8196) || char(8197) || char(8198) \
        || char(8199) || char(8200) || char(8201) || char(8202) || char(8232) \
        || char(8233) || char(8239) || char(8287) || char(12288)
        """

    /// The one SQL non-whitespace predicate, used by every cleanup count and
    /// page query. No OCR text is selected or loaded.
    private func cleanupTextHasContentSQL(_ column: String) -> String {
        "length(trim(\(column), \(Self.cleanupWhitespaceSQL))) > 0"
    }

    private var cleanupHasOCRTextSQL: String {
        """
        (EXISTS (
          SELECT 1 FROM ocr_line l
          WHERE l.asset_id = a.id AND \(cleanupTextHasContentSQL("l.text"))
        ))
        """
    }

    private var cleanupHasCardRowSQL: String {
        "(EXISTS (SELECT 1 FROM card c WHERE c.asset_id = a.id))"
    }

    /// R1 counts. Indexed rows and the OCR-content decision are computed in
    /// SQL; the card-content decision decodes only the `card` table through the
    /// C4-9 tolerant path (all card rows, never OCR text). That is the bounded
    /// decode this read permits: card rows are far smaller than OCR text, and
    /// every damaged row is skipped exactly as T1 skips it. A failed card read
    /// cannot be misreported as zero content because statement failures throw.
    func cleanupCounts() throws -> CleanupGridCounts {
        try queue.sync {
            var counts = CleanupGridCounts()
            let statement = try prepare(
                """
                SELECT COUNT(*),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL) THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision = 'discard' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision = 'keep' THEN 1 ELSE 0 END)
                FROM asset a
                LEFT JOIN asset_decision d ON d.asset_id = a.id
                WHERE a.state = 'indexed'
                """
            )
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return counts }
            counts.indexed = Int(sqlite3_column_int(statement, 0))
            let ocrReady = Int(sqlite3_column_int(statement, 1))
            let ocrNotUseful = Int(sqlite3_column_int(statement, 2))
            let ocrKept = Int(sqlite3_column_int(statement, 3))

            let cardAssets = try contentCardAssetsLocked()
            var cardOnlyReady = 0
            var cardOnlyNotUseful = 0
            var cardOnlyKept = 0
            var cardKept = 0
            var cardNotUseful = 0
            for info in cardAssets.values {
                counts.savedCards += 1
                counts.inCard += 1
                if info.decision == .keep { cardKept += 1 }
                if info.decision == .discard { cardNotUseful += 1 }
                guard !info.hasOCRText else { continue }
                cardOnlyReady += 1
                if info.decision == .discard { cardOnlyNotUseful += 1 }
                if info.decision == .keep { cardOnlyKept += 1 }
            }
            counts.ready = ocrReady + cardOnlyReady
            counts.notUseful = ocrNotUseful + cardOnlyNotUseful
            counts.kept = ocrKept + cardOnlyKept
            counts.notUsefulCards = cardNotUseful
            counts.inCardKept = cardKept
            counts.noContent = max(0, counts.indexed - counts.ready)
            return counts
        }
    }

    /// R2 exact per-chip reviewable counts for Review's Select All, its chip
    /// labels, and its header caption (F3/F4). Same content rule and the same
    /// bounded card decode as `cleanupCounts`: `reviewable` is the All chip
    /// count, the four tag counts sum to it, `savedCards` is the caption's M,
    /// and `noContent` is the indexed remainder no chip may contain. A zero-
    /// content row is counted here and nowhere else, so it can never appear
    /// inside a chip.
    func reviewSelectionCounts() throws -> ReviewSelectionCounts {
        try queue.sync {
            var counts = ReviewSelectionCounts()
            let statement = try prepare(
                """
                SELECT COUNT(*),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL) THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision IS NULL THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision = 'keep' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision = 'review' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN \(cleanupHasOCRTextSQL)
                    AND d.decision = 'discard' THEN 1 ELSE 0 END)
                FROM asset a
                LEFT JOIN asset_decision d ON d.asset_id = a.id
                WHERE a.state = 'indexed'
                """
            )
            defer { sqlite3_finalize(statement) }
            var indexed = 0
            if sqlite3_step(statement) == SQLITE_ROW {
                indexed = Int(sqlite3_column_int(statement, 0))
                counts.reviewable = Int(sqlite3_column_int(statement, 1))
                counts.reviewableUnreviewed = Int(sqlite3_column_int(statement, 2))
                counts.reviewableKeep = Int(sqlite3_column_int(statement, 3))
                counts.reviewableReview = Int(sqlite3_column_int(statement, 4))
                counts.reviewableNotUseful = Int(sqlite3_column_int(statement, 5))
            }

            // Card-only rows: one bounded decode of the card table, exactly as
            // the R1 counts do it. A failed read throws rather than reporting
            // zero content.
            let cardAssets = try contentCardAssetsLocked()
            counts.savedCards = cardAssets.count
            for info in cardAssets.values
            where !info.hasOCRText {
                counts.reviewable += 1
                switch info.decision {
                case .keep: counts.reviewableKeep += 1
                case .review: counts.reviewableReview += 1
                case .discard: counts.reviewableNotUseful += 1
                case nil: counts.reviewableUnreviewed += 1
                }
            }
            counts.noContent = max(0, indexed - counts.reviewable)
            return counts
        }
    }

    /// One page, newest first, with keyset paging on `(created_at, id)`.
    ///
    /// The SQL narrows to indexed rows with OCR content or a card row, then the
    /// same Swift content rule the review uses decides eligibility. The cap is
    /// 200, so card decoding per call is bounded by the page (plus any
    /// content-free rows skipped while filling it).
    func cleanupPage(
        filter: CleanupFilter,
        after cursor: CleanupPageCursor? = nil,
        limit: Int = Cleanup.pageSize
    ) throws -> CleanupPage {
        try queue.sync {
            try pageLocked(
                predicate: cleanupPredicate(filter),
                after: cursor,
                limit: limit
            ) { try self.cleanupCandidate(from: $0, filter: filter) }
        }
    }

    /// One keyset page for a Review tag chip (R2, F6.12/F6.14). Same shipped
    /// order, same eligibility SQL, same 200-tile page cap as the cleanup grid,
    /// so per-chip Select All is the R1 walk over a predicate rather than a
    /// second implementation. Card decoding is bounded by the page.
    func reviewChipPage(
        chip: ReviewChip,
        after cursor: CleanupPageCursor? = nil,
        limit: Int = Cleanup.pageSize
    ) throws -> CleanupPage {
        try queue.sync {
            try pageLocked(
                predicate: reviewChipPredicate(chip),
                after: cursor,
                limit: limit
            ) { try self.cleanupCandidate(from: $0, filter: .all) }
        }
    }

    /// Shared page fill. The caller supplies the SQL predicate (eligibility) and
    /// the Swift mapper (content rule + candidate); the keyset, page cap, and
    /// budget are identical for the grid and the Review chips.
    private func pageLocked(
        predicate: String,
        after cursor: CleanupPageCursor?,
        limit: Int,
        candidate: (CleanupBroadRow) throws -> CleanupCandidate?
    ) throws -> CleanupPage {
        let limit = min(max(1, limit), Cleanup.pageSize)
        var collected: [CleanupCandidate] = []
        var lastRow: CleanupBroadRow?
        var nextCursor = cursor
        var hasMore = false
        var exhausted = false

        while collected.count <= limit {
            let remaining = limit - collected.count + 1
            let rows = try broadRowsLocked(
                predicate: predicate, after: nextCursor, limit: remaining
            )
            if rows.isEmpty { exhausted = true; break }
            for row in rows {
                nextCursor = row.cursor
                guard let mapped = try candidate(row) else { continue }
                collected.append(mapped)
                if collected.count <= limit { lastRow = row }
                if collected.count > limit { break }
            }
            if collected.count > limit { break }
            if rows.count < remaining { exhausted = true; break }
        }

        if collected.count > limit {
            collected.removeLast()
            hasMore = true
        }
        if exhausted { hasMore = false }
        let pageCursor = hasMore ? lastRow?.cursor : nil
        return CleanupPage(
            candidates: collected,
            nextCursor: pageCursor,
            hasMore: hasMore && pageCursor != nil
        )
    }

    /// One live candidate for T1 preparation and snapshot verification.
    func cleanupCandidate(assetID: String) throws -> CleanupCandidate? {
        try queue.sync {
            let row = try cleanupRowLocked(assetID: assetID, limit: 1)
            guard let row else { return nil }
            return try cleanupCandidate(from: row, filter: .all)
        }
    }

    private struct CleanupBroadRow {
        let assetID: String
        let createdAtRaw: Double?
        let score: Double?
        let decision: ReviewDecision?
        let lineCount: Int
        let cardRowCount: Int
        let hasOCRText: Bool
        var cursor: CleanupPageCursor {
            CleanupPageCursor(createdAtRaw: createdAtRaw, assetID: assetID)
        }
    }

    private func cleanupPredicate(_ filter: CleanupFilter) -> String {
        switch filter {
        case .all:
            "(\(cleanupHasOCRTextSQL) OR \(cleanupHasCardRowSQL))"
        case .notUseful:
            "(d.decision = 'discard' AND (\(cleanupHasOCRTextSQL) OR \(cleanupHasCardRowSQL)))"
        case .inCard:
            cleanupHasCardRowSQL
        case .noContent:
            "(NOT \(cleanupHasOCRTextSQL))"
        }
    }

    /// The same eligibility rule for the Review tag chips. The tag is the
    /// stored decision, so chip membership is one SQL predicate and the Swift
    /// content rule still runs in the mapper.
    private func reviewChipPredicate(_ chip: ReviewChip) -> String {
        let content = "(\(cleanupHasOCRTextSQL) OR \(cleanupHasCardRowSQL))"
        switch chip {
        case .all:
            return content
        case .unreviewed:
            return "(d.decision IS NULL AND \(content))"
        case .keep:
            return "(d.decision = 'keep' AND \(content))"
        case .review:
            return "(d.decision = 'review' AND \(content))"
        case .notUseful:
            return "(d.decision = 'discard' AND \(content))"
        }
    }

    private func broadRowsLocked(
        predicate: String,
        after cursor: CleanupPageCursor?,
        limit: Int
    ) throws -> [CleanupBroadRow] {
        var keyset = ""
        if let cursor {
            if cursor.createdAtRaw != nil {
                keyset = """
                    AND (a.created_at < ? OR a.created_at IS NULL
                         OR (a.created_at = ? AND a.id > ?))
                    """
            } else {
                keyset = "AND (a.created_at IS NULL AND a.id > ?)"
            }
        }
        let statement = try prepare(
            """
            SELECT a.id, a.created_at, a.usefulness_score, d.decision,
              (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id),
              \(cleanupHasOCRTextSQL),
              \(cleanupHasCardRowSQL),
              (SELECT COUNT(*) FROM card c WHERE c.asset_id = a.id)
            FROM asset a
            LEFT JOIN asset_decision d ON d.asset_id = a.id
            WHERE a.state = 'indexed'
              AND \(predicate)
              \(keyset)
            ORDER BY a.created_at DESC, a.id
            LIMIT ?
            """
        )
        defer { sqlite3_finalize(statement) }
        var index: Int32 = 1
        if let cursor {
            if let raw = cursor.createdAtRaw {
                sqlite3_bind_double(statement, index, raw); index += 1
                sqlite3_bind_double(statement, index, raw); index += 1
            }
            bind(statement, index, cursor.assetID); index += 1
        }
        sqlite3_bind_int64(statement, index, Int64(limit))

        var rows: [CleanupBroadRow] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw lastError() }
            rows.append(
                CleanupBroadRow(
                    assetID: text(statement, 0),
                    createdAtRaw: optionalDouble(statement, 1),
                    score: optionalDouble(statement, 2),
                    decision: optionalText(statement, 3)
                        .flatMap { ReviewDecision(rawValue: $0) },
                    lineCount: Int(sqlite3_column_int(statement, 4)),
                    cardRowCount: Int(sqlite3_column_int(statement, 7)),
                    hasOCRText: sqlite3_column_int(statement, 5) != 0
                )
            )
        }
        return rows
    }

    private func cleanupRowLocked(
        assetID: String, limit: Int
    ) throws -> CleanupBroadRow? {
        let statement = try prepare(
            """
            SELECT a.id, a.created_at, a.usefulness_score, d.decision,
              (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id),
              \(cleanupHasOCRTextSQL),
              \(cleanupHasCardRowSQL),
              (SELECT COUNT(*) FROM card c WHERE c.asset_id = a.id)
            FROM asset a
            LEFT JOIN asset_decision d ON d.asset_id = a.id
            WHERE a.state = 'indexed' AND a.id = ?
            LIMIT ?
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, assetID)
        sqlite3_bind_int64(statement, 2, Int64(limit))
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return CleanupBroadRow(
            assetID: text(statement, 0),
            createdAtRaw: optionalDouble(statement, 1),
            score: optionalDouble(statement, 2),
            decision: optionalText(statement, 3)
                .flatMap { ReviewDecision(rawValue: $0) },
            lineCount: Int(sqlite3_column_int(statement, 4)),
            cardRowCount: Int(sqlite3_column_int(statement, 7)),
            hasOCRText: sqlite3_column_int(statement, 5) != 0
        )
    }

    private func cleanupCandidate(
        from row: CleanupBroadRow, filter: CleanupFilter
    ) throws -> CleanupCandidate? {
        let cardCount = row.cardRowCount > 0
            ? try contentCardCountLocked(assetID: row.assetID)
            : 0
        let hasCardContent = cardCount > 0
        let hasContent = row.hasOCRText || hasCardContent
        switch filter {
        case .all, .notUseful:
            guard hasContent else { return nil }
        case .inCard:
            guard hasCardContent else { return nil }
        case .noContent:
            guard !hasContent else { return nil }
        }
        return CleanupCandidate(
            assetID: row.assetID,
            createdAt: row.createdAtRaw.flatMap {
                $0 > 0 ? Date(timeIntervalSince1970: $0) : nil
            },
            score: row.score,
            decision: row.decision,
            lineCount: row.lineCount,
            cardCount: cardCount,
            hasOCRText: row.hasOCRText,
            hasCardContent: hasCardContent
        )
    }

    private struct CardAssetInfo {
        let decision: ReviewDecision?
        let hasOCRText: Bool
        /// Readable, content-carrying cards for this asset (R2 review rows).
        let cardCount: Int
    }

    /// Decodes the card table once, through the tolerant path. Returns only
    /// assets that have at least one readable non-empty card. No OCR text is
    /// read. This is the bounded card decode behind the exact R1 counts.
    private func contentCardAssetsLocked() throws -> [String: CardAssetInfo] {
        let statement = try prepare(
            """
            SELECT c.id, c.asset_id, c.kind, c.title, c.body, c.fields_json,
              c.source_date, c.created_at, c.updated_at, c.source_app_label,
              c.source_app_band, c.source_app_corrected, c.source_app_scope,
              d.decision, \(cleanupHasOCRTextSQL)
            FROM card c
            JOIN asset a ON a.id = c.asset_id AND a.state = 'indexed'
            LEFT JOIN asset_decision d ON d.asset_id = c.asset_id
            ORDER BY c.asset_id
            """
        )
        defer { sqlite3_finalize(statement) }
        var assets: [String: CardAssetInfo] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else { throw lastError() }
            guard let card = try? captureCard(from: statement),
                  Cleanup.cardHasContent(card) else { continue }
            let assetID = text(statement, 1)
            if var existing = assets[assetID] {
                existing = CardAssetInfo(
                    decision: existing.decision,
                    hasOCRText: existing.hasOCRText,
                    cardCount: existing.cardCount + 1
                )
                assets[assetID] = existing
                continue
            }
            assets[assetID] = CardAssetInfo(
                decision: optionalText(statement, 13)
                    .flatMap { ReviewDecision(rawValue: $0) },
                hasOCRText: sqlite3_column_int(statement, 14) != 0,
                cardCount: 1
            )
        }
        return assets
    }

    private func cleanupSnippetLocked(assetID: String, limit: Int = 2) throws -> String? {
        let statement = try prepare(
            """
            SELECT text FROM ocr_line
            WHERE asset_id = ?
            ORDER BY line_index
            LIMIT ?
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, assetID)
        sqlite3_bind_int64(statement, 2, Int64(limit))
        var lines: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let line = text(statement, 0)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty { lines.append(line) }
        }
        guard !lines.isEmpty else { return nil }
        return lines.joined(separator: " ")
    }

    /// Removes only these screenshots' own rows: their `search_fts` and
    /// `search_trigram` rows, then the `asset` row (cascading `ocr_line`,
    /// `asset_entity`, and `asset_decision`). Cards and every other vault row
    /// are untouched; a dangling `card.asset_id` is expected (C-DEL-7).
    ///
    /// One savepoint per asset so one failure cannot hide behind the rest; a
    /// non-throwing result lets the caller keep the pending-batch marker and
    /// offer an index-only retry.
    func removeDeletedAssets(_ assetIDs: [String]) -> CleanupRowRemoval {
        guard !assetIDs.isEmpty else { return CleanupRowRemoval() }
        var result = CleanupRowRemoval()
        queue.sync {
            do {
                try exec("BEGIN IMMEDIATE")
            } catch {
                result.failedIDs = assetIDs
                return
            }

            for assetID in assetIDs {
                do {
                    try exec("SAVEPOINT cleanup_asset")
                    for table in ["search_fts", "search_trigram"] {
                        let statement = try prepare(
                            "DELETE FROM \(table) WHERE asset_id = ?"
                        )
                        bind(statement, 1, assetID)
                        guard sqlite3_step(statement) == SQLITE_DONE else {
                            sqlite3_finalize(statement)
                            throw lastError()
                        }
                        sqlite3_finalize(statement)
                    }

                    let statement = try prepare("DELETE FROM asset WHERE id = ?")
                    bind(statement, 1, assetID)
                    guard sqlite3_step(statement) == SQLITE_DONE else {
                        sqlite3_finalize(statement)
                        throw lastError()
                    }
                    let changed = sqlite3_changes(handle)
                    sqlite3_finalize(statement)
                    try exec("RELEASE cleanup_asset")
                    if changed > 0 { result.removed += 1 }
                } catch {
                    try? exec("ROLLBACK TO cleanup_asset")
                    try? exec("RELEASE cleanup_asset")
                    result.failedIDs.append(assetID)
                }
            }

            do {
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                result.removed = 0
                result.failedIDs = assetIDs
            }
        }
        return result
    }

    // MARK: - Reading

    func stats() throws -> VaultStats {
        try queue.sync {
            var stats = VaultStats()
            let counts = try prepare(
                """
                SELECT COUNT(*),
                  SUM(CASE WHEN state = 'indexed' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN state = 'failed' THEN 1 ELSE 0 END),
                  SUM(CASE WHEN state IN ('pending', 'indexing') THEN 1 ELSE 0 END)
                FROM asset
                """
            )
            defer { sqlite3_finalize(counts) }
            if sqlite3_step(counts) == SQLITE_ROW {
                stats.total = Int(sqlite3_column_int(counts, 0))
                stats.indexed = Int(sqlite3_column_int(counts, 1))
                stats.failed = Int(sqlite3_column_int(counts, 2))
                stats.pending = Int(sqlite3_column_int(counts, 3))
            }

            let lineCount = try prepare("SELECT COUNT(*) FROM ocr_line")
            defer { sqlite3_finalize(lineCount) }
            if sqlite3_step(lineCount) == SQLITE_ROW {
                stats.lines = Int(sqlite3_column_int(lineCount, 0))
            }
            return stats
        }
    }

    func recentAssets(limit: Int) throws -> [VaultAsset] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT a.id, a.filename, a.created_at, a.pixel_width, a.pixel_height,
                  a.state, a.error,
                  (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id)
                FROM asset a
                ORDER BY a.created_at DESC
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))

            var assets: [VaultAsset] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                assets.append(asset(from: statement))
            }
            return assets
        }
    }

    func asset(id: String) throws -> VaultAsset? {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT a.id, a.filename, a.created_at, a.pixel_width, a.pixel_height,
                  a.state, a.error,
                  (SELECT COUNT(*) FROM ocr_line l WHERE l.asset_id = a.id)
                FROM asset a
                WHERE a.id = ?
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, id)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            return asset(from: statement)
        }
    }

    func lines(assetID: String) throws -> [OCRLine] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id, line_index, text, confidence, x, y, width, height
                FROM ocr_line
                WHERE asset_id = ?
                ORDER BY line_index
                """
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)

            var lines: [OCRLine] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                lines.append(
                    OCRLine(
                        id: sqlite3_column_int64(statement, 0),
                        index: Int(sqlite3_column_int(statement, 1)),
                        text: text(statement, 2),
                        confidence: Float(sqlite3_column_double(statement, 3)),
                        x: sqlite3_column_double(statement, 4),
                        y: sqlite3_column_double(statement, 5),
                        width: sqlite3_column_double(statement, 6),
                        height: sqlite3_column_double(statement, 7)
                    )
                )
            }
            return lines
        }
    }

    // MARK: - Search

    func search(_ rawQuery: String, limit: Int = 50) throws -> [SearchHit] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }

        return try queue.sync {
            var rows = try ftsRows(table: "search_fts", expression: ftsExpression(query))
            if rows.isEmpty, query.unicodeScalars.count >= 3 {
                rows = try ftsRows(
                    table: "search_trigram",
                    expression: "\"\(query.replacingOccurrences(of: "\"", with: "\"\""))\""
                )
            }
            if rows.isEmpty {
                rows = try likeRows(query)
            }
            return groupedHits(rows, query: query, limit: limit)
        }
    }

    private struct SearchRow {
        let assetID: String
        let createdAt: Date?
        let text: String
    }

    private func ftsRows(table: String, expression: String) throws -> [SearchRow] {
        guard !expression.isEmpty else { return [] }
        let statement = try prepare(
            """
            SELECT a.id, a.created_at, l.text
            FROM \(table)
            JOIN ocr_line l ON l.id = \(table).rowid
            JOIN asset a ON a.id = l.asset_id
            WHERE \(table) MATCH ?
            ORDER BY bm25(\(table)), l.line_index
            LIMIT 200
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, expression)

        var rows: [SearchRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(
                SearchRow(
                    assetID: text(statement, 0),
                    createdAt: date(statement, 1),
                    text: text(statement, 2)
                )
            )
        }
        return rows
    }

    private func likeRows(_ query: String) throws -> [SearchRow] {
        let normalized = Self.normalize(query)
        guard !normalized.isEmpty else { return [] }
        let escaped = normalized
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")

        let statement = try prepare(
            """
            SELECT a.id, a.created_at, l.text
            FROM ocr_line l
            JOIN asset a ON a.id = l.asset_id
            WHERE l.normalized LIKE ? ESCAPE '\\'
            ORDER BY a.created_at DESC, l.line_index
            LIMIT 200
            """
        )
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, "%\(escaped)%")

        var rows: [SearchRow] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append(
                SearchRow(
                    assetID: text(statement, 0),
                    createdAt: date(statement, 1),
                    text: text(statement, 2)
                )
            )
        }
        return rows
    }

    private func groupedHits(
        _ rows: [SearchRow], query: String, limit: Int
    ) -> [SearchHit] {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var first: [String: SearchRow] = [:]

        for row in rows {
            if counts[row.assetID] == nil {
                order.append(row.assetID)
                first[row.assetID] = row
            }
            counts[row.assetID, default: 0] += 1
        }

        return order.prefix(limit).compactMap { assetID in
            guard let row = first[assetID] else { return nil }
            return SearchHit(
                assetID: row.assetID,
                createdAt: row.createdAt,
                snippet: Self.snippet(text: row.text, query: query),
                matchCount: counts[assetID] ?? 1
            )
        }
    }

    private func ftsExpression(_ query: String) -> String {
        query
            .split(whereSeparator: { $0.isWhitespace })
            .map { token in
                let escaped = token.replacingOccurrences(of: "\"", with: "\"\"")
                return "\"\(escaped)\"*"
            }
            .joined(separator: " AND ")
    }

    // MARK: - Helpers

    private func createSchema() throws {
        try exec(
            """
            CREATE TABLE IF NOT EXISTS asset (
              id TEXT PRIMARY KEY,
              filename TEXT NOT NULL,
              created_at REAL,
              pixel_width INTEGER NOT NULL DEFAULT 0,
              pixel_height INTEGER NOT NULL DEFAULT 0,
              state TEXT NOT NULL DEFAULT 'pending',
              error TEXT,
              ocr_engine TEXT,
              ocr_language TEXT,
              ocr_at REAL,
              updated_at REAL NOT NULL
            );

            CREATE TABLE IF NOT EXISTS ocr_line (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              asset_id TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
              line_index INTEGER NOT NULL,
              text TEXT NOT NULL,
              normalized TEXT NOT NULL,
              confidence REAL,
              x REAL, y REAL, width REAL, height REAL
            );

            CREATE INDEX IF NOT EXISTS idx_ocr_line_asset ON ocr_line(asset_id);

            CREATE TABLE IF NOT EXISTS asset_entity (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              asset_id TEXT NOT NULL REFERENCES asset(id) ON DELETE CASCADE,
              kind TEXT NOT NULL,
              value TEXT NOT NULL,
              line_id INTEGER REFERENCES ocr_line(id) ON DELETE CASCADE,
              created_at REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_asset_entity_asset ON asset_entity(asset_id);
            CREATE INDEX IF NOT EXISTS idx_asset_entity_kind ON asset_entity(kind, value);

            -- Per-asset review label (spec §6.3). A decision is a label only;
            -- no code path deletes a screenshot because of it.
            CREATE TABLE IF NOT EXISTS asset_decision (
              asset_id TEXT PRIMARY KEY REFERENCES asset(id) ON DELETE CASCADE,
              decision TEXT NOT NULL,
              updated_at REAL NOT NULL
            );

            -- Capture cards (spec §5). asset_id is a plain text reference, NOT a
            -- cascading foreign key: a card must outlive its screenshot. No
            -- images, thumbnails, filenames, paths, or scores are stored here.
            -- The PhotoKit identifier is stored internally only, in asset_id,
            -- and is never displayed, announced, logged, or exported.
            CREATE TABLE IF NOT EXISTS card (
              id TEXT PRIMARY KEY,
              asset_id TEXT NOT NULL,
              kind TEXT NOT NULL,
              title TEXT,
              body TEXT NOT NULL DEFAULT '',
              fields_json TEXT NOT NULL DEFAULT '{}',
              source_date REAL,
              source_app_label TEXT,
              source_app_band TEXT,
              source_app_corrected INTEGER NOT NULL DEFAULT 0,
              source_app_scope TEXT,
              created_at REAL NOT NULL,
              updated_at REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_card_asset ON card(asset_id);
            CREATE INDEX IF NOT EXISTS idx_card_updated ON card(updated_at DESC);

            -- Per-app user-confirmed source-app label (Sentinel C-SRC-5). Keyed
            -- by the normalized heuristic category, never arbitrary free text.
            -- It lives in the backup-excluded vault and is never evidence.
            CREATE TABLE IF NOT EXISTS source_app_rule (
              guess TEXT PRIMARY KEY,
              label TEXT NOT NULL,
              updated_at REAL NOT NULL
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS search_fts USING fts5(
              text,
              asset_id UNINDEXED,
              tokenize = 'unicode61 remove_diacritics 2'
            );

            CREATE VIRTUAL TABLE IF NOT EXISTS search_trigram USING fts5(
              text,
              asset_id UNINDEXED,
              tokenize = 'trigram'
            );

            CREATE TABLE IF NOT EXISTS meta (
              key TEXT PRIMARY KEY,
              value TEXT NOT NULL
            );
            """
        )

        // Phase 2 source-app guesses. Guarded ALTER so existing vaults upgrade
        // in place; both columns stay nullable for assets never classified.
        try ensureColumn(table: "asset", column: "source_guess", definition: "TEXT")
        try ensureColumn(table: "asset", column: "source_confidence", definition: "REAL")

        // User-confirmed source-app label, stored apart from the heuristic so a
        // re-index can never overwrite a correction (Sentinel C-ENTITY-2).
        try ensureColumn(table: "asset", column: "source_override", definition: "TEXT")
        try ensureColumn(table: "asset", column: "source_override_at", definition: "REAL")

        // Usefulness v1 output: one score and one closed-vocabulary reason.
        try ensureColumn(table: "asset", column: "usefulness_score", definition: "REAL")
        try ensureColumn(table: "asset", column: "usefulness_reason", definition: "TEXT")

        // Card source-app snapshot (C-UI-5). Guarded for vaults created before
        // the snapshot columns existed.
        try ensureColumn(table: "card", column: "source_app_label", definition: "TEXT")
        try ensureColumn(table: "card", column: "source_app_band", definition: "TEXT")
        try ensureColumn(
            table: "card", column: "source_app_corrected",
            definition: "INTEGER NOT NULL DEFAULT 0"
        )
        try ensureColumn(table: "card", column: "source_app_scope", definition: "TEXT")
    }

    /// Adds a column only when `PRAGMA table_info` does not list it yet.
    /// Table/column/definition arguments are internal constants, never user input.
    private func ensureColumn(table: String, column: String, definition: String) throws {
        let statement = try prepare("PRAGMA table_info(\(table))")
        defer { sqlite3_finalize(statement) }
        var exists = false
        while sqlite3_step(statement) == SQLITE_ROW {
            if text(statement, 1) == column {
                exists = true
                break
            }
        }
        guard !exists else { return }
        try exec("ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
    }

    private func deleteIndexedLines(assetID: String) throws {
        try deleteEntities(assetID: assetID)

        for table in ["search_fts", "search_trigram"] {
            let statement = try prepare(
                "DELETE FROM \(table) WHERE rowid IN (SELECT id FROM ocr_line WHERE asset_id = ?)"
            )
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                sqlite3_finalize(statement)
                throw lastError()
            }
            sqlite3_finalize(statement)
        }

        let deleteLines = try prepare("DELETE FROM ocr_line WHERE asset_id = ?")
        bind(deleteLines, 1, assetID)
        guard sqlite3_step(deleteLines) == SQLITE_DONE else {
            sqlite3_finalize(deleteLines)
            throw lastError()
        }
        sqlite3_finalize(deleteLines)
    }

    /// Replaces every stored entity for one asset. Caller owns the transaction.
    private func replaceEntities(assetID: String, entities: [ExtractedEntity]) throws {
        try deleteEntities(assetID: assetID)
        guard !entities.isEmpty else { return }

        let insert = try prepare(
            """
            INSERT INTO asset_entity (asset_id, kind, value, line_id, created_at)
            VALUES (?, ?, ?, ?, ?)
            """
        )
        defer { sqlite3_finalize(insert) }
        let now = Date().timeIntervalSince1970
        for entity in entities {
            sqlite3_reset(insert)
            sqlite3_clear_bindings(insert)
            bind(insert, 1, assetID)
            bind(insert, 2, entity.kind.rawValue)
            bind(insert, 3, entity.value)
            sqlite3_bind_int64(insert, 4, entity.lineID)
            sqlite3_bind_double(insert, 5, now)
            guard sqlite3_step(insert) == SQLITE_DONE else { throw lastError() }
        }
    }

    private func deleteEntities(assetID: String) throws {
        let statement = try prepare("DELETE FROM asset_entity WHERE asset_id = ?")
        bind(statement, 1, assetID)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            sqlite3_finalize(statement)
            throw lastError()
        }
        sqlite3_finalize(statement)
    }

    private func asset(from statement: OpaquePointer) -> VaultAsset {
        VaultAsset(
            id: text(statement, 0),
            filename: text(statement, 1),
            createdAt: date(statement, 2),
            pixelWidth: Int(sqlite3_column_int(statement, 3)),
            pixelHeight: Int(sqlite3_column_int(statement, 4)),
            state: AssetState(rawValue: text(statement, 5)) ?? .pending,
            error: sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : text(statement, 6),
            lineCount: Int(sqlite3_column_int(statement, 7))
        )
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw lastError()
        }
        return statement
    }

    private func exec(_ sql: String) throws {
        var errorMessage: UnsafeMutablePointer<Int8>?
        guard sqlite3_exec(handle, sql, nil, nil, &errorMessage) == SQLITE_OK else {
            let message = errorMessage.map { String(cString: $0) } ?? "SQLite error"
            sqlite3_free(errorMessage)
            throw DatabaseError(message: message, code: sqlite3_errcode(handle))
        }
    }

    private func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        _ = value.withCString {
            sqlite3_bind_text(statement, index, $0, -1, sqliteTransient)
        }
    }

    private func bindOptional(_ statement: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            bind(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bindOptionalDouble(
        _ statement: OpaquePointer, _ index: Int32, _ value: Double?
    ) {
        if let value {
            sqlite3_bind_double(statement, index, value)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func optionalText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : text(statement, index)
    }

    private func optionalDouble(_ statement: OpaquePointer, _ index: Int32) -> Double? {
        sqlite3_column_type(statement, index) == SQLITE_NULL
            ? nil
            : sqlite3_column_double(statement, index)
    }

    /// Deterministic JSON for the card field allowlist (sorted keys).
    static func encodeFields(_ fields: [String: String]) throws -> String {
        guard !fields.isEmpty else { return "{}" }
        let data = try JSONSerialization.data(
            withJSONObject: fields, options: [.sortedKeys]
        )
        return String(decoding: data, as: UTF8.self)
    }

    private static func decodeFields(_ json: String) throws -> [String: String] {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw DatabaseError(message: "A card could not be read.")
        }
        var fields: [String: String] = [:]
        for (key, value) in dictionary {
            guard let string = value as? String else {
                throw DatabaseError(message: "A card could not be read.")
            }
            fields[key] = string
        }
        return fields
    }

    private func text(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    private func date(_ statement: OpaquePointer, _ index: Int32) -> Date? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        let seconds = sqlite3_column_double(statement, index)
        return seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil
    }

    private func lastError() -> DatabaseError {
        DatabaseError(
            message: String(cString: sqlite3_errmsg(handle)),
            code: sqlite3_errcode(handle)
        )
    }

    static func normalize(_ text: String) -> String {
        let folded = text.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: nil
        )
        return folded.replacingOccurrences(
            of: "\\s+", with: "", options: .regularExpression
        )
    }

    static func snippet(text: String, query: String, limit: Int = 180) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > limit else { return collapsed }

        let lowered = collapsed.lowercased()
        let needle = query.lowercased()
        guard let match = lowered.range(of: needle) else {
            return String(collapsed.prefix(limit)) + "…"
        }
        let matchIndex = lowered.distance(from: lowered.startIndex, to: match.lowerBound)
        let start = max(0, matchIndex - 40)
        let end = min(collapsed.count, start + limit)
        let startIndex = collapsed.index(collapsed.startIndex, offsetBy: start)
        let endIndex = collapsed.index(collapsed.startIndex, offsetBy: end)
        let prefix = start > 0 ? "…" : ""
        let suffix = end < collapsed.count ? "…" : ""
        return prefix + String(collapsed[startIndex..<endIndex]) + suffix
    }
}

extension VaultDatabase {
    func failedIDs(limit: Int) throws -> [String] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id FROM asset
                WHERE state = 'failed'
                ORDER BY updated_at DESC
                LIMIT ?
                """
            )
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int64(statement, 1, Int64(limit))
            var ids: [String] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                ids.append(text(statement, 0))
            }
            return ids
        }
    }
}

import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct DatabaseError: LocalizedError {
    let message: String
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
                try deleteEntities(assetID: assetID)

                if !entities.isEmpty {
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
                    "asset_decision", "asset_entity", "search_fts", "search_trigram", "ocr_line",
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

    /// Effective label plus band. A correction wins and reports `corrected`;
    /// uncorrected assets report the guess's band. The raw confidence is used
    /// only to pick the band and is never returned (Sentinel C-SRC-2).
    func sourceLabel(assetID: String) throws -> SourceAppLabel {
        try queue.sync {
            let statement = try prepare(
                "SELECT source_guess, source_confidence, source_override FROM asset WHERE id = ?"
            )
            defer { sqlite3_finalize(statement) }
            bind(statement, 1, assetID)
            guard sqlite3_step(statement) == SQLITE_ROW else { return .none }
            return SourceAppLabel.effective(
                guess: optionalText(statement, 0),
                confidence: optionalDouble(statement, 1),
                override: optionalText(statement, 2)
            )
        }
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

    // MARK: - Capture cards

    /// Saves a new card derived from an existing asset. The source screenshot's
    /// creation date is snapshotted for display; no image, filename, or local
    /// identifier is stored. Validation runs before any write.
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
            let lookup = try prepare("SELECT created_at FROM asset WHERE id = ?")
            defer { sqlite3_finalize(lookup) }
            bind(lookup, 1, assetID)
            guard sqlite3_step(lookup) == SQLITE_ROW else { throw CardError.assetMissing }
            let sourceDate = date(lookup, 0)

            let id = UUID().uuidString
            let now = Date().timeIntervalSince1970
            let statement = try prepare(
                """
                INSERT INTO card
                  (id, asset_id, kind, title, body, fields_json, source_date,
                   created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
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
            sqlite3_bind_double(statement, 8, now)
            sqlite3_bind_double(statement, 9, now)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw lastError() }

            return CaptureCard(
                id: id,
                assetID: assetID,
                kind: kind,
                title: prepared.title,
                body: prepared.body,
                fields: prepared.fields,
                sourceDate: sourceDate,
                createdAt: Date(timeIntervalSince1970: now),
                updatedAt: Date(timeIntervalSince1970: now)
            )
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
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id, asset_id, kind, title, body, fields_json, source_date,
                  created_at, updated_at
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
    }

    /// Most recently captured cards across the vault.
    func recentCards(limit: Int) throws -> [CaptureCard] {
        try queue.sync {
            let statement = try prepare(
                """
                SELECT id, asset_id, kind, title, body, fields_json, source_date,
                  created_at, updated_at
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
              created_at, updated_at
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
        return CaptureCard(
            id: text(statement, 0),
            assetID: text(statement, 1),
            kind: kind,
            title: optionalText(statement, 3),
            body: text(statement, 4),
            fields: try Self.decodeFields(text(statement, 5)),
            sourceDate: date(statement, 6),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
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
            -- images, thumbnails, filenames, paths, or PhotoKit identifiers are
            -- stored here (Sentinel D3/C-EXPORT-4).
            CREATE TABLE IF NOT EXISTS card (
              id TEXT PRIMARY KEY,
              asset_id TEXT NOT NULL,
              kind TEXT NOT NULL,
              title TEXT,
              body TEXT NOT NULL DEFAULT '',
              fields_json TEXT NOT NULL DEFAULT '{}',
              source_date REAL,
              created_at REAL NOT NULL,
              updated_at REAL NOT NULL
            );

            CREATE INDEX IF NOT EXISTS idx_card_asset ON card(asset_id);
            CREATE INDEX IF NOT EXISTS idx_card_updated ON card(updated_at DESC);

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
            throw DatabaseError(message: message)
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
        DatabaseError(message: String(cString: sqlite3_errmsg(handle)))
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

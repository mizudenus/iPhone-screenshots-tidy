import Foundation

/// Writes the export to a private temporary directory with complete data
/// protection, excluded from backup, and sweeps stale files (C-EXPORT-3).
///
/// Foundation only: no SwiftUI, UIKit, or network API lives here, so the macOS
/// harness exercises the exact file logic the app ships. Moved out of
/// `Features/CardExportSheet.swift` (X1-4); the only deltas are the two
/// platform-conditional protection constants below, which affect non-iOS builds
/// only.
enum CardExportFile {
    static let directoryName = "CardExport"

    // iOS-only data-protection attributes (C-EXPORT-3). macOS has no
    // data-protection classes: a directory created with `.protectionKey` is not
    // writable and a `.completeFileProtection` write fails with
    // NSFileWriteNoPermission, so the non-iOS harness build omits both and
    // writes the same atomic file unencrypted-by-class. The iOS app's behavior
    // is unchanged.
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

    static func directory() throws -> URL {
        let manager = FileManager.default
        var dir = manager.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        if !manager.fileExists(atPath: dir.path) {
            try manager.createDirectory(
                at: dir,
                withIntermediateDirectories: true,
                attributes: directoryAttributes
            )
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        return dir
    }

    /// Writes exactly one file for one share action. The stale sweep keeps at
    /// most the file about to be written.
    static func write(_ document: CardExportDocument) throws -> URL {
        let dir = try directory()
        removeStaleFiles()
        let url = dir.appendingPathComponent(document.filename, isDirectory: false)
        try document.data.write(to: url, options: writeOptions)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var file = url
        try? file.setResourceValues(values)
        return url
    }

    /// X1: writes exactly one protected temp file per document into the one
    /// export directory and returns the URLs in selection order (C-EXPORT-18).
    /// All-or-nothing: any failure deletes every file this batch created (plus
    /// the prefix sweep) and rethrows, so the caller opens no sheet (C-EXPORT-13).
    static func writeBatch(_ documents: [CardExportDocument]) throws -> [URL] {
        let dir = try directory()
        removeStaleFiles()
        var urls: [URL] = []
        urls.reserveCapacity(documents.count)
        do {
            for document in documents {
                let url = dir.appendingPathComponent(document.filename, isDirectory: false)
                try document.data.write(to: url, options: writeOptions)
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                var file = url
                try? file.setResourceValues(values)
                urls.append(url)
            }
            return urls
        } catch {
            for url in urls { remove(url) }
            removeStaleFiles()
            throw error
        }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes every `screenshot-vault-card-*` file in the export directory.
    /// Called at launch and before a write and when the sheet appears or
    /// disappears, so an interrupted share cannot leave a stale export behind.
    static func removeStaleFiles() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else {
            return
        }
        for entry in entries where entry.lastPathComponent.hasPrefix(CardExport.filenamePrefix) {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}

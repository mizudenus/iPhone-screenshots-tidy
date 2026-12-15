import Foundation

/// Writes the combined screenshot-content export to a private temporary
/// directory with complete data protection, excluded from backup, and sweeps
/// stale files. Same file rules as `CardExportFile`.
enum ContentExportFile {
    static let directoryName = "ContentExport"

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
    static func write(_ document: ContentExportDocument) throws -> URL {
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

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Deletes every `screenshot-vault-contents-*` file in the export directory.
    static func removeStaleFiles() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else {
            return
        }
        for entry in entries
        where entry.lastPathComponent.hasPrefix(ContentExport.filenamePrefix) {
            try? FileManager.default.removeItem(at: entry)
        }
    }
}

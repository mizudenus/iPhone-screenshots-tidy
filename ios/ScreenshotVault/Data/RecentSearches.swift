import Foundation

/// Pure rules for the local recent-search cache: at most five previous queries,
/// newest first. The cached queries are plain user-entered text kept in the
/// app's own container (UserDefaults); nothing here logs, syncs, or sends them.
/// No file, network, or UI API lives here, so the macOS harness exercises the
/// exact rules the app ships.
enum RecentSearches {
    static let maxCount = 5

    static func normalized(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recording `query` moves it to the front (case-insensitive dedupe),
    /// trims it, drops blanks, and caps the list at five.
    static func recording(_ query: String, into list: [String]) -> [String] {
        let trimmed = normalized(query)
        guard !trimmed.isEmpty else { return applyEdit(list) }
        var result = applyEdit(list).filter {
            $0.caseInsensitiveCompare(trimmed) != .orderedSame
        }
        result.insert(trimmed, at: 0)
        return Array(result.prefix(maxCount))
    }

    /// Applies a manual edit: trims every row, drops blanks and case-insensitive
    /// duplicates (keeping the first), and caps the list at five.
    static func applyEdit(_ list: [String]) -> [String] {
        var result: [String] = []
        for raw in list {
            let trimmed = normalized(raw)
            guard !trimmed.isEmpty else { continue }
            guard !result.contains(where: {
                $0.caseInsensitiveCompare(trimmed) == .orderedSame
            }) else { continue }
            result.append(trimmed)
            if result.count == maxCount { break }
        }
        return result
    }

    static func removing(_ query: String, from list: [String]) -> [String] {
        let trimmed = normalized(query)
        guard !trimmed.isEmpty else { return applyEdit(list) }
        return applyEdit(list).filter {
            $0.caseInsensitiveCompare(trimmed) != .orderedSame
        }
    }
}

enum RecentSearchesCopy {
    static let title = "Recent searches"
    static let edit = "Edit"
    static let done = "Done"
    static let cancel = "Cancel"
    static let fieldPlaceholder = "Search text"
    static let removeLabel = "Remove search"
    static let chipHint = "Searches for this text."
    static let footer =
        "Change any search or remove it. Up to 5 are kept on this iPhone; nothing is sent anywhere."
    static let empty =
        "No recent searches. Searches you run appear here and stay on this iPhone."
}

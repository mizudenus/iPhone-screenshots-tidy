import Foundation

struct AssetMeta {
    let id: String
    let filename: String
    let createdAt: Date?
    let pixelWidth: Int
    let pixelHeight: Int
}

enum AssetState: String {
    case pending
    case indexing
    case indexed
    case failed
}

/// User review label for one screenshot (spec §6.3). A label only: `discard`
/// is the internal value behind "Not useful" and never deletes anything.
enum ReviewDecision: String, CaseIterable, Equatable {
    case keep
    case review
    case discard
}

struct VaultAsset: Identifiable, Equatable {
    let id: String
    var filename: String
    var createdAt: Date?
    var pixelWidth: Int
    var pixelHeight: Int
    var state: AssetState
    var error: String?
    var lineCount: Int
}

struct VaultStats: Equatable {
    var total = 0
    var indexed = 0
    var failed = 0
    var pending = 0
    var lines = 0

    static let empty = VaultStats()

    var coveredFraction: Double {
        total == 0 ? 0 : Double(indexed) / Double(total)
    }
}

struct OCRLine: Identifiable, Equatable {
    let id: Int64
    let index: Int
    let text: String
    let confidence: Float
    let x: Double
    let y: Double
    let width: Double
    let height: Double
}

struct SearchHit: Identifiable, Equatable {
    let assetID: String
    let createdAt: Date?
    let snippet: String
    let matchCount: Int

    var id: String { assetID }
}

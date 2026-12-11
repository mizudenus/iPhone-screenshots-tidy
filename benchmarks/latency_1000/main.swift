// 1,000-asset synthetic search-latency benchmark for Screenshot Vault.
//
// Uses the production search path (`ios/ScreenshotVault/Data/VaultDatabase.swift`)
// unchanged, compiled from this repository. All assets and OCR lines are generated
// deterministically in-process. No screenshots, user data, filenames, or OCR text
// are read from disk, and none are printed.
//
// Usage: latency1000 [database-path] [json-output-path]
// Defaults: $TMPDIR/latency1000.sqlite and no JSON output.
//
// Methodology: one warm-up call per query, then `iterations` measured calls of
// `VaultDatabase.search(query)` (default limit 50). p50/p95 use nearest-rank
// percentiles on the sorted samples. Gate: worst p95 < 30 ms.

import Foundation

let assetCount = 1000
let linesPerAsset = 40
let iterations = 60

struct LCG {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 6364136223846793005 &+ 1442695040888963407
    }

    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
}

let latinPool = [
    "alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel",
    "india", "juliet", "kilo", "lima", "mike", "november", "oscar", "papa",
    "quebec", "romeo", "sierra", "tango", "uniform", "victor", "whiskey",
    "xray", "yankee", "zulu", "ledger", "receipt", "invoice", "balance",
    "budget", "travel", "ticket", "boarding", "message", "calendar", "meeting",
    "photo", "article", "note", "draft", "version", "update", "status", "queue"
]

// Generic synthetic CJK runs; one contains 翻译 as a substring, not a standalone
// FTS token, which forces the LIKE fallback for the 翻译 query.
let cjkPool = [
    "知识库", "设置翻译选项", "订单完成", "收据总计",
    "学习进度", "每日挑战", "连续学习", "语言课程"
]

struct QuerySpec {
    let text: String
    let path: String
}

let querySpecs: [QuerySpec] = [
    QuerySpec(text: "duolingo", path: "word FTS"),
    QuerySpec(text: "streak", path: "word FTS (true negative)"),
    QuerySpec(text: "XP", path: "LIKE fallback (<3 scalars)"),
    QuerySpec(text: "olingo", path: "trigram fallback"),
    QuerySpec(text: "翻译", path: "LIKE fallback (<3 scalars)"),
    QuerySpec(text: "the", path: "word FTS (common term)"),
    QuerySpec(text: "SIM_0500", path: "word FTS (single hit)")
]

func nearestRank(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let rank = Int((fraction * Double(sorted.count)).rounded(.up)) - 1
    let index = max(0, min(sorted.count - 1, rank))
    return sorted[index]
}

func run() throws {
    let arguments = CommandLine.arguments
    let dbPath = arguments.count > 1 ? arguments[1] : NSTemporaryDirectory() + "latency1000.sqlite"
    let jsonPath = arguments.count > 2 ? arguments[2] : nil

    let fileManager = FileManager.default
    for suffix in ["", "-wal", "-shm"] {
        try? fileManager.removeItem(atPath: dbPath + suffix)
    }

    var rng = LCG(seed: 0x5EED_0000_1234_5678)

    func makeLine(asset: Int, line: Int) -> String {
        if line == 0 {
            return String(format: "SIM_%04d", asset)
        }
        var parts: [String] = []
        if line == 1 && asset % 20 == 0 {
            parts.append("duolingo")
        }
        if line == 2 && asset % 10 == 0 {
            parts.append(cjkPool[Int(rng.next() % UInt64(cjkPool.count))])
        }
        for _ in 0..<6 {
            parts.append(latinPool[Int(rng.next() % UInt64(latinPool.count))])
        }
        if line % 3 == 0 {
            parts.append("the")
        }
        return parts.joined(separator: " ")
    }

    let buildStart = DispatchTime.now().uptimeNanoseconds
    let db = try VaultDatabase(url: URL(fileURLWithPath: dbPath))

    var pendingMetas: [AssetMeta] = []
    func flushMetas() throws {
        guard !pendingMetas.isEmpty else { return }
        try db.register(pendingMetas)
        pendingMetas.removeAll(keepingCapacity: true)
    }

    for index in 0..<assetCount {
        pendingMetas.append(
            AssetMeta(
                id: String(format: "SYN_%04d", index),
                filename: String(format: "synthetic_%04d.png", index),
                createdAt: Date(timeIntervalSince1970: Double(index)),
                pixelWidth: 1170,
                pixelHeight: 2532
            )
        )
        if pendingMetas.count == 100 {
            try flushMetas()
        }
    }
    try flushMetas()

    for index in 0..<assetCount {
        let assetID = String(format: "SYN_%04d", index)
        try db.markIndexing(assetID)
        var lines: [
            (text: String, confidence: Float, x: Double, y: Double, width: Double, height: Double)
        ] = []
        lines.reserveCapacity(linesPerAsset)
        for line in 0..<linesPerAsset {
            let y = Double(line) * 40.0
            lines.append(
                (
                    text: makeLine(asset: index, line: line),
                    confidence: 0.9,
                    x: 20.0,
                    y: y,
                    width: 1090.0,
                    height: 30.0
                )
            )
        }
        try db.saveOCR(assetID: assetID, lines: lines, engine: "synthetic", languages: "en")
        try db.markIndexed(assetID)
    }

    let stats = try db.stats()
    let buildMs = Double(DispatchTime.now().uptimeNanoseconds - buildStart) / 1_000_000.0

    struct Result {
        let query: String
        let path: String
        let hits: Int
        let p50: Double
        let p95: Double
        let max: Double
    }

    func measure(_ spec: QuerySpec) throws -> Result {
        _ = try db.search(spec.text)  // warm-up, excluded from samples
        var samples: [Double] = []
        samples.reserveCapacity(iterations)
        var hits = 0
        for _ in 0..<iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            let results = try db.search(spec.text)
            let end = DispatchTime.now().uptimeNanoseconds
            samples.append(Double(end - start) / 1_000_000.0)
            hits = results.count
        }
        samples.sort()
        return Result(
            query: spec.text,
            path: spec.path,
            hits: hits,
            p50: nearestRank(samples, 0.50),
            p95: nearestRank(samples, 0.95),
            max: samples.last ?? 0
        )
    }

    let results = try querySpecs.map(measure)

    print("dataset: assets=\(stats.total) indexed=\(stats.indexed) failed=\(stats.failed) lines=\(stats.lines)")
    print(String(format: "build: %.1f ms", buildMs))
    print(String(format: "method: %d warm-up + %d measured iterations; nearest-rank p50/p95", 1, iterations))
    print("query\tpath\thits\tp50_ms\tp95_ms\tmax_ms")
    for result in results {
        print(
            String(
                format: "%@\t%@\t%d\t%.3f\t%.3f\t%.3f",
                result.query, result.path, result.hits, result.p50, result.p95, result.max
            )
        )
    }

    let worst = results.map(\.p95).max() ?? 0
    let verdict = worst < 30.0 ? "PASS" : "FAIL"
    print(String(format: "worst p95: %.3f ms (gate < 30 ms) -> %@", worst, verdict))

    if let jsonPath {
        let payload: [String: Any] = [
            "assets": stats.total,
            "indexed": stats.indexed,
            "failed": stats.failed,
            "lines": stats.lines,
            "build_ms": buildMs,
            "iterations": iterations,
            "warmup": 1,
            "gate_ms": 30.0,
            "worst_p95_ms": worst,
            "verdict": verdict,
            "queries": results.map { result in
                [
                    "query": result.query,
                    "path": result.path,
                    "hits": result.hits,
                    "p50_ms": result.p50,
                    "p95_ms": result.p95,
                    "max_ms": result.max
                ]
            }
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: jsonPath))
        print("json: \(jsonPath)")
    }

    if verdict != "PASS" {
        exit(1)
    }
}

do {
    try run()
} catch {
    fputs("error: \(error)\n", stderr)
    exit(1)
}

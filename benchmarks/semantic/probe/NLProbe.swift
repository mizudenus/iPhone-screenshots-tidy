// Throwaway offline-proof probe for the Phase 3 semantic-search gate (C-SEM-6).
// Not part of the app target. Compiled ad hoc for the iOS simulator runtime and
// run with `xcrun simctl spawn booted`, so it links the real iOS framework.
//
// Modes:
//   inspect                 language availability + model metadata, no text
//   embed [--vec-out PATH]  load en, embed synthetic lines, distance call
//   control PORT            one loopback HTTP/1.1 request, socket held open
//
// Output is KEY=VALUE lines only: counts, dimensions, booleans, durations,
// distances. No input text, no vector components are ever printed.

import Foundation
import NaturalLanguage

#if canImport(Darwin)
import Darwin
#endif

func emit(_ key: String, _ value: String) {
    print("\(key)=\(value)")
    fflush(stdout)
}

func now() -> Double { Date().timeIntervalSince1970 }

// Synthetic fixtures. Authored fiction, deliberately unrelated to any real screenshot.
let probeLines: [String] = [
    "the language lesson was finished before breakfast",
    "reminder to renew the bus pass on friday",
    "weekly grocery list with milk and pears",
]

// ---------------------------------------------------------------- inspect

let languages: [(String, NLLanguage)] = [
    ("en", .english),
    ("zh-Hans", .simplifiedChinese),
    ("ja", .japanese),
    ("fr", .french),
    ("ko", .korean),
    ("ar", .arabic),
]

func inspect() {
    emit("MODE", "inspect")
    emit("OS_BUILD", ProcessInfo.processInfo.operatingSystemVersionString)
    for (tag, lang) in languages {
        let sentence = NLEmbedding.sentenceEmbedding(for: lang)
        emit("SENT_AVAILABLE_\(tag)", sentence != nil ? "true" : "false")
        if let s = sentence {
            emit("SENT_DIMENSION_\(tag)", "\(s.dimension)")
            emit("SENT_REVISION_\(tag)", "\(s.revision)")
            emit("SENT_VOCAB_\(tag)", "\(s.vocabularySize)")
            emit("SENT_LANG_\(tag)", s.language?.rawValue ?? "nil")
            let revs = NLEmbedding.supportedSentenceEmbeddingRevisions(for: lang)
            emit("SENT_SUPPORTED_REV_COUNT_\(tag)", "\(revs.count)")
            emit("SENT_CURRENT_REV_\(tag)",
                 "\(NLEmbedding.currentSentenceEmbeddingRevision(for: lang))")
        }
        let word = NLEmbedding.wordEmbedding(for: lang)
        emit("WORD_AVAILABLE_\(tag)", word != nil ? "true" : "false")
        if let w = word { emit("WORD_DIMENSION_\(tag)", "\(w.dimension)") }

        if #available(iOS 17.0, macOS 14.0, *) {
            let ctx = NLContextualEmbedding(language: lang)
            emit("CTX_AVAILABLE_\(tag)", ctx != nil ? "true" : "false")
            if let c = ctx {
                emit("CTX_DIMENSION_\(tag)", "\(c.dimension)")
                emit("CTX_REVISION_\(tag)", "\(c.revision)")
                emit("CTX_MAXSEQ_\(tag)", "\(c.maximumSequenceLength)")
                emit("CTX_HAS_ASSETS_\(tag)", c.hasAvailableAssets ? "true" : "false")
                emit("CTX_MODEL_ID_COUNT_\(tag)",
                     "\(c.modelIdentifier.split(separator: "-").count)")
            }
        }
    }
}

// ---------------------------------------------------------------- embed

// Minimal, allocation-free Float16 view of a vector for equality comparison.
// Written only to a caller-supplied temp path outside the repository.
func writeFloat16(_ vector: [Double], to path: String) -> Bool {
    var data = Data(capacity: vector.count * 2)
    for v in vector {
        var h = Float16(v).bitPattern.littleEndian
        withUnsafeBytes(of: &h) { data.append(contentsOf: $0) }
    }
    return (try? data.write(to: URL(fileURLWithPath: path))) != nil
}

func embed(vecOut: String?, hold: Double) {
    emit("MODE", "embed")
    emit("OS_BUILD", ProcessInfo.processInfo.operatingSystemVersionString)
    // Give the host sampler time to start before any framework call.
    Thread.sleep(forTimeInterval: 0.3)
    emit("PHASE_LOAD_START", String(format: "%.3f", now()))
    let t0 = now()
    guard let model = NLEmbedding.sentenceEmbedding(for: .english) else {
        emit("LOAD_OK", "false")
        exit(3)
    }
    emit("LOAD_MS", "\(Int((now() - t0) * 1000))")
    emit("LOAD_OK", "true")
    emit("MODEL_DIMENSION", "\(model.dimension)")
    emit("MODEL_REVISION", "\(model.revision)")
    emit("MODEL_VOCAB", "\(model.vocabularySize)")

    var emitted = 0
    var finite = 0
    var norms: [Double] = []
    let t1 = now()
    var firstVector: [Double]? = nil
    for line in probeLines {
        guard let v = model.vector(for: line) else { continue }
        emitted += 1
        let bad = v.filter { !$0.isFinite }.count
        finite += v.count - bad
        let norm = sqrt(v.reduce(0) { $0 + $1 * $1 })
        norms.append((norm * 1000).rounded() / 1000)
        if firstVector == nil { firstVector = v }
    }
    emit("EMBEDDED_COUNT", "\(emitted)")
    emit("EMBED_MS_TOTAL", "\(Int((now() - t1) * 1000))")
    emit("VECTOR_DIM_CHECK", emitted > 0 ? "\(firstVector!.count)" : "0")
    emit("FINITE_COMPONENTS", "\(finite)")
    emit("NORM_BUCKET", norms.map { "\($0)" }.joined(separator: ","))

    // One distance call between two synthetic lines (scalar score, not a vector).
    let d = model.distance(between: probeLines[0], and: probeLines[1], distanceType: .cosine)
    emit("DISTANCE_AB", String(format: "%.6f", d))
    let dSelf = model.distance(between: probeLines[0], and: probeLines[0], distanceType: .cosine)
    emit("DISTANCE_SELF", String(format: "%.6f", dSelf))

    if let path = vecOut, let v = firstVector {
        emit("VEC_WRITTEN", writeFloat16(v, to: path) ? "true" : "false")
    }

    // Sustained load window so the host sampler has many samples while the
    // framework is active: 200 more embeddings, reported as one duration.
    let t2 = now()
    var n = 0
    for i in 0..<200 {
        if model.vector(for: "synthetic sustain line \(i)") != nil { n += 1 }
    }
    emit("SUSTAIN_EMBEDDED", "\(n)")
    emit("SUSTAIN_MS", "\(Int((now() - t2) * 1000))")
    emit("PHASE_END", String(format: "%.3f", now()))
    if hold > 0 { Thread.sleep(forTimeInterval: hold) }
}

// ---------------------------------------------------------------- control

func control(port: Int) {
    emit("MODE", "control")
    Thread.sleep(forTimeInterval: 0.3)
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { emit("CONTROL_CONNECT", "false"); exit(4) }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(UInt16(port).bigEndian)
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let rc = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    emit("CONTROL_CONNECT", rc == 0 ? "true" : "false")
    if rc == 0 {
        let req = "GET /ping HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        _ = req.withCString { write(fd, $0, strlen($0)) }
        // Hold the socket open so a 20 ms sampler cannot miss it.
        emit("PHASE_END", String(format: "%.3f", now()))
        Thread.sleep(forTimeInterval: 1.5)
        close(fd)
        emit("CONTROL_DONE", "true")
    } else {
        emit("ERRNO", "\(errno)")
        exit(5)
    }
}

// ---------------------------------------------------------------- eval

func cosine(_ a: [Double], _ b: [Double]) -> Double {
    var dot = 0.0, na = 0.0, nb = 0.0
    for i in 0..<min(a.count, b.count) {
        dot += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i]
    }
    if na == 0 || nb == 0 { return -1 }
    return dot / (na.squareRoot() * nb.squareRoot())
}

// S3-3 paraphrase eval: for each authored pair, rank the intended target among
// all targets + distractors. Prints ranks and counts only, never text.
func evaluate(path: String) {
    emit("MODE", "eval")
    guard let raw = FileManager.default.contents(atPath: path),
          let obj = try? JSONSerialization.jsonObject(with: raw) as? [String: Any],
          let items = obj["items"] as? [[String: String]],
          let distractors = obj["distractors"] as? [String],
          let model = NLEmbedding.sentenceEmbedding(for: .english) else {
        emit("EVAL_OK", "false")
        exit(6)
    }
    emit("EVAL_OK", "true")
    emit("MODEL_DIMENSION", "\(model.dimension)")
    emit("MODEL_REVISION", "\(model.revision)")

    let targets = items.map { $0["target"]! }
    let queries = items.map { $0["q"]! }
    var candidates: [String] = targets + distractors
    var candVecs: [[Double]] = []
    let tBuild = now()
    for c in candidates {
        guard let v = model.vector(for: c) else { emit("CAND_MISSING", "true"); exit(7) }
        candVecs.append(v)
    }
    emit("CANDIDATES", "\(candidates.count)")
    emit("INDEX_MS", "\(Int((now() - tBuild) * 1000))")

    var hits10 = 0, hits1 = 0
    var ranks: [Int] = []
    let tQuery = now()
    for (i, q) in queries.enumerated() {
        guard let qv = model.vector(for: q) else { continue }
        var scored: [(Int, Double)] = []
        for (j, cv) in candVecs.enumerated() { scored.append((j, cosine(qv, cv))) }
        scored.sort { $0.1 > $1.1 }
        let rank = (scored.firstIndex { $0.0 == i } ?? candidates.count) + 1
        ranks.append(rank)
        if rank <= 10 { hits10 += 1 }
        if rank == 1 { hits1 += 1 }
        emit("ITEM_RANK_\(i)", "\(rank)")
    }
    emit("QUERY_MS_TOTAL", "\(Int((now() - tQuery) * 1000))")
    let sorted = ranks.sorted()
    emit("RANKS", sorted.map { "\($0)" }.joined(separator: ","))
    emit("HIT_AT_1", "\(hits1)")
    emit("HIT_AT_10", "\(hits10)")
    emit("PROBES", "\(ranks.count)")
    if !sorted.isEmpty {
        emit("P50_RANK", "\(sorted[sorted.count / 2])")
        emit("MAX_RANK", "\(sorted.last!)")
    }
    candidates = []; candVecs = []
}

// ---------------------------------------------------------------- main

let args = Array(CommandLine.arguments.dropFirst())
emit("PROBE_PID", "\(getpid())")
let mode = args.first ?? "inspect"
switch mode {
case "inspect":
    inspect()
case "embed":
    var out: String? = nil
    var hold = 0.0
    if let i = args.firstIndex(of: "--vec-out"), i + 1 < args.count { out = args[i + 1] }
    if let i = args.firstIndex(of: "--hold"), i + 1 < args.count { hold = Double(args[i + 1]) ?? 0 }
    embed(vecOut: out, hold: hold)
case "control":
    control(port: Int(args.dropFirst().first ?? "8080") ?? 8080)
case "eval":
    guard args.count > 1 else { emit("ERROR", "eval needs a json path"); exit(2) }
    evaluate(path: args[1])
default:
    emit("ERROR", "unknown mode")
    exit(2)
}

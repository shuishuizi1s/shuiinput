import Foundation
import ShuiShuiLogic

struct JsonCorpusItem: Codable, Sendable {
    let id: Int
    let text: String
    let pinyin: String
    let mode: String
    let scenario: String
    let bucket: String
    let domain: String
    let keys: String
    let context: String?
}

struct JsonEvalRecord: Codable, Sendable {
    let id: Int
    let scenario: String
    let bucket: String
    let domain: String
    let mode: String
    let expected: String
    let keys: String
    let top1: String
    let top5: [String]
    let rank: Int // 0 = not in top 20
    let editDistance: Int
    let expectedLen: Int
    let elapsedMs: Double
}

struct ScenarioStats: Codable, Sendable {
    let scenario: String
    let count: Int
    let top1: Int
    let top3: Int
    let top5: Int
    let top10: Int
    let top20: Int
    let mrrSum: Double
    let charHits: Int
    let charTotal: Int
    let avgMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
}

struct JsonBenchSummary: Codable, Sendable {
    let label: String
    let corpusPath: String
    let total: Int
    let top1Pct: Double
    let top3Pct: Double
    let top5Pct: Double
    let top10Pct: Double
    let top20Pct: Double
    let mrr: Double
    let charAccPct: Double
    let avgMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
    let scenarios: [ScenarioStats]
}

private func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
    let m = a.count
    let n = b.count
    if m == 0 { return n }
    if n == 0 { return m }
    var prev = Array(0...n)
    var curr = Array(repeating: 0, count: n + 1)
    for i in 1...m {
        curr[0] = i
        let ca = a[i - 1]
        for j in 1...n {
            let cost = (ca == b[j - 1]) ? 0 : 1
            curr[j] = min(prev[j] + 1, min(curr[j - 1] + 1, prev[j - 1] + cost))
        }
        swap(&prev, &curr)
    }
    return prev[n]
}

private func parseStrength(_ raw: String) -> CorrectionStrength {
    switch raw.lowercased() {
    case "off": return .off
    case "conservative": return .conservative
    case "enhanced": return .enhanced
    default: return .standard
    }
}

private func parseDecodingProfile(_ raw: String) -> DecodingProfile {
    switch raw.lowercased() {
    case "sentence", "sentence_first", "recall": return .sentence
    default: return .daily
    }
}

func runJsonCorpusBenchmark(
    corpusPath: String,
    args: [String],
    mandarinFullURL: URL?,
    grammarURL: URL?
) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: corpusPath))
    let allItems = try JSONDecoder().decode([JsonCorpusItem].self, from: data)

    var sampleCount: Int? = nil
    var jobs = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
    var p26Strength: CorrectionStrength = .standard
    var t9Strength: CorrectionStrength = .off
    var decodingProfile: DecodingProfile = .daily
    var keystrokeMode = false
    var enableRerank = false
    var rerankerWeightsPath: String? = nil
    var exportFeaturesPath: String? = nil
    var scenarioFilter: String? = nil
    var dumpJsonPath: String? = nil
    var recordsPath: String? = nil
    var dumpMissesPath: String? = nil
    var label = "baseline"

    var i = 0
    while i < args.count {
        switch args[i] {
        case "--sample":
            if i + 1 < args.count { sampleCount = Int(args[i + 1]); i += 1 }
        case "--jobs":
            if i + 1 < args.count { jobs = max(1, Int(args[i + 1]) ?? jobs); i += 1 }
        case "--p26-strength":
            if i + 1 < args.count { p26Strength = parseStrength(args[i + 1]); i += 1 }
        case "--t9-strength":
            if i + 1 < args.count { t9Strength = parseStrength(args[i + 1]); i += 1 }
        case "--decoding-profile":
            if i + 1 < args.count { decodingProfile = parseDecodingProfile(args[i + 1]); i += 1 }
        case "--keystroke":
            keystrokeMode = true
        case "--rerank":
            enableRerank = true
        case "--reranker-weights":
            if i + 1 < args.count { rerankerWeightsPath = args[i + 1]; i += 1 }
        case "--export-rerank-features":
            if i + 1 < args.count { exportFeaturesPath = args[i + 1]; i += 1 }
        case "--scenario":
            if i + 1 < args.count { scenarioFilter = args[i + 1]; i += 1 }
        case "--dump-json":
            if i + 1 < args.count { dumpJsonPath = args[i + 1]; i += 1 }
        case "--dump-records":
            if i + 1 < args.count { recordsPath = args[i + 1]; i += 1 }
        case "--dump-misses":
            if i + 1 < args.count { dumpMissesPath = args[i + 1]; i += 1 }
        case "--label":
            if i + 1 < args.count { label = args[i + 1]; i += 1 }
        default:
            break
        }
        i += 1
    }
    if let weightsPath = rerankerWeightsPath {
        try OnDeviceCandidateReranker.shared.loadWeights(from: URL(fileURLWithPath: weightsPath))
    }

    var items = allItems
    if let filter = scenarioFilter {
        let allowed = Set(filter.split(separator: ",").map(String.init))
        items = items.filter { allowed.contains($0.scenario) }
    }
    if let sample = sampleCount, sample > 0, sample < items.count {
        // Deterministic stratified sampling by (scenario, bucket)
        var groups: [String: [JsonCorpusItem]] = [:]
        for item in items {
            groups["\(item.scenario)|\(item.bucket)", default: []].append(item)
        }
        let sortedKeys = groups.keys.sorted()
        let ratio = Double(sample) / Double(items.count)
        var sampled: [JsonCorpusItem] = []
        sampled.reserveCapacity(sample + sortedKeys.count)
        for key in sortedKeys {
            let g = groups[key]!.sorted { $0.id < $1.id }
            let take = max(1, Int((Double(g.count) * ratio).rounded()))
            let step = max(1, g.count / take)
            var taken = 0
            var idx = 0
            while idx < g.count && taken < take {
                sampled.append(g[idx])
                idx += step
                taken += 1
            }
        }
        items = sampled.sorted { $0.id < $1.id }
    }

    if mandarinFullURL != nil || grammarURL != nil {
        StandaloneChineseEngine.configureDesktopLexicon(
            mandarinURL: mandarinFullURL,
            grammarURL: grammarURL
        )
    }
    T9PinyinSession.prepareStandaloneResources()

    // A benchmark must never load the user's Mac learning database.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("shui-bench-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let totalStart = DispatchTime.now().uptimeNanoseconds
    var results = Array<JsonEvalRecord?>(repeating: nil, count: items.count)
    var exportedFeatureLines: [String] = []
    let resultsLock = NSLock()

    let chunkSize = max(1, (items.count + jobs - 1) / jobs)
    DispatchQueue.concurrentPerform(iterations: jobs) { workerIdx in
        let startIdx = workerIdx * chunkSize
        let endIdx = min(items.count, startIdx + chunkSize)
        guard startIdx < endIdx else { return }

        let suiteName = "com.shuishui.jsonbench.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        prefs.mixedEnglishInput = false
        prefs.pinyinCorrectionStrength = p26Strength
        prefs.decodingProfile = decodingProfile
        let store = UserDictionaryStore(databaseURL: scratch.appendingPathComponent("\(workerIdx).sqlite"))
        let engine = StandaloneChineseEngine(preferences: prefs, userDictionaryStore: store)
        let schemaID = p26Strength.pinyinSchema
        _ = engine.warmUpSchema(schemaID)

        var localResults: [(Int, JsonEvalRecord)] = []
        localResults.reserveCapacity(endIdx - startIdx)
        var localFeatureLines: [String] = []

        for idx in startIdx..<endIdx {
            let item = items[idx]
            let ctx = item.context ?? ""
            let t0 = DispatchTime.now().uptimeNanoseconds
            var candidates: [Candidate]
            let inputKind: OnDeviceCandidateReranker.InputKind
            if item.mode == "pinyin26" {
                inputKind = .pinyin26
                engine.setPrecedingContext(ctx)
                let state: CompositionState
                if keystrokeMode {
                    engine.clearComposition()
                    var lastState = CompositionState.empty
                    for byte in item.keys.utf8 {
                        lastState = engine.processASCII(UInt32(byte))
                    }
                    state = lastState
                } else {
                    state = engine.replaceComposition(with: item.keys)
                }
                candidates = state.candidates
            } else {
                inputKind = .t9
                let session = T9PinyinSession()
                for ch in item.keys {
                    if ch == "'" { session.appendSegmentSeparator() }
                    else { session.appendDigit(ch) }
                }
                var (cands, _) = session.decodeStandaloneCandidates(
                    precedingContext: ctx,
                    enableEmoji: false,
                    traditionalChinese: false,
                    decodingProfile: decodingProfile
                )
                cands = session.mergingLocalAbbreviationCandidates(
                    into: cands,
                    precedingContext: ctx,
                    decodingProfile: decodingProfile
                )
                if !cands.contains(where: \.isT9Abbreviation) {
                    cands = session.mergingMixedAbbreviationCandidates(
                        into: cands,
                        precedingContext: ctx,
                        decodingProfile: decodingProfile
                    )
                }
                cands = session.mergingShortInitialCandidates(
                    into: cands,
                    precedingContext: ctx,
                    decodingProfile: decodingProfile
                )
                if t9Strength != .off {
                    cands = session.mergingTypoCorrectionCandidates(
                        into: cands,
                        strength: t9Strength,
                        precedingContext: ctx
                    )
                }
                candidates = cands
            }

            if exportFeaturesPath != nil, candidates.count >= 2, let first = candidates.first, first.text.count >= 2 {
                let targetLen = first.text.count
                let topSlice = Array(candidates.prefix(6))
                if topSlice.contains(where: { $0.text == item.text }) {
                    var featRows: [[String: Any]] = []
                    for (rIdx, c) in topSlice.enumerated() {
                        guard c.text.count >= 2, abs(c.text.count - targetLen) <= 1 else { continue }
                        let meta = OnDeviceCandidateReranker.CandidateMetadata(
                            dagRank: rIdx,
                            isTypoCorrection: c.isT9TypoCorrection,
                            isAbbreviation: c.isT9Abbreviation
                        )
                        if let fv = OnDeviceCandidateReranker.shared.extractFeatures(
                            text: c.text,
                            context: ctx,
                            inputKind: inputKind,
                            expectedLength: targetLen,
                            meta: meta
                        ) {
                            featRows.append([
                                "rank": rIdx,
                                "is_pos": c.text == item.text ? 1 : 0,
                                "f": fv.values
                            ])
                        }
                    }
                    if featRows.count >= 2,
                       let jsonObj = try? JSONSerialization.data(withJSONObject: [
                           "id": item.id,
                           "mode": item.mode,
                           "scenario": item.scenario,
                           "rows": featRows
                       ]),
                       let line = String(data: jsonObj, encoding: .utf8) {
                        localFeatureLines.append(line)
                    }
                }
            }

            if enableRerank {
                candidates = OnDeviceCandidateReranker.shared.rerank(
                    candidates,
                    context: ctx,
                    inputKind: inputKind
                )
            }
            let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6
            let top1 = candidates.first?.text ?? ""
            let top5 = Array(candidates.prefix(5).map(\.text))
            let rank = candidates.prefix(20).firstIndex(where: { $0.text == item.text }).map { $0 + 1 } ?? 0
            let expectedChars = Array(item.text)
            let top1Chars = Array(top1)
            let ed = min(expectedChars.count, levenshtein(expectedChars, top1Chars))

            localResults.append((idx, JsonEvalRecord(
                id: item.id,
                scenario: item.scenario,
                bucket: item.bucket,
                domain: item.domain,
                mode: item.mode,
                expected: item.text,
                keys: item.keys,
                top1: top1,
                top5: top5,
                rank: rank,
                editDistance: ed,
                expectedLen: expectedChars.count,
                elapsedMs: elapsedMs
            )))
        }

        resultsLock.lock()
        for (idx, rec) in localResults {
            results[idx] = rec
        }
        if !localFeatureLines.isEmpty {
            exportedFeatureLines.append(contentsOf: localFeatureLines)
        }
        resultsLock.unlock()
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
    }

    if let exportFeaturesPath {
        try exportedFeatureLines.joined(separator: "\n").write(toFile: exportFeaturesPath, atomically: true, encoding: .utf8)
        print("Exported \(exportedFeatureLines.count) feature groups to \(exportFeaturesPath)")
    }

    let wallSec = Double(DispatchTime.now().uptimeNanoseconds - totalStart) / 1e9
    let records = results.compactMap { $0 }
    if let recordsPath {
        try JSONEncoder().encode(records).write(to: URL(fileURLWithPath: recordsPath), options: .atomic)
    }

    func computeStats(name: String, subset: [JsonEvalRecord]) -> ScenarioStats {
        let n = subset.count
        var t1 = 0, t3 = 0, t5 = 0, t10 = 0, t20 = 0
        var mrr = 0.0
        var cHits = 0, cTot = 0
        var times: [Double] = []
        times.reserveCapacity(n)
        for r in subset {
            if r.rank == 1 { t1 += 1 }
            if r.rank > 0 && r.rank <= 3 { t3 += 1 }
            if r.rank > 0 && r.rank <= 5 { t5 += 1 }
            if r.rank > 0 && r.rank <= 10 { t10 += 1 }
            if r.rank > 0 && r.rank <= 20 { t20 += 1 }
            if r.rank > 0 { mrr += 1.0 / Double(r.rank) }
            cHits += max(0, r.expectedLen - r.editDistance)
            cTot += r.expectedLen
            times.append(r.elapsedMs)
        }
        times.sort()
        let avg = times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count)
        let p50 = times.isEmpty ? 0 : times[times.count / 2]
        let p95 = times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * 0.95))]
        let p99 = times.isEmpty ? 0 : times[min(times.count - 1, Int(Double(times.count) * 0.99))]
        return ScenarioStats(
            scenario: name,
            count: n,
            top1: t1,
            top3: t3,
            top5: t5,
            top10: t10,
            top20: t20,
            mrrSum: mrr,
            charHits: cHits,
            charTotal: cTot,
            avgMs: avg,
            p50Ms: p50,
            p95Ms: p95,
            p99Ms: p99
        )
    }

    let scenarioOrder = [
        "p26_std", "p26_jianpin", "p26_initials", "p26_typo", "p26_omit", "p26_mixed",
        "t9_std", "t9_jianpin", "t9_noisy"
    ]
    let presentScenarios = Set(records.map(\.scenario))
    let orderedScenarios = scenarioOrder.filter { presentScenarios.contains($0) }
        + presentScenarios.filter { !scenarioOrder.contains($0) }.sorted()

    let overall = computeStats(name: "OVERALL", subset: records)
    let perScenario = orderedScenarios.map { sc in
        computeStats(name: sc, subset: records.filter { $0.scenario == sc })
    }

    func pct(_ a: Int, _ b: Int) -> Double { b > 0 ? Double(a) * 100.0 / Double(b) : 0.0 }

    print("=== 睡睡输入法 JSON 评测 [\(label)] ===")
    print(String(format: "样本: %d | p26=%@ | t9=%@ | gram=%@ | jobs=%d | wall=%.2fs",
                 records.count, p26Strength.rawValue, t9Strength.rawValue,
                 grammarURL != nil ? "ON" : "OFF", jobs, wallSec))
    print(String(format: "综合: Top-1 %.2f%% (%d/%d) | Top-3 %.2f%% | Top-5 %.2f%% | Top-20 %.2f%% | MRR %.4f | 字级 %.2f%% | avg %.2fms P95 %.2fms P99 %.2fms",
                 pct(overall.top1, overall.count), overall.top1, overall.count,
                 pct(overall.top3, overall.count), pct(overall.top5, overall.count),
                 pct(overall.top20, overall.count),
                 overall.count > 0 ? overall.mrrSum / Double(overall.count) : 0,
                 pct(overall.charHits, overall.charTotal),
                 overall.avgMs, overall.p95Ms, overall.p99Ms))
    print("")
    print("| 场景 | 句数 | Top-1 | Top-3 | Top-5 | 字级 | Avg ms | P95 ms |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for s in perScenario {
        print(String(format: "| %@ | %d | %.2f%% | %.2f%% | %.2f%% | %.2f%% | %.2f | %.2f |",
                     s.scenario, s.count,
                     pct(s.top1, s.count), pct(s.top3, s.count), pct(s.top5, s.count),
                     pct(s.charHits, s.charTotal), s.avgMs, s.p95Ms))
    }

    let summary = JsonBenchSummary(
        label: label,
        corpusPath: corpusPath,
        total: overall.count,
        top1Pct: pct(overall.top1, overall.count),
        top3Pct: pct(overall.top3, overall.count),
        top5Pct: pct(overall.top5, overall.count),
        top10Pct: pct(overall.top10, overall.count),
        top20Pct: pct(overall.top20, overall.count),
        mrr: overall.count > 0 ? overall.mrrSum / Double(overall.count) : 0,
        charAccPct: pct(overall.charHits, overall.charTotal),
        avgMs: overall.avgMs,
        p50Ms: overall.p50Ms,
        p95Ms: overall.p95Ms,
        p99Ms: overall.p99Ms,
        scenarios: perScenario
    )

    if let dumpJsonPath {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let outData = try encoder.encode(summary)
        try outData.write(to: URL(fileURLWithPath: dumpJsonPath))
    }

    if let dumpMissesPath {
        var lines = ["id,scenario,bucket,domain,rank,expected,top1,keys,top5"]
        for r in records where r.rank != 1 {
            let t5 = r.top5.joined(separator: " | ").replacingOccurrences(of: ",", with: " ")
            lines.append("\(r.id),\(r.scenario),\(r.bucket),\(r.domain),\(r.rank),\(r.expected),\(r.top1),\(r.keys),\(t5)")
        }
        try lines.joined(separator: "\n").write(toFile: dumpMissesPath, atomically: true, encoding: .utf8)
    }
}

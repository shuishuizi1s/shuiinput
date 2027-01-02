import Darwin
import Foundation
import ShuiShuiLogic

struct LatencyStats: Codable, Sendable {
    let samples: Int
    let avgMs: Double
    let p50Ms: Double
    let p95Ms: Double
    let p99Ms: Double
    let maxMs: Double
    let under10MsPct: Double
    let under16MsPct: Double
}

struct PerfScenarioStats: Codable, Sendable {
    let scenario: String
    let sentences: Int
    let keystrokes: Int
    let keystroke: LatencyStats
    let sentence: LatencyStats
}

struct PerfBenchSummary: Codable, Sendable {
    let label: String
    let corpusPath: String
    let sentences: Int
    let keystrokes: Int
    let initMs: Double
    let currentRssMB: Double
    let peakRssMB: Double
    let overallKeystroke: LatencyStats
    let overallSentence: LatencyStats
    let scenarios: [PerfScenarioStats]
}

private func currentRSSMB() -> Double {
    var info = mach_task_basic_info()
    var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
            task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &count)
        }
    }
    guard kr == KERN_SUCCESS else { return 0 }
    return Double(info.resident_size) / (1024.0 * 1024.0)
}

private func peakRSSMB() -> Double {
    var usage = rusage()
    guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
    // On macOS, ru_maxrss is in bytes.
    return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
}

private func computeLatencyStats(_ raw: [Double]) -> LatencyStats {
    guard !raw.isEmpty else {
        return LatencyStats(
            samples: 0, avgMs: 0, p50Ms: 0, p95Ms: 0, p99Ms: 0, maxMs: 0,
            under10MsPct: 100, under16MsPct: 100
        )
    }
    let sorted = raw.sorted()
    let n = sorted.count
    let avg = sorted.reduce(0, +) / Double(n)
    let p50 = sorted[n / 2]
    let p95 = sorted[min(n - 1, Int(Double(n) * 0.95))]
    let p99 = sorted[min(n - 1, Int(Double(n) * 0.99))]
    let mx = sorted.last ?? 0
    let u10 = sorted.filter { $0 <= 10.0 }.count
    let u16 = sorted.filter { $0 <= 16.0 }.count
    return LatencyStats(
        samples: n,
        avgMs: avg,
        p50Ms: p50,
        p95Ms: p95,
        p99Ms: p99,
        maxMs: mx,
        under10MsPct: Double(u10) * 100.0 / Double(n),
        under16MsPct: Double(u16) * 100.0 / Double(n)
    )
}

private func parsePerfStrength(_ raw: String) -> CorrectionStrength {
    switch raw.lowercased() {
    case "off": return .off
    case "conservative": return .conservative
    case "enhanced": return .enhanced
    default: return .standard
    }
}

func runPerfBenchmark(
    corpusPath: String,
    args: [String],
    mandarinFullURL: URL?,
    grammarURL: URL?
) throws {
    let data = try Data(contentsOf: URL(fileURLWithPath: corpusPath))
    let allItems = try JSONDecoder().decode([JsonCorpusItem].self, from: data)

    var perScenarioLimit = 50
    var p26Strength: CorrectionStrength = .standard
    var t9Strength: CorrectionStrength = .standard
    var scenarioFilter: String? = nil
    var dumpJsonPath: String? = nil
    var label = "perf"

    var i = 0
    while i < args.count {
        switch args[i] {
        case "--per-scenario":
            if i + 1 < args.count { perScenarioLimit = max(1, Int(args[i + 1]) ?? perScenarioLimit); i += 1 }
        case "--p26-strength":
            if i + 1 < args.count { p26Strength = parsePerfStrength(args[i + 1]); i += 1 }
        case "--t9-strength":
            if i + 1 < args.count { t9Strength = parsePerfStrength(args[i + 1]); i += 1 }
        case "--scenario":
            if i + 1 < args.count { scenarioFilter = args[i + 1]; i += 1 }
        case "--dump-json":
            if i + 1 < args.count { dumpJsonPath = args[i + 1]; i += 1 }
        case "--label":
            if i + 1 < args.count { label = args[i + 1]; i += 1 }
        default:
            break
        }
        i += 1
    }

    var filtered = allItems
    if let filter = scenarioFilter {
        let allowed = Set(filter.split(separator: ",").map(String.init))
        filtered = filtered.filter { allowed.contains($0.scenario) }
    }

    let scenarioOrder = [
        "p26_std", "p26_jianpin", "p26_initials", "p26_typo", "p26_omit", "p26_mixed",
        "t9_std", "t9_jianpin", "t9_noisy"
    ]
    let presentScenarios = Set(filtered.map(\.scenario))
    let orderedScenarios = scenarioOrder.filter { presentScenarios.contains($0) }
        + presentScenarios.filter { !scenarioOrder.contains($0) }.sorted()

    // Measure cold start: lexicon + grammar + engine warmup + first query.
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("shui-perf-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }

    let suiteName = "com.shuishui.perfbench.\(UUID().uuidString)"
    defer { UserDefaults.standard.removePersistentDomain(forName: suiteName) }

    let tInit0 = DispatchTime.now().uptimeNanoseconds
    if mandarinFullURL != nil || grammarURL != nil {
        StandaloneChineseEngine.configureDesktopLexicon(
            mandarinURL: mandarinFullURL,
            grammarURL: grammarURL
        )
    }
    T9PinyinSession.prepareStandaloneResources()
    let prefs = PreferencesStore(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
    prefs.enableEmojiCandidates = false
    prefs.traditionalChinese = false
    prefs.mixedEnglishInput = false
    prefs.pinyinCorrectionStrength = p26Strength
    let store = UserDictionaryStore(databaseURL: scratch.appendingPathComponent("perf.sqlite"))
    let engine = StandaloneChineseEngine(preferences: prefs, userDictionaryStore: store)
    _ = engine.warmUpSchema(p26Strength.pinyinSchema)
    _ = engine.replaceComposition(with: "nihao")
    let initMs = Double(DispatchTime.now().uptimeNanoseconds - tInit0) / 1e6

    // Single-threaded, contention-free keystroke & sentence latency measurement.
    let benchStart = DispatchTime.now().uptimeNanoseconds
    var perScenarioStats: [PerfScenarioStats] = []
    var allKeyLats: [Double] = []
    var allSentLats: [Double] = []
    var totalSentences = 0

    for sc in orderedScenarios {
        let subset = Array(filtered.filter { $0.scenario == sc }.prefix(perScenarioLimit))
        guard !subset.isEmpty else { continue }
        var keyLats: [Double] = []
        var sentLats: [Double] = []
        sentLats.reserveCapacity(subset.count)

        for item in subset {
            let ctx = item.context ?? ""
            if item.mode == "pinyin26" {
                engine.setPrecedingContext(ctx)

                // 1. Full-sentence decode latency
                let s0 = DispatchTime.now().uptimeNanoseconds
                _ = engine.replaceComposition(with: item.keys)
                sentLats.append(Double(DispatchTime.now().uptimeNanoseconds - s0) / 1e6)

                // 2. Real per-keystroke incremental latency
                engine.clearComposition()
                for byte in item.keys.utf8 {
                    let k0 = DispatchTime.now().uptimeNanoseconds
                    _ = engine.processASCII(UInt32(byte))
                    keyLats.append(Double(DispatchTime.now().uptimeNanoseconds - k0) / 1e6)
                }
            } else {
                // 1. Full-sentence T9 decode latency
                let s0 = DispatchTime.now().uptimeNanoseconds
                let fullSession = T9PinyinSession()
                for ch in item.keys {
                    if ch == "'" { fullSession.appendSegmentSeparator() }
                    else { fullSession.appendDigit(ch) }
                }
                var (cands, _) = fullSession.decodeStandaloneCandidates(
                    precedingContext: ctx, enableEmoji: false, traditionalChinese: false
                )
                cands = fullSession.mergingLocalAbbreviationCandidates(into: cands, precedingContext: ctx)
                if !cands.contains(where: \.isT9Abbreviation) {
                    cands = fullSession.mergingMixedAbbreviationCandidates(into: cands, precedingContext: ctx)
                }
                cands = fullSession.mergingShortInitialCandidates(into: cands, precedingContext: ctx)
                if t9Strength != .off {
                    _ = fullSession.mergingTypoCorrectionCandidates(
                        into: cands, strength: t9Strength, precedingContext: ctx
                    )
                }
                sentLats.append(Double(DispatchTime.now().uptimeNanoseconds - s0) / 1e6)

                // 2. Real per-keystroke T9 incremental latency
                let stepSession = T9PinyinSession()
                for ch in item.keys {
                    let k0 = DispatchTime.now().uptimeNanoseconds
                    if ch == "'" { stepSession.appendSegmentSeparator() }
                    else { stepSession.appendDigit(ch) }
                    var (kc, _) = stepSession.decodeStandaloneCandidates(
                        precedingContext: ctx, enableEmoji: false, traditionalChinese: false
                    )
                    kc = stepSession.mergingLocalAbbreviationCandidates(into: kc, precedingContext: ctx)
                    if !kc.contains(where: \.isT9Abbreviation) {
                        kc = stepSession.mergingMixedAbbreviationCandidates(into: kc, precedingContext: ctx)
                    }
                    kc = stepSession.mergingShortInitialCandidates(into: kc, precedingContext: ctx)
                    if t9Strength != .off {
                        _ = stepSession.mergingTypoCorrectionCandidates(
                            into: kc, strength: t9Strength, precedingContext: ctx
                        )
                    }
                    keyLats.append(Double(DispatchTime.now().uptimeNanoseconds - k0) / 1e6)
                }
            }
        }

        totalSentences += subset.count
        allKeyLats.append(contentsOf: keyLats)
        allSentLats.append(contentsOf: sentLats)
        perScenarioStats.append(PerfScenarioStats(
            scenario: sc,
            sentences: subset.count,
            keystrokes: keyLats.count,
            keystroke: computeLatencyStats(keyLats),
            sentence: computeLatencyStats(sentLats)
        ))
    }

    let wallSec = Double(DispatchTime.now().uptimeNanoseconds - benchStart) / 1e9
    let curRSS = currentRSSMB()
    let pkRSS = peakRSSMB()
    let overallKey = computeLatencyStats(allKeyLats)
    let overallSent = computeLatencyStats(allSentLats)

    print("=== 睡睡输入法单线程响应与性能基准 [\(label)] ===")
    print(String(format: "样本: %d句 / %d次真实按键 | p26=%@ | t9=%@ | gram=%@ | 耗时=%.2fs",
                 totalSentences, allKeyLats.count, p26Strength.rawValue, t9Strength.rawValue,
                 grammarURL != nil ? "ON" : "OFF", wallSec))
    print(String(format: "冷启动: %.1f ms | 内存: 当前 %.1f MB / 峰值 %.1f MB",
                 initMs, curRSS, pkRSS))
    print(String(format: "逐键响应: Avg %.2fms | P50 %.2fms | P95 %.2fms | P99 %.2fms | Max %.2fms | ≤10ms %.1f%% | ≤16ms %.1f%%",
                 overallKey.avgMs, overallKey.p50Ms, overallKey.p95Ms, overallKey.p99Ms, overallKey.maxMs,
                 overallKey.under10MsPct, overallKey.under16MsPct))
    print(String(format: "整句解码: Avg %.2fms | P50 %.2fms | P95 %.2fms | P99 %.2fms | Max %.2fms",
                 overallSent.avgMs, overallSent.p50Ms, overallSent.p95Ms, overallSent.p99Ms, overallSent.maxMs))
    print("")
    print("| 场景 | 按键数 | 逐键 Avg | 逐键 P50 | 逐键 P95 | 逐键 P99 | ≤10ms | 整句 Avg |")
    print("|---|---:|---:|---:|---:|---:|---:|---:|")
    for s in perScenarioStats {
        print(String(format: "| %@ | %d | %.2f | %.2f | %.2f | %.2f | %.1f%% | %.2f |",
                     s.scenario, s.keystrokes,
                     s.keystroke.avgMs, s.keystroke.p50Ms, s.keystroke.p95Ms, s.keystroke.p99Ms,
                     s.keystroke.under10MsPct, s.sentence.avgMs))
    }

    if let dumpJsonPath {
        let summary = PerfBenchSummary(
            label: label,
            corpusPath: corpusPath,
            sentences: totalSentences,
            keystrokes: allKeyLats.count,
            initMs: initMs,
            currentRssMB: curRSS,
            peakRssMB: pkRSS,
            overallKeystroke: overallKey,
            overallSentence: overallSent,
            scenarios: perScenarioStats
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(summary).write(to: URL(fileURLWithPath: dumpJsonPath))
    }
}

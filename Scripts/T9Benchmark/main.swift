import Foundation
import ShuiShuiLogic

struct BenchmarkCase {
    let category: String
    let expected: String
    let pinyin: String
    let digits: String
    let context: String
    let isAbbreviation: Bool
}

struct CaseResult {
    let item: BenchmarkCase
    let finalTop1: String
    let finalTop5: [String]
    let expectedRank: Int? // 1-based, nil if not in returned candidates
    let elapsedMs: Double
    var keyLatenciesMs: [Double] = []

    var hit1: Bool { expectedRank == 1 }
    var hit3: Bool { (expectedRank ?? Int.max) <= 3 }
    var hit5: Bool { (expectedRank ?? Int.max) <= 5 }

    var charHits: Int {
        let a = Array(item.expected)
        let b = Array(finalTop1)
        let n = min(a.count, b.count)
        var matched = 0
        for idx in 0..<n where a[idx] == b[idx] { matched += 1 }
        return matched
    }
    var charTotal: Int { item.expected.count }
}

func loadCases(from url: URL) throws -> [BenchmarkCase] {
    let content = try String(contentsOf: url, encoding: .utf8)
    var cases: [BenchmarkCase] = []
    for rawLine in content.split(whereSeparator: \.isNewline) {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") { continue }
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 3 else { continue }
        let category = fields[0].trimmingCharacters(in: .whitespaces)
        let expected = fields[1].trimmingCharacters(in: .whitespaces)
        let pinyinOrDigits = fields[2].trimmingCharacters(in: .whitespaces)
        let context = fields.count >= 4 ? fields[3].trimmingCharacters(in: .whitespaces) : ""
        let isDigitsOnly = !pinyinOrDigits.isEmpty && pinyinOrDigits.allSatisfy { ("2"..."9").contains($0) || $0 == "'" }
        let digits = isDigitsOnly ? pinyinOrDigits : T9PinyinSession.digits(for: pinyinOrDigits)
        guard !expected.isEmpty, !digits.isEmpty else { continue }
        let isAbbrev = category.contains("简拼") || category.lowercased().contains("abbrev")
        cases.append(BenchmarkCase(
            category: category,
            expected: expected,
            pinyin: pinyinOrDigits,
            digits: digits,
            context: context,
            isAbbreviation: isAbbrev
        ))
    }
    return cases
}

func evaluateStandaloneCase(
    _ item: BenchmarkCase,
    standaloneEngine: StandaloneChineseEngine,
    pinyin: Bool,
    measureKeystrokeLatency: Bool = false
) -> CaseResult {
    if pinyin {
        let code = item.pinyin.replacingOccurrences(of: " ", with: "")
        standaloneEngine.setPrecedingContext(item.context)
        var keyLatencies: [Double] = []
        let state: CompositionState
        let start = DispatchTime.now().uptimeNanoseconds
        if measureKeystrokeLatency {
            standaloneEngine.clearComposition()
            var lastState = CompositionState.empty
            keyLatencies.reserveCapacity(code.utf8.count)
            for byte in code.utf8 {
                let kStart = DispatchTime.now().uptimeNanoseconds
                lastState = standaloneEngine.processASCII(UInt32(byte))
                keyLatencies.append(Double(DispatchTime.now().uptimeNanoseconds - kStart) / 1e6)
            }
            state = lastState
        } else {
            state = standaloneEngine.replaceComposition(with: code)
        }
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        let cands = state.candidates
        return CaseResult(
            item: item,
            finalTop1: cands.first?.text ?? "(空)",
            finalTop5: Array(cands.prefix(5).map(\.text)),
            expectedRank: cands.firstIndex(where: { $0.text == item.expected }).map { $0 + 1 },
            elapsedMs: elapsedMs,
            keyLatenciesMs: keyLatencies
        )
    }

    let start = DispatchTime.now().uptimeNanoseconds
    let session = T9PinyinSession()
    for ch in item.digits {
        if ch == "'" { session.appendSegmentSeparator() }
        else { session.appendDigit(ch) }
    }
    var (candidates, _) = session.decodeStandaloneCandidates(
        precedingContext: item.context,
        enableEmoji: false,
        traditionalChinese: false
    )
    candidates = session.mergingLocalAbbreviationCandidates(into: candidates, precedingContext: item.context)
    if !candidates.contains(where: \.isT9Abbreviation) {
        candidates = session.mergingMixedAbbreviationCandidates(into: candidates, precedingContext: item.context)
    }
    candidates = session.mergingShortInitialCandidates(into: candidates, precedingContext: item.context)
    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    return CaseResult(
        item: item,
        finalTop1: candidates.first?.text ?? "(空)",
        finalTop5: Array(candidates.prefix(5).map(\.text)),
        expectedRank: candidates.firstIndex(where: { $0.text == item.expected }).map { $0 + 1 },
        elapsedMs: elapsedMs
    )
}

func formatPct(_ count: Int, _ total: Int) -> String {
    guard total > 0 else { return "0.0%" }
    return String(format: "%.1f%% (%d/%d)", Double(count) * 100.0 / Double(total), count, total)
}

func main() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // T9Benchmark
        .deletingLastPathComponent() // Scripts
        .deletingLastPathComponent() // repo root

    var corpusURL = repoRoot.appendingPathComponent("Scripts/T9Benchmark/corpus_default.tsv")
    var jsonCorpusPath: String? = nil
    var showAllMisses = true
    var categoryFilter: String? = nil
    var mandarinFullURL: URL? = nil
    var grammarURL: URL? = nil

    let pinyin = args.contains("--pinyin")
    let desktopWanxiang = args.contains("--desktop-wanxiang")
    let measureKeystrokes = args.contains("--keystroke-latency")
    if desktopWanxiang {
        mandarinFullURL = repoRoot.appendingPathComponent("Resources/Mandarin_full.t9")
        grammarURL = repoRoot.appendingPathComponent("Resources/RimeData/wanxiang-lts-zh-hans.gram")
    }
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--json-corpus":
            if i + 1 < args.count {
                jsonCorpusPath = args[i + 1]
                i += 1
            }
        case "--corpus":
            if i + 1 < args.count {
                corpusURL = URL(fileURLWithPath: args[i + 1])
                i += 1
            }
        case "--mandarin-full":
            if i + 1 < args.count {
                mandarinFullURL = URL(fileURLWithPath: args[i + 1])
                i += 1
            }
        case "--grammar":
            if i + 1 < args.count {
                grammarURL = URL(fileURLWithPath: args[i + 1])
                i += 1
            }
        case "--no-grammar":
            grammarURL = nil
        case "--category":
            if i + 1 < args.count {
                categoryFilter = args[i + 1]
                i += 1
            }
        case "--summary-only":
            showAllMisses = false
        default:
            break
        }
        i += 1
    }

    if let jsonCorpusPath {
        if args.contains("--perf-bench") {
            try runPerfBenchmark(
                corpusPath: jsonCorpusPath,
                args: args,
                mandarinFullURL: mandarinFullURL,
                grammarURL: grammarURL
            )
        } else {
            try runJsonCorpusBenchmark(
                corpusPath: jsonCorpusPath,
                args: args,
                mandarinFullURL: mandarinFullURL,
                grammarURL: grammarURL
            )
        }
        return
    }

    var cases = try loadCases(from: corpusURL)
    if pinyin { cases.removeAll { $0.isAbbreviation } }
    if let filter = categoryFilter {
        cases = cases.filter { $0.category.contains(filter) }
    }
    guard !cases.isEmpty else {
        fputs("No benchmark cases loaded from \(corpusURL.path)\n", stderr)
        exit(1)
    }

    if mandarinFullURL != nil || grammarURL != nil {
        StandaloneChineseEngine.configureDesktopLexicon(
            mandarinURL: mandarinFullURL,
            grammarURL: grammarURL
        )
    }
    T9PinyinSession.prepareStandaloneResources()
    let prefs = PreferencesStore(defaults: UserDefaults(suiteName: "com.shuishui.bench.\(UUID().uuidString)") ?? .standard)
    prefs.enableEmojiCandidates = false
    prefs.traditionalChinese = false
    let standaloneEngine = StandaloneChineseEngine(preferences: prefs)
    _ = standaloneEngine.warmUpSchema("shuishui_pinyin")

    var results: [CaseResult] = []
    results.reserveCapacity(cases.count)
    for item in cases {
        results.append(evaluateStandaloneCase(
            item,
            standaloneEngine: standaloneEngine,
            pinyin: pinyin,
            measureKeystrokeLatency: measureKeystrokes
        ))
    }

    let total = results.count
    let hit1 = results.filter(\.hit1).count
    let hit3 = results.filter(\.hit3).count
    let hit5 = results.filter(\.hit5).count
    let charHits = results.map(\.charHits).reduce(0, +)
    let charTotal = results.map(\.charTotal).reduce(0, +)
    let avgMs = results.map(\.elapsedMs).reduce(0, +) / Double(total)
    let maxMs = results.map(\.elapsedMs).max() ?? 0
    let sortedElapsed = results.map(\.elapsedMs).sorted()
    let p99SentenceMs = sortedElapsed[min(sortedElapsed.count - 1, Int(Double(sortedElapsed.count) * 0.99))]

    let modeLabel = (desktopWanxiang ? "桌面万象 " : "独立引擎 ") + (pinyin ? "全拼" : "T9")
    print("=== 睡睡输入法 \(modeLabel) 离线准确率基准 ===")
    print("语料文件: \(corpusURL.lastPathComponent) | 样本数: \(total)")
    print("总计:")
    print("  睡睡最终  Top-1 : \(formatPct(hit1, total))")
    print("  睡睡最终  Top-3 : \(formatPct(hit3, total))")
    print("  睡睡最终  Top-5 : \(formatPct(hit5, total))")
    print("  字级准确率      : \(formatPct(charHits, charTotal))")
    print(String(format: "  平均耗时        : %.2f ms/句 (P99 %.2f ms, 最大 %.2f ms)", avgMs, p99SentenceMs, maxMs))
    let allKeyLatencies = results.flatMap(\.keyLatenciesMs).sorted()
    if !allKeyLatencies.isEmpty {
        let keyAvg = allKeyLatencies.reduce(0, +) / Double(allKeyLatencies.count)
        let keyP50 = allKeyLatencies[allKeyLatencies.count / 2]
        let keyP95 = allKeyLatencies[min(allKeyLatencies.count - 1, Int(Double(allKeyLatencies.count) * 0.95))]
        let keyP99 = allKeyLatencies[min(allKeyLatencies.count - 1, Int(Double(allKeyLatencies.count) * 0.99))]
        let keyMax = allKeyLatencies.last ?? 0
        print(String(format: "  单键延迟(%d键)  : avg %.2f ms | P50 %.2f ms | P95 %.2f ms | P99 %.2f ms | max %.2f ms",
                     allKeyLatencies.count, keyAvg, keyP50, keyP95, keyP99, keyMax))
    }
    print("")

    var seenCats: [String] = []
    for r in results where !seenCats.contains(r.item.category) {
        seenCats.append(r.item.category)
    }

    print("分维度统计:")
    for cat in seenCats {
        let sub = results.filter { $0.item.category == cat }
        let n = sub.count
        let h1 = sub.filter(\.hit1).count
        let h3 = sub.filter(\.hit3).count
        let h5 = sub.filter(\.hit5).count
        print("  [\(cat)] @1 \(formatPct(h1, n)) | @3 \(formatPct(h3, n)) | @5 \(formatPct(h5, n))")
    }

    let misses = results.filter { !$0.hit1 }
    print("\n未命中 Top-1 共 \(misses.count) 条:")
    if showAllMisses {
        for cat in seenCats {
            let catMisses = misses.filter { $0.item.category == cat }
            guard !catMisses.isEmpty else { continue }
            print("\n--- [\(cat)] 未命中 \(catMisses.count) 条 ---")
            for m in catMisses {
                let rankDesc = m.expectedRank.map { "第\($0)位" } ?? "不在前20"
                let top3 = m.finalTop5.prefix(3).joined(separator: " / ")
                print("  期望: \(m.item.expected) (\(m.item.pinyin)) -> 实际首选: \(m.finalTop1) [期望排:\(rankDesc)] | Top3: \(top3)")
            }
        }
    }
}

try main()

import Foundation
import ShuiShuiLogic
import ShuiShuiRimeEngine
import ShuiShuiRimeObjC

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
    let rimeTop1: String
    let finalTop1: String
    let finalTop5: [String]
    let expectedRank: Int? // 1-based, nil if not in returned candidates
    let elapsedMs: Double
    var pool: [Candidate] = []

    var rimeHit1: Bool { rimeTop1 == item.expected }
    var hit1: Bool { expectedRank == 1 }
    var hit3: Bool { (expectedRank ?? Int.max) <= 3 }
    var hit5: Bool { (expectedRank ?? Int.max) <= 5 }
}

func copyDirectory(from src: URL, to dst: URL) throws {
    let fm = FileManager.default
    let resolvedSrc = src.standardizedFileURL.resolvingSymlinksInPath()
    let srcPrefix = resolvedSrc.path.hasSuffix("/") ? resolvedSrc.path : resolvedSrc.path + "/"
    try fm.createDirectory(at: dst, withIntermediateDirectories: true)
    guard let enumerator = fm.enumerator(at: resolvedSrc, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
    for case let fileURL as URL in enumerator {
        let resolvedFile = fileURL.standardizedFileURL.resolvingSymlinksInPath()
        guard resolvedFile.path.hasPrefix(srcPrefix) else { continue }
        let relPath = String(resolvedFile.path.dropFirst(srcPrefix.count))
        guard !relPath.isEmpty else { continue }
        let destURL = dst.appendingPathComponent(relPath)
        let isDir = (try? resolvedFile.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        if isDir {
            try fm.createDirectory(at: destURL, withIntermediateDirectories: true)
        } else {
            try fm.createDirectory(at: destURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destURL.path) {
                try fm.removeItem(at: destURL)
            }
            try fm.copyItem(at: resolvedFile, to: destURL)
        }
    }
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

func evaluateCase(_ item: BenchmarkCase, bridge: SSRimeBridge, pinyin: Bool) -> CaseResult {
    let start = DispatchTime.now().uptimeNanoseconds

    let session = T9PinyinSession()
    for ch in item.digits {
        if ch == "'" { session.appendSegmentSeparator() }
        else { session.appendDigit(ch) }
    }

    bridge.clearComposition()
    if pinyin {
        let code = item.pinyin.replacingOccurrences(of: " ", with: "")
        var last: SSRimeSnapshotObjC?
        for byte in code.utf8 { last = bridge.processKeyCode(Int32(byte), mask: 0, candidateLimit: 20) }
        let native = last?.candidates.map { Candidate(index: Int($0.index), text: $0.text, comment: $0.comment) } ?? []
        let current = CompositionState(preedit: last?.preedit ?? "", committedText: last?.committedText,
                                       candidates: native, hasMoreCandidates: false)
            .correctingPinyin(strength: .standard, touches: []).candidates
        let pool = SentenceRecall.pinyin(last?.preedit ?? "", visible: current, context: item.context)
        return CaseResult(item: item, rimeTop1: native.first?.text ?? "", finalTop1: current.first?.text ?? "",
                          finalTop5: current.prefix(5).map(\.text),
                          expectedRank: current.firstIndex { $0.text == item.expected }.map { $0 + 1 },
                          elapsedMs: Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, pool: pool)
    }
    let query = session.rimeQueryString()
    guard let raw = bridge.replaceInput(query, candidateLimit: 20) else {
        let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
        return CaseResult(item: item, rimeTop1: "(nil)", finalTop1: "(nil)", finalTop5: [], expectedRank: nil, elapsedMs: elapsedMs)
    }
    let rawCandidates: [Candidate] = raw.candidates.map {
        Candidate(index: Int($0.index), text: $0.text, comment: $0.comment)
    }

    var paths = [Candidate]()
    var candidates: [Candidate] = raw.committedText == nil
        ? session.rankedCandidates(rawCandidates, precedingContext: item.context, onFullPaths: { paths = $0 })
        : rawCandidates

    let didTriggerAbbreviationProbe: Bool
    if raw.committedText == nil,
       candidates.first?.isT9Sentence != true {
        candidates = session.mergingLocalAbbreviationCandidates(into: candidates, precedingContext: item.context)
        if candidates.contains(where: { $0.isT9Abbreviation }) {
            didTriggerAbbreviationProbe = true
        } else if let probe = session.abbreviationProbeQueries(rawPreedit: raw.preedit) {
            var probedCandidates: [Candidate] = []
            for probeQuery in probe.queries {
                if let snap = bridge.replaceInput(probeQuery, candidateLimit: 8) {
                    probedCandidates.append(contentsOf: snap.candidates.prefix(8).map {
                        Candidate(index: Int($0.index), text: $0.text, comment: $0.comment)
                    })
                }
            }
            _ = bridge.replaceInput(query, candidateLimit: 20)
            candidates = session.mergingAbbreviationCandidates(
                probedCandidates,
                expectedCharCount: probe.expectedCharCount,
                into: candidates,
                precedingContext: item.context
            )
            didTriggerAbbreviationProbe = candidates.contains(where: { $0.isT9Abbreviation })
        } else {
            didTriggerAbbreviationProbe = false
        }
    } else {
        didTriggerAbbreviationProbe = false
    }

    if raw.committedText == nil, !didTriggerAbbreviationProbe {
        candidates = session.mergingMixedAbbreviationCandidates(into: candidates, precedingContext: item.context)
    }

    if raw.committedText == nil {
        candidates = session.mergingShortInitialCandidates(into: candidates, precedingContext: item.context)
    }

    let elapsedMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
    let rank = candidates.firstIndex(where: { $0.text == item.expected }).map { $0 + 1 }

    return CaseResult(
        item: item,
        rimeTop1: rawCandidates.first?.text ?? "(空)",
        finalTop1: candidates.first?.text ?? "(空)",
        finalTop5: Array(candidates.prefix(5).map { $0.text }),
        expectedRank: rank,
        elapsedMs: elapsedMs, pool: session.sentencePool(visible: candidates, paths: paths)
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
    var rimeFolder = "Resources/RimeData"
    var showAllMisses = true
    var categoryFilter: String? = nil

    let pinyin = args.contains("--pinyin")
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--corpus":
            if i + 1 < args.count {
                corpusURL = URL(fileURLWithPath: args[i + 1])
                i += 1
            }
        case "--ios-data":
            rimeFolder = "Resources/RimeDataIOS"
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

    var cases = try loadCases(from: corpusURL)
    if pinyin { cases.removeAll { $0.isAbbreviation } }
    if let filter = categoryFilter {
        cases = cases.filter { $0.category.contains(filter) }
    }
    guard !cases.isEmpty else {
        fputs("No benchmark cases loaded from \(corpusURL.path)\n", stderr)
        exit(1)
    }

    let rimeDataSrc = repoRoot.appendingPathComponent(rimeFolder, isDirectory: true)
    let rimeBuildSrc = rimeDataSrc.appendingPathComponent("build", isDirectory: true)
    guard FileManager.default.fileExists(atPath: rimeBuildSrc.path) else {
        fputs("Missing prebuilt Rime data at \(rimeBuildSrc.path)\n", stderr)
        exit(1)
    }

    let tmpBase = FileManager.default.temporaryDirectory
        .appendingPathComponent("ShuiShuiT9Bench-\(UUID().uuidString)", isDirectory: true)
    let sharedDir = tmpBase.appendingPathComponent("SharedData", isDirectory: true)
    let userDir = tmpBase.appendingPathComponent("UserData", isDirectory: true)
    let logDir = tmpBase.appendingPathComponent("Logs", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tmpBase) }

    try copyDirectory(from: rimeDataSrc, to: sharedDir)
    try FileManager.default.createDirectory(at: userDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: sharedDir.appendingPathComponent("default.yaml"),
        to: userDir.appendingPathComponent("default.yaml")
    )
    try copyDirectory(from: rimeBuildSrc, to: userDir.appendingPathComponent("build", isDirectory: true))

    T9PinyinSession.prepareSentenceDecoder()
    let bridge = SSRimeBridge()
    bridge.setup(
        withSharedDataDir: sharedDir.path,
        userDataDir: userDir.path,
        logDir: logDir.path,
        fullMaintenance: false,
        runMaintenance: false
    )
    guard bridge.isStarted, bridge.selectSchema(pinyin ? CorrectionStrength.standard.pinyinSchema : "shuishui_t9") else {
        fputs("Failed to start SSRimeBridge or select shuishui_t9\n", stderr)
        exit(1)
    }

    var results: [CaseResult] = []
    results.reserveCapacity(cases.count)
    for item in cases {
        results.append(evaluateCase(item, bridge: bridge, pinyin: pinyin))
    }

    let total = results.count
    let rimeHit1 = results.filter(\.rimeHit1).count
    let hit1 = results.filter(\.hit1).count
    let hit3 = results.filter(\.hit3).count
    let hit5 = results.filter(\.hit5).count
    let avgMs = results.map(\.elapsedMs).reduce(0, +) / Double(total)
    let maxMs = results.map(\.elapsedMs).max() ?? 0

    print("=== 睡睡输入法 \(pinyin ? "全拼" : "T9") 离线准确率基准 ===")
    for k in [4, 6, 8, 12] {
        let hits = results.filter { r in
            r.hit1 || r.pool.prefix(k).contains { $0.text == r.item.expected }
        }.count
        print("  保留本地首选 + 完整候选召回@\(k)  \(formatPct(hits, total))")
    }
    print("  可重排样本 \(results.filter { $0.pool.count > 1 }.count)/\(total)")
    if let i = args.firstIndex(of: "--pool-tsv"), i + 1 < args.count {
        let rows = results.map { r in
            ([r.item.context, r.item.expected, r.finalTop1] + r.pool.map(\.text)).joined(separator: "\t")
        }
        try (rows.joined(separator: "\n") + "\n").write(toFile: args[i + 1], atomically: true, encoding: .utf8)
    }
    print("语料文件: \(corpusURL.lastPathComponent) | Rime 数据: \(rimeFolder) | 样本数: \(total)")
    print("总计:")
    print("  Rime 原生 Top-1 : \(formatPct(rimeHit1, total))")
    print("  睡睡最终  Top-1 : \(formatPct(hit1, total))")
    print("  睡睡最终  Top-3 : \(formatPct(hit3, total))")
    print("  睡睡最终  Top-5 : \(formatPct(hit5, total))")
    print(String(format: "  平均耗时        : %.2f ms/句 (最大 %.2f ms)", avgMs, maxMs))
    print("")

    var seenCats: [String] = []
    for r in results where !seenCats.contains(r.item.category) {
        seenCats.append(r.item.category)
    }

    print("分维度统计:")
    for cat in seenCats {
        let sub = results.filter { $0.item.category == cat }
        let n = sub.count
        let r1 = sub.filter(\.rimeHit1).count
        let h1 = sub.filter(\.hit1).count
        let h3 = sub.filter(\.hit3).count
        let h5 = sub.filter(\.hit5).count
        print("  [\(cat)] Rime@1 \(formatPct(r1, n)) -> 睡睡@1 \(formatPct(h1, n)) | @3 \(formatPct(h3, n)) | @5 \(formatPct(h5, n))")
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

import XCTest
@testable import ShuiShuiLogic

final class WanxiangGrammarTests: XCTestCase {
    private static var repoRootURL: URL {
        // .../Packages/ShuiShuiLogic/Tests/ShuiShuiLogicTests/WanxiangGrammarTests.swift
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // ShuiShuiLogicTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ShuiShuiLogic
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
    }

    private static var fullGramURL: URL {
        repoRootURL.appendingPathComponent("Resources/RimeData/wanxiang-lts-zh-hans.gram")
    }

    private static var liteGramURL: URL {
        repoRootURL.appendingPathComponent("Resources/RimeDataIOS/wanxiang-lts-zh-hans-lite.gram")
    }

    func testGramEncodeMatchesRimeFormat() {
        // ASCII & NUL
        XCTAssertEqual(WanxiangGrammar.gramEncode("a$"), [0x61, 0x24])
        XCTAssertEqual(WanxiangGrammar.gramEncode("\u{0}"), [0xE0])

        // Standard CJK: 今 (U+4ECA), 天 (U+5929)
        XCTAssertEqual(WanxiangGrammar.gramEncode("今天"), [0x8E, 0xCA, 0x99, 0x29])

        // CJK with low byte == 0: 一 (U+4E00) -> [0xE1, 0x4E + 0x40]
        XCTAssertEqual(WanxiangGrammar.gramEncode("一"), [0xE1, 0x8E])

        // Non-CJK 7-bit varint: ， (U+FF0C) -> 16 bits -> 3 bytes with 0xE3 header
        let commaEnc = WanxiangGrammar.gramEncode("，")
        XCTAssertEqual(commaEnc.count, 4)
        XCTAssertEqual(commaEnc[0], 0xE3)
        XCTAssertTrue(commaEnc.dropFirst().allSatisfy { ($0 & 0x80) != 0 })
    }

    func testHeaderValidationRejectsInvalidData() {
        XCTAssertNil(WanxiangGrammar(data: Data()))
        XCTAssertNil(WanxiangGrammar(data: Data(repeating: 0, count: 43)))

        // Wrong magic
        var badMagic = Data(repeating: 0, count: 48)
        badMagic.replaceSubrange(0..<14, with: Array("Wrong::Header!".utf8))
        badMagic[36] = 1
        XCTAssertNil(WanxiangGrammar(data: badMagic))

        // Valid magic, daSize == 0
        var zeroSize = Data(repeating: 0, count: 48)
        zeroSize.replaceSubrange(0..<17, with: Array("Rime::Grammar/1.0".utf8))
        XCTAssertNil(WanxiangGrammar(data: zeroSize))

        // Valid magic, truncated array (daSize = 10 requires 44 + 40 = 84 bytes, only 48 provided)
        var truncated = Data(repeating: 0, count: 48)
        truncated.replaceSubrange(0..<17, with: Array("Rime::Grammar/1.0".utf8))
        truncated[36] = 10
        XCTAssertNil(WanxiangGrammar(data: truncated))
    }

    func testFullWanxiangGramLookupMatchesCppExtractor() throws {
        let url = Self.fullGramURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Full wanxiang gram not present at \(url.path)")

        let grammar = try XCTUnwrap(WanxiangGrammar(fileURL: url))
        XCTAssertTrue(grammar.isLoaded)
        XCTAssertEqual(grammar.arraySize, 95_999_488)

        // Exact values cross-checked against Rime::Grammar/1.0 Double-Array Trie layout
        XCTAssertEqual(grammar.rawValue(for: "今天"), 113_617)
        XCTAssertEqual(grammar.rawValue(for: "天气"), 113_017)
        XCTAssertEqual(grammar.rawValue(for: "今天天气"), 183_962)
        XCTAssertEqual(grammar.rawValue(for: "人工智能"), 184_206)
        XCTAssertEqual(grammar.rawValue(for: "我想去北京"), 223_327)
        XCTAssertEqual(grammar.rawValue(for: "我想去"), 160_298)
        XCTAssertEqual(grammar.rawValue(for: "想去北京"), 179_770)
        XCTAssertEqual(grammar.rawValue(for: "去北京"), 159_172)
        XCTAssertEqual(grammar.rawValue(for: "北京"), 113_881)
        XCTAssertEqual(grammar.rawValue(for: "信用卡账单"), 177_748)
        XCTAssertEqual(grammar.rawValue(for: "高速服务区"), 184_141)
        XCTAssertEqual(grammar.rawValue(for: "的$"), 151_479)

        // Exercises CJK low-byte-zero encoding (U+4E00 '一')
        XCTAssertNotNil(grammar.rawValue(for: "一个"))
        XCTAssertNotNil(grammar.rawValue(for: "一起"))

        // Non-existent / empty keys
        XCTAssertNil(grammar.rawValue(for: ""))
        XCTAssertNil(grammar.rawValue(for: "不存在的词xyz"))
    }

    func testLiteWanxiangGramLoadsAndQueries() throws {
        let url = Self.liteGramURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Lite wanxiang gram not present at \(url.path)")

        let grammar = try XCTUnwrap(WanxiangGrammar(fileURL: url))
        XCTAssertTrue(grammar.isLoaded)
        XCTAssertGreaterThan(grammar.arraySize, 0)
        XCTAssertEqual(grammar.rawValue(for: "今天天气"), 183_962)
        XCTAssertEqual(grammar.rawValue(for: "人工智能"), 184_206)
    }

    func testScoreLongestSuffixBackoffAndPenalties() throws {
        let url = Self.fullGramURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Full wanxiang gram not present at \(url.path)")

        let grammar = try XCTUnwrap(WanxiangGrammar(fileURL: url))

        // Strong 4-char collocation beats homophone / unigram
        let goodColloc = grammar.score(context: "今天", word: "天气")
        let badColloc = grammar.score(context: "今天", word: "天器")
        let unigramOnly = grammar.score(context: "", word: "天气")
        XCTAssertEqual(goodColloc, 183_962.0 / 10000.0 - 12.0, accuracy: 1e-6)
        XCTAssertEqual(unigramOnly, 113_017.0 / 10000.0 - 12.0, accuracy: 1e-6)
        XCTAssertEqual(badColloc, grammar.configuration.weakCollocationPenalty, accuracy: 1e-6)
        XCTAssertGreaterThan(goodColloc, unigramOnly)
        XCTAssertGreaterThan(unigramOnly, badColloc)

        // 5-char collocation matches longest suffix "我想去北京"
        let fiveChar = grammar.score(context: "其实我想去", word: "北京")
        XCTAssertEqual(fiveChar, 223_327.0 / 10000.0 - 12.0, accuracy: 1e-6)

        // Dollar-only particle fallback ("的$")
        let particleMid = grammar.score(context: "", word: "的", isRear: false)
        let particleRear = grammar.score(context: "", word: "的", isRear: true)
        XCTAssertEqual(particleMid, 151_479.0 / 10000.0 - 12.0, accuracy: 1e-6)
        XCTAssertEqual(particleRear, 151_479.0 / 10000.0 - 18.0, accuracy: 1e-6)
    }

    func testReleaseMemoryAndReload() throws {
        let url = Self.fullGramURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Full wanxiang gram not present at \(url.path)")

        let grammar = try XCTUnwrap(WanxiangGrammar(fileURL: url))
        XCTAssertEqual(grammar.rawValue(for: "今天"), 113_617)

        grammar.releaseMemory()
        XCTAssertFalse(grammar.isLoaded)
        XCTAssertEqual(grammar.arraySize, 0)
        XCTAssertNil(grammar.rawValue(for: "今天"))
        XCTAssertEqual(
            grammar.score(context: "今天", word: "天气"),
            grammar.configuration.weakCollocationPenalty,
            accuracy: 1e-6
        )

        XCTAssertTrue(grammar.reload())
        XCTAssertTrue(grammar.isLoaded)
        XCTAssertEqual(grammar.rawValue(for: "今天"), 113_617)
    }

    func testLookupPerformanceBenchmark() throws {
        let url = Self.fullGramURL
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path), "Full wanxiang gram not present at \(url.path)")

        let grammar = try XCTUnwrap(WanxiangGrammar(fileURL: url))
        let keys = [
            "今天天气", "人工智能", "我想去北京", "信用卡账单",
            "高速服务区", "中国发展", "天气预报", "一个",
            "今天", "天气", "北京", "的$",
        ]
        // Warm up mmap pages for these keys
        for key in keys {
            _ = grammar.rawValue(for: key)
        }

        let iterations = 100_000
        let start = DispatchTime.now().uptimeNanoseconds
        var checksum: UInt64 = 0
        for i in 0..<iterations {
            if let v = grammar.rawValue(for: keys[i % keys.count]) {
                checksum &+= UInt64(v)
            }
        }
        let elapsedNs = DispatchTime.now().uptimeNanoseconds - start
        let nsPerLookup = Double(elapsedNs) / Double(iterations)
        XCTAssertGreaterThan(checksum, 0)
        print(String(format: "[WanxiangGrammar Benchmark] %d lookups in %.2f ms (%.3f µs/lookup)",
                     iterations, Double(elapsedNs) / 1_000_000.0, nsPerLookup / 1000.0))

        #if !DEBUG
        XCTAssertLessThan(nsPerLookup, 1000.0, "Expected < 1 µs/lookup in release build, got \(nsPerLookup) ns")
        #else
        // Debug builds lack inlining optimizations; keep a generous sanity guard.
        XCTAssertLessThan(nsPerLookup, 20_000.0, "Unexpectedly slow debug lookup: \(nsPerLookup) ns")
        #endif
    }
}

import XCTest
@testable import ShuiShuiLogic

final class UserDictionaryAndWubiTests: XCTestCase {
    func testWubiAutoCommitOptionToggle() throws {
        let suite = "com.shuishui.test.wubi.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ss-wubi-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        let engine = StandaloneChineseEngine(
            preferences: prefs,
            userDictionaryStore: UserDictionaryStore(databaseURL: tmpDB)
        )
        XCTAssertTrue(engine.selectSchema("wubi86"))

        // Find a unique 4-code entry ("aaab" -> "㐂" or "aaad" -> "工期")
        let uniqueCode = "aaad"
        engine.setOption("wubi_auto_commit", value: true)
        var autoState = CompositionState.empty
        for scalar in uniqueCode.unicodeScalars {
            autoState = engine.processASCII(scalar.value)
        }
        XCTAssertEqual(autoState.committedText, "工期")
        XCTAssertFalse(autoState.isComposing)

        // Disable auto-commit: 4th key should hold candidates instead of committing
        engine.setOption("wubi_auto_commit", value: false)
        var holdState = CompositionState.empty
        for scalar in uniqueCode.unicodeScalars {
            holdState = engine.processASCII(scalar.value)
        }
        XCTAssertNil(holdState.committedText)
        XCTAssertTrue(holdState.isComposing)
        XCTAssertEqual(holdState.candidates.first?.text, "工期")
    }

    func testWubiZKeyPinyinReverseLookup() throws {
        let suite = "com.shuishui.test.wubilookup.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ss-wubilookup-test-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: tmpDB) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        let engine = StandaloneChineseEngine(
            preferences: prefs,
            userDictionaryStore: UserDictionaryStore(databaseURL: tmpDB)
        )
        XCTAssertTrue(engine.selectSchema("mac_wubi_lookup"))

        let zOnly = engine.processASCII(UInt32(UnicodeScalar("z").value))
        XCTAssertEqual(zOnly.preedit, "z")
        XCTAssertTrue(zOnly.candidates.isEmpty)

        let state = engine.replaceComposition(with: "znihao")
        XCTAssertEqual(state.preedit, "znihao")
        let nihao = try XCTUnwrap(state.candidates.first(where: { $0.text == "你好" }))
        XCTAssertEqual(nihao.comment, "wqvb")

        let niState = engine.replaceComposition(with: "zni")
        let ni = try XCTUnwrap(niState.candidates.first(where: { $0.text == "你" }))
        XCTAssertEqual(ni.comment, "wq wqi wqiy")

        _ = engine.replaceComposition(with: "znihao")
        let nihaoAgain = try XCTUnwrap(engine.replaceComposition(with: "znihao").candidates.first(where: { $0.text == "你好" }))
        let committed = engine.selectCandidate(at: nihaoAgain.index)
        XCTAssertEqual(committed.committedText, "你好")
        XCTAssertFalse(committed.isComposing)
    }

    func testSQLiteUserDictionaryPersistenceDecayAndPhraseSynthesis() throws {
        let tmpDB = FileManager.default.temporaryDirectory
            .appendingPathComponent("ss-userdict-test-\(UUID().uuidString).sqlite")
        defer {
            try? FileManager.default.removeItem(at: tmpDB)
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-wal")
            try? FileManager.default.removeItem(atPath: tmpDB.path + "-shm")
        }

        let now = Date()
        let old = now.addingTimeInterval(-90 * 86_400) // 90 days ago (3 half-lives -> 1/8 weight)

        do {
            let store = UserDictionaryStore(databaseURL: tmpDB, maxEntries: 500, halfLifeDays: 30.0)
            store.record(code: "ceshi", text: "老词", now: old)
            store.record(code: "ceshi", text: "老词", now: old)
            store.record(code: "ceshi", text: "新词", now: now)
            store.flush()
        }

        // Reload in a fresh store instance and verify persistence + recency decay ordering
        let reloaded = UserDictionaryStore(databaseURL: tmpDB, maxEntries: 500, halfLifeDays: 30.0)
        let ranked = reloaded.entries(for: "ceshi", now: now)
        XCTAssertEqual(ranked.map(\.text), ["新词", "老词"])
        XCTAssertGreaterThan(ranked[0].effectiveScore, ranked[1].effectiveScore)

        // End-to-end step-by-step phrase synthesis in StandaloneChineseEngine
        let suite = "com.shuishui.test.synth.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.enableEmojiCandidates = false
        prefs.traditionalChinese = false
        let engine = StandaloneChineseEngine(preferences: prefs, userDictionaryStore: reloaded)
        XCTAssertTrue(engine.selectSchema("shuishui_pinyin_smart"))

        // Type "shuishuishurufa", partially select "睡睡", then select "输入法"
        let full = engine.replaceComposition(with: "shuishuishurufa")
        if let firstPart = full.candidates.first(where: { $0.text == "睡睡" }) {
            let mid = engine.selectCandidate(at: firstPart.index)
            XCTAssertTrue(mid.isComposing)
            let secondPart = try XCTUnwrap(mid.candidates.first(where: { $0.text == "输入法" }))
            let done = engine.selectCandidate(at: secondPart.index)
            XCTAssertEqual(done.committedText, "睡睡输入法")
        } else {
            // Fallback: pick "睡", "睡", "输入法"
            let s1 = try XCTUnwrap(full.candidates.first(where: { $0.text == "睡" }))
            let m1 = engine.selectCandidate(at: s1.index)
            let s2 = try XCTUnwrap(m1.candidates.first(where: { $0.text == "睡" }))
            let m2 = engine.selectCandidate(at: s2.index)
            let s3 = try XCTUnwrap(m2.candidates.first(where: { $0.text == "输入法" }))
            let done = engine.selectCandidate(at: s3.index)
            XCTAssertEqual(done.committedText, "睡睡输入法")
        }

        // Next time typing "shuishuishurufa" should immediately surface "睡睡输入法" at #0
        let secondTry = engine.replaceComposition(with: "shuishuishurufa")
        XCTAssertEqual(secondTry.candidates.first?.text, "睡睡输入法")

        // Reset clears SQLite store
        reloaded.reset()
        XCTAssertEqual(reloaded.totalEntryCount, 0)
    }
}

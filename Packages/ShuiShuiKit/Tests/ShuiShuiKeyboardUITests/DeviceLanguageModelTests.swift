import XCTest
import UIKit
import ShuiShuiLogic
import ShuiShuiRimeEngine
@testable import ShuiShuiKeyboardUI

final class DeviceLanguageModelTests: XCTestCase {
    private let choices = [Candidate(index: 0, text: "泥"), Candidate(index: 5, text: "你")]

    func testSentencePromotionKeepsIndexAndRejectsCloseCalls() {
        let local = Candidate(index: 0, text: "我想和奶茶")
        let prefix = Candidate(index: 1, text: "我想喝")
        let alternative = Candidate(index: -9100, text: "我想喝奶茶")
        let items = [local, prefix]
        let pool = [local, alternative]
        XCTAssertEqual(SentenceNetwork.promote(items, candidates: pool, scores: [-2, -1.8]), items)
        XCTAssertEqual(SentenceNetwork.promote(items, candidates: pool, scores: [-2, .nan]), items)
        XCTAssertEqual(SentenceNetwork.promote(items, candidates: pool, scores: [-2, -1]), [alternative] + items)
        XCTAssertEqual(SentenceNetwork.promote(choices, candidates: choices, scores: [-3, -1]).first?.index, 5)
    }

    func testTransformerAllShapesAndTimeout() async throws {
        guard let url = DeviceLanguageModel.transformerURL else {
            throw XCTSkip("Install a trained ShuiNextV2.mlpackage to exercise the new graph")
        }
        let items = [Candidate(index: 0, text: "我想和奶茶"), Candidate(index: 1, text: "我想喝奶茶")]
        let net = try SentenceNetwork(url: url, computeUnits: .cpuOnly)
        for context in ["", "晚上", "明天我们一起去学校门口的时候"] {
            let result = try net.rerank(items, pool: items, context: context)
            XCTAssertEqual(Set(result), Set(items))
        }
        _ = try net.predictNext([], context: "明天")
        let actor = DeviceLanguageModel()
        let expired = await actor.rank(items, context: "", for: .input, recall: .pool(items), expires: .now)
        XCTAssertEqual(expired, items)
        let loaded = await actor.isLoaded
        XCTAssertFalse(loaded)
    }

    private func footprint() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        XCTAssertEqual(status, KERN_SUCCESS)
        return Double(info.phys_footprint) / 1_048_576
    }

    func testColdLoadAndRepeatedInference() async throws {
        try XCTSkipIf(DeviceLanguageModel.transformerURL != nil, "Checks bundled legacy MLP predictions")
        let model = DeviceLanguageModel()
        // Measure the test runner's own launch independently, before loading Core ML.
        let launch = footprint()
        try await Task.sleep(for: .seconds(1))
        let initial = footprint()
        print("ML footprint runner without model", launch, initial)
        let start = CACurrentMediaTime()
        let ordered = await model.rank(choices, context: "谢谢", for: .input)
        let cold = (CACurrentMediaTime() - start) * 1000
        let loaded = footprint()
        XCTAssertEqual(ordered.map(\.index), [5, 0])
        let next = await model.rank([], context: "明天", for: .prediction)
        XCTAssertTrue(
            ["早", "晚", "见", "可"].contains(where: { (next.first?.text ?? "").hasPrefix($0) }),
            "Unexpected prediction for 明天: \(next.first?.text ?? "nil")"
        )
        XCTAssertEqual(next.first?.index, -400)
        let longCtx = await model.rank([], context: "不好意思让你", for: .prediction)
        XCTAssertTrue((longCtx.first?.text ?? "").hasPrefix("久"), "Unexpected prediction for 不好意思让你: \(longCtx.first?.text ?? "nil")")
        let weatherCtx = await model.rank([], context: "今天天气", for: .prediction)
        XCTAssertTrue((weatherCtx.first?.text ?? "").hasPrefix("真"), "Unexpected prediction for 今天天气: \(weatherCtx.first?.text ?? "nil")")
        let contexts = ["谢谢", "明天", "今天", "我爱", "北京", "中国", "天气"]
        var peak = loaded
        let begin = CACurrentMediaTime()
        let count = 1000
        for i in 0..<count {
            _ = await model.rank(choices, context: contexts[i % contexts.count], for: i % 2 == 0 ? .input : .prediction)
            if i % 10 == 0 { peak = max(peak, footprint()) }
        }
        let meanMS = (CACurrentMediaTime() - begin) * 1000 / Double(count)
        let final = footprint()
        await model.unload()
        let isLoaded = await model.isLoaded
        XCTAssertFalse(isLoaded)
        print("ML footprint MiB initial=\(initial) loaded=\(loaded) sampledPeak=\(peak) final=\(final) released=\(footprint()) coldMs=\(cold) meanMs=\(meanMS)")
        XCTAssertLessThan(final - loaded, 5, "Growth after 1000 predictions")
    }

    @MainActor
    func testKeyboardWithPrebuiltRimeAndLocalAI() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../../Resources").standardizedFileURL
        let runner = footprint()
        let engine = RimeEngineAdapter(bundle: try XCTUnwrap(Bundle(url: resources)), preferences: prefs)
        XCTAssertTrue(engine.selectSchema(prefs.pinyinCorrectionStrength.pinyinSchema))
        let proxy = Proxy()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 264))
        window.addSubview(root)
        root.frame = window.bounds
        root.layoutIfNeeded()
        let continuation = try XCTUnwrap(WordPrediction.local(after: "我今天").first)
        var peaks = [Double]()
        for useAI in [false, true] {
            prefs.candidateMode = useAI ? .onDevice : .local
            prefs.predictionMode = useAI ? .onDevice : .local
            var peak = footprint()
            for _ in 0..<40 {
                proxy.text = "我"
                for key in "jintian" { root.layoutDidTapCharacter(String(key), isFlick: false) }
                root.layoutIfNeeded()
                if !useAI || DeviceLanguageModel.transformerURL == nil { XCTAssertNil(root.rankingTask) }
                let today = try XCTUnwrap(root.composition.candidates.first { $0.text == "今天" })
                root.topBarDidSelectCandidate(at: today.index)
                XCTAssertEqual(root.rankingTask != nil, useAI)
                await root.rankingTask?.value
                root.layoutIfNeeded()
                root.topBarDidSelectCandidate(at: -200)
                XCTAssertEqual(proxy.text, "我今天" + continuation)
                root.topBarDidDismissPredictions()
                root.layoutIfNeeded()
                peak = max(peak, footprint())
                if !useAI { try await Task.sleep(for: .milliseconds(50)) }
            }
            let loaded = await root.languageModel.isLoaded
            XCTAssertEqual(loaded, useAI)
            peaks.append(peak)
        }
        root.handleMemoryWarning()
        try await Task.sleep(for: .milliseconds(100))
        let loaded = await root.languageModel.isLoaded
        XCTAssertFalse(loaded)
        print("Keyboard footprint MiB runner=\(runner) localPeak=\(peaks[0]) aiPeak=\(peaks[1]) afterWarning=\(footprint())")
        withExtendedLifetime(window) {}
    }

    func testLowMemoryBackoffAndUnrecognizedInput() async {
        let unavailable = DeviceLanguageModel(memoryAvailable: { false })
        let result = await unavailable.rank(choices, context: "谢谢", for: .input)
        let loaded = await unavailable.isLoaded
        XCTAssertFalse(loaded)
        XCTAssertEqual(result, choices)
        let model = DeviceLanguageModel()
        let unknown = await model.rank(choices, context: "龘", for: .input)
        XCTAssertEqual(unknown, choices)
        let partial = [Candidate(index: 0, text: "泥土"), choices[1]]
        let unchanged = await model.rank(partial, context: "谢谢", for: .input)
        XCTAssertEqual(unchanged, partial)
        await model.unload()
    }

    @MainActor
    func testModelRankingCommitsRimeIndexAndChainsOffline() async throws {
        try XCTSkipIf(DeviceLanguageModel.transformerURL != nil, "Checks bundled legacy MLP predictions")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.candidateMode = .onDevice
        prefs.predictionMode = .onDevice
        let engine = TestEngine()
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        for mode in [InputMode.pinyin26, .t9, .wubi86] {
            prefs.currentMode = mode
            root.syncPreferencesAndTheme()
            engine.choices = choices
            proxy.text = "谢谢"
            root.layoutDidTapCharacter(mode == .t9 ? "6" : "n", isFlick: false)
            await root.rankingTask?.value
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, "谢谢你")
            engine.choices = [Candidate(index: 7, text: "今天")]
            root.layoutDidTapCharacter(mode == .t9 ? "5" : "j", isFlick: false)
            root.layoutDidTapSpace()
            await root.pendingPrediction?.value
            await root.rankingTask?.value
            root.topBarDidSelectCandidate(at: -400)
            XCTAssertTrue(proxy.text.hasPrefix("谢谢你今天"))
            XCTAssertGreaterThanOrEqual(proxy.text.count, 6)
            XCTAssertLessThanOrEqual(proxy.text.count, 8)
            XCTAssertEqual(proxy.text.unicodeScalars.last?.properties.isIdeographic, true)
        }
        XCTAssertEqual(engine.selections, 6)
        root.suspendLanguageModel()
    }

    @MainActor
    func testLocalSensitiveCancelledAndMemoryWarning() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .pinyin26
        let engine = TestEngine()
        engine.choices = choices
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()
        for scenario in ["local", "sensitive", "changed", "pressure"] {
            prefs.candidateMode = scenario == "local" ? .local : .onDevice
            proxy.isSecureTextEntry = scenario == "sensitive"
            proxy.text = "谢谢"
            root.layoutDidTapCharacter("n", isFlick: false)
            if scenario == "changed" || scenario == "pressure" {
                let pending = try XCTUnwrap(root.rankingTask)
                if scenario == "changed" { proxy.documentIdentifier = UUID(); root.documentDidChange() }
                else { root.handleMemoryWarning() }
                await pending.value
                XCTAssertTrue(pending.isCancelled)
                if scenario == "changed" { continue }
                root.layoutDidTapCharacter("n", isFlick: false)
            }
            XCTAssertNil(root.rankingTask)
            root.layoutDidTapSpace()
            XCTAssertEqual(proxy.text, "谢谢泥")
        }
    }

    @MainActor
    func testT9ReorderedPrimaryStillTriggersOnDeviceAIRanking() async throws {
        try XCTSkipIf(DeviceLanguageModel.transformerURL != nil, "Checks bundled legacy MLP predictions")
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .onDevice
        let engine = TestEngine()
        // First candidate has non-zero index (simulating prior T9 local reordering/decoding).
        engine.choices = [
            Candidate(index: 3, text: "泥"),
            Candidate(index: 0, text: "你"),
        ]
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        proxy.text = "谢谢"
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()

        root.layoutDidTapCharacter("6", isFlick: false)
        XCTAssertNotNil(root.rankingTask, "T9 mode should still schedule on-device AI ranking when first.index != 0")
        await root.rankingTask?.value
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "谢谢你")
        root.suspendLanguageModel()
    }

    @MainActor
    func testT9LocalModeUsesPrecedingTextContext() async throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PreferencesStore(defaults: defaults)
        prefs.currentMode = .t9
        prefs.candidateMode = .local
        let engine = TestEngine()
        engine.choices = [
            Candidate(index: 0, text: "件", comment: "jian"),
            Candidate(index: 2, text: "见", comment: "jian"),
        ]
        let root = ShuiShuiKeyboardRootView(engine: engine, preferences: prefs)
        let proxy = Proxy()
        proxy.text = "明天"
        root.textProxyProvider = { proxy }
        root.syncPreferencesAndTheme()

        for digit in "5426" {
            root.layoutDidTapCharacter(String(digit), isFlick: false)
        }
        XCTAssertNil(root.rankingTask)
        root.layoutDidTapSpace()
        XCTAssertEqual(proxy.text, "明天见")
    }

    func testLongContextAIPromotesPhraseOverShortContextNoise() async throws {
        try XCTSkipIf(DeviceLanguageModel.transformerURL != nil, "Checks bundled legacy MLP predictions")
        let model = DeviceLanguageModel()
        let generic = [
            Candidate(index: -200, text: "们"),
            Candidate(index: -201, text: "好"),
            Candidate(index: -202, text: "的"),
        ]
        let ranked = await model.rank(generic, context: "不好意思让你", for: .prediction)
        XCTAssertTrue(
            (ranked.first?.text ?? "").hasPrefix("久"),
            "Expected long-context AI phrase starting with 久 at rank 0, got: \(ranked.map(\.text))"
        )
        await model.unload()
    }
}

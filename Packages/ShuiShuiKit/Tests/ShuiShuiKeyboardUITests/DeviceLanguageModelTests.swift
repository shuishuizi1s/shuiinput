import XCTest
import UIKit
import ShuiShuiLogic
import ShuiShuiRimeEngine
@testable import ShuiShuiKeyboardUI

final class DeviceLanguageModelTests: XCTestCase {
    private let choices = [Candidate(index: 0, text: "泥"), Candidate(index: 5, text: "你")]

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
        XCTAssertEqual(next.first?.text, "见")
        XCTAssertEqual(next.first?.index, -400)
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
        var peaks = [Double]()
        for useAI in [false, true] {
            prefs.candidateMode = useAI ? .onDevice : .local
            prefs.predictionMode = useAI ? .onDevice : .local
            var peak = footprint()
            for _ in 0..<40 {
                proxy.text = "我"
                for key in "jintian" { root.layoutDidTapCharacter(String(key), isFlick: false) }
                root.layoutIfNeeded()
                XCTAssertEqual(root.rankingTask != nil, useAI)
                await root.rankingTask?.value
                let today = try XCTUnwrap(root.composition.candidates.first { $0.text == "今天" })
                root.topBarDidSelectCandidate(at: today.index)
                await root.rankingTask?.value
                root.layoutIfNeeded()
                root.topBarDidSelectCandidate(at: -200)
                XCTAssertEqual(proxy.text, "我今天天气")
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
            XCTAssertEqual(proxy.text, "谢谢你今天去")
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
}

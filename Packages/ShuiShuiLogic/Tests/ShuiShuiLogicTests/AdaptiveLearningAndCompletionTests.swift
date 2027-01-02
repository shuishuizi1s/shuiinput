import XCTest
@testable import ShuiShuiLogic

final class AdaptiveLearningAndCompletionTests: XCTestCase {
    private func makeIsolatedDefaults() -> UserDefaults {
        let suiteName = "com.shuishui.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    func testTouchOffsetLearnerAdaptsAndSupportsUndo() {
        let defaults = makeIsolatedDefaults()
        let learner = TouchOffsetLearner(defaults: defaults, saveDebounceInterval: 0)
        let nByte = UInt8(ascii: "n")
        let mByte = UInt8(ascii: "m")

        // Before minSamplesToActivate, effective offset stays zero.
        for _ in 0..<4 {
            learner.record(samples: [(nByte, LetterTouch(x: 0.25, y: 0.10))])
        }
        let earlySnap = learner.makeSnapshot()
        XCTAssertEqual(earlySnap.effectiveOffset(for: nByte).x, 0, accuracy: 1e-6)

        // 5th sample activates learned offset.
        let token = learner.record(samples: [(nByte, LetterTouch(x: 0.25, y: 0.10))])
        XCTAssertNotNil(token)
        let activeSnap = learner.makeSnapshot()
        XCTAssertGreaterThan(activeSnap.effectiveOffset(for: nByte).x, 0.05)

        // With learned rightward bias on 'n', a rightward tap on 'n' leans less toward neighbor 'm'
        // than without personalization.
        let tap = LetterTouch(x: 0.30, y: 0.0)
        let baselineLLR = LetterTouch.gaussianLogLikelihoodRatio(from: nByte, to: mByte, at: tap)!
        let adaptedLLR = LetterTouch.gaussianLogLikelihoodRatio(from: nByte, to: mByte, at: tap, touchOffsets: activeSnap)!
        XCTAssertLessThan(adaptedLLR, baselineLLR)

        // Undo reverts the 5th sample cleanly back below activation threshold.
        learner.undo(token!)
        XCTAssertEqual(learner.totalSampleCount, 4)
        XCTAssertEqual(learner.makeSnapshot().effectiveOffset(for: nByte).x, 0, accuracy: 1e-6)

        learner.resetAll()
        XCTAssertEqual(learner.totalSampleCount, 0)
    }

    func testPersonalFrequencyAndPredictionUndo() {
        let defaults = makeIsolatedDefaults()
        let freqStore = T9PersonalFrequencyStore(defaults: defaults, saveDebounceInterval: 0)
        freqStore.recordSelection(digits: "64426", text: "你好", reading: "ni hao", wasCorrection: true)
        XCTAssertEqual(freqStore.learnedEntries(forDigits: "64426").first?.text, "你好")

        freqStore.undoSelection(digits: "64426", text: "你好", reading: "ni hao", wasCorrection: true)
        XCTAssertTrue(freqStore.learnedEntries(forDigits: "64426").isEmpty)

        let predStore = PersonalPredictionStore(defaults: defaults)
        for _ in 0..<3 {
            predStore.recordTransition(from: "今天", to: "开心")
        }
        XCTAssertEqual(predStore.predictions(after: "今天").first, "开心")

        predStore.undoTransition(from: "今天", to: "开心")
        XCTAssertTrue(predStore.predictions(after: "今天", minCount: 3).isEmpty)
    }

    func testEmailSuffixCandidatesAfterBareAt() {
        let fromDigits = URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: "123456@")
        XCTAssertFalse(fromDigits.isEmpty)
        XCTAssertEqual(fromDigits.first?.text, "qq.com")
        XCTAssertTrue(fromDigits.contains(where: { $0.text == "gmail.com" }))

        let fromWord = URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: "alice.wu@")
        XCTAssertFalse(fromWord.isEmpty)

        // Mentioning someone after space or Chinese should not trigger email domain suffixes.
        XCTAssertTrue(URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: "你好@").isEmpty)
        XCTAssertTrue(URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: " @").isEmpty)
        XCTAssertTrue(URLInputMatcher.emailSuffixCandidates(afterAtBeforeCursor: "@").isEmpty)
    }

    func testPunctuationPredictionAfterContext() {
        XCTAssertEqual(WordPrediction.punctuation(after: "怎么了").first, "？")
        XCTAssertEqual(WordPrediction.punctuation(after: "你吃了吗").first, "？")
        XCTAssertEqual(WordPrediction.punctuation(after: "太棒了").first, "！")
        XCTAssertEqual(WordPrediction.punctuation(after: "但是").first, "，")
        XCTAssertTrue(WordPrediction.punctuation(after: "北京").isEmpty)
        XCTAssertTrue(WordPrediction.punctuation(after: "hello").isEmpty)
    }

    func testNumericMeasureDisambiguationInT9() throws {
        T9PinyinSession.prepareStandaloneResources()
        let model = try XCTUnwrap(T9SentenceDecoder.shared)
        XCTAssertTrue(model.context(from: "3").afterNumericPrefix)
        XCTAssertTrue(model.context(from: "共3").afterNumericPrefix)
        XCTAssertTrue(model.context(from: "第2").afterNumericPrefix)
        XCTAssertTrue(model.context(from: "三").afterNumericPrefix)
        XCTAssertFalse(model.context(from: "今天").afterNumericPrefix)

        // After "3", typing T9 `43` (ge/he) should rank measure word `个` at Top-1.
        let session = T9PinyinSession()
        session.appendDigit("4")
        session.appendDigit("3")
        let (geCandidates, _) = session.decodeStandaloneCandidates(precedingContext: "3", enableEmoji: false)
        XCTAssertEqual(geCandidates.first?.text, "个")

        // After "3", typing T9 `94264` (xiang/zhang) should promote measure words like `项`/`张` into Top-3.
        let session2 = T9PinyinSession()
        for d in "94264" { session2.appendDigit(d) }
        let (xiangCandidates, _) = session2.decodeStandaloneCandidates(precedingContext: "3", enableEmoji: false)
        let top3 = xiangCandidates.prefix(3).map(\.text)
        XCTAssertTrue(top3.contains("项") || top3.contains("张") || top3.contains("巷"), "Expected measure word in top3, got \(top3)")
    }
}

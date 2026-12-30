import XCTest
@testable import ShuiShuiLogic

final class SentenceRecallTests: XCTestCase {
    func testPinyinPreservesSelectionAndRejectsPrefixes() throws {
        let first = Candidate(index: 0, text: "我想和奶茶")
        let prefix = Candidate(index: 1, text: "我想喝", comment: "wo xiang he")
        let code = "woxianghenaicha"
        let pool = SentenceRecall.pinyin(code, visible: [first, prefix])
        XCTAssertEqual(pool.first, first)
        XCTAssertFalse(pool.contains(prefix))
        let winner = try XCTUnwrap(pool.first { $0.text == "我想喝奶茶" })
        XCTAssertTrue(winner.isRecalledSentence)
        XCTAssertTrue(pool.dropFirst().allSatisfy { $0.comment?.filter { $0 != " " } == code })
        let existing = Candidate(index: 7, text: winner.text, comment: winner.comment)
        let reused = SentenceRecall.pinyin(code, visible: [first, prefix, existing])
        XCTAssertTrue(reused.contains(existing))
        XCTAssertEqual(Set(reused.map(\.text)).count, reused.count)
        XCTAssertTrue(SentenceRecall.pinyin("我xiang", visible: [first]).isEmpty)
        XCTAssertTrue(SentenceRecall.pinyin("wo'xiang", visible: [first]).isEmpty)
        let state = CompositionState(preedit: code, candidates: [winner, first], hasMoreCandidates: true)
        XCTAssertEqual(state.expandedCandidates([first, prefix]), [winner, first, prefix])
    }

    func testExactPathsOnlyAndLocks() throws {
        let session = T9PinyinSession()
        for ch in T9PinyinSession.digits(for: "wo zai lou xia deng ni") { session.appendDigit(ch) }
        let native = Candidate(index: 0, text: "我在楼下的秘密", comment: "wo zai lou xia de mi mi")
        var paths = [Candidate]()
        let local = session.rankedCandidates([native], onFullPaths: { paths = $0 })
        let pool = session.sentencePool(visible: local, paths: paths)
        XCTAssertTrue(pool.prefix(6).contains { $0.text == "我在楼下等你" })
        XCTAssertEqual(pool.first, local.first)
        XCTAssertEqual(Set(pool.map(\.index)).count, pool.count)
        let split = T9PinyinSession()
        split.appendDigit("6")
        split.appendSegmentSeparator()
        split.appendDigit("4")
        let ni = Candidate(index: 0, text: "你", comment: "ni")
        XCTAssertTrue(split.sentencePool(visible: [ni], paths: []).isEmpty)
        let locked = T9PinyinSession()
        locked.appendDigit("6")
        locked.appendDigit("4")
        locked.selectSidebarCandidate(try XCTUnwrap(locked.sidebarCandidates().first { $0.pinyin == "mi" }))
        XCTAssertTrue(locked.sentencePool(visible: [ni], paths: []).isEmpty)
    }
}

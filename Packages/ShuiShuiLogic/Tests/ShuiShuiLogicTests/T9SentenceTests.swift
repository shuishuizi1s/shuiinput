import XCTest
@testable import ShuiShuiLogic

final class T9SentenceTests: XCTestCase {
    private let original = Candidate(index: 0, text: "你迟到了那", comment: "ni chi dao le na")
    private func session(_ input: String) -> T9PinyinSession {
        let session = T9PinyinSession()
        for digit in input {
            if digit == "'" { session.appendSegmentSeparator() }
            else { session.appendDigit(digit) }
        }
        return session
    }

    func testSameDigitsDifferentReadingAndExpandedList() throws {
        let session = session("642443265362")
        let items = session.rankedCandidates([original])
        let best = try XCTUnwrap(items.first)
        XCTAssertTrue(best.isT9Sentence)
        XCTAssertEqual(best.text, "你吃饭了吗")
        XCTAssertEqual(session.displayPreedit(candidateReading: best.comment), "ni chi fan le ma")
        XCTAssertEqual(items[1], original)
        let state = CompositionState(preedit: "ni chi fan le ma", candidates: items)
        let more = Candidate(index: 3, text: "你")
        XCTAssertEqual(state.expandedCandidates([original, more]), items + [more])
        XCTAssertEqual(session.rimeQueryString(), "642443265362")
    }

    func testLocksSeparatorsAndIncompleteKeys() throws {
        let split = session("64'244'326'53'62")
        XCTAssertEqual(split.rankedCandidates([original]).first?.text, "你吃饭了吗")
        for pinyin in ["ni", "chi", "dao"] {
            let lock = try XCTUnwrap(split.sidebarCandidates().first { $0.pinyin == pinyin })
            split.selectSidebarCandidate(lock)
        }
        for item in split.rankedCandidates([original]) {
            XCTAssertTrue(item.comment?.hasPrefix("ni chi dao ") == true)
        }
        for input in ["64244326536", "642443265362'", "6424432653629", "64244'32'65362"] {
            XCTAssertEqual(session(input).rankedCandidates([original]), [original], input)
        }
        XCTAssertEqual(session("642443265362").rankedCandidates([]), [])
    }

    func testNativeWordsAndMissingReadingsRemainUnchanged() {
        for (word, spelling) in [("太搞笑了吧", "tai gao xiao le ba"), ("号召", "hao zhao"), ("输入法", "shu ru fa")] {
            let first = Candidate(index: 0, text: word, comment: spelling)
            let input = session(T9PinyinSession.digits(for: spelling))
            XCTAssertEqual(input.rankedCandidates([first]), [first])
        }
        let noReading = Candidate(index: 0, text: original.text)
        XCTAssertEqual(session("642443265362").rankedCandidates([noReading]), [noReading])
    }
}

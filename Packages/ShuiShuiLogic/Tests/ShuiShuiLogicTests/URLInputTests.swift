import XCTest
@testable import ShuiShuiLogic

final class URLInputTests: XCTestCase {
    func testTriggerAndContinuationNormalization() {
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: "."), ".")
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: "。"), ".")
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: "@"), "@")
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: ":"), ":")
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: "："), ":")
        XCTAssertEqual(URLInputMatcher.normalizedTrigger(for: "/"), "/")
        XCTAssertNil(URLInputMatcher.normalizedTrigger(for: ","))
        XCTAssertNil(URLInputMatcher.normalizedTrigger(for: "，"))
        XCTAssertNil(URLInputMatcher.normalizedTrigger(for: "!"))
        XCTAssertNil(URLInputMatcher.normalizedTrigger(for: "?"))

        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "a"), "a")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "Z"), "Z")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "3"), "3")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "。"), ".")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "："), ":")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "？"), "?")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "-"), "-")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "="), "=")
        XCTAssertEqual(URLInputMatcher.normalizedContinuation(for: "_"), "_")
        XCTAssertNil(URLInputMatcher.normalizedContinuation(for: ","))
        XCTAssertNil(URLInputMatcher.normalizedContinuation(for: " "))
    }

    func testCleanASCIIPrefixAndBackspaceReturnToPinyin() {
        XCTAssertEqual(URLInputMatcher.cleanASCIIPrefix(fromPinyinPreedit: "bai du"), "baidu")
        XCTAssertEqual(URLInputMatcher.cleanASCIIPrefix(fromPinyinPreedit: "xi'an"), "xian")
        XCTAssertNil(URLInputMatcher.cleanASCIIPrefix(fromPinyinPreedit: "你好 wo"))
        XCTAssertNil(URLInputMatcher.cleanASCIIPrefix(fromPinyinPreedit: ""))

        XCTAssertTrue(URLInputMatcher.shouldReturnToPinyin(buffer: "baidu"))
        XCTAssertFalse(URLInputMatcher.shouldReturnToPinyin(buffer: "baidu."))
        XCTAssertFalse(URLInputMatcher.shouldReturnToPinyin(buffer: "alice@"))
        XCTAssertFalse(URLInputMatcher.shouldReturnToPinyin(buffer: "http:"))
        XCTAssertFalse(URLInputMatcher.shouldReturnToPinyin(buffer: ""))
    }

    func testFamousWebsiteCompletions() {
        let google = URLInputMatcher.candidates(for: "google.")
        XCTAssertEqual(google.first?.text, "google.com")
        XCTAssertTrue(google.allSatisfy(\.isURLCandidate))
        XCTAssertTrue(google.contains { $0.text == "www.google.com" })
        XCTAssertTrue(google.contains { $0.text == "google.cn" })
        XCTAssertTrue(google.contains { $0.text == "google." })

        let baidu = URLInputMatcher.candidates(for: "baidu.")
        XCTAssertEqual(baidu.first?.text, "baidu.com")
        XCTAssertTrue(baidu.contains { $0.text == "www.baidu.com" })

        let apple = URLInputMatcher.candidates(for: "apple.")
        XCTAssertEqual(apple.first?.text, "apple.com")
        XCTAssertTrue(apple.contains { $0.text == "apple.com.cn" })
        XCTAssertTrue(apple.contains { $0.text == "www.apple.com" })
    }

    func testWWWPrefixCompletions() {
        let bare = URLInputMatcher.candidates(for: "www.")
        XCTAssertTrue(bare.contains { $0.text == "www.baidu.com" })
        XCTAssertTrue(bare.contains { $0.text == "www.google.com" })
        XCTAssertTrue(bare.contains { $0.text == "www.apple.com" })

        let wwwG = URLInputMatcher.candidates(for: "www.g")
        XCTAssertEqual(wwwG.first?.text, "www.google.com")
        XCTAssertTrue(wwwG.contains { $0.text == "www.github.com" })

        let wwwB = URLInputMatcher.candidates(for: "www.b")
        XCTAssertEqual(wwwB.first?.text, "www.baidu.com")
        XCTAssertTrue(wwwB.contains { $0.text == "www.bilibili.com" })

        let wwwA = URLInputMatcher.candidates(for: "www.a")
        XCTAssertEqual(wwwA.first?.text, "www.apple.com")
    }

    func testSchemeAndHostPortCompletions() {
        let http = URLInputMatcher.candidates(for: "http:")
        XCTAssertEqual(http.first?.text, "http://")

        let httpsG = URLInputMatcher.candidates(for: "https://g")
        XCTAssertEqual(httpsG.first?.text, "https://google.com")
        XCTAssertTrue(httpsG.contains { $0.text == "https://github.com" })

        let local = URLInputMatcher.candidates(for: "localhost:")
        XCTAssertEqual(local.first?.text, "localhost:3000")
        XCTAssertTrue(local.contains { $0.text == "localhost:8080" })
    }

    func testEmailCompletions() {
        let bare = URLInputMatcher.candidates(for: "alice@")
        XCTAssertEqual(bare.first?.text, "alice@qq.com")
        XCTAssertTrue(bare.contains { $0.text == "alice@gmail.com" })
        XCTAssertTrue(bare.contains { $0.text == "alice@163.com" })
        XCTAssertTrue(bare.contains { $0.text == "alice@icloud.com" })
        XCTAssertTrue(bare.contains { $0.text == "alice@" })

        let gmail = URLInputMatcher.candidates(for: "alice@g")
        XCTAssertEqual(gmail.first?.text, "alice@gmail.com")

        let custom = URLInputMatcher.candidates(for: "alice@mycorp.")
        XCTAssertEqual(custom.first?.text, "alice@mycorp.com")
    }

    func testCustomDomainTLDAndExactPreservation() {
        let custom = URLInputMatcher.candidates(for: "myblog.")
        XCTAssertEqual(custom.first?.text, "myblog.com")
        XCTAssertTrue(custom.contains { $0.text == "myblog.cn" })
        XCTAssertTrue(custom.contains { $0.text == "myblog.io" })

        let exact = URLInputMatcher.candidates(for: "google.com")
        XCTAssertEqual(exact.first?.text, "google.com")

        let withPath = URLInputMatcher.candidates(for: "baidu.com/s?wd=1")
        XCTAssertEqual(withPath.first?.text, "baidu.com/s?wd=1")
    }

    func testCommittedContextDetectionAndSuffixCandidates() {
        // Trigger after already-committed host/email/scheme stems
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger(".", beforeCursor: "访问 baidu"), "baidu")
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger(".", beforeCursor: "GMAIL"), "GMAIL")
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger(".", beforeCursor: "www"), "www")
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger("@", beforeCursor: "联系 alice"), "alice")
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger(":", beforeCursor: "https"), "https")
        XCTAssertEqual(URLInputMatcher.committedContextForTrigger(":", beforeCursor: "localhost"), "localhost")

        // Non-URL stems must NOT be hijacked
        XCTAssertNil(URLInputMatcher.committedContextForTrigger(".", beforeCursor: "I love Mac"))
        XCTAssertNil(URLInputMatcher.committedContextForTrigger(".", beforeCursor: "3"))
        XCTAssertNil(URLInputMatcher.committedContextForTrigger(":", beforeCursor: "12"))

        // Letter after already-committed URL delimiter
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "www."), "www.")
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "baidu."), "baidu.")
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "GMAIL."), "GMAIL.")
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "alice@"), "alice@")
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "https://"), "https://")
        XCTAssertEqual(URLInputMatcher.committedContextForLetter(beforeCursor: "163."), "163.")
        XCTAssertNil(URLInputMatcher.committedContextForLetter(beforeCursor: "@"))
        XCTAssertNil(URLInputMatcher.committedContextForLetter(beforeCursor: "1."))
        XCTAssertNil(URLInputMatcher.committedContextForLetter(beforeCursor: "你好"))

        // Suffix candidate generation
        let gmailDot = URLInputMatcher.compositionState(contextPrefix: "GMAIL", for: ".")
        XCTAssertEqual(gmailDot.preedit, ".")
        XCTAssertEqual(gmailDot.candidates.first?.text, ".com")

        let wwwB = URLInputMatcher.compositionState(contextPrefix: "www.", for: "b")
        XCTAssertEqual(wwwB.preedit, "b")
        XCTAssertEqual(wwwB.candidates.first?.text, "baidu.com")

        let aliceAtG = URLInputMatcher.compositionState(contextPrefix: "alice@", for: "g")
        XCTAssertEqual(aliceAtG.candidates.first?.text, "gmail.com")

        let baiduDotC = URLInputMatcher.compositionState(contextPrefix: "baidu.", for: "c")
        XCTAssertEqual(baiduDotC.candidates.first?.text, "com")

        // Bare `@` merges email domains at slot #2 without displacing Chinese #1
        let base = CompositionState(
            preedit: "gm",
            candidates: [Candidate(index: 0, text: "购买"), Candidate(index: 1, text: "公民")]
        )
        let merged = base.mergingBareAtEmailCandidates(beforeCursor: "发邮件 @")
        XCTAssertEqual(merged.candidates.first?.text, "购买")
        XCTAssertEqual(merged.candidates.dropFirst().first?.text, "gmail.com")
    }
}

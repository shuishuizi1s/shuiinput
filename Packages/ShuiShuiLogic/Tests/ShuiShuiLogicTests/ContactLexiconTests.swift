import XCTest
@testable import ShuiShuiLogic

final class ContactLexiconTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var store: ContactLexiconStore!

    override func setUp() {
        super.setUp()
        suiteName = "com.shuishui.tests.contacts.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        store = ContactLexiconStore(defaults: defaults)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        store = nil
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testCleanChineseNameStripsAnnotationsAndNoise() {
        XCTAssertEqual(ContactNameNormalizer.cleanChineseName("张伟(公司)"), "张伟")
        XCTAssertEqual(ContactNameNormalizer.cleanChineseName("李明（老家）"), "李明")
        XCTAssertEqual(ContactNameNormalizer.cleanChineseName("王芳-同事"), "王芳")
        XCTAssertEqual(ContactNameNormalizer.cleanChineseName("陈小雨 13800138000"), "陈小雨")
        XCTAssertNil(ContactNameNormalizer.cleanChineseName("张"))
        XCTAssertNil(ContactNameNormalizer.cleanChineseName("Alice Smith"))
        XCTAssertNil(ContactNameNormalizer.cleanChineseName("10086"))
    }

    func testPolyphoneSurnamesAndUmlautNormalization() {
        let shan = ContactNameNormalizer.makeEntry(name: "单明")
        XCTAssertEqual(shan?.reading, "shan ming")
        XCTAssertEqual(shan?.fullPinyin, "shanming")
        XCTAssertEqual(shan?.initials, "sm")

        let chanyu = ContactNameNormalizer.makeEntry(name: "单于")
        XCTAssertEqual(chanyu?.reading, "chan yu")
        XCTAssertEqual(chanyu?.fullPinyin, "chanyu")

        let ou = ContactNameNormalizer.makeEntry(name: "区明")
        XCTAssertEqual(ou?.reading, "ou ming")

        let zeng = ContactNameNormalizer.makeEntry(name: "曾思远")
        XCTAssertEqual(zeng?.reading, "zeng si yuan")

        let lv = ContactNameNormalizer.makeEntry(name: "吕布")
        XCTAssertEqual(lv?.reading, "lv bu")
        XCTAssertEqual(lv?.t9FullDigits, "5828")

        let phoneticOverride = ContactNameNormalizer.makeEntry(
            name: "单明",
            phoneticFamily: "dān",
            phoneticGiven: "míng"
        )
        XCTAssertEqual(phoneticOverride?.reading, "dan ming")
    }

    func testBuildEntriesDeduplicatesAndIncludesNickname() {
        let records = [
            ContactRawRecord(familyName: "张", givenName: "伟(产品)", nickname: "阿伟"),
            ContactRawRecord(familyName: "张", givenName: "伟"),
            ContactRawRecord(familyName: "Smith", givenName: "John"),
            ContactRawRecord(familyName: "欧阳", givenName: "修"),
        ]
        let entries = ContactNameNormalizer.buildEntries(from: records)
        let names = Set(entries.map(\.name))
        XCTAssertEqual(names, ["张伟", "阿伟", "欧阳修"])
    }

    func testPinyinMatchingAndNonIntrusiveInitialsPlacement() {
        let entries = ContactNameNormalizer.buildEntries(from: [
            ContactRawRecord(familyName: "张", givenName: "伟"),
            ContactRawRecord(familyName: "欧阳", givenName: "修"),
        ])
        store.replaceAll(entries)

        // Exact full pinyin promotes or inserts at position 0.
        let fullState = CompositionState(
            preedit: "zhang wei",
            candidates: [
                Candidate(index: 0, text: "长尾"),
                Candidate(index: 1, text: "掌位"),
            ]
        ).mergingContactLexiconForPinyin(store: store)
        XCTAssertEqual(fullState.candidates.first?.text, "张伟")
        XCTAssertTrue(fullState.candidates.first?.isContactLexicon == true)

        // When Rime already contains the exact contact name, preserve its real Rime index while promoting it.
        let promoteState = CompositionState(
            preedit: "zhang'wei",
            candidates: [
                Candidate(index: 0, text: "长尾"),
                Candidate(index: 1, text: "张伟"),
            ]
        ).mergingContactLexiconForPinyin(store: store)
        XCTAssertEqual(promoteState.candidates.first?.text, "张伟")
        XCTAssertEqual(promoteState.candidates.first?.index, 1)

        // 2-letter initials ("zw") do not hijack the top-2 common words.
        let abbr2State = CompositionState(
            preedit: "zw",
            candidates: [
                Candidate(index: 0, text: "中文"),
                Candidate(index: 1, text: "这位"),
                Candidate(index: 2, text: "早晚"),
            ]
        ).mergingContactLexiconForPinyin(store: store)
        XCTAssertEqual(abbr2State.candidates.map(\.text), ["中文", "这位", "张伟", "早晚"])

        // 3-letter initials ("oyx") insert right after the top candidate.
        let abbr3State = CompositionState(
            preedit: "oyx",
            candidates: [
                Candidate(index: 0, text: "偶遇"),
                Candidate(index: 1, text: "欧阳"),
            ]
        ).mergingContactLexiconForPinyin(store: store)
        XCTAssertEqual(abbr3State.candidates.map(\.text), ["偶遇", "欧阳修", "欧阳"])
    }

    func testT9MatchingAndLockedPrefixes() {
        let entries = ContactNameNormalizer.buildEntries(from: [
            ContactRawRecord(familyName: "张", givenName: "伟"),
            ContactRawRecord(familyName: "章", givenName: "维"),
        ])
        store.replaceAll(entries)

        // Full T9 digits for "zhangwei" = 94264934
        let fullMatches = store.t9Matches(forDigits: "94264934")
        XCTAssertEqual(fullMatches.map(\.entry.name), ["张伟", "章维"])
        XCTAssertTrue(fullMatches.allSatisfy(\.isExactFull))

        // Locked prefix matching
        let lockedMatch = store.t9Matches(forDigits: "94264934", lockedPrefixes: ["zhang"])
        XCTAssertEqual(lockedMatch.count, 2)
        let mismatchedLock = store.t9Matches(forDigits: "94264934", lockedPrefixes: ["zhao"])
        XCTAssertTrue(mismatchedLock.isEmpty)

        // T9 initials ("zw" -> "99")
        let abbrMatches = store.t9Matches(forDigits: "99")
        XCTAssertEqual(abbrMatches.map(\.entry.name), ["张伟", "章维"])
        XCTAssertTrue(abbrMatches.allSatisfy { !$0.isExactFull })
    }

    func testPersistenceRemoveAndClearAcrossInstances() {
        let entries = ContactNameNormalizer.buildEntries(from: [
            ContactRawRecord(familyName: "张", givenName: "伟"),
            ContactRawRecord(familyName: "李", givenName: "明"),
        ])
        store.replaceAll(entries)

        let reader = ContactLexiconStore(defaults: defaults)
        XCTAssertEqual(reader.count, 2)

        if let zhang = reader.allEntries().first(where: { $0.name == "张伟" }) {
            reader.remove(zhang)
        }
        XCTAssertEqual(store.count, 1)
        XCTAssertEqual(store.allEntries().map(\.name), ["李明"])

        reader.clearAll()
        XCTAssertTrue(store.allEntries().isEmpty)
        XCTAssertTrue(store.pinyinMatches(for: "liming").isEmpty)
    }
}

import XCTest
@testable import ShuiShuiRimeEngine
import ShuiShuiRimeObjC
import ShuiShuiLogic

final class RimeEngineTests: XCTestCase {
    private func copyDirectory(from src: URL, to dst: URL) throws {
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

    private func repoRimeDataURL() -> URL {
        let thisFile = URL(fileURLWithPath: #filePath)
        #if os(macOS)
        let folder = "Resources/RimeData"
        #else
        let folder = "Resources/RimeDataIOS"
        #endif
        return thisFile
            .deletingLastPathComponent() // ShuiShuiRimeEngineTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // ShuiShuiKit
            .deletingLastPathComponent() // Packages
            .deletingLastPathComponent() // repo root
            .appendingPathComponent(folder, isDirectory: true)
    }

    /// Simulates a cold keyboard extension start with ONLY the precompiled Resources/RimeData/build
    /// (zero maintenance, no host app ever launched), and verifies mixed locked-pinyin + T9 digits.
    func testPrebuiltArtifactsWorkWithoutMaintenanceForAllSchemas() throws {
        let rimeDataSrc = repoRimeDataURL()
        let rimeBuildSrc = rimeDataSrc.appendingPathComponent("build", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: rimeBuildSrc.path), "Bundled Resources/RimeData/build missing")

        let tmpBase = FileManager.default.temporaryDirectory.appendingPathComponent("RimePrebuiltTest-\(UUID().uuidString)", isDirectory: true)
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

        XCTAssertTrue(RimeDataProvisioner.hasPrebuiltArtifacts(in: userDir), "Prebuilt artifacts check failed")

        let kbBridge = SSRimeBridge()
        kbBridge.setup(
            withSharedDataDir: sharedDir.path,
            userDataDir: userDir.path,
            logDir: logDir.path,
            fullMaintenance: false,
            runMaintenance: false
        )
        XCTAssertTrue(kbBridge.isStarted)

        // 1. Pinyin26: "nihao" -> 你好
        XCTAssertTrue(kbBridge.selectSchema("shuishui_pinyin"), "Failed to select shuishui_pinyin")
        // The normal first page, a truncated page and a multi-page request
        // must all agree with the iterator used by the expanded drawer.
        for limit in [6, 20, 40] {
            kbBridge.clearComposition()
            for letter in "zhongguo".utf8 {
                let page = kbBridge.processKeyCode(Int32(letter), mask: 0, candidateLimit: limit)
                let all = kbBridge.fetchCandidates(withOffset: 0, limit: limit + 1)
                XCTAssertEqual(page.hasMore, all.count > limit)
                XCTAssertEqual(page.candidates.map(\.index), all.prefix(limit).map(\.index))
                XCTAssertEqual(page.candidates.map(\.text), all.prefix(limit).map(\.text))
                XCTAssertEqual(page.candidates.map(\.comment), all.prefix(limit).map(\.comment))
            }
        }
        kbBridge.clearComposition()
        var pySnap = SSRimeSnapshotObjC(preedit: "", committedText: nil, candidates: [], hasMore: false)
        for ch in "nihao".unicodeScalars {
            pySnap = kbBridge.processKeyCode(Int32(ch.value), mask: 0, candidateLimit: 20)
        }
        XCTAssertFalse(pySnap.preedit.isEmpty)
        XCTAssertTrue(pySnap.candidates.contains(where: { $0.text == "你好" }))
        XCTAssertNotNil(kbBridge.selectCandidate(at: 0, candidateLimit: 20).committedText)

        // Verify both the visible first choice and selection by the original Rime index.
        for (strength, input, expected) in [
            (CorrectionStrength.conservative, "zhognguo", "中国"),
            (.standard, "wojintianqubeijign", "我今天去北京"),
            (.standard, "wojintianqubeijimg", "我今天去北京"),
            (.standard, "wojintianqubeijing", "我今天去北京"),
            (.standard, "zhonguo", "中国"),
            (.standard, "niaho", "你好"),
            (.standard, "nihqo", "你好"),
            (.standard, "nijao", "你好"),
            (.standard, "shurufs", "输入法"),
            (.enhanced, "nihso", "你好"),
            (.enhanced, "nihai", "你还")
        ] {
            XCTAssertTrue(kbBridge.selectSchema(strength.pinyinSchema))
            kbBridge.clearComposition()
            for ch in input.utf8 {
                pySnap = kbBridge.processKeyCode(Int32(ch), mask: 0, candidateLimit: 20)
            }
            let state = CompositionState(preedit: pySnap.preedit, candidates: pySnap.candidates.map {
                Candidate(index: $0.index, text: $0.text, comment: $0.comment)
            }).correctingPinyin(strength: strength, touches: [])
            let top = try XCTUnwrap(state.candidates.first)
            XCTAssertEqual(top.text, expected, input)
            XCTAssertEqual(kbBridge.selectCandidate(at: UInt(top.index), candidateLimit: 20).committedText, expected, input)
        }

        // 2. T9 pure digits: "64426" (nihao)
        XCTAssertTrue(kbBridge.selectSchema("shuishui_t9"), "Failed to select shuishui_t9")
        try checkT9Sentences(kbBridge)

        // 2a. T9 compound word regression: "9465426726" should surface "新键盘" in top candidates.
        kbBridge.clearComposition()
        let xjpRaw = try XCTUnwrap(kbBridge.replaceInput("9465426726", candidateLimit: 20))
        let xjpSession = T9PinyinSession()
        "9465426726".forEach { xjpSession.appendDigit($0) }
        let xjpRanked = xjpSession.rankedCandidates(
            xjpRaw.candidates.map { Candidate(index: $0.index, text: $0.text, comment: $0.comment) }
        )
        XCTAssertTrue(
            xjpRanked.prefix(4).contains(where: { $0.text == "新键盘" && $0.comment == "xin jian pan" }),
            "9465426726 should include 新键盘 in top 4, got: \(xjpRanked.prefix(6).map(\.text))"
        )

        kbBridge.clearComposition()
        var t9Snap = SSRimeSnapshotObjC(preedit: "", committedText: nil, candidates: [], hasMore: false)
        for ch in "64426".unicodeScalars {
            t9Snap = kbBridge.processKeyCode(Int32(ch.value), mask: 0, candidateLimit: 20)
        }
        XCTAssertFalse(t9Snap.preedit.isEmpty)
        XCTAssertFalse(t9Snap.candidates.isEmpty)

        // 2b. T9 mixed locked pinyin + unlocked digits: "mi'426"
        kbBridge.clearComposition()
        var mixedSnap = SSRimeSnapshotObjC(preedit: "", committedText: nil, candidates: [], hasMore: false)
        for ch in "mi'426".unicodeScalars {
            mixedSnap = kbBridge.processKeyCode(Int32(ch.value), mask: 0, candidateLimit: 20)
        }
        XCTAssertFalse(mixedSnap.candidates.isEmpty, "T9 mixed query mi'426 should produce candidates")
        XCTAssertNotNil(kbBridge.selectCandidate(at: 0, candidateLimit: 20).committedText)

        // gao/hao and xiao/zhao share T9 keys. Check the actual offline order,
        // spelling hint and selection, including an explicit lock on hao.
        for (input, expected, reading) in [
            ("82442694265322", "太搞笑了吧", "tai gao xiao le ba"),
            ("tai'hao'94265322", "太好笑了吧", "tai hao xiao le ba"),
            ("824426942653", "太搞笑了", "tai gao xiao le"),
            ("8244269426", "太搞笑", "tai gao xiao"),
            ("824426", "太高", "tai gao"),
            ("4269426", "好笑", "hao xiao")
        ] {
            kbBridge.clearComposition()
            for ch in input.utf8 {
                t9Snap = kbBridge.processKeyCode(Int32(ch), mask: 0, candidateLimit: 20)
            }
            let top = try XCTUnwrap(t9Snap.candidates.first)
            XCTAssertEqual(top.text, expected, input)
            XCTAssertEqual(top.comment, reading, input)
            kbBridge.clearComposition()
            let replaced = try XCTUnwrap(kbBridge.replaceInput(input, candidateLimit: 20))
            XCTAssertEqual(replaced.candidates.first?.text, top.text)
            XCTAssertEqual(replaced.candidates.first?.comment, top.comment)
            if input == "82442694265322" {
                XCTAssertEqual(t9Snap.candidates.dropFirst().first?.text, "太好笑了吧")
                let session = T9PinyinSession()
                input.forEach { session.appendDigit($0) }
                XCTAssertEqual(session.displayPreedit(candidateReading: top.comment), reading)
            }
            XCTAssertEqual(kbBridge.selectCandidate(at: UInt(top.index), candidateLimit: 20).committedText, expected, input)
        }

        // 3. Wubi86: "wq" (你)
        XCTAssertTrue(kbBridge.selectSchema("wubi86"), "Failed to select wubi86")
        var wbSnap = SSRimeSnapshotObjC(preedit: "", committedText: nil, candidates: [], hasMore: false)
        for ch in "wq".unicodeScalars {
            wbSnap = kbBridge.processKeyCode(Int32(ch.value), mask: 0, candidateLimit: 20)
        }
        XCTAssertFalse(wbSnap.preedit.isEmpty)
        XCTAssertTrue(wbSnap.candidates.contains(where: { $0.text == "你" }))
        XCTAssertNotNil(kbBridge.selectCandidate(at: 0, candidateLimit: 20).committedText)

        kbBridge.shutdown()
    }
}

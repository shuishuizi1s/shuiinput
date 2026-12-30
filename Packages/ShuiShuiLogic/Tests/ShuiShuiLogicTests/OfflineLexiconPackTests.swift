import Compression
import CryptoKit
import XCTest
@testable import ShuiShuiLogic

final class OfflineLexiconPackTests: XCTestCase {
    func testFullPackInstalledOnlyWhenAllRequiredFilesExistAndNonEmpty() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("ss-lexicon-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        XCTAssertFalse(OfflineLexiconPackLayout.isFullPackInstalled(in: tempRoot, fileManager: fm))
        XCTAssertEqual(OfflineLexiconPackLayout.fullPackTotalBytes(in: tempRoot, fileManager: fm), 0)

        let packDir = OfflineLexiconPackLayout.fullPackDirectory(in: tempRoot)
        try fm.createDirectory(at: packDir, withIntermediateDirectories: true)

        // Empty files should not count as installed.
        for name in OfflineLexiconPackLayout.requiredFileNames {
            try Data().write(to: packDir.appendingPathComponent(name))
        }
        XCTAssertFalse(OfflineLexiconPackLayout.isFullPackInstalled(in: tempRoot, fileManager: fm))

        // Writing non-empty content to all required files makes it installed.
        let payload = Data([0x52, 0x49, 0x4D, 0x45])
        for name in OfflineLexiconPackLayout.requiredFileNames {
            try payload.write(to: packDir.appendingPathComponent(name))
        }
        XCTAssertTrue(OfflineLexiconPackLayout.isFullPackInstalled(in: tempRoot, fileManager: fm))
        XCTAssertEqual(
            OfflineLexiconPackLayout.fullPackTotalBytes(in: tempRoot, fileManager: fm),
            Int64(payload.count * OfflineLexiconPackLayout.requiredFileNames.count)
        )
    }

    func testArchiveExtractInstallAndRemoveRoundTrip() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("ss-archive-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)

        // Build a synthetic SSPACK01 archive containing all 5 required files.
        var archive = Data("SSPACK01".utf8)
        let files = OfflineLexiconPackLayout.requiredFileNames
        var countLE = UInt32(files.count).littleEndian
        archive.append(Data(bytes: &countLE, count: 4))

        var expectedContents: [String: Data] = [:]
        for (idx, name) in files.enumerated() {
            let raw = Data(repeating: UInt8(0x30 + idx), count: 4096 + idx * 137)
            expectedContents[name] = raw
            let compressed = try rawDeflate(raw)
            let digest = Data(SHA256.hash(data: raw))

            let nameBytes = Data(name.utf8)
            var nameLenLE = UInt16(nameBytes.count).littleEndian
            var rawSizeLE = UInt64(raw.count).littleEndian
            var compSizeLE = UInt64(compressed.count).littleEndian

            archive.append(Data(bytes: &nameLenLE, count: 2))
            archive.append(nameBytes)
            archive.append(Data(bytes: &rawSizeLE, count: 8))
            archive.append(Data(bytes: &compSizeLE, count: 8))
            archive.append(digest)
            archive.append(compressed)
        }

        let archiveURL = tempRoot.appendingPathComponent("test.sspack")
        try archive.write(to: archiveURL)

        let stagingDir = tempRoot.appendingPathComponent("staging", isDirectory: true)
        var progressValues: [Double] = []
        try OfflineLexiconArchiveExtractor.extract(
            from: archiveURL,
            to: stagingDir,
            fileManager: fm
        ) { p in
            progressValues.append(p)
        }
        XCTAssertFalse(progressValues.isEmpty)
        XCTAssertEqual(progressValues.last ?? 0, 1.0, accuracy: 0.01)

        let containerURL = tempRoot.appendingPathComponent("appgroup", isDirectory: true)
        try OfflineLexiconPackLayout.installStagedFullPack(from: stagingDir, in: containerURL, fileManager: fm)
        XCTAssertTrue(OfflineLexiconPackLayout.isFullPackInstalled(in: containerURL, fileManager: fm))

        let installedDir = OfflineLexiconPackLayout.fullPackDirectory(in: containerURL)
        for (name, expected) in expectedContents {
            let actual = try Data(contentsOf: installedDir.appendingPathComponent(name))
            XCTAssertEqual(actual, expected)
        }

        try OfflineLexiconPackLayout.removeFullPack(in: containerURL, fileManager: fm)
        XCTAssertFalse(OfflineLexiconPackLayout.isFullPackInstalled(in: containerURL, fileManager: fm))
    }

    func testPreferencesDefaultsAndGeneration() {
        let suiteName = "ss.test.lexicon.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.offlineLexiconTier, .full)
        XCTAssertEqual(prefs.lexiconPackGeneration, 0)

        prefs.offlineLexiconTier = .lite
        prefs.lexiconPackGeneration = 3
        XCTAssertEqual(prefs.offlineLexiconTier, .lite)
        XCTAssertEqual(prefs.lexiconPackGeneration, 3)
    }

    private func rawDeflate(_ data: Data) throws -> Data {
        let dstCapacity = max(64, data.count + 512)
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: dstCapacity)
        defer { dst.deallocate() }
        let compressedSize = data.withUnsafeBytes { rawBuf -> Int in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(dst, dstCapacity, base, data.count, nil, COMPRESSION_ZLIB)
        }
        guard compressedSize > 0 else {
            throw OfflineLexiconArchiveError.decompressionFailed
        }
        return Data(bytes: dst, count: compressedSize)
    }
}

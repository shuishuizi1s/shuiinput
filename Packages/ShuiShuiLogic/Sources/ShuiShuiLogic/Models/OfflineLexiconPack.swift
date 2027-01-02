import Compression
import CryptoKit
import Foundation

/// Offline lexicon tier for iOS.
/// - `lite`: Built-in `Mandarin.t9` inside the app bundle.
/// - `full`: Downloaded `Mandarin_full.t9` in the App Group read-only `LexiconPacks/full`
///   directory, mounted via read-only `mmap`.
public enum OfflineLexiconTier: String, CaseIterable, Codable, Sendable {
    case lite
    case full
}

public struct OfflineLexiconManifest: Codable, Sendable, Equatable {
    public struct FileEntry: Codable, Sendable, Equatable {
        public let name: String
        public let bytes: Int64
        public let sha256: String
    }

    public let schemaVersion: Int
    public let version: String
    public let releaseTag: String
    public let archiveFileName: String
    public let archiveURL: String
    public let archiveBytes: Int64
    public let archiveSHA256: String
    public let uncompressedBytes: Int64
    public let files: [FileEntry]
}

/// Shared read-only directory layout for downloaded offline lexicon packs in the App Group container.
///
/// Only read-only `.t9` / `.gram` files live here (`O_RDONLY` + `mmap(PROT_READ)`), avoiding any
/// writable database locks inside the App Group container.
public enum OfflineLexiconPackLayout {
    public static let fullMandarinFileName = "Mandarin_full.t9"
    public static let fullWanxiangGrammarFileName = "wanxiang-lts-zh-hans.gram"
    public static let manifestFileName = "manifest.json"

    public static var requiredFileNames: [String] {
        [fullMandarinFileName]
    }

    public static var allowedFileNames: [String] {
        [fullMandarinFileName, fullWanxiangGrammarFileName]
    }

    public static func installedMandarinFullURL(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) -> URL? {
        guard let dir = resolvedInstalledFullPackDirectory(in: containerURL, fileManager: fileManager) else {
            return nil
        }
        return dir.appendingPathComponent(fullMandarinFileName)
    }

    /// Resolves an installed read-only `wanxiang-lts-zh-hans.gram` file in the App Group container,
    /// checking `LexiconPacks/full` first and falling back to `Library/Caches`.
    public static func installedWanxiangGrammarURL(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) -> URL? {
        let candidates = [
            fullPackDirectory(in: containerURL),
            containerURL.appendingPathComponent("Library/Caches", isDirectory: true),
        ]
        for dir in candidates {
            let url = dir.appendingPathComponent(fullWanxiangGrammarFileName)
            guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.int64Value > 0,
                  fileManager.isReadableFile(atPath: url.path) else {
                continue
            }
            return url
        }
        return nil
    }

    public static func fullPackDirectory(
        in containerURL: URL = ShuiShuiAppGroup.containerURL()
    ) -> URL {
        containerURL
            .appendingPathComponent("LexiconPacks", isDirectory: true)
            .appendingPathComponent("full", isDirectory: true)
    }

    /// Candidate directories checked in priority order:
    /// 1. `LexiconPacks/full` (permanent production location managed by the host app downloader)
    /// 2. `Library/Caches` (existing App Group directory convenient for CLI/devicectl staging)
    public static func resolvedInstalledFullPackDirectory(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) -> URL? {
        let candidates = [
            fullPackDirectory(in: containerURL),
            containerURL.appendingPathComponent("Library/Caches", isDirectory: true),
        ]
        for dir in candidates where hasAllRequiredFiles(in: dir, fileManager: fileManager) {
            return dir
        }
        return nil
    }

    /// Returns `true` when all required read-only full-pack artifacts exist and are non-empty.
    public static func isFullPackInstalled(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) -> Bool {
        resolvedInstalledFullPackDirectory(in: containerURL, fileManager: fileManager) != nil
    }

    public static func fullPackTotalBytes(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) -> Int64 {
        let dir = resolvedInstalledFullPackDirectory(in: containerURL, fileManager: fileManager)
            ?? fullPackDirectory(in: containerURL)
        return requiredFileNames.reduce(0) { sum, name in
            let url = dir.appendingPathComponent(name)
            let size = (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return sum + size
        }
    }

    /// Atomically installs a fully extracted and verified staging directory into `LexiconPacks/full`
    /// and excludes it from iCloud/iTunes backup.
    public static func installStagedFullPack(
        from stagingDir: URL,
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) throws {
        guard hasAllRequiredFiles(in: stagingDir, fileManager: fileManager) else {
            throw OfflineLexiconArchiveError.missingRequiredFiles
        }
        let targetDir = fullPackDirectory(in: containerURL)
        let parentDir = targetDir.deletingLastPathComponent()
        try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: targetDir.path) {
            _ = try fileManager.replaceItemAt(targetDir, withItemAt: stagingDir)
        } else {
            try fileManager.moveItem(at: stagingDir, to: targetDir)
        }

        var excludedURL = targetDir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excludedURL.setResourceValues(values)

        // Clean any legacy devicectl-staged copies in Library/Caches so only one copy occupies disk.
        let cachesDir = containerURL.appendingPathComponent("Library/Caches", isDirectory: true)
        for name in requiredFileNames {
            try? fileManager.removeItem(at: cachesDir.appendingPathComponent(name))
        }
    }

    /// Removes all installed full-pack files from both `LexiconPacks/full` and `Library/Caches`.
    public static func removeFullPack(
        in containerURL: URL = ShuiShuiAppGroup.containerURL(),
        fileManager: FileManager = .default
    ) throws {
        let targetDir = fullPackDirectory(in: containerURL)
        if fileManager.fileExists(atPath: targetDir.path) {
            try fileManager.removeItem(at: targetDir)
        }
        let cachesDir = containerURL.appendingPathComponent("Library/Caches", isDirectory: true)
        for name in requiredFileNames {
            let fileURL = cachesDir.appendingPathComponent(name)
            if fileManager.fileExists(atPath: fileURL.path) {
                try? fileManager.removeItem(at: fileURL)
            }
        }
    }

    private static func hasAllRequiredFiles(in dir: URL, fileManager: FileManager) -> Bool {
        requiredFileNames.allSatisfy { name in
            let url = dir.appendingPathComponent(name)
            guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                  let size = attrs[.size] as? NSNumber else {
                return false
            }
            return size.int64Value > 0 && fileManager.isReadableFile(atPath: url.path)
        }
    }
}

public enum OfflineLexiconArchiveError: LocalizedError, Equatable {
    case invalidMagic
    case truncatedArchive
    case invalidEntryName(String)
    case decompressionFailed
    case sizeMismatch(file: String, expected: UInt64, actual: UInt64)
    case checksumMismatch(file: String)
    case missingRequiredFiles

    public var errorDescription: String? {
        switch self {
        case .invalidMagic: return "词库包格式无效"
        case .truncatedArchive: return "词库包不完整"
        case .invalidEntryName(let name): return "非法文件名：\(name)"
        case .decompressionFailed: return "词库解压失败"
        case .sizeMismatch(let file, _, _): return "文件大小校验失败：\(file)"
        case .checksumMismatch(let file): return "文件完整性校验失败：\(file)"
        case .missingRequiredFiles: return "词库包缺少必需文件"
        }
    }
}

/// Streaming, zero-dependency extractor for `SSPACK01` archives produced by `Scripts/build_lexicon_pack.py`.
/// Decompresses directly to disk in 256 KiB chunks while verifying each file's SHA-256 digest.
public enum OfflineLexiconArchiveExtractor {
    private static let magic = Data("SSPACK01".utf8)
    private static let chunkSize = 256 * 1024

    public static func sha256Hex(of fileURL: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func extract(
        from archiveURL: URL,
        to destinationDir: URL,
        allowedFileNames: Set<String> = Set(OfflineLexiconPackLayout.allowedFileNames),
        fileManager: FileManager = .default,
        onProgress: ((Double) -> Void)? = nil
    ) throws {
        let totalArchiveBytes = max(
            1,
            ((try? fileManager.attributesOfItem(atPath: archiveURL.path)[.size] as? NSNumber)?.int64Value ?? 1)
        )
        try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)

        let input = try FileHandle(forReadingFrom: archiveURL)
        defer { try? input.close() }

        let headerMagic = try readExact(from: input, count: magic.count)
        guard headerMagic == magic else {
            throw OfflineLexiconArchiveError.invalidMagic
        }
        let entryCount = Int(readUInt32LE(try readExact(from: input, count: 4)))
        guard entryCount > 0 && entryCount <= 64 else {
            throw OfflineLexiconArchiveError.truncatedArchive
        }

        var bytesConsumed: Int64 = Int64(magic.count + 4)

        for _ in 0..<entryCount {
            let nameLen = Int(readUInt16LE(try readExact(from: input, count: 2)))
            guard nameLen > 0 && nameLen <= 255 else {
                throw OfflineLexiconArchiveError.invalidEntryName("")
            }
            let nameData = try readExact(from: input, count: nameLen)
            guard let name = String(data: nameData, encoding: .utf8),
                  !name.contains("/"),
                  !name.contains(".."),
                  allowedFileNames.contains(name) else {
                throw OfflineLexiconArchiveError.invalidEntryName(String(data: nameData, encoding: .utf8) ?? "")
            }

            let rawSize = readUInt64LE(try readExact(from: input, count: 8))
            let compSize = readUInt64LE(try readExact(from: input, count: 8))
            let expectedDigest = try readExact(from: input, count: 32)
            bytesConsumed += Int64(2 + nameLen + 8 + 8 + 32)

            let outURL = destinationDir.appendingPathComponent(name)
            fileManager.createFile(atPath: outURL.path, contents: nil)
            let output = try FileHandle(forWritingTo: outURL)
            defer { try? output.close() }

            var stream = compression_stream(
                dst_ptr: UnsafeMutablePointer<UInt8>.allocate(capacity: 1),
                dst_size: 0,
                src_ptr: UnsafePointer<UInt8>(bitPattern: 1)!,
                src_size: 0,
                state: nil
            )
            let dummyDst = stream.dst_ptr
            defer { dummyDst.deallocate() }

            let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
            guard initStatus == COMPRESSION_STATUS_OK else {
                throw OfflineLexiconArchiveError.decompressionFailed
            }
            defer { compression_stream_destroy(&stream) }

            let dstBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer { dstBuffer.deallocate() }

            var hasher = SHA256()
            var remainingComp = compSize
            var totalWritten: UInt64 = 0
            var reachedEnd = false

            while !reachedEnd {
                let toRead = Int(min(UInt64(chunkSize), remainingComp))
                let chunk: Data
                if toRead > 0 {
                    chunk = try readExact(from: input, count: toRead)
                    remainingComp -= UInt64(chunk.count)
                    bytesConsumed += Int64(chunk.count)
                } else {
                    chunk = Data()
                }
                let flags: Int32 = remainingComp == 0 ? Int32(COMPRESSION_STREAM_FINALIZE.rawValue) : 0

                try chunk.withUnsafeBytes { rawBuf in
                    let base = rawBuf.bindMemory(to: UInt8.self).baseAddress
                    stream.src_ptr = base ?? UnsafePointer<UInt8>(dstBuffer)
                    stream.src_size = chunk.count

                    while true {
                        stream.dst_ptr = dstBuffer
                        stream.dst_size = chunkSize
                        let status = compression_stream_process(&stream, flags)
                        let produced = chunkSize - stream.dst_size
                        if produced > 0 {
                            let outData = Data(bytesNoCopy: dstBuffer, count: produced, deallocator: .none)
                            try output.write(contentsOf: outData)
                            hasher.update(data: outData)
                            totalWritten += UInt64(produced)
                        }
                        if status == COMPRESSION_STATUS_END {
                            reachedEnd = true
                            break
                        }
                        if status != COMPRESSION_STATUS_OK {
                            throw OfflineLexiconArchiveError.decompressionFailed
                        }
                        if stream.src_size == 0 && produced == 0 {
                            if flags != 0 {
                                throw OfflineLexiconArchiveError.decompressionFailed
                            }
                            break
                        }
                    }
                }
                onProgress?(min(1.0, Double(bytesConsumed) / Double(totalArchiveBytes)))
            }

            guard totalWritten == rawSize else {
                throw OfflineLexiconArchiveError.sizeMismatch(file: name, expected: rawSize, actual: totalWritten)
            }
            let actualDigest = Data(hasher.finalize())
            guard actualDigest == expectedDigest else {
                throw OfflineLexiconArchiveError.checksumMismatch(file: name)
            }
        }
    }

    private static func readExact(from handle: FileHandle, count: Int) throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        while result.count < count {
            guard let chunk = try handle.read(upToCount: count - result.count), !chunk.isEmpty else {
                throw OfflineLexiconArchiveError.truncatedArchive
            }
            result.append(chunk)
        }
        return result
    }

    private static func readUInt16LE(_ data: Data) -> UInt16 {
        UInt16(data[data.startIndex]) | (UInt16(data[data.startIndex + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data) -> UInt32 {
        var v: UInt32 = 0
        for i in 0..<4 { v |= UInt32(data[data.startIndex + i]) << (i * 8) }
        return v
    }

    private static func readUInt64LE(_ data: Data) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v |= UInt64(data[data.startIndex + i]) << (i * 8) }
        return v
    }
}

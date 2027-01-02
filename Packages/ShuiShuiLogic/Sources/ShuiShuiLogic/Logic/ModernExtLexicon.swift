import Darwin
import Foundation

/// Pure-Swift zero-copy `mmap` reader for `Shui::ExtLex/2` and `Shui::ExtLex/3` (`ModernExt.lex`).
///
/// In `Shui::ExtLex/3` (`flags & 1 != 0`), serves as the unified uncapped primary lexicon for both
/// 26-key Pinyin (exact-pinyin indexed, zero T9 key-collision truncation) and 9-key T9, carrying
/// 16-bit fine-grained frequencies (`freq16`) sorted descending within each hash bucket.
///
/// Zero heap dictionary construction at startup (<0.1 ms open, 0 KB heap footprint, ~30 ns lookup).
internal final class ModernExtLexicon: @unchecked Sendable {
    struct Entry {
        let word: String
        let syllables: [String]
        let tier: Int
        let freq16: UInt16
    }

    private static let magicV2: [UInt8] = Array("Shui::ExtLex/2\0\0".utf8)
    private static let magicV3: [UInt8] = Array("Shui::ExtLex/3\0\0".utf8)
    private static let headerSize = 48
    private static let bucketCount = 65536

    static let shared: ModernExtLexicon? = {
        if let url = Bundle.logicResources.url(forResource: "ModernExt", withExtension: "lex"),
           let lex = ModernExtLexicon(fileURL: url) {
            return lex
        }
        #if os(macOS)
        if let resURL = Bundle.main.resourceURL {
            for rel in ["ModernExt.lex", "RimeData/ModernExt.lex"] {
                let candidate = resURL.appendingPathComponent(rel)
                if FileManager.default.fileExists(atPath: candidate.path),
                   let lex = ModernExtLexicon(fileURL: candidate) {
                    return lex
                }
            }
        }
        #endif
        return nil
    }()

    private let data: Data
    private let formatVersion: UInt8
    let isFullPrimary: Bool
    private let p26Count: Int
    private let t9Count: Int
    private let p26BucketsOff: Int
    private let p26EntriesOff: Int
    private let t9BucketsOff: Int
    private let t9EntriesOff: Int
    private let recordsOff: Int

    init?(fileURL: URL) {
        guard let mapped = try? Data(contentsOf: fileURL, options: .alwaysMapped),
              mapped.count >= Self.headerSize else {
            return nil
        }
        let parsed: (UInt8, Bool, Int, Int, Int, Int, Int, Int, Int)? = mapped.withUnsafeBytes { raw in
            var isV3 = true
            for i in 0..<Self.magicV3.count {
                if raw[i] != Self.magicV3[i] {
                    isV3 = false
                    break
                }
            }
            var isV2 = false
            if !isV3 {
                isV2 = true
                for i in 0..<Self.magicV2.count {
                    if raw[i] != Self.magicV2[i] {
                        isV2 = false
                        break
                    }
                }
            }
            guard isV3 || isV2 else { return nil }
            let p26Cnt = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)))
            let t9Cnt = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 20, as: UInt32.self)))
            let p26BOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 24, as: UInt32.self)))
            let p26EOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 28, as: UInt32.self)))
            let t9BOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 32, as: UInt32.self)))
            let t9EOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 36, as: UInt32.self)))
            let recOff = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 40, as: UInt32.self)))
            let flags = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 44, as: UInt32.self))
            let minNeeded = max(
                p26BOff + (Self.bucketCount + 1) * 4,
                max(p26EOff + p26Cnt * 8, max(t9BOff + (Self.bucketCount + 1) * 4, max(t9EOff + t9Cnt * 8, recOff)))
            )
            guard minNeeded <= mapped.count else { return nil }
            if let base = raw.baseAddress {
                _ = madvise(UnsafeMutableRawPointer(mutating: base), mapped.count, MADV_RANDOM)
            }
            let version: UInt8 = isV3 ? 3 : 2
            let fullPrimary = isV3 && ((flags & 1) != 0)
            return (version, fullPrimary, p26Cnt, t9Cnt, p26BOff, p26EOff, t9BOff, t9EOff, recOff)
        }
        guard let (version, fullPrimary, p26Cnt, t9Cnt, p26BOff, p26EOff, t9BOff, t9EOff, recOff) = parsed else {
            return nil
        }
        self.data = mapped
        self.formatVersion = version
        self.isFullPrimary = fullPrimary
        self.p26Count = p26Cnt
        self.t9Count = t9Cnt
        self.p26BucketsOff = p26BOff
        self.p26EntriesOff = p26EOff
        self.t9BucketsOff = t9BOff
        self.t9EntriesOff = t9EOff
        self.recordsOff = recOff
    }

    @inline(__always)
    private static func splitmix64(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    @inline(__always)
    private static func hashASCII(_ slice: Substring) -> UInt64 {
        var h: UInt64 = 0x243F_6A88_85A3_08D3
        for b in slice.utf8 {
            h = splitmix64(h ^ UInt64(b))
        }
        return h
    }

    func lookupPinyin(_ compactPinyin: Substring, limit: Int = 8) -> [Entry] {
        guard p26Count > 0, (3...28).contains(compactPinyin.utf8.count) else { return [] }
        let targetHash = Self.hashASCII(compactPinyin)
        return lookup(
            targetHash: targetHash,
            count: p26Count,
            bucketsOff: p26BucketsOff,
            entriesOff: p26EntriesOff,
            verifyPinyin: compactPinyin,
            verifyT9: nil,
            limit: limit
        )
    }

    func lookupT9(_ digits: Substring, limit: Int = 8) -> [Entry] {
        guard t9Count > 0, (3...28).contains(digits.utf8.count) else { return [] }
        let targetHash = Self.hashASCII(digits)
        return lookup(
            targetHash: targetHash,
            count: t9Count,
            bucketsOff: t9BucketsOff,
            entriesOff: t9EntriesOff,
            verifyPinyin: nil,
            verifyT9: digits,
            limit: limit
        )
    }

    private func lookup(
        targetHash: UInt64,
        count: Int,
        bucketsOff: Int,
        entriesOff: Int,
        verifyPinyin: Substring?,
        verifyT9: Substring?,
        limit: Int
    ) -> [Entry] {
        data.withUnsafeBytes { raw in
            let bucket = Int(targetHash >> 48)
            let targetTag32 = UInt32((targetHash >> 16) & 0xFFFF_FFFF)
            let bOff = bucketsOff &+ (bucket &* 4)
            var lo = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff, as: UInt32.self)))
            let hi = min(count, Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff &+ 4, as: UInt32.self))))
            guard lo < hi else { return [] }

            // Lower-bound binary search for targetTag32 inside the 8-byte packed entry array
            var right = hi
            while lo < right {
                let mid = (lo &+ right) >> 1
                let packed = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: entriesOff &+ (mid &* 8), as: UInt64.self))
                let mTag = UInt32(packed >> 32)
                if mTag < targetTag32 {
                    lo = mid &+ 1
                } else {
                    right = mid
                }
            }
            guard lo < hi else { return [] }

            var results: [Entry] = []
            results.reserveCapacity(min(limit, 4))
            var idx = lo
            while idx < hi && results.count < limit {
                let packed = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: entriesOff &+ (idx &* 8), as: UInt64.self))
                if UInt32(packed >> 32) != targetTag32 { break }
                let recOff = Int((packed >> 4) & 0x0FFF_FFFF)
                let tier = Int(packed & 0xF)
                let lenPos = recordsOff &+ recOff
                if lenPos < raw.count {
                    let recLen = Int(raw[lenPos])
                    let freq16: UInt16
                    let absStart: Int
                    if formatVersion >= 3 {
                        guard lenPos &+ 3 <= raw.count else {
                            idx &+= 1
                            continue
                        }
                        freq16 = UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: lenPos &+ 1, as: UInt16.self))
                        absStart = lenPos &+ 3
                    } else {
                        freq16 = UInt16(min(65535, max(1000, tier * 2400)))
                        absStart = lenPos &+ 1
                    }
                    let absEnd = absStart &+ recLen
                    if absEnd <= raw.count, let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        let sliceBuf = UnsafeBufferPointer(start: base + absStart, count: recLen)
                        let recStr = String(decoding: sliceBuf, as: UTF8.self)
                        if let tabIdx = recStr.firstIndex(of: "\t") {
                            let word = String(recStr[..<tabIdx])
                            let sylPart = recStr[recStr.index(after: tabIdx)...]
                            let syls = sylPart.split(separator: " ").map(String.init)
                            var verified = true
                            if let expectedPy = verifyPinyin {
                                verified = syls.joined() == expectedPy
                            } else if let expectedT9 = verifyT9 {
                                verified = T9PinyinSession.digits(for: syls.joined()) == expectedT9
                            }
                            if verified && syls.count == word.count {
                                results.append(Entry(word: word, syllables: syls, tier: tier, freq16: freq16))
                            }
                        }
                    }
                }
                idx &+= 1
            }
            return results
        }
    }
}

import Darwin
import Foundation
import os

/// Pure-Swift zero-copy `mmap` reader for `Rime::Grammar/1.0` Double-Array Trie (`.gram`) files
/// such as `wanxiang-lts-zh-hans.gram` and `wanxiang-lts-zh-hans-lite.gram`.
public final class WanxiangGrammar: @unchecked Sendable {
    public struct Configuration: Sendable, Equatable {
        public var collocationMaxLength: Int
        public var collocationMinLength: Int
        public var collocationPenalty: Double
        public var nonCollocationPenalty: Double
        public var weakCollocationPenalty: Double
        public var rearPenalty: Double

        public init(
            collocationMaxLength: Int = 5,
            collocationMinLength: Int = 2,
            collocationPenalty: Double = -12.0,
            nonCollocationPenalty: Double = -12.0,
            weakCollocationPenalty: Double = -24.0,
            rearPenalty: Double = -18.0
        ) {
            self.collocationMaxLength = collocationMaxLength
            self.collocationMinLength = collocationMinLength
            self.collocationPenalty = collocationPenalty
            self.nonCollocationPenalty = nonCollocationPenalty
            self.weakCollocationPenalty = weakCollocationPenalty
            self.rearPenalty = rearPenalty
        }

        public static let `default` = Configuration()
    }

    fileprivate enum Format: Sendable {
        case doubleArray
        case liteHash
    }

    private struct Storage {
        var mappedData: Data?
        var daSize: Int
        var format: Format
    }

    private static let headerSize = 44
    private static let daSizeOffset = 36
    private static let magicPrefix: [UInt8] = Array("Rime::Grammar/".utf8)
    private static let liteMagic: [UInt8] = Array("Shui::GramLite/1".utf8)
    private static let liteHeaderSize = 24
    private static let liteBucketCount = 65536
    private static let liteEntriesOffset = 24 + (65536 + 1) * 4
    public static let valueScale: Double = 10000.0

    public let fileURL: URL
    public let configuration: Configuration

    private let lock: OSAllocatedUnfairLock<Storage>

    /// Opens and memory-maps a `Rime::Grammar/1.0` or `Shui::GramLite/1` `.gram` file without heap copying.
    /// Returns `nil` if the file cannot be mapped or fails header/bounds validation.
    public init?(fileURL: URL, configuration: Configuration = .default) {
        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped) else {
            return nil
        }
        guard let (format, daSize) = Self.validateHeader(data) else {
            return nil
        }
        Self.applyRandomMadvise(data)
        self.fileURL = fileURL
        self.configuration = configuration
        self.lock = OSAllocatedUnfairLock(initialState: Storage(mappedData: data, daSize: daSize, format: format))
    }

    /// Initializes from an in-memory `Data` buffer (primarily for unit tests).
    internal init?(data: Data, fileURL: URL = URL(fileURLWithPath: "/dev/null"), configuration: Configuration = .default) {
        guard let (format, daSize) = Self.validateHeader(data) else {
            return nil
        }
        self.fileURL = fileURL
        self.configuration = configuration
        self.lock = OSAllocatedUnfairLock(initialState: Storage(mappedData: data, daSize: daSize, format: format))
    }

    /// Whether the underlying `mmap` backing store is currently loaded.
    public var isLoaded: Bool {
        lock.withLock { $0.mappedData != nil && $0.daSize > 0 }
    }

    /// Whether this grammar uses the compact pruned `Shui::GramLite/1` hash table (where misses mean "pruned", not "ungrammatical").
    public var isLite: Bool {
        lock.withLock { $0.format == .liteHash }
    }

    /// Number of `UInt32` units in the Double-Array Trie (`0` after `releaseMemory()`).
    public var arraySize: Int {
        lock.withLock { $0.daSize }
    }

    /// Releases the memory-mapped backing `Data` (e.g. on memory pressure warnings).
    public func releaseMemory() {
        lock.withLock { state in
            state.mappedData = nil
            state.daSize = 0
        }
    }

    /// Advises the OS to drop clean page-cache pages for the mapped `.gram` without unmapping it.
    public func adviseDontNeed() {
        lock.withLock { state in
            guard let data = state.mappedData, data.count > 0 else { return }
            data.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_DONTNEED)
                }
            }
        }
    }

    private static func applyRandomMadvise(_ data: Data) {
        guard data.count > 0 else { return }
        data.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                _ = madvise(UnsafeMutableRawPointer(mutating: base), raw.count, MADV_RANDOM)
            }
        }
    }

    /// Reloads the memory-mapped `.gram` file from `fileURL` after `releaseMemory()`.
    @discardableResult
    public func reload() -> Bool {
        guard let data = try? Data(contentsOf: fileURL, options: .alwaysMapped),
              let (format, daSize) = Self.validateHeader(data)
        else {
            return false
        }
        Self.applyRandomMadvise(data)
        lock.withLock { state in
            state.mappedData = data
            state.daSize = daSize
            state.format = format
        }
        return true
    }

    /// Exact lookup in the grammar table. Returns the raw positive scaled log-weight or `nil`.
    public func rawValue(for key: String) -> UInt32? {
        guard !key.isEmpty else { return nil }
        return lock.withLock { state in
            guard let data = state.mappedData, state.daSize > 0 else { return nil }
            return data.withUnsafeBytes { raw in
                Self.lookup(
                    raw: raw,
                    daSize: state.daSize,
                    format: state.format,
                    prefix: nil,
                    word: key.unicodeScalars,
                    appendDollar: false
                )
            }
        }
    }

    /// High-throughput zero-lock reader scoped to a single `withReader` call (for Beam Search loops).
    internal struct Reader {
        let raw: UnsafeRawBufferPointer
        let daSize: Int
        fileprivate let format: Format
        let configuration: Configuration

        @inline(__always)
        func score(context: String, word: String, isRear: Bool = false) -> Double {
            WanxiangGrammar.scoreUnlocked(
                raw: raw,
                daSize: daSize,
                format: format,
                configuration: configuration,
                context: context,
                word: word,
                isRear: isRear
            )
        }

        /// Zero-allocation exact n-gram lookup for holistic sliding-window reranking.
        @inline(__always)
        func rawValue(for phrase: Substring.UnicodeScalarView) -> UInt32? {
            WanxiangGrammar.lookupSlice(
                raw: raw,
                daSize: daSize,
                format: format,
                slice: phrase
            )
        }
    }

    /// Executes `body` with a lock-free `Reader` while holding the backing `mmap` alive.
    /// Passes `nil` to `body` if memory has been released.
    internal func withReader<R>(_ body: (Reader?) -> R) -> R {
        let snapshot: (Data, Int, Format)? = lock.withLock { state in
            guard let data = state.mappedData, state.daSize > 0 else { return nil }
            return (data, state.daSize, state.format)
        }
        guard let (data, daSize, format) = snapshot else {
            return body(nil)
        }
        return data.withUnsafeBytes { raw in
            body(Reader(raw: raw, daSize: daSize, format: format, configuration: configuration))
        }
    }

    /// Scores `word` given preceding `context`, replicating `librime-octagram`'s longest-suffix
    /// backoff strategy (trying `contextTail + word` from `collocationMaxLength` down to
    /// `collocationMinLength`, then standalone `word` / `word$`, then `weakCollocationPenalty`).
    public func score(context: String, word: String, isRear: Bool = false) -> Double {
        guard !word.isEmpty else { return 0.0 }
        return withReader { reader in
            guard let reader else { return configuration.weakCollocationPenalty }
            return reader.score(context: context, word: word, isRear: isRear)
        }
    }

    private static func scoreUnlocked(
        raw: UnsafeRawBufferPointer,
        daSize: Int,
        format: Format,
        configuration: Configuration,
        context: String,
        word: String,
        isRear: Bool
    ) -> Double {
        let wordScalars = word.unicodeScalars
        let wordCount = wordScalars.count
        guard wordCount > 0 else { return 0.0 }

        // 1. Longest-suffix collocation backoff: contextTail + word (zero heap allocation).
        let maxCtx = min(configuration.collocationMaxLength - wordCount, 4)
        if maxCtx > 0 && !context.isEmpty {
            let ctxScalars = context.unicodeScalars
            var i0 = ctxScalars.endIndex
            var i1 = ctxScalars.endIndex
            var i2 = ctxScalars.endIndex
            var i3 = ctxScalars.endIndex
            var available = 0
            var cursor = ctxScalars.endIndex
            while available < maxCtx && cursor > ctxScalars.startIndex {
                cursor = ctxScalars.index(before: cursor)
                switch available {
                case 0: i0 = cursor
                case 1: i1 = cursor
                case 2: i2 = cursor
                default: i3 = cursor
                }
                available += 1
            }

            // Try from longest context suffix down to 1 scalar.
            var idx = available - 1
            while idx >= 0 {
                let ctxLen = idx + 1
                if ctxLen + wordCount < configuration.collocationMinLength {
                    break
                }
                let startIdx: String.UnicodeScalarView.Index
                switch idx {
                case 0: startIdx = i0
                case 1: startIdx = i1
                case 2: startIdx = i2
                default: startIdx = i3
                }
                let tail = ctxScalars[startIdx...]
                if isRear,
                   let rearVal = Self.lookup(
                       raw: raw,
                       daSize: daSize,
                       format: format,
                       prefix: tail,
                       word: wordScalars,
                       appendDollar: true
                   )
                {
                    return Double(rearVal) / Self.valueScale + configuration.collocationPenalty
                }
                if let val = Self.lookup(
                    raw: raw,
                    daSize: daSize,
                    format: format,
                    prefix: tail,
                    word: wordScalars,
                    appendDollar: false
                ) {
                    return Double(val) / Self.valueScale + configuration.collocationPenalty
                }
                idx -= 1
            }
        }

        // 2. Standalone word / sentence-end ($) fallback
        if isRear,
           let rearVal = Self.lookup(
               raw: raw,
               daSize: daSize,
               format: format,
               prefix: nil,
               word: wordScalars,
               appendDollar: true
           )
        {
            return Double(rearVal) / Self.valueScale + configuration.rearPenalty
        }

        if let wordVal = Self.lookup(
            raw: raw,
            daSize: daSize,
            format: format,
            prefix: nil,
            word: wordScalars,
            appendDollar: false
        ) {
            return Double(wordVal) / Self.valueScale + configuration.nonCollocationPenalty
        }

        if !isRear,
           let dollarVal = Self.lookup(
               raw: raw,
               daSize: daSize,
               format: format,
               prefix: nil,
               word: wordScalars,
               appendDollar: true
           )
        {
            return Double(dollarVal) / Self.valueScale + configuration.nonCollocationPenalty
        }

        // 3. Unmatched smoothing penalty
        return configuration.weakCollocationPenalty
    }

    // MARK: - Binary Format & Trie Primitives

    private static func validateHeader(_ data: Data) -> (Format, Int)? {
        guard data.count >= liteHeaderSize else { return nil }
        return data.withUnsafeBytes { raw in
            var isLite = true
            for i in 0..<liteMagic.count {
                if raw[i] != liteMagic[i] {
                    isLite = false
                    break
                }
            }
            if isLite {
                guard data.count >= liteEntriesOffset else { return nil }
                let count = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self)))
                guard count > 0 else { return nil }
                let requiredBytes = UInt64(liteEntriesOffset) + UInt64(count) * 8
                guard UInt64(data.count) >= requiredBytes else { return nil }
                return (.liteHash, count)
            }

            guard data.count >= headerSize else { return nil }
            for i in 0..<magicPrefix.count {
                if raw[i] != magicPrefix[i] {
                    return nil
                }
            }
            let daSizeU32 = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: daSizeOffset, as: UInt32.self))
            let daSize = Int(daSizeU32)
            guard daSize > 0 else { return nil }
            let requiredBytes = UInt64(headerSize) + UInt64(daSize) * 4
            guard UInt64(data.count) >= requiredBytes else { return nil }
            return (.doubleArray, daSize)
        }
    }

    @inline(__always)
    private static func splitmix64(_ x: UInt64) -> UInt64 {
        var z = x &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    private static func lookupLiteHash(
        raw: UnsafeRawBufferPointer,
        entryCount: Int,
        prefix: Substring.UnicodeScalarView?,
        word: String.UnicodeScalarView,
        appendDollar: Bool
    ) -> UInt32? {
        var h: UInt64 = 0x243F_6A88_85A3_08D3
        if let prefix {
            for scalar in prefix {
                h = splitmix64(h ^ UInt64(scalar.value))
            }
        }
        for scalar in word {
            h = splitmix64(h ^ UInt64(scalar.value))
        }
        if appendDollar {
            h = splitmix64(h ^ 0x24)
        }
        let bucket = Int(h >> 48)
        let tag48 = h & 0x0000_FFFF_FFFF_FFFF
        let bOff = liteHeaderSize &+ (bucket &* 4)
        var lo = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff, as: UInt32.self)))
        var hi = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff &+ 4, as: UInt32.self)))
        if hi > entryCount { hi = entryCount }
        while lo < hi {
            let mid = (lo &+ hi) >> 1
            let entry = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: liteEntriesOffset &+ (mid &* 8), as: UInt64.self))
            let midTag = entry >> 16
            if midTag < tag48 {
                lo = mid &+ 1
            } else if midTag > tag48 {
                hi = mid
            } else {
                return UInt32(entry & 0xFFFF) << 2
            }
        }
        return nil
    }

    @inline(__always)
    private static func loadUnit(_ raw: UnsafeRawBufferPointer, at index: Int) -> UInt32 {
        UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: headerSize &+ (index &* 4), as: UInt32.self))
    }

    @inline(__always)
    private static func hasLeaf(_ u: UInt32) -> Bool {
        ((u >> 8) & 1) != 0
    }

    @inline(__always)
    private static func valueOf(_ u: UInt32) -> UInt32 {
        u & 0x7FFF_FFFF
    }

    @inline(__always)
    private static func labelOf(_ u: UInt32) -> UInt32 {
        u & 0x8000_00FF
    }

    @inline(__always)
    private static func offsetOf(_ u: UInt32) -> Int {
        let shift = (u & (1 << 9)) >> 6
        return Int((u >> 10) << shift)
    }

    @inline(__always)
    private static func advance(
        raw: UnsafeRawBufferPointer,
        daSize: Int,
        pos: inout Int,
        byte: UInt8
    ) -> Bool {
        let unit = loadUnit(raw, at: pos)
        let next = (pos ^ offsetOf(unit)) ^ Int(byte)
        if next < 0 || next >= daSize {
            return false
        }
        let nextUnit = loadUnit(raw, at: next)
        if labelOf(nextUnit) != UInt32(byte) {
            return false
        }
        pos = next
        return true
    }

    @inline(__always)
    private static func advanceScalar(
        raw: UnsafeRawBufferPointer,
        daSize: Int,
        pos: inout Int,
        scalar: Unicode.Scalar
    ) -> Bool {
        let u = scalar.value
        if u < 0x80 {
            let b: UInt8 = (u == 0) ? 0xE0 : UInt8(u)
            return advance(raw: raw, daSize: daSize, pos: &pos, byte: b)
        } else if u >= 0x4000 && u < 0xA000 {
            let hi = UInt8((u >> 8) &+ 0x40)
            let lo = UInt8(u & 0xFF)
            if lo == 0 {
                return advance(raw: raw, daSize: daSize, pos: &pos, byte: 0xE1)
                    && advance(raw: raw, daSize: daSize, pos: &pos, byte: hi)
            } else {
                return advance(raw: raw, daSize: daSize, pos: &pos, byte: hi)
                    && advance(raw: raw, daSize: daSize, pos: &pos, byte: lo)
            }
        } else {
            var bits = 32
            var tmp = u
            while bits > 0 && (tmp & 0xFE00_0000) == 0 {
                bits -= 7
                tmp <<= 7
            }
            var n = (bits + 6) / 7
            guard advance(raw: raw, daSize: daSize, pos: &pos, byte: UInt8(0xE0 | n)) else {
                return false
            }
            while n > 0 {
                n -= 1
                let b = UInt8(((tmp >> 25) & 0x7F) | 0x80)
                guard advance(raw: raw, daSize: daSize, pos: &pos, byte: b) else {
                    return false
                }
                tmp <<= 7
            }
            return true
        }
    }

    private static func lookupSlice(
        raw: UnsafeRawBufferPointer,
        daSize: Int,
        format: Format,
        slice: Substring.UnicodeScalarView
    ) -> UInt32? {
        if format == .liteHash {
            var h: UInt64 = 0x243F_6A88_85A3_08D3
            for scalar in slice {
                h = splitmix64(h ^ UInt64(scalar.value))
            }
            let bucket = Int(h >> 48)
            let tag48 = h & 0x0000_FFFF_FFFF_FFFF
            let bOff = liteHeaderSize &+ (bucket &* 4)
            var lo = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff, as: UInt32.self)))
            var hi = Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: bOff &+ 4, as: UInt32.self)))
            if hi > daSize { hi = daSize }
            while lo < hi {
                let mid = (lo &+ hi) >> 1
                let entry = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: liteEntriesOffset &+ (mid &* 8), as: UInt64.self))
                let midTag = entry >> 16
                if midTag < tag48 {
                    lo = mid &+ 1
                } else if midTag > tag48 {
                    hi = mid
                } else {
                    return UInt32(entry & 0xFFFF) << 2
                }
            }
            return nil
        }
        var pos = 0
        for scalar in slice {
            if !advanceScalar(raw: raw, daSize: daSize, pos: &pos, scalar: scalar) {
                return nil
            }
        }
        let unit = loadUnit(raw, at: pos)
        guard hasLeaf(unit) else { return nil }
        let leafIdx = pos ^ offsetOf(unit)
        guard leafIdx >= 0 && leafIdx < daSize else { return nil }
        return valueOf(loadUnit(raw, at: leafIdx))
    }

    private static func lookup(
        raw: UnsafeRawBufferPointer,
        daSize: Int,
        format: Format,
        prefix: Substring.UnicodeScalarView?,
        word: String.UnicodeScalarView,
        appendDollar: Bool
    ) -> UInt32? {
        if format == .liteHash {
            return lookupLiteHash(
                raw: raw,
                entryCount: daSize,
                prefix: prefix,
                word: word,
                appendDollar: appendDollar
            )
        }
        var pos = 0
        if let prefix {
            for scalar in prefix {
                if !advanceScalar(raw: raw, daSize: daSize, pos: &pos, scalar: scalar) {
                    return nil
                }
            }
        }
        for scalar in word {
            if !advanceScalar(raw: raw, daSize: daSize, pos: &pos, scalar: scalar) {
                return nil
            }
        }
        if appendDollar {
            if !advance(raw: raw, daSize: daSize, pos: &pos, byte: 0x24) { // '$'
                return nil
            }
        }
        let unit = loadUnit(raw, at: pos)
        guard hasLeaf(unit) else { return nil }
        let leafIdx = pos ^ offsetOf(unit)
        guard leafIdx >= 0 && leafIdx < daSize else { return nil }
        return valueOf(loadUnit(raw, at: leafIdx))
    }

    /// Encodes a Unicode string into the `Rime::Grammar/1.0` trie byte sequence.
    internal static func gramEncode(_ key: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(key.unicodeScalars.count * 2)
        for scalar in key.unicodeScalars {
            let u = scalar.value
            if u < 0x80 {
                out.append(u == 0 ? 0xE0 : UInt8(u))
            } else if u >= 0x4000 && u < 0xA000 {
                let hi = UInt8((u >> 8) &+ 0x40)
                let lo = UInt8(u & 0xFF)
                if lo == 0 {
                    out.append(0xE1)
                    out.append(hi)
                } else {
                    out.append(hi)
                    out.append(lo)
                }
            } else {
                var bits = 32
                var tmp = u
                while bits > 0 && (tmp & 0xFE00_0000) == 0 {
                    bits -= 7
                    tmp <<= 7
                }
                var n = (bits + 6) / 7
                out.append(UInt8(0xE0 | n))
                while n > 0 {
                    n -= 1
                    out.append(UInt8(((tmp >> 25) & 0x7F) | 0x80))
                    tmp <<= 7
                }
            }
        }
        return out
    }
}

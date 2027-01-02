import Foundation

/// A user-locked T9 syllable segment (e.g. digits "64" locked to pinyin "mi").
public struct T9LockedSegment: Equatable, Sendable {
    public let digits: String
    public let pinyin: String

    public init(digits: String, pinyin: String) {
        self.digits = digits
        self.pinyin = pinyin
    }
}

/// An item shown in the left-column vertical pinyin sidebar while composing in T9 mode.
public struct T9SyllableCandidate: Equatable, Hashable, Sendable {
    public let pinyin: String
    public let digits: String
    public let isSelected: Bool

    public init(pinyin: String, digits: String, isSelected: Bool = false) {
        self.pinyin = pinyin
        self.digits = digits
        self.isSelected = isSelected
    }
}

/// A tappable syllable segment rendered in the top preedit bar in T9 mode.
public struct T9PreeditSegment: Equatable, Hashable, Sendable {
    public let text: String
    public let digits: String
    public let isLocked: Bool
    public let isEditing: Bool

    public init(text: String, digits: String, isLocked: Bool, isEditing: Bool = false) {
        self.text = text
        self.digits = digits
        self.isLocked = isLocked
        self.isEditing = isEditing
    }
}

/// Pure-Swift T9 pinyin segmentation, syllable locking, auto-advancing, and smooth backspace engine.
public final class T9PinyinSession {
    /// Hard cap on total T9 digits in a single uncommitted composition (~16–20 Chinese characters).
    /// Prevents unbounded Rime & decoder work during continuous rapid mashing.
    public static let maxDigitCount = 72

    public private(set) var lockedSegments: [T9LockedSegment] = []
    public private(set) var unlockedInput: String = ""
    public private(set) var unlockedTouches: [LetterTouch?] = []
    public private(set) var editingSegmentIndex: Int?
    /// Temporary syllable reading remembered when a locked segment is unpinned via backspace
    /// or sidebar toggle-off (e.g. `digits: "64", pinyin: "mi"`). Preserved across subsequent
    /// backspaces while `unlockedInput` still starts with `digits`, so the active reading
    /// doesn't jump back to the default syllable; cleared on any new key, lock, commit, or reset.
    public private(set) var unpinnedPreference: T9LockedSegment?
    private var lockedTrailingSeparators: [Bool] = []
    private var cachedPreeditSegments: [T9PreeditSegment] = []

    public init() {}

    /// Creates an independent snapshot copy safe to pass to a background decode queue.
    public func makeSnapshotCopy() -> T9PinyinSession {
        let copy = T9PinyinSession()
        copy.lockedSegments = lockedSegments
        copy.unlockedInput = unlockedInput
        copy.unlockedTouches = unlockedTouches
        copy.editingSegmentIndex = editingSegmentIndex
        copy.unpinnedPreference = unpinnedPreference
        copy.lockedTrailingSeparators = lockedTrailingSeparators
        copy.cachedPreeditSegments = cachedPreeditSegments
        return copy
    }

    public var isEmpty: Bool {
        lockedSegments.isEmpty && unlockedInput.isEmpty
    }

    public var digitCount: Int {
        let locked = lockedSegments.reduce(0) { $0 + $1.digits.count }
        let unlocked = unlockedInput.reduce(0) { $0 + (("2"..."9").contains($1) ? 1 : 0) }
        return locked + unlocked
    }

    /// All typed T9 digits (`2-9`) across both locked segments and unlocked input.
    public var fullDigitString: String {
        let locked = lockedSegments.map(\.digits).joined()
        let unlocked = unlockedInput.filter { ("2"..."9").contains($0) }
        return locked + unlocked
    }

    public func reset() {
        lockedSegments.removeAll()
        lockedTrailingSeparators.removeAll()
        unlockedInput = ""
        unlockedTouches.removeAll()
        editingSegmentIndex = nil
        unpinnedPreference = nil
        cachedPreeditSegments.removeAll()
    }

    @discardableResult
    public func appendDigit(_ digit: Character, touch: LetterTouch? = nil) -> Bool {
        guard ("2"..."9").contains(digit) else { return false }
        guard digitCount < Self.maxDigitCount else { return false }
        editingSegmentIndex = nil
        unpinnedPreference = nil
        unlockedInput.append(digit)
        unlockedTouches.append(touch)
        return true
    }

    public func appendSegmentSeparator() {
        guard !unlockedInput.isEmpty, unlockedInput.last != "'" else { return }
        editingSegmentIndex = nil
        unpinnedPreference = nil
        unlockedInput.append("'")
        unlockedTouches.append(nil)
    }

    public func beginEditingSegment(at index: Int) {
        guard cachedPreeditSegments.indices.contains(index) else {
            editingSegmentIndex = nil
            return
        }
        if editingSegmentIndex == index {
            editingSegmentIndex = nil
        } else {
            editingSegmentIndex = index
        }
    }

    public func clearEditingSegment() {
        editingSegmentIndex = nil
    }

    /// Returns the exact ASCII query string to feed into Rime's `shuishui_t9` schema
    /// (which supports mixed locked lowercase pinyin and unlocked T9 digits, e.g. `mi'426`).
    public func rimeQueryString() -> String {
        var parts = lockedSegments.map(\.pinyin)
        let trimmedUnlocked = unlockedInput.drop(while: { $0 == "'" })
        if !trimmedUnlocked.isEmpty {
            parts.append(String(trimmedUnlocked))
        }
        return parts.joined(separator: "'")
    }

    /// Returns structured tappable syllable segments for the top bar (and caches them for mid-sentence editing).
    public func preeditSegments(candidateReading: String? = nil) -> [T9PreeditSegment] {
        var result: [T9PreeditSegment] = []
        for (idx, seg) in lockedSegments.enumerated() {
            result.append(T9PreeditSegment(
                text: seg.pinyin,
                digits: seg.digits,
                isLocked: true,
                isEditing: editingSegmentIndex == idx
            ))
        }
        let chunks = unlockedInput.split(separator: "'")
        if !chunks.isEmpty {
            let reading = candidateReading.flatMap {
                matchingReading($0, for: chunks, allowTrailingPrefix: true)
            }
            let displays = reading ?? chunks.map {
                Self.bestPinyinSegmentation(for: String($0)).joined(separator: " ")
            }
            for (chunkIdx, display) in displays.enumerated() {
                let words = display.split(separator: " ")
                var remainingDigits = chunks[chunkIdx][...]
                for word in words {
                    let syl = String(word)
                    let d = Self.digits(for: syl)
                    let consumed: String
                    if !d.isEmpty && remainingDigits.hasPrefix(d) {
                        consumed = d
                        remainingDigits = remainingDigits.dropFirst(d.count)
                    } else if !remainingDigits.isEmpty {
                        let take = min(max(1, syl.count), remainingDigits.count)
                        consumed = String(remainingDigits.prefix(take))
                        remainingDigits = remainingDigits.dropFirst(take)
                    } else {
                        consumed = d
                    }
                    let idx = result.count
                    result.append(T9PreeditSegment(
                        text: syl,
                        digits: consumed,
                        isLocked: false,
                        isEditing: editingSegmentIndex == idx
                    ))
                }
            }
        }
        if let editIdx = editingSegmentIndex, !result.indices.contains(editIdx) {
            editingSegmentIndex = nil
        }
        cachedPreeditSegments = result
        return result
    }

    /// Returns human-readable segmented pinyin for the top bar (never raw digits).
    public func displayPreedit(candidateReading: String? = nil) -> String {
        var tokens: [String] = lockedSegments.map(\.pinyin)
        let chunks = unlockedInput.split(separator: "'")
        if !chunks.isEmpty {
            let reading = candidateReading.flatMap {
                matchingReading($0, for: chunks, allowTrailingPrefix: true)
            }
            let displays = reading ?? chunks.map {
                Self.bestPinyinSegmentation(for: String($0)).joined(separator: " ")
            }
            tokens.append(displays.joined(separator: "'"))
        }
        return tokens.joined(separator: " ")
    }

    // Rime may offer a completion or a shorter prefix. Only use a reading that
    // covers the exact keys and respects both locked syllables and manual splits.
    func matchingReading(_ hint: String, for chunks: [Substring], allowTrailingPrefix: Bool = false) -> [String]? {
        let allSyllables = hint.split(separator: " ")
        guard allSyllables.count >= lockedSegments.count else { return nil }
        for (idx, segment) in lockedSegments.enumerated() {
            guard allSyllables[idx] == segment.pinyin[...] else { return nil }
        }
        var cursor = lockedSegments.count
        var displays: [String] = []
        for (chunkIndex, originalChunk) in chunks.enumerated() {
            let isLastChunk = chunkIndex == chunks.count - 1
            var chunk = originalChunk
            var words: [Substring] = []
            while !chunk.isEmpty {
                guard cursor < allSyllables.count else { return nil }
                let syllable = allSyllables[cursor]
                cursor += 1
                guard syllable.allSatisfy({ Self.letterToDigit[$0] != nil }) else { return nil }
                let digits = Self.digits(for: String(syllable))
                if chunk.hasPrefix(digits) {
                    chunk = chunk.dropFirst(digits.count)
                    words.append(syllable)
                } else if allowTrailingPrefix, isLastChunk, digits.hasPrefix(chunk) {
                    words.append(syllable.prefix(chunk.count))
                    chunk = chunk[chunk.endIndex...]
                } else if allowTrailingPrefix, let firstDigit = digits.first, chunk.first == firstDigit {
                    words.append(syllable.prefix(1))
                    chunk = chunk.dropFirst()
                } else {
                    return nil
                }
            }
            displays.append(words.joined(separator: " "))
        }
        return cursor == allSyllables.count ? displays : nil
    }

    /// Returns secondary Rime queries to uncover `full_syllable + 1-digit initial`
    /// abbreviations (e.g. `64648` -> `6464'8` for 明天, `74366` -> `7436'm`/`7436'n` for 什么)
    /// that Rime's `kNormal`-preferring syllabifier otherwise hides behind accidental full splits
    /// (`64 648` = 你牛) or 1-letter vowel syllables (`a`/`e`/`o` on keys `2`/`3`/`6`).
    public func abbreviationProbeQueries(rawPreedit: String) -> (queries: [String], expectedCharCount: Int)? {
        guard !unlockedInput.isEmpty, unlockedInput.last != "'" else { return nil }
        let chunks = unlockedInput.split(separator: "'", omittingEmptySubsequences: true)
        guard let lastChunk = chunks.last else { return nil }
        let tail = lastChunk.last!

        let vowelMaskConsonants: [Character: [String]] = [
            "2": ["b", "c"],
            "3": ["d", "f"],
            "6": ["m", "n"],
        ]

        // Case 1: Single trailing digit on 2/3/6 after locked segments or manual separator
        // (e.g. locked `wo` + `6` -> `wo'm` for 我们).
        if lastChunk.count == 1 {
            guard let consonants = vowelMaskConsonants[tail],
                  !lockedSegments.isEmpty || chunks.count > 1 else { return nil }
            let prefixParts = lockedSegments.map(\.pinyin) + chunks.dropLast().map(String.init)
            let base = prefixParts.joined(separator: "'")
            let expected = lockedSegments.count + chunks.dropLast().count + 1
            return (consonants.map { "\(base)'\($0)" }, expected)
        }

        // Case 2: Unsplit chunk `stem + tail` where `stem` is a valid full Mandarin syllable
        // (2..6 digits, e.g. `6464` = ming, `546` = jin, `7436` = shen).
        guard (3...7).contains(lastChunk.count) else { return nil }
        let stem = String(lastChunk.dropLast())
        guard Self.digitToSyllables[stem] != nil else { return nil }

        let prefixParts = lockedSegments.map(\.pinyin) + chunks.dropLast().map(String.init) + [stem]
        let base = prefixParts.joined(separator: "'")
        let expected = lockedSegments.count + chunks.dropLast().count + 2

        if let consonants = vowelMaskConsonants[tail] {
            return (consonants.map { "\(base)'\($0)" }, expected)
        }
        // If Rime already split right before the trailing digit (e.g. `644` -> `64 4`),
        // it already explored this abbreviation.
        let trimmedPreedit = rawPreedit.trimmingCharacters(in: .whitespaces)
        if trimmedPreedit.hasSuffix(" \(tail)") || trimmedPreedit.hasSuffix("'\(tail)") {
            return nil
        }
        return (["\(base)'\(tail)"], expected)
    }

    /// Returns vertical left-column candidate pinyin options for the current active segment.
    /// When `candidates` (the current ranked Rime / T9SentenceDecoder candidates) are provided,
    /// syllables appearing at the current segment position in top candidates are prioritized first
    /// for one-tap contextual segmentation.
    public func sidebarCandidates(from candidates: [Candidate] = []) -> [T9SyllableCandidate] {
        // Case 0: User tapped a specific syllable in the top preedit bar -> show alternatives for that exact segment.
        if let editIdx = editingSegmentIndex, cachedPreeditSegments.indices.contains(editIdx) {
            let seg = cachedPreeditSegments[editIdx]
            let options = Self.candidatesForExact(digits: seg.digits)
            if options.isEmpty {
                return [T9SyllableCandidate(pinyin: seg.text, digits: seg.digits, isSelected: true)]
            }
            return options.map { syl in
                T9SyllableCandidate(pinyin: syl, digits: seg.digits, isSelected: syl == seg.text)
            }
        }

        let trimmed = String(unlockedInput.drop(while: { $0 == "'" }))

        // Case 1: There are unlocked digits -> show candidate syllables for the leading unlocked chunk.
        if !trimmed.isEmpty {
            let chunk = String(trimmed.prefix(while: { $0 != "'" }))
            guard !chunk.isEmpty else { return [] }
            let staticList = Self.candidatesForPrefix(of: chunk)
            guard !candidates.isEmpty else { return staticList }

            var boosted: [T9SyllableCandidate] = []
            var seen = Set<String>()
            if let pref = unpinnedPreference,
               chunk.hasPrefix(pref.digits),
               seen.insert(pref.pinyin).inserted {
                boosted.append(T9SyllableCandidate(pinyin: pref.pinyin, digits: pref.digits, isSelected: false))
            }
            let lockedCount = lockedSegments.count
            for item in candidates.prefix(12) {
                guard let comment = item.comment, !comment.isEmpty else { continue }
                let parts = comment.split(separator: " ")
                guard parts.count > lockedCount else { continue }
                var locksMatch = true
                for i in 0..<lockedCount where parts[i] != lockedSegments[i].pinyin[...] {
                    locksMatch = false
                    break
                }
                guard locksMatch else { continue }
                let syl = String(parts[lockedCount])
                let d = Self.digits(for: syl)
                guard !d.isEmpty, chunk.hasPrefix(d), seen.insert(syl).inserted else { continue }
                boosted.append(T9SyllableCandidate(pinyin: syl, digits: d, isSelected: false))
            }
            guard !boosted.isEmpty else { return staticList }
            for item in staticList where seen.insert(item.pinyin).inserted {
                boosted.append(item)
            }
            return boosted
        }

        // Case 2: All digits are locked -> show the last locked segment's alternatives with current selection highlighted.
        guard let last = lockedSegments.last else { return [] }
        let options = Self.candidatesForExact(digits: last.digits)
        if options.isEmpty {
            return [T9SyllableCandidate(pinyin: last.pinyin, digits: last.digits, isSelected: true)]
        }
        return options.map { syl in
            T9SyllableCandidate(pinyin: syl, digits: last.digits, isSelected: syl == last.pinyin)
        }
    }

    /// Handles tapping a syllable in the left-column pinyin sidebar:
    /// - If unlocked digits remain: locks the chosen prefix and auto-advances to the remaining digits.
    /// - If all digits were already locked: tapping the highlighted syllable unlocks it; tapping another replaces it.
    public func selectSidebarCandidate(_ candidate: T9SyllableCandidate) {
        // Case 0: Mid-sentence edit triggered by tapping a syllable in the top preedit bar.
        if let editIdx = editingSegmentIndex, cachedPreeditSegments.indices.contains(editIdx) {
            editingSegmentIndex = nil
            unpinnedPreference = nil
            if editIdx < lockedSegments.count {
                // Replace an already-locked segment in place, preserving everything after it.
                let existing = lockedSegments[editIdx]
                lockedSegments[editIdx] = T9LockedSegment(digits: existing.digits, pinyin: candidate.pinyin)
                return
            }
            // Lock prefix segments 0..<editIdx at their displayed readings, lock editIdx to the chosen pinyin,
            // and keep all subsequent segments as unlocked digits for Rime/decoder re-ranking.
            var newLocked: [T9LockedSegment] = []
            var newSeparators: [Bool] = []
            for idx in 0..<editIdx {
                let seg = cachedPreeditSegments[idx]
                newLocked.append(T9LockedSegment(digits: seg.digits, pinyin: seg.text))
                newSeparators.append(false)
            }
            let target = cachedPreeditSegments[editIdx]
            newLocked.append(T9LockedSegment(digits: target.digits, pinyin: candidate.pinyin))
            newSeparators.append(false)
            let remainingDigits = cachedPreeditSegments[(editIdx + 1)...].map(\.digits).joined()
            lockedSegments = newLocked
            lockedTrailingSeparators = newSeparators
            unlockedInput = remainingDigits
            unlockedTouches = Array(repeating: nil, count: remainingDigits.count)
            return
        }

        let leadingSepCount = unlockedInput.prefix(while: { $0 == "'" }).count
        let trimmed = String(unlockedInput.dropFirst(leadingSepCount))

        if trimmed.isEmpty {
            guard let last = lockedSegments.last else { return }
            if candidate.isSelected {
                // Toggle off lock -> restore digits so user can re-pick or backspace,
                // remembering the previously chosen syllable so reading doesn't snap back.
                lockedSegments.removeLast()
                _ = lockedTrailingSeparators.popLast()
                unpinnedPreference = last
                unlockedInput = last.digits
                unlockedTouches = Array(repeating: nil, count: last.digits.count)
            } else {
                unpinnedPreference = nil
                lockedSegments[lockedSegments.count - 1] = T9LockedSegment(
                    digits: last.digits,
                    pinyin: candidate.pinyin
                )
            }
            return
        }

        unpinnedPreference = nil

        let consumeCount = min(candidate.digits.count, trimmed.count)
        guard consumeCount > 0 else { return }
        let consumedDigits = String(trimmed.prefix(consumeCount))
        let afterConsumed = trimmed.dropFirst(consumeCount)
        let hadSeparator = afterConsumed.first == "'"
        let trailingSepCount = afterConsumed.prefix(while: { $0 == "'" }).count
        let remainder = afterConsumed.dropFirst(trailingSepCount)
        lockedSegments.append(T9LockedSegment(digits: consumedDigits, pinyin: candidate.pinyin))
        lockedTrailingSeparators.append(hadSeparator && !remainder.isEmpty)
        unlockedInput = String(remainder)
        let totalDrop = leadingSepCount + consumeCount + trailingSepCount
        if unlockedTouches.count >= totalDrop {
            unlockedTouches.removeFirst(totalDrop)
        } else {
            unlockedTouches = Array(repeating: nil, count: unlockedInput.count)
        }
    }

    /// Backspace always unlocks the most recently locked syllable first (restoring its digits
    /// in front of any remaining unlocked digits), and deletes trailing unlocked digits only
    /// when no locked syllables remain.
    /// Returns `true` if the session still has active input.
    @discardableResult
    public func backspace() -> Bool {
        editingSegmentIndex = nil
        if let last = lockedSegments.popLast() {
            unpinnedPreference = last
            let hadSeparator = lockedTrailingSeparators.popLast() ?? false
            if hadSeparator && !unlockedInput.isEmpty && unlockedInput.first != "'" {
                unlockedInput = last.digits + "'" + unlockedInput
                unlockedTouches = Array(repeating: nil, count: last.digits.count + 1) + unlockedTouches
            } else {
                unlockedInput = last.digits + unlockedInput
                unlockedTouches = Array(repeating: nil, count: last.digits.count) + unlockedTouches
            }
            return !isEmpty
        }
        if !unlockedInput.isEmpty {
            unlockedInput.removeLast()
            if !unlockedTouches.isEmpty {
                unlockedTouches.removeLast()
            }
            if let pref = unpinnedPreference {
                let trimmed = unlockedInput.drop(while: { $0 == "'" })
                if !trimmed.hasPrefix(pref.digits) {
                    unpinnedPreference = nil
                }
            }
            return !isEmpty
        }
        unpinnedPreference = nil
        return false
    }

    /// Stably promotes candidates whose reading at the active unlocked position matches
    /// `unpinnedPreference` so backspacing off a locked syllable keeps the user's chosen
    /// reading at the top until a new key is typed.
    public func applyingUnpinnedPreference(to candidates: [Candidate]) -> [Candidate] {
        guard let pref = unpinnedPreference, candidates.count > 1 else { return candidates }
        let trimmed = unlockedInput.drop(while: { $0 == "'" })
        guard trimmed.hasPrefix(pref.digits) else { return candidates }
        let targetIdx = lockedSegments.count
        var preferred: [Candidate] = []
        var others: [Candidate] = []
        preferred.reserveCapacity(min(candidates.count, 8))
        others.reserveCapacity(candidates.count)
        for item in candidates {
            if let comment = item.comment, !comment.isEmpty {
                let parts = comment.split(separator: " ")
                if parts.count > targetIdx && parts[targetIdx] == pref.pinyin[...] {
                    var locksMatch = true
                    for i in 0..<targetIdx where parts[i] != lockedSegments[i].pinyin[...] {
                        locksMatch = false
                        break
                    }
                    if locksMatch {
                        preferred.append(item)
                        continue
                    }
                }
            }
            others.append(item)
        }
        guard !preferred.isEmpty else { return candidates }
        return preferred + others
    }

    /// Consumes leading T9 digits corresponding to a partially committed sentence prefix
    /// (given its space-separated pinyin reading, e.g. `"ni chi"`), leaving the remaining
    /// digits in the session so decoding continues seamlessly with updated context.
    /// Returns `true` if remaining input is still active in the session.
    @discardableResult
    public func consumeLeadingDigits(forReading reading: String?) -> Bool {
        editingSegmentIndex = nil
        unpinnedPreference = nil
        guard let reading, !reading.isEmpty else {
            reset()
            return false
        }
        let targetDigits = Self.digits(for: reading)
        guard !targetDigits.isEmpty else {
            reset()
            return false
        }

        var remainingToConsume = targetDigits.count
        var newLocked: [T9LockedSegment] = []
        var newSeps: [Bool] = []
        var unlockedPrefixToPrepend = ""

        for (idx, seg) in lockedSegments.enumerated() {
            if remainingToConsume <= 0 {
                newLocked.append(seg)
                newSeps.append(idx < lockedTrailingSeparators.count ? lockedTrailingSeparators[idx] : false)
            } else if remainingToConsume >= seg.digits.count {
                remainingToConsume -= seg.digits.count
            } else {
                // Partial split inside a locked segment: unlock its remainder.
                let leftover = String(seg.digits.dropFirst(remainingToConsume))
                unlockedPrefixToPrepend += leftover
                remainingToConsume = 0
            }
        }

        let newUnlocked = unlockedPrefixToPrepend + unlockedInput
        var idx = newUnlocked.startIndex
        while remainingToConsume > 0 && idx < newUnlocked.endIndex {
            let ch = newUnlocked[idx]
            if ("2"..."9").contains(ch) {
                remainingToConsume -= 1
            }
            idx = newUnlocked.index(after: idx)
        }
        // Strip leading manual separators left immediately after the consumed prefix.
        while idx < newUnlocked.endIndex && newUnlocked[idx] == "'" {
            idx = newUnlocked.index(after: idx)
        }
        let tail = String(newUnlocked[idx...])

        lockedSegments = newLocked
        lockedTrailingSeparators = newSeps
        unlockedInput = tail
        unlockedTouches = Array(repeating: nil, count: tail.count)
        cachedPreeditSegments.removeAll()
        return !isEmpty
    }

    /// Re-synchronizes session after Rime commits a partial candidate and leaves a remaining preedit.
    public func syncAfterRimePartialCommit(remainingRimePreedit: String) {
        editingSegmentIndex = nil
        unpinnedPreference = nil
        // Strip already-selected leading ideographic prefix (e.g. "你好 wo'64" or "你好wo'64")
        // so locked lowercase pinyin immediately following committed Chinese is preserved.
        let asciiTail = String(remainingRimePreedit.drop(while: { !$0.isASCII }))
        let cleaned = asciiTail
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "'"))
        if cleaned.isEmpty {
            reset()
            return
        }

        // Parse remaining Rime preedit (mix of lowercase pinyin segments and digit segments)
        lockedSegments.removeAll()
        lockedTrailingSeparators.removeAll()
        var pendingUnlocked: [String] = []
        let parts = cleaned.split(separator: "'", omittingEmptySubsequences: true)
        for part in parts {
            let s = String(part)
            if s.allSatisfy({ ("a"..."z").contains($0) }) {
                if pendingUnlocked.isEmpty {
                    lockedSegments.append(T9LockedSegment(digits: Self.digits(for: s), pinyin: s))
                    lockedTrailingSeparators.append(false)
                } else {
                    pendingUnlocked.append(Self.digits(for: s))
                }
            } else {
                let digitOnly = String(s.filter { ("2"..."9").contains($0) })
                if !digitOnly.isEmpty {
                    pendingUnlocked.append(digitOnly)
                }
            }
        }
        unlockedInput = pendingUnlocked.joined(separator: "'")
        unlockedTouches = Array(repeating: nil, count: unlockedInput.count)
    }

    // MARK: - Static Mandarin Pinyin & T9 Mapping Tables

    public static func digits(for pinyin: String) -> String {
        var out = ""
        out.reserveCapacity(pinyin.count)
        for ch in pinyin.lowercased() {
            if let d = letterToDigit[ch] {
                out.append(d)
            }
        }
        return out
    }

    private static let letterToDigit: [Character: Character] = [
        "a": "2", "b": "2", "c": "2",
        "d": "3", "e": "3", "f": "3",
        "g": "4", "h": "4", "i": "4",
        "j": "5", "k": "5", "l": "5",
        "m": "6", "n": "6", "o": "6",
        "p": "7", "q": "7", "r": "7", "s": "7",
        "t": "8", "u": "8", "v": "8",
        "w": "9", "x": "9", "y": "9", "z": "9",
    ]

    /// Preferred single-letter fallbacks per digit (ordered by Mandarin initial frequency).
    private static let digitSingleLetters: [Character: [String]] = [
        "2": ["c", "b", "a"],
        "3": ["d", "f", "e"],
        "4": ["g", "h", "i"],
        "5": ["j", "l", "k"],
        "6": ["n", "m", "o"],
        "7": ["s", "q", "r", "p"],
        "8": ["t", "u", "v"],
        "9": ["z", "y", "w", "x"],
    ]

    /// Complete standard Mandarin pinyin syllables (410+ valid syllables).
    static let allMandarinSyllables: [String] = [
        "a", "ai", "an", "ang", "ao",
        "ba", "bai", "ban", "bang", "bao", "bei", "ben", "beng", "bi", "bian", "biao", "bie", "bin", "bing", "bo", "bu",
        "ca", "cai", "can", "cang", "cao", "ce", "cen", "ceng", "cha", "chai", "chan", "chang", "chao", "che", "chen", "cheng", "chi", "chong", "chou", "chu", "chua", "chuai", "chuan", "chuang", "chui", "chun", "chuo", "ci", "cong", "cou", "cu", "cuan", "cui", "cun", "cuo",
        "da", "dai", "dan", "dang", "dao", "de", "dei", "den", "deng", "di", "dia", "dian", "diao", "die", "ding", "diu", "dong", "dou", "du", "duan", "dui", "dun", "duo",
        "e", "ei", "en", "eng", "er",
        "fa", "fan", "fang", "fei", "fen", "feng", "fo", "fou", "fu",
        "ga", "gai", "gan", "gang", "gao", "ge", "gei", "gen", "geng", "gong", "gou", "gu", "gua", "guai", "guan", "guang", "gui", "gun", "guo",
        "ha", "hai", "han", "hang", "hao", "he", "hei", "hen", "heng", "hong", "hou", "hu", "hua", "huai", "huan", "huang", "hui", "hun", "huo",
        "ji", "jia", "jian", "jiang", "jiao", "jie", "jin", "jing", "jiong", "jiu", "ju", "juan", "jue", "jun",
        "ka", "kai", "kan", "kang", "kao", "ke", "kei", "ken", "keng", "kong", "kou", "ku", "kua", "kuai", "kuan", "kuang", "kui", "kun", "kuo",
        "la", "lai", "lan", "lang", "lao", "le", "lei", "leng", "li", "lia", "lian", "liang", "liao", "lie", "lin", "ling", "liu", "lo", "long", "lou", "lu", "luan", "lue", "lun", "luo", "lv", "lve",
        "ma", "mai", "man", "mang", "mao", "me", "mei", "men", "meng", "mi", "mian", "miao", "mie", "min", "ming", "miu", "mo", "mou", "mu",
        "na", "nai", "nan", "nang", "nao", "ne", "nei", "nen", "neng", "ni", "nian", "niang", "niao", "nie", "nin", "ning", "niu", "nong", "nou", "nu", "nuan", "nue", "nun", "nuo", "nv", "nve",
        "o", "ou",
        "pa", "pai", "pan", "pang", "pao", "pei", "pen", "peng", "pi", "pian", "piao", "pie", "pin", "ping", "po", "pou", "pu",
        "qi", "qia", "qian", "qiang", "qiao", "qie", "qin", "qing", "qiong", "qiu", "qu", "quan", "que", "qun",
        "ran", "rang", "rao", "re", "ren", "reng", "ri", "rong", "rou", "ru", "rua", "ruan", "rui", "run", "ruo",
        "sa", "sai", "san", "sang", "sao", "se", "sen", "seng", "sha", "shai", "shan", "shang", "shao", "she", "shei", "shen", "sheng", "shi", "shou", "shu", "shua", "shuai", "shuan", "shuang", "shui", "shun", "shuo", "si", "song", "sou", "su", "suan", "sui", "sun", "suo",
        "ta", "tai", "tan", "tang", "tao", "te", "tei", "teng", "ti", "tian", "tiao", "tie", "ting", "tong", "tou", "tu", "tuan", "tui", "tun", "tuo",
        "wa", "wai", "wan", "wang", "wei", "wen", "weng", "wo", "wu",
        "xi", "xia", "xian", "xiang", "xiao", "xie", "xin", "xing", "xiong", "xiu", "xu", "xuan", "xue", "xun",
        "ya", "yan", "yang", "yao", "ye", "yi", "yin", "ying", "yo", "yong", "you", "yu", "yuan", "yue", "yun",
        "za", "zai", "zan", "zang", "zao", "ze", "zei", "zen", "zeng", "zha", "zhai", "zhan", "zhang", "zhao", "zhe", "zhei", "zhen", "zheng", "zhi", "zhong", "zhou", "zhu", "zhua", "zhuai", "zhuan", "zhuang", "zhui", "zhun", "zhuo", "zi", "zong", "zou", "zu", "zuan", "zui", "zun", "zuo",
    ]

    /// High-frequency Mandarin syllables ranked first so common syllables (ni, hao, wo, shi, de...) win ties.
    private static let frequencyRank: [String: Int] = {
        let ordered: [String] = [
            "de", "shi", "yi", "bu", "le", "wo", "ni", "zhe", "you", "ta",
            "zai", "ren", "he", "ge", "jiu", "shuo", "hao", "dao", "yao", "hui",
            "ke", "neng", "wei", "zhong", "guo", "men", "zi", "zhi", "qi", "qu",
            "lai", "xiang", "kan", "mei", "duo", "da", "xiao", "shang", "xia", "tian",
            "nian", "shi", "ji", "fa", "she", "xing", "cheng", "gong", "zuo", "dian",
            "hua", "xin", "ming", "ben", "ru", "shu", "shui", "xian", "xi", "an",
            "gao", "han", "gan", "mi", "ma", "na", "ba", "ma", "ne", "a",
            "ai", "er", "wu", "yu", "li", "di", "ti", "tu", "du", "lu",
            "zhu", "chu", "shu", "su", "zu", "cu", "fu", "mu", "nu", "gu",
            "hu", "ku", "pu", "ru", "bo", "mo", "fo", "po", "ge", "me",
            "ze", "ce", "se", "re", "te", "le", "bi", "pi", "ji", "si",
            "ci", "ri", "chi", "bai", "dai", "gai", "hai", "kai", "lai", "mai",
            "nai", "pai", "sai", "tai", "wai", "zai", "chai", "shai", "zhai",
            "ban", "can", "dan", "fan", "gan", "han", "kan", "lan", "man", "nan",
            "pan", "ran", "san", "tan", "wan", "yan", "zan", "chan", "shan", "zhan",
            "bang", "cang", "dang", "fang", "gang", "hang", "kang", "lang", "mang", "nang",
            "pang", "rang", "sang", "tang", "wang", "yang", "zang", "chang", "shang", "zhang",
            "bao", "cao", "dao", "gao", "hao", "kao", "lao", "mao", "nao", "pao",
            "rao", "sao", "tao", "yao", "zao", "chao", "shao", "zhao",
            "bei", "fei", "gei", "hei", "lei", "mei", "nei", "pei", "wei", "zei",
            "ben", "fen", "gen", "hen", "ken", "men", "nen", "pen", "ren", "sen", "wen", "zen", "chen", "shen", "zhen",
            "beng", "ceng", "deng", "feng", "geng", "heng", "keng", "leng", "meng", "neng", "peng", "reng", "seng", "teng", "weng", "zeng", "cheng", "sheng", "zheng",
            "bian", "dian", "jian", "lian", "mian", "nian", "pian", "qian", "tian", "xian",
            "biao", "diao", "jiao", "liao", "miao", "niao", "piao", "qiao", "tiao", "xiao",
            "bie", "die", "jie", "lie", "mie", "nie", "pie", "qie", "tie", "xie",
            "bin", "jin", "lin", "min", "nin", "pin", "qin", "xin", "yin",
            "bing", "ding", "jing", "ling", "ming", "ning", "ping", "qing", "ting", "xing", "ying",
            "dong", "gong", "hong", "kong", "long", "nong", "rong", "song", "tong", "yong", "zong", "chong", "zhong",
            "dou", "gou", "hou", "kou", "lou", "mou", "pou", "rou", "sou", "tou", "you", "zou", "chou", "shou", "zhou",
            "dui", "gui", "hui", "kui", "rui", "sui", "tui", "zui", "chui", "shui", "zhui",
            "dun", "gun", "hun", "kun", "lun", "run", "sun", "tun", "xun", "yun", "zun", "chun", "shun", "zhun",
            "duo", "guo", "huo", "kuo", "luo", "nuo", "ruo", "suo", "tuo", "zuo", "chuo", "shuo", "zhuo",
            "jia", "lia", "qia", "xia", "ya", "gua", "hua", "kua", "shua", "zhua",
            "jiang", "liang", "niang", "qiang", "xiang", "guang", "huang", "kuang", "shuang", "zhuang",
            "jiu", "liu", "miu", "niu", "qiu", "xiu", "diu",
            "ju", "qu", "xu", "lv", "nv",
            "juan", "quan", "xuan", "yuan", "duan", "guan", "huan", "kuan", "luan", "nuan", "ruan", "suan", "tuan", "zuan", "chuan", "shuan", "zhuan",
            "jue", "que", "xue", "yue", "lue", "nue",
            "jun", "qun",
            "ou", "ao", "ang", "eng", "en", "ei", "o", "e", "yo",
        ]
        var map: [String: Int] = [:]
        for (idx, syl) in ordered.enumerated() where map[syl] == nil {
            map[syl] = ordered.count - idx
        }
        return map
    }()

    private static let digitToSyllables: [String: [String]] = {
        var map: [String: [String]] = [:]
        for syl in allMandarinSyllables {
            let d = digits(for: syl)
            map[d, default: []].append(syl)
        }
        for (k, list) in map {
            map[k] = list.sorted { a, b in
                let ra = frequencyRank[a] ?? 0
                let rb = frequencyRank[b] ?? 0
                if ra != rb { return ra > rb }
                return a < b
            }
        }
        return map
    }()

    private static func syllableWeight(_ syl: String) -> Int {
        let base = frequencyRank[syl] ?? 1
        // Quadratic in length so fewer, longer valid syllables (e.g. "hao") strictly beat fragmented splits ("g a o").
        return syl.count * syl.count * 400 + base
    }

    /// DP segmentation of a pure digit chunk (`2-9`) into the best Mandarin pinyin sequence.
    static func bestPinyinSegmentation(for digitsChunk: String) -> [String] {
        let chars = Array(digitsChunk)
        let n = chars.count
        guard n > 0 else { return [] }

        // dpScore[i] = best score for prefix chars[0..<i], dpTokens[i] = best token sequence
        var dpScore = Array(repeating: Int.min / 4, count: n + 1)
        var dpTokens = Array(repeating: [String](), count: n + 1)
        dpScore[0] = 0

        for i in 0..<n {
            guard dpScore[i] > Int.min / 8 else { continue }
            let maxLen = min(6, n - i)
            var matchedFull = false

            for len in 1...maxLen {
                let sub = String(chars[i..<(i + len)])
                if let bestSyl = digitToSyllables[sub]?.first {
                    matchedFull = true
                    // Prefer longer complete syllables & higher frequency
                    let score = dpScore[i] + syllableWeight(bestSyl)
                    if score > dpScore[i + len] {
                        dpScore[i + len] = score
                        dpTokens[i + len] = dpTokens[i] + [bestSyl]
                    }
                }
            }

            // Always allow single-letter initial fallback (e.g. partial typing "zh" or "h") with lower score
            let ch = chars[i]
            if let fallback = digitSingleLetters[ch]?.first {
                let fallbackScore = dpScore[i] + (matchedFull ? 50 : 120)
                if fallbackScore > dpScore[i + 1] {
                    dpScore[i + 1] = fallbackScore
                    dpTokens[i + 1] = dpTokens[i] + [fallback]
                }
            }
        }

        return dpTokens[n]
    }

    private static func candidatesForExact(digits: String) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        if let exact = digitToSyllables[digits] {
            for s in exact where seen.insert(s).inserted {
                result.append(s)
            }
        }
        if digits.count == 1, let ch = digits.first, let singles = digitSingleLetters[ch] {
            for s in singles where seen.insert(s).inserted {
                result.append(s)
            }
        }
        return result
    }

    /// Returns candidate syllables for prefixes of `chunk` ordered by:
    /// 1. Longest valid full Mandarin syllables first (favoring prefixes that leave a valid segmentation),
    /// 2. Shorter valid full syllables,
    /// 3. Single-letter initials for the first digit (so users can always pick an initial abbreviation).
    private static func candidatesForPrefix(of chunk: String) -> [T9SyllableCandidate] {
        let chars = Array(chunk)
        let maxLen = min(6, chars.count)
        var result: [T9SyllableCandidate] = []
        var seen = Set<String>()

        // Full Mandarin syllables from longest prefix down to 1
        for len in stride(from: maxLen, through: 1, by: -1) {
            let prefix = String(chars[0..<len])
            if let syllables = digitToSyllables[prefix] {
                for syl in syllables where seen.insert(syl).inserted {
                    result.append(T9SyllableCandidate(pinyin: syl, digits: prefix, isSelected: false))
                }
            }
        }

        // Single-letter initials for the first digit (if not already present as a 1-letter vowel syllable)
        if let firstChar = chars.first, let singles = digitSingleLetters[firstChar] {
            let firstStr = String(firstChar)
            for letter in singles where seen.insert(letter).inserted {
                result.append(T9SyllableCandidate(pinyin: letter, digits: firstStr, isSelected: false))
            }
        }

        return result
    }
}

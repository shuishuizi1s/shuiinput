import Foundation

/// Only a word just typed on this keyboard can be replaced. No document text is stored.
public struct EnglishCorrectionSession {
    public struct Edit: Equatable {
        public let deleteCount: Int
        public let insertion: String

        fileprivate init(from old: String, to new: String) {
            let common = old.commonPrefix(with: new).count
            deleteCount = old.count - common
            insertion = String(new.dropFirst(common))
        }
    }

    private var typed = ""
    private var touches: [LetterTouch?] = []
    private var documentID: UUID?
    private var undo: (original: String, replacement: String)?

    public init() {}

    /// Only these states can consume a delimiter or change a backspace into an undo.
    public var hasPendingEdit: Bool { !typed.isEmpty || undo != nil }

    public mutating func record(letter: String, in document: UUID, touch: LetterTouch? = nil) {
        if documentID != document || undo != nil { self = Self() }
        documentID = document
        if typed.count <= 24 {
            typed.append(letter)
            touches.append(touch)
        }
    }

    public mutating func finish(
        delimiter: String, before: @autoclosure () -> String?, after: @autoclosure () -> String?, in document: UUID,
        strength: CorrectionStrength = .standard,
        guessesIfMisspelled: (String) -> [String]?
    ) -> Edit? {
        defer { touches.removeAll(keepingCapacity: true) }
        let word = typed
        typed = ""
        undo = nil
        guard strength != .off, documentID == document, (3...24).contains(word.utf8.count),
              word.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }),
              word.dropFirst().allSatisfy(\.isLowercase),
              let replacement = replacement(for: word, before: before, after: after,
                                            strength: strength, checker: guessesIfMisspelled) else { return nil }
        undo = (word, replacement + delimiter)
        return Edit(from: word, to: replacement + delimiter)
    }

    public mutating func backspace(before: String, in document: UUID) -> Edit? {
        if documentID == document, !typed.isEmpty, before.hasSuffix(typed) {
            typed.removeLast()
            _ = touches.popLast()
            return nil
        }
        defer { self = Self() }
        guard documentID == document, let undo, before.hasSuffix(undo.replacement),
              Self.isBoundary(before.dropLast(undo.replacement.count).last) else { return nil }
        return Edit(from: undo.replacement, to: undo.original)
    }

    private static func isBoundary(_ ch: Character?) -> Bool {
        guard let ch else { return true }
        return ch.isWhitespace || ",!?;:，。！？；：()（）“”\"".contains(ch)
    }

    private func replacement(for word: String, before: () -> String?, after: () -> String?,
                             strength: CorrectionStrength, checker: (String) -> [String]?) -> String? {
        let lower = word.lowercased()
        guard let dictionary = SymSpell.english else { return nil }
        let depth = strength == .enhanced && lower.count >= 7 ? 2 : 1
        let matches = dictionary.lookup(lower, maxEditDistance: depth)
        // Only consult the host document and UITextChecker for a possible replacement.
        guard let first = matches.first, first.distance > 0,
              let before = before(), before.hasSuffix(word),
              Self.isBoundary(before.dropLast(word.count).last), Self.isBoundary(after()?.first),
              let guesses = checker(word) else { return nil }

        let options = guesses.prefix(6).map { $0.lowercased() }
        let prefix = before.dropLast(word.count)
        let previous = prefix.reversed().drop(while: { $0.isWhitespace && !$0.isNewline })
            .prefix(24).prefix(while: { $0.isASCII && $0.isLetter }).reversed()
        let context = String(previous).lowercased()
        let raw = Array(lower.utf8)
        var ranked: [(word: String, score: Double)] = []
        for match in matches where match.term.count >= 2 {
            let candidate = Array(match.term.utf8)
            let systemRank = options.firstIndex(of: match.term)
            let pair = dictionary.frequency(after: context, of: match.term)
            let contextBonus = pair > 0 ? min(4, log10(Double(pair)) - 4) : 0
            var score = log10(Double(max(1, match.count))) * 0.55 + contextBonus
            if let rank = systemRank { score += rank == 0 ? 2.0 : 1.0 / Double(rank) }
            var reliable = false
            if match.distance == 2 {
                guard systemRank == 0 || pair > 0 else { continue }
            } else if raw.count == candidate.count {
                let changes = raw.indices.filter { raw[$0] != candidate[$0] }
                if changes.count == 2 {
                    score += 3 // transposed letters
                    reliable = true
                } else if let i = changes.first,
                          let proximity = LetterTouch.proximity(from: raw[i], to: candidate[i],
                              at: touches.indices.contains(i) ? touches[i] : nil) {
                    score += 1.5 + 2.5 * proximity
                    reliable = proximity > 0.45
                } else if systemRank != 0 && pair == 0 { continue }
            } else {
                let longer = raw.count > candidate.count ? raw : candidate
                let i = zip(raw, candidate).prefix(while: ==).count
                let doubled = i > 0 && longer[i] == longer[i - 1]
                score += doubled ? 1.3 : 0
                reliable = doubled
            }

            if strength == .conservative && !(reliable && systemRank == 0 || pair > 0) { continue }
            if strength != .enhanced && !reliable && systemRank == nil && pair == 0 { continue }
            if word.first?.isUppercase == true && systemRank == nil && pair == 0 { continue }
            ranked.append((match.term, score))
        }
        ranked.sort { $0.score > $1.score }
        let margin = strength == .conservative ? 1.1 : (strength == .standard ? 0.35 : 0)
        guard let best = ranked.first, best.score >= 4.3,
              ranked.count == 1 || best.score - ranked[1].score >= margin else { return nil }
        return word.first?.isUppercase == true ? best.word.capitalized : best.word
    }
}

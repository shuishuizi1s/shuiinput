import Foundation

public extension CompositionState {
    /// The spelling hint is supplied by script_translator. Only promote a real
    /// Rime candidate so selection and user-dictionary learning keep working.
    func correctingPinyin(strength: CorrectionStrength, touches: [LetterTouch?]) -> CompositionState {
        guard strength == .standard || strength == .enhanced, committedText == nil,
              !preedit.contains("'"),
              let first = candidates.first?.comment else { return self }
        let raw = Array(preedit.filter { $0 != " " }.utf8)
        guard (4...48).contains(raw.count), raw.allSatisfy({ (97...122).contains($0) }) else { return self }
        let best = Array(first.filter { $0 != " " }.utf8)
        // Exact reading, an abbreviation awaiting completion, or a partial selection.
        guard !best.starts(with: raw), !raw.starts(with: best) else { return self }
        let enhanced = strength == .enhanced
        var winner = 0
        var bestScore = 0.0
        for (rank, item) in candidates.prefix(enhanced ? 12 : 6).enumerated() {
            guard let hint = item.comment else { continue }
            let spelling = Array(hint.filter { $0 != " " }.utf8)
            guard raw.count == spelling.count else { continue }
            let changes = raw.indices.filter { raw[$0] != spelling[$0] }
            if changes.isEmpty { winner = rank; break }
            var score = 0.0
            if changes.count == 2, changes[1] == changes[0] + 1,
               raw[changes[0]] == spelling[changes[1]], raw[changes[1]] == spelling[changes[0]] {
                score = 2.5
            } else if changes.count == 1, let i = changes.first,
                      let proximity = LetterTouch.proximity(from: raw[i], to: spelling[i],
                          at: touches.count == raw.count ? touches[i] : nil) {
                score = 1.5 + (enhanced ? 2.0 : 1.3) * proximity
            } else { continue }
            score -= Double(rank) * (enhanced ? 0.09 : 0.18)
            if score > bestScore { bestScore = score; winner = rank }
        }
        guard winner != 0 else { return self }
        var items = candidates
        items.insert(items.remove(at: winner), at: 0)
        return CompositionState(preedit: preedit, candidates: items, hasMoreCandidates: hasMoreCandidates)
    }

    var correctionReading: String? {
        guard let hint = candidates.first?.comment else { return nil }
        let raw = preedit.filter { $0 != " " }
        let code = hint.filter { $0 != " " }
        guard !raw.isEmpty, !code.isEmpty, !code.hasPrefix(raw),
              raw.count == code.count || (raw.count == code.count + 1 && raw.hasPrefix(code)),
              raw.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        return hint
    }

    func expandedCandidates(_ page: [Candidate]) -> [Candidate] {
        guard !page.isEmpty else { return candidates }
        if candidates.contains(where: { $0.isRecalledSentence || $0.isT9Sentence || $0.isT9Abbreviation || $0.isT9TypoCorrection || $0.isT9Learned || $0.isMixedEnglish || $0.isSentenceFinalParticle }) {
            let visible = Set(candidates.map(\.text))
            return candidates + page.filter { !visible.contains($0.text) }
        }
        guard let winner = candidates.first, winner.index > 0,
              let index = page.firstIndex(where: { $0.index == winner.index }) else { return page }
        var result = page
        result.insert(result.remove(at: index), at: 0)
        return result
    }
}

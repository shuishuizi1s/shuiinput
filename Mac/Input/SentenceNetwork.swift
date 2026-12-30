import CoreML
import Foundation
import ShuiShuiLogic

/// Owned exclusively by DeviceLanguageModel. The graph never returns B × T × V logits.
final class SentenceNetwork {
    private let model: MLModel
    private let characters: [Unicode.Scalar]
    private let ids: [Unicode.Scalar: Int32]
    private var buffers = [Int: MLMultiArray]()

    init(url: URL, computeUnits: MLComputeUnits = .cpuAndNeuralEngine) throws {
        let config = MLModelConfiguration()
        config.computeUnits = computeUnits
        model = try MLModel(contentsOf: url, configuration: config)
        let description = model.modelDescription
        guard let metadata = description.metadata[.creatorDefinedKey] as? [String: String],
              metadata["contract"] == "ShuiNext.v2", let text = metadata["characters"],
              description.inputDescriptionsByName["packed"]?.multiArrayConstraint?.dataType == .int32,
              description.outputDescriptionsByName["tokenScores"] != nil,
              description.outputDescriptionsByName["nextLogits"] != nil else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let scalars = Array(text.unicodeScalars)
        guard scalars.count == 5628, Set(scalars).count == scalars.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        characters = scalars
        ids = Dictionary(uniqueKeysWithValues: scalars.enumerated().map { ($1, Int32($0 + 4)) })
    }

    // Packed channels are input ID, shifted target ID, next-position selector.
    // Right padding is invisible to causal attention at every scored position.
    private func predict(_ rows: [[Int32]], length: Int, feature: String) throws -> MLMultiArray {
        let batch = rows.count == 1 ? 1 : 6
        let key = batch * length
        let input: MLMultiArray
        if let buffer = buffers[key] {
            input = buffer
        } else {
            input = try MLMultiArray(shape: [NSNumber(value: batch), NSNumber(value: length), 3], dataType: .int32)
            buffers[key] = input
        }
        input.withUnsafeMutableBufferPointer(ofType: Int32.self) { ptr, _ in
            ptr.update(repeating: 0)
            for (i, row) in rows.enumerated() {
                for j in 0..<min(length, row.count) {
                    let base = (i * length + j) * 3
                    ptr[base] = row[j]
                    if j + 1 < row.count { ptr[base + 1] = row[j + 1] }
                    if batch == 1 && j == row.count - 1 { ptr[base + 2] = 1 }
                }
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: ["packed": input])
        let result = try model.prediction(from: provider)
        guard let output = result.featureValue(for: feature)?.multiArrayValue,
              output.dataType == .float32 else { throw CocoaError(.fileReadCorruptFile) }
        return output
    }

    func rerank(_ items: [Candidate], pool: [Candidate], context: String) throws -> [Candidate] {
        guard let first = items.first, first == pool.first else { return items }
        var candidates = [Candidate]()
        var encoded = [[Int32]]()
        for item in pool {
            let sequence = item.text.unicodeScalars.compactMap { ids[$0] }
            guard (1...24).contains(sequence.count), sequence.count == item.text.unicodeScalars.count else {
                if item == first { return items }
                continue
            }
            candidates.append(item)
            encoded.append(sequence)
            if candidates.count == 6 { break }
        }
        guard candidates.count >= 2, let longest = encoded.map(\.count).max() else { return items }
        let length = longest + context.unicodeScalars.count > 16 ? 24 : 16
        let history = context.unicodeScalars.suffix(length - longest).map { ids[$0] ?? 3 }
        let prefix: [Int32] = [1] + history
        let output = try predict(encoded.map { prefix + $0 }, length: length, feature: "tokenScores")
        guard output.shape.map(\.intValue) == [6, length] else { throw CocoaError(.fileReadCorruptFile) }
        // The first target follows BOS + history. Never score the prefix or padding.
        var scores = [Double]()
        for (row, seq) in encoded.enumerated() {
            var sum = 0.0
            for t in history.count..<(history.count + seq.count) {
                sum += output[[NSNumber(value: row), NSNumber(value: t)]].doubleValue
            }
            guard sum.isFinite else { return items }
            scores.append(sum / Double(seq.count))
        }
        return Self.promote(items, candidates: candidates, scores: scores)
    }

    static func promote(_ items: [Candidate], candidates: [Candidate], scores: [Double]) -> [Candidate] {
        guard let base = scores.first, items.first == candidates.first,
              scores.count == candidates.count, scores.allSatisfy(\.isFinite) else { return items }
        // Conservative starting thresholds in nats per character. Local rank breaks close calls.
        var threshold = base + 0.20
        var winner = 0
        for i in scores.indices.dropFirst() {
            let adjusted = scores[i] - 0.04 * Double(i)
            if adjusted > threshold { threshold = adjusted; winner = i }
        }
        guard winner != 0 else { return items }
        let chosen = candidates[winner]
        return [chosen] + items.filter { $0.index != chosen.index && $0.text != chosen.text }
    }

    func predictNext(_ items: [Candidate], context: String) throws -> [Candidate] {
        guard let last = context.unicodeScalars.last, ids[last] != nil else { return items }
        let row: [Int32] = [1] + context.unicodeScalars.suffix(15).map { ids[$0] ?? 3 }
        let logits = try predict([row], length: 16, feature: "nextLogits")
        guard logits.count == 5632, logits.strides.last?.intValue == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return logits.withUnsafeBufferPointer(ofType: Float.self) { values in
            guard let maxLogit = values.max(), maxLogit.isFinite else { return items }
            let denom = values.reduce(Float.zero) { $0 + expf($1 - maxLogit) }
            guard denom.isFinite, denom > 0 else { return items }
            func probability(_ i: Int) -> Float { expf(values[i] - maxLogit) / denom }
            func score(_ item: Candidate) -> Float {
                guard let c = item.text.unicodeScalars.first, let id = ids[c] else { return 0 }
                return probability(Int(id))
            }
            var ranked = items
            if let first = items.first {
                var best = max(0.025, score(first) * 1.65)
                var winner = 0
                for (i, item) in items.prefix(12).enumerated().dropFirst() {
                    let adjusted = score(item) / (1 + Float(i) * 0.13)
                    if adjusted > best { best = adjusted; winner = i }
                }
                if winner > 0 { ranked.insert(ranked.remove(at: winner), at: 0) }
            }
            let threshold: Float = items.isEmpty ? 0.02 : 0.06
            let eligible = (4..<5632).filter { probability($0) >= threshold }
                .sorted { values[$0] > values[$1] }
            var added = 0
            for id in eligible {
                let scalar = characters[id - 4]
                guard scalar.properties.isIdeographic,
                      !ranked.contains(where: { $0.text.unicodeScalars.first == scalar }) else { continue }
                ranked.insert(Candidate(index: -400 - added, text: String(scalar)), at: min(2 + added, ranked.count))
                added += 1
                if added == 2 { break }
            }
            return ranked
        }
    }
}

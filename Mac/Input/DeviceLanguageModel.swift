import CoreML
import Foundation
import os
import ShuiShuiLogic

/// One serialized model per keyboard. Core ML loading and inference never run on the UI actor.
actor DeviceLanguageModel {
    enum Purpose: Sendable { case input, prediction }

    enum Recall: Sendable {
        case pinyin(String)
        case pool([Candidate])
    }

    static let transformerURL: URL? = {
        #if os(macOS)
        let resources = Bundle.main
        #else
        let resources = Bundle.module
        #endif
        return resources.url(forResource: "ShuiNextV2", withExtension: "mlmodelc")
    }()

    private enum Network {
        case legacy(LegacyNetwork)
        case transformer(SentenceNetwork)

        static func load() throws -> Network {
            guard let url = DeviceLanguageModel.transformerURL else { return .legacy(try LegacyNetwork()) }
            do { return .transformer(try SentenceNetwork(url: url)) }
            catch { return .transformer(try SentenceNetwork(url: url, computeUnits: .cpuOnly)) }
        }
    }

    private var network: Network?
    private var idleRelease: Task<Void, Never>?
    private var deadline = ContinuousClock.now
    private var retryAfter = ContinuousClock.now
    private let memoryAvailable: @Sendable () -> Bool

    init(memoryAvailable: @escaping @Sendable () -> Bool = { hasHeadroom() }) {
        self.memoryAvailable = memoryAvailable
    }

    private static func hasHeadroom() -> Bool {
        #if targetEnvironment(simulator) || os(macOS)
        // XCTest shares the process with its test harness.
        return true
        #else
        let remaining = os_proc_available_memory()
        // The system may report zero for a non-app process. Also enforce our own budget.
        if remaining > 0 && remaining < 10 * 1024 * 1024 { return false }
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        // The transformer may expand compressed weights and allocate larger intermediates.
        let limitMiB: UInt64 = transformerURL == nil ? 44 : 32
        return status == KERN_SUCCESS && info.phys_footprint < limitMiB * 1024 * 1024
        #endif
    }

    var isLoaded: Bool { network != nil }

    private func releaseIfIdle() -> Bool {
        guard ContinuousClock.now >= deadline else { return false }
        unload()
        return true
    }

    func unload() {
        idleRelease?.cancel()
        idleRelease = nil
        network = nil
    }

    func warmUp() {
        guard network == nil, ContinuousClock.now >= retryAfter, memoryAvailable() else { return }
        deadline = .now + .seconds(15)
        startIdleReleaseIfNeeded()
        autoreleasepool {
            do {
                network = try Network.load()
                if !memoryAvailable() { backOff() }
            } catch {
                backOff()
            }
        }
    }

    private func startIdleReleaseIfNeeded() {
        guard idleRelease == nil else { return }
        idleRelease = Task { [weak self] in
            while let deadline = await self?.deadline {
                try? await Task.sleep(until: deadline, clock: .continuous)
                guard !Task.isCancelled else { return }
                if await self?.releaseIfIdle() != false { return }
            }
        }
    }

    // Avoid repeatedly loading a model that would take the process over budget.
    private func backOff() {
        unload()
        retryAfter = .now + .seconds(15)
    }

    func rank(_ items: [Candidate], context: String, for purpose: Purpose,
              recall: Recall? = nil, expires: ContinuousClock.Instant? = nil) -> [Candidate] {
        func current() -> Bool { !Task.isCancelled && (expires.map { .now < $0 } ?? true) }
        guard current(), !context.isEmpty || (purpose == .input && Self.transformerURL != nil) else { return items }
        if Self.transformerURL == nil, purpose == .input,
           (items.count <= 1 || items.first?.text.count != 1) {
            return items
        }
        guard ContinuousClock.now >= retryAfter else { return items }
        guard memoryAvailable() else { backOff(); return items }
        deadline = .now + .seconds(15)
        startIdleReleaseIfNeeded()
        return autoreleasepool {
            do {
                if network == nil {
                    network = try Network.load()
                    guard memoryAvailable() else { backOff(); return items }
                }
                guard current(), let network else { return items }
                let result: [Candidate]
                switch network {
                case .legacy(let legacy):
                    result = try legacy.rank(items, context: context, purpose: purpose)
                case .transformer(let transformer):
                    if purpose == .prediction {
                        result = try transformer.predictNext(items, context: context)
                    } else {
                        let pool: [Candidate]
                        switch recall {
                        case .pinyin(let code): pool = SentenceRecall.pinyin(code, visible: items, context: context)
                        case .pool(let candidates): pool = candidates
                        case nil: return items
                        }
                        guard current() else { return items }
                        guard memoryAvailable() else { backOff(); return items }
                        result = try transformer.rerank(items, pool: pool, context: context)
                    }
                }
                guard memoryAvailable() else { backOff(); return items }
                return current() ? result : items
            } catch {
                backOff()
                return items
            }
        }
    }

    /// Up to 6 scalar character IDs and a next-character probability distribution.
    private struct LegacyNetwork {
        let size: Int
        let contextLength: Int
        let inputNames: [String]
        let model: MLModel
        let vocabulary: [Unicode.Scalar]
        let indices: [Unicode.Scalar: Int]
        let contextIDs: [MLMultiArray]
        let provider: MLDictionaryFeatureProvider
        let options = MLPredictionOptions()

        init() throws {
            #if os(macOS)
            let resources = Bundle.main
            #else
            let resources = Bundle.module
            #endif
            guard let url = resources.url(forResource: "ShuiNext", withExtension: "mlmodelc") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let config = MLModelConfiguration()
            config.computeUnits = .cpuOnly
            model = try MLModel(contentsOf: url, configuration: config)
            let metadata = model.modelDescription.metadata[.creatorDefinedKey] as? [String: String]
            guard let symbols = metadata?["vocabulary"] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let scalars = Array(symbols.unicodeScalars)
            let expectedSize = metadata?["vocab_size"].flatMap(Int.init) ?? scalars.count
            guard scalars.count == expectedSize, expectedSize >= 256,
                  Set(scalars).count == expectedSize else { throw CocoaError(.fileReadCorruptFile) }
            size = expectedSize
            vocabulary = scalars
            indices = Dictionary(uniqueKeysWithValues: vocabulary.enumerated().map { ($1, $0) })

            if let declaredContext = metadata?["context_length"].flatMap(Int.init), declaredContext >= 2 {
                contextLength = declaredContext
                inputNames = (0..<declaredContext).map { "ctx\($0)" }
            } else {
                contextLength = 2
                inputNames = ["previous", "recent"]
            }

            var arrays: [MLMultiArray] = []
            var features: [String: MLFeatureValue] = [:]
            for name in inputNames {
                let array = try MLMultiArray(shape: [1], dataType: .float32)
                arrays.append(array)
                features[name] = MLFeatureValue(multiArray: array)
            }
            contextIDs = arrays
            options.outputBackings = ["probabilities": try MLMultiArray(shape: [NSNumber(value: size)], dataType: .float32)]
            provider = try MLDictionaryFeatureProvider(dictionary: features)
        }

        private func predictScores(for scalars: [Unicode.Scalar]) throws -> [Float]? {
            let suffix = Array(scalars.suffix(contextLength))
            guard let last = suffix.last, let recent = indices[last], recent > 0 else { return nil }
            let offset = contextLength - suffix.count
            for pos in 0..<offset {
                contextIDs[pos][0] = 0
            }
            for (i, scalar) in suffix.enumerated() {
                let pos = offset + i
                contextIDs[pos][0] = NSNumber(value: indices[scalar] ?? 0)
            }
            let result = try model.prediction(from: provider, options: options)
            guard let output = result.featureValue(for: "probabilities")?.multiArrayValue,
                  output.dataType == .float32, output.count == size,
                  output.strides.last?.intValue == 1 else { return nil }
            return output.withUnsafeBufferPointer(ofType: Float.self) { Array($0) }
        }

        private func rollOutPhrase(startingWith firstScalar: Unicode.Scalar, after baseScalars: [Unicode.Scalar]) throws -> String {
            var current = baseScalars
            current.append(firstScalar)
            var phrase = String(firstScalar)
            var previous = firstScalar
            // Up to 2 greedy continuation steps (~0.8 ms total) when the model is confident.
            let stepThresholds: [Float] = [0.42, 0.50]
            for threshold in stepThresholds {
                guard let nextScores = try predictScores(for: current) else { break }
                var bestID = 0
                var bestProb: Float = 0
                for id in 1..<size {
                    let p = nextScores[id]
                    if p > bestProb {
                        bestProb = p
                        bestID = id
                    }
                }
                guard bestID > 0, bestProb >= threshold else { break }
                let nextScalar = vocabulary[bestID]
                guard nextScalar != previous else { break }
                phrase.unicodeScalars.append(nextScalar)
                current.append(nextScalar)
                previous = nextScalar
            }
            return phrase
        }

        func rank(_ items: [Candidate], context: String, purpose: Purpose) throws -> [Candidate] {
            let suffix = Array(context.unicodeScalars.suffix(contextLength))
            guard let last = suffix.last, let recent = indices[last], recent > 0 else { return items }
            guard let scores = try predictScores(for: suffix) else { return items }

            func probability(_ item: Candidate) -> Float {
                guard let scalar = item.text.unicodeScalars.first, let id = indices[scalar] else { return 0 }
                return scores[id]
            }

            // Promote at most one candidate. Keep Rime indices and partial selections intact.
            // Because ShuiNext predicts next-character probabilities, restrict input-time
            // re-ranking to single-character candidates so multi-character words and sentences
            // stay governed by Rime's word-level grammar and user dictionary.
            var ranked = items
            if let first = items.first, (purpose == .prediction || first.text.count == 1) {
                let isLongPrediction = purpose == .prediction && suffix.count >= 3
                let firstBoost: Float = isLongPrediction ? 1.25 : 1.65
                let decayStep: Float = isLongPrediction ? 0.08 : 0.13
                var best = max(0.025, probability(first) * firstBoost)
                var winner = 0
                for (i, item) in items.prefix(12).enumerated().dropFirst() {
                    if purpose == .input && item.text.count != first.text.count { continue }
                    let adjusted = probability(item) / (1 + Float(i) * decayStep)
                    if adjusted > best { best = adjusted; winner = i }
                }
                if winner != 0 { ranked.insert(ranked.remove(at: winner), at: 0) }
            }
            guard purpose == .prediction else { return ranked }

            // Generate confident next-character or multi-character continuations from the 6-char context.
            let threshold: Float = items.isEmpty ? 0.02 : 0.06
            let ids = scores.indices.dropFirst().filter { scores[$0] >= threshold }
                .sorted { scores[$0] > scores[$1] }
            var added = 0
            for id in ids {
                let symbol = vocabulary[id]
                let prob = scores[id]
                guard symbol != last else { continue }
                let hasSamePrefix = ranked.contains(where: { $0.text.unicodeScalars.first == symbol })
                let suggestion: String
                if prob >= 0.18 {
                    suggestion = try rollOutPhrase(startingWith: symbol, after: suffix)
                } else {
                    suggestion = String(symbol)
                }
                // Avoid duplicating an existing phrase; only emit a single char if no phrase already covers it.
                if ranked.contains(where: { $0.text == suggestion }) { continue }
                if suggestion.unicodeScalars.count == 1 && hasSamePrefix { continue }

                let candidate = Candidate(index: -400 - added, text: suggestion)
                let insertAt: Int
                if ranked.isEmpty {
                    insertAt = 0
                } else if added == 0 && suffix.count >= 3 && prob >= 0.25 && probability(ranked[0]) < prob * 0.6 {
                    insertAt = 0
                } else if added == 0 && prob >= 0.18 && probability(ranked[0]) < 0.08 {
                    insertAt = min(1, ranked.count)
                } else {
                    insertAt = min(2 + added, ranked.count)
                }
                ranked.insert(candidate, at: insertAt)
                added += 1
                if added == 2 { break }
            }
            return ranked
        }
    }
}

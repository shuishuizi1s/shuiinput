import CoreML
import Foundation
import os
import ShuiShuiLogic

/// One serialized model per keyboard. Core ML loading and inference never run on the UI actor.
actor DeviceLanguageModel {
    enum Purpose: Sendable { case input, prediction }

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
        return status == KERN_SUCCESS && info.phys_footprint < 32 * 1024 * 1024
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

    // Avoid repeatedly loading a model that would take the process over budget.
    private func backOff() {
        unload()
        retryAfter = .now + .seconds(15)
    }

    func rank(_ items: [Candidate], context: String, for purpose: Purpose) -> [Candidate] {
        guard !Task.isCancelled, !context.isEmpty else { return items }
        guard ContinuousClock.now >= retryAfter else { return items }
        guard memoryAvailable() else { backOff(); return items }
        deadline = .now + .seconds(15)
        if idleRelease == nil {
            idleRelease = Task { [weak self] in
                while let deadline = await self?.deadline {
                    try? await Task.sleep(until: deadline, clock: .continuous)
                    guard !Task.isCancelled else { return }
                    if await self?.releaseIfIdle() != false { return }
                }
            }
        }
        return autoreleasepool {
            do {
                if network == nil { network = try Network() }
                guard !Task.isCancelled, let network else { return items }
                let result = try network.rank(items, context: context, purpose: purpose)
                guard memoryAvailable() else { backOff(); return items }
                return result
            } catch {
                backOff()
                return items
            }
        }
    }

    /// Two scalar character IDs and a 2,048-way next-character distribution.
    private struct Network {
        static let size = 2048
        let model: MLModel
        let vocabulary: [Unicode.Scalar]
        let indices: [Unicode.Scalar: Int]
        let previousID: MLMultiArray
        let recentID: MLMultiArray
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
            guard let symbols = metadata?["vocabulary"], symbols.unicodeScalars.count == Self.size,
                  Set(symbols.unicodeScalars).count == Self.size else { throw CocoaError(.fileReadCorruptFile) }
            vocabulary = Array(symbols.unicodeScalars)
            indices = Dictionary(uniqueKeysWithValues: vocabulary.enumerated().map { ($1, $0) })
            previousID = try MLMultiArray(shape: [1], dataType: .float32)
            recentID = try MLMultiArray(shape: [1], dataType: .float32)
            options.outputBackings = ["probabilities": try MLMultiArray(shape: [NSNumber(value: Self.size)], dataType: .float32)]
            provider = try MLDictionaryFeatureProvider(dictionary: [
                "previous": MLFeatureValue(multiArray: previousID),
                "recent": MLFeatureValue(multiArray: recentID)
            ])
        }

        func rank(_ items: [Candidate], context: String, purpose: Purpose) throws -> [Candidate] {
            let suffix = context.unicodeScalars.suffix(2)
            guard let last = suffix.last, let recent = indices[last], recent > 0 else { return items }
            let previous = suffix.dropLast().last.flatMap { indices[$0] } ?? 0
            previousID[0] = NSNumber(value: previous)
            recentID[0] = NSNumber(value: recent)
            let result = try model.prediction(from: provider, options: options)
            guard let output = result.featureValue(for: "probabilities")?.multiArrayValue,
                  output.dataType == .float32, output.count == Self.size,
                  output.strides.last?.intValue == 1 else { return items }
            return output.withUnsafeBufferPointer(ofType: Float.self) { scores in
                func probability(_ item: Candidate) -> Float {
                    guard let scalar = item.text.unicodeScalars.first, let id = indices[scalar] else { return 0 }
                    return scores[id]
                }

                // Promote at most one same-length candidate. Keep Rime indices and partial selections intact.
                var ranked = items
                if let first = items.first {
                    var best = max(0.025, probability(first) * 1.65)
                    var winner = 0
                    for (i, item) in items.prefix(12).enumerated().dropFirst() {
                        if purpose == .input && item.text.count != first.text.count { continue }
                        let adjusted = probability(item) / (1 + Float(i) * 0.13)
                        if adjusted > best { best = adjusted; winner = i }
                    }
                    if winner != 0 { ranked.insert(ranked.remove(at: winner), at: 0) }
                }
                guard purpose == .prediction else { return ranked }
                // Fill gaps with confident new characters. Prefer complete phrases sharing their prefix.
                let threshold: Float = items.isEmpty ? 0.02 : 0.06
                let ids = scores.indices.dropFirst().filter { scores[$0] >= threshold }
                    .sorted { scores[$0] > scores[$1] }
                var added = 0
                for id in ids {
                    let symbol = vocabulary[id]
                    guard symbol != last, !ranked.contains(where: { $0.text.unicodeScalars.first == symbol }) else { continue }
                    ranked.insert(Candidate(index: -400 - added, text: String(symbol)), at: min(2 + added, ranked.count))
                    added += 1
                    if added == 2 { break }
                }
                return ranked
            }
        }
    }
}

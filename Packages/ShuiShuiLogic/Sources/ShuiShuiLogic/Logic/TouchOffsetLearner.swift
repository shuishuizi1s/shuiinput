import Foundation

/// Online per-key 2D touch offset learner for QWERTY typing (inspired by Weir et al. CHI 2014).
/// Continuously estimates each letter's habitual finger landing bias `(meanX, meanY)` in key-spacing
/// units, and feeds it into `LetterTouch.gaussianLogLikelihoodRatio` so 2D Gaussian typo scoring
/// adapts to the user's hand posture over time.
public final class TouchOffsetLearner {
    private enum Key {
        static let fileName = "touch_offset_model_v1.json"
        static let legacyDefaultsKey = "ss.local.touchOffsetModel.v1"
    }

    public struct KeyStats: Codable, Equatable, Sendable {
        public var meanX: Double
        public var meanY: Double
        public var count: Int

        public init(meanX: Double = 0, meanY: Double = 0, count: Int = 0) {
            self.meanX = meanX
            self.meanY = meanY
            self.count = count
        }
    }

    public struct UndoToken: Sendable {
        fileprivate let previous: [UInt8: KeyStats?]
    }

    /// Immutable read-only snapshot for zero-lock decode passes.
    public struct Snapshot: Sendable {
        public static let empty = Snapshot(offsets: [:])
        /// Keyed by lowercase ASCII byte (`97...122`).
        private let offsets: [UInt8: (Double, Double)]

        fileprivate init(offsets: [UInt8: (Double, Double)]) {
            self.offsets = offsets
        }

        public var isEmpty: Bool { offsets.isEmpty }

        public func effectiveOffset(for asciiByte: UInt8) -> (x: Double, y: Double) {
            guard let pair = offsets[asciiByte] else { return (0, 0) }
            return (pair.0, pair.1)
        }
    }

    public static let minSamplesToActivate = 5
    public static let fullWeightSamples = 15.0
    public static let maxAbsMeanOffset = 0.35
    private static let matureAlpha = 0.04

    private let defaults: UserDefaults
    private let fileURL: URL?
    private let lock = NSLock()
    private let saveQueue = DispatchQueue(label: "com.shuishui.touchOffsetLearner.save", qos: .utility)
    private let saveDebounceInterval: TimeInterval
    private var pendingSaveWorkItem: DispatchWorkItem?
    private var loaded = false
    private var statsByKey: [String: KeyStats] = [:]

    public init(
        defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults(),
        storageURL: URL? = nil,
        saveDebounceInterval: TimeInterval = 0.6
    ) {
        self.defaults = defaults
        self.saveDebounceInterval = max(0, saveDebounceInterval)
        if let storageURL {
            self.fileURL = storageURL
        } else if defaults === ShuiShuiAppGroup.sharedDefaults() {
            self.fileURL = ShuiShuiAppGroup.containerURL().appendingPathComponent(Key.fileName)
        } else {
            self.fileURL = nil
        }
    }

    deinit {
        flushPendingSave()
    }

    public var totalSampleCount: Int {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeededLocked()
        return statsByKey.values.reduce(0) { $0 + $1.count }
    }

    public var learnedKeyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeededLocked()
        return statsByKey.values.filter { $0.count >= Self.minSamplesToActivate }.count
    }

    public func makeSnapshot() -> Snapshot {
        lock.lock()
        defer { lock.unlock() }
        loadIfNeededLocked()
        guard !statsByKey.isEmpty else { return .empty }
        var map: [UInt8: (Double, Double)] = [:]
        map.reserveCapacity(statsByKey.count)
        for (k, st) in statsByKey {
            guard st.count >= Self.minSamplesToActivate,
                  let byte = k.utf8.first, (97...122).contains(byte) else { continue }
            let weight = min(1.0, Double(st.count) / Self.fullWeightSamples)
            map[byte] = (st.meanX * weight, st.meanY * weight)
        }
        return Snapshot(offsets: map)
    }

    /// Records verified `(asciiByte, LetterTouch)` samples from a clean, non-typo committed word.
    /// Returns an `UndoToken` so immediate commit-then-backspace can cleanly revert the update.
    @discardableResult
    public func record(samples: [(UInt8, LetterTouch)]) -> UndoToken? {
        guard !samples.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        loadIfNeededLocked()

        var previous: [UInt8: KeyStats?] = [:]
        var changed = false
        for (byte, touch) in samples {
            guard (97...122).contains(byte) else { continue }
            // Ignore extreme edge hits (> 0.50 key spacing) so accidental slips don't poison the mean.
            guard abs(touch.x) <= 0.50, abs(touch.y) <= 0.50 else { continue }
            let key = String(UnicodeScalar(byte))
            if previous[byte] == nil {
                previous[byte] = statsByKey[key]
            }
            var st = statsByKey[key] ?? KeyStats()
            st.count += 1
            let alpha = max(Self.matureAlpha, 1.0 / Double(st.count))
            let nextX = st.meanX + alpha * (touch.x - st.meanX)
            let nextY = st.meanY + alpha * (touch.y - st.meanY)
            st.meanX = min(Self.maxAbsMeanOffset, max(-Self.maxAbsMeanOffset, nextX))
            st.meanY = min(Self.maxAbsMeanOffset, max(-Self.maxAbsMeanOffset, nextY))
            statsByKey[key] = st
            changed = true
        }
        guard changed else { return nil }
        scheduleSaveLocked()
        return UndoToken(previous: previous)
    }

    /// Reverts a previously recorded batch (e.g. when the user immediately deletes the committed word).
    public func undo(_ token: UndoToken) {
        guard !token.previous.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        loadIfNeededLocked()
        for (byte, oldStats) in token.previous {
            let key = String(UnicodeScalar(byte))
            if let oldStats {
                statsByKey[key] = oldStats
            } else {
                statsByKey.removeValue(forKey: key)
            }
        }
        scheduleSaveLocked()
    }

    public func resetAll() {
        lock.lock()
        defer { lock.unlock() }
        pendingSaveWorkItem?.cancel()
        pendingSaveWorkItem = nil
        statsByKey.removeAll()
        loaded = true
        if let fileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        defaults.removeObject(forKey: Key.legacyDefaultsKey)
    }

    public func flushPendingSave() {
        lock.lock()
        let work = pendingSaveWorkItem
        pendingSaveWorkItem = nil
        let snapshotToSave = work != nil ? statsByKey : nil
        lock.unlock()
        work?.cancel()
        if let snapshotToSave {
            persist(snapshotToSave)
        }
    }

    private func loadIfNeededLocked() {
        guard !loaded else { return }
        loaded = true
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: KeyStats].self, from: data) {
            statsByKey = decoded
            return
        }
        if let data = defaults.data(forKey: Key.legacyDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: KeyStats].self, from: data) {
            statsByKey = decoded
        }
    }

    private func scheduleSaveLocked() {
        pendingSaveWorkItem?.cancel()
        let snapshot = statsByKey
        if saveDebounceInterval <= 0 {
            persist(snapshot)
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.persist(snapshot)
        }
        pendingSaveWorkItem = item
        saveQueue.asyncAfter(deadline: .now() + saveDebounceInterval, execute: item)
    }

    private func persist(_ snapshot: [String: KeyStats]) {
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        if let fileURL {
            try? encoded.write(to: fileURL, options: .atomic)
        } else {
            defaults.set(encoded, forKey: Key.legacyDefaultsKey)
        }
    }
}

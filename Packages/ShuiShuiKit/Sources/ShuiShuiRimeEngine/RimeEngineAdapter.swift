import Foundation
import ShuiShuiLogic
import ShuiShuiRimeObjC

/// Thread-safe, memory-conscious adapter over librime for ShuiShuiInput.
public final class RimeEngineAdapter: InputEngineProtocol {
    private static let x11BackSpaceKeyCode: Int32 = 0xFF08
    private static let defaultPageLimit: Int = 20
    private static let appliedResetGenerationKey = "ss.local.appliedUserDictResetGeneration"

    private let bridge = SSRimeBridge()
    private let preferences: PreferencesStore
    private let bundle: Bundle
    private let fullMaintenanceOnStart: Bool
    private let lock = NSLock()
    private var primedSchemas: Set<String> = []
    private var hasDirtyUserDict = false

    public init(
        bundle: Bundle = .main,
        preferences: PreferencesStore = PreferencesStore(),
        fullMaintenanceOnStart: Bool = false
    ) {
        self.bundle = bundle
        self.preferences = preferences
        self.fullMaintenanceOnStart = fullMaintenanceOnStart
    }

    public var activeSchemaID: String? {
        lock.lock()
        defer { lock.unlock() }
        return bridge.currentSchemaID
    }

    public var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return bridge.isStarted
    }

    public func startIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictionaryResetLocked()
        guard !bridge.isStarted else { return }

        let dirs = RimeDataProvisioner.provisionIfNeeded(bundle: bundle, preferences: preferences)
        let hasPrebuiltBin = RimeDataProvisioner.hasPrebuiltArtifacts(in: dirs.userDataDir)

        if !fullMaintenanceOnStart && !hasPrebuiltBin {
            // Never compile full dictionaries inside the memory-constrained keyboard extension,
            // which peaks >80 MB and triggers Jetsam white-screen termination on device.
            return
        }

        let shouldRunMaintenance = fullMaintenanceOnStart && !hasPrebuiltBin
        bridge.setup(
            withSharedDataDir: dirs.sharedDataDir.path,
            userDataDir: dirs.userDataDir.path,
            logDir: dirs.logDir.path,
            fullMaintenance: shouldRunMaintenance,
            runMaintenance: shouldRunMaintenance
        )
        if RimeDataProvisioner.hasPrebuiltArtifacts(in: dirs.userDataDir) {
            preferences.rimeDeployedVersion = RimeDataProvisioner.currentBundleVersion
        }
    }

    public func redeployAllSchemas() {
        lock.lock()
        defer { lock.unlock() }
        bridge.shutdown()
        let dirs = RimeDataProvisioner.provisionIfNeeded(bundle: bundle, preferences: preferences, force: true)
        bridge.setup(
            withSharedDataDir: dirs.sharedDataDir.path,
            userDataDir: dirs.userDataDir.path,
            logDir: dirs.logDir.path,
            fullMaintenance: true,
            runMaintenance: true
        )
        preferences.rimeDeployedVersion = RimeDataProvisioner.currentBundleVersion
        primedSchemas.removeAll()
    }

    @discardableResult
    public func warmUpSchema(_ schemaID: String) -> Bool {
        startIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return false }
        let ok = bridge.selectSchema(schemaID)
        if ok {
            applyConfiguredOptionsLocked()
            if !primedSchemas.contains(schemaID) {
                // Fault in mmap'd prism/table/grammar pages and LevelDB caches off the main thread
                // so the user's first keystroke doesn't pay cold page-fault latency.
                let probeKey: Int32 = (schemaID == InputMode.t9.rimeSchemaID) ? 0x32 : 0x61
                _ = bridge.processKeyCode(probeKey, mask: 0, candidateLimit: 1)
                bridge.clearComposition()
                primedSchemas.insert(schemaID)
            }
        }
        return ok
    }

    @discardableResult
    public func selectSchema(_ schemaID: String) -> Bool {
        startIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return false }
        let ok = bridge.selectSchema(schemaID)
        if ok {
            applyConfiguredOptionsLocked()
        }
        return ok
    }

    public func setOption(_ option: String, value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return }
        bridge.setOption(option, value: value)
    }

    private func applyConfiguredOptionsLocked() {
        bridge.setOption("emoji", value: preferences.enableEmojiCandidates)
        bridge.setOption("traditionalization", value: preferences.traditionalChinese)
    }

    public func processASCII(_ scalar: UInt32) -> CompositionState {
        startIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return .empty }
        let snap = bridge.processKeyCode(Int32(scalar), mask: 0, candidateLimit: Self.defaultPageLimit)
        return mapSnapshot(snap)
    }

    #if os(macOS)
    /// Set the code directly so Rime builds a real candidate list without the
    /// speller's fourth-key auto-selection. Normal selection still learns in Rime.
    public func holdWubiCode(_ code: String) -> CompositionState? {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted, bridge.currentSchemaID == InputMode.wubi86.rimeSchemaID,
              code.utf8.count == 4, code.utf8.allSatisfy({ (97...121).contains($0) }),
              let snapshot = bridge.replaceInput(code, candidateLimit: Self.defaultPageLimit)
        else { return nil }
        return mapSnapshot(snapshot)
    }
    #endif

    public func replaceComposition(with asciiString: String) -> CompositionState {
        startIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return .empty }
        bridge.clearComposition()
        guard !asciiString.isEmpty else { return .empty }
        if bridge.currentSchemaID == InputMode.t9.rimeSchemaID,
           let snapshot = bridge.replaceInput(asciiString, candidateLimit: Self.defaultPageLimit) {
            return mapSnapshot(snapshot)
        }
        var lastSnap: SSRimeSnapshotObjC?
        for scalar in asciiString.unicodeScalars {
            lastSnap = bridge.processKeyCode(Int32(scalar.value), mask: 0, candidateLimit: Self.defaultPageLimit)
        }
        guard let snap = lastSnap else { return .empty }
        return mapSnapshot(snap)
    }

    public func processBackspace() -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return .empty }
        let snap = bridge.processKeyCode(Self.x11BackSpaceKeyCode, mask: 0, candidateLimit: Self.defaultPageLimit)
        return mapSnapshot(snap)
    }

    public func selectCandidate(at index: Int) -> CompositionState {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted, index >= 0 else { return .empty }
        let snap = bridge.selectCandidate(at: UInt(index), candidateLimit: Self.defaultPageLimit)
        if let committed = snap.committedText, !committed.isEmpty {
            hasDirtyUserDict = true
        }
        return mapSnapshot(snap)
    }

    public func fetchCandidates(offset: Int, limit: Int) -> [Candidate] {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return [] }
        return bridge.fetchCandidates(withOffset: offset, limit: limit).map {
            Candidate(index: $0.index, text: $0.text, comment: $0.comment)
        }
    }

    public func commitComposition() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return nil }
        let committed = bridge.commitComposition()
        if let committed, !committed.isEmpty {
            hasDirtyUserDict = true
        }
        return committed
    }

    public func clearComposition() {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted else { return }
        bridge.clearComposition()
    }

    public func handleMemoryWarning() {
        lock.lock()
        defer { lock.unlock() }
        primedSchemas.removeAll()
        guard bridge.isStarted else { return }
        if hasDirtyUserDict {
            bridge.syncUserData()
            hasDirtyUserDict = false
        }
        bridge.cleanupSessionForMemoryPressure()
    }

    public func syncUserDictionary() {
        lock.lock()
        defer { lock.unlock() }
        applyPendingUserDictionaryResetLocked()
        guard bridge.isStarted else { return }
        bridge.syncUserData()
        hasDirtyUserDict = false
    }

    public func flushUserDictionaryIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard bridge.isStarted, hasDirtyUserDict else { return }
        bridge.syncUserData()
        hasDirtyUserDict = false
    }

    private func applyPendingUserDictionaryResetLocked() {
        let requested = preferences.userDictionaryResetGeneration
        let applied = UserDefaults.standard.integer(forKey: Self.appliedResetGenerationKey)
        guard requested != applied else { return }
        if bridge.isStarted {
            bridge.shutdown()
        }
        RimeDataProvisioner.resetUserDictionary()
        UserDefaults.standard.set(requested, forKey: Self.appliedResetGenerationKey)
    }

    private func mapSnapshot(_ snap: SSRimeSnapshotObjC) -> CompositionState {
        let candidates = snap.candidates.map {
            Candidate(index: $0.index, text: $0.text, comment: $0.comment)
        }
        return CompositionState(
            preedit: snap.preedit,
            committedText: snap.committedText,
            candidates: candidates,
            hasMoreCandidates: snap.hasMore
        )
    }
}

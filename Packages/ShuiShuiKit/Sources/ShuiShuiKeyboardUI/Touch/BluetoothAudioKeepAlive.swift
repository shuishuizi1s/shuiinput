import AVFAudio
import Foundation
import os

/// Pure decision helper for whether the keyboard extension should run a silent
/// A2DP keep-alive stream to prevent AirPods / Bluetooth headsets from sleeping
/// between keystrokes.
public enum BluetoothAudioKeepAlivePolicy {
    /// Amplitude of the inaudible 60 Hz keep-alive carrier (~ -88 dBFS, ~1.3 LSB
    /// in 16-bit PCM). Prevents CoreAudio / Bluetooth A2DP digital-silence DTX
    /// gating while remaining ~26 dB below the human hearing threshold at 60 Hz
    /// even at maximum volume.
    public static let keepAliveAmplitude: Float = 4.0e-5
    public static let keepAliveFrequencyHz: Double = 60.0

    /// Minimum interval between automatic recovery syncs when the engine is not
    /// running during active typing.
    public static let minRecoveryInterval: TimeInterval = 0.8
    /// Cooldown before attempting recovery from a potentially missed `.ended`
    /// interruption notification while the user is actively typing.
    public static let staleInterruptionRetryInterval: TimeInterval = 2.0
    /// Periodic health-check interval during continuous typing to catch silent
    /// CoreAudio engine stops that do not emit notifications.
    public static let activeHealthCheckInterval: TimeInterval = 5.0

    /// Bluetooth output port types whose A2DP / LE audio stream sleeps when idle
    /// and introduces a noticeable first-keystroke wake-up delay.
    public static func isBluetoothAudioPort(_ portType: AVAudioSession.Port) -> Bool {
        switch portType {
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP:
            return true
        default:
            return false
        }
    }

    public static func shouldKeepAlive(
        isKeyboardVisible: Bool,
        soundEnabled: Bool,
        hasFullAccess: Bool,
        isBluetoothRoute: Bool,
        isOtherAudioPlaying: Bool,
        isIdle: Bool,
        isInterrupted: Bool
    ) -> Bool {
        isKeyboardVisible
            && soundEnabled
            && hasFullAccess
            && isBluetoothRoute
            && !isOtherAudioPlaying
            && !isIdle
            && !isInterrupted
    }

    /// Decides whether a keystroke should trigger a background worker sync /
    /// health check, and whether a stale `isInterrupted` flag should be cleared.
    public static func keyActivitySyncAction(
        wasIdle: Bool,
        isEngineRunning: Bool,
        isInterrupted: Bool,
        interruptionAge: TimeInterval?,
        sinceLastSync: TimeInterval
    ) -> (shouldSync: Bool, clearStaleInterruption: Bool) {
        if isInterrupted {
            if let age = interruptionAge,
               age >= staleInterruptionRetryInterval,
               sinceLastSync >= staleInterruptionRetryInterval {
                return (true, true)
            }
            return (false, false)
        }
        if wasIdle {
            return (true, false)
        }
        if !isEngineRunning {
            return (sinceLastSync >= minRecoveryInterval, false)
        }
        if sinceLastSync >= activeHealthCheckInterval {
            return (true, false)
        }
        return (false, false)
    }

    /// Computes one sample of the inaudible keep-alive carrier at `phase` (radians).
    public static func keepAliveSample(phase: Double) -> Float {
        Float(sin(phase)) * keepAliveAmplitude
    }
}

/// Maintains an ultra-low-level inaudible `AVAudioEngine` stream on a dedicated
/// serial queue while the keyboard is visible with key-click sounds enabled over
/// a Bluetooth audio route (such as AirPods). This prevents A2DP from dropping
/// into idle/sniff mode between bursts of typing while strictly using `.ambient`
/// + `.mixWithOthers` so background media playback and AirPods listening modes
/// are never disrupted.
@MainActor
final class BluetoothAudioKeepAlive {
    /// Automatically release the Bluetooth audio stream after this idle window
    /// to preserve AirPods battery when the keyboard is left open without typing.
    private static let idleTimeout: TimeInterval = 30.0

    /// Serial queue-owned container for `AVAudioEngine` and `AVAudioSession` state.
    private final class EngineWorker: @unchecked Sendable {
        private let queue = DispatchQueue(
            label: "com.shuishui.keyboard.audio.keepalive",
            qos: .userInitiated
        )
        private let runningLock = OSAllocatedUnfairLock(initialState: false)
        private var engine: AVAudioEngine?
        private var silenceNode: AVAudioSourceNode?
        private var engineSampleRate: Double = 0
        private var sessionActive = false

        var isRunningSnapshot: Bool {
            runningLock.withLock { $0 }
        }

        private func setRunningSnapshot(_ running: Bool) {
            runningLock.withLock { $0 = running }
        }

        func sync(
            visible: Bool,
            soundEnabled: Bool,
            hasFullAccess: Bool,
            isIdle: Bool,
            isInterrupted: Bool,
            forceRebuild: Bool = false
        ) {
            queue.async { [self] in
                guard visible, soundEnabled, hasFullAccess, !isIdle, !isInterrupted else {
                    tearDownLocked(releaseResources: !visible || isInterrupted || forceRebuild)
                    return
                }

                let session = AVAudioSession.sharedInstance()
                let isBluetooth = session.currentRoute.outputs.contains {
                    BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort($0.portType)
                }
                let shouldRun = BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                    isKeyboardVisible: visible,
                    soundEnabled: soundEnabled,
                    hasFullAccess: hasFullAccess,
                    isBluetoothRoute: isBluetooth,
                    isOtherAudioPlaying: session.isOtherAudioPlaying,
                    isIdle: isIdle,
                    isInterrupted: isInterrupted
                )
                guard shouldRun else {
                    tearDownLocked(releaseResources: !isBluetooth)
                    return
                }
                startLocked(session: session, forceRebuild: forceRebuild)
            }
        }

        func handleConfigurationChange(
            changedEngine: AVAudioEngine?,
            visible: Bool,
            soundEnabled: Bool,
            hasFullAccess: Bool,
            isIdle: Bool,
            isInterrupted: Bool
        ) {
            queue.async { [self] in
                guard let current = engine else { return }
                if let changedEngine, changedEngine !== current {
                    return
                }
                setRunningSnapshot(false)
                tearDownLocked(releaseResources: true)
                guard visible, soundEnabled, hasFullAccess, !isIdle, !isInterrupted else {
                    return
                }
                let session = AVAudioSession.sharedInstance()
                let isBluetooth = session.currentRoute.outputs.contains {
                    BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort($0.portType)
                }
                guard BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                    isKeyboardVisible: visible,
                    soundEnabled: soundEnabled,
                    hasFullAccess: hasFullAccess,
                    isBluetoothRoute: isBluetooth,
                    isOtherAudioPlaying: session.isOtherAudioPlaying,
                    isIdle: isIdle,
                    isInterrupted: isInterrupted
                ) else {
                    return
                }
                startLocked(session: session, forceRebuild: true)
            }
        }

        func handleMediaServicesReset(
            visible: Bool,
            soundEnabled: Bool,
            hasFullAccess: Bool,
            isIdle: Bool
        ) {
            queue.async { [self] in
                // After mediaserverd resets, old AVAudioEngine instances and session
                // flags are invalid; drop them without calling setActive(false).
                engine = nil
                silenceNode = nil
                engineSampleRate = 0
                sessionActive = false
                setRunningSnapshot(false)

                guard visible, soundEnabled, hasFullAccess, !isIdle else { return }
                let session = AVAudioSession.sharedInstance()
                let isBluetooth = session.currentRoute.outputs.contains {
                    BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort($0.portType)
                }
                guard BluetoothAudioKeepAlivePolicy.shouldKeepAlive(
                    isKeyboardVisible: visible,
                    soundEnabled: soundEnabled,
                    hasFullAccess: hasFullAccess,
                    isBluetoothRoute: isBluetooth,
                    isOtherAudioPlaying: session.isOtherAudioPlaying,
                    isIdle: isIdle,
                    isInterrupted: false
                ) else {
                    return
                }
                startLocked(session: session, forceRebuild: true)
            }
        }

        func stop(releaseResources: Bool) {
            queue.async { [self] in
                tearDownLocked(releaseResources: releaseResources)
            }
        }

        private func startLocked(session: AVAudioSession, forceRebuild: Bool) {
            let targetSampleRate = resolvedSampleRate(for: session)
            let sampleRateChanged = engine != nil
                && engineSampleRate > 0
                && abs(engineSampleRate - targetSampleRate) > 1.0

            if forceRebuild || sampleRateChanged {
                resetEngineLocked()
            }

            if let existing = engine, existing.isRunning, sessionActive {
                setRunningSnapshot(true)
                return
            }

            do {
                try activateSessionLocked(session: session)

                if let existing = engine {
                    do {
                        existing.prepare()
                        try existing.start()
                        setRunningSnapshot(existing.isRunning)
                        return
                    } catch {
                        // Existing graph may have been invalidated by a route or session
                        // transition; tear it down and rebuild a fresh engine once.
                        resetEngineLocked()
                    }
                }

                try buildAndStartEngineLocked(sampleRate: resolvedSampleRate(for: session))
            } catch {
                // Keyboard extensions without full access or under audio contention
                // may fail to activate AVAudioSession; degrade silently and allow
                // subsequent keystrokes to retry.
                tearDownLocked(releaseResources: true)
            }
        }

        private func activateSessionLocked(session: AVAudioSession) throws {
            try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
            try session.setActive(true, options: [])
            sessionActive = true
        }

        private func resolvedSampleRate(for session: AVAudioSession) -> Double {
            let hwRate = session.sampleRate
            if hwRate >= 8_000 {
                return hwRate
            }
            return 44_100
        }

        private func buildAndStartEngineLocked(sampleRate: Double) throws {
            let newEngine = AVAudioEngine()
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                setRunningSnapshot(false)
                return
            }
            var phase: Double = 0
            let phaseStep = 2.0 * .pi * BluetoothAudioKeepAlivePolicy.keepAliveFrequencyHz / sampleRate
            let twoPi = 2.0 * .pi
            let source = AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
                let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                let frames = Int(frameCount)
                for buf in abl {
                    guard let raw = buf.mData else { continue }
                    let samples = raw.assumingMemoryBound(to: Float.self)
                    var localPhase = phase
                    for i in 0..<frames {
                        samples[i] = BluetoothAudioKeepAlivePolicy.keepAliveSample(phase: localPhase)
                        localPhase += phaseStep
                        if localPhase >= twoPi {
                            localPhase -= twoPi
                        }
                    }
                }
                phase += phaseStep * Double(frames)
                phase.formTruncatingRemainder(dividingBy: twoPi)
                return noErr
            }
            newEngine.attach(source)
            newEngine.connect(source, to: newEngine.mainMixerNode, format: format)
            newEngine.prepare()
            try newEngine.start()
            engine = newEngine
            silenceNode = source
            engineSampleRate = sampleRate
            setRunningSnapshot(newEngine.isRunning)
        }

        private func resetEngineLocked() {
            if let existing = engine {
                if existing.isRunning {
                    existing.stop()
                }
                existing.reset()
            }
            engine = nil
            silenceNode = nil
            engineSampleRate = 0
            setRunningSnapshot(false)
        }

        private func tearDownLocked(releaseResources: Bool) {
            if let existing = engine {
                if existing.isRunning {
                    existing.stop()
                }
                if releaseResources {
                    existing.reset()
                    engine = nil
                    silenceNode = nil
                    engineSampleRate = 0
                }
            }
            setRunningSnapshot(false)
            if sessionActive {
                sessionActive = false
                // Do not pass `.notifyOthersOnDeactivation` for `.ambient` + `.mixWithOthers`:
                // we never interrupted or ducked other audio, and notifying others causes
                // unnecessary Bluetooth route churn/dropouts.
                try? AVAudioSession.sharedInstance().setActive(false, options: [])
            }
        }
    }

    private let worker = EngineWorker()

    private var isKeyboardVisible = false
    private var soundEnabled = false
    private var hasFullAccess = false
    private var isIdle = false
    private var isInterrupted = false
    private var interruptionBeganAt: TimeInterval?
    private var lastSyncTime: TimeInterval = 0
    private var isObservingNotifications = false
    private var idleWorkItem: DispatchWorkItem?
    private var idleTimerGeneration: UInt64 = 0

    func keyboardWillAppear(soundEnabled: Bool, hasFullAccess: Bool) {
        self.isKeyboardVisible = true
        self.soundEnabled = soundEnabled
        self.hasFullAccess = hasFullAccess
        self.isIdle = false
        self.isInterrupted = false
        self.interruptionBeganAt = nil
        installObserversIfNeeded()
        scheduleIdleTimer()
        syncWorker()
    }

    func updateConfig(soundEnabled: Bool, hasFullAccess: Bool) {
        let changed = (self.soundEnabled != soundEnabled) || (self.hasFullAccess != hasFullAccess)
        self.soundEnabled = soundEnabled
        self.hasFullAccess = hasFullAccess
        guard isKeyboardVisible else { return }
        if changed && soundEnabled {
            isIdle = false
            scheduleIdleTimer()
        }
        syncWorker()
    }

    func recordKeyActivity() {
        guard isKeyboardVisible, soundEnabled, hasFullAccess else { return }
        let wasIdle = isIdle
        isIdle = false
        scheduleIdleTimer()

        let now = ProcessInfo.processInfo.systemUptime
        let interruptionAge = interruptionBeganAt.map { now - $0 }
        let action = BluetoothAudioKeepAlivePolicy.keyActivitySyncAction(
            wasIdle: wasIdle,
            isEngineRunning: worker.isRunningSnapshot,
            isInterrupted: isInterrupted,
            interruptionAge: interruptionAge,
            sinceLastSync: now - lastSyncTime
        )
        if action.clearStaleInterruption {
            isInterrupted = false
            interruptionBeganAt = nil
        }
        if action.shouldSync {
            syncWorker()
        }
    }

    func keyboardWillDisappear() {
        isKeyboardVisible = false
        isIdle = false
        isInterrupted = false
        interruptionBeganAt = nil
        cancelIdleTimer()
        removeObserversIfNeeded()
        worker.stop(releaseResources: true)
    }

    func handleMemoryWarning() {
        cancelIdleTimer()
        isIdle = true
        worker.stop(releaseResources: true)
    }

    // MARK: - Idle Timer

    private func scheduleIdleTimer() {
        cancelIdleTimer()
        guard isKeyboardVisible, soundEnabled, hasFullAccess else { return }
        idleTimerGeneration &+= 1
        let generation = idleTimerGeneration
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self,
                      self.idleTimerGeneration == generation,
                      self.isKeyboardVisible else { return }
                self.isIdle = true
                self.worker.stop(releaseResources: false)
            }
        }
        idleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTimeout, execute: item)
    }

    private func cancelIdleTimer() {
        idleTimerGeneration &+= 1
        idleWorkItem?.cancel()
        idleWorkItem = nil
    }

    // MARK: - Notifications

    private func installObserversIfNeeded() {
        guard !isObservingNotifications else { return }
        isObservingNotifications = true
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleSecondaryAudioHint(_:)),
            name: AVAudioSession.silenceSecondaryAudioHintNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleEngineConfigurationChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )
    }

    private func removeObserversIfNeeded() {
        guard isObservingNotifications else { return }
        isObservingNotifications = false
        let center = NotificationCenter.default
        center.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        center.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: nil)
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard isKeyboardVisible else { return }
        syncWorker()
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }
        switch type {
        case .began:
            isInterrupted = true
            interruptionBeganAt = ProcessInfo.processInfo.systemUptime
            worker.stop(releaseResources: true)
        case .ended:
            isInterrupted = false
            interruptionBeganAt = nil
            if isKeyboardVisible && !isIdle {
                syncWorker(forceRebuild: true)
            }
        @unknown default:
            break
        }
    }

    @objc private func handleSecondaryAudioHint(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt,
              let type = AVAudioSession.SilenceSecondaryAudioHintType(rawValue: rawType) else {
            return
        }
        switch type {
        case .begin:
            // Another app started playing audio, so Bluetooth A2DP is already active.
            worker.stop(releaseResources: false)
        case .end:
            if isKeyboardVisible && !isIdle {
                syncWorker()
            }
        @unknown default:
            break
        }
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        isInterrupted = false
        interruptionBeganAt = nil
        lastSyncTime = ProcessInfo.processInfo.systemUptime
        worker.handleMediaServicesReset(
            visible: isKeyboardVisible,
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            isIdle: isIdle
        )
    }

    @objc private func handleEngineConfigurationChange(_ notification: Notification) {
        let changedEngine = notification.object as? AVAudioEngine
        lastSyncTime = ProcessInfo.processInfo.systemUptime
        worker.handleConfigurationChange(
            changedEngine: changedEngine,
            visible: isKeyboardVisible,
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            isIdle: isIdle,
            isInterrupted: isInterrupted
        )
    }

    private func syncWorker(forceRebuild: Bool = false) {
        lastSyncTime = ProcessInfo.processInfo.systemUptime
        worker.sync(
            visible: isKeyboardVisible,
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            isIdle: isIdle,
            isInterrupted: isInterrupted,
            forceRebuild: forceRebuild
        )
    }
}

import AVFAudio
import Foundation

/// Pure decision helper for whether the keyboard extension should run a silent
/// A2DP keep-alive stream to prevent AirPods / Bluetooth headsets from sleeping
/// between keystrokes.
public enum BluetoothAudioKeepAlivePolicy {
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
}

/// Maintains a zero-amplitude `AVAudioEngine` stream on a dedicated serial queue
/// while the keyboard is visible with key-click sounds enabled over a Bluetooth
/// audio route (such as AirPods). This prevents A2DP from dropping into idle/sniff
/// mode between bursts of typing while strictly using `.ambient` + `.mixWithOthers`
/// so background media playback and AirPods listening modes are never disrupted.
@MainActor
final class BluetoothAudioKeepAlive {
    /// Automatically release the Bluetooth audio stream after this idle window
    /// to preserve AirPods battery when the keyboard is left open without typing.
    private static let idleTimeout: TimeInterval = 15.0

    /// Serial queue-owned container for `AVAudioEngine` and `AVAudioSession` state.
    private final class EngineWorker: @unchecked Sendable {
        private let queue = DispatchQueue(
            label: "com.shuishui.keyboard.audio.keepalive",
            qos: .userInitiated
        )
        private var engine: AVAudioEngine?
        private var silenceNode: AVAudioSourceNode?
        private var sessionActive = false

        func sync(
            visible: Bool,
            soundEnabled: Bool,
            hasFullAccess: Bool,
            isIdle: Bool,
            isInterrupted: Bool
        ) {
            queue.async { [self] in
                guard visible, soundEnabled, hasFullAccess, !isIdle, !isInterrupted else {
                    tearDownLocked(releaseResources: !visible || isInterrupted)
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
                startLocked(session: session)
            }
        }

        func stop(releaseResources: Bool) {
            queue.async { [self] in
                tearDownLocked(releaseResources: releaseResources)
            }
        }

        private func startLocked(session: AVAudioSession) {
            do {
                if !sessionActive {
                    try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                    try session.setActive(true, options: [])
                    sessionActive = true
                }

                if let existing = engine {
                    if !existing.isRunning {
                        try existing.start()
                    }
                    return
                }

                let newEngine = AVAudioEngine()
                let sampleRate = max(24_000, session.sampleRate > 0 ? session.sampleRate : 44_100)
                guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                    return
                }
                let source = AVAudioSourceNode(format: format) { _, _, _, audioBufferList -> OSStatus in
                    let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
                    for buf in abl {
                        if let data = buf.mData {
                            memset(data, 0, Int(buf.mDataByteSize))
                        }
                    }
                    return noErr
                }
                newEngine.attach(source)
                newEngine.connect(source, to: newEngine.mainMixerNode, format: format)
                newEngine.prepare()
                try newEngine.start()
                engine = newEngine
                silenceNode = source
            } catch {
                // Keyboard extensions without full access or under audio contention
                // may fail to activate AVAudioSession; degrade silently to default playback.
                tearDownLocked(releaseResources: true)
            }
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
                }
            }
            if sessionActive {
                sessionActive = false
                try? AVAudioSession.sharedInstance().setActive(
                    false,
                    options: [.notifyOthersOnDeactivation]
                )
            }
        }
    }

    private let worker = EngineWorker()

    private var isKeyboardVisible = false
    private var soundEnabled = false
    private var hasFullAccess = false
    private var isIdle = false
    private var isInterrupted = false
    private var isObservingNotifications = false
    private var idleWorkItem: DispatchWorkItem?

    func keyboardWillAppear(soundEnabled: Bool, hasFullAccess: Bool) {
        self.isKeyboardVisible = true
        self.soundEnabled = soundEnabled
        self.hasFullAccess = hasFullAccess
        self.isIdle = false
        self.isInterrupted = false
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
        if wasIdle {
            syncWorker()
        }
    }

    func keyboardWillDisappear() {
        isKeyboardVisible = false
        isIdle = false
        isInterrupted = false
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
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isKeyboardVisible else { return }
                self.isIdle = true
                self.worker.stop(releaseResources: false)
            }
        }
        idleWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleTimeout, execute: item)
    }

    private func cancelIdleTimer() {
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
    }

    private func removeObserversIfNeeded() {
        guard isObservingNotifications else { return }
        isObservingNotifications = false
        let center = NotificationCenter.default
        center.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.silenceSecondaryAudioHintNotification, object: nil)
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
            worker.stop(releaseResources: true)
        case .ended:
            isInterrupted = false
            if isKeyboardVisible && !isIdle {
                syncWorker()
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

    private func syncWorker() {
        worker.sync(
            visible: isKeyboardVisible,
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            isIdle: isIdle,
            isInterrupted: isInterrupted
        )
    }
}

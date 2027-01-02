import AudioToolbox
import AVFAudio
import Foundation
import os
import ShuiShuiLogic

/// Real-time-safe 8-voice polyphonic click mixer driven directly by an `AVAudioSourceNode`
/// render callback, eliminating `AVAudioPlayerNode` scheduling queue latency and runtime
/// sample-rate conversion for instant touch-to-sound responsiveness.
private final class KeySoundRealtimeMixer: @unchecked Sendable {
    private struct PendingTrigger {
        var slot: Int = 0
        var gain: Float = 0
    }

    private struct ActiveVoice {
        var slot: Int = -1
        var position: Int = 0
        var gain: Float = 0
    }

    private struct PendingQueue {
        var slots: (
            PendingTrigger, PendingTrigger, PendingTrigger, PendingTrigger,
            PendingTrigger, PendingTrigger, PendingTrigger, PendingTrigger
        ) = (
            PendingTrigger(), PendingTrigger(), PendingTrigger(), PendingTrigger(),
            PendingTrigger(), PendingTrigger(), PendingTrigger(), PendingTrigger()
        )
        var count: Int = 0

        mutating func push(_ trigger: PendingTrigger) {
            let index = count < 8 ? count : 7
            switch index {
            case 0: slots.0 = trigger
            case 1: slots.1 = trigger
            case 2: slots.2 = trigger
            case 3: slots.3 = trigger
            case 4: slots.4 = trigger
            case 5: slots.5 = trigger
            case 6: slots.6 = trigger
            default: slots.7 = trigger
            }
            if count < 8 { count += 1 }
        }

        func item(at index: Int) -> PendingTrigger {
            switch index {
            case 0: return slots.0
            case 1: return slots.1
            case 2: return slots.2
            case 3: return slots.3
            case 4: return slots.4
            case 5: return slots.5
            case 6: return slots.6
            default: return slots.7
            }
        }
    }

    private let banks: [[Float]]
    private let pendingLock = OSAllocatedUnfairLock(initialState: PendingQueue())
    // Audio-thread-only state; never accessed off the CoreAudio render thread.
    private var voices: [ActiveVoice] = Array(repeating: ActiveVoice(), count: 8)
    private var nextVoiceIndex = 0

    init(banks: [[Float]]) {
        self.banks = banks
    }

    func trigger(slot: Int, gain: Float) {
        guard slot >= 0, slot < banks.count, !banks[slot].isEmpty else { return }
        pendingLock.withLock { queue in
            queue.push(PendingTrigger(slot: slot, gain: gain))
        }
    }

    func render(frameCount: Int, audioBufferList: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        var drained = PendingQueue()
        pendingLock.withLock { queue in
            drained = queue
            queue.count = 0
        }

        if drained.count > 0 {
            for i in 0..<drained.count {
                let trig = drained.item(at: i)
                var chosen = -1
                for v in 0..<voices.count where voices[v].slot < 0 {
                    chosen = v
                    break
                }
                if chosen < 0 {
                    chosen = nextVoiceIndex
                    nextVoiceIndex = (nextVoiceIndex + 1) % voices.count
                }
                voices[chosen] = ActiveVoice(slot: trig.slot, position: 0, gain: trig.gain)
            }
        }

        let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
        guard let firstBuf = abl.first, let raw = firstBuf.mData else { return noErr }
        let out = raw.assumingMemoryBound(to: Float.self)

        // Zero output buffer first.
        for i in 0..<frameCount {
            out[i] = 0
        }

        var hadActive = false
        for v in 0..<voices.count {
            let slot = voices[v].slot
            guard slot >= 0, slot < banks.count else { continue }
            hadActive = true
            let bank = banks[slot]
            var pos = voices[v].position
            let gain = voices[v].gain
            let remaining = bank.count - pos
            let count = min(frameCount, remaining)
            bank.withUnsafeBufferPointer { ptr in
                guard let base = ptr.baseAddress else { return }
                for i in 0..<count {
                    out[i] += base[pos + i] * gain
                }
            }
            pos += count
            if pos >= bank.count {
                voices[v].slot = -1
                voices[v].position = 0
            } else {
                voices[v].position = pos
            }
        }

        // Gentle soft-limiter if multiple overlapping voices exceed full scale.
        if hadActive {
            for i in 0..<frameCount {
                let s = out[i]
                if s > 0.98 || s < -0.98 {
                    out[i] = tanhf(s)
                }
            }
        }

        // Mirror mono render into additional channels if present.
        if abl.count > 1 {
            for idx in 1..<abl.count {
                guard let chData = abl[idx].mData else { continue }
                let chOut = chData.assumingMemoryBound(to: Float.self)
                chOut.update(from: out, count: frameCount)
            }
        }
        return noErr
    }
}

/// Ultra-low-latency `AVAudioSourceNode` key-click engine for real recorded mechanical
/// keyboard switch samples inside iOS keyboard extensions.
@MainActor
final class KeySoundEngine {
    private final class Worker: @unchecked Sendable {
        /// Slot layout per switch style:
        /// 0..3 = character variants, 4 = delete, 5 = modifier/space
        private static let deleteSlot = KeySoundCatalog.characterVariantCount
        private static let modifierSlot = KeySoundCatalog.characterVariantCount + 1

        private struct LiveState {
            var mixer: KeySoundRealtimeMixer?
            var style: KeySoundStyle?
            var eq: KeySoundEQSettings?
            var isRunning: Bool = false
            var lastActivityTime: CFAbsoluteTime = 0
            var idleTimerArmed: Bool = false
        }

        private let queue = DispatchQueue(
            label: "com.shuishui.keyboard.audio.keysound",
            qos: .userInteractive
        )
        private let liveLock = OSAllocatedUnfairLock(initialState: LiveState())
        private let variantLock = OSAllocatedUnfairLock(initialState: -1)

        private var engine: AVAudioEngine?
        private var sourceNode: AVAudioSourceNode?
        private var engineSampleRate: Double = 0
        private var loadedStyle: KeySoundStyle?
        private var loadedEQ: KeySoundEQSettings?
        private var cachedBanks: [[Float]]?
        private var cachedBanksStyle: KeySoundStyle?
        private var cachedBanksEQ: KeySoundEQSettings?
        private var cachedBanksSampleRate: Double = 0
        private var sessionActive = false
        private var isInterrupted = false
        private var idleWorkItem: DispatchWorkItem?
        private static let speakerIdleTimeout: TimeInterval = 3.5
        private static let bluetoothIdleTimeout: TimeInterval = 10.0

        /// Warms up `AVAudioEngine` during keyboard presentation so the very first key tap
        /// hits the zero-latency lock-free fast path, while arming the idle auto-sleep timer
        /// so leaving the keyboard open without typing sleeps automatically after a few seconds.
        func prepare(soundEnabled: Bool, hasFullAccess: Bool, style: KeySoundStyle, eq: KeySoundEQSettings) {
            queue.async { [self] in
                guard soundEnabled, hasFullAccess, !isInterrupted else {
                    if !soundEnabled || !hasFullAccess {
                        tearDownLocked(releaseResources: true, clearSampleCache: true)
                    }
                    return
                }
                if ensureRunningLocked(style: style, eq: eq) {
                    liveLock.withLock { state in
                        state.lastActivityTime = CFAbsoluteTimeGetCurrent()
                        state.idleTimerArmed = true
                    }
                    scheduleIdleSleepLocked()
                }
            }
        }

        /// Fast-path trigger directly from the touch handler without hopping to a background queue
        /// when the engine is already warm and matches `(style, eq)`.
        func play(
            style: KeySoundStyle,
            eq: KeySoundEQSettings,
            volume: Double,
            role: KeySoundRole,
            fallbackSystemSoundID: SystemSoundID
        ) {
            guard volume > 0.001 else { return }
            let gain = KeySoundCatalog.outputGain(forVolume: volume)
            guard gain > 0.001 else { return }

            let slot = resolvedSlot(for: role)
            let now = CFAbsoluteTimeGetCurrent()
            let (fastMixer, shouldArmIdle): (KeySoundRealtimeMixer?, Bool) = liveLock.withLock { state in
                guard state.isRunning, state.style == style, state.eq == eq else { return (nil, false) }
                state.lastActivityTime = now
                let arm = !state.idleTimerArmed
                if arm { state.idleTimerArmed = true }
                return (state.mixer, arm)
            }
            if let fastMixer {
                fastMixer.trigger(slot: slot, gain: gain)
                if shouldArmIdle {
                    scheduleIdleSleep()
                }
                return
            }

            // Cold start or style/EQ switch: start/rebuild asynchronously and trigger immediately.
            queue.async { [self] in
                guard !isInterrupted,
                      ensureRunningLocked(style: style, eq: eq),
                      let mixer = liveLock.withLock({ state -> KeySoundRealtimeMixer? in
                          state.lastActivityTime = CFAbsoluteTimeGetCurrent()
                          state.idleTimerArmed = true
                          return state.mixer
                      }) else {
                    AudioServicesPlaySystemSound(fallbackSystemSoundID)
                    return
                }
                mixer.trigger(slot: slot, gain: gain)
                scheduleIdleSleepLocked()
            }
        }

        func stop(releaseResources: Bool) {
            queue.async { [self] in
                tearDownLocked(releaseResources: releaseResources, clearSampleCache: releaseResources)
            }
        }

        func handleInterruptionBegan() {
            queue.async { [self] in
                isInterrupted = true
                tearDownLocked(releaseResources: true, clearSampleCache: false)
            }
        }

        func handleInterruptionEnded(shouldResume: Bool, style: KeySoundStyle, eq: KeySoundEQSettings) {
            _ = shouldResume
            _ = style
            _ = eq
            queue.async { [self] in
                isInterrupted = false
                // Stay asleep until the next key tap instead of spinning CoreAudio while idle.
            }
        }

        func handleRouteOrConfigChange(shouldResume: Bool, style: KeySoundStyle, eq: KeySoundEQSettings) {
            _ = shouldResume
            _ = style
            _ = eq
            queue.async { [self] in
                guard engine != nil else { return }
                let hwRate = resolvedSampleRate(for: AVAudioSession.sharedInstance())
                let needsRebuild = !(engine?.isRunning ?? false)
                    || abs(hwRate - engineSampleRate) > 1.0
                if needsRebuild {
                    tearDownLocked(releaseResources: true, clearSampleCache: abs(hwRate - cachedBanksSampleRate) > 1.0)
                }
            }
        }

        func handleMediaServicesReset(shouldResume: Bool, style: KeySoundStyle, eq: KeySoundEQSettings) {
            _ = shouldResume
            _ = style
            _ = eq
            queue.async { [self] in
                cancelIdleSleepLocked()
                engine = nil
                sourceNode = nil
                engineSampleRate = 0
                loadedStyle = nil
                loadedEQ = nil
                sessionActive = false
                isInterrupted = false
                liveLock.withLock {
                    $0.mixer = nil
                    $0.style = nil
                    $0.eq = nil
                    $0.isRunning = false
                }
            }
        }

        private func scheduleIdleSleep() {
            queue.async { [self] in
                scheduleIdleSleepLocked()
            }
        }

        private func cancelIdleSleepLocked() {
            idleWorkItem?.cancel()
            idleWorkItem = nil
            liveLock.withLock { $0.idleTimerArmed = false }
        }

        private func scheduleIdleSleepLocked(delay overrideDelay: TimeInterval? = nil) {
            idleWorkItem?.cancel()
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            let isBluetooth = outputs.contains { BluetoothAudioKeepAlivePolicy.isBluetoothAudioPort($0.portType) }
            let timeout = isBluetooth ? Self.bluetoothIdleTimeout : Self.speakerIdleTimeout
            let delay = max(0.2, overrideDelay ?? timeout)
            let item = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.idleWorkItem = nil
                let elapsed = CFAbsoluteTimeGetCurrent() - self.liveLock.withLock { $0.lastActivityTime }
                if elapsed + 0.05 < timeout, self.engine?.isRunning == true {
                    self.scheduleIdleSleepLocked(delay: timeout - elapsed)
                    return
                }
                // Stop CoreAudio and deactivate AVAudioSession while keeping decoded sample banks cached.
                self.tearDownLocked(releaseResources: true, clearSampleCache: false)
            }
            idleWorkItem = item
            queue.asyncAfter(deadline: .now() + delay, execute: item)
        }

        // MARK: - Helpers

        private func resolvedSlot(for role: KeySoundRole) -> Int {
            switch role {
            case .character:
                let count = KeySoundCatalog.characterVariantCount
                return variantLock.withLock { last in
                    var idx = Int.random(in: 0..<count)
                    if idx == last {
                        idx = (idx + 1) % count
                    }
                    last = idx
                    return idx
                }
            case .delete:
                return Self.deleteSlot
            case .modifier:
                return Self.modifierSlot
            }
        }

        private func ensureRunningLocked(
            style: KeySoundStyle,
            eq: KeySoundEQSettings,
            forceRebuild: Bool = false
        ) -> Bool {
            let session = AVAudioSession.sharedInstance()
            let targetSampleRate = resolvedSampleRate(for: session)
            let rateChanged = engine != nil
                && engineSampleRate > 0
                && abs(engineSampleRate - targetSampleRate) > 1.0
            let configChanged = loadedStyle != style || loadedEQ != eq

            if forceRebuild || rateChanged || configChanged {
                resetEngineLocked()
            }

            if let existing = engine, existing.isRunning, sessionActive, loadedStyle == style, loadedEQ == eq {
                liveLock.withLock { $0.isRunning = true }
                return true
            }

            do {
                try session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
                // Keep 5 ms IO buffer during active typing for crisp zero-lag click response;
                // battery is protected by automatic idle sleep (3.5s speaker / 10s Bluetooth).
                try? session.setPreferredIOBufferDuration(0.005)
                try session.setActive(true, options: [])
                sessionActive = true

                let sampleRate = resolvedSampleRate(for: session)
                guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                    return false
                }
                let banks = loadOrCachedBanksLocked(style: style, eq: eq, sampleRate: sampleRate)
                guard banks.contains(where: { !$0.isEmpty }) else {
                    return false
                }

                let mixer = KeySoundRealtimeMixer(banks: banks)
                let node = AVAudioSourceNode(format: pcmFormat) { _, _, frameCount, audioBufferList -> OSStatus in
                    mixer.render(frameCount: Int(frameCount), audioBufferList: audioBufferList)
                }

                let newEngine = AVAudioEngine()
                newEngine.attach(node)
                newEngine.connect(node, to: newEngine.mainMixerNode, format: pcmFormat)
                newEngine.mainMixerNode.outputVolume = 1.0
                newEngine.prepare()
                try newEngine.start()

                self.engine = newEngine
                self.sourceNode = node
                self.engineSampleRate = sampleRate
                self.loadedStyle = style
                self.loadedEQ = eq
                liveLock.withLock {
                    $0.mixer = mixer
                    $0.style = style
                    $0.eq = eq
                    $0.isRunning = newEngine.isRunning
                }
                return newEngine.isRunning
            } catch {
                tearDownLocked(releaseResources: true, clearSampleCache: false)
                return false
            }
        }

        private func loadOrCachedBanksLocked(
            style: KeySoundStyle,
            eq: KeySoundEQSettings,
            sampleRate: Double
        ) -> [[Float]] {
            if let cachedBanks,
               cachedBanksStyle == style,
               cachedBanksEQ == eq,
               abs(cachedBanksSampleRate - sampleRate) <= 1.0 {
                return cachedBanks
            }
            guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                return []
            }
            let banks = Self.loadSampleBanks(style: style, eq: eq, targetFormat: pcmFormat)
            cachedBanks = banks
            cachedBanksStyle = style
            cachedBanksEQ = eq
            cachedBanksSampleRate = sampleRate
            return banks
        }

        private static func loadSampleBanks(
            style: KeySoundStyle,
            eq: KeySoundEQSettings,
            targetFormat: AVAudioFormat
        ) -> [[Float]] {
            let sr = targetFormat.sampleRate
            var banks: [[Float]] = []
            let charURLs = KeySoundCatalog.sampleURLs(style: style, role: .character)
            for i in 0..<KeySoundCatalog.characterVariantCount {
                if i < charURLs.count {
                    let raw = loadFloats(from: charURLs[i], targetFormat: targetFormat)
                    banks.append(KeySoundDSP.process(raw, sampleRate: sr, eq: eq))
                } else {
                    banks.append([])
                }
            }
            let delURL = KeySoundCatalog.sampleURLs(style: style, role: .delete).first
            let delRaw = delURL.map { loadFloats(from: $0, targetFormat: targetFormat) } ?? []
            banks.append(KeySoundDSP.process(delRaw, sampleRate: sr, eq: eq))
            let modURL = KeySoundCatalog.sampleURLs(style: style, role: .modifier).first
            let modRaw = modURL.map { loadFloats(from: $0, targetFormat: targetFormat) } ?? []
            banks.append(KeySoundDSP.process(modRaw, sampleRate: sr, eq: eq))
            return banks
        }

        private static func loadFloats(from url: URL, targetFormat: AVAudioFormat) -> [Float] {
            guard let file = try? AVAudioFile(forReading: url) else { return [] }
            let srcFormat = file.processingFormat
            let srcFrames = AVAudioFrameCount(file.length)
            guard srcFrames > 0,
                  let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcFrames) else {
                return []
            }
            do {
                try file.read(into: srcBuffer)
            } catch {
                return []
            }

            let finalBuffer: AVAudioPCMBuffer
            if abs(srcFormat.sampleRate - targetFormat.sampleRate) < 1.0,
               srcFormat.channelCount == targetFormat.channelCount,
               srcFormat.commonFormat == targetFormat.commonFormat {
                finalBuffer = srcBuffer
            } else {
                guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else { return [] }
                let ratio = targetFormat.sampleRate / srcFormat.sampleRate
                let dstCapacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 32
                guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: dstCapacity) else {
                    return []
                }
                var consumed = false
                var convError: NSError?
                let status = converter.convert(to: dstBuffer, error: &convError) { _, outStatus in
                    if consumed {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    consumed = true
                    outStatus.pointee = .haveData
                    return srcBuffer
                }
                guard status != .error, convError == nil, dstBuffer.frameLength > 0 else { return [] }
                finalBuffer = dstBuffer
            }

            guard let channel = finalBuffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: channel, count: Int(finalBuffer.frameLength)))
        }

        private func resolvedSampleRate(for session: AVAudioSession) -> Double {
            let hw = session.sampleRate
            return hw >= 8_000 ? hw : 44_100
        }

        private func resetEngineLocked() {
            liveLock.withLock {
                $0.mixer = nil
                $0.style = nil
                $0.eq = nil
                $0.isRunning = false
            }
            if let existing = engine {
                if existing.isRunning {
                    existing.stop()
                }
                existing.reset()
            }
            engine = nil
            sourceNode = nil
            engineSampleRate = 0
            loadedStyle = nil
            loadedEQ = nil
        }

        private func tearDownLocked(releaseResources: Bool, clearSampleCache: Bool) {
            cancelIdleSleepLocked()
            if releaseResources {
                resetEngineLocked()
            } else if let existing = engine {
                liveLock.withLock { $0.isRunning = false }
                if existing.isRunning {
                    existing.stop()
                }
            }
            if clearSampleCache {
                cachedBanks = nil
                cachedBanksStyle = nil
                cachedBanksEQ = nil
                cachedBanksSampleRate = 0
            }
            if sessionActive {
                sessionActive = false
                try? AVAudioSession.sharedInstance().setActive(false, options: [])
            }
        }
    }

    private let worker = Worker()
    private var isKeyboardVisible = false
    private var soundEnabled = false
    private var hasFullAccess = false
    private var style: KeySoundStyle = PreferencesStore.defaultKeySoundStyle
    private var eq: KeySoundEQSettings = PreferencesStore.defaultKeySoundStyle.defaultEQ
    private var isObservingNotifications = false

    func keyboardWillAppear(
        soundEnabled: Bool,
        hasFullAccess: Bool,
        style: KeySoundStyle,
        eq: KeySoundEQSettings
    ) {
        self.isKeyboardVisible = true
        self.soundEnabled = soundEnabled
        self.hasFullAccess = hasFullAccess
        self.style = style
        self.eq = eq
        installObserversIfNeeded()
        worker.prepare(soundEnabled: soundEnabled, hasFullAccess: hasFullAccess, style: style, eq: eq)
    }

    func updateConfig(
        soundEnabled: Bool,
        hasFullAccess: Bool,
        style: KeySoundStyle,
        eq: KeySoundEQSettings
    ) {
        self.soundEnabled = soundEnabled
        self.hasFullAccess = hasFullAccess
        self.style = style
        self.eq = eq
        guard isKeyboardVisible else { return }
        worker.prepare(soundEnabled: soundEnabled, hasFullAccess: hasFullAccess, style: style, eq: eq)
    }

    func play(
        style: KeySoundStyle,
        eq: KeySoundEQSettings,
        volume: Double,
        role: KeySoundRole,
        fallbackSystemSoundID: SystemSoundID
    ) {
        self.style = style
        self.eq = eq
        worker.play(
            style: style,
            eq: eq,
            volume: volume,
            role: role,
            fallbackSystemSoundID: fallbackSystemSoundID
        )
    }

    func keyboardWillDisappear() {
        isKeyboardVisible = false
        removeObserversIfNeeded()
        worker.stop(releaseResources: true)
    }

    func handleMemoryWarning() {
        worker.stop(releaseResources: true)
    }

    // MARK: - Notifications

    private func installObserversIfNeeded() {
        guard !isObservingNotifications else { return }
        isObservingNotifications = true
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleRouteOrConfigChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleRouteOrConfigChange(_:)),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleMediaServicesReset(_:)),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    private func removeObserversIfNeeded() {
        guard isObservingNotifications else { return }
        isObservingNotifications = false
        let center = NotificationCenter.default
        center.removeObserver(self, name: AVAudioSession.interruptionNotification, object: nil)
        center.removeObserver(self, name: AVAudioSession.routeChangeNotification, object: nil)
        center.removeObserver(self, name: .AVAudioEngineConfigurationChange, object: nil)
        center.removeObserver(self, name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }
        switch type {
        case .began:
            worker.handleInterruptionBegan()
        case .ended:
            worker.handleInterruptionEnded(
                shouldResume: isKeyboardVisible && soundEnabled && hasFullAccess,
                style: style,
                eq: eq
            )
        @unknown default:
            break
        }
    }

    @objc private func handleRouteOrConfigChange(_ notification: Notification) {
        worker.handleRouteOrConfigChange(
            shouldResume: isKeyboardVisible && soundEnabled && hasFullAccess,
            style: style,
            eq: eq
        )
    }

    @objc private func handleMediaServicesReset(_ notification: Notification) {
        worker.handleMediaServicesReset(
            shouldResume: isKeyboardVisible && soundEnabled && hasFullAccess,
            style: style,
            eq: eq
        )
    }
}

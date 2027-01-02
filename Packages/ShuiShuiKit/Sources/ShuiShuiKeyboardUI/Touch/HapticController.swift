import AudioToolbox
import ShuiShuiLogic
import UIKit

public enum KeyFeedbackKind: Sendable {
    case character
    case delete
    case modifier

    var systemSoundID: SystemSoundID {
        switch self {
        case .character: return 1123
        case .delete: return 1155
        case .modifier: return 1156
        }
    }

    var soundRole: KeySoundRole {
        switch self {
        case .character: return .character
        case .delete: return .delete
        case .modifier: return .modifier
        }
    }
}

/// Zero-latency haptic & system key-click controller for keyboard extensions.
@MainActor
public final class HapticController {
    /// Shared instance across keyboard layouts and drawers so a single Taptic Engine
    /// session stays warm without competing generators.
    public static let shared = HapticController()

    private weak var attachedView: UIView?
    private var rigidImpact: UIImpactFeedbackGenerator
    private var selectionFeedback: UISelectionFeedbackGenerator
    private let audioKeepAlive = BluetoothAudioKeepAlive()
    private let soundEngine = KeySoundEngine()
    public var soundStyle: KeySoundStyle = PreferencesStore.defaultKeySoundStyle
    public var soundEQ: KeySoundEQSettings = PreferencesStore.defaultKeySoundStyle.defaultEQ
    private var lastImpactTime: CFTimeInterval = 0
    private var lastRepeatTime: CFTimeInterval = 0
    private var lastPrepareTime: CFTimeInterval = 0

    /// Minimum interval between consecutive impacts to prevent Taptic Engine
    /// queueing/smearing when two fingers land almost simultaneously.
    private static let minImpactInterval: CFTimeInterval = 0.028
    /// Window for rapid typing where impact intensity is slightly attenuated so
    /// consecutive pulses stay crisp and distinct.
    private static let rapidTypingWindow: CFTimeInterval = 0.075
    /// Minimum interval between delete-repeat micro-pulses during long-press acceleration.
    private static let minDeleteRepeatInterval: CFTimeInterval = 0.048
    /// Re-warm Taptic Engine if the previous `prepare()` window (~1-2s) has likely expired.
    private static let prepareStaleInterval: CFTimeInterval = 1.2

    public init() {
        self.rigidImpact = UIImpactFeedbackGenerator(style: .rigid)
        self.selectionFeedback = UISelectionFeedbackGenerator()
    }

    /// Rebinds feedback generators to a mounted view on iOS 17.5+ so Taptic Engine
    /// stays active inside keyboard extensions.
    public func attach(to view: UIView) {
        guard attachedView !== view else { return }
        attachedView = view
        if #available(iOS 17.5, *) {
            rigidImpact = UIImpactFeedbackGenerator(style: .rigid, view: view)
            selectionFeedback = UISelectionFeedbackGenerator(view: view)
        }
        rigidImpact.prepare()
        lastPrepareTime = CACurrentMediaTime()
    }

    public func prepare(strength: HapticStrength = .medium) {
        _ = strength
        rigidImpact.prepare()
        lastPrepareTime = CACurrentMediaTime()
    }

    public func prepareIfStale(hapticsEnabled: Bool) {
        guard hapticsEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastPrepareTime >= Self.prepareStaleInterval else { return }
        rigidImpact.prepare()
        lastPrepareTime = now
    }

    public func keyboardWillAppear(
        hapticsEnabled: Bool,
        soundEnabled: Bool,
        soundStyle: KeySoundStyle = PreferencesStore.defaultKeySoundStyle,
        soundEQ: KeySoundEQSettings = PreferencesStore.defaultKeySoundStyle.defaultEQ,
        hasFullAccess: Bool
    ) {
        self.soundStyle = soundStyle
        self.soundEQ = soundEQ
        if hapticsEnabled {
            prepare()
        }
        soundEngine.keyboardWillAppear(
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            style: soundStyle,
            eq: soundEQ
        )
        // KeySoundEngine already owns the AVAudioSession stream (including Bluetooth idle
        // retention) when Full Access + key sounds are enabled; avoid spinning a second
        // concurrent AVAudioEngine via BluetoothAudioKeepAlive.
        audioKeepAlive.keyboardWillAppear(
            soundEnabled: false,
            hasFullAccess: hasFullAccess
        )
    }

    public func keyboardDidAppear(
        hapticsEnabled: Bool,
        soundEnabled: Bool,
        soundStyle: KeySoundStyle = PreferencesStore.defaultKeySoundStyle,
        soundEQ: KeySoundEQSettings = PreferencesStore.defaultKeySoundStyle.defaultEQ,
        hasFullAccess: Bool
    ) {
        self.soundStyle = soundStyle
        self.soundEQ = soundEQ
        if hapticsEnabled {
            prepare()
        }
        soundEngine.updateConfig(
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            style: soundStyle,
            eq: soundEQ
        )
        audioKeepAlive.updateConfig(
            soundEnabled: false,
            hasFullAccess: hasFullAccess
        )
    }

    public func refreshAudioKeepAlive(
        soundEnabled: Bool,
        soundStyle: KeySoundStyle? = nil,
        soundEQ: KeySoundEQSettings? = nil,
        hasFullAccess: Bool
    ) {
        if let soundStyle {
            self.soundStyle = soundStyle
        }
        if let soundEQ {
            self.soundEQ = soundEQ
        }
        soundEngine.updateConfig(
            soundEnabled: soundEnabled,
            hasFullAccess: hasFullAccess,
            style: self.soundStyle,
            eq: self.soundEQ
        )
        audioKeepAlive.updateConfig(
            soundEnabled: false,
            hasFullAccess: hasFullAccess
        )
    }

    public func keyboardWillDisappear() {
        soundEngine.keyboardWillDisappear()
        audioKeepAlive.keyboardWillDisappear()
    }

    public func keyboardDidReceiveMemoryWarning() {
        soundEngine.handleMemoryWarning()
        audioKeepAlive.handleMemoryWarning()
    }

    public func triggerKeyTap(
        hapticsEnabled: Bool,
        hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength,
        soundEnabled: Bool,
        soundVolume: Double = PreferencesStore.defaultKeySoundVolume,
        kind: KeyFeedbackKind = .character,
        hasFullAccess: Bool = true
    ) {
        if hapticsEnabled {
            triggerImpact(strength: hapticStrength, kind: kind)
        }
        if soundEnabled {
            triggerSound(volume: soundVolume, kind: kind, hasFullAccess: hasFullAccess)
        }
    }

    public func triggerImpact(strength: HapticStrength, kind: KeyFeedbackKind = .character) {
        let now = CACurrentMediaTime()
        let delta = now - lastImpactTime
        if delta < Self.minImpactInterval {
            return
        }
        lastImpactTime = now
        var intensity = Self.impactIntensity(for: strength, kind: kind)
        if delta < Self.rapidTypingWindow {
            intensity *= 0.85
        }
        rigidImpact.impactOccurred(intensity: intensity)
        rigidImpact.prepare()
        lastPrepareTime = now
    }

    /// Subtle rhythmic micro-pulse during accelerated long-press delete so users
    /// can feel deletion pace and stop cleanly without overshooting.
    public func triggerDeleteRepeat(
        hapticsEnabled: Bool,
        hapticStrength: HapticStrength = PreferencesStore.defaultHapticStrength
    ) {
        guard hapticsEnabled else { return }
        let now = CACurrentMediaTime()
        guard now - lastRepeatTime >= Self.minDeleteRepeatInterval else { return }
        lastRepeatTime = now
        let base = Self.impactIntensity(for: hapticStrength, kind: .delete)
        let repeatIntensity = max(0.22, min(0.42, base * 0.45))
        rigidImpact.impactOccurred(intensity: repeatIntensity)
        rigidImpact.prepare()
    }

    public func triggerSound(
        volume: Double,
        kind: KeyFeedbackKind = .character,
        style: KeySoundStyle? = nil,
        eq: KeySoundEQSettings? = nil,
        hasFullAccess: Bool = true
    ) {
        guard volume > 0.001 else { return }
        if hasFullAccess {
            soundEngine.play(
                style: style ?? soundStyle,
                eq: eq ?? soundEQ,
                volume: volume,
                role: kind.soundRole,
                fallbackSystemSoundID: kind.systemSoundID
            )
        } else {
            UIDevice.current.playInputClick()
        }
    }

    public func triggerCursorStep(hapticsEnabled: Bool) {
        guard hapticsEnabled else { return }
        selectionFeedback.selectionChanged()
        selectionFeedback.prepare()
    }

    public static func impactIntensity(for strength: HapticStrength, kind: KeyFeedbackKind = .character) -> CGFloat {
        let base: CGFloat = switch strength {
        case .light: 0.38
        case .medium: 0.58
        case .strong: 0.80
        case .heavy: 1.00
        }
        switch kind {
        case .character:
            return base
        case .delete:
            return max(0.30, base * 0.92)
        case .modifier:
            return min(1.0, base * 1.15)
        }
    }
}

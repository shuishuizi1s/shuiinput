import Foundation

public enum ShuiShuiAppGroup {
    public static let suiteName = "group.com.shuishui.input.shared"

    public static func sharedDefaults() -> UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    public static func containerURL() -> URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName) {
            return url
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
}

public final class PreferencesStore {
    public static let minKeyboardHeight: Double = 228
    public static let maxKeyboardHeight: Double = 324
    public static let defaultKeyboardHeight: Double = 264
    public static let keyboardHeightStep: Double = 12

    public static let predictionKey = "ss.predictionMode"
    public static let candidateModeKey = "ss.candidateMode"
    public static let cloudPinyinKey = "ss.baiduCloudPinyin"

    private enum Key {
        static let defaultMode = "ss.defaultMode"
        static let currentMode = "ss.currentMode"
        static let enabledModes = "ss.enabledModes"
        static let showNumberRow = "ss.showNumberRow"
        static let enableFlickPunctuation = "ss.enableFlickPunctuation"
        static let enableHaptics = "ss.enableHaptics"
        static let enableKeySound = "ss.enableKeySound"
        static let enableSpaceTrackpad = "ss.enableSpaceTrackpad"
        static let pinyinAutocorrection = "ss.pinyinAutocorrection"
        static let englishAutocorrection = "ss.englishAutocorrection"
        static let doubleSpacePeriod = "ss.doubleSpacePeriod"
        static let keyboardHeight = "ss.keyboardHeight"
        static let visualStyle = "ss.visualStyle"
        static let rimeDeployedVersion = "ss.rimeDeployedVersion"
        static let userDictionaryResetGeneration = "ss.userDictionaryResetGeneration"
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = ShuiShuiAppGroup.sharedDefaults()) {
        self.defaults = defaults
    }

    #if os(macOS)
    /// Registration supplies fallbacks only. Saved preferences always take precedence.
    public static func macInputMethod() -> PreferencesStore {
        let defaults = UserDefaults.standard
        defaults.register(defaults: [
            predictionKey: PredictionMode.off.rawValue,
            Key.pinyinAutocorrection: CorrectionStrength.off.rawValue,
            Key.englishAutocorrection: CorrectionStrength.off.rawValue,
        ])
        return PreferencesStore(defaults: defaults)
    }
    #endif

    public var predictionMode: PredictionMode {
        get { PredictionMode(rawValue: defaults.string(forKey: Self.predictionKey) ?? "") ?? .local }
        set { defaults.set(newValue.rawValue, forKey: Self.predictionKey) }
    }

    public var candidateMode: CandidateMode {
        get {
            if let raw = defaults.string(forKey: Self.candidateModeKey) {
                return CandidateMode(rawValue: raw) ?? .local
            }
            // Preserve the existing opt-in on upgrade. New installations remain offline.
            return defaults.object(forKey: Self.cloudPinyinKey) as? Bool == true ? .online : .local
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.candidateModeKey)
            defaults.set(newValue == .online, forKey: Self.cloudPinyinKey)
        }
    }

    public var cloudPinyinEnabled: Bool {
        get { candidateMode == .online }
        set { candidateMode = newValue ? .online : .local }
    }

    public var defaultMode: InputMode {
        get {
            guard let raw = defaults.string(forKey: Key.defaultMode),
                  let mode = InputMode(rawValue: raw) else { return .t9 }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: Key.defaultMode) }
    }

    public var currentMode: InputMode {
        get {
            guard let raw = defaults.string(forKey: Key.currentMode),
                  let mode = InputMode(rawValue: raw) else { return defaultMode }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: Key.currentMode) }
    }

    public var enabledModes: [InputMode] {
        get {
            guard let rawList = defaults.stringArray(forKey: Key.enabledModes) else {
                return InputMode.allCases
            }
            let set = Set(rawList.compactMap(InputMode.init(rawValue:)))
            let ordered = InputMode.allCases.filter { set.contains($0) }
            return ordered.isEmpty ? [.t9] : ordered
        }
        set {
            let set = Set(newValue)
            let ordered = InputMode.allCases.filter { set.contains($0) }
            let finalModes = ordered.isEmpty ? [.t9] : ordered
            defaults.set(finalModes.map(\.rawValue), forKey: Key.enabledModes)
            if !finalModes.contains(defaultMode), let first = finalModes.first {
                defaultMode = first
            }
            if !finalModes.contains(currentMode), let first = finalModes.first {
                currentMode = first
            }
        }
    }

    public func isModeEnabled(_ mode: InputMode) -> Bool {
        enabledModes.contains(mode)
    }

    @discardableResult
    public func toggleModeEnabled(_ mode: InputMode) -> Bool {
        var current = enabledModes
        if let idx = current.firstIndex(of: mode) {
            guard current.count > 1 else { return false }
            current.remove(at: idx)
        } else {
            current.append(mode)
        }
        enabledModes = current
        return true
    }

    public func nextEnabledMode(after mode: InputMode) -> InputMode {
        let modes = enabledModes
        guard !modes.isEmpty else { return .t9 }
        if let idx = modes.firstIndex(of: mode) {
            return modes[(idx + 1) % modes.count]
        }
        return modes[0]
    }

    public var showNumberRow: Bool {
        get { defaults.object(forKey: Key.showNumberRow) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.showNumberRow) }
    }

    public var enableFlickPunctuation: Bool {
        get { defaults.object(forKey: Key.enableFlickPunctuation) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableFlickPunctuation) }
    }

    public var enableHaptics: Bool {
        get { defaults.object(forKey: Key.enableHaptics) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableHaptics) }
    }

    public var enableKeySound: Bool {
        get { defaults.object(forKey: Key.enableKeySound) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.enableKeySound) }
    }

    public var enableSpaceTrackpad: Bool {
        get { defaults.object(forKey: Key.enableSpaceTrackpad) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableSpaceTrackpad) }
    }

    private func strength(for key: String) -> CorrectionStrength {
        if let saved = defaults.string(forKey: key), let level = CorrectionStrength(rawValue: saved) {
            return level
        }
        // Earlier versions stored switches. Preserve the user's opt-out.
        return (defaults.object(forKey: key) as? Bool) == false ? .off : .standard
    }

    public var pinyinCorrectionStrength: CorrectionStrength {
        get { strength(for: Key.pinyinAutocorrection) }
        set { defaults.set(newValue.rawValue, forKey: Key.pinyinAutocorrection) }
    }

    public var englishCorrectionStrength: CorrectionStrength {
        get { strength(for: Key.englishAutocorrection) }
        set { defaults.set(newValue.rawValue, forKey: Key.englishAutocorrection) }
    }

    public var doubleSpacePeriod: Bool {
        get { defaults.object(forKey: Key.doubleSpacePeriod) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.doubleSpacePeriod) }
    }

    public var keyboardHeight: Double {
        get {
            guard let raw = defaults.object(forKey: Key.keyboardHeight) as? Double else {
                return Self.defaultKeyboardHeight
            }
            return min(Self.maxKeyboardHeight, max(Self.minKeyboardHeight, raw))
        }
        set {
            let clamped = min(Self.maxKeyboardHeight, max(Self.minKeyboardHeight, newValue))
            defaults.set(clamped, forKey: Key.keyboardHeight)
        }
    }

    public var visualStyle: KeyboardVisualStyle {
        get {
            guard let raw = defaults.string(forKey: Key.visualStyle),
                  let style = KeyboardVisualStyle(rawValue: raw) else { return .nativePrecision }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Key.visualStyle) }
    }

    public var rimeDeployedVersion: String? {
        get { defaults.string(forKey: Key.rimeDeployedVersion) }
        set { defaults.set(newValue, forKey: Key.rimeDeployedVersion) }
    }

    public var userDictionaryResetGeneration: Int {
        get { defaults.integer(forKey: Key.userDictionaryResetGeneration) }
        set { defaults.set(newValue, forKey: Key.userDictionaryResetGeneration) }
    }
}

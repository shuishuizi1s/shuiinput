import Foundation

public enum ShuiShuiAppGroup {
    public static let suiteName = "group.com.shuishui.input.shared"
    private static let cachedSharedDefaults: UserDefaults = UserDefaults(suiteName: suiteName) ?? .standard

    public static func sharedDefaults() -> UserDefaults {
        cachedSharedDefaults
    }

    public static func containerURL() -> URL {
        if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: suiteName) {
            return url
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
    }
}

public enum DecodingProfile: String, CaseIterable, Codable, Sendable {
    /// Default balanced daily profile: keeps 2–4 char prefix words reachable in Top-5,
    /// protects full-pinyin candidates from T9 jianpin crowding, and uses compact beam widths.
    case daily = "daily"
    /// Sentence-first recall profile: prioritizes full-span sentences in Top-5/Top-10 with
    /// wider beam & Pass-2 grammar rerank budgets for long-sentence input.
    case sentence = "sentence"

    public var displayName: String {
        switch self {
        case .daily: return "日常均衡"
        case .sentence: return "整句优先"
        }
    }
}

public enum T9AbbreviationMode: String, CaseIterable, Codable, Sendable {
    /// Full-pinyin + mixed single-digit initial abbreviations anywhere in the sentence
    /// (e.g. `965468` -> `我今天`, `97` -> `微信`).
    case mixed = "mixed"
    /// Trailing-initial abbreviation only: allows `full_syllable(s) + trailing initial`
    /// (e.g. `64648` -> `明天`, `965468` -> `我今天`), disabling mid-sentence mixed initials
    /// and pure 2–4 key initial abbreviations.
    case trailingOnly = "trailingOnly"
    /// Full-pinyin only: disables all T9 single-digit initial abbreviations.
    case fullOnly = "fullOnly"

    public var displayName: String {
        switch self {
        case .mixed: return "简拼混拼"
        case .trailingOnly: return "仅句末简拼"
        case .fullOnly: return "仅全拼"
        }
    }
}

public enum HapticStrength: Int, CaseIterable, Codable, Sendable {
    case light = 1
    case medium = 2
    case strong = 3
    case heavy = 4

    public var title: String {
        switch self {
        case .light: return "弱"
        case .medium: return "适中"
        case .strong: return "较强"
        case .heavy: return "强"
        }
    }

    public static func clamped(_ raw: Int) -> HapticStrength {
        HapticStrength(rawValue: min(heavy.rawValue, max(light.rawValue, raw))) ?? .medium
    }
}

public struct KeySoundEQSettings: Equatable, Hashable, Codable, Sendable {
    public static let minGainDB: Double = -12
    public static let maxGainDB: Double = 12
    public static let minPitchSemitones: Double = -6
    public static let maxPitchSemitones: Double = 6

    public var bassDB: Double
    public var midDB: Double
    public var trebleDB: Double
    public var pitchSemitones: Double

    public static let flat = KeySoundEQSettings(bassDB: 0, midDB: 0, trebleDB: 0, pitchSemitones: 0)

    public init(bassDB: Double = 0, midDB: Double = 0, trebleDB: Double = 0, pitchSemitones: Double = 0) {
        self.bassDB = Self.clampGain(bassDB)
        self.midDB = Self.clampGain(midDB)
        self.trebleDB = Self.clampGain(trebleDB)
        self.pitchSemitones = Self.clampPitch(pitchSemitones)
    }

    public var isFlat: Bool {
        abs(bassDB) < 0.01 && abs(midDB) < 0.01 && abs(trebleDB) < 0.01 && abs(pitchSemitones) < 0.01
    }

    public static func clampGain(_ value: Double) -> Double {
        min(maxGainDB, max(minGainDB, value.rounded()))
    }

    public static func clampPitch(_ value: Double) -> Double {
        min(maxPitchSemitones, max(minPitchSemitones, value.rounded()))
    }
}

public enum KeySoundStyle: String, CaseIterable, Codable, Sendable {
    case native = "native"
    case warm = "warm"
    case bright = "bright"
    case soft = "soft"
    case holyPanda = "holyPanda"
    case topre = "topre"

    public var displayName: String {
        switch self {
        case .native: return "原生清脆"
        case .warm: return "沉稳厚重"
        case .bright: return "清亮通透"
        case .soft: return "轻柔克制"
        case .holyPanda: return "圣熊猫轴"
        case .topre: return "静电容"
        }
    }

    /// Underlying recorded sample bank prefix inside `Resources/KeySounds`.
    public var sampleBankPrefix: String {
        switch self {
        case .native, .warm, .bright, .soft:
            return "native"
        case .holyPanda:
            return "holyPanda"
        case .topre:
            return "topre"
        }
    }

    /// Recommended default equalizer curve for each preset.
    public var defaultEQ: KeySoundEQSettings {
        switch self {
        case .native:
            return .flat
        case .warm:
            return KeySoundEQSettings(bassDB: 6, midDB: 2, trebleDB: -4, pitchSemitones: -2)
        case .bright:
            return KeySoundEQSettings(bassDB: -3, midDB: 2, trebleDB: 6, pitchSemitones: 2)
        case .soft:
            return KeySoundEQSettings(bassDB: -2, midDB: -3, trebleDB: -5, pitchSemitones: -1)
        case .holyPanda:
            return .flat
        case .topre:
            return .flat
        }
    }

    public var nextStyle: KeySoundStyle {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .native }
        return all[(index + 1) % all.count]
    }
}

public enum PanelTransitionStyle: String, CaseIterable, Codable, Sendable {
    case tactileSpring
    case spatialSlide
    case depthMorph
    case staggeredCascade
    case none

    public var displayName: String {
        switch self {
        case .tactileSpring: return "触觉微弹"
        case .spatialSlide: return "空间滑移"
        case .depthMorph: return "景深折叠"
        case .staggeredCascade: return "键群波纹"
        case .none: return "关闭"
        }
    }

    public var shortTitle: String {
        switch self {
        case .none: return "无动效"
        default: return displayName
        }
    }

    public var nextStyle: PanelTransitionStyle {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .tactileSpring }
        return all[(index + 1) % all.count]
    }
}

public final class PreferencesStore {
    public static let minKeyboardHeight: Double = 220
    public static let maxKeyboardHeight: Double = 316
    /// Matches the iOS system keyboard total height (336 pt on standard Face ID iPhones,
    /// where UIKit adds 92 pt of system chrome/bottom dock around UIInputViewController.view).
    public static let defaultKeyboardHeight: Double = 244
    public static let keyboardHeightStep: Double = 12

    public static let minCandidateFontSize: Double = 16
    public static let maxCandidateFontSize: Double = 26
    public static let defaultCandidateFontSize: Double = 20
    public static let candidateFontSizeStep: Double = 1

    public static let defaultHapticStrength: HapticStrength = .medium
    public static let defaultKeySoundStyle: KeySoundStyle = .native
    public static let minKeySoundVolume: Double = 0.1
    public static let maxKeySoundVolume: Double = 1.0
    public static let defaultKeySoundVolume: Double = 0.7
    public static let keySoundVolumeStep: Double = 0.1

    public static let predictionKey = "ss.predictionMode"
    public static let candidateModeKey = "ss.candidateMode"
    public static let cloudPinyinKey = "ss.baiduCloudPinyin"

    private enum Key {
        static let defaultMode = "ss.defaultMode"
        static let currentMode = "ss.currentMode"
        static let enabledModes = "ss.enabledModes"
        static let enableFlickPunctuation = "ss.enableFlickPunctuation"
        static let enableHaptics = "ss.enableHaptics"
        static let hapticStrength = "ss.hapticStrength"
        static let enableKeySound = "ss.enableKeySound"
        static let keySoundVolume = "ss.keySoundVolume"
        static let keySoundStyle = "ss.keySoundStyle"
        static let keySoundEQBass = "ss.keySoundEQ.bass"
        static let keySoundEQMid = "ss.keySoundEQ.mid"
        static let keySoundEQTreble = "ss.keySoundEQ.treble"
        static let keySoundEQPitch = "ss.keySoundEQ.pitch"
        static let enableSpaceTrackpad = "ss.enableSpaceTrackpad"
        static let pinyinScheme = "ss.pinyinScheme"
        static let enableEmojiCandidates = "ss.enableEmojiCandidates"
        static let traditionalChinese = "ss.traditionalChinese"
        static let enableFuzzyPinyin = "ss.enableFuzzyPinyin"
        static let decodingProfile = "ss.decodingProfile"
        static let t9AbbreviationMode = "ss.t9AbbreviationMode"
        static let pinyinAutocorrection = "ss.pinyinAutocorrection"
        static let englishAutocorrection = "ss.englishAutocorrection"
        static let enableT9TouchCorrection = "ss.enableT9TouchCorrection"
        static let enableInlineMarkedText = "ss.enableInlineMarkedText"
        static let t9CorrectionStrength = "ss.t9CorrectionStrength"
        static let doubleSpacePeriod = "ss.doubleSpacePeriod"
        static let mixedEnglishInput = "ss.mixedEnglishInput"
        static let keyboardHeight = "ss.keyboardHeight"
        static let keyboardHeightDefaultMigratedV2 = "ss.keyboardHeightDefaultMigratedV2"
        static let candidateFontSize = "ss.candidateFontSize"
        static let visualStyle = "ss.visualStyle"
        static let seamlessGlass = "ss.seamlessGlass"
        static let panelTransitionStyle = "ss.panelTransitionStyle"
        static let accentColorHex = "ss.accentColorHex"
        static let userDictionaryResetGeneration = "ss.userDictionaryResetGeneration"
        static let offlineLexiconTier = "ss.offlineLexiconTier"
        static let lexiconPackGeneration = "ss.lexiconPackGeneration"
    }

    private let defaults: UserDefaults

    public var storageDefaults: UserDefaults { defaults }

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

    public var enableFlickPunctuation: Bool {
        get { defaults.object(forKey: Key.enableFlickPunctuation) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableFlickPunctuation) }
    }

    public var enableHaptics: Bool {
        get { defaults.object(forKey: Key.enableHaptics) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableHaptics) }
    }

    public var hapticStrength: HapticStrength {
        get {
            guard let raw = defaults.object(forKey: Key.hapticStrength) as? Int else {
                return Self.defaultHapticStrength
            }
            return HapticStrength.clamped(raw)
        }
        set { defaults.set(newValue.rawValue, forKey: Key.hapticStrength) }
    }

    public var enableKeySound: Bool {
        get { defaults.object(forKey: Key.enableKeySound) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.enableKeySound) }
    }

    public var keySoundVolume: Double {
        get {
            guard let raw = defaults.object(forKey: Key.keySoundVolume) as? Double else {
                return Self.defaultKeySoundVolume
            }
            return min(Self.maxKeySoundVolume, max(Self.minKeySoundVolume, raw))
        }
        set {
            let clamped = min(Self.maxKeySoundVolume, max(Self.minKeySoundVolume, newValue))
            defaults.set(clamped, forKey: Key.keySoundVolume)
        }
    }

    public var keySoundStyle: KeySoundStyle {
        get {
            guard let raw = defaults.string(forKey: Key.keySoundStyle),
                  let style = KeySoundStyle(rawValue: raw) else {
                return Self.defaultKeySoundStyle
            }
            return style
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.keySoundStyle)
        }
    }

    public var keySoundEQ: KeySoundEQSettings {
        get {
            let fallback = keySoundStyle.defaultEQ
            let bass = defaults.object(forKey: Key.keySoundEQBass) as? Double ?? fallback.bassDB
            let mid = defaults.object(forKey: Key.keySoundEQMid) as? Double ?? fallback.midDB
            let treble = defaults.object(forKey: Key.keySoundEQTreble) as? Double ?? fallback.trebleDB
            let pitch = defaults.object(forKey: Key.keySoundEQPitch) as? Double ?? fallback.pitchSemitones
            return KeySoundEQSettings(bassDB: bass, midDB: mid, trebleDB: treble, pitchSemitones: pitch)
        }
        set {
            defaults.set(KeySoundEQSettings.clampGain(newValue.bassDB), forKey: Key.keySoundEQBass)
            defaults.set(KeySoundEQSettings.clampGain(newValue.midDB), forKey: Key.keySoundEQMid)
            defaults.set(KeySoundEQSettings.clampGain(newValue.trebleDB), forKey: Key.keySoundEQTreble)
            defaults.set(KeySoundEQSettings.clampPitch(newValue.pitchSemitones), forKey: Key.keySoundEQPitch)
        }
    }

    public var enableSpaceTrackpad: Bool {
        get { defaults.object(forKey: Key.enableSpaceTrackpad) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableSpaceTrackpad) }
    }

    public var pinyinScheme: PinyinScheme {
        get {
            guard let raw = defaults.string(forKey: Key.pinyinScheme),
                  let scheme = PinyinScheme(rawValue: raw) else { return .full }
            return scheme
        }
        set { defaults.set(newValue.rawValue, forKey: Key.pinyinScheme) }
    }

    public var enableEmojiCandidates: Bool {
        get { defaults.object(forKey: Key.enableEmojiCandidates) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableEmojiCandidates) }
    }

    public var traditionalChinese: Bool {
        get { defaults.object(forKey: Key.traditionalChinese) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.traditionalChinese) }
    }

    public var enableFuzzyPinyin: Bool {
        get { defaults.object(forKey: Key.enableFuzzyPinyin) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.enableFuzzyPinyin) }
    }

    public var decodingProfile: DecodingProfile {
        get {
            guard let raw = defaults.string(forKey: Key.decodingProfile),
                  let profile = DecodingProfile(rawValue: raw) else { return .daily }
            return profile
        }
        set { defaults.set(newValue.rawValue, forKey: Key.decodingProfile) }
    }

    public var t9AbbreviationMode: T9AbbreviationMode {
        get {
            guard let raw = defaults.string(forKey: Key.t9AbbreviationMode),
                  let mode = T9AbbreviationMode(rawValue: raw) else { return .mixed }
            return mode
        }
        set { defaults.set(newValue.rawValue, forKey: Key.t9AbbreviationMode) }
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

    public var enableT9TouchCorrection: Bool {
        get { defaults.object(forKey: Key.enableT9TouchCorrection) as? Bool ?? false }
        set { defaults.set(newValue, forKey: Key.enableT9TouchCorrection) }
    }

    /// Shows active composing preedit inline in the host text field via `setMarkedText` on iOS
    /// (in addition to the candidate top bar). Enabled by default.
    public var enableInlineMarkedText: Bool {
        get { defaults.object(forKey: Key.enableInlineMarkedText) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.enableInlineMarkedText) }
    }

    /// Independent T9 language-level spelling correction strength, decoupled from touch-point hotzone bias.
    /// Legacy migration: if unset and `enableT9TouchCorrection` is enabled, inherits `pinyinCorrectionStrength`.
    public var t9CorrectionStrength: CorrectionStrength {
        get {
            if let saved = defaults.string(forKey: Key.t9CorrectionStrength),
               let level = CorrectionStrength(rawValue: saved) {
                return level
            }
            guard enableT9TouchCorrection else { return .off }
            return pinyinCorrectionStrength == .off ? .standard : pinyinCorrectionStrength
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.t9CorrectionStrength)
        }
    }

    public var effectiveT9CorrectionStrength: CorrectionStrength {
        t9CorrectionStrength
    }

    public var doubleSpacePeriod: Bool {
        get { defaults.object(forKey: Key.doubleSpacePeriod) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.doubleSpacePeriod) }
    }

    public var mixedEnglishInput: Bool {
        get { defaults.object(forKey: Key.mixedEnglishInput) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.mixedEnglishInput) }
    }

    public var keyboardHeight: Double {
        get {
            migrateLegacyDefaultKeyboardHeightIfNeeded()
            guard let raw = defaults.object(forKey: Key.keyboardHeight) as? Double else {
                return Self.defaultKeyboardHeight
            }
            return min(Self.maxKeyboardHeight, max(Self.minKeyboardHeight, raw))
        }
        set {
            defaults.set(true, forKey: Key.keyboardHeightDefaultMigratedV2)
            let clamped = min(Self.maxKeyboardHeight, max(Self.minKeyboardHeight, newValue))
            defaults.set(clamped, forKey: Key.keyboardHeight)
        }
    }

    private func migrateLegacyDefaultKeyboardHeightIfNeeded() {
        guard !defaults.bool(forKey: Key.keyboardHeightDefaultMigratedV2) else { return }
        defaults.set(true, forKey: Key.keyboardHeightDefaultMigratedV2)
        if let raw = defaults.object(forKey: Key.keyboardHeight) as? Double,
           abs(raw - 264) < 0.001 {
            defaults.removeObject(forKey: Key.keyboardHeight)
        }
    }

    public var candidateFontSize: Double {
        get {
            guard let raw = defaults.object(forKey: Key.candidateFontSize) as? Double else {
                return Self.defaultCandidateFontSize
            }
            return min(Self.maxCandidateFontSize, max(Self.minCandidateFontSize, raw))
        }
        set {
            let clamped = min(Self.maxCandidateFontSize, max(Self.minCandidateFontSize, newValue))
            defaults.set(clamped, forKey: Key.candidateFontSize)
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

    public var seamlessGlass: Bool {
        get { defaults.object(forKey: Key.seamlessGlass) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.seamlessGlass) }
    }

    public var panelTransitionStyle: PanelTransitionStyle {
        get {
            guard let raw = defaults.string(forKey: Key.panelTransitionStyle),
                  let style = PanelTransitionStyle(rawValue: raw) else { return .tactileSpring }
            return style
        }
        set { defaults.set(newValue.rawValue, forKey: Key.panelTransitionStyle) }
    }

    public var accentColorHex: UInt32? {
        get {
            guard let raw = defaults.object(forKey: Key.accentColorHex) as? Int else { return nil }
            let hex = UInt32(raw & 0xFFFFFF)
            return hex == KeyboardThemeTokens.defaultAccentHex ? nil : hex
        }
        set {
            if let value = newValue {
                let hex = value & 0xFFFFFF
                if hex == KeyboardThemeTokens.defaultAccentHex {
                    defaults.removeObject(forKey: Key.accentColorHex)
                } else {
                    defaults.set(Int(hex), forKey: Key.accentColorHex)
                }
            } else {
                defaults.removeObject(forKey: Key.accentColorHex)
            }
        }
    }

    public var userDictionaryResetGeneration: Int {
        get { defaults.integer(forKey: Key.userDictionaryResetGeneration) }
        set { defaults.set(newValue, forKey: Key.userDictionaryResetGeneration) }
    }

    /// Preferred offline lexicon tier on iOS. Defaults to `.full`, which automatically mounts
    /// the downloaded full pack when installed in the App Group container and falls back to `.lite`
    /// when absent.
    public var offlineLexiconTier: OfflineLexiconTier {
        get {
            guard let raw = defaults.string(forKey: Key.offlineLexiconTier),
                  let tier = OfflineLexiconTier(rawValue: raw) else { return .full }
            return tier
        }
        set { defaults.set(newValue.rawValue, forKey: Key.offlineLexiconTier) }
    }

    public var lexiconPackGeneration: Int {
        get { defaults.integer(forKey: Key.lexiconPackGeneration) }
        set { defaults.set(newValue, forKey: Key.lexiconPackGeneration) }
    }
}

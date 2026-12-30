#if os(macOS)
import Combine
import Foundation

public enum MacCandidateStyle: String, CaseIterable, Sendable, Identifiable {
    case floatingCapsule
    case frostedSeamless
    case seamlessGrid
    case verticalSeamless

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .floatingCapsule: return "悬浮胶囊"
        case .frostedSeamless: return "无界浮光"
        case .seamlessGrid: return "无界栅格"
        case .verticalSeamless: return "无界纵列"
        }
    }
}

public enum MacIPC {
    public static let inputMethodDomain = "com.shuishui.inputmethod.Shuishui"
    public static let preferencesChanged = Notification.Name("com.shuishui.mac.preferencesDidChange")
    public static let openSettings = Notification.Name("com.shuishui.mac.openSettings")
    public static let localOpenSettingsClipboard = Notification.Name("com.shuishui.local.openSettingsClipboard")

    public static func postPreferencesChanged(sender: String? = nil) {
        DistributedNotificationCenter.default().postNotificationName(
            preferencesChanged,
            object: sender,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    public static func postOpenSettings(tab: String = "input") {
        DistributedNotificationCenter.default().postNotificationName(
            openSettings,
            object: tab,
            userInfo: nil,
            deliverImmediately: true
        )
    }
}

public enum MacPreferenceKey {
    public static let mode = "macMode"
    public static let lastChineseMode = "macLastChineseMode"
    public static let wubiFourCodeAutoCommit = "macWubiFourCodeAutoCommit"
    public static let fullWidth = "macFullWidth"
    public static let smartPunctuation = "macSmartPunctuation"
    public static let candidateStyle = "macCandidateStyle"
}

@MainActor
public final class MacSettingsStore: ObservableObject {
    public static let shared = MacSettingsStore()

    private let defaults: UserDefaults
    private let prefs: PreferencesStore
    private let senderID = UUID().uuidString
    private var observer: NSObjectProtocol?
    private var suppressBroadcast = false

    @Published public var mode: InputMode = .pinyin26 {
        didSet {
            guard !suppressBroadcast, oldValue != mode else { return }
            defaults.set(mode.rawValue, forKey: MacPreferenceKey.mode)
            if mode != .english {
                defaults.set(mode.rawValue, forKey: MacPreferenceKey.lastChineseMode)
            }
            broadcast()
        }
    }

    @Published public var fullWidth: Bool = false {
        didSet {
            guard !suppressBroadcast, oldValue != fullWidth else { return }
            defaults.set(fullWidth, forKey: MacPreferenceKey.fullWidth)
            broadcast()
        }
    }

    @Published public var wubiAutoCommit: Bool = true {
        didSet {
            guard !suppressBroadcast, oldValue != wubiAutoCommit else { return }
            defaults.set(wubiAutoCommit, forKey: MacPreferenceKey.wubiFourCodeAutoCommit)
            broadcast()
        }
    }

    @Published public var smartPunctuation: Bool = true {
        didSet {
            guard !suppressBroadcast, oldValue != smartPunctuation else { return }
            defaults.set(smartPunctuation, forKey: MacPreferenceKey.smartPunctuation)
            broadcast()
        }
    }

    @Published public var mixedEnglishInput: Bool = true {
        didSet {
            guard !suppressBroadcast, oldValue != mixedEnglishInput else { return }
            prefs.mixedEnglishInput = mixedEnglishInput
            broadcast()
        }
    }

    @Published public var localCorrection: Bool = false {
        didSet {
            guard !suppressBroadcast, oldValue != localCorrection else { return }
            let strength: CorrectionStrength = localCorrection ? .standard : .off
            prefs.englishCorrectionStrength = strength
            prefs.pinyinCorrectionStrength = strength
            broadcast()
        }
    }

    @Published public var candidateMode: CandidateMode = .local {
        didSet {
            guard !suppressBroadcast, oldValue != candidateMode else { return }
            prefs.candidateMode = candidateMode
            broadcast()
        }
    }

    @Published public var predictionMode: PredictionMode = .off {
        didSet {
            guard !suppressBroadcast, oldValue != predictionMode else { return }
            prefs.predictionMode = predictionMode
            broadcast()
        }
    }

    @Published public var candidateStyle: MacCandidateStyle = .floatingCapsule {
        didSet {
            guard !suppressBroadcast, oldValue != candidateStyle else { return }
            defaults.set(candidateStyle.rawValue, forKey: MacPreferenceKey.candidateStyle)
            broadcast()
        }
    }

    public init(suiteName: String = MacIPC.inputMethodDomain) {
        let storeDefaults = UserDefaults(suiteName: suiteName) ?? .standard
        storeDefaults.register(defaults: [
            PreferencesStore.predictionKey: PredictionMode.off.rawValue,
            "ss.pinyinAutocorrection": CorrectionStrength.off.rawValue,
            "ss.englishAutocorrection": CorrectionStrength.off.rawValue,
        ])
        self.defaults = storeDefaults
        self.prefs = PreferencesStore(defaults: storeDefaults)
        reload()
        observer = DistributedNotificationCenter.default().addObserver(
            forName: MacIPC.preferencesChanged,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let sender = note.object as? String
            Task { @MainActor in
                guard let self, sender != self.senderID else { return }
                self.reload()
            }
        }
    }

    deinit {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    public func reload() {
        suppressBroadcast = true
        defer { suppressBroadcast = false }
        mode = InputMode(rawValue: defaults.string(forKey: MacPreferenceKey.mode) ?? "") ?? .pinyin26
        fullWidth = defaults.bool(forKey: MacPreferenceKey.fullWidth)
        wubiAutoCommit = defaults.object(forKey: MacPreferenceKey.wubiFourCodeAutoCommit) as? Bool ?? true
        smartPunctuation = defaults.object(forKey: MacPreferenceKey.smartPunctuation) as? Bool ?? true
        mixedEnglishInput = prefs.mixedEnglishInput
        localCorrection = prefs.englishCorrectionStrength != .off
        candidateMode = prefs.candidateMode
        predictionMode = prefs.predictionMode
        candidateStyle = MacCandidateStyle(rawValue: defaults.string(forKey: MacPreferenceKey.candidateStyle) ?? "") ?? .floatingCapsule
    }

    private func broadcast() {
        MacIPC.postPreferencesChanged(sender: senderID)
    }
}
#endif

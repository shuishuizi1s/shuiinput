import Contacts
import SwiftUI
import UIKit
import ShuiShuiLogic

@MainActor
final class AppViewModel: ObservableObject {
    enum KeyboardStatus: String {
        case checking = "正在检查键盘…"
        case enabled = "键盘已启用"
        case disabled = "未启用键盘"
        case unknown = "键盘状态未知"

        static func current() -> Self {
            // Input mode descriptions need not include a bundle ID. Check the
            // configured keyboards even when a different keyboard is selected.
            guard let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("ShuiShuiKeyboard.appex"),
                  let identifier = Bundle(url: url)?.bundleIdentifier,
                  let keyboards = UserDefaults.standard.stringArray(forKey: "AppleKeyboards"),
                  !keyboards.isEmpty else { return .unknown }
            return keyboards.contains(identifier) ? .enabled : .disabled
        }
    }

    enum DictionaryStatus: String {
        case preparing = "正在准备词库"
        case ready = "词库就绪"
        case failed = "重试部署"
        case reset = "已重置"
    }

    let preferences = PreferencesStore()
    let phraseStore = PhraseClipboardStore()
    let pinnedStore = PinnedCandidateStore()
    let contactLexiconStore = ContactLexiconStore()

    @Published var candidateMode: CandidateMode {
        didSet { preferences.candidateMode = candidateMode }
    }
    @Published var decodingProfile: DecodingProfile {
        didSet { preferences.decodingProfile = decodingProfile }
    }
    @Published var t9AbbreviationMode: T9AbbreviationMode {
        didSet { preferences.t9AbbreviationMode = t9AbbreviationMode }
    }
    @Published var pinyinScheme: PinyinScheme {
        didSet { preferences.pinyinScheme = pinyinScheme }
    }
    @Published var defaultMode: InputMode
    @Published var enabledModes: Set<InputMode>
    @Published var visualStyle: KeyboardVisualStyle
    @Published var seamlessGlass: Bool {
        didSet { preferences.seamlessGlass = seamlessGlass }
    }
    @Published var panelTransitionStyle: PanelTransitionStyle {
        didSet { preferences.panelTransitionStyle = panelTransitionStyle }
    }
    @Published var accentColorHex: UInt32? {
        didSet { preferences.accentColorHex = accentColorHex }
    }
    @Published var enableFlickPunctuation: Bool
    @Published var enableHaptics: Bool
    @Published var hapticStrength: HapticStrength
    @Published var enableKeySound: Bool
    @Published var keySoundVolume: Double
    @Published var keySoundStyle: KeySoundStyle
    @Published var keySoundEQ: KeySoundEQSettings
    @Published var enableSpaceTrackpad: Bool
    @Published var enableEmojiCandidates: Bool
    @Published var traditionalChinese: Bool
    @Published var enableFuzzyPinyin: Bool
    @Published var pinyinCorrectionStrength: CorrectionStrength
    @Published var englishCorrectionStrength: CorrectionStrength
    @Published var enableT9TouchCorrection: Bool
    @Published var enableInlineMarkedText: Bool
    @Published var touchOffsetSampleCount: Int = 0
    @Published var t9CorrectionStrength: CorrectionStrength
    @Published var doubleSpacePeriod: Bool
    @Published var mixedEnglishInput: Bool
    @Published var keyboardHeight: Double
    @Published var candidateFontSize: Double
    @Published var phrases: [String]
    @Published var pinnedCandidates: [PinnedCandidateEntry]
    @Published var contactLexiconEntries: [ContactLexiconEntry]
    @Published private(set) var isImportingContacts: Bool = false
    @Published var contactImportError: String?
    @Published private(set) var keyboardStatus: KeyboardStatus = .checking
    @Published private(set) var dictionaryStatus: DictionaryStatus?

    var appAccentColor: Color {
        guard let hex = accentColorHex else { return .accentColor }
        let c = RGBAColor(hex: hex)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

    init() {
        self.candidateMode = preferences.candidateMode
        self.decodingProfile = preferences.decodingProfile
        self.t9AbbreviationMode = preferences.t9AbbreviationMode
        self.pinyinScheme = preferences.pinyinScheme
        self.defaultMode = preferences.defaultMode
        self.enabledModes = Set(preferences.enabledModes)
        self.visualStyle = preferences.visualStyle
        self.seamlessGlass = preferences.seamlessGlass
        self.panelTransitionStyle = preferences.panelTransitionStyle
        self.accentColorHex = preferences.accentColorHex
        self.enableFlickPunctuation = preferences.enableFlickPunctuation
        self.enableHaptics = preferences.enableHaptics
        self.hapticStrength = preferences.hapticStrength
        self.enableKeySound = preferences.enableKeySound
        self.keySoundVolume = preferences.keySoundVolume
        self.keySoundStyle = preferences.keySoundStyle
        self.keySoundEQ = preferences.keySoundEQ
        self.enableSpaceTrackpad = preferences.enableSpaceTrackpad
        self.enableEmojiCandidates = preferences.enableEmojiCandidates
        self.traditionalChinese = preferences.traditionalChinese
        self.enableFuzzyPinyin = preferences.enableFuzzyPinyin
        self.pinyinCorrectionStrength = preferences.pinyinCorrectionStrength
        self.englishCorrectionStrength = preferences.englishCorrectionStrength
        self.enableT9TouchCorrection = preferences.enableT9TouchCorrection
        self.enableInlineMarkedText = preferences.enableInlineMarkedText
        self.touchOffsetSampleCount = TouchOffsetLearner(defaults: preferences.storageDefaults).totalSampleCount
        self.t9CorrectionStrength = preferences.t9CorrectionStrength
        self.doubleSpacePeriod = preferences.doubleSpacePeriod
        self.mixedEnglishInput = preferences.mixedEnglishInput
        self.keyboardHeight = preferences.keyboardHeight
        self.candidateFontSize = preferences.candidateFontSize
        self.phrases = phraseStore.phrases
        self.pinnedCandidates = pinnedStore.allEntries()
        self.contactLexiconEntries = contactLexiconStore.allEntries()
    }

    var enabledModesOrdered: [InputMode] {
        InputMode.allCases.filter { enabledModes.contains($0) }
    }

    func toggleModeEnabled(_ mode: InputMode) {
        if preferences.toggleModeEnabled(mode) {
            enabledModes = Set(preferences.enabledModes)
            defaultMode = preferences.defaultMode
        }
    }

    func refreshKeyboardStatus() {
        keyboardStatus = .current()
        syncPreferencesFromStore()
        refreshPinnedCandidates()
        refreshContactLexicon()
    }

    func refreshContactLexicon() {
        let latest = contactLexiconStore.allEntries()
        if contactLexiconEntries != latest {
            contactLexiconEntries = latest
        }
    }

    func removeContactLexiconEntry(_ entry: ContactLexiconEntry) {
        contactLexiconStore.remove(entry)
        refreshContactLexicon()
    }

    func clearContactLexicon() {
        contactLexiconStore.clearAll()
        refreshContactLexicon()
    }

    enum ContactImportResult {
        case imported(Int)
        case permissionDenied
        case failed(String)
    }

    @discardableResult
    func importContactsFromSystem() async -> ContactImportResult {
        guard !isImportingContacts else { return .imported(contactLexiconEntries.count) }
        isImportingContacts = true
        contactImportError = nil
        defer { isImportingContacts = false }

        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .denied || status == .restricted {
            return .permissionDenied
        }

        let store = CNContactStore()
        if status == .notDetermined {
            do {
                let granted = try await store.requestAccess(for: .contacts)
                if !granted {
                    return .permissionDenied
                }
            } catch {
                let msg = error.localizedDescription
                contactImportError = msg
                return .failed(msg)
            }
        }

        do {
            let entries = try await Task.detached(priority: .userInitiated) { () throws -> [ContactLexiconEntry] in
                let contactStore = CNContactStore()
                let keys: [CNKeyDescriptor] = [
                    CNContactFamilyNameKey as CNKeyDescriptor,
                    CNContactGivenNameKey as CNKeyDescriptor,
                    CNContactMiddleNameKey as CNKeyDescriptor,
                    CNContactNicknameKey as CNKeyDescriptor,
                    CNContactPhoneticFamilyNameKey as CNKeyDescriptor,
                    CNContactPhoneticGivenNameKey as CNKeyDescriptor,
                ]
                let request = CNContactFetchRequest(keysToFetch: keys)
                var records: [ContactRawRecord] = []
                try contactStore.enumerateContacts(with: request) { contact, _ in
                    records.append(ContactRawRecord(
                        familyName: contact.familyName,
                        givenName: contact.givenName,
                        middleName: contact.middleName,
                        nickname: contact.nickname,
                        phoneticFamilyName: contact.phoneticFamilyName,
                        phoneticGivenName: contact.phoneticGivenName
                    ))
                }
                return ContactNameNormalizer.buildEntries(from: records)
            }.value

            contactLexiconStore.replaceAll(entries)
            refreshContactLexicon()
            return .imported(entries.count)
        } catch {
            let msg = error.localizedDescription
            contactImportError = msg
            return .failed(msg)
        }
    }

    func refreshPinnedCandidates() {
        let latest = pinnedStore.allEntries()
        if pinnedCandidates != latest {
            pinnedCandidates = latest
        }
    }

    func removePinnedCandidates(at offsets: IndexSet) {
        let entries = pinnedCandidates
        for idx in offsets.sorted(by: >) where entries.indices.contains(idx) {
            pinnedStore.remove(entries[idx])
        }
        refreshPinnedCandidates()
    }

    func clearPinnedCandidates() {
        pinnedStore.clearAll()
        refreshPinnedCandidates()
    }

    private func syncPreferencesFromStore() {
        let storedEnabled = Set(preferences.enabledModes)
        if enabledModes != storedEnabled { enabledModes = storedEnabled }
        let storedDefault = preferences.defaultMode
        if defaultMode != storedDefault { defaultMode = storedDefault }
        let storedHaptics = preferences.enableHaptics
        if enableHaptics != storedHaptics { enableHaptics = storedHaptics }
        let storedHapticStrength = preferences.hapticStrength
        if hapticStrength != storedHapticStrength { hapticStrength = storedHapticStrength }
        let storedSound = preferences.enableKeySound
        if enableKeySound != storedSound { enableKeySound = storedSound }
        let storedSoundVolume = preferences.keySoundVolume
        if abs(keySoundVolume - storedSoundVolume) > 0.001 { keySoundVolume = storedSoundVolume }
        let storedSoundStyle = preferences.keySoundStyle
        if keySoundStyle != storedSoundStyle { keySoundStyle = storedSoundStyle }
        let storedSoundEQ = preferences.keySoundEQ
        if keySoundEQ != storedSoundEQ { keySoundEQ = storedSoundEQ }
        let storedStyle = preferences.visualStyle
        if visualStyle != storedStyle { visualStyle = storedStyle }
        let storedTransition = preferences.panelTransitionStyle
        if panelTransitionStyle != storedTransition { panelTransitionStyle = storedTransition }
        let storedAccent = preferences.accentColorHex
        if accentColorHex != storedAccent { accentColorHex = storedAccent }
        let storedHeight = preferences.keyboardHeight
        if keyboardHeight != storedHeight { keyboardHeight = storedHeight }
        let storedCandidateSize = preferences.candidateFontSize
        if candidateFontSize != storedCandidateSize { candidateFontSize = storedCandidateSize }
        let storedMixedEnglish = preferences.mixedEnglishInput
        if mixedEnglishInput != storedMixedEnglish { mixedEnglishInput = storedMixedEnglish }
        let storedEmoji = preferences.enableEmojiCandidates
        if enableEmojiCandidates != storedEmoji { enableEmojiCandidates = storedEmoji }
        let storedTraditional = preferences.traditionalChinese
        if traditionalChinese != storedTraditional { traditionalChinese = storedTraditional }
        let storedFuzzyPinyin = preferences.enableFuzzyPinyin
        if enableFuzzyPinyin != storedFuzzyPinyin { enableFuzzyPinyin = storedFuzzyPinyin }
        let storedDecodingProfile = preferences.decodingProfile
        if decodingProfile != storedDecodingProfile { decodingProfile = storedDecodingProfile }
        let storedT9AbbreviationMode = preferences.t9AbbreviationMode
        if t9AbbreviationMode != storedT9AbbreviationMode { t9AbbreviationMode = storedT9AbbreviationMode }
        let storedPinyinScheme = preferences.pinyinScheme
        if pinyinScheme != storedPinyinScheme { pinyinScheme = storedPinyinScheme }
        let storedT9TouchCorrection = preferences.enableT9TouchCorrection
        if enableT9TouchCorrection != storedT9TouchCorrection { enableT9TouchCorrection = storedT9TouchCorrection }
        let storedInlineMarkedText = preferences.enableInlineMarkedText
        if enableInlineMarkedText != storedInlineMarkedText { enableInlineMarkedText = storedInlineMarkedText }
        touchOffsetSampleCount = TouchOffsetLearner(defaults: preferences.storageDefaults).totalSampleCount
        let storedT9CorrectionStrength = preferences.t9CorrectionStrength
        if t9CorrectionStrength != storedT9CorrectionStrength { t9CorrectionStrength = storedT9CorrectionStrength }
        let storedSpaceTrackpad = preferences.enableSpaceTrackpad
        if enableSpaceTrackpad != storedSpaceTrackpad { enableSpaceTrackpad = storedSpaceTrackpad }
    }

    func savePreferences() {
        let defaultModeChanged = preferences.defaultMode != defaultMode
        preferences.defaultMode = defaultMode
        if defaultModeChanged {
            preferences.currentMode = defaultMode
        }
        preferences.visualStyle = visualStyle
        preferences.enableFlickPunctuation = enableFlickPunctuation
        preferences.enableHaptics = enableHaptics
        preferences.hapticStrength = hapticStrength
        preferences.enableKeySound = enableKeySound
        preferences.keySoundVolume = keySoundVolume
        preferences.keySoundStyle = keySoundStyle
        preferences.keySoundEQ = keySoundEQ
        preferences.enableSpaceTrackpad = enableSpaceTrackpad
        preferences.enableEmojiCandidates = enableEmojiCandidates
        preferences.traditionalChinese = traditionalChinese
        preferences.enableFuzzyPinyin = enableFuzzyPinyin
        preferences.decodingProfile = decodingProfile
        preferences.t9AbbreviationMode = t9AbbreviationMode
        preferences.pinyinScheme = pinyinScheme
        preferences.pinyinCorrectionStrength = pinyinCorrectionStrength
        preferences.englishCorrectionStrength = englishCorrectionStrength
        preferences.enableT9TouchCorrection = enableT9TouchCorrection
        preferences.enableInlineMarkedText = enableInlineMarkedText
        preferences.t9CorrectionStrength = t9CorrectionStrength
        preferences.doubleSpacePeriod = doubleSpacePeriod
        preferences.mixedEnglishInput = mixedEnglishInput
        if abs(preferences.keyboardHeight - keyboardHeight) > 0.001 {
            preferences.keyboardHeight = keyboardHeight
        }
        preferences.candidateFontSize = candidateFontSize
    }

    func resetTouchOffsetLearning() {
        TouchOffsetLearner(defaults: preferences.storageDefaults).resetAll()
        touchOffsetSampleCount = 0
    }

    func prepareLexicon(force: Bool = false) async {
        guard dictionaryStatus != .preparing, force || dictionaryStatus == nil else { return }
        dictionaryStatus = .preparing

        let ready = await Task.detached(priority: .utility) {
            T9PinyinSession.prepareStandaloneResources()
            let engine = StandaloneChineseEngine(preferences: PreferencesStore())
            return engine.warmUpSchema("shuishui_pinyin_smart") && engine.warmUpSchema("wubi86")
        }.value
        dictionaryStatus = ready ? .ready : .failed
    }

    func addPhrase(_ text: String) {
        phraseStore.addPhrase(text)
        phrases = phraseStore.phrases
    }

    func removePhrases(at offsets: IndexSet) {
        for idx in offsets.sorted(by: >) {
            phraseStore.removePhrase(at: idx)
        }
        phrases = phraseStore.phrases
    }

    func resetUserDictionary() {
        preferences.userDictionaryResetGeneration += 1
        T9PersonalFrequencyStore(defaults: preferences.storageDefaults).clearAll()
        PersonalPredictionStore(defaults: preferences.storageDefaults).clearAll()
        dictionaryStatus = .reset
    }
}

struct ContentView: View {
    private enum AppTab: Hashable {
        case home, history, settings, phrases, privacy
    }

    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = AppViewModel()
    @State private var selectedTab: AppTab = .home
    @State private var hasVisitedHistory = false
    @State private var sandboxText: String = ""
    @FocusState private var isSandboxFocused: Bool

    var body: some View {
        TabView(selection: $selectedTab) {
            homeTab
                .tag(AppTab.home)
                .tabItem {
                    Label("键盘", systemImage: "keyboard")
                }

            Group {
                if hasVisitedHistory || selectedTab == .history {
                    HistoryView { PairingScanner() }
                } else {
                    Color.clear
                }
            }
            .tag(AppTab.history)
            .tabItem { Label("剪贴板", systemImage: "clipboard") }

            SettingsView(vm: vm)
                .tag(AppTab.settings)
                .tabItem {
                    Label("设置", systemImage: "slider.horizontal.3")
                }

            PhraseManagerView(vm: vm)
                .tag(AppTab.phrases)
                .tabItem {
                    Label("短语", systemImage: "text.bubble")
                }

            PrivacyView()
                .tag(AppTab.privacy)
                .tabItem {
                    Label("隐私", systemImage: "lock.shield")
                }
        }
        .tint(vm.appAccentColor)
        .onChange(of: selectedTab) { _, tab in
            if tab == .history {
                hasVisitedHistory = true
            }
        }
        .onOpenURL { url in
            guard url.scheme?.lowercased() == "shuishui" else { return }
            if url.host?.lowercased() == "settings" || url.path.lowercased().contains("settings") {
                isSandboxFocused = false
                selectedTab = .settings
                vm.refreshKeyboardStatus()
            }
        }
        .task {
            await vm.prepareLexicon()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else {
                ClipboardHub.stopIfInitialized()
                SettingsFeedbackPreview.shared.stop()
                return
            }
            // Let the first frame render before touching App Group SQLite, Keychain, or UIPasteboard.
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            vm.refreshKeyboardStatus()
            ClipboardHub.shared.start()
            if ClipboardHub.shared.hasCloud && ClipboardHub.shared.cloudEnabled {
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    private var homeTab: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusStripCard
                    sandboxCard
                    modeGridSection
                    styleSection
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("睡睡输入法")
            .toolbar {
                if isSandboxFocused {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") {
                            isSandboxFocused = false
                        }
                        .fontWeight(.medium)
                    }
                }
            }
        }
    }

    private var statusStripCard: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                switch vm.keyboardStatus {
                case .enabled:
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.green)
                case .disabled:
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.orange)
                case .checking:
                    ProgressView()
                        .controlSize(.small)
                case .unknown:
                    Image(systemName: "questionmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                Text(vm.keyboardStatus.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
            }
            .lineLimit(1)
            .layoutPriority(1)

            Spacer(minLength: 4)

            if let status = vm.dictionaryStatus, status != .preparing {
                Button {
                    Task { await vm.prepareLexicon(force: true) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: status == .failed ? "arrow.clockwise" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(status == .failed ? .orange : .secondary)
                        Text(status.rawValue)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .accessibilityLabel(AppViewModel.DictionaryStatus.preparing.rawValue)
                    .controlSize(.small)
                    .frame(minHeight: 28)
            }

            if vm.keyboardStatus == .disabled || vm.keyboardStatus == .unknown {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Text(vm.keyboardStatus == .disabled ? "去开启" : "去设置")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 28)
                        .background(vm.appAccentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var sandboxCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label("试打", systemImage: "square.and.pencil")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !sandboxText.isEmpty {
                    Button {
                        sandboxText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空试打内容")
                }
            }

            TextField("点此切换睡睡输入法试打…", text: $sandboxText, axis: .vertical)
                .focused($isSandboxFocused)
                .lineLimit(2...5)
                .font(.body)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color(uiColor: .tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var modeGridSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("输入方案")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(InputMode.allCases, id: \.self) { mode in
                    let isEnabled = vm.enabledModes.contains(mode)
                    let isDefault = vm.defaultMode == mode
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            vm.toggleModeEnabled(mode)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(mode.shortTitle)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(isEnabled ? .white : .secondary)
                                .frame(width: 30, height: 30)
                                .background(
                                    isEnabled ? vm.appAccentColor : Color(uiColor: .tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isEnabled ? .primary : .secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                Text(isDefault ? "默认方案" : (isEnabled ? "已启用" : "未启用"))
                                    .font(.caption2.weight(isDefault ? .medium : .regular))
                                    .foregroundStyle(isDefault ? vm.appAccentColor : .secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 2)
                            Image(systemName: isEnabled ? "checkmark.circle.fill" : "circle")
                                .font(.footnote)
                                .foregroundStyle(isEnabled ? vm.appAccentColor : Color(uiColor: .tertiaryLabel))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground)
                                .opacity(isEnabled ? 1.0 : 0.72),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(isEnabled ? vm.appAccentColor : Color.clear, lineWidth: 1.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var styleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("键帽风格")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            KeyboardStylePickerRow(selectedStyle: $vm.visualStyle, seamlessGlass: $vm.seamlessGlass) {
                vm.savePreferences()
            }
        }
    }
}

/// Visual mini-keycap preview cards for choosing among available keyboard visual styles.
struct KeyboardStylePickerRow: View {
    @Binding var selectedStyle: KeyboardVisualStyle
    @Binding var seamlessGlass: Bool
    var onSelect: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var showsGlass: Bool {
        if #available(iOS 26.0, *) { return seamlessGlass && !reduceTransparency }
        return false
    }

    var body: some View {
        VStack(spacing: 12) {
            styleCards
            if #available(iOS 26.0, *), selectedStyle == .seamlessGrid {
                Toggle(isOn: $seamlessGlass) {
                    Text("液态玻璃")
                    if reduceTransparency {
                        Text("系统已开启降低透明度，暂时使用原始外观。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var styleCards: some View {
        let columns = [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10),
        ]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(KeyboardVisualStyle.allCases, id: \.self) { style in
                let isSelected = (selectedStyle == style)
                let tokens = KeyboardThemeTokens.tokens(
                    style: style, isDark: colorScheme == .dark, seamlessGlass: showsGlass
                )

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedStyle = style
                        onSelect()
                    }
                } label: {
                    VStack(spacing: 8) {
                        miniKeyboardSample(tokens: tokens)
                        HStack(spacing: 4) {
                            Text(style.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 2)
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(uiColor: .tertiaryLabel)))
                        }
                        .padding(.horizontal, 2)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.clear), lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func miniKeyboardSample(tokens: KeyboardThemeTokens) -> some View {
        let tray = Color(red: tokens.keyboardBackground.r, green: tokens.keyboardBackground.g, blue: tokens.keyboardBackground.b)
        let keyBg = Color(red: tokens.keyBackground.r, green: tokens.keyBackground.g, blue: tokens.keyBackground.b, opacity: tokens.gridFaceOpacity)
        let funcBg = Color(red: tokens.functionKeyBackground.r, green: tokens.functionKeyBackground.g, blue: tokens.functionKeyBackground.b)
        let accentBg = Color(red: tokens.accentBackground.r, green: tokens.accentBackground.g, blue: tokens.accentBackground.b)
        let border = Color(red: tokens.keyBorder.r, green: tokens.keyBorder.g, blue: tokens.keyBorder.b).opacity(tokens.keyBorderAlpha)
        let accentBorder = Color(red: tokens.accentBorder.r, green: tokens.accentBorder.g, blue: tokens.accentBorder.b).opacity(tokens.keyBorderAlpha)
        let fg = Color(red: tokens.primaryText.r, green: tokens.primaryText.g, blue: tokens.primaryText.b)
        let funcFg = Color(red: tokens.functionKeyText.r, green: tokens.functionKeyText.g, blue: tokens.functionKeyText.b)
        let accentFg = Color(red: tokens.accentText.r, green: tokens.accentText.g, blue: tokens.accentText.b)
        let line = Color(red: tokens.hairlineDivider.r, green: tokens.hairlineDivider.g, blue: tokens.hairlineDivider.b).opacity(tokens.hairlineDivider.a)

        if tokens.isSeamlessGrid {
            HStack(spacing: 0) {
                seamlessMiniCell("ABC", bg: keyBg, fg: fg, line: line, showRight: true)
                seamlessMiniCell("DEF", bg: keyBg, fg: fg, line: line, showRight: true)
                seamlessMiniCell("↵", bg: funcBg.opacity(tokens.functionKeyBackground.a), fg: fg, line: line, showRight: false)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background {
                if #available(iOS 26.0, *), tokens.usesSeamlessGlass {
                    GeometryReader { proxy in
                        Color.clear
                            .glassEffect(.regular, in: .rect)
                            .frame(width: proxy.size.width * 2 / 3)
                            .clipped()
                    }
                }
            }
            .background(tray)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(line, lineWidth: 0.75)
            )
        } else {
            let r = tokens.isPureFlat ? CGFloat(tokens.qwertyCornerRadius) : CGFloat(tokens.t9CornerRadius) * 0.68
            let keyStrokeW: CGFloat = tokens.keyBorderWidth > 0 && tokens.keyBorderAlpha > 0 ? min(1.0, CGFloat(tokens.keyBorderWidth)) : 0
            let funcStrokeW: CGFloat = tokens.functionKeyBorderWidth > 0 && tokens.keyBorderAlpha > 0 ? min(1.0, CGFloat(tokens.functionKeyBorderWidth)) : 0
            HStack(spacing: 4) {
                miniKey("ABC", digit: tokens.showsT9DigitIndex ? "2" : nil, bg: keyBg, border: border, borderWidth: keyStrokeW, fg: fg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
                miniKey("123", digit: nil, bg: funcBg, border: border, borderWidth: funcStrokeW, fg: funcFg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
                miniKey("↵", digit: nil, bg: tokens.isPureFlat ? accentBg : funcBg, border: tokens.isPureFlat ? accentBorder : border, borderWidth: funcStrokeW, fg: tokens.isPureFlat ? accentFg : funcFg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(tray, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(tokens.isPureFlat ? 0.12 : 0), lineWidth: 0.5)
            )
        }
    }

    private func seamlessMiniCell(_ title: String, bg: Color, fg: Color, line: Color, showRight: Bool) -> some View {
        Text(title)
            .font(.system(size: 10, weight: .regular))
            .foregroundStyle(fg)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(bg)
            .overlay(alignment: .trailing) {
                if showRight {
                    Rectangle().fill(line).frame(width: 0.75)
                }
            }
    }

    private func miniKey(_ title: String, digit: String?, bg: Color, border: Color, borderWidth: CGFloat, fg: Color, radius: CGFloat, shadowY: CGFloat, shadowOpacity: Double) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(bg)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(border, lineWidth: borderWidth)
                )
                .shadow(color: .black.opacity(shadowOpacity), radius: 0.6, x: 0, y: shadowY)

            Text(title)
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(fg)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let digit {
                Text(digit)
                    .font(.system(size: 6.5, weight: .medium))
                    .foregroundStyle(fg.opacity(0.45))
                    .padding(.top, 2)
                    .padding(.trailing, 3)
            }
        }
        .frame(height: 32)
    }
}

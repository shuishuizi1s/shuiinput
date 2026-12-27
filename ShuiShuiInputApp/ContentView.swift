import SwiftUI
import UIKit
import ShuiShuiLogic
import ShuiShuiRimeEngine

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

    @Published var candidateMode: CandidateMode {
        didSet { preferences.candidateMode = candidateMode }
    }
    @Published var defaultMode: InputMode
    @Published var enabledModes: Set<InputMode>
    @Published var visualStyle: KeyboardVisualStyle
    @Published var showNumberRow: Bool
    @Published var enableFlickPunctuation: Bool
    @Published var enableHaptics: Bool
    @Published var enableKeySound: Bool
    @Published var enableSpaceTrackpad: Bool
    @Published var pinyinCorrectionStrength: CorrectionStrength
    @Published var englishCorrectionStrength: CorrectionStrength
    @Published var doubleSpacePeriod: Bool
    @Published var keyboardHeight: Double
    @Published var phrases: [String]
    @Published private(set) var keyboardStatus: KeyboardStatus = .checking
    @Published private(set) var dictionaryStatus: DictionaryStatus?

    init() {
        self.candidateMode = preferences.candidateMode
        self.defaultMode = preferences.defaultMode
        self.enabledModes = Set(preferences.enabledModes)
        self.visualStyle = preferences.visualStyle
        self.showNumberRow = preferences.showNumberRow
        self.enableFlickPunctuation = preferences.enableFlickPunctuation
        self.enableHaptics = preferences.enableHaptics
        self.enableKeySound = preferences.enableKeySound
        self.enableSpaceTrackpad = preferences.enableSpaceTrackpad
        self.pinyinCorrectionStrength = preferences.pinyinCorrectionStrength
        self.englishCorrectionStrength = preferences.englishCorrectionStrength
        self.doubleSpacePeriod = preferences.doubleSpacePeriod
        self.keyboardHeight = preferences.keyboardHeight
        self.phrases = phraseStore.phrases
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
    }

    private func syncPreferencesFromStore() {
        let storedHaptics = preferences.enableHaptics
        if enableHaptics != storedHaptics { enableHaptics = storedHaptics }
        let storedSound = preferences.enableKeySound
        if enableKeySound != storedSound { enableKeySound = storedSound }
        let storedStyle = preferences.visualStyle
        if visualStyle != storedStyle { visualStyle = storedStyle }
        let storedHeight = preferences.keyboardHeight
        if keyboardHeight != storedHeight { keyboardHeight = storedHeight }
    }

    func savePreferences() {
        preferences.defaultMode = defaultMode
        preferences.currentMode = defaultMode
        preferences.visualStyle = visualStyle
        preferences.showNumberRow = showNumberRow
        preferences.enableFlickPunctuation = enableFlickPunctuation
        preferences.enableHaptics = enableHaptics
        preferences.enableKeySound = enableKeySound
        preferences.enableSpaceTrackpad = enableSpaceTrackpad
        preferences.pinyinCorrectionStrength = pinyinCorrectionStrength
        preferences.englishCorrectionStrength = englishCorrectionStrength
        preferences.doubleSpacePeriod = doubleSpacePeriod
        preferences.keyboardHeight = keyboardHeight
    }

    func deployRimeSchemas(force: Bool = false) async {
        guard dictionaryStatus != .preparing, force || dictionaryStatus == nil else { return }
        dictionaryStatus = .preparing

        // Even locating the App Group performs a write probe. Keep the entire check off the UI thread.
        let ready = await Task.detached(priority: .utility) {
            let preferences = PreferencesStore()
            if force {
                RimeEngineAdapter(preferences: preferences, fullMaintenanceOnStart: true).redeployAllSchemas()
            } else {
                let dirs = RimeDataProvisioner.provisionIfNeeded(preferences: preferences)
                // Bundled tables need no Rime session or user dictionary lock in the host app.
                if RimeDataProvisioner.hasPrebuiltArtifacts(in: dirs.userDataDir) { return true }
                RimeEngineAdapter(preferences: preferences, fullMaintenanceOnStart: true).startIfNeeded()
            }
            return RimeDataProvisioner.hasPrebuiltArtifacts(in: RimeDataProvisioner.directories().userDataDir)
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
        RimeDataProvisioner.resetUserDictionary()
        dictionaryStatus = .reset
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var vm = AppViewModel()
    @State private var sandboxText: String = ""
    @FocusState private var isSandboxFocused: Bool

    var body: some View {
        TabView {
            homeTab
                .tabItem {
                    Label("键盘", systemImage: "keyboard")
                }

            HistoryView { PairingScanner() }
                .tabItem { Label("剪贴板", systemImage: "clipboard") }

            SettingsView(vm: vm)
                .tabItem {
                    Label("设置", systemImage: "slider.horizontal.3")
                }

            PhraseManagerView(vm: vm)
                .tabItem {
                    Label("短语", systemImage: "text.bubble")
                }

            PrivacyView()
                .tabItem {
                    Label("隐私", systemImage: "lock.shield")
                }
        }
        .task {
            await vm.deployRimeSchemas()
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { ClipboardHub.shared.stop(); return }
            ClipboardHub.shared.start()
            if ClipboardHub.shared.hasCloud && ClipboardHub.shared.cloudEnabled {
                UIApplication.shared.registerForRemoteNotifications()
            }
            // Let the first frame render and cancel if the scene becomes inactive.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            vm.refreshKeyboardStatus()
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
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                if vm.keyboardStatus == .enabled || vm.keyboardStatus == .disabled {
                    Circle()
                        .fill(vm.keyboardStatus == .enabled ? Color.green : Color.orange)
                        .frame(width: 8, height: 8)
                }
                Text(vm.keyboardStatus.rawValue)
            }
            .font(.subheadline.weight(.medium))
            .lineLimit(1)
            .layoutPriority(1)

            Spacer(minLength: 4)

            if let status = vm.dictionaryStatus, status != .preparing {
                Button {
                    Task { await vm.deployRimeSchemas(force: true) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: status == .failed ? "arrow.clockwise" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(status.rawValue)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .accessibilityLabel(AppViewModel.DictionaryStatus.preparing.rawValue)
                    .controlSize(.small)
                    .frame(height: 28)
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
                        .frame(height: 28)
                        .background(Color.accentColor, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 52)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var sandboxCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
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
                }
            }

            TextField("点此切换睡睡输入法试打…", text: $sandboxText, axis: .vertical)
                .focused($isSandboxFocused)
                .lineLimit(3...6)
                .font(.body)
                .padding(12)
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
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            vm.toggleModeEnabled(mode)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Text(mode.shortTitle)
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(isEnabled ? .white : .secondary)
                                .frame(width: 34, height: 34)
                                .background(
                                    isEnabled ? Color.accentColor : Color(uiColor: .tertiarySystemFill),
                                    in: RoundedRectangle(cornerRadius: 9.5, style: .continuous)
                                )

                            VStack(alignment: .leading, spacing: 2) {
                                Text(mode.displayName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(isEnabled ? .primary : .secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.82)
                                Text(isEnabled ? "已启用" : "未启用")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 62, maxHeight: 62, alignment: .leading)
                        .background(
                            Color(uiColor: .secondarySystemGroupedBackground)
                                .opacity(isEnabled ? 1.0 : 0.72),
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(isEnabled ? Color.accentColor : Color.clear, lineWidth: 1.5)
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

            KeyboardStylePickerRow(selectedStyle: $vm.visualStyle) {
                vm.savePreferences()
            }
        }
    }
}

/// Visual mini-keycap preview cards for choosing among available keyboard visual styles.
struct KeyboardStylePickerRow: View {
    @Binding var selectedStyle: KeyboardVisualStyle
    var onSelect: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(KeyboardVisualStyle.allCases, id: \.self) { style in
                let isSelected = (selectedStyle == style)
                let tokens = KeyboardThemeTokens.tokens(style: style, isDark: colorScheme == .dark)

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedStyle = style
                        onSelect()
                    }
                } label: {
                    VStack(spacing: 8) {
                        miniKeyboardSample(tokens: tokens)
                        HStack(spacing: 3) {
                            Text(style.displayName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func miniKeyboardSample(tokens: KeyboardThemeTokens) -> some View {
        let tray = Color(red: tokens.keyboardBackground.r, green: tokens.keyboardBackground.g, blue: tokens.keyboardBackground.b)
        let keyBg = Color(red: tokens.keyBackground.r, green: tokens.keyBackground.g, blue: tokens.keyBackground.b)
        let funcBg = Color(red: tokens.functionKeyBackground.r, green: tokens.functionKeyBackground.g, blue: tokens.functionKeyBackground.b)
        let border = Color(red: tokens.keyBorder.r, green: tokens.keyBorder.g, blue: tokens.keyBorder.b).opacity(tokens.keyBorderAlpha)
        let fg = Color(red: tokens.primaryText.r, green: tokens.primaryText.g, blue: tokens.primaryText.b)
        let line = Color(red: tokens.hairlineDivider.r, green: tokens.hairlineDivider.g, blue: tokens.hairlineDivider.b).opacity(tokens.hairlineDivider.a)

        if tokens.isSeamlessGrid {
            HStack(spacing: 0) {
                seamlessMiniCell("ABC", bg: keyBg, fg: fg, line: line, showRight: true)
                seamlessMiniCell("DEF", bg: keyBg, fg: fg, line: line, showRight: true)
                seamlessMiniCell("↵", bg: tray, fg: fg, line: line, showRight: false)
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(line, lineWidth: 0.75)
            )
        } else {
            let r = CGFloat(tokens.t9CornerRadius) * 0.68
            HStack(spacing: 4) {
                miniKey("ABC", digit: tokens.showsT9DigitIndex ? "2" : nil, bg: keyBg, border: border, fg: fg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
                miniKey("DEF", digit: tokens.showsT9DigitIndex ? "3" : nil, bg: keyBg, border: border, fg: fg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
                miniKey("↵", digit: nil, bg: funcBg, border: border, fg: fg, radius: r, shadowY: CGFloat(tokens.shadowOffsetY), shadowOpacity: tokens.shadowOpacity)
            }
            .padding(6)
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44)
            .background(tray, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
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

    private func miniKey(_ title: String, digit: String?, bg: Color, border: Color, fg: Color, radius: CGFloat, shadowY: CGFloat, shadowOpacity: Double) -> some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(bg)
                .overlay(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(border, lineWidth: 0.75)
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

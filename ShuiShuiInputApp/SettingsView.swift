import AVFoundation
import Contacts
import SwiftUI
import ShuiShuiLogic

struct SettingsView: View {
    @ObservedObject var vm: AppViewModel
    @StateObject private var lexiconManager = OfflineLexiconPackManager()
    @State private var showResetConfirm = false

    var body: some View {
        NavigationStack {
            settingsForm
                .navigationTitle("设置")
                .modifier(PreferencesAutoSaveModifier(vm: vm))
                .alert("重置自造词库？", isPresented: $showResetConfirm) {
                    Button("取消", role: .cancel) {}
                    Button("重置", role: .destructive) {
                        vm.resetUserDictionary()
                    }
                } message: {
                    Text("将清除本地自造词与词频，不影响内置词库。")
                }
        }
    }

    @ViewBuilder
    private var settingsForm: some View {
        Form {
            coreSection
            personalizationSection
            localDataSection
        }
    }

    private var coreSection: some View {
        Section("核心体验") {
            NavigationLink {
                InputCandidateSettingsView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "输入与候选",
                    systemImage: "character.book.closed.fill",
                    color: .blue,
                    summary: "\(candidateModeLabel) · \(vm.pinyinScheme.displayName)"
                )
            }

            NavigationLink {
                CorrectionLearningSettingsView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "纠错与学习",
                    systemImage: "wand.and.rays",
                    color: .orange,
                    summary: vm.t9CorrectionStrength.title
                )
            }

            NavigationLink {
                GestureKeySettingsView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "手势与按键",
                    systemImage: "hand.draw.fill",
                    color: .teal,
                    summary: vm.defaultMode.displayName
                )
            }
        }
    }

    private var personalizationSection: some View {
        Section("个性化") {
            NavigationLink {
                AppearanceLayoutSettingsView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "外观与布局",
                    systemImage: "paintpalette.fill",
                    color: .indigo,
                    summary: "\(vm.visualStyle.displayName) · \(Int(vm.keyboardHeight.rounded())) pt"
                )
            }

            NavigationLink {
                FeedbackSettingsView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "声音与触感",
                    systemImage: "speaker.wave.2.fill",
                    color: .pink,
                    summary: feedbackSummaryLabel
                )
            }
        }
    }

    private var localDataSection: some View {
        Section("词库与数据") {
            NavigationLink {
                OfflineLexiconManagerView(manager: lexiconManager)
            } label: {
                SettingsSummaryRow(
                    title: "离线词库",
                    systemImage: "books.vertical.fill",
                    color: .blue,
                    summary: lexiconSummaryLabel,
                    monospacedSummary: true
                )
            }
            NavigationLink {
                PinnedCandidatesManagerView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "固定词频",
                    systemImage: "pin.fill",
                    color: .orange,
                    summary: vm.pinnedCandidates.isEmpty ? nil : "\(vm.pinnedCandidates.count)",
                    monospacedSummary: true
                )
            }
            NavigationLink {
                ContactLexiconManagerView(vm: vm)
            } label: {
                SettingsSummaryRow(
                    title: "联系人词库",
                    systemImage: "person.crop.circle.fill",
                    color: .green,
                    summary: vm.contactLexiconEntries.isEmpty ? nil : "\(vm.contactLexiconEntries.count)",
                    monospacedSummary: true
                )
            }
            Button(role: .destructive) {
                showResetConfirm = true
            } label: {
                SettingsRowLabel(title: "重置自造词库", systemImage: "arrow.counterclockwise", color: .red, isDestructive: true)
            }
            .disabled(vm.dictionaryStatus == .preparing)
        }
    }

    private var candidateModeLabel: String {
        switch vm.candidateMode {
        case .local: return "本地"
        case .onDevice: return "端侧 AI"
        case .online: return "联网拼音"
        }
    }

    private var feedbackSummaryLabel: String {
        let sound = vm.enableKeySound ? vm.keySoundStyle.displayName : "静音"
        let haptic = vm.enableHaptics ? vm.hapticStrength.title : "无触感"
        return "\(sound) · \(haptic)"
    }

    private var lexiconSummaryLabel: String {
        switch lexiconManager.status {
        case .fetchingManifest:
            return "连接中…"
        case .downloading(let progress, _, _):
            return "\(Int((progress * 100).rounded()))%"
        case .extracting(let progress):
            return "解压 \(Int((progress * 100).rounded()))%"
        case .idle, .failed:
            return lexiconManager.activeTier == .full ? "完整" : "精简"
        }
    }
}

private struct SettingsSummaryRow: View {
    let title: String
    let systemImage: String
    let color: Color
    var summary: String?
    var monospacedSummary: Bool = false

    var body: some View {
        HStack(spacing: 10) {
            SettingsRowLabel(title: title, systemImage: systemImage, color: color)
                .layoutPriority(1)
            Spacer(minLength: 8)
            if let summary, !summary.isEmpty {
                Text(summary)
                    .font(monospacedSummary ? .subheadline.monospacedDigit() : .subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
    }
}

private struct InputCandidateSettingsView: View {
    @ObservedObject var vm: AppViewModel
    @State private var confirmCloud = false
    @State private var confirmPredictions = false
    @AppStorage(PreferencesStore.predictionKey, store: ShuiShuiAppGroup.sharedDefaults())
    private var predictions: PredictionMode = .local

    var body: some View {
        Form {
            Section {
                Picker(selection: Binding(
                    get: { vm.candidateMode },
                    set: { mode in
                        if mode == .online { confirmCloud = true }
                        else { vm.candidateMode = mode }
                    }
                )) {
                    Text("本地").tag(CandidateMode.local)
                    Text("端侧 AI").tag(CandidateMode.onDevice)
                    Text("联网拼音").tag(CandidateMode.online)
                } label: {
                    SettingsRowLabel(title: "中文候选", systemImage: "character.book.closed.fill", color: .blue)
                }
                .alert("开启联网拼音候选？", isPresented: $confirmCloud) {
                    Button("取消", role: .cancel) {}
                    Button("同意并开启") { vm.candidateMode = .online }
                } message: {
                    Text("全拼和九宫格会在输入停顿时将未上屏的拼音发送给百度，可能包含姓名等敏感信息。输入私密内容前请切回本地模式。")
                }

                Picker(selection: Binding(
                    get: { predictions },
                    set: { mode in
                        if mode == .online { confirmPredictions = true }
                        else { predictions = mode }
                    }
                )) {
                    Text("关闭").tag(PredictionMode.off)
                    Text("本地").tag(PredictionMode.local)
                    Text("端侧 AI").tag(PredictionMode.onDevice)
                    Text("联网").tag(PredictionMode.online)
                } label: {
                    SettingsRowLabel(title: "选词后联想", systemImage: "sparkles", color: .indigo)
                }
                .alert("开启联网联想？", isPresented: $confirmPredictions) {
                    Button("取消", role: .cancel) {}
                    Button("同意并开启") { predictions = .online }
                } message: {
                    Text("拼音或五笔选词后，会把刚选中的汉字（最多 8 字）发给百度搜索建议，可能包含姓名等敏感信息。点选联想词后也会继续查询。")
                }

                Picker(selection: $vm.pinyinScheme) {
                    ForEach(PinyinScheme.allCases, id: \.self) { scheme in
                        Text(scheme.displayName).tag(scheme)
                    }
                } label: {
                    SettingsRowLabel(title: "拼音方案", systemImage: "keyboard", color: .blue)
                }

                Picker(selection: $vm.decodingProfile) {
                    ForEach(DecodingProfile.allCases, id: \.self) { profile in
                        Text(profile.displayName).tag(profile)
                    }
                } label: {
                    SettingsRowLabel(title: "候选偏好", systemImage: "text.alignleft", color: .purple)
                }

                Picker(selection: $vm.t9AbbreviationMode) {
                    ForEach(T9AbbreviationMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(title: "九键简拼", systemImage: "textformat.abc.dottedunderline", color: .orange)
                }
            } header: {
                Text("候选与联想")
            } footer: {
                if vm.candidateMode == .online || predictions == .online {
                    Text("联网拼音向百度发送当前拼音，联网联想向百度发送刚选中的中文词。请在系统键盘设置中允许完全访问。未授权或断网时使用本地词库。")
                } else {
                    Text("当前两项都在本机处理，无需完全访问。")
                }
            }

            Section("输入行为") {
                Toggle(isOn: $vm.mixedEnglishInput) {
                    SettingsRowLabel(title: "中英文混输", systemImage: "globe", color: .teal)
                }
                Toggle(isOn: $vm.traditionalChinese) {
                    SettingsRowLabel(title: "繁体中文输出", systemImage: "character", color: .teal)
                }
                Toggle(isOn: $vm.enableEmojiCandidates) {
                    SettingsRowLabel(title: "Emoji 候选", systemImage: "face.smiling.fill", color: .orange)
                }
                Toggle(isOn: $vm.enableInlineMarkedText) {
                    SettingsRowLabel(title: "输入框内显示编码", systemImage: "character.textbox", color: .indigo)
                }
            }
        }
        .navigationTitle("输入与候选")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CorrectionLearningSettingsView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        Form {
            Section("九宫格") {
                Toggle(isOn: $vm.enableT9TouchCorrection) {
                    SettingsRowLabel(title: "九宫格触点热区纠偏", systemImage: "square.grid.3x3.fill", color: .orange)
                }
                Picker(selection: $vm.t9CorrectionStrength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                } label: {
                    SettingsRowLabel(title: "九宫格语言纠错", systemImage: "wand.and.rays", color: .orange)
                }
            }

            Section {
                Toggle(isOn: $vm.enableFuzzyPinyin) {
                    SettingsRowLabel(title: "全拼模糊音", systemImage: "waveform", color: .purple)
                }
                Picker(selection: $vm.pinyinCorrectionStrength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                } label: {
                    SettingsRowLabel(title: "全拼自动纠错", systemImage: "checkmark.bubble.fill", color: .blue)
                }
                Picker(selection: $vm.englishCorrectionStrength) {
                    ForEach(CorrectionStrength.allCases, id: \.self) { level in
                        Text(level.title).tag(level)
                    }
                } label: {
                    SettingsRowLabel(title: "英文自动纠错", systemImage: "textformat.abc", color: .teal)
                }
            } header: {
                Text("全拼与英文")
            } footer: {
                Text("标准会参考按键落点。误改较多时选保守，经常按到邻键时可试增强。全拼按空格选首词，英文更正后立即退格可撤销。")
            }

            Section {
                Button(role: .destructive) {
                    vm.resetTouchOffsetLearning()
                } label: {
                    HStack {
                        SettingsRowLabel(title: "重置按键偏移学习", systemImage: "hand.tap.fill", color: .red, isDestructive: true)
                        Spacer()
                        if vm.touchOffsetSampleCount > 0 {
                            Text("\(vm.touchOffsetSampleCount)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(vm.touchOffsetSampleCount == 0)
            }
        }
        .navigationTitle("纠错与学习")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct GestureKeySettingsView: View {
    @ObservedObject var vm: AppViewModel

    var body: some View {
        Form {
            Section("默认方案") {
                Picker(selection: $vm.defaultMode) {
                    ForEach(vm.enabledModesOrdered, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                } label: {
                    SettingsRowLabel(title: "默认方案", systemImage: "keyboard.fill", color: .blue)
                }
            }

            Section("按键与手势") {
                Toggle(isOn: $vm.enableFlickPunctuation) {
                    SettingsRowLabel(title: "全键盘上划输入符号", systemImage: "arrow.up.circle.fill", color: .indigo)
                }
                Toggle(isOn: $vm.enableSpaceTrackpad) {
                    SettingsRowLabel(title: "长按空格移动光标", systemImage: "space", color: .blue)
                }
                Toggle(isOn: $vm.doubleSpacePeriod) {
                    SettingsRowLabel(title: "英文双击空格句号", systemImage: "text.cursor", color: .green)
                }
            }
        }
        .navigationTitle("手势与按键")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppearanceLayoutSettingsView: View {
    @ObservedObject var vm: AppViewModel

    private var isDefaultKeyboardHeight: Bool {
        abs(vm.keyboardHeight - PreferencesStore.defaultKeyboardHeight) < 0.5
    }

    private var keyboardHeightModeBinding: Binding<Bool> {
        Binding(
            get: { isDefaultKeyboardHeight },
            set: { useDefault in
                if useDefault {
                    vm.keyboardHeight = PreferencesStore.defaultKeyboardHeight
                } else if isDefaultKeyboardHeight {
                    vm.keyboardHeight = min(
                        PreferencesStore.maxKeyboardHeight,
                        PreferencesStore.defaultKeyboardHeight + PreferencesStore.keyboardHeightStep
                    )
                }
            }
        )
    }

    var body: some View {
        Form {
            Section("键帽风格") {
                KeyboardStylePickerRow(selectedStyle: $vm.visualStyle, seamlessGlass: $vm.seamlessGlass) {
                    vm.savePreferences()
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            Section("主题与动画") {
                AccentColorPickerRow(accentColorHex: $vm.accentColorHex)

                Picker(selection: $vm.panelTransitionStyle) {
                    ForEach(PanelTransitionStyle.allCases, id: \.self) { style in
                        Text(style.displayName).tag(style)
                    }
                } label: {
                    SettingsRowLabel(title: "切换动画", systemImage: "wand.and.stars", color: .indigo)
                }
            }

            Section("尺寸") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SettingsRowLabel(title: "键盘高度", systemImage: "arrow.up.and.down", color: .orange)
                        Spacer()
                        Picker("键盘高度模式", selection: keyboardHeightModeBinding) {
                            Text("系统默认").tag(true)
                            Text("自定义").tag(false)
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    HStack(spacing: 12) {
                        Slider(
                            value: $vm.keyboardHeight,
                            in: PreferencesStore.minKeyboardHeight...PreferencesStore.maxKeyboardHeight,
                            step: PreferencesStore.keyboardHeightStep
                        )
                        Text("\(Int(vm.keyboardHeight.rounded())) pt")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 44, alignment: .trailing)
                    }
                    .opacity(isDefaultKeyboardHeight ? 0.55 : 1.0)
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        SettingsRowLabel(title: "候选词大小", systemImage: "textformat.size", color: .blue)
                        Spacer()
                        Text("\(Int(vm.candidateFontSize.rounded())) pt")
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: $vm.candidateFontSize,
                        in: PreferencesStore.minCandidateFontSize...PreferencesStore.maxCandidateFontSize,
                        step: PreferencesStore.candidateFontSizeStep
                    )
                }
                .padding(.vertical, 2)
            }
        }
        .navigationTitle("外观与布局")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FeedbackSettingsView: View {
    @ObservedObject var vm: AppViewModel

    private var feedbackAccentColor: Color {
        let c = RGBAColor(hex: vm.accentColorHex ?? KeyboardThemeTokens.defaultAccentHex)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

    var body: some View {
        Form {
            Section("按键声音") {
                SoundFeedbackControl(
                    isEnabled: $vm.enableKeySound,
                    volume: $vm.keySoundVolume,
                    style: $vm.keySoundStyle,
                    eq: $vm.keySoundEQ,
                    accentColor: feedbackAccentColor
                )
            }

            Section("触感反馈") {
                HapticFeedbackControl(
                    isEnabled: $vm.enableHaptics,
                    strength: $vm.hapticStrength,
                    accentColor: feedbackAccentColor
                )
            }
        }
        .navigationTitle("声音与触感")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct OfflineLexiconManagerView: View {
    @ObservedObject var manager: OfflineLexiconPackManager
    @State private var showDeleteConfirm = false

    private var installedMBText: String {
        let mb = max(1, Int((Double(manager.installedBytes) / (1024 * 1024)).rounded()))
        return "\(mb) MB"
    }

    var body: some View {
        List {
            Section {
                Button {
                    manager.selectTier(.lite)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("精简词库")
                                .foregroundStyle(.primary)
                            Text("内置 · 9 MB")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if manager.activeTier == .lite {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .disabled(manager.isBusy)

                Button {
                    manager.selectTier(.full)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("完整词库")
                                .foregroundStyle(.primary)
                            Text(manager.isFullPackInstalled ? "已下载 · \(installedMBText)" : "约 18 MB 下载")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        if manager.activeTier == .full {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(.tint)
                        }
                    }
                }
                .disabled(manager.isBusy)
            }

            Section {
                switch manager.status {
                case .idle:
                    if manager.isFullPackInstalled {
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Text("删除完整词库（释放 \(installedMBText)）")
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Button {
                            manager.startDownload()
                        } label: {
                            Text("下载完整词库")
                                .fontWeight(.medium)
                                .frame(maxWidth: .infinity)
                        }
                    }

                case .fetchingManifest:
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在获取词库清单…")
                            .foregroundStyle(.secondary)
                    }
                    Button("取消下载", role: .cancel) {
                        manager.cancelDownload()
                    }
                    .frame(maxWidth: .infinity)

                case .downloading(let progress, let written, let total):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("正在下载…")
                            Spacer()
                            Text("\(formatMB(written)) / \(formatMB(total))")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: progress)
                    }
                    .padding(.vertical, 2)
                    Button("取消下载", role: .cancel) {
                        manager.cancelDownload()
                    }
                    .frame(maxWidth: .infinity)

                case .extracting(let progress):
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("正在解压并校验…")
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: progress)
                    }
                    .padding(.vertical, 2)

                case .failed(let message):
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.red)
                    Button {
                        manager.startDownload()
                    } label: {
                        Text("重试下载")
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                    }
                }
            }
        }
        .navigationTitle("离线词库")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.refreshState()
        }
        .alert("删除完整词库？", isPresented: $showDeleteConfirm) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) {
                manager.deleteFullPack()
            }
        } message: {
            Text("将释放 \(installedMBText) 空间并切回内置精简词库。")
        }
    }

    private func formatMB(_ bytes: Int64) -> String {
        String(format: "%.1f MB", Double(max(0, bytes)) / (1024 * 1024))
    }
}

private struct PreferencesAutoSaveModifier: ViewModifier {
    @ObservedObject var vm: AppViewModel

    func body(content: Content) -> some View {
        let primary = content
            .onChange(of: vm.defaultMode) { _, _ in vm.savePreferences() }
            .onChange(of: vm.visualStyle) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableFlickPunctuation) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableHaptics) { _, _ in vm.savePreferences() }
            .onChange(of: vm.hapticStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableKeySound) { _, _ in vm.savePreferences() }
            .onChange(of: vm.keySoundVolume) { _, _ in vm.savePreferences() }
            .onChange(of: vm.keySoundStyle) { _, _ in vm.savePreferences() }
            .onChange(of: vm.keySoundEQ) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableSpaceTrackpad) { _, _ in vm.savePreferences() }
        return primary
            .onChange(of: vm.enableEmojiCandidates) { _, _ in vm.savePreferences() }
            .onChange(of: vm.traditionalChinese) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableFuzzyPinyin) { _, _ in vm.savePreferences() }
            .onChange(of: vm.pinyinScheme) { _, _ in vm.savePreferences() }
            .onChange(of: vm.pinyinCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.englishCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableT9TouchCorrection) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableInlineMarkedText) { _, _ in vm.savePreferences() }
            .onChange(of: vm.t9CorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.doubleSpacePeriod) { _, _ in vm.savePreferences() }
            .onChange(of: vm.mixedEnglishInput) { _, _ in vm.savePreferences() }
            .onChange(of: vm.keyboardHeight) { _, _ in vm.savePreferences() }
            .onChange(of: vm.candidateFontSize) { _, _ in vm.savePreferences() }
    }
}

struct PinnedCandidatesManagerView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showClearConfirm = false

    var body: some View {
        List {
            if vm.pinnedCandidates.isEmpty {
                ContentUnavailableView("暂无固定词频", systemImage: "pin.slash")
                    .listRowBackground(Color.clear)
            } else {
                ForEach(vm.pinnedCandidates, id: \.self) { entry in
                    HStack(spacing: 12) {
                        Text(entry.text)
                            .font(.body)
                        Spacer(minLength: 8)
                        Text(entry.code)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                        Text(entry.mode.shortTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color(.secondarySystemFill), in: Capsule())
                    }
                }
                .onDelete(perform: vm.removePinnedCandidates)
            }
        }
        .navigationTitle("固定词频")
        .toolbar {
            if !vm.pinnedCandidates.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearConfirm = true
                    }
                }
            }
        }
        .alert("清空全部固定词频？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                vm.clearPinnedCandidates()
            }
        }
        .onAppear {
            vm.refreshPinnedCandidates()
        }
    }
}

struct ContactLexiconManagerView: View {
    @ObservedObject var vm: AppViewModel
    @State private var searchText = ""
    @State private var showClearConfirm = false
    @State private var showPermissionAlert = false
    @State private var statusBanner: String?

    private var isPermissionDenied: Bool {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        return status == .denied || status == .restricted
    }

    private var filteredEntries: [ContactLexiconEntry] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return vm.contactLexiconEntries }
        return vm.contactLexiconEntries.filter { entry in
            entry.name.localizedCaseInsensitiveContains(query)
                || entry.fullPinyin.contains(query)
                || entry.reading.contains(query)
                || entry.initials.contains(query)
        }
    }

    var body: some View {
        List {
            if let banner = statusBanner {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(banner)
                            .font(.subheadline)
                    }
                }
            }

            if vm.contactLexiconEntries.isEmpty {
                ContentUnavailableView {
                    Label("暂无联系人词库", systemImage: "person.crop.circle.badge.plus")
                } actions: {
                    if vm.isImportingContacts {
                        ProgressView()
                    } else if isPermissionDenied {
                        Button("前往系统设置") {
                            openSystemSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        Button("导入联系人") {
                            triggerImport()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .listRowBackground(Color.clear)
            } else {
                ForEach(filteredEntries, id: \.name) { entry in
                    HStack(spacing: 12) {
                        Text(entry.name)
                            .font(.body)
                        Spacer(minLength: 8)
                        Text(entry.reading)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                .onDelete { offsets in
                    let items = filteredEntries
                    for idx in offsets.sorted(by: >) where items.indices.contains(idx) {
                        vm.removeContactLexiconEntry(items[idx])
                    }
                }
            }
        }
        .navigationTitle("联系人词库")
        .searchable(text: $searchText, prompt: "搜索姓名或拼音")
        .toolbar {
            if !vm.contactLexiconEntries.isEmpty {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if vm.isImportingContacts {
                        ProgressView()
                    } else {
                        Button("更新") {
                            triggerImport()
                        }
                    }
                    Button("清空", role: .destructive) {
                        showClearConfirm = true
                    }
                    .disabled(vm.isImportingContacts)
                }
            }
        }
        .alert("清空联系人词库？", isPresented: $showClearConfirm) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) {
                vm.clearContactLexicon()
                statusBanner = nil
            }
        }
        .alert("需要通讯录权限", isPresented: $showPermissionAlert) {
            Button("取消", role: .cancel) {}
            Button("前往设置") {
                openSystemSettings()
            }
        } message: {
            Text("请在系统设置中允许睡睡输入法访问通讯录，仅用于本机生成姓名词库。")
        }
        .onAppear {
            vm.refreshContactLexicon()
        }
    }

    private func triggerImport() {
        statusBanner = nil
        Task {
            let result = await vm.importContactsFromSystem()
            switch result {
            case .imported(let count):
                statusBanner = count > 0 ? "已导入 \(count) 个联系人姓名" : "未找到可导入的中文联系人姓名"
            case .permissionDenied:
                showPermissionAlert = true
            case .failed(let message):
                statusBanner = "导入失败：\(message)"
            }
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

struct PhraseManagerView: View {
    @ObservedObject var vm: AppViewModel
    @State private var newPhrase: String = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("添加常用短语…", text: $newPhrase)
                            .submitLabel(.done)
                            .onSubmit(commitPhrase)

                        Button(action: commitPhrase) {
                            Image(systemName: "plus.circle.fill")
                                .font(.title3)
                        }
                        .disabled(newPhrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                if vm.phrases.isEmpty {
                    ContentUnavailableView("暂无短语", systemImage: "text.bubble")
                        .listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(vm.phrases, id: \.self) { phrase in
                            Text(phrase)
                        }
                        .onDelete(perform: vm.removePhrases)
                    }
                }
            }
            .navigationTitle("短语")
        }
    }

    private func commitPhrase() {
        let trimmed = newPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        vm.addPhrase(trimmed)
        newPhrase = ""
    }
}

struct PrivacyView: View {
    var body: some View {
        NavigationStack {
            List {
                Section {
                    SettingsRowLabel(title: "默认本地输入，不发起网络请求", systemImage: "wifi.slash", color: .green)
                    SettingsRowLabel(title: "词库、联系人姓名与短语仅存本机", systemImage: "internaldrive.fill", color: .blue)
                    SettingsRowLabel(title: "剪贴板同步需要单独开启", systemImage: "hand.raised.fill", color: .orange)
                }

                Section("剪贴板说明") {
                    Text("打开自动收录后，主应用在前台时会尝试读写剪贴板；键盘扩展仅在打开剪贴板面板时访问本机记录，不在后台发起同步。文字、验证码、链接与图片可通过主应用的加密直连与可选 iCloud 同步。敏感内容可能保留在其他设备或云端。本机删除不影响其他副本。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                    Text("默认关闭自动收录。关闭后，仍可在剪贴板面板手动收录到本机。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }

                Section("可选联网功能") {
                    Text("联网拼音候选仅发送当前全拼或九宫格推算的拼音。联网联想会将刚选中的中文词（1 至 8 字，含点选的联想词）发送给百度搜索建议，用于补全后续文字。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                    Text("两项均需单独开启并允许完全访问。请求通过 HTTPS 传输，百度可收到查询内容和 IP 地址。请求不附带周围文档内容、剪贴板、短语库或用户词库。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                    Text("如需完全离线，请关闭剪贴板同步，并将中文候选和选词后联想都设为本地，也可以关闭联想。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }

                Section {
                    DisclosureGroup {
                        Text("联网查询和写入共享容器需要完全访问。单独授予该权限不会开启联网功能。不授权也能离线打字。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineSpacing(3)
                    } label: {
                        SettingsRowLabel(title: "关于「允许完全访问」", systemImage: "lock.shield.fill", color: .indigo)
                    }
                }
            }
            .navigationTitle("隐私")
        }
    }
}

private struct SettingsRowLabel: View {
    let title: String
    let systemImage: String
    let color: Color
    var isDestructive: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)

            Text(title)
                .foregroundStyle(isDestructive ? .red : .primary)
        }
    }
}

private struct AccentColorPickerRow: View {
    @Binding var accentColorHex: UInt32?

    private var activeHex: UInt32 {
        accentColorHex ?? KeyboardThemeTokens.defaultAccentHex
    }

    private var colorBinding: Binding<Color> {
        Binding(
            get: {
                let c = RGBAColor(hex: activeHex)
                return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
            },
            set: { newColor in
                let uiColor = UIColor(newColor)
                var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
                guard uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) else { return }
                let hex = RGBAColor(r: Double(r), g: Double(g), b: Double(b)).hexRGB
                accentColorHex = (hex == KeyboardThemeTokens.defaultAccentHex) ? nil : hex
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsRowLabel(title: "主题色", systemImage: "paintpalette.fill", color: .pink)
            HStack(spacing: 12) {
                ForEach(KeyboardThemeTokens.presetAccentHexes, id: \.self) { hex in
                    let isSelected = activeHex == hex
                    let c = RGBAColor(hex: hex)
                    let swatch = Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
                    Button {
                        accentColorHex = (hex == KeyboardThemeTokens.defaultAccentHex) ? nil : hex
                    } label: {
                        Circle()
                            .fill(swatch)
                            .frame(width: 24, height: 24)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                            )
                            .padding(3)
                            .overlay(
                                Circle()
                                    .strokeBorder(isSelected ? swatch : Color.clear, lineWidth: 2)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(hex == KeyboardThemeTokens.defaultAccentHex ? "默认蓝" : String(format: "#%06X", hex))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }

                Spacer(minLength: 4)

                ColorPicker("自定义主题色", selection: colorBinding, supportsOpacity: false)
                    .labelsHidden()
            }
        }
        .padding(.vertical, 2)
    }
}

private struct SoundFeedbackControl: View {
    @Binding var isEnabled: Bool
    @Binding var volume: Double
    @Binding var style: KeySoundStyle
    @Binding var eq: KeySoundEQSettings
    let accentColor: Color

    @State private var previewRoleIndex = 0
    @State private var isEQExpanded = false

    private static let previewRoles: [KeySoundRole] = [.character, .modifier, .delete]
    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 3)

    private var currentStep: Int {
        guard isEnabled else { return 0 }
        return max(1, min(10, Int((volume * 10.0).rounded())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { isEnabled },
                set: { newValue in
                    isEnabled = newValue
                    if newValue {
                        SettingsFeedbackPreview.shared.playClick(
                            style: style,
                            eq: eq,
                            volume: volume,
                            role: .character
                        )
                    }
                }
            )) {
                SettingsRowLabel(title: "声音", systemImage: "speaker.wave.2.fill", color: .pink)
            }
            .tint(accentColor)

            PillTrackSlider(
                ratio: Double(currentStep) / 10.0,
                isActive: isEnabled,
                steps: 10,
                tickRatios: [0.5],
                accentColor: accentColor
            ) { newStep in
                if newStep <= 0 {
                    isEnabled = false
                } else {
                    let newVolume = Double(newStep) / 10.0
                    isEnabled = true
                    volume = newVolume
                    SettingsFeedbackPreview.shared.playClick(
                        style: style,
                        eq: eq,
                        volume: newVolume,
                        role: .character
                    )
                }
            }

            HStack {
                Image(systemName: "speaker")
                Spacer()
                Image(systemName: "speaker.wave.3")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            LazyVGrid(columns: Self.columns, spacing: 8) {
                ForEach(KeySoundStyle.allCases, id: \.self) { candidate in
                    let isSelected = isEnabled && style == candidate
                    Button {
                        let role: KeySoundRole
                        if isEnabled && style == candidate {
                            previewRoleIndex = (previewRoleIndex + 1) % Self.previewRoles.count
                            role = Self.previewRoles[previewRoleIndex]
                        } else {
                            previewRoleIndex = 0
                            role = .character
                            eq = candidate.defaultEQ
                        }
                        isEnabled = true
                        style = candidate
                        SettingsFeedbackPreview.shared.playClick(
                            style: candidate,
                            eq: eq,
                            volume: volume,
                            role: role
                        )
                    } label: {
                        Text(candidate.displayName)
                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .foregroundStyle(isSelected ? accentColor : .primary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .padding(.horizontal, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSelected ? accentColor.opacity(0.14) : Color(.secondarySystemFill).opacity(0.55))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(isSelected ? accentColor : Color.clear, lineWidth: 1.5)
                            )
                    }
                    .buttonStyle(.plain)
                    .opacity(isEnabled ? 1.0 : 0.45)
                }
            }
            .padding(.top, 2)

            Divider()
                .padding(.top, 2)

            DisclosureGroup(isExpanded: $isEQExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    if eq != style.defaultEQ {
                        HStack {
                            Spacer()
                            Button("还原默认音色") {
                                let target = style.defaultEQ
                                eq = target
                                isEnabled = true
                                SettingsFeedbackPreview.shared.playClick(
                                    style: style,
                                    eq: target,
                                    volume: volume,
                                    role: .character
                                )
                            }
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(accentColor)
                            .buttonStyle(.plain)
                        }
                    }

                    EQSliderRow(
                        title: "低频",
                        value: eq.bassDB,
                        range: KeySoundEQSettings.minGainDB...KeySoundEQSettings.maxGainDB,
                        valueText: formatDB(eq.bassDB),
                        accentColor: accentColor
                    ) { newVal in
                        let clamped = KeySoundEQSettings.clampGain(newVal)
                        guard clamped != eq.bassDB else { return }
                        var updated = eq
                        updated.bassDB = clamped
                        eq = updated
                        isEnabled = true
                        SettingsFeedbackPreview.shared.playClick(style: style, eq: updated, volume: volume, role: .character)
                    }

                    EQSliderRow(
                        title: "中频",
                        value: eq.midDB,
                        range: KeySoundEQSettings.minGainDB...KeySoundEQSettings.maxGainDB,
                        valueText: formatDB(eq.midDB),
                        accentColor: accentColor
                    ) { newVal in
                        let clamped = KeySoundEQSettings.clampGain(newVal)
                        guard clamped != eq.midDB else { return }
                        var updated = eq
                        updated.midDB = clamped
                        eq = updated
                        isEnabled = true
                        SettingsFeedbackPreview.shared.playClick(style: style, eq: updated, volume: volume, role: .character)
                    }

                    EQSliderRow(
                        title: "高频",
                        value: eq.trebleDB,
                        range: KeySoundEQSettings.minGainDB...KeySoundEQSettings.maxGainDB,
                        valueText: formatDB(eq.trebleDB),
                        accentColor: accentColor
                    ) { newVal in
                        let clamped = KeySoundEQSettings.clampGain(newVal)
                        guard clamped != eq.trebleDB else { return }
                        var updated = eq
                        updated.trebleDB = clamped
                        eq = updated
                        isEnabled = true
                        SettingsFeedbackPreview.shared.playClick(style: style, eq: updated, volume: volume, role: .character)
                    }

                    EQSliderRow(
                        title: "音调",
                        value: eq.pitchSemitones,
                        range: KeySoundEQSettings.minPitchSemitones...KeySoundEQSettings.maxPitchSemitones,
                        valueText: formatPitch(eq.pitchSemitones),
                        accentColor: accentColor
                    ) { newVal in
                        let clamped = KeySoundEQSettings.clampPitch(newVal)
                        guard clamped != eq.pitchSemitones else { return }
                        var updated = eq
                        updated.pitchSemitones = clamped
                        eq = updated
                        isEnabled = true
                        SettingsFeedbackPreview.shared.playClick(style: style, eq: updated, volume: volume, role: .character)
                    }
                }
                .padding(.top, 6)
            } label: {
                HStack {
                    Text("音色均衡器")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if eq != style.defaultEQ {
                        Text("已微调")
                            .font(.caption)
                            .foregroundStyle(accentColor)
                    }
                }
            }
            .opacity(isEnabled ? 1.0 : 0.45)
        }
        .padding(.vertical, 4)
    }

    private func formatDB(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded > 0 ? "+\(rounded) dB" : "\(rounded) dB"
    }

    private func formatPitch(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded > 0 ? "+\(rounded)" : "\(rounded)"
    }
}

private struct EQSliderRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let valueText: String
    let accentColor: Color
    let onChanged: (Double) -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(width: 32, alignment: .leading)
            Slider(
                value: Binding(
                    get: { value },
                    set: { onChanged($0) }
                ),
                in: range,
                step: 1
            )
            .tint(accentColor)
            Text(valueText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

private struct HapticFeedbackControl: View {
    @Binding var isEnabled: Bool
    @Binding var strength: HapticStrength
    let accentColor: Color

    private static let labels = ["无", "弱", "适中", "较强", "强"]

    private var currentLevel: Int {
        isEnabled ? strength.rawValue : 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: Binding(
                get: { isEnabled },
                set: { newValue in
                    isEnabled = newValue
                    if newValue {
                        SettingsFeedbackPreview.shared.playHaptic(strength: strength)
                    }
                }
            )) {
                SettingsRowLabel(title: "触感强度", systemImage: "iphone.radiowaves.left.and.right", color: .purple)
            }
            .tint(accentColor)

            PillTrackSlider(
                ratio: Double(currentLevel) / 4.0,
                isActive: isEnabled,
                steps: 4,
                tickRatios: [0, 0.25, 0.5, 0.75, 1.0],
                accentColor: accentColor
            ) { newLevel in
                selectLevel(newLevel)
            }

            HStack(spacing: 0) {
                ForEach(0..<Self.labels.count, id: \.self) { level in
                    let isSelected = level == currentLevel
                    Button {
                        selectLevel(level)
                    } label: {
                        Text(Self.labels[level])
                            .font(.footnote.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? accentColor : .secondary)
                            .frame(maxWidth: .infinity, alignment: alignment(for: level))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func selectLevel(_ level: Int) {
        if level <= 0 {
            isEnabled = false
        } else {
            let resolved = HapticStrength.clamped(level)
            isEnabled = true
            strength = resolved
            SettingsFeedbackPreview.shared.playHaptic(strength: resolved)
        }
    }

    private func alignment(for index: Int) -> Alignment {
        switch index {
        case 0: return .leading
        case Self.labels.count - 1: return .trailing
        default: return .center
        }
    }
}

private struct PillTrackSlider: View {
    let ratio: Double
    let isActive: Bool
    let steps: Int
    let tickRatios: [Double]
    let accentColor: Color
    let onStepChanged: (Int) -> Void

    @State private var lastStep: Int?

    private let trackHeight: CGFloat = 24
    private let thumbSize: CGFloat = 18
    private let thumbPadding: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            let width = max(trackHeight, geo.size.width)
            let clamped = isActive ? min(1, max(0, ratio)) : 0
            let travel = max(1, width - thumbSize - thumbPadding * 2)
            let thumbX = thumbPadding + CGFloat(clamped) * travel
            let fillWidth = (isActive && clamped > 0) ? (thumbX + thumbSize + thumbPadding) : 0

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.systemFill))

                if fillWidth > 0 {
                    Capsule()
                        .fill(accentColor)
                        .frame(width: fillWidth)
                }

                ForEach(Array(tickRatios.enumerated()), id: \.offset) { _, tick in
                    let tickX = thumbPadding + thumbSize * 0.5 + CGFloat(tick) * travel
                    Circle()
                        .fill(isActive && tick <= clamped ? Color.white.opacity(0.55) : Color.secondary.opacity(0.35))
                        .frame(width: 4, height: 4)
                        .position(x: tickX, y: trackHeight * 0.5)
                }

                Circle()
                    .fill(Color.white)
                    .shadow(color: Color.black.opacity(0.22), radius: 2, x: 0, y: 1)
                    .frame(width: thumbSize, height: thumbSize)
                    .offset(x: thumbX)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let localX = value.location.x - (thumbPadding + thumbSize * 0.5)
                        let normalized = min(1, max(0, Double(localX / travel)))
                        let step = Int((normalized * Double(steps)).rounded())
                        if step != lastStep {
                            lastStep = step
                            onStepChanged(step)
                        }
                    }
                    .onEnded { _ in
                        lastStep = nil
                    }
            )
        }
        .frame(height: trackHeight)
    }
}

@MainActor
final class SettingsFeedbackPreview {
    static let shared = SettingsFeedbackPreview()

    private static let voiceCount = 6
    private static let idleTimeout: TimeInterval = 3.0
    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)

    private var engine: AVAudioEngine?
    private var players: [AVAudioPlayerNode] = []
    private var voiceIndex = 0
    private var format: AVAudioFormat?
    private var cachedStyle: KeySoundStyle?
    private var cachedEQ: KeySoundEQSettings?
    private var cachedBuffers: [KeySoundRole: [AVAudioPCMBuffer]] = [:]
    private var lastCharacterVariant = -1
    private var idleStopTask: Task<Void, Never>?
    private var sessionActive = false

    private init() {
        rigidImpact.prepare()
    }

    func stop() {
        idleStopTask?.cancel()
        idleStopTask = nil
        for player in players where player.isPlaying {
            player.stop()
        }
        if let engine, engine.isRunning {
            engine.stop()
        }
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: [])
        }
    }

    private func scheduleIdleStop() {
        idleStopTask?.cancel()
        idleStopTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(Self.idleTimeout)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func playHaptic(strength: HapticStrength) {
        let intensity: CGFloat = switch strength {
        case .light: 0.38
        case .medium: 0.58
        case .strong: 0.80
        case .heavy: 1.00
        }
        rigidImpact.impactOccurred(intensity: intensity)
        rigidImpact.prepare()
    }

    func playClick(
        style: KeySoundStyle,
        eq: KeySoundEQSettings,
        volume: Double,
        role: KeySoundRole = .character
    ) {
        guard volume > 0.001 else { return }
        guard ensureAudioReady(style: style, eq: eq),
              let variants = cachedBuffers[role],
              !variants.isEmpty,
              !players.isEmpty else {
            UIDevice.current.playInputClick()
            return
        }
        let buffer: AVAudioPCMBuffer
        if variants.count == 1 {
            buffer = variants[0]
        } else {
            var idx = Int.random(in: 0..<variants.count)
            if idx == lastCharacterVariant {
                idx = (idx + 1) % variants.count
            }
            lastCharacterVariant = idx
            buffer = variants[idx]
        }
        let player = players[voiceIndex]
        voiceIndex = (voiceIndex + 1) % players.count
        player.volume = KeySoundCatalog.outputGain(forVolume: volume)
        player.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
        scheduleIdleStop()
    }

    private func ensureAudioReady(style: KeySoundStyle, eq: KeySoundEQSettings) -> Bool {
        if let engine {
            if engine.isRunning {
                ensureBuffers(style: style, eq: eq)
                return !cachedBuffers.isEmpty
            }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.ambient, options: [.mixWithOthers])
                try? session.setPreferredIOBufferDuration(0.010)
                try session.setActive(true)
                sessionActive = true
                try engine.start()
                ensureBuffers(style: style, eq: eq)
                return !cachedBuffers.isEmpty
            } catch {
                return false
            }
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.ambient, options: [.mixWithOthers])
            try? session.setPreferredIOBufferDuration(0.010)
            try session.setActive(true)
            sessionActive = true
            let sampleRate = session.sampleRate >= 8_000 ? session.sampleRate : 44_100
            guard let pcmFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
                return false
            }
            let engine = AVAudioEngine()
            var nodes: [AVAudioPlayerNode] = []
            nodes.reserveCapacity(Self.voiceCount)
            for _ in 0..<Self.voiceCount {
                let node = AVAudioPlayerNode()
                engine.attach(node)
                engine.connect(node, to: engine.mainMixerNode, format: pcmFormat)
                nodes.append(node)
            }
            engine.mainMixerNode.outputVolume = 1.0
            engine.prepare()
            try engine.start()
            self.engine = engine
            self.players = nodes
            self.voiceIndex = 0
            self.format = pcmFormat
            self.cachedStyle = nil
            self.cachedEQ = nil
            self.cachedBuffers = [:]
            ensureBuffers(style: style, eq: eq)
            return !cachedBuffers.isEmpty
        } catch {
            return false
        }
    }

    private func ensureBuffers(style: KeySoundStyle, eq: KeySoundEQSettings) {
        guard let format else { return }
        if cachedStyle == style, cachedEQ == eq, cachedBuffers.count == KeySoundRole.allCases.count {
            return
        }
        var next: [KeySoundRole: [AVAudioPCMBuffer]] = [:]
        for role in KeySoundRole.allCases {
            let urls = KeySoundCatalog.sampleURLs(style: style, role: role)
            let buffers = urls.compactMap { Self.loadPCMBuffer(from: $0, targetFormat: format, eq: eq) }
            if !buffers.isEmpty {
                next[role] = buffers
            }
        }
        cachedStyle = style
        cachedEQ = eq
        cachedBuffers = next
        lastCharacterVariant = -1
    }

    private static func loadPCMBuffer(
        from url: URL,
        targetFormat: AVAudioFormat,
        eq: KeySoundEQSettings
    ) -> AVAudioPCMBuffer? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let srcFormat = file.processingFormat
        let srcFrames = AVAudioFrameCount(file.length)
        guard srcFrames > 0,
              let srcBuffer = AVAudioPCMBuffer(pcmFormat: srcFormat, frameCapacity: srcFrames) else {
            return nil
        }
        do {
            try file.read(into: srcBuffer)
        } catch {
            return nil
        }
        let converted: AVAudioPCMBuffer
        if abs(srcFormat.sampleRate - targetFormat.sampleRate) < 1.0,
           srcFormat.channelCount == targetFormat.channelCount,
           srcFormat.commonFormat == targetFormat.commonFormat {
            converted = srcBuffer
        } else {
            guard let converter = AVAudioConverter(from: srcFormat, to: targetFormat) else { return nil }
            let ratio = targetFormat.sampleRate / srcFormat.sampleRate
            let dstCapacity = AVAudioFrameCount(ceil(Double(srcBuffer.frameLength) * ratio)) + 32
            guard let dstBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: dstCapacity) else {
                return nil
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
            guard status != .error, convError == nil, dstBuffer.frameLength > 0 else { return nil }
            converted = dstBuffer
        }

        guard let channel = converted.floatChannelData?[0] else { return nil }
        let raw = Array(UnsafeBufferPointer(start: channel, count: Int(converted.frameLength)))
        let processed = KeySoundDSP.process(raw, sampleRate: targetFormat.sampleRate, eq: eq)
        let outFrames = AVAudioFrameCount(processed.count)
        guard outFrames > 0,
              let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outFrames),
              let outChannel = outBuffer.floatChannelData?[0] else {
            return nil
        }
        outBuffer.frameLength = outFrames
        processed.withUnsafeBufferPointer { ptr in
            if let base = ptr.baseAddress {
                outChannel.update(from: base, count: processed.count)
            }
        }
        return outBuffer
    }
}

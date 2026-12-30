import AVFoundation
import Contacts
import SwiftUI
import ShuiShuiLogic

struct SettingsView: View {
    @ObservedObject var vm: AppViewModel
    @StateObject private var lexiconManager = OfflineLexiconPackManager()
    @State private var showResetConfirm = false
    @State private var confirmCloud = false
    @State private var confirmPredictions = false
    @AppStorage(PreferencesStore.predictionKey, store: ShuiShuiAppGroup.sharedDefaults())
    private var predictions: PredictionMode = .local

    private var feedbackAccentColor: Color {
        let c = RGBAColor(hex: vm.accentColorHex ?? KeyboardThemeTokens.defaultAccentHex)
        return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: 1)
    }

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
            inputModeSection
            appearanceSection
            layoutSection
            correctionSection
            feedbackSection
            localDataSection
        }
    }

    private var inputModeSection: some View {
        Section {
            Picker("中文候选", selection: Binding(
                get: { vm.candidateMode == .onDevice ? .local : vm.candidateMode },
                set: { mode in
                    if mode == .online { confirmCloud = true }
                    else { vm.candidateMode = mode }
                }
            )) {
                Text("本地").tag(CandidateMode.local)
                Text("联网拼音").tag(CandidateMode.online)
            }
            .alert("开启联网拼音候选？", isPresented: $confirmCloud) {
                Button("取消", role: .cancel) {}
                Button("同意并开启") { vm.candidateMode = .online }
            } message: {
                Text("全拼和九宫格会在输入停顿时将未上屏的拼音发送给百度，可能包含姓名等敏感信息。输入私密内容前请切回本地模式。")
            }
            Picker("选词后联想", selection: Binding(
                get: { predictions == .onDevice ? .local : predictions },
                set: { mode in
                    if mode == .online { confirmPredictions = true }
                    else { predictions = mode }
                }
            )) {
                Text("关闭").tag(PredictionMode.off)
                Text("本地").tag(PredictionMode.local)
                Text("联网").tag(PredictionMode.online)
            }
            .alert("开启联网联想？", isPresented: $confirmPredictions) {
                Button("取消", role: .cancel) {}
                Button("同意并开启") { predictions = .online }
            } message: {
                Text("拼音或五笔选词后，会把刚选中的汉字（最多 8 字）发给百度搜索建议，可能包含姓名等敏感信息。点选联想词后也会继续查询。")
            }
            Toggle("中英文混输", isOn: $vm.mixedEnglishInput)
        } header: {
            Text("输入模式")
        } footer: {
            if vm.candidateMode == .online || predictions == .online {
                Text("联网拼音向百度发送当前拼音，联网联想向百度发送刚选中的中文词。请在系统键盘设置中允许完全访问。未授权或断网时使用本地词库。")
            } else {
                Text("当前两项都在本机处理，无需完全访问。")
            }
        }
    }

    private var appearanceSection: some View {
        Section("外观与方案") {
            KeyboardStylePickerRow(selectedStyle: $vm.visualStyle, seamlessGlass: $vm.seamlessGlass) {
                vm.savePreferences()
            }
            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
            .listRowBackground(Color.clear)

            AccentColorPickerRow(accentColorHex: $vm.accentColorHex)

            Picker("切换动画", selection: $vm.panelTransitionStyle) {
                ForEach(PanelTransitionStyle.allCases, id: \.self) { style in
                    Text(style.displayName).tag(style)
                }
            }

            Picker("默认方案", selection: $vm.defaultMode) {
                ForEach(vm.enabledModesOrdered, id: \.self) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
        }
    }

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

    private var layoutSection: some View {
        Section("布局与手势") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("键盘高度")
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
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .opacity(isDefaultKeyboardHeight ? 0.55 : 1.0)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("候选词大小")
                    Spacer()
                    Text("\(Int(vm.candidateFontSize.rounded())) pt")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: $vm.candidateFontSize,
                    in: PreferencesStore.minCandidateFontSize...PreferencesStore.maxCandidateFontSize,
                    step: PreferencesStore.candidateFontSizeStep
                )
            }
            Toggle("Emoji 候选", isOn: $vm.enableEmojiCandidates)
            Toggle("繁体中文输出", isOn: $vm.traditionalChinese)
            Toggle("全键盘上划输入符号", isOn: $vm.enableFlickPunctuation)
            Toggle("长按空格移动光标", isOn: $vm.enableSpaceTrackpad)
            Toggle("英文双击空格句号", isOn: $vm.doubleSpacePeriod)
        }
    }

    private var correctionSection: some View {
        Section {
            Toggle("九宫格热区与纠错", isOn: $vm.enableT9TouchCorrection)
            Picker("全拼自动纠错", selection: $vm.pinyinCorrectionStrength) {
                ForEach(CorrectionStrength.allCases, id: \.self) { level in
                    Text(level.title).tag(level)
                }
            }
            Picker("英文自动纠错", selection: $vm.englishCorrectionStrength) {
                ForEach(CorrectionStrength.allCases, id: \.self) { level in
                    Text(level.title).tag(level)
                }
            }
        } header: {
            Text("本地纠错")
        } footer: {
            Text("标准会参考按键落点。误改较多时选保守，经常按到邻键时可试增强。全拼按空格选首词，英文更正后立即退格可撤销。")
        }
    }

    private var feedbackSection: some View {
        Section("反馈") {
            SoundFeedbackControl(
                isEnabled: $vm.enableKeySound,
                volume: $vm.keySoundVolume,
                accentColor: feedbackAccentColor
            )
            HapticFeedbackControl(
                isEnabled: $vm.enableHaptics,
                strength: $vm.hapticStrength,
                accentColor: feedbackAccentColor
            )
        }
    }

    private var localDataSection: some View {
        Section("本地数据") {
            NavigationLink {
                OfflineLexiconManagerView(manager: lexiconManager)
            } label: {
                HStack {
                    Text("离线词库")
                    Spacer()
                    Text(lexiconSummaryLabel)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            NavigationLink("剪贴板与设备同步") { HistoryView { PairingScanner() } }
            NavigationLink {
                PinnedCandidatesManagerView(vm: vm)
            } label: {
                HStack {
                    Text("固定词频")
                    Spacer()
                    if !vm.pinnedCandidates.isEmpty {
                        Text("\(vm.pinnedCandidates.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            NavigationLink {
                ContactLexiconManagerView(vm: vm)
            } label: {
                HStack {
                    Text("联系人词库")
                    Spacer()
                    if !vm.contactLexiconEntries.isEmpty {
                        Text("\(vm.contactLexiconEntries.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            Button("重置自造词库", role: .destructive) {
                showResetConfirm = true
            }
            .disabled(vm.dictionaryStatus == .preparing)
        }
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
                        Text("精简词库")
                            .foregroundStyle(.primary)
                        Text("内置 · 9 MB")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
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
                        Text("完整词库")
                            .foregroundStyle(.primary)
                        Text(manager.isFullPackInstalled ? "已下载 · \(installedMBText)" : "约 18 MB 下载")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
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
            .onChange(of: vm.enableSpaceTrackpad) { _, _ in vm.savePreferences() }
        return primary
            .onChange(of: vm.enableEmojiCandidates) { _, _ in vm.savePreferences() }
            .onChange(of: vm.traditionalChinese) { _, _ in vm.savePreferences() }
            .onChange(of: vm.pinyinCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.englishCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableT9TouchCorrection) { _, _ in vm.savePreferences() }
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
                    Label("默认本地输入，不发起网络请求", systemImage: "wifi.slash")
                    Label("词库、联系人姓名与短语仅存本机", systemImage: "internaldrive")
                    Label("剪贴板同步需要单独开启", systemImage: "hand.raised")
                    Text("打开自动收录后，主应用在前台时会尝试读写剪贴板；键盘扩展仅在打开剪贴板面板时访问本机记录，不在后台发起同步。文字、验证码、链接与图片可通过主应用的加密直连与可选 iCloud 同步。敏感内容可能保留在其他设备或云端。本机删除不影响其他副本。")
                    Text("默认关闭自动收录。关闭后，仍可在剪贴板面板手动收录到本机。")
                }

                Section("可选联网功能") {
                    Text("联网拼音候选仅发送当前全拼或九宫格推算的拼音。联网联想会将刚选中的中文词（1 至 8 字，含点选的联想词）发送给百度搜索建议，用于补全后续文字。")
                    Text("两项均需单独开启并允许完全访问。请求通过 HTTPS 传输，百度可收到查询内容和 IP 地址。请求不附带周围文档内容、剪贴板、短语库或用户词库。")
                    Text("如需完全离线，请关闭剪贴板同步，并将中文候选和选词后联想都设为本地，也可以关闭联想。")
                }

                Section {
                    DisclosureGroup("关于「允许完全访问」") {
                        Text("联网查询和写入共享容器需要完全访问。单独授予该权限不会开启联网功能。不授权也能离线打字。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("隐私")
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
        HStack(spacing: 10) {
            Text("主题色")
            Spacer(minLength: 8)
            HStack(spacing: 10) {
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

                ColorPicker("自定义主题色", selection: colorBinding, supportsOpacity: false)
                    .labelsHidden()
            }
        }
    }
}

private struct SoundFeedbackControl: View {
    @Binding var isEnabled: Bool
    @Binding var volume: Double
    let accentColor: Color

    private var currentStep: Int {
        guard isEnabled else { return 0 }
        return max(1, min(10, Int((volume * 10.0).rounded())))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("声音", isOn: Binding(
                get: { isEnabled },
                set: { newValue in
                    isEnabled = newValue
                    if newValue {
                        SettingsFeedbackPreview.shared.playClick(volume: volume)
                    }
                }
            ))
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
                    SettingsFeedbackPreview.shared.playClick(volume: newVolume)
                }
            }

            HStack {
                Image(systemName: "speaker")
                Spacer()
                Image(systemName: "speaker.wave.3")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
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
            Toggle("触感强度", isOn: Binding(
                get: { isEnabled },
                set: { newValue in
                    isEnabled = newValue
                    if newValue {
                        SettingsFeedbackPreview.shared.playHaptic(strength: strength)
                    }
                }
            ))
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
private final class SettingsFeedbackPreview {
    static let shared = SettingsFeedbackPreview()

    private let rigidImpact = UIImpactFeedbackGenerator(style: .rigid)

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var clickBuffer: AVAudioPCMBuffer?

    private init() {
        rigidImpact.prepare()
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

    func playClick(volume: Double) {
        guard volume > 0.001 else { return }
        guard ensureAudioReady(), let player, let clickBuffer else {
            UIDevice.current.playInputClick()
            return
        }
        let clamped = min(1.0, max(0.05, volume))
        player.volume = Float(pow(clamped, 1.35))
        player.scheduleBuffer(clickBuffer, at: nil, options: .interrupts, completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
    }

    private func ensureAudioReady() -> Bool {
        if let engine {
            if engine.isRunning { return true }
            do {
                try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
                try AVAudioSession.sharedInstance().setActive(true)
                try engine.start()
                return true
            } catch {
                return false
            }
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let sampleRate: Double = 44_100
            guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else { return false }
            let engine = AVAudioEngine()
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)

            let frameCount = AVAudioFrameCount(Int(sampleRate * 0.012))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
                  let channel = buffer.floatChannelData?[0] else { return false }
            buffer.frameLength = frameCount
            var phase: Double = 0
            var lcg: UInt64 = 0x5DEECE66D
            var prevNoise: Double = 0
            let total = Double(frameCount)
            for i in 0..<Int(frameCount) {
                let t = Double(i) / total
                let env = min(1.0, Double(i) / 14.0) * exp(-t * 6.8)
                let freq = 1950.0 + (780.0 - 1950.0) * min(1.0, t * 2.2)
                phase += 2.0 * .pi * freq / sampleRate
                lcg = lcg &* 6364136223846793005 &+ 1442695040888963407
                let white = (Double(lcg >> 33) / Double(UInt32.max >> 1)) - 1.0
                let noise = (white - prevNoise * 0.45) * exp(-t * 11.0)
                prevNoise = white
                channel[i] = Float(max(-1.0, min(1.0, (sin(phase) * 0.66 + noise * 0.34) * env * 0.72)))
            }

            engine.prepare()
            try engine.start()
            self.engine = engine
            self.player = node
            self.clickBuffer = buffer
            return true
        } catch {
            return false
        }
    }
}

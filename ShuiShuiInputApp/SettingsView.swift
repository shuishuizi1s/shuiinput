import SwiftUI
import ShuiShuiLogic

struct SettingsView: View {
    @ObservedObject var vm: AppViewModel
    @State private var showResetConfirm = false
    @State private var confirmCloud = false
    @State private var confirmPredictions = false
    @AppStorage(PreferencesStore.predictionKey, store: ShuiShuiAppGroup.sharedDefaults())
    private var predictions: PredictionMode = .local

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("中文候选", selection: Binding(
                        get: { vm.candidateMode },
                        set: { mode in
                            if mode == .online { confirmCloud = true }
                            else { vm.candidateMode = mode }
                        }
                    )) {
                        Text("本地").tag(CandidateMode.local)
                        Text("端侧 AI").tag(CandidateMode.onDevice)
                        Text("联网拼音").tag(CandidateMode.online)
                    }
                    .alert("开启联网拼音候选？", isPresented: $confirmCloud) {
                        Button("取消", role: .cancel) {}
                        Button("同意并开启") { vm.candidateMode = .online }
                    } message: {
                        Text("全拼和九宫格会在输入停顿时将未上屏的拼音发送给百度，可能包含姓名等敏感信息。输入私密内容前请切回本地模式。")
                    }
                    Picker("选词后联想", selection: Binding(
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
                    }
                    .alert("开启联网联想？", isPresented: $confirmPredictions) {
                        Button("取消", role: .cancel) {}
                        Button("同意并开启") { predictions = .online }
                    } message: {
                        Text("拼音或五笔选词后，会把刚选中的汉字（最多 8 字）发给百度搜索建议，可能包含姓名等敏感信息。点选联想词后也会继续查询。")
                    }
                } header: {
                    Text("输入模式")
                } footer: {
                    Text("端侧 AI 在设备上根据最近两个汉字调整候选顺序、预测下一个字。内存紧张时自动使用本地词库。")
                    if vm.candidateMode == .online || predictions == .online {
                        Text("联网拼音向百度发送当前拼音，联网联想向百度发送刚选中的中文词。请在系统键盘设置中允许完全访问。未授权或断网时使用本地词库。")
                    } else {
                        Text("当前两项都在本机处理，无需完全访问。")
                    }
                }

                Section("外观与方案") {
                    KeyboardStylePickerRow(selectedStyle: $vm.visualStyle) {
                        vm.savePreferences()
                    }
                    .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                    .listRowBackground(Color.clear)

                    Picker("默认方案", selection: $vm.defaultMode) {
                        ForEach(vm.enabledModesOrdered, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                }

                Section("布局与手势") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("键盘高度")
                            Spacer()
                            Text("\(Int(vm.keyboardHeight.rounded())) pt")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(
                            value: $vm.keyboardHeight,
                            in: PreferencesStore.minKeyboardHeight...PreferencesStore.maxKeyboardHeight,
                            step: PreferencesStore.keyboardHeightStep
                        )
                    }
                    Toggle("英文双击空格句号", isOn: $vm.doubleSpacePeriod)
                }

                Section {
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

                Section("反馈") {
                    Toggle("触感反馈", isOn: $vm.enableHaptics)
                    Toggle("按键音", isOn: $vm.enableKeySound)
                }

                Section("本地数据") {
                    NavigationLink("剪贴板与设备同步") { HistoryView { PairingScanner() } }
                    Button("重置自造词库", role: .destructive) {
                        showResetConfirm = true
                    }
                    .disabled(vm.dictionaryStatus == .preparing)
                }
            }
            .navigationTitle("设置")
            .onChange(of: vm.defaultMode) { _, _ in vm.savePreferences() }
            .onChange(of: vm.visualStyle) { _, _ in vm.savePreferences() }
            .onChange(of: vm.showNumberRow) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableFlickPunctuation) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableHaptics) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableKeySound) { _, _ in vm.savePreferences() }
            .onChange(of: vm.enableSpaceTrackpad) { _, _ in vm.savePreferences() }
            .onChange(of: vm.pinyinCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.englishCorrectionStrength) { _, _ in vm.savePreferences() }
            .onChange(of: vm.doubleSpacePeriod) { _, _ in vm.savePreferences() }
            .onChange(of: vm.keyboardHeight) { _, _ in vm.savePreferences() }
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
                    Label("词库与短语仅存本机", systemImage: "internaldrive")
                    Label("剪贴板同步需要单独开启", systemImage: "hand.raised")
                    Text("打开自动收录后，主应用在前台、键盘显示时会尝试读写剪贴板。文字、验证码、链接与图片可通过加密直连与可选 iCloud 同步。敏感内容可能保留在其他设备或云端。本机删除不影响其他副本。")
                    Text("默认关闭自动收录。关闭后，仍可在剪贴板面板手动收录到本机。")
                }

                Section("端侧 AI") {
                    Text("Core ML 模型随键盘安装。中文候选只在本机使用光标前最多两个汉字，选词后联想根据刚选中的词预测。模型不保存上下文，也不会用输入记录继续训练。两项设置互相独立。")
                }

                Section("可选联网功能") {
                    Text("联网拼音候选仅发送当前全拼或九宫格推算的拼音。联网联想会将刚选中的中文词（1 至 8 字，含点选的联想词）发送给百度搜索建议，用于补全后续文字。")
                    Text("两项均需单独开启并允许完全访问。请求通过 HTTPS 传输，百度可收到查询内容和 IP 地址。请求不附带周围文档内容、剪贴板、短语库或用户词库。")
                    Text("如需完全离线，请关闭剪贴板同步，并将中文候选和选词后联想都设为本地或端侧 AI，也可以关闭联想。")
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

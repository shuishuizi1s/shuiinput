import SwiftUI

@MainActor public struct HistoryView: View {
  @ObservedObject private var hub = ClipboardHub.shared
  @Environment(\.colorScheme) private var colorScheme
  @State private var filter = "全部"
  @State private var search = ""
  @State private var settings = false
  @State private var clear = false
  @State private var selected: Clip?
  private let scanner: AnyView?
  public init() { scanner = nil }
  #if os(iOS)
    // The host supplies the camera view. The keyboard never links the scanner.
    public init<Scanner: View>(@ViewBuilder scanner: () -> Scanner) {
      self.scanner = AnyView(scanner())
    }
  #endif
  private var filtered: [Clip] {
    hub.items.filter { row in
      (search.isEmpty || row.label.localizedCaseInsensitiveContains(search))
        && (filter == "全部" || filter == "置顶" && row.pinned || filter == "图片" && row.image
          || filter == "文字" && !row.image && !row.isLink || filter == "链接" && row.isLink)
    }
  }
  public var body: some View {
    #if os(macOS)
      macBody
    #else
      iosBody
    #endif
  }

  #if os(macOS)
    private var macTokens: KeyboardThemeTokens {
      KeyboardThemeTokens.tokens(style: .seamlessGrid, isDark: colorScheme == .dark)
    }

    private var macLine: Color {
      let c = macTokens.hairlineDivider
      return Color(red: c.r, green: c.g, blue: c.b).opacity(colorScheme == .dark ? 0.16 : 0.13)
    }

    private var macTray: Color {
      let c = macTokens.keyboardBackground
      return Color(red: c.r, green: c.g, blue: c.b).opacity(colorScheme == .dark ? 0.14 : 0.18)
    }

    private var macAccent: Color {
      let c = macTokens.accentBackground
      return Color(red: c.r, green: c.g, blue: c.b)
    }

    private var macBody: some View {
      ZStack {
        MacGlassBackdrop().ignoresSafeArea()
        VStack(spacing: 0) {
          // Top status & settings strip
          HStack(spacing: 8) {
            Circle()
              .fill(hub.enabled ? macAccent : Color.secondary.opacity(0.5))
              .frame(width: 7, height: 7)
            Text(hub.enabled ? hub.localStatus : "自动收录已关闭")
              .font(.callout.weight(.medium))
            Spacer()
            Button("同步设置") {
              NotificationCenter.default.post(name: MacIPC.localOpenSettingsClipboard, object: nil)
            }
              .buttonStyle(.borderless)
              .font(.callout)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(macTray)

          Rectangle().fill(macLine).frame(height: 1)

          // Seamless edge-to-edge 5-column filter grid
          let filters = ["全部", "置顶", "文字", "链接", "图片"]
          HStack(spacing: 0) {
            ForEach(Array(filters.enumerated()), id: \.element) { idx, item in
              let active = filter == item
              Button {
                filter = item
              } label: {
                Text(item)
                  .font(.callout.weight(active ? .semibold : .regular))
                  .frame(maxWidth: .infinity, minHeight: 30)
                  .background(active ? macAccent.opacity(0.90) : macTray.opacity(0.65))
                  .foregroundStyle(active ? Color.white : Color.primary)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              if idx < filters.count - 1 {
                Rectangle().fill(macLine).frame(width: 1, height: 30)
              }
            }
          }

          Rectangle().fill(macLine).frame(height: 1)

          // Flush hairline search strip
          HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索剪贴板", text: $search).textFieldStyle(.plain)
            if !search.isEmpty {
              Button {
                search = ""
              } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
              }.buttonStyle(.plain)
            }
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 9)
          .background(macTray.opacity(0.35))

          Rectangle().fill(macLine).frame(height: 1)

          // Seamless hairline list
          List(filtered) { row in
            HStack(spacing: 12) {
              Button {
                selected = row
              } label: {
                HStack(spacing: 12) {
                  thumb(row, size: 38)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(row.label.prefix(200)).lineLimit(2).multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                      if row.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                      Text(row.date, format: .dateTime.month().day().hour().minute())
                    }.font(.caption).foregroundStyle(.secondary)
                  }
                  Spacer(minLength: 0)
                }.contentShape(Rectangle())
              }.buttonStyle(.plain)
              Button {
                hub.copy(row)
              } label: {
                Image(systemName: "doc.on.doc").frame(width: 28, height: 28)
              }.buttonStyle(.borderless).accessibilityLabel("复制")
              Menu {
                Button(row.pinned ? "取消置顶" : "置顶") { hub.togglePin(row) }
                if row.image { Button("复制预览图") { hub.copyPreview(row) } }
                Button("仅从本机删除", role: .destructive) { hub.remove(row) }
              } label: {
                Image(systemName: "ellipsis.circle")
              }.menuStyle(.borderlessButton).fixedSize()
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.clear)
            .listRowSeparatorTint(macLine)
          }
          .listStyle(.plain)
          .scrollContentBackground(.hidden)
          .overlay {
            if filtered.isEmpty {
              ContentUnavailableView(
                search.isEmpty ? "暂无记录" : "没有匹配内容", systemImage: "clipboard",
                description: Text(hub.enabled ? "复制文字、链接或图片后，在这里查看。" : "打开同步设置，或手动收录一次。"))
            }
          }

          Rectangle().fill(macLine).frame(height: 1)

          // Bottom tray bar
          HStack(spacing: 10) {
            Text(hub.message.isEmpty ? "\(hub.items.count) 条记录" : hub.message)
              .font(.caption)
              .foregroundStyle(.secondary)
            Spacer()
            Button("收录一次") { hub.capture(manual: true) }
            Button(role: .destructive) {
              clear = true
            } label: {
              Image(systemName: "trash")
            }
            .accessibilityLabel("清空本机普通历史").disabled(hub.items.isEmpty)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 9)
          .background(macTray)
        }
      }
      .sheet(isPresented: $settings) { SyncPreferences(hub: hub, scanner: scanner) }
      .sheet(item: $selected) { row in
        VStack(spacing: 18) {
          if row.image {
            thumb(row, size: 220)
            Text("预览图 · " + row.label).font(.caption)
          } else {
            ScrollView {
              Text(row.label).textSelection(.enabled).frame(
                maxWidth: .infinity, alignment: .leading)
            }
          }
          HStack {
            Button("关闭") { selected = nil }
            Button(row.image ? "复制原图" : "复制") {
              hub.copy(row)
              selected = nil
            }.buttonStyle(.borderedProminent)
          }
        }.padding(24).frame(minWidth: 290, minHeight: 300)
      }
      .alert("清空本机普通历史？", isPresented: $clear) {
        Button("取消", role: .cancel) {}
        Button("清空", role: .destructive) { hub.clear() }
      } message: {
        Text("置顶、其他设备及 iCloud 中的记录将保留。")
      }
    }
  #endif

  private var iosBody: some View {
    NavigationStack {
      VStack(spacing: 12) {
        HStack {
          Image(systemName: hub.enabled ? "arrow.triangle.2.circlepath" : "pause.circle")
            .foregroundStyle(hub.enabled ? .teal : .secondary)
          Text(hub.enabled ? hub.localStatus : "自动收录已关闭")
          Spacer()
          Button("同步设置") { settings = true }
        }.font(.callout)
        Picker("筛选", selection: $filter) {
          ForEach(["全部", "置顶", "文字", "链接", "图片"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented).labelsHidden()
        HStack {
          Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
          TextField("搜索剪贴板", text: $search).textFieldStyle(.plain)
          if !search.isEmpty {
            Button {
              search = ""
            } label: {
              Image(systemName: "xmark.circle.fill")
            }.buttonStyle(.plain)
          }
        }.padding(9).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        List(filtered) { row in
          HStack(spacing: 12) {
            Button {
              selected = row
            } label: {
              HStack(spacing: 12) {
                thumb(row, size: 40)
                VStack(alignment: .leading, spacing: 5) {
                  Text(row.label.prefix(200)).lineLimit(2).multilineTextAlignment(.leading)
                  HStack {
                    if row.pinned { Image(systemName: "pin.fill").foregroundStyle(.orange) }
                    Text(row.date, format: .dateTime.month().day().hour().minute())
                  }.font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
              }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button {
              hub.copy(row)
            } label: {
              Image(systemName: "doc.on.doc").frame(width: 28, height: 30)
            }.buttonStyle(.borderless).accessibilityLabel("复制")
            Menu {
              Button(row.pinned ? "取消置顶" : "置顶") { hub.togglePin(row) }
              if row.image { Button("复制预览图") { hub.copyPreview(row) } }
              Button("仅从本机删除", role: .destructive) { hub.remove(row) }
            } label: {
              Image(systemName: "ellipsis.circle")
            }.menuStyle(.borderlessButton).fixedSize()
          }.padding(.vertical, 5)
        }.listStyle(.plain)
          .overlay {
            if filtered.isEmpty {
              ContentUnavailableView(
                search.isEmpty ? "暂无记录" : "没有匹配内容", systemImage: "clipboard",
                description: Text(hub.enabled ? "复制文字、链接或图片后，在这里查看。" : "打开同步设置，或手动收录一次。"))
            }
          }
        HStack {
          Text(hub.message.isEmpty ? "\(hub.items.count) 条记录" : hub.message).font(.caption)
            .foregroundStyle(.secondary)
          Spacer()
          Button("收录一次") { hub.capture(manual: true) }
          Button(role: .destructive) {
            clear = true
          } label: {
            Image(systemName: "trash")
          }
          .accessibilityLabel("清空本机普通历史").disabled(hub.items.isEmpty)
        }
      }
      .padding()
      .navigationTitle("剪贴板")
      .sheet(isPresented: $settings) { SyncPreferences(hub: hub, scanner: scanner) }
      .sheet(item: $selected) { row in
        VStack(spacing: 18) {
          if row.image {
            thumb(row, size: 220)
            Text("预览图 · " + row.label).font(.caption)
          } else {
            ScrollView {
              Text(row.label).textSelection(.enabled).frame(
                maxWidth: .infinity, alignment: .leading)
            }
          }
          HStack {
            Button("关闭") { selected = nil }
            Button(row.image ? "复制原图" : "复制") {
              hub.copy(row)
              selected = nil
            }.buttonStyle(.borderedProminent)
          }
        }.padding(24).frame(minWidth: 290, minHeight: 300)
      }
      .alert("清空本机普通历史？", isPresented: $clear) {
        Button("取消", role: .cancel) {}
        Button("清空", role: .destructive) { hub.clear() }
      } message: {
        Text("置顶、其他设备及 iCloud 中的记录将保留。")
      }
    }
  }
  @ViewBuilder private func thumb(_ row: Clip, size: CGFloat) -> some View {
    if row.image, let data = hub.thumbnail(row.id) {
      #if os(macOS)
        if let image = NSImage(data: data) {
          Image(nsImage: image).resizable().scaledToFit().frame(width: size, height: size)
        }
      #else
        if let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFit().frame(width: size, height: size)
        }
      #endif
    } else {
      Image(systemName: row.isLink ? "link" : row.image ? "photo" : "text.alignleft")
        .foregroundStyle(.teal).frame(width: size, height: size).background(
          .teal.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
    }
  }
}

private struct SyncPreferences: View {
  @ObservedObject var hub: ClipboardHub
  let scanner: AnyView?
  @State private var showScanner = false
  @Environment(\.dismiss) private var dismiss
  @State private var code = ""
  @State private var showKey = false
  @State private var disconnect = false
  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("同步设置").font(.headline)
        Spacer()
        Button("完成") { dismiss() }
      }.padding()
      Form {
        Section {
          Toggle("自动收录与双向同步", isOn: Binding(get: { hub.enabled }, set: hub.setActive))
          Text("开启后会收录文字、链接、验证码和图片，并将新内容写入对方剪贴板。敏感内容可能被保留。请仅在自己的设备间开启。").font(.caption)
            .foregroundStyle(.secondary)
          #if os(iOS)
            Text("键盘需要允许完全访问。主应用回到前台、键盘弹出时尝试读取，系统可能询问是否允许粘贴。").font(.caption)
          #endif
        }
        Section("局域网直连") {
          LabeledContent("连接状态", value: hub.enabled ? hub.localStatus : "已暂停")
          #if os(macOS)
            if !hub.paired {
              Button("生成配对码") {
                code = hub.newPair() ?? ""
                showKey = !code.isEmpty
              }
            } else {
              Button(showKey ? "隐藏配对码" : "查看配对码") {
                if showKey {
                  showKey = false
                  code = ""
                } else if let key = PairingKey.get() {
                  code = PairingKey.format(key)
                  showKey = true
                }
              }
            }
            if showKey && !code.isEmpty { PairingCodeView(code: code, hub: hub) }
            Text("请用 iPhone 睡睡的「扫码配对」扫描二维码，或输入配对码。两者都是直连密钥，请勿转发。").font(.caption)
          #else
            if !hub.paired {
              if scanner != nil {
                Button {
                  showScanner = true
                } label: {
                  Label("扫码配对", systemImage: "qrcode.viewfinder")
                }
              }
              SecureField("Mac 上的配对码", text: $code).autocorrectionDisabled()
              Button("配对 Mac") { if hub.pair(code) { code = "" } }.disabled(code.isEmpty)
              Text("在 Mac 睡睡剪贴板的同步设置中，生成或查看配对码，再点「二维码」。请只扫描自己 Mac 上的二维码。").font(.caption)
            }
          #endif
          if hub.paired { Button("移除直连配对", role: .destructive) { disconnect = true } }
        }
        Section("iCloud 私有历史") {
          Toggle("使用 iCloud 同步", isOn: Binding(get: { hub.cloudEnabled }, set: hub.setCloud))
            .disabled(!hub.hasCloud)
          Text(hub.cloudStatus).font(.caption)
          if hub.cloudEnabled && hub.enabled { Button("立即同步") { hub.sync() } }
          Text("使用同一 Apple 账户。开启后，自动收录的历史也会上传至 iCloud。删除本机记录不会清除云端副本。").font(.caption)
        }
        Section("本机存储") {
          Picker("普通历史上限", selection: Binding(get: { hub.capacity }, set: hub.setCapacity)) {
            ForEach([30, 100, 200, 500, 1000], id: \.self) { Text("\($0) 条").tag($0) }
          }
          Text("超过上限时移除本机最早的普通记录，置顶记录保留。").font(.caption)
        }
        if !hub.message.isEmpty { Text(hub.message).font(.caption) }
      }.formStyle(.grouped)
    }
    #if os(macOS)
      .frame(width: 450, height: 580)
    #endif
    #if os(iOS)
      .sheet(isPresented: $showScanner) { scanner }
      .onChange(of: hub.paired) { _, paired in
        if paired {
          showScanner = false
          code = ""
        }
      }
    #endif
    .alert("移除直连配对？", isPresented: $disconnect) {
      Button("取消", role: .cancel) {}
      Button("移除", role: .destructive) {
        hub.forget()
        code = ""
        showKey = false
      }
    } message: {
      Text("不会删除历史。iCloud 同步由独立开关控制。")
    }
  }
}

#if os(macOS)
  private struct PairingCodeView: View {
    let code: String
    @ObservedObject var hub: ClipboardHub
    @State private var showQR = false
    @State private var copied: Bool?

    var body: some View {
      VStack(alignment: .leading, spacing: 9) {
        Text(code).font(.system(.body, design: .monospaced))
          .lineLimit(1).minimumScaleFactor(0.8).textSelection(.disabled).privacySensitive()
        HStack(spacing: 10) {
          Button {
            copied = hub.copyPairingCode(code)
          } label: {
            Label(
              copied == nil ? "复制" : copied == true ? "已复制" : "复制失败",
              systemImage: copied == true ? "checkmark" : "doc.on.doc")
          }
          .help("复制配对码到系统剪贴板")
          .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = nil
          }
          Button {
            showQR = true
          } label: {
            Label("二维码", systemImage: "qrcode")
          }
          .popover(isPresented: $showQR) {
            VStack(spacing: 12) {
              Text("扫码配对").font(.headline)
              if let qr = PairingKey.qrImage(code) {
                Image(decorative: qr, scale: 1).interpolation(.none)
                  .padding(24).background(.white, in: RoundedRectangle(cornerRadius: 12))
                  .privacySensitive()
                Text("在 iPhone 睡睡中打开「剪贴板」\n进入「同步设置」并点「扫码配对」")
                  .multilineTextAlignment(.center).foregroundStyle(.secondary)
              } else {
                Text("无法生成二维码，请直接输入配对码。")
              }
              Button("完成") { showQR = false }
            }.padding(18)
          }
        }
      }
    }
  }

  private struct MacGlassBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
      let blur = NSVisualEffectView()
      blur.material = .hudWindow
      blur.blendingMode = .behindWindow
      blur.state = .active
      if #available(macOS 26.0, *) {
        let glass = NSGlassEffectView()
        glass.style = .clear
        glass.cornerRadius = 0
        glass.tintColor = nil
        glass.autoresizingMask = [.width, .height]
        blur.addSubview(glass)
      }
      return blur
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
  }
#endif

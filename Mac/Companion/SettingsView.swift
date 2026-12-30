import AppKit
import ShuiShuiLogic
import SwiftUI

enum MacSettingsTab: String, CaseIterable, Identifiable {
  case input
  case appearance
  case clipboard

  var id: String { rawValue }

  var title: String {
    switch self {
    case .input: return "输入"
    case .appearance: return "外观"
    case .clipboard: return "剪贴板"
    }
  }

  var symbol: String {
    switch self {
    case .input: return "keyboard"
    case .appearance: return "macwindow"
    case .clipboard: return "doc.on.clipboard"
    }
  }
}

@MainActor
final class SettingsCoordinator: ObservableObject {
  @Published var activeTab: MacSettingsTab = .input
}

@MainActor
struct MacSettingsView: View {
  @ObservedObject var coordinator: SettingsCoordinator
  @ObservedObject private var settings = MacSettingsStore.shared
  @ObservedObject private var hub = ClipboardHub.shared
  @Environment(\.colorScheme) private var colorScheme
  @Namespace private var tabNamespace

  @State private var pendingOnline: OnlineTarget?
  @State private var previewIndex = 0
  @State private var pairCode = ""
  @State private var showPairCode = false
  @State private var showQR = false
  @State private var copiedFeedback: Bool?
  @State private var confirmDisconnect = false
  @State private var syncingCloud = false

  private enum OnlineTarget {
    case candidate
    case prediction
  }

  var body: some View {
    VStack(spacing: 0) {
      topTabBar
      Divider().opacity(colorScheme == .dark ? 0.22 : 0.14)
      ZStack(alignment: .top) {
        switch coordinator.activeTab {
        case .input:
          inputTab
            .transition(.opacity)
        case .appearance:
          appearanceTab
            .transition(.opacity)
        case .clipboard:
          clipboardTab
            .transition(.opacity)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, minHeight: 400, alignment: .top)
    }
    .frame(width: 468)
    .background(Color(nsColor: .windowBackgroundColor))
    .animation(.easeOut(duration: 0.15), value: coordinator.activeTab)
    .animation(.easeOut(duration: 0.18), value: showPairCode)
    .animation(.easeOut(duration: 0.18), value: showQR)
    .animation(.easeOut(duration: 0.16), value: pendingOnline)
    .alert("移除直连配对？", isPresented: $confirmDisconnect) {
      Button("取消", role: .cancel) {}
      Button("移除", role: .destructive) {
        hub.forget()
        pairCode = ""
        showPairCode = false
        showQR = false
      }
    } message: {
      Text("不会删除历史。iCloud 同步由独立开关控制。")
    }
    .onChange(of: coordinator.activeTab) { _, _ in
      pendingOnline = nil
      showQR = false
    }
  }

  // MARK: - Top Capsule Tab Bar

  private var topTabBar: some View {
    HStack {
      Spacer(minLength: 0)
      HStack(spacing: 2) {
        ForEach(MacSettingsTab.allCases) { tab in
          let selected = coordinator.activeTab == tab
          Button {
            withAnimation(.spring(response: 0.20, dampingFraction: 0.90)) {
              coordinator.activeTab = tab
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: tab.symbol)
                .font(.system(size: 12, weight: .medium))
              Text(tab.title)
                .font(.system(size: 12.5, weight: selected ? .semibold : .regular))
            }
            .foregroundStyle(selected ? Color.primary : Color.secondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background {
              if selected {
                Capsule()
                  .fill(glassThumbFill)
                  .overlay(
                    Capsule()
                      .strokeBorder(specularStroke, lineWidth: 0.75)
                  )
                  .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.10), radius: 3, y: 1)
                  .matchedGeometryEffect(id: "topTabPill", in: tabNamespace)
              }
            }
            .contentShape(Capsule())
          }
          .buttonStyle(.plain)
        }
      }
      .padding(3)
      .background(
        Capsule()
          .fill(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06))
          .overlay(
            Capsule()
              .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06), lineWidth: 0.5)
          )
      )
      Spacer(minLength: 0)
    }
    .padding(.top, 10)
    .padding(.bottom, 12)
    .padding(.horizontal, 16)
  }

  // MARK: - Input Tab

  private var inputTab: some View {
    VStack(spacing: 11) {
      LiquidGlassCard {
        settingRow("输入方案", divider: true) {
          GlassSegmentedControl(
            options: [InputMode.pinyin26, .wubi86, .english],
            selection: $settings.mode,
            title: { modeTitle($0) }
          )
        }
        settingRow("字符宽度", divider: false) {
          GlassSegmentedControl(
            options: [false, true],
            selection: $settings.fullWidth,
            title: { $0 ? "全角" : "半角" }
          )
        }
      }

      LiquidGlassCard {
        let isWubi = settings.mode == .wubi86
        settingRow("五笔四码自动上屏", divider: true, dimmed: !isWubi) {
          Toggle("", isOn: $settings.wubiAutoCommit)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!isWubi)
        }
        settingRow("字母数字后英文标点", divider: true, dimmed: settings.fullWidth) {
          Toggle("", isOn: $settings.smartPunctuation)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(settings.fullWidth)
        }
        settingRow("中英文混输", divider: true) {
          Toggle("", isOn: $settings.mixedEnglishInput)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
        settingRow("本地纠错", divider: false) {
          Toggle("", isOn: $settings.localCorrection)
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
      }

      LiquidGlassCard {
        settingRow("中文候选", divider: true) {
          GlassSegmentedControl(
            options: [CandidateMode.local, .onDevice, .online],
            selection: Binding(
              get: { settings.candidateMode },
              set: { newValue in
                if newValue == .online && settings.candidateMode != .online {
                  pendingOnline = .candidate
                } else {
                  pendingOnline = nil
                  settings.candidateMode = newValue
                }
              }
            ),
            title: { candidateModeTitle($0) }
          )
        }
        settingRow("选词联想", divider: pendingOnline != nil) {
          GlassSegmentedControl(
            options: [PredictionMode.off, .local, .onDevice, .online],
            selection: Binding(
              get: { settings.predictionMode },
              set: { newValue in
                if newValue == .online && settings.predictionMode != .online {
                  pendingOnline = .prediction
                } else {
                  pendingOnline = nil
                  settings.predictionMode = newValue
                }
              }
            ),
            title: { predictionModeTitle($0) }
          )
        }

        if let target = pendingOnline {
          HStack(spacing: 8) {
            Text(target == .candidate ? "允许向百度发送当前拼音？" : "允许向百度发送刚选中的中文词？")
              .font(.system(size: 12))
              .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button("取消") {
              pendingOnline = nil
            }
            .buttonStyle(GlassPillButtonStyle())
            Button("允许") {
              if target == .candidate {
                settings.candidateMode = .online
              } else {
                settings.predictionMode = .online
              }
              pendingOnline = nil
            }
            .buttonStyle(GlassProminentPillButtonStyle())
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 9)
          .background(Color.accentColor.opacity(colorScheme == .dark ? 0.14 : 0.08))
          .transition(.opacity.combined(with: .move(edge: .top)))
        }
      }
    }
  }

  // MARK: - Appearance Tab

  private var appearanceTab: some View {
    VStack(spacing: 11) {
      LiquidGlassCard {
        ZStack {
          candidateLivePreview(for: settings.candidateStyle)
            .id(settings.candidateStyle)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 118)
        .animation(.easeOut(duration: 0.14), value: settings.candidateStyle)
      }

      LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
        ForEach(MacCandidateStyle.allCases) { style in
          let active = settings.candidateStyle == style
          Button {
            withAnimation(.easeOut(duration: 0.14)) {
              settings.candidateStyle = style
              previewIndex = 0
            }
          } label: {
            VStack(spacing: 8) {
              styleMiniThumbnail(style)
                .frame(height: 44)
              HStack {
                Text(style.displayName)
                  .font(.system(size: 12, weight: active ? .semibold : .regular))
                  .foregroundStyle(active ? .primary : .secondary)
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                  .font(.system(size: 13))
                  .foregroundStyle(Color.accentColor)
                  .opacity(active ? 1 : 0)
                  .scaleEffect(active ? 1 : 0.7)
              }
            }
            .padding(11)
            .background(LiquidGlassSurface(cornerRadius: 14, highlighted: active))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
          }
          .buttonStyle(.plain)
        }
      }
    }
  }

  @ViewBuilder
  private func candidateLivePreview(for style: MacCandidateStyle) -> some View {
    let words = ["睡睡", "水睡", "税率", "水利"]
    switch style {
    case .floatingCapsule:
      HStack(spacing: 3) {
        Text("shui")
          .font(.system(size: 12, design: .monospaced))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
        ForEach(Array(words.enumerated()), id: \.offset) { idx, word in
          let sel = idx == previewIndex
          Button {
            previewIndex = idx
          } label: {
            HStack(spacing: 3) {
              Text("\(idx + 1)")
                .font(.system(size: 11, design: .monospaced))
                .opacity(sel ? 0.82 : 0.55)
              Text(word)
                .font(.system(size: 12.5, weight: sel ? .medium : .regular))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(sel ? Color.accentColor : Color.clear)
            )
            .foregroundStyle(sel ? Color.white : Color.primary)
          }
          .buttonStyle(.plain)
        }
        Text("›")
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
      }
      .padding(4)
      .background(
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(.ultraThinMaterial)
          .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
              .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 0.75)
          )
      )
      .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.12), radius: 10, y: 4)

    case .verticalSeamless:
      VStack(spacing: 0) {
        HStack {
          Text("shui").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
          Spacer()
          Text("1/4 ›").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.28))

        Rectangle().fill(Color.white.opacity(0.14)).frame(height: 0.5)

        ForEach(Array(words.prefix(3).enumerated()), id: \.offset) { idx, word in
          let sel = idx == min(previewIndex, 2)
          Button {
            previewIndex = idx
          } label: {
            HStack(spacing: 6) {
              Text("\(idx + 1)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(sel ? Color.white.opacity(0.8) : Color.white.opacity(0.45))
              Text(word)
                .font(.system(size: 12.5, weight: sel ? .medium : .regular))
                .foregroundStyle(.white)
              Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(sel ? Color.accentColor : Color.clear)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          if idx < 2 {
            Rectangle().fill(Color.white.opacity(0.10)).frame(height: 0.5)
          }
        }
      }
      .frame(width: 176)
      .background(Color.black.opacity(0.80))
      .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
      )
      .shadow(color: Color.black.opacity(0.25), radius: 10, y: 4)

    case .frostedSeamless, .seamlessGrid:
      let showDividers = style == .seamlessGrid
      VStack(spacing: 0) {
        HStack {
          Text("shui").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.white.opacity(0.75))
          Spacer()
          Text("1/4 ›").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.black.opacity(showDividers ? 0.34 : 0.26))

        Rectangle().fill(Color.white.opacity(showDividers ? 0.16 : 0.13)).frame(height: 0.5)

        HStack(spacing: 0) {
          ForEach(Array(words.enumerated()), id: \.offset) { idx, word in
            let sel = idx == previewIndex
            Button {
              previewIndex = idx
            } label: {
              HStack(spacing: 4) {
                Text("\(idx + 1)")
                  .font(.system(size: 11, design: .monospaced))
                  .foregroundStyle(sel ? Color.white.opacity(0.82) : Color.white.opacity(0.45))
                Text(word)
                  .font(.system(size: 12.5, weight: sel ? .medium : .regular))
                  .foregroundStyle(.white)
              }
              .padding(.horizontal, 11)
              .padding(.vertical, 7)
              .background(sel ? Color.accentColor : Color.clear)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showDividers && idx < words.count - 1 {
              Rectangle().fill(Color.white.opacity(0.16)).frame(width: 0.5, height: 28)
            }
          }
        }
      }
      .fixedSize()
      .background(Color.black.opacity(showDividers ? 0.80 : 0.72))
      .clipShape(RoundedRectangle(cornerRadius: showDividers ? 8 : 10, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: showDividers ? 8 : 10, style: .continuous)
          .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
      )
      .shadow(color: Color.black.opacity(0.25), radius: 10, y: 4)
    }
  }

  @ViewBuilder
  private func styleMiniThumbnail(_ style: MacCandidateStyle) -> some View {
    switch style {
    case .floatingCapsule:
      HStack(spacing: 4) {
        Capsule().fill(Color.accentColor).frame(width: 26, height: 10)
        Capsule().fill(Color.primary.opacity(0.18)).frame(width: 18, height: 8)
        Capsule().fill(Color.primary.opacity(0.18)).frame(width: 18, height: 8)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        Capsule()
          .fill(.ultraThinMaterial)
          .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5))
      )
    case .verticalSeamless:
      VStack(spacing: 0) {
        Color.accentColor.frame(height: 10)
        Color.white.opacity(0.16).frame(height: 0.5)
        Color.clear.frame(height: 9)
        Color.white.opacity(0.16).frame(height: 0.5)
        Color.clear.frame(height: 9)
      }
      .frame(width: 56)
      .background(Color.black.opacity(0.78))
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
    case .frostedSeamless, .seamlessGrid:
      let grid = style == .seamlessGrid
      VStack(spacing: 0) {
        Color.white.opacity(0.08).frame(height: 8)
        Color.white.opacity(0.16).frame(height: 0.5)
        HStack(spacing: 0) {
          Color.accentColor
          if grid { Color.white.opacity(0.22).frame(width: 0.5) }
          Color.clear
          if grid { Color.white.opacity(0.22).frame(width: 0.5) }
          Color.clear
        }
        .frame(height: 16)
      }
      .frame(width: 96)
      .background(Color.black.opacity(0.78))
      .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5))
    }
  }

  // MARK: - Clipboard Tab

  private var clipboardTab: some View {
    VStack(spacing: 11) {
      LiquidGlassCard {
        settingRow("自动收录与双向同步", divider: false) {
          Toggle("", isOn: Binding(get: { hub.enabled }, set: { hub.setActive($0) }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
      }

      LiquidGlassCard {
        settingRow("局域网直连", divider: true, dimmed: !hub.enabled) {
          HStack(spacing: 8) {
            HStack(spacing: 5) {
              Circle()
                .fill(localStatusColor)
                .frame(width: 7, height: 7)
              Text(hub.enabled ? hub.localStatus : "已暂停")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            if !hub.paired {
              Button("生成配对码") {
                pairCode = hub.newPair() ?? ""
                showPairCode = !pairCode.isEmpty
                showQR = false
              }
              .buttonStyle(GlassProminentPillButtonStyle())
            } else {
              Button(showPairCode ? "收起" : "配对码") {
                if showPairCode {
                  showPairCode = false
                  showQR = false
                  pairCode = ""
                } else if let current = hub.currentPairingCode() {
                  pairCode = current
                  showPairCode = true
                }
              }
              .buttonStyle(GlassPillButtonStyle())

              Button("移除") {
                confirmDisconnect = true
              }
              .buttonStyle(.plain)
              .font(.system(size: 12))
              .foregroundStyle(Color.red.opacity(0.88))
              .padding(.horizontal, 4)
            }
          }
        }

        if hub.paired && showPairCode && !pairCode.isEmpty {
          VStack(spacing: 10) {
            HStack(spacing: 8) {
              Text(pairCode)
                .font(.system(size: 11.5, design: .monospaced))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .textSelection(.disabled)
                .privacySensitive()
              Spacer(minLength: 4)
              Button {
                copiedFeedback = hub.copyPairingCode(pairCode)
              } label: {
                HStack(spacing: 4) {
                  if copiedFeedback == true {
                    Image(systemName: "checkmark")
                      .font(.system(size: 10, weight: .bold))
                      .foregroundStyle(.green)
                  }
                  Text(copiedFeedback == nil ? "复制" : copiedFeedback == true ? "已复制" : "失败")
                }
              }
              .buttonStyle(GlassPillButtonStyle())
              .task(id: copiedFeedback) {
                guard copiedFeedback != nil else { return }
                try? await Task.sleep(for: .seconds(1.8))
                copiedFeedback = nil
              }

              Button(showQR ? "隐藏码" : "二维码") {
                showQR.toggle()
              }
              .buttonStyle(GlassPillButtonStyle())
            }

            if showQR {
              if let qr = hub.pairingQRImage(for: pairCode) {
                Image(decorative: qr, scale: 1)
                  .interpolation(.none)
                  .resizable()
                  .frame(width: 104, height: 104)
                  .padding(8)
                  .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                  .shadow(color: Color.black.opacity(0.08), radius: 6, y: 2)
                  .privacySensitive()
                  .transition(.opacity.combined(with: .scale(scale: 0.94)))
              }
            }
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 10)
          .background(Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.03))
          .overlay(alignment: .bottom) {
            Rectangle().fill(rowDividerColor).frame(height: 0.5)
          }
          .transition(.opacity.combined(with: .move(edge: .top)))
        }

        settingRow("iCloud 同步", divider: false, dimmed: !hub.enabled || !hub.hasCloud) {
          HStack(spacing: 8) {
            if hub.cloudEnabled && hub.enabled && hub.hasCloud {
              Button(syncingCloud ? "同步中…" : "立即同步") {
                guard !syncingCloud else { return }
                syncingCloud = true
                hub.sync()
                Task {
                  try? await Task.sleep(for: .milliseconds(900))
                  syncingCloud = false
                }
              }
              .buttonStyle(GlassPillButtonStyle())
            } else if !hub.hasCloud {
              Text("未签名启用")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            Toggle("", isOn: Binding(get: { hub.cloudEnabled }, set: { hub.setCloud($0) }))
              .labelsHidden()
              .toggleStyle(.switch)
              .controlSize(.small)
              .disabled(!hub.hasCloud || !hub.enabled)
          }
        }
      }

      LiquidGlassCard {
        settingRow("历史保留上限", divider: false) {
          GlassSegmentedControl(
            options: [30, 100, 200, 500, 1000],
            selection: Binding(get: { hub.capacity }, set: { hub.setCapacity($0) }),
            title: { "\($0)" }
          )
        }
      }
    }
  }

  // MARK: - Helpers & Styling

  private var localStatusColor: Color {
    guard hub.enabled else { return Color.secondary.opacity(0.55) }
    if hub.localStatus.contains("已加密直连") || hub.localStatus.contains("已连接") {
      return .green
    }
    return hub.paired ? .orange : Color.secondary.opacity(0.65)
  }

  private var rowDividerColor: Color {
    Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.07)
  }

  private var specularStroke: LinearGradient {
    LinearGradient(
      colors: [
        Color.white.opacity(colorScheme == .dark ? 0.34 : 0.72),
        Color.white.opacity(colorScheme == .dark ? 0.08 : 0.18),
      ],
      startPoint: .top,
      endPoint: .bottom
    )
  }

  private var glassThumbFill: LinearGradient {
    LinearGradient(
      colors: [
        Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.92 : 0.96),
        Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.74 : 0.84),
      ],
      startPoint: .top,
      endPoint: .bottom
    )
  }

  @ViewBuilder
  private func settingRow<Control: View>(
    _ title: String,
    divider: Bool,
    dimmed: Bool = false,
    @ViewBuilder control: () -> Control
  ) -> some View {
    HStack(spacing: 12) {
      Text(title)
        .font(.system(size: 12.5))
        .foregroundStyle(.primary)
        .lineLimit(1)
      Spacer(minLength: 8)
      control()
    }
    .padding(.horizontal, 14)
    .frame(minHeight: 40)
    .opacity(dimmed ? 0.45 : 1.0)
    .overlay(alignment: .bottom) {
      if divider {
        Rectangle()
          .fill(rowDividerColor)
          .frame(height: 0.5)
      }
    }
  }

  private func modeTitle(_ mode: InputMode) -> String {
    switch mode {
    case .pinyin26: return "全拼"
    case .wubi86: return "五笔 86"
    case .english: return "英文"
    default: return "全拼"
    }
  }

  private func candidateModeTitle(_ mode: CandidateMode) -> String {
    switch mode {
    case .local: return "本地"
    case .onDevice: return "端侧 AI"
    case .online: return "联网"
    }
  }

  private func predictionModeTitle(_ mode: PredictionMode) -> String {
    switch mode {
    case .off: return "关闭"
    case .local: return "本地"
    case .onDevice: return "端侧 AI"
    case .online: return "联网"
    }
  }
}

// MARK: - Liquid Glass Components

private struct LiquidGlassCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    VStack(spacing: 0) {
      content
    }
    .background(LiquidGlassSurface(cornerRadius: 16, highlighted: false))
    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
  }
}

private struct LiquidGlassSurface: View {
  let cornerRadius: CGFloat
  let highlighted: Bool
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    shape
      .fill(
        LinearGradient(
          colors: colorScheme == .dark
            ? [Color.white.opacity(0.095), Color.white.opacity(0.042)]
            : [Color.white.opacity(0.92), Color.white.opacity(0.68)],
          startPoint: .top,
          endPoint: .bottom
        )
      )
      .overlay(
        shape.strokeBorder(
          highlighted
            ? AnyShapeStyle(Color.accentColor.opacity(0.85))
            : AnyShapeStyle(
                LinearGradient(
                  colors: [
                    Color.white.opacity(colorScheme == .dark ? 0.24 : 0.95),
                    Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.09),
                  ],
                  startPoint: .top,
                  endPoint: .bottom
                )
              ),
          lineWidth: highlighted ? 1.25 : 0.75
        )
      )
  }
}

private struct GlassSegmentedControl<Option: Hashable>: View {
  let options: [Option]
  @Binding var selection: Option
  let title: (Option) -> String
  @Environment(\.colorScheme) private var colorScheme
  @Namespace private var thumbNamespace

  var body: some View {
    HStack(spacing: 1) {
      ForEach(options, id: \.self) { option in
        let active = selection == option
        Button {
          withAnimation(.spring(response: 0.18, dampingFraction: 0.90)) {
            selection = option
          }
        } label: {
          Text(title(option))
            .font(.system(size: 11.5, weight: active ? .medium : .regular))
            .foregroundStyle(active ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background {
              if active {
                Capsule()
                  .fill(
                    LinearGradient(
                      colors: [
                        Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.92 : 0.98),
                        Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.76 : 0.86),
                      ],
                      startPoint: .top,
                      endPoint: .bottom
                    )
                  )
                  .overlay(
                    Capsule()
                      .strokeBorder(
                        LinearGradient(
                          colors: [
                            Color.white.opacity(colorScheme == .dark ? 0.34 : 0.75),
                            Color.white.opacity(colorScheme == .dark ? 0.08 : 0.16),
                          ],
                          startPoint: .top,
                          endPoint: .bottom
                        ),
                        lineWidth: 0.6
                      )
                  )
                  .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.09), radius: 2.5, y: 1)
                  .matchedGeometryEffect(id: "segThumb", in: thumbNamespace)
              }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(2)
    .background(
      Capsule()
        .fill(Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.06))
        .overlay(
          Capsule()
            .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.09 : 0.06), lineWidth: 0.5)
        )
    )
  }
}

private struct GlassPillButtonStyle: ButtonStyle {
  @Environment(\.colorScheme) private var colorScheme

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 11.5, weight: .medium))
      .foregroundStyle(.primary)
      .padding(.horizontal, 10)
      .padding(.vertical, 4)
      .background(
        Capsule()
          .fill(Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.65 : 0.82))
          .overlay(
            Capsule()
              .strokeBorder(
                LinearGradient(
                  colors: [
                    Color.white.opacity(colorScheme == .dark ? 0.30 : 0.72),
                    Color.primary.opacity(0.12),
                  ],
                  startPoint: .top,
                  endPoint: .bottom
                ),
                lineWidth: 0.65
              )
          )
      )
      .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

private struct GlassProminentPillButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 11.5, weight: .medium))
      .foregroundStyle(.white)
      .padding(.horizontal, 11)
      .padding(.vertical, 4)
      .background(
        Capsule()
          .fill(Color.accentColor)
          .overlay(
            Capsule()
              .strokeBorder(Color.white.opacity(0.28), lineWidth: 0.6)
          )
      )
      .shadow(color: Color.accentColor.opacity(0.30), radius: 4, y: 1.5)
      .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

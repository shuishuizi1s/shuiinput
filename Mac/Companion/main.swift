import AppKit
import ShuiShuiLogic
import SwiftUI

@MainActor final class ClipboardDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var item: NSStatusItem!
  private var window: NSWindow?
  private var settingsWindow: NSWindow?
  private let settingsCoordinator = SettingsCoordinator()
  private let hub = ClipboardHub.shared
  private var distributedObserver: NSObjectProtocol?
  private var localObserver: NSObjectProtocol?

  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "睡睡剪贴板")
    item.button?.toolTip = "睡睡剪贴板"
    let menu = NSMenu()
    for (name, action, key) in [
      ("打开睡睡剪贴板", #selector(show), ""),
      ("偏好设置…", #selector(openSettingsMenu), ","),
      ("暂停收录 / 查看设置", #selector(toggle), ""),
      ("退出剪贴板", #selector(quit), ""),
    ] {
      let entry = menu.addItem(withTitle: name, action: action, keyEquivalent: key)
      entry.target = self
    }
    item.menu = menu

    distributedObserver = DistributedNotificationCenter.default().addObserver(
      forName: MacIPC.openSettings,
      object: nil,
      queue: .main
    ) { [weak self] note in
      let tabName = note.object as? String
      Task { @MainActor in
        let tab = tabName.flatMap(MacSettingsTab.init(rawValue:)) ?? .input
        self?.showSettings(tab: tab)
      }
    }

    localObserver = NotificationCenter.default.addObserver(
      forName: MacIPC.localOpenSettingsClipboard,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in
        self?.showSettings(tab: .clipboard)
      }
    }

    hub.start()
    if hub.hasCloud { NSApp.registerForRemoteNotifications() }
    if CommandLine.arguments.contains("--settings") {
      showSettings(tab: .input)
    } else if !CommandLine.arguments.contains("--background") {
      show()
    }
  }

  func application(
    _ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]
  ) {
    hub.sync()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    show()
    return true
  }

  @objc private func show() {
    if window == nil {
      let win = NSWindow(
        contentViewController: NSHostingController(
          rootView: HistoryView().frame(minWidth: 425, minHeight: 510)))
      win.title = "睡睡剪贴板"
      win.styleMask = [.titled, .resizable, .closable, .miniaturizable]
      win.titlebarAppearsTransparent = true
      win.isOpaque = false
      win.backgroundColor = .clear
      win.setContentSize(.init(width: 490, height: 630))
      win.isReleasedWhenClosed = false
      win.center()
      window = win
    }
    NSApp.activate(ignoringOtherApps: true)
    window?.makeKeyAndOrderFront(nil)
  }

  @objc private func openSettingsMenu() {
    showSettings(tab: .input)
  }

  private func showSettings(tab: MacSettingsTab) {
    settingsCoordinator.activeTab = tab
    MacSettingsStore.shared.reload()
    if settingsWindow == nil {
      let hosting = NSHostingController(
        rootView: MacSettingsView(coordinator: settingsCoordinator)
      )
      let win = NSWindow(contentViewController: hosting)
      win.title = "睡睡设置"
      win.styleMask = [.titled, .closable, .miniaturizable, .fullSizeContentView]
      win.titleVisibility = .hidden
      win.titlebarAppearsTransparent = true
      win.isMovableByWindowBackground = true
      win.backgroundColor = .windowBackgroundColor
      win.setContentSize(.init(width: 468, height: 456))
      win.isReleasedWhenClosed = false
      win.center()
      settingsWindow = win
    }
    NSApp.activate(ignoringOtherApps: true)
    settingsWindow?.makeKeyAndOrderFront(nil)
  }

  @objc private func toggle() {
    if hub.enabled { hub.setActive(false) } else { showSettings(tab: .clipboard) }
  }

  @objc private func quit() {
    if let distributedObserver {
      DistributedNotificationCenter.default().removeObserver(distributedObserver)
    }
    if let localObserver {
      NotificationCenter.default.removeObserver(localObserver)
    }
    hub.stop()
    NSApp.terminate(nil)
  }
}

let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { ClipboardDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

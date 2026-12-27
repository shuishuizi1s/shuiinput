import AppKit
import ShuiShuiLogic
import SwiftUI

@MainActor final class ClipboardDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var item: NSStatusItem!
  private var window: NSWindow?
  private let hub = ClipboardHub.shared
  func applicationDidFinishLaunching(_ notification: Notification) {
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "睡睡剪贴板")
    item.button?.toolTip = "睡睡剪贴板"
    let menu = NSMenu()
    for (name, action) in [
      ("打开睡睡剪贴板", #selector(show)), ("暂停收录 / 查看设置", #selector(toggle)), ("退出剪贴板", #selector(quit)),
    ] {
      let entry = menu.addItem(withTitle: name, action: action, keyEquivalent: "")
      entry.target = self
    }
    item.menu = menu
    hub.start()
    if hub.hasCloud { NSApp.registerForRemoteNotifications() }
    if !CommandLine.arguments.contains("--background") { show() }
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
  @objc private func toggle() { if hub.enabled { hub.setActive(false) } else { show() } }
  @objc private func quit() {
    hub.stop()
    NSApp.terminate(nil)
  }
}
let app = NSApplication.shared
let delegate = MainActor.assumeIsolated { ClipboardDelegate() }
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

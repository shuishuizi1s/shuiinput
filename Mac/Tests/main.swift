import AppKit
import InputMethodKit

// Run as a standalone test process, never in the installed input source.
MainActor.assumeIsolated {
_ = NSApplication.shared
let server = IMKServer(
  name: "ShuiMenuTests_\(UUID().uuidString)", bundleIdentifier: "com.shuishui.MenuTests")
let controller = ShuiInputController(server: server, delegate: nil, client: nil)!
let items = controller.menu()!.items.filter { !$0.isSeparatorItem }
precondition(items.count == 12)
precondition(Set(items.compactMap(\.action)).count == items.count)
for item in items {
  precondition(item.isEnabled && controller.responds(to: item.action!))
}

@MainActor func click(_ title: String, _ expected: NSControl.StateValue = .on) {
  let item = controller.menu()!.item(withTitle: title)!
  controller.doCommand(by: item.action!, command: [kIMKCommandMenuItemName as String: item])
  precondition(controller.menu()!.item(withTitle: title)!.state == expected, title)
  print("PASS", title)
}

click("五笔 86")
click("英文")
click("全拼")
click("中文候选 · 端侧 AI")
click("中文候选 · 本地")
click("选词联想 · 端侧 AI")
click("关闭选词联想")
click("选词联想 · 本地")
click("本地纠错", .off)
click("本地纠错")
}

import Cocoa
import SwiftUI
import WidgetKit

// 菜单栏图标：与应用图标同一条曲线
func menubarIcon() -> NSImage {
  let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
    let s: CGFloat = 18.0 / 120.0
    func pt(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: x * s, y: (120 - y) * s) }
    let p = NSBezierPath()
    p.move(to: pt(24, 86))
    p.curve(to: pt(58, 52), controlPoint1: pt(46, 86), controlPoint2: pt(34, 58))
    p.curve(to: pt(99, 36), controlPoint1: pt(78, 47), controlPoint2: pt(86, 38))
    p.lineWidth = 11 * s
    p.lineCapStyle = .round
    p.lineJoinStyle = .round
    NSColor.black.setStroke()
    p.stroke()
    let d = NSBezierPath(
      ovalIn: NSRect(
        x: 93 * s - 6.5 * s, y: (120 - 80) * s - 6.5 * s, width: 13 * s, height: 13 * s))
    NSColor.black.setFill()
    d.fill()
    return true
  }
  img.isTemplate = true
  return img
}

// 菜单、设置窗口，以及小组件点击后发来的 flux:// 链接
class Actions: NSObject, NSApplicationDelegate, NSWindowDelegate {
  var picked: String?
  var settingsWindow: NSWindow?
  var statusItem: NSStatusItem?
  // 菜单和设置页共用。系统会自动记住 isVisible，不必另存
  func showMenuBar(_ on: Bool) {
    statusItem?.isVisible = on
    SettingsModel.shared.objectWillChange.send()
  }
  @objc func hideMenuBar() {
    showMenuBar(false)
    guard !UserDefaults.standard.bool(forKey: "skipHideTip") else { return }
    let a = NSAlert()
    a.messageText = "菜单栏图标已隐藏"
    a.informativeText = "Flux 仍在后台同步。\n打开 Flux 设置可重新显示图标。"
    a.addButton(withTitle: "知道了")
    a.addButton(withTitle: "不再显示")
    NSApp.activate(ignoringOtherApps: true)
    if a.runModal() == .alertSecondButtonReturn {
      UserDefaults.standard.set(true, forKey: "skipHideTip")
    }
  }
  @objc func choose(_ item: NSMenuItem) { picked = item.title }
  func windowWillClose(_ notification: Notification) {
    if let w = notification.object as? NSWindow, w === settingsWindow { settingsWindow = nil }
  }
  @objc func showSettings() {
    if settingsWindow == nil {
      let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
      w.title = "Flux · 设置"
      w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
      w.setContentSize(NSSize(width: 560, height: 600))
      w.isReleasedWhenClosed = false
      w.delegate = self
      settingsWindow = w
    }
    if let w = settingsWindow {
      let m = NSEvent.mouseLocation
      let screen = NSScreen.screens.first { NSMouseInRect(m, $0.frame, false) } ?? NSScreen.main
      if let sf = screen?.frame {
        let x = min(max(m.x - w.frame.width / 2, sf.minX + 8), sf.maxX - w.frame.width - 8)
        let y = min(max(m.y - w.frame.height / 2, sf.minY + 8), sf.maxY - w.frame.height - 8)
        w.setFrameOrigin(NSPoint(x: x, y: y))
      }
    }
    NSApp.activate(ignoringOtherApps: true)
    settingsWindow?.makeKeyAndOrderFront(nil)
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    healWidget()
    Store.sweep()
    Aggregator.rebuild()
    showSettings()
    DispatchQueue.main.async { Direct.shared.poll() }
  }
  // 升级后，旧的小组件进程可能还映射着旧版本，会让卡片变黑。启动时结束它，系统会用当前版本重新拉起
  func healWidget() {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
    p.arguments = ["-f", "UsageWidget.appex/Contents/MacOS/UsageWidget"]
    try? p.run()
    p.waitUntilExit()
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { WidgetCenter.shared.reloadAllTimelines() }
  }
  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
    showSettings()
    return true
  }
  func application(_ application: NSApplication, open urls: [URL]) {
    for u in urls where u.scheme == "flux" {
      if u.host == "settings" {
        showSettings()
        continue
      }
      if u.host == "refresh" {
        refresh()
        continue
      }
      guard u.host == "change" else { continue }
      let parts = u.pathComponents
      guard parts.count == 3, let i = Int(parts[1]), (1...Store.maxCards).contains(i)
      else { continue }
      var c = Selection.load(i)
      let field = parts[2]
      guard ["period", "scope"].contains(field) else { continue }
      let options = field == "period" ? Selection.periods : Selection.scopes(i)
      let current = field == "period" ? c.period : c.scope
      let choices = NSMenu()
      choices.autoenablesItems = false
      picked = nil
      for name in options {
        let opt = choices.addItem(withTitle: name, action: #selector(choose(_:)), keyEquivalent: "")
        opt.target = self
        opt.state = name == current ? .on : .off
      }
      NSApp.activate(ignoringOtherApps: true)
      choices.popUp(
        positioning: choices.item(withTitle: current), at: NSEvent.mouseLocation, in: nil)
      guard let value = picked else { continue }
      if field == "period" { c.period = value } else { c.scope = value }
      Selection.save(i, c)
      WidgetCenter.shared.reloadTimelines(ofKind: Store.widgetKind(i))
    }
  }
  @objc func refresh() {
    Aggregator.rebuild()
    Direct.shared.forcePoll()
  }
}

let actions = Actions()
let app = NSApplication.shared
app.delegate = actions

app.setActivationPolicy(.accessory)
let mainMenu = NSMenu()
let editItem = NSMenuItem()
let editMenu = NSMenu(title: "编辑")
editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
mainMenu.addItem(editItem)
app.mainMenu = mainMenu
let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
item.button?.image = menubarIcon()
item.button?.image?.isTemplate = true
item.button?.imagePosition = .imageOnly
item.button?.toolTip = "Flux"
actions.statusItem = item
let menu = NSMenu()
let direct = Direct.shared
menu.addItem(withTitle: "设置…", action: #selector(Actions.showSettings), keyEquivalent: ",").target =
  actions
menu.addItem(direct.status)
menu.addItem(withTitle: "连接 API…", action: #selector(Direct.setup), keyEquivalent: "").target =
  direct
Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in direct.poll() }
menu.addItem(NSMenuItem.separator())
menu.addItem(withTitle: "更新小组件", action: #selector(Actions.refresh), keyEquivalent: "").target =
  actions
menu.addItem(withTitle: "隐藏菜单栏图标", action: #selector(Actions.hideMenuBar), keyEquivalent: "")
  .target = actions
menu.addItem(NSMenuItem.separator())
menu.addItem(withTitle: "退出同步", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
item.menu = menu
app.run()

import Cocoa
import WidgetKit

// 添加密钥、设置接口地址、重命名这几个对话框
extension Direct: NSTextFieldDelegate, NSWindowDelegate {
  // 菜单里的入口加到第一张存在的卡片：卡片 1 可能已被删掉
  @objc func setup() { addKey(existing: nil, parent: nil, slot: Store.slots[0]) }
  func addKey(existing: Int?, parent: NSWindow?, slot: Int = 1) {
    closeEntry()
    entryID = existing
    entrySlot = slot
    let w = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 440, height: 240), styleMask: [.titled, .closable],
      backing: .buffered, defer: false)
    w.title =
      existing == nil
      ? "添加 API 到卡片 \(slot) · \(Store.cardName(slot))" : "重新输入 API（\(Store.cardName(slot))）"
    w.delegate = self
    w.isReleasedWhenClosed = false
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    let info = NSTextField(
      wrappingLabelWithString:
        "密钥只存在这台 Mac 上，仅你本人可读，也只会发给这个中转站。保存后立即同步一次，结果显示在设置页。")
    info.font = .systemFont(ofSize: 11)
    info.textColor = .secondaryLabelColor
    info.preferredMaxLayoutWidth = 408
    let field = NSSecureTextField()
    field.placeholderString = "sk-…"
    field.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
    field.delegate = self
    field.translatesAutoresizingMaskIntoConstraints = false
    field.widthAnchor.constraint(equalToConstant: 408).isActive = true
    field.heightAnchor.constraint(equalToConstant: 26).isActive = true
    let name = NSTextField()
    name.placeholderString = "API 名称（可选，如 claude / gpt）"
    name.font = .systemFont(ofSize: 12)
    name.translatesAutoresizingMaskIntoConstraints = false
    name.widthAnchor.constraint(equalToConstant: 408).isActive = true
    name.heightAnchor.constraint(equalToConstant: 24).isActive = true
    let count = NSTextField(labelWithString: "已输入 0 字符")
    count.font = .systemFont(ofSize: 11)
    count.textColor = .secondaryLabelColor
    let err = NSTextField(labelWithString: "")
    err.font = .systemFont(ofSize: 11)
    err.textColor = .systemRed
    err.preferredMaxLayoutWidth = 408
    let buttons = NSStackView()
    buttons.orientation = .horizontal
    buttons.spacing = 10
    let spacer = NSView()
    spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let save = NSButton(title: "保存并验证", target: self, action: #selector(saveEntry))
    save.keyEquivalent = "\r"
    let cancel = NSButton(title: "取消", target: self, action: #selector(cancelEntry))
    cancel.keyEquivalent = "\u{1b}"
    let paste = NSButton(title: "粘贴", target: self, action: #selector(pasteEntry))
    buttons.addArrangedSubview(spacer)
    buttons.addArrangedSubview(paste)
    buttons.addArrangedSubview(cancel)
    buttons.addArrangedSubview(save)
    buttons.translatesAutoresizingMaskIntoConstraints = false
    buttons.widthAnchor.constraint(equalToConstant: 408).isActive = true
    // 重新输入密钥时不显示名称框：改名走「重命名」
    for v in [info, field, existing == nil ? name : nil, count, err, buttons] {
      if let v { stack.addArrangedSubview(v) }
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    w.contentView = stack
    stack.frame = NSRect(x: 0, y: 0, width: 440, height: 240)
    entryField = field
    entryName = name
    entryCount = count
    entryError = err
    keyWindow = w
    if let p = parent, p.isVisible {
      w.setFrameOrigin(
        NSPoint(x: p.frame.midX - w.frame.width / 2, y: p.frame.midY - w.frame.height / 2))
    } else {
      w.center()
    }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    w.makeFirstResponder(field)
  }
  func controlTextDidChange(_ obj: Notification) {
    guard let f = obj.object as? NSSecureTextField, f === entryField else { return }
    entryCount?.stringValue = "已输入 \(f.stringValue.count) 字符"
    entryError?.stringValue = ""
  }
  @objc func saveEntry() {
    guard let f = entryField else { return }
    let raw = f.stringValue
    let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !key.isEmpty, !key.contains("\n"), !key.contains("\r") else {
      entryError?.stringValue = "未读到有效输入（当前 \(raw.count) 字符）。请先点一下输入框，再输入或粘贴 API。"
      return
    }
    let id: Int
    if let e = entryID {
      id = e
    } else {
      id = (Store.sources.map { $0.id }.max() ?? 0) + 1
      var site = (entryName?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      if site.isEmpty { site = "密钥\(id)" }
      guard !site.contains("/"), !site.contains("@"),
        !Store.sources.contains(where: { $0.site == site })
      else {
        entryError?.stringValue = "名称无效或与现有 API 重名。"
        return
      }
      guard let base = Store.endpoint(entrySlot) else {
        entryError?.stringValue = "此卡片尚未设置接口地址：请先在设置页该卡片点「接口地址…」填入中转站 API 地址。"
        return
      }
      var s = Store.sources
      s.append(KeySource(id: id, site: site, base: base, slot: entrySlot))
      Store.write(s, "Sources.json")
    }
    Self.saveKey(id, key)
    f.stringValue = ""
    closeEntry()
    restart(id)
  }
  @objc func cancelEntry() { closeEntry() }
  @objc func pasteEntry() {
    guard let f = entryField else { return }
    let s = NSPasteboard.general.string(forType: .string) ?? ""
    f.stringValue = s
    entryCount?.stringValue = "已输入 \(f.stringValue.count) 字符"
    entryError?.stringValue = s.isEmpty ? "剪贴板为空，请先复制 API。" : ""
    keyWindow?.makeFirstResponder(f)
  }
  func closeEntry() {
    keyWindow?.orderOut(nil)
    keyWindow = nil
    entryField = nil
    entryName = nil
    entryCount = nil
    entryError = nil
  }
  func setEndpoint(_ slot: Int, parent: NSWindow?) {
    let alert = NSAlert()
    alert.messageText = "卡片 \(slot) · \(Store.cardName(slot)) 的接口地址"
    alert.informativeText =
      "这张卡里的所有 API 都用这个地址，例如 https://api.example.com。清空后保存即取消设置。"
    let box = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
    box.placeholderString = "https://"
    box.stringValue = Store.endpoint(slot) ?? ""
    alert.accessoryView = box
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    let apply = {
      let raw = box.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let v = raw.isEmpty ? "" : Self.normalizeEndpoint(raw) else {
        // 放到下一轮主循环，等上一个 sheet 完全收起再弹
        DispatchQueue.main.async {
          let e = NSAlert()
          e.messageText = "接口地址无效，未保存"
          e.informativeText = "请填写形如 https://api.example.com 的地址，不要带 ? 或 # 参数。"
          e.runModal()
        }
        return
      }
      Store.setEndpoint(slot, v)
      NotificationCenter.default.post(name: .fluxSettingsChanged, object: nil)
      for s in Store.sources(slot: slot) { self.restart(s.id) }
      Aggregator.rebuild()
    }
    if let parent {
      alert.beginSheetModal(for: parent) { resp in if resp == .alertFirstButtonReturn { apply() } }
    } else {
      NSApp.activate(ignoringOtherApps: true)
      if alert.runModal() == .alertFirstButtonReturn { apply() }
    }
  }
  func renameCard(_ i: Int, parent: NSWindow?) {
    let alert = NSAlert()
    alert.messageText = "重命名卡片 " + String(i)
    alert.informativeText = "显示在卡片左上角，通常填中转站的名字。"
    let box = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    box.stringValue = Store.cardName(i)
    alert.accessoryView = box
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    let apply = {
      let n = box.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !n.isEmpty, !n.contains("/"), !n.contains("@") else { return }
      Store.setCardName(i, n)
      NotificationCenter.default.post(name: .fluxSettingsChanged, object: nil)
      WidgetCenter.shared.reloadAllTimelines()
    }
    if let parent {
      alert.beginSheetModal(for: parent) { resp in if resp == .alertFirstButtonReturn { apply() } }
    } else {
      NSApp.activate(ignoringOtherApps: true)
      if alert.runModal() == .alertFirstButtonReturn { apply() }
    }
  }
  func renameSource(_ id: Int, parent: NSWindow?) {
    guard let src = Store.sources.first(where: { $0.id == id }) else { return }
    let alert = NSAlert()
    alert.messageText = "重命名「" + src.site + "」"
    alert.informativeText = "名称用于在卡片上选择查看哪个 API。"
    let box = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    box.stringValue = src.site
    alert.accessoryView = box
    alert.addButton(withTitle: "保存")
    alert.addButton(withTitle: "取消")
    if let parent {
      alert.beginSheetModal(for: parent) { resp in
        if resp == .alertFirstButtonReturn { self.applyRename(id, box.stringValue) }
      }
    } else {
      NSApp.activate(ignoringOtherApps: true)
      if alert.runModal() == .alertFirstButtonReturn { applyRename(id, box.stringValue) }
    }
  }
  func windowWillClose(_ notification: Notification) {
    if (notification.object as? NSWindow) === keyWindow {
      keyWindow = nil
      entryField = nil
      entryCount = nil
      entryError = nil
    }
  }
}

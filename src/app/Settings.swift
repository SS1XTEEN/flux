import Combine
import SwiftUI

final class SettingsModel: ObservableObject {
  static let shared = SettingsModel()
  @Published var sources: [KeySource] = []
  @Published var diags: [Int: Direct.Diag] = [:]
  @Published var syncLine = ""
  @Published var cardNames: [Int: String] = [:]
  @Published var endpoints: [Int: String] = [:]
  @Published var slots: [Int] = []
  init() { reload() }
  func reload() {
    let s = Store.sources
    if s != sources { sources = s }
    let sl = Store.slots
    if sl != slots { slots = sl }
    let cn = Store.cards
    if cn != cardNames { cardNames = cn }
    let ep = Store.endpoints
    if ep != endpoints { endpoints = ep }
    var d = [Int: Direct.Diag]()
    for s in s { if let x = Direct.readDiag(s.id) { d[s.id] = x } }
    if d.count != diags.count || d.contains(where: { id, x in diags[id]?.at != x.at }) { diags = d }
    let line = Direct.shared.status.title
    if line != syncLine { syncLine = line }
  }
  func keys(_ slot: Int) -> [KeySource] { sources.filter { $0.slot == slot } }
  func cardName(_ i: Int) -> String { cardNames[i] ?? "站点\(i)" }
  func endpointText(_ i: Int) -> String { Store.endpoint(i) ?? "未设置" }
  func cardLine(_ i: Int) -> String {
    let t = Stats.result(slot: i, scope: "总计", period: "今日").0
    let a = Store.read(Reading.self, "Slot\(i)Total.json")
    return "今日 $" + (t?.values[5] ?? "—") + " · 累计 $" + (a?.values[5] ?? "—") + " · 余额 $"
      + (t?.balance ?? "—")
  }
  func costLine(_ s: KeySource) -> String {
    let t = Stats.result(slot: s.slot, scope: s.site, period: "今日").0
    let a = Store.read(Reading.self, Store.directPrefix(s.id) + "Total.json")
    return "今日 $" + (t?.values[5] ?? "—") + " · 累计 $" + (a?.values[5] ?? "—")
  }
  // 删除前的确认框，删 API 和删卡片共用
  func confirm(_ title: String, _ detail: String, remove: @escaping () -> Void) {
    guard let w = actions.settingsWindow else { return }
    let a = NSAlert()
    a.messageText = title
    a.informativeText = detail
    a.addButton(withTitle: "取消")
    a.addButton(withTitle: "删除").hasDestructiveAction = true
    // 中文系统会把「取消」自动绑到 Esc，回车就没反应。一个按钮只能绑一个键：
    // 「取消」改绑回车，再放一个零尺寸的按钮让 Esc 也等于取消
    a.buttons[0].keyEquivalent = "\r"
    let esc = NSButton(
      title: "", target: a.buttons[0], action: #selector(NSButton.performClick(_:)))
    esc.keyEquivalent = "\u{1b}"
    esc.frame = .zero
    a.window.contentView?.addSubview(esc)
    a.beginSheetModal(for: w) { r in
      if r == .alertSecondButtonReturn {
        remove()
        self.reload()
      }
    }
  }
  func confirmDelete(_ s: KeySource) {
    confirm("删除「" + s.site + "」？", "密钥和用量数据会一起删除，无法恢复。") {
      Direct.shared.removeSource(s.id)
    }
  }
  func confirmRemoveCard(_ i: Int) {
    let n = keys(i).count
    confirm(
      "删除卡片 \(i) · " + cardName(i) + "？",
      (n > 0 ? "它的 \(n) 个 API、密钥和用量数据会一起删除，无法恢复。\n" : "")
        + "桌面上的这张卡片需要你自己移除：在它上面右键，选「移除小组件」。"
    ) { Direct.shared.removeCard(i) }
  }
  func diagText(_ id: Int) -> String {
    guard let d = diags[id] else { return "等待首次同步…" }
    let t = Date(timeIntervalSince1970: d.at).formatted(date: .omitted, time: .standard)
    var s = "[\(t)] " + d.detail
    if let m = d.mode { s += " · 模式 " + m }
    if let f = d.fields, !f.isEmpty { s += " · 字段 " + f.joined(separator: ",") }
    return s
  }
}

struct SettingsView: View {
  @ObservedObject var m = SettingsModel.shared
  let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Text("一张卡片对应一个中转站，最多 \(Store.maxCards) 张。卡片上的用量是这张卡里所有 API 的合计；余额属于账户，不会相加。")
          .font(.caption).foregroundStyle(.secondary)
        ForEach(m.slots, id: \.self) { i in
          GroupBox("卡片 \(i) · " + m.cardName(i)) {
            VStack(alignment: .leading, spacing: 8) {
              HStack {
                Text(m.cardName(i)).font(.headline)
                Spacer()
                Button("重命名") { Direct.shared.renameCard(i, parent: actions.settingsWindow) }
                if m.slots.count > 1 { Button("删除卡片") { m.confirmRemoveCard(i) } }
              }
              if m.keys(i).isEmpty {
                Text("还没有使用。先填接口地址，再添加这个中转站的 API。").font(.caption).foregroundStyle(.secondary)
              } else {
                Text(m.cardLine(i)).font(.system(.caption, design: .rounded)).foregroundStyle(
                  .secondary)
                ForEach(m.keys(i), id: \.id) { s in
                  VStack(alignment: .leading, spacing: 3) {
                    HStack {
                      Text(s.site).font(.subheadline)
                      Spacer()
                      Button("重命名") {
                        Direct.shared.renameSource(s.id, parent: actions.settingsWindow)
                      }
                      // New API 一类站点可以另外授权，看整个账户的每日用量
                      if s.user != nil || m.diags[s.id]?.mode == "billing" {
                        Button("查看每日用量…") {
                          Direct.shared.authorize(s.id, parent: actions.settingsWindow)
                        }
                      }
                      Button("重新输入 API") {
                        Direct.shared.addKey(
                          existing: s.id, parent: actions.settingsWindow, slot: i)
                      }
                      Button("删除") { m.confirmDelete(s) }
                    }
                    Text(m.costLine(s)).font(.caption).foregroundStyle(.secondary)
                    Text(m.diagText(s.id)).font(.system(.caption, design: .monospaced))
                      .foregroundStyle(.secondary).textSelection(.enabled)
                  }
                }
              }
              HStack(spacing: 10) {
                Button("添加 API 到此卡片…") {
                  Direct.shared.addKey(existing: nil, parent: actions.settingsWindow, slot: i)
                }
                Button("接口地址…") { Direct.shared.setEndpoint(i, parent: actions.settingsWindow) }
                Text("接口地址：" + m.endpointText(i)).font(.caption).foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
        HStack(spacing: 10) {
          Button("添加卡片") {
            _ = Store.addCard()
            m.reload()
          }.disabled(m.slots.count >= Store.maxCards)
          Button("立即刷新全部") {
            actions.refresh()
            m.reload()
          }
          Spacer()
          Text("版本 " + Direct.version).font(.caption).foregroundStyle(.secondary)
        }
        GroupBox("最近同步") {
          VStack(alignment: .leading, spacing: 4) {
            Text(m.syncLine).font(
              .system(.caption, design: .monospaced)
            ).textSelection(.enabled)
            Text("已载入 \(m.sources.count) 个 API，分布在 \(Set(m.sources.map{$0.slot}).count) 张卡。").font(
              .caption
            ).foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
        Text("在桌面上右键，选「编辑小组件」，搜索 Flux 就能添加卡片。")
          .font(.caption).foregroundStyle(.secondary)
        Toggle(
          "显示菜单栏图标",
          isOn: Binding(
            get: { actions.statusItem?.isVisible ?? true }, set: { actions.showMenuBar($0) }))
      }
      .padding(16)
    }
    .frame(minWidth: 560, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity)
    .onAppear { m.reload() }
    .onReceive(timer) { _ in m.reload() }
    .onReceive(NotificationCenter.default.publisher(for: .fluxSettingsChanged)) { _ in m.reload() }
  }
}

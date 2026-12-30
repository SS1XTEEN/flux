import SwiftUI
import WidgetKit

struct Entry: TimelineEntry {
  let date = Date()
  let sel: Selection
  let r: Reading?
  let source: String
  let name: String
}
struct Provider: TimelineProvider {
  let i: Int
  func read() -> Entry {
    let c = Selection.load(i)
    let x = Stats.result(slot: i, scope: c.scope, period: c.period)
    return Entry(sel: c, r: x.0, source: x.1, name: Store.cardName(i))
  }
  func placeholder(in context: Context) -> Entry { read() }
  func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
    completion(read())
  }
  func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
    completion(Timeline(entries: [read()], policy: .after(Date().addingTimeInterval(900))))
  }
}
struct MeterWidget: Widget {
  init() { i = 1 }
  init(i: Int) { self.i = i }
  let i: Int
  var body: some WidgetConfiguration {
    StaticConfiguration(
      kind: Store.widgetKind(i), provider: Provider(i: i)
    ) { e in
      Card(
        reading: e.r, slot: i, name: e.name, scope: e.sel.scope, period: e.sel.period,
        source: e.source)
    }.configurationDisplayName(Text(verbatim: "Flux · 卡片 \(i)")).description(
      "显示一个中转站的用量和余额。名称和密钥在 Flux 的设置里管理。"
    ).supportedFamilies([.systemMedium]).contentMarginsDisabled()
  }
}
#if !TESTING
  @main
#endif
// 固定声明 maxCards 个。系统按版本号缓存小组件列表，运行时增减不可靠，所以不做动态列表。
// 增减数量时要同步改这里的个数（编号 1 起的 kind 名字不能变，否则桌面上已有的卡片会失效）
struct AllCards: WidgetBundle {
  var body: some Widget {
    MeterWidget(i: 1)
    MeterWidget(i: 2)
    MeterWidget(i: 3)
    MeterWidget(i: 4)
    MeterWidget(i: 5)
    MeterWidget(i: 6)
    MeterWidget(i: 7)
    MeterWidget(i: 8)
  }
}

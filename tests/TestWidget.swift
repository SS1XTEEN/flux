import SwiftUI
import WidgetKit

// 回归：configurationDisplayName 用字符串插值会在取 body 时崩溃。这里直接取真实 MeterWidget 的 body。
@main struct WidgetCheck {
  @MainActor static func main() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "flux-widget-" + UUID().uuidString)
    Store.folderOverride = tmp
    defer { try? FileManager.default.removeItem(at: tmp) }
    Store.setCardName(2, "站点 %@ B")
    for i in 1...Store.maxCards { _ = MeterWidget(i: i).body }
    _ = AllCards().body
    print("all widget tests passed")
  }
}

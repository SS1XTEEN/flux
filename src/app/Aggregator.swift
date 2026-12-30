import Foundation
import WidgetKit

// 每个卡片槽（=一个中转供应商）独立合计其密钥：用量可加、余额为账户级不累加
enum Aggregator {
  // 合并多密钥的 Reading：缺数据的字段（"—"）不参与求和，全部缺则保留 "—"，不拿 0 充数
  // count=该卡 API 总数；有的 API 没有消费数据时标「部分」
  static func merge(_ rs: [Reading], count: Int) -> Reading {
    var out = [String](repeating: "—", count: 6)
    var sum = [Double](repeating: 0, count: 6)
    var has = [Bool](repeating: false, count: 6)
    var bal = "—"
    for r in rs {
      guard r.values.count == 6 else { continue }
      for i in 0..<6 where r.values[i] != "—" {
        sum[i] += r.number(r.values[i])
        has[i] = true
      }
      if bal == "—" { bal = r.balance }
    }
    if has[0] { out[0] = intText(sum[0]) }
    // 总 Token 直接累加各 API 的总数：有的站只有总数，分项是 —，不能靠分项相加
    if has[1] { out[1] = intText(sum[1]) }
    for i in 2...4 where has[i] { out[i] = intText(sum[i]) }
    if has[5] { out[5] = String(format: "%.4f", sum[5]) }
    // 合计的时间取最旧的一次同步，不能用当前时间把旧数据标成新的
    var m = Reading(at: rs.map { $0.at }.min() ?? 0, balance: bal, values: out)
    if has[5], rs.filter({ $0.values[5] != "—" }).count < count { m.partial = true }
    return m
  }
  static func rebuild() {
    let all = Store.sources
    let cal = Calendar.current
    for slot in 1...Store.maxCards {
      let src = all.filter { $0.slot == slot }
      if src.isEmpty { continue }
      let live = src.compactMap { Store.read(Reading.self, Store.directPrefix($0.id) + ".json") }
        .filter { $0.values.count == 6 && cal.isDateInToday($0.date) }
      if !live.isEmpty { Store.write(merge(live, count: src.count), "Slot\(slot).json") }
      let total = src.compactMap {
        Store.read(Reading.self, Store.directPrefix($0.id) + "Total.json")
      }.filter { $0.values.count == 6 }
      if !total.isEmpty { Store.write(merge(total, count: src.count), "Slot\(slot)Total.json") }
      // 不同日期算出的时段窗口不同，不能相加：只合并最近一天同步过的 API，缺了谁的时段标「部分」
      let stats = src.compactMap {
        Store.read(PeriodStats.self, Store.directPrefix($0.id) + "Periods.json")
      }
      if let last = stats.map({ Stats.dayText($0.date) }).max() {
        let use = stats.filter { Stats.dayText($0.date) == last }
        var per = [String: [Double]]()
        var n = [String: Int]()
        var tok = [String: Double]()  // 各时段的总 Token
        var only = Set<String>()  // 有 API 只提供总数的时段：合计也只能给总数，分项不可知
        for m in use {
          for (k, a) in m.values where a.count == 5 {
            var cur = per[k] ?? [Double](repeating: 0, count: 5)
            for i in 0..<5 { cur[i] += a[i] }
            per[k] = cur
            n[k, default: 0] += 1
            tok[k, default: 0] += m.tokens?[k] ?? (a[1] + a[2] + a[3])
            if m.tokens?[k] != nil { only.insert(k) }
          }
        }
        Store.write(
          PeriodStats(
            at: use.map { $0.at }.min()!, values: per,
            partial: n.filter { $0.value < src.count }.map { $0.key },
            tokens: only.isEmpty ? nil : tok.filter { only.contains($0.key) }),
          "Slot\(slot)Periods.json")
      }
    }
    WidgetCenter.shared.reloadAllTimelines()
  }
}

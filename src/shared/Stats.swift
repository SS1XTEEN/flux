import Foundation

// 时段聚合 + 同步时间。at 用来判断「今日/昨日」等窗口是否仍然有效；values 缺某个时段 = 站点没给，不是 0
struct PeriodStats: Codable {
  var at: Double
  var values: [String: [Double]]
  var partial: [String]? = nil  // 仅卡片合计使用：哪些时段有 API 没数据、未计入
  // 只有 Token 总数的时段（站点分不出输入、输出和缓存）：时段 → 总数。这些时段 values 里的 Token 三项不可用。
  // 旧文件没有这一项，读出来是 nil
  var tokens: [String: Double]? = nil
  var date: Date { Date(timeIntervalSince1970: at / 1000) }
}

enum Stats {
  static let periods = ["今日", "昨日", "近7天", "本月", "累计"]
  static func day(_ n: Int) -> String {
    dayText(Calendar.current.date(byAdding: .day, value: n, to: Date())!)
  }
  static func dayText(_ date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
  }
  // 卡片右下角的同步时间：超过 30 分钟标「旧」，不是今天的带上日期
  static func stamp(_ date: Date, partial: Bool? = nil) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
    return (partial == true ? "部分 " : "") + (Date().timeIntervalSince(date) > 1800 ? "旧 " : "")
      + f.string(from: date)
  }
  // 某天算出的时段聚合，今天是否还能用
  static func usable(_ period: String, computedOn date: Date) -> Bool {
    if Calendar.current.isDateInToday(date) || period == "近7天" || period == "累计" { return true }
    return period == "本月" && dayText(date).prefix(7) == day(0).prefix(7)
  }
  static func blank(_ balance: String, at: Double) -> Reading {
    Reading(at: at, balance: balance, values: Array(repeating: "—", count: 6))
  }
  // tokens 不为空表示只有总数：输入、输出、缓存分不出来，显示 —，不能全算成输入
  static func reading(_ v: [Double], balance: String, at: Double, tokens: Double? = nil) -> Reading
  {
    let parts = tokens == nil
    return Reading(
      at: at, balance: balance,
      values: [
        intText(v[0]), intText(tokens ?? v[1] + v[2] + v[3]), parts ? intText(v[1]) : "—",
        parts ? intText(v[2]) : "—", parts ? intText(v[3]) : "—", String(format: "%.4f", v[4]),
      ])
  }
  // 从 API 返回的完整按天历史现算各时段聚合（[请求,输入,输出,缓存,消费]），
  // daily=nil 表示站点没给按天历史：对应时段不输出，不拿 0 充数。
  static func periods(daily: [(String, [Double])]?, today: Reading?, total: Reading?) -> [String:
    [Double]]
  {
    func v5(_ r: Reading) -> [Double] { [0, 2, 3, 4, 5].map { r.number(r.values[$0]) } }
    func sum(_ filter: (String) -> Bool) -> [Double] {
      var v = [Double](repeating: 0, count: 5)
      for (d, a) in daily ?? [] where a.count == 5 && filter(d) { for i in 0..<5 { v[i] += a[i] } }
      return v
    }
    let t0 = day(0)
    let t1 = day(-1)
    let w = day(-6)
    let m = String(t0.prefix(8)) + "01"
    var out = [String: [Double]]()
    if let t = today { out["今日"] = v5(t) }
    if daily != nil {
      if today == nil { out["今日"] = sum { $0 == t0 } }
      out["昨日"] = sum { $0 == t1 }
      out["近7天"] = sum { $0 >= w && $0 <= t0 }
      out["本月"] = sum { $0 >= m && $0 <= t0 }
    }
    if let t = total { out["累计"] = v5(t) }
    return out
  }
  // 取一张卡片要显示的数据和右下角的标签。scope 是「总计」或某个 API 的名称
  static func result(slot: Int, scope: String, period: String) -> (Reading?, String) {
    let all = Store.sources(slot: slot)
    guard !all.isEmpty else { return (nil, "闲置备用") }
    let keys = scope == "总计" ? all : all.filter { $0.site == scope }
    guard !keys.isEmpty else { return (nil, "暂无记录") }
    let cal = Calendar.current
    let liveFile = scope == "总计" ? "Slot\(slot).json" : Store.directPrefix(keys[0].id) + ".json"
    let live = Store.read(Reading.self, liveFile)
    let liveBal = live?.balance ?? "—"
    if period == "今日", let l = live, l.values.count == 6, cal.isDateInToday(l.date) {
      return (l, stamp(l.date, partial: l.partial))
    }
    let totalFile =
      scope == "总计" ? "Slot\(slot)Total.json" : Store.directPrefix(keys[0].id) + "Total.json"
    if period == "累计", let t = Store.read(Reading.self, totalFile), t.values.count == 6 {
      return (t, (t.partial == true ? "部分 " : "") + "累计")
    }
    let perFile =
      scope == "总计" ? "Slot\(slot)Periods.json" : Store.directPrefix(keys[0].id) + "Periods.json"
    if let agg = Store.read(PeriodStats.self, perFile) {
      // 该数据源只提供部分统计（只有余额和累计消费）：这些时段没有分时数据，不拿 0 充数。
      // 余额也是 —（如不限额的密钥）时，只剩累计消费
      if agg.values.isEmpty {
        return (blank(liveBal, at: agg.at), liveBal == "—" ? "仅累计" : "仅余额")
      }
      // 隔日的「今日/昨日」等已不是当前窗口：显示 — 并标明上次同步时间
      guard usable(period, computedOn: agg.date) else {
        return (blank(liveBal, at: agg.at), stamp(agg.date))
      }
      guard let a = agg.values[period], a.count == 5 else {
        return (blank(liveBal, at: agg.at), "站点未提供")
      }
      return (
        reading(a, balance: liveBal, at: agg.at, tokens: agg.tokens?[period]),
        stamp(agg.date, partial: agg.partial?.contains(period))
      )
    }
    if let l = live { return (blank(l.balance, at: l.at), stamp(l.date)) }
    return (nil, "暂无记录")
  }
}

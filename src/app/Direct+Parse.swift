import Foundation

// 解析中转站的响应。字段结构以 Sub2API 为准，缺字段时尽量保留能用的部分
extension Direct {
  struct Parsed {
    var mode: String?
    var balance: String?
    var today: Reading?
    var total: Reading?
    var daily: [(String, [Double])]
    var hasDaily: Bool  // false=响应没给 daily_usage（未知）；true 且 daily 为空=确实没有用量
  }
  static func money(_ v: Double) -> String { abs(v) < 0.005 ? "0.00" : String(format: "%.2f", v) }
  static func num(_ d: [String: Any], _ names: String...) -> Double? {
    for n in names {
      if let x = d[n] {
        if let v = x as? Double, v.isFinite { return v }
        if let v = x as? Int { return Double(v) }
        if let v = x as? NSNumber, v.doubleValue.isFinite { return v.doubleValue }
        if let s = x as? String, let v = Double(s), v.isFinite { return v }
      }
    }
    return nil
  }
  static func dayReading(_ d: [String: Any], at: Double, balance: String?) -> Reading? {
    let req = num(d, "requests", "total_requests")
    let inp = num(d, "input_tokens")
    let out = num(d, "output_tokens")
    let read = num(d, "cache_read_tokens")
    let write = num(d, "cache_creation_tokens", "cache_write_tokens")
    let cost = num(d, "actual_cost", "total_actual_cost") ?? num(d, "cost")
    guard req != nil || inp != nil || out != nil || cost != nil else { return nil }
    let total = num(d, "total_tokens") ?? ((inp ?? 0) + (out ?? 0) + (read ?? 0) + (write ?? 0))
    func s(_ v: Double?) -> String { v.map { intText($0) } ?? "—" }
    var r = Reading(
      at: at, balance: balance ?? "—",
      values: [
        s(req), intText(total), s(inp), s(out), s((read ?? 0) + (write ?? 0)),
        cost.map { String(format: "%.4f", $0) } ?? "—",
      ])
    r.cacheRead = read.map { intText($0) }
    r.cacheWrite = write.map { intText($0) }
    return r
  }
  static func parse(_ root: [String: Any]) -> Parsed {
    let obj = root["data"] as? [String: Any] ?? root
    let mode = obj["mode"] as? String
    var balance = num(obj, "balance")
    // 订阅模式的 remaining 是订阅额度（-1=不限额），不是钱包余额
    if balance == nil, mode == "unrestricted", obj["subscription"] == nil,
      let r = num(obj, "remaining"), r >= 0
    {
      balance = r
    }
    let at = Date().timeIntervalSince1970 * 1000
    let balStr = balance.map { money($0) }
    let usage = obj["usage"] as? [String: Any]
    let today = (usage?["today"] as? [String: Any]).flatMap {
      dayReading($0, at: at, balance: balStr)
    }
    let total = (usage?["total"] as? [String: Any]).flatMap {
      dayReading($0, at: at, balance: balStr)
    }
    var daily = [(String, [Double])]()
    // sub2api 查询成功但无记录时可能给 null；查询失败时整个字段不出现
    let hasDaily = obj["daily_usage"] is NSNull || obj["daily_usage"] is [[String: Any]]
    if let arr = obj["daily_usage"] as? [[String: Any]] {
      for d in arr {
        guard let date = d["date"] as? String, date.count == 10 else { continue }
        let req = num(d, "requests") ?? 0
        let inp = num(d, "input_tokens") ?? 0
        let out = num(d, "output_tokens") ?? 0
        let read = num(d, "cache_read_tokens") ?? 0
        let write = num(d, "cache_write_tokens", "cache_creation_tokens") ?? 0
        let cost = num(d, "actual_cost") ?? num(d, "cost") ?? 0
        daily.append((date, [req, inp, out, read + write, cost]))
      }
    }
    return Parsed(
      mode: mode, balance: balance.map { money($0) }, today: today, total: total, daily: daily,
      hasDaily: hasDaily)
  }
}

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
  static func cost(_ v: Double) -> String { String(format: "%.4f", v) }
  static func object(_ data: Data) -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
  }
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
  // 账户模式的用量行（按小时、按模型）按本地时区归到天，每天 [请求, 总 Token, 0, 0, 消费]。
  // Token 只有总数，暂放在「输入」位，由调用方在求出各时段后挪到 PeriodStats.tokens
  static func dailyRows(_ rows: [[String: Any]], perUnit: Double) -> [(String, [Double])] {
    var byDay = [String: [Double]]()
    var dayOf = [Double: String]()  // 同一小时有每个模型的一行，日期只算一次：建日期格式化器很慢
    for r in rows {
      guard let t = num(r, "created_at") else { continue }
      let day = dayOf[t] ?? Stats.dayText(Date(timeIntervalSince1970: t))
      dayOf[t] = day
      var a = byDay[day] ?? [0, 0, 0, 0, 0]
      a[0] += num(r, "count") ?? 0
      a[1] += num(r, "token_used") ?? 0
      a[4] += (num(r, "quota") ?? 0) / perUnit
      byDay[day] = a
    }
    return byDay.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
  }
  // New API 一类站点的金额单位：换成美元要除以的数。字段名带 usd 的金额也不一定是美元，要看 /api/status：
  // quota_display_type 为 CNY 除以汇率，TOKENS 除以每美元的额度数，其他值就是美元；
  // One API 系没有这个字段，看 display_in_currency，false 除以每美元的额度数。查不到返回 nil，不能猜成美元
  static func billingDivisor(_ status: [String: Any]) -> Double? {
    guard let d = status["data"] as? [String: Any] else { return nil }
    func positive(_ k: String) -> Double? { num(d, k).flatMap { $0 > 0 ? $0 : nil } }
    if let type = d["quota_display_type"] as? String {
      return type == "CNY"
        ? positive("usd_exchange_rate") : type == "TOKENS" ? positive("quota_per_unit") : 1
    }
    if let inCurrency = d["display_in_currency"] as? Bool {
      return inCurrency ? 1 : positive("quota_per_unit")
    }
    return nil
  }
  // 账单接口的两个数换算成余额和累计消费（美元）。limit 是额度上限（剩余 + 已用），usage 是已用的 100 倍，两者同一单位。
  // 不限额的密钥，上限固定返回 1 亿，这不是余额，余额为 nil。必须在换算前用「等于」判断：按 TOKENS 计的真实额度可能更大
  static func billing(limit: Double, usage: Double, divisor: Double) -> (
    balance: Double?, used: Double
  ) {
    let used = usage / 100
    return (limit == 100_000_000 ? nil : (limit - used) / divisor, used / divisor)
  }
}

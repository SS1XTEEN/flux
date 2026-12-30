import Foundation

@main struct Check {
  static func main() {
    // 1. 钱包模式完整样本（字段结构与 Sub2API 一致，数值是虚构的）
    let wallet =
      #"{"mode":"unrestricted","isValid":true,"planName":"钱包余额","remaining":20.5,"unit":"USD","balance":20.5,"usage":{"today":{"requests":120,"input_tokens":2000000,"output_tokens":80000,"cache_creation_tokens":0,"cache_read_tokens":8000000,"total_tokens":10080000,"cost":5.0,"actual_cost":1.25004},"total":{"requests":500,"input_tokens":5000000,"output_tokens":200000,"cache_creation_tokens":0,"cache_read_tokens":20000000,"total_tokens":25200000,"cost":20.0,"actual_cost":4.5}},"daily_usage":[{"date":"2026-01-02","requests":120,"input_tokens":2000000,"output_tokens":80000,"cache_read_tokens":8000000,"cache_write_tokens":0,"total_tokens":10080000,"cost":5.0,"actual_cost":1.25004}]}"#
    let p = Direct.parse(Data(wallet.utf8).jsonRoot())
    precondition(p.balance == "20.50", "余额解析")
    precondition(p.mode == "unrestricted")
    guard let t = p.today else { fatalError("today 解析失败") }
    precondition(
      t.values == ["120", "10080000", "2000000", "80000", "8000000", "1.2500"],
      "today 值: \(t.values)")
    precondition(t.cacheRead == "8000000")
    precondition(t.cacheHit.contains("80.0"), "命中率: \(t.cacheHit)")
    precondition(p.total?.values[0] == "500")
    precondition(p.daily.count == 1 && p.daily[0].0 == "2026-01-02")
    precondition(
      p.daily[0].1 == [120, 2_000_000, 80000, 8_000_000, 1.25004], "daily 值: \(p.daily[0].1)")
    // 2. quota 模式：额度不能冒充钱包余额
    let quota =
      #"{"mode":"quota_limited","isValid":true,"status":"active","quota":{"limit":10,"used":2,"remaining":8,"unit":"USD"},"remaining":8,"unit":"USD","usage":{"today":{"requests":5,"input_tokens":100,"output_tokens":50,"cache_read_tokens":0,"cache_creation_tokens":0,"total_tokens":150,"actual_cost":0.2}}}"#
    let q = Direct.parse(Data(quota.utf8).jsonRoot())
    precondition(q.balance == nil, "quota 模式不应产生钱包余额")
    precondition(q.today?.values[0] == "5")
    // 3. 缺 usage 时保留 daily 等可用部分
    let partial =
      #"{"mode":"unrestricted","balance":1.0,"daily_usage":[{"date":"2026-12-25","requests":0,"input_tokens":0,"output_tokens":0,"cache_read_tokens":0,"cache_write_tokens":0,"total_tokens":0,"cost":0,"actual_cost":0}]}"#
    let pa = Direct.parse(Data(partial.utf8).jsonRoot())
    precondition(pa.today == nil && pa.daily.count == 1 && pa.balance == "1.00")
    // 4. total_tokens 与分量不一致时不整体丢弃，优先平台值
    let mismatch =
      #"{"usage":{"today":{"requests":1,"input_tokens":10,"output_tokens":5,"cache_read_tokens":0,"cache_creation_tokens":0,"total_tokens":999,"actual_cost":0.01}}}"#
    let mm = Direct.parse(Data(mismatch.utf8).jsonRoot())
    precondition(mm.today?.values[1] == "999")
    // 5. 旧缓存兼容解码
    let legacy = #"{"at":1700000000000,"balance":"20.50","values":["0","0","0","0","0","0.0000"]}"#
    let lr = try! JSONDecoder().decode(Reading.self, from: Data(legacy.utf8))
    precondition(lr.cacheRead == nil && lr.cacheHit == "缓存命中 —")
    // 6. 空响应不崩溃
    let empty = Direct.parse(Data("{}".utf8).jsonRoot())
    precondition(empty.today == nil && empty.daily.isEmpty)
    // 7. 字段缺失显示 — 而不是 0
    let sparse = #"{"usage":{"today":{"requests":3,"actual_cost":0.5}}}"#
    let sp = Direct.parse(Data(sparse.utf8).jsonRoot())
    precondition(sp.today?.values[2] == "—" && sp.today?.values[5] == "0.5000")
    // 8. 时段聚合：从完整历史现算（日期相对今天构造，避免跨日失效）
    let t1 = Stats.day(-1)
    let t6 = Stats.day(-6)
    let mStart = String(Stats.day(0).prefix(8)) + "01"
    let rows8 = [
      (t1, [120, 2_000_000, 80000, 8_000_000, 1.25]), (t6, [2, 100, 10, 0, 0.01209]),
    ]
    let per8 = Stats.periods(
      daily: rows8, today: nil,
      total: Stats.reading([500, 5_000_000, 200000, 20_000_000, 4.5], balance: "—", at: 0))
    precondition(per8["近7天"]?[0] == 122, "近7天请求: \(String(describing:per8["近7天"]))")
    precondition(per8["昨日"]?[0] == 120, "昨日请求: \(String(describing:per8["昨日"]))")
    precondition(per8["累计"]?[0] == 500, "累计读total")
    let expMonth = rows8.filter { $0.0 >= mStart }.reduce(0.0) { $0 + $1.1[0] }
    precondition(per8["本月"]?[0] == expMonth, "本月请求: \(String(describing:per8["本月"]))")
    // 9. 超大/非有限数字不崩溃，显示 —
    let huge = Direct.parse([
      "usage": ["today": ["requests": 1e30, "input_tokens": 5.0, "actual_cost": 1.0]]
    ])
    precondition(
      huge.today?.values[0] == "—" && huge.today?.values[2] == "5",
      "\(String(describing:huge.today))")
    precondition(
      Stats.reading([1e30, 1, 2, 3, 0.5], balance: "—", at: 0).values == [
        "—", "6", "1", "2", "3", "0.5000",
      ])
    precondition(intText(.infinity) == "—" && intText(.nan) == "—" && intText(-3.9) == "-3")
    precondition(Direct.num(["x": NSNumber(value: Double.infinity)], "x") == nil)
    // 10. 接口地址校验：坏地址返回 nil，不进入请求
    for bad in [
      "", "  ", "https://api.example.com:80a", "https://[bad", "ftp://a.example",
      "https://a.example?x=1", "https://a.example#f", "https://a b.example", "https://",
    ] {
      precondition(
        Direct.normalizeEndpoint(bad) == nil,
        "应拒绝: \(bad) -> \(String(describing:Direct.normalizeEndpoint(bad)))")
    }
    precondition(Direct.normalizeEndpoint(" https://a.example/v1/ ") == "https://a.example/v1")
    precondition(Direct.normalizeEndpoint("httpbin.org") == "https://httpbin.org")
    precondition(Direct.normalizeEndpoint("a.example:8443") == "https://a.example:8443")
    precondition(Direct.shared.request("https://[bad", "/v1/usage", "k") == nil)
    // 11. 订阅额度不能冒充钱包余额；旧版无 balance 的钱包响应仍取 remaining
    precondition(
      Direct.parse([
        "mode": "unrestricted", "remaining": -1.0, "subscription": ["daily_usage_usd": 1.0],
      ]).balance == nil)
    precondition(
      Direct.parse([
        "mode": "unrestricted", "remaining": 8.0, "subscription": ["daily_usage_usd": 1.0],
      ]).balance == nil)
    precondition(Direct.parse(["mode": "unrestricted", "remaining": 8.0]).balance == "8.00")
    // 12. 按天历史：缺字段=未知；null 或空数组=确实没有用量
    precondition(
      !Direct.parse([:]).hasDaily && Direct.parse(["daily_usage": NSNull()]).hasDaily
        && Direct.parse(["daily_usage": [[String: Any]]()]).hasDaily)
    let unknown = Stats.periods(
      daily: nil, today: Stats.reading([5, 1, 1, 0, 0.2], balance: "—", at: 0), total: nil)
    precondition(unknown.keys.sorted() == ["今日"], "\(unknown)")
    precondition(Stats.periods(daily: [], today: nil, total: nil)["近7天"] == [0, 0, 0, 0, 0])
    // 13. 31 天窗口（含当天），31 日也能覆盖到 1 日
    precondition(Direct.usagePath.contains("days=31&"))
    // 14. New API 一类站点的金额单位：查不到就是 nil，不能猜成美元
    func unit(_ json: String) -> Double? { Direct.billingDivisor(Data(json.utf8).jsonRoot()) }
    precondition(unit(#"{"data":{"quota_display_type":"USD","quota_per_unit":500000}}"#) == 1)
    precondition(unit(#"{"data":{"quota_display_type":"CNY","usd_exchange_rate":7.2}}"#) == 7.2)
    precondition(
      unit(#"{"data":{"quota_display_type":"TOKENS","quota_per_unit":500000}}"#) == 500000)
    precondition(unit(#"{"data":{"display_in_currency":false,"quota_per_unit":500000}}"#) == 500000)
    precondition(unit(#"{"data":{"display_in_currency":true}}"#) == 1)
    // 有类型却缺汇率、没有任何单位字段、没有 data：都查不到
    for bad in [
      #"{"data":{"quota_display_type":"CNY"}}"#,
      #"{"data":{"quota_display_type":"TOKENS","quota_per_unit":0}}"#,
      #"{"data":{"quota_per_unit":500000}}"#, #"{"success":false}"#, "{}",
    ] { precondition(unit(bad) == nil, bad) }
    // 15. 账单换算：余额 = 上限 − 已用；上限恰为 1 亿是不限额的密钥，余额为 nil，累计消费仍有效
    let usd = Direct.billing(limit: 50, usage: 1000, divisor: 1)
    precondition(usd.balance == 40 && usd.used == 10)
    let cny = Direct.billing(limit: 400, usage: 8000, divisor: 8)
    precondition(cny.balance == 40 && cny.used == 10)
    let unlimited = Direct.billing(limit: 100_000_000, usage: 1000, divisor: 1)
    precondition(unlimited.balance == nil && unlimited.used == 10)
    // 按 TOKENS 计的真实额度可以比 1 亿大，不是不限额；换算前恰为 1 亿才是不限额
    let big = Direct.billing(limit: 125_000_000, usage: 500_000_000, divisor: 500_000)
    precondition(big.balance == 240 && big.used == 10, "\(big)")
    precondition(Direct.billing(limit: 100_000_000, usage: 0, divisor: 500_000).balance == nil)
    // 16. 公开接口不带授权头，其余带
    let open = Direct.shared.request("https://a.example", "/api/status", nil)
    precondition(open?.value(forHTTPHeaderField: "Authorization") == nil)
    let closed = Direct.shared.request("https://a.example", "/x", "k")
    precondition(closed?.value(forHTTPHeaderField: "Authorization") == "Bearer k")
    precondition(closed?.value(forHTTPHeaderField: "New-Api-User") == nil)
    let account = Direct.shared.request("https://a.example", "/x", "tok", user: 7)
    precondition(account?.value(forHTTPHeaderField: "New-Api-User") == "7")
    // 17. 账户模式的用量行（按小时、按模型）按本地时区归到天，Token 只有总数
    let midnight = Calendar.current.startOfDay(for: Date()).timeIntervalSince1970
    let rows: [[String: Any]] = [
      ["created_at": midnight + 3600, "count": 2, "quota": 5000, "token_used": 100],
      ["created_at": midnight + 7200, "count": 3, "quota": 10000, "token_used": 50],
      ["created_at": midnight - 3600, "count": 1, "quota": 500_000, "token_used": 7],
      ["count": 9],  // 没有时间的行忽略
    ]
    let daily = Direct.dailyRows(rows, perUnit: 500_000)
    precondition(daily.map { $0.0 } == [Stats.day(-1), Stats.day(0)], "\(daily.map { $0.0 })")
    precondition(daily[0].1 == [1, 7, 0, 0, 1], "\(daily[0].1)")
    precondition(daily[1].1[0] == 5 && daily[1].1[1] == 150 && abs(daily[1].1[4] - 0.03) < 1e-9)
    // 同一小时有多个模型的行：每行都要累加，不能因为日期只算一次就丢掉或重复
    let sameHour: [[String: Any]] = (0..<5).map {
      ["created_at": midnight + 3600, "count": $0 + 1, "quota": 5000, "token_used": 10]
    }
    let merged = Direct.dailyRows(sameHour, perUnit: 500_000)
    precondition(merged.count == 1 && merged[0].1[0] == 15 && merged[0].1[1] == 50, "\(merged)")
    print("all parse tests passed")
  }
}
extension Data {
  func jsonRoot() -> [String: Any] {
    (try? JSONSerialization.jsonObject(with: self)) as? [String: Any] ?? [:]
  }
}

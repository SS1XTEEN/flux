import Foundation
import Network

// 端到端：在本机开一个假中转站，走完整的「请求 → 解析 → 落盘 → 卡片取数」。不访问外网，数据写在临时目录
@main struct SyncCheck {
  static var hits = [String]()
  static var users = [String]()  // 与 hits 一一对应：每个请求带的 New-Api-User，没带是空串
  static let queue = DispatchQueue(label: "fake-relay")

  static func usage(_ n: Int) -> String {
    let day = Stats.day(0)
    return """
      {"mode":"unrestricted","isValid":true,"balance":9.5,"usage":{
      "today":{"requests":\(n),"input_tokens":100,"output_tokens":50,"actual_cost":0.5},
      "total":{"requests":500,"input_tokens":1,"output_tokens":1,"actual_cost":4.5}},
      "daily_usage":[{"date":"\(day)","requests":\(n),"actual_cost":0.5}]}
      """
  }
  // New API 一类站点：用路径前缀选场景（/api/status 不带密钥，没法用密钥区分）；有效的密钥是 new。
  // 各场景的额度都折合 50 美元、已用 10 美元，所以换算后余额都是 40
  static func newapi(_ path: String, _ key: String) -> (Int, String, Double)? {
    let scenes = ["usd", "cny", "tokens", "oneapi", "nolimit", "error", "nounit"]
    guard let scene = scenes.first(where: { path.hasPrefix("/\($0)/") }) else { return nil }
    let sub = String(path.dropFirst(scene.count + 1))
    if sub.hasPrefix("/v1/usage") || sub.hasPrefix("/v1/user/balance") { return (404, "{}", 0) }
    if sub == "/api/status" {
      switch scene {
      case "cny":
        return (
          200,
          #"{"success":true,"data":{"quota_display_type":"CNY","usd_exchange_rate":8,"quota_per_unit":500000}}"#,
          0
        )
      case "tokens":
        return (200, #"{"data":{"quota_display_type":"TOKENS","quota_per_unit":500000}}"#, 0)
      case "oneapi":
        return (200, #"{"data":{"display_in_currency":false,"quota_per_unit":500000}}"#, 0)
      case "nounit": return (200, #"{"success":false,"message":"x"}"#, 0)
      default: return (200, #"{"data":{"quota_display_type":"USD","quota_per_unit":500000}}"#, 0)
      }
    }
    guard key == "new" else { return (401, #"{"error":{"message":"无效的令牌"}}"#, 0) }
    let (limit, usage) =
      scene == "cny"
      ? ("400", "8000")
      : scene == "tokens" || scene == "oneapi"
        ? ("25000000", "500000000") : scene == "nolimit" ? ("100000000", "1000") : ("50", "1000")
    if sub.hasPrefix("/v1/dashboard/billing/subscription") {
      if scene == "error" { return (200, #"{"error":{"message":"x"}}"#, 0) }
      return (200, #"{"object":"billing_subscription","hard_limit_usd":\#(limit)}"#, 0)
    }
    if sub.hasPrefix("/v1/dashboard/billing/usage") {
      return (200, #"{"object":"list","total_usage":\#(usage)}"#, 0)
    }
    return (404, "{}", 0)
  }
  // 用量行的时间：从 31 天窗口起点起，每小时一行，到测试开始时为止。启动后固定不变，假站点和期望值用同一批
  static let hourlyRows: [Int] = {
    let cal = Calendar.current
    let from = cal.startOfDay(for: cal.date(byAdding: .day, value: -30, to: Date())!)
    return Array(
      stride(
        from: Int(from.timeIntervalSince1970), through: Int(Date().timeIntervalSince1970), by: 3600)
    )
  }()
  // 账户模式：令牌 tok 加用户 ID 7 有效。余额 40 美元、已用 10 美元、累计请求 777；
  // 每个用量行是 1 次请求、5000 额度（0.01 美元）、100 Token。场景用路径前缀选：
  // acct 正常，acct-old 令牌错误时返回 200 + success:false，acct-off 统计没开，acct-404 没有用量接口；
  // 用量接口的临时故障：acct-500 返回 500，acct-429 返回 429，acct-net 直接断开连接，
  // acct-late 第一段正常、第二段返回 500
  static func account(_ path: String, _ key: String, _ user: String) -> (Int, String, Double)? {
    let scenes = [
      "acct", "acct-old", "acct-off", "acct-404", "acct-500", "acct-429", "acct-net", "acct-late",
    ]
    guard let scene = scenes.first(where: { path.hasPrefix("/\($0)/") }) else { return nil }
    let sub = String(path.dropFirst(scene.count + 1))
    if sub == "/api/status" {
      let on = scene == "acct-off" ? "false" : "true"
      return (
        200, #"{"success":true,"data":{"quota_per_unit":500000,"enable_data_export":\#(on)}}"#, 0
      )
    }
    guard key == "tok" && user == "7" else {
      let body = #"{"success":false,"message":"无效的令牌"}"#
      return scene == "acct-old" ? (200, body, 0) : (401, body, 0)
    }
    if sub == "/api/user/self" {
      return (
        200,
        #"{"success":true,"data":{"quota":20000000,"used_quota":5000000,"request_count":777}}"#, 0
      )
    }
    if sub.hasPrefix("/api/data/self"), scene != "acct-404", let (a, b) = span(sub) {
      switch scene {
      case "acct-500": return (500, "{}", 0)
      case "acct-429": return (429, "{}", 0)
      case "acct-net": return (0, "", 0)  // 状态码 0：不回复，直接断开
      case "acct-late" where b >= hourlyRows.last!: return (500, "{}", 0)  // 第二段才出错
      default: break
      }
      let rows = hourlyRows.filter { $0 >= a && $0 <= b }.map {
        #"{"created_at":\#($0),"model_name":"m","count":1,"quota":5000,"token_used":100}"#
      }
      return (200, #"{"success":true,"data":[\#(rows.joined(separator: ","))]}"#, 0)
    }
    return (404, "{}", 0)
  }
  // 从请求（可带前面的「密钥 」）里取出查询的起止时间
  static func span(_ request: String) -> (Int, Int)? {
    let path = request.split(separator: " ").last.map(String.init) ?? ""
    let q = URLComponents(string: "http://x" + path)?.queryItems ?? []
    func value(_ n: String) -> Int? { Int(q.first { $0.name == n }?.value ?? "") }
    guard let a = value("start_timestamp"), let b = value("end_timestamp") else { return nil }
    return (a, b)
  }
  // 用密钥决定假站点的行为：状态码、响应体、延迟
  static func answer(_ path: String, _ key: String, _ user: String) -> (Int, String, Double) {
    if let r = newapi(path, key) { return r }
    if let r = account(path, key, user) { return r }
    if path.contains("/user/balance") {
      return key == "balance-only" ? (200, #"{"balance":12.5,"used":3.0}"#, 0) : (404, "{}", 0)
    }
    switch key {
    case "good": return (200, usage(path.hasPrefix("/b/") ? 8 : 5), 0)
    case "slow-bad": return (401, "{}", 1)
    case "subscription":
      return (
        200,
        #"{"mode":"unrestricted","isValid":true,"remaining":-1,"subscription":{},"usage":{"today":{"requests":3,"actual_cost":0.1}}}"#,
        0
      )
    case "empty": return (200, #"{"success":false}"#, 0)
    case "balance-only": return (404, "{}", 0)
    default: return (401, "{}", 0)
    }
  }
  static func serve() -> NWListener {
    let local = NWParameters.tcp
    local.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let server = try! NWListener(using: local)
    server.newConnectionHandler = { c in
      c.start(queue: queue)
      c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
        let text = String(decoding: data ?? Data(), as: UTF8.self)
        let path = text.split(separator: " ").dropFirst().first.map(String.init) ?? ""
        let key =
          text.components(separatedBy: "\r\n")
          .first { $0.lowercased().hasPrefix("authorization:") }?
          .components(separatedBy: "Bearer ").last ?? ""
        let user =
          text.components(separatedBy: "\r\n")
          .first { $0.lowercased().hasPrefix("new-api-user:") }?
          .components(separatedBy: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
        DispatchQueue.main.async {
          hits.append(key + " " + path)
          users.append(user)
        }
        let (code, body, delay) = answer(path, key, user)
        guard code != 0 else { return c.cancel() }
        let reply =
          "HTTP/1.1 \(code) X\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        queue.asyncAfter(deadline: .now() + delay) {
          c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
        }
      }
    }
    server.start(queue: queue)
    return server
  }

  static let sync = Direct.shared
  static func spin(_ seconds: Double) {
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }
  static func wait(_ done: () -> Bool) {
    let end = Date().addingTimeInterval(5)
    while !done() && Date() < end { spin(0.05) }
  }
  static func stage() -> String { Direct.readDiag(1)?.stage ?? "none" }
  static func use(_ key: String) {
    Direct.saveKey(1, key)
    sync.restart(1)
    wait { stage() != "none" && !sync.busy.contains(1) }
  }
  static func card(_ period: String) -> (Reading?, String) {
    Stats.result(slot: 1, scope: "总计", period: period)
  }
  static func check(_ name: String, _ ok: Bool) {
    precondition(ok, "\(name)：\(String(describing: Direct.readDiag(1))) \(card("今日"))")
    print("ok", name)
  }

  static func main() {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "flux-sync-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    Store.folderOverride = tmp
    precondition(Store.folder == tmp, "数据目录未重定向，拒绝继续")
    defer { try? FileManager.default.removeItem(at: tmp) }

    let server = serve()
    wait { (server.port?.rawValue ?? 0) != 0 }
    let root = "http://127.0.0.1:\(server.port!.rawValue)"
    Store.write([KeySource(id: 1, site: "A", base: root)], "Sources.json")
    Store.setEndpoint(1, root)

    use("bad")
    check("错误密钥：提示密钥被拒绝", stage() == "auth" && sync.status.title == "A：密钥被拒绝")
    use("good")
    check("换成正确密钥：立即显示新结果", stage() == "ok" && card("今日").0?.values[0] == "5")
    check("请求天数为 31", hits.last?.contains("days=31&") == true)

    Direct.saveKey(1, "slow-bad")
    sync.restart(1)
    spin(0.2)
    use("good")
    spin(1.5)
    check(
      "旧请求晚到：不覆盖新结果",
      hits.contains { $0.hasPrefix("slow-bad") } && stage() == "ok" && !sync.busy.contains(1))

    Store.setEndpoint(1, root + "/b")
    sync.restart(1)
    wait { card("今日").0?.values[0] == "8" }
    check("换接口地址：立即按新地址同步", card("今日").0?.values[0] == "8")
    use("empty")
    check(
      "HTTP 200 但没有数据：报错并保留上次数据",
      stage() == "parse" && card("今日").0?.values[0] == "8")

    Store.setEndpoint(1, "https://api.example.com:80a")
    sync.restart(1)
    check(
      "存有坏地址：不崩溃，约 5 分钟后才重试",
      stage() == "config" && (sync.next[1] ?? .distantPast).timeIntervalSinceNow > 280)
    let before = hits.count
    Store.setEndpoint(1, "")
    sync.restart(1)
    spin(0.5)
    check("清空接口地址：停止请求并提示未设置", stage() == "config" && hits.count == before)

    Store.setEndpoint(1, root)
    use("subscription")
    check(
      "订阅站点：余额显示 —",
      stage() == "ok" && card("今日").0?.balance == "—" && card("今日").0?.values[0] == "3")
    use("balance-only")
    check(
      "只有余额的站点：显示余额，用量为 —",
      stage() == "ok" && card("今日").0?.balance == "12.50" && card("近7天").1 == "仅余额")
    let asked = hits.count
    sync.forcePoll()
    wait { hits.count > asked }
    check("只有余额的站点：记住类型，不再先问 /v1/usage", hits.last?.contains("/v1/user/balance") == true)

    // New API、One API 一类站点：余额和累计消费来自账单接口
    func scene(_ name: String, _ key: String = "new") {
      Store.setEndpoint(1, root + "/" + name)
      use(key)
    }
    scene("usd")
    check(
      "账单站（美元）：余额和累计消费正确，标「仅余额」",
      stage() == "ok" && Direct.readDiag(1)?.mode == "billing" && card("今日").0?.balance == "40.00"
        && card("累计").0?.values[5] == "10.0000" && card("近7天").1 == "仅余额")
    check(
      "账单站：/api/status 不带密钥，账单接口带",
      hits.contains(" /usd/api/status")
        && !hits.contains { $0.hasSuffix("/api/status") && !$0.hasPrefix(" ") }
        && hits.contains("new /usd/v1/dashboard/billing/subscription"))
    for name in ["cny", "tokens", "oneapi"] {
      scene(name)
      check(
        "账单站（\(name)）：换算成美元",
        stage() == "ok" && card("今日").0?.balance == "40.00"
          && card("累计").0?.values[5] == "10.0000")
    }
    scene("nolimit")
    check(
      "不限额的密钥：余额 —，累计正确，标「仅累计」",
      stage() == "ok" && card("今日").0?.balance == "—" && card("累计").0?.values[5] == "10.0000"
        && card("近7天").1 == "仅累计")
    scene("usd")
    for name in ["error", "nounit"] {
      scene(name)
      check(
        "账单站（\(name)）：同步失败，旧数据保留",
        stage() == "parse" && card("今日").0?.balance == "40.00"
          && card("累计").0?.values[5] == "10.0000")
      scene("usd")
    }
    scene("usd", "bad")
    check(
      "账单站密钥错误：提示密钥被拒绝，不被前面的 404 盖住",
      stage() == "auth" && sync.status.title == "A：密钥被拒绝" && card("今日").0?.balance == "40.00")
    scene("usd")
    let known = hits.count
    sync.forcePoll()
    wait { hits.count >= known + 3 && !sync.busy.contains(1) }
    check(
      "账单站：记住类型，第二次同步不再请求 /v1/usage",
      hits.count == known + 3 && hits[known...].allSatisfy { !$0.contains("/v1/usage") })

    // 账户模式：系统访问令牌 tok 加用户 ID 7，看整个账户的余额和各时段用量
    func account(_ name: String, _ token: String = "tok") {
      Store.setEndpoint(1, root + "/" + name)
      sync.replaceKey(1, token, user: 7)
      wait { stage() != "none" && !sync.busy.contains(1) }
    }
    // 期望值按同一批用量行在本地算：每行 1 次请求、100 Token、0.01 美元
    let days = hourlyRows.map { Stats.dayText(Date(timeIntervalSince1970: TimeInterval($0))) }
    let today = Stats.day(0)
    let month = String(today.prefix(8)) + "01"
    let counts: [(String, Int)] = [
      ("今日", days.filter { $0 == today }.count), ("昨日", days.filter { $0 == Stats.day(-1) }.count),
      ("近7天", days.filter { $0 >= Stats.day(-6) && $0 <= today }.count),
      ("本月", days.filter { $0 >= month && $0 <= today }.count),
    ]
    func shows(_ period: String, _ n: Int) -> Bool {
      guard let v = card(period).0?.values else { return false }
      return v[0] == String(n) && v[1] == String(100 * n) && Array(v[2...4]) == ["—", "—", "—"]
        && v[5] == String(format: "%.4f", Double(n) / 100)
    }
    account("acct")
    check(
      "账户模式：余额和各时段用量正确，Token 只有总数，输入输出缓存为 —",
      stage() == "ok" && Direct.readDiag(1)?.mode == "account" && card("今日").0?.balance == "40.00"
        && counts.allSatisfy { shows($0.0, $0.1) }
        && card("累计").0?.values == ["777", "—", "—", "—", "—", "10.0000"])
    let status = hits.firstIndex { $0 == " /acct/api/status" }
    let mine = hits.firstIndex { $0 == "tok /acct/api/user/self" }
    let data = hits.indices.filter { hits[$0].contains("/acct/api/data/self") }
    check(
      "账户模式：令牌和用户 ID 正确，/api/status 不带令牌，不再探测 /v1/",
      status.map { users[$0] == "" } == true && mine.map { users[$0] == "7" } == true
        && data.allSatisfy { hits[$0].hasPrefix("tok ") && users[$0] == "7" }
        && hits.allSatisfy { !$0.hasSuffix("/api/status") || $0.hasPrefix(" ") }
        && !hits.contains { $0.contains("/acct/v1/") })
    let spans = data.compactMap { span(hits[$0]) }
    check(
      "账户模式：窗口超过 30 天，分两次查，首尾相接",
      spans.count == 2 && spans[1].0 == spans[0].1 + 1
        && spans.allSatisfy { $0.1 - $0.0 < 30 * 86400 } && spans[1].1 - spans[0].0 > 30 * 86400)
    account("acct", "bad")
    check(
      "账户模式令牌错误（HTTP 401）：提示密钥被拒绝，旧数据保留",
      stage() == "auth" && sync.status.title == "A：密钥被拒绝" && card("今日").0?.balance == "40.00"
        && counts.allSatisfy { shows($0.0, $0.1) })
    account("acct-old", "bad")
    check(
      "账户模式令牌错误（HTTP 200 加 success:false）：同样提示，旧数据保留",
      stage() == "auth" && sync.status.title == "A：密钥被拒绝" && card("今日").0?.balance == "40.00"
        && counts.allSatisfy { shows($0.0, $0.1) })
    // 用量接口临时故障（5xx、429、网络错误）：不是「没有」，这次同步算失败，保留旧数据，如实报原因。
    // 此时数据还是上面第一次同步的结果
    let flaky: [(String, String, Int, String, Double)] = [
      ("acct-500", "http", 500, "A：HTTP 500", 280), ("acct-late", "http", 500, "A：HTTP 500", 280),
      ("acct-429", "http", 429, "A：HTTP 429", 1700), ("acct-net", "network", 0, "A：网络错误", 280),
    ]
    for (name, kind, http, title, backoff) in flaky {
      account(name)
      check(
        "账户模式用量接口临时故障（\(name)）：同步失败，如实报原因，保留旧数据",
        stage() == kind && Direct.readDiag(1)?.http == http && sync.status.title == title
          && (sync.next[1] ?? .distantPast).timeIntervalSinceNow > backoff
          && card("今日").0?.balance == "40.00" && counts.allSatisfy { shows($0.0, $0.1) }
          && card("累计").0?.values[5] == "10.0000")
    }
    let dataCalls = { (name: String) in hits.filter { $0.contains("/\(name)/api/data/self") }.count
    }
    check("第一段就失败：不再查第二段；第二段失败：也算整次失败", dataCalls("acct-500") == 1 && dataCalls("acct-late") == 2)
    for name in ["acct-off", "acct-404"] {
      account(name)
      check(
        "账户模式（\(name)）：余额和累计正常，时段为 —",
        stage() == "ok" && card("今日").0?.balance == "40.00"
          && card("累计").0?.values[5] == "10.0000"
          && card("今日").0?.values == Array(repeating: "—", count: 6)
          && card("近7天").0?.values == Array(repeating: "—", count: 6) && card("近7天").1 == "仅余额")
    }
    Store.setEndpoint(1, root + "/usd")
    sync.replaceKey(1, "new", user: nil)
    wait { stage() != "none" && !sync.busy.contains(1) }
    check(
      "退回 sk- 密钥：清掉用户 ID，恢复账单站的行为",
      stage() == "ok" && Direct.readDiag(1)?.mode == "billing" && Store.sources[0].user == nil
        && card("今日").0?.balance == "40.00" && card("近7天").1 == "仅余额")
    print("all sync tests passed")
  }
}

import Foundation
import Network

// 端到端：在本机开一个假中转站，走完整的「请求 → 解析 → 落盘 → 卡片取数」。不访问外网，数据写在临时目录
@main struct SyncCheck {
  static var hits = [String]()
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
  // 用密钥决定假站点的行为：状态码、响应体、延迟
  static func answer(_ path: String, _ key: String) -> (Int, String, Double) {
    if let r = newapi(path, key) { return r }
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
        DispatchQueue.main.async { hits.append(key + " " + path) }
        let (code, body, delay) = answer(path, key)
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
    print("all sync tests passed")
  }
}

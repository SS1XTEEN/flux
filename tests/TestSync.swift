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
  // 用密钥决定假站点的行为：状态码、响应体、延迟
  static func answer(_ path: String, _ key: String) -> (Int, String, Double) {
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
    print("all sync tests passed")
  }
}

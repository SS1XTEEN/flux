import Cocoa

extension Notification.Name {
  static let fluxSettingsChanged = Notification.Name("fluxSettingsChanged")
}

// 直接请求各中转站的用量接口：调度、请求、落盘。所有状态只在主线程读写
final class Direct: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  static let shared = Direct()
  static let version =
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
  let status = NSMenuItem(title: "还没有添加 API", action: nil, keyEquivalent: "")
  var busy = Set<Int>()
  var next = [Int: Date]()
  // 每次换密钥/换地址/删除都让该 API 的代号 +1；进行中的旧请求返回时代号对不上就丢弃
  var generation = [Int: Int]()
  func supersede(_ id: Int) {
    generation[id, default: 0] += 1
    busy.remove(id)
    next[id] = nil
  }
  // 诊断里记着上次探测到的站点类型，换密钥/换地址后要重新探测，故一并清掉
  func restart(_ id: Int) {
    supersede(id)
    try? FileManager.default.removeItem(at: Store.url(Self.diagFile(id)))
    fetch(id)
  }
  // 请求返回时先问一句：这个请求是否仍然有效
  func current(_ id: Int, _ gen: Int) -> Bool { generation[id, default: 0] == gen }

  static func readKey(_ id: Int) -> String? {
    let k = Store.keys[id] ?? ""
    return k.isEmpty ? nil : k
  }
  static func saveKey(_ id: Int, _ key: String) {
    var k = Store.keys
    k[id] = key
    Store.writeKeys(k)
  }
  static func deleteKey(_ id: Int) {
    var k = Store.keys
    k[id] = nil
    Store.writeKeys(k)
  }

  // 每个 API 最近一次同步的结果
  struct Diag: Codable {
    var at: Double
    var stage: String
    var http: Int
    var detail: String
    var mode: String?
    var fields: [String]?
    // 菜单里显示的一句话原因；nil 表示同步正常
    var problem: String? {
      switch stage {
      case "ok": return nil
      case "config": return "接口地址未设置或无效"
      case "auth": return "密钥被拒绝"
      case "network": return "网络错误"
      case "parse": return "响应无法识别"
      default: return "HTTP \(http)"
      }
    }
  }
  static func diagFile(_ id: Int) -> String { Store.directPrefix(id) + "Diag.json" }
  static func writeDiag(_ id: Int, _ d: Diag) { Store.write(d, diagFile(id)) }
  static func readDiag(_ id: Int) -> Diag? { Store.read(Diag.self, diagFile(id)) }

  // 「添加 API」窗口的控件，逻辑在 Direct+Dialogs.swift
  var keyWindow: NSWindow?
  var entryID: Int?
  var entrySlot: Int = 1
  var entryField: NSSecureTextField?
  var entryName: NSTextField?
  var entryCount: NSTextField?
  var entryError: NSTextField?
  func applyRename(_ id: Int, _ raw: String) {
    guard let src = Store.sources.first(where: { $0.id == id }) else { return }
    let new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !new.isEmpty, !new.contains("/"), !new.contains("@"), new != src.site,
      !Store.sources.contains(where: { $0.site == new })
    else { return }
    for i in 1...Store.maxCards {
      if var c = try? JSONDecoder().decode(
        Selection.self, from: Data(contentsOf: Selection.file(i))), c.scope == src.site
      {
        c.scope = new
        Selection.save(i, c)
      }
    }
    var s = Store.sources
    if let ix = s.firstIndex(where: { $0.id == id }) { s[ix].site = new }
    Store.write(s, "Sources.json")
    Aggregator.rebuild()
    updateStatus()
    NotificationCenter.default.post(name: .fluxSettingsChanged, object: nil)
  }
  func removeSource(_ id: Int) {
    let gone = Store.sources.first { $0.id == id }
    supersede(id)
    Self.deleteKey(id)
    var s = Store.sources
    s.removeAll { $0.id == id }
    Store.write(s, "Sources.json")
    if let gone {
      // 卡片若正选中被删的 API，退回「总计」；合计缓存清掉后按剩余 API 重算
      var c = Selection.load(gone.slot)
      if c.scope == gone.site {
        c.scope = "总计"
        Selection.save(gone.slot, c)
      }
      Store.sweep()
      Store.clearCard(gone.slot)
      Aggregator.rebuild()
    }
    updateStatus()
  }
  // 删除整张卡片：先逐个删它的 API（作废进行中的请求，清密钥和数据），再清名字、地址和选中项
  func removeCard(_ slot: Int) {
    for s in Store.sources(slot: slot) { removeSource(s.id) }
    Store.dropCard(slot)
    Aggregator.rebuild()
    updateStatus()
    NotificationCenter.default.post(name: .fluxSettingsChanged, object: nil)
  }
  @objc func poll() {
    for s in Store.sources {
      if !busy.contains(s.id), Date() >= (next[s.id] ?? .distantPast), Self.readKey(s.id) != nil {
        fetch(s.id)
      }
    }
    updateStatus()
  }
  // 手动刷新：忽略 5 分钟节流，立即重新抓取全部 API
  func forcePoll() {
    for s in Store.sources { next[s.id] = Date.distantPast }
    poll()
  }
  func updateStatus() {
    let src = Store.sources
    var last = 0.0
    for s in src {
      guard let d = Self.readDiag(s.id) else { continue }
      if let p = d.problem {
        status.title = s.site + "：" + p
        return
      }
      last = max(last, d.at)
    }
    let time = Date(timeIntervalSince1970: last).formatted(date: .omitted, time: .shortened)
    status.title = src.isEmpty ? "还没有添加 API" : last > 0 ? "已同步 " + time : "等待首次同步"
  }

  // MARK: 网络
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) {
    if let orig = task.originalRequest?.url, let new = request.url, new.host == orig.host,
      new.scheme == "https"
    {
      completionHandler(request)
    } else {
      completionHandler(nil)
    }
  }
  func makeSession() -> URLSession {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.httpShouldSetCookies = false
    cfg.httpCookieStorage = nil
    cfg.urlCache = nil
    return URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
  }
  // 校验并规范用户填写的接口地址；无法安全用于请求时返回 nil
  static func normalizeEndpoint(_ raw: String) -> String? {
    var v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !v.isEmpty, v.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
    if !v.contains("://") { v = "https://" + v }
    while v.hasSuffix("/") { v.removeLast() }
    guard let c = URLComponents(string: v), let s = c.scheme?.lowercased(),
      s == "https" || s == "http",
      let h = c.host, !h.isEmpty, c.query == nil, c.fragment == nil, c.user == nil,
      c.password == nil,
      URL(string: apiRoot(v) + "/v1/usage") != nil
    else { return nil }
    return v
  }
  static func apiRoot(_ base: String) -> String {
    var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
    while true {
      while b.hasSuffix("/") { b.removeLast() }
      var cut = false
      for tail in ["/v1", "/anthropic", "/gemini", "/v1beta"] where b.hasSuffix(tail) {
        b = String(b.dropLast(tail.count))
        cut = true
        break
      }
      if !cut { break }
    }
    return b
  }
  // 调用方须先用 normalizeEndpoint 校验 root；这里仍不强制解包，坏地址只返回 nil。
  // key 为 nil 时不带授权头（公开接口）；user 是账户模式的用户 ID
  func request(_ root: String, _ path: String, _ key: String?, user: Int? = nil) -> URLRequest? {
    guard let url = URL(string: root + path) else { return nil }
    var req = URLRequest(url: url, timeoutInterval: 20)
    if let key { req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
    if let user { req.setValue(String(user), forHTTPHeaderField: "New-Api-User") }
    req.setValue("Flux/\(Self.version) (macOS)", forHTTPHeaderField: "User-Agent")
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    return req
  }
  static var tz: String {
    TimeZone.current.identifier.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
      ?? "Asia/Shanghai"
  }

  // days 含当天；31 才能在每月 31 日覆盖到 1 日
  static var usagePath: String { "/v1/usage?days=31&timezone=" + tz }
  func fetch(_ id: Int) {
    guard let src = Store.sources.first(where: { $0.id == id }), let key = Self.readKey(id),
      !busy.contains(id)
    else { return }
    busy.insert(id)
    let gen = generation[id, default: 0]
    status.title = "正在同步…"
    let session = makeSession()
    guard let base = Self.normalizeEndpoint(Store.endpoint(src.slot) ?? "") else {
      failConfig(id, session: session)
      return
    }
    let root = Self.apiRoot(base)
    if let user = src.user {
      fetchAccount(id, gen: gen, token: key, user: user, root: root, session: session)
      return
    }
    // 之前识别出的站点类型：直接走对应的接口，不再先试 /v1/usage
    let mode = Self.readDiag(id)?.mode
    if mode == "balance" {
      fetchBalance(id, gen: gen, key: key, root: root, session: session)
      return
    }
    if mode == "billing" {
      fetchBilling(id, gen: gen, key: key, root: root, session: session)
      return
    }
    guard let req = self.request(root, Self.usagePath, key) else {
      failConfig(id, session: session)
      return
    }
    session.dataTask(with: req) { data, response, error in
      DispatchQueue.main.async {
        guard self.current(id, gen) else {
          session.finishTasksAndInvalidate()
          return
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200, let bytes = data {
          self.finishUsage(id, code: code, bytes: bytes, session: session)
          return
        }
        if code == 404 || code == 400 {
          self.fetchBalance(
            id, gen: gen, key: key, root: root, session: session, originalCode: code,
            originalData: data, originalError: error)
          return
        }
        self.failFetch(id, code: code, data: data, error: error, session: session)
      }
    }.resume()
  }
  // 有的站点没有 /v1/usage，只提供 /v1/user/balance（余额和累计消费）
  func fetchBalance(
    _ id: Int, gen: Int, key: String, root: String, session: URLSession, originalCode: Int = 0,
    originalData: Data? = nil, originalError: Error? = nil
  ) {
    guard let req = self.request(root, "/v1/user/balance", key) else {
      failConfig(id, session: session)
      return
    }
    session.dataTask(with: req) { data, response, error in
      DispatchQueue.main.async {
        guard self.current(id, gen) else {
          session.finishTasksAndInvalidate()
          return
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 200, let bytes = data,
          let o = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
          self.saveBalanceMode(id, o)
        {
          self.finishSync(id, session)
          return
        }
        if originalCode == 0 {
          self.failFetch(id, code: code, data: data, error: error, session: session)
        } else {
          // 还可能是 New API 一类的站点：它们的余额在 OpenAI 兼容的账单接口里
          self.fetchBilling(
            id, gen: gen, key: key, root: root, session: session, originalCode: originalCode,
            originalData: originalData, originalError: originalError)
        }
      }
    }.resume()
  }
  func saveBalanceMode(_ id: Int, _ o: [String: Any]) -> Bool {
    guard let bal = Self.num(o, "balance"), let used = Self.num(o, "used") else { return false }
    let top = Self.num(o, "total").map { Self.money($0) } ?? "—"
    saveBalanceOnly(
      id, balance: Self.money(bal), used: used, mode: "balance", fields: ["balance", "used"],
      detail: "同步成功（余额模式：该站仅提供余额与累计消费；累计充值 $\(top)，累计消费 $\(Self.cost(used))）")
    return true
  }
  // 只有余额和累计消费的站点落盘：没有分时数据，时段留空，不拿 0 充数
  func saveBalanceOnly(
    _ id: Int, balance: String, used: Double, mode: String, fields: [String], detail: String
  ) {
    let at = Date().timeIntervalSince1970 * 1000
    let miss = Array(repeating: "—", count: 5)
    let prefix = Store.directPrefix(id)
    Store.write(Reading(at: at, balance: balance, values: miss + ["—"]), prefix + ".json")
    Store.write(
      Reading(at: at, balance: balance, values: miss + [Self.cost(used)]), prefix + "Total.json")
    Store.write(PeriodStats(at: at, values: [:]), prefix + "Periods.json")
    Self.writeDiag(
      id,
      Diag(
        at: at / 1000, stage: "ok", http: 200, detail: detail, mode: mode, fields: fields))
  }
  func finishSync(_ id: Int, _ session: URLSession) {
    busy.remove(id)
    session.finishTasksAndInvalidate()
    next[id] = Date().addingTimeInterval(300)
    Aggregator.rebuild()
    updateStatus()
  }
  // 请求一个接口，回到主线程后若这次同步已被作废就丢弃，否则交给 then
  func call(
    _ id: Int, _ gen: Int, _ session: URLSession, _ req: URLRequest?,
    then: @escaping (Int, Data?, Error?) -> Void
  ) {
    guard let req else {
      failConfig(id, session: session)
      return
    }
    session.dataTask(with: req) { data, response, error in
      DispatchQueue.main.async {
        guard self.current(id, gen) else {
          session.finishTasksAndInvalidate()
          return
        }
        then((response as? HTTPURLResponse)?.statusCode ?? 0, data, error)
      }
    }.resume()
  }
  // New API、One API、One Hub、Done Hub 及其分支：用 OpenAI 兼容的账单接口取余额和累计消费。
  // 金额单位以 /api/status 为准（公开接口，不带密钥）。originalCode 不为 0 说明是前面的探测一路失败过来的
  func fetchBilling(
    _ id: Int, gen: Int, key: String, root: String, session: URLSession, originalCode: Int = 0,
    originalData: Data? = nil, originalError: Error? = nil
  ) {
    // 404/400 说明站点没有这类接口，报最先那个错；密钥被拒绝、限流、网络错误则直接报，不被 404 盖住
    func miss(_ code: Int, _ data: Data?, _ error: Error?) {
      if originalCode != 0, code == 404 || code == 400 {
        failFetch(
          id, code: originalCode, data: originalData, error: originalError, session: session)
      } else {
        failFetch(id, code: code, data: data, error: error, session: session)
      }
    }
    func bad(_ why: String) { failParse(id, why, session: session) }
    func get(_ path: String, _ then: @escaping (Data) -> Void) {
      call(id, gen, session, request(root, path, key)) { code, data, error in
        guard code == 200, let data else { return miss(code, data, error) }
        then(data)
      }
    }
    get("/v1/dashboard/billing/subscription") { sub in
      guard let limit = Self.num(Self.object(sub), "hard_limit_usd") else {
        return bad("响应中没有额度字段 hard_limit_usd，已保留上次数据")
      }
      get("/v1/dashboard/billing/usage") { use in
        guard let usage = Self.num(Self.object(use), "total_usage") else {
          return bad("响应中没有累计消费字段 total_usage，已保留上次数据")
        }
        // 单位查不到就算失败，不能猜成美元
        self.call(id, gen, session, self.request(root, "/api/status", nil)) { code, data, error in
          guard code != 0 else { return miss(code, data, error) }
          guard code == 200, let data, let divisor = Self.billingDivisor(Self.object(data)) else {
            return bad("查不到金额单位（/api/status），不敢按美元计算，已保留上次数据")
          }
          let v = Self.billing(limit: limit, usage: usage, divisor: divisor)
          self.saveBalanceOnly(
            id, balance: v.balance.map { Self.money($0) } ?? "—", used: v.used, mode: "billing",
            fields: v.balance == nil ? ["used"] : ["balance", "used"],
            detail: "同步成功（账单模式：该站仅提供这个密钥的余额与累计消费"
              + (v.balance == nil ? "；密钥不限额，余额显示 —" : "") + "）")
          self.finishSync(id, session)
        }
      }
    }
  }
  // HTTP 200 但内容不是想要的：算失败，保留上次数据。stage 默认是「响应无法识别」，令牌被拒绝时用 auth
  func failParse(_ id: Int, _ detail: String, stage: String = "parse", session: URLSession) {
    busy.remove(id)
    session.finishTasksAndInvalidate()
    next[id] = Date().addingTimeInterval(300)
    Self.writeDiag(
      id,
      Diag(
        at: Date().timeIntervalSince1970, stage: stage, http: 200, detail: detail, mode: nil,
        fields: nil))
    updateStatus()
  }
  // 接口地址无法组成合法 URL：给出诊断并停在这里，不崩溃
  func failConfig(_ id: Int, session: URLSession) {
    defer {
      busy.remove(id)
      session.finishTasksAndInvalidate()
    }
    next[id] = Date().addingTimeInterval(300)
    Self.writeDiag(
      id,
      Diag(
        at: Date().timeIntervalSince1970, stage: "config", http: 0,
        detail: "接口地址未设置或无效，请在设置页该卡片点「接口地址…」重新填写", mode: nil, fields: nil))
    updateStatus()
  }
  func failFetch(_ id: Int, code: Int, data: Data?, error: Error?, session: URLSession) {
    defer {
      busy.remove(id)
      session.finishTasksAndInvalidate()
    }
    let now = Date().timeIntervalSince1970
    next[id] = Date().addingTimeInterval(code == 429 ? 1800 : 300)
    if code == 0 {
      Self.writeDiag(
        id,
        Diag(
          at: now, stage: "network", http: 0,
          detail: "网络错误：" + (error?.localizedDescription ?? "未知"), mode: nil, fields: nil))
      updateStatus()
      return
    }
    let body = (data.flatMap { String(data: $0, encoding: .utf8) } ?? "").prefix(200)
    Self.writeDiag(
      id,
      Diag(
        at: now, stage: code == 401 || code == 403 ? "auth" : "http", http: code,
        detail: "HTTP \(code)：" + body, mode: nil, fields: nil))
    updateStatus()
  }
  func finishUsage(_ id: Int, code: Int, bytes: Data, session: URLSession) {
    defer {
      busy.remove(id)
      session.finishTasksAndInvalidate()
    }
    let now = Date().timeIntervalSince1970
    next[id] = Date().addingTimeInterval(300)
    guard let root = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] else {
      Self.writeDiag(
        id,
        Diag(at: now, stage: "parse", http: code, detail: "响应不是 JSON 对象", mode: nil, fields: nil))
      updateStatus()
      return
    }
    if let valid = root["isValid"] as? Bool, !valid {
      Self.writeDiag(
        id,
        Diag(
          at: now, stage: "auth", http: code, detail: "接口返回 isValid=false，密钥无效或已停用",
          mode: root["mode"] as? String, fields: nil))
      updateStatus()
      return
    }
    let p = Self.parse(root)
    // HTTP 200 但没有任何可识别字段（如 {"success":false}）：算失败，保留上次数据
    guard p.today != nil || p.total != nil || p.hasDaily || p.balance != nil else {
      Self.writeDiag(
        id,
        Diag(
          at: now, stage: "parse", http: code, detail: "响应中没有可识别的用量或余额字段，已保留上次数据", mode: p.mode,
          fields: nil))
      updateStatus()
      return
    }
    var fields = [String]()
    let prefix = Store.directPrefix(id)
    let per = PeriodStats(
      at: now * 1000,
      values: Stats.periods(daily: p.hasDaily ? p.daily : nil, today: p.today, total: p.total))
    // 没给今日明细时用按天历史里的今天，再没有就显示 —；总要写，否则新余额不会更新
    let bal = p.balance ?? "—"
    let today =
      p.today ?? per.values["今日"].map { Stats.reading($0, balance: bal, at: now * 1000) }
      ?? Stats.blank(bal, at: now * 1000)
    Store.write(today, prefix + ".json")
    if p.today != nil { fields.append("today") }
    if let total = p.total {
      Store.write(total, prefix + "Total.json")
      fields.append("total")
    }
    Store.write(per, prefix + "Periods.json")
    fields.append("periods")
    if p.balance != nil { fields.append("balance") }
    Self.writeDiag(
      id,
      Diag(
        at: now, stage: "ok", http: code,
        detail: "同步成功" + (p.today == nil ? "（站点没给今日明细，保留可用部分）" : ""), mode: p.mode,
        fields: fields))
    Aggregator.rebuild()
    updateStatus()
  }
}

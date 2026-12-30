import Foundation

// 账户模式：New API 一类站点，用「系统访问令牌 + 用户 ID」看整个账户的余额和各时段用量。
// 账户数字已包含所有密钥，所以这样的 API 要独占一张卡片
extension Direct {
  // 不能授权时返回一句原因
  func cannotAuthorize(_ id: Int) -> String? {
    guard let s = Store.sources.first(where: { $0.id == id }) else { return "找不到这个 API。" }
    return Store.sources(slot: s.slot).count > 1
      ? "这张卡片里还有其他 API。账户数字已包含所有密钥，会重复相加，请先让它独占一张卡片。" : nil
  }
  func cannotAdd(slot: Int) -> String? {
    Store.sources(slot: slot).contains { $0.user != nil }
      ? "这张卡片里的 API 在看整个账户的数据，已包含所有密钥，不能再往里添加。" : nil
  }
  // 换密钥。user 不为空：填的是系统访问令牌，进入账户模式；为空：普通 sk- 密钥，同时退出账户模式
  func replaceKey(_ id: Int, _ key: String, user: Int?) {
    Self.saveKey(id, key)
    var s = Store.sources
    if let i = s.firstIndex(where: { $0.id == id }) {
      s[i].user = user
      Store.write(s, "Sources.json")
    }
    restart(id)
  }

  // 令牌权限比普通密钥大，只发给这个站；/api/status 是公开接口，不带令牌
  func fetchAccount(
    _ id: Int, gen: Int, token: String, user: Int, root: String, session: URLSession
  ) {
    func get(_ path: String, auth: Bool = true, _ then: @escaping (Int, Data?, Error?) -> Void) {
      call(
        id, gen, session, request(root, path, auth ? token : nil, user: auth ? user : nil),
        then: then)
    }
    // 近 31 天按小时、按模型的用量。旧版一次最多查 30 天，所以每段不超过 15 天，分两次查再合并；
    // 两段首尾相接：前一段到 mid 的前一秒，后一段从 mid 起。
    // 统计没开、接口不存在（404）等「这个站就是没有」的情况，当作没有用量统计（nil），不拿 0 充数；
    // 临时故障（网络错误、429、5xx）不是没有：这次同步算失败，保留旧数据，不往下走
    func usage(enabled: Bool, _ done: @escaping ([[String: Any]]?) -> Void) {
      guard enabled else { return done(nil) }
      let cal = Calendar.current
      let from = cal.startOfDay(for: cal.date(byAdding: .day, value: -30, to: Date())!)
      let mid = cal.date(byAdding: .day, value: 15, to: from)!.timeIntervalSince1970
      func span(_ a: TimeInterval, _ b: TimeInterval, _ then: @escaping ([[String: Any]]?) -> Void)
      {
        get("/api/data/self?start_timestamp=\(Int(a))&end_timestamp=\(Int(b))") {
          code, data, error in
          if code == 0 || code == 429 || code >= 500 {
            return self.failFetch(id, code: code, data: data, error: error, session: session)
          }
          let o = Self.object(data ?? Data())
          guard code == 200, o["success"] as? Bool == true else { return then(nil) }
          then(o["data"] as? [[String: Any]] ?? [])  // 查询成功但没有记录时可能给 null
        }
      }
      span(from.timeIntervalSince1970, mid - 1) { first in
        guard let first else { return done(nil) }
        span(mid, Date().timeIntervalSince1970) { second in done(second.map { first + $0 }) }
      }
    }
    // 额度都是原始值，除以每美元的额度数就是美元，不用再按 CNY 等换算；单位和统计开关都在 /api/status 里
    get("/api/status", auth: false) { code, data, error in
      guard code != 0 else {
        return self.failFetch(id, code: 0, data: data, error: error, session: session)
      }
      let st = Self.object(data ?? Data())["data"] as? [String: Any] ?? [:]
      guard code == 200, let perUnit = Self.num(st, "quota_per_unit"), perUnit > 0 else {
        return self.failParse(id, "查不到金额单位（/api/status），已保留上次数据", session: session)
      }
      get("/api/user/self") { code, data, error in
        guard code == 200 else {
          return self.failFetch(id, code: code, data: data, error: error, session: session)
        }
        let o = Self.object(data ?? Data())
        // 旧版令牌错误时返回 HTTP 200 加 success:false，新版返回 401
        if o["success"] as? Bool == false {
          let why = String((o["message"] as? String ?? "").prefix(100))
          return self.failParse(id, "令牌被拒绝：" + why, stage: "auth", session: session)
        }
        guard let me = o["data"] as? [String: Any], let quota = Self.num(me, "quota"),
          let used = Self.num(me, "used_quota")
        else {
          return self.failParse(id, "响应中没有 quota 或 used_quota，已保留上次数据", session: session)
        }
        usage(enabled: st["enable_data_export"] as? Bool == true) { rows in
          let at = Date().timeIntervalSince1970 * 1000
          let balance = Self.money(quota / perUnit)
          var per = PeriodStats(at: at, values: [:])
          if let rows {
            // 用量里 Token 只有总数：暂放在「输入」位参与各时段求和，再挪到 tokens，分项不可知
            let p = Stats.periods(
              daily: Self.dailyRows(rows, perUnit: perUnit), today: nil, total: nil)
            per.values = p.mapValues { [$0[0], 0, 0, 0, $0[4]] }
            per.tokens = p.mapValues { $0[1] }
          }
          let today =
            per.values["今日"].map {
              Stats.reading($0, balance: balance, at: at, tokens: per.tokens?["今日"])
            } ?? Stats.blank(balance, at: at)
          // 累计：只有请求数和消费，Token 总数接口不给
          let total = Reading(
            at: at, balance: balance,
            values: [
              Self.num(me, "request_count").map { intText($0) } ?? "—", "—", "—", "—", "—",
              Self.cost(used / perUnit),
            ])
          let prefix = Store.directPrefix(id)
          Store.write(today, prefix + ".json")
          Store.write(total, prefix + "Total.json")
          Store.write(per, prefix + "Periods.json")
          Self.writeDiag(
            id,
            Diag(
              at: at / 1000, stage: "ok", http: 200,
              detail: "同步成功（账户模式：整个账户的余额与用量"
                + (rows == nil ? "；站点没有提供用量统计，时段显示 —" : "") + "）", mode: "account",
              fields: rows == nil ? ["balance", "used"] : ["balance", "used", "periods"]))
          self.finishSync(id, session)
        }
      }
    }
  }
}

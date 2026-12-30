import Foundation

// 落盘 / 聚合 / 卡片取数测试。每个用例都在全新的临时目录里运行，绝不触碰真实数据目录。
@main struct DataCheck {
  static func fresh(_ name: String, _ body: () -> Void) {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(
      "flux-data-" + UUID().uuidString)
    try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    Store.folderOverride = tmp
    precondition(Store.folder == tmp, "数据目录未重定向，拒绝继续")
    body()
    try? FileManager.default.removeItem(at: tmp)
    print("ok", name)
  }
  static func src(_ id: Int, _ site: String, slot: Int = 1) -> KeySource {
    KeySource(id: id, site: site, base: "https://\(site).example", slot: slot)
  }
  // 走真实的成功落盘路径；不发网络请求
  static func sync(_ s: KeySource, _ json: String) {
    Direct.shared.finishUsage(
      s.id, code: 200, bytes: Data(json.utf8), session: URLSession(configuration: .ephemeral))
  }
  static func usage(_ req: Int, _ cost: Double) -> String {
    let y = Stats.day(-1)
    let t = Stats.day(0)
    return """
      {"mode":"unrestricted","isValid":true,"balance":20.5,"usage":{
      "today":{"requests":\(req),"input_tokens":100,"output_tokens":50,"cache_read_tokens":10,"cache_creation_tokens":0,"total_tokens":160,"actual_cost":\(cost)},
      "total":{"requests":500,"input_tokens":1000,"output_tokens":500,"cache_read_tokens":100,"cache_creation_tokens":0,"total_tokens":1600,"actual_cost":4.5}},
      "daily_usage":[
      {"date":"\(y)","requests":7,"input_tokens":70,"output_tokens":7,"cache_read_tokens":0,"cache_write_tokens":0,"actual_cost":0.7},
      {"date":"\(t)","requests":\(req),"input_tokens":100,"output_tokens":50,"cache_read_tokens":10,"cache_write_tokens":0,"actual_cost":\(cost)}]}
      """
  }
  static func main() {
    fresh("接口地址归一") {
      for u in [
        "https://a.example", "https://a.example/", "https://a.example/v1", "https://a.example/v1/",
        "https://a.example/anthropic", "https://a.example/gemini/v1beta",
      ] {
        precondition(Direct.apiRoot(u) == "https://a.example", "\(u) -> \(Direct.apiRoot(u))")
      }
    }
    fresh("同步后各时段可读") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      sync(a, usage(5, 0.5))
      precondition(Direct.readDiag(1)?.stage == "ok")
      for scope in ["总计", "A"] {
        func v(_ p: String) -> [String] { Stats.result(slot: 1, scope: scope, period: p).0!.values }
        precondition(
          v("今日") == ["5", "160", "100", "50", "10", "0.5000"], "\(scope) 今日 \(v("今日"))")
        precondition(v("昨日")[0] == "7" && v("昨日")[5] == "0.7000", "\(scope) 昨日 \(v("昨日"))")
        precondition(v("近7天")[0] == "12", "\(scope) 近7天 \(v("近7天"))")
        precondition(v("累计")[0] == "500", "\(scope) 累计 \(v("累计"))")
      }
      precondition(Stats.result(slot: 1, scope: "总计", period: "今日").0?.balance == "20.50")
    }
    fresh("一张卡多个 API：用量相加，余额不累加") {
      let a = src(1, "A")
      let b = src(2, "B")
      Store.write([a, b], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      let r = Stats.result(slot: 1, scope: "总计", period: "今日").0!
      precondition(r.values[0] == "11" && r.values[5] == "0.7500", "\(r.values)")
      precondition(r.balance == "20.50")
      precondition(Stats.result(slot: 1, scope: "总计", period: "昨日").0!.values[0] == "14")
    }
    fresh("余额模式不拿 0 充数") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      precondition(Direct.shared.saveBalanceMode(1, ["balance": 12.5, "used": 3.0, "total": 15.5]))
      Aggregator.rebuild()
      let d = Stats.result(slot: 1, scope: "总计", period: "近7天")
      precondition(
        d.0?.values == Array(repeating: "—", count: 6) && d.0?.balance == "12.50" && d.1 == "仅余额",
        "\(d)")
      precondition(Stats.result(slot: 1, scope: "总计", period: "累计").0?.values[5] == "3.0000")
    }
    fresh("全新数据目录也能保存卡片选项") {
      var c = Selection()
      c.period = "本月"
      c.scope = "A"
      Selection.save(1, c)
      precondition(Selection.load(1).period == "本月" && Selection.load(1).scope == "A")
    }
    fresh("接口地址可以清空") {
      Store.write([src(1, "A")], "Sources.json")
      precondition(Store.endpoint(1) == "https://A.example", "没单独设置时用添加 API 时的地址")
      Store.setEndpoint(1, "https://b.example")
      precondition(Store.endpoint(1) == "https://b.example")
      Store.setEndpoint(1, "")
      precondition(Store.endpoint(1) == nil, "清空后不应退回旧地址")
    }
    fresh("闲置卡槽") {
      precondition(Stats.result(slot: 4, scope: "总计", period: "今日").0 == nil)
      precondition(Stats.result(slot: 4, scope: "总计", period: "今日").1 == "闲置备用")
    }
    let ms = { (d: Date) -> Double in d.timeIntervalSince1970 * 1000 }
    let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!
    // 把某个 API 改成「上次同步在 date」
    func age(_ id: Int, _ date: Date) {
      let f = Store.directPrefix(id)
      let r = Store.read(Reading.self, f + ".json")!
      Store.write(Reading(at: ms(date), balance: r.balance, values: r.values), f + ".json")
      var p = Store.read(PeriodStats.self, f + "Periods.json")!
      p.at = ms(date)
      Store.write(p, f + "Periods.json")
    }
    fresh("缺按天历史：显示 — 而不是 0") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      sync(
        a,
        #"{"mode":"quota_limited","usage":{"today":{"requests":5,"input_tokens":100,"output_tokens":50,"actual_cost":0.2}}}"#
      )
      for scope in ["总计", "A"] {
        precondition(Stats.result(slot: 1, scope: scope, period: "今日").0!.values[0] == "5")
        for p in ["昨日", "近7天", "本月", "累计"] {
          let x = Stats.result(slot: 1, scope: scope, period: p)
          precondition(
            x.0!.values == Array(repeating: "—", count: 6) && x.1 == "站点未提供", "\(scope) \(p) \(x)")
        }
      }
    }
    fresh("HTTP 200 错误响应：报解析失败并保留旧数据") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(a, #"{"success":false,"message":"nope"}"#)
      precondition(Direct.readDiag(1)?.stage == "parse")
      precondition(Stats.result(slot: 1, scope: "总计", period: "近7天").0!.values[0] == "12")
    }
    fresh("隔日未同步：今日/昨日不沿用旧值") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      sync(a, usage(5, 0.5))
      age(1, yesterday)
      for f in ["Slot1.json", "Slot1Periods.json"] {
        try! FileManager.default.removeItem(at: Store.url(f))
      }
      Aggregator.rebuild()
      for scope in ["总计", "A"] {
        for p in ["今日", "昨日"] {
          let x = Stats.result(slot: 1, scope: scope, period: p)
          precondition(
            x.0!.values == Array(repeating: "—", count: 6) && x.1.hasPrefix("旧 "),
            "\(scope) \(p) \(x)")
        }
        let w = Stats.result(slot: 1, scope: scope, period: "近7天")
        precondition(w.0!.values[0] == "12" && w.1.hasPrefix("旧 "), "\(w)")
      }
    }
    fresh("合计的同步时间取最旧的 API，重建不会刷新它") {
      let a = src(1, "A")
      let b = src(2, "B")
      Store.write([a, b], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      let old = Date().addingTimeInterval(-1)
      age(1, old)
      Aggregator.rebuild()
      precondition(Store.read(Reading.self, "Slot1.json")!.at == ms(old))
      precondition(Store.read(PeriodStats.self, "Slot1Periods.json")!.at == ms(old))
    }
    fresh("部分 API 隔日未同步：不混入合计，并标「部分」") {
      let a = src(1, "A")
      let b = src(2, "B")
      Store.write([a, b], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      age(1, yesterday)
      Aggregator.rebuild()
      for (p, n) in [("今日", "6"), ("昨日", "7"), ("近7天", "13")] {
        let x = Stats.result(slot: 1, scope: "总计", period: p)
        precondition(x.0!.values[0] == n && x.1.hasPrefix("部分 "), "\(p) \(x)")
      }
    }
    fresh("时间标记与窗口有效性") {
      precondition(
        !Stats.stamp(Date()).contains("旧")
          && Stats.stamp(Date().addingTimeInterval(-1801)).hasPrefix("旧 "))
      precondition(Stats.stamp(yesterday).count == "旧 12-31 23:59".count)
      let lastMonth = Calendar.current.date(byAdding: .day, value: -40, to: Date())!
      precondition(
        !Stats.usable("本月", computedOn: lastMonth) && !Stats.usable("昨日", computedOn: yesterday)
          && Stats.usable("昨日", computedOn: Date()))
    }
    // 数据目录里现存的文件名
    func files(_ dir: String) -> [String] {
      ((try? FileManager.default.contentsOfDirectory(
        atPath: Store.folder.appendingPathComponent(dir).path)) ?? []).sorted()
    }
    fresh("删除 API：数据文件一起删除，新 API 不继承旧数据") {
      let a = src(1, "A")
      let b = src(2, "B", slot: 2)
      Store.write([a, b], "Sources.json")
      Direct.saveKey(1, "k1")
      Direct.saveKey(2, "k2")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      Direct.shared.removeSource(2)
      precondition(
        files("usage/keys") == [
          "Direct.json", "DirectDiag.json", "DirectPeriods.json", "DirectTotal.json",
        ], "\(files("usage/keys"))")
      precondition(
        files("usage/cards") == ["Slot1.json", "Slot1Periods.json", "Slot1Total.json"],
        "\(files("usage/cards"))")
      precondition(Store.keys == [1: "k1"])
      Store.write([a, src(2, "C", slot: 2)], "Sources.json")
      Aggregator.rebuild()
      precondition(Stats.result(slot: 2, scope: "总计", period: "累计").0 == nil, "新 API 不应显示旧 API 的累计")
    }
    fresh("清理旧版本遗留文件，不碰配置和现有数据") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      Direct.saveKey(1, "k1")
      sync(a, usage(5, 0.5))
      for f in ["DirectRaw.json", "DirectModels.json", "Direct7Total.json"] {
        Store.write(["x": 1], f)
      }
      let daily = Store.folder.appendingPathComponent("usage/daily")
      try! FileManager.default.createDirectory(at: daily, withIntermediateDirectories: true)
      Store.sweep()
      precondition(
        files("usage/keys") == [
          "Direct.json", "DirectDiag.json", "DirectPeriods.json", "DirectTotal.json",
        ])
      precondition(
        files("usage") == ["cards", "keys"] && files("config") == ["Keys.json", "Sources.json"],
        "\(files("usage")) \(files("config"))")
      precondition(Stats.result(slot: 1, scope: "总计", period: "近7天").0!.values[0] == "12")
    }
    fresh("同卡有 API 缺某时段：合计标「部分」") {
      let a = src(1, "A")
      let b = src(2, "B")
      Store.write([a, b], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(
        b,
        #"{"mode":"quota_limited","usage":{"today":{"requests":5,"input_tokens":100,"output_tokens":50,"actual_cost":0.2}}}"#
      )
      func tag(_ p: String) -> String { Stats.result(slot: 1, scope: "总计", period: p).1 }
      precondition(!tag("今日").hasPrefix("部分") && tag("累计") == "部分 累计", "\(tag("今日")) \(tag("累计"))")
      for p in ["昨日", "近7天", "本月"] { precondition(tag(p).hasPrefix("部分 "), p) }
      // 换成仅余额的 API：没有今日用量，但有累计消费
      precondition(Direct.shared.saveBalanceMode(2, ["balance": 12.5, "used": 3.0]))
      Aggregator.rebuild()
      precondition(tag("今日").hasPrefix("部分 ") && tag("近7天").hasPrefix("部分 ") && tag("累计") == "累计")
    }
    fresh("没给今日明细：余额照样更新") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      sync(a, usage(5, 0.5))
      func now() -> Reading { Stats.result(slot: 1, scope: "总计", period: "今日").0! }
      sync(a, #"{"mode":"unrestricted","balance":1.11}"#)
      precondition(now().balance == "1.11" && now().values[5] == "—", "\(now())")
      sync(
        a,
        #"{"mode":"unrestricted","balance":1.05,"daily_usage":[{"date":"\#(Stats.day(0))","requests":8,"actual_cost":0.8}]}"#
      )
      precondition(
        now().balance == "1.05" && now().values[0] == "8" && now().values[5] == "0.8000", "\(now())"
      )
    }
    fresh("删除 API：合计立即扣除，选中项退回总计") {
      let a = src(1, "A")
      let b = src(2, "B")
      Store.write([a, b], "Sources.json")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      var c = Selection()
      c.scope = "B"
      c.period = "近7天"
      Selection.save(1, c)
      Direct.shared.removeSource(2)
      precondition(Stats.result(slot: 1, scope: "总计", period: "今日").0!.values[0] == "5")
      precondition(Stats.result(slot: 1, scope: "总计", period: "累计").0!.values[0] == "500")
      precondition(Selection.load(1).scope == "总计" && Selection.load(1).period == "近7天")
    }
    fresh("旧请求返回时被丢弃") {
      let a = src(1, "A")
      Store.write([a], "Sources.json")
      let d = Direct.shared
      let g = d.generation[1, default: 0]
      precondition(d.current(1, g))
      d.busy.insert(1)
      d.supersede(1)
      precondition(!d.current(1, g) && !d.busy.contains(1))
      let g2 = d.generation[1, default: 0]
      Direct.writeDiag(
        1, Direct.Diag(at: 0, stage: "ok", http: 200, detail: "", mode: "balance", fields: nil))
      d.restart(1)  // 没有密钥，fetch 直接返回，不发请求
      precondition(Direct.readDiag(1) == nil && !d.busy.contains(1), "换地址后应重新探测站点类型")
      let g3 = d.generation[1, default: 0]
      precondition(g3 != g2)
      d.applyRename(1, "新名")
      precondition(Store.sources[0].site == "新名" && d.current(1, g3), "改名不应作废请求")
      d.removeSource(1)
      precondition(!d.current(1, g3), "删除后旧请求应作废")
    }
    fresh("老数据：只列出有名字、API 或地址的卡片") {
      precondition(Store.slots == [1], "什么都没有时显示卡片 1")
      Store.write([src(1, "A"), src(2, "B", slot: 2)], "Sources.json")
      Store.setCardName(1, "甲")
      Store.setCardName(2, "乙")
      precondition(Store.slots == [1, 2], "\(Store.slots)")
      Store.setEndpoint(4, "https://d.example")
      precondition(Store.slots == [1, 2, 4], "只有接口地址的卡片也算")
      Store.setEndpoint(4, "")
      precondition(Store.slots == [1, 2], "清空地址后不再算")
    }
    fresh("添加卡片：填补空缺编号，满上限后不能再加") {
      Store.write([src(1, "A"), src(3, "C", slot: 3)], "Sources.json")
      precondition(Store.addCard() == 2 && Store.slots == [1, 2, 3], "\(Store.slots)")
      precondition(Store.cardName(2) == "站点2")
      while Store.slots.count < Store.maxCards { precondition(Store.addCard() != nil) }
      precondition(Store.slots == Array(1...Store.maxCards))
      precondition(Store.addCard() == nil && Store.slots.count == Store.maxCards)
    }
    fresh("什么都没有时添加：卡片 1 不会消失") {
      precondition(Store.addCard() == 2 && Store.slots == [1, 2], "\(Store.slots)")
    }
    // 两张卡片，卡片 2 有 API、密钥、名字、地址、选中项和用量
    func twoCards() {
      let a = src(1, "A")
      let b = src(2, "B", slot: 2)
      Store.write([a, b], "Sources.json")
      Direct.saveKey(1, "k1")
      Direct.saveKey(2, "k2")
      Store.setCardName(1, "甲")
      Store.setCardName(2, "乙")
      Store.setEndpoint(1, "https://a.example")
      Store.setEndpoint(2, "https://b.example")
      sync(a, usage(5, 0.5))
      sync(b, usage(6, 0.25))
      var c = Selection()
      c.scope = "B"
      Selection.save(2, c)
      c.scope = "总计"
      c.period = "近7天"
      Selection.save(1, c)
    }
    fresh("删除卡片：它的一切都没了，其他卡片不受影响") {
      twoCards()
      Direct.shared.removeCard(2)
      precondition(Store.slots == [1], "\(Store.slots)")
      precondition(Store.keys == [1: "k1"], "\(Store.keys)")
      precondition(Store.cards == [1: "甲"], "\(Store.cards)")
      precondition(Store.endpoints == [1: "https://a.example"], "\(Store.endpoints)")
      precondition(!FileManager.default.fileExists(atPath: Selection.file(2).path))
      precondition(files("usage/cards") == ["Slot1.json", "Slot1Periods.json", "Slot1Total.json"])
      precondition(
        files("usage/keys") == [
          "Direct.json", "DirectDiag.json", "DirectPeriods.json", "DirectTotal.json",
        ], "\(files("usage/keys"))")
      precondition(Selection.load(1).period == "近7天")
      precondition(Stats.result(slot: 1, scope: "总计", period: "今日").0!.values[0] == "5")
    }
    fresh("删除后再添加同编号的卡片：没有旧数据") {
      twoCards()
      Direct.shared.removeCard(2)
      precondition(Store.addCard() == 2)
      precondition(Store.cardName(2) == "站点2" && Store.endpoint(2) == nil)
      precondition(Selection.load(2).scope == "总计")
      precondition(Stats.result(slot: 2, scope: "总计", period: "今日").1 == "闲置备用")
      Store.write(Store.sources + [src(3, "C", slot: 2)], "Sources.json")
      Aggregator.rebuild()
      for p in Stats.periods {
        precondition(Stats.result(slot: 2, scope: "总计", period: p).0 == nil, "\(p) 冒出了旧数据")
      }
    }
    fresh("后几张卡片（5 到上限）也能合计") {
      let all = (5...Store.maxCards).map { src($0, "S\($0)", slot: $0) }
      Store.write(all, "Sources.json")
      for s in all { sync(s, usage(s.id, 0.5)) }
      precondition(Store.slots == Array(5...Store.maxCards), "\(Store.slots)")
      for s in all {
        let r = Stats.result(slot: s.slot, scope: "总计", period: "今日").0!
        precondition(r.values[0] == String(s.slot), "\(s.slot) \(r.values)")
        precondition(r.values[5] == "0.5000", "\(s.slot) \(r.values)")
        precondition(Stats.result(slot: s.slot, scope: "总计", period: "累计").0!.values[0] == "500")
      }
    }
    fresh("只有 Token 总数：分项显示 —，旧文件照常读取") {
      // 旧文件没有 user、tokens 两项
      let oldSource = #"[{"id":1,"site":"A","base":"https://a.example","slot":1}]"#
      let source = try! JSONDecoder().decode([KeySource].self, from: Data(oldSource.utf8))
      precondition(source[0].user == nil)
      let oldPeriods = #"{"at":1,"values":{"今日":[1,2,3,4,5]}}"#
      let periods = try! JSONDecoder().decode(PeriodStats.self, from: Data(oldPeriods.utf8))
      precondition(periods.tokens == nil && periods.values["今日"] == [1, 2, 3, 4, 5])
      // 只有总数的读数合计后，总数保留，分项仍是 —
      let only = Reading(at: 1, balance: "—", values: ["5", "300", "—", "—", "—", "0.5000"])
      precondition(Aggregator.merge([only], count: 1).values == only.values)
      // 时段：总数经过合计，到卡片上总数照常，分项是 —
      Store.write([src(1, "A")], "Sources.json")
      let at = Date().timeIntervalSince1970 * 1000
      Store.write(
        PeriodStats(at: at, values: ["近7天": [5, 0, 0, 0, 0.5]], tokens: ["近7天": 300]),
        "DirectPeriods.json")
      Aggregator.rebuild()
      for scope in ["总计", "A"] {
        let r = Stats.result(slot: 1, scope: scope, period: "近7天").0!
        precondition(r.values == ["5", "300", "—", "—", "—", "0.5000"], "\(scope) \(r.values)")
      }
    }
    fresh("合计里有 API 只提供总数：总数相加，分项不可知") {
      Store.write([src(1, "A"), src(2, "B")], "Sources.json")
      let at = Date().timeIntervalSince1970 * 1000
      Store.write(PeriodStats(at: at, values: ["近7天": [7, 70, 7, 0, 0.7]]), "DirectPeriods.json")
      Store.write(
        PeriodStats(at: at, values: ["近7天": [5, 0, 0, 0, 0.5]], tokens: ["近7天": 300]),
        "Direct2Periods.json")
      Aggregator.rebuild()
      let r = Stats.result(slot: 1, scope: "总计", period: "近7天").0!
      precondition(r.values == ["12", "377", "—", "—", "—", "1.2000"], "\(r.values)")
    }
    fresh("账户模式的 API 独占一张卡片") {
      let d = Direct.shared
      Store.write([src(1, "A"), src(2, "B")], "Sources.json")
      precondition(d.cannotAuthorize(1) != nil, "卡里有其他 API 时不能授权")
      Store.write([src(1, "A"), src(2, "B", slot: 2)], "Sources.json")
      precondition(d.cannotAuthorize(1) == nil && d.cannotAdd(slot: 1) == nil)
      let account = KeySource(id: 1, site: "A", base: "https://a.example", user: 7)
      Store.write([account, src(2, "B", slot: 2)], "Sources.json")
      precondition(d.cannotAdd(slot: 1) != nil, "授权后不能再往这张卡添加")
      precondition(d.cannotAdd(slot: 2) == nil)
    }
    print("all data tests passed")
  }
}

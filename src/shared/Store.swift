import Darwin
import Foundation

// 一个 API 密钥，归属某张卡片。一张卡片对应一个中转站
struct KeySource: Codable, Equatable {
  var id: Int
  var site: String
  var base: String
  var slot = 1
  // 有它就表示账户模式：Keys.json 里存的是系统访问令牌，用量是整个账户的。旧文件没有这一项
  var user: Int? = nil
}

// 本机数据目录的读写
enum Store {
  // 卡片数量上限。设置页、合计、链接处理都用它，小组件也按这个数声明
  static let maxCards = 8
  static var realHome: String {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
    return NSHomeDirectory()
  }
  // 仅供测试：把数据目录重定向到临时目录；正式运行恒为 nil
  static var folderOverride: URL?
  static var folder: URL {
    if let o = folderOverride { return o }
    // 共享数据目录：不能放小组件容器（/Library/Containers/...）里——宿主是独立 App，读别的 App 容器会被
    // macOS App Data 保护静默拒绝（仅终端/前台进程能读）。放普通目录，扩展通过沙盒只读例外读。
    return URL(fileURLWithPath: realHome).appendingPathComponent("Library/Application Support/Flux")
  }
  // 数据目录按用途分文件夹：config(配置/凭据) · usage/keys(单 API) · usage/cards(按卡合计)
  static func category(_ name: String) -> String {
    if name == "Sources.json" || name == "Keys.json" || name == "Cards.json"
      || name == "Endpoints.json"
    {
      return "config"
    }
    if name.hasPrefix("Selection") { return "config/selections" }
    if name.hasPrefix("Slot") { return "usage/cards" }
    if name.hasPrefix("Direct") { return "usage/keys" }
    return ""
  }
  static func url(_ name: String) -> URL {
    let c = category(name)
    return c.isEmpty
      ? folder.appendingPathComponent(name)
      : folder.appendingPathComponent(c).appendingPathComponent(name)
  }
  static func ensure(_ name: String) {
    try? FileManager.default.createDirectory(
      at: url(name).deletingLastPathComponent(), withIntermediateDirectories: true)
  }
  static func read<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
    guard let d = try? Data(contentsOf: url(name)) else { return nil }
    return try? JSONDecoder().decode(type, from: d)
  }
  static func write(_ value: Encodable, _ name: String) {
    ensure(name)
    try? JSONEncoder().encode(value).write(to: url(name), options: .atomic)
  }
  static var sources: [KeySource] { read([KeySource].self, "Sources.json") ?? [] }
  static func sources(slot: Int) -> [KeySource] { sources.filter { $0.slot == slot } }
  // 只保留现有 API 正在用的数据文件，其余（已删 API、旧版本遗留）一律删除。只动 usage/ 下的缓存，不碰配置和密钥
  static func sweep() {
    let fm = FileManager.default
    let dir = folder.appendingPathComponent("usage/keys")
    try? fm.removeItem(at: folder.appendingPathComponent("usage/daily"))
    let keep = Set(
      sources.flatMap { s in
        ["", "Total", "Periods", "Diag"].map { directPrefix(s.id) + $0 + ".json" }
      })
    for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where !keep.contains(f) {
      try? fm.removeItem(at: dir.appendingPathComponent(f))
    }
  }
  // 清掉某张卡的合计缓存（可由各 API 的文件重新算出）
  static func clearCard(_ slot: Int) {
    for f in ["", "Total", "Periods"] {
      try? FileManager.default.removeItem(at: url("Slot\(slot)\(f).json"))
    }
  }
  static func directPrefix(_ id: Int) -> String { id == 1 ? "Direct" : "Direct\(id)" }
  static func widgetKind(_ slot: Int) -> String { slot == 1 ? "FluxUsage" : "FluxUsage\(slot)" }
  // 卡片名称（通常就是中转站的名字，可在设置里改）
  static var cards: [Int: String] { read([Int: String].self, "Cards.json") ?? [:] }
  static func cardName(_ i: Int) -> String { cards[i] ?? "站点\(i)" }
  static func setCardName(_ i: Int, _ n: String) {
    var c = cards
    c[i] = n
    write(c, "Cards.json")
  }
  // 存在的卡片：有名字，或有 API，或有接口地址，不另存清单，老用户的卡片自然保留。一张都没有时显示卡片 1
  static var slots: [Int] {
    var s = Set(cards.keys).union(sources.map { $0.slot })
    s.formUnion(endpoints.filter { !$0.value.isEmpty }.keys)
    let live = s.filter { (1...maxCards).contains($0) }.sorted()
    return live.isEmpty ? [1] : live
  }
  // 添加一张卡片：取最小的空闲编号，写入默认名字；满了返回 nil。
  // 一张都没有时卡片 1 只是显示出来的，没有任何记录，要一起写下，否则加了 2 之后 1 就消失了
  static func addCard() -> Int? {
    let now = slots
    guard let n = (1...maxCards).first(where: { !now.contains($0) }) else { return nil }
    var c = cards
    for i in now + [n] where c[i] == nil { c[i] = "站点\(i)" }
    write(c, "Cards.json")
    return n
  }
  // 清掉一张卡片的名字、接口地址、选中项和合计缓存。它的 API 要先用 Direct.removeCard 删掉
  static func dropCard(_ slot: Int) {
    var c = cards
    c[slot] = nil
    write(c, "Cards.json")
    var e = endpoints
    e[slot] = nil
    write(e, "Endpoints.json")
    try? FileManager.default.removeItem(at: Selection.file(slot))
    clearCard(slot)
  }
  // 卡片的接口地址，这张卡里的所有 API 共用
  static var endpoints: [Int: String] { read([Int: String].self, "Endpoints.json") ?? [:] }
  static func endpoint(_ slot: Int) -> String? {
    if let e = endpoints[slot] { return e.isEmpty ? nil : e }  // 空串=用户主动清空，不再退回添加 API 时记下的地址
    if let b = sources(slot: slot).first?.base, !b.isEmpty { return b }
    return nil
  }
  static func setEndpoint(_ slot: Int, _ url: String) {
    var e = endpoints
    e[slot] = url
    write(e, "Endpoints.json")
  }
  // 密钥存成仅本人可读的文件：后台程序读钥匙串会静默挂起，所以没用钥匙串
  static var keys: [Int: String] { read([Int: String].self, "Keys.json") ?? [:] }
  static func writeKeys(_ k: [Int: String]) {
    write(k, "Keys.json")
    try? FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: url("Keys.json").path)
  }
}

// 每张卡片当前选中的 API 和时段
struct Selection: Codable {
  var scope = "总计"
  var period = "今日"
  static var periods: [String] { Stats.periods }
  static func file(_ i: Int) -> URL { Store.url("Selection" + String(i) + ".json") }
  static func save(_ i: Int, _ c: Self) { Store.write(c, "Selection" + String(i) + ".json") }
  static func load(_ i: Int) -> Self {
    (try? JSONDecoder().decode(Self.self, from: Data(contentsOf: file(i)))) ?? Self()
  }
  static func scopes(_ slot: Int) -> [String] { ["总计"] + Store.sources(slot: slot).map { $0.site } }
}

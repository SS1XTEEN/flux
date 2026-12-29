import Foundation

// 整数显示：非有限或超出 Int 范围的值显示 —，避免 Int(Double) 溢出崩溃
func intText(_ v: Double) -> String {
  Int(exactly: v.rounded(.towardZero)).map { String($0) } ?? "—"
}

// 一次读数。values 依次为：请求数、总 Token、输入、输出、缓存、消费；拿不到的写「—」
struct Reading: Codable {
  let at: Double
  let balance: String
  let values: [String]
  var cacheRead: String? = nil
  var cacheWrite: String? = nil
  var partial: Bool? = nil  // 仅卡片合计使用：部分 API 没有数据，未计入
  var date: Date { Date(timeIntervalSince1970: at / 1000) }
  func number(_ s: String) -> Double {
    let v = s.replacingOccurrences(of: ",", with: "")
    return (Double(v.trimmingCharacters(in: CharacterSet(charactersIn: "KMB"))) ?? 0)
      * (v.hasSuffix("K") ? 1000 : v.hasSuffix("M") ? 1e6 : v.hasSuffix("B") ? 1e9 : 1)
  }
  var cacheHit: String {
    let input = number(values[2])
    let read = cacheRead.map { number($0) } ?? number(values[4])
    let base = input + read
    return base > 0 ? String(format: "缓存命中 ≈%.1f%%", 100 * read / base) : "缓存命中 —"
  }
}

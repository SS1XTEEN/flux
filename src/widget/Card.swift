import SwiftUI
import WidgetKit

struct Card: View {
  let reading: Reading?
  let slot: Int
  let name: String
  let scope: String
  let period: String
  let source: String
  var plain = false  // 生成 README 配图时用：图片里画不出 Link，只画内容
  @Environment(\.colorScheme) var scheme
  @Environment(\.widgetRenderingMode) var rendering
  func color(_ hex: Int) -> Color {
    Color(
      red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
      blue: Double(hex & 255) / 255)
  }
  var accent: Color {
    if slot == 1 { return color(0x2586ee) }
    var h: UInt64 = 5381
    for b in name.utf8 { h = h &* 33 &+ UInt64(b) }
    let palette = [0xa26be7, 0x0f9d8f, 0xe0862a, 0xd4589a]
    return color(palette[Int(h % UInt64(palette.count))])
  }
  // 点击后由菜单栏程序处理，见 main.swift
  @ViewBuilder func tap<V: View>(_ action: String, @ViewBuilder _ label: () -> V) -> some View {
    if plain { label() } else { Link(destination: URL(string: "flux://" + action)!, label: label) }
  }
  func picker(_ text: String) -> some View {
    HStack(spacing: 4) {
      Text(text).truncationMode(.middle)
      Image(systemName: "chevron.down").font(.system(size: 9))
    }
  }
  func metric(_ title: String, _ value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).opacity(0.72)
      Text(value).font(.system(size: 21, weight: .medium)).tracking(-0.6)
    }
  }
  func compact(_ x: Double) -> String {
    if x >= 1e6 { return String(format: "%.2fM", x / 1e6) }
    if x >= 1000 { return String(format: "%.1fK", x / 1000) }
    return intText(x)
  }
  var body: some View {
    let r = reading ?? Reading(at: 0, balance: "—", values: Array(repeating: "—", count: 6))
    let v = r.values
    let x = r.number(v[2])
    let y = r.number(v[3])
    let c = r.number(v[4])
    let total = max(x + y + c, 1)
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text("◉").foregroundStyle(accent).font(.system(size: 13))
        tap("settings") { Text(name) }
          .foregroundStyle(accent).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        Spacer(minLength: 4)
        tap("change/\(slot)/scope") { picker(scope) }
        tap("change/\(slot)/period") { picker(period).fixedSize() }
        tap("refresh") {
          Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold))
            .opacity(0.55).frame(width: 16, height: 16)
        }
      }
      .font(.system(size: 12, weight: .medium))
      Spacer(minLength: 6)
      HStack(spacing: 4) {
        metric("消费", v[5] == "—" ? "—" : "$" + v[5])
        Spacer()
        metric("Token", v[1] == "—" ? "—" : compact(r.number(v[1])))
        Spacer()
        metric("余额", r.balance == "—" ? "—" : "$" + r.balance)
      }
      Spacer(minLength: 6)
      GeometryReader { g in
        let mono = rendering != .fullColor
        let gap: CGFloat = mono ? 2 : 0
        let nz = (c > 0 ? 1 : 0) + (x > 0 ? 1 : 0) + (y > 0 ? 1 : 0)
        let avail = max(g.size.width - gap * CGFloat(max(nz - 1, 0)), 0)
        let wc = avail * CGFloat(c / total)
        let wx = avail * CGFloat(x / total)
        let wy = avail * CGFloat(y / total)
        HStack(spacing: gap) {
          if mono {
            // 着色/单色模式：不靠颜色，靠间隙 + 明度 + 斜纹区分三段
            if c > 0 { StripeBar().frame(width: wc) }
            if x > 0 { Color.primary.opacity(0.95).frame(width: wx) }
            if y > 0 { Color.primary.opacity(0.55).frame(width: wy) }
          } else {
            if c > 0 { color(0x4597f6).frame(width: wc) }
            if x > 0 { color(0xa1cafa).frame(width: wx) }
            if y > 0 { color(0xae91df).frame(width: wy) }
          }
        }
      }.frame(height: 5).clipShape(Capsule()).opacity(x + y + c > 0 ? 1 : 0.15)
      Spacer(minLength: 5)
      HStack {
        Text(v[2] == "—" ? "输入 — · 含缓存 —" : "输入 " + compact(x + c) + " · 含缓存 " + compact(c))
        Spacer()
        Text("输出 " + (v[3] == "—" ? "—" : compact(y)))
      }.opacity(0.72)
      Spacer(minLength: 5)
      HStack {
        Text(r.cacheHit)
        Spacer()
        if v[0] != "—" { Text(v[0] + " 次请求　·") }
        Text(source)
      }.opacity(0.72)
    }
    .font(.system(size: 11)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.78)
    .foregroundStyle(scheme == .dark ? Color.white : color(0x202229))
    .padding(.horizontal, 19).padding(.vertical, 15)
    .containerBackground(for: .widget) {
      scheme == .dark ? color(0x171b23).opacity(0.93) : Color.white.opacity(0.94)
    }
  }
}

// 着色模式下缓存段：底色 + 斜纹，单色时也能与输入/输出区分
struct StripeBar: View {
  var body: some View {
    Canvas { ctx, size in
      ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.primary.opacity(0.28)))
      var x: CGFloat = -size.height
      while x < size.width {
        var p = Path()
        p.move(to: CGPoint(x: x, y: size.height))
        p.addLine(to: CGPoint(x: x + size.height, y: 0))
        ctx.stroke(p, with: .color(Color.primary.opacity(0.95)), lineWidth: 1.5)
        x += 4.5
      }
    }
  }
}

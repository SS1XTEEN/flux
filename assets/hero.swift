import AppKit
import SwiftUI
import WidgetKit

// 生成 README 主图：python3 build.py --hero
//
// Flux 是「通量」，即穿过一个面的场线数量。这里让一束线沿着应用图标的曲线穿过一张卡片：
// 线的颜色就是卡片上 Token 条的三种颜色，数量比例也和它一致。
// 卡片是真实的小组件界面，数据是虚构的；背景透明，直接融进 GitHub 的深浅主题。

let size = CGSize(width: 880, height: 420)
let sample = Reading(
  at: 0, balance: "84.60", values: ["412", "10400000", "2104000", "836000", "7460000", "6.4182"])

func hex(_ v: Int) -> Color {
  Color(
    red: Double(v >> 16) / 255, green: Double((v >> 8) & 255) / 255, blue: Double(v & 255) / 255)
}

struct Stream: View {
  let lines = 42
  var body: some View {
    let part = [4, 2, 3].map { sample.number(sample.values[$0]) }  // 缓存、输入、输出
    let total = part.reduce(0, +)
    Canvas { ctx, size in
      for i in 0..<lines {
        let f = (Double(i) + 0.5) / Double(lines)
        let lane = f * 2 - 1
        var line = Path()
        for x in stride(from: 0.0, through: size.width, by: 2) {
          let d = x - size.width / 2
          let center = size.height / 2 - 78 * tanh(d / 210)
          let spread = 74 + pow(max(abs(d) - 150, 0) / 290, 1.8) * 44
          let point = CGPoint(x: x, y: center - lane * spread * (1 + 0.15 * lane * lane))
          if x == 0 { line.move(to: point) } else { line.addLine(to: point) }
        }
        let color = f < part[0] / total ? 0x4597f6 : f < 1 - part[2] / total ? 0xa1cafa : 0xae91df
        ctx.stroke(line, with: .color(hex(color)), lineWidth: 1.1)
      }
    }
    .mask {
      LinearGradient(
        stops: [
          .init(color: .clear, location: 0), .init(color: .black, location: 0.2),
          .init(color: .black, location: 0.8), .init(color: .clear, location: 1),
        ], startPoint: .leading, endPoint: .trailing)
    }
  }
}

struct Hero: View {
  let scheme: ColorScheme
  var body: some View {
    let dark = scheme == .dark
    let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
    ZStack {
      Stream()
      Card(
        reading: sample, slot: 1, name: "主力站", scope: "总计", period: "今日", source: "16:32",
        plain: true
      )
      .environment(\.colorScheme, scheme)
      .frame(width: 344, height: 164)
      .background(dark ? hex(0x171b23) : .white)
      .clipShape(shape)
      .overlay(shape.strokeBorder(dark ? .white.opacity(0.1) : .black.opacity(0.07)))
      .shadow(color: dark ? .black.opacity(0.5) : hex(0x1d3a6b).opacity(0.16), radius: 24, y: 12)
      .scaleEffect(1.22)
    }
    .frame(width: size.width, height: size.height)
  }
}

@main struct Generate {
  @MainActor static func main() throws {
    _ = NSApplication.shared
    let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    for (name, scheme) in [("hero-light", ColorScheme.light), ("hero-dark", .dark)] {
      let renderer = ImageRenderer(content: Hero(scheme: scheme))
      renderer.scale = 2
      let png = NSBitmapImageRep(cgImage: renderer.cgImage!).representation(
        using: .png, properties: [:])!
      try png.write(to: folder.appendingPathComponent(name + ".png"))
    }
  }
}

import CoreGraphics
import CoreText
import Foundation

// Synthetic window in memory. Pixel coordinates start at the upper left.
enum Scene {
  static let width = 1280, height = 800
  static let bounds = CGRect(x: 0, y: 0, width: width, height: height)
  static let fps = 30
  static let durations = [1, 2, 3, 6, 12, 30]
  enum State: String, CaseIterable {
    case idle, toast, status, moved, dialog, caret, badge
    var goal: (String, CGRect)? {
      switch self {
      case .toast: return ("已复制", CGRect(x: 928, y: 132, width: 286, height: 64))
      case .status: return ("已保存", CGRect(x: 724, y: 68, width: 162, height: 48))
      case .moved: return ("下一步", CGRect(x: 760, y: 697, width: 144, height: 52))
      case .dialog: return ("稍后提醒", CGRect(x: 666, y: 432, width: 176, height: 56))
      default: return nil
      }
    }
  }

  struct Frame {
    let state: State
    let event: Int
  }

  static func sequence() -> [Frame] {
    var frames = [Frame]()
    func push(_ state: State, _ count: Int, event: Int = 0) {
      frames += Array(repeating: Frame(state: state, event: event), count: count)
    }
    push(.idle, 5)
    var id = 0
    let order: [State] = [.toast, .status, .moved, .dialog]
    for (i, duration) in durations.enumerated() {
      for j in order.indices {
        id += 1
        push(order[(i + j) % order.count], duration, event: id)
        push(.idle, 3 + id % 5)
      }
      // Both non-text probes matter to a change detector. Neither is a text goal.
      push(.caret, 2)
      push(.idle, 2)
      push(.badge, 2)
      push(.idle, 2)
    }
    return frames
  }

  final class Raster {
    let context: CGContext
    let image: CGImage
    var pixels: UnsafePointer<UInt32> {
      UnsafePointer(context.data!.assumingMemoryBound(to: UInt32.self))
    }

    init(_ state: State) {
      let c = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)!
      func color(_ hex: Int) -> CGColor {
        CGColor(
          red: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      }
      func rect(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ hex: Int) {
        c.setFillColor(color(hex))
        c.fill(CGRect(x: x, y: height - y - h, width: w, height: h))
      }
      func text(_ label: String, _ x: Int, _ y: Int, _ size: Int = 21, _ hex: Int = 0x202939) {
        let attributes: [NSAttributedString.Key: Any] = [
          NSAttributedString.Key(kCTFontAttributeName as String):
            CTFontCreateWithName("PingFangSC-Regular" as CFString, CGFloat(size), nil),
          NSAttributedString.Key(kCTForegroundColorAttributeName as String): color(hex),
        ]
        let attributed = NSAttributedString(string: label, attributes: attributes)
        c.textPosition = CGPoint(x: x, y: height - y - size)
        CTLineDraw(CTLineCreateWithAttributedString(attributed), c)
      }

      rect(0, 0, width, height, 0xffffff)
      rect(0, 0, width, 50, 0xecefef)
      rect(0, 50, 240, 750, 0xf6f8fa)
      text("演示工作区", 570, 12)
      text("项目清单", 24, 82, 26)
      let projects = ["收件箱", "进行中", "共享文件", "我的草稿", "回收站"]
      for (index, name) in projects.enumerated() {
        text(name, 32, 152 + index * 60)
      }
      text("设计记录", 288, 76, 28)
      text(state == .status ? "已保存" : "未保存", 744, 78, 23)
      text("预览", 962, 79)
      text("导出", 1145, 79)
      rect(260, 122, 1000, 1, 0xcacfd5)
      let entries = ["会议摘要", "更新图标", "选择配色", "排版调整", "检查目录", "整理示例", "导出文件"]
      for (index, name) in entries.enumerated() {
        let y = 165 + index * 70
        text(name, 300, y, 22)
        text("草稿", 720, y, 21, 0x4f5966)
        text("编辑", 1120, y, 21, 0x176b5a)
        rect(280, y + 44, 942, 1, 0xe8ecef)
      }
      let x = state == .moved ? 760 : 1076
      rect(x, 697, 144, 52, 0x176b5a)
      text("下一步", x + 39, 711, 22, 0xffffff)
      switch state {
      case .toast:
        rect(928, 132, 286, 64, 0x223647)
        text("已复制", 1026, 147, 26, 0xffffff)
      case .dialog:
        rect(382, 266, 516, 270, 0x7c8996)
        rect(384, 268, 512, 266, 0xf4f8fc)
        text("更新通知", 452, 302, 28)
        text("有新的文档版本", 452, 356, 23)
        rect(666, 432, 176, 56, 0x176b5a)
        text("稍后提醒", 706, 446, 24, 0xffffff)
      case .caret: rect(413, 166, 1, 24, 0x182731)
      case .badge: rect(170, 156, 12, 12, 0xce3425)
      default: break
      }
      context = c
      image = c.makeImage()!
    }
  }
}

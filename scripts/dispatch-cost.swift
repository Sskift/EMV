import Foundation
import VoiceCore

/// Time only the main-actor path. No network task or actuator is run while
/// measuring offer(). Report the one-time building of the immutable targets
/// separately so moving work out of the hot path is visible.
@main @MainActor enum DraftCost {
  static let cases = [
    (
      "count", ["增加", "减少", "重置", "编辑", "全部", "今天", "已完成", "未完成"],
      ["请", "请帮", "请帮我把", "请帮我把这个数", "请帮我把这个数减去", "请帮我把这个数减去1"]
    ),
    (
      "view", ["今天", "全部", "未完成", "已完成", "收件箱", "下载", "已加星标", "明天"],
      ["帮我", "帮我看", "帮我看看", "帮我看看那", "帮我看看那些未完成", "帮我看看那些未完成的任务"]
    ),
    (
      "media", ["上一首", "下一首", "提高音量", "降低音量", "播放", "暂停", "静音", "循环"],
      ["太", "太吵", "太吵了，帮我", "太吵了，帮我把", "太吵了，帮我把声音", "太吵了，帮我把声音关掉"]
    ),
    (
      "open", ["按日期", "评分优先", "价格升序", "价格降序", "默认", "附近", "销量优先", "最新上架"],
      ["让", "让评价", "让评价最高", "让评价最高的排在", "让评价最高的排在最上面"]
    ),
  ]
  static func main() async {
    let repeats = 40
    print("policy,controls,phase,n,p50_ms,p95_ms,max_ms")
    for size in [8, 100] {
      for policy in [DraftPolicy.views, .selective] {
        var preparation = [Double]()
        var offer = [Double]()
        var route = [Double]()
        for i in 0...repeats {
          for (_, main, utterance) in cases {
            let labels = main + (8..<size).map { "文档资料夹" + String($0) }
            let t = Latency.now()
            let targets = labels.enumerated().map {
              Target($0.offset + 1, $0.element, "AXButton", .zero)
            }
            if i > 0 { preparation.append(Latency.now() - t) }
            let gate = Overlap(.predict, policy: policy)
            for text in utterance {
              let start = Latency.now()
              if (try? Router.preview(text, in: targets)) == nil {
                gate.offer(text, targets: targets, predicted: nil) { _ in throw CancellationError()
                }
              }
              if i > 0 { offer.append(Latency.now() - start) }
            }
            let final = utterance.last!
            let before = Latency.now()
            _ = try? ViewIntent.resolve(final, in: targets)
            if i > 0 { route.append(Latency.now() - before) }
            gate.cancel()
            await Task.yield()
          }
        }
        for (label, m) in [("targets", preparation), ("partial", offer), ("view", route)] {
          print(
            policy, size, label, m.count,
            String(format: "%.5f", Latency.percentile(m, 0.5)),
            String(format: "%.5f", Latency.percentile(m, 0.95)),
            String(format: "%.5f", m.max()!), separator: ",")
        }
      }
    }
  }
}

import Foundation
import VoiceCore

/// Isolate the per-label screen filtering cost. No real AX or OS input.
@main enum LabelCost {
  @inline(never) static func reference(_ name: String) -> Bool {
    let t = name.lowercased()
    return name.count > 120 || name.contains("@") || name.contains("://")
      || [
        "密码", "验证码", "口令", "密钥", "password", "secret", "sk-", "api key", "apikey", "bearer ",
        "passcode",
      ].contains { t.contains($0) }
      || name.range(of: "[a-zA-Z0-9_-]{28,}|[0-9]{8,}", options: .regularExpression) != nil
  }
  static func main() {
    print("labels,policy,hidden,n,p50_ms,p95_ms")
    let base = [
      "进入", "搜索订单", "任务", "明天的日程", "取消", "Download", "Selection", "云端项目",
      "密码", "主页", "PassCode", "Zoom In", "Account", "下一首", "星期一", "致电", "返回",
    ]
    for n in [12, 100, 160] {
      let texts = (0..<n).map { base[$0 % base.count] + String($0) }
      let hidden = texts.filter(reference).count
      var measurements = [[Double](), [Double]()]
      for round in 0...100 {
        for variant in [round % 2, (round + 1) % 2] {
          let f = variant == 0 ? reference : ScreenText.isPrivate
          let start = Latency.now()
          let k = texts.filter(f).count
          let duration = Latency.now() - start
          precondition(k == hidden)
          if round > 0 { measurements[variant].append(duration) }
        }
      }
      for i in 0...1 {
        let values = measurements[i]
        print(
          n, i == 0 ? "previous" : "current", hidden, values.count,
          String(format: "%.5f", Latency.percentile(values, 0.5)),
          String(format: "%.5f", Latency.percentile(values, 0.95)), separator: ",")
      }
    }
  }
}

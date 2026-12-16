// Dedicated single-session replay of the measured .views policy.
// No macOS permissions or credentials are read. The provider is opt-in.
import Foundation
import VoiceCore

struct Request: Decodable {
  var base: String?
  var key: String?
  var limit: Int?
  var labels: [String]?
  var mode: String?
  var partial: String?
  var final: String?
  var mock: Bool?
}
struct Answer: Encodable {
  var status: String
  var at = Latency.now()
  var selected: String?
  var launches: Int?
  var spent: Int?
  var source: String?
  var start: Double?
  var first: Double?
  var end: Double?
  var reason: String?
}
@main @MainActor final class Trial {
  let allowed: Set<String> = [
    "增加", "减少", "重置", "提高音量", "降低音量", "静音", "播放", "暂停", "全部", "已完成", "今天", "已加星标", "未完成", "未读",
    "已读", "收件箱", "显示比例", "增大字号", "减小字号", "原始大小", "下一首", "上一首", "清除标记", "恢复默认", "切换全屏", "上一页", "下一页",
  ]
  var config: PlannerConfig?
  var cap = 0
  var spent = 0
  var net = false
  var work: Overlap?
  var targets = [Target]()
  func execute(_ msg: Request) async throws -> Answer {
    if let limit = msg.limit {
      guard cap == 0, (1...16).contains(limit) else { throw Problem("limit") }
      if msg.mock != true {
        guard CommandLine.arguments.dropFirst().elementsEqual(["--cloud"]), let base = msg.base,
          let key = msg.key, let url = URL(string: base),
          url.scheme == "https", url.port == nil,
          url.host?.hasSuffix(".cn-beijing.maas.aliyuncs.com") == true,
          url.path == "/compatible-mode/v1"
        else { throw Problem("provider") }
        config = try PlannerConfig(base: base, model: "deepseek-v4.1-flash-1214", key: key)
        net = true
      }
      cap = limit
      return Answer(status: "ready", spent: spent)
    }
    if let labels = msg.labels {
      guard cap > 0, work == nil, labels.count > 1, labels.count <= 20,
        Set(labels).count == labels.count, Set(labels).isSubset(of: allowed), let mode = msg.mode,
        let strategy = OverlapMode(rawValue: mode)
      else { throw Problem("synthetic controls only") }
      targets = labels.enumerated().map { Target($0.offset + 1, $0.element, "AXButton", .zero) }
      work = Overlap(strategy, policy: .views)
      if net { Network.warmPlanner(config) }
      return Answer(status: "begin", spent: spent)
    }
    let operation: Overlap.Operation = { [self] proposal in
      try Task.checkCancellation()
      guard self.spent < self.cap else { throw Problem("exhausted") }
      self.spent += 1
      if let client = self.config {
        return try await Network.timedPlan(
          client, proposal: proposal, app: "EMV 控件练习", targets: self.targets, allowRetry: false)
      }
      let now = Latency.now()
      return PlanTimes(
        Step(.click(1)), start: now, first: nil, end: now,
        choices: proposal.groups.indices.map { Step(.click($0 + 1)) })
    }
    if let text = msg.partial, let w = work {
      if !Spoken.eligible(text) || (try? Router.preview(text, in: targets)) != nil {
        w.discard()
      } else {
        w.offer(text, targets: targets, predicted: nil, operation: operation)
      }
      return Answer(status: "partial", launches: w.launches, spent: spent)
    }
    if let text = msg.final, let w = work {
      defer {
        w.cancel()
        work = nil
      }
      guard Spoken.eligible(text), (try? Router.route(text, in: targets)) == nil else {
        return Answer(status: "reject", spent: spent)
      }
      do {
        let v = try await w.resolve(text, sameContext: true, operation: operation)
        guard !v.step.more, case .click(let id) = v.step.action,
          let name = targets.first(where: { $0.id == id })?.name
        else {
          return Answer(
            status: "abstain", launches: w.launches, spent: spent, source: w.source.rawValue,
            start: v.start, first: v.first, end: v.end)
        }
        try TargetCheck.verify(v.step, text: text, targets: targets)
        return Answer(
          status: "ready", selected: name, launches: w.launches, spent: spent,
          source: w.source.rawValue, start: v.start, first: v.first, end: v.end)
      } catch {
        return Answer(
          status: "reject", launches: w.launches, spent: spent,
          reason: error is Problem ? "protocol" : "io")
      }
    }
    return Answer(status: "pong", spent: spent)
  }
  static func main() async {
    let app = Trial()
    while let line = await Task.detached(operation: { readLine() }).value {
      do {
        let query = try JSONDecoder().decode(Request.self, from: Data(line.utf8))
        let response = try await app.execute(query)
        let data = try JSONEncoder().encode(response)
        print(String(decoding: data, as: UTF8.self))
        fflush(stdout)
      } catch {
        print("{\"status\":\"failed\"}")
        fflush(stdout)
        exit(2)
      }
    }
  }
}

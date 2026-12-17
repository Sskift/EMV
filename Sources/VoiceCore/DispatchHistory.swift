import Foundation

/// One transient receipt per request. Store relative, acknowledged send
/// timestamps only. Acknowledgment does not imply a visible state change.
public struct DispatchTimeline: Sendable {
  public private(set) var activation: Double?
  public private(set) var first: Double?
  public private(set) var last: Double?
  public private(set) var count = 0
  public init() {}

  public mutating func record(_ elapsed: Double, switching: Bool = false) {
    guard elapsed.isFinite, elapsed >= 0, elapsed >= (last ?? activation ?? 0) else { return }
    if switching {
      guard activation == nil, first == nil else { return }
      activation = elapsed
      return
    }
    first = first ?? elapsed
    last = elapsed
    count += 1
  }

  public func note(acousticToFinal: Double?) -> String {
    let added = acousticToFinal ?? 0
    guard added.isFinite, added >= 0, activation != nil || first != nil else { return "" }
    func ms(_ elapsed: Double) -> String { String(format: "%.0f ms", added + elapsed) }
    var parts = [String]()
    if let activation { parts.append("切窗请求 " + ms(activation)) }
    if let first { parts.append((count > 1 ? "首步派发 " : "操作派发 ") + ms(first)) }
    if count > 1, let last { parts.append("末步派发 " + ms(last)) }
    return "  ·  " + (acousticToFinal == nil ? "定稿后" : "音尾后") + parts.joined(separator: "，")
  }
}

/// Local first-dispatch timings only. No text, audio, app identifiers, labels,
/// coordinates, wall-clock timestamps or credentials are accepted or persisted.
public struct DispatchHistory: Sendable {
  public enum Group: String, Sendable, CaseIterable {
    case keyLocal = "按键 · 本机"
    case keyRemote = "按键 · DeepSeek"
    case liveLocal = "连续 · 本机"
    case liveRemote = "连续 · DeepSeek"
    case reviewed = "含人工确认"
    case exercise = "任务清单练习"
  }
  private struct Item: Sendable {
    let group: Group
    let total: Double
    let speech: Double
    let wait: Double?
  }
  public struct Summary: Sendable {
    public let group: Group
    public let count: Int
    public let under500: Int
    public let median: Double
    public let p95: Double
    public let speech: Double
    public let wait: Double?
  }
  public static let capacity = 100
  private var items = [Item]()
  public init() {}

  /// Call after confirmed delivery of a voice command's first system event.
  /// Missing acoustic timestamps, previews and lab actions cannot form samples.
  public mutating func record(
    acousticToFinal: Double?, finalToSend: Double?, modelWait: Double?,
    live: Bool, remote: Bool, reviewed: Bool, exercise: Bool
  ) {
    guard let speech = acousticToFinal, let sent = finalToSend,
      speech.isFinite, sent.isFinite, speech >= 0, sent >= 0,
      (speech + sent).isFinite
    else { return }
    if let wait = modelWait, !wait.isFinite || wait < 0 || wait > sent { return }
    let group: Group
    if reviewed {
      group = .reviewed
    } else if exercise {
      group = .exercise
    } else if live {
      group = remote ? .liveRemote : .liveLocal
    } else {
      group = remote ? .keyRemote : .keyLocal
    }
    items.append(
      Item(group: group, total: speech + sent, speech: speech, wait: remote ? modelWait : nil))
    if items.count > Self.capacity { items.removeFirst(items.count - Self.capacity) }
  }
  public func summaries() -> [Summary] {
    func median(_ values: [Double]) -> Double {
      let v = values.sorted()
      let m = v.count / 2
      return v.count.isMultiple(of: 2) ? v[m - 1] / 2 + v[m] / 2 : v[m]
    }
    return Group.allCases.compactMap { g -> Summary? in
      let group = items.filter { $0.group == g }
      guard !group.isEmpty else { return nil }
      let totals = group.map(\.total)
      let waits = group.compactMap(\.wait)
      return Summary(
        group: g, count: totals.count,
        under500: totals.filter { $0 < 500 }.count,
        median: median(totals), p95: Latency.percentile(totals, 0.95),
        speech: median(group.map(\.speech)), wait: waits.isEmpty ? nil : median(waits))
    }
  }
}

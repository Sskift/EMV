import Foundation

/// A completed navigation clause followed by a literal, read-only destination.
/// No side effects are possible here. In particular, splitting text cannot grant
/// permission for a click. The app still applies its ordinary review policy.
public struct NavigationPair: Equatable, Sendable {
  public let first: String
  public let label: String
  public let click: Bool
  private static let connectors = ["然后", "接着", "随后", "，再", ",再"]
  private static let boundaries = CharacterSet(charactersIn: " ，,。")
  private static let leadVerbs = [
    "查看", "显示", "列出", "筛选", "只看", "找到", "找出", "给我看", "我想看", "切换到", "切到", "看看", "展示",
  ]
  private static let detailNames: Set<String> = [
    "查看详情", "详情", "详细信息", "查看详细信息", "更多信息", "viewdetails", "showdetails", "details",
  ]
  private static let bad = [
    "如果", "除非", "不", "别", "等一下", "取消", "停止", "错了", "忽略", "算了", "再说", "先等", "或", "同时", "但是", "改成",
    "而是", "不用", "？", "?", "是否", "能否", "不要", "只要", "再去", "以及", "还有", "另外", "记得", "之前", "之后", "并且",
    "并", "假如", "或者", "可不可以", "还要", "执行", "包含", "弹出", "隐私",
  ]
  private static func halves(_ text: String) -> (String, String)? {
    let clean = Spoken.key(text)
    guard clean.count <= 86, Router.safeText(clean), !Router.requiresApproval(clean),
      !bad.contains(where: { clean.contains($0) }),
      clean.unicodeScalars.allSatisfy({
        (0x4e00...0x9fff).contains($0.value) || boundaries.contains($0)
      })
    else { return nil }
    let seen = connectors.compactMap { clean.range(of: $0) }
    guard seen.count == 1, let r = seen.first else { return nil }
    let left = String(clean[..<r.lowerBound]).trimmingCharacters(in: boundaries)
    let right = String(clean[r.upperBound...]).trimmingCharacters(in: boundaries)
    guard !connectors.contains(where: { right.contains($0) }),
      Spoken.eligible(left), left.count >= 4,
      !left.contains(where: { "，,。".contains($0) }),
      !right.contains(where: { "，,。".contains($0) })
    else { return nil }
    var test = left
    for prefix in ["请", "麻烦", "你", "先", "帮我", "先"] where test.hasPrefix(prefix) {
      test = String(test.dropFirst(prefix.count))
    }
    guard leadVerbs.contains(where: { test.hasPrefix($0) }),
      ![
        "点击", "点开", "再", "打开", "指向", "编辑", "修改", "移动", "选择", "设置", "保存", "清除", "标记为", "选中", "双击",
        "选项或",
      ].contains(where: { test.contains($0) })
    else { return nil }
    return (left, right)
  }
  /// Preserve the first full clause while the ASR is still revising the rest.
  /// Final acceptance always calls parse again and compares the whole clause.
  public static func leading(_ text: String) -> String? {
    if let l = halves(text)?.0 { return l }
    let s = Spoken.key(text)
    if let last = s.last, ["然", "接", "随"].contains(String(last)) {
      return halves(String(s.dropLast()) + "然后")?.0
    }
    return nil
  }
  /// A repeated object on a follow-up must not fall through to the open
  /// planner. Never trim it and turn a malformed utterance into a click.
  static func repeatedDestination(_ text: String) -> Bool {
    guard let (_, right) = halves(text), let query = Router.query(right) else { return false }
    let label = query.label
    for name in detailNames where label.hasPrefix(name) && label.count > name.count {
      let repeated = String(label.dropFirst(name.count))
      if repeated.count > 1 && name.hasSuffix(repeated) { return true }
    }
    guard label.count >= 4, label.count.isMultiple(of: 2) else { return false }
    let half = String(label.prefix(label.count / 2))
    return label == half + half && Router.navigation(Target(1, half, "AXButton", .zero))
  }
  public static func parse(_ text: String) -> NavigationPair? {
    guard let (left, right) = halves(text), let query = Router.query(right),
      !query.label.isEmpty, Router.number(query.label) == nil,
      !Router.requiresApproval(query.label)
    else { return nil }
    let name = query.label
    guard detailNames.contains(name) || Router.navigation(Target(1, name, "AXButton", .zero)) else {
      return nil
    }
    return NavigationPair(first: left, label: name, click: query.click)
  }
  public func validateFirst(_ step: Step, in targets: [Target]) throws {
    try TargetCheck.verify(step, text: first, targets: targets)
    guard !step.more, case .click(let id) = step.action,
      let hit = targets.first(where: { $0.id == id }),
      Router.navigation(hit), hit.token != label,
      targets.filter({ $0.token == hit.token }).count == 1,
      !Self.detailNames.contains(label) || !targets.contains(where: { $0.token == label })
    else { throw Problem("首步未匹配唯一的浏览控件，已停止") }
  }
  public func next(in targets: [Target]) throws -> Action? {
    let matches = targets.filter { $0.token == label }
    guard !matches.isEmpty else { return nil }
    guard matches.count == 1, let target = matches.first,
      Router.navigation(target)
        || (Self.detailNames.contains(target.token)
          && ["AXButton", "AXLink"].contains(target.role))
    else { throw Problem("后续目标有歧义，已停止") }
    return click ? .click(target.id) : .point(target.id)
  }
}

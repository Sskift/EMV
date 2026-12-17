import Foundation

/// A local fallback for explicitly requested controls on English-language
/// desktops. Literal AX names have priority. Only exact, unambiguous button
/// names qualify. Never treat an ordinal (e.g. "点击七") as a keypad digit.
public enum LocalizedButton {
  private static let common: [String: [String]] = [
    "显示侧边栏": ["show sidebar"], "隐藏侧边栏": ["hide sidebar"],
    "切换侧边栏": ["toggle sidebar"], "搜索": ["search"],
    "放大": ["zoom in"], "缩小": ["zoom out"],
    "上一页": ["previous page"], "下一页": ["next page"],
    "上一项": ["previous item"], "下一项": ["next item"],
    "列表视图": ["list view"], "网格视图": ["grid view"],
  ]
  private static let keypad: [String: [String]] = {
    var aliases = [
      "小数点": ["point", "decimal", "小数点"], "百分号": ["percent", "百分比"],
      "加号": ["add", "加"], "减号": ["subtract", "减"], "乘号": ["multiply", "乘"],
      "除号": ["divide", "除"], "等号": ["equals", "等于"], "正负号": ["change sign", "更改正负号"],
    ]
    for (i, digit) in "零一二三四五六七八九".enumerated() {
      aliases["数字" + String(digit)] = [String(i)]
      aliases["数字" + String(i)] = [String(i)]
    }
    return aliases
  }()

  // A truncated list may hide the literal Chinese label or a second valid
  // translation. This index only widens duplicate detection, never routing.
  private static func index(_ table: [String: [String]]) -> [String: Set<String>] {
    var groups = [String: Set<String>]()
    for (key, names) in table {
      let tokens = Set(([key] + names).map(Router.token))
      var group = tokens
      for token in tokens {
        if let existing = groups[token] { group.formUnion(existing) }
      }
      // Two different utterances can map to one key, e.g. 数字七 and 数字7.
      for token in group { groups[token] = group }
    }
    return groups
  }
  private static let commonGroups = index(common)
  private static let keypadGroups = index(keypad)

  public static func verificationTokens(for target: Target, bundle: String) -> Set<String> {
    guard target.role == "AXButton" else { return [target.token] }
    var tokens = commonGroups[target.token] ?? [target.token]
    if bundle == "com.apple.calculator", let keys = keypadGroups[target.token] {
      tokens.formUnion(keys)
    }
    return tokens
  }

  public static func resolve(_ text: String, bundle: String, targets: [Target]) throws -> Action? {
    guard !targets.isEmpty, let request = Router.query(text),
      !text.contains(where: { "「」“”‘’\"".contains($0) }),
      !Router.requiresApproval(text),
      !targets.contains(where: { $0.token == request.label })
    else { return nil }
    let keypadNames = bundle == "com.apple.calculator" ? keypad[request.label] : nil
    guard let names = common[request.label] ?? keypadNames else { return nil }
    let candidates = targets.filter { t in
      t.role == "AXButton" && names.contains { t.name.caseInsensitiveCompare($0) == .orderedSame }
    }
    guard let target = candidates.first else { return nil }
    guard candidates.count == 1, target.id > 0,
      targets.filter({ $0.id == target.id }).count == 1
    else { throw Problem("有多个同名按钮，请先显示编号再指定目标。") }
    return request.click ? .click(target.id) : .point(target.id)
  }
}

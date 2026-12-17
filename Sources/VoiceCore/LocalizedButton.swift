import Foundation

/// A local fallback for explicitly requested controls on English-language
/// desktops. Literal AX names have priority. Only exact, unambiguous button
/// names qualify. Never treat an ordinal (e.g. "点击七") as a keypad digit.
public enum LocalizedButton {
  static let calculator = "com.apple.calculator"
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
      "除号": ["divide", "除"], "正负号": ["change sign", "更改正负号"],
    ]
    for key in ["等号", "等于号", "等于", "等号键", "等于号键", "="] {
      aliases[key] = ["equals", "等号", "等于号", "等于", "="]
    }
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
    if bundle == calculator, let keys = keypadGroups[target.token] {
      tokens.formUnion(keys)
    }
    return tokens
  }

  /// True only for arithmetic keys and the ten digits, never for window,
  /// history, unit-conversion, sidebar, or confirmation controls.
  public static func isKeypadButton(_ target: Target, bundle: String) -> Bool {
    bundle == calculator && target.role == "AXButton" && !target.token.isEmpty
      && keypadGroups[target.token] != nil
  }

  /// Only the host knows the application's identity. Never infer the bundle
  /// from a spoken name, a document title or a web page.
  static func isKeypadRequest(_ label: String, bundle: String) -> Bool {
    bundle == calculator && keypad[Router.token(label)] != nil
  }

  /// Only for rejecting possible collisions. An observed title is not a command.
  public static func keypadAliases(for name: String, bundle: String) -> Set<String>? {
    guard bundle == calculator else { return nil }
    return keypadGroups[Router.token(name)]
  }

  /// Keep the real AX title for later checks. IDs belong to one scan only.
  /// An additional alias, even in a different role, invalidates the match.
  struct Key: Equatable, Sendable {
    let name: String
    let tokens: Set<String>

    func target(in targets: [Target]) throws -> Target {
      let matches = targets.filter { tokens.contains($0.token) }
      guard matches.count == 1, let key = matches.first, key.name == name,
        key.role == "AXButton", key.id > 0, !Router.requiresApproval(key.name),
        targets.filter({ $0.id == key.id }).count == 1
      else { throw Problem("计算器按键已变化或不唯一，请核对后重试。") }
      return key
    }
  }

  static func bindKey(_ label: String, bundle: String, in targets: [Target]) throws -> Key? {
    let token = Router.token(label)
    guard bundle == calculator, let tokens = keypadGroups[token], Router.number(token) == nil
    else { return nil }
    let matches = targets.filter { tokens.contains($0.token) }
    guard matches.count <= 1 else { throw Problem("存在多个对应的计算器按键，请显示编号后指定。") }
    guard let key = matches.first, key.role == "AXButton",
      ([label] + (keypad[token] ?? [])).contains(where: {
        key.name.compare($0, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
      })
    else { return nil }
    return Key(name: key.name, tokens: tokens)
  }

  public static func resolve(_ text: String, bundle: String, targets: [Target]) throws -> Action? {
    guard !targets.isEmpty, let request = Router.query(text),
      !text.contains(where: { "「」“”‘’\"?？".contains($0) }),
      !Router.requiresApproval(text),
      !targets.contains(where: { $0.token == request.label })
    else { return nil }
    if bundle == calculator {
      var label = request.label
      if label.hasSuffix("按钮") {
        label.removeLast(2)
      } else if label.hasPrefix("按钮") {
        label.removeFirst(2)
      }
      if keypad[label] != nil {
        guard !targets.contains(where: { $0.token == label }),
          let key = try bindKey(label, bundle: bundle, in: targets)
        else { return nil }
        let target = try key.target(in: targets)
        return request.click ? .click(target.id) : .point(target.id)
      }
    }
    guard let names = common[request.label] else { return nil }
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

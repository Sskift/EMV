import Foundation

/// Literal instructions only. The caller owns observation, approval and dispatch.
/// Never cache a returned ID across steps or derive a sequence from planner output.
public struct ExplicitSequence: Equatable, Sendable {
  public struct Item: Equatable, Sendable {
    public let label: String
    public let role: String?
    public let selection: Bool
    public let requiresApproval: Bool
    fileprivate let allowEnglishSubmit: Bool
    fileprivate let quoted: Bool
    fileprivate var key: LocalizedButton.Key?
    public var command: String { (selection ? "勾选" : "点击") + label }
  }

  public let steps: [Item]
  public var boundKeypad: Bool { !steps.isEmpty && steps.allSatisfy { $0.key != nil } }

  /// A missing key can mask a later ambiguity in parse(_:bundle:in:).
  /// Check the entire literal request before permitting another observation.
  /// This predicate never binds a key or returns an action.
  public static func missingCalculatorKeys(_ text: String, bundle: String, in targets: [Target])
    -> Bool
  {
    guard bundle == LocalizedButton.calculator, let raw = try? parse(text) else { return false }
    var used = Set<String>()
    var missing = false
    for item in raw.steps {
      guard !item.quoted, !item.selection, !item.requiresApproval,
        item.role == nil || item.role == "AXButton",
        LocalizedButton.isKeypadRequest(item.label, bundle: bundle),
        let tokens = LocalizedButton.keypadAliases(for: item.label, bundle: bundle),
        used.isDisjoint(with: tokens)
      else { return false }
      used.formUnion(tokens)
      if !targets.contains(where: { tokens.contains($0.token) }) {
        missing = true
        continue
      }
      guard let key = try? LocalizedButton.bindKey(item.label, bundle: bundle, in: targets),
        (try? key.target(in: targets)) != nil
      else { return false }
    }
    return missing
  }

  private static let clickRoles: Set<String> = ["AXButton", "AXLink", "AXTab", "AXMenuItem"]
  private static let selectable: Set<String> = ["AXCheckBox", "AXRadioButton"]
  private static let roles: [(String, String)] = [
    ("radio button", "AXRadioButton"), ("menu item", "AXMenuItem"), ("checkbox", "AXCheckBox"),
    ("button", "AXButton"), ("link", "AXLink"), ("tab", "AXTab"),
    ("单选按钮", "AXRadioButton"), ("单选框", "AXRadioButton"), ("复选框", "AXCheckBox"),
    ("菜单项", "AXMenuItem"), ("标签页", "AXTab"), ("按钮", "AXButton"), ("链接", "AXLink"),
  ]
  private static let verbs = [
    "click on ", "click ", "check ", "select ", "choose ", "点击一下", "点击", "点一下", "点开",
    "单击", "点", "勾选", "选中", "选择",
  ]
  private static let resultSelection = #/把 *(.+?) *(?:都)?(?:选上|勾上|勾选上|选中|勾选)/#
  private static let selectors = ["勾选", "选中", "选择", "check ", "select ", "choose "]
  private static let commits: Set<String> = [
    "save", "apply", "submit", "confirm", "保存", "应用", "确认", "提交",
  ]
  private static let reviewNames: Set<String> = [
    "ok", "apply", "done", "finish", "continue", "proceed", "accept", "确定", "应用", "完成", "继续", "接受",
  ]
  private static let bad = Literals([
    "不要", "不想", "不许", "不点", "不选", "不勾", "不能", "先不", "暂不", "不用", "不对", "别", "取消", "未选",
    "如果", "或者", "还是", "除非", "除了", "之外", "假如", "同时", "是否", "等一下", "算了", "停下", "停止",
    "错了", "改成", "改为", "而是", "任意", "随机", "全部", "所有", "相似", "其余", "最后一个", "两次", "双击",
    "?", "？", "；", ";",
  ])
  // All expressions below are static. No target text is interpolated.
  private static let cue = try! NSRegularExpression(
    pattern: #"(?:然后|接着|接下来|随后|再|并|后[点勾选提保应确]|[,，、]|\b(?:then|and)\b)"#,
    options: .caseInsensitive)
  private static let separator: NSRegularExpression = {
    let chinese = #"(?:点|勾选|选中|选择|单击)"#
    let english = #"(?:click|check|select|choose)\b"#
    let transitions = [
      #"(?:然后|接下来|接着|随后)再?"#,
      #"(?:再|并且?|后)(?= *(?:\#(chinese)|提交|确认|保存|应用))"#,
      #"\b(?:and +then|then)\b"#,
      #"\band\b(?= +(?:\#(english)|(?:submit|confirm|save|apply)\b))"#,
    ].joined(separator: "|")
    return try! NSRegularExpression(
      pattern: #"(?:[,，]? *(?:\#(transitions))|[,，](?= *(?:\#(chinese)|\#(english)))) *"#,
      options: .caseInsensitive)
  }()
  private static let listSeparator = try! NSRegularExpression(
    pattern: #"[,，、]| +and +|和"#, options: .caseInsensitive)
  private static let literal = #/"([^"]+)"/#
  private static let bareName = #/[\p{L}\p{N}_+#-]+(?: +[\p{L}\p{N}_+#-]+){0,5}/#
  private static let embeddedVerb = #/(?i)\b(?:and|then|before|after|but|click|check|select|choose)\b/#
  private static let negative = #/(?i)\b(?:not|no|never|don['’]?t|except|unless|if|or|instead|wait|stop|cancel|nevermind|actually|anything|nothing|none|all|any|similar|random|twice|double|uncheck|deselect)\b/#
  private static let invalid = Problem("多步指令不够明确，请按顺序说出每个控件的完整名称")

  private static func trim(_ text: String) -> String {
    text.trimmingCharacters(in: .whitespaces)
  }
  @discardableResult private static func take(_ text: inout String, _ words: [String]) -> String? {
    let lower = text.lowercased()
    guard let prefix = words.first(where: lower.hasPrefix) else { return nil }
    text = trim(String(text.dropFirst(prefix.count)))
    return prefix
  }

  /// Rewrite separators outside balanced quotations only. A label cannot add a step.
  private static func split(_ text: String, at separator: NSRegularExpression) throws -> [String] {
    let parts = text.components(separatedBy: "\"")
    guard !parts.count.isMultiple(of: 2) else { throw invalid }
    let divided = parts.enumerated().map { offset, part in
      guard offset.isMultiple(of: 2) else { return part }
      return separator.stringByReplacingMatches(
        in: part, range: NSRange(part.startIndex..., in: part), withTemplate: "\n")
    }.joined(separator: "\"")
    return divided.components(separatedBy: "\n").map(trim)
  }

  /// Returns nil for non-sequences. Once a sequence starts, reject incomplete
  /// instructions as a whole, including malformed final clauses.
  public static func parse(_ text: String) throws -> ExplicitSequence? {
    let length = text.utf16.count
    guard length <= 500, cue.firstMatch(in: text, range: NSRange(location: 0, length: length)) != nil
    else { return nil }
    var body = trim(text)
    take(&body, ["麻烦你帮我", "请帮我", "帮我", "请你", "请", "麻烦", "please "])
    if take(&body, ["先", "first "]) != nil { take(&body, ["帮我", "请", "please "]) }
    let lower = body.lowercased()
    guard verbs.contains(where: lower.hasPrefix) || body.hasPrefix("把") else { return nil }
    guard Router.safeText(body) else { throw invalid }
    if let last = body.last, ".。！!".contains(last) { body.removeLast() }
    for mark in "“”「」" { body = body.replacingOccurrences(of: String(mark), with: "\"") }
    let clauses = try split(body, at: separator)
    guard clauses.count > 1 || selectors.contains(where: lower.hasPrefix)
    else { return nil }
    if body.hasPrefix("把"), clauses.first?.wholeMatch(of: resultSelection) == nil { return nil }
    guard !bad.found(in: body), body.firstMatch(of: negative) == nil else { throw invalid }
    var items: [Item] = []
    var seen = Set<String>()
    for var clause in clauses {
      if !items.isEmpty { take(&clause, ["帮我", "请"]) }
      if let match = clause.wholeMatch(of: resultSelection) {
        let checkbox = clause.hasSuffix("勾上") || clause.hasSuffix("勾选上") || clause.hasSuffix("勾选")
        clause = (checkbox ? "勾选" : "选中") + trim(String(match.1))
      }
      if !items.isEmpty, items.allSatisfy({ $0.selection }), commits.contains(clause.lowercased()) {
        clause = "Click button " + clause
      }
      guard let verb = take(&clause, verbs) else { throw invalid }
      let selecting = selectors.contains(verb)
      let checkbox = verb == "check " || verb == "勾选"
      let names = selecting ? try split(clause, at: listSeparator) : [clause]
      for name in names {
        let afterSelection = !selecting && items.contains(where: { $0.selection })
        let item = try makeItem(name, selection: selecting, checkbox: checkbox, formAction: afterSelection)
        guard seen.insert(Router.token(item.label)).inserted else {
          throw Problem("多步指令包含重复目标，已停止")
        }
        items.append(item)
        guard items.count <= 5 else { throw Problem("单次最多 5 步，请拆开说") }
      }
    }
    guard items.count >= 2 else { return nil }
    // A form may have one or more selections and at most one final action.
    if items.contains(where: { $0.selection }) && items.dropLast().contains(where: { !$0.selection }) {
      throw invalid
    }
    return ExplicitSequence(steps: items)
  }

  /// Bind a named keypad sequence once, after the host has resolved the
  /// application. Never guess a hidden next key or mix aliases with a form,
  /// a quoted name, a navigation step or an action requiring approval.
  public static func parse(_ text: String, bundle: String, in targets: [Target]) throws -> Self? {
    guard let raw = try parse(text) else { return nil }
    let keypad = raw.steps.contains {
      !$0.quoted && LocalizedButton.isKeypadRequest($0.label, bundle: bundle)
    }
    guard keypad else {
      try raw.requireBoundSymbols()
      return raw
    }
    var items = raw.steps
    var ids = Set<Int>()
    for index in items.indices {
      let item = items[index]
      guard !item.quoted, !item.selection, !item.requiresApproval,
        item.role == nil || item.role == "AXButton",
        let key = try LocalizedButton.bindKey(item.label, bundle: bundle, in: targets)
      else { throw Problem("请确认计算器中每个按键的名称，或把操作拆开说。") }
      let target = try key.target(in: targets)
      guard ids.insert(target.id).inserted else { throw Problem("多步指令包含重复按键，已停止") }
      items[index].key = key
    }
    return Self(steps: items)
  }

  // The intent classifier calls parse(_:) before a window is known. Bare
  // equals signs may identify a sequence at that point but cannot authorize
  // any step, including the first, without the host's calculator binding.
  private func requireBoundSymbols() throws {
    let unbound = steps.contains {
      !$0.quoted && $0.key == nil && ($0.label == "=" || $0.label == "＝")
    }
    if unbound { throw Self.invalid }
  }

  private static func makeItem(
    _ raw: String, selection: Bool, checkbox: Bool, formAction: Bool
  ) throws -> Item {
    var name = raw
    take(&name, ["the "])
    var role: String?
    if selection, name.hasSuffix("这个选项") { name = trim(String(name.dropLast(4))) }
    for (noun, value) in roles {
      let space = noun.first?.isASCII == true ? " " : ""
      if take(&name, [noun + space]) != nil {
        take(&name, ["labelled ", "labeled ", "名为"])
        role = value
        break
      } else if name.lowercased().hasSuffix(space + noun) {
        name = trim(String(name.dropLast(space.count + noun.count)))
        role = value
        break
      }
    }
    // Within a form, only the unquoted, explicit action 提交 can match Submit.
    // A named control in quotes always stays literal.
    let allowEnglishSubmit = formAction && name == "提交" && (role == nil || role == "AXButton")
    let quoted = name.wholeMatch(of: literal)
    if let quoted {
      name = String(quoted.1)
    } else {
      guard name.wholeMatch(of: bareName) != nil || name == "=" || name == "＝",
        name.firstMatch(of: embeddedVerb) == nil,
        !["然后", "点击", "勾选", "选中", "选择", "再点", "并且", "或", "不"].contains(where: name.contains)
      else { throw invalid }
    }
    let token = Router.token(name)
    guard !token.isEmpty, name.count <= 80, Router.number(token) == nil,
      name == trim(name), !["它", "这个", "那个", "it", "this", "that", "按钮", "button"].contains(token)
    else { throw invalid }
    if checkbox {
      guard role == nil || role == "AXCheckBox" else { throw invalid }
      role = "AXCheckBox"
    }
    if formAction && role == nil { role = "AXButton" }
    if let role, !(selection ? selectable : clickRoles).contains(role) { throw invalid }
    let review = formAction || Router.requiresApproval(name) || reviewNames.contains(token)
    return Item(
      label: name, role: role, selection: selection, requiresApproval: review,
      allowEnglishSubmit: allowEnglishSubmit, quoted: quoted != nil)
  }

  private func target(_ item: Item, in targets: [Target]) throws -> Target {
    if let key = item.key { return try key.target(in: targets) }
    let token = Router.token(item.label)
    let named = targets.filter { $0.token == token || (item.allowEnglishSubmit && $0.token == "submit") }
    guard named.count <= 1 else { throw Problem("存在同名控件，请用编号指定") }
    guard let match = named.first,
      match.name.compare(match.token == token ? item.label : "Submit",
        options: [.caseInsensitive, .widthInsensitive]) == .orderedSame,
      targets.filter({ $0.id == match.id }).count == 1
    else { throw Problem("没有找到名称完全匹配的控件「\(item.label)」") }
    guard (item.selection ? Self.selectable : Self.clickRoles).contains(match.role),
      item.role == nil || item.role == match.role
    else { throw Problem("控件类型与请求不符，已停止") }
    // Multiple choices must be independently selectable. AX doesn't identify
    // radio groups here, so never infer that a pair of radios can both be on.
    if match.role == "AXRadioButton" && steps.filter({ $0.selection }).count > 1 {
      throw Problem("不能确认多个单选项能否同时选中，已停止")
    }
    return match
  }

  public func preflight(in targets: [Target], checked: [Int: Bool]) throws {
    try requireBoundSymbols()
    let form = steps.contains(where: { $0.selection })
    for (index, item) in steps.enumerated() {
      // Benign navigation may reveal a named control in the next view.
      let token = Router.token(item.label)
      if item.key == nil, !form, index > 0,
        !steps[..<index].contains(where: { $0.requiresApproval }),
        !targets.contains(where: { $0.token == token })
      {
        continue
      }
      let match = try target(item, in: targets)
      guard !item.selection || checked[match.id] != nil else {
        throw Problem("无法确认勾选状态，已停止")
      }
    }
  }

  /// IDs are scoped to a scan. Compare the host's actual node references,
  /// never their list positions or screen coordinates. A new control may be
  /// revealed by navigation, but an initially visible one cannot be replaced.
  public func validateTransition(
    at index: Int, initial: [Target], initialChecked: [Int: Bool], current: [Target],
    checked: [Int: Bool], sameElement: (Int, Int) -> Bool
  ) throws {
    try requireBoundSymbols()
    guard steps.indices.contains(index) else { throw Self.invalid }
    let form = steps.contains(where: { $0.selection })
    for (position, item) in steps[...index].enumerated() where position == index || item.selection {
      let live = try target(item, in: current)
      let token = Router.token(item.label)
      if item.key == nil && !form && position > 0 && !initial.contains(where: { $0.token == token })
      {
        continue
      }
      let before = try target(item, in: initial)
      guard before.role == live.role, before.name == live.name, sameElement(before.id, live.id)
      else { throw Problem("多步操作目标已被替换，已停止") }
      if item.selection && (initialChecked[before.id] == nil || checked[live.id] == nil) {
        throw Problem("无法确认勾选状态，已停止")
      }
    }
    guard form else { return }

    // Never submit unrelated choices silently added by an earlier click,
    // including changes while the approval prompt was on screen. Radio
    // groups may naturally deselect another option, so compare checkboxes.
    let requested = Set(steps.filter(\.selection).map { Router.token($0.label) })
    func unrelated(_ t: Target) -> Bool {
      t.role == "AXCheckBox" && !requested.contains(t.token)
    }
    let before = initial.filter(unrelated)
    let after = current.filter(unrelated)
    let changed = Problem("其他复选项发生变化，已停止。请检查表单")
    guard before.count == after.count else { throw changed }
    for old in before {
      guard let state = initialChecked[old.id],
        let live = after.first(where: { $0.name == old.name && sameElement(old.id, $0.id) }),
        checked[live.id] == state
      else { throw changed }
    }
  }

  /// A nil action means the requested option is already selected. Unknown,
  /// ambiguous or changed controls are errors, never permission to continue.
  public func action(at index: Int, in targets: [Target], checked: [Int: Bool]) throws -> Action? {
    try requireBoundSymbols()
    guard steps.indices.contains(index) else { throw Self.invalid }
    for prior in steps[..<index] where prior.selection {
      let match = try target(prior, in: targets)
      guard checked[match.id] == true else { throw Problem("之前的勾选没有生效，已停止") }
    }
    let item = steps[index]
    let match = try target(item, in: targets)
    if item.selection {
      guard let state = checked[match.id] else { throw Problem("无法确认勾选状态，已停止") }
      if state { return nil }
    }
    let direct = "点击" + match.name
    guard let action = try Router.route(direct, in: targets), action == .click(match.id)
    else { throw Self.invalid }
    try TargetCheck.verify(Step(action), text: item.command, targets: targets)
    return action
  }
}

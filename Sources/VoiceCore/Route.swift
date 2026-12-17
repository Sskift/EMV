import CoreGraphics
import Foundation

public struct Problem: LocalizedError {
  public let errorDescription: String?
  /// A pre-dispatch inability to prove uniqueness is recoverable only via a
  /// separate, explicit choice. Never treat an uncertain dispatch as retryable.
  public enum Reason: Sendable { case unverifiedControl }
  public let reason: Reason?
  public init(_ text: String, reason: Reason? = nil) {
    errorDescription = text
    self.reason = reason
  }
}

public enum Shortcut: String, CaseIterable, Sendable {
  case find, back, forward, nextTab, previousTab, newTab, zoomIn, zoomOut, top, bottom, escape,
    address, copy, selectAll
  public var browserOnly: Bool {
    [.back, .forward, .newTab, .nextTab, .previousTab, .address].contains(self)
  }
  public var name: String {
    switch self {
    case .find: return "查找"
    case .back: return "后退"
    case .forward: return "前进"
    case .nextTab: return "下一个标签页"
    case .previousTab: return "上一个标签页"
    case .newTab: return "新建标签页"
    case .zoomIn: return "放大"
    case .zoomOut: return "缩小"
    case .top: return "回到顶部"
    case .bottom: return "到底部"
    case .escape: return "退出弹窗"
    case .address: return "地址栏"
    case .copy: return "复制"
    case .selectAll: return "全选"
    }
  }
}

/// Compile fixed literal lists once. Never interpolate window labels or
/// transcripts into the expression. Preserve Swift's canonical matching for
/// non-basic scalars, including combinations and decomposed accents.
struct Literals: Sendable {
  private let terms: [String]
  private let expression: NSRegularExpression
  init(_ terms: [String]) {
    precondition(!terms.isEmpty && terms.allSatisfy { !$0.isEmpty })
    self.terms = terms
    let pattern = terms.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
    expression = try! NSRegularExpression(pattern: pattern)
  }
  static func basic(_ value: String) -> Bool {
    value.unicodeScalars.allSatisfy {
      $0.value < 128 || (0x4e00...0x9fff).contains($0.value)
        || (0x3000...0x3029).contains($0.value) || (0x3030...0x303f).contains($0.value)
        || (0xff01...0xff5e).contains($0.value)
    }
  }
  func found(in value: String) -> Bool {
    if !Self.basic(value) {
      return terms.contains { value.contains($0) }
    }
    return expression.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count))
      != nil
  }
}

public struct Target: Equatable, Sendable {
  public let id: Int
  public let name: String
  public let role: String
  public let frame: CGRect
  public let token: String
  let sensitiveName: Bool
  public var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }
  public init(_ id: Int, _ name: String, _ role: String, _ frame: CGRect) {
    self.id = id
    self.name = name
    self.role = role
    self.frame = frame
    token = Router.token(name)
    sensitiveName = Router.approval.found(in: token)
  }
}

public enum Action: Equatable, Sendable {
  case point(Int)
  case click(Int)
  case scroll(Int)
  case key(Shortcut)
  case type(String)
  case open(String)
  case stop
  public var id: Int? {
    switch self {
    case .click(let i), .point(let i): return i
    default: return nil
    }
  }
  public func title(_ targets: [Target]) -> String {
    let label = targets.first { $0.id == id }?.name ?? "目标"
    switch self {
    case .point: return "指向 " + label
    case .click: return "点击 " + label
    case .scroll(let n): return n > 0 ? "向下滚动" : "向上滚动"
    case .key(let k): return k.name
    case .type(let value): return "输入 \(value.count) 个字符"
    case .open(let name): return "打开 " + name
    case .stop: return "停止"
    }
  }
}

public enum Router {
  private static let ignored = CharacterSet.whitespacesAndNewlines.union(
    CharacterSet(charactersIn: "，。！？,.!?、:：‘’“”「」"))
  public static func token(_ s: String) -> String {
    s.folding(
      options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
    )
    .components(separatedBy: ignored).joined()
  }
  static let simple: [String: Action] = {
    var map: [String: Action] = [:]
    func bind(_ names: String, _ a: Action) {
      for x in names.split(separator: "|") { map[token(String(x))] = a }
    }
    bind("停止|停|停下|取消|别动|算了|stop|cancel|暂停", .stop)
    bind("下滑|往下滑|向下滚动|往下滚动|向下滚|往下滚|下滚|下翻|向下翻页|往下翻|下一页|往下|向下|scroll down|page down", .scroll(600))
    bind("上滑|往上滑|向上滚动|往上滚动|向上滚|往上滚|上滚|上翻|向上翻页|往上翻|上一页|往上|向上|scroll up|page up", .scroll(-600))
    bind("往下一点|向下一点|下滑一点|往下滚一点|向下滚一点|往下滑一点|向下滚动一点|往下挪一点", .scroll(180))
    bind("往上一点|向上一点|上滑一点|往上滚一点|向上滚一点|往上滑一点|向上滚动一点|往上挪一点", .scroll(-180))
    bind("查找|页内查找|页面查找|打开查找栏|在页面中查找|页面内查找|调出查找框|find|open the find bar", .key(.find))
    bind("后退|返回上一页|回到上一页|回到之前的页面|退回上一页|go back|back", .key(.back))
    bind("前进|go forward", .key(.forward))
    bind("切换到下一个标签页|切到下一个标签页|下一个标签页|下个标签|下一个标签|下个标签页|next tab", .key(.nextTab))
    bind("切换到上一个标签页|切到上一个标签页|上一个标签页|上个标签|上一个标签|上个标签页|previous tab", .key(.previousTab))
    bind("新建标签页|新标签页|打开新标签页|开个新标签页|打开一个新标签页|新建一个标签页|新开一个标签页|new tab|open a new tab", .key(.newTab))
    bind("放大|放大一点|zoom in", .key(.zoomIn))
    bind("缩小|缩小一点|zoom out", .key(.zoomOut))
    bind("回到顶部|到顶部|回到最上面|滚动到顶部|滚回顶部|跳到顶部|回到页面顶部|go to top", .key(.top))
    bind("到底部|滚到底部|回到底部|到最下面|滚动到底部|跳到底部|跳到最下面|到页面底部|go to bottom", .key(.bottom))
    // Less confusable alternatives to the similar-sounding 顶部 and 底部.
    // Never infer the opposite direction from the previous action.
    bind("跳到文档开头|回到文档开头|移到文档开头|回到开头|跳到开头|跳到文首|回到文首|回到顶部顶部", .key(.top))
    bind("跳到文档末尾|移到文档末尾|回到文档末尾|移到末尾|跳到末尾|跳到文末|回到文末|回到最下面|回到底部底部", .key(.bottom))
    // The recognizer can expand 跳到 into 跳转到. Only accept complete,
    // direction-specific phrases; leave other misrecognitions untouched.
    bind("跳转到文档开头|跳转到开头|跳转到文首", .key(.top))
    bind("跳转到文档末尾|跳转到末尾|跳转到文末", .key(.bottom))
    bind("地址栏|定位地址栏|聚焦地址栏|把光标移到地址栏|选中地址栏|focus address bar", .key(.address))
    bind("全选|select all", .key(.selectAll))
    bind("复制|copy", .key(.copy))
    bind("退出弹窗|按esc|escape", .key(.escape))
    return map
  }()
  public static func safeText(_ s: String) -> Bool {
    !s.isEmpty && s.utf16.count <= 500 && s.rangeOfCharacter(from: .controlCharacters) == nil
  }
  /// A remote model may select the insert operation, never generate keystrokes.
  public static func quotedInput(_ s: String) -> String? {
    quotedSegments(s)?.literal
  }
  private static func quotedSegments(_ s: String) -> (literal: String, command: String)? {
    guard s.contains("\"") || s.contains("“") || s.contains("”") else { return nil }
    let normalized = s.replacingOccurrences(of: "“", with: "\"").replacingOccurrences(
      of: "”", with: "\"")
    let chunks = normalized.components(separatedBy: "\"")
    guard chunks.count == 3, safeText(chunks[1]) else { return nil }
    // A verb contained only in the quote is not an instruction to type.
    let command = chunks[0] + " " + chunks[2]
    let outside = command.lowercased()
    guard ["输入", "键入", "type ", "填写"].contains(where: { outside.contains($0) })
    else { return nil }
    return (chunks[1], command)
  }
  public static func matches(_ s: String, in targets: [Target]) -> [Target] {
    let t = token(s)
    guard !t.isEmpty else { return [] }
    let exact = targets.filter { $0.token == t }
    if !exact.isEmpty { return exact }
    if t.hasSuffix("按钮") && t.count > 2 {
      return targets.filter { $0.token == String(t.dropLast(2)) && $0.role == "AXButton" }
    }
    if let num = number(t) {
      return targets.filter { $0.id == num }
    }
    return []
  }
  public static func number(_ token: String) -> Int? {
    var s = token
    if s.hasPrefix("第") { s.removeFirst() }
    if s.hasSuffix("号") || s.hasSuffix("个") { s.removeLast() }
    if let n = Int(s), (1...160).contains(n), String(n) == s { return n }
    let digits = ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]
    if s == "两" { return 2 }
    if let single = digits.firstIndex(of: s), single > 0 { return single }
    if s.hasPrefix("一百") {
      let rest = String(s.dropFirst(2))
      if rest.isEmpty { return 100 }
      if rest.hasPrefix("零"), let v = digits.firstIndex(of: String(rest.dropFirst())), v > 0 {
        return 100 + v
      }
      if rest.contains("十"), rest.count <= 3, !rest.contains("百"), let n = number(rest),
        (10...60).contains(n)
      {
        return 100 + n
      }
      return nil
    }
    let parts = s.components(separatedBy: "十")
    if parts.count == 2, let tens = parts[0].isEmpty ? 1 : digits.firstIndex(of: parts[0]),
      let units = parts[1].isEmpty ? 0 : digits.firstIndex(of: parts[1]), tens > 0
    {
      return tens * 10 + units
    }
    return nil
  }
  private static func requestToken(_ text: String) -> String {
    var s = token(text)
    for prefix in ["麻烦你帮我", "请你帮我", "请帮我", "能不能帮我", "麻烦帮我", "帮我", "麻烦你", "帮忙", "请你", "请", "please"]
    where s.hasPrefix(prefix) {
      s = String(s.dropFirst(prefix.count))
      break
    }
    return s
  }
  public static func query(_ text: String) -> (click: Bool, label: String)? {
    let s = requestToken(text)
    for verb in [
      "点击一下", "点击", "点一下", "按一下", "点开", "单击", "点", "指向", "指一下", "指给我看", "把鼠标移到", "把鼠标移动到", "把指针移到",
      "鼠标移到", "移到", "移动到", "click",
      "pointat", "pointto", "showme",
    ] where s.hasPrefix(verb) {
      let label = String(s.dropFirst(verb.count))
      guard !label.isEmpty else { return nil }
      return (["点击一下", "点击", "点一下", "按一下", "点开", "单击", "点", "click"].contains(verb), label)
    }
    return nil
  }
  /// Partial transcripts may change. Their only permitted uses are a pointer
  /// preview, a stop signal and preparing a candidate. Never dispatch them.
  public static func preview(_ text: String, in targets: [Target] = []) throws -> Action? {
    try classify(text, targets: targets, interim: true)
  }
  public static func route(_ text: String, in targets: [Target] = []) throws -> Action? {
    try classify(text, targets: targets, interim: false)
  }
  // Refusing an action is different from mentioning a negative state, such
  // as unread mail. These are unambiguous first-person refusals or requests
  // to desist. Never search a dictation payload for a veto.
  static let refusals = Literals([
    "我不想", "我不要", "我不需要", "我不希望", "我不打算", "我又不想", "还是不想", "还是不需要",
    "千万别", "千万不要", "可别点", "别帮我", "我说别", "我说不要", "我让你别", "不想要了",
    "idon'twant", "idontwant", "idonotwant", "pleasedontclick",
  ])

  private static let refusalStarts = Dictionary(
    grouping: [
      "不要", "先别", "先不", "别", "暂时别", "不用", "不必", "不许", "停止操作", "取消操作", "donot",
      "don't", "dontclick", "dontopen", "idon'twant", "idontwant", "idonotwant",
      "不想", "不希望", "不需要", "不打算", "我不想", "我不要", "我不希望", "我不需要", "我不打算",
      "暂时不", "千万别", "千万不要", "现在不要", "现在别", "我先不",
      "不点", "不按", "不切换", "不打开", "不显示", "不执行", "不播放", "不滚动", "不输入",
    ], by: { $0.first! })
  private static let corrections = Literals([
    "不对", "说错了", "点错了", "算了", "先别", "不要点", "别点", "先不要", "还是不要", "别操作", "取消操作", "停一下", "不要了",
    "别再", "不要再", "别继续", "别动", "我说错", "先停", "先等", "停止操作", "取消点击", "撤销指令", "等一下", "算啦", "不点了",
    "不需要了", "我改主意了", "actuallydon't", "waitdon't", "nevermind",
  ])

  /// Preserve literal labels before token() strips quotes and punctuation.
  /// A role is a constraint. It never authorizes a closest-name or ordinal click.
  private struct NamedControl {
    static let roles = [
      ("单选按钮", "AXRadioButton"), ("单选框", "AXRadioButton"), ("复选框", "AXCheckBox"),
      ("菜单项", "AXMenuItem"), ("标签页", "AXTab"), ("链接", "AXLink"),
      ("按钮", "AXButton"), ("开关", "AXSwitch"),
    ]
    static let syntax = Literals(roles.map(\.0) + ["“", "”", "\"", "「", "」", "叫做", "名为", "那个叫"])
    static let command =
      #/(?:麻烦你帮我|请你帮我|请帮我|能不能帮我|麻烦帮我|帮我|麻烦你|帮忙|请你|请)?(点击一下|点击|点一下|按一下|点开|单击|点|指向|指一下) *(.+?)[。.!！]?/#
    static let bare = #/[\p{L}\p{N}_+#-]+(?: +[\p{L}\p{N}_+#-]+){0,5}/#
    static let quotes: [Character: Character] = ["“": "”", "「": "」", "\"": "\""]
    let label: String
    let role: String?
    let click, quoted: Bool
    let original: String

    static func parse(_ text: String) throws -> NamedControl? {
      guard text.utf16.count <= 256, syntax.found(in: text),
        let match = text.wholeMatch(of: command)
      else { return nil }
      let original = String(match.2).trimmingCharacters(in: .whitespaces)
      var s = original
      var role: String?
      for (word, value) in roles {
        if s.hasPrefix(word) && s.count > word.count {
          s = String(s.dropFirst(word.count)).trimmingCharacters(in: .whitespaces)
        } else if s.hasSuffix(word) && s.count > word.count {
          s = String(s.dropLast(word.count)).trimmingCharacters(in: .whitespaces)
        } else {
          continue
        }
        role = value
        break
      }
      for intro in ["那个叫做", "那个叫", "那个名为", "名为", "叫做", "叫"]
      where s.hasPrefix(intro) && role != nil {
        s = String(s.dropFirst(intro.count)).trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("的") { s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
        break
      }
      let quoted = s.first.flatMap { quotes[$0] } != nil
      if quoted, let left = s.first {
        guard s.count > 2, quotes[left] == s.last else {
          throw Problem("控件名引号不完整，已停止")
        }
        s = String(s.dropFirst().dropLast())
      }
      if s.contains(where: { "“”\"「」".contains($0) }) {
        throw Problem("请只指定一个完整的控件名")
      }
      if !quoted {
        guard role != nil, s.wholeMatch(of: bare) != nil,
          !["或者", "还是", "然后", "再点", "点击", "别点", "不要", "如果"].contains(where: s.contains)
        else { return nil }
      }
      guard safeText(s), s.count <= 80, !token(s).isEmpty else {
        throw Problem("没有听清目标，请说完整指令")
      }
      return NamedControl(
        label: s, role: role, click: !match.1.hasPrefix("指"), quoted: quoted,
        original: original)
    }

    func resolve(in targets: [Target]) throws -> Action? {
      let key = Router.token(label)
      guard Router.number(key) == nil else { throw Problem("请先显示编号，再用编号指定控件") }
      let whole = quoted ? nil : Router.token(original)
      let matches = targets.filter { $0.token == key || $0.token == whole }
      guard matches.count <= 1 else { throw Problem("存在同名控件，请用编号指定") }
      guard let candidate = matches.first else { return nil }
      let required = candidate.token == key ? label : original
      guard
        candidate.name.compare(required, options: [.caseInsensitive, .widthInsensitive])
          == .orderedSame,
        role == nil || candidate.role == role
      else { throw Problem("控件名称或类型与请求不符，已停止") }
      return click ? .click(candidate.id) : .point(candidate.id)
    }
  }

  // A quoted button title is different from a spoken correction. Do not
  // infer a click without an actual, unique button in the current scene.
  private static let directCancel = #/(?:请帮我|帮我|请)?(?:点击|点一下|单击|点) *取消[。！.!]?/#
  private static func namedCancel(_ original: String, targets: [Target]) -> Action? {
    let request = try? NamedControl.parse(original)
    let quoted =
      request?.label == "取消" && request?.quoted == true && request?.click == true
      && (request?.role == nil || request?.role == "AXButton")
    guard quoted || original.wholeMatch(of: directCancel) != nil else { return .stop }
    guard !targets.isEmpty else { return nil }
    let named = targets.filter { $0.token == "取消" }
    guard named.count == 1, named[0].name == "取消", named[0].role == "AXButton" else { return .stop }
    return .click(named[0].id)
  }

  private static func classify(_ text: String, targets: [Target], interim: Bool) throws -> Action? {
    let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let s = requestToken(original)
    if let hit = simple[s] { return hit }
    if let head = s.first, let terms = refusalStarts[head], terms.contains(where: s.hasPrefix) {
      return .stop
    }
    // Direct dictation remains literal. For a compound instruction, ignore
    // only the quoted payload so a correction *after* it still cancels.
    if !["输入", "键入", "type "].contains(where: { original.lowercased().hasPrefix($0) }) {
      let command = quotedSegments(original).map { requestToken($0.command) } ?? s
      if command.contains("取消"), query(original)?.click == true,
        command.hasSuffix("取消") || command.hasSuffix("取消按钮") || command.hasSuffix("取消按钮的")
          || (try? NamedControl.parse(original))?.label == "取消"
      {
        return namedCancel(original, targets: targets)
      }
      if refusals.found(in: command) || corrections.found(in: command)
        || ["取消", "停下", "暂停", "停止", "不要"].contains(where: {
          command.hasSuffix($0) && query(original)?.label != $0
        })
      {
        return .stop
      }
    }
    if original.contains(where: { "然接随再".contains($0) }),
      NavigationPair.repeatedDestination(original)
    {
      // Keep a valid first clause while the ASR is revising its suffix.
      if interim { return nil }
      throw Problem("听到重复的后续目标，已停止。请重新说一次")
    }
    if ["点击击", "点击点击", "点一点", "指向指向"].contains(s) { throw Problem("没有听清目标，请说完整指令") }
    // Only deduplicate pointer previews. Never turn stutter into an extra click.
    if s.hasPrefix("指向"), s.count >= 6, s.count % 2 == 0 {
      let half = String(s.prefix(s.count / 2))
      if s == half + half, let q = query(half) {
        let found = matches(q.label, in: targets)
        if found.count == 1 { return .point(found[0].id) }
        if found.count > 1 { throw Problem("存在同名控件，请用编号指定") }
      }
    }
    if [
      "点", "点击", "指向", "点一下", "按一下", "点击一下", "移到", "click", "pointat", "pointto", "输入", "键入",
      "type", "打开", "切换到", "单击", "点开", "移动到", "指一下",
    ].contains(s) {
      throw Problem("没有听清目标，请说完整指令")
    }
    for prefix in ["输入文字", "输入", "键入", "type "] where original.lowercased().hasPrefix(prefix) {
      var literal = String(original.dropFirst(prefix.count))
      while literal.first.map({ " ：:，,".contains($0) }) == true { literal.removeFirst() }
      guard safeText(literal) else { throw Problem("请输入 1–500 个字符的单行文本") }
      return .type(literal)
    }
    if !targets.isEmpty, let named = try NamedControl.parse(original) {
      return try named.resolve(in: targets)
    }
    if let q = query(original) {
      let found = matches(q.label, in: targets)
      if found.count > 1 { throw Problem("存在同名控件，请用编号指定") }
      if let only = found.first { return q.click ? .click(only.id) : .point(only.id) }
    }
    return nil
  }
  // Only an explicit per-session opt-in may skip a model click prompt, and only
  // for a small set of read-only navigation labels. Never infer trust by substring.
  public static func navigation(_ target: Target?) -> Bool {
    guard let t = target, ["AXTab", "AXButton", "AXRadioButton"].contains(t.role),
      !requiresApproval(t.name)
    else { return false }
    return [
      "全部", "今天", "昨天", "已加星标", "最近项目", "收件箱", "月视图", "周视图", "日视图", "列表视图", "网格视图", "下一页", "上一页",
      "all", "today", "yesterday", "starred", "recents", "inbox", "listview", "gridview",
      "nextpage", "previouspage",
    ].contains(t.token)
  }
  public static func requiresApproval(_ label: String) -> Bool {
    approval.found(in: token(label))
  }
  fileprivate static let approval = Literals([
    "发送", "发出", "发布", "提交", "确认", "支付", "购买", "转账", "清空", "删除", "移除", "卸载", "同意", "授权", "许可",
    "允许", "安装", "下载", "共享", "分享", "登录", "退出", "关机", "重启", "保存", "覆盖", "订阅", "下单", "上传", "结算",
    "send", "publish", "post", "submit", "confirm", "buy", "order", "pay", "transfer", "delete",
    "remove", "trash", "erase", "allow", "grant", "agree", "subscribe", "install", "share",
    "upload", "save", "purchase", "checkout", "signout", "logout", "close", "关闭",
  ])
}

public struct Latency {
  public static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }
  public static func percentile(_ x: [Double], _ q: Double) -> Double {
    guard !x.isEmpty else { return 0 }
    return x.sorted()[min(x.count - 1, max(0, Int(ceil(q * Double(x.count))) - 1))]
  }
}

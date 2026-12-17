import Foundation

/// Only explicit, locally parsed requests can reach native window management.
/// Planner text is never converted to one of these operations.
public enum WindowOperation: String, Sendable, CaseIterable {
  case activate, focus, minimize, restore, zoom, close, closeAll, list, next, previous, fullscreen
}

public enum RequestIntent: Equatable, Sendable {
  case window(WindowOperation, app: String?, title: String? = nil)
  case desktop(String, app: String? = nil, title: String? = nil)
  case answer
  case applications
  case help
  case stop
  case clarify(String)

  public var isQuestion: Bool {
    switch self {
    case .answer, .applications, .help: return true
    default: return false
    }
  }
}

/// Distinguish text, UI commands and local window management *before* asking a
/// control selector for an ID. None of these rules ever runs on model output.
public enum RequestRouter {
  private static let punctuation = CharacterSet(charactersIn: " 。.，,！!、\t\n\r")
  private static let front = [
    "", "当前", "这个", "该", "此", "活动", "前台", "当前应用", "当前应用程序",
    "前台应用", "这个应用", "这个程序", "当前程序", "当前软件", "current", "front", "the current",
  ]
  private static let danger = Literals([
    "不要", "千万别", "先别", "别关", "不关", "不是", "不想", "不能", "不许", "别动", "算了", "取消", "不需要",
    "不对", "说错", "改成", "等一下", "别再", "不要了", "不小心", "如果", "假如", "除外", "除了", "保留", "只留", "留着",
    "别的", "其他", "其它", "最后一个", "第一个", "最后的", "don't ", "dont ", "do not ", "except ", "keep ",
    "other ",
  ])
  private static let combined = Literals([
    "然后", "之后", "接着", "再把", "再关", "并且", "以及", "同时", "和", "或", "并", "跟", "，", "、", ",", "；", ";",
    " and ", " then ", " or ", " & ", "\n",
  ])
  private static let queryWords = Literals([
    "为什么", "怎么", "如何", "有没有", "什么时候", "哪儿", "什么是", "是什么", "怎么样", "是否", "告诉我", "解释", "请问",
    "有多少", "多少钱", "会不会", "能否", "怎样", "你知道", "能不能", "有啥", "算一算", "?", "？",
  ])
  private static let prefixes = [
    "现在", "请你", "请", "麻烦你", "麻烦", "帮我", "给我", "替我", "你帮我", "我想要", "我想", "能帮我", "please ",
  ]
  private static let controls = [
    "把", "将", "点", "单击", "右击", "选", "勾选", "进入", "切换", "切到", "看", "查看", "显示", "找", "查找", "搜索", "指",
    "跳", "前往", "定位", "回到", "返回", "调", "增", "减", "标记", "过滤", "筛选", "去", "展开", "折叠", "新建", "创建", "编辑",
    "滚", "滑", "播放", "暂停", "按", "移", "粘贴", "拷贝", "复制", "放大", "缩小", "聚焦", "发送", "删除", "清空", "存储",
    "保存", "提交", "输入", "键入", "填写", "打开", "开启", "click ", "point ", "show ", "select ", "choose ",
    "toggle ", "check ", "press ", "go ", "type ", "find ", "scroll ", "move ", "filter ",
    "navigate ", "switch ",
  ]
  private static let windows = ["窗口", "视窗", " window", " windows"]
  private static let closeVerbs = ["关闭", "关掉", "关上", "关了", "关", "close "]
  private static let quantities = [
    "所有的", "全部的", "所有", "全部", "全都", "通通", "统统", "都", "全", "all the ", "all ",
  ]
  private static let windowVerbs: [(WindowOperation, [String])] = [
    (.close, closeVerbs), (.minimize, ["最小化", "收起", "minimize ", "minimise "]),
    (.restore, ["取消最小化", "恢复", "还原", "展开", "restore "]),
    (.zoom, ["最大化", "放大", "缩放", "maximize ", "maximise ", "zoom "]),
    (.fullscreen, ["进入全屏", "切换全屏", "全屏显示", "全屏", "full screen "]),
    (.list, ["列出", "有哪些", "查看", "显示所有", "显示", "看看", "list "]),
    (.next, ["切换到下一个", "切到下一个", "下一个", "下个", "next "]),
    (.previous, ["切换到上一个", "切到上一个", "上一个", "上个", "previous "]),
    (.focus, ["切换到", "切换至", "切到", "聚焦", "激活", "调出", "置顶", "切换", "打开", "switch to ", "focus "]),
  ]
  private static let launch = [
    "打开应用程序", "启动应用程序", "打开应用", "启动应用", "打开", "启动", "开启", "切换到", "切换至",
    "切到", "回到", "激活", "调出", "open ", "launch ", "switch to ", "activate ",
  ]
  private static let titledScope = try! NSRegularExpression(
    pattern:
      #"^(?:在|到|去|切到|切换到)(.{1,72}?[「“"《][^」”"》]{1,120}[」”"》](?:的)?(?:窗口|视窗))(?:(?:里面|中|里|上)\s*[，,]?|，然后|然后|，|,)\s*(.+)$"#
  )
  // Some app names contain locatives (阿里云盘, 腾讯会议中心). Give an
  // explicit control verb precedence over an early 里 or 中 inside the name.
  private static let verbScope = try! NSRegularExpression(
    pattern:
      #"^(?:在|到|去|切到|切换到)([^，,。！？；;\n]{1,80}?)(?:里面|应用里|应用中|中|里|上)\s*[，,]?\s*((?:(?:请你|请|麻烦|帮我|给我)\s*){0,3}(?:点击|单击|指向|键入|输入|全选|复制|跳到|跳转到|滚动|向上|向下|显示编号|移到|定位|click |type ).*)$"#,
    options: [.caseInsensitive])
  private static let scope = try! NSRegularExpression(
    pattern:
      #"^(?:在|到|去|切到|切换到)(.{1,80}?)(?:(?:里面|应用里|应用中|中|里|上)\s*[，,]?|，然后|, then |然后|，|,)\s*(.+)$"#,
    options: [.caseInsensitive])
  private static let quote = try! NSRegularExpression(
    pattern: #"^(.{0,72}?)(?:的)?(?:名为|标题为|叫做|叫)?[「“"《]([^「」“”"《》]{1,120})[」”"》](?:的)?$"#)
  private static func parts(_ re: NSRegularExpression, _ str: String) -> (String, String)? {
    guard let m = re.firstMatch(in: str, range: NSRange(str.startIndex..., in: str)),
      let a = Range(m.range(at: 1), in: str), let b = Range(m.range(at: 2), in: str)
    else { return nil }
    return (String(str[a]), String(str[b]))
  }
  private static func trim(_ s: String) -> String { s.trimmingCharacters(in: punctuation) }
  private static func strip(_ s: inout String, _ prefixes: [String]) -> Bool {
    guard let p = prefixes.first(where: s.lowercased().hasPrefix) else { return false }
    s = trim(String(s.dropFirst(p.count)))
    return true
  }
  private static func suffix(_ s: inout String, _ endings: [String]) -> Bool {
    guard let p = endings.first(where: s.lowercased().hasSuffix) else { return false }
    s = trim(String(s.dropLast(p.count)))
    return true
  }
  private static func unpadded(_ s: String) -> String {
    var value = s
    for _ in 0..<5 {
      guard let prefix = prefixes.first(where: value.lowercased().hasPrefix) else { break }
      value = String(value.dropFirst(prefix.count).drop(while: { " ，,".contains($0) }))
    }
    return value
  }
  private static func typed(_ s: String) -> Bool {
    ["输入", "键入", "type "].contains(where: s.lowercased().hasPrefix)
  }
  private static func validName(_ x: String) -> Bool {
    !x.isEmpty && x.count <= 80
      && !x.contains(where: { "/\\:;?？!！“”「」\"《》".contains($0) || $0.isNewline })
      && !danger.found(in: x.lowercased()) && !combined.found(in: x.lowercased())
      && !ScreenText.isPrivate(x)
  }
  private static let direct = "请指定一个应用和窗口。例如「关闭 Chrome 的所有窗口」或「最小化当前窗口」。"
  private static let tabs = "窗口和标签页范围不同。请指定要操作的窗口，或说「下一个标签页」。"
  private static let clarify = RequestIntent.clarify(direct)

  /// OCR is never inferred from "click", an unmatched control, or an LLM reply.
  /// Require a separate explicit screen-text verb and a single literal label.
  public static func screenText(_ phrase: String) throws -> (click: Bool, label: String)? {
    let s = trim(unpadded(phrase))
    for (word, press) in [
      ("指向屏幕文字", false), ("指向屏幕上的文字", false),
      ("点击屏幕文字", true), ("点击屏幕上的文字", true), ("定位屏幕文字", false),
    ] {
      guard s.hasPrefix(word) else { continue }
      var label = trim(String(s.dropFirst(word.count)))
      _ = strip(&label, ["：", ":"])
      for (a, b) in [("「", "」"), ("『", "』"), ("“", "”"), ("\"", "\""), ("《", "》")] {
        if label.hasPrefix(a), label.hasSuffix(b), label.count >= 2 {
          label = trim(String(label.dropFirst().dropLast()))
          break
        }
      }
      guard !label.isEmpty, label.count <= 80, !ScreenText.isPrivate(label),
        !combined.found(in: label), !danger.found(in: label),
        !label.contains(where: { "「」『』“”\\\"《》".contains($0) || $0.isNewline })
      else { throw Problem("请说出一个简短、非私密的屏幕文字目标。") }
      return (press, label)
    }
    return nil
  }

  public static func classify(_ raw: String) -> RequestIntent {
    let original = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !original.isEmpty else { return .stop }
    // Preserve dictation case, internal and terminal punctuation.
    let bare = unpadded(original)
    if trim(bare).isEmpty { return .clarify("还没听到具体要求，请说出要做的事或问题。") }
    if typed(bare) { return .desktop(bare) }
    if (try? Router.route(original)) == .stop { return .stop }
    let s = trim(bare)
    let lower = s.lowercased()
    let t = Router.token(s)
    if t == "编号" { return .desktop("编号") }
    if ["点击关闭窗口按钮", "点击窗口关闭按钮", "点击窗口的关闭按钮", "点击关闭窗口的按钮"].contains(t) {
      return .window(.close, app: nil)
    }
    // Only repair an observed stutter for the reversible, current-window
    // minimize request. Never guess at a misheard app name or a close.
    if t == "最小化当前窗窗口" { return .window(.minimize, app: nil) }
    if ["你能做什么", "你可以做什么", "使用帮助", "使用说明", "帮助", "help", "whatcanyoudo"].contains(t) {
      return .help
    }
    if [
      "列出所有应用", "列出打开的应用", "列出正在运行的应用", "打开了哪些应用", "现在有哪些应用", "我打开了哪些应用", "有哪些应用在运行", "listapps",
      "listrunningapps",
    ].contains(t) {
      return .applications
    }
    if ViewIntent.recognizes(original) || NavigationPair.parse(original) != nil {
      return .desktop(original)
    }
    let window = windows.contains(where: lower.contains)
    let closing =
      closeVerbs.dropLast(2).contains(where: lower.contains)
      || lower.hasPrefix("close ") || lower.hasSuffix("关") || lower.hasPrefix("关")
    if window && (t.hasSuffix("有哪些窗口") || t.hasSuffix("有几个窗口") || t.hasSuffix("有多少窗口")) {
      var app = s
      _ = suffix(&app, ["？", "?"])
      _ = suffix(&app, ["有哪些窗口", "有几个窗口", "有多少窗口"])
      _ = suffix(&app, ["现在", "目前"])
      if front.contains(app) { return .window(.list, app: nil) }
      if validName(app) { return .window(.list, app: app) }
    }
    if let (name, command) = parts(titledScope, bare) ?? parts(verbScope, bare)
      ?? parts(scope, bare),
      !["页面", "当前页面", "网页", "这里"].contains(trim(name))
    {
      var app = trim(name)
      var title: String?
      if suffix(&app, ["窗口", "视窗"]) {
        if let (owner, target) = parts(quote, app) {
          app = trim(owner)
          guard !target.isEmpty, !ScreenText.isPrivate(target) else { return clarify }
          title = target
        }
        _ = suffix(&app, ["的"])
      }
      if validName(app) || front.contains(app.lowercased()) {
        let owner = front.contains(app.lowercased()) ? nil : app
        // A quoted titled window requires a named application.
        guard owner != nil || title == nil else { return clarify }
        let next = unpadded(command)
        if typed(next) { return .desktop(next, app: owner, title: title) }
        if (try? ExplicitSequence.parse(next)) != nil {
          return .desktop(next, app: owner, title: title)
        }
        // ASR sometimes duplicates the final word across a comma. Only
        // identical, reversible document directions qualify as one command.
        let repeated = ["回到底部底部", "回到顶部顶部"].contains(Router.token(next))
        if repeated || !combined.found(in: next), !danger.found(in: next.lowercased()),
          !queryWords.found(in: next.lowercased()),
          !["吗", "么", "呢"].contains(where: trim(next).hasSuffix),
          !next.contains("关闭"), !next.contains("关掉"), !next.contains("窗口"),
          controls.contains(where: next.lowercased().hasPrefix) || (try? Router.route(next)) != nil
        {
          return .desktop(next, app: owner, title: title)
        }
      }
    }
    if queryWords.found(in: lower) || ["吗", "么", "呢"].contains(where: lower.hasSuffix)
      || [
        "how ", "what ", "why ", "when ", "where ", "which ", "can ", "could ", "would ", "who ",
        "is ", "explain ", "tell me ", "write ", "请教", "讲讲", "介绍", "写一", "教我", "翻译", "如果",
      ].contains(where: lower.hasPrefix)
    {
      return .answer
    }
    if s.count > 512 { return .clarify("请把长指令拆成短句。") }
    if !window, closing, Router.query(s) != nil, !combined.found(in: lower) {
      return .desktop(s)
    }
    if closing && ["标签", "选项卡", "网页", "tab "].contains(where: lower.contains) {
      return .clarify(tabs)
    }
    if lower.contains("屏幕文字") || lower.contains("屏幕上的文字") {
      do {
        if try screenText(s) != nil { return .desktop(s) }
      } catch { return .clarify(error.localizedDescription) }
    }
    if window || closing
      || ["最小化", "最大化", "全屏", "还原", "恢复", "minimize ", "maximize ", "restore "].contains(
        where: lower.hasPrefix)
    {
      let restoring = lower.hasPrefix("取消最小化") && !closing
      let checked = restoring ? String(lower.dropFirst("取消最小化".count)) : lower
      if danger.found(in: checked) || combined.found(in: lower) { return clarify }
      if let request = parseWindow(s) { return request }
      if Router.query(s) == nil { return clarify }
    }
    // Keep unambiguous built-in commands ahead of application lookup ("打开新标签页").
    if (try? Router.route(s)) != nil || Router.query(s) != nil { return .desktop(s) }
    var app = s
    if strip(&app, launch) {
      if app.isEmpty { return .clarify("要打开哪个应用？") }
      if [
        "最近项目", "全部", "今天", "昨天", "收件箱", "已加星标", "未读", "已读", "列表视图", "网格视图", "月视图", "周视图", "设置面板",
      ].contains(Router.token(app)) {
        return .desktop(s)
      }
      if validName(app) { return .window(.activate, app: app) }
      return .clarify("请一次说一个应用名，例如「打开计算器」。")
    }
    if [
      "先帮我点", "先帮我单击", "先帮我选", "先帮我勾选", "先请帮我点", "先点击", "先点", "先单击", "先勾选", "先选择", "先选中",
      "first click ", "first check ", "first select ",
      "first choose ",
    ].contains(where: lower.hasPrefix) {
      return .desktop(s)
    }
    if controls.contains(where: lower.hasPrefix)
      || [
        "只看", "只列出", "只显示", "展示", "列出", "换成", "先显示", "先列出", "先查看", "先查找", "我要查看", "我要看", "我要找",
        "我要打开",
      ].contains(where: lower.hasPrefix)
    {
      return .desktop(s)
    }
    return .answer
  }

  private static func parseWindow(_ text: String) -> RequestIntent? {
    var value = text
    _ = strip(&value, ["请把", "把", "将", "我的", "my "])
    _ = strip(&value, ["我的", "my "])
    _ = suffix(&value, ["一下吧", "一下", "吧"])
    var all = strip(&value, quantities.filter { $0.count > 1 })
    var kind: WindowOperation?
    for (k, verbs) in windowVerbs {
      if strip(&value, verbs) || suffix(&value, verbs.filter({ !$0.hasSuffix(" ") })) {
        kind = k
        break
      }
    }
    guard var kind else { return nil }
    _ = strip(&value, ["我的", "my ", "the "])
    if strip(&value, quantities.filter { $0.count > 1 }) { all = true }
    if suffix(&value, quantities) { all = true }
    _ = strip(&value, ["我的", "my ", "the "])
    let hasWindow = suffix(&value, ["窗口", "视窗", " windows", " window"])
    if ["windows", "window"].contains(value.lowercased()) { value = "" }
    if kind == .close && !hasWindow && !text.lowercased().hasSuffix(" windows") { return clarify }
    _ = suffix(&value, ["的", "'s", "’s"])
    if suffix(&value, quantities) {
      all = true
      _ = suffix(&value, ["当中的", "里面的", "中的", "里的", "的", "'s", "’s"])
    } else {
      _ = suffix(&value, ["的", "'s", "’s"])
    }
    if strip(&value, quantities.filter { $0.count > 1 }) { all = true }
    if kind == .focus && !all {
      if suffix(&value, ["的下一个", "的下个", "下一个", "下个"]) {
        kind = .next
      } else if suffix(&value, ["的上一个", "的上个", "上一个", "上个"]) {
        kind = .previous
      }
    }
    if !all { _ = suffix(&value, ["的当前", "当前的", "的这个", "的活动", "的前台"]) }
    var title: String?
    if let (owner, name) = parts(quote, value) {
      guard !all, !name.isEmpty, !ScreenText.isPrivate(name) else { return clarify }
      title = name
      value = trim(owner)
      _ = suffix(&value, ["的"])
      if kind == .activate { kind = .focus }
    }
    let app = front.contains(value.lowercased()) ? nil : value
    if let app,
      !validName(app) || windows.contains(where: app.contains)
        || [
          "桌面", "桌面上", "电脑上", "应用", "应用程序", "程序", "软件", "电脑", "全系统", "每个应用", "所有应用", "所有程序", "所有软件",
          "所有", "全部", "浏览器", "这些", "所有打开",
        ].contains(app)
    {
      return clarify
    }
    if all {
      if kind == .close {
        if value.isEmpty { return clarify }
        kind = .closeAll
      } else if kind != .list {
        return clarify
      }
    }
    if kind == .close && text.lowercased().hasSuffix(" windows") { return clarify }
    return .window(kind, app: app, title: title)
  }
}

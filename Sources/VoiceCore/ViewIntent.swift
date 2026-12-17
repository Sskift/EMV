import Foundation

/// A final-only selector for a single visible navigation dimension.
/// A recognized paraphrase remains an inferred click, with the same review
/// policy as a model choice. This type has no way to send an event.
public enum ViewIntent {
  private enum Topic {
    case tasks, calendar, mail, other
  }
  private struct Filter {
    let names: Set<String>
    let peers: Set<String>
    let domains: Set<Topic>
  }

  private static let dates: Set<String> = ["今天", "昨天", "明天", "today", "yesterday", "tomorrow"]
  private static let unread: Set<String> = ["未读", "unread"]
  private static let read: Set<String> = ["已读", "read"]
  private static let open: Set<String> = ["未完成", "待完成", "incomplete", "todo"]
  private static let done: Set<String> = ["已完成", "completed", "done"]
  private static let all: Set<String> = ["全部", "所有", "all"]
  private static let starred: Set<String> = ["已加星标", "已标星", "星标", "starred"]
  private static let views: Set<String> = ["日视图", "周视图", "月视图", "dayview", "weekview", "monthview"]
  private static let layouts: Set<String> = ["列表视图", "网格视图", "listview", "gridview"]
  private static let tasks: Set<String> = ["任务", "事项", "事", "事情", "项目", "待办", "待办事项"]
  private static let calendar: Set<String> = ["安排", "日程", "日程安排", "行程"]
  private static let mail: Set<String> = ["消息", "通知", "邮件", "电子邮件"]
  private static let other: Set<String> = ["内容", "文件", "条目", "记录", "照片"]
  private static let filters: [String: Filter] = {
    var map = [String: Filter]()
    func add(_ aliases: [String], _ names: Set<String>, _ peers: Set<String>, _ topics: Set<Topic>)
    {
      let entry = Filter(names: names, peers: peers.subtracting(names), domains: topics)
      for alias in aliases { map[alias] = entry }
    }
    for (day, english) in [("今天", "today"), ("昨天", "yesterday"), ("明天", "tomorrow")] {
      add([day], [day, english], dates.union(all), [.tasks, .calendar])
    }
    add(
      ["未完成", "待完成", "没做完", "还没做完", "还没有做完", "没有做完", "尚未完成", "还没完成", "还没有完成"], open, done, [.tasks])
    add(["已完成", "已经完成", "已做完", "做完", "已经做完"], done, open, [.tasks])
    add(["未读", "没读", "没读过", "还没读", "还没读过", "没有读过", "还没有读过"], unread, read, [.mail])
    add(["我还没读过", "我还没有读过", "我没读过", "我没有读过"], unread, read, [.mail])
    add(["已读", "读过", "已经读过", "已经看过", "我已经读过", "我读过"], read, unread, [.mail])
    add(
      ["星标", "带星标", "打了星号", "打了星标", "已加星标", "已标星", "加了星标"], starred, all.union(done).union(unread),
      [.tasks, .mail, .other])
    add(
      ["全部", "所有"], all, dates.union(done).union(unread).union(starred).union(layouts),
      [.tasks, .calendar, .mail, .other])
    add(
      ["收件箱"], ["收件箱", "inbox"], ["发件箱", "草稿箱", "已发送", "未读", "sent", "drafts", "unread"], [.mail])
    add(["最近项目"], ["最近项目", "recents"], all.union(layouts), [.other])
    for (part, label) in [("日", "day"), ("周", "week"), ("月", "month")] {
      add([part + "视图", part + "模式"], [part + "视图", label + "view"], views, [.calendar])
    }
    add(["网格视图", "网格模式"], ["网格视图", "gridview"], layouts, [.other])
    add(["列表视图", "列表模式"], ["列表视图", "listview"], layouts, [.other])
    return map
  }()

  /// Only remove a full marker at the edge. Never delete internal words
  /// (negations, numbers, timing or the second half of a compound filter).
  @discardableResult
  private static func take(_ words: [String], from value: inout String) -> String? {
    guard let prefix = words.first(where: { value.hasPrefix($0) }) else { return nil }
    value.removeFirst(prefix.count)
    return prefix
  }

  private static func predicate(_ raw: String) -> (word: String, tab: Bool, section: Topic?)? {
    var s = Spoken.key(raw)
    // A single ASR-added terminal mark can finish an explicit polite
    // imperative. Do not normalize questions in general or change the
    // strict equality used by the speculative network planner.
    if s == raw.trimmingCharacters(in: .whitespacesAndNewlines) {
      if (s.last == "!" || s.last == "！") && (s.hasPrefix("请") || s.hasPrefix("麻烦")) {
        s.removeLast()
      } else if (s.last == "?" || s.last == "？")
        && (s.hasPrefix("能不能帮我") || s.hasPrefix("可以帮我"))
      {
        s.removeLast()
      }
    }
    guard (3...48).contains(s.count),
      s.unicodeScalars.allSatisfy({
        (0x4e00...0x9fff).contains($0.value)
          || (65...90).contains($0.value) || (97...122).contains($0.value)
      })
    else { return nil }

    take(["能不能", "可以"], from: &s)
    take(["麻烦", "请"], from: &s)
    take(["你"], from: &s)
    take(["先"], from: &s)
    take(["帮我", "给我", "帮忙"], from: &s)
    take(["先"], from: &s)
    take(["我想要", "我想", "我要"], from: &s)
    var scope: Topic?
    let switching = ["切换到", "切换成", "切到", "换到", "换成", "打开", "进入"]
    if take(["把", "将"], from: &s) != nil {
      var section = s
      if let category = take(["任务列表", "邮件列表", "列表", "日历", "视图"], from: &section),
        take(switching, from: &section) != nil
      {
        // An explicit subject constrains both the filter and the noun.
        // Keeping just the suffix would accept "把日历切换到未读邮件".
        scope = ["任务列表": .tasks, "邮件列表": .mail, "日历": .calendar][category]
        s = section
      } else if let end = ["显示出来", "列出来", "展示出来", "筛选出来", "找出来"].first(where: { s.hasSuffix($0) }) {
        s.removeLast(end.count)
      } else {
        return nil
      }
    } else if take(switching, from: &s) == nil {
      take(["只"], from: &s)
      guard take(["筛选出", "找出", "找到", "查看", "看看", "列出", "展示", "显示", "筛选", "看"], from: &s) != nil
      else { return nil }
      take(["一下"], from: &s)
      take(["那些", "这些"], from: &s)
    } else if let end = ["标签页", "选项卡", "标签"].first(where: { s.hasSuffix($0) }) {
      let tab = String(s.dropLast(end.count))
      guard (2...22).contains(tab.count), !Router.requiresApproval(tab),
        Spoken.eligible(tab),
        !["再", "之后", "然后", "和", "以及", "或", "但是", "先", "不要", "别", "如果"].contains(where: {
          tab.contains($0)
        })
      else { return nil }
      return (tab, true, nil)
    }
    return s.isEmpty ? nil : (s, false, scope)
  }

  private static func parse(_ word: String, section: Topic?) -> Filter? {
    if let exact = filters[word] {
      if let section, !exact.domains.contains(section) { return nil }
      return exact
    }
    // Match a complete category and object, preferring the longest object.
    guard let noun = objects.first(where: { word.count > $0.0.count && word.hasSuffix($0.0) })
    else { return nil }
    if let section, noun.1 != section { return nil }
    var name = String(word.dropLast(noun.0.count))
    if name.hasSuffix("的") { name.removeLast() }
    if name.count > 2, filters[name] == nil, take(["所有", "全部"], from: &name) != nil {
      guard filters[name]?.names != all else { return nil }
    }
    guard let filter = filters[name], filter.domains.contains(noun.1) else { return nil }
    return filter
  }

  private static let objects: [(String, Topic)] = {
    var result = [(String, Topic)]()
    for (words, topic) in [
      (tasks, Topic.tasks), (calendar, .calendar), (mail, .mail), (other, .other),
    ] {
      for noun in words { result.append((noun, topic)) }
    }
    result += [("要做的事", .tasks), ("要做的事情", .tasks)]
    return result.sorted { $0.0.count > $1.0.count }
  }()

  /// Preserve known navigation requests ahead of general questions and
  /// application lookup. This is a language discriminator, never a click.
  static func recognizes(_ text: String) -> Bool {
    guard let request = predicate(text) else { return false }
    return request.tab || parse(request.word, section: request.section) != nil
  }

  public static func resolve(_ text: String, in targets: [Target]) throws -> Action? {
    guard !targets.isEmpty, targets.count <= 100, let parsed = predicate(text) else { return nil }
    let candidates: [Target]
    if parsed.tab {
      let key = Router.token(parsed.word)
      candidates = targets.filter { $0.token == key }
    } else {
      guard let filter = parse(parsed.word, section: parsed.section) else { return nil }
      candidates = targets.filter { filter.names.contains($0.token) }
      if candidates.count == 1,
        !targets.contains(where: { filter.peers.contains($0.token) && Branches.allowed($0) })
      {
        return nil
      }
    }
    guard !candidates.isEmpty else { return nil }
    guard candidates.count == 1, let item = candidates.first, item.id > 0,
      targets.filter({ $0.id == item.id }).count == 1, Branches.allowed(item),
      !parsed.tab || item.role == "AXTab", !Router.requiresApproval(text)
    else { throw Problem("筛选或标签页不唯一，或控件类型不匹配。请明确指定") }
    return .click(item.id)
  }

  /// A likely local view need not consume a speculative slot. Removing a
  /// transient comma or dangling 的 is only used to decide to WAIT, never to
  /// select a target or to accept a prediction. The final is always reparsed.
  static func deferDraft(_ raw: String, in targets: [Target]) -> Bool {
    var s = raw.filter { !"，,".contains($0) }
    if s.hasSuffix("的") { s.removeLast() }
    do {
      if try resolve(s, in: targets) != nil { return true }
    } catch {
      // A duplicate or unusable target must not become a draft request.
      return true
    }
    guard let p = predicate(s), !p.tab else { return false }
    if filters.keys.contains(where: { $0.hasPrefix(p.word) && $0 != p.word }) { return true }
    // "切到设置选项" is normally followed by 卡. Preserve the draft budget
    // until the complete tab name and noun are known. This cannot press it.
    if p.word.hasSuffix("选项") || p.word.hasSuffix("选") || p.word.hasSuffix("标") {
      return targets.contains { item in
        item.role == "AXTab" && Branches.allowed(item)
          && (p.word == item.name + "选项" || p.word == item.name + "选" || p.word == item.name + "标")
      }
    }
    return false
  }

  /// Skip speculative network work only when ALL proposed completions are
  /// already local or will be rejected for ambiguity. These comparisons
  /// cannot authorize an action. The final transcript must resolve
  /// independently against the current controls.
  static func covers(_ proposal: Proposal, in targets: [Target]) -> Bool {
    let lines: [String]
    switch proposal.source {
    case .final, .quantity: return false
    case .branches: lines = proposal.groups.flatMap { $0 }
    case .exact, .phrases, .alternatives: lines = [proposal.text] + proposal.alternatives
    }
    return !lines.isEmpty
      && lines.allSatisfy { line in
        do { return try resolve(line, in: targets) != nil } catch { return true }
      }
  }

  public static func needsClickReview(
    _ action: Action, targets: [Target], inferred: Bool, navigationAllowed: Bool
  ) -> Bool {
    guard case .click(let id) = action else { return false }
    guard let found = targets.first(where: { $0.id == id }) else { return true }
    return (inferred && !navigationAllowed) || Router.requiresApproval(found.name)
  }
}

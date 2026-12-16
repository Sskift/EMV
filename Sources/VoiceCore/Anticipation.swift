import Foundation

/// Scheduling hints for open-ended speech, never an action recognizer.
/// The operands recorded here are complete planner inputs. The user's final
/// words, including their original punctuation, must still equal one of them.
enum Anticipation {
  private static func any(_ names: Set<String>, _ set: [String]) -> Bool {
    !names.isDisjoint(with: set)
  }

  /// Some objects have several common short forms. Keep the same request
  /// running across a classifier and its noun, without dropping old phrasings.
  static func enrich(_ p: Proposal, in targets: [Target]) -> Proposal {
    guard p.source == .branches, p.text.hasSuffix("把"), p.groups.count == 3,
      p.groups[0].contains(p.text + "这个数字加一")
    else { return p }
    var groups = p.groups
    groups[0] += ["这个数加1", "这个数加一"].map { p.text + $0 }
    groups[1] += ["这个数减去1", "这个数减去一"].map { p.text + $0 }
    guard Branches.valid(groups, prefix: p.text, targets: targets) else { return p }
    return Proposal(text: p.text, groups: groups, source: .branches)
  }

  /// Build a small set of *mutually exclusive* continuations from controls
  /// visible together. Each group contains synonymous surface forms. An
  /// ambiguous group must be answered with X. No IDs are assigned here.
  static func continuation(_ s: String, in targets: [Target]) -> Proposal? {
    guard (2...32).contains(s.count), targets.count <= 100,
      !s.contains(where: { "？！?!；;".contains($0) }),
      ["把", "将", "换到", "切到", "切换到", "排在", "比现在", "恢复", "从", "改成", "调成"].contains(where: s.contains)
    else { return nil }
    let names = Set(targets.filter { Branches.allowed($0) }.map(\.token))
    func has(_ values: [String]) -> Bool { any(names, values) }
    func branch(_ stem: String, _ groups: [[String]]) -> Proposal? {
      guard s.hasPrefix(stem), stem.count >= 2 else { return nil }
      let all = groups.map { $0.map { stem + $0 } }
      guard all.contains(where: { $0.contains(where: { $0.hasPrefix(s) && $0.count > s.count }) }),
        PlannerWire.useSelection(text: stem, targets: targets, history: []),
        Branches.valid(all, prefix: stem, targets: targets)
      else { return nil }
      return Proposal(text: stem, groups: all, source: .branches)
    }
    func stem(_ endings: [String], limit: Int = 4) -> String? {
      for word in endings {
        guard let r = s.range(of: word, options: .backwards),
          s.distance(from: r.upperBound, to: s.endIndex) <= limit
        else { continue }
        return String(s[..<r.upperBound])
      }
      return nil
    }
    if has(["上一首", "上一个曲目", "previoustrack"]) && has(["下一首", "下一个曲目", "nexttrack"]),
      let start = stem(["切换到", "换到", "切到"])
    {
      return branch(start, [["上一首", "上一首歌", "上一首歌曲"], ["下一首", "下一首歌", "下一首歌曲"]])
    }
    if let start = stem(["把", "将"]) {
      if has(["增大字号", "增大字体", "增大文字", "increasefontsize"]),
        has(["减小字号", "减小字体", "减小文字", "decreasefontsize"])
      {
        let nouns = ["字号", "字体", "文字"]
        return branch(
          start,
          [
            nouns.flatMap { [$0 + "调大", $0 + "调大一点", $0 + "增大一点", $0 + "放大一点"] },
            nouns.flatMap { [$0 + "调小", $0 + "调小一点", $0 + "减小一点", $0 + "缩小一点"] },
          ])
      }
      if has(["提高音量", "音量加", "增大音量", "volumeup"]),
        has(["降低音量", "音量减", "减小音量", "volumedown"]),
        has(["静音", "mute"])
      {
        let nouns = ["音量", "声音"]
        return branch(
          start,
          [
            nouns.flatMap { [$0 + "调高", $0 + "调大一点", $0 + "加1"] },
            nouns.flatMap { [$0 + "调低", $0 + "调小一点", $0 + "减1"] },
            ["声音关掉", "音量调到0", "音量调到零", "声音关了"],
          ])
      }
    }
    if let start = stem(["比现在"]), s.contains("字"),
      has(["增大字号", "增大字体", "增大文字"]), has(["减小字号", "减小字体", "减小文字"])
    {
      return branch(start, [["大一点", "大一些", "大点"], ["小一点", "小一些", "小点"]])
    }
    if let start = stem(["从"], limit: 2), s.contains("时间") || s.contains("日期"),
      has(["最新上架", "最新在前", "最新优先", "日期升序", "日期降序", "最早在前"])
    {
      return branch(start, [["新到旧", "新到旧排列", "新到旧排序"], ["旧到新", "旧到新排列", "旧到新排序"]])
    }
    if let start = stem(["排在"], limit: 2),
      has(["价格升序", "评分优先", "价格从低到高", "销量优先", "最新上架", "综合排序", "高分在前"])
    {
      return branch(
        start,
        [
          ["前面", "最前面", "最上面", "最前", "前头", "第一位"],
          ["后面", "最后面", "最下面", "最后", "后头", "末尾"],
        ])
    }
    return nil
  }

  /// Only equivalent surface forms are eligible. Never delete a word already
  /// transcribed, remove a qualifier, normalize numbers or rewrite the final.
  static func variants(_ s: String, in targets: [Target]) -> [String] {
    guard s.count >= 4 else { return [] }
    if ["最近编辑", "最近修改", "最近更新", "最近访问", "最近打开", "我收藏", "我创建"].contains(where: s.hasSuffix),
      targets.contains(where: {
        ["最近修改", "最近打开", "我的收藏", "我的文档", "最近使用", "我创建的"].contains($0.token)
      })
    {
      return ["过的文件", "过的文档", "的文件", "的文档", "过的资料", "的资料"].map { s + $0 }
    }
    if ["显示比例恢复", "缩放比例恢复", "缩放恢复"].contains(where: s.hasSuffix),
      targets.contains(where: { ["原始大小", "实际大小", "100%"].contains($0.token) })
    {
      return ["到100%", "到百分之百", "到原始大小", "到实际大小"].map { s + $0 }
    }
    return []
  }

  /// Without a meaningful end, guessing on every fragment both steals the
  /// two draft slots and sends partial private text needlessly. This only
  /// affects the predictive mode. All unsupported finals still go to resolve.
  static func plausibleNoun(_ s: String, in targets: [Target]) -> Bool {
    // The generic 的 continuations describe tasks and projects. Do not
    // forecast that object on an unrelated surface with no task filter.
    guard s.hasSuffix("的") else { return true }
    let filters: Set<String> = [
      "全部", "已完成", "未完成", "今天", "昨天", "已加星标", "tasks", "completed", "incomplete", "today",
    ]
    return targets.contains { filters.contains($0.token) && Branches.allowed($0) }
  }

  private static let uncertain = Literals([
    "算了", "等一下", "别", "否", "不要", "先不", "没确定", "如果", "还是", "比较", "不对", "搞错", "说错",
    "密码", "取消", "或者", "要不", "再看", "没有决定", "还没", "先停",
  ])
  static func canFinish(_ s: String) -> Bool {
    s.count >= 5 && !uncertain.found(in: s) && !ScreenText.isPrivate(s)
  }

  static func enough(_ s: String, for targets: [Target]) -> Bool {
    let end = [
      "一下", "一点", "一些", "一下吧", "可以了", "出来", "打开", "前面", "上面", "下面", "后面", "排序", "排列",
      "关掉", "调高", "调低", "上一页", "下一页", "播放", "静音", "清零", "归零",
      "按钮", "标签页", "选项卡", "选项", "界面", "邮件", "日程", "安排", "文件", "文档", "内容", "任务", "项目", "事项", "记录",
      "消息", "视图", "模式", "图片", "那首歌",
    ]
    if end.contains(where: s.hasSuffix) { return true }
    guard s.count >= 4 else { return false }
    return targets.contains { target in
      let label = target.name
      return label.count >= 2 && s.hasSuffix(label) && target.role != "AXTab"
        && Branches.allowed(target)
    }
  }
}

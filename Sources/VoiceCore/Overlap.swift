import Foundation

/// A draft can only run the planner. The executor is intentionally absent.
public enum OverlapMode: String, CaseIterable, Sendable {
  case serial, exact, predict
}

/// Different schedules are explicit so a timing audit can replay the
/// previous version while using the same proposal checks. The application
/// selects the current policy. None can execute on partial text.
public enum DraftPolicy: Sendable {
  case classic, views, selective
}

public enum ProposalSource: String, Sendable {
  case final, exact, phrases, alternatives, quantity, branches
}

/// Equality for replaying an in-flight request is much stricter than the
/// shortcut router. Do not remove embedded punctuation, spaces, digits, or
/// question marks. Quoted and editable values are never forecast.
public enum Spoken {
  public static func key(_ value: String) -> String {
    var s = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.hasSuffix("。") || (s.hasSuffix(".") && !s.hasSuffix("..")) { s.removeLast() }
    return s
  }
  public static func eligible(_ value: String) -> Bool {
    let s = key(value)
    guard (2...42).contains(s.count), Router.safeText(s),
      !s.contains(where: { "!?？！；;：:“”\"‘’「」@<>".contains($0) }),
      !Router.requiresApproval(s)
    else { return false }
    let lower = s.lowercased()
    return !blocked.found(in: lower) && !Router.refusals.found(in: lower)
      && !ScreenText.credentialLike(s, digits: 4, token: 24)
  }

  private static let blocked = Literals([
    "输入", "键入", "填写", "粘贴", "打字", "听写", "发送", "回复", "密码", "密钥", "验证码", "口令", "剪贴板",
    "然后", "接着", "随后", "不对", "不要", "先别", "取消", "算了", "不必", "停下", "先停", "别点", "停止",
    "type ", "type:", "write ", "paste", "dictate", "password", "secret", "bearer", "token",
    "cancel", "stop", "don't", "do not", "don’t", "dont click", "dont open",
    "不想", "不希望", "不需要", "不打算", "先不", "现在别", "不点", "不切换", "不打开", "不显示", "不执行",
  ])
}

/// Only completed *wording* is remembered. No action, model response, audio,
/// clipboard, account or text field value is stored. The owner binds the list
/// to one window and clears it on a permission or configuration change.
public struct RecentPhrases {
  private var entries: [(line: String, time: Double)] = []
  public static let lifetime = 300_000.0
  public init() {}
  public mutating func record(_ final: String, now: Double = Latency.now()) {
    guard Spoken.eligible(final) else { return }
    let t = Spoken.key(final)
    entries.removeAll { now - $0.time > Self.lifetime || $0.line == t }
    entries.append((t, now))
    if entries.count > 16 { entries.removeFirst() }
  }
  public mutating func continuation(_ partial: String, now: Double = Latency.now()) -> String? {
    let s = Spoken.key(partial)
    entries.removeAll { now - $0.time > Self.lifetime || $0.time > now }
    guard s.count >= 2,
      !["帮我", "请帮", "我想", "请你", "麻烦", "点击", "打开", "切换", "我要", "我看", "请给", "please"].contains(s)
    else { return nil }
    let found = entries.filter { $0.line.hasPrefix(s) }
    guard found.count == 1, let predicted = found.first?.line, predicted.count > s.count else {
      return nil
    }
    return predicted
  }
}

/// A small, explicit set of possible sentence endings. These are *inputs* to a
/// single model call; there is no mapping from a fixture phrase to a button.
/// The model must give a unanimous answer. The final must equal one of these
/// exact strings. Adding a qualifier, changing a digit or switching an object
/// discards the draft. Never use prefix equality as an execution condition.
public enum Endings {
  /// Guess the common one-unit continuation, never the underlying action.
  /// A different quantity invalidates the guess even if it has the same sign.
  public static func quantity(_ s: String) -> String? {
    guard s.count >= 4, ["加", "减", "加上", "减去", "增加", "减少"].contains(where: { s.hasSuffix($0) }),
      ["数字", "数量", "数值", "计数", "音量", "亮度", "大小", "字号", "尺寸", "速度", "个数"].contains(where: {
        s.contains($0)
      })
    else { return nil }
    return s + "1"
  }
  public static func variants(_ partial: String, targets: [Target]) -> [String] {
    let s = Spoken.key(partial)
    guard s.count >= 4, Spoken.eligible(s), !targets.isEmpty else { return [] }
    let contextual = [
      "显示", "查看", "我想看", "看看", "只看", "切到", "切换到", "列出", "找出", "筛选", "帮我找", "我想找", "看一下", "打开", "展示",
      "给我看",
    ]
    .contains { s.contains($0) }
    let endings = [
      "今天", "昨天", "明天", "本周", "本月", "这个月", "这周", "完成", "做完", "处理完", "结束", "未读", "已读", "收藏", "星标",
      "星号", "置顶", "归档", "标记", "过期", "过期了", "待办", "全部", "所有", "最近", "下载", "共享",
    ]
    if contextual, endings.contains(where: { s.hasSuffix($0) }) {
      let temporal = ["今天", "昨天", "明天", "本周", "本月", "这个月", "这周"].contains(where: { s.hasSuffix($0) }
      )
      var suffixes = ["的", "的任务", "的事", "的事项", "的项目", "的内容"]
      if temporal { suffixes += ["要做的事", "要做的事情", "的日程", "的安排"] }
      if ["全部", "所有"].contains(where: { s.hasSuffix($0) }) {
        suffixes += ["任务", "项目", "事项", "内容"]
      }
      return suffixes.map { s + $0 }
    }
    if s.hasSuffix("的"), contextual { return ["任务", "事", "事项", "项目", "内容"].map { s + $0 } }
    if let q = Router.query(s), !q.label.isEmpty {
      let choices = targets.filter {
        $0.token.hasPrefix(q.label) && $0.token != q.label
          && $0.name.hasPrefix(q.label) && !Router.requiresApproval($0.name)
      }
      if choices.count == 1, let name = choices.first?.name, s.hasSuffix(q.label) {
        return [String(s.dropLast(q.label.count)) + name]
      }
    }
    return []
  }
}

public struct Proposal: Equatable, Sendable {
  public let text: String
  public let alternatives: [String]
  public let source: ProposalSource
  public let groups: [[String]]
  public init(
    text: String, alternatives: [String] = [], groups: [[String]] = [], source: ProposalSource
  ) {
    self.groups = groups
    self.text = text
    self.alternatives = alternatives
    self.source = source
  }
  public func accepts(_ final: String) -> Bool {
    let key = Spoken.key(final)
    if source == .branches { return groups.contains(where: { $0.contains(key) }) }
    return key == Spoken.key(text) || alternatives.contains(key)
  }
  func compatible(_ prefix: String) -> Bool {
    // ASR can insert and later retract a comma. This only decides whether
    // to keep computing a draft. It NEVER relaxes accepts(final).
    func interim(_ v: String) -> String {
      Spoken.key(v).filter { !"，,".contains($0) }
    }
    let key = interim(prefix)
    if source == .branches {
      return groups.contains(where: { $0.contains(where: { interim($0).hasPrefix(key) }) })
    }
    return interim(text).hasPrefix(key)
      || alternatives.contains(where: { interim($0).hasPrefix(key) })
  }
}

public struct PlanTimes: Sendable {
  public let step: Step
  public let start: Double
  public let first: Double?
  public let end: Double
  public let choices: [Step]
  public init(_ step: Step, start: Double, first: Double?, end: Double, choices: [Step] = []) {
    self.choices = choices
    self.step = step
    self.start = start
    self.first = first
    self.end = end
  }
}

/// No executor callback, global tasks, disk cache or shared mutable request.
/// A turn owns at most two speculative calls, one surviving draft, and one
/// independent final call on mismatch or failure. Real HTTP counts can be
/// capped separately to account for provider-specific compatibility retries.
@MainActor public final class Overlap {
  public typealias Operation = @MainActor (Proposal) async throws -> PlanTimes
  public let mode: OverlapMode
  private struct Draft {
    let proposal: Proposal
    let job: Task<PlanTimes, Error>
    var heldRevision: String?
  }
  private var draft: Draft?
  private let policy: DraftPolicy
  // A no-I/O placeholder prevents the following partials from spinning up
  // a new request for another spelling of the same local filter.
  private var coveredView: Proposal?
  public private(set) var skippedViews = 0
  private var finalJob: Task<PlanTimes, Error>?
  private var closed = false
  public private(set) var launches = 0
  public private(set) var source = ProposalSource.final
  public private(set) var recovered = false
  public init(_ mode: OverlapMode, policy: DraftPolicy = .classic) {
    self.mode = mode
    self.policy = policy
  }
  public func discard() {
    coveredView = nil
    if !closed {
      draft?.job.cancel()
      draft = nil
    }
  }
  public func cancel() {
    coveredView = nil
    closed = true
    draft?.job.cancel()
    draft = nil
    finalJob?.cancel()
    finalJob = nil
  }
  /// The optional finishing flag is used only by the offline key-up study.
  /// Production waits for meaningful endings while the transcript drains.
  public func offer(
    _ partial: String, targets: [Target], predicted: String?, finishing: Bool = false,
    operation: @escaping Operation
  ) {
    guard !closed, mode != .serial else { return }
    let s = Spoken.key(partial)
    if let draft, Spoken.eligible(s) {
      if draft.proposal.compatible(s) {
        self.draft?.heldRevision = nil
        return
      }
      // A partial object may be a phonetic fragment that the next packet
      // replaces. Retain computation for ONE such revision without admitting
      // it to Proposal.accepts or blocking the final on that computation.
      if draft.proposal.source == .branches, s.hasPrefix(draft.proposal.text),
        draft.heldRevision == nil || draft.heldRevision == s,
        Self.unfinishedObject(s)
      {
        self.draft?.heldRevision = s
        return
      }
    }
    if let coveredView, coveredView.compatible(s), Spoken.eligible(s) { return }
    coveredView = nil
    draft?.job.cancel()
    draft = nil
    guard launches < 2, Spoken.eligible(s),
      PlannerWire.useSelection(text: s, targets: targets, history: [])
    else { return }
    let p: Proposal
    if mode == .predict, let predicted, predicted.hasPrefix(s), predicted != s,
      Spoken.eligible(predicted),
      PlannerWire.useSelection(text: predicted, targets: targets, history: [])
    {
      p = Proposal(text: predicted, source: .phrases)
    } else if mode == .predict, policy == .selective,
      let extensionPlan = Anticipation.continuation(s, in: targets)
    {
      p = extensionPlan
    } else if mode == .predict, let forecast = Branches.proposal(s, targets: targets) {
      p = policy == .selective ? Anticipation.enrich(forecast, in: targets) : forecast
    } else if mode == .predict, let next = Endings.quantity(s), Spoken.eligible(next) {
      p = Proposal(text: next, source: .quantity)
    } else {
      let suffixes =
        mode == .predict && policy == .selective ? Anticipation.variants(s, in: targets) : []
      let variants =
        mode == .predict
        ? (suffixes.isEmpty ? Endings.variants(s, targets: targets) : suffixes).filter {
          Spoken.eligible($0) && PlannerWire.useSelection(text: $0, targets: targets, history: [])
        } : []
      // Empty predicates steal the budget from the informative last syllable.
      guard !variants.isEmpty || (s.count >= 4 && !Self.incomplete(s)) else { return }
      if policy == .selective, mode == .predict, suffixes.isEmpty {
        if ViewIntent.deferDraft(s, in: targets) || !Anticipation.plausibleNoun(s, in: targets) {
          return
        }
        if variants.isEmpty && !Anticipation.enough(s, for: targets)
          && !(finishing && Anticipation.canFinish(s))
        {
          return
        }
      }
      p = Proposal(
        text: s, alternatives: variants, source: variants.isEmpty ? .exact : .alternatives)
    }
    if policy != .classic && ViewIntent.covers(p, in: targets) {
      coveredView = p
      skippedViews += 1
      return
    }
    launches += 1
    draft = Draft(
      proposal: p,
      job: Task {
        try Task.checkCancellation()
        return try await operation(p)
      })
  }
  private static func unfinishedObject(_ s: String) -> Bool {
    guard let pos = s.lastIndex(of: "把") else { return false }
    let tail = s[s.index(after: pos)...]
    return (1...2).contains(tail.count)
      && tail.unicodeScalars.allSatisfy { (0x4e00...0x9fff).contains($0.value) }
      && !tail.contains(where: { "零一两二三四五六七八九十百千万不没别停错改再后换取加减调增降低高".contains($0) })
  }
  private static func incomplete(_ s: String) -> Bool {
    if unfinishedObject(s) { return true }
    if s.contains("把"),
      ["数", "数字", "数值", "计数器", "数量", "音量", "大小", "字号", "字体", "亮度", "列表", "这个", "位置"].contains(
        where: { s.hasSuffix($0) })
    {
      return true
    }
    return [
      "帮我", "请帮我", "我想", "我想看", "我想看一下", "我想看到", "帮我看看", "给我看看", "看一下",
      "列出", "帮我找出", "显示", "请帮我把", "帮我切换到", "请帮我切换到", "我需要",
    ].contains(s)
      || [
        "帮", "要", "把", "打", "打了", "切换到", "我想", "一个", "这个", "那", "那些", "一下", "里面", "的", "还", "已经",
        "没有", "所有", "正在", "那个", "列表", "到", "先", "让我", "一个叫",
      ].contains(where: { s.hasSuffix($0) })
  }
  public func resolve(_ final: String, sameContext: Bool, operation: @escaping Operation)
    async throws -> PlanTimes
  {
    guard !closed else { throw CancellationError() }
    closed = true
    defer {
      draft = nil
      finalJob = nil
    }
    if let d = draft, sameContext, Spoken.eligible(final), d.proposal.accepts(final) {
      do {
        var ready = try await wait(d.job)
        try Task.checkCancellation()
        guard draft != nil else { throw CancellationError() }
        if d.proposal.source == .branches {
          let lines = d.proposal.groups
          guard let i = lines.firstIndex(where: { $0.contains(Spoken.key(final)) }),
            ready.choices.count == lines.count, case .click = ready.choices[i].action
          else { throw Problem("终稿没有对应的候选动作") }
          ready = PlanTimes(
            ready.choices[i], start: ready.start, first: ready.first, end: ready.end)
        }
        guard !ready.step.more, let id = ready.step.action?.id, id > 0 else {
          throw Problem("提前结果不可用")
        }
        source = d.proposal.source
        return ready
      } catch {
        try Task.checkCancellation()
        guard draft != nil else { throw CancellationError() }
        recovered = true
      }
    }
    draft?.job.cancel()
    draft = nil
    try Task.checkCancellation()
    let job = Task {
      try Task.checkCancellation()
      return try await operation(Proposal(text: final, source: .final))
    }
    finalJob = job
    let result = try await wait(job)
    try Task.checkCancellation()
    guard finalJob != nil else { throw CancellationError() }
    return result
  }
  private func wait(_ task: Task<PlanTimes, Error>) async throws -> PlanTimes {
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

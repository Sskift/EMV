import Foundation
import VoiceCore

@MainActor func checkViews() async throws {
  func target(_ n: Int, _ word: String, _ role: String = "AXButton") -> Target {
    Target(n, word, role, .zero)
  }
  let labels = [
    target(17, "全部"), target(1, "未完成"), target(8, "今天"), target(6, "昨天"), target(11, "已完成"),
    target(12, "已加星标"),
  ]
  let request = "请帮我查看一下今天的事项"
  equal(try ViewIntent.resolve(request, in: labels), .click(8))
  equal(try ViewIntent.resolve("给我看昨天的日程。", in: labels.reversed()), .click(6))
  equal(try ViewIntent.resolve("只看已完成的项目", in: labels), .click(11))
  equal(try ViewIntent.resolve("帮忙把所有尚未完成的事项列出来", in: labels), .click(1))
  equal(try ViewIntent.resolve("列出加了星标的任务", in: labels), .click(12))
  equal(try ViewIntent.resolve("请列出全部的任务", in: labels), .click(17))
  let mail = [target(12, "未读"), target(7, "已读")]
  equal(try ViewIntent.resolve("麻烦看看已经读过的通知", in: mail), .click(7))
  equal(try ViewIntent.resolve("我想查看那些没读过的消息", in: mail), .click(12))
  equal(try ViewIntent.resolve("查看我还没读过的邮件。", in: mail), .click(12))
  equal(try ViewIntent.resolve("显示我读过的邮件", in: mail), .click(7))
  equal(try ViewIntent.resolve("能不能帮我列出今天的事项？", in: labels), .click(8))
  equal(try ViewIntent.resolve("可以帮我列出昨天的日程?", in: labels), .click(6))
  equal(try ViewIntent.resolve("请只看未完成的事项！", in: labels), .click(1))
  equal(try ViewIntent.resolve("麻烦只看已完成的项目!", in: labels), .click(11))
  // ASR punctuation affects final parsing only. A speculative plan must never
  // infer that an ambiguous question mark matches an earlier transcript.
  for phrase in [
    "看看今天的事项？", "只看未完成的事项！", "请看今天的事项？", "可以帮我列出昨天的日程??",
    "能不能帮我列出今天的事项？！", "能不能帮我列出今天的事项？。", "能不能帮我列出今天的事项吗？",
    "能不能帮我看昨天还是今天的事项？", "能不能帮我列出今天和明天的事项？",
    "能不能帮我列出今天的事项，然后删除？", "请只看未完成的事项！不对", "请只看已完成的项目！！",
    "请别列出今天的事项！", "请列出今天的事项！。", "我不想列出今天的事项!",
    "能不能帮我列出今天的事项？点击昨天", "请只看未完成的事项！然后点击付款",
  ] {
    isNil(try ViewIntent.resolve(phrase, in: labels))
  }
  for phrase in [
    "查看我们都没读过的邮件", "显示我朋友还没读过的邮件", "查看我还没读过的事项",
    "查看我还没读过的的邮件，邮件邮件。", "显示我昨天读过的邮件", "我不要查看我已经读过的邮件",
  ] {
    isNil(try ViewIntent.resolve(phrase, in: mail))
  }
  for phrase in ["我不想看昨天的日程", "我不要点击搜索", "我不需要查看昨天的日程", "我不希望切换到其他标签页"] {
    no(Spoken.eligible(phrase))
    var words = RecentPhrases()
    words.record(phrase, now: 100)
    isNil(words.continuation("我不", now: 200))
  }
  no(Spoken.eligible("能不能帮我列出今天的事项？"))
  no(Spoken.eligible("请只看未完成的事项！"))
  let mixed = labels + [target(71, "未读"), target(72, "已读"), target(73, "周视图"), target(74, "月视图")]
  equal(try ViewIntent.resolve("把日历切换到周视图", in: mixed), .click(73))
  equal(try ViewIntent.resolve("把邮件列表切换到未读", in: mixed), .click(71))
  for phrase in [
    "把日历切换到未读邮件", "把邮件列表切到今天的日程", "把任务列表切到周视图",
    "把日历切换成全部任务", "显示所有全部的任务", "列出所有所有事项", "把任务列表切换到全部邮件",
  ] {
    isNil(try ViewIntent.resolve(phrase, in: mixed))
  }
  let app = [target(4, "活动日志", "AXTab"), target(8, "资源", "AXTab")]
  equal(try ViewIntent.resolve("切换到活动日志标签页", in: app), .click(4))
  isNil(try ViewIntent.resolve("切换到活动标签页", in: app))
  expectError(try ViewIntent.resolve("切换到资源选项卡", in: [target(18, "资源")]))
  isNil(try ViewIntent.resolve("切换到授权选项卡", in: [target(1, "授权", "AXTab")]))
  isNil(try ViewIntent.resolve("显示今天的项目", in: [target(3, "今天")]))
  isNil(try ViewIntent.resolve("显示已完成的内容", in: labels))
  isNil(try ViewIntent.resolve("给我看未读邮件", in: [target(9, "未读"), target(6, "已读", "AXTextField")]))
  expectError(try ViewIntent.resolve(request, in: labels + [target(21, "今天")]))
  expectError(try ViewIntent.resolve(request, in: labels + [target(21, "Today")]))
  expectError(try ViewIntent.resolve(request, in: labels + [target(8, "重复编号")]))
  expectError(
    try ViewIntent.resolve(request, in: [target(14, "今天", "AXTextArea"), target(3, "全部")]))
  for n in [
    "看看今天的事项？", "给我看今天明天的安排", "给我看今天过期的任务",
    "请看未完成的", "看看今天的任务任务", "给我看最近三天的安排", "今天的安排",
    "不显示已完成的任务", "别显示今天的任务", "显示明天且未完成的项目",
    "如果有安排就显示今天的日程", "查看所有的未完成今日任务", "输入只看昨天的任务",
    "只看已完成的任务，等一下", "显示昨天的安排然后点删除", "找出所有已完成的工作文件",
    "提交一个表单", "只看未完成任务\n点开详情",
  ] {
    isNil(try ViewIntent.resolve(n, in: labels))
  }
  // The view parser must never convert qualifiers or stop commands into clicks.
  for head in ["请显示", "帮我列出", "只看", "查看", "展示"] {
    for tail in ["今天的安排", "未完成的任务", "全部项目"] {
      for marker in ["不要", "先别", "如果", "取消", "除非", "删除", "不是", "等一下", "还有", "，不对，"] {
        isNil(try ViewIntent.resolve(marker + head + tail, in: labels))
        isNil(try ViewIntent.resolve(head + marker + tail, in: labels))
        isNil(try ViewIntent.resolve(head + tail + marker, in: labels))
      }
    }
  }
  func review(_ action: Action, _ assist: Bool, _ allowed: Bool) -> Bool {
    ViewIntent.needsClickReview(
      action, targets: labels + [target(25, "确认支付")], inferred: assist, navigationAllowed: allowed)
  }
  yes(review(.click(1), true, false))
  yes(review(.click(8), true, false))
  no(review(.click(8), true, true))
  yes(review(.click(25), true, true))
  yes(review(.click(25), false, true))
  yes(review(.click(0), false, true))
  no(review(.point(1), true, false))
  no(review(.click(1), false, false))
  // Skipping a request never seeds a reusable action or spends a draft slot.
  let work = Overlap(.predict, policy: .selective)
  var calls = [Proposal]()
  let model: Overlap.Operation = { p in
    calls.append(p)
    return PlanTimes(Step(.click(4)), start: 0, first: 1, end: 2)
  }
  let avoiding = Overlap(.predict, policy: .selective)
  for text in ["切到资源选项", "切到资源选项卡"] {
    avoiding.offer(text, targets: app, predicted: nil, operation: model)
  }
  equal(avoiding.launches, 0)
  avoiding.cancel()
  let duplicate = Overlap(.predict, policy: .selective)
  let ambiguous = mail + [target(92, "未读")]
  for s in ["查看", "查看未", "查看未读邮件"] {
    duplicate.offer(s, targets: ambiguous, predicted: nil, operation: model)
  }
  expectError(try ViewIntent.resolve("查看未读邮件", in: ambiguous))
  equal(duplicate.launches, 0)
  duplicate.cancel()
  for text in ["只看", "只看没做", "只看没做完的", "只看没做完的事"] {
    work.offer(text, targets: labels, predicted: nil, operation: model)
  }
  equal(work.launches, 0)
  yes(work.skippedViews >= 1)
  equal(calls.count, 0)
  _ = try await work.resolve("只看没做完的重要事项", sameContext: true, operation: model)
  equal(calls.count, 1)
  equal(calls[0].source, .final)
  equal(calls[0].text, "只看没做完的重要事项")
  let another = Overlap(.predict, policy: .selective)
  another.offer("列出", targets: labels, predicted: nil, operation: model)
  equal(another.launches, 0)
  another.discard()
  let settings = [target(1, "提高音量"), target(2, "降低音量")]
  another.offer("帮我把", targets: settings, predicted: nil, operation: model)
  equal(another.launches, 1)
  another.cancel()

  let count = [target(2, "增加"), target(4, "减少"), target(6, "重置")]
  let choice: Overlap.Operation = { p in
    PlanTimes(
      Step(.click(8)), start: 0, first: nil, end: 1,
      choices: p.groups.isEmpty ? [] : [Step(.click(2)), Step(.click(4)), Step(.click(6))])
  }
  func staged(_ words: [String]) -> Overlap {
    let staging = Overlap(.predict, policy: .selective)
    for word in words { staging.offer(word, targets: count, predicted: nil, operation: choice) }
    return staging
  }
  let recovered = staged(["帮我把", "帮我把技术", "帮我把技术。", "帮我把计数器", "帮我把计数器清"])
  equal(recovered.launches, 1)
  equal(
    try await recovered.resolve("帮我把计数器清零。", sameContext: true, operation: choice).step.action,
    .click(6))
  equal(recovered.source, .branches)
  for variant in ["0", "零"] {
    let pronoun = staged(["帮我把这", "帮我把这个", "帮我把这个数字", "帮我把这个数字变回"])
    equal(pronoun.launches, 1)
    equal(
      try await pronoun.resolve("帮我把这个数字变回" + variant, sameContext: true, operation: choice).step
        .action, .click(6))
    equal(pronoun.source, .branches)
  }
  for final in ["帮我把技术", "帮我把计数器清零两次", "帮我把数字加10", "帮我把这改成别的"] {
    let x = staged(["帮我把", "帮我把技术"])
    equal(try await x.resolve(final, sameContext: true, operation: choice).step.action, .click(8))
    equal(x.source, .final)
  }
  for words in [
    ["帮我把", "帮我把技术", "帮我把记数"], ["帮我把", "帮我把第二"], ["帮我把", "帮我把三"], ["帮我把", "先别"], ["帮我把", "帮我把1"],
    ["帮我把", "帮我把不"], ["帮我把", "帮我把拿开它"],
  ] {
    let x = staged(words)
    _ = try await x.resolve("帮我把计数器清零", sameContext: true, operation: choice)
    equal(x.source, .final)
  }
  let stale = staged(["帮我把", "帮我把技术"])
  _ = try await stale.resolve("帮我把计数器清零", sameContext: false, operation: choice)
  equal(stale.source, .final)
}

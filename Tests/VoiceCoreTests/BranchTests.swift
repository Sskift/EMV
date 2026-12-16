import Foundation
import VoiceCore

@MainActor func checkBranches() async throws {
  func t(_ id: Int, _ name: String, _ role: String = "AXButton") -> Target {
    Target(id, name, role, .zero)
  }
  let time = [t(7, "全部"), t(2, "今天"), t(9, "昨天"), t(5, "已加星标"), t(3, "未完成"), t(4, "已完成")]
  let settings = [t(11, "减少"), t(1, "重置"), t(3, "增加")]
  let extra = t(12, "查看详情")
  for (s, i) in [
    ("先显示全部任务。", 7), ("展示所有的项目", 7), ("先给我看今天的任务", 2), ("先列出今天要做的事", 2), ("我想看已经做完的任务", 4),
    ("帮我找出带星标的事项", 5), ("只看没做完的事", 3),
    ("我想看一下那些还没有做完的任务", 3), ("只看这些已经完成的事项", 4), ("展示一下那些带星标的项目", 5),
  ] {
    try TargetCheck.verify(Step(.click(i)), text: s, targets: time)
    for other in time where other.id != i {
      expectError(try TargetCheck.verify(Step(.click(other.id)), text: s, targets: time))
    }
  }
  expectError(
    try TargetCheck.verify(Step(.click(2)), text: "先显示全部任务。", targets: time + [t(22, "全部")]))
  try TargetCheck.verify(Step(nil), text: "显示全部任务", targets: time)
  try TargetCheck.verify(Step(.click(5)), text: "只看今天加星标的任务", targets: time)
  let split = Branches.proposal("帮我找出打了", targets: time)
  yes(split?.accepts("帮我找出打了星号的任务。") == true)
  no(split?.accepts("帮我找出打了星号的任务，任务。") == true)
  isNil(Branches.proposal("帮我找出删除", targets: time))
  isNil(Branches.proposal("帮我找出打了叉号", targets: time))
  let det = Branches.proposal("请帮我看看这些已", targets: time)
  yes(det?.accepts("请帮我看看这些已经完成的事项。") == true)
  no(det?.accepts("请帮我看看今天已经完成的事项。") == true)
  no(det?.accepts("请帮我看看这些已经完成的事项，先别点。") == true)
  isNil(Branches.proposal("我想看一下", targets: time))
  isNil(Branches.proposal("帮我把一下那些", targets: settings))
  let longer = Branches.proposal("我想看一下那些还没有", targets: time)
  yes(longer?.accepts("我想看一下那些还没有做完的任务。") == true)
  no(longer?.accepts("我想看一下那些还没有做完的任务和项目。") == true)
  let mail = Branches.proposal("找出那些", targets: [t(9, "已读"), t(8, "未读")])
  yes(mail?.accepts("找出那些还没读的邮件。") == true)
  no(mail?.accepts("找出那些还没读的邮件，删除。") == true)
  let count = Branches.proposal("请把这个数", targets: settings)
  yes(count?.accepts("请把这个数减去1。") == true)
  no(count?.accepts("请把这个数减去10。") == true)
  for t in [
    "先帮我找出带星标的任务，然后点击查看详情详情。", "先显示所有的项目，然后点击查看详情详情。",
    "查看今天的任务，随后点详细信息信息。", "先列出今天的任务，然后点全部全部",
  ] {
    expectError(try Router.route(t))
    isNil(try Router.preview(t))
    yes(NavigationPair.leading(t) != nil)
    isNil(NavigationPair.parse(t))
  }
  isNil(try Router.route("先列出今天的任务，然后点击查看详情。"))
  equal(try Router.route("输入先列出今天的任务，然后点击查看详情详情"), .type("先列出今天的任务，然后点击查看详情详情"))
  equal(try Router.preview("点击增加，不对，点减少"), .stop)
  equal(try Router.preview("指向今天", in: time), .point(2))
  let pair = NavigationPair.parse("先列出今天要做的事，然后点击查看详情。")!
  equal(pair.first, "先列出今天要做的事")
  equal(pair.label, "查看详情")
  yes(pair.click)
  for tail in ["，然", "然后", "，然。", "。然后点击", "，接着点", "，随后点击", ",再点"] {
    equal(NavigationPair.leading(pair.first + tail), pair.first)
  }
  for end in ["，随后点击查看详情", "接着点击查看详情", "，再点击查看详情", ",再点击查看详情。"] {
    equal(NavigationPair.parse(pair.first + end), pair)
  }
  for text in [
    "如果先列出今天的事，然后点击详情", "先别列出今天的事，然后点击详情", "先列出今天，然后点击删除", "先列出今天，然后输入姓名", "先找出完成的任务然后打开窗口",
    "帮我找出未完成的项目，然后点击重置", "先查看今天然后点1号", "查看今天然后点详情再点全部", "列出今天，然后点击查看详情，算了", "显示昨天，然后点击详情，不过别点击",
    "查看今天，然后点击详情。然后点击全部", "先显示今天的任务 然后点击不知道的按钮", "只看昨天然后点击查看详情？", "列出昨天，刷新，然后点击详情",
    "先查看今天，然后点击详情，如果有的话", "先查询隐私，然后点击详情", "帮我显示密码，然后点击详情", "先显示今天再点击昨天然后点击详情", "先显示今天，然后跳过检查点击详情",
  ] {
    isNil(NavigationPair.parse(text))
  }
  try pair.validateFirst(Step(.click(2)), in: time)
  for bad in [
    Step(.point(2)), Step(.click(2), true), Step(.click(100)), Step(.click(4)), Step(.stop),
    Step(nil),
  ] {
    expectError(try pair.validateFirst(bad, in: time))
  }
  expectError(try pair.validateFirst(Step(.click(2)), in: time + [t(20, "今天")]))
  expectError(try pair.validateFirst(Step(.click(2)), in: time + [extra]))
  isNil(try pair.next(in: time))
  equal(try pair.next(in: [t(2, "查看详情", "AXLink")]), .click(2))
  equal(try pair.next(in: [extra] + time), .click(12))
  expectError(try pair.next(in: time + [extra, t(90, "查看详情")]))
  expectError(try pair.next(in: time + [t(2, "查看详情", "AXCheckBox")]))
  let pointer = NavigationPair.parse("先查看今天，然后指向详情")!
  equal(try pointer.next(in: [t(30, "详情")]), .point(30))
  for s in [
    "先列出今天的任务，然后先停", "先显示今天，然后别继续", "点击增加，等一下", "点击增加，取消", "点击增加，停止", "点击增加，我说错了", "点击增加，撤销指令",
  ] {
    equal(try Router.route(s, in: settings), .stop)
  }
  equal(try Router.route("点击取消", in: [t(11, "取消")]), .click(11))
  equal(try Router.route("输入用户按了取消"), .type("用户按了取消"))
  let groups = Branches.forecast("把这个", targets: settings)
  equal(groups.count, 3)
  yes(groups[0].contains("把这个数字加1"))
  yes(groups[1].contains("把这个数字减去一"))
  yes(groups[2].contains("把这个数值清零"))
  for s in ["点击", "把", "我想", "打开", "请帮我输入", "密码", "我想看李先生", "帮我把账户", "删除", "不要把"] {
    yes(Branches.forecast(s, targets: settings).isEmpty)
  }
  yes(Branches.forecast("列出", targets: settings).isEmpty)
  yes(Branches.forecast("帮我把", targets: time).isEmpty)
  equal(Branches.forecast("列出", targets: time).count, 3)
  equal(Branches.forecast("只看", targets: time).count, 3)
  equal(Branches.forecast("我想看", targets: [t(2, "已读"), t(3, "未读")]).count, 2)
  equal(Branches.forecast("帮我把", targets: [t(7, "降低音量"), t(6, "提高音量")]).count, 2)
  equal(Branches.forecast("把这个", targets: [t(1, "放大"), t(2, "缩小")]).count, 0)
  let proposal = Proposal(text: "把这个", groups: groups, source: .branches)
  yes(proposal.accepts("把这个数字加1。"))
  no(proposal.accepts("把这个"))
  no(proposal.accepts("把这个数值加10"))
  no(proposal.accepts("把这个数字加1，不对"))
  no(proposal.accepts("把这个数字，加1"))
  let choices = try Branches.decode("3 11 X", count: 3, targets: settings)
  equal(choices, [Step(.click(3)), Step(.click(11)), Step(nil)])
  for bad in [
    "3 11", "3 11 X X", "3  11 X", "3 11 11", "3 11 12", "03 11 X", "3 11 1+", "3 S 100",
    "3 11 1\nX", "3 11 0", "3 11 -1", "3 11 X.",
  ] {
    expectError(try Branches.decode(bad, count: 3, targets: settings))
  }
  for more in [[t(1, "删除")], [t(1, "可切换", "AXCheckBox")], [t(1, "增加")]] {
    expectError(
      try Branches.decode("3 11 1", count: 3, targets: [settings[0], settings[2]] + more))
  }
  let cfg = try PlannerConfig(base: "https://example.invalid/v1", model: "test", key: "sample")
  let req = try PlannerWire.request(
    cfg, text: "把这个", app: "none", targets: settings, groups: groups)
  let obj = try JSONSerialization.jsonObject(with: req.httpBody!) as! [String: Any]
  let msgs = obj["messages"] as! [[String: String]]
  let body =
    try JSONSerialization.jsonObject(with: Data(msgs[1]["content"]!.utf8)) as! [String: Any]
  equal(body["groups"] as? [[String]], groups)
  isNil(body["request"])
  for bad in [
    [[String]()], groups + [["把这个数加1"]], [groups[0], groups[0]], [["把这个"], groups[1]],
    [["把这个密码"], groups[1]], [["把这个文件删除"], groups[1]], [["把这个数加1然后输入"], groups[1]],
    [["增加"], groups[1]],
  ] {
    expectError(try PlannerWire.request(cfg, text: "把这个", app: "x", targets: settings, groups: bad))
  }
  var calls = 0
  let fn: Overlap.Operation = { p in
    calls += 1
    return PlanTimes(
      p.source == .branches ? Step(nil) : Step(.click(1)), start: 5, first: 10, end: 11,
      choices: p.source == .branches ? choices : [])
  }
  for (final, expected, id) in [
    ("把这个数字加1。", ProposalSource.branches, 3), ("把这个数减去一", .branches, 11), ("把这个数字清零", .final, 1),
    ("把这个数加10", .final, 1), ("把这个", .final, 1), ("把这个数字，加1", .final, 1),
  ] {
    let turn = Overlap(.predict)
    turn.offer("把这个", targets: settings, predicted: nil, operation: fn)
    turn.offer("把这个，数字", targets: settings, predicted: nil, operation: fn)
    equal(turn.launches, 1)
    let answer = try await turn.resolve(final, sameContext: true, operation: fn)
    equal(turn.source, expected)
    equal(answer.step.action, .click(id))
    yes(answer.choices.isEmpty)
  }
  let liar = Overlap(.predict)
  liar.offer("把这个", targets: settings, predicted: nil) { _ in
    PlanTimes(Step(.click(99)), start: 1, first: 2, end: 3)
  }
  equal(try await liar.resolve("把这个数加1", sameContext: true, operation: fn).step.action, .click(1))
  yes(liar.recovered)
  let revised = Overlap(.predict)
  revised.offer("帮我找", targets: time, predicted: "帮我找出打了星号的任务", operation: fn)
  revised.offer("帮我找出，打了星号", targets: time, predicted: nil, operation: fn)
  equal(revised.launches, 1)
  _ = try await revised.resolve("帮我找出打了星号的任务。", sameContext: true, operation: fn)
  equal(revised.source, .phrases)
}

import Foundation
import VoiceCore

@MainActor func checkOverlap() async throws {
  let targets = [
    Target(1, "全部", "AXTab", .zero), Target(2, "今天", "AXTab", .zero),
    Target(3, "昨天", "AXTab", .zero),
  ]
  var history = RecentPhrases()
  history.record("查看未读邮件。", now: 5)
  equal(history.continuation("查看", now: 10), "查看未读邮件")
  history.record("查看已读邮件", now: 15)
  isNil(history.continuation("查看", now: 20))
  equal(history.continuation("查看未", now: 25), "查看未读邮件")
  isNil(history.continuation("查看未读邮件", now: 30))
  isNil(history.continuation("查看未", now: RecentPhrases.lifetime + 10))
  history.record("输入密码 1234", now: 320_000)
  isNil(history.continuation("输入密", now: 321_000))
  for s in ["先别点增加", "点击今天，不对，点击昨天", "先不要点击", "请帮我取消操作", "点击增加，算了", "点击增加，别点了"] {
    equal(try Router.route(s, in: targets), .stop)
  }
  equal(try Router.route("输入先别点增加", in: targets), .type("先别点增加"))
  for value in [
    "输入内容", "账号：1234", "键入姓名", "type hello", "粘贴文本", "发送邮件", "同意条款", "代码123456", "删除文件", "不要操作",
    "取消操作", "支付订单", "secret", "API token", "foo@example.com", "“点击”", "真的要关闭吗？",
  ] { no(Spoken.eligible(value)) }
  let a = Proposal(text: "点第1个", source: .exact)
  yes(a.accepts("  点第1个。 "))
  for s in [
    "点第2个", "点第1个？", "点第1个，取消", "点第1个，然后往下滚", "点第 1 个", "点，第1个", "不要点第1个", "点第一个", "点第1个和第2个",
  ] { no(a.accepts(s)) }
  let endings = Endings.variants("列出今天", targets: targets)
  yes(endings.contains("列出今天的日程"))
  no(endings.contains("列出今天未完成的任务"))
  let config = try PlannerConfig(
    base: "https://example.invalid/v1", model: "no-key", key: "fixture")
  let request = try PlannerWire.request(
    config, text: "列出今天", app: "test", targets: targets, alternatives: endings)
  let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
  let msgs = body["messages"] as! [[String: String]]
  let payload =
    try JSONSerialization.jsonObject(with: Data(msgs[1]["content"]!.utf8)) as! [String: Any]
  equal(payload["variants"] as? [String], endings)
  expectError(
    try PlannerWire.request(
      config, text: "列出今天", app: "test", targets: targets, alternatives: ["点击昨天"]))
  expectError(
    try PlannerWire.request(
      config, text: "列出今天", app: "test", targets: targets, alternatives: ["列出今天的密码"]))
  var calls = [Proposal]()
  let run: Overlap.Operation = { p in
    calls.append(p)
    return PlanTimes(Step(.click(p.source == .final ? 3 : 2)), start: 10, first: 30, end: 45)
  }
  let serial = Overlap(.serial)
  serial.offer("显示今天", targets: targets, predicted: nil, operation: run)
  equal(serial.launches, 0)
  let plain = try await serial.resolve("显示今天", sameContext: true, operation: run)
  equal(plain.step.action, .click(3))
  equal(calls.count, 1)
  let x = Overlap(.exact)
  x.offer("显示今天", targets: targets, predicted: nil, operation: run)
  let matched = try await x.resolve("显示今天。", sameContext: true, operation: run)
  equal(matched.step.action, .click(2))
  equal(x.source, .exact)
  equal(calls.count, 2)
  let y = Overlap(.predict)
  y.offer("显示今天", targets: targets, predicted: nil, operation: run)
  y.offer("显示今天的", targets: targets, predicted: nil, operation: run)
  equal(y.launches, 1)
  equal(try await y.resolve("显示今天的日程。", sameContext: true, operation: run).step.action, .click(2))
  equal(y.source, .alternatives)
  do {
    _ = try await y.resolve("显示今天的日程", sameContext: true, operation: run)
    fatalError("one-shot resolution required")
  } catch { yes(error is CancellationError) }
  y.offer("显示昨天", targets: targets, predicted: nil, operation: run)
  equal(y.launches, 1)
  let repeatTurn = Overlap(.predict)
  repeatTurn.offer("列出", targets: targets, predicted: "列出今天要做的事", operation: run)
  repeatTurn.offer("列出今天", targets: targets, predicted: nil, operation: run)
  repeatTurn.offer("列出今天要做的", targets: targets, predicted: nil, operation: run)
  equal(repeatTurn.launches, 1)
  equal(
    try await repeatTurn.resolve("列出今天要做的事。", sameContext: true, operation: run).step.action,
    .click(2))
  equal(repeatTurn.source, .phrases)
  for (final, same) in [
    ("列出昨天的事", true), ("列出今天的事", false), ("列出今天重要的事", true), ("列出今天的事?", true), ("列出今天的，事", true),
  ] {
    let z = Overlap(.predict)
    z.offer("列出今天", targets: targets, predicted: nil, operation: run)
    equal(try await z.resolve(final, sameContext: same, operation: run).step.action, .click(3))
    equal(z.source, .final)
    equal(calls.last?.text, final)
    equal(calls.last?.source, .final)
  }
  for (q, kind) in [("把字号加1。", ProposalSource.quantity), ("把字号加10。", .final), ("把字号加2。", .final)] {
    let qty = Overlap(.predict)
    qty.offer("把字号加", targets: targets, predicted: nil, operation: run)
    _ = try await qty.resolve(q, sameContext: true, operation: run)
    equal(qty.source, kind)
  }
  let bounded = Overlap(.predict)
  for s in ["输入秘密文字", "点击删除", "我想", "帮我", "列出今天", "列出昨天", "列出明天", "列出周日"] {
    bounded.offer(s, targets: targets, predicted: nil, operation: run)
  }
  equal(bounded.launches, 2)
  equal(try await bounded.resolve("列出周日", sameContext: true, operation: run).step.action, .click(3))
  let fallback = Overlap(.predict)
  fallback.offer("显示今天", targets: targets, predicted: nil) { _ in throw Problem("fixture") }
  equal(
    try await fallback.resolve("显示今天。", sameContext: true, operation: run).step.action, .click(3))
  yes(fallback.recovered)
  let canceled = Overlap(.predict)
  canceled.offer("显示今天", targets: targets, predicted: nil, operation: run)
  canceled.cancel()
  do {
    _ = try await canceled.resolve("显示今天", sameContext: true, operation: run)
    fatalError("must refuse a canceled turn")
  } catch { yes(error is CancellationError) }
  let slow = Overlap(.predict)
  var didStart = false
  slow.offer("显示今天", targets: targets, predicted: nil) { _ in
    didStart = true
    try await Task.sleep(for: .seconds(2))
    throw Problem("took too long")
  }
  let wait = Task { try await slow.resolve("显示今天", sameContext: true, operation: run) }
  while !didStart { await Task.yield() }
  slow.cancel()
  do {
    _ = try await wait.value
    fatalError("must cancel in-flight resolution")
  } catch { yes(error is CancellationError) }
  let miss = Overlap(.predict)
  miss.offer("显示今天", targets: targets, predicted: nil) { _ in
    try await Task.sleep(for: .seconds(2))
    throw Problem("late model")
  }
  let start = Latency.now()
  equal(try await miss.resolve("显示昨天", sameContext: true, operation: run).step.action, .click(3))
  yes(Latency.now() - start < 500)
}

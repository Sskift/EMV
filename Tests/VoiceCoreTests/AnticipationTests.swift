import Foundation
import VoiceCore

@MainActor func checkAnticipation() async throws {
  let counters = ["增加", "减少", "重置"]
  let settings = ["提高音量", "降低音量", "静音", "播放", "上一首", "下一首"]
  let fonts = ["增大字号", "减小字号", "原始大小"]
  let catalog = ["所有文档", "我的收藏", "最近修改"]
  let ranks = ["评分优先", "综合排序", "最新上架"]
  func controls(_ names: [String]) -> [Target] {
    names.enumerated().map { Target($0.offset + 1, $0.element, "AXButton", .zero) }
  }
  let choose: Overlap.Operation = { p in
    let available = p.groups.indices.map { Step(.click($0 + 1)) }
    return PlanTimes(
      Step(.click(p.source == .final ? 9 : 1)), start: 1, first: 2, end: 3, choices: available)
  }
  func prepare(_ words: [String], _ names: [String]) -> Overlap {
    let work = Overlap(.predict, policy: .selective)
    let items = controls(names)
    for word in words { work.offer(word, targets: items, predicted: nil, operation: choose) }
    return work
  }
  for (labels, start, final, index) in [
    (counters, "请把", "请把这个数减去1", 2),
    (counters, "帮我把", "帮我把这个数加一", 1),
    (counters, "请把", "请把计数器减去一", 2),
    (settings, "有点吵，帮我把", "有点吵，帮我把声音关掉", 3),
    (settings, "换到", "换到下一首歌曲", 2),
    (settings, "请切换到上", "请切换到上一首", 1),
    (settings, "请把声音", "请把声音调低", 2),
    (fonts, "这行字小，请把", "这行字小，请把文字放大一点", 1),
    (fonts, "请将字体", "请将字体缩小一点", 2),
    (fonts, "让字比现在", "让字比现在大一些", 1),
    (ranks, "请按时间从", "请按时间从旧到新排序", 2),
    (ranks, "让销量好的排在", "让销量好的排在前面", 1),
  ] {
    let draft = prepare([start], labels)
    equal(draft.launches, 1)
    let result = try await draft.resolve(final + "。", sameContext: true, operation: choose)
    equal(draft.source, .branches)
    equal(result.step.action, .click(index))
    for altered in [final + "两次", final + "，算了", final + "在别处", final + "？", final + "。然后返回"] {
      let another = prepare([start], labels)
      equal(
        try await another.resolve(altered, sameContext: true, operation: choose).step.action,
        .click(9))
      equal(another.source, .final)
    }
    let changed = prepare([start], labels)
    _ = try await changed.resolve(final, sameContext: false, operation: choose)
    equal(changed.source, .final)
  }
  // A completion is only a request to the model, never a textual click alias.
  for (labels, stem, ending) in [
    (catalog, "找我最近打开", "过的文档"),
    (catalog, "帮我找我收藏", "的文件"),
    (fonts, "请将缩放比例恢复", "到原始大小"),
  ] {
    let work = prepare([stem], labels)
    let result = try await work.resolve(stem + ending, sameContext: true, operation: choose)
    equal(work.source, .alternatives)
    equal(result.step.action, .click(1))
    let extra = prepare([stem], labels)
    _ = try await extra.resolve(stem + "过的三个文档", sameContext: true, operation: choose)
    equal(extra.source, .final)
  }
  for (words, labels) in [
    (["这里", "这里的", "这里的字太", "这里的字太小了"], fonts),
    (["帮我找", "帮我找那", "帮我找那个", "帮我找那个蓝色的"], catalog),
    (["请帮忙", "请帮忙把列表切换", "请帮忙把列表切换到"], counters),
    (["今天", "如果今天", "如果今天有", "如果今天有时间"], ranks),
  ] {
    let work = prepare(words, labels)
    equal(work.launches, 0)
    _ = try await work.resolve("需要未预测的完整说法", sameContext: true, operation: choose)
    equal(work.source, .final)
  }
  yes(PlannerWire.useSelection(text: "请把字号缩小一点", targets: controls(fonts), history: []))
  no(PlannerWire.useSelection(text: "请把字号缩小一点", targets: controls(["减小字号"]), history: []))
  no(PlannerWire.useSelection(text: "把图片放大一点", targets: controls(fonts), history: []))
  no(PlannerWire.useSelection(text: "先放大图片然后把字号缩小一点", targets: controls(fonts), history: []))
  no(PlannerWire.useSelection(text: "把图片放大一点再把字号放大一点", targets: controls(fonts), history: []))
  no(PlannerWire.useSelection(text: "请把字号放大一点", targets: controls(fonts), history: ["点击大字"]))
  let cancelled = prepare(["把文字比现在", "取消"], fonts)
  _ = try await cancelled.resolve("把文字比现在大一点", sameContext: true, operation: choose)
  equal(cancelled.source, .final)
  for name in ["允许", "请确认", "支 付", "同意", "SEND", "shAre", "ＳＡＶＥ", "upload", "🔑删除", "确。认", "BUY"] {
    yes(Router.requiresApproval(name))
    no(Spoken.eligible("请点击" + name))
  }
  for n in [1, 2, 3, 4, 23, 24, 25] {
    let code = String(repeating: "a", count: n)
    equal(Spoken.eligible("看看" + code), n < 24)
    equal(Spoken.eligible("看看" + String(repeating: "7", count: n)), n < 4)
  }
  for a in ["粘贴", "密码", "然后", "不对", "别点", "Do Not", "Don't", "Write ", "Token", "fILL Password"] {
    no(Spoken.eligible("帮我" + a + "相关项目"))
  }
  yes(Spoken.eligible("查看AAA123-资料"))
  yes(Spoken.eligible("查看目录123及456"))
  no(Spoken.eligible("看看abc1234xyz"))
  equal(Router.quotedInput("输入“请别发消息”"), "请别发消息")
  isNil(Router.quotedInput("普通文本"))
}

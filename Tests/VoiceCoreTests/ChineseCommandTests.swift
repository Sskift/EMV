import Foundation
import VoiceCore

func checkChineseCommands() throws {
  let targets = [
    Target(1, "搜索", "AXButton", .zero), Target(2, "帮助中心", "AXLink", .zero),
    Target(3, "首页", "AXTab", .zero), Target(4, "取消", "AXButton", .zero),
    Target(5, "发送", "AXButton", .zero), Target(6, "完整 名称", "AXButton", .zero),
  ]
  for (text, action): (String, Action) in [
    ("点击按钮“搜索”。", .click(1)), ("帮我点一下那个叫搜索的按钮", .click(1)),
    ("点一下名为“搜索”的按钮。", .click(1)), ("点击\"搜索\"按钮", .click(1)),
    ("点开链接「帮助中心」", .click(2)), ("点击帮助中心链接", .click(2)),
    ("请点一下“首页”标签页。", .click(3)), ("指向按钮“发送”", .point(5)),
    ("点击“完整 名称”按钮", .click(6)),
  ] {
    equal(try Router.route(text, in: targets), action)
    equal(try Router.preview(text, in: targets), action)
  }
  equal(try Router.route("点击“发送”按钮", in: targets), .click(5))
  yes(
    ViewIntent.needsClickReview(
      .click(5), targets: targets, inferred: false, navigationAllowed: true))
  for text in ["点击按钮“取消”", "请点击“取消”按钮", "点击按钮「取消」。", "点击按钮\"取消\""] {
    isNil(try Router.route(text))
    equal(try Router.route(text, in: targets), .click(4))
    equal(try Router.route(text, in: targets + [Target(7, "取消", "AXButton", .zero)]), .stop)
    equal(try Router.route(text, in: [Target(1, "取消", "AXLink", .zero)]), .stop)
    equal(try Router.route(text, in: [targets[0]]), .stop)
  }
  for text in [
    "取消", "点击按钮取消", "点击按钮“取消", "点击“取消”链接", "先别点击“取消”按钮",
    "点击按钮“取消”，算了", "点击按钮“取消”，不要", "点击按钮“发送”，取消",
    "点击“发送”按钮，等一下，不要点了。", "点击“搜索”按钮，然后取消",
  ] {
    equal(try Router.route(text, in: targets), .stop)
    equal(try Router.preview(text, in: targets), .stop)
  }
  for text in ["点击链接“搜索”", "点击按钮“2”", "点击按钮“搜索”或“发送”", "点击按钮“完整名称”"] {
    expectError(try Router.route(text, in: targets))
  }
  let collision = targets + [Target(7, "搜索按钮", "AXButton", .zero)]
  expectError(try Router.route("点击搜索按钮", in: collision))
  equal(try Router.route("点击“搜索”按钮", in: collision), .click(1))
  expectError(try Router.route("点击“搜索”按钮", in: targets + [Target(7, "搜索", "AXLink", .zero)]))
  equal(try Router.route("输入点击按钮“取消”", in: targets), .type("点击按钮“取消”"))
}

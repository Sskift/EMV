import Foundation
import VoiceCore

func checkChineseCommands() throws {
  for phrase in ["跳到文档开头", "回到文档开头", "回到顶部，顶部。", "跳到文首", "跳转到文档开头。", "跳转到开头", "跳转到文首"] {
    equal(try Router.route(phrase), .key(.top))
  }
  for phrase in ["跳到文档末尾", "移到文档末尾", "回到底部，底部。", "跳到文末", "跳转到文档末尾。", "跳转到末尾", "跳转到文末"] {
    equal(try Router.route(phrase), .key(.bottom))
  }
  for phrase in ["要作文档开头。", "跳转到文档", "跳转到文档开头还是末尾"] {
    isNil(try Router.route(phrase))
  }
  for phrase in ["不要跳到文档末尾", "跳到文档开头，不对，算了", "不要跳转到文档开头", "跳转到文末，不对，算了"] {
    equal(try Router.route(phrase), .stop)
  }
  let keys = [
    Target(10, "7", "AXButton", .zero), Target(9, "Add", "AXButton", .zero),
    Target(3, "Point", "AXButton", .zero), Target(6, "Show Sidebar", "AXButton", .zero),
    Target(1, "Equals", "AXButton", .zero), Target(7, "9", "AXButton", .zero),
  ]
  func button(_ text: String, _ bundle: String = "com.apple.calculator", _ list: [Target]? = nil)
    throws -> Action?
  {
    try LocalizedButton.resolve(text, bundle: bundle, targets: list ?? keys)
  }
  equal(try button("点击数字七"), .click(10))
  equal(try button("点击数字7"), .click(10))
  equal(try button("指向加号"), .point(9))
  equal(try button("点击小数点"), .click(3))
  equal(try button("点击等号"), .click(1))
  equal(try button("点击显示侧边栏", "com.example.viewer"), .click(6))
  for phrase in ["点击七", "点击7号", "不要点击数字七", "点击数字七，不对，算了", "点击「加号」", "点击数字七和九", "点击删除"] {
    isNil(try button(phrase))
  }
  isNil(try button("点击加号", "com.example.viewer"))
  isNil(try button("点击数字七", "com.apple.calculator", [Target(1, "7", "AXLink", .zero)]))
  isNil(try button("点击加号", "com.apple.calculator", keys + [Target(11, "加号", "AXButton", .zero)]))
  expectError(
    try button("点击加号", "com.apple.calculator", keys + [Target(11, "Add", "AXButton", .zero)]))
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

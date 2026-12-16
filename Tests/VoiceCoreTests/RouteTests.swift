import CoreGraphics
import Foundation
import VoiceCore

final class RouteTests {
  let list = [Target(1, "搜索", "AXButton", .zero), Target(2, "Search", "AXButton", .zero)]
  func testLocal() throws {
    equal(try Router.route("请向下滚动。"), .scroll(600))
    equal(try Router.route("Scroll UP!"), .scroll(-600))
    equal(try Router.route("输入 EMV v1.2, hello!"), .type("EMV v1.2, hello!"))
    equal(try Router.route("点一下搜索", in: list), .click(1))
    equal(try Router.route("指向 2 号", in: list), .point(2))
    equal(try Router.route("Click Search", in: list), .click(2))
    equal(try Router.route("停下！"), .stop)
    equal(try Router.route("请帮我点击搜索", in: list), .click(1))
    equal(try Router.route("把鼠标移动到搜索按钮", in: list), .point(1))
    equal(try Router.route("能不能帮我向下滚动一点"), .scroll(180))
    equal(try Router.route("麻烦你帮我打开一个新标签页"), .key(.newTab))
    equal(try Router.route("Please open the find bar"), .key(.find))
    equal(try Router.route("帮我不要点击搜索", in: list), .stop)
    yes(Router.navigation(Target(1, "今天", "AXButton", .zero)))
    no(Router.navigation(Target(1, "今天提交", "AXButton", .zero)))
    no(Router.navigation(Target(1, "今天", "AXLink", .zero)))
    no(Router.navigation(Target(1, "支付", "AXButton", .zero)))
  }
  func testReject() throws {
    for text in ["别点击搜索", "不要点击增加。", "请先不要往下翻", "Don't click Search", "Do not open this"] {
      equal(try Router.route(text, in: list), .stop)
    }
    equal(try Router.route("输入不要点击", in: list), .type("不要点击"))
    equal(try Router.route("指向，搜索，指向搜索。", in: list), .point(1))
    expectError(try Router.route("点击 击。", in: list))
    equal(Router.number("第一百零三号"), 103)
    equal(Router.number("一百六十"), 160)
    isNil(Router.number("一百六十一"))
    isNil(Router.number("一百一百"))
    isNil(try Router.route("向上滚然后发邮件", in: list))
    isNil(try Router.route("点击搜", in: list))
    expectError(try Router.route("点击搜索", in: list + [list[0]]))
    expectError(try Router.route("输入 hello\nworld"))
    yes(Router.requiresApproval("发送邮件"))
    yes(Router.requiresApproval("Delete selected"))
  }
}

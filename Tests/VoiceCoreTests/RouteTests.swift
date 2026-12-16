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
    for prefix in ["我不想", "我不希望", "我不要", "我先不", "暂时不", "千万别", "请不要", "请帮我先别"] {
      for action in ["看昨天的日程", "点击搜索", "打开网页", "播放下一首", "切换到活动标签页"] {
        let text = prefix + action + "。"
        equal(try Router.preview(text, in: list), .stop)
        equal(try Router.route(text, in: list), .stop)
        equal(try Router.route("输入" + text, in: list), .type(text))
      }
    }
    for text in [
      "我不想看昨天的日程。", "先显示昨天的日程，我又不想看了", "点击搜索，千万别点", "请，我，不想看",
      "别帮我翻页", "I don’t want to click", "I don't want to open that", "I do not want this",
      "请暂时不要打开", "现在别播放下一首", "不打开窗口", "我不想输入“今天”",
    ] {
      equal(try Router.preview(text, in: list), .stop)
      equal(try Router.route(text, in: list), .stop)
    }
    for t in ["查看还没读过的邮件", "我想看看别人共享给我的文档", "不坐车了，帮我看步行路线", "看未完成的事项"] {
      isNil(try Router.route(t, in: list))
    }
    equal(try Router.route("输入我不需要这段话"), .type("我不需要这段话"))
    equal(try Router.route("type I don't want to"), .type("I don't want to"))
    isNil(try Router.route("选中搜索框，输入“我不想看了”", in: list))
    for payload in ["算了", "我不想看了", "先别点", "暂停", "wait, don't"] {
      let phrase = "选中搜索框，输入“" + payload + "”"
      isNil(try Router.route(phrase, in: list))
      equal(Router.quotedInput(phrase), payload)
      for ending in ["，算了", "，我不想输入了", "，取消操作", "，别继续", "，先停", "，停止"] {
        equal(try Router.preview(phrase + ending, in: list), .stop)
        equal(try Router.route(phrase + ending, in: list), .stop)
      }
    }
    isNil(Router.quotedInput("找名叫“输入文字”的文件"))
    equal(Router.quotedInput("请把“明天”输入到搜索框"), "明天")
    equal(Router.quotedInput("select search then type “ok”"), "ok")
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

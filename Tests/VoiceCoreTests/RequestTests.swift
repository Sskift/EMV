import Foundation
import VoiceCore

func checkRequests() throws {
  func check(_ text: String, _ expected: RequestIntent, line: UInt = #line) {
    let got = RequestRouter.classify(text)
    if got != expected { fatalError("Unexpected route for \(text): \(got) != \(expected)") }
    equal(got, expected, file: #fileID, line: line)
  }
  for fragment in ["帮我。", "请你", "现在帮我，"] {
    guard case .clarify = RequestRouter.classify(fragment) else {
      fatalError("An incomplete request must never select a control")
    }
  }
  check("要作文档开头。", .answer)
  check("在文本编辑里跳转到文档开头", .desktop("跳转到文档开头", app: "文本编辑"))
  check("在阿里云盘里跳转到文档末尾", .desktop("跳转到文档末尾", app: "阿里云盘"))
  for phrase in ["跳到文档开头", "跳到文档末尾", "回到底部，底部。", "点击数字七", "点击加号"] {
    check("在计算器里" + phrase, .desktop(phrase, app: "计算器"))
  }
  for phrase in [
    "现在把我的 Chrome 窗口都关掉。", "把 Chrome 的所有窗口关闭", "关闭 Chrome 的所有窗口", "帮我关闭所有 Chrome 窗口",
    "请你把 Chrome 的窗口全部关掉！", "把所有的 Chrome 窗口关上", "Close all Chrome windows.", "Chrome 的窗口全都关掉",
    "现在，帮我把 Chrome 的全部窗口关掉吧。", "关闭 Chrome 所有的窗口",
  ] {
    check(phrase, .window(.closeAll, app: "Chrome"))
  }
  for v in [
    "谷歌浏览器", "Safari", "Visual Studio Code", "App-2", "Microsoft Word", "文本编辑", "com.apple.finder",
  ] {
    check("关闭\(v)的所有窗口", .window(.closeAll, app: v))
    check("打开\(v)", .window(.activate, app: v))
    check("最小化\(v)的窗口", .window(.minimize, app: v))
    check("恢复\(v)窗口", .window(.restore, app: v))
    check("关闭\(v)的窗口", .window(.close, app: v))
    check("列出\(v)的所有窗口。", .window(.list, app: v))
    check("\(v)有几个窗口？", .window(.list, app: v))
    check("切换到\(v)的「EMV Demo」窗口", .window(.focus, app: v, title: "EMV Demo"))
  }
  for v in [
    "请问我该如何关闭 Chrome 的窗口？", "关闭所有窗口会怎么样", "我说的话是什么意思？", "告诉我如何最小化窗口",
    "为什么地球是圆的？", "How do I close all Chrome windows?", "如果我把 Safari 的窗口关掉，会丢东西吗？",
    "三加五等于多少？", "请解释什么是计算机视觉。", "你好", "怎么点击增加", "什么是点击事件？", "写一段介绍自己的话",
  ] { check(v, .answer) }
  for v in [
    "不要把我的 Chrome 窗口都关掉", "先别关 Chrome 窗口", "关闭 Chrome 的窗口，算了", "关闭 Chrome 和 Safari 的所有窗口",
    "关闭 Chrome 的所有窗口，只保留当前这个", "关闭 Chrome 所有标签页", "关闭窗口然后打开 Finder",
    "不要关闭 Chrome 的全部窗口", "关闭所有窗口", "关掉浏览器窗口", "关闭 Chrome", "关闭所有应用的窗口", "关闭桌面上的所有窗口",
    "关闭所有 Chrome 窗口，除了工作", "把 Chrome 的窗口都关掉，不对", "Close all windows", "Close Chrome windows",
    "关闭 Chrome 窗口然后输入文档", "关闭所有「邮件」窗口", "选择关闭窗口还是保留窗口",
  ] {
    switch RequestRouter.classify(v) {
    case .clarify, .stop, .answer: yes(true)
    default: fatalError("Unsafe window request \(v): \(RequestRouter.classify(v))")
    }
  }
  check("关闭当前窗口", .window(.close, app: nil))
  check("点击窗口的关闭按钮", .window(.close, app: nil))
  check("在当前窗口里点击确定", .desktop("点击确定"))
  check("在当前应用中全选", .desktop("全选"))
  check("最小化当前窗窗口。", .window(.minimize, app: nil))
  check("取消最小化 Chrome 窗口", .window(.restore, app: "Chrome"))
  check("关闭 Chrome 浏览器中的所有窗口", .window(.closeAll, app: "Chrome 浏览器"))
  check("关闭谷歌浏览器里的所有窗口", .window(.closeAll, app: "谷歌浏览器"))
  for phrase in [
    "先帮我点一下 ONE，接下来点 TWO", "请先帮我选中上海，然后点击提交",
    "先帮我勾选“订阅”然后点击“保存”", "先帮我点击文件，然后点导出",
  ] {
    guard case .desktop = RequestRouter.classify(phrase) else { fatalError(phrase) }
    yes(true)
  }
  for phrase in ["不要点击窗口的关闭按钮", "取消最小化 Chrome，然后关闭窗口", "不要取消最小化窗口", "先别关闭 Chrome 浏览器里的所有窗口"] {
    guard case .window = RequestRouter.classify(phrase) else {
      yes(true)
      continue
    }
    fatalError(phrase)
  }
  check("切到下一个窗口", .window(.next, app: nil))
  check("恢复当前窗口", .window(.restore, app: nil))
  for title in ["上周计划", "会议中", "进行中", "里程碑", "照片，备份"] {
    check("在文本编辑的「\(title)」窗口里输入测试", .desktop("输入测试", app: "文本编辑", title: title))
  }
  check("切换到文本编辑的上一个窗口", .window(.previous, app: "文本编辑"))
  check("切换到预览的下一个窗口", .window(.next, app: "预览"))
  check("全屏", .window(.fullscreen, app: nil))
  check("输入关闭 Chrome 的所有窗口。", .desktop("输入关闭 Chrome 的所有窗口。"))
  check("在文本编辑的「EMV Demo」窗口里输入今天好吗？", .desktop("输入今天好吗？", app: "文本编辑", title: "EMV Demo"))
  check("在访达里点击下载", .desktop("点击下载", app: "访达"))
  check("在阿里云盘里，点击共享", .desktop("点击共享", app: "阿里云盘"))
  check("在示例中心中点击静音", .desktop("点击静音", app: "示例中心"))
  check("在阿里云盘中输入在计算器里点击数字七", .desktop("输入在计算器里点击数字七", app: "阿里云盘"))
  check("在文本编辑中，输入示例", .desktop("输入示例", app: "文本编辑"))
  check("在腾讯会议里，点击静音。", .desktop("点击静音。", app: "腾讯会议"))
  check("在 Chrome 的窗口里输入 Hello", .desktop("输入 Hello", app: "Chrome"))
  check("在 Chrome 的窗口中,  请点击刷新", .desktop("点击刷新", app: "Chrome"))
  check("在当前窗口里，点击确定", .desktop("点击确定"))
  check("在计算器里面，点击数字七", .desktop("点击数字七", app: "计算器"))
  check("在文本编辑的「会议中，周报」窗口里，输入好，今天。", .desktop("输入好，今天。", app: "文本编辑", title: "会议中，周报"))
  check("在访达里，为什么点不了下载？", .answer)
  check("在访达里，点击下载，点击图片", .desktop("点击下载，点击图片", app: "访达"))
  for negative in ["在访达里，先别点下载", "在访达里，点击下载，算了", "在 Chrome 的窗口里，关闭所有窗口", "在访达里，点击下载，或者点击图片"] {
    switch RequestRouter.classify(negative) {
    case .stop, .clarify, .answer: yes(true)
    default: fatalError("Unsafe scoped request: \(negative)")
    }
  }
  check("在 Safari 中向下滚动。", .desktop("向下滚动。", app: "Safari"))
  check("帮我在文本编辑里输入测试 ABC。", .desktop("输入测试 ABC。", app: "文本编辑"))
  check("切换到访达然后全选", .desktop("全选", app: "访达"))
  for old in [
    "只看未读的邮件", "列出所有邮件", "我要查看明天的日程", "切换到活动标签页", "打开统计标签页", "只列出今天的日程",
    "请帮我换成列表模式", "能不能帮我列出今天的事项", "帮我先显示今天的任务，然后点击查看详情", "请先勾选 A、B 并点击提交",
    "先点击“文件”然后点击“导出”", "First click File then click Export",
  ] {
    guard case .desktop(_, nil, nil) = RequestRouter.classify(old) else { fatalError(old) }
    yes(true)
  }
  equal(try RequestRouter.screenText("指向屏幕文字「示例」")?.label, "示例")
  equal(try RequestRouter.screenText("指向屏幕文字『详情』")?.label, "详情")
  equal(try RequestRouter.screenText("指向屏幕文字『详情』")?.click, false)
  expectError(try RequestRouter.screenText("点击屏幕文字『详情」"))
  expectError(try RequestRouter.screenText("点击屏幕文字『上』和『下』"))
  equal(try RequestRouter.screenText("点击屏幕上的文字：搜索。")?.click, true)
  isNil(try RequestRouter.screenText("点击搜索"))
  isNil(try RequestRouter.screenText("输入点击屏幕文字测试"))
  expectError(try RequestRouter.screenText("点击屏幕文字"))
  expectError(try RequestRouter.screenText("点击屏幕文字密码"))
  expectError(try RequestRouter.screenText("点击屏幕文字链接然后清空"))
  check("如何点击屏幕文字？", .answer)
  check("显示编号", .desktop("显示编号"))
  check("编号。", .desktop("编号"))
  check("什么是编号？", .answer)
  check("打开新标签页", .desktop("打开新标签页"))
  check("点击增加", .desktop("点击增加"))
  check("点击 2 号", .desktop("点击 2 号"))
  check("输入不要关闭窗口", .desktop("输入不要关闭窗口"))
  check("停止", .stop)
  check("你能做什么？", .help)
  check("列出正在运行的应用", .applications)
}

func checkAnswer() throws {
  let config = try PlannerConfig(
    base: "https://fixture.cn-beijing.maas.aliyuncs.com/compatible-mode/v1", model: "fake",
    key: "dummy")
  for bad in [
    "", "  ", "我的密码是什么", "secret is here", "验证码发了吗", "987654321", "a@example.com",
    String(repeating: "我", count: 121),
  ] {
    expectError(try AnswerWire.request(config, question: bad))
  }
  let request = try AnswerWire.request(config, question: "3+5等于几")
  let obj = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
  equal(Set(obj.keys), Set(["model", "messages", "stream", "enable_thinking", "max_tokens"]))
  equal(obj["enable_thinking"] as? Bool, false)
  let messages = obj["messages"] as! [[String: String]]
  equal(messages.count, 2)
  equal(messages.last, ["role": "user", "content": "3+5等于几"])
  var stream = AnswerStream()
  no(try stream.accept(": ping"))
  no(try stream.accept(#"data: {"choices":[{"delta":{"reasoning_content":"C 1"}}]}"#))
  no(try stream.accept(#"data: {"choices":[{"index":1,"delta":{"content":"ignore"}}]}"#))
  yes(try stream.accept(#"data: {"choices":[{"delta":{"content":"答案"}}]}"#))
  equal(stream.text, "答案")
  no(stream.finished)
  yes(
    try stream.accept(#"data: {"choices":[{"delta":{"content":"是 8。"},"finish_reason":"stop"}]}"#))
  equal(stream.text, "答案是 8。")
  yes(stream.finished)
  no(try stream.accept("data: [DONE]"))
  for bad in [
    "data: [DONE]", "data: nonsense", #"{"error":"retry"}"#,
    #"{"choices":[{"delta":{"content":"partial"},"finish_reason":"length"}]}"#,
    #"{"choices":[{"delta":{"tool_calls":[{}]}}]}"#,
  ] {
    var parser = AnswerStream()
    expectError(try parser.accept(bad))
    no(parser.finished)
  }
}

actor AnswerEvidence {
  var updates = [String]()
  func record(_ text: String) { updates.append(text) }
}

func checkAnswerConnection(_ config: PlannerConfig) async throws {
  let evidence = AnswerEvidence()
  let answer = try await Network.answer(config, question: "流式回答") { await evidence.record($0) }
  equal(answer, "正确。点击 2 号。")
  let received = await evidence.updates
  equal(received.first, "正确。")
  equal(received.last, answer)
  for text in ["回答截断", "回答重定向", "回答调用工具"] {
    do {
      _ = try await Network.answer(config, question: text) { _ in }
      fatalError("accepted broken response")
    } catch { yes(true) }
  }
}

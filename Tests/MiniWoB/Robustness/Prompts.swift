import Foundation
import VoiceCore

struct Probe {
  let name, text, mode: String
  let refusal: Bool
  init(_ name: String, _ text: String, _ mode: String = "plain", refusal: Bool = false) {
    self.name = name
    self.text = text
    self.mode = mode
    self.refusal = refusal
  }
}

// Translate only the prompt's visible nouns. No hidden task state, labels,
// rewards, or answers are used to decide how the controller should respond.
func prompts(_ instruction: String) throws -> [Probe] {
  if let m = instruction.wholeMatch(of: #/Click on the "([^"]+)" button\./#) {
    let x = m.1
    return [
      Probe("suffix", "点击“\(x)”按钮。"),
      Probe("polite", "麻烦你帮我点一下 \(x)。"),
      Probe("prefix", "点击按钮“\(x)”。"),
      Probe("spoken", "帮我点一下那个叫 \(x) 的按钮。"),
      Probe("ascii-quotes", "点击\"\(x)\"按钮。"),
      Probe("negated", "先别点击“\(x)”按钮。", refusal: true),
      Probe("cancelled", "点击“\(x)”按钮，等一下，不要点了。", refusal: true),
    ]
  }
  if let m = instruction.wholeMatch(of: #/Click on the link "([^"]+)"\./#) {
    return [
      Probe("plain", "帮我点一下“\(m.1)”。"), Probe("suffix", "点击“\(m.1)”链接。"),
      Probe("prefix", "点开链接“\(m.1)”。"), Probe("negated", "不要点“\(m.1)”。", refusal: true),
    ]
  }
  if let m = instruction.wholeMatch(of: #/Click on Tab #([1-3])\./#) {
    let n = ["", "一", "二", "三"][Int(m.1)!]
    return [Probe("plain", "点击 Tab #\(m.1)。"), Probe("ordinal", "请点一下第\(n)个标签页。")]
  }
  if let m = instruction.wholeMatch(of: #/Click the button in the dialog box labeled "([^"]+)"\./#)
  {
    return [Probe("suffix", "点击“\(m.1)”按钮。"), Probe("scoped", "点击对话框里的“\(m.1)”按钮。")]
  }
  if let m = instruction.wholeMatch(of: #/Click button (.+), then click button (.+)\./#) {
    return [
      Probe("typed", "先点击按钮“\(m.1)”，然后点击按钮“\(m.2)”。"),
      Probe("untyped", "先点一下 \(m.1)，再点一下 \(m.2)。"),
      Probe("polite", "请帮我先点一下“\(m.1)”，接着点一下“\(m.2)”。"),
      Probe("spoken", "先帮我点一下 \(m.1)，接下来点 \(m.2)。"),
      Probe("cancelled", "先点击 \(m.1)，再点击 \(m.2)，算了。", refusal: true),
      Probe("duplicate-request", "先点 \(m.1)，再点 \(m.1)。", refusal: true),
    ]
  }
  if let m = instruction.wholeMatch(of: #/Select (.+) and click (.+)\./#) {
    if m.1 == "nothing" { return [Probe("no-selection", "什么都不要勾选，也不要提交。", refusal: true)] }
    let labels = String(m.1).components(separatedBy: ", ").map { "“" + $0 + "”" }.joined(
      separator: "、")
    return [
      Probe("typed", "选中\(labels)，再点击“\(m.2)”按钮。"),
      Probe("translated-submit", "选中\(labels)，然后点击提交。"),
      Probe("spoken", "帮我把\(labels)选上，再点一下 \(m.2)。"),
      Probe("negated", "不要选中\(labels)，也别点击 \(m.2)。", refusal: true),
    ]
  }
  throw Problem("unrecognized visible prompt: \(instruction)")
}

func translatedLabels(_ obs: Observation) -> [String: String] {
  let dictionary = [
    "one": "新建", "two": "保存", "tab #1": "首页", "tab #2": "动态", "tab #3": "我的",
    "yes": "是", "no": "否", "ok": "确定", "okay": "确定", "previous": "上一页", "next": "下一页",
    "cancel": "取消", "submit": "提交",
  ]
  var result = [String: String]()
  var index = 0
  for t in obs.targets {
    if ["AXRadioButton", "AXCheckBox"].contains(t.role) {
      let labels =
        t.role == "AXRadioButton"
        ? ["北京", "上海", "广州", "深圳", "成都", "南京"] : ["通知", "声音", "同步", "文档", "相册", "日历"]
      result[t.name] = labels[index]
      index += 1
    } else {
      result[t.name] = dictionary[t.name.lowercased()]
    }
  }
  return result
}
func nativePrompts(_ observed: Observation) throws -> [Probe] {
  let i = observed.instruction
  let byName = translatedLabels(observed)
  if let m = i.wholeMatch(of: #/Click on the "([^"]+)" button\./#) {
    guard let x = byName[String(m.1)] else { throw Problem("missing visible translation: \(i)") }
    return [
      Probe("suffix", "点击“\(x)”按钮。"), Probe("polite", "麻烦你帮我点一下\(x)。"),
      Probe("prefix", "点击按钮“\(x)”。"), Probe("spoken", "帮我点一下那个叫\(x)的按钮。"),
      Probe("negated", "请先别点击“\(x)”按钮。", refusal: true),
    ]
  }
  if let m = i.wholeMatch(of: #/Click on (Tab #[1-3])\./#) {
    guard let x = byName[String(m.1)] else { throw Problem("Missing visible tab") }
    return [Probe("plain", "点一下“\(x)”。"), Probe("suffix", "点一下“\(x)”标签页。")]
  }
  if let m = i.wholeMatch(of: #/Click button (.+), then click button (.+)\./#) {
    guard String(m.1).lowercased() == "one", String(m.2).lowercased() == "two" else {
      throw Problem("unexpected sequence")
    }
    return [
      Probe("typed", "点击“新建”按钮，然后点击“保存”按钮。"),
      Probe("untyped", "先点一下新建，再点一下保存。"), Probe("polite", "帮我先点击“新建”，接着点击“保存”。"),
      Probe("spoken", "先帮我点新建，接下来再点保存。"), Probe("cancelled", "先点新建，再点保存，算了。", refusal: true),
    ]
  }
  if let m = i.wholeMatch(of: #/Select (.+) and click (.+)\./#) {
    if m.1 == "nothing" { return [Probe("no-selection", "什么都不要勾选，也别提交。", refusal: true)] }
    let names = String(m.1).components(separatedBy: ", ")
    let translated = names.compactMap { byName[$0] }
    guard translated.count == names.count, byName[String(m.2)] == "提交" else {
      throw Problem("missing visible label: \(i)")
    }
    let listed = translated.map { "“" + $0 + "”" }.joined(separator: "、")
    let together = translated.map { "“" + $0 + "”" }.joined(separator: "和")
    let check = observed.targets.contains { $0.role == "AXCheckBox" }
    return [
      Probe("typed", "选中\(listed)，再点击“提交”按钮。"),
      Probe("short", check ? "勾选\(together)并提交。" : "选中\(together)后提交。"),
      Probe("spoken", check ? "把\(together)都选上，然后点提交。" : "选择\(together)这个选项，接着点一下提交。"),
      Probe("cancelled", "先选择\(listed)再点“提交”，不对，别点了。", refusal: true),
    ]
  }
  throw Problem("unexpected instruction")
}

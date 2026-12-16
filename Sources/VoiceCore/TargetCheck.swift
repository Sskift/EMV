import Foundation

/// Cross-check a literal category in a finished navigation request. This
/// function can veto a model choice. It cannot manufacture a click or infer a
/// destination when the model abstained. Avoid substring matching in negative
/// pairs such as 已读/未读, and in longer, qualified requests.
public enum TargetCheck {
  public static let conflict = "选择与口述的筛选项不符，已停止"
  static let views = [
    "切换到", "切到", "只显示", "我想看一下", "我想看", "只看", "看看", "查看", "显示", "列出", "筛选", "展示", "找出", "给我看", "找到",
  ]
  static let nouns = [
    "要做的事情", "要做的事", "的任务", "的内容", "的事项", "的安排", "的日程", "的项目", "的邮件", "的消息", "的通知",
    "的事", "任务", "事项", "项目", "邮件", "消息", "通知", "内容", "日程", "安排", "列表", "分类", "视图",
  ]
  static let canonical: [String: String] = [
    "所有": "全部", "已经完成": "已完成", "已做完": "已完成", "已经做完": "已完成", "做完": "已完成", "没做完": "未完成",
    "还没做完": "未完成",
    "还没有做完": "未完成", "带星标": "已加星标", "打了星标": "已加星标", "打了星号": "已加星标",
  ]
  static func filterKey(_ text: String) -> String? {
    let trimmed = Spoken.key(text)
    guard !trimmed.contains(where: { "？?!！；;，,。".contains($0) }) else { return nil }
    var request = Router.token(trimmed)
    for word in ["请", "麻烦", "你", "先", "帮我", "先"] where request.hasPrefix(word) {
      request = String(request.dropFirst(word.count))
    }
    guard let verb = views.first(where: { request.hasPrefix($0) }) else { return nil }
    request = String(request.dropFirst(verb.count))
    for markers in [["一下"], ["这些", "那些"]] {
      if let marker = markers.first(where: { request.hasPrefix($0) }) {
        request = String(request.dropFirst(marker.count))
      }
    }
    if let noun = nouns.first(where: { request.count > $0.count && request.hasSuffix($0) }) {
      request = String(request.dropLast(noun.count))
    }
    guard request.count >= 2 else { return nil }
    return canonical[request] ?? request
  }
  public static func verify(_ step: Step, text: String, targets: [Target]) throws {
    guard !step.more, let chosen = step.action?.id,
      let key = filterKey(text)
    else { return }
    let named = targets.filter { $0.token == key && Branches.allowed($0) }
    if !named.isEmpty && (named.count != 1 || named[0].id != chosen) {
      throw Problem(conflict)
    }
  }
}

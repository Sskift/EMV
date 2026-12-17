import Foundation

/// The answer channel has no desktop tools, planner schema, labels or user history.
/// Never pass any text received through it to the command parser.
public enum AnswerWire {
  public static func request(
    _ config: PlannerConfig, question: String,
    thinkingOff: Bool = true
  ) throws -> URLRequest {
    let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !ScreenText.isPrivate(text) else {
      throw Problem("问题为空、过长或可能包含隐私，未发送。请去掉敏感内容并控制在 120 字以内。")
    }
    let prompt = """
      你是 macOS 上的语音助手 EMV，现在只用文字回答问题。用用户语言直接、准确回答，默认一两句，复杂问题可分短段。不要复述提问，不写 Markdown，不展示思考过程。你没有屏幕画面、实时信息或操作能力。不要编造屏幕内容，不声称已执行操作。若用户只是在下操作指令，请简明解释需要明确的目标和动作，可以建议说「打开计算器」「在访达里点击下载」「关闭 Chrome 的所有窗口」等。不要输出内部操作码。
      """
    var body: [String: Any] = [
      "model": config.model, "stream": true, "max_tokens": 560,
      "messages": [["role": "system", "content": prompt], ["role": "user", "content": text]],
    ]
    if thinkingOff {
      if config.endpoint.host?.hasSuffix(".maas.aliyuncs.com") == true {
        body["enable_thinking"] = false
      } else {
        body["thinking"] = ["type": "disabled"]
      }
    }
    var request = URLRequest(url: config.endpoint, timeoutInterval: 18)
    request.httpMethod = "POST"
    request.setValue("Bearer \(config.key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    return request
  }
}

/// Only content from choice zero is user-visible. A broken stream never
/// silently switches to the action channel or counts as a complete answer.
public struct AnswerStream: Sendable {
  public private(set) var text = ""
  public private(set) var finished = false
  public init() {}

  @discardableResult public mutating func accept(_ event: String) throws -> Bool {
    if finished || event.isEmpty
      || [":", "event:", "id:", "retry:"].contains(where: event.hasPrefix)
    {
      return false
    }
    let value = (event.hasPrefix("data:") ? String(event.dropFirst(5)) : event)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { return false }
    if value == "[DONE]" {
      try finish()
      return false
    }
    guard value.utf8.count < 65536,
      let json = try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
      json["error"] == nil, let choices = json["choices"] as? [[String: Any]]
    else { throw Problem("回答格式异常，已停止。") }
    guard let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else {
      return false
    }
    let delta = (choice["delta"] ?? choice["message"]) as? [String: Any]
    guard delta?["tool_calls"] == nil, delta?["function_call"] == nil else {
      throw Problem("问答不允许调用工具。")
    }
    let fragment = delta?["content"] as? String ?? ""
    guard text.utf8.count + fragment.utf8.count < 16384 else { throw Problem("回答过长，已停止。") }
    text += fragment
    if let reason = choice["finish_reason"] as? String {
      guard reason == "stop" else { throw Problem("回答未完整生成，请缩短问题或重试。") }
      try finish()
    } else if choice["message"] != nil {
      try finish()
    }
    return !fragment.isEmpty
  }
  private mutating func finish() throws {
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw Problem("模型没有返回文字回答。") }
    finished = true
  }
}

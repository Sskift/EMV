import Foundation

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

public enum Network {
  private static let session: URLSession = {
    let c = URLSessionConfiguration.ephemeral
    c.urlCache = nil
    c.httpCookieStorage = nil
    c.urlCredentialStorage = nil
    c.httpShouldSetCookies = false
    c.timeoutIntervalForResource = 360
    c.timeoutIntervalForRequest = 12
    return URLSession(configuration: c, delegate: NoRedirect(), delegateQueue: nil)
  }()

  @MainActor private static var warmedHost: String?
  @MainActor private static var warmedAt: Double = -.infinity
  /// A root HEAD establishes a connection during speech without sending a
  /// prompt, credentials, UI context or audio. A 404 at the origin root is OK.
  /// Do not guess endpoints on custom hosts. Share the actual planner session.
  @MainActor public static func warmPlanner(_ config: PlannerConfig?) {
    guard let config, let host = config.endpoint.host?.lowercased(),
      host.hasSuffix(".maas.aliyuncs.com"), config.endpoint.scheme == "https",
      config.endpoint.port == nil,
      let root = URL(string: "https://" + host + "/")
    else { return }
    let now = Latency.now()
    if warmedHost == host && now - warmedAt < 45000 { return }
    warmedAt = now
    warmedHost = host
    var req = URLRequest(url: root, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
    req.httpMethod = "HEAD"
    session.dataTask(with: req) { _, _, _ in }.resume()
  }

  public static func plan(
    _ config: PlannerConfig, text: String, app: String, targets: [Target],
    history: [String] = [], alternatives: [String] = [], allowRetry: Bool = true,
    onToken: @escaping () -> Void = {}
  ) async throws -> Step {
    let command = try await firstCommand(
      config, text: text, app: app, targets: targets, history: history, alternatives: alternatives,
      groups: [], allowRetry: allowRetry, onToken: onToken)
    let step = try PlannerWire.decode(
      command, targets: Array(targets.prefix(100)), userText: text)
    if PlannerWire.useSelection(text: text, targets: targets, history: history) {
      guard !step.more else { throw Problem("单步选择不能继续执行") }
      switch step.action {
      case .click, .point, .none: break
      default: throw Problem("单步选择仅允许点击或指向目标")
      }
    }
    return step
  }
  private static func firstCommand(
    _ config: PlannerConfig, text: String, app: String, targets: [Target], history: [String],
    alternatives: [String], groups: [[String]], allowRetry: Bool, onToken: @escaping () -> Void
  ) async throws -> String {
    for off in allowRetry ? [true, false] : [true] {
      try Task.checkCancellation()
      let req = try PlannerWire.request(
        config, text: text, app: app, targets: targets, history: history, thinkingOff: off,
        alternatives: alternatives, groups: groups)
      let (bytes, response) = try await session.bytes(for: req)
      defer { bytes.task.cancel() }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if allowRetry && off && [400, 422].contains(status) { continue }
      guard status == 200 else { throw Problem("推理请求失败 · HTTP \(status)") }
      var first = true
      var parser = FirstLine()
      for try await line in bytes.lines {
        try Task.checkCancellation()
        let command = try parser.read(line)
        if first && parser.hasContent {
          onToken()
          first = false
        }
        if let command {
          return command
        }
      }
      // An EOF can be a severed connection halfway through a target number.
      throw Problem("模型连接提前结束，未执行")
    }
    throw Problem("请检查模型参数")
  }

  public static func timedPlan(
    _ config: PlannerConfig, proposal: Proposal, app: String, targets: [Target],
    allowRetry: Bool = true
  ) async throws -> PlanTimes {
    let start = Latency.now()
    var first: Double?
    if proposal.source == .branches {
      guard !proposal.groups.isEmpty, proposal.alternatives.isEmpty else { throw Problem("无候选组") }
      let command = try await firstCommand(
        config, text: proposal.text, app: app, targets: targets, history: [], alternatives: [],
        groups: proposal.groups, allowRetry: false
      ) { first = Latency.now() }
      let choices = try Branches.decode(command, count: proposal.groups.count, targets: targets)
      return PlanTimes(Step(nil), start: start, first: first, end: Latency.now(), choices: choices)
    }
    let step = try await plan(
      config, text: proposal.text, app: app, targets: targets, alternatives: proposal.alternatives,
      allowRetry: allowRetry && proposal.source == .final
    ) { first = Latency.now() }
    return PlanTimes(step, start: start, first: first, end: Latency.now())
  }

  public static func transcribe(
    key: String, audio: AsyncThrowingStream<Data, Error>,
    silence: Int?, delay: String = "low", fence: CorrectionFence? = nil,
    receive: @escaping @Sendable (SpeechEvent) async -> Void
  ) async throws {
    guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else {
      throw Problem("请先保存豆包语音 Key")
    }
    var request = URLRequest(url: SpeechWire.endpoint, timeoutInterval: 12)
    request.setValue(key, forHTTPHeaderField: "X-Api-Key")
    let socket = session.webSocketTask(with: request)
    socket.maximumMessageSize = 1 << 20
    socket.resume()
    func next() async throws -> SpeechPacket {
      switch try await socket.receive() {
      case .string(let s): return try SpeechWire.unpack(Data(s.utf8))
      case .data(let d): return try SpeechWire.unpack(d)
      @unknown default: throw Problem("语音识别事件无效")
      }
    }
    do {
      try await withTaskCancellationHandler {
        try await socket.send(.string(SpeechWire.create(silence: silence, delay: delay)))
        guard try await next().event == .ready else { throw Problem("豆包会话未就绪") }
        await receive(.ready)
        try await withThrowingTaskGroup(of: Void.self) { group in
          group.addTask {
            var sent = false
            for try await packet in audio {
              fence?.observe(packet)
              sent = true
              try Task.checkCancellation()
              try await socket.send(.string(SpeechWire.chunk(packet)))
            }
            try Task.checkCancellation()
            // At key-up, speech can end during a syllable. Flush the acoustic
            // context without waiting for a wall-clock silence timeout.
            if silence == nil && sent {
              let flush = SpeechWire.chunk(Data(count: 2560))  // 80 ms, PCM16
              // Two frames preserve short endings on the test set. A third
              // frame sometimes caused the last noun to be transcribed twice.
              for _ in 0..<2 {
                try Task.checkCancellation()
                try await socket.send(.string(flush))
              }
            }
            try await socket.send(.string(SpeechWire.close))
            try await Task.sleep(for: .seconds(5))
            throw Problem("等待最后一句转写超时")
          }
          group.addTask {
            var gate = SpeechGate()
            while !Task.isCancelled {
              let packet = try await next()
              try Task.checkCancellation()
              guard let event = gate.accept(packet) else { continue }
              if event == .began { fence?.begin() }
              if event == .ended { fence?.speechEnded(packet.audioEndMS) }
              await receive(event)
              if event == .closed { return }
            }
          }
          do { try await group.next() } catch {
            socket.cancel(with: .goingAway, reason: nil)
            group.cancelAll()
            throw error
          }
          group.cancelAll()
        }
        socket.cancel(with: .normalClosure, reason: nil)
      } onCancel: {
        socket.cancel(with: .goingAway, reason: nil)
      }
    } catch {
      socket.cancel(with: .goingAway, reason: nil)
      if let code = (socket.response as? HTTPURLResponse)?.statusCode, code != 101 {
        throw Problem("豆包握手失败 · HTTP \(code)，检查 Key 和模型开通状态")
      }
      throw error
    }
  }
}

extension Network {
  /// Stream the first visible token immediately. Coalesce later fragments to
  /// avoid re-laying out a full paragraph for every sub-token.
  public static func answer(
    _ config: PlannerConfig, question: String, allowRetry: Bool = true,
    update: @escaping @Sendable (String) async -> Void
  ) async throws -> String {
    for off in allowRetry ? [true, false] : [true] {
      try Task.checkCancellation()
      let request = try AnswerWire.request(config, question: question, thinkingOff: off)
      let (bytes, response) = try await session.bytes(for: request)
      defer { bytes.task.cancel() }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      if allowRetry && off && [400, 422].contains(status) { continue }
      guard status == 200 else { throw Problem("回答请求失败 · HTTP \(status)") }
      var stream = AnswerStream()
      var last = -Double.infinity
      var shown = ""
      for try await line in bytes.lines {
        try Task.checkCancellation()
        let changed = try stream.accept(line)
        let now = Latency.now()
        if (changed && now - last >= 28) || stream.finished {
          let visible = stream.text.trimmingCharacters(in: .whitespacesAndNewlines)
          if !visible.isEmpty && visible != shown {
            last = now
            shown = visible
            await update(visible)
            try Task.checkCancellation()
          }
        }
        if stream.finished { return stream.text }
      }
      throw Problem("回答连接提前结束。")
    }
    throw Problem("请检查问答模型参数。")
  }
}

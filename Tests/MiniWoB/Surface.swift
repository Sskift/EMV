import AppKit
import VoiceCore
import WebKit

/// The same 160 x 210 CSS-pixel task rectangle as MiniWoB's #wrap.
/// The instance has no window and receives no system input.
@MainActor final class Surface: NSObject, WKNavigationDelegate {
  private let web: WKWebView
  private let root: URL
  private var pending: CheckedContinuation<Void, Error>?

  static func offline(_ folder: URL) async throws -> Surface {
    guard let store = WKContentRuleListStore(url: folder.appendingPathComponent("rules")),
      let rules = try await store.compileContentRuleList(
        forIdentifier: "offline",
        encodedContentRuleList: """
          [{"trigger":{"url-filter":"^https?:"},"action":{"type":"block"}},
           {"trigger":{"url-filter":"^wss?:"},"action":{"type":"block"}},
           {"trigger":{"url-filter":"^ftp:"},"action":{"type":"block"}}]
          """)
    else { throw Problem("Could not block remote resources") }
    return Surface(root: folder.appendingPathComponent("miniwob/html"), rules: rules)
  }

  private init(root: URL, rules: WKContentRuleList) {
    self.root = root
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.userContentController.add(rules)
    web = WKWebView(frame: CGRect(x: 0, y: 0, width: 160, height: 210), configuration: config)
    super.init()
    web.navigationDelegate = self
  }

  func load(_ task: String) async throws {
    let url = root.appendingPathComponent("miniwob/\(task).html")
    try await withCheckedThrowingContinuation { continuation in
      pending = continuation
      web.loadFileURL(url, allowingReadAccessTo: root)
    }
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    pending?.resume()
    pending = nil
  }
  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    pending?.resume(throwing: error)
    pending = nil
  }
  func webView(
    _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: Error
  ) {
    pending?.resume(throwing: error)
    pending = nil
  }
  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    pending?.resume(throwing: Problem("WebKit terminated"))
    pending = nil
  }

  private func script(
    _ js: String, arguments: [String: Any] = [:],
    in world: WKContentWorld
  ) async throws -> Any? {
    try await withCheckedThrowingContinuation { reply in
      web.callAsyncJavaScript(js, arguments: arguments, in: nil, in: world) {
        reply.resume(with: $0)
      }
    }
  }

  // Simulator-only DOM fixtures may use this isolated world. Task generation
  // and scoring stay in the separate, private page world.
  func client(_ js: String, arguments: [String: Any] = [:]) async throws -> Any? {
    try await script(js, arguments: arguments, in: .defaultClient)
  }

  // Begin and finish in the upstream page world, per selenium_instance.py.
  func begin(_ seed: Int) async throws {
    let ready = try await script(
      """
      Math.seedrandom(seed);
      core.setDataMode("test");
      core.startEpisodeReal();
      return WOB_TASK_READY;
      """, arguments: ["seed": seed], in: .page)
    guard ready as? Bool == true else { throw Problem("Task did not load") }
  }

  struct Score: Codable {
    let raw, reward: Double
    let forced: Bool
  }
  func finish() async throws -> Score {
    let result = try await script(
      """
      const forced = !WOB_DONE_GLOBAL;
      if (forced) core.endEpisode(0);
      if (!WOB_DONE_GLOBAL) throw Error("No score");
      return JSON.stringify({forced, raw: WOB_RAW_REWARD_GLOBAL, reward: WOB_REWARD_GLOBAL});
      """, in: .page)
    guard let json = result as? String else { throw Problem("Missing reward") }
    return try JSONDecoder().decode(Score.self, from: Data(json.utf8))
  }

  // Isolated content world, without access to the page's JS globals.
  func observe() async throws -> Observation {
    let result = try await script(
      """
      function visible(e) {
        if (!e || getComputedStyle(e).visibility !== 'visible') return false;
        for (let node = e; node; node = node.parentElement) {
          const css = getComputedStyle(node);
          if (css.opacity === '0' || css.display === 'none') return false;
        }
        const b = e.getBoundingClientRect();
        return b.width > 0 && b.height > 0 && b.left < innerWidth && b.top < innerHeight
          && b.right > 0 && b.bottom > 0;
      }
      const query = document.querySelector('#query');
      const instruction = visible(query) ? query.innerText.trim() : '';
      const controls = [], identities = [];
      // Equivalent to comparing two live AX element references. Never use
      // DOM ids or expose node identities to the target selection logic.
      globalThis.emvNodes ??= new WeakMap();
      globalThis.emvNext ??= 0;
      for (const e of document.querySelectorAll('button, input, a, span')) {
        if (!visible(e) || e.disabled || query.contains(e)) continue;
        const style = getComputedStyle(e);
        let role;
        if (e.matches('button')) role = 'AXButton';
        else if (e.matches('input[type=checkbox]')) role = 'AXCheckBox';
        else if (e.matches('input[type=radio]')) role = 'AXRadioButton';
        else if (e.matches('a') && e.closest('[role=tab]')) role = 'AXTab';
        else if (e.matches('a') ||
                 (style.cursor === 'pointer' && style.textDecorationLine.includes('underline'))) {
          role = 'AXLink';
        } else continue;
        const label = e.matches('input') ? e.labels[0] : e;
        if (!visible(label)) continue;
        const indent = parseFloat(getComputedStyle(label).textIndent);
        if (Math.abs(indent) > label.getBoundingClientRect().width) continue;
        const name = label.innerText.trim();
        if (!name) continue;
        // A wrapped inline link can have multiple non-contiguous boxes.
        for (const b of e.getClientRects()) {
          const x = Math.max(0, b.x), y = Math.max(0, b.y);
          const w = Math.min(innerWidth, b.right) - x, h = Math.min(innerHeight, b.bottom) - y;
          if (w <= 0 || h <= 0 || !e.contains(document.elementFromPoint(x+w/2, y+h/2))) continue;
          const checked = e.matches('input') && !e.indeterminate ? e.checked : null;
          controls.push({name, role, x, y, w, h, checked});
          if (!emvNodes.has(e)) emvNodes.set(e, ++globalThis.emvNext);
          identities.push(emvNodes.get(e));
          break;
        }
      }
      return JSON.stringify({instruction, controls, identities});
      """, in: .defaultClient)
    guard let json = result as? String else { throw Problem("Missing observation") }
    let observation = try JSONDecoder().decode(Observation.self, from: Data(json.utf8))
    guard !observation.instruction.isEmpty else { throw Problem("Missing instruction") }
    return observation
  }

  func click(_ target: Target) async throws {
    _ = try await script(
      """
      const hit = document.elementFromPoint(x, y);
      if (!hit) throw Error("Coordinate off surface");
      hit.click();
      """, arguments: ["x": target.center.x, "y": target.center.y], in: .defaultClient)
  }
}

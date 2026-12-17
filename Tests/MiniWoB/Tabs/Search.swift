import AppKit
import Foundation
import VoiceCore
import WebKit

// Isolated WebKit only. The policy has no seed, task internals, DOM ids,
// hidden panel text, controller, OS input APIs or model connection.
private enum Strategy: String, CaseIterable { case delayed, immediate, notified, ready }

private struct Trace: Encodable {
  var change: Injection?
  var seed = 0
  let strategy: String
  var tabs = 0, reads = 0, switches = 0, signals = 0, links = 0
  var firstRequest: Double?
  var linkRequest: Double?
  var end = 0.0
  var reason = "none"
  var raw = 0.0
  var forced = true
  var approval = 0
}

private struct Snapshot {
  let view: Observation
  let tabs: [Target]
  let selected: String

  func checkGroup(_ previous: Snapshot) throws {
    guard view.instruction == previous.view.instruction, tabs.count == previous.tabs.count,
      zip(tabs, previous.tabs).allSatisfy({ a, b in
        a.name == b.name && view.sameElement(a.id, as: previous.view, b.id)
      })
    else { throw Problem("changed-group") }
  }
}

@MainActor private final class Search {
  private let surface: Surface
  private let mode: Strategy
  private var result: Trace
  private var started = 0.0
  init(surface: Surface, mode: Strategy) {
    self.surface = surface
    self.mode = mode
    result = Trace(strategy: mode.rawValue)
  }

  private func read() async throws -> Snapshot {
    result.reads += 1
    let view = try await surface.observe()
    let tabs = view.targets.filter { $0.role == "AXTab" }
    guard (2...4).contains(tabs.count), Set(tabs.map(\.name)).count == tabs.count else {
      throw Problem("ambiguous-group")
    }
    // Only the selected tab name is returned, never any non-visible contents.
    let selected = try await surface.client(
      """
      const active = Array.from(document.querySelectorAll('[role=tablist]'))
        .filter(e => e.getClientRects().length && getComputedStyle(e).visibility === 'visible');
      if (active.length !== 1) return '';
      const tabs = active[0].querySelectorAll('[role=tab]');
      const choices = Array.from(tabs).filter(e => e.getAttribute('aria-selected') === 'true');
      if (tabs.length !== count || choices.length !== 1) return '';
      return choices[0].innerText.trim();
      """, arguments: ["count": tabs.count])
    guard let title = selected as? String, tabs.contains(where: { $0.name == title }) else {
      throw Problem("unknown-selection")
    }
    return Snapshot(view: view, tabs: tabs, selected: title)
  }

  private func dispatch(_ target: Target, in context: Snapshot, link: Bool) async throws {
    // Model the confirmation step only within the throwaway page. Every
    // strategy pays for the same second read and identity check.
    if link { result.approval += 1 }
    let final = try await read()
    try final.checkGroup(context)
    guard final.selected == context.selected,
      final.view.targets == context.view.targets,
      final.view.sameElement(target.id, as: context.view, target.id)
    else { throw Problem("changed-control") }
    let attempt = Latency.now() - started
    if result.firstRequest == nil { result.firstRequest = attempt }
    if link { result.linkRequest = attempt }
    // The observer is attached before clicking. It is only an invalidation
    // hint. Swift will still read back the selected tab, group and new view.
    let outcome = try await surface.client(
      """
      const hit = document.elementFromPoint(x,y);
      if (!hit || hit.innerText.trim() !== title) return 'changed-hit';
      const active = Array.from(document.querySelectorAll('[role=tab][aria-selected=true]'))
          .filter(e => e.getClientRects().length && getComputedStyle(e).visibility === 'visible');
      if (active.length !== 1 || active[0].innerText.trim() !== origin) return 'lost-selection';
      if (link) {
        const panel = hit.closest('[role=tabpanel]');
        if (!panel || active[0].getAttribute('aria-controls') !== panel.id) return 'wrong-panel';
        hit.click();
        return 'link';
      }
      const tab = hit.closest('[role=tab]');
      if (!tab || tab === active[0] ||
          tab.closest('[role=tablist]') !== active[0].closest('[role=tablist]')) return 'wrong-tab';
      if (!notify) { hit.click(); return 'tab'; }
      return await new Promise(resolve => {
        const done = value => { clearTimeout(timer); watch.disconnect(); resolve(value); };
        const watch = new MutationObserver(() => {
          if (ready) {
            if (!tab.isConnected || tab.getAttribute('aria-selected') !== 'true') return;
            const p = document.getElementById(tab.getAttribute('aria-controls'));
            if (!p || p.getAttribute('role') !== 'tabpanel' || !p.getClientRects().length ||
                p.getAttribute('aria-hidden') === 'true' || p.getAttribute('aria-busy') === 'true' ||
                getComputedStyle(p).visibility !== 'visible') return;
          }
          done('signal');
        });
        const timer = setTimeout(() => done('timeout'), 150);
        if (ready) {
          watch.observe(document, {subtree:true, attributes:true, childList:true,
              attributeFilter:['aria-selected','aria-hidden','aria-busy','style','class']});
        } else {
          watch.observe(tab,{attributes:true, attributeFilter:['aria-selected']});
        }
        hit.click();
      });
      """,
      arguments: [
        "x": target.center.x, "y": target.center.y, "origin": final.selected,
        "title": target.name, "link": link, "notify": mode == .notified || mode == .ready,
        "ready": mode == .ready,
      ])
    guard let receipt = outcome as? String else { throw Problem("no-receipt") }
    switch receipt {
    case "link": result.links += 1
    case "tab": result.switches += 1
    case "signal":
      result.switches += 1
      result.signals += 1
    case "timeout":
      result.switches += 1
      throw Problem("signal-timeout")
    default: throw Problem(receipt)
    }
  }

  private func search() async throws {
    let first = try await read()
    result.tabs = first.tabs.count
    let prefix = "Switch between the tabs to find and click on the link \""
    let suffix = "\"."
    let words = first.view.instruction
    guard words.hasPrefix(prefix), words.hasSuffix(suffix) else { throw Problem("unsupported") }
    let name = String(words.dropFirst(prefix.count).dropLast(suffix.count))
    guard (1...80).contains(name.count), !name.contains("\""),
      Router.safeText(name), !ScreenText.isPrivate(name)
    else { throw Problem("invalid-label") }
    var visited = Set<String>()
    var current = first
    while true {
      try Task.checkCancellation()
      guard visited.insert(current.selected).inserted else { throw Problem("repeated-tab") }
      let matches = current.view.targets.filter { $0.role == "AXLink" && $0.name == name }
      guard matches.count <= 1 else { throw Problem("duplicate") }
      if let hit = matches.first {
        try await dispatch(hit, in: current, link: true)
        return
      }
      guard let next = current.tabs.first(where: { !visited.contains($0.name) }) else {
        throw Problem("not-visible")
      }
      try await dispatch(next, in: current, link: false)
      if mode == .delayed { try await Task.sleep(for: .milliseconds(25)) }
      current = try await read()
      try current.checkGroup(first)
      guard current.selected == next.name else { throw Problem("no-transition") }
    }
  }

  func run() async throws -> Trace {
    started = Latency.now()
    do { try await search() } catch let p as Problem { result.reason = p.localizedDescription }
    let score = try await surface.finish()
    result.raw = score.raw
    result.forced = score.forced
    result.end = Latency.now() - started
    return result
  }
}

@main enum Tabs {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
      do {
        let args = CommandLine.arguments
        guard args.count == 4, args[3] == "original" || Change(rawValue: args[3]) != nil,
          let count = Int(args[2]), (1...192).contains(count)
        else {
          throw Problem("Expected folder, seed count and transition")
        }
        let folder = URL(fileURLWithPath: args[1], isDirectory: true)
        let surface = try await Surface.offline(folder)
        try await surface.load("click-tab-2")
        let change = Change(rawValue: args[3])
        let modes = Strategy.allCases
        let encoder = JSONEncoder()
        for index in 0..<count {
          for offset in modes.indices {
            let mode = modes[(index + offset) % modes.count]
            try await surface.begin(1000 + index)
            if let change { try await Changes.install(change, on: surface) }
            var trace = try await Search(surface: surface, mode: mode).run()
            if change != nil { trace.change = try await Changes.end(on: surface) }
            trace.seed = 1000 + index
            FileHandle.standardOutput.write(try encoder.encode(trace) + Data([10]))
          }
        }
        exit(0)
      } catch {
        fputs("Test failed: \(error)\n", stderr)
        exit(1)
      }
    }
    app.run()
  }
}

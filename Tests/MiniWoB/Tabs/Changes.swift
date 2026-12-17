import Foundation
import VoiceCore

/// Optional, separate stress run. Only the network-blocked simulator's private
/// WebKit content world is affected. These cases never count as original tasks.
enum Change: String, CaseIterable { case later, paint, replaced, stuck }

struct Injection: Codable {
  let kind: String
  let requests: Int
  let applied: Int
  let early: Int
  let pending: Int
}

@MainActor enum Changes {
  static func install(_ change: Change, on surface: Surface) async throws {
    let ready = try await surface.client(
      """
      if (globalThis.fixtureEnd) return false;
      let requests = 0, applied = 0, early = 0, pending = 0, replay = false;
      const timers = [];
      function begin(event) {
        if (replay) return;
        if (pending) early++;
        const hit = event.target;
        const tab = hit.closest('[role=tab]');
        if (!tab) return;
        requests++;
        if (kind === 'later') {
          event.preventDefault();
          event.stopImmediatePropagation();
          pending++;
          timers.push(setTimeout(() => {
            if (!hit.isConnected) return;
            pending--;
            replay = true;
            try { hit.click(); applied++; } finally { replay = false; }
          }, 45));
          return;
        }
        queueMicrotask(() => {
          if (tab.getAttribute('aria-selected') !== 'true') return;
          if (kind === 'replaced') {
            hit.replaceWith(hit.cloneNode(true));
            applied++;
            return;
          }
          const panel = document.getElementById(tab.getAttribute('aria-controls'));
          if (!panel || panel.getAttribute('role') !== 'tabpanel') return;
          panel.setAttribute('aria-busy', 'true');
          panel.style.visibility = 'hidden';
          pending++;
          applied++;
          if (kind === 'paint') {
            timers.push(setTimeout(() => {
              panel.style.removeProperty('visibility');
              panel.removeAttribute('aria-busy');
              pending--;
            }, 45));
          }
        });
      }
      document.addEventListener('click', begin, true);
      globalThis.fixtureEnd = () => {
        document.removeEventListener('click', begin, true);
        timers.forEach(clearTimeout);
        delete globalThis.fixtureEnd;
        return JSON.stringify({kind, requests, applied, early, pending});
      };
      return true;
      """, arguments: ["kind": change.rawValue])
    guard ready as? Bool == true else { throw Problem("Could not isolate transition") }
  }

  static func end(on surface: Surface) async throws -> Injection {
    guard let data = try await surface.client("return globalThis.fixtureEnd();") as? String else {
      throw Problem("Missing transition report")
    }
    return try JSONDecoder().decode(Injection.self, from: Data(data.utf8))
  }
}

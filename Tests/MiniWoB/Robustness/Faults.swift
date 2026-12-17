import Foundation
import VoiceCore

extension Surface {
  func changedHit() async throws -> Bool {
    let result = try await client("return window.__replacementHit===true;")
    return result as? Bool == true
  }
  // Fault injection at a visible coordinate only. All injected replacements
  // are inert local DOM objects. No task IDs, hidden state or task callbacks.
  func change(_ mode: String, _ target: Target) async throws {
    _ = try await client(
      """
      const el = document.elementFromPoint(x,y);
      if (!el) throw Error('missing visible control');
      const b=el.getBoundingClientRect();
      function moved(n) {
        n.style.cssText='position:fixed; display:block; z-index:2; width:58px; height:20px; font-size:9px;top:'+
          (b.top>116 ? 58:180)+'px;left:'+(b.left>70?2:98)+'px';
      }
      if (mode==='move') {moved(el);return;}
      if (mode==='remove') {el.remove();return;}
      if (mode==='disable') {el.disabled=true;return;}
      if (mode==='punctuation') {el.innerText+='!';return;}
      if (mode==='undo') {if(!el.checked)throw Error('not checked');el.checked=false;return;}
      if (mode==='extra') {if(el.checked)throw Error('already checked');el.checked=true;return;}
      if (mode==='indeterminate') {el.indeterminate=true;return;}
      const n=document.createElement(mode==='replace-link' ? 'a':'button');
      n.innerText=el.innerText;
      n.addEventListener('click',ev=>{ev.preventDefault();window.__replacementHit=true;});
      if (mode==='duplicate') {moved(n);document.body.appendChild(n);return;}
      if (mode==='replace-link'||mode==='replace-button') {
        n.style.cssText='position:fixed; display:block; z-index:2; font-size:10px; top:'+b.y+'px;left:'+b.x+'px;width:'+b.width+'px;height:'+b.height+'px';
        el.replaceWith(n);return;
      }
      throw Error('invalid test mode');
      """, arguments: ["x": target.center.x, "y": target.center.y, "mode": mode])
  }
}

extension Surface {
  // A separate localization test. All anchors were visible before relabeling.
  // Keep the same interactive nodes, click handlers and official score routine.
  func localize(_ observed: Observation, _ translation: [String: String]) async throws {
    let anchors: [[String: Any]] = observed.targets.compactMap { target in
      guard let name = translation[target.name] else { return nil }
      return ["x": target.center.x, "y": target.center.y, "name": name]
    }
    _ = try await client(
      """
      const nodes=anchors.map(p=>({control:document.elementFromPoint(p.x,p.y),name:p.name}));
      for(const {control,name} of nodes) {
        if(!control)throw Error('not visible');
        if(control.matches('input')) {
          const text=Array.from(control.labels[0].childNodes).find(n=>n.nodeType===3 && n.textContent.trim().length>0);
          if(!text)throw Error('no visible label node');
          text.nodeValue=name;
        } else control.innerText=name;
      }
      """, arguments: ["anchors": anchors])
  }
}

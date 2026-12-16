import AppKit
import WebKit

// Offscreen unit-test view hosting only our generated report. No NSWindow,
// browser profiles, network, credential store, desktop UI or audio playback.
@main @MainActor final class OfflineReport: NSObject, WKNavigationDelegate {
  var testView: WKWebView!
  static func main() {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    let report = OfflineReport()
    report.test()
    DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
      print("timeout")
      exit(1)
    }
    withExtendedLifetime(report) { NSApp.run() }
  }
  func test() {
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    cfg.mediaTypesRequiringUserActionForPlayback = .all
    let js = WKUserScript(
      source:
        "window.reportErrors=[];window.onerror=(m,u,l,c)=>reportErrors.push([String(m),l,c]);window.onunhandledrejection=e=>reportErrors.push([String(e.reason)]);",
      injectionTime: .atDocumentStart, forMainFrameOnly: true)
    cfg.userContentController.addUserScript(js)
    testView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1200, height: 1260), configuration: cfg)
    testView.navigationDelegate = self
    guard CommandLine.arguments.count == 2,
      let html = try? String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    else {
      print("Pass a generated report HTML file.")
      exit(2)
    }
    testView.loadHTMLString(html, baseURL: nil)
  }
  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    Task {
      do {
        try await verify(webView)
        exit(0)
      } catch {
        print(error)
        exit(2)
      }
    }
  }
  func js(_ script: String) async throws -> String {
    let result = try await testView.evaluateJavaScript("JSON.stringify((()=>{" + script + "})())")
    guard let str = result as? String else { throw NSError(domain: "test", code: 1) }
    return str
  }
  func check(_ expr: String) async throws {
    let str = try await js("return !!(" + expr + ")")
    guard str == "true" else {
      print("FAIL", expr)
      throw NSError(domain: "Assertion", code: 1)
    }
  }
  func eventually(_ expr: String) async throws {
    for _ in 0..<45 {
      if try await js("return !!(" + expr + ")") == "true" { return }
      try await Task.sleep(nanoseconds: 40_000_000)
    }
    try await check(expr)
  }
  func verify(_ v: WKWebView) async throws {
    try await Task.sleep(nanoseconds: 370_000_000)
    print(try await js("return [document.title,reportErrors]"))
    try await check(
      "!reportErrors.length && document.querySelectorAll('#markers button').length===5 && document.querySelectorAll('#trialBody tr').length===8 && document.querySelectorAll('#repoBody article').length===8"
    )
    try await check(
      "current.id==='09.4' && $('clickMs').textContent==='318 ms' && $('finishMs').textContent==='429 ms' && ($('play').textContent.includes('回放') || $('play').textContent.includes('语音'))"
    )
    _ = try await js(
      "if(audio){const ac=new OfflineAudioContext(1,100,16000);decode(ac).then(v=>window.decoded=v.duration).catch(e=>reportErrors.push(String(e)))}return true"
    )
    _ = try await js("$('tail').click();$('play').click();return true")
    try await check("!isPlaying && pausedAt!==null && $('play').textContent.includes('继续')")
    _ = try await js("$('play').click();return true")
    try await check("isPlaying && pausedAt===null && !includeAudio && sourceNode===null")
    _ = try await js("$('play').click();return true")
    _ = try await js(
      "document.querySelectorAll('#compare button')[1].click();document.querySelectorAll('#markers button')[4].click();return true"
    )
    try await check(
      "current.id==='10.4' && $('clickMs').textContent==='671 ms' && $('finishMs').textContent==='781 ms' && $('taskHeading').textContent.includes('首项详情')"
    )
    try await check("document.querySelectorAll('#markers .active').length===1")
    _ = try await js("$('scrub').value=0;$('scrub').oninput({target:$('scrub')});return true")
    try await check("$('stage').textContent==='正在说话'&&$('pointer').style.visibility==='hidden'")
    _ = try await js("config('09.4');return true")
    for width in [1440, 1024, 842, 768, 430, 390, 350, 320] {
      v.frame = NSRect(x: 0, y: 0, width: width, height: 1180)
      try await Task.sleep(nanoseconds: 130_000_000)
      try await check(
        "document.documentElement.scrollWidth<=document.documentElement.clientWidth+1")
    }
    v.frame = NSRect(x: 0, y: 0, width: 1200, height: 1260)
    _ = try await js(
      "document.querySelectorAll('#distribution option').forEach(o=>distribution(o.value));distribution('predict');for(const k in experiments){experiment(k);if($('ab').innerText.includes('undefined'))throw Error(k)};experiment('lead');return true"
    )
    try await check("$('ab').innerText.includes('61/71')")
    _ = try await js("scrollTo(0,$('results').offsetTop-12);return true")
    _ = try await js(
      "$('status').value='premature';trials();document.querySelector('#trialBody button').click();return true"
    )
    try await check(
      "document.querySelectorAll('#trialBody tr').length===4 && !!document.querySelector('td.expanded') && $('trialBody').textContent.includes('提前误触')"
    )
    _ = try await js(
      "$('category').value='';$('repoQuery').value='Anil-matcha';repoList();return true")
    try await check("$('repoBody').textContent.includes('Anil-matcha/open-skydive')")
    _ = try await js("$('repoQuery').value='';repoList(105);return true")
    try await check("document.querySelectorAll('#repoBody article').length===5")
    _ = try await js(
      "$('category').value='read';repoList();scrollTo(0,$('models').offsetTop-15);return true")
    try await check(
      "!reportErrors.length && data.repos.length===845 && data.rows.length===141 && data.pairs.length===12"
    )
    _ = try await js(
      """
      if(audio){
        const ctx=new OfflineAudioContext(1,80000,16000)
        context={resume:()=>Promise.resolve(),decodeAudioData:b=>ctx.decodeAudioData(b),createBufferSource:()=>ctx.createBufferSource(),destination:ctx.destination}
        $('play').click()
      }
      return true
      """)
    try await eventually("!audio || (sourceNode!==null && isPlaying && includeAudio)")
    _ = try await js(
      """
      if(audio){
        sourceNode.context.startRendering().then(buf=>window.peak=buf.getChannelData(0).reduce((a,b)=>Math.max(a,Math.abs(b)),0)).catch(e=>reportErrors.push(String(e)))
      }
      return true
      """)
    try await eventually("!audio || window.peak>.01")
    print(try await js("return audio?[window.decoded,window.peak,reportErrors]:['no audio']"))
    try await check(
      "!audio||(!reportErrors.length && window.peak>.01 && Math.abs(window.decoded-current.audio_ms/1000)<.01)"
    )
    _ = try await js("stop();return true")
    try await check("!isPlaying && sourceNode===null")
    _ = try await js(
      """
      if(audio){
        context={resume:()=>Promise.reject(Error('test failed audio session'))}
        $('play').click()
      }
      return true
      """)
    try await eventually(
      "!audio || (isPlaying && !sourceNode && $('description').textContent.includes('无声'))")
    _ = try await js(
      """
      if(audio){
        stop()
        context={resume:()=>new Promise(resolve=>window.unlock=resolve),createBufferSource:()=>{reportErrors.push('late source');throw Error()}}
        $('play').click()
        $('play').click()
        window.unlock()
      }
      return true
      """)
    try await Task.sleep(nanoseconds: 60_000_000)
    try await check("!reportErrors.length && !isPlaying && sourceNode===null")
    print("PASS offline renderer")
  }
}

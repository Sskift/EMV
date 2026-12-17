import AppKit
import VoiceCore

/// Local, opt-in inventory check. No window list, document titles, screenshots,
/// secrets, app launches or desktop actions. Print only aggregate counts.
/// Coverage concerns name resolution, not whether an application can be driven.
@main private enum AppCoverage {
  private struct Candidate {
    let name: String
    let id: String
    let url: URL
  }
  private struct Stats {
    var total = 0
    var parsed = 0
    var matched = 0
    var conflict = 0
    var running = 0
    var passed = [String: Int]()
    var cases = 0
    var times = [Double]()
    mutating func evaluate(_ target: Candidate) async {
      total += 1
      // Everything with a document title or a potential side effect is
      // classified locally only. No planning or dispatch, even on success.
      let name = target.name
      let doc = "Example Document"
      let variants: [(String, String, RequestIntent)] = [
        ("switch", "切换到\(name)", .window(.activate, app: name)),
        ("list", "列出\(name)的窗口", .window(.list, app: name)),
        ("minimize", "最小化\(name)的窗口", .window(.minimize, app: name)),
        ("restore", "恢复\(name)窗口", .window(.restore, app: name)),
        ("zoom", "最大化\(name)的窗口", .window(.zoom, app: name)),
        ("fullscreen", "全屏显示\(name)的窗口", .window(.fullscreen, app: name)),
        ("next", "切换到\(name)的下一个窗口", .window(.next, app: name)),
        ("previous", "切换到\(name)的上一个窗口", .window(.previous, app: name)),
        ("focus", "切换到\(name)的「\(doc)」窗口", .window(.focus, app: name, title: doc)),
        ("named", "在\(name)里点击示例", .desktop("点击示例", app: name)),
        ("pause", "在\(name)里，点击示例", .desktop("点击示例", app: name)),
        ("dictate", "在\(name)的窗口中，输入测试", .desktop("输入测试", app: name)),
        ("numbers", "在\(name)里显示编号", .desktop("显示编号", app: name)),
        ("scroll", "在\(name)中，向下滚动", .desktop("向下滚动", app: name)),
        ("select", "在\(name)的「\(doc)」窗口里全选", .desktop("全选", app: name, title: doc)),
        ("close", "关闭\(name)的「\(doc)」窗口", .window(.close, app: name, title: doc)),
        ("closeAll", "现在把我的 \(name) 窗口都关掉。", .window(.closeAll, app: name)),
        ("question", "如何关闭\(name)的所有窗口？", .answer),
        ("reject", "不要关闭\(name)的所有窗口", .stop),
      ]
      cases += variants.count
      for (test, text, expected) in variants {
        let result = RequestRouter.classify(text)
        passed[test, default: 0] += result == expected ? 1 : 0
        if test == "reject" || test == "question" {
          switch result {
          case .window, .desktop: fatalError("Unsafe classification of a question or refusal")
          default: break
          }
        }
      }
      let start = Latency.now()
      guard case .window(.activate, let spoken?, nil) = RequestRouter.classify("打开\(target.name)")
      else { return }
      parsed += 1
      // Only the read-only .activate plan is prepared. Never execute it.
      guard
        let plan = try? await WindowActions.prepare(
          .activate, app: spoken, frontPID: nil)
      else { return }
      guard plan.owner.bundle == target.id,
        plan.owner.url?.resolvingSymlinksInPath().standardizedFileURL.path == target.url.path
      else {
        conflict += 1
        return
      }
      times.append(Latency.now() - start)
      matched += 1
      if plan.owner.pid != nil { running += 1 }
    }

    func printSummary(_ label: String) {
      let sorted = times.sorted()
      let middle = sorted.count / 2
      let median =
        sorted.isEmpty
        ? 0 : (sorted[(sorted.count - 1) / 2] + sorted[middle]) / 2
      let p95 = sorted.isEmpty ? 0 : sorted[Int(ceil(0.95 * Double(sorted.count))) - 1]
      print(
        label, "scanned", total, "activate_parsed", parsed, "exact_bundle_and_path", matched,
        "already_running", running, "conflict", conflict, "resolution_median_ms",
        String(format: "%.2f", median),
        "resolution_p95_ms", String(format: "%.2f", p95))
      print(
        "Local classification only", passed.values.reduce(0, +), "/", cases,
        passed.keys.sorted().map { "\($0)=\(passed[$0] ?? 0)" }.joined(separator: " "))
    }
  }

  private static func candidates() -> [Candidate] {
    let files = FileManager.default
    let roots =
      files.urls(
        for: .applicationDirectory, in: [.localDomainMask, .systemDomainMask, .userDomainMask])
      + [URL(fileURLWithPath: "/System/Library/CoreServices/Applications")]
    var byPath = [String: Candidate]()
    for root in roots {
      guard
        let entries = files.enumerator(
          at: root, includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles, .skipsPackageDescendants])
      else { continue }
      for case let path as URL in entries {
        if entries.level >= 3 { entries.skipDescendants() }
        guard path.pathExtension.lowercased() == "app" else { continue }
        let url = path.resolvingSymlinksInPath().standardizedFileURL
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
          let bundle = Bundle(url: url), let id = bundle.bundleIdentifier,
          WindowOwner.canTarget(id),
          let info = bundle.infoDictionary, info["CFBundlePackageType"] as? String == "APPL",
          (info["LSUIElement"] as? NSNumber)?.boolValue != true,
          (info["LSBackgroundOnly"] as? NSNumber)?.boolValue != true,
          let executable = bundle.executableURL, files.isExecutableFile(atPath: executable.path)
        else { continue }
        let label = files.displayName(atPath: url.path)
        let name = label.lowercased().hasSuffix(".app") ? String(label.dropLast(4)) : label
        guard !name.isEmpty else { continue }
        byPath[url.path] = Candidate(name: name, id: id, url: url)
      }
    }
    return byPath.values.sorted(by: { $0.url.path < $1.url.path })
  }

  static func main() async {
    guard CommandLine.arguments.count == 2, CommandLine.arguments[1] == "--local-app-metadata"
    else {
      print("Opt in with --local-app-metadata to check local application names. No launches.")
      exit(2)
    }
    var all = Stats()
    for candidate in candidates() { await all.evaluate(candidate) }
    all.printSummary("Installed regular application bundles")
    var current = Stats()
    let active = WindowOwner.running()
    for app in active {
      guard let id = app.bundle, let url = app.url else { continue }
      await current.evaluate(
        Candidate(name: app.name, id: id, url: url.resolvingSymlinksInPath().standardizedFileURL))
    }
    current.printSummary("Running regular applications")
    print("Running entries without bundle or path", active.count - current.total)
  }
}

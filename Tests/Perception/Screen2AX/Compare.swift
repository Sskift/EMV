import ApplicationServices
import Foundation
import ImageIO
import VoiceCore

/// Public annotations only. 'value' is deliberately unavailable to the reader.
private struct Node: Decodable {
  let name, description, role, position, size: String?
  let children: [Node]

  static func pair(_ text: String?) -> (Double, Double)? {
    guard let values = text?.split(separator: ";"), values.count == 2,
      let a = Double(values[0]), let b = Double(values[1]), a.isFinite, b.isFinite
    else { return nil }
    return (a, b)
  }

  func targets(_ frame: CGRect, expanded: Bool = false) -> [Target] {
    // The root position is global, descendants are already relative to the
    // window origin. Only accept a common, uniform 1x or 2x coordinate scale.
    guard let (w, h) = Self.pair(size),
      let scale = [1.0, 2.0].first(where: {
        abs(w * $0 - frame.width) <= 2 && abs(h * $0 - frame.height) <= 2
      })
    else { return [] }
    var items = [Target]()
    var queue = [self]
    var i = 0
    while i < queue.count && i < 750 && items.count < 160 {
      let n = queue[i]
      i += 1
      guard let role = n.role, role != "AXSecureTextField", role != "AXCloseButton" else {
        continue
      }
      if queue.count < 950 { queue.append(contentsOf: n.children.prefix(950 - queue.count)) }
      // Optional point-suggestion experiment only. No value or private field is read.
      let visual =
        expanded
        && [
          "AXImage", "AXSlider", "AXColorWell", "AXIncrementor", "AXStaticText",
        ].contains(role)
      guard Desktop.roles.contains(role) || visual, let (x, y) = Self.pair(n.position),
        let (width, height) = Self.pair(n.size), width > 1, height > 1
      else { continue }
      let rect = CGRect(x: x * scale, y: y * scale, width: width * scale, height: height * scale)
      let label =
        [n.name, n.description].compactMap({
          $0?.trimmingCharacters(in: .whitespacesAndNewlines)
        }).first(where: { !$0.isEmpty }) ?? ""
      guard frame.contains(CGPoint(x: rect.midX, y: rect.midY)),
        !label.isEmpty || expanded,
        !OCRWords.sensitive(label)
      else { continue }
      items.append(Target(items.count + 1, label, role, rect))
    }
    return items
  }
}

extension Candidate {
  fileprivate init(_ target: Target, inside frame: CGRect) {
    rect = target.frame
    ordinal = target.id
    tokens = Terms.split(target.name)
    let box = CGRect(
      x: rect.minX / frame.width, y: 1 - rect.maxY / frame.height,
      width: rect.width / frame.width, height: rect.height / frame.height)
    line = OCRWords.Line(text: target.name, confidence: 1, box: box)
  }
}

extension Resolver {
  fileprivate init(_ items: [Target], in frame: CGRect) {
    targets = items
    self.frame = frame
    candidates = items.map { Candidate($0, inside: frame) }
    allLines = candidates.map(\.line)
  }
}

/// Metadata for coverage diagnostics only, never passed to select().
private struct TreeRead: Encodable {
  let observation: Observation
  let controls: [[Double]]
}

@main enum Compare {
  static func main() throws {
    guard CommandLine.arguments.count == 2 else { throw Problem("Expected paired samples") }
    let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let queries = try JSONDecoder().decode(
      [Query].self, from: Data(contentsOf: root.appendingPathComponent("queries.json")))
    let images = Set(queries.map(\.image)).sorted()
    guard !images.isEmpty, images == Array(0..<images.count), images.count <= 564,
      queries.count <= 1978
    else { throw Problem("Unexpected pair count") }
    for i in images {
      try autoreleasepool {
        let started = now()
        let file = root.appendingPathComponent("\(i).jpg")
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, options)
        else { throw Problem("Invalid task image") }
        let decode = now() - started
        let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let data = try Data(contentsOf: root.appendingPathComponent("\(i).json"))
        let start = now()
        let tree = try JSONDecoder().decode(Node.self, from: data)
        #if EXPORT_GEOMETRY
          try exportGeometry(i, items: tree.targets(frame, expanded: true))
        #elseif EXPORT_LABELS
          let items = tree.targets(frame)
          try exportLabels(i, image: image, controls: items)
        #else
          let items = tree.targets(frame)
          let resolver = Resolver(items, in: frame)
          let elapsed = now() - start
          let answers = queries.indices.filter { queries[$0].image == i }.map {
            resolver.select(queries[$0].text, task: $0)
          }
          let ax = Observation(
            image: i, mode: "tree", width: image.width, height: image.height, decodeNS: decode,
            visionNS: elapsed, failed: false, centers: items.map { Point($0.frame) },
            answers: answers
          )
          func emit(_ o: Observation, controls: [[Double]] = []) throws {
            let raw = try JSONEncoder().encode(TreeRead(observation: o, controls: controls))
            FileHandle.standardOutput.write(raw + Data([10]))
          }
          try emit(
            ax,
            controls: items.map { [$0.frame.minX, $0.frame.minY, $0.frame.maxX, $0.frame.maxY] })
          let modes: [Pass] = i.isMultiple(of: 2) ? [.mac, .englishFast] : [.englishFast, .mac]
          for mode in modes {
            try emit(process(image, index: i, tasks: queries, mode: mode, decode: decode))
          }
        #endif
      }
    }
  }
}

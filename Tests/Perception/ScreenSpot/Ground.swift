import CoreGraphics
import Foundation
import ImageIO
import Vision
import VoiceCore

/// Uses only the task string and raster, never the source, class or box.
struct Query: Decodable {
  let image: Int
  let text: String
}
struct Point: Encodable {
  let x: Double
  let y: Double
  init(_ rect: CGRect) {
    x = rect.midX
    y = rect.midY
  }
}
struct Answer: Encodable {
  let task: Int
  let strict: Point?
  let literal: Point?
  let words: Point?
  let ranked: Point?
  let matchNS: UInt64
}
struct Observation: Encodable {
  let image: Int
  let mode: String
  let width: Int
  let height: Int
  let decodeNS: UInt64
  let visionNS: UInt64
  let failed: Bool
  let centers: [Point]
  let answers: [Answer]
}
enum Pass: String, CaseIterable {
  case mac, englishFast
}
func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

struct Candidate {
  let line: OCRWords.Line
  let rect: CGRect
  let tokens: [String]
  let ordinal: Int
  init?(_ observation: VNRecognizedTextObservation, _ frame: CGRect, _ index: Int) {
    guard let best = observation.topCandidates(1).first, best.confidence >= 0.5,
      !OCRWords.sensitive(best.string)
    else { return nil }
    let record = OCRWords.Line(
      text: best.string, confidence: best.confidence, box: observation.boundingBox)
    guard let box = try? OCRWords.select(best.string, lines: [record], frame: frame) else {
      return nil
    }
    line = record
    rect = box
    tokens = Terms.split(best.string)
    ordinal = index
  }
}

enum Terms {
  static let filler: Set<String> = [
    "a", "an", "at", "by", "of", "to", "the", "in", "on", "into", "as", "for", "is", "this", "that",
    "your", "my",
    "please", "me", "click", "tap", "hit", "press", "choose", "select", "open", "show", "go",
    "switch", "find",
    "change", "make", "set", "use", "navigate", "access", "button", "item", "icon", "option", "tab",
    "link", "menu", "text", "box", "window", "panel", "page", "bar", "screen", "field",
  ]
  static func split(_ value: String) -> [String] {
    value.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
      .split { !$0.isLetter && !$0.isNumber }.map(String.init)
  }
  static func stripped(_ text: String) -> [String] {
    var words = split(text)
    while let first = words.first, filler.contains(first) { words.removeFirst() }
    while let last = words.last, filler.contains(last) { words.removeLast() }
    return words
  }
}

/// Only a candidate generator for an offline point-in-box task. There are no
/// permissions, real windows, mouse events, activations or command execution.
struct Resolver {
  let candidates: [Candidate]
  let allLines: [OCRWords.Line]
  let targets: [Target]
  let frame: CGRect

  init(_ observations: [VNRecognizedTextObservation], frame: CGRect) {
    self.frame = frame
    // Retain low-confidence matches for the production ambiguity check.
    allLines = observations.compactMap { line in
      guard let top = line.topCandidates(1).first else { return nil }
      return OCRWords.Line(text: top.string, confidence: top.confidence, box: line.boundingBox)
    }
    candidates = observations.enumerated().compactMap { Candidate($1, frame, $0 + 1) }
    targets = candidates.map { Target($0.ordinal, $0.line.text, "AXStaticText", $0.rect) }
  }

  func strict(_ text: String) -> Point? {
    do {
      let action = try Router.route(text, in: targets) ?? EnglishCommand.route(text, in: targets)
      guard let id = action?.id, let target = targets.first(where: { $0.id == id }),
        let rect = try? OCRWords.select(target.name, lines: allLines, frame: frame)
      else { return nil }
      return Point(rect)
    } catch { return nil }
  }

  func select(_ text: String, task: Int) -> Answer {
    let start = now()
    let direct = strict(text)
    let query = Terms.stripped(text)
    let literal =
      (try? OCRWords.select(query.joined(separator: " "), lines: allLines, frame: frame)).map(
        Point.init)
    let matching = candidates.filter { !$0.tokens.isEmpty && $0.tokens == query }
    let words = matching.count == 1 ? Point(matching[0].rect) : nil
    // Compare with an intentionally less conservative suggestion heuristic.
    // Equal scores on distinct lines must abstain. No spatial or icon priors.
    let key = Set(query.filter { !Terms.filler.contains($0) })
    var best = 0.0
    var choice: Point?
    if !key.isEmpty {
      for item in candidates {
        let tokens = Set(item.tokens.filter { !Terms.filler.contains($0) })
        let shared = tokens.intersection(key).count
        if shared == 0 { continue }
        let score = Double(2 * shared) / Double(tokens.count + key.count)
        if score > best {
          best = score
          choice = Point(item.rect)
        } else if best == score {
          choice = nil
        }
      }
    }
    let ranked = literal ?? words ?? choice
    return Answer(
      task: task, strict: direct, literal: literal, words: words, ranked: ranked,
      matchNS: now() - start)
  }
}

func recognize(_ image: CGImage, mode: Pass) -> (Resolver, Bool) {
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = mode == .mac ? .accurate : .fast
  request.recognitionLanguages = mode == .mac ? ["zh-Hans", "zh-Hant", "en-US"] : ["en-US"]
  request.usesLanguageCorrection = false
  request.minimumTextHeight = max(0.001, 8 / Float(image.height))
  var failed = false
  do {
    try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
  } catch { failed = true }
  let frame = CGRect(x: 0, y: 0, width: image.width, height: image.height)
  let resolver = Resolver(failed ? [] : (request.results ?? []), frame: frame)
  return (resolver, failed)
}

func process(_ image: CGImage, index: Int, tasks: [Query], mode: Pass, decode: UInt64)
  -> Observation
{
  let start = now()
  let (resolver, failed) = recognize(image, mode: mode)
  let elapsed = now() - start
  let answers = tasks.indices.filter { tasks[$0].image == index }.map {
    resolver.select(tasks[$0].text, task: $0)
  }
  return Observation(
    image: index, mode: mode.rawValue, width: image.width, height: image.height,
    decodeNS: decode, visionNS: elapsed, failed: failed,
    centers: resolver.candidates.map { Point($0.rect) }, answers: answers)
}

#if !SCREEN2AX
  @main enum Ground {
    static func main() throws {
      guard CommandLine.arguments.count == 2 else { throw Problem("Expected prepared directory") }
      let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
      let queries = try JSONDecoder().decode(
        [Query].self,
        from: Data(contentsOf: root.appendingPathComponent("queries.json")))
      let images = Set(queries.map(\.image)).sorted()
      guard images == Array(0..<231), queries.count == 334 else {
        throw Problem("Unrecognized task group")
      }
      for i in images {
        try autoreleasepool {
          let started = now()
          let file = root.appendingPathComponent("\(i).png")
          let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
          guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, options),
            image.width <= 12000, image.height <= 12000
          else { throw Problem("Invalid image") }
          let decode = now() - started
          let modes: [Pass] = i.isMultiple(of: 2) ? [.mac, .englishFast] : [.englishFast, .mac]
          for mode in modes {
            let result = process(image, index: i, tasks: queries, mode: mode, decode: decode)
            let raw = try JSONEncoder().encode(result)
            FileHandle.standardOutput.write(raw + Data([10]))
          }
        }
      }
    }
  }
#endif

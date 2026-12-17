// Private, local intermediate for the semantic selector. Exports candidate names
// and positions on public Screen2AX inputs only. Never read a user's desktop.
import CoreGraphics
import Foundation
import VoiceCore

private struct Entry: Encodable {
  let text: String
  let role: String
  let x: Double
  let y: Double
  let w, h: Double

  init(_ target: Target) {
    text = target.name
    role = target.role
    x = target.center.x
    y = target.center.y
    w = target.frame.width
    h = target.frame.height
  }
}

private struct Page: Encodable {
  let image, width, height: Int
  let tree, mac, englishFast: [Entry]
}

func exportLabels(_ index: Int, image: CGImage, controls: [Target]) throws {
  func read(_ mode: Pass) throws -> [Entry] {
    let (resolver, failed) = recognize(image, mode: mode)
    guard !failed else { throw Problem("Vision could not read frame") }
    return resolver.targets.map(Entry.init)
  }
  let page = try Page(
    image: index, width: image.width, height: image.height, tree: controls.map(Entry.init),
    mac: read(.mac), englishFast: read(.englishFast))
  FileHandle.standardOutput.write(try JSONEncoder().encode(page) + Data([10]))
}

private struct Geometry: Encodable {
  let image: Int
  let nodes: [Entry]
}

func exportGeometry(_ index: Int, items: [Target]) throws {
  let all = Geometry(image: index, nodes: items.map(Entry.init))
  FileHandle.standardOutput.write(try JSONEncoder().encode(all) + Data([10]))
}

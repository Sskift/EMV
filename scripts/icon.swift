import AppKit

let folder = URL(fileURLWithPath: "dist/EMV.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let pixels = size * scale
    let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let s = CGFloat(pixels) / 100
    NSGraphicsContext.current?.cgContext.scaleBy(x: s, y: s)
    let box = NSBezierPath(
      roundedRect: .init(x: 6, y: 6, width: 88, height: 88), xRadius: 21, yRadius: 21)
    let dark = NSColor(srgbRed: 0.04, green: 0.07, blue: 0.10, alpha: 1)
    let mint = NSColor(srgbRed: 0.38, green: 0.96, blue: 0.81, alpha: 1)
    NSGradient(starting: NSColor(srgbRed: 0.12, green: 0.23, blue: 0.25, alpha: 1), ending: dark)?
      .draw(in: box, angle: -70)
    mint.withAlphaComponent(0.3).setStroke()
    box.lineWidth = 1
    box.stroke()
    mint.setFill()
    for (i, h) in [16, 36, 55, 28, 42, 16].enumerated() {
      NSBezierPath(
        roundedRect: .init(x: 22 + 10 * i, y: 50 - h / 2, width: 6, height: h), xRadius: 3,
        yRadius: 3
      ).fill()
    }
    let p = NSBezierPath()
    p.move(to: .init(x: 54, y: 48))
    for pt in [
      CGPoint(x: 60, y: 14), CGPoint(x: 67, y: 24), CGPoint(x: 75, y: 12), CGPoint(x: 82, y: 17),
      CGPoint(x: 73, y: 29), CGPoint(x: 86, y: 32),
    ] { p.line(to: pt) }
    p.close()
    p.lineJoinStyle = .round
    dark.setStroke()
    p.lineWidth = 6
    p.stroke()
    NSColor.white.setFill()
    p.fill()
    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}

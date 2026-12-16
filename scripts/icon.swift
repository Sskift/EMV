import AppKit

let folder = URL(fileURLWithPath: "dist/EMV.iconset")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

// Match the actual overlay pointer and the dark-mode interface accent. The
// slightly neutral graphite plate belongs with both light and dark app windows.
let mint = NSColor(srgbRed: 0.35, green: 0.84, blue: 0.70, alpha: 1)
let ink = NSColor(srgbRed: 0.035, green: 0.070, blue: 0.065, alpha: 1)
let plateRect = CGRect(x: 6, y: 6, width: 88, height: 88)
let colorSpace = CGColorSpaceCreateDeviceRGB()

func platePath(inset: CGFloat = 0) -> NSBezierPath {
  NSBezierPath(
    roundedRect: plateRect.insetBy(dx: inset, dy: inset),
    xRadius: 22 - inset, yRadius: 22 - inset)
}

func drawPlate(in context: CGContext, compact: Bool) {
  context.saveGState()
  platePath().addClip()

  let body = CGGradient(
    colorsSpace: colorSpace,
    colors: [
      NSColor(srgbRed: 0.125, green: 0.170, blue: 0.174, alpha: 1).cgColor,
      NSColor(srgbRed: 0.052, green: 0.074, blue: 0.079, alpha: 1).cgColor,
    ] as CFArray,
    locations: [0, 1])!
  context.drawLinearGradient(
    body, start: CGPoint(x: 50, y: 94), end: CGPoint(x: 50, y: 6), options: [])

  // A restrained pool of color gives the waveform a home without adding a
  // glossy effect or small-size texture.
  let glow = CGGradient(
    colorsSpace: colorSpace,
    colors: [
      mint.withAlphaComponent(compact ? 0.075 : 0.105).cgColor,
      mint.withAlphaComponent(0).cgColor,
    ] as CFArray,
    locations: [0, 1])!
  context.drawRadialGradient(
    glow, startCenter: CGPoint(x: 34, y: 65), startRadius: 0,
    endCenter: CGPoint(x: 34, y: 65), endRadius: 57, options: [])
  context.restoreGState()

  let rim = platePath(inset: 0.45)
  mint.withAlphaComponent(compact ? 0.28 : 0.22).setStroke()
  rim.lineWidth = compact ? 0.85 : 0.65
  rim.stroke()
}

func drawWaveform(tiny: Bool, compact: Bool) {
  // Optical simplification is based on logical icon size, not backing scale:
  // 16 pt gets three open bars, 32 pt four, and larger icons the full voice signature.
  let bars: [(x: CGFloat, height: CGFloat)]
  let width: CGFloat
  if tiny {
    bars = [(22, 22), (33, 42), (44, 58)]
    width = 7.2
  } else if compact {
    bars = [(20.5, 20), (30.5, 38), (40.5, 56), (50.5, 32)]
    width = 6.8
  } else {
    bars = [(21, 22), (30.5, 40), (40, 58), (49.5, 33), (59, 45), (68.5, 20)]
    width = 6.2
  }

  mint.setFill()
  for bar in bars {
    NSBezierPath(
      roundedRect: CGRect(
        x: bar.x, y: 51.5 - bar.height / 2, width: width, height: bar.height),
      xRadius: width / 2, yRadius: width / 2
    ).fill()
  }
}

func pointerPath(origin: CGPoint, scale: CGFloat) -> NSBezierPath {
  // The same seven-point silhouette and orientation as CursorView. Keeping the
  // distinctive stepped tail matters more at small sizes than decorative detail.
  let path = NSBezierPath()
  path.move(to: origin)
  for point in [
    CGPoint(x: 4, y: -24), CGPoint(x: 11, y: -15), CGPoint(x: 18, y: -25),
    CGPoint(x: 23, y: -21), CGPoint(x: 15, y: -11), CGPoint(x: 26, y: -8),
  ] {
    path.line(to: CGPoint(x: origin.x + point.x * scale, y: origin.y + point.y * scale))
  }
  path.close()
  path.lineJoinStyle = .round
  path.lineCapStyle = .round
  return path
}

func drawPointer(in context: CGContext, tiny: Bool, compact: Bool) {
  let pointer = pointerPath(
    origin: compact ? CGPoint(x: 51.5, y: 52.5) : CGPoint(x: 55, y: 52),
    scale: compact ? 1.32 : 1.23)

  context.saveGState()
  if !compact {
    context.setShadow(
      offset: CGSize(width: 0, height: -1.2), blur: 1.8,
      color: NSColor.black.withAlphaComponent(0.34).cgColor)
  }

  // CursorView uses a light outer keyline and a dark inner one. At 16 pt the
  // outer line is intentionally omitted so those two strokes do not become mud.
  if !tiny {
    NSColor.white.withAlphaComponent(compact ? 0.78 : 0.88).setStroke()
    pointer.lineWidth = compact ? 4.8 : 5.5
    pointer.stroke()
  }
  context.setShadow(offset: .zero, blur: 0, color: nil)
  ink.setStroke()
  pointer.lineWidth = tiny ? 3.3 : (compact ? 3.0 : 3.2)
  pointer.stroke()
  mint.setFill()
  pointer.fill()
  context.restoreGState()
}

for size in [16, 32, 128, 256, 512] {
  for scale in 1...2 {
    let pixels = size * scale
    guard let bitmap = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0),
      let graphicsContext = NSGraphicsContext(bitmapImageRep: bitmap)
    else { fatalError("Could not create icon bitmap") }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = graphicsContext
    let context = graphicsContext.cgContext
    let unit = CGFloat(pixels) / 100
    context.scaleBy(x: unit, y: unit)
    context.setAllowsAntialiasing(true)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    let tiny = size == 16
    let compact = size <= 32
    drawPlate(in: context, compact: compact)
    drawWaveform(tiny: tiny, compact: compact)
    drawPointer(in: context, tiny: tiny, compact: compact)
    NSGraphicsContext.restoreGraphicsState()

    let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap.representation(using: .png, properties: [:])!.write(
      to: folder.appendingPathComponent(name))
  }
}

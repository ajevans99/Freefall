#!/usr/bin/env swift
// Draws Freefall's app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift            # renders and rebuilds Resources/AppIcon.icns
//   swift scripts/make-icon.swift --preview  # also keeps the 1024 master in build/AppIcon-1024.png
//
// The icon is a classic macOS pointer, glossy white with a navy outline, dropping through a
// blue-violet sky with vertical speed streaks. The sky is a generated image,
// Resources/IconSource/sky.png (1024×1024, no pointer). This script draws the pointer, streaks,
// rounded-square mask, shadow, sheen and edge over it in CoreGraphics, then builds the icns the
// same way you would by hand:
//
//   for s in 16 32 128 256 512; do
//     sips -z $s $s AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}.png
//     sips -z $((s*2)) $((s*2)) AppIcon-1024.png --out AppIcon.iconset/icon_${s}x${s}@2x.png
//   done
//   iconutil -c icns AppIcon.iconset -o Resources/AppIcon.icns
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let skyURL = root.appendingPathComponent("Resources/IconSource/sky.png")
let output = root.appendingPathComponent("Resources/AppIcon.icns")

guard let sky = NSImage(contentsOf: skyURL)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
else { fatalError("Can't read \(skyURL.path)") }

let size = 1024.0, body = 824.0, inset = (size - body) / 2
let space = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> CGColor {
  CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])!
}
let navy = rgb(18, 16, 72)

/// The macOS icon shape: a superellipse with exponent 5.
func squircle(_ rect: CGRect, exponent n: Double = 5) -> CGPath {
  let path = CGMutablePath(), a = rect.width / 2, b = rect.height / 2
  for i in 0...720 {
    let t = Double(i) / 720 * 2 * .pi, c = cos(t), s = sin(t)
    let point = CGPoint(
      x: rect.midX + a * copysign(pow(abs(c), 2 / n), c),
      y: rect.midY + b * copysign(pow(abs(s), 2 / n), s))
    i == 0 ? path.move(to: point) : path.addLine(to: point)
  }
  path.closeSubpath()
  return path
}

// The classic pointer in y-down units, tip at the origin.
let pointer: [CGPoint] = [
  (0, 0), (0, 17.6), (4.25, 13.7), (7.15, 20.45), (10.15, 19.2), (7.3, 12.6), (12.75, 12.6),
].map { CGPoint(x: $0.0, y: $0.1) }
let centroid = CGPoint(
  x: pointer.map(\.x).reduce(0, +) / Double(pointer.count),
  y: pointer.map(\.y).reduce(0, +) / Double(pointer.count))

// Where the pointer sits (y-down pixels), its tilt and size, and the streaks trailing above it.
let center = CGPoint(x: 528, y: 600)
let tilt = -10.0 * .pi / 180
let scale = 19.5
let fall = CGVector(dx: 0, dy: -1)  // From the pointer back along its path, i.e. up.
let streaks: [(offset: Double, length: Double, width: Double)] = [
  (-110, 175, 17), (-28, 235, 23), (58, 190, 18),
]

func place(_ p: CGPoint) -> CGPoint {
  let x = (p.x - centroid.x) * scale, y = (p.y - centroid.y) * scale
  return CGPoint(
    x: center.x + x * cos(tilt) - y * sin(tilt), y: center.y + x * sin(tilt) + y * cos(tilt))
}
let pointerPath = CGMutablePath()
pointerPath.addLines(between: pointer.map(place))
pointerPath.closeSubpath()

func render() -> CGImage {
  let ctx = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  ctx.interpolationQuality = .high
  let tile = squircle(CGRect(x: inset, y: inset, width: body, height: body))

  // Tile shadow, then the sky clipped to the tile.
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
  ctx.addPath(tile)
  ctx.setFillColor(rgb(40, 40, 160))
  ctx.fillPath()
  ctx.restoreGState()
  ctx.saveGState()
  ctx.addPath(tile)
  ctx.clip()
  ctx.draw(sky, in: CGRect(x: inset - 40, y: inset - 40, width: body + 80, height: body + 80))

  // The pointer and streaks are drawn in y-down space.
  ctx.translateBy(x: 0, y: size)
  ctx.scaleBy(x: 1, y: -1)

  let glow = CGGradient(
    colorsSpace: space, colors: [rgb(190, 205, 255, 0.55), rgb(190, 205, 255, 0)] as CFArray,
    locations: [0, 1])!
  ctx.drawRadialGradient(
    glow, startCenter: center, startRadius: 0, endCenter: center, endRadius: 330, options: [])

  // Tapered streaks with a round cap, each starting a little clear of the outlined pointer.
  let d = fall, n = CGVector(dx: -d.dy, dy: d.dx)
  let outlined = pointerPath.copy(
    strokingWithWidth: 17, lineCap: .round, lineJoin: .round, miterLimit: 10)
  let streakGradient = CGGradient(
    colorsSpace: space,
    colors: [rgb(255, 255, 255, 0.95), rgb(220, 230, 255, 0.45), rgb(220, 230, 255, 0)] as CFArray,
    locations: [0, 0.45, 1])!
  for streak in streaks {
    func point(_ t: Double) -> CGPoint {
      CGPoint(
        x: center.x + n.dx * streak.offset + d.dx * t, y: center.y + n.dy * streak.offset + d.dy * t)
    }
    var lastCovered = -1.0
    for t in stride(from: 0.0, through: 600, by: 2) {
      let p = point(t)
      if pointerPath.contains(p) || outlined.contains(p) { lastCovered = t }
    }
    let base = point((lastCovered < 0 ? 140 : lastCovered) + 34)
    let end = CGPoint(x: base.x + d.dx * streak.length, y: base.y + d.dy * streak.length)
    let half = streak.width / 2
    let path = CGMutablePath()
    path.move(to: CGPoint(x: base.x + n.dx * half, y: base.y + n.dy * half))
    path.addArc(
      center: base, radius: half, startAngle: atan2(n.dy, n.dx), endAngle: atan2(-n.dy, -n.dx),
      clockwise: false)
    path.addLine(to: end)
    path.closeSubpath()
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    ctx.drawLinearGradient(streakGradient, start: base, end: end, options: [.drawsBeforeStartLocation])
    ctx.restoreGState()
  }

  // Pointer: drop shadow, navy outline, glossy fill with an inner shade, then a crisp outline.
  let outline = 17.0
  let outlineShape = pointerPath.copy(
    strokingWithWidth: outline, lineCap: .round, lineJoin: .round, miterLimit: 10)
  ctx.saveGState()
  ctx.setShadow(offset: CGSize(width: 10, height: -18), blur: 34, color: rgb(10, 8, 60, 0.55))
  ctx.addPath(pointerPath)
  ctx.addPath(outlineShape)
  ctx.setFillColor(navy)
  ctx.fillPath(using: .winding)
  ctx.restoreGState()
  ctx.addPath(pointerPath)
  ctx.addPath(outlineShape)
  ctx.setFillColor(navy)
  ctx.fillPath(using: .winding)

  ctx.saveGState()
  ctx.addPath(pointerPath)
  ctx.clip()
  let box = pointerPath.boundingBoxOfPath
  let fill = CGGradient(
    colorsSpace: space, colors: [rgb(255, 255, 255), rgb(244, 246, 255), rgb(214, 222, 250)] as CFArray,
    locations: [0, 0.55, 1])!
  ctx.drawLinearGradient(
    fill, start: CGPoint(x: box.minX, y: box.minY), end: CGPoint(x: box.maxX, y: box.maxY), options: [])
  ctx.setShadow(offset: CGSize(width: -6, height: 10), blur: 22, color: rgb(80, 90, 170, 0.45))
  let ring = CGMutablePath()
  ring.addRect(box.insetBy(dx: -200, dy: -200))
  ring.addPath(pointerPath)
  ctx.addPath(ring)
  ctx.setFillColor(navy)
  ctx.fillPath(using: .evenOdd)
  ctx.restoreGState()
  ctx.addPath(pointerPath)
  ctx.setStrokeColor(navy)
  ctx.setLineWidth(outline)
  ctx.setLineJoin(.round)
  ctx.strokePath()
  ctx.restoreGState()

  // Sheen across the top of the tile and a hairline edge, back in y-up space.
  ctx.saveGState()
  ctx.addPath(tile)
  ctx.clip()
  let sheen = CGGradient(
    colorsSpace: space, colors: [CGColor(gray: 1, alpha: 0.14), CGColor(gray: 1, alpha: 0)] as CFArray,
    locations: [0, 1])!
  ctx.drawLinearGradient(
    sheen, start: CGPoint(x: size / 2, y: inset + body), end: CGPoint(x: size / 2, y: inset + body * 0.6),
    options: [])
  ctx.restoreGState()
  ctx.addPath(tile)
  ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
  ctx.setLineWidth(2)
  ctx.strokePath()

  return ctx.makeImage()!
}

func run(_ tool: String, _ arguments: [String]) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: tool)
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    fatalError("\(tool) \(arguments.joined(separator: " ")) failed")
  }
}

let fileManager = FileManager.default
let work = fileManager.temporaryDirectory.appendingPathComponent("freefall-icon-\(UUID().uuidString)")
let master = work.appendingPathComponent("AppIcon-1024.png")
let iconset = work.appendingPathComponent("AppIcon.iconset")
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? fileManager.removeItem(at: work) }

try NSBitmapImageRep(cgImage: render()).representation(using: .png, properties: [:])!.write(to: master)
for points in [16, 32, 128, 256, 512] {
  for (scale, suffix) in [(1, ""), (2, "@2x")] {
    let pixels = String(points * scale)
    let name = "icon_\(points)x\(points)\(suffix).png"
    try run("/usr/bin/sips", ["-z", pixels, pixels, master.path, "--out", iconset.appendingPathComponent(name).path])
  }
}
try run("/usr/bin/iconutil", ["-c", "icns", iconset.path, "-o", output.path])

if CommandLine.arguments.contains("--preview") {
  let preview = root.appendingPathComponent("build/AppIcon-1024.png")
  try fileManager.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
  try? fileManager.removeItem(at: preview)
  try fileManager.copyItem(at: master, to: preview)
  print("Wrote \(preview.path)")
}
print("Wrote \(output.path)")

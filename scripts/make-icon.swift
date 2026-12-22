#!/usr/bin/env swift
// Draws Freefall's app icon and writes Resources/AppIcon.icns.
//
//   swift scripts/make-icon.swift
//
// The icon is drawn in code so it can be changed without design tools: a blue-violet tile with a
// white pointer diving down through motion streaks.
import AppKit
import CoreGraphics
import Foundation

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let output = root.appendingPathComponent("Resources/AppIcon.icns")

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
  CGColor(
    srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
    blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The classic pointer, tip at the origin, pointing up and to the left, 1 unit ≈ 1/20 of its height.
func pointerPath() -> CGPath {
  let path = CGMutablePath()
  path.move(to: CGPoint(x: 0, y: 0))
  path.addLine(to: CGPoint(x: 0, y: 17.2))
  path.addLine(to: CGPoint(x: 4.2, y: 13.4))
  path.addLine(to: CGPoint(x: 7.1, y: 20.0))
  path.addLine(to: CGPoint(x: 9.9, y: 18.8))
  path.addLine(to: CGPoint(x: 7.0, y: 12.3))
  path.addLine(to: CGPoint(x: 12.6, y: 12.3))
  path.closeSubpath()
  return path
}

func drawIcon(size: Int) -> CGImage {
  let s = CGFloat(size)
  let context = CGContext(
    data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  // Work in a 1024 grid with the origin at the top left.
  context.scaleBy(x: s / 1024, y: s / 1024)
  context.translateBy(x: 0, y: 1024)
  context.scaleBy(x: 1, y: -1)

  // macOS icon grid: an 824 pt tile centered on the canvas, slightly above center for the shadow.
  let tile = CGRect(x: 100, y: 92, width: 824, height: 824)
  let tilePath = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

  context.saveGState()
  context.setShadow(offset: CGSize(width: 0, height: 18), blur: 36, color: color(0x000000, 0.35))
  context.addPath(tilePath)
  context.setFillColor(color(0x2B2A8C))
  context.fillPath()
  context.restoreGState()

  context.saveGState()
  context.addPath(tilePath)
  context.clip()
  let background = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: [color(0x7C8CFF), color(0x4B3FD6), color(0x1E1660)] as CFArray,
    locations: [0, 0.5, 1])!
  context.drawLinearGradient(
    background, start: CGPoint(x: 200, y: 92), end: CGPoint(x: 824, y: 916), options: [])
  // A soft glow where the pointer lands.
  let glow = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: [color(0xA9F0FF, 0.55), color(0xA9F0FF, 0)] as CFArray, locations: [0, 1])!
  context.drawRadialGradient(
    glow, startCenter: CGPoint(x: 600, y: 760), startRadius: 0, endCenter: CGPoint(x: 600, y: 760),
    endRadius: 360, options: [])
  // Top sheen.
  let sheen = CGGradient(
    colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
    colors: [color(0xFFFFFF, 0.22), color(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
  context.drawLinearGradient(
    sheen, start: CGPoint(x: 512, y: 92), end: CGPoint(x: 512, y: 420), options: [])

  // Motion streaks trailing up and to the left of the pointer.
  context.setLineCap(.round)
  let streaks: [(CGPoint, CGPoint, CGFloat, CGFloat)] = [
    (CGPoint(x: 236, y: 200), CGPoint(x: 372, y: 394), 34, 0.55),
    (CGPoint(x: 352, y: 178), CGPoint(x: 444, y: 309), 26, 0.38),
    (CGPoint(x: 178, y: 330), CGPoint(x: 268, y: 458), 22, 0.30),
  ]
  for (from, to, width, alpha) in streaks {
    context.setLineWidth(width)
    context.setStrokeColor(color(0xFFFFFF, alpha))
    context.move(to: from)
    context.addLine(to: to)
    context.strokePath()
  }
  context.restoreGState()

  // The pointer, turned so it dives down and to the right.
  context.saveGState()
  context.translateBy(x: 612, y: 808)
  context.rotate(by: .pi * 0.94)
  context.scaleBy(x: 22, y: 22)
  // Centre the pointer's body on the tip-relative origin so the rotation looks balanced.
  context.translateBy(x: -1.5, y: -1.5)
  context.setShadow(offset: CGSize(width: 0, height: -0.5), blur: 1.2, color: color(0x0B0830, 0.45))
  context.addPath(pointerPath())
  context.setFillColor(color(0xFFFFFF))
  context.fillPath()
  context.restoreGState()

  context.saveGState()
  context.translateBy(x: 612, y: 808)
  context.rotate(by: .pi * 0.94)
  context.scaleBy(x: 22, y: 22)
  context.translateBy(x: -1.5, y: -1.5)
  context.addPath(pointerPath())
  context.setLineJoin(.round)
  context.setLineWidth(0.8)
  context.setStrokeColor(color(0x1E1660))
  context.strokePath()
  context.restoreGState()

  return context.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) throws {
  let rep = NSBitmapImageRep(cgImage: image)
  guard let data = rep.representation(using: .png, properties: [:]) else {
    throw CocoaError(.fileWriteUnknown)
  }
  try data.write(to: url)
}

let fileManager = FileManager.default
let work = fileManager.temporaryDirectory.appendingPathComponent("freefall-icon-\(getpid())")
let iconset = work.appendingPathComponent("AppIcon.iconset")
try? fileManager.removeItem(at: work)
try fileManager.createDirectory(at: iconset, withIntermediateDirectories: true)

for points in [16, 32, 128, 256, 512] {
  try writePNG(drawIcon(size: points), to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
  try writePNG(
    drawIcon(size: points * 2), to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
if CommandLine.arguments.contains("--preview") {
  try writePNG(drawIcon(size: 1024), to: root.appendingPathComponent("build/AppIcon-preview.png"))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? fileManager.removeItem(at: work)
guard iconutil.terminationStatus == 0 else {
  FileHandle.standardError.write(Data("iconutil failed\n".utf8))
  exit(1)
}
print("Wrote \(output.path)")

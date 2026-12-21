import CommandLanguage
import SwiftUI

extension OverlayColor {
  var swiftUIColor: Color {
    switch self {
    case .accent: return .accentColor
    case .red: return .red
    case .orange: return .orange
    case .yellow: return .yellow
    case .green: return .green
    case .cyan: return .cyan
    case .blue: return .blue
    case .purple: return .purple
    case .pink: return .pink
    case .white: return .white
    case .black: return .black
    case .gray: return .gray
    }
  }
}

/// Draws an `OverlayModel` over the whole display. Picture coordinates are scaled to the view's size.
struct OverlayView: View {
  let controller: OverlayController

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: controller.model.isEmpty)) { timeline in
      Canvas { context, size in
        draw(controller.model, picture: controller.picture, now: timeline.date, in: &context, size: size)
      }
    }
    .allowsHitTesting(false)
    .ignoresSafeArea()
  }

  private func draw(
    _ model: OverlayModel, picture: PictureSize, now: Date, in context: inout GraphicsContext,
    size: CGSize
  ) {
    guard picture.width > 0, picture.height > 0 else { return }
    let sx = size.width / picture.width
    let sy = size.height / picture.height
    func point(_ p: PicturePoint) -> CGPoint { CGPoint(x: p.x * sx, y: p.y * sy) }
    func opacity(createdAt: Date) -> Double {
      let remaining = model.lifetime - now.timeIntervalSince(createdAt)
      return min(1, max(0, remaining / 2))
    }

    for mark in model.marks {
      let rect = CGRect(
        x: mark.rect.x * sx, y: mark.rect.y * sy, width: mark.rect.width * sx, height: mark.rect.height * sy)
      let color = mark.color.swiftUIColor
      let fade = opacity(createdAt: mark.createdAt)
      context.fill(Path(roundedRect: rect, cornerRadius: 6), with: .color(color.opacity(0.28 * fade)))
      context.stroke(
        Path(roundedRect: rect, cornerRadius: 6), with: .color(color.opacity(0.9 * fade)), lineWidth: 2)
    }

    for stroke in model.strokes where stroke.points.count > 1 {
      var path = Path()
      path.addLines(stroke.points.map(point))
      context.stroke(
        path, with: .color(stroke.color.swiftUIColor.opacity(opacity(createdAt: stroke.createdAt))),
        style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
    }

    for label in model.labels {
      let fade = opacity(createdAt: label.createdAt)
      let origin = point(label.at)
      let color = label.color.swiftUIColor
      context.fill(
        Path(ellipseIn: CGRect(x: origin.x - 4, y: origin.y - 4, width: 8, height: 8)),
        with: .color(color.opacity(fade)))
      drawPill(
        Text(label.text).font(.system(size: 15, weight: .semibold)),
        at: CGPoint(x: origin.x + 10, y: origin.y - 10), tint: color, fade: fade, in: &context)
    }

    if let confirm = model.confirm {
      let progress = confirm.progress(at: now)
      let anchor: CGPoint
      if let target = confirm.target {
        anchor = CGPoint(x: min(point(target).x + 18, size.width - 280), y: max(point(target).y - 54, 12))
      } else {
        anchor = CGPoint(x: size.width / 2 - 140, y: size.height - 120)
      }
      if let target = confirm.target {
        let center = point(target)
        var ring = Path()
        ring.addArc(
          center: center, radius: 16, startAngle: .degrees(-90),
          endAngle: .degrees(-90 + 360 * (1 - progress)), clockwise: false)
        context.stroke(ring, with: .color(.orange), style: StrokeStyle(lineWidth: 4, lineCap: .round))
      }
      let remaining = max(0, Double(confirm.milliseconds) / 1000 * (1 - progress))
      var title = AttributedString("\(confirm.label)  ")
      title.font = .system(size: 15, weight: .bold)
      var countdown = AttributedString(String(format: "%.1fs", remaining))
      countdown.font = .system(size: 15, weight: .bold).monospacedDigit()
      var hint = AttributedString("\nTab to go now · Esc to cancel")
      hint.font = .system(size: 11, weight: .regular)
      drawPill(Text(title + countdown + hint), at: anchor, tint: .orange, fade: 1, in: &context)
    }
  }

  private func drawPill(
    _ text: Text, at origin: CGPoint, tint: Color, fade: Double, in context: inout GraphicsContext
  ) {
    let resolved = context.resolve(text.foregroundStyle(.white))
    let measured = resolved.measure(in: CGSize(width: 480, height: 200))
    let rect = CGRect(
      x: origin.x, y: origin.y, width: measured.width + 20, height: measured.height + 12)
    let shape = Path(roundedRect: rect, cornerRadius: 10)
    context.fill(shape, with: .color(.black.opacity(0.78 * fade)))
    context.stroke(shape, with: .color(tint.opacity(fade)), lineWidth: 2)
    context.opacity = fade
    context.draw(resolved, at: CGPoint(x: rect.minX + 10, y: rect.minY + 6), anchor: .topLeading)
    context.opacity = 1
  }
}

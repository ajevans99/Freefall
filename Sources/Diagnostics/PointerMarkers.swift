import CommandLanguage
import Engine

/// Where a pointer command acted on the screenshot, numbered in the order the commands ran.
public struct PointerMarker: Hashable, Sendable {
  public enum Kind: Hashable, Sendable {
    case move
    case click(button: MouseButton, count: Int)
    case drag(from: PicturePoint)
    case scroll
  }

  /// 1-based, in command order.
  public var number: Int
  public var command: CommandID?
  public var point: PicturePoint
  public var kind: Kind
  /// The command acted where the pointer already was, so the position is inferred from earlier
  /// commands rather than written in this one.
  public var inferred: Bool

  public init(number: Int, command: CommandID?, point: PicturePoint, kind: Kind, inferred: Bool = false) {
    self.number = number
    self.command = command
    self.point = point
    self.kind = kind
    self.inferred = inferred
  }
}

public enum PointerMarkers {
  /// Markers for `commands` in order, starting with the pointer at `start` (if known). Returns
  /// where the pointer ended up, to carry into the next turn. Ink and keyboard commands have none.
  public static func markers(
    for commands: [(id: CommandID?, command: Command)], startingAt start: PicturePoint?
  ) -> (markers: [PointerMarker], end: PicturePoint?) {
    var position = start
    var markers: [PointerMarker] = []

    func add(_ point: PicturePoint, _ kind: PointerMarker.Kind, _ id: CommandID?, inferred: Bool = false) {
      markers.append(
        PointerMarker(number: markers.count + 1, command: id, point: point, kind: kind, inferred: inferred))
    }

    func visit(_ command: Command, _ id: CommandID?) {
      switch command {
      case .move(.absolute(let point)):
        position = point
        add(point, .move, id)
      case .move(.relative(let dx, let dy)):
        guard let current = position else { return }
        let point = PicturePoint(x: current.x + dx, y: current.y + dy)
        position = point
        add(point, .move, id)
      case .click(let click):
        guard let point = click.at ?? position else { return }
        position = point
        add(point, .click(button: click.button, count: click.count), id, inferred: click.at == nil)
      case .drag(let drag):
        guard let from = drag.from ?? position else {
          position = drag.to
          return
        }
        position = drag.to
        add(drag.to, .drag(from: from), id)
      case .scroll(let scroll):
        guard let point = scroll.at ?? position else { return }
        position = point
        add(point, .scroll, id, inferred: scroll.at == nil)
      case .confirm(let confirm):
        visit(confirm.action, id)
      case .type, .key, .hold, .release, .wait, .cancelConfirm, .label, .pen, .mark, .clear, .zoom, .done:
        break
      }
    }

    for (id, command) in commands { visit(command, id) }
    return (markers, position)
  }
}

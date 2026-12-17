/// One instruction in Freefall's command language. See `docs/COMMAND_LANGUAGE.md`.
public indirect enum Command: Hashable, Sendable, Codable {
  // Pointer
  case move(Move)
  case click(Click)
  case drag(Drag)
  case scroll(Scroll)

  // Keyboard
  case type(String)
  case key(KeyChord)
  case hold(HoldTarget)
  case release(HoldTarget)

  // Timing
  case wait(milliseconds: Int)

  // Safety: pause with a visible countdown before a consequential action.
  case confirm(Confirm)
  case cancelConfirm

  // Overlay
  case label(Label)
  case pen(Pen)
  case mark(Mark)
  case clear

  // Perception
  case zoom(PictureRect)

  // Control
  case done(message: String?)
}

extension Command {
  public enum Move: Hashable, Sendable, Codable {
    case absolute(PicturePoint)
    case relative(dx: Double, dy: Double)
  }

  public struct Click: Hashable, Sendable, Codable {
    public var button: MouseButton
    public var count: Int
    public var at: PicturePoint?

    public init(button: MouseButton = .left, count: Int = 1, at: PicturePoint? = nil) {
      self.button = button
      self.count = count
      self.at = at
    }
  }

  public struct Drag: Hashable, Sendable, Codable {
    public var from: PicturePoint?
    public var to: PicturePoint

    public init(from: PicturePoint? = nil, to: PicturePoint) {
      self.from = from
      self.to = to
    }
  }

  /// Wheel movement in lines. Positive `dy` scrolls down, positive `dx` scrolls right.
  public struct Scroll: Hashable, Sendable, Codable {
    public var dx: Double
    public var dy: Double
    public var at: PicturePoint?

    public init(dx: Double = 0, dy: Double, at: PicturePoint? = nil) {
      self.dx = dx
      self.dy = dy
      self.at = at
    }
  }

  public enum HoldTarget: Hashable, Sendable, Codable {
    case key(KeyChord)
    case mouse(MouseButton)
  }

  public struct Confirm: Hashable, Sendable, Codable {
    public var label: String
    public var milliseconds: Int
    public var action: Command

    public init(label: String, milliseconds: Int, action: Command) {
      self.label = label
      self.milliseconds = milliseconds
      self.action = action
    }
  }

  public struct Label: Hashable, Sendable, Codable {
    public var at: PicturePoint
    public var text: String
    public var color: OverlayColor

    public init(at: PicturePoint, text: String, color: OverlayColor = .accent) {
      self.at = at
      self.text = text
      self.color = color
    }
  }

  public struct Pen: Hashable, Sendable, Codable {
    public var points: [PicturePoint]
    public var color: OverlayColor

    public init(points: [PicturePoint], color: OverlayColor = .accent) {
      self.points = points
      self.color = color
    }
  }

  public struct Mark: Hashable, Sendable, Codable {
    public var rect: PictureRect
    public var color: OverlayColor

    public init(rect: PictureRect, color: OverlayColor = .accent) {
      self.rect = rect
      self.color = color
    }
  }
}

extension Command {
  /// Whether this command posts synthetic input events (as opposed to overlay/perception/control).
  public var isInputAction: Bool {
    switch self {
    case .move, .click, .drag, .scroll, .type, .key, .hold, .release:
      return true
    case .wait, .confirm, .cancelConfirm, .label, .pen, .mark, .clear, .zoom, .done:
      return false
    }
  }

  /// Where on screen this command acts, when it has a fixed target. Used to place confirm countdowns.
  public var targetPoint: PicturePoint? {
    switch self {
    case .move(.absolute(let point)): return point
    case .click(let click): return click.at
    case .drag(let drag): return drag.to
    case .scroll(let scroll): return scroll.at
    default: return nil
    }
  }
}

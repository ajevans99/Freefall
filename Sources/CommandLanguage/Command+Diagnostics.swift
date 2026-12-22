extension Command {
  /// The command's name, such as `click` or `key`, for logs and traces.
  public var kind: String {
    switch self {
    case .move: "move"
    case .click: "click"
    case .drag: "drag"
    case .scroll: "scroll"
    case .type: "type"
    case .key: "key"
    case .hold: "hold"
    case .release: "release"
    case .wait: "wait"
    case .confirm: "confirm"
    case .cancelConfirm: "cancel_confirm"
    case .label: "label"
    case .pen: "pen"
    case .mark: "mark"
    case .clear: "clear"
    case .zoom: "zoom"
    case .done: "done"
    }
  }

  /// `line` with typed text replaced by its length, so it can go in the system log.
  public var redactedLine: String {
    switch self {
    case .type(let text):
      return "type \"…\" (\(text.count) characters)"
    case .confirm(let confirm) where confirm.action.containsTypedText:
      return "confirm \(Command.quoted(confirm.label)) \(confirm.milliseconds) : \(confirm.action.redactedLine)"
    default:
      return line
    }
  }

  private var containsTypedText: Bool {
    switch self {
    case .type: true
    case .confirm(let confirm): confirm.action.containsTypedText
    default: false
    }
  }
}

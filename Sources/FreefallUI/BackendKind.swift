import Foundation

public enum BackendKind: String, CaseIterable, Identifiable, Hashable, Sendable {
  case demo

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .demo: return "Scripted demo"
    }
  }

  public var detail: String {
    switch self {
    case .demo:
      return "A built-in script that draws on the overlay and moves the pointer. No model, nothing leaves this Mac."
    }
  }

  public var sendsScreenshotsOffDevice: Bool {
    switch self {
    case .demo: return false
    }
  }
}

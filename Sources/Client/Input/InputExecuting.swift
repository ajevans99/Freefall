import CommandLanguage

/// Performs input commands against the real (or a fake) system.
public protocol InputExecuting: Sendable {
  /// Runs one input command to completion. Throws if it cannot be performed, or if the task is cancelled.
  func perform(_ command: Command, geometry: ScreenGeometry) async throws
  /// Lets go of every button and key that is currently held.
  func releaseAll() async
}

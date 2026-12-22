import Client
import Dependencies
import Foundation
import Observation

/// The steps of first-run setup, in order.
public enum SetupStep: Int, Hashable, CaseIterable, Sendable {
  case welcome
  case screenRecording
  case accessibility
  case inputMonitoring
  case microphone
  case model
  case ready

  public var permission: PermissionKind? {
    switch self {
    case .screenRecording: return .screenRecording
    case .accessibility: return .accessibility
    case .inputMonitoring: return .inputMonitoring
    case .microphone: return .microphone
    case .welcome, .model, .ready: return nil
    }
  }

  /// The microphone is only for voice, so its step can be skipped.
  public var isOptional: Bool {
    self == .microphone
  }

  /// The next step, passing over permissions that are already granted.
  public func next(_ permissions: Permissions) -> SetupStep {
    var step = self
    while let following = SetupStep(rawValue: step.rawValue + 1) {
      step = following
      if let permission = step.permission, permissions.isGranted(permission) { continue }
      return step
    }
    return .ready
  }

  /// The previous step, passing over permissions that are already granted.
  public func previous(_ permissions: Permissions) -> SetupStep {
    var step = self
    while let preceding = SetupStep(rawValue: step.rawValue - 1) {
      step = preceding
      if let permission = step.permission, permissions.isGranted(permission) { continue }
      return step
    }
    return .welcome
  }
}

/// First-run setup: one permission at a time, then a model. Moves on by itself a moment after the
/// permission on screen is granted.
@MainActor
@Observable
public final class SetupModel {
  public private(set) var step = SetupStep.welcome
  public private(set) var permissions: Permissions

  @ObservationIgnored @Dependency(\.continuousClock) private var clock
  @ObservationIgnored private var advance: Task<Void, Never>?

  public init(permissions: Permissions) {
    self.permissions = permissions
  }

  /// The permission on screen is granted.
  public var isStepGranted: Bool {
    step.permission.map(permissions.isGranted) ?? false
  }

  /// Starts over: at the welcome the first time, at the first missing permission after that.
  public func start(firstRun: Bool) {
    cancelAdvance()
    step = firstRun ? .welcome : SetupStep.welcome.next(permissions)
  }

  public func permissionsChanged(_ new: Permissions) {
    let wasGranted = isStepGranted
    permissions = new
    guard !wasGranted, isStepGranted else { return }
    let granted = step
    advance = Task { [weak self, clock] in
      try? await clock.sleep(for: .seconds(1))
      guard !Task.isCancelled, let self, self.step == granted else { return }
      self.step = granted.next(self.permissions)
    }
  }

  public func continueButtonTapped() {
    cancelAdvance()
    step = step.next(permissions)
  }

  public func backButtonTapped() {
    cancelAdvance()
    step = step.previous(permissions)
  }

  private func cancelAdvance() {
    advance?.cancel()
    advance = nil
  }
}

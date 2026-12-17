import Backends
import Client
import Dependencies
import Engine
import Foundation

public struct RuntimeSetup: Sendable {
  public var backend: BackendKind
  public var dryRun: Bool
  public var overlay: OverlayController

  public init(backend: BackendKind, dryRun: Bool, overlay: OverlayController) {
    self.backend = backend
    self.dryRun = dryRun
    self.overlay = overlay
  }
}

public struct RuntimeFactory: Sendable {
  public var make: @MainActor @Sendable (RuntimeSetup) throws -> ClientRuntime

  public init(make: @escaping @MainActor @Sendable (RuntimeSetup) throws -> ClientRuntime) {
    self.make = make
  }
}

struct UnimplementedRuntimeFactory: Error {}

extension RuntimeFactory: DependencyKey {
  public static var liveValue: RuntimeFactory {
    RuntimeFactory { setup in
      makeLiveRuntime(setup)
    }
  }

  public static var testValue: RuntimeFactory {
    RuntimeFactory { _ in throw UnimplementedRuntimeFactory() }
  }
}

@MainActor
private func makeLiveRuntime(_ setup: RuntimeSetup) -> ClientRuntime {
  let backend: any ModelBackend
  switch setup.backend {
  case .demo:
    backend = ScriptedBackend.demo()
  }

  let engine = withDependencies {
    $0.modelBackend = backend
  } operation: {
    Engine()
  }

  let executor: any InputExecuting
  let makeMonitor: ClientRuntime.MonitorFactory?
  if setup.dryRun {
    executor = DryRunExecutor(overlay: setup.overlay)
    makeMonitor = nil
  } else {
    executor = SystemInputExecutor()
    makeMonitor = { handler in
      let monitor = InputMonitor(handler: handler)
      try monitor.start()
      return monitor
    }
  }

  return ClientRuntime(
    engine: engine,
    screen: ScreenCaptureClient(),
    executor: executor,
    overlay: setup.overlay,
    makeMonitor: makeMonitor)
}

extension DependencyValues {
  public var runtimeFactory: RuntimeFactory {
    get { self[RuntimeFactory.self] }
    set { self[RuntimeFactory.self] = newValue }
  }
}

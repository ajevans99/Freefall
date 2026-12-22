import Backends
import Client
import Dependencies
import Diagnostics
import Engine
import Foundation

public struct RuntimeSetup: Sendable {
  public var backend: BackendKind
  public var provider: OpenAICompatibleConfiguration?
  public var dryRun: Bool
  public var overlay: OverlayController
  /// Records what goes to and comes back from the model, when the session is being recorded.
  public var recorder: SessionRecorder?

  public init(
    backend: BackendKind,
    provider: OpenAICompatibleConfiguration? = nil,
    dryRun: Bool,
    overlay: OverlayController,
    recorder: SessionRecorder? = nil
  ) {
    self.backend = backend
    self.provider = provider
    self.dryRun = dryRun
    self.overlay = overlay
    self.recorder = recorder
  }
}

public struct RuntimeFactory: Sendable {
  public var make: @MainActor @Sendable (RuntimeSetup) throws -> ClientRuntime

  public init(make: @escaping @MainActor @Sendable (RuntimeSetup) throws -> ClientRuntime) {
    self.make = make
  }
}

struct UnimplementedRuntimeFactory: Error {}

struct MissingProviderConfiguration: Error, LocalizedError {
  var errorDescription: String? { "The model provider is not set up. Open Settings to finish it." }
}

extension RuntimeFactory: DependencyKey {
  public static var liveValue: RuntimeFactory {
    RuntimeFactory { setup in
      try makeLiveRuntime(setup)
    }
  }

  public static var testValue: RuntimeFactory {
    RuntimeFactory { _ in throw UnimplementedRuntimeFactory() }
  }
}

@MainActor
private func makeLiveRuntime(_ setup: RuntimeSetup) throws -> ClientRuntime {
  var backend: any ModelBackend
  var configuration = EngineConfiguration()
  switch setup.backend {
  case .demo:
    backend = ScriptedBackend.demo()
  case .openAICompatible:
    guard let provider = setup.provider else { throw MissingProviderConfiguration() }
    backend = OpenAICompatibleBackend(configuration: provider)
    configuration.modelOptions.maxOutputTokens = outputTokenBudget(for: provider)
  }
  if let recorder = setup.recorder {
    backend = RecordingBackend(wrapping: backend, recorder: recorder)
  }

  let engine = withDependencies {
    $0.modelBackend = backend
  } operation: {
    Engine(configuration: configuration)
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

/// Reasoning tokens count against the reply limit, so a model that thinks before it answers needs
/// more room than the bare command. Hosted models such as OpenAI's reason by default when no effort
/// is set; local ones usually don't, and keep the tighter cap that stops a looping reply sooner.
func outputTokenBudget(for provider: OpenAICompatibleConfiguration) -> Int {
  let reasons =
    provider.reasoningEffort.map { $0 != "none" && $0 != "minimal" } ?? provider.isRemote
  return reasons ? 4096 : EngineConfiguration().modelOptions.maxOutputTokens
}

extension DependencyValues {
  public var runtimeFactory: RuntimeFactory {
    get { self[RuntimeFactory.self] }
    set { self[RuntimeFactory.self] = newValue }
  }
}

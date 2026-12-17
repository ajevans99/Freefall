import Foundation

public struct EngineConfiguration: Sendable {
  /// Model calls allowed per task (per user message) before the engine stops itself.
  public var maxStepsPerTask: Int
  /// How long the screen must stay unchanged after the last command before the next model call.
  public var settleQuiet: Duration
  /// Longest the engine waits for the screen to settle (or a zoom crop to arrive).
  public var settleMax: Duration
  public var frameSelection: FrameSelector.Policy
  public var compaction: Transcript.CompactionPolicy
  public var modelOptions: ModelOptions

  public init(
    maxStepsPerTask: Int = 40,
    settleQuiet: Duration = .milliseconds(350),
    settleMax: Duration = .seconds(4),
    frameSelection: FrameSelector.Policy = FrameSelector.Policy(),
    compaction: Transcript.CompactionPolicy = Transcript.CompactionPolicy(),
    modelOptions: ModelOptions = ModelOptions()
  ) {
    self.maxStepsPerTask = maxStepsPerTask
    self.settleQuiet = settleQuiet
    self.settleMax = settleMax
    self.frameSelection = frameSelection
    self.compaction = compaction
    self.modelOptions = modelOptions
  }
}

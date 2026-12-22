import Backends
import Foundation

/// What Freefall keeps and sends about its own sessions.
public struct DiagnosticsSettings: Hashable, Sendable, Codable {
  public static let defaultTracingEndpoint = "http://localhost:4318"

  /// Write each session to `~/Library/Logs/Freefall/Sessions` (the newest 20 are kept).
  public var recordsSessions: Bool
  /// Include the screenshots sent to the model in recordings.
  public var keepsScreenshots: Bool
  /// Send timings and counts (never content) to an OpenTelemetry collector over OTLP/HTTP.
  public var tracingEnabled: Bool
  /// The collector's base URL; traces go to `<endpoint>/v1/traces`.
  public var tracingEndpoint: String

  public init(
    recordsSessions: Bool = true,
    keepsScreenshots: Bool = true,
    tracingEnabled: Bool = false,
    tracingEndpoint: String = DiagnosticsSettings.defaultTracingEndpoint
  ) {
    self.recordsSessions = recordsSessions
    self.keepsScreenshots = keepsScreenshots
    self.tracingEnabled = tracingEnabled
    self.tracingEndpoint = tracingEndpoint
  }

  /// Every field is optional on disk, so settings saved by another version still load.
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let defaults = DiagnosticsSettings()
    recordsSessions = (try? container.decodeIfPresent(Bool.self, forKey: .recordsSessions)) ?? defaults.recordsSessions
    keepsScreenshots = (try? container.decodeIfPresent(Bool.self, forKey: .keepsScreenshots)) ?? defaults.keepsScreenshots
    tracingEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .tracingEnabled)) ?? defaults.tracingEnabled
    tracingEndpoint =
      (try? container.decodeIfPresent(String.self, forKey: .tracingEndpoint)) ?? defaults.tracingEndpoint
  }

  /// Where traces go, or why they can't: plain `http` only to this Mac or the local network.
  public var tracesURL: Result<URL, EndpointProblem> {
    let text = tracingEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let base = URL(string: text), let scheme = base.scheme?.lowercased(), scheme == "http" || scheme == "https",
      let host = base.host(percentEncoded: false), !host.isEmpty
    else { return .failure(.invalid) }
    guard scheme == "https" || OpenAICompatibleConfiguration.isPrivateNetworkHost(host) else {
      return .failure(.insecure(host: host))
    }
    var url = base
    if !url.path().hasSuffix("/v1/traces") { url = url.appending(path: "v1/traces") }
    return .success(url)
  }

  public enum EndpointProblem: Error, Hashable, Sendable, CustomStringConvertible {
    case invalid
    case insecure(host: String)

    public var description: String {
      switch self {
      case .invalid: "Enter a collector address such as http://localhost:4318."
      case .insecure(let host): "Use https to send traces to \(host). Plain http is only for this Mac or your network."
      }
    }
  }
}

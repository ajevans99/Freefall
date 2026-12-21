import Engine
import Foundation
import Network
import Synchronization
import Testing

@testable import Backends

/// A real HTTP/1.1 server on the loopback interface that answers every request with a chunked
/// `text/event-stream`, one event at a time with a pause between them.
final class LoopbackSSEServer: Sendable {
  struct Captured: Sendable {
    var headers: [String: String]
    var body: Data
  }

  private struct State {
    var captured: [Captured] = []
    var finishedAt: Date?
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "LoopbackSSEServer")
  private let state = Mutex(State())
  private let events: [String]
  private let interval: TimeInterval

  let port: UInt16

  var baseURL: URL { URL(string: "http://127.0.0.1:\(port)/v1")! }
  var captured: [Captured] { state.withLock { $0.captured } }
  var finishedAt: Date? { state.withLock { $0.finishedAt } }

  static func start(events: [String], interval: TimeInterval) async throws -> LoopbackSSEServer {
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    let listener = try NWListener(using: parameters, on: .any)
    let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
      let resumed = Mutex(false)
      listener.stateUpdateHandler = { state in
        let shouldResume = resumed.withLock { done -> Bool in
          if done { return false }
          switch state {
          case .ready, .failed: done = true; return true
          default: return false
          }
        }
        guard shouldResume else { return }
        switch state {
        case .ready:
          continuation.resume(returning: listener.port?.rawValue ?? 0)
        case .failed(let error):
          continuation.resume(throwing: error)
        default:
          break
        }
      }
      listener.newConnectionHandler = { _ in }
      listener.start(queue: DispatchQueue(label: "LoopbackSSEServer.start"))
    }
    return LoopbackSSEServer(listener: listener, port: port, events: events, interval: interval)
  }

  private init(listener: NWListener, port: UInt16, events: [String], interval: TimeInterval) {
    self.listener = listener
    self.port = port
    self.events = events
    self.interval = interval
    listener.newConnectionHandler = { [self] connection in
      connection.start(queue: queue)
      receive(on: connection, buffer: Data())
    }
  }

  func stop() {
    listener.cancel()
  }

  private func receive(on connection: NWConnection, buffer: Data) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) {
      [self] data, _, isComplete, error in
      var buffer = buffer
      if let data { buffer.append(data) }
      if let request = Self.parse(buffer) {
        state.withLock { $0.captured.append(request) }
        respond(on: connection)
      } else if isComplete || error != nil {
        connection.cancel()
      } else {
        receive(on: connection, buffer: buffer)
      }
    }
  }

  private static func parse(_ buffer: Data) -> Captured? {
    let separator = Data("\r\n\r\n".utf8)
    guard let end = buffer.range(of: separator) else { return nil }
    let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
    var headers: [String: String] = [:]
    for line in head.components(separatedBy: "\r\n").dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      headers[line[..<colon].lowercased()] = line[line.index(after: colon)...]
        .trimmingCharacters(in: .whitespaces)
    }
    let length = Int(headers["content-length"] ?? "0") ?? 0
    let body = buffer[end.upperBound...]
    guard body.count >= length else { return nil }
    return Captured(headers: headers, body: Data(body.prefix(length)))
  }

  private func respond(on connection: NWConnection) {
    let head =
      "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
    connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    for (index, event) in events.enumerated() {
      let payload = Data(event.utf8)
      let chunk = Data(String(payload.count, radix: 16).utf8) + Data("\r\n".utf8) + payload + Data("\r\n".utf8)
      queue.asyncAfter(deadline: .now() + interval * Double(index + 1)) {
        connection.send(content: chunk, completion: .contentProcessed { _ in })
      }
    }
    queue.asyncAfter(deadline: .now() + interval * Double(events.count + 1)) { [self] in
      connection.send(
        content: Data("0\r\n\r\n".utf8),
        completion: .contentProcessed { [self] _ in
          state.withLock { $0.finishedAt = Date() }
          connection.cancel()
        })
    }
  }
}

@Suite(.timeLimit(.minutes(1))) struct LoopbackServerTests {
  @Test func textStreamsOverARealSocketBeforeTheServerHasFinished() async throws {
    let events = ["move 1 1\n", "click\n", "done\n"].map {
      "data: {\"choices\":[{\"delta\":{\"content\":\"\($0.replacingOccurrences(of: "\n", with: "\\n"))\"}}]}\n\n"
    } + ["data: [DONE]\n\n"]
    let server = try await LoopbackSSEServer.start(events: events, interval: 0.25)
    defer { server.stop() }

    let backend = OpenAICompatibleBackend(
      configuration: OpenAICompatibleConfiguration(
        name: "Loopback", baseURL: server.baseURL, model: "vision-1", apiKey: "sk-local"))
    var arrivals: [(text: String, at: Date)] = []
    for try await chunk in backend.respond(to: OpenAICompatibleBackendTests.request(
      frame: .solid(id: FrameID(1), width: 64, height: 36, blue: 255)))
    {
      if case .text(let text) = chunk { arrivals.append((text, Date())) }
    }

    #expect(arrivals.map(\.text) == ["move 1 1\n", "click\n", "done\n"])
    #expect(!server.captured.isEmpty)
    let request = try #require(server.captured.first)
    #expect(request.headers["authorization"] == "Bearer sk-local")
    #expect(request.headers["content-type"] == "application/json")
    let json = try #require(JSONSerialization.jsonObject(with: request.body) as? [String: Any])
    #expect(json["model"] as? String == "vision-1")
    #expect(json["stream"] as? Bool == true)

    for _ in 0..<100 where server.finishedAt == nil { try await Task.sleep(for: .milliseconds(20)) }
    let finishedAt = try #require(server.finishedAt)
    #expect(finishedAt.timeIntervalSince(arrivals[0].at) > 0.4, "the first command should arrive while the model is still talking")
    #expect(arrivals[1].at.timeIntervalSince(arrivals[0].at) > 0.1)
  }
}

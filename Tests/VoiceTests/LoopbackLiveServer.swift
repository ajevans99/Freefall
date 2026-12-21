import Foundation
import Network
import Synchronization

/// A real WebSocket server on the loopback interface that plays a tiny GPT-Live: it answers
/// `session.start` with `session.started`, acknowledges appends, and closes on `session.close`.
final class LoopbackLiveServer: Sendable {
  private struct State {
    var authorization: [String] = []
    var received: [Data] = []
    var connections: [NWConnection] = []
  }

  private let listener: NWListener
  private let queue = DispatchQueue(label: "LoopbackLiveServer")
  private let state = Mutex(State())
  /// Extra events sent right after `session.started`.
  private let afterStart: [String]

  let port: UInt16

  var url: URL { URL(string: "ws://127.0.0.1:\(port)/v1/live/sessions")! }
  var authorization: [String] { state.withLock { $0.authorization } }
  var receivedTypes: [String] { received.compactMap { $0["type"] as? String } }
  var received: [[String: Any]] {
    state.withLock { $0.received }.compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
  }

  static func start(afterStart: [String] = []) async throws -> LoopbackLiveServer {
    let options = NWProtocolWebSocket.Options()
    options.autoReplyPing = true
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)

    let handshakes = Handshakes()
    options.setClientRequestHandler(DispatchQueue(label: "LoopbackLiveServer.handshake")) {
      _, headers in
      if let value = headers.first(where: { $0.name.lowercased() == "authorization" })?.value {
        handshakes.authorization.withLock { $0.append(value) }
      }
      return NWProtocolWebSocket.Response(status: .accept, subprotocol: nil)
    }

    let listener = try NWListener(using: parameters, on: .any)
    let port = try await Self.waitUntilReady(listener)
    return LoopbackLiveServer(listener: listener, port: port, afterStart: afterStart, handshakes: handshakes)
  }

  private final class Handshakes: Sendable {
    let authorization = Mutex<[String]>([])
  }

  private let handshakes: Handshakes

  private init(listener: NWListener, port: UInt16, afterStart: [String], handshakes: Handshakes) {
    self.listener = listener
    self.port = port
    self.afterStart = afterStart
    self.handshakes = handshakes
    listener.newConnectionHandler = { [self] connection in
      state.withLock { $0.connections.append(connection) }
      connection.start(queue: queue)
      receive(on: connection)
    }
  }

  func stop() {
    listener.cancel()
    for connection in state.withLock({ $0.connections }) { connection.cancel() }
  }

  /// Sends a raw JSON event to every open connection.
  func push(_ json: String) {
    for connection in state.withLock({ $0.connections }) { send(json, on: connection) }
  }

  private func receive(on connection: NWConnection) {
    connection.receiveMessage { [self] data, context, _, error in
      if error != nil { return }
      if let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        let authorization = handshakes.authorization.withLock { $0 }
        state.withLock {
          $0.received.append(data)
          $0.authorization = authorization
        }
        handle(json, on: connection)
      }
      if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
        as? NWProtocolWebSocket.Metadata, metadata.opcode == .close
      {
        return
      }
      receive(on: connection)
    }
  }

  private func handle(_ json: [String: Any], on connection: NWConnection) {
    let type = json["type"] as? String ?? ""
    let eventID = json["event_id"] as? String
    let clientEventID = eventID.map { ",\"client_event_id\":\"\($0)\"" } ?? ""
    switch type {
    case "session.start":
      send(
        #"{"type":"session.started","event_id":"s1"\#(clientEventID),"session":{"id":"live_test","expires_at":1788555600,"status":"active"}}"#,
        on: connection)
      for event in afterStart { send(event, on: connection) }
    case "session.commentary.append", "session.thinking.append", "session.instructions.append":
      let kind = type.replacingOccurrences(of: ".append", with: ".appended")
      send(#"{"type":"\#(kind)","event_id":"a1"\#(clientEventID),"start_ms":10,"end_ms":10}"#, on: connection)
    case "session.close":
      send(
        #"{"type":"session.closed","event_id":"c1"\#(clientEventID),"reason":"close_requested","session":{"id":"live_test"},"usage":{"seconds":3}}"#,
        on: connection)
      let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
      metadata.closeCode = .protocolCode(.normalClosure)
      let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
      connection.send(
        content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
    default:
      break
    }
  }

  private func send(_ json: String, on connection: NWConnection) {
    let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
    let context = NWConnection.ContentContext(identifier: "event", metadata: [metadata])
    connection.send(
      content: Data(json.utf8), contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
  }

  static func waitUntilReady(_ listener: NWListener) async throws -> UInt16 {
    try await withCheckedThrowingContinuation { continuation in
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
        case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
        case .failed(let error): continuation.resume(throwing: error)
        default: break
        }
      }
      listener.newConnectionHandler = { _ in }
      listener.start(queue: DispatchQueue(label: "LoopbackLiveServer.start"))
    }
  }
}

/// Answers every request with a fixed HTTP status and closes, like a server refusing a WebSocket upgrade.
final class RefusingHTTPServer: Sendable {
  private let listener: NWListener
  let port: UInt16

  static func start(status: String) async throws -> RefusingHTTPServer {
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    let listener = try NWListener(using: parameters, on: .any)
    let port = try await LoopbackLiveServer.waitUntilReady(listener)
    return RefusingHTTPServer(listener: listener, port: port, status: status)
  }

  private init(listener: NWListener, port: UInt16, status: String) {
    self.listener = listener
    self.port = port
    let queue = DispatchQueue(label: "RefusingHTTPServer")
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
        let body = #"{"error":{"message":"nope"}}"#
        let response =
          "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        connection.send(
          content: Data(response.utf8), isComplete: true,
          completion: .contentProcessed { _ in connection.cancel() })
      }
    }
  }

  var url: URL { URL(string: "ws://127.0.0.1:\(port)/v1/live/sessions")! }

  func stop() { listener.cancel() }
}

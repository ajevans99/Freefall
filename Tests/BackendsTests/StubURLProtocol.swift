import Foundation
import Synchronization

@testable import Backends

/// An in-process HTTP server for tests: `URLSession` traffic to a registered `host:port` is answered
/// from a script instead of the network, while still going through the real `URLSession` streaming code.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
  struct Script: Sendable {
    var status = 200
    var headers = ["Content-Type": "text/event-stream"]
    var chunks: [Data] = []
    var delayBetweenChunks: TimeInterval = 0
    var failure: URLError?
    var holdsConnectionOpen = false

    init(
      status: Int = 200,
      headers: [String: String] = ["Content-Type": "text/event-stream"],
      chunks: [Data] = [],
      delayBetweenChunks: TimeInterval = 0,
      failure: URLError? = nil,
      holdsConnectionOpen: Bool = false
    ) {
      self.status = status
      self.headers = headers
      self.chunks = chunks
      self.delayBetweenChunks = delayBetweenChunks
      self.failure = failure
      self.holdsConnectionOpen = holdsConnectionOpen
    }

    init(status: Int = 200, sse text: String, splitEvery size: Int? = nil) {
      let bytes = Array(text.utf8)
      let pieces: [Data]
      if let size {
        pieces = stride(from: 0, to: bytes.count, by: size).map {
          Data(bytes[$0..<min($0 + size, bytes.count)])
        }
      } else {
        pieces = [Data(bytes)]
      }
      self.init(status: status, chunks: pieces)
    }
  }

  struct Recorded: Sendable {
    var url: URL
    var method: String
    var headers: [String: String]
    var body: Data

    var json: [String: Any] {
      (try? JSONSerialization.jsonObject(with: body) as? [String: Any]) ?? [:]
    }
  }

  private struct Entry {
    var script: Script
    var requests: [Recorded] = []
    var stopped = 0
  }

  private static let entries = Mutex<[String: Entry]>([:])
  private static let ports = Mutex(20000)

  static func session() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return URLSession(configuration: configuration)
  }

  /// A fresh `host:port` key, so tests running in parallel never see each other's traffic.
  static func register(_ script: Script, remote: Bool) -> (key: String, baseURL: URL) {
    let port = ports.withLock { value -> Int in
      value += 1
      return value
    }
    let host = remote ? "api.stub.example" : "127.0.0.1"
    let key = "\(host):\(port)"
    entries.withLock { $0[key] = Entry(script: script) }
    let scheme = remote ? "https" : "http"
    return (key, URL(string: "\(scheme)://\(key)/v1")!)
  }

  static func requests(_ key: String) -> [Recorded] {
    entries.withLock { $0[key]?.requests ?? [] }
  }

  static func stoppedCount(_ key: String) -> Int {
    entries.withLock { $0[key]?.stopped ?? 0 }
  }

  private let stopped = Mutex(false)

  private var key: String {
    "\(request.url?.host ?? ""):\(request.url?.port ?? 0)"
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let key = key
    var body = request.httpBody ?? Data()
    if let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 16_384)
      while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        body.append(contentsOf: buffer[..<count])
      }
      stream.close()
    }
    let recorded = Recorded(
      url: request.url!, method: request.httpMethod ?? "",
      headers: request.allHTTPHeaderFields ?? [:], body: body)
    let script = Self.entries.withLock { entries -> Script? in
      entries[key]?.requests.append(recorded)
      return entries[key]?.script
    }
    guard let script else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }

    DispatchQueue.global().async { [self] in
      let response = HTTPURLResponse(
        url: request.url!, statusCode: script.status, httpVersion: "HTTP/1.1",
        headerFields: script.headers)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      for chunk in script.chunks {
        if script.delayBetweenChunks > 0 { Thread.sleep(forTimeInterval: script.delayBetweenChunks) }
        if stopped.withLock({ $0 }) { return }
        client?.urlProtocol(self, didLoad: chunk)
      }
      if script.holdsConnectionOpen {
        while !stopped.withLock({ $0 }) { Thread.sleep(forTimeInterval: 0.01) }
        return
      }
      if let failure = script.failure {
        if !script.chunks.isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        client?.urlProtocol(self, didFailWithError: failure)
      } else {
        client?.urlProtocolDidFinishLoading(self)
      }
    }
  }

  override func stopLoading() {
    stopped.withLock { $0 = true }
    let key = key
    Self.entries.withLock { $0[key]?.stopped += 1 }
  }
}

import Foundation

/// Splits a byte stream into Server-Sent Events as the bytes arrive.
///
/// Follows the WHATWG rules for line endings (`\n`, `\r\n` and `\r`), comments, `data:` joining and
/// the optional space after the colon. An event whose stream ends before the blank line is still
/// delivered by `finish()`, because some servers omit the final blank line.
struct ServerSentEventDecoder {
  struct Event: Hashable, Sendable {
    var name: String?
    var data: String
    var id: String?
  }

  private var line: [UInt8] = []
  private var dataLines: [String] = []
  private var name: String?
  private var id: String?
  private var skipLineFeed = false

  mutating func feed(_ byte: UInt8) -> Event? {
    if skipLineFeed {
      skipLineFeed = false
      if byte == 0x0A { return nil }
    }
    switch byte {
    case 0x0D:
      skipLineFeed = true
      return endLine()
    case 0x0A:
      return endLine()
    default:
      line.append(byte)
      return nil
    }
  }

  mutating func finish() -> Event? {
    if !line.isEmpty { _ = endLine() }
    return dispatch()
  }

  private mutating func endLine() -> Event? {
    let text = String(decoding: line, as: UTF8.self)
    line.removeAll(keepingCapacity: true)
    if text.isEmpty { return dispatch() }
    if text.hasPrefix(":") { return nil }

    let field: Substring
    var value: Substring
    if let colon = text.firstIndex(of: ":") {
      field = text[..<colon]
      value = text[text.index(after: colon)...]
      if value.first == " " { value = value.dropFirst() }
    } else {
      field = text[...]
      value = ""
    }
    switch field {
    case "data": dataLines.append(String(value))
    case "event": name = String(value)
    case "id": id = String(value)
    default: break
    }
    return nil
  }

  private mutating func dispatch() -> Event? {
    defer {
      dataLines.removeAll(keepingCapacity: true)
      name = nil
    }
    guard !dataLines.isEmpty else { return nil }
    return Event(name: name, data: dataLines.joined(separator: "\n"), id: id)
  }
}

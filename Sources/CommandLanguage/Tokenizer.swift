enum Token: Hashable {
  case word(String)
  case string(String)
  case colon
}

struct SyntaxFailure: Error {
  var message: String
}

/// Splits one command line into words, quoted strings and `:` separators.
///
/// Strings are double-quoted with the escapes `\"`, `\\`, `\n`, `\t` and `\r`. Words never contain
/// `:`, so `3000: click` and `3000 : click` tokenize identically.
func tokenize(_ line: String) throws -> [Token] {
  var tokens: [Token] = []
  var word = ""
  var justClosedString = false
  var iterator = line.unicodeScalars.makeIterator()

  func flushWord() {
    if !word.isEmpty {
      tokens.append(.word(word))
      word = ""
    }
  }

  while let scalar = iterator.next() {
    if justClosedString {
      justClosedString = false
      guard scalar == " " || scalar == "\t" || scalar == ":" else {
        throw SyntaxFailure(message: "Expected a space after a closing quote")
      }
    }
    switch scalar {
    case "\"":
      guard word.isEmpty else {
        throw SyntaxFailure(message: "Unexpected quote inside a word")
      }
      tokens.append(.string(try readString(from: &iterator)))
      justClosedString = true
    case ":":
      flushWord()
      tokens.append(.colon)
    case " ", "\t":
      flushWord()
    default:
      word.unicodeScalars.append(scalar)
    }
  }
  flushWord()
  return tokens
}

private func readString(
  from iterator: inout String.UnicodeScalarView.Iterator
) throws -> String {
  var string = String.UnicodeScalarView()
  while let next = iterator.next() {
    switch next {
    case "\"":
      return String(string)
    case "\\":
      guard let escaped = iterator.next() else { throw SyntaxFailure(message: "Unterminated string") }
      switch escaped {
      case "\"": string.append("\"")
      case "\\": string.append("\\")
      case "n": string.append("\n")
      case "t": string.append("\t")
      case "r": string.append("\r")
      default:
        throw SyntaxFailure(message: "Invalid escape \\\(escaped) in string")
      }
    default:
      string.append(next)
    }
  }
  throw SyntaxFailure(message: "Unterminated string")
}

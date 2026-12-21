import CommandLanguage
import Foundation
import Testing

@Suite struct CommandReferenceDocsTests {
  static let startMarker = "<!-- reference:start -->"
  static let endMarker = "<!-- reference:end -->"

  static var documentURL: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("docs/COMMAND_LANGUAGE.md")
  }

  @Test func theDocumentedReferenceMatchesTheSource() throws {
    let document = try String(contentsOf: Self.documentURL, encoding: .utf8)
    let start = try #require(document.range(of: Self.startMarker))
    let end = try #require(document.range(of: Self.endMarker))
    let expected = "\n" + CommandReference.markdown

    if ProcessInfo.processInfo.environment["UPDATE_DOCS"] == "1" {
      var updated = document
      updated.replaceSubrange(start.upperBound..<end.lowerBound, with: expected)
      try updated.write(to: Self.documentURL, atomically: true, encoding: .utf8)
      return
    }

    let current = String(document[start.upperBound..<end.lowerBound])
    #expect(
      current == expected,
      "docs/COMMAND_LANGUAGE.md is out of date. Run: UPDATE_DOCS=1 swift test --filter CommandReferenceDocsTests"
    )
  }
}

import CommandLanguage
import Engine
import Foundation

extension ScriptedBackend {
  /// A harmless tour that exercises the pointer, overlay and confirm countdown without clicking or
  /// typing anything. The reply is positioned from the size of the latest screenshot it was sent.
  public static func demo(
    pieceLength: Int = 9,
    delay: Duration = .milliseconds(20)
  ) -> ScriptedBackend {
    ScriptedBackend(
      descriptor: BackendDescriptor(name: "Scripted demo", isRemote: false)
    ) { request, index in
      let size =
        request.messages.reversed().lazy.flatMap { $0.frames.reversed() }.first?.size
        ?? PictureSize(width: 1280, height: 720)
      return ScriptedTurn(
        demoScript(turn: index, size: size), pieceLength: pieceLength, delay: delay)
    }
  }

  static func demoScript(turn: Int, size: PictureSize) -> String {
    func x(_ fraction: Double) -> Int { Int(size.width * fraction) }
    func y(_ fraction: Double) -> Int { Int(size.height * fraction) }
    switch turn {
    case 0:
      return """
        # Turn 1: draw on the overlay and move the pointer around a square.
        label \(x(0.5)) \(y(0.12)) "Freefall demo (scripted, nothing is clicked)"
        mark \(x(0.3)) \(y(0.25)) \(x(0.4)) \(y(0.5)) yellow
        pen \(x(0.3)) \(y(0.25)) \(x(0.7)) \(y(0.25)) \(x(0.7)) \(y(0.75)) \(x(0.3)) \(y(0.75)) \(x(0.3)) \(y(0.25)) green
        move \(x(0.3)) \(y(0.25))
        wait 250
        move \(x(0.7)) \(y(0.25))
        wait 250
        move \(x(0.7)) \(y(0.75))
        wait 250
        move \(x(0.3)) \(y(0.75))
        wait 250

        """
    case 1:
      return """
        # Turn 2: a confirm countdown around a harmless pointer move.
        label \(x(0.5)) \(y(0.88)) "Press Tab to skip the countdown, Esc to cancel" cyan
        confirm "Demo countdown" 3000 : move \(x(0.5)) \(y(0.5))
        clear
        done "Demo finished."

        """
    default:
      return "done \"Demo finished.\"\n"
    }
  }
}

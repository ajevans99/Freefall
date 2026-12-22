import Client
import CommandLanguage
import CustomDump
import Engine
import Testing

@Suite struct InterventionClassifierTests {
  func activeClassifier(at time: Double = 100) -> InterventionClassifier {
    var classifier = InterventionClassifier()
    classifier.activate(at: time)
    return classifier
  }

  // Past the grace period that follows activation.
  let later = 101.0

  func input(_ kind: PhysicalInput.Kind, synthetic: Bool = false, at time: Double? = nil) -> PhysicalInput {
    PhysicalInput(kind, isSynthetic: synthetic, at: time ?? later)
  }

  @Test func nothingCountsWhileNoTaskIsRunning() {
    var classifier = InterventionClassifier()
    expectNoDifference(classifier.classify(input(.mouseDown)), .ignore)
    expectNoDifference(classifier.classify(input(.keyDown(code: 0, isRepeat: false))), .ignore)
  }

  @Test func clicksAndScrollsAreAPointerIntervention() {
    var classifier = activeClassifier()
    expectNoDifference(classifier.classify(input(.mouseDown)), .intervention(.pointer))
    expectNoDifference(classifier.classify(input(.scroll)), .intervention(.pointer))
  }

  @Test func keyPressesAreAKeyboardIntervention() {
    var classifier = activeClassifier()
    expectNoDifference(
      classifier.classify(input(.keyDown(code: 0, isRepeat: false))), .intervention(.keyboard))
  }

  @Test func releasingAKeyOrButtonIsNotAnIntervention() {
    var classifier = activeClassifier()
    expectNoDifference(classifier.classify(input(.keyUp(code: 36))), .ignore)
    expectNoDifference(classifier.classify(input(.mouseUp)), .ignore)
  }

  @Test func ourOwnEventsAreNeverInterventions() {
    var classifier = activeClassifier()
    for kind: PhysicalInput.Kind in [
      .mouseDown, .scroll, .keyDown(code: 0, isRepeat: false), .pointerMoved(dx: 500, dy: 500),
    ] {
      expectNoDifference(classifier.classify(input(kind, synthetic: true)), .ignore)
    }
  }

  @Test func smallPointerJitterIsIgnoredButRealTravelIsReported() {
    var classifier = activeClassifier()
    expectNoDifference(classifier.classify(input(.pointerMoved(dx: 2, dy: 1), at: 101.00)), .ignore)
    expectNoDifference(classifier.classify(input(.pointerMoved(dx: 2, dy: 1), at: 101.05)), .ignore)
    expectNoDifference(
      classifier.classify(input(.pointerMoved(dx: 9, dy: 0), at: 101.10)), .pointerActive)
  }

  @Test func movingThePointerNeverTakesOverAndIsReportedAtMostFiveTimesASecond() {
    var classifier = activeClassifier()
    var verdicts: [InterventionClassifier.Verdict] = []
    // A second of steady, fast movement: 60 events of 20 points each.
    for step in 0..<60 {
      verdicts.append(classifier.classify(input(.pointerMoved(dx: 20, dy: 0), at: 101 + Double(step) / 60)))
    }
    #expect(!verdicts.contains { if case .intervention = $0 { true } else { false } })
    expectNoDifference(verdicts.filter { $0 == .pointerActive }.count, 5)
  }

  @Test func slowDriftDoesNotAddUp() {
    var classifier = activeClassifier()
    for step in 0..<20 {
      let verdict = classifier.classify(
        input(.pointerMoved(dx: 3, dy: 0), at: 101 + Double(step) * 0.5))
      expectNoDifference(verdict, .ignore)
    }
  }

  @Test func oneBigFlickIsReportedAtOnce() {
    var classifier = activeClassifier()
    expectNoDifference(classifier.classify(input(.pointerMoved(dx: 40, dy: 30))), .pointerActive)
  }

  @Test func strayMotionRightAfterAStartIsIgnored() {
    var classifier = activeClassifier(at: 100)
    expectNoDifference(
      classifier.classify(input(.pointerMoved(dx: 80, dy: 0), at: 100.1)), .ignore)
    expectNoDifference(
      classifier.classify(input(.keyDown(code: 36, isRepeat: true), at: 100.1)), .ignore)
    // A real click is never ignored, even immediately.
    expectNoDifference(classifier.classify(input(.mouseDown, at: 100.1)), .intervention(.pointer))
  }

  @Test func pressingAModifierCountsButReleasingItDoesNot() {
    var classifier = activeClassifier()
    expectNoDifference(
      classifier.classify(input(.flagsChanged([.shift]))), .intervention(.keyboard))
    expectNoDifference(
      classifier.classify(input(.flagsChanged([.shift, .command]))), .intervention(.keyboard))
    expectNoDifference(classifier.classify(input(.flagsChanged([.shift]))), .ignore)
    expectNoDifference(classifier.classify(input(.flagsChanged([]))), .ignore)
  }

  @Test func modifiersHeldBeforeAStartAreNotNewPresses() {
    var classifier = InterventionClassifier()
    _ = classifier.classify(input(.flagsChanged([.control, .option]), at: 50))
    classifier.activate(at: 100)
    // Letting go of a modifier that was already down is not a new press.
    expectNoDifference(classifier.classify(input(.flagsChanged([.control]))), .ignore)
  }

  @Test func tabAndEscapeAreLeftToTheGateOnlyWhileItIsInstalled() {
    var classifier = activeClassifier()
    expectNoDifference(
      classifier.classify(input(.keyDown(code: ConfirmGate.tab, isRepeat: false))),
      .intervention(.keyboard))

    classifier.setConfirmGate(installed: true)
    expectNoDifference(
      classifier.classify(input(.keyDown(code: ConfirmGate.tab, isRepeat: false))), .ignore)
    expectNoDifference(
      classifier.classify(input(.keyDown(code: ConfirmGate.escape, isRepeat: false))), .ignore)
    expectNoDifference(
      classifier.classify(input(.keyDown(code: 0, isRepeat: false))), .intervention(.keyboard))
  }

  @Test func deactivatingStopsWatching() {
    var classifier = activeClassifier()
    classifier.deactivate()
    expectNoDifference(classifier.classify(input(.mouseDown)), .ignore)
  }

  @Test func theGateProceedsOnTabDeclinesOnEscapeAndIgnoresTheRest() {
    expectNoDifference(ConfirmGate.decide(keyCode: 48), .proceed)
    expectNoDifference(ConfirmGate.decide(keyCode: 53), .decline)
    expectNoDifference(ConfirmGate.decide(keyCode: 36), .passThrough)
  }
}

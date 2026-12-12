import XCTest

/// "Fix it with AI" on Start brew: the way in, the note, the result and the saved recipe,
/// then the same on the saved recipe, which is changed in place with Undo. Screenshots are
/// written while `docs/design/ai-edit-steps/.capture` exists, named with CAPTURE_PREFIX
/// (default new_). `-fakeReviseAI` answers in place of the live AI.
final class StepsAIEditUITests: XCTestCase {
  @MainActor
  func testFixWithAISavesACopyThenChangesItInPlaceWithUndo() throws {
    let folder = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/design/ai-edit-steps")
    let captures = FileManager.default.fileExists(
      atPath: folder.appendingPathComponent(".capture").path)
    let prefix = ProcessInfo.processInfo.environment["CAPTURE_PREFIX"] ?? "new_"
    do {
      let app = XCUIApplication()
      app.launchArguments = [
        "-inMemoryStore", "-resetNavigationState", "-resetDraft", "-appStyle", "sundayStudio",
        "-fakeReviseAI", "-brewer.size.switchable-dripper", "switch-03",
      ]
      app.launch()
      func shot(_ name: String) throws {
        guard captures else { return }
        sleep(1)
        try app.screenshot().pngRepresentation.write(
          to: folder.appendingPathComponent("\(prefix)\(name).png"))
      }
      func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
      }
      /// Slow drags from the gutter until the element is on the upper part of the screen.
      func bring(_ target: XCUIElement, above: CGFloat) {
        for _ in 0..<14 where !(target.isHittable && target.frame.minY < app.frame.height * above) {
          app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.7))
            .press(
              forDuration: 0.05,
              thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)),
              withVelocity: .slow, thenHoldForDuration: 0.2)
        }
      }
      XCTAssertTrue(app.tabBars.buttons["Brew"].waitForExistence(timeout: 10))
      app.tabBars.buttons["Brew"].tap()
      let method = element("brew.method.Switchable immersion dripper")
      XCTAssertTrue(method.waitForExistence(timeout: 10))
      method.tap()
      element("style.1").tap()
      let entry = element("recipe.steps.ai")
      XCTAssertTrue(entry.waitForExistence(timeout: 5))
      bring(element("recipe.steps.change"), above: 0.45)
      try shot("1-entry")
      entry.tap()
      let idea = app.buttons["The steep is too short"].firstMatch
      XCTAssertTrue(idea.waitForExistence(timeout: 5))
      idea.tap()
      try shot("2-note")
      let go = element("recipe.revise.go")
      if !go.isHittable { app.swipeUp() }
      go.tap()
      XCTAssertTrue(element("recipe.revise.result").waitForExistence(timeout: 10))
      try shot("3-result")
      element("recipe.revise.use").tap()
      // The built-in recipe stays; the revised one opens on top under its new name.
      XCTAssertTrue(
        app.staticTexts.matching(
          NSPredicate(format: "label CONTAINS[c] %@", "(AI edit)")
        ).firstMatch.waitForExistence(timeout: 5))
      try shot("4-saved")
      // The saved recipe is the user's own, so the next fix changes it in place, with Undo.
      let time = element("recipe.time")
      XCTAssertTrue(total("4:00").waitForExistence(timeout: 5))
      bring(element("recipe.steps.change"), above: 0.45)
      element("recipe.steps.ai").tap()
      XCTAssertTrue(idea.waitForExistence(timeout: 5))
      idea.tap()
      element("recipe.revise.go").tap()
      XCTAssertTrue(element("recipe.revise.result").waitForExistence(timeout: 10))
      element("recipe.revise.use").tap()
      /// The Brew steps summary line, which ends in the total time.
      func total(_ clock: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", "· \(clock)"))
          .firstMatch
      }
      let undo = app.buttons.matching(NSPredicate(format: "label ==[c] %@", "Undo")).firstMatch
      XCTAssertTrue(undo.waitForExistence(timeout: 5))
      XCTAssertTrue(total("4:30").waitForExistence(timeout: 5))
      try shot("5-undo")
      undo.tap()
      XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
      XCTAssertTrue(total("4:00").waitForExistence(timeout: 5))
      app.terminate()
    }
  }
}

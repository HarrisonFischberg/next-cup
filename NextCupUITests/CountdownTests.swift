import XCTest

@MainActor
final class CountdownTests: XCTestCase {
  func testCountdownCanBeCancelledAndStartsOnlyOnce() throws {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-inMemoryStore", "-resetNavigationState", "-resetDraft", "-appStyle", "sundayStudio",
    ]
    app.launch()
    func button(_ name: String) -> XCUIElement { app.buttons[name].firstMatch }
    app.tabBars.buttons["Brew"].tap()
    let method = app.descendants(matching: .any)["brew.method.Switchable immersion dripper"]
      .firstMatch
    XCTAssertTrue(method.waitForExistence(timeout: 10))
    method.tap()
    app.descendants(matching: .any)["style.1"].firstMatch.tap()
    button("Start brew").tap()
    let delay = button("timer.delay")
    XCTAssertTrue(delay.waitForExistence(timeout: 5))
    let primary = button("timer.primary")
    XCTAssertEqual(primary.label, "Start")
    delay.tap()
    defer { app.terminate() }
    XCTAssertEqual(primary.label, "Start in 3s")
    primary.tap()
    XCTAssertTrue(primary.label.hasPrefix("Cancel"))
    Thread.sleep(forTimeInterval: 0.6)
    primary.tap()
    XCTAssertEqual(primary.label, "Start in 3s")
    Thread.sleep(forTimeInterval: 0.6)
    primary.tap()
    XCTAssertTrue(primary.wait(for: \.label, toEqual: "Pause", timeout: 5))
  }
}

@MainActor
final class RepeatBrewTests: XCTestCase {
  func testCorrectTimedRepeatAndCompareAfterTasting() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-inMemoryStore", "-resetNavigationState", "-resetDraft", "-demoBrews",
      "-appStyle", "sundayStudio", "-timerHoldAt", "600", "-timerEnd",
    ]
    app.launch()
    func tap(_ name: String) {
      let item = app.descendants(matching: .any)[name].firstMatch
      XCTAssertTrue(item.waitForExistence(timeout: 10), name)
      item.tap()
    }
    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'journal.row.'"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 10))
    row.press(forDuration: 1)
    tap("Brew again")
    tap("Start brew")
    tap("timer.adjust")
    tap("timer.measure.Yield")
    app.textFields["timer.measure.Yield"].typeText("204")
    app.buttons["Done"].firstMatch.tap()
    tap("timer.skipRating")
    tap("today.taste")
    tap("taste.balanced")
    tap("Save taste")
    XCTAssertTrue(
      app.descendants(matching: .any)["brew.comparison"].firstMatch.waitForExistence(timeout: 8))
    XCTAssertTrue(
      app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '204'"))
        .firstMatch.exists)
  }
}

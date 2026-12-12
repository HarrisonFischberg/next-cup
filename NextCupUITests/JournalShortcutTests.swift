import XCTest

@MainActor
final class JournalShortcutTests: XCTestCase {
  func testDefaultsSaveAndRepeatWithoutOverwriting() {
    continueAfterFailure = false
    let app = XCUIApplication()
    app.launchArguments = [
      "-inMemoryStore", "-resetNavigationState", "-resetDraft", "-appStyle", "sundayStudio",
    ]
    app.launch()
    func item(_ id: String) -> XCUIElement { app.descendants(matching: .any)[id].firstMatch }
    XCTAssertTrue(item("journal.add").waitForExistence(timeout: 12))
    item("journal.add").tap()
    let defaults = item("brewform.useDefaults")
    XCTAssertTrue(defaults.waitForExistence(timeout: 6))
    XCTAssertFalse(app.buttons["Save brew"].isEnabled)
    defaults.tap()
    XCTAssertFalse(defaults.exists)
    for (id, amount) in [("dose", "15"), ("water", "250")] {
      XCTAssertTrue(
        item("brewform." + id).staticTexts.allElementsBoundByIndex.contains {
          $0.label.hasPrefix(amount)
        })
    }
    app.buttons["Save brew"].tap()
    XCTAssertTrue(item("today.taste").waitForExistence(timeout: 6))
    XCTAssertEqual(
      app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'journal.row.'")).count, 1)
  }

  func testMethodWithoutRegularRecipesRemainsReachable() {
    let app = XCUIApplication()
    app.launchArguments = [
      "-inMemoryStore", "-demoBrews", "-demoOnlyMethod", "nespresso", "-resetNavigationState",
      "-resetDraft", "-appStyle", "sundayStudio",
    ]
    app.launch()
    app.tabBars.buttons["Brew"].tap()
    let method = app.descendants(matching: .any)["brew.method.Nespresso"].firstMatch
    XCTAssertTrue(method.waitForExistence(timeout: 8))
    method.tap()
    XCTAssertTrue(
      app.descendants(matching: .any)["style.1"].firstMatch.waitForExistence(timeout: 6))
  }

  func testRepeatLatestFromJournal() {
    let app = XCUIApplication()
    app.launchArguments = [
      "-inMemoryStore", "-demoBrews", "-resetNavigationState", "-resetDraft", "-appStyle",
      "sundayStudio",
    ]
    app.launch()
    let repeatLast = app.buttons["journal.repeatLast"]
    XCTAssertTrue(repeatLast.waitForExistence(timeout: 12))
    repeatLast.tap()
    XCTAssertTrue(app.buttons["Start brew"].waitForExistence(timeout: 8))
  }
}

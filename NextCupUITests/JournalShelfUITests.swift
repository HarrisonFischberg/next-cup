import XCTest

/// The Journal's shelf of cups and the Beans page's bags, in the default look.
@MainActor
final class JournalShelfUITests: XCTestCase {
  private var app: XCUIApplication!

  private func launch(_ arguments: String...) {
    continueAfterFailure = false
    app = XCUIApplication()
    app.launchArguments =
      ["-inMemoryStore", "-resetNavigationState", "-resetDraft", "-appStyle", "sundayStudio"]
      + arguments
    app.launch()
  }

  private func element(_ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }

  private func cup(_ label: String) -> XCUIElement {
    app.buttons.matching(
      NSPredicate(format: "identifier BEGINSWITH 'journal.row.' AND label CONTAINS %@", label)
    ).firstMatch
  }

  func testACupOpensItsBrewAndAnUnratedOneAsksForARating() {
    launch("-demoBrews", "-demoShelf", "-selectedTab", "journal")
    XCTAssertTrue(cup("Geometry, Rated 8.8 of 10, Today").waitForExistence(timeout: 12))
    cup("Kenya Rukira, Rated 7.9 of 10").tap()
    XCTAssertTrue(element("brewform.unlock").waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let unrated = cup("Monarch, Not rated yet")
    XCTAssertTrue(unrated.waitForExistence(timeout: 5))
    unrated.tap()
    XCTAssertTrue(app.buttons["Save taste"].waitForExistence(timeout: 5))
  }

  /// Three cups share a row, so each must bring up its own menu, not the first one's.
  func testEachCupHasItsOwnMenuAndDeleteCanBeUndone() {
    launch("-demoBrews", "-demoShelf", "-selectedTab", "journal")
    let kenya = cup("Kenya Rukira, Rated 7.9 of 10")
    XCTAssertTrue(kenya.waitForExistence(timeout: 12))
    kenya.press(forDuration: 1.2)
    XCTAssertTrue(app.buttons["journal.favorite"].waitForExistence(timeout: 5))
    app.buttons["journal.favorite"].tap()
    XCTAssertTrue(cup("Kenya Rukira, Rated 7.9 of 10, Favorite").waitForExistence(timeout: 5))
    XCTAssertFalse(cup("Geometry, Rated 8.8 of 10, Favorite").exists)

    kenya.press(forDuration: 1.2)
    app.buttons["Delete"].firstMatch.tap()
    XCTAssertTrue(kenya.waitForNonExistence(timeout: 5))
    app.buttons["Undo"].tap()
    XCTAssertTrue(kenya.waitForExistence(timeout: 5))
  }

  func testListShowsTheCardsAndSearchNarrowsTheShelf() {
    launch("-demoBrews", "-demoShelf", "-selectedTab", "journal")
    XCTAssertTrue(element("journal.search").waitForExistence(timeout: 12))
    element("journal.search").tap()
    let field = element("journal.search.field")
    XCTAssertTrue(field.waitForExistence(timeout: 5))
    field.typeText("Kenya\n")
    XCTAssertTrue(cup("Geometry").waitForNonExistence(timeout: 5))
    cup("Kenya Rukira").tap()
    XCTAssertTrue(element("brewform.unlock").waitForExistence(timeout: 5))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(cup("Kenya Rukira").waitForExistence(timeout: 5))
    XCTAssertFalse(app.keyboards.firstMatch.exists, "coming back does not raise the keyboard")
    element("journal.search").tap()
    XCTAssertTrue(cup("Geometry").waitForExistence(timeout: 5))
    app.segmentedControls.buttons["List"].tap()
    XCTAssertTrue(cup("15 g : 250 g").waitForExistence(timeout: 5), "the card has the numbers")
  }

  func testBagsAreGroupedByFreshnessAndTheFilterNamesItself() {
    launch("-demoBeans", "-selectedTab", "beans")
    XCTAssertTrue(app.staticTexts["Ready to brew"].waitForExistence(timeout: 12))
    let resting = app.staticTexts["Still resting"]
    let kenya = app.buttons["beans.row.Kenya Rukira"]
    XCTAssertTrue(kenya.label.contains("Ready on"), kenya.label)
    XCTAssertTrue(kenya.label.contains("210 g left"), kenya.label)
    XCTAssertGreaterThan(kenya.frame.minY, resting.frame.minY)
    XCTAssertLessThan(app.buttons["beans.row.Monarch"].frame.minY, resting.frame.minY)

    element("beans.filter").tap()
    app.buttons["Finished"].tap()
    XCTAssertTrue(app.buttons["Clear filters"].waitForExistence(timeout: 5))
    app.buttons["Clear filters"].tap()
    XCTAssertTrue(kenya.waitForExistence(timeout: 5))

    element("beans.add").tap()
    XCTAssertTrue(app.buttons["beans.add.scan"].waitForExistence(timeout: 5))
    app.buttons["beans.add.manual"].tap()
    XCTAssertTrue(element("beans.editor.name").waitForExistence(timeout: 5))
  }
}

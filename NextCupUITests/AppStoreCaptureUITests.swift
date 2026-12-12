import XCTest

/// Raw App Store screenshots in Sunday Studio, with demo data and the fake Next Cup AI.
/// Runs only while `docs/app-store/raw/.capture` exists; design/frame_store_shots.py frames
/// the raw shots into store/ios/screenshots.
@MainActor
final class AppStoreCaptureUITests: XCTestCase {
  private var app: XCUIApplication!

  private var folder: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("docs/app-store/raw")
  }

  private func element(_ id: String) -> XCUIElement {
    app.descendants(matching: .any)[id].firstMatch
  }

  /// Takes the shot only once the screen has stopped moving: three frames half a second
  /// apart must match, so no transition, cross-fade or rolling digit is ever caught half way.
  /// `moving` is the share of pixels allowed to differ, for a screen with a looping animation.
  private func shoot(_ name: String, moving: Double = 0.001) throws {
    var last = app.screenshot()
    var moved: [Double] = []
    for _ in 0..<20 {
      Thread.sleep(forTimeInterval: 0.5)
      let next = app.screenshot()
      moved.append(Self.changed(from: last.image, to: next.image))
      if moved.suffix(2).count == 2, moved.suffix(2).allSatisfy({ $0 < moving }) {
        try next.pngRepresentation.write(to: folder.appendingPathComponent("\(name).png"))
        return
      }
      last = next
    }
    XCTFail("\(name): the screen never settled, so no screenshot was taken (\(moved))")
  }

  /// The share of pixels that differ between two frames. A still screen scores 0; a transition scores far over the limit.
  private static func changed(from a: UIImage, to b: UIImage) -> Double {
    guard let a = pixels(a), let b = pixels(b), a.count == b.count, !a.isEmpty else { return 1 }
    var different = 0
    for i in stride(from: 0, to: a.count, by: 4)
    where abs(Int(a[i]) - Int(b[i])) + abs(Int(a[i + 1]) - Int(b[i + 1]))
      + abs(Int(a[i + 2]) - Int(b[i + 2])) > 12
    {
      different += 1
    }
    return Double(different) / Double(a.count / 4)
  }

  private static func pixels(_ image: UIImage) -> [UInt8]? {
    guard let cg = image.cgImage else { return nil }
    var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer in
      CGContext(
        data: buffer.baseAddress, width: cg.width, height: cg.height, bitsPerComponent: 8,
        bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      ).map { $0.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height)) } != nil
    }
    return drawn ? bytes : nil
  }

  /// Scrolls just far enough that `element` sits whole above the pinned `bar`, so the
  /// bar never cuts a line of text in half.
  private func lift(_ element: XCUIElement, above bar: XCUIElement, by margin: CGFloat = 16) {
    guard element.exists, bar.exists else { return }
    let hidden = element.frame.maxY + margin - bar.frame.minY
    guard hidden > 0 else { return }
    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    // The first few points of a drag only arm the scroll.
    from.press(
      forDuration: 0.1, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -hidden - 10)),
      withVelocity: .slow, thenHoldForDuration: 0.3)
  }

  private func launch(_ extra: [String] = [], dark: Bool = false) throws {
    try XCTSkipUnless(
      FileManager.default.fileExists(atPath: folder.appendingPathComponent(".capture").path),
      "screenshot capture is off")
    continueAfterFailure = false
    XCUIDevice.shared.appearance = dark ? .dark : .light
    app = XCUIApplication()
    app.launchArguments =
      ["-inMemoryStore", "-resetNavigationState", "-resetDraft", "-appStyle", "sundayStudio"]
      + extra
    app.launch()
    XCTAssertTrue(element("tab.root.journal").waitForExistence(timeout: 10))
  }

  override func tearDown() {
    XCUIDevice.shared.appearance = .light
    super.tearDown()
  }

  func testAskAIAndTheNextCupOnTheBrewTab() throws {
    try launch(["-demoBrews", "-demoBeans", "-fakeNextCupAI"])
    let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'journal.row.'"))
      .firstMatch
    XCTAssertTrue(row.waitForExistence(timeout: 5))
    try shoot("05-journal")
    row.tap()
    let ask = element("brewform.askNextCup")
    XCTAssertTrue(ask.waitForExistence(timeout: 5))
    ask.tap()
    XCTAssertTrue(element("nextcup.done").waitForExistence(timeout: 15))
    try shoot("02-ask-ai")
    element("nextcup.save").tap()
    XCTAssertTrue(
      app.staticTexts["Recipes for your Next Cup"].waitForExistence(timeout: 5))
    try shoot("01-next-cup")
  }

  func testStartBrewAndTimer() throws {
    // The clock is held at 0:55, the middle of the second pour, so the shot is the same
    // every run and never lands on a step change.
    try launch(["-demoBeans", "-brewMusic", "-timerHoldAt", "55"], dark: true)
    app.tabBars.buttons["Brew"].tap()
    element("brew.method.Cone dripper").tap()
    let recipe = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'Balanced cone'"))
      .firstMatch
    XCTAssertTrue(recipe.waitForExistence(timeout: 5))
    recipe.tap()
    XCTAssertTrue(app.buttons["Start brew"].waitForExistence(timeout: 5))
    lift(element("recipe.steps.ai"), above: app.buttons["Start brew"])
    try shoot("03-start-brew")
    app.buttons["Start brew"].tap()
    // The held clock starts the brew by itself.
    XCTAssertTrue(app.buttons["Pause"].waitForExistence(timeout: 5))
    XCTAssertEqual(element("timer.status").label, "Step 2 of 4")
    XCTAssertTrue(app.staticTexts["Pour to 150 g"].exists)
    XCTAssertTrue(app.staticTexts["Pour now"].exists)
    // The steam over the cup and the music bar's equalizer never stop; they move under
    // 0.2% of the screen, where a step change moves several percent.
    try shoot("04-timer", moving: 0.004)
  }

  func testTaste() throws {
    try launch()
    app.buttons["Log a brew"].firstMatch.tap()
    XCTAssertTrue(element("destination.brew.new").waitForExistence(timeout: 5))
    app.buttons["Increase Dose"].tap()
    app.buttons["Increase Water"].tap()
    app.buttons["Save brew"].tap()
    let taste = element("today.taste")
    XCTAssertTrue(taste.waitForExistence(timeout: 5))
    taste.tap()
    XCTAssertTrue(element("taste.screen").waitForExistence(timeout: 5))
    element("taste.sour").tap()
    // A two-line note makes the page long enough to scroll the step dots clear of the bar
    // while the whole note sits above Save taste.
    let notes = app.descendants(matching: .any).matching(
      NSPredicate(format: "placeholderValue BEGINSWITH 'Anything else'")
    ).firstMatch
    notes.tap()
    notes.typeText("Lemony and a little thin. Grind finer next time, same water.")
    app.buttons["Done"].firstMatch.tap()
    // The keyboard has to be gone before the page can be measured.
    XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
    let written = app.descendants(matching: .any).matching(
      NSPredicate(format: "value BEGINSWITH 'Lemony'")
    ).firstMatch
    lift(written, above: app.buttons["Save taste"], by: 26)
    try shoot("06-taste")
  }

  func testBeansAndPrivacy() throws {
    try launch(["-demoBeans"])
    app.tabBars.buttons["Beans"].tap()
    XCTAssertTrue(element("beans.list").waitForExistence(timeout: 10))
    try shoot("07-beans")
    app.buttons["Settings"].firstMatch.tap()
    let privacy = element("settings.privacy")
    XCTAssertTrue(element("tab.root.settings").waitForExistence(timeout: 10))
    for _ in 0..<6 where !privacy.isHittable { app.swipeUp() }
    privacy.tap()
    XCTAssertTrue(element("settings.privacy.summary").waitForExistence(timeout: 5))
    try shoot("08-privacy")
  }
}

import Testing
import XCUIAutomation

@MainActor
@Suite(.serialized)
struct AutomationTests {
  @Test("Navigate the welcome tour with the mouse and keyboard")
  func onboarding() throws {
    let app = XCUIApplication()
    app.launch()
    defer { app.terminate() }
    let start = app.buttons["welcome.tour"]
    try #require(start.waitForExistence(timeout: 15))
    try #require(start.wait(for: \.isHittable, toEqual: true, timeout: 4))
    try app.performAccessibilityAudit(for: .sufficientElementDescription)
    start.click()
    let first = app.staticTexts["tour.title.compare"]
    let second = app.staticTexts["tour.title.progress"]
    try #require(first.waitForExistence(timeout: 5))
    let next = app.buttons["tour.next"]
    try #require(next.wait(for: \.isHittable, toEqual: true, timeout: 4))
    next.click()
    try #require(second.waitForExistence(timeout: 5))
    try #require(first.waitForNonExistence(timeout: 4))
    app.typeKey(.leftArrow, modifierFlags: [])
    #expect(first.waitForExistence(timeout: 5))
    #expect(second.waitForNonExistence(timeout: 4))
  }

  @Test("Skip onboarding and open and close a review tab")
  func tabs() throws {
    let app = XCUIApplication()
    app.launch()
    defer { app.terminate() }
    let skip = app.buttons["welcome.skip"]
    try #require(skip.waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    try #require(skip.waitForNonExistence(timeout: 5))
    let open = app.buttons["toolbar.newTab"]
    try click(open)
    let addTab = app.buttons["tabs.add"]
    try #require(addTab.waitForExistence(timeout: 5))
    let close = app.buttons["tabs.closeSelected"]
    try click(close)
    #expect(addTab.waitForNonExistence(timeout: 5))
    #expect(open.waitForExistence(timeout: 5))
    #expect(app.windows.firstMatch.exists)
  }

  @Test("A private file comment survives opening another tab")
  func draftAcrossTabs() throws {
    let fixture = try Fixtures()
    defer { fixture.remove() }
    let app = XCUIApplication()
    app.launchEnvironment["DIFFSIDE_TEST_SAMPLE"] = "1"
    app.launchEnvironment["DIFFSIDE_TEST_DB"] = fixture.folder.appendingPathComponent("test.sqlite3").path
    app.launch()
    defer { app.terminate() }
    try #require(app.buttons["welcome.skip"].waitForExistence(timeout: 10))
    app.typeKey(.escape, modifierFlags: [])
    try click(app.buttons["file.next"])
    let comment = app.buttons["file.comment"]
    try #require(comment.wait(for: \.isEnabled, toEqual: true, timeout: 5))
    try click(comment)

    let editor = app.textViews["review.editor"]
    try click(editor)
    // A single digit works with both supported keyboard layouts.
    let draft = "7"
    editor.typeKey(draft, modifierFlags: [])
    try #require(editor.value as? String == draft)

    try click(app.buttons["toolbar.newTab"])
    try #require(editor.waitForNonExistence(timeout: 5))
    try click(app.buttons["tabs.closeSelected"])
    try #require(editor.waitForExistence(timeout: 5))
    #expect(editor.value as? String == draft)
    try click(editor)
    editor.typeKey(.delete, modifierFlags: [])
    #expect(editor.value as? String == "")
  }

  private func click(_ element: XCUIElement) throws {
    try #require(element.waitForExistence(timeout: 8))
    try #require(element.wait(for: \.isHittable, toEqual: true, timeout: 5))
    element.click()
  }
}

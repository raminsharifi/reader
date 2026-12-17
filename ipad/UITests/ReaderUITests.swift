import XCTest

final class ReaderUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    func testCaramelOpensAtOriginalAndAllowsManualQualityChanges() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let voice = app.buttons["Voice"]
        XCTAssertTrue(voice.waitForExistence(timeout: 8))
        voice.tap()
        let quality = app.segmentedControls["settings.caramelQuality"]
        XCTAssertTrue(quality.waitForExistence(timeout: 5))
        XCTAssertTrue(quality.buttons["Original"].isSelected)
        for choice in ["8-bit", "4-bit", "Original"] {
            quality.buttons[choice].tap()
            XCTAssertTrue(quality.buttons[choice].isSelected)
        }
        #if targetEnvironment(simulator)
        XCTAssertFalse(app.buttons["settings.useLocalVoice"].isEnabled)
        #endif
    }

    func testQuickReadNavigationAndBookmark() {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing"]
        app.launch()
        let quickRead = app.buttons["library.quickRead"]
        XCTAssertTrue(quickRead.waitForExistence(timeout: 8))
        quickRead.tap()
        let editor = app.textViews["quickRead.text"]
        XCTAssertTrue(editor.waitForExistence(timeout: 6))
        editor.tap()
        editor.typeText("The first sentence starts here. The next sentence advances the reader.")
        app.buttons["quickRead.open"].tap()
        let next = app.buttons["reader.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(next.isEnabled)
        next.tap()
        let bookmark = app.buttons["reader.bookmark"]
        bookmark.tap()
        XCTAssertEqual(bookmark.label, "Remove Bookmark")
        let toggle = app.buttons["reader.togglePlayer"]
        toggle.tap()
        XCTAssertEqual(toggle.label, "Expand Player")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        XCTAssertTrue(bookmark.waitForExistence(timeout: 5))
        XCTAssertEqual(bookmark.label, "Remove Bookmark")
        XCTAssertFalse(next.isEnabled)
        toggle.tap()
        XCTAssertEqual(toggle.label, "Compact Player")
        app.buttons["Find in Book"].tap()
        let search = app.textFields["reader.searchField"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("advances")
        XCTAssertTrue(app.buttons.containing(.staticText, identifier: "The next sentence advances the reader.").firstMatch.waitForExistence(timeout: 5))
    }
}

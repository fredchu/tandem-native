import XCTest

nonisolated final class ShelfTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ arguments: String...) {
        let app = self.app
        app.launchArguments = ["-demo", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + arguments
        app.launch()
    }

    @MainActor func testResumeAndSettings() {
        launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '繼續讀'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["設定"].tap()
        XCTAssertTrue(app.staticTexts["文字存好了"].waitForExistence(timeout: 3))
    }

    @MainActor func testSearchMatchesAllWords() {
        launch()
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap()
        field.typeText("Podcast Quiet")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Quiet' AND label CONTAINS 'Podcast'")).firstMatch.waitForExistence(timeout: 4))
    }
}

extension ShelfTests {
    @MainActor private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testDragBetweenSources() {
        launch()
        app.tabBars.buttons["文章"].tap()
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.52))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.52))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 4)
        XCTAssertTrue(app.buttons["group.市場週記"].isSelected, app.debugDescription)
    }

    @MainActor func testSystemAlertAppearance() {
        launch("-testAlert")
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 3))
        capture("alert")
    }

    @MainActor func testShelfNavigation() {
        continueAfterFailure = false
        launch()
        capture("home")
        app.buttons["設定"].tap()
        capture("settings")
        app.buttons["完成"].tap()
        for (tab, name) in [("文章", "articles"), ("書", "books"), ("聽", "listen"), ("搜尋", "search")] {
            let button = app.tabBars.buttons[tab]
            XCTAssertTrue(button.waitForExistence(timeout: 3), app.debugDescription)
            button.tap()
            capture(name)
            if tab == "文章" {
                app.buttons["排序與篩選"].tap()
                capture("menu")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.75)).tap()
            }
        }
        let field = app.searchFields.firstMatch
        field.tap()
        capture("keyboard")
        field.typeText("Quiet")
        capture("results")
    }
}

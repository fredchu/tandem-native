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
        XCTAssertTrue(app.navigationBars["設定"].waitForExistence(timeout: 3))
        for _ in 0 ..< 5 where !app.staticTexts["文章存好了"].exists { app.collectionViews.firstMatch.swipeUp() } // 最大字級要往下找
        XCTAssertTrue(app.staticTexts["文章存好了"].exists)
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

extension ShelfTests {
    // 17e 預設字級：分頁列上方至少完整看得到七篇，每列可點高度 44pt 以上
    @MainActor func testSevenArticlesFitOnScreen() throws {
        try XCTSkipIf(UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory, "只規定預設字級")
        launch()
        app.tabBars.buttons["文章"].tap()
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'"))
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3))
        let strip = app.scrollViews["groupStrip"].frame.maxY, bar = app.tabBars.firstMatch.frame.minY
        let frames = rows.allElementsBoundByIndex.map(\.frame)
        let width = app.windows.firstMatch.frame.width
        // 隔壁分組已先載入，只算這一頁的
        let full = frames.filter { $0.minX >= 0 && $0.maxX <= width && $0.minY >= strip && $0.maxY <= bar }
        XCTAssertGreaterThanOrEqual(full.count, 7, "\(strip) \(bar) \(full)")
        XCTAssertTrue(full.allSatisfy { $0.height >= 44 }, "\(full)")
        capture("seven")
    }

    // 分組少時玻璃列縮到內容寬；裝不下時才拉滿
    @MainActor func testShortStripHugsContent() throws {
        try XCTSkipIf(UITraitCollection.current.preferredContentSizeCategory.isAccessibilityCategory, "大字級時兩組就滿了")
        launch()
        let width = app.windows.firstMatch.frame.width
        app.tabBars.buttons["書"].tap()
        let strip = app.scrollViews["groupStrip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 3))
        // 玻璃列＝分組加上右端固定的「整理」（右邊留 4 點）
        func bar() -> Double { app.buttons["整理"].frame.maxX + 4 - strip.frame.minX }
        XCTAssertLessThan(bar(), width - 60)
        app.tabBars.buttons["文章"].tap()
        XCTAssertTrue(app.buttons["group.市場週記"].waitForExistence(timeout: 3))
        XCTAssertEqual(bar(), width - 32, accuracy: 2)
    }
}

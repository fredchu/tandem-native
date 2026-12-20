import XCTest

nonisolated final class PagerTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func articles(_ options: [String] = []) {
        let app = self.app
        app.launchArguments = ["-demo", "-fresh", "-AppleLanguages", "(zh-Hant)"] + options
        app.launch()
        app.tabBars.buttons["文章"].tap()
    }

    @MainActor private func selected(_ name: String) -> Bool {
        app.buttons["group." + name].wait(for: \.isSelected, toEqual: true, timeout: 3)
    }

    @MainActor func testSwipeAndTap() {
        articles()
        app.swipeLeft()
        XCTAssertTrue(selected("市場週記"))
        app.swipeRight()
        XCTAssertTrue(selected("all"))
        let strip = app.scrollViews["groupStrip"] // 最大字級時第三組在列外，先把列滑過去
        if app.buttons["group.剪藏"].frame.midX > strip.frame.maxX - 20 { app.buttons["group.市場週記"].swipeLeft() }
        app.buttons["group.剪藏"].tap()
        XCTAssertTrue(selected("剪藏"))
    }

    @MainActor func testScrollRestoration() {
        articles()
        app.buttons["group.市場週記"].tap()
        app.swipeUp()
        app.swipeUp()
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'"))
        let middle = rows.allElementsBoundByIndex.first { $0.isHittable && $0.frame.midY > 280 }
        guard let middle else { return XCTFail("找不到畫面中央的文章") }
        let label = middle.label, y = middle.frame.minY
        app.swipeLeft()
        XCTAssertTrue(selected("剪藏"))
        app.swipeRight()
        XCTAssertTrue(selected("市場週記"))
        XCTAssertEqual(app.buttons[label].frame.minY, y, accuracy: 3)
    }

    @MainActor func testFastSwipeOpensVisibleTitle() {
        articles()
        app.swipeLeft(velocity: .fast)
        let visible = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'"))
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.midY > 220 }
        guard let visible else { return XCTFail("找不到可點的文章") }
        let parts = visible.label.components(separatedBy: "，")
        let label = visible.label
        visible.tap()
        let number = app.staticTexts["reader.number"]
        XCTAssertTrue(number.waitForExistence(timeout: 3))
        XCTAssertEqual(number.label, parts[0])
        // 標題本身可能含逗號，所以拿閱讀畫面的完整標題回頭比對整列
        let title = app.staticTexts["reader.title"].label
        XCTAssertTrue(label.hasPrefix(parts[0] + "，" + title + "，"), "\(label) ≠ \(title)")
    }
}

extension PagerTests {
    @MainActor func testReducedMotionDoesNotSlide() {
        articles(["-reduceMotion"])
        XCTAssertTrue(app.descendants(matching: .any)["pager.fade"].exists)
        app.swipeLeft()
        XCTAssertTrue(selected("市場週記"))
        app.buttons["group.all"].tap()
        XCTAssertTrue(selected("all"))
    }

    @MainActor func testArrangeAtEndOfStrip() {
        articles()
        let strip = app.scrollViews["groupStrip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 3))
        for _ in 0 ..< 4 { app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).allElementsBoundByIndex.first { $0.frame.minX > 20 && $0.isHittable }?.swipeLeft() }
        let end = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        end.name = "stripEnd"; end.lifetime = .keepAlways
        add(end)
        app.buttons["整理"].tap()
        XCTAssertTrue(app.navigationBars["整理分組"].waitForExistence(timeout: 3))
        let sheet = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        sheet.name = "arrange"; sheet.lifetime = .keepAlways
        add(sheet)
    }
}

extension PagerTests {
    @MainActor private func middleRow() -> XCUIElement? {
        let width = app.windows.firstMatch.frame.width
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).allElementsBoundByIndex
            .first { $0.frame.minX >= 0 && $0.frame.maxX <= width && $0.frame.midY > 280 && $0.isHittable }
    }

    // 整個關掉再開，要回到同一組、同一列、同一個高度
    @MainActor func testRelaunchRestoresExactPosition() {
        articles()
        app.buttons["group.剪藏"].tap()
        XCTAssertTrue(selected("剪藏"))
        for _ in 0 ..< 4 { app.swipeUp() }
        app.swipeUp(velocity: 260) // 慢捲，停在列的中間
        guard let row = middleRow() else { return XCTFail("找不到列") }
        let label = row.label, y = row.frame.minY
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 3)
        app.terminate()
        let again = app
        again.launchArguments = ["-demo", "-keep", "-AppleLanguages", "(zh-Hant)"]
        again.launch()
        again.tabBars.buttons["文章"].tap()
        XCTAssertTrue(selected("剪藏"))
        XCTAssertTrue(app.buttons[label].waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons[label].frame.minY, y, accuracy: 2)
    }

    // 離得遠的分組會被回收，回來時也要原位
    @MainActor func testFarGroupKeepsPosition() {
        articles()
        app.buttons["group.市場週記"].tap()
        XCTAssertTrue(selected("市場週記"))
        for _ in 0 ..< 3 { app.swipeUp() }
        app.swipeUp(velocity: 260)
        guard let row = middleRow() else { return XCTFail("找不到列") }
        let label = row.label, y = row.frame.minY
        for _ in 0 ..< 4 { app.swipeLeft() }
        XCTAssertTrue(selected("產業報告"))
        for _ in 0 ..< 4 { app.swipeRight() }
        XCTAssertTrue(selected("市場週記"))
        XCTAssertEqual(app.buttons[label].frame.minY, y, accuracy: 2)
    }

    @MainActor func testBookGridRestoresAfterRelaunch() {
        articles()
        app.tabBars.buttons["書"].tap()
        for _ in 0 ..< 3 { app.swipeUp() }
        app.swipeUp(velocity: 260)
        let cells = app.buttons.matching(NSPredicate(format: "label CONTAINS '佚名' OR label CONTAINS '對照版'"))
        let width = app.windows.firstMatch.frame.width
        guard let cell = cells.allElementsBoundByIndex.first(where: { $0.frame.minX >= 0 && $0.frame.maxX <= width && $0.frame.midY > 220 && $0.frame.midY < app.frame.height })
        else { return XCTFail("找不到封面") }
        let label = cell.label, y = cell.frame.minY
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 3)
        app.terminate()
        let again = app
        again.launchArguments = ["-demo", "-keep", "-AppleLanguages", "(zh-Hant)"]
        again.launch()
        again.tabBars.buttons["書"].tap()
        XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 3))
        XCTAssertEqual(app.buttons[label].firstMatch.frame.minY, y, accuracy: 2)
    }
}

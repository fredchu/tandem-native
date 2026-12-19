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
        let number = String(visible.label.prefix(while: { $0 != "，" }))
        visible.tap()
        XCTAssertTrue(app.navigationBars[number].waitForExistence(timeout: 3))
        app.swipeRight()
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
        strip.swipeLeft()
        app.buttons["整理"].tap()
        XCTAssertTrue(app.navigationBars["整理分組"].exists)
    }
}

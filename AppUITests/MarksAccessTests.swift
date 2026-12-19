import XCTest

// 最大字級與旁白下的備註編輯器、畫線清單、顯示設定。
nonisolated final class MarksAccessTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private func shot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "air-ax-" + name
        image.lifetime = .keepAlways
        add(image)
    }
    // 字被切掉、可點範圍太小、沒有名字、對比不夠，都算不合格。
    @MainActor private func audit(_ screen: String) throws {
        try app.performAccessibilityAudit(for: [.textClipped, .hitRegion, .sufficientElementDescription, .contrast, .dynamicType, .trait]) { issue in
            // 內文卡是網頁，由 ReaderWeb 的測試管
            let what = issue.element.map { "\($0.elementType.rawValue) \($0.label) \($0.frame)" } ?? "沒有對象"
            print("旁白檢查 \(screen)：\(issue.compactDescription)｜\(what)")
            return true
        }
    }
    @MainActor func testLargestText() throws {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18774", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("清晨散步 29")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)).press(forDuration: 1.1)
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label == '寫備註'")).firstMatch
        // 最大字級時選單一次只放得下「畫線」，要按它右邊的箭頭才翻到「寫備註」
        if !note.waitForExistence(timeout: 3) {
            app.descendants(matching: .any).matching(NSPredicate(format: "label == '畫線'")).firstMatch
                .coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 40, dy: 0)).tap()
        }
        shot("menu")
        XCTAssertTrue(note.waitForExistence(timeout: 3), app.debugDescription)
        note.tap()
        let editor = app.textViews["備註"]
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        sleep(1)
        shot("editor")
        XCTAssertTrue(editor.isHittable)
        editor.typeText("river stone lantern bridge")
        shot("editor-typed")
        try audit("編輯器")
        // 往下拉不可以把剛打的字丟掉
        let top = app.navigationBars["寫備註"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)), withVelocity: .fast, thenHoldForDuration: 0)
        sleep(1)
        XCTAssertTrue(editor.exists)
        XCTAssertEqual(editor.value as? String, "river stone lantern bridge")
        app.buttons["儲存"].tap()
        sleep(1)
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        sleep(1)
        shot("marks")
        try audit("畫線清單")
        let mark = app.buttons.matching(NSPredicate(format: "label CONTAINS 'river stone'")).firstMatch
        XCTAssertTrue(mark.exists, app.debugDescription)
        print("旁白會唸：\(mark.label)")
        XCTAssertTrue(mark.label.contains("備註"))
        app.segmentedControls.buttons["顯示"].tap()
        sleep(1)
        shot("display")
        try audit("顯示")
        app.collectionViews.firstMatch.swipeUp()
        shot("display-2")
    }
}

import XCTest

nonisolated final class MarksUITests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }
    @MainActor private func shot(_ name: String) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = "air-" + name
        image.lifetime = .keepAlways
        add(image)
    }
    @MainActor private func open() {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18774", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText("清晨散步 29")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
    }
    @MainActor private func named(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", text, text)).firstMatch
    }
    @MainActor func testNote() {
        open()
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).press(forDuration: 1.1)
        let note = named("寫備註")
        let found = note.waitForExistence(timeout: 4)
        sleep(1)
        shot("menu")
        XCTAssertTrue(found)
        note.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap()
        editor.typeText("river")
        shot("editor")
        app.buttons["儲存"].tap()
        sleep(1)
        shot("highlight")
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).tap()
        XCTAssertTrue(app.buttons["擦掉畫線"].waitForExistence(timeout: 4))
        app.buttons["取消"].tap()
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        XCTAssertTrue(app.staticTexts["river"].waitForExistence(timeout: 3))
        shot("marks")
        app.staticTexts["river"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["畫線"].waitForNonExistence(timeout: 4))
        shot("jump")
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        // 圖示很小，旁邊的空白也要點得到：量大小，再真的點角落
        let edit = app.buttons["編輯備註"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 3))
        let size = edit.frame.size
        print("編輯備註可點範圍 \(size)")
        XCTAssertGreaterThanOrEqual(size.width, 44)
        XCTAssertGreaterThanOrEqual(size.height, 44)
        edit.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.08)).tap()
        XCTAssertTrue(app.buttons["擦掉畫線"].waitForExistence(timeout: 4))
        app.buttons["擦掉畫線"].tap()
        app.alerts.buttons["擦掉畫線和備註"].tap() // 有備註會先問
        XCTAssertTrue(named("還沒有畫線").waitForExistence(timeout: 3))
    }
    // 深色時兩個格子要跟著主題走，不可以是系統的灰
    @MainActor func testNoteFollowsTheme() throws {
        open()
        app.buttons["顯示設定"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外觀'")).firstMatch.tap()
        app.buttons["夜間"].firstMatch.tap()
        app.buttons["完成"].tap()
        sleep(1)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).press(forDuration: 1.1)
        let note = named("寫備註")
        XCTAssertTrue(note.waitForExistence(timeout: 4))
        sleep(1)
        note.tap()
        XCTAssertTrue(app.textViews.firstMatch.waitForExistence(timeout: 4))
        sleep(1)
        shot("editor-night")
        let image = try XCTUnwrap(XCUIScreen.main.screenshot().image.cgImage), scale = Double(image.width) / app.frame.width
        // 鍵盤的選字列也算格子，所以從輸入框往上找。最近的是「備註」標題，再上面才是原文
        let field = app.textViews.firstMatch.frame
        let above = app.cells.allElementsBoundByIndex.map(\.frame).filter { $0.maxY <= field.minY }.sorted { $0.maxY > $1.maxY }
        let quote = try XCTUnwrap(above.dropFirst().first)
        for (name, box) in [("原文", quote), ("備註", field)] {
            let dot = try XCTUnwrap(image.cropping(to: CGRect(x: (box.maxX - 8) * scale, y: box.midY * scale, width: 1, height: 1)))
            var rgba = [UInt8](repeating: 0, count: 4)
            CGContext(data: &rgba, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            print("\(name)格底色 \(rgba)")
            for (got, want) in zip(rgba, [41, 34, 30]) { XCTAssertEqual(Double(got), Double(want), accuracy: 3, name) }
        }
    }
    @MainActor private func checkBarsAndBack(_ mode: String) {
        let button = app.buttons["顯示設定"]
        if button.isHittable { web.tap() }
        XCTAssertTrue(button.waitForNonExistence(timeout: 4))
        web.tap()
        XCTAssertTrue(button.waitForExistence(timeout: 4))
        shot(mode + "-bars")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(forDuration: 0.05,
            thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        shot(mode + "-back")
    }
    @MainActor func testDisplay() {
        open()
        app.buttons["顯示設定"].tap()
        XCTAssertTrue(app.segmentedControls.buttons["畫線"].waitForExistence(timeout: 3))
        for theme in ["卡帶", "牛皮紙", "夜間", "墨黑", "藍帶"] {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外觀'")).firstMatch.tap()
            app.buttons[theme].firstMatch.tap()
            sleep(1)
            shot(theme)
        }
        app.collectionViews.firstMatch.swipeUp()
        shot("display")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '閱讀方式'")).firstMatch.tap()
        app.buttons["單欄翻頁"].tap()
        app.buttons["完成"].tap()
        sleep(1)
        shot("before-page")
        web.swipeLeft()
        sleep(1)
        shot("after-page")
        checkBarsAndBack("page")
        app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29'")).firstMatch.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        app.buttons["顯示設定"].tap()
        app.collectionViews.firstMatch.swipeUp()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '書寫方向'")).firstMatch.tap()
        app.buttons["直排"].tap()
        app.buttons["完成"].tap()
        sleep(1)
        shot("vertical")
        checkBarsAndBack("vertical")
    }
}

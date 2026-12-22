#if os(visionOS)
import XCTest

// 眼鏡版的清單與閱讀。連本機示範站，畫面由外面拍（xb testvp）
nonisolated final class VisionReadTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }

    @MainActor private func launch(_ options: [String], fresh: Bool = true) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18890", fresh ? "-fresh" : "-keep", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func named(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }
    @MainActor private func open(_ tab: String, _ title: String, _ options: [String] = [], fresh: Bool = true) {
        launch(["-tab", tab] + options, fresh: fresh)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(2)
    }
    @MainActor private func select() {
        let line = web.staticTexts.matching(NSPredicate(format: "label CONTAINS '燈塔旁'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 5))
        line.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 1.1)
    }

    // 選字、按畫線、關掉重開，線還在；再寫一則備註，也還在
    @MainActor func testMarkStays() {
        open("books", "港邊的一日")
        select()
        let line = named("畫線")
        XCTAssertTrue(line.waitForExistence(timeout: 5), "選字後選單要有畫線")
        XCTAssertTrue(named("寫備註").exists)
        sleep(4)
        line.tap()
        sleep(4)
        checkMarks()
        app.terminate()
        open("books", "港邊的一日", fresh: false)
        checkMarks()
    }
    @MainActor private func checkMarks() {
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        XCTAssertTrue(app.buttons["編輯備註"].firstMatch.waitForExistence(timeout: 5), "清單裡要有剛畫的線")
        sleep(4)
        app.buttons["完成"].tap()
        sleep(1)
    }

    // 視窗縮小再放大，眼前那一句都還在畫面上
    @MainActor func testResizeKeepsPlace() {
        open("books", "港邊的一日", ["-bigText", "-resize"])
        let wide = web.frame.width
        web.swipeUp(velocity: .slow)
        sleep(2)
        let top = web.frame.minY + 100
        let seen = web.staticTexts.allElementsBoundByIndex.filter { $0.frame.minY > top && $0.frame.minY < top + 250 }.first
        XCTAssertNotNil(seen)
        guard let words = seen?.label else { return }
        XCTAssertFalse(words.hasPrefix("天剛亮"), "要先捲離開頭才測得到")
        for shrink in [true, false] {
            let changed = NSPredicate { _, _ in MainActor.assumeIsolated { shrink ? self.web.frame.width < wide - 100 : self.web.frame.width > wide + 100 } }
            wait(for: [XCTNSPredicateExpectation(predicate: changed, object: nil)], timeout: 30)
            sleep(2)
            let now = web.staticTexts[words].firstMatch.frame
            print("「\(words)」現在在 \(now)，內文 \(web.frame)")
            XCTAssertTrue(now.maxY > web.frame.minY + 82 && now.minY < web.frame.midY, "要還在上半面")
        }
    }

    // 圖片放大：捏兩下放大，左上角關得掉
    @MainActor func testImageCloses() {
        open("books", "港邊的一日", ["-readerImage"])
        web.staticTexts.matching(NSPredicate(format: "label CONTAINS '燈塔旁'")).firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let picture = app.images["圖片"]
        XCTAssertTrue(picture.waitForExistence(timeout: 5))
        sleep(3)
        let before = picture.frame.width
        picture.doubleTap()
        sleep(3)
        XCTAssertGreaterThan(picture.frame.width, before * 1.5)
        app.buttons["關閉"].tap()
        XCTAssertTrue(picture.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["目錄"].isHittable)
    }

    // 只看畫面：顯示設定、直排、翻頁、全螢幕
    @MainActor func testLooks() {
        open("books", "港邊的一日")
        app.buttons["顯示設定"].tap()
        sleep(3)
        pick("書寫方向", "直排")
        app.buttons["完成"].tap()
        sleep(3)
        app.buttons["顯示設定"].tap()
        pick("書寫方向", "橫排")
        pick("閱讀方式", "單欄翻頁")
        app.buttons["完成"].tap()
        sleep(3)
        app.buttons["全螢幕"].tap()
        sleep(3)
        app.buttons["離開全螢幕"].tap()
        XCTAssertTrue(app.buttons["返回"].waitForExistence(timeout: 3))
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["排序與篩選"].waitForExistence(timeout: 5))
    }
    // 雙欄：兩欄都有字、按右邊會翻頁、選字畫得了線
    @MainActor func testTwoColumns() {
        open("books", "港邊的一日", ["-bigText"])
        app.buttons["顯示設定"].tap()
        pick("閱讀方式", "雙欄翻頁")
        app.buttons["完成"].tap()
        sleep(3)
        let shown = { self.web.staticTexts.allElementsBoundByIndex.map(\.frame).filter { $0.minX >= self.web.frame.minX && $0.maxX <= self.web.frame.maxX && $0.width > 0 } }
        let middle = web.frame.midX
        XCTAssertTrue(shown().contains { $0.maxX < middle } && shown().contains { $0.minX > middle }, "左右兩欄都要有字：\(shown())")
        select()
        XCTAssertTrue(named("畫線").waitForExistence(timeout: 5))
        sleep(3)
        named("畫線").tap()
        sleep(3)
        let before = shown()
        web.swipeLeft()
        sleep(4)
        XCTAssertNotEqual(shown(), before, "往左滑要翻頁")
        web.swipeRight()
        sleep(3)
        XCTAssertEqual(shown(), before, "滑回來要是同一頁")
        checkMarks()
    }
    // 只看畫面：「頁面」的設定
    @MainActor func testPageSettings() {
        open("books", "港邊的一日")
        app.buttons["顯示設定"].tap()
        for _ in 0 ..< 3 { app.collectionViews.firstMatch.swipeUp() }
        sleep(4)
        pick("一行最長", "短")
        pick("段落間距", "2.00")
        pick("首行縮排", "縮兩字")
        app.buttons["完成"].tap()
        sleep(5)
    }

    // 只看畫面：淺色主題的內文、面板、備註、全螢幕
    @MainActor func testLightLooks() {
        open("books", "港邊的一日")
        app.buttons["顯示設定"].tap()
        pick("外觀", "卡帶")
        sleep(4)
        app.buttons["完成"].tap()
        sleep(1)
        select()
        XCTAssertTrue(named("寫備註").waitForExistence(timeout: 5))
        named("寫備註").tap()
        sleep(4)
        app.buttons["儲存"].tap()
        sleep(1)
        checkMarks()
        app.buttons["全螢幕"].tap()
        sleep(4)
    }
    @MainActor private func pick(_ name: String, _ value: String) {
        let menu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        if !menu.isHittable { app.collectionViews.firstMatch.swipeUp() }
        menu.tap()
        app.buttons[value].firstMatch.tap()
        sleep(1)
    }

    // 設定打得開；搜尋打字找得到，點了進得去
    @MainActor func testSettingsAndSearch() {
        launch([])
        XCTAssertTrue(app.buttons["設定"].waitForExistence(timeout: 20))
        app.buttons["設定"].tap()
        sleep(4)
        app.buttons["完成"].tap()
        sleep(1)
        app.terminate()
        launch(["-tab", "search"], fresh: false)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("港邊")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        sleep(4)
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
    }

    // 只看畫面：清單捲上去之後，標題與分組列後面看不到清單的字
    @MainActor func testScrolledUnderTitle() throws {
        let server = try FakeLibrary()
        server.moreBooks = 60
        defer { server.stop() }
        continueAfterFailure = false
        for tab in ["articles", "books", "home", "search"] {
            let app = self.app
            app.launchArguments = ["-server", server.url, "-fresh", "-tab", tab, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
            app.launch()
            if tab == "search" {
                let field = app.searchFields.firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 10))
                field.tap()
                field.typeText("甲刊")
            }
            let title = tab == "books" ? "書1" : "刊0"
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), tab)
            sleep(1)
            let window = app.windows.firstMatch
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
            sleep(8) // 外面約六秒拍一張
            app.terminate()
        }
    }

    @MainActor func testNoteStays() {
        open("books", "港邊的一日")
        select()
        let note = named("寫備註")
        XCTAssertTrue(note.waitForExistence(timeout: 5))
        note.tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText("river")
        sleep(4)
        app.buttons["儲存"].tap()
        sleep(2)
        app.terminate()
        open("books", "港邊的一日", fresh: false)
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        XCTAssertTrue(app.staticTexts["river"].waitForExistence(timeout: 5))
        sleep(4)
    }
}
#endif

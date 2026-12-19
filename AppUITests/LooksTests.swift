import XCTest

// 外觀總檢查：把主要畫面走一遍各拍一張，順便量可點範圍與文字有沒有被切。只拍照，不判斷美醜
nonisolated final class LooksTests: XCTestCase {
    @MainActor private func launch(_ options: [String]) -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        return app
    }
    @MainActor private func shot(_ name: String) {
        sleep(1)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "look-" + name; a.lifetime = .keepAlways
        add(a)
    }
    // 系統的檢查只印出來，人再看是不是真的問題
    @MainActor private func audit(_ app: XCUIApplication, _ screen: String) {
        try? app.performAccessibilityAudit(for: [.textClipped, .hitRegion, .sufficientElementDescription, .contrast]) { issue in
            let what = issue.element.map { "\($0.label.prefix(40)) \($0.frame)" } ?? "沒有對象"
            print("AUDIT|\(screen)|\(issue.compactDescription)|\(what)")
            return true
        }
    }

    @MainActor func testShelves() {
        let app = launch(["-demo", "-playing"])
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 8))
        for (tab, name) in [("在讀", "1home"), ("文章", "2articles"), ("書", "3books"), ("聽", "4listen")] {
            app.tabBars.buttons[tab].tap()
            shot(name)
            audit(app, name)
        }
        app.tabBars.buttons["文章"].tap()
        app.buttons["整理"].tap()
        shot("6arrange")
        audit(app, "6arrange")
        app.buttons["完成"].tap()
        app.buttons["排序與篩選"].tap()
        shot("7menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.7)).tap()
        app.tabBars.buttons["在讀"].tap()
        app.buttons["設定"].tap()
        shot("8settings")
        audit(app, "8settings")
        app.buttons["完成"].tap()
        app.tabBars.buttons["搜尋"].tap() // 進了搜尋，其他分頁會收起來，所以放最後
        shot("5search")
        audit(app, "5search")
    }

    // 白書卡慢慢捲過分頁列，每一小步拍一張，找對比最差的位置
    @MainActor func testBarsOverCards() {
        for (bar, options) in [("wide", ["-wideBar"]), ("small", [])] {
            let app = launch(["-demo", "-playing"] + options)
            XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 8))
            app.tabBars.buttons["書"].tap()
            app.swipeUp() // 往下捲分頁列會縮小，所以先捲下去，再一步步往回拉
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            for i in 0 ..< 10 {
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: 26)), withVelocity: .slow, thenHoldForDuration: 0.3)
                shot("bar-\(bar)\(i)")
            }
        }
    }

    @MainActor func testPlayer() {
        let app = launch(["-demo", "-playing", "-nowPlaying"])
        XCTAssertTrue(app.buttons["player.play"].waitForExistence(timeout: 8))
        shot("9player")
        audit(app, "9player")
        app.buttons["章節"].tap()
        shot("10chapters")
        audit(app, "10chapters")
        app.buttons["完成"].tap()
        app.buttons["更多"].tap()
        shot("11more")
    }

    @MainActor func testReader() async throws {
        let up = try? await URLSession.shared.data(from: URL(string: ReaderTests.server + "/api/library")!)
        try XCTSkipIf(up == nil, "示範伺服器沒開")
        let app = launch(["-server", ReaderTests.server])
        app.tabBars.buttons["聽"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        shot("12reader")
        audit(app, "12reader")
        // 長按選一個詞、寫備註；再播放，黃（畫線）藍（備註）橘（正在唸）同時在畫面上
        func named(_ s: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR identifier == %@", s, s)).firstMatch }
        web.staticTexts.matching(NSPredicate(format: "label CONTAINS '花貓'")).firstMatch.press(forDuration: 1.2)
        shot("13selection")
        // 最大字級時選單一次只放得下「畫線」，要按它右邊的箭頭才翻到「寫備註」
        if !named("寫備註").waitForExistence(timeout: 3) {
            named("畫線").coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5)).withOffset(CGVector(dx: 40, dy: 0)).tap()
        }
        XCTAssertTrue(named("寫備註").waitForExistence(timeout: 3))
        named("寫備註").tap()
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 4))
        editor.tap(); editor.typeText("cat")
        shot("14note")
        audit(app, "14note")
        app.buttons["儲存"].tap()
        sleep(1)
        app.buttons["reader.play"].tap()
        sleep(2)
        shot("15colors")
        app.buttons["reader.play"].tap()
        for (tab, name) in [("目錄", "16contents"), ("畫線", "17marks"), ("顯示", "18display")] {
            if tab == "目錄" { app.buttons["目錄"].firstMatch.tap() } else { app.segmentedControls.buttons[tab].tap() }
            shot(name)
            audit(app, name)
        }
    }
}

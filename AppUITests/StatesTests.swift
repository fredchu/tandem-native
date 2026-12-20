import XCTest

// 設計稿「每個狀態都要設計」：一種狀態一項，都要說得清楚、也有路可走
nonisolated final class StatesTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ server: String?, _ options: [String] = []) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = (server.map { ["-server", $0] } ?? []) + ["-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    @MainActor private func text(_ part: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    // 第一次開，書目還沒回來
    @MainActor func testFirstOpenLoading() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.slow(6)
        launch(server.url)
        XCTAssertTrue(text("正在把書櫃搬進手機").waitForExistence(timeout: 4))
        XCTAssertGreaterThan(text("正在把書櫃搬進手機").frame.minY, app.buttons["設定"].frame.maxY - 1, "大字級時不可以被擠出畫面")
        shot("stateLoading")
        app.tabBars.buttons["搜尋"].tap()
        XCTAssertTrue(text("正在把書櫃搬進手機").waitForExistence(timeout: 2), "書櫃還沒到，搜尋要說清楚")
        app.tabBars.buttons["在讀"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).firstMatch.waitForExistence(timeout: 15))
    }

    // 第一次開就沒網路：每個分頁都要說清楚、都能再試
    @MainActor func testFirstOpenOffline() throws {
        launch("http://localhost:9")
        XCTAssertTrue(text("第一次要連上網路").waitForExistence(timeout: 12))
        shot("stateFirstOffline")
        for tab in ["文章", "書", "聽", "搜尋"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(text("第一次要連上網路").waitForExistence(timeout: 3), tab)
            XCTAssertTrue(app.buttons["再試一次"].firstMatch.isHittable, tab)
        }
    }

    @MainActor func testFirstOpenRefused() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.answer(403)
        launch(server.url)
        XCTAssertTrue(text("伺服器不認得這支手機").waitForExistence(timeout: 12))
        shot("stateRefused")
        server.answer(nil)
        app.buttons["再試一次"].firstMatch.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).firstMatch.waitForExistence(timeout: 15))
    }

    // 搬進來之後才斷：每個分頁都看得到一行小字，清單照常
    @MainActor func testLaterTroubleShowsOneLineEverywhere() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server.url)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).firstMatch.waitForExistence(timeout: 15))
        app.tabBars.buttons["文章"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).firstMatch
        sleep(1)
        let before = first.frame.minY
        server.answer(403)
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 3)
        app.activate()
        for tab in ["在讀", "文章", "書", "搜尋"] {
            app.tabBars.buttons[tab].tap()
            XCTAssertTrue(text("伺服器不認得這支手機").waitForExistence(timeout: 8), tab)
            if tab == "文章" {
                shot("stateRefusedLater")
                XCTAssertEqual(first.frame.minY, before, accuracy: 1, "說明出現時，清單不可以被推動")
                XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).firstMatch.isHittable)
            }
        }
        XCTAssertFalse(app.alerts.firstMatch.exists, "不可以跳警告")
    }

    // 沒存過的文章又打不開：說的原因要對，不可以叫人等網路
    @MainActor func testRefusedReaderSaysWhy() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server.url)
        app.tabBars.buttons["書"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書'")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        server.answer(403)
        book.tap()
        XCTAssertTrue(text("伺服器不認得這支手機").waitForExistence(timeout: 15))
        shot("stateReaderRefused")
        XCTAssertTrue(app.buttons["再試一次"].isHittable)
    }

    // 只看手機裡的，結果一項都沒有：一鍵回到全部
    @MainActor func testNothingOnDevice() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server.url)
        app.tabBars.buttons["書"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書'")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        app.buttons["排序與篩選"].tap()
        app.buttons["只看手機裡的"].tap()
        XCTAssertTrue(app.buttons["看全部"].firstMatch.waitForExistence(timeout: 3))
        shot("stateNothingOnDevice")
        app.buttons["看全部"].firstMatch.tap()
        XCTAssertTrue(book.waitForExistence(timeout: 3))
    }

    @MainActor func testSearchMiss() {
        launch(nil, ["-demo"])
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 4))
        field.tap(); field.typeText("zzzz")
        XCTAssertTrue(text("找不到符合的項目").waitForExistence(timeout: 3))
        shot("stateSearchMiss")
    }

    @MainActor func testLowSpace() {
        launch(nil, ["-demo", "-lowSpace"])
        XCTAssertTrue(text("手機空間快滿了").waitForExistence(timeout: 5))
        shot("stateLowSpace")
        app.buttons["設定"].tap()
        for _ in 0 ..< 5 where !app.staticTexts["手機還剩"].exists { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(app.staticTexts["手機還剩"].exists)
    }

    // 手機滿了才打不開：要叫人騰空間，不是叫人等網路
    @MainActor func testNoSpaceReaderSaysWhy() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server.url, ["-noSpace", "-readerError", "notOnDevice"])
        app.tabBars.buttons["書"].tap()
        let book = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書'")).firstMatch
        XCTAssertTrue(book.waitForExistence(timeout: 15))
        book.tap()
        XCTAssertTrue(text("手機沒有空間了").waitForExistence(timeout: 5))
        shot("stateReaderFull")
        XCTAssertFalse(app.buttons["有網路時幫我存"].exists, "空間滿了，有網路也存不進來")
        XCTAssertTrue(app.buttons["再試一次"].isHittable)
    }

    // 有幾項解不開：設定頁要說得出來，也要說原本的還在；平常看不到這一段
    @MainActor func testUnreadableItemsInSettings() {
        launch(nil, ["-demo", "-unreadable"])
        app.buttons["設定"].tap()
        // 一行的名稱與數字，系統有時合成一個元件，所以只看有沒有包含這幾個字、在不在畫面裡
        func find(_ part: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", part, part)).firstMatch }
        func seen(_ part: String) -> Bool { let e = find(part); return e.exists && app.windows.firstMatch.frame.contains(CGPoint(x: e.frame.midX, y: e.frame.midY)) }
        for _ in 0..<6 where !seen("原本存好的都還在") { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        shot("stateUnreadable")
        XCTAssertTrue(find("這一版打不開的").exists, app.debugDescription)
        XCTAssertTrue(find("3 項").exists, app.debugDescription)
        XCTAssertTrue(seen("原本存好的都還在"), app.debugDescription)
        app.terminate()
        launch(nil, ["-demo"])
        app.buttons["設定"].tap()
        for _ in 0..<6 where !seen("版本") { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        XCTAssertTrue(seen("版本"), app.debugDescription)
        XCTAssertFalse(find("這一版打不開的").exists)
    }
}

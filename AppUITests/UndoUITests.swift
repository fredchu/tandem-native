import XCTest

// 復原讀完、擦掉備註先問、只看手機裡的提示、空白頁的按鈕。只連測試自己開的假伺服器
nonisolated final class UndoUITests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private func launch(_ server: FakeLibrary, tab: String = "書", _ options: [String] = []) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", server.url, "-fresh", "-writes", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        app.tabBars.buttons[tab].tap()
    }
    @MainActor private func shot(_ name: String) {
        sleep(1)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "undo-" + name; a.lifetime = .keepAlways
        add(a)
    }
    @MainActor private func find(_ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }
    @MainActor private func book(_ part: String = "") -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書' AND label CONTAINS %@", part.isEmpty ? "霧" : part)).firstMatch
    }
    @MainActor private func choose(_ name: String) {
        book().press(forDuration: 1.2)
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 4))
        app.buttons[name].tap()
    }
    private func halfRead() throws -> FakeLibrary {
        let server = try FakeLibrary()
        server.read(on: ["ch": 1, "all": 0.38, "at": Int(Date.now.timeIntervalSince1970 * 1000) - 60_000])
        return server
    }

    @MainActor func testUndo() throws {
        let server = try halfRead(); defer { server.stop() }
        launch(server)
        XCTAssertTrue(book("讀到 38%").waitForExistence(timeout: 15))
        for (name, after) in [("標成讀完", "讀完"), ("從頭開始", "讀到 0%")] {
            choose(name)
            let undo = app.buttons["復原"]
            XCTAssertTrue(undo.waitForExistence(timeout: 3))
            XCTAssertTrue(book(after).exists)
            shot(name)
            XCTAssertGreaterThanOrEqual(undo.frame.height, 44)
            XCTAssertLessThan(undo.frame.maxY, app.tabBars.firstMatch.frame.minY + 1, "不可以蓋到分頁列")
            undo.tap()
            XCTAssertTrue(book("讀到 38%").waitForExistence(timeout: 3))
            XCTAssertTrue(undo.waitForNonExistence(timeout: 2))
        }
        sleep(8)
        XCTAssertEqual(server.sentPlaces, [], "復原了就不可以送出")
        XCTAssertTrue(book("讀到 38%").exists)
        choose("標成讀完")
        XCTAssertTrue(app.buttons["復原"].waitForNonExistence(timeout: 10), "過幾秒要自己收起來")
        for _ in 0 ..< 20 where server.sentPlaces.isEmpty { usleep(200_000) }
        XCTAssertEqual(server.sentPlaces, [1])
    }

    // 旁白開著：不自己收起來，另外有一顆關閉
    @MainActor func testStaysWithVoiceOver() throws {
        let server = try halfRead(); defer { server.stop() }
        launch(server, ["-voiceOver", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
        XCTAssertTrue(book("讀到 38%").waitForExistence(timeout: 15))
        choose("標成讀完")
        XCTAssertTrue(app.buttons["復原"].waitForExistence(timeout: 3))
        sleep(14)
        shot("voiceover-big")
        XCTAssertTrue(app.buttons["復原"].isHittable)
        XCTAssertEqual(server.sentPlaces, [])
        app.buttons["不用復原"].tap()
        XCTAssertTrue(app.buttons["復原"].waitForNonExistence(timeout: 2))
        for _ in 0 ..< 20 where server.sentPlaces.isEmpty { usleep(200_000) }
        XCTAssertEqual(server.sentPlaces, [1])
    }

    @MainActor func testEraseAsksOnlyWithNote() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server, tab: "文章")
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-' AND label CONTAINS '甲刊000'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        let spot = web.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.35))
        spot.press(forDuration: 1.1)
        let mark = app.descendants(matching: .any).matching(NSPredicate(format: "label == '畫線'")).firstMatch
        XCTAssertTrue(mark.waitForExistence(timeout: 4))
        mark.tap()
        sleep(1)
        // 只有畫線：直接擦
        let erase = app.buttons["擦掉畫線"]
        func edit() {
            app.buttons["目錄"].tap()
            sleep(1) // 抽屜停好再按
            app.segmentedControls.buttons["畫線"].tap()
            XCTAssertTrue(app.buttons["編輯備註"].firstMatch.waitForExistence(timeout: 4))
            app.buttons["編輯備註"].firstMatch.tap()
            XCTAssertTrue(erase.waitForExistence(timeout: 4))
        }
        edit()
        shot("erase-red")
        erase.tap()
        XCTAssertTrue(find("還沒有畫線").waitForExistence(timeout: 3))
        app.buttons["完成"].tap()
        sleep(1)
        // 有備註：先問，取消就都還在
        spot.press(forDuration: 1.1)
        XCTAssertTrue(mark.waitForExistence(timeout: 4))
        mark.tap()
        sleep(1)
        edit()
        app.textViews["備註"].tap()
        app.textViews["備註"].typeText("river")
        app.buttons["儲存"].tap()
        XCTAssertTrue(find("river").waitForExistence(timeout: 3))
        app.buttons["編輯備註"].firstMatch.tap()
        XCTAssertTrue(erase.waitForExistence(timeout: 4))
        erase.tap()
        XCTAssertTrue(app.alerts.buttons["擦掉畫線和備註"].waitForExistence(timeout: 3))
        shot("erase-asks")
        app.alerts.buttons["取消"].tap()
        XCTAssertEqual(app.textViews["備註"].value as? String, "river")
        erase.tap()
        app.alerts.buttons["擦掉畫線和備註"].tap()
        XCTAssertTrue(find("還沒有畫線").waitForExistence(timeout: 3))
    }

    @MainActor func testOnDeviceIsVisible() throws {
        let server = try FakeLibrary(); defer { server.stop(); XCUIDevice.shared.orientation = .portrait }
        launch(server)
        XCTAssertTrue(book().waitForExistence(timeout: 15))
        XCTAssertFalse(find("只看手機裡的").exists)
        app.buttons["排序與篩選"].tap()
        app.buttons["只看手機裡的"].tap()
        XCTAssertTrue(app.buttons["看全部"].firstMatch.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["只看手機裡的"].exists, "標題下要寫")
        XCTAssertTrue(app.buttons["排序與篩選，只看手機裡的"].exists, "旁白要聽得出篩選開著")
        XCTAssertGreaterThanOrEqual(app.buttons["看全部"].firstMatch.frame.height, 44)
        shot("ondevice")
        XCUIDevice.shared.orientation = .landscapeLeft
        shot("ondevice-landscape")
        XCTAssertTrue(app.staticTexts["只看手機裡的"].isHittable, "橫放也要看得到")
        XCUIDevice.shared.orientation = .portrait
        app.buttons["看全部"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["只看手機裡的"].waitForNonExistence(timeout: 3))
        XCTAssertTrue(app.buttons["排序與篩選"].waitForExistence(timeout: 3), "關掉後名字要變回來")
    }

    @MainActor func testEmptyPages() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.slow(6)
        launch(server, tab: "文章")
        XCTAssertTrue(find("正在把書櫃搬進手機").waitForExistence(timeout: 4))
        shot("loading")
        app.terminate()
        server.slow(0)
        server.answer(403)
        launch(server, tab: "文章")
        let again = app.buttons["再試一次"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 12))
        shot("retry")
        XCTAssertGreaterThanOrEqual(again.frame.height, 44)
    }
}

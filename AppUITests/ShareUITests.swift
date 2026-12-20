import XCTest

// 分享：只連測試自己開的假伺服器
nonisolated final class ShareUITests: XCTestCase {
    @MainActor private func launch(_ server: FakeLibrary, _ options: [String] = ["-writes"]) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-server", server.url, "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        app.tabBars.buttons["文章"].tap()
        XCTAssertTrue(row(app).waitForExistence(timeout: 20))
        sleep(2) // 有沒有開放分享，書目到了之後才問
        return app
    }
    @MainActor private func row(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-' AND label CONTAINS '甲刊000'")).firstMatch
    }
    @MainActor private func shot(_ name: String) {
        sleep(1)
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "share-" + name; a.lifetime = .keepAlways
        add(a)
    }
    @MainActor private func flip(_ app: XCUIApplication, _ name: String) {
        app.switches[name].coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }
    @MainActor private func words(_ app: XCUIApplication, _ part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }
    @MainActor private func openFromList(_ app: XCUIApplication) {
        row(app).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["分享"].waitForExistence(timeout: 4))
    }

    // 從清單長按：建立之前什麼都沒公開；建立、改、停止各送一次
    @MainActor func testShareFromList() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.sharable = true
        let app = launch(server)
        openFromList(app)
        shot("1menu")
        app.buttons["分享"].tap()
        let create = app.buttons["建立分享網址"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertTrue(words(app, "不用登入就能看").exists)
        shot("2draft")
        flip(app, "帶畫線")
        XCTAssertFalse(app.switches["帶備註"].isEnabled)
        XCTAssertEqual(app.switches["帶備註"].value as? String, "0")
        flip(app, "帶畫線")
        flip(app, "帶備註")
        XCTAssertEqual(server.shareWrites, [], "按下建立之前不可以公開")
        create.tap()
        XCTAssertTrue(app.staticTexts["share.url"].waitForExistence(timeout: 5))
        XCTAssertEqual(server.shareWrites, ["線"])
        let address = app.staticTexts["share.url"].label
        shot("3shared")
        app.buttons["複製"].tap()
        XCTAssertTrue(app.buttons["已複製"].waitForExistence(timeout: 2))
        flip(app, "帶備註")
        let on = expectation(for: NSPredicate(format: "value == '1'"), evaluatedWith: app.switches["帶備註"])
        wait(for: [on], timeout: 5)
        XCTAssertEqual(server.shareWrites, ["線", "線註"])
        XCTAssertEqual(app.staticTexts["share.url"].label, address, "改設定不可以換網址")
        app.swipeUp()
        app.buttons["停止分享"].firstMatch.tap()
        XCTAssertTrue(app.alerts.staticTexts.matching(NSPredicate(format: "label CONTAINS '永久失效'")).firstMatch.waitForExistence(timeout: 3))
        shot("4stop")
        app.alerts.buttons["取消"].tap()
        XCTAssertEqual(server.shareWrites.count, 2, "還沒確認不可以停")
        app.buttons["停止分享"].firstMatch.tap()
        app.alerts.buttons["停止分享"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertEqual(server.shareWrites, ["線", "線註", "停"])
    }

    // 閱讀頁的兩種擺法
    @MainActor func testReaderEntries() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.sharable = true
        for (name, options) in [("A", []), ("B", ["-shareInMore"])] {
            let app = launch(server, ["-writes"] + options)
            row(app).tap()
            XCTAssertTrue(app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 15))
            shot("5reader\(name)")
            if name == "B" { app.buttons["更多"].tap(); shot("5reader\(name)menu") }
            app.buttons["分享"].tap()
            XCTAssertTrue(app.buttons["建立分享網址"].waitForExistence(timeout: 5))
            shot("5reader\(name)sheet")
            app.terminate()
        }
        XCTAssertEqual(server.shareWrites, [])
    }

    @MainActor func testSettingsList() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.sharable = true
        server.shared("庫存循環走到哪裡了？從三個數字談起，再回頭看去年此時我們忽略的訊號", notes: false)
        server.shared("量縮之後，資金往哪裡去")
        server.shared("短評", marks: false, notes: false)
        let app = launch(server)
        app.tabBars.buttons["在讀"].tap()
        app.buttons["設定"].tap()
        let link = app.buttons.matching(NSPredicate(format: "label CONTAINS '分享中的文章'")).firstMatch
        for _ in 0 ..< 6 where !link.isHittable { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        shot("6settings")
        link.tap()
        XCTAssertTrue(words(app, "短評").waitForExistence(timeout: 5))
        sleep(1)
        shot("7list")
        app.buttons["停止分享"].firstMatch.tap()
        XCTAssertTrue(app.alerts.buttons["停止分享"].waitForExistence(timeout: 3))
        shot("8liststop")
        app.alerts.buttons["停止分享"].tap()
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: words(app, "短評"))
        wait(for: [gone], timeout: 5)
        XCTAssertEqual(server.shareWrites, ["停"])
    }

    // 沒網路說清楚，連上也不補送；這台只能看時，什麼都不送
    @MainActor func testOfflineAndReadOnly() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.sharable = true
        let app = launch(server)
        openFromList(app)
        server.cut(true)
        app.buttons["分享"].tap()
        XCTAssertTrue(app.buttons["重新確認"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["建立分享網址"].exists)
        shot("9down")
        server.cut(false)
        app.buttons["重新確認"].tap()
        XCTAssertTrue(app.buttons["建立分享網址"].waitForExistence(timeout: 5))
        XCTAssertEqual(server.shareWrites, [])
        app.terminate()

        let calm = launch(server, [])
        openFromList(calm)
        calm.buttons["分享"].tap()
        XCTAssertTrue(words(calm, "這台手機現在只能看").waitForExistence(timeout: 5))
        XCTAssertFalse(calm.buttons["建立分享網址"].isEnabled)
        shot("10readonly")
        XCTAssertEqual(server.shareWrites, [])
    }

    // 橫放、最大字級：都要看得到、按得到
    @MainActor func testLooks() throws {
        let server = try FakeLibrary(); defer { server.stop(); XCUIDevice.shared.orientation = .portrait }
        server.sharable = true
        for (name, size) in [("11plain", "L"), ("12big", "AccessibilityXXXL")] {
            let app = launch(server, ["-writes", "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size])
            row(app).tap()
            XCTAssertTrue(app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 15))
            shot(name + "a")
            XCTAssertTrue(app.buttons["顯示設定"].isHittable)
            app.buttons["分享"].tap()
            let create = app.buttons["建立分享網址"]
            XCTAssertTrue(create.waitForExistence(timeout: 5) || size != "L")
            for _ in 0 ..< 4 where !create.isHittable { app.swipeUp(velocity: .slow) }
            shot(name + "b")
            create.tap()
            XCTAssertTrue(app.staticTexts["share.url"].waitForExistence(timeout: 5))
            shot(name + "c")
            let stop = app.buttons["停止分享"].firstMatch
            for _ in 0 ..< 5 where !stop.isHittable { app.swipeUp(velocity: .slow) }
            stop.tap()
            app.alerts.buttons["停止分享"].tap()
            XCTAssertTrue(app.staticTexts["share.url"].waitForNonExistence(timeout: 5))
            app.buttons["完成"].tap()
            XCUIDevice.shared.orientation = .landscapeLeft
            shot(name + "d")
            XCTAssertTrue(app.buttons["分享"].isHittable)
            XCUIDevice.shared.orientation = .portrait
            app.terminate()
        }
    }

    // 伺服器沒開放：哪裡都看不到
    @MainActor func testHiddenWhenServerDoesNotShare() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        let app = launch(server)
        row(app).press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["標成讀完"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["分享"].exists)
    }
}

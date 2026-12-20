import XCTest

// 閱讀頁：旁白唸得對、大字的人看得清、兩台位置都講。連本機示範伺服器：PORT=18772 Tools/demo/run.sh
nonisolated final class ReaderAccessTests: XCTestCase {
    static let server = "http://localhost:18772"
    static let largest = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ options: [String] = [], start: String = "-fresh") {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", Self.server, start, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func tapRow(_ title: String) {
        app.tabBars.buttons["搜尋"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText(title)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND NOT (label BEGINSWITH '正在聽')", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
    }
    @MainActor private func open(_ title: String) {
        tapRow(title)
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
    }
    @MainActor private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "access-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    // 沒在播就不可以說「正在聽」
    @MainActor func testSoundButtonSaysWhatItDoes() {
        launch()
        open("港邊的一日")
        let sound = app.buttons["reader.sound"], play = app.buttons["reader.play"]
        XCTAssertEqual(sound.label, "開始聽")
        XCTAssertTrue((sound.value as? String ?? "").hasPrefix("全長"), "\(sound.value ?? "")")
        play.tap()
        for _ in 0 ..< 20 where play.label != "暫停" { usleep(300_000) }
        sleep(2)
        XCTAssertEqual(sound.label, "正在聽")
        XCTAssertTrue((sound.value as? String ?? "").hasPrefix("聽到"), "\(sound.value ?? "")")
        play.tap()
        sleep(1)
        XCTAssertEqual(sound.label, "正在聽，已暫停")
    }

    // 有聲音的文章，底下那排也看得到讀到幾 %，而且不擠到別的鍵
    @MainActor private func checkPercent(_ options: [String], _ name: String) {
        launch(options)
        open("港邊的一日")
        let percent = app.staticTexts["reader.percent"]
        keep("percent-" + name)
        XCTAssertTrue(percent.exists)
        XCTAssertNotNil(percent.label.range(of: #"^讀到 \d+%$"#, options: .regularExpression), percent.label)
        XCTAssertGreaterThan(percent.frame.minX, app.buttons["reader.sound"].frame.maxX)
        XCTAssertLessThan(percent.frame.maxX, app.buttons["倒轉 15 秒"].frame.minX)
        XCTAssertLessThanOrEqual(app.buttons["快轉 30 秒"].frame.maxX, app.windows.firstMatch.frame.maxX - 8)
    }
    @MainActor func testPercentNormal() { checkPercent([], "normal") }
    @MainActor func testPercentLargest() { checkPercent(Self.largest, "largest") }

    // 說明頁的每一顆鍵至少 44 點高
    @MainActor func testProblemButtonsAreTallEnough() {
        for (kind, names) in [("stuck", ["再試一次", "回書櫃"]), ("unreadable", ["重新抓一次", "回書櫃"]), ("missing", ["回書櫃"]), ("notOnDevice", ["有網路時幫我存", "再試一次"])] {
            launch(["-readerError", kind])
            tapRow("巷口的書店")
            XCTAssertTrue(app.buttons[names[0]].waitForExistence(timeout: 5), kind)
            sleep(1)
            keep("problem-" + kind)
            for name in names { XCTAssertGreaterThanOrEqual(app.buttons[name].frame.height, 44, kind + " " + name) }
        }
    }

    // 兩台讀到不同地方：要同時看到這台在哪、另一台在哪
    @MainActor func testConflictSaysBothPlaces() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", server.url, "-fresh", "-writes", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        open("霧中的書")
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        sleep(1)
        app.buttons["返回"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        sleep(2)
        server.read(on: ["ch": 2, "frac": 0.2, "all": 0.75, "at": Int(Date().timeIntervalSince1970 * 1000) + 5000])
        row.tap()
        XCTAssertTrue(app.alerts.buttons["跳過去"].waitForExistence(timeout: 10))
        keep("conflict")
        let words = app.alerts.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '這台讀到'")).firstMatch.label
        XCTAssertNotNil(words.range(of: #"這台讀到.*整本的 \d+%。\s*另一台.*整本的 75%"#, options: .regularExpression), words)
    }

    // 旁白開著時，有時限的按鈕不可以自己不見。-voiceOver 只是假裝開著，真的旁白要用實機聽
    @MainActor func testTimedButtonStaysForVoiceOver() {
        for (options, stays) in [(["-voiceOver"], true), ([], false)] {
            launch(options)
            open("港邊的一日")
            app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS '竹籃'")).firstMatch.tap()
            let here = app.buttons["reader.fromHere"]
            XCTAssertTrue(here.waitForExistence(timeout: 3))
            sleep(8)
            XCTAssertEqual(here.exists, stays, "\(options)")
        }
    }

    // 大字的人按住圖示會放大顯示。畫面上有沒有放大要看截圖，這裡只確認按住不會誤按、之後點一下照樣打開
    @MainActor func testHoldShowsLargeIcon() {
        launch(Self.largest)
        open("港邊的一日")
        app.buttons["目錄"].press(forDuration: 4)
        XCTAssertFalse(app.buttons["chapter.1"].waitForExistence(timeout: 1))
        app.buttons["目錄"].tap()
        XCTAssertTrue(app.buttons["chapter.1"].waitForExistence(timeout: 3))
    }
}

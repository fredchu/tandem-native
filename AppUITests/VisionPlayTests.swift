#if os(visionOS)
import XCTest

// 眼鏡的播放：離開就暫停、關掉視窗叫得回來、「正在聽」關得掉、迷你播放器不蓋清單。只用示範資料
nonisolated final class VisionPlayTests: XCTestCase {
    @MainActor private func open(_ more: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-playing"] + more + ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        return app
    }
    @MainActor private func mini(_ app: XCUIApplication, _ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch }

    @MainActor func testHomePausesAndComesBackPaused() {
        let app = open("-tab", "books")
        XCTAssertTrue(mini(app, "暫停").waitForExistence(timeout: 15))
        XCUIDevice.shared.press(.home)
        sleep(6) // 離開超過 3 秒才算。回主畫面時系統不算進背景，沒有狀態可以等
        app.activate()
        XCTAssertTrue(mini(app, "播放").waitForExistence(timeout: 10), "回來要停著")
        XCTAssertFalse(mini(app, "暫停").exists)
        mini(app, "播放").tap()
        XCTAssertTrue(mini(app, "暫停").waitForExistence(timeout: 5), "按了就能接著播")
    }

    // 按系統視窗下面那顆真的關閉鍵
    @MainActor func testClosedWindowComesBackWithItsPlace() {
        let app = open("-tab", "articles")
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 15))
        app.buttons["mini.open"].tap()
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["player.play"].label, "暫停")
        let close = XCUIApplication(bundleIdentifier: "com.apple.RealityChrome").buttons["CloseButton"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5), "系統的關閉鍵")
        close.tap()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended, "視窗關掉了，現在是 \(app.state.rawValue)")
        app.activate()
        XCTAssertTrue(app.buttons["player.close"].waitForExistence(timeout: 10), "「正在聽」還開著")
        XCTAssertEqual(app.buttons["player.play"].label, "播放", "回來要停著")
        app.buttons["player.close"].tap()
        XCTAssertTrue(app.staticTexts["文章"].firstMatch.waitForExistence(timeout: 5), "還在原來那一頁")
    }

    @MainActor func testNowPlayingOpensAndCloses() {
        let app = open("-tab", "articles")
        let bar = app.buttons["mini.open"]
        XCTAssertTrue(bar.waitForExistence(timeout: 15))
        bar.tap()
        let close = app.buttons["player.close"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        for key in [close, app.buttons["player.play"], app.buttons["player.skip-15"], app.buttons["player.skip30"], app.buttons["章節"], app.buttons["更多"]] {
            XCTAssertGreaterThanOrEqual(min(key.frame.width, key.frame.height), 59.5, key.label)
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "迷你播放器還在")
    }

    // 真的音檔（示範站，模擬器靜音）：播得動、離開停在原位、音檔存得進眼鏡
    @MainActor func testRealSoundStopsWhenAwayAndDownloads() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-server", "http://localhost:18890", "-fresh", "-tab", "listen", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        let play = app.buttons["播放 港邊的一日"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 5))
        app.buttons["mini.open"].tap()
        let time = app.sliders.firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        sleep(2)
        let a = time.value as? String
        sleep(3)
        XCTAssertNotEqual(time.value as? String, a, "時間要往前走")
        XCUIDevice.shared.press(.home)
        sleep(6)
        app.activate()
        XCTAssertTrue(time.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["player.play"].label, "播放")
        let stopped = time.value as? String
        sleep(3)
        XCTAssertEqual(time.value as? String, stopped, "停著不可以再走")
        app.buttons["章節"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        sleep(3) // 給外面拍照
        app.buttons["完成"].tap()
        app.buttons["更多"].tap()
        XCTAssertTrue(app.buttons["存到眼鏡"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["存到眼鏡"].firstMatch.tap() // 音檔會一起存
        sleep(2)
        app.buttons["更多"].tap()
        XCTAssertTrue(app.buttons["移除音檔"].firstMatch.waitForExistence(timeout: 10), "音檔存好了")
    }

    // 只看畫面：淺色主題下的分享面板與章節面板
    @MainActor func testLightPanels() throws {
        continueAfterFailure = false
        let server = try FakeLibrary(); defer { server.stop() }
        server.sharable = true
        let app = XCUIApplication()
        app.launchArguments = ["-server", server.url, "-fresh", "-writes", "-tab", "articles", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '甲刊000'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.buttons["顯示設定"].waitForExistence(timeout: 15))
        app.buttons["顯示設定"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外觀'")).firstMatch.tap()
        sleep(1)
        app.buttons["牛皮紙"].firstMatch.tap() // 「卡帶」畫面上有兩個，會點錯
        app.buttons["完成"].tap()
        sleep(1)
        app.buttons["分享"].firstMatch.tap()
        XCTAssertTrue(app.buttons["建立分享網址"].waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["建立分享網址"].tap()
        XCTAssertTrue(app.buttons["停止分享"].waitForExistence(timeout: 10))
        sleep(4)
        app.buttons["完成"].tap()
        sleep(1)
        app.terminate()
        // 章節用示範站的書，外觀沿用剛才選的
        app.launchArguments = ["-server", "http://localhost:18890", "-keep", "-tab", "listen", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        XCTAssertTrue(app.buttons["播放 港邊的一日"].firstMatch.waitForExistence(timeout: 20))
        app.buttons["播放 港邊的一日"].firstMatch.tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 5))
        app.buttons["mini.open"].tap()
        XCTAssertTrue(app.buttons["章節"].waitForExistence(timeout: 5))
        app.buttons["章節"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        sleep(4)
    }

    // 打不開時的說明頁：返回鍵要在視窗最上面，不可以掉到中間
    @MainActor func testProblemPageKeepsTopBar() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-server", "http://localhost:18890", "-fresh", "-tab", "books", "-readerError", "unreadable", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.buttons["重新抓一次"].waitForExistence(timeout: 10))
        sleep(3)
        XCTAssertLessThan(app.buttons["返回"].frame.maxY, 120)
    }

    // 音檔存到一半關掉視窗：在背後繼續存，打開時存好了，不用從頭來
    @MainActor func testClosingWindowMidDownloadStillFinishes() throws {
        continueAfterFailure = false
        let server = try FakeLibrary(); defer { server.stop() }
        server.slowSound = 15
        let app = XCUIApplication()
        app.launchArguments = ["-server", server.url, "-fresh", "-tab", "listen", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["存到眼鏡"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["存到眼鏡"].firstMatch.tap()
        let ring = app.buttons["row.download"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        sleep(3)
        XCTAssertTrue(ring.exists, "還在存")
        let close = XCUIApplication(bundleIdentifier: "com.apple.RealityChrome").buttons["CloseButton"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        close.tap()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        sleep(4)
        app.activate()
        XCTAssertTrue(app.buttons["row.play"].firstMatch.waitForExistence(timeout: 30), "存完了，換回播放鍵")
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '音檔沒存好'")).firstMatch.exists)
        XCTAssertEqual(server.soundRequests, 1, "接著存，沒有重抓")
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["移除音檔"].firstMatch.waitForExistence(timeout: 5), "音檔真的在")
    }
}
#endif

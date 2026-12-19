import XCTest

// 下載到一半 App 被關掉，重開後要真的存好。先跑 PAUSE=700 CUT=0 的 Tools/demo/cut.mjs。
nonisolated final class AudioRelaunchTests: XCTestCase {
    @MainActor func testDownloadFinishesAcrossRelaunch() throws {
        guard let port = ProcessInfo.processInfo.environment["TANDEM_SLOW_PORT"] else { throw XCTSkip("沒有開慢速代理") }
        continueAfterFailure = false
        let app = XCUIApplication()
        let base = ["-server", "http://localhost:" + port, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launchArguments = base + ["-fresh"]
        app.launch()
        app.tabBars.buttons["聽"].tap()
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row.' OR label CONTAINS '3 分'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.press(forDuration: 1.2)
        let save = app.buttons["存到手機"]
        XCTAssertTrue(save.waitForExistence(timeout: 5), app.debugDescription)
        save.tap()
        sleep(2)
        app.terminate()
        sleep(3)
        app.launchArguments = base + ["-keep"]
        app.launch()
        app.tabBars.buttons["在讀"].tap()
        app.buttons["設定"].firstMatch.tap()
        app.collectionViews.firstMatch.swipeUp()
        let used = app.staticTexts["聲音占"]
        XCTAssertTrue(used.waitForExistence(timeout: 60), app.debugDescription)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "air-audio-relaunch"
        shot.lifetime = .keepAlways
        add(shot)
    }
}

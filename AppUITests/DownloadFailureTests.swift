import XCTest

nonisolated final class DownloadFailureTests: XCTestCase {
    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    // 伺服器給不出音檔：列上要說沒存好，長按可以再存一次。只是斷線的話系統會自己一直重抓，不算失敗
    @MainActor func testDownloadFailureSaysSo() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        server.brokenSound = true
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-server", server.url, "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["聽"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["存到手機"].firstMatch.waitForExistence(timeout: 4))
        app.buttons["存到手機"].firstMatch.tap()
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS '霧中的書' AND label CONTAINS '音檔沒存好'")).firstMatch
        XCTAssertTrue(failed.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["row.download"].exists, "失敗了就不能還在轉")
        shot("rowDownloadFailed")
        failed.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["再存一次音檔"].firstMatch.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["移除音檔"].exists, "沒存好就沒有東西可以移除")
        shot("rowDownloadRetry")
        app.buttons["再存一次音檔"].firstMatch.tap()
        XCTAssertTrue(app.buttons["row.download"].firstMatch.waitForExistence(timeout: 5) || failed.waitForExistence(timeout: 5), "按了要重來")
        XCTAssertTrue(failed.waitForExistence(timeout: 20))
    }
}

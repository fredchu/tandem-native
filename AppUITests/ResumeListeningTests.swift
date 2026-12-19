import XCTest

// 「繼續」卡：上次用聽的就接著播，沒在播時打開來讀過就變回「繼續讀」
nonisolated final class ResumeListeningTests: XCTestCase {
    @MainActor func testCardFollowsLastUse() async throws {
        let up = try? await URLSession.shared.data(from: URL(string: ReaderTests.server + "/api/library")!)
        try XCTSkipIf(up == nil, "示範伺服器沒開")
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-server", ReaderTests.server]
        app.launch()
        func card(_ words: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label CONTAINS %@", words)).firstMatch }

        app.tabBars.buttons["聽"].tap()
        let play = app.buttons["播放 港邊的一日"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        let pause = app.buttons["暫停 港邊的一日"].firstMatch
        XCTAssertTrue(pause.waitForExistence(timeout: 10))
        sleep(4)
        pause.tap()

        app.tabBars.buttons["在讀"].tap()
        XCTAssertTrue(card("繼續聽").waitForExistence(timeout: 8))
        card("繼續聽").tap()
        XCTAssertTrue(app.buttons["暫停"].firstMatch.waitForExistence(timeout: 8), "點了要接著播")
        XCTAssertFalse(app.webViews.firstMatch.exists, "接著播不用打開閱讀")
        app.buttons["暫停"].firstMatch.tap()

        app.tabBars.buttons["聽"].tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 15))
        app.navigationBars.buttons.firstMatch.tap()
        app.tabBars.buttons["在讀"].tap()
        XCTAssertTrue(card("繼續讀").waitForExistence(timeout: 8))
    }
}

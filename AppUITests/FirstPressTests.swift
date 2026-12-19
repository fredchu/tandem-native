import XCTest

// 打開文章後第一次長按就要有「畫線」。先在搜尋框打字會把鍵盤先載好，測不到，所以從分頁直接點進去。
// 按 0.8 秒就放開：按太久的話，載鍵盤再慢也來得及，看不出毛病。
nonisolated final class FirstPressTests: XCTestCase {
    @MainActor private func check(_ tab: String, _ title: String, _ word: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-server", "http://localhost:18772", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons[tab].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label BEGINSWITH 'TND'", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let text = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 30))
        sleep(2)
        text.press(forDuration: 0.8)
        let menu = app.descendants(matching: .any).matching(NSPredicate(format: "label == '畫線'")).firstMatch
        let found = menu.waitForExistence(timeout: 6)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "first-" + tab
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertTrue(found, "第一次長按沒有「畫線」")
    }
    @MainActor func testWithSound() { check("聽", "港邊的一日", "花貓") }
    @MainActor func testWithoutSound() { check("文章", "清晨散步 25", "石階") }
}

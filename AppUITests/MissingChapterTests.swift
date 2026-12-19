import XCTest

// 書裡缺一章：標題下要說得出來，沒缺的書不說。先開 GAPS=1 PORT=18896 sh Tools/demo/run.sh，沒開就跳過，不算過
nonisolated final class MissingChapterTests: XCTestCase {
    @MainActor func testSaysHowManyChaptersAreMissing() async throws {
        let server = "http://localhost:18896"
        let ok = try? await URLSession.shared.data(from: URL(string: server + "/api/library")!)
        try XCTSkipIf(ok == nil, "示範伺服器沒開")
        let app = XCUIApplication()
        for (title, missing) in [("缺章節", true), ("缺字型", false)] {
            app.launchArguments = ["-fresh", "-server", server, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
            app.launch()
            app.tabBars.buttons["搜尋"].tap()
            let field = app.searchFields.firstMatch
            field.tap()
            field.typeText(title)
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            row.tap()
            XCTAssertTrue(app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 15))
            let note = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '章沒有內文'")).firstMatch
            let there = note.waitForExistence(timeout: missing ? 15 : 8)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "missing-\(title)"; shot.lifetime = .keepAlways
            add(shot)
            XCTAssertEqual(there, missing, title)
            if missing { XCTAssertTrue(note.label.contains("有 1 章沒有內文"), note.label) }
            app.terminate()
        }
    }
}

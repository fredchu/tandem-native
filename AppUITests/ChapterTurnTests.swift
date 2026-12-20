import XCTest

// 換章不跳：往前、往後跨章，停下的頁面與進度都要對。連本機示範伺服器：PORT=18772 Tools/demo/run.sh
// 逐格看有沒有跳，另外錄影；這裡管停下後對不對。
nonisolated final class ChapterTurnTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }
    @MainActor private var status: XCUIElement { app.buttons["reader.status"] }

    @MainActor private func open(_ title: String) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText(title)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        showBars()
        app.buttons["顯示設定"].tap()
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '閱讀方式'")).firstMatch
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 4))
        for _ in 0 ..< 4 where !(button.exists && button.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        button.tap()
        app.buttons["單欄翻頁"].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 4))
        sleep(1)
    }
    @MainActor private func showBars() {
        if !app.buttons["顯示設定"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["顯示設定"].waitForExistence(timeout: 4))
    }
    // 「第 2／4 章 · 31% …」
    @MainActor private var place: (chapter: Int, percent: Int) {
        showBars()
        let m = status.label.firstMatch(of: /第 ([0-9]+)／[0-9]+ 章 · ([0-9]+)%/)
        return (m.flatMap { Int($0.1) } ?? -1, m.flatMap { Int($0.2) } ?? -1)
    }
    @MainActor private func sees(_ words: String) -> Bool {
        web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).allElementsBoundByIndex.contains { $0.isHittable }
    }
    @MainActor private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "chapter-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor private func swipe(_ way: Int) {
        way > 0 ? web.swipeLeft(velocity: .fast) : web.swipeRight(velocity: .fast)
        usleep(1_200_000)
    }

    // 四章的 Podcast 電子書：一路翻過第一章尾，再翻回來
    @MainActor func testSwipeAcrossAndBack() {
        open("清晨節目")
        var last = place
        XCTAssertEqual(last.chapter, 1)
        for _ in 0 ..< 6 where last.chapter == 1 {
            swipe(1)
            let now = place
            // 章尾與下一章章首是同一個百分比
            if now.chapter == 1 { XCTAssertGreaterThan(now.percent, last.percent) }
            else { XCTAssertGreaterThanOrEqual(now.percent, last.percent) }
            last = now
        }
        XCTAssertEqual(last.chapter, 2, "要翻到第二章")
        keep("next")
        let start = last.percent
        swipe(-1)
        let back = place
        keep("back")
        XCTAssertEqual(back.chapter, 1, "往回要到第一章")
        XCTAssertLessThanOrEqual(back.percent, start)
        XCTAssertTrue(sees("分著吃完了早餐"), "往回要停在第一章最後一頁")
        swipe(1)
        XCTAssertEqual(place.chapter, 2)
        XCTAssertEqual(place.percent, start, "再往後要回到同一處")
        XCTAssertFalse(sees("分著吃完了早餐"))
        // 第二章有好幾頁：翻到第三章再往回，要停在第二章最後一頁，不是章首
        last = place
        var end = last.percent
        for _ in 0 ..< 8 where last.chapter == 2 {
            end = last.percent
            swipe(1)
            last = place
        }
        XCTAssertEqual(last.chapter, 3, "要翻到第三章")
        XCTAssertGreaterThan(end, start, "第二章不只一頁")
        swipe(-1)
        XCTAssertEqual(place.chapter, 2)
        XCTAssertEqual(place.percent, end, "停在第二章最後一頁")
        XCTAssertTrue(sees("這一頁留給安靜的時刻"))
        keep("back-long")
    }
    // 按鍵換章：一樣到章首，進度跟著變，列不收起來
    @MainActor func testButtons() throws {
        open("清晨節目")
        XCTAssertEqual(place.chapter, 1)
        try XCTSkipUnless(app.buttons["下一章"].exists, "這本書沒有上一章、下一章的按鍵")
        var seen = [place.percent]
        for n in 2 ... 4 {
            app.buttons["下一章"].tap()
            usleep(1_200_000)
            XCTAssertTrue(app.buttons["下一章"].exists, "按了按鍵，列要留著")
            XCTAssertEqual(place.chapter, n)
            seen.append(place.percent)
        }
        XCTAssertEqual(seen, seen.sorted())
        app.buttons["上一章"].tap()
        usleep(1_200_000)
        XCTAssertEqual(place.chapter, 3)
        XCTAssertEqual(place.percent, seen[2], "上一章停在章首")
        keep("button")
    }
}

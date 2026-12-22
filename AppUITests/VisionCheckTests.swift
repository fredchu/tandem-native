#if os(visionOS)
import XCTest

// 驗證席：畫線備註的邊角、閱讀來回、離線。連本機示範站，畫面由外面拍（xb testvp）
nonisolated final class VisionCheckTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }

    @MainActor private func launch(_ options: [String], fresh: Bool = true, server: String = "http://localhost:18890") {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", server, fresh ? "-fresh" : "-keep", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func named(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", text)).firstMatch
    }
    @MainActor private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }
    @MainActor private func enter(_ title: String) {
        XCTAssertTrue(row(title).waitForExistence(timeout: 20))
        row(title).tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(2)
    }
    @MainActor private func line(_ text: String) -> XCUIElement {
        web.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }
    @MainActor private func openMarks() {
        app.buttons["目錄"].tap()
        app.segmentedControls.buttons["畫線"].tap()
        sleep(1)
    }
    // 清單裡每一條畫線的原文（旁白念的字）
    @MainActor private var quotes: [String] {
        app.buttons.matching(NSPredicate(format: "label CONTAINS '畫線：'")).allElementsBoundByIndex.map(\.label)
    }

    // 長按選字、按畫線，看清單裡有幾條
    @MainActor private func markAndList(_ place: XCUICoordinate, _ step: String) -> [String] {
        if !named("畫線").waitForExistence(timeout: 3) { place.tap() } // 選單收掉了，點選取的字叫回來
        XCTAssertTrue(named("畫線").waitForExistence(timeout: 5), step)
        sleep(3)
        named("畫線").tap()
        sleep(1)
        openMarks()
        let all = quotes
        print("CHECK|\(step)|\(all)")
        sleep(3)
        app.buttons["完成"].tap()
        sleep(1)
        return all
    }

    // 同一個詞畫兩次
    @MainActor func testMarkTwice() {
        launch(["-tab", "books"])
        enter("港邊的一日")
        let place = line("燈塔旁").coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        for n in 1 ... 2 {
            place.press(forDuration: 1.1)
            _ = markAndList(place, "第 \(n) 次畫完")
        }
    }

    // 按下畫線就馬上關 App，不等
    @MainActor func testMarkThenKill() {
        launch(["-tab", "books"])
        enter("港邊的一日")
        line("燈塔旁").coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 1.1)
        XCTAssertTrue(named("畫線").waitForExistence(timeout: 5))
        named("畫線").tap()
        app.terminate()
        launch(["-tab", "books"], fresh: false)
        enter("港邊的一日")
        openMarks()
        print("CHECK|馬上關掉再開|\(quotes)")
        XCTAssertEqual(quotes.count, 1)
    }

    // 備註寫到一半按取消：不留半條線；之後還能重新選字、存得進去
    @MainActor func testNoteCancelled() {
        launch(["-tab", "books"])
        enter("港邊的一日")
        let place = line("燈塔旁").coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5))
        for finish in ["取消", "儲存"] {
            place.press(forDuration: 1.1)
            XCTAssertTrue(named("寫備註").waitForExistence(timeout: 5), finish)
            named("寫備註").tap()
            let editor = app.textViews.firstMatch
            XCTAssertTrue(editor.waitForExistence(timeout: 5))
            editor.tap()
            editor.typeText("half")
            sleep(3)
            app.buttons[finish].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
            sleep(1)
            openMarks()
            print("CHECK|\(finish)|\(quotes)")
            XCTAssertEqual(quotes.count, finish == "取消" ? 0 : 1)
            sleep(3)
            app.buttons["完成"].tap()
            sleep(1)
        }
    }

    // 換章三種走法，返回後再進去停在同一章
    @MainActor func testChapters() {
        launch(["-tab", "books"])
        enter("雙語晨讀")
        let status = app.buttons["reader.status"]
        func at(_ n: Int, _ how: String) {
            let there = NSPredicate(format: "label CONTAINS %@", "第 \(n)／2 章")
            let done = XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: there, object: status)], timeout: 6)
            XCTAssertEqual(done, .completed, "\(how)：\(status.label)")
        }
        at(1, "剛打開")
        app.buttons["下一章"].tap(); at(2, "下一章")
        app.buttons["上一章"].tap(); at(1, "上一章")
        app.buttons["目錄"].tap()
        XCTAssertTrue(app.buttons["chapter.1"].waitForExistence(timeout: 5))
        sleep(3)
        app.buttons["chapter.1"].tap(); at(2, "目錄")
        sleep(3)
        app.buttons["返回"].tap()
        enter("雙語晨讀")
        at(2, "再進來")
    }

    // 目前畫面上最上面那篇和高度
    @MainActor private func top() -> (no: String, y: Double)? {
        let strip = app.scrollViews["groupStrip"].frame.maxY
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).allElementsBoundByIndex
            .map { ($0.label.components(separatedBy: "，")[0], $0.frame.minY) }.filter { $0.1 > strip }.min { $0.1 < $1.1 }
    }
    @MainActor private func y(_ no: String) -> Double {
        let e = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", no + "，")).firstMatch
        return e.exists ? e.frame.minY : -9999
    }

    // 清單捲下去，進一篇再返回、換組再換回來，都停在原位
    @MainActor func testListStays() throws {
        launch(["-tab", "articles"])
        XCTAssertTrue(app.buttons["group.all"].waitForExistence(timeout: 20))
        XCTAssertTrue(row("清晨散步").waitForExistence(timeout: 10))
        sleep(5) // 等文字存完，列上的記號才不再變
        let groups = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'group.'")).allElementsBoundByIndex.map(\.identifier)
        app.collectionViews.firstMatch.swipeUp(velocity: .slow)
        sleep(2)
        let before = try XCTUnwrap(top())
        print("CHECK|分組|\(groups)|捲完最上面|\(before)")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", before.no + "，")).firstMatch.tap()
        XCTAssertTrue(app.buttons["返回"].waitForExistence(timeout: 10))
        sleep(3)
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["group.all"].waitForExistence(timeout: 5))
        sleep(2)
        print("CHECK|返回後|\(y(before.no))")
        XCTAssertEqual(y(before.no), before.y, accuracy: 2, "返回後要在原位")
        let other = try XCTUnwrap(groups.first { $0 != "group.all" })
        app.buttons[other].tap()
        sleep(3)
        app.buttons["group.all"].tap()
        sleep(3)
        print("CHECK|換組回來|\(y(before.no))")
        XCTAssertEqual(y(before.no), before.y, accuracy: 2, "換組回來要在原位")
    }

    // 讀到底出現下一篇，按了換一篇；返回是回清單
    @MainActor func testNextArticle() {
        launch(["-tab", "articles"])
        enter("清晨散步")
        let here = app.staticTexts["reader.number"].label, next = app.buttons["reader.next"]
        for _ in 0 ..< 15 where !next.exists { web.swipeUp(velocity: .fast) }
        XCTAssertTrue(next.waitForExistence(timeout: 3))
        sleep(3)
        next.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertNotEqual(app.staticTexts["reader.number"].label, here)
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["group.all"].waitForExistence(timeout: 5))
    }

    // 捲上去停住，給外面拍。確認真的有捲
    @MainActor private func scrollAndHold(_ step: String) {
        let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-' OR label CONTAINS '，佚名'")) // 封面不念編號，念作者
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 20), step)
        sleep(1)
        let before = rows.firstMatch.label, y = rows.firstMatch.frame.minY
        let window = app.windows.firstMatch
        window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)))
        sleep(7)
        let same = rows.firstMatch.label == before
        print("CHECK|\(step)|第一列 \(y) → \(same ? "\(rows.firstMatch.frame.minY)" : "換了一列")")
        XCTAssertTrue(!same || rows.firstMatch.frame.minY < y - 20, "\(step) 沒捲動")
    }
    // 播放席沒拍的：深色的「聽」
    @MainActor func testListenScrolled() {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-demo", "-fresh", "-tab", "listen", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        scrollAndHold("深色 listen")
    }
    // 播放席沒拍的：淺色主題，每一頁都捲
    @MainActor func testLightScrolled() {
        continueAfterFailure = false
        let app = self.app
        let language = ["-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        launch(["-tab", "articles"]) // 示範資料的文章沒有內文，換主題要用示範站的
        enter("清晨散步")
        app.buttons["顯示設定"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外觀'")).firstMatch.tap()
        sleep(1)
        app.buttons["牛皮紙"].firstMatch.tap()
        app.buttons["完成"].tap()
        sleep(1)
        app.terminate()
        for tab in ["articles", "books", "listen", "home"] {
            app.launchArguments = ["-demo", "-keep", "-tab", tab] + language
            app.launch()
            scrollAndHold("淺色 \(tab)")
            app.terminate()
        }
    }

    // 同步完改連沒人在聽的埠：存過的打得開；沒存的講清楚，而且寫眼鏡
    @MainActor func testOffline() {
        launch(["-tab", "articles"])
        XCTAssertTrue(row("清晨散步").waitForExistence(timeout: 20))
        sleep(12)
        app.terminate()
        launch(["-tab", "articles"], fresh: false, server: "http://localhost:9")
        sleep(4)
        enter("清晨散步")
        XCTAssertTrue(line("山路").exists || line("星期").exists)
        sleep(3)
        app.terminate()
        launch(["-tab", "books"], fresh: false, server: "http://localhost:9")
        XCTAssertTrue(row("山路的回聲").waitForExistence(timeout: 10))
        row("山路的回聲").tap()
        let save = app.buttons["有網路時幫我存"]
        XCTAssertTrue(save.waitForExistence(timeout: 20))
        let words = app.staticTexts.allElementsBoundByIndex.map(\.label)
        print("CHECK|沒存的書|\(words)")
        XCTAssertTrue(words.contains("還沒存到眼鏡"))
        XCTAssertFalse(words.contains { $0.contains("手機") })
        sleep(3)
        save.tap()
        XCTAssertTrue(app.staticTexts["記下了，有網路就會存。"].waitForExistence(timeout: 5))
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["排序與篩選"].waitForExistence(timeout: 5))
        app.buttons["排序與篩選"].tap()
        sleep(3)
        print("CHECK|選單|\(app.buttons.allElementsBoundByIndex.map(\.label).filter { $0.contains("裡的") })")
        XCTAssertFalse(app.buttons.allElementsBoundByIndex.contains { $0.label.contains("手機") })
    }
}
#endif

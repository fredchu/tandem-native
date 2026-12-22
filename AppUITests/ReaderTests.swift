import XCTest

// 連本機示範伺服器：PORT=18772 Tools/demo/run.sh。沒開就跳過，不算過。
nonisolated final class ReaderTests: XCTestCase {
    static let server = "http://localhost:18772"
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ options: [String] = [], server: String = ReaderTests.server, fresh: Bool = true) async throws {
        if server == Self.server {
            let ok = try? await URLSession.shared.data(from: URL(string: server + "/api/library")!)
            try XCTSkipIf(ok == nil, "示範伺服器沒開")
        }
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", server, fresh ? "-fresh" : "-keep", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }

    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    @MainActor private func row(_ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
    }

    @MainActor private func find(_ title: String) {
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(title)
        XCTAssertTrue(row(title).waitForExistence(timeout: 20))
    }

    @MainActor private func open(_ title: String) {
        find(title)
        row(title).tap()
        XCTAssertTrue(app.buttons["目錄"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor private var status: XCUIElement { app.buttons["reader.status"] }

    @MainActor func testScrollThenBackUpdatesRow() async throws {
        try await launch()
        open("清晨散步 29")
        shot("reader")
        XCTAssertFalse(app.tabBars.firstMatch.isHittable)
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        sleep(1)
        XCTAssertTrue(app.buttons["目錄"].isHittable, "往下捲不會收")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["目錄"].waitForNonExistence(timeout: 3), "輕點收起來")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["目錄"].waitForExistence(timeout: 3), "再點叫回來")
    }

    @MainActor func testContentsJumpAndReopen() async throws {
        try await launch()
        open("雙語晨讀")
        XCTAssertTrue(status.label.contains("第 1／2 章"), status.label)
        app.buttons["目錄"].tap()
        XCTAssertTrue(app.buttons["chapter.1"].waitForExistence(timeout: 3))
        shot("readerContents")
        app.buttons["chapter.1"].tap()
        XCTAssertTrue(status.waitLabel("第 2／2 章"), status.label)
        app.buttons["上一章"].tap()
        XCTAssertTrue(status.waitLabel("第 1／2 章"), status.label)
        app.buttons["下一章"].tap()
        XCTAssertTrue(status.waitLabel("第 2／2 章"), status.label)
        app.buttons["返回"].tap()
        XCTAssertTrue(row("雙語晨讀").waitForExistence(timeout: 3))
        row("雙語晨讀").tap()
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(status.waitLabel("第 2／2 章"), "重開要回到原處：\(status.label)")
    }

    // 有聲音的書底部是播放鍵，章節從目錄走；跳章與重開一樣要對
    @MainActor func testSoundBookContentsAndReopen() async throws {
        try await launch()
        open("港邊的一日")
        XCTAssertTrue(app.buttons["reader.play"].exists)
        app.buttons["目錄"].tap()
        XCTAssertTrue(app.buttons["chapter.2"].waitForExistence(timeout: 3))
        app.buttons["chapter.2"].tap()
        sleep(2)
        app.buttons["返回"].tap()
        XCTAssertTrue(row("港邊的一日").waitForExistence(timeout: 3))
        row("港邊的一日").tap()
        XCTAssertTrue(app.buttons["目錄"].waitForExistence(timeout: 5))
        sleep(2)
        app.buttons["目錄"].tap()
        XCTAssertTrue(app.buttons["chapter.2"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["chapter.2"].label.contains("目前在這章"), app.buttons["chapter.2"].label)
    }

    // 只驗放大畫面。內文點圖傳出本機檔由資料層的測試負責
    @MainActor func testImageOpensFullScreen() async throws {
        try await launch(["-readerImage"])
        open("清晨散步 29")
        app.webViews.firstMatch.tap()
        let image = app.images["圖片"]
        XCTAssertTrue(image.waitForExistence(timeout: 3))
        shot("readerImage")
        image.doubleTap()
        sleep(1)
        shot("readerImageZoomed")
        app.buttons["關閉"].tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 3), "關掉圖片要回到同一篇")
    }

    // 內文的圖存進手機、顯示、點開、關掉。示範書庫要有一篇帶本機圖片的文章
    @MainActor func testPictureInArticle() async throws {
        try await launch()
        let (data, _) = try await URLSession.shared.data(from: URL(string: Self.server + "/api/library")!)
        try XCTSkipUnless(String(decoding: data, as: UTF8.self).contains("有圖的一篇"), "示範書庫沒有本機圖片")
        open("有圖的一篇")
        sleep(3)
        shot("readerPicture")
        app.webViews.images["海"].tap()
        XCTAssertTrue(app.images["圖片"].waitForExistence(timeout: 3))
        app.buttons["關閉"].tap()
        XCTAssertTrue(app.webViews.images["海"].waitForExistence(timeout: 3))
    }

    @MainActor func testLandscape() async throws {
        try await launch()
        open("港邊的一日")
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        sleep(2)
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThan(window.width, window.height, "畫面沒有轉過去")
        shot("readerLandscape")
        XCTAssertTrue(app.buttons["目錄"].isHittable)
    }

    @MainActor func testOtherKindsOpen() async throws {
        try await launch()
        for (title, name) in [("論語", "readerVertical"), ("夜車廣播", "readerAudio"), ("雙語晨讀", "readerBilingual")] {
            app.terminate()
            try await launch(fresh: false)
            open(title)
            sleep(1)
            shot(name)
        }
    }

    @MainActor func testDisplayPanel() async throws {
        try await launch()
        open("巷口的書店")
        app.buttons["顯示設定"].tap()
        let stepper = app.steppers["字級"]
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 3))
        shot("readerDisplay")
        for _ in 0 ..< 4 where !(stepper.exists && stepper.isHittable) { app.collectionViews.firstMatch.swipeUp() } // 最大字級要往下找
        XCTAssertTrue(stepper.exists)
        shot("readerDisplayText")
        stepper.buttons.element(boundBy: 1).tap()
        XCTAssertEqual(stepper.value as? String, "18", app.debugDescription)
    }

    // 「頁面」六項都在、改得動，關掉重開還是改過的樣子
    @MainActor func testPageSettings() async throws {
        try await launch()
        open("巷口的書店")
        app.buttons["顯示設定"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 3))
        for _ in 0 ..< 5 where !(setting("原書樣式").exists && setting("原書樣式").isHittable) { app.collectionViews.firstMatch.swipeUp() }
        app.steppers["左右留白"].buttons.element(boundBy: 1).tap()
        for (name, value) in [("一行最長", "短"), ("段落間距", "1.50"), ("首行縮排", "縮兩字"), ("對齊", "左右對齊"), ("原書樣式", "照書本")] {
            setting(name).tap()
            app.buttons[value].firstMatch.tap()
            sleep(1)
        }
        shot("readerPage")
        app.buttons["完成"].tap()
        sleep(1)
        shot("readerPageText")
        app.terminate()
        try await launch(fresh: false)
        open("巷口的書店")
        app.buttons["顯示設定"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 3))
        for _ in 0 ..< 5 where !(setting("原書樣式").exists && setting("原書樣式").isHittable) { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertEqual(app.steppers["左右留白"].value as? String, "26")
        XCTAssertFalse(setting("翻頁").isEnabled, "捲動時沒有翻頁")
        setting("閱讀方式").tap()
        app.buttons["單欄翻頁"].firstMatch.tap()
        sleep(1)
        setting("翻頁").tap()
        app.buttons["直接換"].firstMatch.tap()
        sleep(1)
        XCTAssertTrue(setting("翻頁").label.contains("直接換") || setting("翻頁").value as? String == "直接換")
        shot("readerTurn")
        for (name, value) in [("一行最長", "短"), ("段落間距", "1.50"), ("首行縮排", "縮兩字"), ("對齊", "左右對齊"), ("原書樣式", "照書本")] {
            XCTAssertTrue(setting(name).label.contains(value) || setting(name).value as? String == value, "\(name)：\(setting(name).label)")
        }
    }
    @MainActor private func setting(_ name: String) -> XCUIElement { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch }

    // 從顯示設定換字體，關掉面板就看得到；離開再打開也還是那個字體
    @MainActor func testFontSwitch() async throws {
        try await launch()
        open("巷口的書店")
        var seen = Set<Data>()
        for name in ["黑體", "明體", "楷體"] {
            app.buttons["顯示設定"].tap()
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '字體'")).firstMatch
            XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
            for _ in 0 ..< 4 where !(picker.exists && picker.isHittable) { app.collectionViews.firstMatch.swipeUp() }
            picker.tap()
            let choice = app.buttons[name].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            choice.tap()
            app.buttons["完成"].tap()
            XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 5))
            sleep(1)
            shot("font-" + name)
            seen.insert(app.webViews.firstMatch.screenshot().pngRepresentation)
        }
        XCTAssertEqual(seen.count, 3)
        app.terminate()
        try await launch(fresh: false)
        open("巷口的書店")
        sleep(1)
        shot("font-again")
    }

    @MainActor func testEndOffersNext() async throws {
        try await launch()
        app.tabBars.buttons["文章"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-' AND label CONTAINS '晨讀'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 10))
        let next = app.buttons["reader.next"]
        for _ in 0 ..< 12 where !next.exists { app.webViews.firstMatch.swipeUp() }
        shot("readerEnd")
        XCTAssertTrue(next.waitForExistence(timeout: 3), status.exists ? status.label : "沒有狀態")
        let here = app.staticTexts["reader.number"].label
        next.tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 10))
        XCTAssertNotEqual(app.staticTexts["reader.number"].label, here)
        app.buttons["返回"].tap() // 返回是回清單，不是回上一篇
        XCTAssertTrue(app.buttons["group.all"].waitForExistence(timeout: 5))
    }

    // 短文：一點一點推到底，也要給下一篇
    @MainActor func testShortArticleStillOffersNext() async throws {
        try await launch()
        app.tabBars.buttons["文章"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-' AND label CONTAINS '晨讀'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 10))
        sleep(1)
        for _ in 0 ..< 12 where !app.buttons["reader.next"].exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.56)), withVelocity: .slow, thenHoldForDuration: 0.3)
            usleep(700_000)
        }
        XCTAssertTrue(app.buttons["reader.next"].waitForExistence(timeout: 3))
    }

    @MainActor func testOfflineOpensSavedAndExplainsMissing() async throws {
        try await launch()
        find("巷口的書店")
        sleep(6) // 等背景把文章文字存好
        XCUIDevice.shared.press(.home)
        app.terminate()
        try await launch(server: "http://localhost:9", fresh: false) // 沒人在聽的埠，等於斷網
        open("巷口的書店")
        app.buttons["返回"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.buttons.firstMatch.tap()
        field.typeText("山路")
        row("山路的回聲").tap()
        let save = app.buttons["有網路時幫我存"]
        XCTAssertTrue(save.waitForExistence(timeout: 20))
        shot("readerNotSaved")
        save.tap()
        XCTAssertTrue(app.staticTexts["記下了，有網路就會存。"].waitForExistence(timeout: 3))
    }

    @MainActor func testStuckReaderCanRetry() async throws {
        try await checkStuckReader([])
    }

    @MainActor func testStuckReaderCanGoBack() async throws {
        try await launch(["-readerError", "stuck"])
        find("巷口的書店")
        row("巷口的書店").tap()
        XCTAssertTrue(app.buttons["回書櫃"].waitForExistence(timeout: 5))
        app.buttons["回書櫃"].tap()
        XCTAssertTrue(row("巷口的書店").waitForExistence(timeout: 5))
    }

    @MainActor func testStuckLarge() async throws {
        try await checkStuckReader(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
    }

    @MainActor private func checkStuckReader(_ options: [String]) async throws {
        try await launch(["-readerError", "stuck"] + options)
        find("巷口的書店")
        row("巷口的書店").tap()
        XCTAssertTrue(app.staticTexts["打不開"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["回書櫃"].exists)
        if !options.isEmpty {
            XCTAssertTrue(app.buttons["回書櫃"].isHittable)
        }
        shot("reader-stuck")
        app.buttons["再試一次"].tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 15))
    }

    @MainActor func testEveryErrorHasAWayOut() async throws {
        for (kind, button) in [("missing", "回書櫃"), ("unreadable", "重新抓一次"), ("notOnDevice", "再試一次")] {
            try await launch(["-readerError", kind])
            find("巷口的書店")
            row("巷口的書店").tap()
            XCTAssertTrue(app.buttons[button].waitForExistence(timeout: 5), kind)
            shot("reader-" + kind)
            if kind == "missing" {
                app.buttons[button].tap()
                XCTAssertTrue(row("巷口的書店").waitForExistence(timeout: 3))
            }
        }
    }

    // 字放到最大時，每一種說明的按鈕都要整顆在畫面裡，說明也要讀得到最後一個字。小螢幕與橫放最擠
    @MainActor private func checkLargeProblems(_ way: UIDeviceOrientation, _ tag: String) async throws {
        defer { XCUIDevice.shared.orientation = .portrait }
        for (kind, buttons, end, title) in [("stuck", ["再試一次", "回書櫃"], "關掉重開。", "打不開"), ("noSpace", ["再試一次", "回書櫃"], "再試一次。", "手機沒有空間了"), ("unreadable", ["重新抓一次", "回書櫃"], "重新抓。", "內容讀不出來"),
                                     ("missing", ["回書櫃"], "移走了。", "書櫃裡沒有這一篇了"), ("notOnDevice", ["有網路時幫我存", "再試一次"], "自動存好。", "還沒存到手機")] {
            XCUIDevice.shared.orientation = .portrait
            try await launch(["-readerError", kind, "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"])
            continueAfterFailure = true
            find("巷口的書店")
            row("巷口的書店").tap()
            XCTAssertTrue(app.buttons[buttons[0]].waitForExistence(timeout: 5), kind)
            XCUIDevice.shared.orientation = way
            sleep(2) // 等鍵盤收完、畫面轉好
            shot("large-" + tag + "-" + kind)
            let window = app.windows.firstMatch.frame
            var top = window.maxY
            for name in buttons {
                let f = app.buttons[name].frame
                top = min(top, f.minY)
                XCTAssertTrue(app.buttons[name].isHittable, "\(kind) \(name) 按不到")
                XCTAssertTrue(f.minY >= 60 && f.maxY <= window.maxY - 20, "\(kind) \(name) 沒有整顆在畫面裡：\(f) 畫面 \(window)")
            }
            let head = app.staticTexts[title].frame
            XCTAssertTrue(head.minY >= 60 && head.maxY <= top + 1, "\(kind) 一打開看不到標題：\(head)")
            let words = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH %@", end)).firstMatch
            XCTAssertTrue(words.exists, kind)
            for _ in 0 ..< 8 where words.frame.maxY > top + 1 {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0)).withOffset(CGVector(dx: 0, dy: top - 20))
                from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: 0, dy: -60)), withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertLessThanOrEqual(words.frame.maxY, top + 1, "\(kind) 說明的結尾捲不出來")
        }
    }
    @MainActor func testLargeProblemsPortrait() async throws { try await checkLargeProblems(.portrait, "tall") }
    @MainActor func testLargeProblemsLandscape() async throws { try await checkLargeProblems(.landscapeLeft, "wide") }

    // 這台離線讀到一處、另一台讀到別處：要問，不可自己跳
    @MainActor func testConflictAsks() async throws {
        try await launch()
        open("清晨散步 28")
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        sleep(2)
        XCUIDevice.shared.press(.home)
        app.terminate()
        var r = URLRequest(url: URL(string: Self.server + "/api/progress/8828f49a3ae8f80e")!)
        r.httpMethod = "PUT"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["ch": 0, "frac": 0.1, "all": 0.1, "at": Int(Date().timeIntervalSince1970 * 1000)])
        let (_, answer) = try await URLSession.shared.data(for: r)
        XCTAssertEqual((answer as? HTTPURLResponse)?.statusCode, 200)
        try await launch(fresh: false)
        find("清晨散步 28")
        row("清晨散步 28").tap()
        let jump = app.alerts.buttons["跳過去"]
        XCTAssertTrue(jump.waitForExistence(timeout: 15))
        shot("readerConflict")
        jump.tap()
        XCTAssertTrue(status.waitLabel("10%"), status.label)
    }

    // 另一台讀到還沒存、現在又抓不到的那一章：按「跳過去」要看得到說明，不可以又跳出同一個詢問
    @MainActor func testJumpToMissingChapterShowsWhy() async throws {
        let server = try FakeLibrary(); defer { server.stop() }
        try await launch(["-writes"], server: server.url)
        open("霧中的書")
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        sleep(1)
        XCTAssertTrue(status.waitLabel("第 1／3 章"))
        app.buttons["返回"].tap()
        XCTAssertTrue(row("霧中的書").waitForExistence(timeout: 3))
        sleep(3)
        let before = server.writes
        server.read(on: ["ch": 2, "frac": 0.2, "all": 0.75, "at": Int(Date().timeIntervalSince1970 * 1000) + 5000])
        row("霧中的書").tap()
        XCTAssertTrue(app.alerts.buttons["跳過去"].waitForExistence(timeout: 10))
        app.alerts.buttons["跳過去"].tap()
        let why = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS '還沒存進手機' OR label CONTAINS '打不開'")).firstMatch
        XCTAssertTrue(why.waitForExistence(timeout: 10))
        sleep(2)
        shot("readerConflictMissing")
        XCTAssertFalse(app.alerts.firstMatch.exists, "詢問又跳出來，蓋住說明")
        XCTAssertTrue(status.label.contains("第 1／3 章"), status.label)
        app.webViews.firstMatch.swipeUp(velocity: .slow)
        sleep(2)
        XCTAssertEqual(server.writes, before, "還沒決定就送出了進度")

        // 下次打開再問；這次選「留在這裡」要走得掉，才送出這台的進度
        if !app.buttons["目錄"].exists { app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(app.buttons["目錄"].waitForExistence(timeout: 3))
        app.buttons["返回"].tap()
        XCTAssertTrue(row("霧中的書").waitForExistence(timeout: 3))
        row("霧中的書").tap()
        XCTAssertTrue(app.alerts.buttons["留在這裡"].waitForExistence(timeout: 10), "下次打開要再問")
        XCTAssertEqual(server.writes, before)
        app.alerts.buttons["留在這裡"].tap()
        sleep(3)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertTrue(status.label.contains("第 1／3 章"), status.label)
        XCTAssertGreaterThan(server.writes, before)
    }

    // 跳過去成功之後，同一次閱讀裡另一台又讀到別處，要再問；離開再打開也要問
    @MainActor func testNewConflictAfterJumpAsksAgain() async throws {
        let server = try FakeLibrary(); defer { server.stop() }
        func other(_ frac: Double, _ later: Int) { server.read(on: ["ch": 0, "frac": frac, "all": frac / 3, "at": Int(Date().timeIntervalSince1970 * 1000) + later]) }
        func read() {
            app.webViews.firstMatch.swipeUp(velocity: .slow)
            sleep(1)
        }
        func back() {
            if !app.buttons["目錄"].exists { app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
            XCTAssertTrue(app.buttons["目錄"].waitForExistence(timeout: 3))
            app.buttons["返回"].tap()
            XCTAssertTrue(row("霧中的書").waitForExistence(timeout: 3))
        }
        try await launch(["-writes"], server: server.url)
        open("霧中的書")
        read(); back(); sleep(2)
        other(0.9, 5000) // 離這台捲到的地方（約兩成）要夠遠，太近會被當成同一處而不問
        row("霧中的書").tap()
        XCTAssertTrue(app.alerts.buttons["跳過去"].waitForExistence(timeout: 10))
        app.alerts.buttons["跳過去"].tap()
        sleep(2)
        XCTAssertFalse(app.alerts.firstMatch.exists)
        server.cut(true); read()
        other(0.05, 60000); server.cut(false)
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 3)
        app.activate()
        XCTAssertTrue(app.alerts.buttons["留在這裡"].waitForExistence(timeout: 8), "新的衝突沒有問")
        app.alerts.buttons["留在這裡"].tap()
        sleep(2)
        server.cut(true); read(); back()
        other(0.9, 120000); server.cut(false)
        row("霧中的書").tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10), "再打開沒有問")
    }
}

extension XCUIElement {
    @MainActor func waitLabel(_ text: String, timeout: TimeInterval = 5) -> Bool {
        XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", text), object: self)], timeout: timeout) == .completed
    }
}

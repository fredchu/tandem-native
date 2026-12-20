import XCTest

// 外觀用示範資料（不出聲）；testReaderBar 與 RealSound 開頭的連示範伺服器，真的播
nonisolated final class PlayerTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ options: [String], demo: Bool = true) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = (demo ? ["-demo"] : ["-server", ReaderTests.server]) + ["-fresh", "-playing", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    // 大字級時一頁只有一兩列，可能被迷你播放器蓋住，往上推到露出來
    @MainActor private func playable() -> XCUIElement? {
        for _ in 0 ..< 8 {
            let floor = app.buttons["mini.open"].frame.minY
            if let b = app.buttons.matching(identifier: "row.play").allElementsBoundByIndex.first(where: { $0.label.hasPrefix("播放") && $0.isHittable && $0.frame.maxY < floor }) { return b }
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.6)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.4)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        return nil
    }
    @MainActor private var playKey: XCUIElement { app.buttons["player.play"] }

    // 點迷你播放器放大，往下拉收回；拉一半放開要能反悔
    @MainActor func testGrowAndPullBack() {
        launch([])
        let mini = app.buttons["mini.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        shot("miniExpanded")
        mini.tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 3))
        sleep(1)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.16)), withVelocity: .slow, thenHoldForDuration: 0.6)
        sleep(1)
        XCTAssertTrue(playKey.isHittable, "只拉一點點，放開要彈回去")
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
        XCTAssertTrue(playKey.waitForNonExistence(timeout: 3), "往下拉要收回")
        XCTAssertTrue(mini.isHittable)
    }

    // 大字級按住暫停、快轉會放大顯示，選單改從標題打開；平常字級按哪裡都是選單。有沒有放大要看按住時拍的圖
    @objc @MainActor private func snap(_ name: NSString) { shot(name as String) }
    @MainActor func testMiniHold() {
        for (size, name) in [("L", "plain"), ("AccessibilityXXXL", "huge")] {
            for key in ["mini.open", "暫停", "快轉 30 秒"] {
                launch(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategory" + size])
                let button = app.buttons[key].firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 5))
                sleep(1)
                if key == "mini.open" { shot("mini-\(name)-rest") }
                perform(#selector(snap(_:)), with: "mini-\(name)-\(key)-hold" as NSString, afterDelay: 2.2, inModes: [.common])
                button.press(forDuration: 3)
                sleep(1)
                XCTAssertEqual(app.buttons["停止播放"].exists, name == "plain" || key == "mini.open", "\(name) \(key)")
                XCTAssertTrue(app.buttons["暫停"].exists, "按住不可以誤按：\(name) \(key)")
                XCTAssertFalse(playKey.exists, "按住不可以誤開：\(name) \(key)")
                if name == "huge", key == "暫停" {
                    button.tap()
                    XCTAssertTrue(app.buttons["播放"].waitForExistence(timeout: 3), "放大看過之後，點一下照樣暫停")
                    app.buttons["mini.open"].tap()
                    XCTAssertTrue(playKey.waitForExistence(timeout: 3), "大字級點標題照樣打開大播放畫面")
                }
            }
        }
    }

    @MainActor func testMiniJoinsTabBar() {
        launch([])
        let mini = app.buttons["mini.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        for tab in ["在讀", "文章", "書"] {
            app.tabBars.buttons[tab].tap()
            sleep(1)
            let wide = mini.frame.width
            app.swipeUp()
            sleep(1)
            if tab == "文章" { shot("miniInline") }
            XCTAssertTrue(mini.isHittable, tab)
            XCTAssertLessThan(mini.frame.width, wide, tab)
            // 往回滑何時展開由系統決定（快滑到頂才會），點縮小的圓鈕則一定展開
            app.tabBars.buttons[tab].tap()
            for _ in 0 ..< 15 where abs(mini.frame.width - wide) > 1 { usleep(200_000) }
            XCTAssertEqual(mini.frame.width, wide, accuracy: 1, "\(tab)：點圓鈕要展開")
        }
        // 換到隔壁分組，跟著的清單也要換
        app.tabBars.buttons["文章"].tap()
        sleep(1)
        app.swipeLeft()
        sleep(1)
        let wide = mini.frame.width
        app.swipeUp()
        sleep(1)
        XCTAssertLessThan(mini.frame.width, wide, "換組之後")
    }

    // 狀態剛變就放大：換項目、暫停、換分頁、併在分頁列裡、連續開關。放大與收回都要正常
    @MainActor func testGrowRightAfterChanges() {
        launch([])
        let mini = app.buttons["mini.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 5))
        func openAndClose(_ name: String) {
            mini.tap()
            XCTAssertTrue(playKey.waitForExistence(timeout: 3), name)
            sleep(1)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
            XCTAssertTrue(playKey.waitForNonExistence(timeout: 3), name)
            sleep(1)
            XCTAssertTrue(mini.isHittable, "\(name)：收回後迷你播放器要還在")
        }
        app.tabBars.buttons["聽"].tap()
        openAndClose("剛換分頁")
        playable()!.tap()
        openAndClose("剛換項目")
        app.buttons.matching(NSPredicate(format: "label == '暫停'")).firstMatch.tap()
        openAndClose("剛暫停")
        app.swipeUp()
        openAndClose("併在分頁列裡")
        for n in 1 ... 5 { openAndClose("連續第 \(n) 次") }
    }

    @MainActor private var marked: XCUIElement { app.scrollViews.firstMatch.buttons.matching(NSPredicate(format: "selected == true")).firstMatch }
    @MainActor func testNowPlayingLooks() {
        for (options, name) in [([], "nowPlaying"), (["-nocues"], "nowPlayingNoCues"), (["-scrubbing"], "nowPlayingScrub"), (["-sleeping"], "nowPlayingSleep")] {
            launch(["-nowPlaying", "-paused"] + options)
            XCTAssertTrue(playKey.waitForExistence(timeout: 5))
            sleep(1)
            shot(name)
            XCTAssertTrue(playKey.isHittable, name)
            for b in ["速度", "睡眠定時", "章節", "player.skip-15", "player.skip30"] { XCTAssertTrue(app.buttons[b].isHittable, "\(name) \(b)") }
            XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == '輸出裝置'")).firstMatch.exists, name)
            XCTAssertLessThanOrEqual(app.buttons["章節"].frame.maxY, app.frame.maxY)
            if name != "nowPlayingNoCues" { XCTAssertTrue(marked.exists, "\(name) 要看得出停在哪一句") }
        }
    }

    // 自己滑開就不跟了，按一下回來
    @MainActor func testScrollAwayAndReturn() {
        launch(["-nowPlaying", "-paused"])
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        sleep(1)
        app.scrollViews.firstMatch.swipeUp()
        let back = app.buttons["回到正在唸的地方"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        shot("nowPlayingAway")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
    }

    @MainActor func testDragTimeThenGoBack() {
        launch(["-nowPlaying", "-paused"])
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        sleep(1)
        let before = slider.value as? String
        slider.adjust(toNormalizedSliderPosition: 0.8)
        let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '回到剛才的位置'")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        XCTAssertNotEqual(slider.value as? String, before)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        XCTAssertEqual(slider.value as? String, before)
    }

    // 列上的播放鍵在原地播，不離開清單
    @MainActor func testRowPlaysInPlace() {
        launch([])
        app.tabBars.buttons["聽"].tap()
        let play = playable()!
        let title = String(play.label.dropFirst(3))
        play.tap()
        XCTAssertTrue(app.buttons["暫停 \(title)"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.buttons["mini.open"].label.contains(title))
        shot("rowPlaying")
    }

    // 閱讀畫面的底部工具列接手；從那裡也能放大
    @MainActor func testReaderBar() async throws {
        let up = try? await URLSession.shared.data(from: URL(string: ReaderTests.server + "/api/library")!)
        try XCTSkipIf(up == nil, "示範伺服器沒開")
        launch([], demo: false)
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap(); field.typeText("港邊的一日\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let play = app.buttons["reader.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        sleep(2)
        shot("readerSound")
        XCTAssertFalse(app.buttons["mini.open"].exists && app.buttons["mini.open"].isHittable, "不能同時有兩個播放鍵")
        app.buttons["reader.sound"].tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 3))
        sleep(1)
        shot("readerToNowPlaying")
        // 收回來還在閱讀畫面，底部那排還在，迷你播放器不會冒出來
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
        XCTAssertTrue(playKey.waitForNonExistence(timeout: 3))
        XCTAssertTrue(play.isHittable)
        XCTAssertFalse(app.buttons["mini.open"].exists && app.buttons["mini.open"].isHittable)
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 3), "離開閱讀，迷你播放器要回來")
    }

    @MainActor private func openBook(_ title: String, _ options: [String] = [], fresh: Bool = true) async throws {
        let up = try? await URLSession.shared.data(from: URL(string: ReaderTests.server + "/api/library")!)
        try XCTSkipIf(up == nil, "示範伺服器沒開")
        continueAfterFailure = false
        let app = self.app // 每次取都是新的一份，參數要設在同一份上
        app.launchArguments = ["-server", ReaderTests.server, fresh ? "-fresh" : "-keep", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        app.tabBars.buttons["聽"].tap()
        XCTAssertTrue(app.buttons["播放 \(title)"].firstMatch.waitForExistence(timeout: 20))
    }
    @MainActor private var seconds: Int { // 滑桿唸的時間，例如「1分鐘 5秒，全長 …」
        let words = (app.sliders.firstMatch.value as? String ?? "").components(separatedBy: "，")[0]
        func n(_ unit: String) -> Int { words.range(of: "[0-9]+(?=\\s*\(unit))", options: .regularExpression).flatMap { Int(words[$0]) } ?? 0 }
        return n("小時") * 3600 + n("分") * 60 + n("秒")
    }

    // 真的播：按列上的鍵，時間要自己往前走；暫停就停；關掉重開記得位置、而且是暫停
    @MainActor func testRealSoundPlaysPausesAndIsRemembered() async throws {
        try await openBook("港邊的一日")
        app.buttons["播放 港邊的一日"].firstMatch.tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 5))
        app.buttons["mini.open"].tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        sleep(2)
        let a = seconds
        sleep(6)
        let b = seconds
        XCTAssertTrue((4 ... 9).contains(b - a), "六秒走了 \(b - a) 秒")
        app.buttons["player.skip30"].tap()
        sleep(2)
        XCTAssertGreaterThan(seconds, b + 25)
        shot("realNowPlaying")
        playKey.tap()
        sleep(1)
        XCTAssertEqual(playKey.label, "播放")
        let stopped = seconds
        sleep(3)
        XCTAssertEqual(seconds, stopped, "暫停了還在走")
        app.terminate()
        try await openBook("山路的回聲", fresh: false)
        let mini = app.buttons["mini.open"]
        XCTAssertTrue(mini.waitForExistence(timeout: 10), "重開要記得上次聽的")
        XCTAssertTrue(mini.label.contains("港邊的一日"))
        mini.tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        XCTAssertEqual(playKey.label, "播放", "重開不可以自己出聲")
        XCTAssertEqual(Double(seconds), Double(stopped), accuracy: 2)
    }

    // 放不出來、被打斷、準備中：說清楚，而且播放鍵還能按
    @MainActor func testSoundTroubleLooks() {
        // 章頭第一句也要看得清楚，不可以被上緣淡掉
        launch(["-nowPlaying", "-paused", "-chapterStart"])
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        sleep(1)
        let line = app.scrollViews.firstMatch.buttons.matching(NSPredicate(format: "selected == true")).firstMatch, box = app.scrollViews.firstMatch.frame
        XCTAssertEqual(line.frame.midY, box.midY, accuracy: 60)
        shot("sound-chapterStart")
        for (state, words) in [("failed", "沒有網路"), ("interrupted", "被打斷"), ("preparing", "準備中")] {
            launch(["-nowPlaying", "-phase", state])
            XCTAssertTrue(playKey.waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch.waitForExistence(timeout: 3), state)
            sleep(1)
            shot("sound-" + state)
            XCTAssertTrue(playKey.isHittable, state)
            XCTAssertTrue(marked.exists, "\(state) 要看得出停在哪一句")
        }
        launch(["-phase", "failed"])
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["mini.open"].label.contains("沒網路，聲音沒存"))
        shot("sound-failedMini")
    }

    // 另一台聽得比較新：清單上播、或打開「正在聽」都會問，選了就不再問
    @MainActor func testSoundConflictAsksOnce() {
        for (place, options) in [("清單", []), ("正在聽", ["-nowPlaying"])] as [(String, [String])] {
            launch(["-soundConflict"] + options)
            XCTAssertTrue(app.alerts["另一台聽到別的地方"].waitForExistence(timeout: 5), place)
            shot("sound-conflict")
            app.alerts.buttons["留在這裡"].tap()
            XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 3), place)
        }
    }

    // 跟讀：捲走會出現「回到正在唸的地方」，按了就回來；點一句可以從那裡開始唸
    @MainActor func testFollowInReader() async throws {
        try await openBook("港邊的一日")
        let app = self.app
        app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch.tap()
        let play = app.buttons["reader.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        // 還沒播就點第四句：先問，不會自己出聲
        let line = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS '竹籃'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        line.tap()
        let here = app.buttons["reader.fromHere"]
        XCTAssertTrue(here.waitForExistence(timeout: 3))
        XCTAssertEqual(play.label, "播放")
        shot("readerFromHere")
        here.tap()
        XCTAssertTrue(here.waitForNonExistence(timeout: 2))
        for _ in 0 ..< 10 where play.label != "暫停" { usleep(300_000) }
        XCTAssertEqual(play.label, "暫停")
        sleep(2)
        shot("readerFollowing")
        app.buttons["reader.sound"].tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 3))
        sleep(1)
        XCTAssertGreaterThan(seconds, 8, "要從點的那一句開始，不是從頭")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "selected == true")).firstMatch.exists || app.buttons.matching(NSPredicate(format: "selected == true")).firstMatch.exists)
    }

    // 內文要長到捲得走才測得到，所以用最大的字
    @MainActor func testScrollAwayInReader() async throws {
        try await openBook("港邊的一日", ["-bigText"])
        let app = self.app
        app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch.tap()
        let play = app.buttons["reader.play"]
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        sleep(3)
        app.webViews.firstMatch.swipeUp()
        let back = app.buttons["reader.back"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        shot("readerAway")
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
    }

    // 存音檔：看得到進度、可以取消；存好能移除，文字還在。要開慢速代理（PORT=18779 UPSTREAM=18772 CUT=0 PAUSE=700 Tools/demo/cut.mjs）
    @MainActor func testDownloadRingCancelAndRemove() async throws {
        let slow = "http://localhost:18779"
        let up = try? await URLSession.shared.data(from: URL(string: slow + "/api/library")!)
        try XCTSkipIf(up == nil, "慢速代理沒開")
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", slow, "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["聽"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        func pick(_ name: String) {
            row.press(forDuration: 1.2)
            XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 4), name)
            app.buttons[name].firstMatch.tap()
        }
        pick("存到手機")
        let ring = app.buttons["row.download"].firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 10))
        sleep(2)
        if ring.frame.maxY > app.tabBars.firstMatch.frame.minY { app.swipeUp() } // 字最大時那一列在分頁列底下
        sleep(1)
        XCTAssertLessThan(ring.frame.maxY, app.tabBars.firstMatch.frame.minY)
        shot("rowDownload")
        ring.tap()
        XCTAssertTrue(ring.waitForNonExistence(timeout: 3), "按一下要取消")
        XCTAssertTrue(app.buttons["播放 港邊的一日"].firstMatch.waitForExistence(timeout: 2))
        pick("存音檔到手機")
        XCTAssertTrue(ring.waitForExistence(timeout: 5))
        XCTAssertTrue(ring.waitForNonExistence(timeout: 90), "要存得完")
        pick("移除音檔")
        sleep(1)
        row.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["存音檔到手機"].firstMatch.waitForExistence(timeout: 4), "移除後只少音檔，文字仍留著")
        XCTAssertTrue(app.buttons["不用一直留著"].firstMatch.exists)
    }

    // 回到主畫面，播放位置要繼續前進
    @MainActor func testKeepsGoingInBackground() async throws {
        try await openBook("港邊的一日")
        let app = self.app
        app.buttons["播放 港邊的一日"].firstMatch.tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 5))
        app.buttons["mini.open"].tap()
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        sleep(2)
        let before = seconds
        XCUIDevice.shared.press(.home)
        sleep(12)
        app.activate()
        XCTAssertTrue(playKey.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(seconds, before + 10)
        XCTAssertEqual(playKey.label, "暫停")
    }
}

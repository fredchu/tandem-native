import XCTest

// 聲音畫面原型：假的播放狀態，不出聲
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
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["mini.open"].waitForExistence(timeout: 3), "離開閱讀，迷你播放器要回來")
    }
}

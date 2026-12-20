import XCTest

// 「正在聽」橫放：左邊句子、右邊按鍵。示範資料，不出聲
nonisolated final class PlayerLandscapeTests: XCTestCase {
    private static let huge = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
    private static let error = ["-phase", "failed"]
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var sentences: XCUIElementQuery { app.scrollViews.firstMatch.buttons }
    @MainActor private var marked: XCUIElement { sentences.matching(NSPredicate(format: "selected == true")).firstMatch }

    override func tearDown() async throws { await MainActor.run { XCUIDevice.shared.orientation = .portrait } }

    @MainActor private func open(_ name: String, _ options: [String] = [], turn: Bool = true) {
        continueAfterFailure = true
        let app = self.app
        app.launchArguments = ["-demo", "-fresh", "-playing", "-paused", "-nowPlaying", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        XCTAssertTrue(app.buttons["player.play"].waitForExistence(timeout: 15))
        sleep(1)
        shot("portrait-" + name)
        if turn { rotate(); shot("landscape-" + name) }
    }
    @MainActor private func rotate() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in MainActor.assumeIsolated { XCUIApplication().frame.width > XCUIApplication().frame.height } }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 5), .completed)
        sleep(1)
    }
    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }

    // 句子區上下會淡掉（上 22%、下 12%），中間才算看得到
    @MainActor private func clear() -> ClosedRange<CGFloat> {
        let f = app.scrollViews.firstMatch.frame
        return (f.minY + f.height * 0.22) ... (f.minY + f.height * 0.88)
    }
    @MainActor private func inside(_ name: String) {
        let screen = app.frame
        for b in ["更多", "速度", "睡眠定時", "章節", "player.skip-15", "player.play", "player.skip30"] {
            let f = app.buttons[b].frame
            XCTAssertTrue(screen.contains(f), "\(name) \(b) 超出螢幕 \(f)")
            XCTAssertTrue(app.buttons[b].isHittable, "\(name) \(b) 按不到")
        }
        // 各排不可以疊在一起
        let slider = app.sliders.firstMatch.frame, play = app.buttons["player.play"].frame
        XCTAssertLessThanOrEqual(app.buttons["更多"].frame.maxY, slider.minY, name)
        XCTAssertLessThanOrEqual(slider.maxY, play.minY, name)
        XCTAssertLessThanOrEqual(play.maxY, app.buttons["章節"].frame.minY + 1, name)
    }

    @MainActor func testSentenceAndNext() {
        open("sentences")
        inside("一般")
        let now = marked.frame, zone = clear()
        XCTAssertTrue(zone.contains(now.minY) && zone.contains(now.maxY), "正在唸的 \(now) 不在 \(zone)")
        let next = sentences.allElementsBoundByIndex.map(\.frame).filter { $0.minY >= now.maxY }.min { $0.minY < $1.minY }
        XCTAssertNotNil(next)
        if let next { XCTAssertTrue(zone.contains(next.maxY), "下一句 \(next) 不在 \(zone)") }
    }

    @MainActor func testHugeText() {
        open("huge", Self.huge)
        inside("特大字")
        let now = marked.frame, zone = clear()
        XCTAssertTrue(zone.contains(now.minY) && zone.contains(now.maxY), "正在唸的 \(now) 不在 \(zone)")
    }

    @MainActor func testNoCues() {
        open("nocues", ["-nocues"])
        inside("沒字幕")
        XCTAssertGreaterThanOrEqual(app.staticTexts["漁港的早晨"].firstMatch.frame.minY, 0)
    }

    // 右邊最擠的時候：特大字，加上錯誤說明、睡眠定時
    @MainActor func testCrowded() {
        open("crowded", Self.huge + Self.error + ["-sleeping"])
        inside("最擠")
    }
    // 最長的定時字，看圖確認沒有被切掉。橫放的選單要捲才看得到這一項，所以先直放選好
    @MainActor func testLongestSleepLabel() {
        open("sleep", Self.huge, turn: false)
        app.buttons["睡眠定時"].tap()
        app.buttons["這章唸完"].tap()
        rotate()
        shot("landscape-chapterEnd")
        inside("這章唸完")
        XCTAssertEqual(app.buttons["睡眠定時"].value as? String, "這章唸完")
    }
    @MainActor func testCrowdedNoCues() {
        open("crowded-nocues", Self.huge + Self.error + ["-nocues"])
        inside("最擠沒字幕")
    }

    // 自己滑開以後轉向，不可以偷偷跳回去
    @MainActor func testRotationKeepsPlace() {
        open("away", turn: false)
        app.scrollViews.firstMatch.swipeUp()
        let back = app.buttons["回到正在唸的地方"]
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        rotate()
        shot("landscape-away")
        XCTAssertTrue(back.exists)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("portrait-again")
        XCTAssertTrue(marked.isHittable)
    }

    // 問要不要跳過去時，兩台的位置都要寫，才有得比
    @MainActor func testConflictSaysBothPlaces() {
        open("conflict", ["-soundConflict"], turn: false)
        let ask = app.alerts["另一台聽到別的地方"]
        XCTAssertTrue(ask.waitForExistence(timeout: 8))
        shot("conflict-ask")
        let words = ask.staticTexts.allElementsBoundByIndex.map(\.label).joined()
        XCTAssertTrue(words.contains("這台") && words.contains("整本的 42%"), words)
        XCTAssertTrue(words.contains("整本的 66%"), words)
    }

    // 暫停時，章節清單不可以說「播放中」
    @MainActor func testChapterMarkFollowsState() {
        open("chapters", turn: false)
        app.buttons["章節"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        sleep(1)
        shot("chapters-paused")
        let row = { (w: String) in XCUIApplication().buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS ':'", w)).firstMatch }
        XCTAssertTrue(row("暫停").exists)
        XCTAssertFalse(row("播放中").exists)
    }
}

import XCTest

// 播放畫面的邊角。要連示範站的幾項：PORT=18794 sh Tools/demo/run.sh，而且要從同一個工作樹開。沒開就跳過，不算過。
nonisolated final class PlayerEdgeTests: XCTestCase {
    static let server = "http://localhost:18794"
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private func launch(_ options: [String]) {
        let app = self.app
        app.launchArguments = ["-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func needsServer() async throws {
        let ok = try? await URLSession.shared.data(from: URL(string: Self.server + "/api/library")!)
        try XCTSkipIf(ok == nil, "示範伺服器沒開")
    }
    @MainActor private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = "air-" + name; a.lifetime = .keepAlways
        add(a)
    }
    @MainActor private var seconds: Int {
        let words = (app.sliders.firstMatch.value as? String ?? "").components(separatedBy: "，")[0]
        func n(_ unit: String) -> Int { words.range(of: "[0-9]+(?=\\s*\(unit))", options: .regularExpression).flatMap { Int(words[$0]) } ?? 0 }
        return n("小時") * 3600 + n("分") * 60 + n("秒")
    }
    // 按住快轉再滑開放掉，下一次點不可以沒反應
    @MainActor func testHoldThenSlideOff() {
        launch(["-demo", "-playing", "-nowPlaying", "-paused"])
        let skip = app.buttons["player.skip30"]
        XCTAssertTrue(skip.waitForExistence(timeout: 5))
        sleep(1)
        let a = seconds
        skip.tap(); sleep(1)
        let b = seconds
        XCTAssertEqual(b - a, 30, accuracy: 2)
        skip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)), withVelocity: .fast, thenHoldForDuration: 0.1)
        sleep(1)
        let c = seconds
        skip.tap(); sleep(1)
        let d = seconds
        XCTAssertEqual(d - c, 30, accuracy: 2)
    }
    // 只有一章的聲音，睡眠定時要會倒數
    @MainActor func testSleepCountsDown() async throws { try await countsDown(playing: false) }
    @MainActor func testSleepCountsDownWhilePlaying() async throws { try await countsDown(playing: true) }
    @MainActor private func countsDown(playing: Bool) async throws {
        try await needsServer()
        launch(["-server", Self.server])
        app.tabBars.buttons["聽"].tap()
        let play = app.buttons["播放 夜車廣播"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        app.buttons["mini.open"].tap()
        let sleeper = app.buttons["睡眠定時"]
        XCTAssertTrue(sleeper.waitForExistence(timeout: 5))
        if !playing { app.buttons["player.play"].tap() }
        sleep(1)
        sleeper.tap()
        app.buttons["15 分"].tap()
        sleep(1)
        XCTAssertEqual(sleeper.value as? String, "15 分")
        sleep(70)
        shot("sleep")
        XCTAssertEqual(sleeper.value as? String, "14 分")
    }
    // 「回到剛才的位置」只放六秒。六秒內收起來，之後再打開不可以又出現
    @MainActor func testReturnPointDoesNotComeBack() {
        launch(["-demo", "-playing", "-nowPlaying", "-paused"])
        let slider = app.sliders.firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        sleep(1)
        slider.adjust(toNormalizedSliderPosition: 0.8)
        let back = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '回到剛才的位置'")).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.8)))
        XCTAssertTrue(app.buttons["player.play"].waitForNonExistence(timeout: 3))
        sleep(15)
        app.buttons["mini.open"].tap()
        XCTAssertTrue(app.buttons["player.play"].waitForExistence(timeout: 3))
        sleep(1)
        shot("return")
        XCTAssertFalse(back.exists)
    }
    // 正在讀的文章在伺服器上換了新版，回到清單後，迷你播放器要回來
    @MainActor func testMiniReturnsAfterNewVersion() async throws { try await mini(change: true) }
    @MainActor func testMiniReturnsWithoutChange() async throws { try await mini(change: false) }
    @MainActor private func mini(change: Bool) async throws {
        continueAfterFailure = false
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../build/demo-18794/.data/books/播放換版.md").standardizedFileURL
        func rescan() async throws {
            var r = URLRequest(url: URL(string: Self.server + "/api/rescan")!)
            r.httpMethod = "POST"
            _ = try await URLSession.shared.data(for: r)
            for _ in 0 ..< 60 {
                try await Task.sleep(for: .milliseconds(300))
                let (d, _) = try await URLSession.shared.data(from: URL(string: Self.server + "/api/status")!)
                if String(decoding: d, as: UTF8.self).contains("\"running\":false") { return }
            }
        }
        try await needsServer()
        try XCTSkipIf(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path), "示範站不是從這個工作樹開的")
        let body = String(repeating: "河邊的燈一盞一盞亮起來。\n\n", count: 40)
        try ("# 播放換版\n\n" + body).write(to: file, atomically: true, encoding: .utf8)
        try await rescan()
        launch(["-server", Self.server])
        app.tabBars.buttons["聽"].tap()
        let play = app.buttons["播放 港邊的一日"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        sleep(3)
        XCTAssertTrue(app.buttons["mini.open"].exists)
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        field.tap(); field.typeText("播放換版\n")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '播放換版'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 15))
        if change { try ("# 播放換版\n\n前面多了一段。\n\n" + body).write(to: file, atomically: true, encoding: .utf8) }
        try await rescan()
        XCUIDevice.shared.press(.home)
        sleep(2)
        app.activate() // 回到前景會更新書目
        sleep(8)
        app.navigationBars.buttons.firstMatch.tap()
        sleep(3)
        shot("mini-after-new-version")
        let there = app.buttons["mini.open"].exists
        try FileManager.default.removeItem(at: file)
        try await rescan()
        XCTAssertTrue(there, "迷你播放器不見了")
    }
}

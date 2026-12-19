import XCTest

// 審播放器：按住跳章後，原地放手與滑開放手都只能跳一章，接著點一下要跳 30 秒
nonisolated final class HoldReviewTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var seconds: Int {
        let words = (app.sliders.firstMatch.value as? String ?? "").components(separatedBy: "，")[0]
        func n(_ unit: String) -> Int { words.range(of: "[0-9]+(?=\\s*\(unit))", options: .regularExpression).flatMap { Int(words[$0]) } ?? 0 }
        return n("小時") * 3600 + n("分") * 60 + n("秒")
    }
    @MainActor private func open() {
        let app = self.app
        app.launchArguments = ["-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW", "-demo", "-playing", "-nowPlaying", "-paused"]
        app.launch()
        XCTAssertTrue(app.buttons["player.skip30"].waitForExistence(timeout: 5))
        sleep(1)
    }
    // 示範書每章 40 秒
    @MainActor func testHoldThenRelease() {
        open()
        for (id, way) in [("player.skip30", 1), ("player.skip-15", -1), ("player.skip30", 1)] {
            let before = seconds
            app.buttons[id].press(forDuration: 1)
            usleep(700_000)
            let after = seconds
            XCTAssertEqual(after / 40 - before / 40, way, "\(id) 從 \(before) 到 \(after)，應該剛好差一章")
            XCTAssertEqual(after % 40, 0, accuracy: 2, "\(id) 應該停在章的開頭，到了 \(after)")
            let step = id == "player.skip30" ? 30 : -15
            app.buttons[id].tap()
            usleep(700_000)
            XCTAssertEqual(seconds - after, step, accuracy: 2, "接著點一下")
        }
    }
    // 連點三下，每一下都要算
    @MainActor func testQuickTaps() {
        open()
        let a = seconds
        for _ in 0..<3 { app.buttons["player.skip30"].tap() }
        sleep(1)
        XCTAssertEqual(seconds - a, 90, accuracy: 2)
    }
    // 往下拉收起播放畫面：同樣的手勢，分別從標題列與快轉鍵開始，各試快慢兩種。句子清單裡不測：那裡清單自己也會捲，誰先搶到不一定
    @MainActor private func pull(fromSkip: Bool, _ speed: XCUIGestureVelocity) {
        open()
        let start = fromSkip ? app.buttons["player.skip30"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            : app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 300)), withVelocity: speed, thenHoldForDuration: 0)
        XCTAssertTrue(app.buttons["player.play"].waitForNonExistence(timeout: 3))
    }
    @MainActor func testPullBlankFast() { pull(fromSkip: false, .fast) }
    @MainActor func testPullBlankDefault() { pull(fromSkip: false, .default) }
    @MainActor func testPullSkipFast() { pull(fromSkip: true, .fast) }
    @MainActor func testPullSkipDefault() { pull(fromSkip: true, .default) }
}

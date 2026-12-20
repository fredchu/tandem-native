import XCTest

// 翻頁與直排時，內文中間左右滑只翻頁，不離開文章；捲動時照系統，中間往右滑可以返回。
// 連本機示範伺服器：PORT=18772 Tools/demo/run.sh
nonisolated final class SwipeStaysTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }
    @MainActor private var status: XCUIElement { app.buttons["reader.status"] }
    @MainActor private var list: XCUIElement { app.searchFields.firstMatch }

    @MainActor private func open() {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-bigText", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        list.tap()
        list.typeText("清晨散步 29")
        again()
    }
    @MainActor private func again() {
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
    }
    @MainActor private func choose(_ picker: String, _ value: String) {
        showBars()
        app.buttons["顯示設定"].tap()
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", picker)).firstMatch
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 4))
        for _ in 0 ..< 4 where !(button.exists && button.isHittable) { app.collectionViews.firstMatch.swipeUp() }
        button.tap()
        app.buttons[value].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["完成"].waitForNonExistence(timeout: 4))
        sleep(1)
    }
    @MainActor private func showBars() {
        if !app.buttons["顯示設定"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["顯示設定"].waitForExistence(timeout: 4))
    }
    @MainActor private func hideBars() {
        if app.buttons["顯示設定"].exists { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap() }
        XCTAssertTrue(app.buttons["顯示設定"].waitForNonExistence(timeout: 4))
        sleep(1)
    }
    @MainActor private var percent: Int {
        showBars()
        return status.label.firstMatch(of: /([0-9]+)%/).flatMap { Int($0.1) } ?? -1
    }
    // 系統內建的滑動：從內文中間甩出去。自己算座標拖的話，放手前會慢下來，系統的返回會彈回去，測不到
    @MainActor private func swipe(_ way: Double, _ speed: XCUIGestureVelocity) {
        way > 0 ? web.swipeRight(velocity: speed) : web.swipeLeft(velocity: speed)
        usleep(900_000)
    }
    @MainActor private func stays(_ note: String) {
        XCTAssertFalse(list.exists, note + "：離開文章了")
        XCTAssertTrue(web.exists, note + "：內文不見了")
    }
    @MainActor private func edgeBack() {
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(list.waitForExistence(timeout: 5), "從最左邊滑要回清單")
    }

    @MainActor private func pages(_ speed: XCUIGestureVelocity) {
        open()
        choose("閱讀方式", "單欄翻頁")
        var seen = [percent]
        for _ in 0 ..< 3 { swipe(-1, speed); seen.append(percent) }
        XCTAssertEqual(seen, Array(Set(seen)).sorted(), "往前三次，每次要前進")
        // 收放列會重排，頁的邊界不一定跟去程一樣，所以看每次有沒有往回、最後有沒有回到開頭
        for n in 1 ... 3 {
            swipe(1, speed)
            stays("往回第 \(n) 次")
            seen.append(percent)
            XCTAssertLessThan(seen[seen.count - 1], seen[seen.count - 2], "往回第 \(n) 次，一路是 \(seen)")
        }
        print("PAGES \(seen)")
        XCTAssertLessThanOrEqual(seen.last!, 1, "回到第一頁，一路是 \(seen)")
        for n in 1 ... 2 { swipe(1, speed); stays("第一頁再往右滑第 \(n) 次") }
    }
    @MainActor private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "page-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
    @MainActor private func bars(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        defer { XCUIDevice.shared.orientation = .portrait }
        let tag = orientation == .portrait ? "portrait" : "landscape"
        open()
        choose("閱讀方式", "單欄翻頁")
        XCTAssertTrue(app.buttons["顯示設定"].exists)
        keep(tag + "-open")
        let card = web.frame
        for (step, way) in [-1.0, -1, 1, 1].enumerated() {
            swipe(way, .fast)
            XCTAssertFalse(app.buttons["顯示設定"].exists)
            XCTAssertEqual(web.frame, card)
            if step == 0 { keep(tag + "-forward") }
        }
        keep(tag + "-turned")
        let line = web.staticTexts.firstMatch
        let text = line.label, frame = line.frame
        showBars()
        XCTAssertEqual(line.label, text)
        XCTAssertEqual(line.frame, frame)
        XCTAssertEqual(web.frame, card)
        keep(tag + "-shown")
        hideBars()
        XCTAssertEqual(line.frame, frame)
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["顯示設定"].waitForExistence(timeout: 4))
        web.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["顯示設定"].waitForNonExistence(timeout: 4))
    }
    @MainActor func testFixedPortrait() { bars(.portrait) }
    @MainActor func testFixedLandscape() { bars(.landscapeLeft) }
    @MainActor private func audioBars(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        defer { XCUIDevice.shared.orientation = .portrait }
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-bigText", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["聽"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '港邊的一日' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        choose("閱讀方式", "單欄翻頁")
        let play = app.buttons["reader.play"]
        play.tap()
        swipe(-1, .fast)
        XCTAssertTrue(play.isHittable)
        XCTAssertFalse(app.buttons["顯示設定"].exists)
        XCTAssertEqual(play.label, "暫停")
        keep(orientation == .portrait ? "portrait-playing" : "landscape-playing")
        play.tap()
        swipe(1, .fast)
        XCTAssertTrue(play.isHittable)
        XCTAssertEqual(play.label, "播放")
        XCTAssertFalse(app.buttons["顯示設定"].exists)
    }
    @MainActor func testAudioPortrait() { audioBars(.portrait) }
    @MainActor func testAudioLandscape() { audioBars(.landscapeLeft) }

    @MainActor func testPagesFast() { pages(.fast) }
    @MainActor func testPagesSlow() { pages(400) }

    // 慢到不算翻頁，也不可以離開；兩條列收起來時也一樣；最左邊滑回清單要留著
    @MainActor func testPagesBarsHidden() {
        open()
        choose("閱讀方式", "單欄翻頁")
        hideBars()
        for speed in [XCUIGestureVelocity.fast, 400, 120] { for _ in 0 ..< 2 { swipe(1, speed); stays("列收起來") } }
        edgeBack()
    }
    @MainActor func testVertical() {
        open()
        choose("書寫方向", "直排")
        for speed in [XCUIGestureVelocity.fast, 400] { for way in [1.0, 1, 1, -1, -1, -1, -1, -1] { swipe(way, speed); stays("直排") } }
        edgeBack()
    }
    // 捲動：中間往右滑照系統返回。翻頁中途改成捲動，要馬上跟著變；離開再進來也對
    @MainActor func testScrollStillGoesBack() {
        open()
        swipe(1, .fast)
        XCTAssertTrue(list.waitForExistence(timeout: 5), "捲動時中間往右滑要能返回")
        again()
        edgeBack()
        again()
        choose("閱讀方式", "單欄翻頁")
        swipe(-1, .fast); swipe(1, .fast); swipe(1, .fast)
        stays("改成翻頁")
        choose("閱讀方式", "捲動")
        showBars()
        swipe(1, .fast)
        XCTAssertTrue(list.waitForExistence(timeout: 5), "改回捲動，中間往右滑要能返回")
    }
    // 換下一篇是原地換，換完一樣要留在文章裡，最左邊也要能回清單
    @MainActor func testNextArticleStays() {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["文章"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        choose("閱讀方式", "單欄翻頁")
        let next = app.buttons["reader.next"]
        for _ in 0 ..< 12 where !next.exists { swipe(-1, .fast); showBars() }
        next.tap()
        XCTAssertTrue(next.waitForNonExistence(timeout: 5))
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        for n in 1 ... 3 { swipe(1, .fast); XCTAssertTrue(web.exists, "換下一篇後往右滑第 \(n) 次離開了") }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(row.waitForExistence(timeout: 5))
    }
    @MainActor private func dragAndHold(_ point: XCUICoordinate) {
        let end = point.withOffset(CGVector(dx: -web.frame.width * 0.1, dy: 0))
        point.press(forDuration: 0.05, thenDragTo: end, withVelocity: 200, thenHoldForDuration: 0.35)
    }

    @MainActor func testDragTextIsNotATap() {
        open()
        choose("閱讀方式", "單欄翻頁")
        hideBars()
        let middle = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        dragAndHold(middle)
        usleep(400_000) // 等 WebKit 合成的點擊送到
        XCTAssertFalse(app.buttons["顯示設定"].exists)
        XCTAssertFalse(app.buttons["reader.fromHere"].exists)
        dragAndHold(middle)
        middle.tap()
        XCTAssertTrue(app.buttons["顯示設定"].waitForExistence(timeout: 3))
    }

    @MainActor func testDragImageIsNotATap() {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        list.tap()
        list.typeText("有圖的一篇")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '有圖的一篇'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        let image = web.images["海"]
        XCTAssertTrue(image.waitForExistence(timeout: 15))
        choose("閱讀方式", "單欄翻頁")
        let point = image.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.5))
        dragAndHold(point)
        usleep(400_000)
        XCTAssertFalse(app.images["圖片"].exists)
        dragAndHold(point)
        point.tap()
        XCTAssertTrue(app.images["圖片"].waitForExistence(timeout: 3))
    }
}

import XCTest

// 上下兩列只有使用者自己開關：頂端列的「底部按鈕」「全螢幕」，或點內文中間。
// 連本機示範伺服器：PORT=18772 Tools/demo/run.sh
nonisolated final class ManualBarsTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private var web: XCUIElement { app.webViews.firstMatch }
    @MainActor private var contents: XCUIElement { app.buttons["目錄"] }
    @MainActor private var deck: XCUIElement { app.buttons["底部按鈕"] }
    @MainActor private var leave: XCUIElement { app.buttons["離開全螢幕"] }
    @MainActor private var status: XCUIElement { app.buttons["reader.status"] }
    @MainActor private var foot: XCUIElement { app.descendants(matching: .any)["reader.foot"] }

    // 測試一紅就當場停，函式裡的 defer 不會跑。轉回直放要放在這裡，不然會害到下一項
    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
        try await super.tearDown()
    }

    @MainActor private func launch(_ start: String = "-fresh", _ options: [String] = ["-bigText"]) {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", start, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
    }
    @MainActor private func open(_ title: String) {
        app.tabBars.buttons["搜尋"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText(title)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label BEGINSWITH 'TND'", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
    }
    @MainActor private func keep(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "bars-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }
    // 手指拖多少、停住再放，不會有慣性
    @MainActor private func drag(_ x: Double, _ y: Double) {
        let from = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: x, dy: y)), withVelocity: 300, thenHoldForDuration: 0.5)
        usleep(700_000)
    }
    @MainActor private func tapMiddle() { web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap(); usleep(700_000) }
    // 第幾段字在畫面上。示範文章有重複的句子，所以認第幾段，不認內容
    @MainActor private var line: Int {
        let card = web.frame
        return web.staticTexts.allElementsBoundByIndex.firstIndex { $0.frame.midY > card.minY + 40 && $0.frame.midY < card.maxY - 40 } ?? 0
    }
    @MainActor private func top(_ n: Int) -> Double { web.staticTexts.element(boundBy: n).frame.minY }


    @MainActor private func choose(_ picker: String, _ value: String) {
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
    @MainActor private func shown(top: Bool, bottom: Bool, _ note: String) {
        XCTAssertEqual(contents.exists, top, note + "：上面那列")
        XCTAssertEqual(status.exists || app.buttons["reader.play"].exists || app.buttons["reader.next"].exists, bottom, note + "：下面那排")
        XCTAssertEqual(leave.exists, !top, note + "：離開全螢幕的小鈕")
    }
    @MainActor private func press(_ button: XCUIElement) { button.tap(); usleep(700_000) }
    @MainActor private func swipe(_ way: Double) { way > 0 ? web.swipeRight(velocity: .fast) : web.swipeLeft(velocity: .fast); usleep(900_000) }
    // 內文露出來的範圍：上緣到下緣
    @MainActor private var region: CGRect {
        let top = contents.exists ? contents.frame.midY + 33 : web.frame.minY
        let bottom = status.exists ? status.frame.midY - 29 : foot.frame.minY
        return CGRect(x: web.frame.minX, y: top, width: web.frame.width, height: bottom - top)
    }

    // 捲動：往下、往上、到底都不會動到；全螢幕讀到底，點中間叫出來就有下一篇
    @MainActor func testScrollMovesNothing() {
        launch()
        open("清晨散步 29")
        for y in [-200.0, -200, 150, 250, 200] { drag(0, y); shown(top: true, bottom: true, "都開著，拖 \(y)") }
        press(deck)
        for y in [-200.0, 150, 200] { drag(0, y); shown(top: true, bottom: false, "收底部，拖 \(y)") }
        press(deck)
        // 從搜尋進來只有一篇，沒有下一篇；改從「文章」進來
        press(app.buttons["返回"])
        app.tabBars.buttons["文章"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '清晨散步 29' AND label BEGINSWITH 'TND'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(contents.waitForExistence(timeout: 10))
        sleep(2)
        tapMiddle()
        for y in [-200.0, 150, 200] { drag(0, y); shown(top: false, bottom: false, "全螢幕，拖 \(y)") }
        for _ in 0 ..< 90 where !foot.label.contains("100%") { web.swipeUp(velocity: 6000) }
        XCTAssertTrue(foot.label.contains("100%"), foot.label)
        sleep(1)
        shown(top: false, bottom: false, "全螢幕到底")
        keep("full-end")
        tapMiddle()
        XCTAssertTrue(app.buttons["reader.next"].waitForExistence(timeout: 3), "叫出來要有下一篇")
        keep("end")
    }
    // 翻頁與換章也不會動到
    @MainActor func testPagesMoveNothing() {
        launch("-fresh", [])
        open("雙語晨讀")
        choose("閱讀方式", "單欄翻頁")
        for way in [-1.0, -1, 1] { swipe(way); shown(top: true, bottom: true, "翻頁") }
        press(app.buttons["下一章"])
        sleep(1)
        shown(top: true, bottom: true, "換章")
        XCTAssertTrue(status.label.contains("第 2／2 章"), status.label)
        press(app.buttons["上一章"])
        sleep(1)
        tapMiddle()
        for _ in 0 ..< 40 where !foot.label.contains("第 2／2 章") { swipe(-1); shown(top: false, bottom: false, "全螢幕翻頁") }
        XCTAssertTrue(foot.label.contains("第 2／2 章"), "翻過章了：" + foot.label)
        swipe(1)
        XCTAssertTrue(web.exists)
        shown(top: false, bottom: false, "全螢幕翻回上一章")
    }
    @MainActor func testVerticalMovesNothing() {
        launch()
        open("論語")
        let all = region
        keep("vertical-open")
        for x in [130.0, 130, -100, 130] { drag(x, 0); shown(top: true, bottom: true, "直排") }
        tapMiddle()
        for x in [130.0, -100, 130] { drag(x, 0); shown(top: false, bottom: false, "直排全螢幕") }
        XCTAssertGreaterThan(region.height, all.height + 100)
        keep("vertical-full")
    }

    // 四種狀態：內文真的長高，眼前的字留在原位
    @MainActor private func states(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let tag = orientation == .portrait ? "portrait" : "landscape"
        launch()
        open("清晨散步 29")
        sleep(1)
        drag(0, -220); continueAfterFailure = true; defer { continueAfterFailure = false }
        let n = line, at = top(n), whole = web.frame
        var heights: [Double] = []
        func check(_ name: String) {
            print("SCROLL|\(tag)|\(name)|內文 \(region)|字 \(top(n) - at)")
            XCTAssertEqual(top(n), at, accuracy: 1, name + "：字動了")
            XCTAssertEqual(web.frame, whole)
            heights.append(region.height)
            keep(tag + "-" + name)
        }
        check("1both")
        press(deck); check("2nobottom")
        press(deck); check("1again")
        press(app.buttons["全螢幕"]); check("3full")
        press(leave); check("1back")
        press(deck); tapMiddle(); check("4full-nobottom")
        tapMiddle(); check("2back")
        shown(top: true, bottom: false, "離開全螢幕，底部照原本收著")
        XCTAssertEqual(heights[0], heights[2]); XCTAssertEqual(heights[0], heights[4])
        XCTAssertEqual(heights[1], heights[6]); XCTAssertEqual(heights[3], heights[5])
        XCTAssertGreaterThan(heights[1], heights[0] + 30)
        XCTAssertEqual(heights[3], heights[1] + 60, accuracy: 2)
    }
    @MainActor func testStatesPortrait() { states(.portrait) }
    @MainActor func testStatesLandscape() { states(.landscapeLeft) }

    // 翻頁：開關前後，這一頁的第一行還是第一行
    @MainActor private func firstLine(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        launch()
        open("清晨散步 29")
        choose("閱讀方式", "單欄翻頁")
        swipe(-1); swipe(-1)
        // 最上面那一段，就算只剩最後一行露出來也算。不能用 line：它會跳過那一行，掉了也量不出來
        // 露出不到 20 點不算：這裡一行字佔 80 點上下，那是上一段藏在留白裡的下緣
        func first() -> Int {
            let edge = region.minY + 20
            return web.staticTexts.allElementsBoundByIndex.firstIndex { $0.frame.maxY > edge } ?? 0
        }
        let n = first()
        func from() -> Double { top(n) - region.minY }
        let at = from()
        for (name, go) in [("收底部", { self.press(self.deck) }), ("開底部", { self.press(self.deck) }), ("全螢幕", { self.tapMiddle() }), ("離開", { self.press(self.leave) })] as [(String, () -> Void)] {
            go()
            let now = first()
            print("SCROLL|翻頁|\(name)|第 \(now) 段，原本第 \(n) 段|離上緣 \(from())|原本 \(at)")
            // 開關前後用同一把尺找最上面那一段。變小是前一段跑回來，變大是這一段不見了
            XCTAssertEqual(now, n, name + "：最上面換了一段")
            // 這一頁要留在原處。第一行常是上一段的尾巴，那一段的上緣在畫面外，所以比「動了多少」，不比正負
            XCTAssertEqual(from(), at, accuracy: 2, name + "：第一行換了")
            keep((orientation == .portrait ? "portrait" : "landscape") + "-page-" + name)
        }
        // 剛翻過去就馬上點，不可以退回前一頁
        let before = status.label
        web.swipeLeft(velocity: .fast); tapMiddle(); sleep(1); tapMiddle()
        print("SCROLL|翻頁|剛翻就點|\(before) → \(status.label)")
        XCTAssertNotEqual(status.label, before)
    }
    @MainActor func testPageFirstLinePortrait() { firstLine(.portrait) }
    @MainActor func testPageFirstLineLandscape() { firstLine(.landscapeLeft) }

    // 換文章、關掉重開都記得
    @MainActor func testRemembered() {
        launch()
        open("清晨散步 29")
        shown(top: true, bottom: true, "第一次用")
        press(deck)
        press(app.buttons["返回"])
        app.terminate()
        launch("-keep")
        open("巷口的書店")
        shown(top: true, bottom: false, "重開，底部還是收著")
        tapMiddle()
        shown(top: false, bottom: false, "全螢幕")
        sleep(1)
        app.terminate()
        launch("-keep")
        open("清晨散步 28")
        shown(top: false, bottom: false, "重開，還是全螢幕")
        press(leave)
        shown(top: true, bottom: false, "離開全螢幕")
        press(deck)
        shown(top: true, bottom: true, "兩列都開回來")
    }

    // 播放時也由使用者決定；收著又在播，那顆鈕有紅點
    @MainActor private func sound(_ orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let tag = orientation == .portrait ? "portrait" : "landscape"
        launch()
        open("港邊的一日")
        let play = app.buttons["reader.play"]
        play.tap()
        press(deck)
        XCTAssertFalse(play.exists)
        XCTAssertEqual(deck.value as? String, "關，正在播放")
        XCTAssertTrue(foot.label.contains("／"), foot.label)
        keep(tag + "-playing-nobottom")
        press(deck)
        XCTAssertEqual(play.label, "暫停")
        keep(tag + "-playing")
        play.tap()
        press(deck)
        XCTAssertEqual(deck.value as? String, "關")
        press(app.buttons["全螢幕"])
        keep(tag + "-sound-full")
        press(leave)
    }
    @MainActor func testSoundPortrait() { sound(.portrait) }
    @MainActor func testSoundLandscape() { sound(.landscapeLeft) }

    // 全螢幕時：最左邊滑與中間右滑都能返回；打不開文章時返回鍵一定在
    @MainActor func testWaysBackInFull() {
        launch()
        open("清晨散步 29")
        press(app.buttons["全螢幕"])
        web.swipeRight(velocity: .fast)
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5), "中間右滑")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND'")).firstMatch.tap()
        XCTAssertTrue(leave.waitForExistence(timeout: 10))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5), "最左邊滑")
        app.terminate()
        launch("-keep", ["-readerError", "stuck"])
        app.tabBars.buttons["搜尋"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("清晨散步 29")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["返回"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["打不開"].waitForExistence(timeout: 5))
        keep("problem")
        app.buttons["返回"].tap()
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
    }
}

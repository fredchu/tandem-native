import XCTest

// 清單不跳走：來新文章、減少動態換組、橫向對齊、分組剛好裝滿
nonisolated final class ListStaysTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    @MainActor private func launch(_ server: FakeLibrary, _ options: [String] = [], group: String? = "甲刊") {
        XCUIDevice.shared.orientation = .portrait
        let app = self.app // 參數要設在同一個物件上
        app.launchArguments = ["-server", server.url, "-fresh", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"] + options
        app.launch()
        app.tabBars.buttons["文章"].tap()
        XCTAssertTrue(app.buttons["group.甲刊"].waitForExistence(timeout: 15))
        if let group { app.buttons["group." + group].tap(); XCTAssertTrue(selected(group)) }
    }
    @MainActor private func selected(_ g: String) -> Bool { app.buttons["group." + g].wait(for: \.isSelected, toEqual: true, timeout: 4) }
    @MainActor private func shot(_ n: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); a.name = n; a.lifetime = .keepAlways; add(a)
    }
    // 畫面上的列。下載記號會改標籤結尾，所以只用編號認
    @MainActor private func rows() -> [(no: String, y: Double)] {
        let w = app.windows.firstMatch.frame, top = app.scrollViews["groupStrip"].frame.maxY
        return app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).allElementsBoundByIndex.map { ($0.label, $0.frame) }
            .filter { $0.1.minX >= -1 && $0.1.maxX <= w.width + 1 && $0.1.minY > top && $0.1.midY < w.height - 120 }
            .map { ($0.0.components(separatedBy: "，")[0], $0.1.minY) }.sorted { $0.1 < $1.1 }
    }
    @MainActor private func y(_ no: String) -> Double {
        let e = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", no + "，")).firstMatch
        return e.exists ? e.frame.minY : -9999
    }
    @MainActor private func comeBack() {
        XCUIDevice.shared.press(.home)
        _ = app.wait(for: .runningBackground, timeout: 3)
        app.activate()
        sleep(4)
    }
    @MainActor private func scrollDown() {
        for _ in 0 ..< 3 { app.swipeUp() }
        app.swipeUp(velocity: 200)
    }

    @MainActor func testNewItemsDoNotMoveTheList() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server)
        scrollDown()
        guard let r = rows().first else { return XCTFail("沒有列") }
        server.grow(6)
        comeBack()
        XCTAssertTrue(app.buttons["group.甲刊"].label.contains("306"))
        shot("grown")
        print("AUDIT|來新文章|\(r) 現在 \(y(r.no)) 最上面 \(rows().prefix(2))")
        XCTAssertEqual(y(r.no), r.y, accuracy: 2)
        server.grow(9) // 再來一次，也不能累積偏差
        comeBack()
        XCTAssertEqual(y(r.no), r.y, accuracy: 2)
    }

    // 眼睛正看著清單時來新文章。會不會閃要另外錄影量
    @MainActor func testNewItemsWhileLooking() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server)
        scrollDown()
        sleep(1)
        guard let r = rows().first else { return XCTFail("沒有列") }
        server.slow(3)
        for n in [6, 9, 60, 0] {
            server.grow(n)
            XCUIDevice.shared.press(.home)
            sleep(1)
            app.activate()
            sleep(7)
            XCTAssertEqual(y(r.no), r.y, accuracy: 2, "多 \(n) 篇")
        }
    }

    // 停在最頂端的人要看到新文章
    @MainActor func testAtTopNewItemsShow() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server)
        app.swipeUp(); app.swipeDown(); app.swipeDown()
        let before = rows().first
        server.grow(6)
        comeBack()
        XCTAssertEqual(rows().first?.no, "TND-19000")
        XCTAssertEqual(rows().first?.y ?? 0, before?.y ?? -1, accuracy: 2)
    }

    @MainActor func testReducedMotionKeepsPosition() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server, ["-reduceMotion"])
        scrollDown()
        guard let r = rows().first else { return XCTFail("沒有列") }
        for _ in 0 ..< 2 {
            app.swipeLeft()
            XCTAssertTrue(selected("乙刊"))
            app.swipeRight()
            XCTAssertTrue(selected("甲刊"))
            sleep(1)
            XCTAssertEqual(y(r.no), r.y, accuracy: 2)
        }
    }

    @MainActor func testLandscapeEdgesLineUp() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server)
        defer { XCUIDevice.shared.orientation = .portrait }
        shot("listPortrait")
        for (side, name) in [(UIDeviceOrientation.landscapeLeft, "listLandscapeLeft"), (.landscapeRight, "listLandscapeRight")] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            shot(name)
            let w = app.windows.firstMatch.frame.width
            XCTAssertGreaterThan(w, app.windows.firstMatch.frame.height, "畫面沒有轉過去")
            let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-'")).allElementsBoundByIndex.first { $0.isHittable && $0.frame.minX >= 0 && $0.frame.maxX <= w }!.frame
            let strip = app.scrollViews["groupStrip"].frame, title = app.navigationBars.staticTexts["文章"].frame
            print("AUDIT|橫向|列 \(row) 分組列 \(strip) 標題 \(title) 寬 \(w)")
            XCTAssertEqual(row.minX + 16, strip.minX, accuracy: 1) // 列的框含 16 點內距
            // 區標題的無障礙框是整列寬，字的位置看截圖
            XCTAssertEqual(title.minX, strip.minX, accuracy: 1)
            XCTAssertGreaterThan(row.minX, 44)
        }
    }

    // 「書」只有一個字，轉橫曾經整個卡死
    @MainActor func testBooksLandscape() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server)
        defer { XCUIDevice.shared.orientation = .portrait }
        app.tabBars.buttons["書"].tap()
        XCTAssertTrue(app.navigationBars["書"].waitForExistence(timeout: 3))
        for side in [UIDeviceOrientation.landscapeLeft, .landscapeRight] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            let f = app.windows.firstMatch.frame
            XCTAssertGreaterThan(f.width, f.height, "畫面沒有轉過去")
            shot("booksLandscape")
            XCTAssertEqual(app.navigationBars.staticTexts["書"].frame.minX, app.scrollViews["groupStrip"].frame.minX, accuracy: 1)
            XCTAssertGreaterThan(app.navigationBars.staticTexts["書"].frame.minX, 60) // 讓開瀏海
            XCTAssertTrue(app.tabBars.buttons["文章"].isHittable)
        }
    }

    // 再點一次分頁之後轉向，要停在原本那一組
    @MainActor func testRotateAfterTappingTabAgain() throws { try rotate("丙刊", 3) }
    @MainActor func testRotateFirstGroup() throws { try rotate("甲刊", 1) }
    @MainActor func testRotateLastGroup() throws { try rotate("戊刊", 5) } // 右邊沒有下一組，捲動範圍最緊
    @MainActor private func rotate(_ name: String, _ n: Int) throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server, group: name)
        defer { XCUIDevice.shared.orientation = .portrait }
        app.tabBars.buttons["文章"].tap()
        sleep(1)
        for side in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight] {
            XCUIDevice.shared.orientation = side
            sleep(2)
            shot("rotateKeepsGroup")
            XCTAssertTrue(app.buttons["group." + name].isSelected, "\(side.rawValue)")
            let w = app.windows.firstMatch.frame.width
            let shown = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND-\(n)'")).allElementsBoundByIndex.map(\.frame)
            XCTAssertTrue(shown.contains { $0.minX >= 0 && $0.maxX <= w + 1 && $0.width > w * 0.7 }, "\(side.rawValue) 停在兩組中間 \(shown.prefix(2)) 寬 \(w)")
        }
    }

    // 不管分組剛好裝到哪裡，「整理」都整顆看得到
    @MainActor func testArrangeAlwaysVisible() throws {
        let server = try FakeLibrary(); defer { server.stop() }
        launch(server, group: nil)
        let strip = app.scrollViews["groupStrip"].frame, button = app.buttons["整理"].frame
        print("AUDIT|整理|\(button) 分組列 \(strip) 最後一組 \(app.buttons["group.戊刊"].frame)")
        shot("stripFull")
        XCTAssertLessThanOrEqual(button.maxX, app.windows.firstMatch.frame.width - 16)
        XCTAssertTrue(app.buttons["整理"].isHittable)
        // 還有分組沒露出來時，邊緣要切在某一組的字上，但中心要點得到
        let names = ["all"] + FakeLibrary.names
        XCTAssertTrue(names.contains { let f = app.buttons["group." + $0].frame; return f.midX < strip.maxX - 3 && f.maxX > strip.maxX + 3 }, "看不出右邊還有分組")
    }
}

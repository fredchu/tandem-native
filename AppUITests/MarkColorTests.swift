import XCTest

// 按完「畫線」當下就要看得到黃色。只看資料測不到：iOS 27 有一次是存好了、網頁也收到了，畫面卻沒重畫。
// 按完不可以捲動或切換畫面，那些動作都會逼它重畫，毛病就藏起來了。
nonisolated final class MarkColorTests: XCTestCase {
    @MainActor private var app: XCUIApplication { XCUIApplication() }

    // 那一行有幾個點是畫線的黃，順便記下黃色正中央在整個畫面的哪裡
    @MainActor private var spot = CGVector.zero
    @MainActor private func yellow(_ line: XCUIElement, _ name: String) throws -> Int {
        let frame = line.frame, shot = XCUIScreen.main.screenshot()
        let keep = XCTAttachment(screenshot: shot)
        keep.name = "color-" + name
        keep.lifetime = .keepAlways
        add(keep)
        let whole = try XCTUnwrap(shot.image.cgImage), scale = Double(whole.width) / app.frame.width
        let image = try XCTUnwrap(whole.cropping(to: CGRect(x: frame.minX * scale, y: frame.minY * scale, width: frame.width * scale, height: frame.height * scale)))
        var dots = [UInt8](repeating: 0, count: image.width * image.height * 4)
        CGContext(data: &dots, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let found = stride(from: 0, to: dots.count, by: 4).filter { dots[$0] > 240 && (205 ... 235).contains(dots[$0 + 1]) && (120 ... 170).contains(dots[$0 + 2]) }.map { $0 / 4 }
        if !found.isEmpty {
            let x = found.map { $0 % image.width }.reduce(0, +) / found.count, y = found.map { $0 / image.width }.reduce(0, +) / found.count
            spot = CGVector(dx: frame.minX + Double(x) / scale, dy: frame.minY + Double(y) / scale)
        }
        print("黃點|\(name)|\(found.count)")
        return found.count
    }
    @MainActor private func erase() {
        app.coordinate(withNormalizedOffset: .zero).withOffset(spot).tap()
        XCTAssertTrue(app.buttons["擦掉畫線"].waitForExistence(timeout: 5))
        app.buttons["擦掉畫線"].tap()
        XCTAssertTrue(app.buttons["擦掉畫線"].waitForNonExistence(timeout: 5))
        sleep(1)
    }
    @MainActor private func check(_ tab: String, _ title: String, _ words: [String]) throws {
        continueAfterFailure = false
        let app = self.app
        app.launchArguments = ["-server", "http://localhost:18772", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons[tab].tap()
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label BEGINSWITH 'TND'", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        if tab == "聽" { // 別的測試可能把書停在後面的章
            XCTAssertTrue(app.webViews.staticTexts.firstMatch.waitForExistence(timeout: 30))
            app.buttons["目錄"].tap()
            app.buttons["chapter.0"].tap()
        }
        for word in words {
            let line = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
            XCTAssertTrue(line.waitForExistence(timeout: 30))
            sleep(2)
            if try yellow(line, word + "-先前") > 0 { erase() } // 上次跑到一半留下的
            XCTAssertEqual(try yellow(line, word + "-還沒畫"), 0)
            line.press(forDuration: 1.2)
            let menu = app.descendants(matching: .any).matching(NSPredicate(format: "label == '畫線'")).firstMatch
            XCTAssertTrue(menu.waitForExistence(timeout: 6))
            menu.tap()
            sleep(2)
            XCTAssertGreaterThan(try yellow(line, word + "-畫好"), 500, "按完「畫線」看不到黃色")
        }
        for word in words {
            let line = app.webViews.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", word)).firstMatch
            XCTAssertGreaterThan(try yellow(line, word + "-要擦"), 500)
            erase()
            XCTAssertEqual(try yellow(line, word + "-擦掉"), 0, "擦掉後還有黃色")
        }
    }
    // 畫兩條：第一條要看得到，第二條也要
    @MainActor func testWithSound() throws { try check("聽", "港邊的一日", ["花貓", "漁港"]) }
    @MainActor func testWithoutSound() throws { try check("文章", "清晨散步 25", ["石階"]) }
}

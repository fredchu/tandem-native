import UIKit
import XCTest

// 選字的底色要看得清楚。連本機示範伺服器：PORT=18772 Tools/demo/run.sh
nonisolated final class SelectionColorTests: XCTestCase {
    // 內文中段最常見的「不是紙色」的底色，跟紙色差多少（三原色差加起來）
    @MainActor private func difference(_ theme: String) throws -> Int {
        continueAfterFailure = false
        let app = XCUIApplication(), web = app.webViews.firstMatch
        app.launchArguments = ["-server", "http://localhost:18772", "-fresh", "-bigText", "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
        app.tabBars.buttons["搜尋"].tap()
        app.searchFields.firstMatch.tap()
        app.searchFields.firstMatch.typeText("清晨散步 29")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'TND'")).firstMatch.tap()
        XCTAssertTrue(web.staticTexts.firstMatch.waitForExistence(timeout: 15))
        sleep(1)
        if theme != "卡帶" {
            app.buttons["顯示設定"].tap()
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '外觀'")).firstMatch
            XCTAssertTrue(picker.waitForExistence(timeout: 4))
            picker.tap()
            let choice = app.buttons[theme].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 4))
            choice.tap()
            app.buttons["完成"].tap()
            sleep(1)
        }
        let words = web.staticTexts.element(boundBy: 1)
        words.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.2)).press(forDuration: 1.1)
        sleep(1)
        let shot = XCUIScreen.main.screenshot()
        let keep = XCTAttachment(screenshot: shot)
        keep.name = "select-" + theme
        keep.lifetime = .keepAlways
        add(keep)
        let image = try XCTUnwrap(shot.image.cgImage), scale = Double(image.width) / app.frame.width
        let area = words.frame.applying(.init(scaleX: scale, y: scale))
        let part = try XCTUnwrap(image.cropping(to: area))
        var bytes = [UInt8](repeating: 0, count: part.width * part.height * 4)
        let context = try XCTUnwrap(CGContext(data: &bytes, width: part.width, height: part.height, bitsPerComponent: 8, bytesPerRow: part.width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        var counts: [Int: Int] = [:]
        for i in stride(from: 0, to: bytes.count, by: 4) { counts[Int(bytes[i]) << 16 | Int(bytes[i + 1]) << 8 | Int(bytes[i + 2]), default: 0] += 1 }
        let top = counts.sorted { $0.value > $1.value }.prefix(4).map(\.key), paper = top[0]
        func gap(_ c: Int) -> Int { [16, 8, 0].map { abs((c >> $0 & 255) - (paper >> $0 & 255)) }.reduce(0, +) }
        print("SCROLL|選字|\(theme)|" + top.map { String(format: "%06X 差 %d", $0, gap($0)) }.joined(separator: "、"))
        // 字的墨色差得很遠，不算；剩下的就是選字底色
        return top.map(gap).filter { $0 > 0 && $0 < 350 }.max() ?? 0
    }
    @MainActor func testLight() throws { XCTAssertGreaterThan(try difference("卡帶"), 70) }
    @MainActor func testKraft() throws { XCTAssertGreaterThan(try difference("牛皮紙"), 70) }
    @MainActor func testNight() throws { XCTAssertGreaterThan(try difference("夜間"), 107) } // 原本的米白是 107，不可以更差
}

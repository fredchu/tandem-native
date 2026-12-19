import XCTest

// 離線畫線後，App 當場被強制結束，10 次。重開還在，連線後伺服器上每篇剛好一條、字一樣。
// 先開 Tools/demo/run.sh（PORT=18890）與 AppUITests/gate.mjs，再給 TANDEM_GATE_PORT。
nonisolated final class OfflineKillTests: XCTestCase {
    private var home: String { "http://localhost:" + (ProcessInfo.processInfo.environment["TANDEM_GATE_PORT"] ?? "") }
    @MainActor private var app: XCUIApplication { XCUIApplication() }
    @MainActor private func get(_ path: String, _ method: String = "GET") async throws -> Any {
        var request = URLRequest(url: URL(string: home + path)!)
        request.httpMethod = method
        let (data, _) = try await URLSession.shared.data(for: request)
        return try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }
    @MainActor private func marks(_ id: String) async throws -> [[String: Any]] {
        let all = try await get("/api/marks/\(id)?s2t=0")
        return all as? [[String: Any]] ?? (all as? [String: Any])?["marks"] as? [[String: Any]] ?? []
    }
    // 一次拍下整棵元件樹再讀，畫面在變也不會讀到一半斷掉
    @MainActor private func labels(_ e: any XCUIElementSnapshot) -> [String] {
        e.elementType == .webView ? [] : [e.label] + e.children.flatMap { labels($0) }
    }
    @MainActor private func launch(_ mode: String) {
        let app = self.app
        app.launchArguments = ["-server", home, "-writes", mode, "-AppleLanguages", "(zh-Hant)", "-AppleLocale", "zh_TW"]
        app.launch()
    }
    @MainActor private func openItem(_ title: String) {
        app.tabBars.buttons["搜尋"].tap()
        let field = app.searchFields.firstMatch
        field.tap()
        field.typeText(title)
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.tap()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts.firstMatch.waitForExistence(timeout: 15))
    }

    @MainActor func testMarksSurviveKill() async throws {
        guard ProcessInfo.processInfo.environment["TANDEM_GATE_PORT"] != nil else { throw XCTSkip("沒有開斷線用的伺服器") }
        continueAfterFailure = false
        _ = try await get("/ctl/open")
        let library = try await get("/api/library") as? [String: Any]
        let items = library?["items"] as? [[String: Any]] ?? []
        let titles = (20...29).map { "清晨散步 \($0)" }
        let ids = try titles.map { title in try XCTUnwrap(items.first { $0["title"] as? String == title }?["id"] as? String) }
        for id in ids { for mark in try await marks(id) { _ = try await get("/api/marks/\(mark["id"]!)", "DELETE") } }

        var seen = [String]()
        for (n, title) in titles.enumerated() {
            launch(n == 0 ? "-fresh" : "-keep")
            openItem(title)
            _ = try await get("/ctl/cut")
            app.webViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.35)).press(forDuration: 1.1)
            let draw = app.descendants(matching: .any).matching(NSPredicate(format: "label == '畫線'")).firstMatch
            XCTAssertTrue(draw.waitForExistence(timeout: 5))
            sleep(1)
            draw.tap()
            try await Task.sleep(for: .milliseconds(200 + 100 * n))
            let killed = (try await get("/ctl/kill") as? [String: Any])?["killed"] as? Int
            XCTAssertEqual(killed, 1, "這次沒關到")
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))

            // 還是離線：重開，剛才那條要在
            launch("-keep")
            openItem(title)
            app.buttons["目錄"].tap()
            app.segmentedControls.buttons["畫線"].tap()
            let row = app.buttons["編輯備註"].firstMatch
            let kept = row.waitForExistence(timeout: 5)
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = "kill-\(n + 1)"
            shot.lifetime = .keepAlways
            add(shot)
            XCTAssertTrue(kept, "第 \(n + 1) 次的畫線不見了")
            seen.append(try labels(app.snapshot()).joined(separator: "\n"))
            app.terminate()
            _ = try await get("/ctl/open")
            let early = try await marks(ids[n])
            XCTAssertEqual(early.count, 0, "離線時不該到得了伺服器")
        }
        launch("-keep")
        for _ in 0..<60 {
            var total = 0
            for id in ids { total += try await marks(id).count }
            if total >= ids.count { break }
            try await Task.sleep(for: .seconds(1))
        }
        try await Task.sleep(for: .seconds(5)) // 等看看有沒有多送一條
        for (n, id) in ids.enumerated() {
            let there = try await marks(id)
            XCTAssertEqual(there.count, 1, titles[n])
            let quote = there.first?["quote"] as? String ?? ""
            XCTAssertFalse(quote.isEmpty)
            XCTAssertTrue(seen[n].contains(quote), "第 \(n + 1) 次，伺服器上的字跟手機上看到的不同")
        }
    }
}

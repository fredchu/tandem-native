import SwiftUI
import Testing
@testable import TandemNative

@MainActor struct PagerStateTests {
    let ids = ["全部", "甲", "乙"]

    @Test func feedbackWaitsForRelease() {
        let p = PagerState()
        p.jump(to: 0, ids)
        #expect(p.settled == "全部" && p.changes == 0) // 還原位置不算換組
        p.moved(0.4, ids); p.moved(0.9, ids); p.moved(1.4, ids)
        #expect(p.settled == "全部" && p.changes == 0) // 手指還在拖，不震、不存
        p.moved(1, ids); p.rest(ids)
        #expect(p.settled == "甲" && p.changes == 1)
        p.moved(1.3, ids); p.moved(1, ids); p.rest(ids)
        #expect(p.changes == 1) // 拖一下又放回來，不算
        p.moved(9, ids); p.rest(ids)
        #expect(p.settled == "乙")
        p.rest([])
        #expect(p.settled == "乙")
    }

    @Test func voiceOverStepStopsAtEnds() {
        #expect(Indicator.step(from: "全部", by: 1, in: ids) == "甲")
        #expect(Indicator.step(from: "全部", by: -1, in: ids) == nil)
        #expect(Indicator.step(from: "乙", by: 1, in: ids) == nil)
        #expect(Indicator.step(from: "不見了", by: 1, in: ids) == nil)
    }

    // 把分組列真的畫出來，從系統看到的無障礙元件操作
    @Test func stripIsAdjustableForVoiceOver() async throws {
        // 沒人用無障礙時系統不建這些元件；測試工具都這樣打開，只在測試碼裡用
        let lib = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        let on = try #require(dlsym(lib, "_AXSSetAutomationEnabled"))
        unsafeBitCast(on, to: (@convention(c) (Int32) -> Void).self)(1)
        let groups = [("全部", 963), ("市場週記", 605), ("剪藏", 358)].map { ItemGroup(id: $0.0, title: $0.0, count: $0.1, sections: []) }
        var picked: [String] = []
        let pager = PagerState()
        let host = UIHostingController(rootView: GroupStrip(groups: groups, selected: "市場週記", pager: pager, pick: { picked.append($0) }, arrange: {}))
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(500))
        func walk(_ o: NSObject) -> [NSObject] {
            var kids = (o.accessibilityElements as? [NSObject]) ?? []
            if kids.isEmpty, let v = o as? UIView { kids = v.subviews }
            return [o] + kids.flatMap(walk)
        }
        let all = walk(host.view)
        let el = try #require(all.first { $0.accessibilityLabel == "市場週記，第 2 組，共 3 組，605 篇" }, "\(all.compactMap(\.accessibilityLabel))")
        #expect(el.accessibilityTraits.contains(.adjustable) && el.accessibilityTraits.contains(.selected))
        el.accessibilityIncrement()
        el.accessibilityDecrement()
        #expect(picked == ["剪藏", "全部"])
        // 同一排字畫兩次，旁白只能唸到一次
        #expect(all.count { $0.accessibilityLabel?.hasPrefix("市場週記") == true } == 1)
        window.isHidden = true
    }
}

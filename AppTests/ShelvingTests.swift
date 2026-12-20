import CoreGraphics
import Foundation
import TandemKit
import Testing
@testable import TandemNative

@MainActor struct ShelvingTests {
    func item(_ id: String, _ kind: ItemKind, _ source: String, pub: String? = nil, added: Double = 0, audio: Double? = nil) -> LibraryItem {
        var i = LibraryItem(id: id, kind: kind, title: "題\(id)", author: "作者", source: source, added: Date(timeIntervalSince1970: added))
        i.pubSort = pub
        i.audioDuration = audio
        return i
    }

    @Test func everyItemAppearsOnceAcrossArticlesAndBooks() {
        var items: [LibraryItem] = []
        for s in 0 ..< 8 { for k in 0 ..< 5 { items.append(item("m\(s)-\(k)", .md, "專欄\(s)")) } }
        for k in 0 ..< 9 { items.append(item("e\(k)", .epub, "書庫")) }
        for k in 0 ..< 4 { items.append(item("p\(k)", .epub, "Podcast", audio: 60)) }
        for k in 0 ..< 3 { items.append(item("a\(k)", .audio, "有聲文章", audio: 60)) }
        items.append(item("new", .md, "今天才出現的來源"))
        let a = Shelving.groups(items, shelf: .articles, sort: .added)
        let b = Shelving.groups(items, shelf: .books, sort: .added)
        func ids(_ g: ItemGroup) -> [String] { g.sections.flatMap { $0.items.map(\.id) } }
        let x = ids(a[0]), y = ids(b[0])
        #expect(Set(x).isDisjoint(with: y))
        #expect((x + y).sorted() == items.map(\.id).sorted())
        // 分組加起來也要等於「全部」
        #expect(a.dropFirst().flatMap(ids).sorted() == x.sorted())
        #expect(b.dropFirst().flatMap(ids).sorted() == y.sorted())
        #expect(a.contains { $0.id == "今天才出現的來源" })
        #expect(a.contains { $0.id == "Podcast" } && a.contains { $0.id == "有聲文章" })
    }

    @Test func movingASourceKeepsEverythingVisible() {
        let items = [item("1", .epub, "書庫"), item("2", .md, "專欄")]
        let o: [String: Shelf] = ["書庫": .articles, "專欄": .books]
        #expect(Shelving.groups(items, shelf: .articles, sort: .added, overrides: o)[0].count == 1)
        #expect(Shelving.groups(items, shelf: .books, sort: .added, overrides: o)[0].count == 1)
    }

    @Test func groupsGoLargestFirstUnlessArranged() {
        let items = (0 ..< 3).map { item("b\($0)", .md, "大") } + [item("s", .md, "小")]
        #expect(Shelving.groups(items, shelf: .articles, sort: .added).map(\.id) == [ItemGroup.all, "大", "小"])
        #expect(Shelving.groups(items, shelf: .articles, sort: .added, order: ["小"]).map(\.id) == [ItemGroup.all, "小", "大"])
    }

    @Test func publishedSortPutsUndatedLast() {
        let items = [item("none", .md, "s", added: 99), item("old", .md, "s", pub: "2026-01-02"), item("new", .md, "s", pub: "2026-12-18")]
        #expect(Shelving.sorted(items, by: .published).map(\.id) == ["new", "old", "none"])
    }

    // 剪藏的推文常常沒有發表日：用加入那天排，不要沉到最底
    @Test func undatedArticlesUseTheDayTheyWereAdded() {
        let cal = Calendar.current
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 15))!
        func at(_ day: Int, _ hour: Int) -> Double { cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!.timeIntervalSince1970 }
        let items = [
            item("無日期的書", .epub, "s", added: at(19, 14)),
            item("昨天發表", .md, "s", pub: "2026-12-18", added: at(19, 13)),
            item("剛剪藏", .md, "s", added: at(19, 12)),
            item("今天發表，較早加入", .md, "s", pub: "2026-12-19", added: at(19, 9)),
            item("今天凌晨剪藏", .md, "s", added: at(19, 0)),
            item("昨天深夜剪藏", .md, "s", added: at(18, 23)),
            item("只有年月", .md, "s", pub: "2026-12", added: at(19, 11)),
            item("只有年", .epub, "s", pub: "2025", added: at(19, 10)),
            item("加入時間也看不懂", .md, "s"),
        ]
        let sorted = Shelving.sorted(items, by: .published)
        #expect(sorted.map(\.id) == ["剛剪藏", "今天發表，較早加入", "今天凌晨剪藏", "昨天發表", "昨天深夜剪藏", "只有年月", "只有年", "無日期的書", "加入時間也看不懂"])
        let sections = Shelving.sections(sorted, by: .published, now: now)
        #expect(sections.map(\.title) == ["今天", "昨天", "12 月", "2025 年 1 月", "沒有日期"])
        #expect(sections.map(\.items.count) == [3, 2, 1, 1, 2])
        for _ in 0 ..< 200 { #expect(Shelving.sorted(items.shuffled(), by: .published).map(\.id) == sorted.map(\.id)) }
        // 借用的日期只拿來排，不可以變成發表日
        #expect(sorted[0].published == nil && sorted[0].pubSort == nil)
    }

    @Test func sectionTitles() {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 1))!
        func t(_ s: String?) -> String { Shelving.title(s.flatMap(Shelving.parse), now: now, calendar: cal) }
        #expect(t("2026-12-19") == "今天")
        #expect(t("2026-12-18") == "昨天")
        #expect(t("2026-12-13") == "這週")
        #expect(t("2026-12-12") == "12 月")
        #expect(t("2025-03") == "2025 年 3 月")
        #expect(t(nil) == "沒有日期")
    }

    @Test func searchNeedsEveryWord() {
        var a = item("a", .md, "週記"); a.title = "盤面 縮量"; a.no = 7
        var b = item("b", .md, "週記"); b.title = "盤面 爆量"
        #expect(Shelving.search([a, b], "週記 縮量").map(\.id) == ["a"])
        #expect(Shelving.search([a, b], "TND-007").map(\.id) == ["a"])
        #expect(Shelving.search([a, b], "  ").isEmpty)
    }

    @Test func indicatorInterpolates() {
        let f = [CGRect(x: 0, y: 0, width: 40, height: 30), CGRect(x: 50, y: 0, width: 100, height: 30)]
        #expect(Indicator.frame(progress: 0, frames: f) == f[0])
        #expect(Indicator.frame(progress: 1, frames: f) == f[1])
        #expect(Indicator.frame(progress: 0.5, frames: f) == CGRect(x: 25, y: 0, width: 70, height: 30))
        #expect(Indicator.frame(progress: -3, frames: f) == f[0])
        #expect(Indicator.frame(progress: 9, frames: f) == f[1])
        #expect(Indicator.frame(progress: 0, frames: []) == nil)
        #expect(Indicator.offset(center: 10, viewport: 100, content: 300) == 0)
        #expect(Indicator.offset(center: 150, viewport: 100, content: 300) == 100)
        #expect(Indicator.offset(center: 299, viewport: 100, content: 300) == 200)
    }

    @Test func themeColorsMatchWebVersion() {
        let h = Palette(.cassette).hex
        #expect(h.tape == 0x2A1C15 && h.tape2 == 0x3A2A21 && h.tapeInk == 0xD8C9BD && h.card == 0xFFFFFF)
        #expect(Palette(.night).hex.card == 0x1D1612 && Palette(.navy).hex.tapeInk == 0xD5DEEA)
    }
    @Test func keepAllUnopenedArrivals() {
        let now = Date(timeIntervalSince1970: 9_000_000)
        var items = (0..<68).map { item(String($0), .md, "來源", added: now.timeIntervalSince1970 - Double($0)) }
        var opened = item("看過", .md, "來源", added: now.timeIntervalSince1970)
        opened.progress = 0.1
        items.append(opened)
        #expect(Shelving.arrivals(items, now: now).count == 68)
    }

    @Test func filterKeepsEmptyGroup() {
        let groups = Shelving.groups([item("未存", .md, "專欄")], shelf: .articles, sort: .added, onDeviceOnly: true)
        #expect(groups.map(\.id) == [ItemGroup.all, "專欄"])
        #expect(groups.last?.count == 0)
    }

    @Test func weekBoundary() {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 1
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        #expect(Shelving.title(Shelving.parse("2026-12-12"), now: now, calendar: cal) == "12 月")
    }

    @Test func chapterOnlyShownWhenThereAreSeveral() {
        var one = item("a", .md, "專欄"); one.progressChapter = 0
        var many = item("b", .epub, "書庫"); many.chapters = 12; many.progressChapter = 2
        #expect(one.chapterLine == nil)
        #expect(many.chapterLine == "第\u{a0}3\u{a0}章")
        many.progressChapter = nil
        #expect(many.chapterLine == nil)
    }

    // 「正在搬」只在第一次搬家時講；平常來一篇新文章、每週重新核對都不講
    @Test func movingLineOnlyDuringFirstSync() {
        func shelf(_ done: Int, of n: Int) -> [LibraryItem] {
            var out = (0 ..< n).map { item("m\($0)", .md, "專欄") }
            for i in 0 ..< done { out[i].text = .complete }
            // 書本來就要手動存，不能算進分母，不然永遠到不了九成
            return out + (0 ..< 50).map { item("e\($0)", .epub, "書庫") }
        }
        var s = SyncStatus()
        s.phase = .texts(done: 0, total: 1)
        s.link = .online
        #expect(s.line(shelf(40, of: 100)) == "正在把書櫃搬進手機 40／100")
        #expect(s.line(shelf(99, of: 100)) == "")
        s.phase = .idle
        #expect(s.line(shelf(40, of: 100)) == "")
        s.link = .serverError
        #expect(s.line([]).contains("伺服器"))
        // 空間快滿時，連不上的原因仍要看得到
        for link in [SyncStatus.Link.offline, .unauthorized, .serverError] {
            s.link = link
            #expect(s.line([], free: 300_000_000) == s.trouble)
        }
        s.link = .online
        #expect(s.line([], free: 300_000_000).contains("空間快滿"))
    }

    @Test func coverSpeaksStateAndProgress() {
        var b = item("b", .epub, "書庫"); b.title = "論語"; b.author = "孔子弟子"; b.progress = 0.37
        #expect(b.coverSpoken == "論語，孔子弟子，讀到 37%，還沒存到手機")
        b.text = .complete; b.progress = nil
        #expect(b.coverSpoken == "論語，孔子弟子")
    }

    @Test func keepLabelSaysWhatItDoes() {
        var i = item("a", .md, "專欄")
        #expect(i.keepLabel == "存到手機")
        i.pinned = true
        #expect(i.keepLabel == "不用一直留著")
    }
}

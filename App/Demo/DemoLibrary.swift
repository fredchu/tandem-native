#if DEBUG
import Foundation
import TandemKit

// 畫面測試用的假書庫：數量與分布照真實書庫的形狀，標題全是編的
enum DemoLibrary {
    // 固定在下午三點。跟著真的時間走的話，凌晨跑會多一個日期小標，一頁少一篇
    static let now = Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 15))!

    static func items(now: Date = DemoLibrary.now) -> [LibraryItem] {
        let sources: [(String, ItemKind, Int)] = [
            ("市場週記", .md, 605), ("剪藏", .md, 358), ("書庫", .epub, 244), ("科技觀察", .md, 143), ("Podcast", .epub, 60),
            ("產業報告", .md, 46), ("選擇權專欄", .md, 33), ("有聲文章", .audio, 21), ("研究分享", .md, 21), ("對照版", .epub, 6), ("訂閱", .md, 2),
        ]
        let heads = ["量縮之後，資金往哪裡去", "為什麼長約比現貨更早轉彎", "一張表看懂資本支出", "從排隊理論看產能",
                     "把風險想成天氣，而不是命運", "The Quiet Year in Semiconductors", "讀者來信：第一次面對大跌", "慢慢變有錢的人都在做什麼",
                     "庫存循環走到哪裡了？從三個數字談起，再回頭看去年此時我們忽略的訊號", "短評"]
        let books = ["論語", "道德經", "夢溪筆談", "Walden", "The Art of War", "浮生六記", "閱微草堂筆記", "Meditations"]
        var out: [LibraryItem] = []
        var n = 0
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        for (s, (name, kind, count)) in sources.enumerated() {
            for k in 0 ..< count {
                n += 1
                let age = Double(k) * (count > 100 ? 1.1 : 2.3) + Double(s) * 0.2
                let day = now.addingTimeInterval(-age * 86400)
                let id = String(format: "%08x%08x", n &* 2_654_435_761 & 0xFFFF_FFFF, n)
                let title = name == "書庫" || name == "對照版" ? books[k % books.count] + (k < books.count ? "" : "（卷 \(k / books.count + 1)）") : "\(heads[(k + s) % heads.count])"
                var i = LibraryItem(id: id, no: n, kind: kind, title: title, author: name == "書庫" ? "佚名" : "", source: name, added: day)
                if n == 1 {
                    i.title = "庫存循環走到哪裡了？從三個數字談起，再回頭看去年此時我們忽略的訊號，以及那些在報表裡看不見、卻影響每一筆訂單的變化"
                }
                i.published = PubDate(date: f.string(from: day), prec: "day")
                i.pubSort = i.published?.date
                i.text = k % 17 == 16 ? .none : .complete
                if kind == .audio || name == "Podcast" || (name == "剪藏" && k % 3 != 0) { i.audioDuration = Double(480 + (k * 137) % 3600) }
                if kind == .epub { i.chapters = 12 + k % 20 }
                if k % 9 == 1, k < 40 { i.progressChapter = min(i.chapters - 1, 2); i.progress = Double((k * 37) % 100) / 100; i.progressAt = .now - Double(k) * 5400 - Double(s) * 600 } // 畫面寫「幾小時前」，要跟真的時間比
                out.append(i)
            }
        }
        return out
    }

    static var status: SyncStatus {
        var s = SyncStatus()
        s.link = .online
        s.lastSuccess = .now
        return s
    }
}
#endif

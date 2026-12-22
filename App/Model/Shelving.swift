import Foundation
import TandemKit

// SwiftUI 也有一個同名型別，這裡講明用我們的
typealias LibraryItem = TandemKit.LibraryItem

enum Shelf: String, CaseIterable, Codable { case articles, books, listen }
enum SortKey: String, CaseIterable, Codable { case published, added
    var name: String { self == .published ? "照發表日" : "照加入時間" }
}

struct ItemSection: Identifiable, Equatable {
    var title: String
    var items: [LibraryItem]
    var id: String { title }
}

struct ItemGroup: Identifiable, Equatable {
    static let all = "\u{0}all"
    var id: String // 來源名稱；全部＝ItemGroup.all
    var title: String
    var count: Int
    var sections: [ItemSection]
}

// 書櫃怎麼分：每一項一定落在文章或書其中一邊，一項不漏、一項不重。聽是另一個入口，可以重複。
enum Shelving {
    // 示範資料的日期是固定的，「今天」也要跟著固定
    static var now: Date {
        #if DEBUG
        if CommandLine.arguments.contains("-demo") { return DemoLibrary.now }
        #endif
        return .now
    }

    static func home(of items: [LibraryItem], overrides: [String: Shelf] = [:]) -> [String: Shelf] {
        var epub: [String: Int] = [:], total: [String: Int] = [:]
        for it in items {
            total[it.source, default: 0] += 1
            if it.kind == .epub { epub[it.source, default: 0] += 1 }
        }
        return Dictionary(uniqueKeysWithValues: total.map { source, n in
            if let o = overrides[source], o != .listen { return (source, o) }
            if source == "Podcast" { return (source, .articles) } // 單集逐字稿是 epub，但讀起來是文章
            return (source, (epub[source] ?? 0) * 2 > n ? .books : .articles)
        })
    }

    static func groups(_ items: [LibraryItem], shelf: Shelf, sort: SortKey, overrides: [String: Shelf] = [:],
                       order: [String] = [], onDeviceOnly: Bool = false, now: Date = Shelving.now) -> [ItemGroup] {
        let home = home(of: items, overrides: overrides)
        let eligible = items.filter { shelf == .listen ? $0.audioDuration != nil : home[$0.source] == shelf }
        let counts = Dictionary(grouping: eligible, by: \.source).mapValues(\.count)
        let mine = sorted(eligible.filter { !onDeviceOnly || $0.text == .complete }, by: sort)
        let bySource = Dictionary(grouping: mine, by: \.source)
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        let names = counts.keys.sorted { a, b in
            switch (rank[a], rank[b]) {
            case let (x?, y?): x < y
            case (_?, nil): true
            case (nil, _?): false
            default: (counts[a, default: 0], b) > (counts[b, default: 0], a)
            }
        }
        let all = ItemGroup(id: ItemGroup.all, title: "全部", count: mine.count, sections: sections(mine, by: sort, now: now))
        return [all] + names.map { n in
            let rows = bySource[n] ?? []
            return ItemGroup(id: n, title: n, count: rows.count, sections: sections(rows, by: sort, now: now))
        }
    }

    // 發表日新的在前；文章沒有發表日就用加入那天，書沒有就排最後。同一天再照加入時間
    static func sorted(_ items: [LibraryItem], by key: SortKey) -> [LibraryItem] {
        var days: [String: String] = [:] // 先算好，不要每比一次就算一次
        if key == .published { for it in items { days[it.id] = it.pubSort ?? borrowed(it).map(dayText) } }
        return items.sorted { a, b in
            if key == .published, days[a.id] != days[b.id] {
                guard let x = days[a.id] else { return false }
                guard let y = days[b.id] else { return true }
                return x > y
            }
            let (x, y) = key == .added ? (a.firstSeen, b.firstSeen) : (a.added, b.added)
            return x != y ? x > y : a.id < b.id
        }
    }

    static func sections(_ items: [LibraryItem], by key: SortKey, now: Date = Shelving.now, calendar: Calendar = .current) -> [ItemSection] {
        var out: [ItemSection] = []
        for it in items {
            let t = title(date(it, key), now: now, calendar: calendar)
            if out.last?.title == t { out[out.count - 1].items.append(it) }
            else if let i = out.firstIndex(where: { $0.title == t }) { out[i].items.append(it) }
            else { out.append(ItemSection(title: t, items: [it])) }
        }
        return out
    }

    static func date(_ it: LibraryItem, _ key: SortKey) -> Date? {
        if key == .added { return it.firstSeen }
        return it.pubSort == nil ? borrowed(it) : it.pubSort.flatMap(parse)
    }

    // 只拿來排順序與分段，不可以當成發表日寫在畫面上。加入時間是零＝伺服器給的看不懂
    private static func borrowed(_ it: LibraryItem) -> Date? {
        it.kind == .md && it.added.timeIntervalSince1970 > 0 ? it.added : nil
    }

    // 跟 pubSort 同樣的寫法，當地日期
    private static func dayText(_ date: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func parse(_ s: String) -> Date? {
        let p = s.split(separator: "-").compactMap { Int($0.prefix(4)) }
        guard let y = p.first else { return nil }
        return Calendar.current.date(from: DateComponents(year: y, month: p.count > 1 ? p[1] : 1, day: p.count > 2 ? p[2] : 1))
    }

    static func title(_ date: Date?, now: Date, calendar: Calendar) -> String {
        guard let date else { return "沒有日期" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days <= 0 { return "今天" }
        if days == 1 { return "昨天" }
        if calendar.isDate(date, equalTo: now, toGranularity: .weekOfYear) { return "這週" }
        let c = calendar.dateComponents([.year, .month], from: date)
        return c.year == calendar.component(.year, from: now) ? "\(c.month!) 月" : "\(c.year!) 年 \(c.month!) 月"
    }

    static func search(_ items: [LibraryItem], _ query: String) -> [LibraryItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return sorted(items.filter { it in
            let hay = [it.title, it.author, it.source, it.category ?? "", CatNo.text(it.no)].joined(separator: " ")
            return words.allSatisfy { hay.localizedStandardContains($0) }
        }, by: .added)
    }

    static func unfinished(_ items: [LibraryItem]) -> [LibraryItem] {
        items.filter { $0.progressAt != nil && ($0.progress ?? 0) < 0.995 }.sorted { $0.progressAt! > $1.progressAt! }
    }

    static func next(after id: String, in items: [LibraryItem]) -> String? {
        guard let i = items.firstIndex(where: { $0.id == id }), i + 1 < items.count else { return nil }
        return items[i + 1].id
    }

    static func arrivals(_ items: [LibraryItem], now: Date = Shelving.now) -> [LibraryItem] {
        items.filter { $0.progress == nil && $0.progressAt == nil && now.timeIntervalSince($0.firstSeen) < 7 * 86400 }
            .sorted { $0.firstSeen != $1.firstSeen ? $0.firstSeen > $1.firstSeen : $0.id < $1.id }
    }
}

extension LibraryItem {
    // 只有一章的文章不講章次
    var chapterLine: String? { chapters < 2 ? nil : progressChapter.map { "第\u{a0}\($0 + 1)\u{a0}章" } }
    // 文字會自動存的；書要自己按「存到手機」或打開過才有
    var autoText: Bool { kind != .epub || source == "Podcast" }

    // 在手機裡是常態，不加記號
    var mark: StateMarkKind? {
        switch text {
        case .complete: nil
        case .queued, .partial: .saving
        case .failed: .error
        case .none: .idle
        }
    }
    var progressWords: String? { progress.map { $0 >= 0.995 ? "讀完" : "讀到 \(Int(($0 * 100).rounded()))%" } }
    var conflictWords: String? { hasConflict ? "另一台讀到別處" : nil }
    var coverSpoken: String {
        [title, author.isEmpty ? nil : author, progressWords, conflictWords, mark?.label].compactMap(\.self).joined(separator: "，")
    }
    // 文章文字本來就永遠留著，按下去只是改成「空間不夠時可以清」
    var keepLabel: String { pinned ? "不用一直留著" : "存到\(Device.name)" }
}

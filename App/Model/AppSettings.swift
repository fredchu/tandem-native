import Foundation
import Observation
import TandemKit

enum ThemeChoice: Hashable, Codable { case system, fixed(ThemeID) }

// 捲到哪裡：最上面那一列，加上它離分組列多遠，重開才能停在同一個高度
struct ScrollAnchor: Codable, Equatable { var id: String; var y: Double }

@Observable
final class AppSettings {
    private struct Saved: Codable {
        var theme: ThemeChoice = .system
        var light: ThemeID = .cassette
        var dark: ThemeID = .night
        var sort: SortKey = .published
        var overrides: [String: Shelf] = [:]
        var order: [String: [String]] = [:]
        var group: [String: String] = [:]
        var anchor: [String: ScrollAnchor] = [:]
        var bookList = false
        var typography: ReaderTypography?
        var fontSize = 17.0
        var lineHeight = 1.85
        var heard: Set<String>?
        var bottomBar: Bool?
        var fullScreen: Bool?
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loading = true
    private var s = Saved() { didSet { save() } }
    @ObservationIgnored private var anchors: [String: ScrollAnchor] = [:] // 捲動位置變動頻繁，不觸發重畫

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let d = defaults.data(forKey: "settings"), let v = try? JSONDecoder().decode(Saved.self, from: d) { s = v }
        anchors = s.anchor
        loading = false
    }

    var theme: ThemeChoice { get { s.theme } set { s.theme = newValue } }
    var light: ThemeID { get { s.light } set { s.light = newValue } }
    var dark: ThemeID { get { s.dark } set { s.dark = newValue } }
    var sort: SortKey { get { s.sort } set { s.sort = newValue } }
    var overrides: [String: Shelf] { get { s.overrides } set { s.overrides = newValue } }
    var bookList: Bool { get { s.bookList } set { s.bookList = newValue } }
    var typography: ReaderTypography { get { s.typography ?? .init() } set { s.typography = newValue } }
    var fontSize: Double { get { s.fontSize } set { s.fontSize = newValue } }
    // 閱讀畫面的上下兩列：底部那排開不開、是不是全螢幕。第一次用時兩列都在
    var bottomBar: Bool { get { s.bottomBar ?? true } set { s.bottomBar = newValue } }
    var fullScreen: Bool { get { s.fullScreen ?? false } set { s.fullScreen = newValue } }
    var lineHeight: Double { get { s.lineHeight } set { s.lineHeight = newValue } }

    // 上次是用聽的還是用讀的，決定「繼續」卡寫什麼。開始播就記下，沒在播時打開來讀就拿掉
    func heard(_ id: String) -> Bool { s.heard?.contains(id) ?? false }
    func setHeard(_ id: String, _ on: Bool) {
        guard heard(id) != on else { return }
        if on { s.heard = (s.heard ?? []).union([id]) } else { s.heard?.remove(id) }
    }

    func order(_ shelf: Shelf) -> [String] { s.order[shelf.rawValue] ?? [] }
    func setOrder(_ names: [String], _ shelf: Shelf) { s.order[shelf.rawValue] = names }
    func group(_ shelf: Shelf) -> String { s.group[shelf.rawValue] ?? ItemGroup.all }
    func setGroup(_ id: String, _ shelf: Shelf) { if group(shelf) != id { s.group[shelf.rawValue] = id } }

    func anchor(_ key: String) -> ScrollAnchor? { anchors[key] }
    func setAnchor(_ a: ScrollAnchor?, _ key: String) { anchors[key] = a }
    func persistAnchors() { s.anchor = anchors }

    func themeID(systemDark: Bool) -> ThemeID {
        if case let .fixed(id) = theme { return id }
        return systemDark ? dark : light
    }

    private func save() {
        guard !loading, let d = try? JSONEncoder().encode(s) else { return }
        defaults.set(d, forKey: "settings")
    }
}

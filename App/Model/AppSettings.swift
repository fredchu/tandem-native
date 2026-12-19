import Foundation
import Observation

enum ThemeChoice: Hashable, Codable { case system, fixed(ThemeID) }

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
        var anchor: [String: String] = [:]
        var bookList = false
        var fontSize = 17.0
        var lineHeight = 1.85
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loading = true
    private var s = Saved() { didSet { save() } }
    @ObservationIgnored private var anchors: [String: String] = [:] // 捲動位置變動頻繁，不觸發重畫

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
    var fontSize: Double { get { s.fontSize } set { s.fontSize = newValue } }
    var lineHeight: Double { get { s.lineHeight } set { s.lineHeight = newValue } }

    func order(_ shelf: Shelf) -> [String] { s.order[shelf.rawValue] ?? [] }
    func setOrder(_ names: [String], _ shelf: Shelf) { s.order[shelf.rawValue] = names }
    func group(_ shelf: Shelf) -> String { s.group[shelf.rawValue] ?? ItemGroup.all }
    func setGroup(_ id: String, _ shelf: Shelf) { if group(shelf) != id { s.group[shelf.rawValue] = id } }

    func anchor(_ key: String) -> String? { anchors[key] }
    func setAnchor(_ id: String?, _ key: String) { anchors[key] = id }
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

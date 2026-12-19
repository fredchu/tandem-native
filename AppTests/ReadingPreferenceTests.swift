import Foundation
import Testing
@testable import TandemNative

@MainActor struct ReadingPreferenceTests {
    @Test func oldPreferencesKeepTheirValues() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let settings = AppSettings(defaults: defaults)
        settings.fontSize = 22
        settings.theme = .fixed(.kraft)
        var old = try #require(JSONSerialization.jsonObject(with: defaults.data(forKey: "settings")!) as? [String: Any])
        old.removeValue(forKey: "typography")
        defaults.set(try JSONSerialization.data(withJSONObject: old), forKey: "settings")
        let restored = AppSettings(defaults: defaults)
        #expect(restored.fontSize == 22)
        #expect(restored.theme == .fixed(.kraft))
        #expect(restored.typography.font == "sans")
        restored.typography.layout = "pages"
        #expect(AppSettings(defaults: defaults).typography.layout == "pages")
    }
}

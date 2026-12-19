import SwiftUI
import TandemKit

@main
struct TandemNativeApp: App {
    @State private var store = Self.makeStore()
    @State private var settings = AppSettings(defaults: Self.defaults)
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if CommandLine.arguments.contains("-gallery") { ThemeGallery() }
                else { RootView() }
                #else
                RootView()
                #endif
            }
                .environment(store)
                .environment(settings)
                .modifier(ShelfAppearance(settings: settings))
                .environment(\.locale, Locale(identifier: "zh_TW"))
                .task { store.start() }
        }
        .onChange(of: phase) { _, new in
            if new == .active { Task { await store.refresh() } } else { settings.persistAnchors() }
        }
    }

    private static func makeStore() -> LibraryStore {
        #if DEBUG
        if CommandLine.arguments.contains("-demo") { return .preview(DemoLibrary.items(), status: DemoLibrary.status) }
        if CommandLine.arguments.contains("-empty") { return .preview([], status: SyncStatus()) }
        #endif
        let info = Bundle.main.infoDictionary ?? [:]
        let base = (info["TandemBaseURL"] as? String).flatMap(URL.init(string:)) ?? URL(string: "http://localhost")!
        let root = URL.applicationSupportDirectory.appending(path: "Tandem", directoryHint: .isDirectory)
        return LibraryStore(environment: TandemEnvironment(baseURL: base, root: root, allowsWrites: info["TandemAllowsWrites"] as? String == "YES"))
    }

    private static var defaults: UserDefaults {
        #if DEBUG
        if CommandLine.arguments.contains("-fresh") {
            UserDefaults.standard.removePersistentDomain(forName: "uitest")
            return UserDefaults(suiteName: "uitest")!
        }
        #endif
        return .standard
    }
}

// 在外框套用深色之前讀取系統外觀，讓內文和設定仍可跟隨系統。
private struct ShelfAppearance: ViewModifier {
    let settings: AppSettings
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .environment(\.palette, Palette(settings.themeID(systemDark: scheme == .dark)))
            .environment(\.colorScheme, .dark)
    }
}

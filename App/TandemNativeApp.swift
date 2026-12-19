import SwiftUI
import TandemKit

@main
struct TandemNativeApp: App {
    @State private var store = Self.makeStore()
    @State private var settings = AppSettings(defaults: Self.defaults)
    @State private var appearance = SystemAppearance()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(store)
                .environment(settings)
                .environment(appearance)
                .environment(\.palette, Palette(settings.themeID(systemDark: appearance.isDark)))
                .environment(\.locale, Locale(identifier: "zh_TW"))
                .background(AppearanceReader(appearance: appearance))
                .preferredColorScheme(.dark) // 外框永遠是深褐，系統元件跟著用深色外觀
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

// App 自己固定用深色外觀，所以系統目前是淺是深要從視窗場景讀
@Observable
final class SystemAppearance { var isDark = false }

private struct AppearanceReader: UIViewRepresentable {
    let appearance: SystemAppearance
    func makeUIView(context: Context) -> Probe { Probe(appearance) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private let appearance: SystemAppearance
        private var token: UITraitChangeRegistration?
        init(_ a: SystemAppearance) { appearance = a; super.init(frame: .zero); isUserInteractionEnabled = false }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene else { return }
            read(scene)
            if token == nil {
                token = scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { [weak self] (s: UIWindowScene, _) in self?.read(s) }
            }
        }
        private func read(_ scene: UIWindowScene) {
            let dark = scene.traitCollection.userInterfaceStyle == .dark
            if appearance.isDark != dark { appearance.isDark = dark }
        }
    }
}

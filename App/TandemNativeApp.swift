import BackgroundTasks
import SwiftUI
import TandemKit

@main
struct TandemNativeApp: App {
    @UIApplicationDelegateAdaptor(AudioAppDelegate.self) private var audioDelegate
    @State private var store: LibraryStore
    @State private var playback: Playback
    @State private var settings = AppSettings(defaults: Self.defaults)
    @State private var appearance = SystemAppearance()
    @Environment(\.scenePhase) private var phase

    init() {
        let store = Self.makeStore()
        store.openEarly() // 在背景先讀書櫃，跟系統搭第一個畫面同時進行
        _store = State(initialValue: store)
        let playback = Playback(store.playback)
        _playback = State(initialValue: playback)
        #if DEBUG
        DemoPlayback.begin(playback, store.items)
        #endif
        audioDelegate.store = store
    }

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
                .environment(playback)
                .environment(settings)
                .environment(\.palette, Palette(settings.themeID(systemDark: appearance.isDark)))
                .environment(\.colorScheme, .dark)
                .background(AppearanceReader(appearance: appearance))
                .environment(\.locale, Locale(identifier: "zh_TW"))
                .task { store.start() }
                #if os(visionOS)
                .frame(minWidth: 760, minHeight: 600)
                #endif
        }
        #if os(visionOS)
        .defaultSize(Self.windowSize)
        .windowResizability(.contentMinSize)
        #endif
        .onChange(of: phase) { _, new in
            #if os(visionOS)
            // 按旋鈕回主畫面只到 inactive，不進背景（26.2 模擬器實測）；真眼鏡上 inactive 也會一秒就恢復，所以要等一下才算離開
            store.playback.setPresence(new == .active ? .here : new == .background ? .gone : .leaving)
            #endif
            if new == .active { Task { await store.refresh() } } else { settings.persistAnchors() }
            if new == .background { Self.askForWakeUp() }
        }
        .backgroundTask(.appRefresh(Self.wakeUp)) {
            await Self.askForWakeUp() // 系統一次只排一回，醒來就先排下一回
            _ = await store.backgroundUpdate()
        }
    }

    #if os(visionOS)
    private static var windowSize: CGSize {
        #if DEBUG
        if CommandLine.arguments.contains("-smallWindow") { return CGSize(width: 760, height: 600) } // 拍最小的樣子
        #endif
        return CGSize(width: 1100, height: 820)
    }
    #endif

    // 請系統之後找時間喚醒更新；什麼時候醒由系統決定，最快一小時後
    nonisolated private static let wakeUp = "tandem.refresh"
    private static func askForWakeUp() {
        let request = BGAppRefreshTaskRequest(identifier: wakeUp)
        request.earliestBeginDate = .now + 3600
        try? BGTaskScheduler.shared.submit(request)
    }

    private static func makeStore() -> LibraryStore {
        #if DEBUG
        if CommandLine.arguments.contains("-demo") {
            var status = DemoLibrary.status
            if CommandLine.arguments.contains("-phase") { status.link = .offline }
            if CommandLine.arguments.contains("-unreadable") { status.unreadableItems = 3 }
            return .preview(DemoLibrary.items(), status: status, audio: DemoPlayback.load)
        }
        if CommandLine.arguments.contains("-empty") { return .preview([], status: SyncStatus()) }
        #endif
        let info = Bundle.main.infoDictionary ?? [:]
        let base = (info["TandemBaseURL"] as? String).flatMap(URL.init(string:)) ?? URL(string: "http://localhost")!
        #if DEBUG
        // 介面測試：連指定的示範伺服器，資料放另一個資料夾。加 -writes 才送出進度，給測試自己開的假伺服器用
        if let i = CommandLine.arguments.firstIndex(of: "-server"), let url = URL(string: CommandLine.arguments[i + 1]) {
            let root = URL.applicationSupportDirectory.appending(path: "TandemTest", directoryHint: .isDirectory)
            if CommandLine.arguments.contains("-fresh") { try? FileManager.default.removeItem(at: root) }
            return LibraryStore(environment: TandemEnvironment(baseURL: url, root: root, allowsWrites: CommandLine.arguments.contains("-writes") && url.host() == "localhost"))
        }
        #endif
        let root = URL.applicationSupportDirectory.appending(path: "Tandem", directoryHint: .isDirectory)
        return LibraryStore(environment: TandemEnvironment(baseURL: base, root: root, allowsWrites: info["TandemAllowsWrites"] as? String == "YES"))
    }

    private static var defaults: UserDefaults {
        #if DEBUG
        let fresh = CommandLine.arguments.contains("-fresh")
        if fresh || CommandLine.arguments.contains("-keep") { // -keep：沿用上次測試的設定，驗證重開後的位置
            let suite = UserDefaults(suiteName: "uitest")!
            if fresh { suite.removePersistentDomain(forName: "uitest") }
            return suite
        }
        #endif
        return .standard
    }
}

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
            // 只覆寫這個視窗。系統提示框繼承深色，場景仍反映系統外觀。
            window?.overrideUserInterfaceStyle = .dark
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

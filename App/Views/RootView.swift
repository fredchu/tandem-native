import SwiftUI
import TandemKit

enum RootTab: Hashable { case home, articles, books, listen, search }

struct RootView: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(Playback.self) private var playback
    @Namespace private var player
    // 「正在聽」開著沒有，一定要放在這裡。放進 Playback 的話，打開的瞬間整個 TabView 會重畫，
    // 系統就找不到迷你播放器，變成從畫面正中間放大（iOS 26.3 實測）
    @State private var opened: Playback.Origin?
    @State private var tab = Self.first

    // 拍照用：-tab articles|books|listen|search，打開就在那一頁
    private static var first: RootTab {
        #if DEBUG
        let words = CommandLine.arguments
        if let i = words.firstIndex(of: "-tab"), words.indices.contains(i + 1) {
            switch words[i + 1] {
            case "articles": return .articles
            case "books": return .books
            case "listen": return .listen
            case "search": return .search
            default: break
            }
        }
        #endif
        return .home
    }

    #if DEBUG
    @State private var testAlert = CommandLine.arguments.contains("-testAlert")
    #endif

    #if !os(visionOS)
    private var shrink: TabBarMinimizeBehavior {
        #if DEBUG
        if CommandLine.arguments.contains("-wideBar") { return .never } // 量分頁列展開時的對比
        #endif
        return .onScrollDown
    }
    #endif

    var body: some View {
        TabView(selection: $tab) {
            Tab("在讀", systemImage: "bookmark", value: .home) { HomeView().environment(\.isShownTab, tab == .home) }
            Tab("文章", systemImage: "doc.text", value: .articles) { ShelfView(shelf: .articles, title: "文章").environment(\.isShownTab, tab == .articles) }
            Tab("書", systemImage: "books.vertical", value: .books) { ShelfView(shelf: .books, title: "書").environment(\.isShownTab, tab == .books) }
            Tab("聽", systemImage: "headphones", value: .listen) { ShelfView(shelf: .listen, title: "聽").environment(\.isShownTab, tab == .listen) }
            Tab(value: .search, role: .search) { SearchView().environment(\.isShownTab, tab == .search) }
        }
        #if !os(visionOS)
        .tabBarMinimizeBehavior(shrink)
        // 白書卡捲到分頁列後面時，系統會把玻璃翻成白色，選中的圖示就看不見。用系統的清楚邊緣，底下保持深色
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        #endif
        .tint(palette.tapeInk)
        .miniPlayer(playback, in: player)
        .modifier(PresentsShare())
        .environment(\.playerSpace, player)
        .environment(\.openPlayer) { opened = $0 }
        #if DEBUG
        .onAppear { if CommandLine.arguments.contains("-nowPlaying") { opened = .mini } }
        #endif
        .modifier(AsksSoundConflict(where: opened == nil))
        .modifier(RemembersListening())
        .fullScreenCover(item: $opened) { from in
            NowPlaying()
                .presentationBackground(palette.tape) // 不然放大途中旁邊會露出黑底
                .onChange(of: playback.itemID) { _, id in if id == nil { opened = nil } }
                .grows(from: from, in: player, calm: calm)
        }
        #if DEBUG
        .alert("外觀測試", isPresented: $testAlert) { Button("完成") {} }
        #endif
    }
}

// 獨立出來，播放狀態變動時才不會讓整個 TabView 重畫
private struct RemembersListening: ViewModifier {
    @Environment(Playback.self) private var playback
    @Environment(AppSettings.self) private var settings
    func body(content: Content) -> some View {
        content
            .onChange(of: playback.isPlaying ? playback.itemID : nil, initial: true) { _, id in if let id { settings.setHeard(id, true) } }
            .onChange(of: playback.reading) { _, id in if let id, !(playback.isPlaying && playback.isCurrent(id)) { settings.setHeard(id, false) } }
    }
}

extension EnvironmentValues {
    @Entry var playerSpace: Namespace.ID?
    @Entry var openPlayer: (Playback.Origin) -> Void = { _ in } // 放大成「正在聽」
    @Entry var isShownTab = false
    @Entry var isShownPage = true // 左右滑的分頁裡，目前停在的那一頁
}

// 從「正在聽」或迷你播放器按「看全文」：在目前這個分頁推入閱讀畫面。已經開著同一篇就不再開
struct OpensFullText: ViewModifier {
    @Environment(Playback.self) private var playback
    @Environment(\.isShownTab) private var shown
    @State private var id: String?
    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $id) { ReaderView(id: $0) { _ in nil } }
            .onChange(of: playback.fullText) { _, new in
                guard shown, let new else { return }
                playback.fullText = nil
                if playback.reading != new { id = new }
            }
    }
}

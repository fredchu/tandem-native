import SwiftUI
import TandemKit

enum RootTab: Hashable { case home, articles, books, listen, search }

struct RootView: View {
    @Environment(\.palette) private var palette
    @State private var tab = RootTab.home

    #if DEBUG
    @State private var testAlert = CommandLine.arguments.contains("-testAlert")
    #endif

    var body: some View {
        TabView(selection: $tab) {
            Tab("在讀", systemImage: "bookmark", value: .home) { HomeView() }
            Tab("文章", systemImage: "doc.text", value: .articles) { ShelfView(shelf: .articles, title: "文章") }
            Tab("書", systemImage: "books.vertical", value: .books) { ShelfView(shelf: .books, title: "書") }
            Tab("聽", systemImage: "headphones", value: .listen) { ShelfView(shelf: .listen, title: "聽") }
            Tab(value: .search, role: .search) { SearchView() }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tint(palette.tapeInk)
        #if DEBUG
        .alert("外觀測試", isPresented: $testAlert) { Button("完成") {} }
        #endif
    }
}

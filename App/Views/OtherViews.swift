import SwiftUI
import TandemKit

struct HomeView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @State private var showsSettings = false

    var body: some View {
        let reading = Array(Shelving.unfinished(store.items).prefix(13))
        let arrivals = Shelving.arrivals(store.items)
        NavigationStack {
            List {
                if let top = reading.first {
                    NavigationLink(value: top.id) { ResumeCard(item: top) }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 12, trailing: 16))
                        .listRowSeparator(.hidden).listRowBackground(palette.tape)
                }
                rows("最近", Array(reading.dropFirst()))
                ForEach(Shelving.sections(arrivals, by: .added)) { section in
                    rows("新進來的 · " + section.title, section.items)
                }
            }
            .listStyle(.plain)
            .tapeBackground()
            .refreshable { await store.refresh() }
            .overlay { if reading.isEmpty, arrivals.isEmpty { EmptyGroup() } }
            .navigationTitle("並讀")
            .safeAreaInset(edge: .top, spacing: 0) {
                if !store.status.line.isEmpty {
                    HStack {
                        if store.status.link == .offline { StateMark(kind: .noNetwork).accessibilityHidden(true) }
                        Text(store.status.line).fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote).foregroundStyle(palette.tapeInk)
                    .padding(.horizontal).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading).background(palette.tape)
                }
            }
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("設定", systemImage: "gearshape") { showsSettings = true } } }
            .navigationDestination(for: String.self) { ReaderView(id: $0, next: Shelving.next(after: $0, in: reading + arrivals)) }
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
    }

    @ViewBuilder private func rows(_ title: String, _ items: [LibraryItem]) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    NavigationLink(value: item.id) { ItemRow(item: item) }
                        .navigationLinkIndicatorVisibility(.hidden)
                        .contextMenu { ItemMenu(item: item) }
                        .listRowBackground(palette.tape).listRowSeparatorTint(palette.tapeLine.opacity(0.45))
                }
            } header: { Text(title).font(.title3.weight(.bold)).foregroundStyle(.white) }
        }
    }
}

extension SyncStatus {
    // 標題底下那一行。平常不說話，只有還沒搬完或沒網路才出現
    var line: String {
        switch phase {
        case let .texts(done, total) where total > 0: return "正在把書櫃搬進手機 \(done)／\(total)"
        default: break
        }
        let when = lastSuccess.map { $0.formatted(.dateTime.month(.defaultDigits).day().hour().minute()) }
        return switch link {
        case .offline: when.map { "沒網路，顯示 \($0) 的書櫃" } ?? "沒網路"
        case .unauthorized: "伺服器不認得這支手機，請確認 Tailscale"
        default: ""
        }
    }
}

struct ResumeCard: View {
    let item: LibraryItem
    @Environment(\.palette) private var palette

    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Stripes(id: item.id).frame(height: 5)
            VStack(alignment: .leading, spacing: 8) {
                Text(CatNo.text(item.no)).font(.numeral(15)).tracking(0.9).foregroundStyle(palette.ink3)
                Text(item.title).font(.title2.weight(.bold)).foregroundStyle(palette.ink).lineLimit(size.isAccessibilitySize ? nil : 3).fixedSize(horizontal: false, vertical: true)
                let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                layout {
                    if !item.author.isEmpty { Text(item.author) }
                    if let chapter = item.progressChapter { Text("第 \(chapter + 1) 章") }
                    if let date = item.progressAt { Text(date, format: .relative(presentation: .named)) }
                }
                .font(.subheadline).foregroundStyle(palette.ink2)
                HStack(spacing: 12) {
                    Rectangle().fill(palette.rule).frame(height: 4)
                        .overlay(alignment: .leading) { Rectangle().fill(palette.ink).scaleEffect(x: item.progress ?? 0, anchor: .leading) }
                    Text("\(Int(((item.progress ?? 0) * 100).rounded()))%").font(.numeral(17, relativeTo: .headline)).foregroundStyle(palette.ink)
                }
                .padding(.top, 4)
                layout {
                    let state: StateMarkKind = switch item.text {
                    case .complete: .saved
                    case .partial, .queued: .saving
                    case .failed: .error
                    case .none: .idle
                    }
                    HStack {
                        StateMark(kind: state).accessibilityHidden(true)
                        Text(state.label)
                    }.font(.footnote).foregroundStyle(palette.ink2)
                    if !size.isAccessibilitySize { Spacer(minLength: 0) }
                    Label("繼續讀", systemImage: "book")
                        .font(.headline).foregroundStyle(palette.ink)
                        .frame(minHeight: 44).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(16)
        }
        .background(palette.card)
        .accessibilityElement(children: .combine)
    }
}

struct BookGrid: View {
    let group: ItemGroup
    let anchorKey: String
    var insets = EdgeInsets()
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @State private var position = ScrollPosition(idType: String.self)
    @Environment(LibraryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric private var cell = 100.0

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 260 : min(cell, 160)), spacing: 14, alignment: .top)], spacing: 20) {
                ForEach(group.sections.flatMap(\.items)) { item in
                    NavigationLink(value: item.id) { BookCell(item: item) }.buttonStyle(.plain).contextMenu { ItemMenu(item: item) }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, 16)
        }
        .refreshable { await store.refresh() }
        .scrollPosition($position, anchor: .top)
        .contentMargins(.top, insets.top + 4, for: .scrollContent)
        .contentMargins(.bottom, insets.bottom, for: .scrollContent)
        .background(palette.tape)
        .onAppear { if let a = settings.anchor(anchorKey) { position.scrollTo(id: a, anchor: .top) } }
        .onScrollPhaseChange { _, p in if p == .idle, let id = position.viewID(type: String.self) { settings.setAnchor(id, anchorKey) } }
        .overlay { if group.count == 0 { EmptyGroup() } }
    }
}

private struct BookCell: View {
    let item: LibraryItem
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Cover(item: item).aspectRatio(2 / 3, contentMode: .fit)
                .overlay(alignment: .bottom) { if let p = item.progress, p > 0.005, p < 0.995 { ProgressLine(value: p).background(palette.tape) } }
            Text(item.title).font(.footnote.weight(.semibold)).foregroundStyle(.white).lineLimit(2)
            if !item.author.isEmpty { Text(item.author).font(.caption).foregroundStyle(palette.tapeDim).lineLimit(1) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct Cover: View {
    let item: LibraryItem
    @Environment(\.palette) private var palette
    @State private var image: UIImage?
    var body: some View {
        Color.clear.overlay {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else {
                VStack(spacing: 0) {
                    Stripes(id: item.id).frame(height: 5)
                    Text(item.title).font(.subheadline.weight(.bold)).foregroundStyle(palette.ink).lineLimit(4)
                        .padding(8).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    Text(CatNo.text(item.no)).font(.numeral(13, relativeTo: .caption)).foregroundStyle(palette.ink3)
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(palette.card)
            }
        }
        .clipped()
        .accessibilityHidden(true)
        .task(id: item.coverFile) {
            guard let f = item.coverFile else { image = nil; return }
            image = await UIImage(contentsOfFile: f.path)?.byPreparingThumbnail(ofSize: CGSize(width: 400, height: 600))
        }
    }
}

struct SearchView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @State private var query = ""
    var body: some View {
        let hits = Shelving.search(store.items, query)
        NavigationStack {
            List(hits) { item in
                NavigationLink(value: item.id) { ItemRow(item: item) }
                    .navigationLinkIndicatorVisibility(.hidden).contextMenu { ItemMenu(item: item) }
                    .listRowBackground(palette.tape).listRowSeparatorTint(palette.tapeLine.opacity(0.45))
            }
            .listStyle(.plain)
            .tapeBackground()
            .overlay {
                if query.allSatisfy(\.isWhitespace) {
                    ContentUnavailableView("找書名、作者、來源", systemImage: "magnifyingglass", description: Text("可以打好幾個詞，用空格分開。沒網路也能找。"))
                } else if hits.isEmpty { ContentUnavailableView("找不到符合的項目", systemImage: "magnifyingglass", description: Text("試試少打幾個字，或換個關鍵字。")) }
            }
            .navigationTitle("搜尋")
            .toolbarTitleDisplayMode(.inlineLarge)
            .navigationDestination(for: String.self) { ReaderView(id: $0, next: Shelving.next(after: $0, in: hits)) }
        }
        .searchable(text: $query, prompt: "書名、作者、來源")
    }
}

struct ArrangeView: View {
    let shelf: Shelf
    @State var groups: [ItemGroup]
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    init(shelf: Shelf, groups: [ItemGroup]) {
        self.shelf = shelf
        _groups = State(initialValue: groups.filter { $0.id != ItemGroup.all })
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(groups) { g in
                        HStack {
                            Text(g.title)
                            Spacer()
                            Text("\(g.count)").font(.numeral(17, relativeTo: .body)).foregroundStyle(.secondary)
                        }
                        .contextMenu { if shelf != .listen { Button(shelf == .articles ? "搬到「書」" : "搬到「文章」") { move(g) } } }
                    }
                    .onMove { groups.move(fromOffsets: $0, toOffset: $1); settings.setOrder(groups.map(\.id), shelf) }
                } footer: { if shelf != .listen { Text("拖右邊的把手換順序。長按一組，可以搬到\(shelf == .articles ? "「書」" : "「文章」")。") } }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("整理分組")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } } }
        }
        .sheetStyle(palette)
    }

    private func move(_ g: ItemGroup) {
        settings.overrides[g.id] = shelf == .articles ? .books : .articles
        groups.removeAll { $0.id == g.id }
    }
}

extension View {
    // 書櫃的設定與整理屬於外框，深底搭配磁帶字色。
    func sheetStyle(_ p: Palette) -> some View { tint(p.tapeInk).preferredColorScheme(.dark) }
}

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            Form {
                Section("主題") {
                    Picker("外觀", selection: $settings.theme) {
                        Text("跟系統").tag(ThemeChoice.system)
                        ForEach(ThemeID.allCases) { Text($0.name).tag(ThemeChoice.fixed($0)) }
                    }
                    if settings.theme == .system {
                        Picker("白天用", selection: $settings.light) { ForEach(ThemeID.allCases.filter { !$0.isDark }) { Text($0.name) } }
                        Picker("晚上用", selection: $settings.dark) { ForEach(ThemeID.allCases.filter(\.isDark)) { Text($0.name) } }
                    }
                }
                Section("手機裡") {
                    LabeledContent("文字存好了", value: "\(store.items.count { $0.text == .complete })／\(store.items.count)")
                    LabeledContent("上次更新", value: store.status.lastSuccess?.formatted(.relative(presentation: .named)) ?? "還沒更新過")
                    LabeledContent("還沒送出的進度", value: "\(store.status.pendingWrites) 筆")
                    if store.status.deadWrites > 0 { LabeledContent("送不出去的", value: "\(store.status.deadWrites) 筆") }
                }
                Section { LabeledContent("版本", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") }
            }
            .navigationTitle("設定")
            .toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } } }
        }
        .sheetStyle(palette)
    }
}

// U4 才做完整；先確認導覽推入與返回
struct ReaderView: View {
    let id: String
    let next: String?
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    var body: some View {
        let item = store.items.first { $0.id == id }
        ScrollView { Text(item?.title ?? "找不到").font(.title2.bold()).foregroundStyle(palette.ink).padding(22).frame(maxWidth: .infinity, alignment: .leading) }
            .background(palette.card).padding(.horizontal, 8)
            .background(palette.tape.ignoresSafeArea())
            .navigationTitle(CatNo.text(item?.no)).toolbarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .tabBar)
    }
}

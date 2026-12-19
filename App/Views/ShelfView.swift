import SwiftUI
import TandemKit

@Observable
final class PagerState {
    var progress = 0.0 // 小數頁碼，只有分組列讀它；清單不跟著重畫
}

struct ShelfView: View {
    let shelf: Shelf
    let title: String
    @Environment(LibraryStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @State private var groups: [ItemGroup] = []
    @State private var onDeviceOnly = false
    @State private var arranging = false

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            GroupPager(shelf: shelf, groups: groups)
                .background(palette.tape.ignoresSafeArea())
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inlineLarge)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("排序與篩選", systemImage: "line.3.horizontal.decrease") {
                            Picker("排序", selection: $settings.sort) { ForEach(SortKey.allCases, id: \.self) { Text($0.name) } }
                            Toggle("只看手機裡的", systemImage: "iphone", isOn: $onDeviceOnly)
                            if shelf == .books {
                                Picker("樣子", selection: $settings.bookList) { Label("封面", systemImage: "square.grid.2x2").tag(false); Label("清單", systemImage: "list.bullet").tag(true) }
                            }
                            Button("整理分組", systemImage: "arrow.up.arrow.down") { arranging = true }
                        }
                    }
                }
                .navigationDestination(for: String.self) { id in ReaderView(id: id, next: nextID(after: id)) }
        }
        .sheet(isPresented: $arranging) { ArrangeView(shelf: shelf, groups: groups) }
        .onChange(of: key, initial: true) { groups = make() }
    }

    private struct Key: Equatable { var items: [LibraryItem]; var sort: SortKey; var overrides: [String: Shelf]; var order: [String]; var device: Bool }
    private var key: Key { Key(items: store.items, sort: settings.sort, overrides: settings.overrides, order: settings.order(shelf), device: onDeviceOnly) }
    private func make() -> [ItemGroup] {
        Shelving.groups(store.items, shelf: shelf, sort: settings.sort, overrides: settings.overrides, order: settings.order(shelf), onDeviceOnly: onDeviceOnly)
    }
    private func nextID(after id: String) -> String? {
        let g = groups.first { $0.id == settings.group(shelf) } ?? groups.first
        guard let items = g?.sections.flatMap(\.items), let i = items.firstIndex(where: { $0.id == id }), i + 1 < items.count else { return nil }
        return items[i + 1].id
    }
}

// 左右滑換分組：內容與上面的玻璃分組列是同一個控制的兩個把手
struct GroupPager: View {
    let shelf: Shelf
    let groups: [ItemGroup]
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pager = PagerState()
    @State private var position = ScrollPosition(idType: String.self)
    @State private var selected = ItemGroup.all
    @State private var restored = false
    @State private var dim = false

    var body: some View {
        GeometryReader { geo in
            let insets = EdgeInsets(top: geo.safeAreaInsets.top, leading: 0, bottom: geo.safeAreaInsets.bottom, trailing: 0)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(groups) { g in
                        page(g, insets)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(g.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: Double.self) { g in
                g.containerSize.width > 0 ? g.contentOffset.x / g.containerSize.width : 0
            } action: { _, p in
                pager.progress = p
                let i = Int(p.rounded())
                if groups.indices.contains(i), restored, selected != groups[i].id { selected = groups[i].id }
            }
            .opacity(dim ? 0 : 1)
            .ignoresSafeArea()
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            if groups.count > 1 { GroupStrip(groups: groups, selected: selected, pager: pager, pick: pick) }
        }
        .sensoryFeedback(.selection, trigger: selected) { _, _ in restored }
        .onChange(of: selected) { if restored { settings.setGroup(selected, shelf) } }
        .onChange(of: groups.map(\.id), initial: true) { restore() }
    }

    @ViewBuilder private func page(_ g: ItemGroup, _ insets: EdgeInsets) -> some View {
        let key = "\(shelf.rawValue)/\(g.id)"
        if shelf == .books, !settings.bookList { BookGrid(group: g, anchorKey: key, insets: insets) }
        else { ItemList(group: g, anchorKey: key, insets: insets) }
    }

    private func restore() {
        guard !groups.isEmpty else { return }
        let want = settings.group(shelf)
        let id = groups.contains { $0.id == want } ? want : ItemGroup.all
        selected = id
        position.scrollTo(id: id)
        pager.progress = Double(groups.firstIndex { $0.id == id } ?? 0)
        restored = true
    }

    private func pick(_ id: String) {
        guard let to = groups.firstIndex(where: { $0.id == id }), let from = groups.firstIndex(where: { $0.id == selected }), to != from else { return }
        if abs(to - from) == 1, !reduceMotion {
            withAnimation(.snappy(duration: 0.32)) { position.scrollTo(id: id) }
        } else {
            // 隔很遠就不要飛過中間幾百列：淡出、換頁、淡入
            withAnimation(.easeOut(duration: 0.12)) { dim = true } completion: {
                position.scrollTo(id: id)
                withAnimation(.easeOut(duration: 0.2)) { dim = false }
            }
        }
    }
}

struct GroupStrip: View {
    let groups: [ItemGroup]
    let selected: String
    let pager: PagerState
    let pick: (String) -> Void
    @Environment(\.palette) private var palette
    @State private var frames: [String: CGRect] = [:]
    @State private var position = ScrollPosition()
    @State private var viewport = 0.0

    nonisolated private static let space = "strip"

    var body: some View {
        let ordered = groups.compactMap { frames[$0.id] }
        let pill = ordered.count == groups.count ? Indicator.frame(progress: pager.progress, frames: ordered) : nil
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                labels(palette.tapeInk, active: true)
                if let pill {
                    // 同一排字畫兩次：底片蓋到哪裡，墨字就露到哪裡
                    ZStack(alignment: .topLeading) {
                        Capsule().fill(.white).frame(width: pill.width, height: pill.height).offset(x: pill.minX, y: pill.minY)
                        labels(Color(hex: 0x1A1A1A), active: false)
                            .mask(alignment: .topLeading) { Capsule().frame(width: pill.width, height: pill.height).offset(x: pill.minX, y: pill.minY) }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .coordinateSpace(.named(Self.space))
            .padding(4)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("groupStrip")
        .scrollPosition($position)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { viewport = $0 }
        .frame(maxWidth: ordered.last.map { $0.maxX + 8 }) // 裝不滿就縮到內容寬
        .clipShape(.capsule)
        .glassEffect(.regular.tint(palette.tape.opacity(0.55)), in: .capsule)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: pill) { _, p in
            guard let p, let last = ordered.last, viewport > 0 else { return }
            position.scrollTo(x: Indicator.offset(center: p.midX + 4, viewport: viewport, content: last.maxX + 8))
        }
    }

    private func labels(_ color: Color, active: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                Button { pick(g.id) } label: {
                    Text(g.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(color)
                        .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44).contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(Self.space)) } action: { if active { frames[g.id] = $0 } }
                .accessibilityLabel("\(g.title)，第 \(i + 1) 組，共 \(groups.count) 組，\(g.count) 篇")
                .accessibilityAddTraits(g.id == selected ? .isSelected : [])
                .accessibilityIdentifier(active ? "group.\(g.id == ItemGroup.all ? "all" : g.id)" : "")
            }
        }
    }
}

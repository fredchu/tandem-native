import SwiftUI
import TandemKit

@Observable
final class PagerState {
    var progress = 0.0 // 小數頁碼，只有分組列讀它；清單不跟著重畫
    private(set) var settled: String? // 停下來那一組；換了才震一下、才存
    private(set) var changes = 0

    func jump(to i: Int, _ ids: [String]) {
        progress = Double(i)
        settled = ids.indices.contains(i) ? ids[i] : settled
    }
    func moved(_ p: Double, _ ids: [String]) { progress = p }
    func rest(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let id = ids[min(max(Int(progress.rounded()), 0), ids.count - 1)]
        if id != settled { settled = id; changes += 1 }
    }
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
        let shown = groups.isEmpty ? make() : groups // 第一遍就要有，不要先畫一張空的
        NavigationStack {
            GroupPager(shelf: shelf, groups: shown) { arranging = true }
                .environment(\.showAll, onDeviceOnly ? { onDeviceOnly = false } : nil)
                .background(palette.tape.ignoresSafeArea())
                .tapeTitle(title, subtitle: store.items.isEmpty ? "" : [onDeviceOnly ? "只看\(Device.name)裡的" : "", store.status.trouble].filter { !$0.isEmpty }.joined(separator: " · "), wide: shelf == .books && !settings.bookList)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("排序與篩選", systemImage: onDeviceOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease") {
                            Picker("排序", selection: $settings.sort) { ForEach(SortKey.allCases, id: \.self) { Text($0.name) } }
                            Toggle("只看\(Device.name)裡的", systemImage: Device.icon, isOn: $onDeviceOnly)
                            if shelf == .books {
                                Picker("樣子", selection: $settings.bookList) { Label("封面", systemImage: "square.grid.2x2").tag(false); Label("清單", systemImage: "list.bullet").tag(true) }
                            }
                        }
                        .quietMenu()
                        // iOS 27.2 的工具列只收名字，不收 accessibilityValue，所以狀態寫在名字裡
                        .accessibilityLabel(onDeviceOnly ? "排序與篩選，只看\(Device.name)裡的" : "排序與篩選")
                    }
                }
                .modifier(OpensFullText())
                .navigationDestination(for: String.self) { id in ReaderView(id: id, next: nextID(after:)) }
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
    let arrange: () -> Void
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var pager = PagerState()
    @State private var position = ScrollPosition(idType: String.self)
    @State private var selected = ItemGroup.all
    @State private var restored = false
    @State private var dim = false
    @State private var turning: Task<Void, Never>? // 正在轉向：位置還沒對好，這時的頁碼不算

    private var ids: [String] { groups.map(\.id) }
    private var wide: Bool { shelf == .books && !settings.bookList } // 封面牆
    private var reduceMotion: Bool {
        #if os(visionOS)
        return true // 眼鏡用點的換組，不左右滑；整面內容橫移也容易暈
        #else
        #if DEBUG
        if CommandLine.arguments.contains("-reduceMotion") { return true }
        #endif
        return systemReduceMotion
        #endif
    }

    var body: some View {
        GeometryReader { geo in
            let safe = geo.safeAreaInsets, side = Column.side(geo.size.width, wide: wide)
            let insets = EdgeInsets(top: safe.top, leading: safe.leading + side, bottom: safe.bottom, trailing: safe.trailing + side) // 內容鋪滿整個螢幕，瀏海與圓角由清單自己讓開
            if reduceMotion { fading(insets) } else { sliding(insets) }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            if groups.count > 1 { GroupStrip(groups: groups, selected: selected, pager: pager, wide: wide, pick: pick, arrange: arrange) }
        }
        .sensoryFeedback(.selection, trigger: pager.changes)
        .onChange(of: pager.changes) { if let id = pager.settled { settings.setGroup(id, shelf) } }
        .onChange(of: ids, initial: true) { restore() }
    }

    // 減少動態：一次只放一組，換組淡入淡出，不橫移
    private func fading(_ insets: EdgeInsets) -> some View {
        ZStack {
            if let g = groups.first(where: { $0.id == selected }) {
                page(g, insets).id(g.id).transition(.opacity)
            }
        }
        .ignoresSafeArea()
        #if !os(visionOS)
        .gesture(HorizontalSwipe(direction: .left) { step(1) })
        .gesture(HorizontalSwipe(direction: .right) { step(-1) })
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pager.fade")
    }

    private func step(_ n: Int) { if let id = Indicator.step(from: selected, by: n, in: ids) { pick(id) } }

    private func sliding(_ insets: EdgeInsets) -> some View {
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(groups) { g in
                        page(g, insets)
                            .environment(\.isShownPage, g.id == selected)
                            .containerRelativeFrame([.horizontal, .vertical])
                            .id(g.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollIndicators(.hidden)
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGSize.self) { g in
                CGSize(width: g.containerSize.width, height: g.contentOffset.x)
            } action: { old, new in
                guard restored, turning == nil, old.width == new.width, new.width > 0 else { return }
                let p = new.height / new.width
                pager.moved(p, ids)
                let i = Int(p.rounded())
                if groups.indices.contains(i), selected != groups[i].id { selected = groups[i].id }
            }
            .onScrollPhaseChange { _, phase in if phase == .idle, restored, turning == nil { pager.rest(ids) } }
            .opacity(dim ? 0 : 1)
            .ignoresSafeArea()
            // 寬度剛變時內容總寬還是舊的，最後一組會超出範圍、被擋在前一組；總寬換新之後再捲一次
            .onScrollGeometryChange(for: Double.self) { $0.contentSize.width } action: { _, all in
                guard turning != nil, let id = pager.settled, let i = ids.firstIndex(of: id) else { return }
                position.scrollTo(x: Double(i) * all / Double(ids.count))
            }
            // 轉向後位置還照舊寬度算，會停在兩組中間，所以捲回記住的那一組
            .onGeometryChange(for: Double.self) { $0.size.width } action: { old, new in
                guard old > 0, restored, let id = pager.settled, let i = ids.firstIndex(of: id) else { return }
                position.scrollTo(x: Double(i) * new) // 用組名的話，第二次轉向時系統當成沒變，不會捲
                turning?.cancel()
                turning = Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !Task.isCancelled else { return }
                    selected = id
                    pager.jump(to: i, ids)
                    turning = nil
                }
            }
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
        pager.jump(to: groups.firstIndex { $0.id == id } ?? 0, ids)
        restored = true
    }

    private func pick(_ id: String) {
        guard let to = groups.firstIndex(where: { $0.id == id }), let from = groups.firstIndex(where: { $0.id == selected }), to != from else { return }
        if reduceMotion {
            pager.moved(Double(to), ids) // 底片直接到位
            withAnimation(.easeInOut(duration: 0.2)) { selected = id }
            pager.rest(ids)
        } else if abs(to - from) == 1 {
            withAnimation(.snappy(duration: 0.32)) { position.scrollTo(id: id) }
        } else {
            // 隔很遠就不要飛過中間幾百列：淡出、換頁、淡入
            withAnimation(.easeOut(duration: 0.12)) { dim = true } completion: {
                position.scrollTo(id: id)
                pager.moved(Double(to), ids)
                selected = id
                pager.rest(ids)
                withAnimation(.easeOut(duration: 0.2)) { dim = false }
            }
        }
    }
}

struct GroupStrip: View {
    let groups: [ItemGroup]
    let selected: String
    let pager: PagerState
    var wide = false
    let pick: (String) -> Void
    let arrange: () -> Void
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var size
    @State private var position = ScrollPosition()
    @State private var viewport = 0.0
    @State private var more = false
    @State private var whole = 0.0
    private var side: Double { Column.side(whole, wide: wide) }
    @State private var button = 48.0 // 「整理」多寬，字級大時會變寬
    // 裝不下時把每組撐開一點，讓邊緣切在某一組的字上，一看就知道右邊還有
    // 字寬直接算，不等畫出來再量：量一次就要整個畫面重排一次，開 App 時特別慢
    private var widths: [Double] {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        let font = UIFont.systemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline, compatibleWith: traits).pointSize, weight: .semibold)
        let words = groups.map { Double(ceil(($0.title as NSString).size(withAttributes: [.font: font]).width)) }
        let stretch = Indicator.stretch(words: words, room: whole - 32 - 2 * side - button)
        return words.map { max($0 + 28 + stretch, Device.keySide) }
    }
    @AccessibilityFocusState private var focus: String?

    var body: some View {
        let widths = widths
        var x = 0.0
        let frames = widths.map { w in defer { x += w + 2 }; return CGRect(x: x, y: 0, width: w, height: Device.keySide) }
        let content = x - 2 + 8
        let pill = Indicator.frame(progress: pager.progress, frames: frames)
        HStack(spacing: 0) {
            ScrollView(.horizontal) {
                labels(palette.tapeInk, widths, active: true)
                    .overlay(alignment: .topLeading) {
                        if let pill {
                            // 同一排字畫兩次：底片蓋到哪裡，墨字就露到哪裡
                            ZStack(alignment: .topLeading) {
                                Capsule().fill(.white).frame(width: pill.width).offset(x: pill.minX)
                                labels(Color(hex: 0x1A1A1A), widths, active: false)
                                    .mask(alignment: .topLeading) { Capsule().frame(width: pill.width).offset(x: pill.minX) }
                            }
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                        }
                    }
                .padding(4)
            }
            .scrollIndicators(.hidden)
            .accessibilityIdentifier("groupStrip")
            .scrollPosition($position)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.x + $0.containerSize.width < $0.contentSize.width - 1 } action: { more = $1 }
            .onGeometryChange(for: Double.self) { $0.size.width } action: { viewport = $0 }
            .frame(maxWidth: content) // 裝不滿就縮到內容寬
            // 右邊還有分組時，尾端淡掉，剛好切在兩組中間也看得出來
            .mask { HStack(spacing: 0) { Rectangle(); LinearGradient(colors: [.black, more ? .clear : .black], startPoint: .leading, endPoint: .trailing).frame(width: 18) } }
            Button("整理", systemImage: "slider.horizontal.3", action: arrange)
                .labelStyle(.iconOnly).font(.subheadline.weight(.semibold)).foregroundStyle(palette.tapeInk)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1) // 再大會跟左邊的字黏在一起，省下的寬度留給組名
                .frame(minWidth: Device.keySide, minHeight: Device.keySide).contentShape(.capsule).buttonStyle(.plain).buttonBorderShape(.capsule).padding(.trailing, 4)
                .onGeometryChange(for: Double.self) { $0.size.width } action: { button = $0 }
        }
        .clipShape(.capsule)
        .floating(palette.tape.opacity(0.55), in: .capsule)
        .padding(.horizontal, 16 + side)
        .padding(.top, 4).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .coversTop(palette.tape)
        .onGeometryChange(for: Double.self) { $0.size.width } action: { whole = $0 }
        .onChange(of: pill) { _, p in
            guard let p, viewport > 0 else { return }
            position.scrollTo(x: Indicator.offset(center: p.midX + 4, viewport: viewport, content: content))
        }
    }

    private func labels(_ color: Color, _ widths: [Double], active: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(Array(groups.enumerated()), id: \.element.id) { i, g in
                Button { pick(g.id) } label: {
                    Text(g.title).font(.subheadline.weight(.semibold)).lineLimit(1).foregroundStyle(color)
                        .fixedSize()
                        .frame(width: widths[i]).frame(minHeight: Device.keySide).contentShape(.capsule)
                }
                .buttonStyle(.plain).buttonBorderShape(.capsule)
                .accessibilityLabel("\(g.title)，第 \(i + 1) 組，共 \(groups.count) 組，\(g.count) 篇")
                .accessibilityAdjustableAction { way in
                    guard let next = Indicator.step(from: g.id, by: way == .increment ? 1 : -1, in: groups.map(\.id)) else { return }
                    pick(next)
                    focus = next
                }
                .accessibilityFocused($focus, equals: active ? g.id : nil)
                .accessibilityAddTraits(g.id == selected ? .isSelected : [])
                .accessibilityIdentifier(active ? "group.\(g.id == ItemGroup.all ? "all" : g.id)" : "")
            }
        }
    }
}

#if !os(visionOS)
// 只認水平輕掃，跟清單的上下捲動並存
private struct HorizontalSwipe: UIGestureRecognizerRepresentable {
    let direction: UISwipeGestureRecognizer.Direction
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Side { Side() }
    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let g = UISwipeGestureRecognizer()
        g.direction = direction
        g.delegate = context.coordinator
        return g
    }
    func handleUIGestureRecognizerAction(_ g: UISwipeGestureRecognizer, context: Context) { action() }

    final class Side: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}
#endif

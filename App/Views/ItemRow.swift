import SwiftUI
import TandemKit

struct ItemRow: View {
    let item: LibraryItem
    var showsSource = true
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
            layout {
                Text(CatNo.text(item.no)).font(.numeral(14, relativeTo: .footnote)).tracking(0.8)
                if !size.isAccessibilitySize { Spacer(minLength: 0) }
                if item.hasConflict { Text("另一台讀到別處").font(.caption) }
                if let mark { StateMark(kind: mark) }
            }
            .foregroundStyle(palette.tapeDim)
            Text(item.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(size.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            Text(visualMeta).font(.footnote).foregroundStyle(palette.tapeDim).fixedSize(horizontal: false, vertical: true)
            if let p = item.progress, p > 0.005, p < 0.995 { ProgressLine(value: p).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var mark: StateMarkKind? {
        switch item.text {
        case .complete: nil
        case .queued, .partial: .saving
        case .failed: .error
        case .none: .idle
        }
    }

    private var metadata: [String] {
        var p: [String] = []
        if let d = item.published { p.append(d.prec == "year" ? "\(d.date) 年" : d.date.replacingOccurrences(of: "-", with: "/")) }
        if showsSource { p.append(item.source) }
        if let a = item.audioDuration { p.append("有聲 \(Duration.short(a))") }
        if item.bilingual { p.append("中英對照") }
        if let x = item.progress { p.append(x >= 0.995 ? "讀完" : "讀到 \(Int((x * 100).rounded()))%") }
        return p
    }

    private var visualMeta: AttributedString {
        let value = metadata.joined(separator: size.isAccessibilitySize ? "\n" : " · ")
        var text = AttributedString(value)
        for match in value.matches(of: /[0-9%]+/) {
            if let range = Range(match.range, in: text) {
                text[range].font = .numeral(14, relativeTo: .footnote, bold: false)
            }
        }
        return text
    }

    private var spoken: String { ([CatNo.text(item.no), item.title] + metadata + (item.hasConflict ? ["另一台讀到別處"] : []) + (mark.map { [$0.label] } ?? [])).joined(separator: "，") }
}

// 三張清單（文章、在讀、搜尋）共用的疏密
extension View {
    func tapeList() -> some View { listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListHeaderHeight, 0) }
    func tapeRow() -> some View { modifier(TapeRow()) }
    func tapeHeader() -> some View { listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 2, trailing: 16)) }
}

private struct TapeRow: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        content.listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
            .listRowBackground(palette.tape).listRowSeparatorTint(palette.tapeLine.opacity(0.45))
    }
}

struct ProgressLine: View {
    let value: Double
    @Environment(\.palette) private var palette
    var body: some View {
        Rectangle().fill(palette.tapeLine.opacity(0.35)).frame(height: 2)
            .overlay(alignment: .leading) { Rectangle().fill(palette.tapeInk).scaleEffect(x: value, anchor: .leading) }
            .accessibilityHidden(true)
    }
}

extension Duration {
    static func short(_ s: TimeInterval) -> String {
        let m = max(1, Int((s / 60).rounded()))
        return m >= 60 ? "\(m / 60) 小時 \(m % 60) 分" : "\(m) 分"
    }
}

struct ItemMenu: View {
    let item: LibraryItem
    @Environment(LibraryStore.self) private var store
    var body: some View {
        Button(item.pinned ? "從手機移除" : "存到手機", systemImage: item.pinned ? "iphone.slash" : "arrow.down.to.line") { store.setPinned(item.id, !item.pinned) }
        Button("標成讀完", systemImage: "checkmark") { store.markFinished(item.id) }
        if item.progress != nil { Button("從頭開始", systemImage: "arrow.counterclockwise") { store.restart(item.id) } }
    }
}

// 一個分組的整張清單：自己記得捲到哪一列
struct ItemList: View {
    let group: ItemGroup
    let anchorKey: String
    var insets = EdgeInsets()
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var store
    @State private var visible = VisibleRows()

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(group.sections) { section in
                    Section {
                        ForEach(section.items) { item in
                            NavigationLink(value: item.id) { ItemRow(item: item, showsSource: group.id == ItemGroup.all) }
                                .navigationLinkIndicatorVisibility(.hidden)
                                .contextMenu { ItemMenu(item: item) }
                                .tapeRow()
                                .onAppear { visible.ids.insert(item.id) }
                                .onDisappear { visible.ids.remove(item.id) }
                        }
                    } header: {
                        Text(section.title).font(.subheadline.weight(.bold)).foregroundStyle(palette.tapeInk).tapeHeader()
                    }
                }
            }
            .tapeList()
            .contentMargins(.top, insets.top, for: .scrollContent)
            .contentMargins(.bottom, insets.bottom, for: .scrollContent)
            .contentMargins(.vertical, insets, for: .scrollIndicators)
            .tapeBackground()
            .refreshable { await store.refresh() }
            .onAppear { if let a = settings.anchor(anchorKey) { proxy.scrollTo(a, anchor: .top) } }
            .onScrollPhaseChange { _, phase in if phase == .idle { remember() } }
        }
        .overlay { if group.count == 0 { EmptyGroup() } }
    }

    private func remember() {
        let first = group.sections.lazy.flatMap(\.items).first { visible.ids.contains($0.id) }
        settings.setAnchor(first?.id, anchorKey)
    }

    private final class VisibleRows { var ids: Set<String> = [] }
}

struct EmptyGroup: View {
    @Environment(LibraryStore.self) private var store
    var body: some View {
        if !store.isLoaded || (store.items.isEmpty && store.status.phase == .library) {
            VStack(alignment: .leading, spacing: 20) {
                Text("正在把書櫃搬進手機").font(.headline)
                ForEach(0..<3, id: \.self) { _ in
                    VStack(alignment: .leading) {
                        Text("TND-000").font(.footnote)
                        Text("正在讀取書名與文章標題").font(.headline)
                    }.redacted(reason: .placeholder).accessibilityHidden(true)
                }
            }.foregroundStyle(.secondary)
        }
        else if store.items.isEmpty {
            ContentUnavailableView {
                Label("書櫃還是空的", systemImage: "books.vertical")
            } description: {
                Text(store.status.link == .offline ? "第一次要連上網路，把書櫃搬進手機。之後沒網路也能讀。" : "正在把書櫃搬進手機。")
            } actions: { Button("再試一次") { Task { await store.refresh() } }.buttonStyle(.glass) }
        } else {
            ContentUnavailableView("這裡目前沒有東西", systemImage: "tray", description: Text("如果開著「只看手機裡的」，關掉就會看到全部。"))
        }
    }
}

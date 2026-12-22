import SwiftUI
import TandemKit

struct ItemRow: View {
    let item: LibraryItem
    var showsSource = true
    @Environment(Playback.self) private var playback
    @Environment(LibraryStore.self) private var store
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Cover(item: item, small: true).frame(width: 40, height: 54).padding(.top, 2) // 跟網頁版一樣大
            text
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 8) {
                Text(CatNo.text(item.no)).font(.numeral(14, relativeTo: .footnote)).tracking(0.8)
                Spacer(minLength: 0)
                if !size.isAccessibilitySize { conflict }
                if let mark { StateMark(kind: mark) }
            }
            .foregroundStyle(palette.tapeDim)
            if size.isAccessibilitySize { conflict.foregroundStyle(palette.tapeDim) } // 字大時這句很長，自己一行
            Text(item.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .lineLimit(size.isAccessibilitySize ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            numbered.font(.footnote).foregroundStyle(palette.tapeDim).fixedSize(horizontal: false, vertical: true)
            if let p = item.progress, p > 0.005, p < 0.995 { ProgressLine(value: p).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var conflict: some View { if let c = item.conflictWords { Text(c).font(.caption) } }

    private var mark: StateMarkKind? {
        guard playback.isCurrent(item.id) else { return item.mark }
        return switch playback.phase {
        case .playing: .playing
        case .preparing: .preparing
        case .failed: .error
        default: .paused
        }
    }

    private var metadata: [String] {
        var p: [String] = []
        if !item.author.isEmpty { p.append(item.author) }
        if let d = item.published { p.append(d.prec == "year" ? "\(d.date) 年" : d.date.replacingOccurrences(of: "-", with: "/")) }
        if showsSource { p.append(item.source) }
        if let a = item.audioDuration { p.append("有聲 \(Duration.short(a))") }
        if item.bilingual { p.append("中英對照") }
        if let x = item.progressWords { p.append(x) }
        if store.downloadFailures[item.id] != nil { p.append("音檔沒存好") }
        return p
    }

    // 號碼用窄體，其他照舊。一段一段接起來，不用 AttributedString：它第一次用要先備好一大套屬性
    private var numbered: Text {
        let value = metadata.joined(separator: size.isAccessibilitySize ? "\n" : " · ")
        let number: (Character) -> Bool = { $0.isASCII && $0.isNumber || $0 == "%" }
        var out = Text(verbatim: ""), rest = value[...]
        while let first = rest.first {
            let part = rest.prefix { number($0) == number(first) }
            rest = rest[part.endIndex...]
            out = Text("\(out)\(number(first) ? Text(verbatim: String(part)).font(.numeral(14, relativeTo: .footnote, bold: false)) : Text(verbatim: String(part)))")
        }
        return out
    }

    private var spoken: String { ([CatNo.text(item.no), item.title] + metadata + [item.conflictWords, mark?.label].compactMap(\.self)).joined(separator: "，") }
}

// 點列打開閱讀；右邊的播放鍵在原地播，不離開清單
struct ItemLink: View {
    let item: LibraryItem
    var showsSource = true
    var body: some View {
        HStack(spacing: 4) {
            NavigationLink(value: item.id) { ItemRow(item: item, showsSource: showsSource) }.navigationLinkIndicatorVisibility(.hidden)
            RowPlay(item: item)
        }
    }
}

// 三張清單（文章、在讀、搜尋）共用的疏密
extension View {
    func tapeList() -> some View { listStyle(.plain).listSectionSpacing(0).environment(\.defaultMinListHeaderHeight, 0).lowRows() }
    func tapeRow() -> some View { modifier(TapeRow()) }
    func tapeHeader(leading: Double = 0) -> some View { listRowInsets(EdgeInsets(top: 10, leading: 16 + leading, bottom: 2, trailing: 16)) }
    func tapeTitle(_ title: String, subtitle: String = "", wide: Bool = false) -> some View { modifier(TapeTitle(title: title, subtitle: subtitle, wide: wide)) }
}

// 橫向時系統的大標題比內容更靠左，補到跟清單、分組列同一條線。眼鏡的清單置中，標題也照這樣移
private struct TapeTitle: ViewModifier {
    let title: String, subtitle: String, wide: Bool
    @Environment(\.palette) private var palette
    @State private var room = CGSize.zero // 寬度，和左邊要讓開多少
    private var safe: Double { room.height + (room.width > 0 ? Column.side(room.width, wide: wide) : 0) }
    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .smallTitle(safe > 0 ? "" : subtitle)
            .toolbarTitleDisplayMode(safe > 0 ? .inline : .inlineLarge)
            .toolbar(removing: safe > 0 ? .title : nil)
            .toolbar {
                if safe > 0 {
                    ToolbarItem(placement: .topBarLeading) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(title).font(.largeTitle.weight(.bold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
                            if !subtitle.isEmpty { Text(subtitle).font(.footnote).foregroundStyle(.white.opacity(0.8)) }
                        }
                            .fixedSize()
                            // 只移動繪製位置，導覽列排版用的寬度保持不變。
                            .visualEffect { [left = safe + 16] effect, geometry in
                                effect.offset(x: left - geometry.frame(in: .global).minX)
                            }
                    }
                    #if !os(visionOS)
                    .sharedBackgroundVisibility(.hidden)
                    #endif
                }
            }
            .onGeometryChange(for: CGSize.self) { CGSize(width: $0.size.width, height: $0.safeAreaInsets.leading) } action: { room = $0 }
            .overlay(alignment: .top) { Color.clear.frame(height: 0).coversTop(palette.tape) }
            .overlay(alignment: .bottom) { UndoBar() }
    }
}

// 「標成讀完」「從頭開始」之後，分頁列上面浮幾秒的「復原」。清單長按選單在哪一頁都一樣
private struct UndoBar: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.isShownTab) private var shown
    @Environment(\.scenePhase) private var phase

    // 開著旁白要先滑過去才按得到，所以不自己收起來，另外給一顆關閉
    private static var speaks: Bool {
        #if DEBUG
        if CommandLine.arguments.contains("-voiceOver") { return true }
        #endif
        return UIAccessibility.isVoiceOverRunning
    }

    var body: some View {
        ZStack {
            if let offer = store.undoing {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { parts(offer) }
                    VStack(alignment: .leading, spacing: 0) { parts(offer) }
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(palette.tapeInk)
                .buttonStyle(.plain)
                .padding(.horizontal, 6).padding(.vertical, 3)
                .floating(palette.tape, in: .rect(cornerRadius: 25))
                .padding(.horizontal, 16).padding(.bottom, 12)
                .accessibilityElement(children: .contain)
                .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: store.undoing)
        .onAppear { store.keepsUndo = { Self.speaks } }
        .onChange(of: store.undoing) { _, offer in if shown, let offer { announce(offer) } }
        .onChange(of: phase) { _, new in if new == .background { store.endUndo() } }
    }

    @ViewBuilder private func parts(_ offer: UndoOffer) -> some View {
        Text(words(offer)).padding(.horizontal, 12).frame(minHeight: Device.keySide)
        HStack(spacing: 0) {
            Button { store.undoMark() } label: {
                Label("復原", systemImage: "arrow.uturn.backward").foregroundStyle(.white)
                    .padding(.horizontal, 12).frame(minHeight: Device.keySide).contentShape(.rect)
            }
            if Self.speaks {
                Button { store.endUndo() } label: { Image(systemName: "xmark").frame(width: Device.keySide, height: Device.keySide).contentShape(.rect) }
                    .accessibilityLabel("不用復原")
            }
        }
    }
    private func words(_ offer: UndoOffer) -> String { offer.finished ? "已標成讀完" : "已從頭開始" }

    // 選單剛收起來時旁白正要唸別的，晚一點再講才不會被蓋掉
    private func announce(_ offer: UndoOffer) {
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            guard store.undoing == offer else { return }
            var text = AttributedString(words(offer) + "，下方可以復原")
            text.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(text).post()
        }
    }
}

private struct TapeRow: ViewModifier {
    @Environment(\.palette) private var palette
    func body(content: Content) -> some View {
        content.alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] } // 系統預設短 4 點，跟進度線對不齊
            .listRowInsets(EdgeInsets(top: 7, leading: 16, bottom: 7, trailing: 16))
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
    @Environment(Playback.self) private var playback
    @Environment(\.openShare) private var openShare
    var body: some View {
        if item.audioDuration != nil {
            Button("播放", systemImage: "play") { playback.play(item) }
            AudioChoices(item: item)
            Divider()
        }
        Button(item.keepLabel, systemImage: item.pinned ? "pin.slash" : "arrow.down.to.line") { store.setPinned(item.id, !item.pinned) }
        Button("標成讀完", systemImage: "checkmark") { store.markFinished(item.id, undoable: true) }
        if item.progress != nil { Button("從頭開始", systemImage: "arrow.counterclockwise") { store.restart(item.id, undoable: true) } }
        if store.canShare(item) { Button("分享", systemImage: "square.and.arrow.up") { openShare(item.id) } }
    }
}

// 一個分組的整張清單：自己記得捲到哪一列
struct ItemList: View {
    let group: ItemGroup
    let anchorKey: String
    var insets = EdgeInsets()
    @Environment(\.palette) private var palette
    @Environment(LibraryStore.self) private var store
    @State private var visible = VisibleRows()

    var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(group.sections) { section in
                    TapeSection {
                        ForEach(section.items) { item in
                            ItemLink(item: item, showsSource: group.id == ItemGroup.all)
                                .contextMenu { ItemMenu(item: item) }
                                .tracked(item.id, visible, margin: 7)
                                .tapeRow() // 要放最外層，裡面的列底色才傳得到清單
                        }
                    } title: {
                        Text(section.title).font(.subheadline.weight(.bold)).foregroundStyle(palette.tapeInk).tapeHeader(leading: TapeTitleRow.isRow ? 0 : insets.leading) // 區標題不吃清單的左右邊界；眼鏡上它是一般的列，會吃
                    }
                }
            }
            .tapeList()
            .contentMargins(.top, insets.top, for: .scrollContent)
            .contentMargins(.bottom, insets.bottom, for: .scrollContent)
            .contentMargins(.leading, insets.leading, for: .scrollContent)
            .contentMargins(.trailing, insets.trailing, for: .scrollContent)
            .contentMargins(.vertical, insets, for: .scrollIndicators)
            .tapeBackground()
            .refreshable { await store.refresh() }
            .keepsPosition(anchorKey, visible, proxy, top: insets.top, sections: group.sections.map { $0.items.map(\.id) })
        }
        .overlay { if group.count == 0 { EmptyGroup().padding(insets) } }
    }
}

extension View {
    func keepsPosition(_ key: String, _ rows: VisibleRows, _ proxy: ScrollViewProxy, top: Double, sections: [[String]]) -> some View {
        modifier(KeepsPosition(key: key, rows: rows, proxy: proxy, top: top, sections: sections))
    }
}

private struct KeepsPosition: ViewModifier {
    let key: String, rows: VisibleRows, proxy: ScrollViewProxy, top: Double, sections: [[String]]
    private var ids: [String] { sections.flatMap(\.self) }
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var store
    @State private var ready = false // 還原完才開始記，免得剛出現時的空位置蓋掉舊的
    @State private var finder = ScrollFinder()
    @Environment(\.isShownPage) private var shown

    func body(content: Content) -> some View {
        content
            .background(FinderView(finder: finder))
            .task(id: shown) {
                // 剛出現的頭幾格，清單還沒放進畫面，找不到就下一格再找
                for _ in 0 ..< 30 where shown {
                    if finder.leadTabBar() { return }
                    try? await Task.sleep(for: .milliseconds(16))
                    if Task.isCancelled { return }
                }
            }
            .onChange(of: top, initial: true) { rows.top = top }
            .task {
                if var want = settings.anchor(key) {
                    want.id = store.currentID(for: want.id) // 原始檔改過就換了編號
                    await hold(want)
                }
                ready = true
            }
            // 來了新文章：系統記的是「第幾區第幾列」，多一區就會跳走，所以自己記住最上面那列再對回去。
            // 本來就在最頂端的人要看到新的，不動
            .onChange(of: ids) { _, new in
                let known = Set(new)
                guard let want = finder.want.flatMap({ known.contains($0.id) ? $0 : nil }) ?? (finder.atTop ? nil : rows.anchor(in: known)) else { return }
                finder.job?.cancel()
                finder.hold(want, top: top, sections: sections)
                proxy.scrollTo(want.id, anchor: .top)
                finder.job = Task { await hold(want, scroll: false) }
            }
            .onScrollPhaseChange { old, phase in
                if phase == .interacting { ready = true; finder.want = nil }
                if ready, phase == .idle, old != .idle { settings.setAnchor(finder.atTop ? nil : rows.anchor(), key) }
            }
    }

    // SwiftUI 的清單只能對到最上面，差的幾點自己補。
    // 頭幾格畫面裡列高是估計的、上緣也還沒定案，所以連量幾次；手指一碰就停
    private func hold(_ want: ScrollAnchor, scroll: Bool = true) async {
        finder.want = want
        var found = false
        for n in 0 ..< 8 {
            if n == 0 ? scroll : rows.frames[want.id] == nil { proxy.scrollTo(want.id, anchor: .top) }
            try? await Task.sleep(for: .milliseconds(16))
            if Task.isCancelled { return }
            finder.holding = nil // 換下面量實際位置來微調，兩邊不可以互相改
            guard let f = rows.frames[want.id], let view = finder.scrollView else { continue }
            if view.isTracking { break }
            found = true
            let off = f.minY - rows.top - want.y
            if abs(off) >= 0.5 { view.contentOffset.y += off }
        }
        if found { finder.want = nil } // 沒找到就先留著，等資料進來再對
    }
}

private final class ScrollFinder {
    weak var probe: UIView?
    var want: ScrollAnchor? // 正要對回去的位置
    var job: Task<Void, Never>?
    var holding: NSKeyValueObservation?

    // 系統捲過去的位置沒算上方讓出來的空間，要等下一張畫面才量得到差多少，就會閃一下。
    // 所以它一捲，馬上照那一列在版面裡的位置改成對的，同一張畫面就到位
    func hold(_ want: ScrollAnchor, top: Double, sections: [[String]]) {
        guard let s = sections.firstIndex(where: { $0.contains(want.id) }), let i = sections[s].firstIndex(of: want.id) else { return }
        var mine = false
        holding = scrollView?.observe(\.contentOffset) { view, _ in
            MainActor.assumeIsolated {
                // 版面還是舊資料時不可以用新的編號去問
                guard !mine, !view.isTracking, let list = view as? UICollectionView, list.numberOfSections == sections.count else { return }
                let extra = list.numberOfItems(inSection: s) - sections[s].count // 系統把區標題也算一列時是 1
                guard extra == 0 || extra == 1, let row = list.layoutAttributesForItem(at: IndexPath(item: i + extra, section: s)) else { return }
                let inset = list.adjustedContentInset
                let y = row.frame.minY + list.convert(list.bounds.origin, to: nil).y - top - want.y
                mine = true
                list.contentOffset.y = max(-inset.top, min(y, list.contentSize.height + inset.bottom - list.bounds.height))
                mine = false
            }
        }
    }

    var atTop: Bool { scrollView.map { $0.contentOffset.y <= 1 - $0.adjustedContentInset.top } ?? true }

    // 清單包在左右滑的分頁裡，系統認不出該跟著哪一個捲動縮小分頁列，所以換到哪一頁就指定那一頁的。
    // 要在手指碰到之前就指定好，滑到一半才指定，那一次不會縮
    func leadTabBar() -> Bool {
        guard let view = scrollView else { return false }
        var next: UIResponder? = probe
        while let r = next {
            if let page = r as? UIViewController, page.parent is UINavigationController {
                if page.contentScrollView(for: .bottom) !== view { page.setContentScrollView(view, for: .bottom) }
                return true
            }
            next = r.next
        }
        return false
    }

    // 探針是清單的背景，所以自己那一頁的清單一定排在它後面。換組淡入淡出時兩頁疊在一起，不可往前找到別頁
    var scrollView: UIScrollView? {
        guard let probe, let window = probe.window else { return nil }
        let here = probe.convert(probe.bounds, to: window)
        func search(_ v: UIView) -> UIScrollView? {
            if let s = v as? UIScrollView, abs(s.convert(s.bounds, to: window).midX - here.midX) < 1, s.contentSize.width <= s.bounds.width + 1 { return s }
            for sub in v.subviews { if let hit = search(sub) { return hit } }
            return nil
        }
        var child: UIView = probe
        while let v = child.superview {
            if let i = v.subviews.firstIndex(of: child) {
                for next in v.subviews[(i + 1)...] { if let hit = search(next) { return hit } }
            }
            child = v
        }
        return nil
    }
}

private struct FinderView: UIViewRepresentable {
    let finder: ScrollFinder
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        finder.probe = v
        return v
    }
    func updateUIView(_: UIView, context: Context) {}
}

// 目前在畫面上的列各在什麼高度。捲動時一直變，所以不放進會觸發重畫的狀態
final class VisibleRows {
    var frames: [String: CGRect] = [:]
    var top = 0.0

    func anchor(in ids: Set<String>? = nil) -> ScrollAnchor? {
        frames.filter { $0.value.maxY > top + 1 && ids?.contains($0.key) != false }
            .min { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }
            .map { ScrollAnchor(id: $0.key, y: $0.value.minY - top) }
    }
}

extension View {
    func tracked(_ id: String, _ rows: VisibleRows, margin: Double = 0) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .global).insetBy(dx: 0, dy: -margin) } action: { rows.frames[id] = $0 }
            .onDisappear { rows.frames[id] = nil }
    }
}

struct EmptyGroup: View {
    var title = "這裡目前沒有東西"
    var words = "有新的進來就會出現在這裡。"
    @Environment(\.showAll) private var showAll
    @Environment(\.palette) private var palette
    @Environment(LibraryStore.self) private var store
    private var why: String {
        switch store.status.link {
        case .offline: "第一次要連上網路，把書櫃搬進\(Device.name)。之後沒網路也能讀。"
        case .unauthorized: SyncStatus.refused + "。"
        case .serverError: "伺服器現在有問題，等一下再試。"
        default: "正在把書櫃搬進\(Device.name)。"
        }
    }
    var body: some View {
        if !store.isLoaded || (store.items.isEmpty && store.status.phase == .library) {
            Color.clear.overlay(alignment: .topLeading) { // 大字級時比畫面高，從上面開始放、下面切掉
            VStack(alignment: .leading, spacing: 18) {
                Text("正在把書櫃搬進\(Device.name)").font(.subheadline.weight(.bold)).foregroundStyle(palette.tapeInk).fixedSize(horizontal: false, vertical: true)
                // 灰條的寬度照字數算，一個中文字只算半個寬，所以用數字湊到真的書名那麼長；太長的會停在右邊界
                ForEach(Array([60, 27, 38, 60, 32, 22].enumerated()), id: \.offset) { _, long in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("TND-0000").font(.footnote)
                        Text(String(repeating: "0", count: long)).font(.body.weight(.semibold))
                        Text(String(repeating: "0", count: 28)).font(.footnote)
                    }.lineLimit(1).redacted(reason: .placeholder).foregroundStyle(palette.tapeDim).accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16).padding(.top, 10)
            }.clipped()
        }
        else if store.items.isEmpty {
            ContentUnavailableView {
                Label("書櫃還是空的", systemImage: "books.vertical")
            } description: {
                Text(why)
            } actions: { Button("再試一次") { Task { await store.refresh() } }.softKey().controlSize(.large) }
        } else if let showAll {
            ContentUnavailableView {
                Label("這一組還沒有存到\(Device.name)的", systemImage: Device.icon)
            } description: {
                Text("現在只看\(Device.name)裡的。")
            } actions: { Button("看全部", action: showAll).softKey().controlSize(.large) }
        } else {
            ContentUnavailableView(title, systemImage: "tray", description: Text(words))
        }
    }
}

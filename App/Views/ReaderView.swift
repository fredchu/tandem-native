import SwiftUI
import TandemKit
import WebKit

struct ReaderView: View {
    let id: String
    let next: (String) -> String?
    @State private var current: String?

    var body: some View {
        let here = current ?? id
        // 「下一篇」在原地換，返回仍是回到清單
        ReaderPage(id: here, next: next(here)) { current = $0 }.id(here)
    }
}

private struct ReaderPage: View {
    let id: String
    let next: String?
    let open: (String) -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var session: ReaderSession?
    @State private var failure: ReaderError?
    @State private var attempt = 0
    @State private var bars = true
    @Environment(Playback.self) private var playback
    @Environment(\.playerSpace) private var space
    @Environment(\.openPlayer) private var openPlayer
    @State private var ended = false
    @State private var jumped = false // 按過「跳過去」。那章抓不到時衝突還在，但這次不再問，讓內文卡裡的說明露出來
    @State private var settling = Date.distantPast
    @State private var panel: ReaderPanel.Tab?
    @State private var image: ZoomedImage?

    private var item: LibraryItem? {
        let now = store.currentID(for: id)
        return store.items.first { $0.id == now }
    }
    private var problem: ReaderError? { failure ?? session?.failure }
    private var showsBars: Bool { bars || voiceOver || problem != nil }
    private var atEnd: Bool { session?.isReady == true && (ended && session?.chapter == (session?.chapters.count ?? 0) - 1 || (session?.overall ?? 0) >= 0.995) }

    var body: some View {
            Group {
                if let problem { ReaderProblem(id: id, error: problem) { failure = nil; session = nil; attempt += 1 } }
                else { card }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.tape.ignoresSafeArea())
        .background(KeepsSwipeBack())
        .navigationTitle(CatNo.text(item?.no))
        .navigationSubtitle(note)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbarVisibility(showsBars ? .visible : .hidden, for: .navigationBar, .bottomBar)
        .task(id: attempt) { await start() }
        .onAppear { playback.reading = item?.id }
        .onDisappear {
            if playback.reading == item?.id { playback.reading = nil }
            guard let s = session else { return }
            session = nil
            Task { await s.close() }
        }
        .onChange(of: item?.text) { _, new in if new == .complete, failure == .notOnDevice { failure = nil; attempt += 1 } }
        .onChange(of: session?.conflict == nil) { if $1 { jumped = false } } // 這次衝突結案了，下一次還要問
        .sheet(item: $panel) { tab in if let session { ReaderPanel(session: session, tab: tab).environment(\.palette, palette) } }
        .fullScreenCover(item: $image) { ZoomView(url: $0.url) }
        .alert("另一台讀到別的地方", isPresented: .constant(session?.isReady == true && session?.conflict != nil && !jumped), presenting: session?.conflict) { _ in
            Button("跳過去") { jumped = true; session?.resolve(.there) }
            Button("留在這裡", role: .cancel) { session?.resolve(.here) }
        } message: { c in
            Text("\(c.at.formatted(.relative(presentation: .named)))讀到\(c.chapterTitle.isEmpty || session?.chapters.count == 1 ? "" : "「\(c.chapterTitle)」，")全部的 \(Int((c.overall * 100).rounded()))%。要跳過去嗎？")
        }
    }

    // 標題底下的小字，平常不說話
    private var note: String {
        var out: [String] = []
        if let n = session?.missingImages, n > 0 { out.append("\(n) 張圖不在手機裡") }
        if !playback.enabled, item?.audioDuration != nil { out.append("聲音下一版加入") }
        return out.joined(separator: " · ")
    }

    private var card: some View {
        VStack(spacing: 0) {
            Stripes(id: id).frame(height: 6)
            ZStack {
                palette.card
                if let session {
                    WebCard(view: session.webView).id(ObjectIdentifier(session)).opacity(session.isReady ? 1 : 0)
                        .onChange(of: style, initial: true) { session.apply($1) }
                }
                if session?.isReady != true { ProgressView().tint(palette.ink3) }
            }
        }
        .padding(.horizontal, 8)
        .ignoresSafeArea(edges: showsBars ? [] : .bottom)
    }

    private var style: ReaderStyle {
        var s = ReaderStyle()
        s.theme = palette.id.rawValue
        s.fontSize = settings.fontSize
        s.lineHeight = settings.lineHeight
        return s
    }

    private func start() async {
        do throws(ReaderError) {
            #if DEBUG
            if let i = CommandLine.arguments.firstIndex(of: "-readerError"), attempt == 0 {
                throw ["missing": ReaderError.missing, "unreadable": .unreadable][CommandLine.arguments[i + 1]] ?? .notOnDevice
            }
            #endif
            let s = try await store.openReader(id)
            guard !Task.isCancelled else { return await s.close() }
            s.onTap = { tap in
                #if DEBUG
                // 模擬器走有線網路時不會存圖，用假圖看放大畫面
                if CommandLine.arguments.contains("-readerImage"), let url = ZoomedImage.sample() { image = ZoomedImage(url: url); return }
                #endif
                switch tap {
                case .blank: setBars(!bars)
                case let .image(url): image = ZoomedImage(url: url)
                case let .link(url): openURL(url)
                }
            }
            s.onScroll = { way in
                switch way {
                case .bottom: ended = true; setBars(true)
                case .top: ended = false; setBars(true)
                // 收放列會改變內文卡高度，剛動完的那一下不算。到底之後再往下推也不收
                case .up where settling.timeIntervalSinceNow < 0: ended = false; setBars(true)
                case .down where settling.timeIntervalSinceNow < 0 && !ended && bars: Task { await tuck(s) }
                default: break
                }
            }
            session = s
        } catch { failure = error }
    }

    // 收起兩條列，內文卡會變高。快到底時收起來，剩下的一次全露出來，就不會再有「到底」的通知，
    // 人會停在沒有任何按鍵的畫面。所以快到底就不收；收完再量一次，已經到底就放回來
    private func tuck(_ s: ReaderSession) async {
        guard await Self.left(s) > 160, bars, !ended else { return }
        setBars(false)
        try? await Task.sleep(for: .milliseconds(500))
        if !bars, await Self.left(s) < 1 { ended = true; setBars(true) }
    }

    // 後面還有幾點沒看到
    private static func left(_ s: ReaderSession) async -> Double {
        let js = "(()=>{const m=document.querySelector('main');return document.body.dataset.flow==='vrl'?m.scrollWidth-m.clientWidth-Math.abs(m.scrollLeft):m.scrollHeight-m.clientHeight-m.scrollTop})()"
        return (try? await s.webView.evaluateJavaScript(js)) as? Double ?? .infinity
    }

    private func setBars(_ on: Bool) {
        guard on != bars else { return }
        settling = .now + 0.4
        withAnimation(.easeInOut(duration: 0.25)) { bars = on }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if let session, problem == nil {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("目錄", systemImage: "list.bullet") { panel = .contents }
                Button("顯示", systemImage: "textformat.size") { panel = .display }
            }
            if playback.enabled, let item, item.audioDuration != nil, !(atEnd && !playback.isPlaying && next != nil) {
                sound(item)
            } else {
                pages(session)
            }
        }
    }

    // 有聲音：捲盤加時間（點了打開「正在聽」），右邊三顆鍵
    @ToolbarContentBuilder private func sound(_ item: LibraryItem) -> some ToolbarContent {
        let mine = playback.isCurrent(item.id)
        if let space {
            ToolbarItem(placement: .bottomBar) { time(item, mine) }.matchedTransitionSource(id: Playback.Origin.reader, in: space)
        }
        ToolbarSpacer(.flexible, placement: .bottomBar)
        ToolbarItemGroup(placement: .bottomBar) {
            Button("倒轉 15 秒", systemImage: "gobackward.15") { playback.skip(-15) }.disabled(!mine)
            Button(mine && playback.isPlaying ? "暫停" : "播放", systemImage: mine && playback.isPlaying ? "pause.fill" : "play.fill") {
                mine ? playback.toggle() : playback.play(item)
            }.accessibilityIdentifier("reader.play")
            Button("快轉 30 秒", systemImage: "goforward.30") { playback.skip(30) }.disabled(!mine)
        }
    }

    private func time(_ item: LibraryItem, _ mine: Bool) -> some View {
        Button {
            if !mine { playback.play(item) }
            openPlayer(.reader)
        } label: {
            HStack(spacing: 6) {
                Reel(fill: mine ? playback.fraction : item.progress ?? 0, size: 24)
                Text(Playback.clock(mine ? playback.elapsed : item.audioDuration ?? 0)).font(.numeral(16)).foregroundStyle(.white)
            }.padding(.horizontal, 4)
        }
        .accessibilityLabel("正在聽").accessibilityIdentifier("reader.sound")
    }

    @ToolbarContentBuilder private func pages(_ session: ReaderSession) -> some ToolbarContent {
            if session.chapters.count > 1 {
                ToolbarItem(placement: .bottomBar) {
                    Button("上一章", systemImage: "chevron.left") { session.go(chapter: session.chapter - 1) }.disabled(session.chapter == 0)
                }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            ToolbarItem(placement: .bottomBar) {
                if atEnd, let next, let item = store.items.first(where: { $0.id == next }) {
                    Button { open(next) } label: { Text("下一篇　\(item.title)").font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: 230).padding(.horizontal, 8) }
                        .accessibilityIdentifier("reader.next")
                } else {
                    Button { panel = .contents } label: { ReaderStatus(session: session) }
                        .accessibilityLabel(ReaderStatus.words(session)).accessibilityIdentifier("reader.status")
                }
            }
            ToolbarSpacer(.flexible, placement: .bottomBar)
            if session.chapters.count > 1 {
                ToolbarItem(placement: .bottomBar) {
                    Button("下一章", systemImage: "chevron.right") { session.go(chapter: session.chapter + 1) }.disabled(session.chapter + 1 >= session.chapters.count)
                }
            }
    }
}

// 章次、百分比、還要多久，底下一條細進度
private struct ReaderStatus: View {
    let session: ReaderSession
    @Environment(\.palette) private var palette

    static func words(_ s: ReaderSession) -> String {
        var out: [String] = []
        if s.chapters.count > 1 { out.append("第 \(s.chapter + 1)／\(s.chapters.count) 章") }
        out.append("\(Int((s.overall * 100).rounded()))%")
        if s.overall < 0.995, s.remaining > 0 { out.append("還要 \(Duration.short(s.remaining))") }
        return out.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 3) {
            Text(Self.words(session)).font(.numeral(15, bold: false)).foregroundStyle(.white).lineLimit(1)
            ProgressLine(value: session.overall).frame(width: 140)
        }
        .padding(.horizontal, 8)
    }
}

// 導覽列收起來時，系統會連邊緣右滑返回一起關掉；這裡讓它留著
private struct KeepsSwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Holder { Holder() }
    func updateUIViewController(_: Holder, context: Context) {}

    final class Holder: UIViewController, UIGestureRecognizerDelegate {
        private weak var gesture: UIGestureRecognizer?
        private weak var original: UIGestureRecognizerDelegate?
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard gesture == nil, let g = navigationController?.interactivePopGestureRecognizer else { return }
            gesture = g; original = g.delegate
            g.delegate = self
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            gesture?.delegate = original
            gesture = nil
        }
        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1 && navigationController?.transitionCoordinator == nil
        }
    }
}

private struct WebCard: UIViewRepresentable {
    let view: WKWebView
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_: WKWebView, context: Context) {}
}

private struct ReaderProblem: View {
    let id: String
    let error: ReaderError
    let retry: () -> Void
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var promised = false

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: icon)
        } description: {
            if let item = store.items.first(where: { $0.id == store.currentID(for: id) }) { Text(item.title).accessibilityIdentifier("reader.title") }
            Text(promised ? "記下了，有網路就會存。" : detail)
        } actions: {
            switch error {
            case .notOnDevice:
                if !promised { Button("有網路時幫我存") { store.setPinned(id, true); promised = true }.buttonStyle(.glassProminent).foregroundStyle(.black) }
                Button("再試一次", action: retry).buttonStyle(.glass)
            case .missing:
                Button("回書櫃") { dismiss() }.buttonStyle(.glass)
            case .unreadable:
                Button("重新抓一次", action: retry).buttonStyle(.glass)
                Button("回書櫃") { dismiss() }.buttonStyle(.glass)
            }
        }
    }

    private var title: String {
        switch error {
        case .notOnDevice: "還沒存到手機"
        case .missing: "書櫃裡沒有這一篇了"
        case .unreadable: "內容讀不出來"
        }
    }
    private var detail: String {
        switch error {
        case .notOnDevice:
            switch store.status.link {
            case .unauthorized: "伺服器不認得這支手機，請確認 Tailscale 有打開。"
            case .offline: "現在沒有網路。可以先記下來，連上時自動存好。"
            default: "現在抓不到內容。可以先記下來，抓得到時自動存好。"
            }
        case .missing: "可能是原始檔被移走了。"
        case .unreadable: "手機裡的檔案壞了。有網路的話可以重新抓。"
        }
    }
    private var icon: String {
        switch error {
        case .notOnDevice: "iphone.slash"
        case .missing: "questionmark.folder"
        case .unreadable: "exclamationmark.triangle"
        }
    }
}

// 目錄與顯示共用一張 sheet。畫線第三階段才加進來
struct ReaderPanel: View {
    enum Tab: String, CaseIterable, Identifiable { case contents = "目錄", display = "顯示"; var id: Self { self } }
    let session: ReaderSession
    @State var tab: Tab
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group { if tab == .contents { contents } else { display } }
                .scrollContentBackground(.hidden)
                .background(palette.card)
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        Picker("分頁", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue) } }.pickerStyle(.segmented).frame(width: 200)
                    }
                    ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } }
                }
                .toolbarTitleDisplayMode(.inline)
        }
        .tint(palette.ink)
        .presentationDetents([.medium, .large])
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
        .presentationBackground(palette.card)
        .preferredColorScheme(palette.id.isDark ? .dark : .light)
    }

    private var contents: some View {
        ScrollViewReader { proxy in
            List(session.chapters, id: \.index) { c in
                row(c.index, c.title.isEmpty ? session.item.title : c.title, anchor: nil)
                ForEach(c.subs, id: \.id) { s in
                    Button { jump(c.index, s.id) } label: { Text(s.title).font(.subheadline).foregroundStyle(palette.ink2).padding(.leading, 34).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading) }
                        .listRowBackground(palette.card)
                }
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(session.chapter, anchor: .center) }
        }
    }

    private func row(_ n: Int, _ title: String, anchor: String?) -> some View {
        Button { jump(n, anchor) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(n + 1)").font(.numeral(17, relativeTo: .body)).foregroundStyle(palette.blue).frame(minWidth: 22, alignment: .trailing)
                Text(title).foregroundStyle(palette.ink).fontWeight(n == session.chapter ? .bold : .regular).frame(maxWidth: .infinity, alignment: .leading)
                if n == session.chapter { Image(systemName: "bookmark.fill").font(.footnote).foregroundStyle(palette.ink3).accessibilityLabel("目前在這章") }
            }
            .frame(minHeight: 30)
        }
        .id(n)
        .accessibilityIdentifier("chapter.\(n)")
        .listRowBackground(palette.card)
        .listRowSeparatorTint(palette.rule)
    }

    private func jump(_ n: Int, _ anchor: String?) {
        session.go(chapter: n, anchor: anchor)
        dismiss()
    }

    private var display: some View {
        @Bindable var settings = settings
        return Form {
            ThemePickers()
            Section("文字") {
                Stepper(value: $settings.fontSize, in: 13 ... 30) { LabeledContent("字級") { Text("\(Int(settings.fontSize))").font(.numeral(17, relativeTo: .body)) } }
                    .accessibilityValue("\(Int(settings.fontSize))").accessibilityIdentifier("字級")
                Stepper(value: $settings.lineHeight, in: 1.4 ... 2.4, step: 0.05) { LabeledContent("行距") { Text(settings.lineHeight, format: .number.precision(.fractionLength(2))).font(.numeral(17, relativeTo: .body)) } }
            }
        }
    }
}

// 設定與閱讀畫面共用
struct ThemePickers: View {
    @Environment(AppSettings.self) private var settings
    var body: some View {
        @Bindable var settings = settings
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
    }
}

struct ZoomedImage: Identifiable { let url: URL; var id: URL { url } }

#if DEBUG
private extension ZoomedImage {
    static func sample() -> URL? {
        let size = CGSize(width: 900, height: 600)
        let data = UIGraphicsImageRenderer(size: size).pngData { c in
            for (i, color) in [UIColor.systemOrange, .systemYellow, .systemBlue].enumerated() {
                color.setFill(); c.fill(CGRect(x: CGFloat(i) * 300, y: 0, width: 300, height: size.height))
            }
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "sample.png")
        return (try? data.write(to: url)) == nil ? nil : url
    }
}
#endif

private struct ZoomView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                if let image = UIImage(contentsOfFile: url.path) { Zoomable(image: image).ignoresSafeArea() }
                else { ContentUnavailableView("這張圖打不開", systemImage: "photo") }
            }
            .background(.black)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("關閉", systemImage: "xmark") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }
}

private struct Zoomable: UIViewRepresentable {
    let image: UIImage
    func makeCoordinator() -> Side { Side() }
    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView(), view = context.coordinator.view
        view.image = image
        view.contentMode = .scaleAspectFit
        view.isAccessibilityElement = true
        view.accessibilityLabel = "圖片"
        view.frame = scroll.bounds
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scroll.addSubview(view)
        scroll.maximumZoomScale = 6
        scroll.delegate = context.coordinator
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Side.toggle(_:)))
        tap.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(tap)
        return scroll
    }
    func updateUIView(_: UIScrollView, context: Context) {}

    final class Side: NSObject, UIScrollViewDelegate {
        let view = UIImageView()
        func viewForZooming(in _: UIScrollView) -> UIView? { view }
        @objc func toggle(_ g: UITapGestureRecognizer) {
            guard let s = g.view as? UIScrollView else { return }
            if s.zoomScale > 1 { return s.setZoomScale(1, animated: true) }
            let p = g.location(in: view), w = s.bounds.width / 3, h = s.bounds.height / 3
            s.zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}

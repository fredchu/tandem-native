import SwiftUI
import TandemKit
import WebKit

struct ReaderView: View {
    let id: String
    let next: (String) -> String?
    @State private var current: String?
    @State private var sideways = false

    var body: some View {
        let here = current ?? id
        // 「下一篇」在原地換，返回仍是回到清單
        ReaderPage(id: here, next: next(here), sideways: $sideways) { current = $0 }.id(here)
            .background(KeepsSwipeBack(sideways: sideways)) // 放這裡，換下一篇時才不會新舊兩份互相蓋掉
    }
}

private struct ReaderPage: View {
    let id: String
    let next: String?
    @Binding var sideways: Bool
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var passage: Double? // 剛點的那一句，從第幾秒開始
    @State private var panel: ReaderPanel.Tab?
    @State private var draft: MarkDraft?
    @State private var image: ZoomedImage?
    @State private var flow = FlowWatch()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    private var pinnedSound: Bool {
        guard let item, playback.isCurrent(item.id) else { return false }
        switch playback.phase {
        case .playing, .paused, .interrupted, .preparing: return true
        default: return false
        }
    }

    private var item: LibraryItem? {
        let now = store.currentID(for: id)
        return store.items.first { $0.id == now }
    }
    private var problem: ReaderError? { failure ?? session?.failure }
    private var showsBars: Bool { bars || voiceOver || problem != nil }
    // 內文左右滑是翻頁或捲動。書本自己可能是直排，所以聽內文的；內文還沒說之前先照設定
    private var turnsSideways: Bool {
        guard problem == nil else { return false }
        if let now = flow.now { return now != "y" }
        return settings.typography.layout == "pages" || settings.typography.vertical == "on"
    }
    private var atEnd: Bool { session?.isReady == true && (ended && session?.chapter == (session?.chapters.count ?? 0) - 1 || (session?.overall ?? 0) >= 0.995) }

    var body: some View {
            Group {
                if let problem { ReaderProblem(id: id, error: problem, retry: retry) }
                else { card }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.tape.ignoresSafeArea())
        .navigationTitle(CatNo.text(item?.no))
        .navigationSubtitle(note)
        .toolbarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbarVisibility(!turnsSideways && showsBars ? .visible : .hidden, for: .navigationBar, .bottomBar)
        .task(id: attempt) { await start() }
        .task(id: session?.isReady) { if let session, session.isReady { flow.watch(session.webView) } }
        .onChange(of: turnsSideways, initial: true) { sideways = $1; bars = true }
        .onChange(of: flow.turns) { if turnsSideways { setBars(false) } }
        .onAppear { playback.reading = item?.id }
        .onDisappear {
            if let now = playback.reading, store.currentID(for: now) == store.currentID(for: id) { playback.reading = nil }
            guard let s = session else { return }
            session = nil
            Task { await s.close() }
        }
        // 讀到一半換了新版：跟著改認新編號，離開時才對得上
        .onChange(of: item?.id) { old, new in if let new, playback.reading == old { playback.reading = new } }
        .onChange(of: item?.text) { _, new in if new == .complete, failure == .notOnDevice || failure == .noSpace { failure = nil; attempt += 1 } }
        .onChange(of: session?.conflict == nil) { if $1 { jumped = false } } // 這次衝突結案了，下一次還要問
        .sheet(item: $panel) { tab in if let session { ReaderPanel(session: session, tab: tab).environment(\.palette, palette) } }
        .sheet(item: $draft) { MarkEditor(itemID: session?.item.id ?? id, draft: $0).environment(\.palette, palette) }
        .fullScreenCover(item: $image) { ZoomView(url: $0.url) }
        .alert("另一台讀到別的地方", isPresented: .constant(session?.isReady == true && session?.conflict != nil && !jumped), presenting: session?.conflict) { _ in
            Button("跳過去") { jumped = true; session?.resolve(.there) }
            Button("留在這裡", role: .cancel) { session?.resolve(.here) }
        } message: { c in
            Text(c.words(chapters: session?.chapters.count ?? 0) + "要跳過去嗎？")
        }
    }

    // 標題底下的小字，平常不說話
    private var note: String {
        var out: [String] = []
        if let n = session?.missingChapters, n > 0 { out.append("有 \(n) 章沒有內文") }
        if let n = session?.missingImages, n > 0 { out.append("\(n) 張圖不在手機裡") }
        return out.joined(separator: " · ")
    }

    private var card: some View {
        VStack(spacing: 0) {
            if turnsSideways { fixedTop }
            Stripes(id: id).frame(height: 6)
            ZStack {
                palette.card
                if let session {
                    WebCard(view: session.webView).id(ObjectIdentifier(session)).opacity(session.isReady ? 1 : 0)
                        .onChange(of: style, initial: true) { session.apply($1) }
                }
                if session?.isReady != true { ProgressView().tint(palette.ink3) }
            }
            .overlay(alignment: .bottom) { speaking.padding(.bottom, 12) }
            if turnsSideways { fixedBottom }
        }
        .padding(.horizontal, 8)
        .ignoresSafeArea(edges: turnsSideways || showsBars ? [] : .bottom)
    }

    // 點了有聲音的句子，或自己捲離正在唸的地方。一次只放一顆
    @ViewBuilder private var speaking: some View {
        Group {
            if let passage {
                Button("從這段開始唸", systemImage: "play.fill") {
                    self.passage = nil
                    if let item { playback.play(item, at: passage) }
                }
                .task(id: passage) { try? await Task.sleep(for: .seconds(5)); if !Task.isCancelled { self.passage = nil } }
                .accessibilityIdentifier("reader.fromHere")
            } else if session?.isAway == true {
                Button(typeSize.isAccessibilitySize ? "回去" : "回到正在唸的地方", systemImage: "arrow.uturn.backward") { session?.backToSpeaking() }
                    .accessibilityLabel("回到正在唸的地方")
                    .accessibilityIdentifier("reader.back")
            }
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(palette.tapeInk)
        .buttonStyle(.glassProminent).tint(palette.tape) // 浮在白卡或深卡上都要看得清楚，所以用外框的底色
    }

    private var style: ReaderStyle {
        var s = ReaderStyle()
        s.theme = palette.id.rawValue
        s.typography = settings.typography
        s.fontSize = settings.fontSize
        s.lineHeight = settings.lineHeight
        #if DEBUG
        if CommandLine.arguments.contains("-bigText") { s.fontSize = 44 } // 示範的文章很短，字放大才捲得動
        #endif
        return s
    }

    private func retry() {
        // 新一輪的畫面回呼會捕捉當下的 View，先放掉舊工作階段再啟動。
        let old = session
        session = nil
        failure = nil
        Task {
            await old?.close()
            attempt += 1
        }
    }

    private func start() async {
        do throws(ReaderError) {
            #if DEBUG
            if let i = CommandLine.arguments.firstIndex(of: "-readerError"), attempt == 0 {
                throw ["missing": ReaderError.missing, "unreadable": .unreadable, "stuck": .stuck][CommandLine.arguments[i + 1]] ?? .notOnDevice
            }
            #endif
            let s = try await store.openReader(id)
            guard !Task.isCancelled else { return await s.close() }
            s.connectMarks(store: store, draft: $draft)
            s.onTap = { tap in
                #if DEBUG
                // 模擬器走有線網路時不會存圖，用假圖看放大畫面
                if CommandLine.arguments.contains("-readerImage"), let url = ZoomedImage.sample() { image = ZoomedImage(url: url); return }
                #endif
                switch tap {
                case .blank: passage = nil; setBars(!bars)
                case let .image(url): image = ZoomedImage(url: url)
                case let .link(url): openURL(url)
                }
            }
            s.onPassage = { passage = $0; if sideways { setBars(!bars) } }
            s.onScroll = { [weak s] way in
                guard let s else { return }
                if sideways {
                    ended = way == .bottom
                    if flow.now == "vrl" { setBars(false) }
                } else { scrolled(way, s) }
            }
            session = s
        } catch { failure = error }
    }

    private func scrolled(_ way: ReaderScroll, _ s: ReaderSession) {
        switch way {
        case .bottom: ended = true; setBars(true)
        case .top: ended = false; setBars(true)
        // 收放列會改變內文卡高度，剛動完的那一下不算。到底之後再往下推也不收
        case .up where settling.timeIntervalSinceNow < 0: ended = false; setBars(true)
        case .down where settling.timeIntervalSinceNow < 0 && !ended && bars: Task { await tuck(s) }
        default: break
        }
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
        if turnsSideways {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { bars = on }
        } else {
            withAnimation(.easeInOut(duration: 0.25)) { bars = on }
        }
    }

    // 左右翻頁的上下兩列永遠佔相同高度，只切換透明度，不改 WebView 的可用範圍。
    private var fixedTop: some View {
        ZStack {
            let chapter = session.flatMap { s in s.chapters.indices.contains(s.chapter) ? s.chapters[s.chapter].title : nil }
            Text([chapter, item?.title].compactMap { $0 }.first { !$0.isEmpty } ?? "")
                .font(.footnote).lineLimit(1).foregroundStyle(palette.tapeDim.opacity(0.6))
                .opacity(showsBars ? 0 : 1).accessibilityHidden(true)
            if showsBars {
                HStack {
                    Button("返回", systemImage: "chevron.left") { dismiss() }
                    Spacer()
                    VStack(spacing: 0) {
                        Text(CatNo.text(item?.no)).font(.numeral(16))
                        if !note.isEmpty { Text(note).font(.caption2) }
                    }.lineLimit(1)
                    Spacer()
                    Button("目錄", systemImage: "list.bullet") { panel = .contents }
                    Button("顯示設定", systemImage: "textformat.size") { panel = .display }
                }
                .labelStyle(.iconOnly).buttonStyle(.glass).controlSize(.large)
                .transition(.opacity)
            }
        }
        .foregroundStyle(palette.tapeInk).frame(height: 54)
    }

    private var fixedBottom: some View {
        let visible = showsBars || pinnedSound
        return ZStack {
            if let session {
                Text(ReaderStatus.words(session)).font(.numeral(14, bold: false)).lineLimit(1)
                    .foregroundStyle(palette.tapeDim.opacity(0.6))
                    .opacity(visible ? 0 : 1).accessibilityHidden(true)
                if visible {
                    HStack {
                        if let item, item.audioDuration != nil, pinnedSound || !atEnd || next == nil {
                            let mine = playback.isCurrent(item.id)
                            if let space { time(item, mine).matchedTransitionSource(id: Playback.Origin.reader, in: space) }
                            Spacer()
                            Group { playbackButtons(item, mine) }.labelStyle(.iconOnly)
                        } else {
                            if session.chapters.count > 1 {
                                Button("上一章", systemImage: "chevron.left") { session.go(chapter: session.chapter - 1) }
                                    .labelStyle(.iconOnly).disabled(session.chapter == 0)
                            }
                            Spacer()
                            positionButton(session)
                            Spacer()
                            if session.chapters.count > 1 {
                                Button("下一章", systemImage: "chevron.right") { session.go(chapter: session.chapter + 1) }
                                    .labelStyle(.iconOnly).disabled(session.chapter + 1 >= session.chapters.count)
                            }
                        }
                    }
                    .buttonStyle(.glass).controlSize(.large)
                    .transition(.opacity)
                }
            }
        }
        .foregroundStyle(palette.tapeInk).frame(height: 58)
    }

    @ViewBuilder private func playbackButtons(_ item: LibraryItem, _ mine: Bool) -> some View {
        Button("倒轉 15 秒", systemImage: "gobackward.15") { playback.skip(-15) }.disabled(!mine)
        Button(mine && playback.isPlaying ? "暫停" : "播放", systemImage: mine && playback.isPlaying ? "pause.fill" : "play.fill") {
            mine ? playback.toggle() : playback.play(item)
        }.accessibilityIdentifier("reader.play")
        Button("快轉 30 秒", systemImage: "goforward.30") { playback.skip(30) }.disabled(!mine)
    }

    @ViewBuilder private func positionButton(_ session: ReaderSession) -> some View {
        if atEnd, let next, let item = store.items.first(where: { $0.id == next }) {
            Button { open(next) } label: { Text("下一篇　\(item.title)").font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: 230).padding(.horizontal, 8) }
                .accessibilityIdentifier("reader.next")
        } else {
            Button { panel = .contents } label: { ReaderStatus(session: session) }
                .accessibilityLabel(ReaderStatus.words(session)).accessibilityIdentifier("reader.status")
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if !turnsSideways, let session, problem == nil {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("目錄", systemImage: "list.bullet") { panel = .contents }
                Button("顯示設定", systemImage: "textformat.size") { panel = .display }
            }
            if let item, item.audioDuration != nil, !(atEnd && !playback.isPlaying && next != nil) {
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
            playbackButtons(item, mine)
        }
    }

    private func time(_ item: LibraryItem, _ mine: Bool) -> some View {
        Button {
            if !mine { playback.play(item) }
            openPlayer(.reader)
        } label: {
            HStack(spacing: 6) {
                if mine, playback.problem != nil { StateMark(kind: .error).accessibilityHidden(true) }
                else { Reel(fill: mine ? playback.fraction : item.progress ?? 0, size: 24) }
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
                positionButton(session)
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

// 內文現在怎麼排：y 上下捲，page 翻頁，vrl 直排
@Observable private final class FlowWatch: NSObject, WKScriptMessageHandler {
    var now: String?
    var turns = 0
    func watch(_ view: WKWebView) {
        let controller = view.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "flow", contentWorld: .defaultClient)
        controller.add(self, contentWorld: .defaultClient, name: "flow")
        let js = "(()=>{const tell=()=>webkit.messageHandlers.flow.postMessage(document.body.dataset.flow);document.querySelector('main').addEventListener('pageTurn',()=>webkit.messageHandlers.flow.postMessage('turned'));new MutationObserver(tell).observe(document.body,{attributeFilter:['data-flow']});tell()})()"
        view.evaluateJavaScript(js, in: nil, in: .defaultClient)
    }
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        if message.body as? String == "turned" { turns += 1 }
        else { now = message.body as? String }
    }
}

// 導覽列收起來時，系統會連邊緣右滑返回一起關掉；這裡讓它留著。
// iOS 26 起從內文任何地方右滑都會返回，跟左右翻頁搶，所以左右翻頁時關掉那一個，只留邊緣的
private struct KeepsSwipeBack: UIViewControllerRepresentable {
    let sideways: Bool
    func makeUIViewController(context: Context) -> Holder { Holder() }
    func updateUIViewController(_ holder: Holder, context: Context) { holder.sideways = sideways }

    final class Holder: UIViewController, UIGestureRecognizerDelegate {
        var sideways = false { didSet { apply() } }
        private weak var gesture: UIGestureRecognizer?
        private weak var original: UIGestureRecognizerDelegate?
        private weak var anywhere: UIGestureRecognizer?
        private func apply() { anywhere?.isEnabled = !sideways }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard gesture == nil, let g = navigationController?.interactivePopGestureRecognizer else { return }
            gesture = g; original = g.delegate
            g.delegate = self
            anywhere = navigationController?.interactiveContentPopGestureRecognizer
            apply()
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            gesture?.delegate = original
            gesture = nil
            anywhere?.isEnabled = true
            anywhere = nil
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var promised = false
    @State private var full = false

    var body: some View {
        ContentUnavailableView {
            if error == .stuck && typeSize.isAccessibilitySize {
                Text(title)
            } else {
                Label(title, systemImage: icon)
            }
        } description: {
            if let item = store.items.first(where: { $0.id == store.currentID(for: id) }) { Text(item.title).accessibilityIdentifier("reader.title") }
            Text(promised ? "記下了，有網路就會存。" : detail)
        } actions: {
            switch error {
            case .notOnDevice:
                if !promised, !full { Button("有網路時幫我存") { store.setPinned(id, true); promised = true }.buttonStyle(.glassProminent).foregroundStyle(.black) }
                Button("再試一次", action: retry).buttonStyle(.glass)
            case .noSpace, .stuck:
                Button("再試一次", action: retry).buttonStyle(.glassProminent).foregroundStyle(.black)
                Button("回書櫃") { dismiss() }.buttonStyle(.glass)
            case .missing:
                Button("回書櫃") { dismiss() }.buttonStyle(.glass)
            case .unreadable:
                Button("重新抓一次", action: retry).buttonStyle(.glass)
                Button("回書櫃") { dismiss() }.buttonStyle(.glass)
            }
        }
        .task { full = (await Space.free() ?? .max) < Space.gone }
    }

    private var title: String {
        switch error {
        case .notOnDevice: "還沒存到手機"
        case .noSpace: "手機沒有空間了"
        case .missing: "書櫃裡沒有這一篇了"
        case .stuck: "打不開"
        case .unreadable: "內容讀不出來"
        }
    }
    private var detail: String {
        switch error {
        case .notOnDevice:
            if full { "手機沒有空間了，存不進來。騰出一些空間再試一次。" }
            else { switch store.status.link {
            case .unauthorized: SyncStatus.refused + "。"
            case .offline: "現在沒有網路。可以先記下來，連上時自動存好。"
            default: "現在抓不到內容。可以先記下來，抓得到時自動存好。"
            } }
        case .noSpace: "這一篇存不進來。騰出一些空間再試一次。"
        case .missing: "可能是原始檔被移走了。"
        case .stuck: "內容還在手機裡，只是這次沒顯示出來。再試一次，還是不行就把 App 關掉重開。"
        case .unreadable: "手機裡的檔案壞了。有網路的話可以重新抓。"
        }
    }
    private var icon: String {
        switch error {
        case .notOnDevice: "iphone.slash"
        case .noSpace: "externaldrive.badge.exclamationmark"
        case .missing: "questionmark.folder"
        case .stuck: "arrow.clockwise.circle"
        case .unreadable: "exclamationmark.triangle"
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

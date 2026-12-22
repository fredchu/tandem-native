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
    @Environment(Playback.self) private var playback
    @Environment(\.playerSpace) private var space
    @Environment(\.openPlayer) private var openPlayer
    @Environment(\.openShare) private var openShare
    @State private var ended = false
    @State private var jumped = false // 按過「跳過去」。那章抓不到時衝突還在，但這次不再問，讓內文卡裡的說明露出來
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var passage: Double? // 剛點的那一句，從第幾秒開始
    @State private var panel: ReaderPanel.Tab?
    @State private var draft: MarkDraft?
    @State private var image: ZoomedImage?
    @State private var flow = FlowWatch()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    private var item: LibraryItem? {
        let now = store.currentID(for: id)
        return store.items.first { $0.id == now }
    }
    private var problem: ReaderError? { failure ?? session?.failure }
    // 上下兩列只有使用者自己能開關，捲動、翻頁、換章都不會動到。旁白開著時一直都在
    private var showsTop: Bool { !settings.fullScreen || voiceOver || problem != nil }
    private var showsBottom: Bool { !settings.fullScreen && settings.bottomBar || voiceOver }
    // 內文左右滑是翻頁或捲動。書本自己可能是直排，所以聽內文的；內文還沒說之前先照設定
    private var turnsSideways: Bool {
        guard problem == nil else { return false }
        if let now = flow.now { return now != "y" }
        return settings.typography.layout != "scroll" || settings.typography.vertical == "on"
    }
    private var atEnd: Bool { session?.isReady == true && (ended && session?.chapter == (session?.chapters.count ?? 0) - 1 || (session?.overall ?? 0) >= 0.995) }

    var body: some View {
        GeometryReader { space in
            let edge = space.safeAreaInsets.bottom
            ZStack(alignment: .top) {
                if let problem { ReaderProblem(id: id, error: problem, retry: retry).fillsHeight().padding(.top, Self.top).padding(.bottom, edge) }
                else { card(edge) }
                if showsTop { topBar.transition(.asymmetric(insertion: .identity, removal: .opacity)) }
                else { leaveFull }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(edges: .bottom)
        }
        .padding(.horizontal, 8)
        .background(palette.tape.ignoresSafeArea())
        .navigationTitle(CatNo.text(item?.no))
        // 系統的列收放時會把內文推走，所以不用，上下兩列都自己放
        .toolbarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .toolbarVisibility(.hidden, for: .tabBar)
        .task(id: attempt) { await start() }
        #if DEBUG && os(visionOS)
        .task(id: session?.isReady) { if session?.isReady == true { await Self.resizeTwice() } }
        #endif
        .task(id: session?.isReady) { if let session, session.isReady { flow.watch(session.webView) } }
        .onChange(of: turnsSideways, initial: true) { sideways = $1 }
        .onChange(of: offer) { if let offer, Spoken.isOn() { Spoken.say("可以\(offer)") } }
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
        .sheet(item: $panel) { tab in if let session { ReaderPanel(session: session, tab: tab).environment(\.palette, palette.panel) } }
        .sheet(item: $draft) { MarkEditor(itemID: session?.item.id ?? id, draft: $0).environment(\.palette, palette.panel) }
        .fullScreenCover(item: $image) { ZoomView(url: $0.url) }
        .alert("另一台讀到別的地方", isPresented: .constant(session?.isReady == true && session?.conflict != nil && !jumped), presenting: session?.conflict) { _ in
            Button("跳過去") { jumped = true; session?.resolve(.there) }
            Button("留在這裡", role: .cancel) { session?.resolve(.here) }
        } message: { c in
            Text(here + "\n另一台 " + c.words(chapters: session?.chapters.count ?? 0) + "要跳過去嗎？")
        }
    }

    #if DEBUG && os(visionOS)
    // 介面測試拉不動視窗：-resize 時，打開 15 秒後縮小、25 秒後放大，看還停不停在原段落
    private static func resizeTwice() async {
        guard CommandLine.arguments.contains("-resize"), let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        for (wait, size) in [(15, CGSize(width: 780, height: 640)), (10, CGSize(width: 1400, height: 900))] {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            scene.requestGeometryUpdate(.Vision(size: size))
        }
    }
    #endif

    // 兩台位置不同時，這台在哪
    private var here: String {
        guard let s = session else { return "" }
        let title = s.chapters.count > 1 && s.chapters.indices.contains(s.chapter) ? s.chapters[s.chapter].title : ""
        return "這台讀到\(title.isEmpty ? "" : "「\(title)」，")整本的 \(Int((s.overall * 100).rounded()))%。"
    }

    // 標題底下的小字，平常不說話
    private var note: String {
        var out: [String] = []
        if let n = session?.missingChapters, n > 0 { out.append("有 \(n) 章沒有內文") }
        if let n = session?.missingImages, n > 0 { out.append("\(n) 張圖不在\(Device.name)裡") }
        return out.joined(separator: " · ")
    }

    // 眼鏡的鍵比較大，視窗四角也比較圓，兩列要高一點、兩端多讓一點
    #if os(visionOS)
    private static let top = 82.0, bottom = 76.0, corner = 16.0, footSide = 44.0
    #else
    private static let top = 60.0, bottom = 58.0, corner = 0.0, footSide = 22.0
    #endif

    // 內文的畫面大小一直不變，上下兩列蓋在上面；讓出多少空間交給內文自己算，字和留白才會同一刻換好
    private func card(_ edge: Double) -> some View {
        let foot = edge > 0 ? 26.0 : 20
        let below = showsBottom ? Self.bottom + edge : foot
        return ZStack {
            palette.card
            if let session {
                WebCard(view: session.webView, pick: UIColor(palette.id.isDark ? Color(hex: 0xA8D0FF) : palette.blue)).id(ObjectIdentifier(session)).opacity(session.isReady ? 1 : 0)
                    .onChange(of: style(below), initial: true) { session.apply($1) }
            }
            if session?.isReady != true { ProgressView().tint(palette.ink3) }
        }
        .overlay(alignment: .bottom) { speaking.padding(.bottom, below + 12) }
        .overlay(alignment: .bottom) { footLine.frame(height: foot).background(palette.tape) }
        .overlay(alignment: .bottom) {
            if showsBottom {
                bottomBar.padding(.bottom, edge).background(palette.tape).transition(.asymmetric(insertion: .identity, removal: .opacity))
            }
        }
    }

    // 點了有聲音的句子，或自己捲離正在唸的地方。一次只放一顆
    @ViewBuilder private var speaking: some View {
        Group {
            if let passage {
                Button("從這段開始唸", systemImage: "play.fill") {
                    self.passage = nil
                    if let item { playback.play(item, at: passage) }
                }
                .task(id: passage) { try? await Spoken.linger(.seconds(5)); if !Task.isCancelled { self.passage = nil } }
                .accessibilityIdentifier("reader.fromHere")
            } else if session?.isAway == true {
                Button(typeSize.isAccessibilitySize ? "回去" : "回到正在唸的地方", systemImage: "arrow.uturn.backward") { session?.backToSpeaking() }
                    .accessibilityLabel("回到正在唸的地方")
                    .accessibilityIdentifier("reader.back")
            }
        }
        .font(.subheadline.weight(.semibold)).foregroundStyle(palette.tapeInk)
        .strongKey().tint(palette.tape) // 浮在白卡或深卡上都要看得清楚，所以用外框的底色
    }

    // 現在浮著哪一顆，給旁白講
    private var offer: String? { passage != nil ? "從這段開始唸" : session?.isAway == true ? "回到正在唸的地方" : nil }

    private func style(_ below: Double) -> ReaderStyle {
        var s = ReaderStyle()
        s.topInset = showsTop ? Self.top : 0
        s.bottomInset = below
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
                throw ["missing": ReaderError.missing, "unreadable": .unreadable, "stuck": .stuck, "noSpace": .noSpace][CommandLine.arguments[i + 1]] ?? .notOnDevice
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
                case .blank: passage = nil; toggleFull()
                case let .image(url): image = ZoomedImage(url: url)
                case let .link(url): openURL(url)
                }
            }
            s.onPassage = { passage = $0 }
            s.onScroll = { ended = $0 == .bottom }
            session = s
        } catch { failure = error }
    }

    private func animated(_ change: () -> Void) { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18), change) }
    private func toggleFull() { if !voiceOver { animated { settings.fullScreen.toggle() } } }

    private var topBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button("返回", systemImage: "chevron.left") { dismiss() }
                    .labelStyle(.iconOnly).softKey().controlSize(.large).enlarges("返回", "chevron.left")
                VStack(alignment: .leading, spacing: 0) {
                    Text(CatNo.text(item?.no)).font(.numeral(16)).accessibilityAddTraits(.isHeader).accessibilityIdentifier("reader.number")
                    if !note.isEmpty { Text(note).font(.caption2).lineLimit(2).minimumScaleFactor(0.8) }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if session != nil, problem == nil { tools }
            }
            .padding(.horizontal, Self.corner)
            .frame(height: Self.top - 6)
            Stripes(id: id).frame(height: 6)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(palette.tapeInk).background(palette.tape)
    }

    private var tools: some View {
        HStack(spacing: 0) {
            if !voiceOver { // 旁白開著時兩列一直都在，開關沒有作用，不放
                tool("底部按鈕", "recordingtape") { animated { settings.bottomBar.toggle() } }
                    .opacity(settings.bottomBar ? 1 : 0.6)
                    .overlay(alignment: .topTrailing) {
                        if !settings.bottomBar, playing { Circle().fill(.red).frame(width: 8, height: 8).padding(8).accessibilityHidden(true) }
                    }
                    .accessibilityValue(settings.bottomBar ? "開" : playing ? "關，正在播放" : "關")
                tool("全螢幕", "arrow.up.left.and.arrow.down.right", toggleFull)
            }
            if let item, store.canShare(item) { tool("分享", "square.and.arrow.up") { openShare(item.id) } }
            tool("目錄", "list.bullet") { panel = .contents }
            tool("顯示設定", "textformat.size") { panel = .display }
        }
        .padding(.horizontal, 4)
        .floating(touch: true, in: .capsule)
    }
    private func tool(_ name: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 17, weight: .medium)).frame(width: Device.keySide, height: Device.keySide).contentShape(.rect) }
            .buttonStyle(.plain).buttonBorderShape(.circle).accessibilityLabel(name).enlarges(name, icon)
    }
    private var inUse: Bool {
        guard let item, playback.isCurrent(item.id) else { return false }
        switch playback.phase {
        case .playing, .paused, .interrupted, .preparing: return true
        default: return false
        }
    }
    private var playing: Bool { item.map { playback.isCurrent($0.id) } == true && playback.isPlaying }

    // 全螢幕時右上角那顆：畫得小、按得到的範圍大，盡量落在內文的留白裡
    private var leaveFull: some View {
        Button { toggleFull() } label: {
            Image(systemName: "arrow.down.right.and.arrow.up.left").font(.system(size: Self.corner > 0 ? 17 : 12, weight: .semibold))
                .foregroundStyle(palette.tapeInk).frame(width: 28 + Self.corner, height: 28 + Self.corner).background(palette.tape, in: .circle).opacity(ReaderLook.leaveOpacity)
                .frame(width: Device.keySide, height: Device.keySide, alignment: Self.corner > 0 ? .center : .topTrailing).contentShape(.rect)
        }
        .buttonStyle(.plain).buttonBorderShape(.circle).padding(4 + Self.corner / 2).frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityLabel("離開全螢幕").enlarges("離開全螢幕", "arrow.down.right.and.arrow.up.left")
    }

    // 底部收起來時只剩這條：進度線加一行小字，不能點
    private var footLine: some View {
        VStack(spacing: 0) {
            if let session, session.isReady {
                ProgressLine(value: session.overall).frame(height: 2)
                HStack {
                    if let item, item.audioDuration != nil, playback.isCurrent(item.id) {
                        Text(Playback.clock(playback.elapsed) + "／" + Playback.clock(item.audioDuration ?? 0))
                    } else if session.chapters.count > 1 { Text("第 \(session.chapter + 1)／\(session.chapters.count) 章") }
                    Spacer()
                    Text("\(Int((session.overall * 100).rounded()))%")
                }
                .font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).foregroundStyle(palette.tapeDim)
                .padding(.horizontal, Self.footSide).frame(maxHeight: .infinity) // 讓開螢幕的圓角
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine).accessibilityIdentifier("reader.foot").accessibilityHidden(showsBottom)
        .allowsHitTesting(false)
    }

    private var bottomBar: some View {
        HStack {
            if let session {
                if let item, showsSound {
                    let mine = playback.isCurrent(item.id)
                    if let space { time(item, mine).matchedTransitionSource(id: Playback.Origin.reader, in: space) }
                    Spacer(minLength: 4)
                    if session.isReady { percent(session) }
                    Spacer(minLength: 4)
                    Group { playbackButtons(item, mine) }.labelStyle(.iconOnly)
                } else {
                    if session.chapters.count > 1 {
                        Button("上一章", systemImage: "chevron.left") { session.go(chapter: session.chapter - 1) }
                            .labelStyle(.iconOnly).disabled(session.chapter == 0).enlarges("上一章", "chevron.left")
                    }
                    Spacer()
                    positionButton(session)
                    Spacer()
                    if session.chapters.count > 1 {
                        Button("下一章", systemImage: "chevron.right") { session.go(chapter: session.chapter + 1) }
                            .labelStyle(.iconOnly).disabled(session.chapter + 1 >= session.chapters.count).enlarges("下一章", "chevron.right")
                    }
                }
            }
        }
        .softKey().controlSize(.large)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(palette.tapeInk).padding(.horizontal, Self.corner).frame(maxWidth: .infinity).frame(height: Self.bottom)
        .overlay(alignment: .top) { if let session, session.isReady, showsSound { ProgressLine(value: session.overall) } }
    }
    private func percent(_ session: ReaderSession) -> some View {
        let words = "\(Int((session.overall * 100).rounded()))%"
        return Text(words).font(.numeral(15, bold: false)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityLabel("讀到 " + words).accessibilityIdentifier("reader.percent")
            .accessibilityShowsLargeContentViewer { Text("讀到 " + words) }
    }
    private var showsSound: Bool { item.map { $0.audioDuration != nil && (inUse || !atEnd || next == nil) } ?? false }

    @ViewBuilder private func playbackButtons(_ item: LibraryItem, _ mine: Bool) -> some View {
        Button("倒轉 15 秒", systemImage: "gobackward.15") { playback.skip(-15) }.disabled(!mine).enlarges("倒轉 15 秒", "gobackward.15")
        Button(mine && playback.isPlaying ? "暫停" : "播放", systemImage: mine && playback.isPlaying ? "pause.fill" : "play.fill") {
            mine ? playback.toggle() : playback.play(item)
        }.accessibilityIdentifier("reader.play").enlarges(mine && playback.isPlaying ? "暫停" : "播放", mine && playback.isPlaying ? "pause.fill" : "play.fill")
        Button("快轉 30 秒", systemImage: "goforward.30") { playback.skip(30) }.disabled(!mine).enlarges("快轉 30 秒", "goforward.30")
    }

    @ViewBuilder private func positionButton(_ session: ReaderSession) -> some View {
        if atEnd, let next, let item = store.items.first(where: { $0.id == next }) {
            Button { open(next) } label: { Text("下一篇　\(item.title)").font(.subheadline.weight(.semibold)).lineLimit(1).frame(maxWidth: 230).padding(.horizontal, 8) }
                .accessibilityIdentifier("reader.next").accessibilityShowsLargeContentViewer { Text("下一篇　\(item.title)") }
        } else {
            Button { panel = .contents } label: { ReaderStatus(session: session) }
                .accessibilityLabel(ReaderStatus.words(session)).accessibilityIdentifier("reader.status")
                .accessibilityShowsLargeContentViewer { Text(ReaderStatus.words(session)) }
        }
    }

    private func time(_ item: LibraryItem, _ mine: Bool) -> some View {
        let playing = mine && playback.isPlaying, length = Playback.spokenClock(item.audioDuration ?? 0)
        let trouble = mine ? playback.problem.map { Playback.brief($0, store.status.link) } : nil
        return Button {
            if !mine { playback.play(item) }
            openPlayer(.reader)
        } label: {
            HStack(spacing: 6) {
                if mine, playback.problem != nil { StateMark(kind: .error).accessibilityHidden(true) }
                else { Reel(fill: mine ? playback.fraction : item.progress ?? 0, size: 24) }
                Text(Playback.clock(mine ? playback.elapsed : item.audioDuration ?? 0)).font(.numeral(16)).foregroundStyle(.white)
            }.padding(.horizontal, 4)
        }
        .accessibilityLabel(Playback.soundWords(current: mine, playing: playing))
        .accessibilityValue(trouble ?? (mine ? "聽到 \(Playback.spokenClock(playback.elapsed))，全長 \(length)" : "全長 \(length)"))
        .accessibilityIdentifier("reader.sound")
        .accessibilityShowsLargeContentViewer { Text(Playback.clock(mine ? playback.elapsed : item.audioDuration ?? 0)) }
    }
}

enum ReaderLook {
    static let leaveOpacity = 0.65 // 離開全螢幕的小圖示。再淡，圖示對底的對比在牛皮紙不到 3
}

extension View {
    // 系統字級調到很大時，按住圖示會在畫面中間放大顯示，鍵本身不用變大
    func enlarges(_ name: String, _ icon: String) -> some View { accessibilityShowsLargeContentViewer { Label(name, systemImage: icon).labelStyle(.titleAndIcon) } }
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
    func watch(_ view: WKWebView) {
        let controller = view.configuration.userContentController
        controller.removeScriptMessageHandler(forName: "flow", contentWorld: .defaultClient)
        controller.add(self, contentWorld: .defaultClient, name: "flow")
        let js = "(()=>{const tell=()=>webkit.messageHandlers.flow.postMessage(document.body.dataset.flow);new MutationObserver(tell).observe(document.body,{attributeFilter:['data-flow']});tell()})()"
        view.evaluateJavaScript(js, in: nil, in: .defaultClient)
    }
    func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
        now = message.body as? String
    }
}

// 導覽列收起來時，系統會把右滑返回一起關掉；這裡讓它留著。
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
        private weak var anywhereOriginal: UIGestureRecognizerDelegate?
        private func apply() { anywhere?.isEnabled = !sideways }
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            guard gesture == nil, let g = navigationController?.interactivePopGestureRecognizer else { return }
            gesture = g; original = g.delegate
            g.delegate = self
            anywhere = navigationController?.interactiveContentPopGestureRecognizer
            anywhereOriginal = anywhere?.delegate
            anywhere?.delegate = self
            apply()
        }
        // 從搜尋進來時，搜尋框收起的同時系統會把導覽列又放出來，這裡再收一次
        override func viewIsAppearing(_ animated: Bool) {
            super.viewIsAppearing(animated)
            navigationController?.setNavigationBarHidden(true, animated: false)
        }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            navigationController?.setNavigationBarHidden(true, animated: false)
        }
        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            gesture?.delegate = original
            gesture = nil
            anywhere?.isEnabled = true
            anywhere?.delegate = anywhereOriginal
            anywhere = nil
        }
        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            (navigationController?.viewControllers.count ?? 0) > 1 && navigationController?.transitionCoordinator == nil
        }
    }
}

private struct WebCard: UIViewRepresentable {
    let view: WKWebView
    let pick: UIColor // 選字的底色與兩端把手。不指定的話會跟著外框用米白，疊在白紙上看不見
    func makeUIView(context: Context) -> WKWebView { view }
    func updateUIView(_ view: WKWebView, context: Context) { view.tintColor = pick }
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
        Group {
            if typeSize.isAccessibilitySize { large }
            else { ContentUnavailableView { Label(title, systemImage: icon) } description: { words } actions: { Group { actions }.controlSize(.large) } } // 系統的說明頁會把按鈕設成小的，只有 28 點高，要在裡面設回來
        }
        .task { full = (await Space.free() ?? .max) < Space.gone }
    }

    // 字放很大時說明可能比螢幕還長：按鈕固定在底下，只有說明會捲，才不會把按鈕擠出畫面
    private var large: some View {
        VStack(spacing: 12) {
            GeometryReader { room in
                ScrollView {
                    VStack(spacing: 12) {
                        Text(title).font(.title2.bold())
                        VStack(spacing: 12) { words }.font(.subheadline).foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: room.size.height) // 放得下就置中，放不下就從標題開始
                }
                .scrollBounceBehavior(.basedOnSize).scrollIndicatorsFlash(onAppear: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { actions }
                VStack(spacing: 12) { actions }
            }
        }
        .padding(.bottom, 8)
    }

    @ViewBuilder private var words: some View {
        if let item = store.items.first(where: { $0.id == store.currentID(for: id) }) { Text(item.title).accessibilityIdentifier("reader.title") }
        Text(promised ? "記下了，有網路就會存。" : detail)
    }

    @ViewBuilder private var actions: some View {
        switch error {
        case .notOnDevice:
            if !promised, !full { Button("有網路時幫我存") { store.setPinned(id, true); promised = true }.strongKey().foregroundStyle(.black) }
            Button("再試一次", action: retry).softKey()
        case .noSpace, .stuck:
            Button("再試一次", action: retry).strongKey().foregroundStyle(.black)
            Button("回書櫃") { dismiss() }.softKey()
        case .missing:
            Button("回書櫃") { dismiss() }.softKey()
        case .unreadable:
            Button("重新抓一次", action: retry).softKey()
            Button("回書櫃") { dismiss() }.softKey()
        }
    }

    private var title: String {
        switch error {
        case .notOnDevice: "還沒存到\(Device.name)"
        case .noSpace: "\(Device.name)沒有空間了"
        case .missing: "書櫃裡沒有這一篇了"
        case .stuck: "打不開"
        case .unreadable: "內容讀不出來"
        }
    }
    private var detail: String {
        switch error {
        case .notOnDevice:
            if full { "\(Device.name)沒有空間了，存不進來。騰出一些空間再試一次。" }
            else { switch store.status.link {
            case .unauthorized: SyncStatus.refused + "。"
            case .offline: "現在沒有網路。可以先記下來，連上時自動存好。"
            default: "現在抓不到內容。可以先記下來，抓得到時自動存好。"
            } }
        case .noSpace: "這一篇存不進來。騰出一些空間再試一次。"
        case .missing: "可能是原始檔被移走了。"
        case .stuck: "內容還在\(Device.name)裡，只是這次沒顯示出來。再試一次，還是不行就把 App 關掉重開。"
        case .unreadable: "\(Device.name)裡的檔案壞了。有網路的話可以重新抓。"
        }
    }
    private var icon: String {
        switch error {
        case .notOnDevice: Device.iconSlash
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
            #if os(visionOS)
            // 系統的鍵是半透明的，圖很亮時看不見，所以自己畫深底
            .overlay(alignment: .topLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.title3).foregroundStyle(.white)
                        .frame(width: Device.keySide, height: Device.keySide)
                        .background(.black.opacity(0.75), in: .circle)
                        .contentShape(.circle).contentShape(.hoverEffect, .circle)
                }
                .buttonStyle(.plain).padding(24).accessibilityLabel("關閉")
            }
            .toolbarVisibility(.hidden, for: .navigationBar)
            #else
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("關閉", systemImage: "xmark") { dismiss() } } }
            #endif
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

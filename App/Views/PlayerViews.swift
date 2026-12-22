import AVKit
import SwiftUI
import TandemKit

// MARK: 迷你播放器

extension View {
    // 沒在播的時候整條不出現
    func miniPlayer(_ playback: Playback, in space: Namespace.ID) -> some View {
        let shows = playback.itemID != nil && playback.reading == nil
        #if os(visionOS)
        // 掛在視窗下緣外面，不蓋住清單最後一列
        return ornament(visibility: shows ? .visible : .hidden, attachmentAnchor: .scene(.bottom), contentAlignment: .top) {
            MiniPlayer(space: space).frame(width: 520, height: 76).clipShape(.capsule).padding(.top, 12)
        }
        #else
        return tabViewBottomAccessory(isEnabled: shows) { MiniPlayer(space: space) }
        #endif
    }

    // 「減少動態效果」時改成淡入
    @ViewBuilder func grows(from id: Playback.Origin, in space: Namespace.ID, calm: Bool) -> some View {
        if !calm { navigationTransition(.zoom(sourceID: id, in: space)) }
        else if #available(iOS 27.0, visionOS 27.0, *) { navigationTransition(.crossFade) }
        else { self }
    }
}

// 另一台聽得比較新時先問。自己沒在聽、也沒打開「正在聽」時不吵人；閱讀畫面開著同一篇時由它問
struct AsksSoundConflict: ViewModifier {
    let here: Bool // 這個畫面目前在最上面
    var always = false
    init(where here: Bool, always: Bool = false) { self.here = here; self.always = always }
    @Environment(Playback.self) private var playback
    @State private var mine: String? // 問的當下這台聽到哪裡。播放中位置一直變，問句不跟著跳

    func body(content: Content) -> some View {
        let asks = here && playback.conflict != nil && (always || playback.isPlaying && playback.reading != playback.itemID)
        content.alert("另一台聽到別的地方", isPresented: .constant(asks), presenting: playback.conflict) { _ in
            Button("跳過去") { playback.resolve(.there) }
            Button("留在這裡", role: .cancel) { playback.resolve(.here) }
        } message: { c in
            Text([mine.map { "這台：" + $0 }, "另一台：" + c.words(chapters: playback.chapters.count), "要跳過去嗎？"].compactMap(\.self).joined(separator: "\n"))
        }
        .onChange(of: asks, initial: true) { if $1 { mine = place } }
    }

    private var place: String? {
        guard playback.duration > 0 else { return nil }
        let title = playback.chapters.count > 1 ? playback.chapter(at: playback.elapsed)?.title ?? "" : ""
        return "聽到\(title.isEmpty ? "" : "「\(title)」，")整本的 \(Int((playback.elapsed / playback.duration * 100).rounded()))%。"
    }
}

private struct MiniPlayer: View {
    let space: Namespace.ID
    @Environment(Playback.self) private var playback
    @Environment(LibraryStore.self) private var store
    #if os(visionOS)
    private let squeezed = false
    #else
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    private var squeezed: Bool { placement == .inline }
    #endif
    @Environment(\.palette) private var palette
    @Environment(\.openPlayer) private var openPlayer
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        if let item = store.items.first(where: { $0.id == playback.itemID }) {
            HStack(spacing: 12) {
                Group {
                    if size.isAccessibilitySize {
                        Menu { MiniActions(id: item.id).labelStyle(.titleAndIcon) } label: { title(item) } primaryAction: { openPlayer(.mini) }.menuOrder(.fixed)
                    } else {
                        Button { openPlayer(.mini) } label: { title(item) }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(["正在聽", item.title, playback.problem.map { Playback.brief($0, store.status.link) }].compactMap(\.self).joined(separator: "，")).accessibilityHint("打開播放畫面").accessibilityIdentifier("mini.open")
                PlayPause().font(.title3).enlarges(playback.isPlaying ? "暫停" : "播放", playback.isPlaying ? "pause.fill" : "play.fill")
                if !squeezed {
                    Button("快轉 30 秒", systemImage: "goforward.30") { playback.skip(30) }.keyShape().font(.title3).enlarges("快轉 30 秒", "goforward.30")
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(palette.tape) // 底下捲過白色書卡時玻璃會變淺，白字要墊深才讀得到
            .dynamicTypeSize(...DynamicTypeSize.accessibility1) // 系統給的高度固定，再大會切掉
            .modifier(HoldMenu(id: item.id, on: !size.isAccessibilitySize))
            .matchedTransitionSource(id: Playback.Origin.mini, in: space)
        }
    }

    private func title(_ item: LibraryItem) -> some View {
        HStack(spacing: 10) {
            if playback.problem == nil { Reel(fill: playback.fraction, size: 28) } else { StateMark(kind: .error).frame(width: 28) }
            Text(playback.problem.map { Playback.brief($0, store.status.link) } ?? item.title).font(.subheadline.weight(.semibold)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
}

// 平常按住整條都打開選單。大字級不能掛：這一條上只要有它，暫停與快轉就不會放大，所以選單改放在標題那顆鍵
private struct HoldMenu: ViewModifier {
    let id: String
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.contextMenu { MiniActions(id: id) } } else { content }
    }
}

private struct MiniActions: View {
    let id: String
    @Environment(Playback.self) private var playback
    var body: some View {
        Button("看全文", systemImage: "doc.text") { playback.fullText = id }
        RatePicker().pickerStyle(.menu)
        SleepMenu()
        Button("停止播放", systemImage: "stop.fill", role: .destructive) { playback.stop() }
    }
}

struct PlayPause: View {
    var side = Device.keySide // 只有眼鏡用，手機的大小由外面決定
    @Environment(Playback.self) private var playback
    var body: some View {
        Button { playback.toggle() } label: {
            Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 30)
                #if os(visionOS)
                .frame(width: side, height: side).contentShape(.circle).contentShape(.hoverEffect, .circle)
                #endif
        }
        .accessibilityLabel(playback.isPlaying ? "暫停" : "播放")
    }
}

private struct RatePicker: View {
    @Environment(Playback.self) private var playback
    var body: some View {
        @Bindable var playback = playback
        Picker("速度", systemImage: "gauge.with.dots.needle.50percent", selection: $playback.rate) {
            ForEach(Playback.rates, id: \.self) { Text(Playback.rateWords($0)) }
        }
    }
}

private struct SleepChoices: View {
    @Environment(Playback.self) private var playback
    var body: some View {
        ForEach(Playback.sleepMinutes, id: \.self) { m in Button("\(m) 分") { playback.sleep = .at(.now + Double(m) * 60) } }
        Button("這章唸完") { playback.sleep = .chapterEnd }
        if playback.sleep != nil { Button("取消定時", systemImage: "xmark", role: .destructive) { playback.sleep = nil } }
    }
}

private struct SleepMenu: View {
    var body: some View { Menu("睡眠定時", systemImage: "moon") { SleepChoices() } }
}

// MARK: 正在聽

struct NowPlaying: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    @State private var showsChapters = false
    @State private var now = Date.now // 睡眠定時還剩幾分，每過一分鐘換一次

    var body: some View {
        if let item = store.items.first(where: { $0.id == playback.itemID }) {
            // 橫放時左邊句子、右邊按鍵。只換排法，不另寫一份畫面，轉向時滑開的位置與正在拖的時間才不會掉
            let layout = wide ? AnyLayout(SideBySide()) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                VStack(spacing: 0) {
                    #if !os(visionOS)
                    if !wide { handle }
                    #endif
                    header(item).padding(.horizontal, 24).padding(.top, Self.top)
                }
                .dynamicTypeSize(...keyLimit)
                .contentShape(.rect).pullsDown { dismiss() }
                Group {
                    if playback.cues.isEmpty { BigReels() } else { Sentences() }
                }
                .frame(maxHeight: .infinity)
                TimeBar().column().padding(.horizontal, 24).dynamicTypeSize(...keyLimit)
                VStack(spacing: 0) {
                    Transport().padding(.top, wide || size.isAccessibilitySize ? 4 : 14)
                    extras.dynamicTypeSize(...(wide ? .xxxLarge : keyLimit)).padding(.horizontal, wide ? 8 : 24).padding(.vertical, wide ? 4 : size.isAccessibilitySize ? 6 : 16)
                }
                .dynamicTypeSize(...keyLimit)
                .contentShape(.rect).pullsDown { dismiss() }
            }
            .overlay(alignment: .top) { if wide { handle.allowsHitTesting(false) } }
            .dynamicTypeSize(...DynamicTypeSize.accessibility3) // 播放鍵與時間永遠要留在畫面上
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .background(palette.tape.ignoresSafeArea())
            .accessibilityAction(.escape) { dismiss() }
            .sheet(isPresented: $showsChapters) { ChapterList().environment(\.palette, palette.panel) }
            .modifier(AsksSoundConflict(where: !showsChapters, always: true))
            // 暫停時畫面不會自己重畫，要有人每分鐘叫一次
            .task(id: playback.sleep) {
                now = .now
                while case let .at(end) = playback.sleep, !Task.isCancelled {
                    let left = end.timeIntervalSinceNow
                    guard left > 0 else { break }
                    try? await Task.sleep(for: .seconds(left.truncatingRemainder(dividingBy: 60) + 0.1))
                    now = .now
                }
            }
        }
    }

    #if os(visionOS)
    private static let top = 24.0 // 跟左右一樣寬，按鍵才會貼合視窗的圓角
    #else
    private static let top = 10.0
    #endif
    private var wide: Bool { height == .compact }
    // 橫放很矮，按鍵那一欄的字少放大兩級，最底下那排再少一級，定時的字才放得下；句子照樣放大
    private var keyLimit: DynamicTypeSize { wide ? .accessibility1 : .accessibility3 }
    private var handle: some View {
        Capsule().fill(palette.tapeDim.opacity(0.6)).frame(width: 36, height: 5).padding(.top, 8).accessibilityHidden(true)
    }

    private func header(_ item: LibraryItem) -> some View {
        HStack(alignment: .top) {
            #if os(visionOS)
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.title3).foregroundStyle(palette.tapeInk).roundKey()
            }
            .buttonStyle(.plain).floating(in: .circle)
            .accessibilityLabel("關閉").accessibilityIdentifier("player.close")
            #endif
            VStack(alignment: .leading, spacing: 2) {
                Text(CatNo.text(item.no)).font(.numeral(14, relativeTo: .footnote)).tracking(0.8).foregroundStyle(palette.tapeDim)
                Text(item.title).font(.title3.weight(.bold)).lineLimit(2)
                HStack(spacing: 0) {
                    Text(item.source)
                    if let chapterWords = chapterWords(item) { Text(" · " + chapterWords).fixedSize() } // 位置不夠時切來源名稱，章次要完整
                }
                .font(.footnote).foregroundStyle(palette.tapeDim).lineLimit(1).accessibilityElement(children: .combine)
                if let words = saving(item) { Text(words).font(.footnote).foregroundStyle(palette.tapeDim).lineLimit(2).accessibilityIdentifier("player.saving") }
            }
            .column()
            Spacer(minLength: 12)
            Menu {
                Button("看全文", systemImage: "doc.text") { playback.fullText = item.id; dismiss() }
                if !item.pinned { Button("存到\(Device.name)", systemImage: "arrow.down.to.line") { store.setPinned(item.id, true) } }
                AudioChoices(item: item)
            } label: {
                Image(systemName: "ellipsis").font(.title3).foregroundStyle(palette.tapeInk).roundKey()
            }
            #if os(visionOS)
            .buttonStyle(.plain)
            #endif
            .floating(touch: true, in: .circle)
            .accessibilityLabel("更多")
        }
    }

    private func saving(_ item: LibraryItem) -> String? {
        if let done = store.downloads[item.id] { return "正在存音檔 \(Int(done * 100))%" }
        return store.downloadFailures[item.id]
    }

    // 沒有聲音的章不列，所以總數看書，不看有幾章有聲音
    private func chapterWords(_ item: LibraryItem) -> String? {
        guard item.chapters > 1, let c = playback.chapter(at: playback.shown) else { return nil }
        return "第 \(c.id + 1)／\(item.chapters) 章"
    }

    private var extras: some View {
        let rate = Menu { RatePicker().pickerStyle(.inline) } label: {
            Text(Playback.rateWords(playback.rate)).font(.numeral(20, relativeTo: .title3)).frame(maxWidth: .infinity, minHeight: Device.keySide)
        }.accessibilityLabel("速度").accessibilityValue("\(playback.rate.formatted()) 倍")
        let sleep = Menu { SleepChoices() } label: {
            HStack(spacing: 4) {
                Image(systemName: playback.sleep == nil ? "moon" : "moon.fill")
                if let w = playback.sleepWords(at: max(now, .now)) { Text(w).font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(wide ? 0.6 : 1) }
            }.frame(maxWidth: .infinity, minHeight: Device.keySide)
        }.accessibilityLabel("睡眠定時").accessibilityValue(playback.sleepWords(at: max(now, .now)) ?? "關")
        #if !os(visionOS)
        // 系統的按鍵圖示會撐滿整格，所以圖示自己放，透明的系統按鍵蓋在上面接手指
        let route = Image(systemName: "airplay.audio").accessibilityHidden(true)
            .frame(maxWidth: .infinity, minHeight: Device.keySide)
            .overlay { RoutePicker().accessibilityLabel("輸出裝置") }
        #else
        let route = EmptyView() // 聲音從哪裡出來由系統管
        #endif
        let list = Button { showsChapters = true } label: {
            Image(systemName: "list.bullet").frame(maxWidth: .infinity, minHeight: Device.keySide)
        }.accessibilityLabel("章節")
        return Group {
            if size.isAccessibilitySize, !wide {
                Grid(verticalSpacing: 0) { GridRow { rate; sleep }; GridRow { route; list } }
            } else {
                HStack { rate; sleep; route; list }
                    #if os(visionOS)
                    .frame(maxWidth: 480)
                    #endif
            }
        }
        .font(.title3).foregroundStyle(palette.tapeInk)
    }
}

// 依序是標題、句子、時間、按鍵。句子佔左半；右半按鍵靠底，剩下的高度給標題，不夠就少一行
private struct SideBySide: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { proposal.replacingUnspecifiedDimensions() }
    func placeSubviews(in area: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let half = area.width / 2
        var y = area.maxY
        for v in [subviews[3], subviews[2]] {
            y -= v.sizeThatFits(.init(width: half, height: nil)).height
            v.place(at: CGPoint(x: area.midX, y: y), proposal: .init(width: half, height: nil))
        }
        subviews[0].place(at: CGPoint(x: area.midX, y: area.minY), proposal: .init(width: half, height: max(0, y - area.minY)))
        subviews[1].place(at: CGPoint(x: area.minX + half / 2, y: area.midY), anchor: .center, proposal: .init(width: half, height: area.height))
    }
}

// 句子跟著聲音走；自己滑開就停住，按一下回來
private struct Sentences: View {
    @Environment(Playback.self) private var playback
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var calm
    @Environment(\.dynamicTypeSize) private var size
    @State private var follows = true
    #if os(visionOS)
    private static let gap = 0.0 // 留白併進每一句，看著亮起來的一塊才夠大
    #else
    private static let gap = 18.0
    #endif
    @State private var height = 0.0

    var body: some View {
        let cues = playback.cues, current = playback.cue(at: playback.shown)?.id
        // 章頭還沒開始唸時，正在唸的那句不在這一章裡，先標第一句，不然看不出停在哪裡
        let now = cues.contains { $0.id == current } ? current : cues.first?.id
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Self.gap) {
                    ForEach(cues) { cue in
                        Button { playback.seek(cue.start); follows = true } label: {
                            Text(cue.text)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(cue.id == now ? .white : palette.tapeDim.opacity(0.9))
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 14)
                                .overlay(alignment: .leading) { if cue.id == now { Rectangle().fill(Palette.red).frame(width: 5) } }
                                #if os(visionOS)
                                .padding(.vertical, 9).contentShape(.rect).contentShape(.hoverEffect, .rect(cornerRadius: 12))
                                #endif
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("從這句開始")
                        .accessibilityAddTraits(cue.id == now ? .isSelected : [])
                        .id(cue.id)
                    }
                }
                .column()
                .padding(.horizontal, 24)
            }
            .scrollIndicators(.hidden)
            .contentMargins(.vertical, height * 0.4, for: .scrollContent) // 一章的頭尾兩句也要能停在中間
            .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
            .onChange(of: height) { if follows { Task { proxy.scrollTo(now, anchor: .center) } } }
            .onScrollPhaseChange { _, phase in if phase == .interacting { follows = false } }
            .onChange(of: now) { _, id in if follows || playback.scrub != nil { move(proxy, id) } }
            .onChange(of: follows) { _, on in if on { move(proxy, now) } }
            .onAppear { proxy.scrollTo(now, anchor: .center) }
        }
        .mask { LinearGradient(stops: [.init(color: .clear, location: 0.05), .init(color: .black, location: 0.22), .init(color: .black, location: 0.88), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
        .overlay(alignment: .bottom) {
            if !follows {
                Button(size.isAccessibilitySize ? "回去" : "回到正在唸的地方", systemImage: "arrow.uturn.backward") { follows = true }
                    .accessibilityLabel("回到正在唸的地方")
                    .font(.subheadline.weight(.semibold)).softKey().padding(.bottom, 8)
            }
        }
    }

    private func move(_ proxy: ScrollViewProxy, _ id: Int?) {
        if calm || playback.scrub != nil { proxy.scrollTo(id, anchor: .center) }
        else { withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(id, anchor: .center) } }
    }
}

// 沒有字幕：章名與一對大捲盤
private struct BigReels: View {
    @Environment(Playback.self) private var playback
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(spacing: 24) {
            HStack(spacing: 28) {
                TurningReel(fill: playback.fraction, size: 120)
                TurningReel(fill: 1 - playback.fraction, size: 120)
            }
            if let c = playback.chapter(at: playback.shown) {
                Text(c.title).font(.title2.weight(.bold)).multilineTextAlignment(.center).lineLimit(2).padding(.horizontal, 24)
            }
        }
    }
}

private struct TurningReel: View {
    let fill: Double, size: CGFloat
    @Environment(Playback.self) private var playback
    @Environment(\.accessibilityReduceMotion) private var calm
    var body: some View {
        TimelineView(.animation(paused: calm || !playback.isPlaying)) { t in
            Reel(fill: fill, size: size).rotationEffect(.degrees(calm ? 0 : t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) * 60))
        }
    }
}

private struct TimeBar: View {
    @Environment(Playback.self) private var playback
    @Environment(LibraryStore.self) private var store
    @State private var waiting = false // 準備超過半秒才說，一下就好的不閃字
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(spacing: 2) {
            if let e = playback.problem {
                Label { Text(Playback.words(e, store.status.link) + "。按播放再試一次") } icon: { StateMark(kind: .error) }
                    .font(.footnote.weight(.semibold)).foregroundStyle(palette.tapeInk).multilineTextAlignment(.center).padding(.bottom, 6)
                    .accessibilityElement(children: .combine)
            } else if let p = playback.returnPoint {
                Button("回到剛才的位置 \(Playback.clock(p))", systemImage: "arrow.uturn.backward") { playback.goBack() }
                    .font(.footnote.weight(.semibold)).softKey().padding(.bottom, 6)
            }
            HStack(spacing: 10) {
                Reel(fill: playback.fraction, size: 26)
                Slider(value: Binding { playback.shown } set: { playback.moveScrub($0) }, in: 0 ... max(playback.duration, 1)) { Text("時間") }
                    onEditingChanged: { $0 ? playback.beginScrub() : playback.endScrub() }
                    .tint(palette.tapeInk)
                    .accessibilityValue("\(Playback.spokenClock(playback.shown))，全長 \(Playback.spokenClock(playback.duration))")
                    .accessibilityAdjustableAction { playback.skip($0 == .increment ? 15 : -15) }
                Reel(fill: 1 - playback.fraction, size: 26)
            }
            HStack {
                Text(Playback.clock(playback.shown)).accessibilityHidden(true)
                Spacer()
                if playback.phase == .interrupted { Text("被打斷了").font(.footnote) }
                else if waiting { Text("準備中").font(.footnote) }
                Spacer()
                Text("−" + Playback.clock(playback.duration - playback.shown)).accessibilityHidden(true)
            }
            .font(.numeral(15, relativeTo: .footnote, bold: false)).foregroundStyle(palette.tapeDim)
            .task(id: playback.phase == .preparing) {
                waiting = false
                guard playback.phase == .preparing else { return }
                try? await Task.sleep(for: .milliseconds(500))
                waiting = !Task.isCancelled
            }
        }
    }
}

// 按一下跳秒，按住跳章
private struct Transport: View {
    @Environment(Playback.self) private var playback
    @State private var taps = 0
    @State private var held = false
    var body: some View {
        HStack(spacing: 36) {
            skip("倒轉 15 秒", "gobackward.15", -15, chapter: -1, "上一章")
            PlayPause(side: 76)
                .font(.system(size: 34, weight: .bold)).foregroundStyle(.white)
                .frame(width: 76, height: 76).background(Palette.redKey, in: .circle).contentShape(.circle)
                .buttonStyle(.plain).accessibilityIdentifier("player.play")
            skip("快轉 30 秒", "goforward.30", 30, chapter: 1, "下一章")
        }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
    }

    private func skip(_ name: String, _ icon: String, _ d: Double, chapter: Int, _ chapterName: String) -> some View {
        Button {
            if held { held = false; return }
            taps += 1
            playback.skip(d)
        } label: { Image(systemName: icon).font(.system(size: 30)).frame(width: 60, height: 60).contentShape(.rect) }
            // 按住跳章後滑開才放手，按鍵不會收到「按一下」，所以每次重新按下就先清掉。
            // 不可以另外加拖動手勢來看手指，會擋住往下拉收起畫面
            .buttonStyle(PressStart { held = false })
            .simultaneousGesture(LongPressGesture(minimumDuration: 0.5).onEnded { _ in held = true; taps += 1; playback.step(chapter: chapter) })
            .accessibilityLabel(name).accessibilityIdentifier("player.skip\(Int(d))")
            .accessibilityAction(named: chapterName) { playback.step(chapter: chapter) }
    }
}

private struct PressStart: ButtonStyle {
    let began: () -> Void
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.5 : 1)
            #if os(visionOS)
            .contentShape(.hoverEffect, .circle).hoverEffect() // 自己畫的按鍵不會自動亮
            #endif
            .onChange(of: configuration.isPressed) { if $1 { began() } }
    }
}

#if !os(visionOS)
private struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = .clear; v.activeTintColor = .clear
        return v
    }
    func updateUIView(_: AVRoutePickerView, context: Context) {}
}
#endif

private struct ChapterList: View {
    @Environment(Playback.self) private var playback
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List(playback.chapters) { c in
                Button { playback.seek(c.start); dismiss() } label: {
                    HStack(spacing: 12) {
                        Text("\(c.id + 1)").font(.numeral(17)).foregroundStyle(palette.tapeBlue).frame(minWidth: 24, alignment: .trailing)
                        Text(c.title).foregroundStyle(.white)
                        Spacer(minLength: 0)
                        if c.id == playback.chapter(at: playback.elapsed)?.id { StateMark(kind: state).foregroundStyle(palette.tapeInk) }
                        Text(Playback.clock(c.start)).font(.numeral(15, bold: false)).foregroundStyle(palette.tapeDim)
                    }
                }
                .listRowBackground(palette.tape).listRowSeparatorTint(palette.tapeLine.opacity(0.45))
            }
            .listStyle(.plain)
            .tapeBackground()
            .navigationTitle("章節").toolbarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成", systemImage: "checkmark") { dismiss() } } }
        }
        .panelTint(palette.tapeInk)
        .presentationDetents([.medium, .large])
    }
    private var state: StateMarkKind {
        switch playback.phase {
        case .playing: .playing
        case .preparing: .preparing
        case .failed: .error
        default: .paused
        }
    }
}

// 音檔：存、取消、再試、移除。一次只出現用得到的
struct AudioChoices: View {
    let item: LibraryItem
    @Environment(LibraryStore.self) private var store
    var body: some View {
        if store.downloads[item.id] != nil {
            Button("取消下載", systemImage: "xmark") { store.cancelDownload(item.id) }
        } else if item.audio == .complete {
            Button("移除音檔", systemImage: "trash", role: .destructive) { store.removeAudio(item.id) }
        } else if store.downloadFailures[item.id] != nil {
            Button("再存一次音檔", systemImage: "arrow.clockwise") { store.startDownload(item.id) }
        } else if item.pinned {
            Button("存音檔到\(Device.name)", systemImage: "arrow.down.to.line") { store.startDownload(item.id) }
        }
    }
}

// MARK: 清單上的播放鍵

struct RowPlay: View {
    let item: LibraryItem
    @Environment(Playback.self) private var playback
    @Environment(LibraryStore.self) private var store
    @Environment(\.palette) private var palette
    var body: some View {
        if let done = store.downloads[item.id] {
            Button { store.cancelDownload(item.id) } label: {
                // iPhone 的圓形 ProgressView 只會轉圈，看不出進度；Gauge 才是系統的進度環
                Gauge(value: done) {} currentValueLabel: { Image(systemName: "stop.fill") }
                    .gaugeStyle(.accessoryCircularCapacity).scaleEffect(0.48)
                    .frame(width: Device.keySide, height: Device.keySide).contentShape(.rect)
            }
            .buttonStyle(.borderless).buttonBorderShape(.circle)
            .tint(palette.tapeInk)
            .accessibilityLabel("正在存 \(item.title) 的音檔，按一下取消").accessibilityValue("\(Int(done * 100))%")
            .accessibilityIdentifier("row.download")
        } else if item.audioDuration != nil {
            let mine = playback.isCurrent(item.id)
            Button { mine ? playback.toggle() : playback.play(item) } label: {
                Image(systemName: mine && playback.isPlaying ? "pause.fill" : "play.fill")
                    .contentTransition(.symbolEffect(.replace)).frame(width: Device.keySide, height: Device.keySide).contentShape(.rect)
            }
            .accessibilityLabel(mine && playback.isPlaying ? "暫停 \(item.title)" : "播放 \(item.title)")
            .buttonStyle(.borderless).buttonBorderShape(.circle)
            .tint(palette.tapeInk)
            .accessibilityIdentifier("row.play")
        }
    }
}

#if !os(visionOS)
// 系統往下拉收起的手勢，開頭手指跳太大一格時會整個放掉，畫面不動（iOS 26.3 實測）。
// 放手時畫面還在原位就自己收起；系統有接手就不管。時間軸與句子清單自己要滑，不加
private struct PullDown: UIGestureRecognizerRepresentable {
    let close: () -> Void
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var start = 0.0
        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }
    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.cancelsTouchesInView = false
        pan.delegate = context.coordinator
        return pan
    }
    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        guard let view = pan.view else { return }
        let top = view.convert(CGPoint.zero, to: nil).y
        if pan.state == .began { context.coordinator.start = top }
        let move = pan.translation(in: nil)
        if pan.state == .ended, abs(top - context.coordinator.start) < 1, move.y > 100, move.y > 2 * abs(move.x), pan.velocity(in: nil).y >= 0 { close() }
    }
}
#endif

private extension View {
    // 眼鏡的視窗很寬，內容收在中間一欄。手機照原樣
    @ViewBuilder func column() -> some View {
        #if os(visionOS)
        frame(maxWidth: 820, alignment: .leading).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }
    // 圓形按鍵的圖示：可點範圍與注視時亮的範圍都是這個圓
    func roundKey() -> some View {
        frame(width: Device.keySide, height: Device.keySide).contentShape(.circle).contentShape(.hoverEffect, .circle)
    }
    @ViewBuilder func keyShape() -> some View {
        #if os(visionOS)
        labelStyle(KeyLabel())
        #else
        self
        #endif
    }
    @ViewBuilder func pullsDown(_ close: @escaping () -> Void) -> some View {
        #if os(visionOS)
        self
        #else
        gesture(PullDown(close: close))
        #endif
    }
}

#if os(visionOS)
private struct KeyLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.icon.roundKey() }
}
#endif

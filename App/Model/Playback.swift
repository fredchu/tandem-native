import Accessibility
import Foundation
import Observation
import TandemKit
import UIKit

// 有時限的按鈕：旁白開著時不自己收，出現時講一聲
@MainActor enum Spoken {
    static func isOn() -> Bool {
        #if DEBUG
        if CommandLine.arguments.contains("-voiceOver") { return true } // 測試用，假裝旁白開著
        #endif
        return UIAccessibility.isVoiceOverRunning
    }
    static func say(_ words: String) {
        var words = AttributedString(words)
        words.accessibilitySpeechAnnouncementPriority = .high // 剛點完時旁白還在唸別的，不標重要會被蓋掉
        AccessibilityNotification.Announcement(words).post()
    }
    // 等這麼久；旁白還開著就繼續等
    static func linger(_ time: Duration, while on: @MainActor () -> Bool = isOn) async throws {
        repeat { try await Task.sleep(for: time) } while on()
    }
}

// 聲音畫面看的狀態。真正在播的是資料層的 PlaybackController，這裡只多管畫面自己的事：
// 拉時間的預覽、回到剛才的位置、看全文要開哪一篇
@MainActor @Observable
final class Playback {
    typealias Cue = PlaybackController.Cue
    typealias Chapter = PlaybackController.Chapter
    typealias Phase = PlaybackController.Phase
    typealias Sleep = PlaybackController.Sleep
    enum Origin: String, Identifiable { case mini, reader; var id: Self { self } }

    static let rates = PlaybackController.rates
    static let sleepMinutes = PlaybackController.sleepMinutes

    private let engine: PlaybackController

    // 畫面：看全文要開哪一篇、目前開著哪一篇。「正在聽」開著沒有不放這裡，原因見 RootView
    var fullText: String?
    var reading: String?

    // 拉時間：拖的時候只預覽，放開才跳；跳完幾秒內可以回到原處
    private(set) var scrub: Double?
    private(set) var returnPoint: Double?
    private var from = 0.0
    @ObservationIgnored private var forgetting: Task<Void, Never>?
    @ObservationIgnored var voiceOver: @MainActor () -> Bool = Spoken.isOn
    @ObservationIgnored var say: @MainActor (String) -> Void = Spoken.say
    @ObservationIgnored var offerLasts = Duration.seconds(6)

    #if DEBUG
    var staged: Phase? // 測試外觀用，按播放就清掉
    var stagedConflict: RemotePosition?
    #endif

    init(_ engine: PlaybackController) { self.engine = engine }

    var itemID: String? { engine.itemID }
    var phase: Phase {
        #if DEBUG
        if let staged { return staged }
        #endif
        return engine.phase
    }
    var conflict: RemotePosition? {
        #if DEBUG
        if let stagedConflict { return stagedConflict }
        #endif
        return engine.conflict
    }
    var isPlaying: Bool { phase == .playing || phase == .preparing }
    var problem: ReaderError? { if case let .failed(e) = phase { e } else { nil } }
    var elapsed: Double { engine.elapsed }
    var duration: Double { engine.duration }
    var chapters: [Chapter] { engine.chapters }
    var cues: [Cue] { // 拉到別章時，預覽那一章的句子
        guard let scrub, let c = chapter(at: scrub)?.id, c != engine.chapterIndex else { return engine.cues }
        return engine.cues(in: c)
    }
    var rate: Double { get { engine.rate } set { engine.rate = newValue } }
    var sleep: Sleep? { get { engine.sleep } set { engine.sleep = newValue } }
    var shown: Double { scrub ?? elapsed }
    var fraction: Double { duration > 0 ? shown / duration : 0 }

    func isCurrent(_ id: String) -> Bool { engine.isCurrent(id) }
    func cue(at t: Double) -> Cue? { engine.cue(at: t) }
    func chapter(at t: Double) -> Chapter? { engine.chapter(at: t) }

    func play(_ item: LibraryItem) {
        if !isCurrent(item.id) { scrub = nil; returnPoint = nil }
        unstage()
        engine.play(item.id)
    }
    func play(_ item: LibraryItem, at seconds: Double) {
        scrub = nil; returnPoint = nil
        unstage()
        engine.play(item.id, at: seconds)
    }
    func toggle() {
        unstage()
        engine.toggle()
    }
    func stop() { scrub = nil; returnPoint = nil; engine.stop() }
    func seek(_ t: Double) { returnPoint = nil; engine.seek(t) }
    func skip(_ d: Double) { returnPoint = nil; engine.skip(d) }
    func step(chapter d: Int) { returnPoint = nil; engine.step(chapter: d) }
    func resolve(_ choice: ConflictChoice) {
        #if DEBUG
        stagedConflict = nil
        #endif
        engine.resolve(choice)
    }
    private func unstage() {
        #if DEBUG
        staged = nil
        #endif
    }

    func beginScrub() { from = elapsed; scrub = elapsed; returnPoint = nil }
    func moveScrub(_ t: Double) { if scrub != nil { scrub = t } else { seek(t) } } // 旁白調整時沒有「開始拖」
    func endScrub() {
        guard let t = scrub else { return }
        engine.seek(t)
        scrub = nil
        returnPoint = abs(t - from) > 1 ? from : nil
        if let p = returnPoint, voiceOver() { say("可以回到剛才的位置，\(Self.spokenClock(p))") }
        // 只放六秒。畫面收起來也照算，之後再打開才不會又冒出來
        forgetting?.cancel()
        forgetting = Task { [weak self, voiceOver, offerLasts] in
            try? await Spoken.linger(offerLasts, while: voiceOver)
            if !Task.isCancelled { self?.returnPoint = nil }
        }
    }
    func goBack() { if let p = returnPoint { seek(p) } }

    var sleepWords: String? { sleepWords(at: .now) }
    func sleepWords(at now: Date) -> String? {
        switch sleep {
        case nil: nil
        case .chapterEnd: "這章唸完"
        case let .at(d): "\(max(1, Int((d.timeIntervalSince(now) / 60).rounded(.up)))) 分"
        }
    }

    static func words(_ e: ReaderError, _ link: SyncStatus.Link) -> String {
        switch e {
        case .missing: "這一篇沒有聲音"
        case .stuck: "打不開"
        case .unreadable: "音檔壞了，放不出來"
        case .noSpace: "\(Device.name)沒有空間了，聲音放不出來"
        case .notOnDevice:
            switch link {
            case .offline: "沒有網路，聲音也沒存在\(Device.name)裡"
            case .unauthorized: SyncStatus.refused
            default: "現在抓不到聲音"
            }
        }
    }
    // 迷你播放器只有一行，講最短的
    static func brief(_ e: ReaderError, _ link: SyncStatus.Link) -> String {
        switch (e, link) {
        case (.missing, _): "這一篇沒有聲音"
        case (.stuck, _): "打不開"
        case (.unreadable, _): "音檔壞了"
        case (.noSpace, _): "\(Device.name)沒有空間了"
        case (.notOnDevice, .offline): "沒網路，聲音沒存"
        case (.notOnDevice, .unauthorized): "伺服器不認得\(Device.this("支"))"
        case (.notOnDevice, _): "現在抓不到聲音"
        }
    }
    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func spokenClock(_ s: Double) -> String {
        Duration.seconds(Int(s)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(Locale(identifier: "zh_TW")))
    }
    // 閱讀頁底下那顆聲音鍵：沒在播時按下去才會開始，不可以說「正在聽」
    static func soundWords(current: Bool, playing: Bool) -> String { current ? playing ? "正在聽" : "正在聽，已暫停" : "開始聽" }
    static func rateWords(_ r: Double) -> String { r.formatted(.number.precision(.fractionLength(0 ... 2))) + "×" }
}

import Foundation
import Observation
import TandemKit

// 聲音畫面看的狀態。第一階段只有示範資料會打開它；第二階段換成資料層的播放控制器
@MainActor @Observable
final class Playback {
    enum Phase { case idle, playing, paused }
    struct Cue: Identifiable, Equatable { let id: Int, start: Double, end: Double, text: String }
    struct Chapter: Identifiable, Equatable { let id: Int, title: String, start: Double }
    enum Sleep: Equatable { case at(Date), chapterEnd }
    enum Origin: String, Identifiable { case mini, reader; var id: Self { self } }

    static let rates = [0.75, 1, 1.25, 1.5, 1.75, 2]
    static let sleepMinutes = [15, 30, 45, 60]

    let enabled: Bool // 沒有聲音引擎時，畫面上不放任何播放鍵
    private(set) var itemID: String?
    private(set) var phase = Phase.idle
    private(set) var elapsed = 0.0
    private(set) var duration = 0.0
    private(set) var chapters: [Chapter] = []
    private(set) var cues: [Cue] = []
    private(set) var downloads: [String: Double] = [:]
    var rate = 1.0
    var sleep: Sleep?

    // 畫面：看全文要開哪一篇、目前開著哪一篇。「正在聽」開著沒有不放這裡，原因見 RootView
    var fullText: String?
    var reading: String?

    // 拉時間：拖的時候只預覽，放開才跳；跳完幾秒內可以回到原處
    private(set) var scrub: Double?
    private(set) var returnPoint: Double?
    private var from = 0.0

    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private let load: (LibraryItem) -> (cues: [Cue], chapters: [Chapter])

    init(enabled: Bool = false, load: @escaping (LibraryItem) -> (cues: [Cue], chapters: [Chapter]) = { _ in ([], []) }) {
        self.enabled = enabled
        self.load = load
    }

    var isPlaying: Bool { phase == .playing }
    var shown: Double { scrub ?? elapsed }
    var fraction: Double { duration > 0 ? shown / duration : 0 }
    func isCurrent(_ id: String) -> Bool { itemID == id }

    func cue(at t: Double) -> Cue? { cues.last { $0.start <= t } ?? cues.first }
    func chapter(at t: Double) -> Chapter? { chapters.last { $0.start <= t } ?? chapters.first }

    func play(_ item: LibraryItem) {
        if itemID != item.id {
            itemID = item.id
            duration = item.audioDuration ?? 0
            elapsed = duration * (item.progress ?? 0)
            (cues, chapters) = load(item)
            scrub = nil; returnPoint = nil; sleep = nil
        }
        phase = .playing
        run()
    }
    func toggle() {
        guard itemID != nil else { return }
        phase = isPlaying ? .paused : .playing
        run()
    }
    func stop() {
        ticker?.cancel()
        itemID = nil; phase = .idle; sleep = nil
    }
    func seek(_ t: Double) { elapsed = min(max(t, 0), duration); returnPoint = nil }
    func skip(_ d: Double) { seek(elapsed + d) }
    func step(chapter d: Int) {
        guard let now = chapter(at: elapsed), let next = chapters.first(where: { $0.id == now.id + d }) else { return }
        seek(next.start)
    }

    func beginScrub() { from = elapsed; scrub = elapsed; returnPoint = nil }
    func moveScrub(_ t: Double) { if scrub != nil { scrub = t } else { seek(t) } } // 旁白調整時沒有「開始拖」
    func endScrub() {
        guard let t = scrub else { return }
        scrub = nil
        elapsed = min(max(t, 0), duration)
        returnPoint = abs(t - from) > 1 ? from : nil
    }
    func goBack() { if let p = returnPoint { seek(p) } }
    func forgetReturn() { returnPoint = nil }

    func cancelDownload(_ id: String) { downloads[id] = nil }
    func startDownload(_ id: String) { if downloads[id] == nil { downloads[id] = 0.4 } }

    var sleepWords: String? { sleepWords(at: .now) }
    func sleepWords(at now: Date) -> String? {
        switch sleep {
        case nil: nil
        case .chapterEnd: "這章唸完"
        case let .at(d): "\(max(1, Int((d.timeIntervalSince(now) / 60).rounded(.up)))) 分"
        }
    }

    // 假的時間前進，每秒四次，不出聲
    private func run() {
        ticker?.cancel()
        guard isPlaying else { return }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                tick(0.25)
            }
        }
    }
    func tick(_ s: Double, now: Date = .now) {
        let before = chapter(at: elapsed)?.id
        elapsed = min(elapsed + s * rate, duration)
        let over = switch sleep {
        case .at(let d): now >= d
        case .chapterEnd: chapter(at: elapsed)?.id != before
        case nil: false
        }
        if over { sleep = nil }
        if over || elapsed >= duration { phase = .paused; ticker?.cancel() }
    }

    static func clock(_ s: Double) -> String {
        let t = max(0, Int(s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func spokenClock(_ s: Double) -> String {
        Duration.seconds(Int(s)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(Locale(identifier: "zh_TW")))
    }
    static func rateWords(_ r: Double) -> String { r.formatted(.number.precision(.fractionLength(0 ... 2))) + "×" }
}

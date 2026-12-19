import Foundation
import Observation

/// 整個 App 只有一個，從 `LibraryStore.playback` 拿。畫面只讀狀態、叫動作，不自己算時間。
/// 拉時間的預覽與「回到剛才的位置」由畫面保管，放手才叫一次 `seek`。
@MainActor @Observable
public final class PlaybackController {
  public enum Phase: Equatable, Sendable {
    case idle  // 沒有載入任何一項
    case preparing  // 按了播放，還沒出聲：開檔、等網路、跳轉中
    case playing, paused
    case interrupted  // 電話之類的打斷；系統說可以就自己接著播
    case failed(ReaderError)  // notOnDevice＝沒網路又沒存；missing＝沒有聲音；unreadable＝音檔壞了
  }
  public struct Cue: Identifiable, Equatable, Sendable {
    public var id: Int  // 全篇第幾句，換章不重新編
    public var chapter: Int
    public var start: Double, end: Double
    public var text: String
    public init(id: Int, chapter: Int = 0, start: Double, end: Double, text: String) {
      self.id = id; self.chapter = chapter; self.start = start; self.end = end; self.text = text
    }
  }
  public struct Chapter: Identifiable, Equatable, Sendable {
    public var id: Int  // 書裡的第幾章，從 0 起。沒有聲音的章不列，所以可能跳號
    public var title: String
    public var start: Double
    public init(id: Int, title: String, start: Double) { self.id = id; self.title = title; self.start = start }
  }
  public enum Sleep: Equatable, Sendable { case at(Date), chapterEnd }
  public static let rates = [0.75, 1, 1.25, 1.5, 1.75, 2]
  public static let sleepMinutes = [15, 30, 45, 60]

  public private(set) var itemID: String?
  public private(set) var phase = Phase.idle
  public private(set) var elapsed = 0.0  // 播放中每秒約更新四次；跳轉時馬上變成目標秒數
  public private(set) var duration = 0.0
  public private(set) var chapters: [Chapter] = []
  public private(set) var chapterIndex: Int?  // 正在唸的那一章，對應 Chapter.id
  public private(set) var conflict: RemotePosition?  // 另一台聽得比較新，等使用者決定
  public var rate = 1.0 { didSet { if rate != oldValue { player.rate = rate } } }
  public var sleep: Sleep?

  /// 使用者要它播著。準備中也算，播放鍵這時要顯示暫停。
  public var isPlaying: Bool { phase == .playing || phase == .preparing }
  public func isCurrent(_ id: String) -> Bool { itemID == id }
  /// 正在唸的那一章的句子。沒有字幕就是空的。
  public var cues: [Cue] { chapterIndex.map(cues(in:)) ?? [] }
  public func cues(in chapter: Int) -> [Cue] { lines.filter { $0.chapter == chapter } }
  /// 某一秒在唸哪一句、哪一章。拉時間預覽時可以跨章。
  public func cue(at t: Double) -> Cue? { lines.last { $0.start <= t } ?? lines.first }
  public func chapter(at t: Double) -> Chapter? { chapters.last { $0.start <= t } ?? chapters.first }

  /// 播這一項，從上次的地方接著。已經載著它就繼續播。
  public func play(_ id: String) { play(id, at: nil) }
  /// 從指定秒數播，例如「從這段開始唸」。
  public func play(_ id: String, at seconds: Double?) {
    guard let preview else { return }
    if itemID != id {
      guard let item = preview.items.first(where: { $0.id == id }) else { return }
      (lines, chapters) = preview.load(item)
      itemID = id
      duration = item.audioDuration ?? 0
      sleep = nil
      move(to: duration * (item.progress ?? 0))
    }
    if let seconds { move(to: seconds) }
    phase = .playing
    player.play()
  }
  public func toggle() {
    guard let itemID else { return }
    if isPlaying { player.pause(); phase = .paused } else { play(itemID) }
  }
  public func stop() {
    player.pause()
    itemID = nil; phase = .idle; sleep = nil; lines = []; chapters = []; chapterIndex = nil
    elapsed = 0; duration = 0
  }
  public func seek(_ seconds: Double) { if itemID != nil { move(to: seconds) } }
  public func skip(_ seconds: Double) { seek(elapsed + seconds) }
  /// 前後幾章。沒有聲音的章會跳過。
  public func step(chapter d: Int) {
    guard let i = chapters.firstIndex(where: { $0.id == chapterIndex }), chapters.indices.contains(i + d)
    else { return }
    seek(chapters[i + d].start)
  }
  public func resolve(_ choice: ConflictChoice) {}

  // ---------- 內部 ----------
  typealias Preview = (items: [LibraryItem], load: (LibraryItem) -> (cues: [Cue], chapters: [Chapter]))
  @ObservationIgnored private var preview: Preview?
  @ObservationIgnored private let player = SilentPlayer()
  private var lines: [Cue] = []

  init(preview: Preview? = nil) {
    self.preview = preview
    player.tick = { [weak self] in self?.advance($0) }
  }
  private func move(to seconds: Double) {
    elapsed = min(max(seconds, 0), duration)
    let now = chapter(at: elapsed)?.id
    if now != chapterIndex { chapterIndex = now }
  }
  private func advance(_ seconds: Double) {
    let before = chapterIndex
    move(to: elapsed + seconds)
    let over = switch sleep {
    case .at(let date): date <= .now
    case .chapterEnd: chapterIndex != before
    case nil: false
    }
    if over { sleep = nil }
    if over || elapsed >= duration { player.pause(); phase = .paused }
  }
}

// 不出聲，只讓時間照速度往前。示範模式和測試用。
@MainActor final class SilentPlayer {
  var rate = 1.0
  var tick: ((Double) -> Void)?
  private var clock: Task<Void, Never>?
  func play() {
    clock?.cancel()
    clock = Task { [weak self] in
      while (try? await Task.sleep(for: .milliseconds(250))) != nil {
        guard let self else { return }
        tick?(0.25 * rate)
      }
    }
  }
  func pause() { clock?.cancel() }
}

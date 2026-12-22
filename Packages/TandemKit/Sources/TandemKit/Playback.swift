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
  public private(set) var cues: [Cue] = []  // 正在唸的那一章的句子。沒有字幕就是空的
  public private(set) var conflict: RemotePosition?  // 另一台聽得比較新，等使用者決定
  public var rate: Double = 1 {
    didSet {
      guard rate != oldValue else { return }
      player.rate = rate
      remember()
      tellSystem()
    }
  }
  public var sleep: Sleep? { didSet { if sleep != oldValue { armSleep() } } }

  /// 使用者要它播著。準備中也算，播放鍵這時要顯示暫停。
  public var isPlaying: Bool { phase == .playing || phase == .preparing }
  public func isCurrent(_ id: String) -> Bool { itemID == id }
  public func cues(in chapter: Int) -> [Cue] { lines.filter { $0.chapter == chapter } }
  /// 某一秒在唸哪一句、哪一章。拉時間預覽時可以跨章。
  public func cue(at t: Double) -> Cue? { lines.last { $0.start <= t } ?? lines.first }
  public func chapter(at t: Double) -> Chapter? { chapters.last { $0.start <= t } ?? chapters.first }

  /// 播這一項，從上次的地方接著。已經載著它就繼續播。失敗過的再叫一次就是重試。
  public func play(_ id: String) { play(id, at: nil) }
  /// 從指定秒數播，例如「從這段開始唸」。
  public func play(_ id: String, at seconds: Double?) {
    guard !away else { return }
    let id = store?.currentID(for: id) ?? id
    if itemID != id { take(id, fromHere: seconds != nil) }
    guard itemID == id else { return }
    if let seconds {
      // 已在播放器裡的文章也可能剛在閱讀畫面看過新版進度。
      seen = max(seen, store?.session(of: id)?.seen ?? 0)
      go(to: seconds)
    }
    if opened, trouble == nil {
      if let s = core.play() { start(s) }
      apply()
    } else {
      _ = core.play()
      load()
    }
    showPhase()
  }
  public func toggle() { toggle(to: !isPlaying) }
  public func stop() {
    guard itemID != nil else { return }
    leave()
    itemID = nil
    phase = .idle
    remember()
    tellSystem()
  }
  public func seek(_ seconds: Double) { if itemID != nil { go(to: seconds) } }
  public func skip(_ seconds: Double) { seek(elapsed + seconds) }
  /// 前後幾章。沒有聲音的章會跳過。
  public func step(chapter d: Int) {
    guard let i = chapters.firstIndex(where: { $0.id == chapterIndex }), chapters.indices.contains(i + d)
    else { return }
    seek(chapters[i + d].start)
  }
  /// 回答 `conflict`。跟閱讀畫面問的是同一件事，答一次兩邊都結案。
  public func resolve(_ choice: ConflictChoice) {
    guard let store, let itemID else { return }
    // 那一章的文字還沒存時，聲音不必等它：聲音先過去，閱讀畫面自己會說明那一章在不在。
    if let session = store.readers[itemID]?.session, choice == .here || !session.lacksRemote { return session.resolve(choice) }
    store.choose(itemID, choice)
    if choice == .there { tellReader(force: true) }
    Task { await store.flush() }
  }

  // ---------- 內部 ----------
  typealias Preview = (items: [LibraryItem], load: (LibraryItem) -> (cues: [Cue], chapters: [Chapter]))
  struct Last: Codable {
    var id: String?
    var rate: Double
  }
  private static let fade = 8.0  // 睡眠定時到點前，用幾秒把聲音收小
  @ObservationIgnored private let preview: Preview?
  @ObservationIgnored weak var store: LibraryStore?
  @ObservationIgnored let player: any SoundPlayer
  @ObservationIgnored private(set) var core = PlaybackCore()
  private var lines: [Cue] = []
  @ObservationIgnored private var sound: Sound?
  @ObservationIgnored private var trouble: ReaderError?
  @ObservationIgnored private var away = false  // 眼鏡的視窗不在眼前
  @ObservationIgnored private var leavingTask: Task<Void, Never>?
  @ObservationIgnored var leavingGrace = Duration.seconds(3)
  @ObservationIgnored private var opened = false // 播放器裡有這一項的音檔
  @ObservationIgnored private(set) var isLocal = false
  @ObservationIgnored private var want: Double?  // 還沒開檔時，使用者指定的秒數
  @ObservationIgnored private var job = 0  // 換一項或重新開檔就加一，舊工作回來時作廢
  @ObservationIgnored private var seen: Int64 = 0  // 聲音停到某一台的位置時，那筆的時間。之後才知道的不算看過
  @ObservationIgnored private var sampledSeconds = 0.0
  @ObservationIgnored private var lastAttempt = Date.distantPast
  @ObservationIgnored private var pushed = Date.distantPast
  @ObservationIgnored private var told: (cue: Int?, playing: Bool) = (nil, false)
  @ObservationIgnored private var sleepEnd: Double?
  @ObservationIgnored private var sleeper: Task<Void, Never>?
  @ObservationIgnored private var watchdog: Task<Void, Never>?
  #if os(iOS) || os(visionOS)
    @ObservationIgnored private lazy var system = SystemControls(self)
  #endif

  init(preview: Preview? = nil, player: (any SoundPlayer)? = nil) {
    self.preview = preview
    self.player = player ?? (preview == nil ? SystemPlayer() : SilentPlayer())
    self.player.heard = { [weak self] in self?.heard($0) }
  }

  // 放下手上這一項。
  private func leave() {
    sample()
    push()
    job += 1
    player.close()
    core = PlaybackCore()
    opened = false
    isLocal = false
    trouble = nil
    want = nil
    sound = nil
    if let itemID { store?.readers[itemID]?.session?.speak(nil, playing: false, force: false) }
    told = (nil, false)
    sleep = nil
    conflict = nil
    (lines, chapters, cues, chapterIndex) = ([], [], [], nil)
    (elapsed, duration) = (0, 0)
    watchdog?.cancel()
    watchdog = nil
  }
  // 換成這一項，先把畫面看得到的填上，還不開檔。
  private func take(_ id: String, fromHere: Bool = false) {
    let item = preview?.items.first { $0.id == id } ?? store?.records[id]?.item
    guard let item else { return }
    leave()
    itemID = id
    duration = item.audioDuration ?? 0
    if let preview {
      (lines, chapters) = preview.load(item)
      move(to: duration * (item.progress ?? 0))
    } else if let row = store?.records[id] {
      if fromHere {
        // 直接跳指定秒數，不沿用上一篇或書目上的時間。
        seen = 0
      } else {
        move(to: resume(row))
      }
      refresh(row)
    }
    remember()
  }
  private func place(_ row: Record) -> Position? {
    let remote = row.entry.progress
    return row.baseAt == nil && (remote?.at ?? 0) > (row.local?.at ?? 0) ? remote : row.local ?? remote
  }
  // 從上次的地方接。接的是伺服器那筆，就記下它的時間。
  private func resume(_ row: Record) -> Double {
    let p = place(row)
    seen = p == row.entry.progress ? p?.at ?? 0 : 0
    return start(of: row.item, p)
  }
  // 從上次的位置換算成秒。讀完的從頭。
  private func start(of item: LibraryItem, _ p: Position?) -> Double {
    guard let p else { return 0 }
    var t = p.sec ?? p.cue.flatMap { i in lines.indices.contains(i) ? lines[i].start : nil } ?? (p.all ?? 0) * duration
    // 書只讀過、沒聽過：百分比是照字數算的，至少要落在同一章。
    if p.sec == nil, p.cue == nil, let i = chapters.firstIndex(where: { $0.id == p.ch }), chapters.count > 1 {
      let end = chapters.indices.contains(i + 1) ? chapters[i + 1].start : duration
      if t < chapters[i].start || t >= end { t = chapters[i].start + (end - chapters[i].start) * min(0.99, p.frac ?? 0) }
    }
    return duration > 0 && t >= duration - 1 ? 0 : max(0, t)
  }

  // 拿到字幕與網址，再開檔。每次等待回來都先看是不是已經換了。
  private func load() {
    guard let id = itemID else { return }
    job += 1
    let mine = job
    trouble = nil
    opened = false
    core.rebuild(at: elapsed)
    if preview != nil {
      (player as? SilentPlayer)?.length = duration
      return open(URL(fileURLWithPath: "/"), at: elapsed)
    }
    guard let store else { return }
    store.update(id) { $0.opened = .now }
    Task {
      do {
        let sound = try await store.sound(id)
        guard mine == job else { return }
        adopt(sound)
        await store.newest(id)
        guard mine == job, let row = store.records[id] else { return }
        let t = want ?? resume(row)
        let file = store.audioFile(id, sound.url)
        guard let url = file ?? store.streamURL(sound.url) else { throw ReaderError.unreadable }
        isLocal = file != nil
        open(url, at: t)
        showPhase()
      } catch {
        guard mine == job else { return }
        fail(error as? ReaderError ?? .unreadable)
      }
    }
  }
  private func adopt(_ new: Sound) {
    sound = new
    (lines, chapters) = (new.lines, new.chapters)
    chapterIndex = nil
    move(to: elapsed)
    if let id = itemID, let row = store?.records[id] {
      if want == nil, !opened { move(to: resume(row)) }
      refresh(row)
    }
  }
  private func open(_ url: URL, at t: Double, keep: PlaybackCore.Seek? = nil) {
    core.rebuild(at: t, keep: keep)
    want = nil
    opened = true
    move(to: keep?.t ?? t)
    sampledSeconds = elapsed
    lastAttempt = .now
    player.rate = rate
    player.volume = 1
    player.open(url)
  }
  // 串流出了問題，或本機檔剛存好：從同一秒換到本機檔。
  private func useLocal() -> Bool {
    guard opened, !isLocal, let itemID, let sound, let file = store?.audioFile(itemID, sound.url) else { return false }
    isLocal = true
    trouble = nil
    job += 1
    open(file, at: elapsed, keep: core.unfinished)
    showPhase()
    return true
  }
  // 本機檔剛被移除，播放器又出錯：不是檔案壞掉，從同一秒改用串流。
  private func useStream() -> Bool {
    guard opened, isLocal, let itemID, let sound, let store, store.audioFile(itemID, sound.url) == nil,
      let url = store.streamURL(sound.url)
    else { return false }
    isLocal = false
    trouble = nil
    job += 1
    open(url, at: elapsed, keep: core.unfinished)
    showPhase()
    return true
  }
  /// 音檔剛存好。正在順順地播就不動它，等停下來或卡住再換。
  func audioSaved(_ id: String) { if id == itemID, phase != .playing { _ = useLocal() } }

  private func heard(_ event: SoundEvent) {
    switch event {
    case .ready:
      guard opened, !core.ready else { return }
      if let length = player.length, length > 0 { duration = length }
      start(core.becameReady())
    case .failed(let reason): if !useLocal(), !useStream() { fail(reason) }
    case .stalled: _ = useLocal()
    case .ended:
      guard opened else { return }
      core.didEnd()
      move(to: duration)
      record(byHand: false)
      push()
      sleep = nil
      showPhase()
    case .control: showPhase()
    case .tick: advance()
    }
  }
  private func fail(_ reason: ReaderError) {
    trouble = reason
    want = elapsed
    opened = false
    player.close()
    showPhase()
  }
  private func lost(_ s: PlaybackCore.Seek) {
    if s.reason == .user {
      record()
      push()
    }
    if useLocal() { return }
    fail(.notOnDevice)
    if !core.desired { trouble = nil }  // 沒在播就不用說，按播放時會再試
    showPhase()
  }
  private func start(_ s: PlaybackCore.Seek) {
    move(to: s.t)
    let mine = job
    Task {
      var finished = await player.seek(s.t)
      if !finished, mine == job, opened, core.seeking == s {
        // 沒有新的跳轉，卻沒跳成：再試一次。還是不行就收掉，下次按播放重新開檔，從這一秒播。
        finished = await player.seek(s.t)
        if !finished, mine == job, opened, core.seeking == s { return lost(s) }
      }
      guard mine == job, case .settled(let done) = core.seekCompleted(s, finished: finished) else { return }
      if done.reason == .user {
        record()
        push()
      } else {
        sampledSeconds = elapsed
      }
      apply()
      showPhase()
    }
  }
  private func apply() {
    guard opened, core.settled else { return }
    guard core.desired else { return player.pause() }
    #if os(iOS) || os(visionOS)
      if preview == nil { system.activate() }
    #endif
    player.play()
  }
  // 使用者指定的秒數。還沒開檔就先記著。
  private func go(to seconds: Double, _ reason: PlaybackCore.Reason = .user) {
    let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
    move(to: t)
    if opened {
      if let s = core.request(t, reason) { start(s) }
    } else {
      want = t
      if reason == .user {
        record()
        push()
      }
    }
    if sleep == .chapterEnd { armSleep() }
    tellSystem()
    if reason == .user { tellReader(force: true) }
  }
  private func move(to seconds: Double) {
    let t = max(0, duration > 0 ? min(seconds, duration) : seconds)
    if t != elapsed { elapsed = t }
    let now = chapter(at: t)?.id
    if now != chapterIndex {
      chapterIndex = now
      cues = now.map(cues(in:)) ?? []
      tellSystem()
    }
    tellReader()
  }
  private func advance() {
    guard opened, core.settled, !core.ended, player.control == .playing else { return }
    move(to: player.position)
    if Date.now.timeIntervalSince(lastAttempt) >= 10 {
      sample()
      push(every: 20)
    }
    guard let left = sleepLeft else { return }
    player.volume = min(1, max(0, left / Self.fade))
    if left <= 0 { toggle(to: false) }
  }

  func toggle(to playing: Bool) {
    guard let itemID else { return }
    if playing { return play(itemID) }
    if sleepLeft.map({ $0 <= 0 }) == true { sleep = nil }
    core.pause()
    player.pause()
    player.volume = sleepLeft.map { min(1, max(0, $0 / Self.fade)) } ?? 1
    if opened { trouble = nil }
    sample()
    push()
    if opened, !isLocal { _ = useLocal() }
    showPhase()
  }
  func interruptionBegan() {
    guard itemID != nil, isPlaying else { return }
    core.interruptionBegan()
    player.pause()
    sample()
    push()
    showPhase()
  }
  func interruptionEnded(shouldResume: Bool) {
    if core.interruptionEnded(shouldResume: shouldResume), let itemID { play(itemID) } else { showPhase() }
  }
  /// 眼鏡用。here：視窗在眼前。leaving：系統說不在使用中，可能一秒就回來，等滿 `leavingGrace` 才算離開。
  /// gone：真的離開了。手機可以在背景播，不叫這個。
  public enum Presence: Sendable { case here, leaving, gone }
  public func setPresence(_ now: Presence) {
    switch now {
    case .here: setAway(false)
    case .gone: setAway(true)
    case .leaving:
      guard !away, leavingTask == nil else { return }  // 已經離開的，要真的回來才解開
      leavingTask = Task { [weak self, leavingGrace] in
        try? await Task.sleep(for: leavingGrace)
        if !Task.isCancelled { self?.setAway(true) }
      }
    }
  }
  // 離開就停在原位，不在的時候誰也不能叫它播，回來也不自動續播。
  private func setAway(_ now: Bool) {
    leavingTask?.cancel()
    leavingTask = nil
    away = now
    // 不看 phase：被打斷、等網路回來的，之後都會自己出聲，也要停
    if now, core.desired || core.interrupted { toggle(to: false) }
  }
  func outputGone() { if itemID != nil { toggle(to: false) } }

  // ---------- 睡眠定時 ----------
  // 還要幾秒（真實時間）停。
  private var sleepLeft: Double? {
    switch sleep {
    case .at(let date): date.timeIntervalSinceNow
    case .chapterEnd: sleepEnd.map { ($0 - elapsed) / rate }
    case nil: nil
    }
  }
  private func armSleep() {
    sleeper?.cancel()
    sleepEnd = nil
    switch sleep {
    case .at(let date):
      // 暫停著也會到點，時間一到就把定時收掉。
      sleeper = Task { [weak self] in
        try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow)))
        guard !Task.isCancelled, let self, sleep == .at(date) else { return }
        if isPlaying { toggle(to: false) }
        sleep = nil
      }
    case .chapterEnd: sleepEnd = chapters.first { $0.start > elapsed }?.start ?? duration
    case nil: player.volume = 1
    }
  }

  // ---------- 進度 ----------
  // 這一項正在播：進度只由播放器寫，閱讀捲動不寫。
  func owns(_ id: String) -> Bool { itemID == id && isPlaying }
  private func sample() {
    guard opened, core.settled, abs(elapsed - sampledSeconds) > 0.5 else { return }
    record(byHand: false)
  }
  // byHand：人拖進度、跳章。聲音自己唸到這裡的，不收掉「復原」。
  private func record(byHand: Bool = true) {
    moveOn()
    store?.soundMoves = !byHand
    defer { store?.soundMoves = false }
    guard let store, let id = itemID else { return }
    let here = store.records[id]?.local, cue = cue(at: elapsed)
    var p = Position(ch: cue?.chapter ?? here?.ch ?? 0, at: Int64(Date().timeIntervalSince1970 * 1000))
    p.cue = cue?.id
    p.sec = elapsed
    if duration > 0 { p.all = min(1, elapsed / duration) }
    if let cue, here?.cue == cue.id { (p.off, p.ctx, p.frac) = (here?.off, here?.ctx, here?.frac) }
    lastAttempt = .now
    if store.read(id, p, observedAt: seen) { sampledSeconds = elapsed }
  }
  /// 手上這一項在伺服器換了新版：改認新的編號，畫面才找得到它。聲音照舊，不打斷。
  func moveOn() {
    guard let store, let old = itemID else { return }
    let id = store.currentID(for: old)
    guard id != old else { return }
    itemID = id
    remember()
    if let row = store.records[id] { refresh(row) }
  }
  private func push(every seconds: Double = 0) {
    guard let store, Date.now.timeIntervalSince(pushed) >= seconds else { return }
    pushed = .now
    Task { await store.flush() }
  }
  // 暫停時讀到別處，或選了另一台的位置：聲音安靜跟過去。
  func follow(_ id: String, _ p: Position) {
    guard id == itemID, let item = store?.records[id]?.item else { return }
    go(to: start(of: item, p), .quiet)
  }
  func refresh(_ row: Record) {
    guard row.entry.id == itemID else { return }
    let next = row.conflict.map { p in
      RemotePosition(
        chapter: p.ch, chapterTitle: sound.flatMap { $0.titles.indices.contains(p.ch) ? $0.titles[p.ch] : nil } ?? "",
        overall: p.all ?? 0, at: Date(timeIntervalSince1970: Double(p.at) / 1000))
    }
    if next != conflict { conflict = next }
  }

  // ---------- 跟讀 ----------
  // 閱讀畫面開著同一項時，告訴它唸到哪一句。句子或播放狀態變了才說。
  func tellReader(force: Bool = false, again: Bool = false) {
    guard let itemID, let session = store?.session(of: itemID), !lines.isEmpty else { return }
    let now = (cue: cue(at: elapsed)?.id, playing: isPlaying)
    guard force || again || now != told else { return }
    told = now
    session.speak(now.cue, playing: now.playing, force: force)
  }
  func place(in id: String) -> Position? {
    guard owns(id), let cue = cue(at: elapsed) else { return nil }
    var p = Position(ch: cue.chapter, at: Int64(Date().timeIntervalSince1970 * 1000))
    (p.cue, p.sec, p.all) = (cue.id, elapsed, duration > 0 ? min(1, elapsed / duration) : nil)
    return p
  }

  // ---------- 重開 App ----------
  private func remember() {
    guard let queue = store?.disk?.queue else { return }
    try? queue.write { try Disk.set($0, "playing", Last(id: itemID, rate: rate)) }
  }
  func restore() {
    guard itemID == nil, let store, let last: Last = try? store.disk?.read("playing") else { return }
    rate = last.rate
    guard let id = last.id.map(store.currentID(for:)), let row = store.records[id], row.visible,
      row.entry.audio != nil
    else { return }
    take(id)
    phase = .paused
    let mine = job
    Task {
      guard let sound = try? await store.sound(id, online: false), mine == job, !opened else { return }
      adopt(sound)
    }
  }

  // ---------- 對外的狀態 ----------
  private func showPhase() {
    guard itemID != nil else { return }
    if player.control == .playing, opened { trouble = nil }
    let next: Phase =
      if let trouble { .failed(trouble) }
      else if core.interrupted { .interrupted }
      else if !core.desired { .paused }
      else if !opened || !core.settled || player.control == .waitingToPlayAtSpecifiedRate { .preparing }
      else { player.control == .playing ? .playing : .paused }
    if next != phase { phase = next }
    tellReader()
    if next != .preparing {
      watchdog?.cancel()
      watchdog = nil
    } else if watchdog == nil {
      // 一直沒聲音就說明。播放器不關，網路回來它自己會接著播。
      watchdog = Task { [weak self, patience = store?.patience ?? .seconds(10)] in
        try? await Task.sleep(for: patience)
        guard !Task.isCancelled, let self else { return }
        watchdog = nil
        if phase == .preparing, !useLocal() {
          trouble = .notOnDevice
          showPhase()
        }
      }
    }
    tellSystem()
  }
  private func tellSystem() {
    #if os(iOS) || os(visionOS)
      guard preview == nil else { return }
      guard let itemID, let item = store?.records[itemID]?.item else { return system.show(nil) }
      guard phase != .idle, opened || core.desired else { return }  // 重開 App 還沒按播放，不去占鎖定畫面
      system.show(
        .init(
          id: itemID, number: item.no, title: item.title, source: item.source,
          chapter: chapter(at: elapsed)?.title ?? item.title, duration: duration, elapsed: elapsed, rate: rate,
          playing: phase == .playing, cover: sound?.cover))
    #endif
  }
}

extension LibraryStore {
  // 字幕、章節、音檔網址。還沒存進手機就先抓這一項。
  func sound(_ id: String, online: Bool = true) async throws(ReaderError) -> Sound {
    guard let env, let row = records[id] else { throw .missing }
    var book = await load(id, root: env.root)
    var trouble: Trouble?
    if book == nil, online, row.visible {
      trouble = await attempt {
        await self.cache(id, first: (row.local ?? row.entry.progress)?.ch ?? 0)
      }
      judgeSingle(trouble)
      if trouble == .content { throw .unreadable }
      book = await load(id, root: env.root)
    }
    guard let book else { throw notSaved(trouble, env.root) }
    let root = env.root
    guard let sound = await Task.detached(operation: { Sound(book, root: root) }).value else { throw .missing }
    return sound
  }
  // 開著這一項的閱讀畫面。聽到一半換版時，開著的可能還是舊版。
  func session(of id: String) -> ReaderSession? {
    readers[id]?.session ?? readers.first { $0.value.session != nil && currentID(for: $0.key) == id }?.value.session
  }
  // 這台沒記過位置時，開播前先問一下伺服器聽到哪，最多等一秒半。記過的就先播，有更新的再問使用者。
  func newest(_ id: String) async {
    askIfNewer(id)
    guard records[id]?.local == nil else {
      Task { await checkRemote(id) }
      return
    }
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      var waiting = true
      func finish() { if waiting { waiting = false; done.resume() } }
      Task { await checkRemote(id); finish() }
      Task { try? await Task.sleep(for: .milliseconds(1500)); finish() }
    }
  }
  func streamURL(_ path: String) -> URL? {
    guard let env, path.hasPrefix("/api/audio/"),
      let url = URL(string: path, relativeTo: env.baseURL)?.absoluteURL, url.host == env.baseURL.host
    else { return nil }
    return url
  }
  // 完整存在手機裡、而且是同一版的音檔。
  func audioFile(_ id: String, _ path: String) -> URL? {
    guard let saved = records[id]?.audio, saved.path == path, let root = env?.root else { return nil }
    let url = root.appendingPathComponent(saved.name)
    return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(saved.bytes) ? url : nil
  }
}

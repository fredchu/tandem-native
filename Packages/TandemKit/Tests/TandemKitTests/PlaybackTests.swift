import AVFoundation
import Foundation
import Testing

@testable import TandemKit

// 時間由測試推進的播放器。
@MainActor final class FakePlayer: SoundPlayer {
  var heard: (SoundEvent) -> Void = { _ in }
  var control = AVPlayer.TimeControlStatus.paused, position = 0.0, length: Double? = 60
  var rate = 1.0, volume = 1.0
  var opens = [URL](), seeks = [Double]()
  var stuck = false  // 一直緩衝，不出聲
  var silent = false  // 開了檔也沒有任何回音
  var refuses = 0  // 接下來幾次跳轉不成功
  func open(_ url: URL) {
    opens.append(url)
    control = .paused
    position = 0
    if !silent { heard(.ready) }
  }
  func seek(_ seconds: Double) async -> Bool {
    seeks.append(seconds)
    if refuses > 0 {
      refuses -= 1
      return false
    }
    position = seconds
    return true
  }
  func play() { control = stuck ? .waitingToPlayAtSpecifiedRate : .playing; heard(.control) }
  func pause() { control = .paused }
  func close() { control = .paused }
  func run(_ seconds: Double) {
    for _ in 0..<Int(seconds * 4) where control == .playing {
      position += 0.25
      heard(.tick)
    }
  }
}

@MainActor @Suite struct PlaybackTests {
  typealias P = PlaybackController
  let server = Server()
  let f = Fixture()
  let fake = FakePlayer()

  func store(_ books: [String: Int] = ["a": 3], voiced: Set<String> = ["a", "b"], progress: String? = nil) async
    -> LibraryStore
  {
    await server.set(books: books)
    await server.set(voiced: voiced)
    if let progress { await server.set(progress: ["/api/progress/a": progress]) }
    let s = f.store(player: fake)
    s.fetch = { [server] in try await server.get($0) }
    await s.refresh()
    await s.settle()
    return s
  }
  func wait(_ what: String = "", _ test: () -> Bool) async {
    for _ in 0..<4000 {
      if test() { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等了二十秒還沒發生：\(what)")
  }
  func at(_ s: LibraryStore, _ id: String = "a") -> Position? { s.records[id]?.local }

  // ---------- 示範模式 ----------
  func demo() -> LibraryStore {
    var item = LibraryItem(id: "a", kind: .epub, title: "書", source: "書庫", added: .now)
    item.audioDuration = 60
    item.progress = 0.5
    return LibraryStore.preview([item]) { _ in
      (
        (0..<6).map { P.Cue(id: $0, chapter: $0 < 3 ? 0 : 2, start: Double($0) * 10, end: Double($0) * 10 + 10, text: "第\($0)句") },
        [P.Chapter(id: 0, title: "一", start: 0), P.Chapter(id: 2, title: "三", start: 30)]
      )
    }
  }
  @Test func previewPlaysWithoutSound() async throws {
    let store = demo(), p = store.playback
    let clock = try #require(p.player as? SilentPlayer)
    clock.runsByItself = false  // 時間由測試推進，不看真實時鐘
    p.play("a")
    #expect(p.isPlaying && p.isCurrent("a") && p.elapsed == 30 && p.chapterIndex == 2)
    #expect(p.cues.map(\.id) == [3, 4, 5] && p.cue(at: 12)?.id == 1)
    await wait("可以播了") { p.phase == .playing }
    clock.step(2)
    #expect(p.elapsed == 32)
    p.rate = 2
    clock.step(1)
    #expect(p.elapsed == 34)
    p.step(chapter: -1)
    #expect(p.elapsed == 0 && p.chapterIndex == 0)
    p.skip(-15)
    #expect(p.elapsed == 0)
    p.toggle()
    #expect(p.phase == .paused)
    p.stop()
    #expect(p.phase == .idle && p.itemID == nil)
  }

  // ---------- 開播、跳轉、章節 ----------
  @Test func playsStreamWithChaptersAndCues() async {
    let s = await store(), p = s.playback
    p.play("a")
    #expect(p.phase == .preparing && p.isPlaying && p.duration == 60)
    await wait("出聲") { p.phase == .playing }
    #expect(fake.opens.map(\.absoluteString) == [f.env.baseURL.absoluteString + "/api/audio/a.m4a?v=1"])
    #expect(p.chapters.map(\.id) == [0, 2] && p.chapters.map(\.start) == [0, 30])  // 沒聲音的章不列
    #expect(p.cues.map(\.id) == [0, 1, 2] && p.cues(in: 2).count == 3)
    fake.run(2)
    #expect(p.elapsed == 2)
    p.step(chapter: 1)
    #expect(p.elapsed == 30 && p.chapterIndex == 2 && p.cues.first?.id == 3)
    await wait("跳完") { p.phase == .playing }
    p.skip(100)
    #expect(p.elapsed == 60)
    p.play("b")
    #expect(p.itemID == "b" && p.elapsed == 0)
    await wait("換一項") { p.phase == .playing && fake.opens.count == 2 }
  }
  @Test func itemWithoutSoundSaysSo() async {
    let s = await store(voiced: []), p = s.playback
    p.play("a")
    await wait { p.phase == .failed(.missing) }
  }
  @Test func rateGoesToThePlayer() async {
    let s = await store(), p = s.playback
    p.rate = 1.5
    p.play("a")
    await wait { p.phase == .playing }
    #expect(fake.rate == 1.5)
    p.rate = 2
    #expect(fake.rate == 2)
  }
  // 連續跳兩次：只算最後一次。
  @Test func lastSeekWins() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    p.seek(20)
    p.seek(45)
    #expect(p.elapsed == 45)
    await wait { at(s)?.sec == 45 }
    #expect(p.phase == .playing && p.elapsed == 45 && fake.position == 45)
  }
  @Test func pausedWhilePreparingStaysQuiet() async {
    let s = await store(), p = s.playback
    p.play("a")
    p.toggle()
    #expect(p.phase == .paused)
    await wait { !fake.seeks.isEmpty }
    try? await Task.sleep(for: .milliseconds(50))
    #expect(p.phase == .paused && fake.control == .paused)
  }
  @Test func endsAndStartsOver() async {
    let s = await store(), p = s.playback
    p.play("a", at: 58)
    await wait { p.phase == .playing }
    fake.run(1)
    fake.control = .paused
    fake.heard(.ended)
    #expect(p.phase == .paused && p.elapsed == 60 && at(s)?.all == 1)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 0)
  }

  // ---------- 從哪裡開始 ----------
  @Test func startsWhereTheOtherDeviceStopped() async {
    let s = await store(progress: #"{"ch":2,"cue":4,"sec":42.5,"all":0.7,"at":5000}"#), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    #expect(p.elapsed == 42.5 && p.chapterIndex == 2)
    #expect(at(s) == nil)  // 只是開始播，還沒聽，不寫進度
  }
  @Test func serverNotAnsweringDoesNotHoldUpPlaying() async {
    let s = await store(), p = s.playback
    _ = await s.cache("a")
    await server.hold("/api/progress/a")
    let start = ContinuousClock.now
    p.play("a")
    await wait { p.phase == .playing }  // 伺服器還卡著沒放行，等到就表示沒在等它
    print("耗時 伺服器不回進度時開播：\(ContinuousClock.now - start)")
    #expect(await server.isHolding)
    await server.release()
  }
  @Test func bookOnlyReadStartsInTheSameChapter() async {
    let s = await store(), p = s.playback
    s.read("a", Position(ch: 2, off: 5, frac: 0.5, all: 0.83, at: 9000))
    p.play("a")
    await wait { p.phase == .playing }
    #expect(p.chapterIndex == 2 && p.elapsed > 44 && p.elapsed < 51)
  }

  // ---------- 進度 ----------
  @Test func savesWhileListening() async {
    let s = await store(), p = s.playback
    s.read("a", Position(ch: 0, off: 77, ctx: "字", cue: 0, sec: 0, frac: 0.1, all: 0, at: 9000))
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(5)
    p.toggle()
    #expect(at(s)?.sec == 5 && at(s)?.cue == 0 && at(s)?.off == 77)  // 同一句，字的位置留著
    p.toggle()
    await wait { p.phase == .playing }
    fake.run(30)
    p.toggle()
    let here = at(s)
    #expect(here?.sec == 35 && here?.cue == 3 && here?.ch == 2 && here?.off == nil)
    #expect(abs((here?.all ?? 0) - 35.0 / 60) < 0.001)
    #expect(s.items.first { $0.id == "a" }?.progress == here?.all)
  }
  @Test func newerElsewhereAsksInsteadOfJumping() async {
    let s = await store(), p = s.playback
    s.read("a", Position(ch: 0, cue: 1, sec: 12, all: 0.2, at: 2000))
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"cue":5,"sec":55,"all":0.9,"at":99999}"#])
    p.play("a")
    await wait { p.phase == .playing && p.conflict != nil }
    #expect(p.elapsed == 12 && p.conflict?.chapter == 2 && p.conflict?.chapterTitle == "第2章")
    p.resolve(.there)
    await wait { p.phase == .playing }
    #expect(p.elapsed == 55 && p.conflict == nil && at(s)?.sec == 55)
  }
  // 播放中，閱讀捲動不寫進度；暫停時讀到別處，聲音安靜跟過去。
  @Test func readingDoesNotOverwriteListening() async throws {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    #expect(p.owns("a") && !p.owns("b"))
    p.toggle()
    #expect(!p.owns("a"))
    s.read("a", Position(ch: 2, off: 1, cue: 4, sec: 40, all: 0.6, at: 9_999_999_999_999))
    let saved = at(s)
    p.follow("a", saved!)
    await wait { p.elapsed == 40 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(p.phase == .paused && at(s) == saved)
  }

  // ---------- 重開 App ----------
  @Test func remembersItemAndPlace() async {
    let s = await store(), p = s.playback
    p.rate = 1.25
    p.play("a", at: 33)
    await wait { p.phase == .playing }
    fake.run(2)
    p.toggle()
    let later = FakePlayer()
    let again = f.store(player: later)
    again.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await again.refresh()
    let q = again.playback
    #expect(q.itemID == "a" && q.phase == .paused && q.elapsed == 35 && q.rate == 1.25 && later.opens.isEmpty)
    await wait("沒網路也有字幕") { q.cues.map(\.id) == [3, 4, 5] }
    q.skip(-5)  // 還沒按播放就先拉
    #expect(again.records["a"]?.local?.sec == 30)
    q.stop()
    let third = f.store(player: FakePlayer())
    third.fetch = again.fetch
    await third.refresh()
    #expect(third.playback.itemID == nil)
  }

  // ---------- 本機與串流 ----------
  func save(_ s: LibraryStore, path: String = "/api/audio/a.m4a?v=1") throws -> URL {
    let url = f.env.root.appendingPathComponent("a.m4a")
    try Data(count: 10).write(to: url)
    s.update("a") { $0.audio = .init(path: path, name: "a.m4a", bytes: 10) }
    return url
  }
  @Test func prefersTheSavedFile() async throws {
    let s = await store(), p = s.playback
    let url = try save(s)
    p.play("a")
    await wait { p.phase == .playing }
    #expect(fake.opens.map(\.path) == [url.path] && s.items.first { $0.id == "a" }?.audio == .complete)
  }
  @Test func oldVersionOfTheFileIsNotUsed() async throws {
    let s = await store(), p = s.playback
    _ = try save(s, path: "/api/audio/a.m4a?v=0")
    p.play("a")
    await wait { p.phase == .playing }
    #expect(fake.opens.first?.isFileURL == false)
  }
  // 串流斷了，檔案剛好存好：同一秒接著播。
  @Test(arguments: [true, false]) func brokenStreamContinuesFromTheFile(_ failed: Bool) async throws {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(7)
    _ = try save(s)
    p.audioSaved("a")
    #expect(fake.opens.count == 1)  // 正在順順地播，不動它
    fake.heard(failed ? .failed(.notOnDevice) : .stalled)
    await wait { p.phase == .playing && fake.opens.count == 2 }
    #expect(fake.opens.last?.isFileURL == true && fake.position == 7 && p.elapsed == 7)
  }
  // 本機檔剛被移除，播放器又出錯：不是檔案壞掉，改用串流從同一秒接著播。
  @Test(arguments: [true, false]) func removedFileContinuesAsStream(_ playing: Bool) async throws {
    let s = await store(), p = s.playback
    let url = try save(s)
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(7)
    if !playing { p.toggle() }
    s.update("a") { $0.audio = nil }
    try FileManager.default.removeItem(at: url)
    fake.heard(.failed(.unreadable))
    await wait { p.phase == (playing ? .playing : .paused) && fake.opens.count == 2 && fake.position == 7 }
    #expect(fake.opens.last?.isFileURL == false && p.elapsed == 7)
    fake.heard(.failed(.unreadable))  // 串流也說壞掉，才是真的壞掉
    #expect(p.phase == .failed(.unreadable) && fake.opens.count == 2)
  }
  // 檔案還在、卻真的播不了：照實說。
  @Test func brokenFileStillSaysSo() async throws {
    let s = await store(), p = s.playback
    _ = try save(s)
    p.play("a")
    await wait { p.phase == .playing }
    fake.heard(.failed(.unreadable))
    #expect(p.phase == .failed(.unreadable) && fake.opens.count == 1)
  }
  @Test func pausedStreamSwitchesWhenSaved() async throws {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(3)
    p.toggle()
    _ = try save(s)
    p.audioSaved("a")
    await wait { fake.opens.count == 2 && fake.position == 3 }
    #expect(p.phase == .paused && fake.control == .paused)
  }

  // ---------- 沒網路 ----------
  @Test func offlineSaysSoThenRetryWorks() async {
    let s = await store(), p = s.playback
    await server.set(down: ["/"])
    p.play("a")
    await wait { p.phase == .failed(.notOnDevice) }
    #expect(!p.isPlaying && p.itemID == "a")
    await server.set(down: [])
    p.toggle()
    await wait("再按一次就播") { p.phase == .playing }
  }
  @Test func streamErrorKeepsThePlace() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(9)
    fake.heard(.failed(.notOnDevice))
    #expect(p.phase == .failed(.notOnDevice) && p.elapsed == 9)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 9 && fake.position == 9)
  }
  // 一直緩衝：時間到就說明；網路回來自己接著播。
  @Test func bufferingTooLongExplainsThenRecovers() async {
    let s = await store(), p = s.playback
    s.patience = .milliseconds(300)
    fake.stuck = true
    p.play("a")
    await wait { p.phase == .failed(.notOnDevice) && fake.control == .waitingToPlayAtSpecifiedRate }
    fake.control = .playing
    fake.heard(.control)
    #expect(p.phase == .playing)
  }

  // ---------- 打斷、拔耳機 ----------
  @Test func interruptionResumesOnlyWhenAllowed() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.interruptionBegan()
    #expect(p.phase == .interrupted && !p.isPlaying && at(s)?.sec == 4)
    p.interruptionEnded(shouldResume: true)
    await wait { p.phase == .playing }
    p.interruptionBegan()
    p.interruptionEnded(shouldResume: false)
    #expect(p.phase == .paused)
    // 打斷中使用者自己按了暫停，就不可以再自己播起來。
    p.toggle()
    await wait { p.phase == .playing }
    p.interruptionBegan()
    p.toggle(to: false)
    p.interruptionEnded(shouldResume: true)
    #expect(p.phase == .paused && fake.control == .paused)
  }
  @Test func unpluggingPauses() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    p.outputGone()
    #expect(p.phase == .paused && fake.control == .paused)
  }

  // ---------- 眼鏡：視窗不在眼前 ----------
  @Test func awayPausesInPlaceAndStaysPaused() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.setPresence(.gone)
    #expect(p.phase == .paused && fake.control == .paused && p.elapsed == 4 && at(s)?.sec == 4)
    p.toggle()  // 不在的時候，耳機或控制中心按播放也不可以出聲
    p.play("a", at: 20)
    #expect(p.phase == .paused && fake.control == .paused && p.elapsed == 4)
    p.setPresence(.here)
    #expect(p.phase == .paused && fake.control == .paused)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 4)
  }
  @Test func leavingBrieflyKeepsPlaying() async {
    let s = await store(), p = s.playback
    p.leavingGrace = .milliseconds(300)
    p.play("a")
    await wait { p.phase == .playing }
    p.setPresence(.leaving)
    p.toggle()  // 寬限中不鎖，照樣能停能播
    p.toggle()
    await wait { p.phase == .playing }
    p.setPresence(.here)
    try? await Task.sleep(for: .milliseconds(600))
    #expect(p.phase == .playing && fake.control == .playing)
    // 上一次的計時不可以算進下一次
    p.setPresence(.leaving)
    #expect(p.phase == .playing)
    p.setPresence(.here)
  }
  @Test func leavingTooLongPausesAndLocks() async {
    let s = await store(), p = s.playback
    p.leavingGrace = .milliseconds(100)
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.setPresence(.leaving)
    #expect(p.phase == .playing)
    await wait("等滿了") { p.phase == .paused }
    p.setPresence(.leaving)  // 從背景回來會先經過這一步，還不算回來
    p.toggle()
    #expect(p.phase == .paused && fake.control == .paused && p.elapsed == 4)
    p.setPresence(.here)
    #expect(p.phase == .paused)
  }
  @Test func goneDuringGracePausesAtOnce() async {
    let s = await store(), p = s.playback
    p.leavingGrace = .seconds(60)
    p.play("a")
    await wait { p.phase == .playing }
    p.setPresence(.leaving)
    p.setPresence(.gone)
    #expect(p.phase == .paused && fake.control == .paused)
  }
  @Test func awayWhileInterruptedDoesNotResume() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    p.interruptionBegan()
    p.setPresence(.gone)
    p.setPresence(.here)
    p.interruptionEnded(shouldResume: true)
    #expect(p.phase == .paused && fake.control == .paused)
  }
  @Test func awayBeforeTheSoundOpensStaysQuiet() async {
    let s = await store(), p = s.playback
    p.play("a")
    #expect(p.phase == .preparing)
    p.setPresence(.gone)
    await wait("檔案開好了") { !fake.seeks.isEmpty }
    try? await Task.sleep(for: .milliseconds(100))
    #expect(p.phase == .paused && fake.control == .paused)
  }
  @Test func awayWhileWaitingForNetworkDoesNotPlayLater() async {
    let s = await store(), p = s.playback
    s.patience = .milliseconds(300)
    fake.stuck = true
    p.play("a")
    await wait { p.phase == .failed(.notOnDevice) && fake.control == .waitingToPlayAtSpecifiedRate }
    p.setPresence(.gone)
    #expect(fake.control == .paused && p.phase == .paused)
  }

  // ---------- 睡眠定時 ----------
  @Test func sleepFadesThenPauses() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    p.sleep = .at(.now + 4)
    fake.run(0.5)
    #expect(fake.volume < 0.55 && p.isPlaying)  // 最後八秒開始變小
    p.sleep = .at(.now + 0.2)
    await wait { p.phase == .paused }
    #expect(p.sleep == nil && fake.volume == 1 && fake.control == .paused)
  }
  @Test func sleepAtChapterEnd() async {
    let s = await store(), p = s.playback
    p.play("a", at: 20)
    await wait { p.phase == .playing }
    p.sleep = .chapterEnd
    fake.run(1)
    #expect(fake.volume == 1)
    fake.run(5)
    #expect(fake.volume < 0.6 && fake.volume > 0.4)
    fake.run(10)
    #expect(p.phase == .paused && p.elapsed == 30 && p.sleep == nil && fake.volume == 1)
  }

  // ---------- 字幕 ----------
  @Test func parsesVtt() {
    let text = "WEBVTT\r\n\r\n1\r\n00:00:01.000 --> 00:00:02.500 align:start\r\n第一句\r\n\r\n00:03,25 --> 00:04.000\n第二句\n第二行\n\n壞掉的段落\n\n1:00:00.000 --> 1:00:01.000\n  最後  \n"
    let cues = VTT.parse(text)
    #expect(cues.map(\.start) == [1, 3.25, 3600] && cues.map(\.end) == [2.5, 4, 3601])
    #expect(cues.map(\.text) == ["第一句", "第二句\n第二行", "最後"])
    #expect(VTT.parse("WEBVTT\n\n").isEmpty)
    let map = [[0, 3], [3, 3], [3, 7], [9, 12]]
    #expect([0, 3, 6, 8, 11, 50, -1].map { Sound.chapter(of: $0, map) } == [0, 2, 2, 2, 3, 3, 0])
    #expect(Sound.chapter(of: 5, nil) == 0)
  }
}

// 真的播放器，連示範伺服器的真音檔，靜音。
@MainActor @Suite(.serialized) struct RealPlayerTests {
  let f = Fixture()
  func wait(_ what: String, _ test: () -> Bool) async {
    for _ in 0..<1500 {
      if test() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等了十五秒還沒發生：\(what)")
  }
  func make(_ base: URL) -> (LibraryStore, SystemPlayer) {
    let player = SystemPlayer()
    player.player.isMuted = true
    return (LibraryStore(environment: .init(baseURL: base, root: f.root, allowsWrites: false), player: player), player)
  }
  @Test func realAudio() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] else { return }
    let base = URL(string: "http://127.0.0.1:\(port)")!
    let (s, player) = make(base)
    await s.refresh()
    let p = s.playback
    let item = try #require(s.items.first { $0.kind == .epub && $0.audioDuration != nil })
    var start = ContinuousClock.now
    p.play(item.id, at: 61)
    await wait("串流出聲") { p.phase == .playing && p.elapsed > 61.3 }
    print("耗時 串流從按下到出聲：\(ContinuousClock.now - start)")
    #expect(!p.isLocal && abs(p.duration - 180) < 1 && p.chapters.map(\.id) == [0, 2, 3] && p.chapterIndex == 2)
    #expect(p.cues.count == 10)
    p.rate = 2
    let (from, then) = (p.elapsed, ContinuousClock.now)
    try await Task.sleep(for: .seconds(2))
    let speed = (p.elapsed - from) / ((ContinuousClock.now - then) / .seconds(1))
    print("示範書庫 兩倍速實際 \(speed)")
    #expect(speed > 1.6 && speed < 2.4)
    p.skip(30)
    await wait("跳完還在播") { p.phase == .playing && player.position > 92 }
    // 存好整個檔，暫停時換成本機，位置不動，再從同一秒接著播。
    p.toggle()
    let path = try await s.sound(item.id).url
    let data = try await URLSession.shared.data(from: try #require(s.streamURL(path))).0
    try data.write(to: f.root.appendingPathComponent("x.m4a"))
    s.update(item.id) { $0.audio = .init(path: path, name: "x.m4a", bytes: Int64(data.count)) }
    let before = p.elapsed
    p.audioSaved(item.id)
    #expect(p.isLocal && p.phase == .paused)
    start = ContinuousClock.now
    p.toggle()
    await wait("本機出聲") { p.phase == .playing && player.position > before }
    #expect(abs(p.elapsed - before) < 1.5)
    print("耗時 換成本機後出聲：\(ContinuousClock.now - start)，差 \(p.elapsed - before) 秒")
    // 播到最後會停，進度是讀完。
    p.seek(179)
    await wait("播完") { p.phase == .paused && p.elapsed == p.duration }
    #expect(s.records[item.id]?.local?.all == 1)
    p.stop()
  }
  @Test func realFailures() async throws {
    let closed = SystemPlayer()
    var got = [ReaderError]()
    closed.heard = { if case .failed(let e) = $0 { got.append(e) } }
    closed.open(URL(string: "http://127.0.0.1:1/api/audio/a.m4a")!)
    await wait("連不上") { got == [.notOnDevice] }
    try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
    let broken = f.root.appendingPathComponent("broken.m4a")
    try Data("不是音檔".utf8).write(to: broken)
    closed.open(broken)
    await wait("音檔壞了") { got == [.notOnDevice, .unreadable] }
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] else { return }
    closed.open(URL(string: "http://127.0.0.1:\(port)/api/audio/0000.m4a")!)
    await wait("伺服器說沒有") { got.count == 3 }
    print("示範書庫 音檔不存在時：\(got)")
    #expect(got.last == .unreadable)
  }
}

import Foundation
import Testing

@testable import TandemKit

// 正在聽的那一項被換版、或被「從頭開始」「標成讀完」時，播放器要跟著。
@MainActor @Suite struct ReplacedSoundTests {
  let server = Server()
  let f = Fixture()
  let fake = FakePlayer()
  func wait(_ what: String, _ test: () -> Bool) async {
    for _ in 0..<400 {
      if test() { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("等不到：\(what)")
  }
  // 播到 30 秒後暫停
  func paused() async -> LibraryStore {
    await server.set(ids: ["a", "b"])
    await server.set(books: ["a": 3, "c": 3])
    await server.set(voiced: ["a", "c"])
    let s = f.store(player: fake)
    s.fetch = { [server] in try await server.get($0) }
    await s.refresh()
    await s.settle()
    s.playback.play("a")
    await wait("開始播") { s.playback.phase == .playing }
    s.playback.seek(30)
    await wait("跳好") { s.playback.phase == .playing && fake.position == 30 }
    s.playback.toggle()
    #expect(s.playback.phase == .paused)
    return s
  }
  // 畫面用 itemID 到書目找標題。換版後找不到，迷你播放器會是空的。
  @Test func pausedSoundFollowsTheNewVersion() async throws {
    let s = await paused()
    await server.set(ids: ["b", "c"], moved: ["c": ["a"]])
    await s.refresh()
    await s.settle()
    #expect(s.currentID(for: "a") == "c")
    let id = try #require(s.playback.itemID)
    #expect(s.items.contains { $0.id == id }, "書目裡沒有 \(id)")
    #expect(s.playback.isCurrent("c") && s.playback.elapsed == 30)
    s.playback.toggle()
    await wait("接著播") { s.playback.phase == .playing }
    #expect(s.playback.elapsed == 30 && s.records["c"]?.local?.sec == 30)
  }
  @Test func restartAlsoRewindsThePausedSound() async {
    let s = await paused()
    s.restart("a")
    #expect(s.playback.elapsed == 0)
    s.playback.toggle()
    await wait("從頭播") { s.playback.phase == .playing }
    #expect(fake.position == 0 && s.records["a"]?.local?.all == 0)
  }
  // 復原「從頭開始」：暫停的聲音也回到原來那一秒，不自己播起來
  @Test func undoBringsThePausedSoundBack() async {
    let s = await paused()
    s.restart("a", undoable: true)
    #expect(s.playback.elapsed == 0)
    s.undoMark()
    #expect(s.playback.elapsed == 30 && s.playback.phase == .paused && s.records["a"]?.local?.sec == 30)
  }
  // 正在播的時候標成讀完：聲音停下來，之後不可以又把它改回「讀到一半」。
  @Test func finishingWhilePlayingIsNotUndone() async {
    let s = await paused()
    s.playback.toggle()
    await wait("接著播") { s.playback.phase == .playing }
    s.markFinished("a")
    fake.position = 31
    fake.heard(.tick)
    fake.position = 45
    fake.heard(.tick)
    try? await Task.sleep(for: .milliseconds(50))
    #expect(s.items.first { $0.id == "a" }?.progress == 1)
    #expect(!s.playback.isPlaying)
  }
  @Test func finishedPausedSoundStaysFinished() async {
    let s = await paused()
    s.markFinished("a")
    try? await Task.sleep(for: .milliseconds(50))
    #expect(s.playback.phase == .paused && s.records["a"]?.local?.all == 1)
  }
}

#if os(iOS)
extension WebViewTests {
  // 開著閱讀、正在播，那一項換了新版：開著的舊版內文還是要跟著聲音標句子。
  @Test func readerKeepsFollowingAfterNewVersion() async throws {
    let (s, session, fake) = try await talking()
    s.playback.play("a")
    await wait { s.playback.phase == .playing }
    await wait { await self.lit(session).contains("天剛亮") }
    await server.set(books: ["a": 3, "c": 3])
    await server.set(voiced: ["a", "c"])
    await server.set(ids: ["c"], moved: ["c": ["a"]])
    await s.refresh()
    #expect(s.playback.itemID == "c")
    fake.position = s.playback.cues[1].start + 0.1
    fake.heard(.tick)
    await wait { await self.lit(session).contains("第一艘小船") }
    await session.close()
  }
}
#endif

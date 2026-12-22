import Foundation
import Testing

@testable import TandemKit

// 驗證席：眼鏡離開與回來，跟睡眠定時、換一本、存音檔、打斷撞在一起
extension PlaybackTests {
  private func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

  // 離開時定時到了：回來按得動，也不會又被舊的定時停掉
  @Test func checkSleepRunsOutWhileAway() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.sleep = .at(.now + 0.2)
    p.setPresence(.gone)
    #expect(p.phase == .paused)
    await wait("定時收掉") { p.sleep == nil }
    p.setPresence(.here)
    #expect(p.phase == .paused)
    p.toggle()
    await wait { p.phase == .playing }
    fake.run(2)
    #expect(p.phase == .playing && p.elapsed == 6 && fake.volume == 1)
  }
  // 「這章唸完」撐過一次離開，回來還有效
  @Test func checkChapterSleepSurvivesAway() async {
    let s = await store(), p = s.playback
    p.play("a", at: 20)
    await wait { p.phase == .playing }
    p.sleep = .chapterEnd
    p.setPresence(.gone)
    p.setPresence(.here)
    #expect(p.sleep == .chapterEnd)
    p.toggle()
    await wait { p.phase == .playing }
    fake.run(15)
    #expect(p.phase == .paused && p.elapsed == 30 && p.sleep == nil)
  }
  // 寬限中換一本：時間到照停，停的是新的那本，舊的位置沒丟
  @Test func checkChangingBookDuringGrace() async {
    let s = await store(["a": 3, "b": 3]), p = s.playback
    p.leavingGrace = .milliseconds(300)
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.setPresence(.leaving)
    p.play("b")
    await wait("停下來") { p.phase == .paused }
    await pause(200)
    #expect(p.itemID == "b" && fake.control == .paused && at(s)?.sec == 4)
    p.setPresence(.here)
    p.play("b")
    await wait { p.phase == .playing }
    #expect(p.itemID == "b")
  }
  // 不在的時候叫它換一本：不換、不出聲；回來就換得了
  @Test func checkChangingBookWhileAway() async {
    let s = await store(["a": 3, "b": 3]), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(4)
    p.setPresence(.gone)
    p.play("b")
    await pause(100)
    #expect(p.itemID == "a" && fake.control == .paused)
    p.setPresence(.here)
    p.play("b")
    await wait { p.phase == .playing && p.itemID == "b" }
    #expect(at(s)?.sec == 4)
  }
  // 不在的時候音檔存好了：換成本機檔也不出聲，回來從同一秒播
  @Test func checkAudioSavedWhileAway() async throws {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(7)
    p.setPresence(.gone)
    _ = try save(s)
    p.audioSaved("a")
    await wait("換好檔") { fake.opens.count == 2 && fake.position == 7 }
    await pause(100)
    #expect(p.phase == .paused && fake.control == .paused && fake.opens.last?.isFileURL == true)
    p.setPresence(.here)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 7)
  }
  // 不在的時候串流斷了：不出聲，回來按播放會重試
  @Test func checkStreamBreaksWhileAway() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(7)
    p.setPresence(.gone)
    fake.heard(.failed(.notOnDevice))
    await pause(100)
    #expect(!p.isPlaying && fake.control == .paused)
    p.setPresence(.here)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 7)
  }
  // 離開兩次，每次都沒滿：不可以加在一起算
  @Test func checkGraceStartsOver() async {
    let s = await store(), p = s.playback
    p.leavingGrace = .milliseconds(600)
    p.play("a")
    await wait { p.phase == .playing }
    p.setPresence(.leaving)
    await pause(350)
    p.setPresence(.here)
    p.setPresence(.leaving)
    await pause(350)
    #expect(p.phase == .playing)
    await wait("第二次等滿") { p.phase == .paused }
  }
  // 寬限中被電話打斷，離開後電話才結束：不出聲，回來按得動
  @Test func checkInterruptedDuringGrace() async {
    let s = await store(), p = s.playback
    p.leavingGrace = .milliseconds(100)
    p.play("a")
    await wait { p.phase == .playing }
    p.setPresence(.leaving)
    p.interruptionBegan()
    await wait("等滿") { p.phase == .paused }
    p.interruptionEnded(shouldResume: true)
    #expect(p.phase == .paused && fake.control == .paused)
    p.setPresence(.here)
    p.toggle()
    await wait { p.phase == .playing }
  }
  // 剛跳到別處就離開：記到的是跳過去的地方
  @Test func checkSeekThenGone() async {
    let s = await store(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    p.seek(40)
    p.setPresence(.gone)
    await wait("記下位置") { at(s)?.sec == 40 }
    #expect(p.phase == .paused && fake.control == .paused && p.elapsed == 40)
    p.setPresence(.leaving)
    p.setPresence(.here)
    p.toggle()
    await wait { p.phase == .playing }
    #expect(p.elapsed == 40)
  }
}

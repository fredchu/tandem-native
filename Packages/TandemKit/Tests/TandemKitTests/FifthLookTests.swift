import Foundation
import Testing
import WebKit

@testable import TandemKit

// 複審 a509c06（畫線席）：reader.jump 改成會回報結果之後
extension PlaybackTests {
  private var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
  private func js(_ session: ReaderSession, _ script: String) async throws -> Any? {
    try await session.webView.callAsyncJavaScript(script, contentWorld: .page)
  }
  private func longBook() async {
    let words = String(repeating: "<p>這一章很長很長，要捲很久才會到底。</p>", count: 200)
    await server.set(spoken: [], pages: ["/api/doc/a/0": words, "/api/doc/a/1": words, "/api/doc/a/2": words])
  }
  private func open(_ s: LibraryStore) async throws -> ReaderSession {
    let session = try await s.openReader("a")
    session.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    await wait("內文好了") { session.isReady }
    return session
  }

  // 不看回傳值的入口照樣要到：目錄、詢問時選「跳過去」。翻頁接下一章由網頁測試顧，這裡畫面沒放上視窗，動畫不會跑
  @Test func otherCallersStillArrive() async throws {
    await longBook()
    let s = await store(voiced: [])
    s.update("a") { $0.local = Position(ch: 0, off: 1, all: 0.01, at: now - 60_000) }
    let session = try await open(s)
    session.go(chapter: 1)
    await wait("目錄") { session.chapter == 1 }
    let remote = Position(ch: 2, off: 900, all: 0.8, at: now + 60_000)
    s.update("a") { $0.entry.progress = remote; $0.conflict = remote }
    session.resolve(.there)
    await wait("跳過去") { session.chapter == 2 }
    try await Task.sleep(for: .milliseconds(400))
    let off = try await js(session, "return reader.currentPos().off") as? Int ?? -1
    #expect(abs(off - 900) < 60, "\(off)")
    session.go(chapter: 0)
    await wait("目錄") { session.chapter == 0 }
    await session.close()
  }

  // 先有別的要求，後到的才是別台的位置。真的到了，就不該多問
  @Test func winningJumpIsSeen() async throws {
    await longBook()
    let s = await store(voiced: [])
    let session = try await open(s)
    _ = try await js(session, """
      const original=window.fetch;let first=true
      window.fetch=async(...a)=>{ if(first&&String(a[0]).endsWith('/api/doc/a/1')){first=false;await new Promise(r=>setTimeout(r,600))} return original(...a) }
      void reader.jump(1,null,null,false)
      """)
    let at = now + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":900,"all":0.8,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("到了") { session.chapter == 2 && session.seen == at }
    await session.close()
  }

  // 只有句號和秒數、沒有百分比。這台找不到那一句就不算看過，之後要問；找得到就不問。開書時就知道、開好才知道都一樣
  @Test(arguments: [99, 4], [true, false]) func cueAloneCountsOnlyWhenFound(_ cue: Int, _ atOpen: Bool) async throws {
    let spoken = ["天剛亮，河邊沒有人。", "第一艘小船慢慢靠岸。", "船上的人揮了揮手。", "山的那一頭下起雨來。", "孩子們撐傘跑過小橋。", "晚上大家圍著火堆說話。"]
    let gap = String(repeating: "<p>（圖說）</p>", count: 40)
    await server.set(spoken: spoken, pages: ["/api/doc/a/2": spoken[3...].map { "<p>\($0)</p>" + gap }.joined()])
    let s = await store()
    let remote = Position(ch: 2, cue: cue, sec: 50, at: now + 60_000)
    if atOpen { s.update("a") { $0.entry.progress = remote } }
    else { await server.set(progress: [:]) }
    let answer = #"{"ch":2,"cue":\#(cue),"sec":50,"at":\#(remote.at)}"#
    if atOpen { await server.set(progress: ["/api/progress/a": answer]) }
    let session = try await open(s)
    if !atOpen {
      await server.set(progress: ["/api/progress/a": answer])
      await s.checkRemote("a")
    }
    await wait("到那一章") { session.chapter == 2 }
    try await Task.sleep(for: .milliseconds(700))
    let top = try await js(session, "return document.querySelector('main').scrollTop") as? Double ?? -1
    #expect((top > 0) == (cue == 4), "捲動 \(top)")
    #expect((session.seen == remote.at) == (cue == 4), "看過=\(session.seen == remote.at)")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    bridge.received?(["user": true, "position": ["ch": 2, "off": 1, "all": 0.7, "at": Int(now)] as [String: Any]])
    #expect((s.records["a"]?.conflict?.at == remote.at) == (cue == 99))
    await session.close()
  }
}

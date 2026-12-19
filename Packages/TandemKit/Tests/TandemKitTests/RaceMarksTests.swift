import Foundation
import Testing
import WebKit

@testable import TandemKit

// 兩件事撞在一起：跳轉沒成功、同一批圖抓兩次、舊的更新還沒結束網路就回來了。
@MainActor @Suite struct RaceMarksTests {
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

  // ---------- 跳轉沒成功 ----------
  func playing() async -> PlaybackController {
    await server.set(books: ["a": 3])
    await server.set(voiced: ["a"])
    let s = f.store(player: fake)
    s.fetch = { [server] in try await server.get($0) }
    await s.refresh()
    await s.settle()
    hold = s
    s.playback.play("a")
    await wait("開始播") { s.playback.phase == .playing }
    return s.playback
  }
  @MainActor final class Box {
    var store: LibraryStore?
    var asked = 0
    var stuck: CheckedContinuation<Void, Never>?
  }
  let box = Box()
  var hold: LibraryStore? {
    get { box.store }
    nonmutating set { box.store = newValue }
  }
  @Test func refusedSeekTriesAgain() async {
    let p = await playing()
    fake.refuses = 1
    p.seek(30)
    await wait("接著播") { p.phase == .playing && fake.position == 30 }
    #expect(p.elapsed == 30 && hold?.records["a"]?.local?.sec == 30)
  }
  @Test func seekThatNeverWorksCanBePlayedAgain() async {
    let p = await playing()
    fake.refuses = 2
    p.seek(30)
    await wait("說出來，不是一直準備中") { p.phase == .failed(.notOnDevice) }
    #expect(p.elapsed == 30 && hold?.records["a"]?.local?.sec == 30)
    p.play("a")
    await wait("再按就播") { p.phase == .playing }
    #expect(fake.position == 30 && p.elapsed == 30)
  }
  @Test func refusedSeekWhilePausedStaysPaused() async {
    let p = await playing()
    p.toggle()
    fake.refuses = 2
    p.seek(30)
    try? await Task.sleep(for: .milliseconds(100))
    #expect(p.phase == .paused && p.elapsed == 30)
    p.toggle()
    await wait("再按就播") { p.phase == .playing }
    #expect(fake.position == 30)
  }

  // ---------- 同一批圖抓兩次 ----------
  // 一篇有六張圖的文章，圖還沒抓
  func pictured() async -> LibraryStore {
    let s = f.store()
    s.fetch = { @MainActor [box] path in
      switch path {
      case "/api/library": return Data(#"{"items":[{"id":"a","kind":"md","title":"甲","source":"日記","added":1000}]}"#.utf8)
      case "/api/item/a": return Data(#"{"id":"a","kind":"md","chapters":[{"title":"章"}]}"#.utf8)
      case "/api/md/a":
        return try JSONEncoder().encode(["html": (0..<6).map { "<img src='/api/img/\($0).png'>" }.joined()])
      case _ where path.hasPrefix("/api/img/"):
        box.asked += 1
        try await Task.sleep(for: .milliseconds(20))
        return Data([1, 2, 3])
      default: return Data((path.hasPrefix("/api/marks/") ? "[]" : "{}").utf8)
      }
    }
    await s.refresh()
    await s.settle()
    #expect(box.asked == 0 && s.records["a"]?.text == .complete)
    return s
  }
  @Test func samePicturesAreFetchedOnce() async throws {
    let s = await pictured()
    async let one = s.pictures("a", room: .max)
    async let two = s.pictures("a", room: .max)
    async let three = s.pictures("a", room: .max)
    _ = await (one, two, three)
    let bundle = try #require(s.records["a"]?.bundle)
    let there = try FileManager.default.contentsOfDirectory(atPath: f.root.appendingPathComponent(bundle.folder).path)
    #expect(Set(there) == Set(bundle.files.values.map(\.name)))
    #expect(box.asked == 6 && s.records["a"]?.images == .complete)
  }
  // 圖抓到了卻登記不進資料庫：不可以說成功，也不可以留下沒人認得的檔案。
  @Test func unsavedPicturesAreRemoved() async throws {
    let s = await pictured()
    let folder = f.root.appendingPathComponent(try #require(s.records["a"]?.bundle?.folder)).path
    let before = try FileManager.default.contentsOfDirectory(atPath: folder).sorted()
    try await s.disk?.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=1") }
    #expect(await s.pictures("a", room: .max) == .storage)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder).sorted() == before)
    // 大約每秒登記一次，存不進去就提早停，所以不一定抓滿六張
    #expect((1...6).contains(box.asked) && s.records["a"]?.images != .complete)
    // 騰出空間後再抓就好
    try await s.disk?.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=0") }
    #expect(await s.pictures("a", room: .max) == nil)
    #expect(s.records["a"]?.images == .complete)
  }

  // ---------- 舊的更新還沒結束，網路就回來了 ----------
  @Test func networkBackDuringOldRefreshTriesAgain() async {
    let s = f.store()
    s.fetch = { @MainActor [demo = f.demo, box] path in
      if path == "/api/library" {
        box.asked += 1
        if box.asked == 1 {
          await withCheckedContinuation { box.stuck = $0 }
          throw URLError(.timedOut)
        }
      }
      return try await demo.get(path)
    }
    let old = Task { await s.refresh() }
    await wait("第一次卡住") { box.stuck != nil }
    await s.networkChanged(satisfied: true, pictures: false)
    box.stuck?.resume()
    await old.value
    await wait("自己連上") { s.status.link == .online && s.items.count == 30 }
    #expect(box.asked == 2)
  }
  // 真的沒網路時不可以一直重試。
  @Test func stillOfflineDoesNotLoop() async {
    let s = f.store()
    s.fetch = { @MainActor [box] _ in
      box.asked += 1
      try await Task.sleep(for: .milliseconds(30))
      throw URLError(.notConnectedToInternet)
    }
    let old = Task { await s.refresh() }
    await wait("開始") { box.asked == 1 }
    await s.networkChanged(satisfied: true, pictures: false)
    await old.value
    // 補試的那次要排隊，忙的時候 0.3 秒還輪不到。先等它真的做完，再看有沒有第三次。
    await wait("補試一次") { box.asked >= 2 && s.status.phase == .idle }
    try? await Task.sleep(for: .milliseconds(300))
    #expect(box.asked == 2 && s.status.link == .offline)
  }
}

#if os(iOS)
extension WebViewTests {
  // 那一章先卡著，等 window.letGo() 才給。順便把「圖說」換成簡體，看得出有沒有轉成繁體。
  func holdChapter(_ session: ReaderSession, _ n: Int) async {
    _ = await js(session, """
      const real=window.fetch
      window.fetch=async p=>{
        if(String(p).endsWith('/doc/a/\(n)')&&!window.open1)await new Promise(done=>{window.letGo=()=>{window.open1=true;done()}})
        const r=await real(p)
        return String(p).includes('/doc/')?new Response((await r.text()).replaceAll('圖說','图说')):r
      }
      """)
  }
  // 不等它做完，只等到那一章真的卡住。
  func fire(_ session: ReaderSession, _ script: String) async { _ = await js(session, "void(async()=>{\(script)})()") }
  func stuck(_ session: ReaderSession) async { await wait { await self.js(session, "return !!window.letGo") as? Bool == true } }
  func letGo(_ session: ReaderSession) async { _ = await js(session, "window.letGo()") }

  // 下一章還在開，聲音又唸到另一章：開好後接著去那裡，不可以停住不跟。
  @Test func voiceMovesOnWhileAChapterOpens() async throws {
    let (_, session, _) = try await talking()
    _ = await js(session, "await reader.listen(0,true,false)")
    await holdChapter(session, 2)
    await fire(session, "reader.listen(3,true,false)")
    await stuck(session)
    await fire(session, "reader.listen(1,true,false)")
    await letGo(session)
    await wait { await self.visible(session).contains("第一艘小船") }
    #expect(session.chapter == 0)
    await wait { !session.isAway }
    await session.close()
  }
  // 換章還在開，按「回到正在唸的地方」：開好後要過去。
  @Test func goingBackWhileAChapterOpens() async throws {
    let (_, session, _) = try await talking()
    _ = await js(session, "await reader.listen(1,true,false)")
    await holdChapter(session, 2)
    await fire(session, "reader.jump(2,null)")
    await stuck(session)
    session.backToSpeaking()
    try await Task.sleep(for: .milliseconds(200))
    await letGo(session)
    await wait { await self.visible(session).contains("第一艘小船") }
    #expect(session.chapter == 0)
    await wait { !session.isAway }
    await session.close()
  }
  // 沒按的話，自己跳走就是跳走：聲音唸到下一句也不可以把人拉回去。
  @Test func voiceDoesNotPullBackAReaderWhoJumped() async throws {
    let (_, session, _) = try await talking()
    _ = await js(session, "await reader.listen(0,true,false)")
    await holdChapter(session, 2)
    await fire(session, "reader.jump(2,null)")
    await stuck(session)
    await fire(session, "reader.listen(1,true,false)")
    await letGo(session)
    await wait { session.chapter == 2 }
    await wait { session.isAway }
    try await Task.sleep(for: .milliseconds(500))
    #expect(session.chapter == 2)
    await session.close()
  }
  // 換章還在開，改簡轉繁：留在要去的那章，而且轉好了。
  @Test func convertingWhileAChapterOpensStaysThere() async throws {
    let (_, session, _) = try await talking()
    await holdChapter(session, 2)
    await fire(session, "reader.jump(2,null)")
    await stuck(session)
    await fire(session, "reader.convert(true)")
    try await Task.sleep(for: .milliseconds(800))
    await letGo(session)
    await wait { await self.visible(session).contains("燈塔旁") }
    await wait { (await self.js(session, "return document.querySelector('article').textContent") as? String)?.contains("（圖說）") == true }
    try await Task.sleep(for: .milliseconds(300))
    #expect(session.chapter == 2)
    await session.close()
  }
  // 內文正在開，就選了「跳過去」：開好後要停在另一台讀到的地方，不可以被原本的位置蓋掉。
  @Test func choosingThereWhileOpening() async throws {
    let (s, first, _) = try await talking()
    await first.close()
    let session = try await s.openReader("a")
    // 頁面一載入就扣住第一章，開書一定停在半路。
    session.webView.configuration.userContentController.addUserScript(
      WKUserScript(
        source: """
          {const real=window.fetch
          window.fetch=async p=>{
            if(String(p).endsWith('/doc/a/0')&&!window.open1)await new Promise(done=>{window.letGo=()=>{window.open1=true;done()}})
            return real(p)
          }}
          """, injectionTime: .atDocumentStart, forMainFrameOnly: true))
    window.isHidden = false
    session.webView.frame = window.bounds
    window.addSubview(session.webView)
    await stuck(session)
    #expect(!session.isReady)
    s.update("a") {
      $0.local = Position(ch: 0, frac: 0, all: 0, at: 100)
      $0.conflict = Position(ch: 2, frac: 0, all: 0.7, at: 200)
    }
    session.resolve(.there)
    #expect(session.conflict == nil)
    await letGo(session)
    await wait { session.isReady }
    await wait { session.chapter == 2 }
    await wait { await self.visible(session).contains("燈塔旁") }
    try await Task.sleep(for: .milliseconds(500))
    #expect(session.chapter == 2 && s.records["a"]?.local?.ch == 2)
    await session.close()
  }
  // 內文還沒好就按目錄或畫線：好了以後要到那裡。
  @Test func jumpBeforeReadyIsKept() async throws {
    let (s, first, _) = try await talking()
    await first.close()
    let session = try await s.openReader("a")
    session.go(chapter: 2)
    await show(session)
    await wait { session.chapter == 2 }
    await wait { await self.visible(session).contains("燈塔旁") }
    await session.close()
    let mark = try s.addMark("a", selection: .init(ch: 0, start: 0, end: 4, quote: "天剛亮，"))
    let again = try await s.openReader("a")
    again.go(mark: mark)
    await show(again)
    await wait { again.chapter == 0 }
    await wait { await self.visible(again).contains("天剛亮") }
    await again.close()
  }
}
#endif

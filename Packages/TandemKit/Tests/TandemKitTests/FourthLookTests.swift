import Foundation
import Testing
import WebKit

@testable import TandemKit

// 複審 0f25574（畫線席）。同一份放進 b896ef8 與 0f25574 各跑一次。
extension PlaybackTests {
  private var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
  private func userReads(_ session: ReaderSession, ch: Int, off: Int, all: Double) throws {
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    bridge.received?(["user": true, "position": ["ch": ch, "off": off, "all": all, "at": Int(now)] as [String: Any]])
  }
  private func here(_ session: ReaderSession) async -> Int {
    (try? await session.webView.callAsyncJavaScript("return reader.currentPos().ch", contentWorld: .page) as? Int) ?? -1
  }
  private func look(_ what: String, _ s: LibraryStore, _ id: String = "a", _ session: ReaderSession? = nil) {
    let r = s.records[id]
    print("LOOK|\(what)|存下 章\(r?.local?.ch ?? -1) 秒\(r?.local?.sec ?? -1) 全\(r?.local?.all ?? -1)|問=\(r?.conflict != nil)|內文看過=\(session?.seen ?? -1)")
  }
  // 接上會記住的假伺服器再送，回傳別台那筆還在不在最上面
  private func kept(_ s: LibraryStore, _ remote: Position, _ id: String = "a") async throws -> Bool {
    let cloud = Cloud()
    try await cloud.put(JSONEncoder().encode(remote))
    s.fetch = { try await cloud.get($0) }
    s.put = { _, data in try await cloud.put(data) }
    s.env?.allowsWrites = true
    await s.flush()
    let top = try JSONDecoder().decode(Position.self, from: await cloud.get("/api/progress/" + id))
    return top.at == remote.at
  }

  // 洞一，換兩種失敗：那章的檔案不見了；別台的章號在這一版不存在
  @Test(arguments: ["檔案不見", "沒有這章"]) func cannotArrive(_ how: String) async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let ch = how == "檔案不見" ? 2 : 9
    if ch == 2 {
      let content = try #require(s.records["a"]?.bundle), root = try #require(s.env?.root)
      let file = try #require(content.url("/api/doc/a/2", root: root))
      try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("gone"))
    }
    let at = now + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":\#(ch),"off":5,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    try await Task.sleep(for: .seconds(2))
    let place = await here(session)
    try #require(place == 0)
    try userReads(session, ch: 0, off: 7, all: 0.01)
    look("到不了：\(how)，人在章\(place)", s, "a", session)
    let remote = try #require(s.records["a"]?.entry.progress)
    #expect(s.records["a"]?.conflict != nil)
    #expect(try await kept(s, remote), "別台那筆被蓋掉")
    await session.close()
  }

  @Test(arguments: [true, false]) func secondsAloneDoNotCountAsSeen(_ atOpen: Bool) async throws {
    let s = await store(["a": 1], voiced: [])
    let remote = Position(ch: 0, sec: 50, at: now + 60_000)
    if atOpen { s.update("a") { $0.entry.progress = remote } }
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    await server.set(progress: ["/api/progress/a": #"{"ch":0,"sec":50,"at":\#(remote.at)}"#])
    await s.checkRemote("a")
    try await Task.sleep(for: .milliseconds(500))
    #expect(session.seen < remote.at)
    try userReads(session, ch: 0, off: 30, all: 0.01)
    #expect(s.records["a"]?.conflict?.at == remote.at)
    #expect(try await kept(s, remote))
    await session.close()
  }

  @Test func supersededWithinSameChapterIsNotSeen() async throws {
    let words = String(repeating: "<p>第一段，這一章很長很長，要捲很久才會到底。</p>", count: 400)
    await server.set(spoken: [], pages: ["/api/doc/a/2": words])
    let s = await store(voiced: [])
    let session = try await s.openReader("a")
    session.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    await wait("內文好了") { session.isReady }
    // 遠端要去第 2 章的八成處。攔住第一次讀檔，先完成另一個去同章開頭的要求。
    _ = try await session.webView.callAsyncJavaScript("""
      const original = window.fetch
      window.fetch = async path => {
        if (String(path).endsWith('/api/doc/a/2')) {
          window.fetch = original
          await reader.jump(2, {frac:0}, null, false)
        }
        return original(path)
      }
      """, contentWorld: .page)
    let at = now + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"frac":0.8,"all":0.93,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("第 2 章開好了") { session.chapter == 2 }
    try await Task.sleep(for: .milliseconds(500))
    let first = try await session.webView.callAsyncJavaScript(
      "const m=document.querySelector('main');return m.scrollHeight>m.clientHeight && m.scrollTop===0", contentWorld: .page)
    try #require(first as? Bool == true)
    #expect(session.seen < at)
    try userReads(session, ch: 2, off: 10, all: 0.67)
    let remote = try #require(s.records["a"]?.entry.progress)
    #expect(s.records["a"]?.conflict?.at == at)
    #expect(try await kept(s, remote))
    await session.close()
  }

  // 別台是沒有字幕的聲音：只有秒數與百分比，沒有第幾個字。章號剛好跟這台同一章
  @Test func arrivingWithoutATextPlace() async throws {
    let words = "<p>" + (0..<400).map { "第\($0)段，這一章很長很長，要捲很久才會到底。" }.joined(separator: "</p><p>") + "</p>"
    await server.set(spoken: (0..<6).map { "第\($0)句" }, pages: ["/api/doc/a/0": words])
    let s = await store(["a": 1], voiced: [])
    let session = try await s.openReader("a")
    session.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 800)
    await wait("內文好了") { session.isReady }
    try await Task.sleep(for: .milliseconds(500))
    let at = now + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":0,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    try await Task.sleep(for: .seconds(1))
    let value = try await session.webView.callAsyncJavaScript(
      "const m=document.querySelector('main');return [m.scrollTop,m.scrollHeight-m.clientHeight].join('/')", contentWorld: .page)
    print("LOOK|只有秒數的位置|捲到/可捲 \(value ?? "?")|看過=\(session.seen == at)")
    try userReads(session, ch: 0, off: 30, all: 0.01)
    look("只有秒數的位置", s, "a", session)
    let remote = try #require(s.records["a"]?.entry.progress)
    // 真的捲到那裡就不必問；沒捲到就一定要問
    let parts = (value as? String ?? "").split(separator: "/").compactMap { Double($0) }
    let arrived = parts.count == 2 && abs(parts[0] / parts[1] - 0.83) < 0.02
    if !arrived {
      #expect(s.records["a"]?.conflict != nil, "人還在開頭，沒問")
      #expect(try await kept(s, remote), "別台那筆被蓋掉")
    }
    #expect(arrived, "有全書比例時應該真的移到對應的章內位置")
    #expect(session.seen == at && s.records["a"]?.conflict == nil, "確實到達後不再詢問")
    await session.close()
  }

  // 多問：已經看過別台的位置，那篇換了新版，再按「從這段開始唸」
  @Test func fromHereAfterNewVersionDoesNotAsk() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let at = now - 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("到了別台的位置") { session.chapter == 2 && session.seen == at }
    await server.set(books: ["a": 3, "c": 3])
    await server.set(voiced: ["a", "c"])
    await server.set(ids: ["b", "c"], moved: ["c": ["a"]])
    await s.refresh()
    await s.settle()
    try #require(s.currentID(for: "a") == "c" && s.records["c"]?.local == nil && s.records["c"]?.entry.progress?.at == at)
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    look("換新版後從這段唸", s, "c", session)
    #expect(s.records["c"]?.local != nil)
    #expect(s.records["c"]?.conflict == nil, "已經看過了還問")
    await session.close()
  }

  // 多問：這篇已經在迷你播放器裡（按過播放馬上暫停），內文才移到別台的位置，再從這段唸
  @Test func fromHereWhenAlreadyLoadedDoesNotAsk() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    s.playback.play("a")
    await wait("開始播") { s.playback.phase == .playing }
    s.playback.toggle()
    try #require(s.records["a"]?.local == nil)
    let at = now - 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("到了別台的位置") { session.chapter == 2 && session.seen == at }
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    look("已載入，從這段唸", s, "a", session)
    #expect(s.records["a"]?.conflict == nil, "已經看過了還問")
    await session.close()
  }

  // 多問：一般流程。到了、伺服器又回同一筆兩次、往下讀、從這段唸，都不該問
  @Test func ordinaryReadingNeverAsks() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let at = now - 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"sec":50,"all":0.83,"at":\#(at)}"#])
    async let one: Void = s.checkRemote("a")
    async let two: Void = s.checkRemote("a")
    _ = await (one, two)
    await wait("到了別台的位置") { session.chapter == 2 && session.seen == at }
    await s.checkRemote("a")
    try await Task.sleep(for: .milliseconds(500))
    try userReads(session, ch: 2, off: 9, all: 0.9)
    #expect(s.records["a"]?.conflict == nil)
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    look("一般流程", s, "a", session)
    #expect(s.records["a"]?.conflict == nil)
    await session.close()
  }

  // 多問：已經答過一次，接著從這段唸，不可以再問同一件事。答完先送或還沒送都要對
  @Test(arguments: [ConflictChoice.here, .there], [true, false]) func answeredOnceIsEnough(_ choice: ConflictChoice, _ sent: Bool) async throws {
    let s = await store()
    s.update("a") { $0.local = Position(ch: 0, off: 1, sec: 4, all: 0.07, at: now - 60_000) }
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let remote = Position(ch: 2, off: 5, sec: 50, all: 0.83, at: now - 1_000)
    s.update("a") { $0.entry.progress = remote }
    s.askIfNewer("a")
    try #require(s.records["a"]?.conflict != nil)
    session.resolve(choice)
    try await Task.sleep(for: .milliseconds(800))
    if sent {
      let cloud = Cloud(), old = s.fetch
      try await cloud.put(JSONEncoder().encode(remote))
      s.fetch = { $0.hasPrefix("/api/progress/") ? try await cloud.get($0) : try await old($0) }
      s.put = { _, data in try await cloud.put(data) }
      s.env?.allowsWrites = true
      await s.flush()
      try #require(await cloud.count == 2)
    }
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    await s.flush()
    look("答過\(choice)，先送=\(sent)", s, "a", session)
    #expect(s.records["a"]?.conflict == nil, "同一件事又問一次")
    await session.close()
  }
}

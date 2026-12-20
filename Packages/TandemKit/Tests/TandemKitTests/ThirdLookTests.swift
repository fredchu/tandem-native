import Foundation
import Testing
import WebKit

@testable import TandemKit

// 複審 b896ef8（畫線席）
extension PlaybackTests {
  private func verifyRemote(_ s: LibraryStore, at: Int64) async throws {
    let remote = try #require(s.records["a"]?.entry.progress)
    try #require(remote.at == at && s.records["a"]?.local != nil)
    let cloud = Cloud()
    try await cloud.put(JSONEncoder().encode(remote))
    s.fetch = { try await cloud.get($0) }
    s.put = { _, data in try await cloud.put(data) }
    s.env?.allowsWrites = true
    await s.flush()
    let data = try await cloud.get("/api/progress/a")
    #expect(try JSONDecoder().decode(Position.self, from: data) == remote)
    #expect(await cloud.count == 1)
    #expect(s.records["a"]?.conflict?.at == at)
  }

  // 另一台讀到別章，這台要移過去卻打不開那章：人還在原處，就不算看過，再讀要問
  @Test func failedArrivalIsNotSeen() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    await wait("內文好了") { session.isReady }
    let content = try #require(s.records["a"]?.bundle), root = try #require(s.env?.root)
    let file = try #require(content.url("/api/doc/a/2", root: root))
    try Data("壞掉".utf8).write(to: file)
    let at = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    try await Task.sleep(for: .seconds(2))
    let here = try await session.webView.callAsyncJavaScript("return reader.currentPos().ch", contentWorld: .page) as? Int
    print("LOOK|打不開那章|人在第 \(here ?? -1) 章|看過=\(session.seen)|另一台=\(at)")
    try #require(here == 0)
    bridge.received?(["user": true, "position": ["ch": 0, "off": 7, "all": 0.01, "at": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]])
    #expect(s.records["a"]?.conflict != nil, "沒到那裡也當成看過，不問就蓋掉")
    try await verifyRemote(s, at: at)
    await session.close()
  }

  @Test func supersededArrivalIsNotSeen() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    await wait("內文好了") { session.isReady }
    // 在第 2 章回來之前讓第 1 章先開完。直接從網頁換章，不靠原生 trips 擋掉舊回呼。
    _ = try await session.webView.callAsyncJavaScript("""
      const original = window.fetch
      window.fetch = async path => {
        if (String(path).endsWith('/api/doc/a/2')) {
          window.fetch = original
          await reader.jump(1, null, null, false)
        }
        return original(path)
      }
      """, contentWorld: .page)
    let at = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("第 1 章先開完") { session.chapter == 1 }
    try await Task.sleep(for: .milliseconds(500))
    #expect(session.seen < at)
    bridge.received?(["user": true, "position": ["ch": 1, "off": 7, "all": 0.4, "at": at + 1] as [String: Any]])
    try await verifyRemote(s, at: at)
    await session.close()
  }

  @Test func playFromHereAfterSeeingRemoteDoesNotAskAgain() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let at = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"off":5,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("真的到達") { session.chapter == 2 && session.seen == at }
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    #expect(s.records["a"]?.local != nil && s.records["a"]?.conflict == nil)
    await session.close()
  }

  @Test func playingFromOpenReaderDoesNotApproveLaterCatalogProgress() async throws {
    let s = await store()
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    s.update("a") { $0.local = Position(ch: 0, off: 1, sec: 4, all: 0.07, at: now - 60_000) }
    let session = try await s.openReader("a")
    await wait("內文好了") { session.isReady }
    let at = now - 1_000
    s.update("a") { $0.entry.progress = Position(ch: 2, sec: 50, all: 0.83, at: at) }
    try #require(session.chapter == 0 && session.seen < at && s.records["a"]?.conflict == nil)
    s.playback.play("a", at: 5)
    await wait("開始播") { s.playback.phase == .playing }
    fake.run(4)
    s.playback.toggle()
    #expect(s.records["a"]?.conflict?.at == at)
    try await verifyRemote(s, at: at)
    await session.close()
  }

  // 這台讀到開頭，書目說另一台讀到後面。按「從這段開始唸」，聲音沒去過那裡，要問。
  @Test(arguments: [5.0]) func playingFromHereIsNotSeeingThere(_ seconds: Double?) async throws {
    let s = await store()
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    s.update("a") {
      $0.local = Position(ch: 0, off: 1, sec: 4, all: 0.07, at: now - 60_000)
      $0.entry.progress = Position(ch: 2, sec: 50, all: 0.83, at: now - 1_000)
    }
    try #require(s.records["a"]?.conflict == nil && s.records["a"]?.baseAt == nil)
    let p = s.playback
    p.play("a", at: seconds)
    await wait("開始播") { p.phase == .playing }
    let from = p.elapsed
    fake.run(4)
    p.toggle()
    let r = try #require(s.records["a"])
    print("LOOK|從這段唸|指定 \(seconds ?? -1)|從 \(from) 秒開始|存下 \(r.local?.sec ?? -1)|問=\(r.conflict != nil)|基準=\(r.baseAt ?? -1)|另一台=\(now - 1_000)|問的那筆=\(r.conflict.map { "\($0.ch) \($0.sec ?? -1) \($0.at)" } ?? "無")|書目那筆=\(r.entry.progress.map { "\($0.ch) \($0.sec ?? -1) \($0.at)" } ?? "無")")
    #expect((r.conflict != nil) == (seconds != nil))
    try await verifyRemote(s, at: now - 1_000)
  }

  // A 篇的另一台時間很新，換到 B 篇從指定秒數唸：不可以沿用 A 的
  @Test func seenDoesNotLeakToTheNextItem() async throws {
    let s = await store(["a": 3, "b": 3])
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    s.update("a") { $0.entry.progress = Position(ch: 2, sec: 50, all: 0.83, at: now + 900_000) }
    let p = s.playback
    p.play("a")
    await wait("開始播 A") { p.phase == .playing }
    p.play("b", at: 5)
    await wait("開始播 B") { p.phase == .playing && p.itemID == "b" }
    await server.set(progress: ["/api/progress/b": #"{"ch":2,"sec":50,"all":0.83,"at":\#(now + 60_000)}"#])
    await s.checkRemote("b")
    fake.run(4)
    p.toggle()
    let r = try #require(s.records["b"])
    print("LOOK|換篇|B 存下 \(r.local?.sec ?? -1)|問=\(r.conflict != nil)")
    #expect(r.local != nil && r.conflict != nil)
  }
}

@MainActor struct RealUpgradeTests {
  // 手機資料副本試升級。只印數量
  @Test(.enabled(if: ProcessInfo.processInfo.environment["LOOK_COPY"] != nil)) func countsQuestions() async throws {
    let root = URL(filePath: ProcessInfo.processInfo.environment["LOOK_COPY"]!, directoryHint: .isDirectory)
    let s = LibraryStore(environment: TandemEnvironment(baseURL: URL(string: "http://localhost:1")!, root: root, allowsWrites: false))
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    try await s.open()
    let rows = Array(s.records.values)
    print("LOOK|升級|共 \(rows.count)|看得到 \(s.items.count)|有本機進度 \(rows.count { $0.local != nil })|待送 \(rows.count { $0.baseAt != nil })|要問 \(rows.count { $0.conflict != nil })|待送畫線 \(s.annotations.queue.pending.count)")
    for r in rows where r.conflict != nil { print("LOOK|問|這台 \(r.local?.all ?? -1)|另一台 \(r.conflict?.all ?? -1)|相差小時 \(Double((r.local?.at ?? 0) - (r.conflict?.at ?? 0)) / 3.6e6)") }
  }
}

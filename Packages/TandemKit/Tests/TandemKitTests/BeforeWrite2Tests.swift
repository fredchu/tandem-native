import Foundation
import GRDB
import Testing
import WebKit

@testable import TandemKit

// 複審 baa82a4 的五項之外，同一類、順著找到的情況
@MainActor struct BeforeWrite2Tests {
  let f = Fixture()
  let cloud = Cloud()
  func store() async -> LibraryStore {
    let s = f.store(player: FakePlayer())
    s.fetch = { [cloud] in try await cloud.get($0) }
    s.put = { [cloud] _, d in try await cloud.put(d) }
    await s.refresh()
    s.env?.allowsWrites = true
    return s
  }
  var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

  // 以前讀過、也送成功過。書目更新帶來另一台較新的位置，這台接著讀：要問，伺服器也不可以被蓋掉
  @Test func newerRemoteAfterDeliveryStillAsks() async throws {
    let s = await store()
    s.read("1", Position(ch: 0, off: 10, all: 0.1, at: now))
    await s.flush()
    try #require(s.records["1"]?.baseAt == nil && s.records["1"]?.conflict == nil)
    await cloud.other(83, 0.83, now + 60_000)
    await s.refresh()
    s.read("1", Position(ch: 0, off: 20, all: 0.2, at: now))
    #expect(s.records["1"]?.conflict?.all == 0.83)
    let before = await cloud.count
    await s.flush()
    #expect(await cloud.count == before)
  }

  // 只有這台在讀，送成功後一直往下讀：從頭到尾都不問
  @Test func readingOnAloneNeverAsks() async throws {
    let s = await store()
    for i in 1...4 {
      s.read("1", Position(ch: 0, off: i * 10, all: Double(i) / 10, at: now), observedAt: 0)
      #expect(s.records["1"]?.conflict == nil)
      await s.flush()
      await s.refresh()
      #expect(s.records["1"]?.conflict == nil && s.records["1"]?.baseAt == nil)
    }
    #expect(await cloud.count == 4)
  }

  // 剛送出、還沒確認就換版：新編號上看到的還是自己送的
  @Test func ownWriteIsStillOwnAfterReplacement() async throws {
    let s = await store()
    let sent = now
    s.update("1") {
      $0.baseAt = 0
      $0.sent = [sent]
      $0.local = Position(ch: 0, off: 50, all: 0.5, at: sent + 1)
    }
    s.fetch = { path in
      switch path {
      case "/api/library": Data(#"{"items":[{"id":"9","kind":"epub","title":"書","source":"書庫","added":1000,"progress":{"ch":0,"all":0.1,"at":\#(sent)}}]}"#.utf8)
      case "/api/item/9": Data(#"{"id":"9","movedFrom":["1"]}"#.utf8)
      case "/api/progress/9": Data(#"{"ch":0,"off":10,"all":0.1,"at":\#(sent)}"#.utf8)
      default: throw URLError(.notConnectedToInternet)
      }
    }
    s.env?.allowsWrites = false
    await s.refresh()
    try #require(s.records["9"]?.local?.off == 50)
    s.env?.allowsWrites = true
    await s.flush()
    #expect(s.records["9"]?.conflict == nil, "把自己換版前送的當成另一台")
  }

  // 升級那次沒存到，照樣能讀能存；下次打開仍是改好的基準
  @Test func failedUpgradeIsDoneAgainNextTime() async throws {
    let old = await store()
    old.env?.allowsWrites = false
    old.update("1") {
      $0.baseAt = 830
      $0.local = Position(ch: 0, off: 10, all: 0.1, at: 831)
    }
    let queue = try #require(old.disk?.queue)
    try await queue.write { try $0.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT, 'full'); END") }
    let full = f.store(player: FakePlayer())
    try await full.open()
    #expect(full.records["1"]?.baseAt == 0)
    try await queue.write { try $0.execute(sql: "DROP TRIGGER full") }
    let again = f.store(player: FakePlayer())
    try await again.open()
    #expect(again.records["1"]?.baseAt == 0 && again.records["1"]?.baseVerified == true)
    #expect(again.records["1"]?.local?.off == 10)
  }
}

extension PlaybackTests {
  private var now: Int { Int(Date().timeIntervalSince1970 * 1000) }
  private func user(_ all: Double) -> [String: Any] {
    ["user": true, "position": ["ch": 0, "off": Int(all * 700), "all": all, "sec": all * 60, "at": now] as [String: Any]]
  }

  // 第一次讀，畫面真的移到另一台的位置，再往下讀：已經看到了，不用問
  @Test func arrivingAtRemoteCountsAsSeen() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    let at = now + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":0,"off":2,"all":0.05,"at":\#(at)}"#])
    await s.checkRemote("a")
    await wait("內文好了") { session.isReady }
    await wait("移到另一台的位置") { session.seen == Int64(at) }
    bridge.received?(user(0.1))
    #expect(s.records["a"]?.conflict == nil && s.records["a"]?.local != nil)
    await session.close()
  }

  // 聲音先停在這裡，之後才知道另一台更新：再播一下也要問
  @Test func pausedPlayerSeesNewerRemote() async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait("開始播") { p.phase == .playing }
    p.toggle()
    try #require(s.records["a"]?.local == nil)
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"sec":50,"all":0.83,"at":\#(now + 60_000)}"#])
    await s.checkRemote("a")
    p.toggle()
    await wait("接著播") { p.phase == .playing }
    fake.run(4)
    p.toggle()
    #expect(s.records["a"]?.local != nil && s.records["a"]?.conflict != nil)
  }
}

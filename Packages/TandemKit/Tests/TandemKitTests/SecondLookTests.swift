import Foundation
import GRDB
import Testing
import WebKit

@testable import TandemKit

// 複審 baa82a4：用會記住進度與歷史的假伺服器，規則照網頁版 saveProgress（舊的擋 409、歷史留十筆）
actor Cloud {
  var rows = [[String: Any]]()  // 新的在前
  var historyDown = false, down = false
  func set(historyDown: Bool) { self.historyDown = historyDown }
  func set(down: Bool) { self.down = down }
  func other(_ off: Int, _ all: Double, _ at: Int64) { rows.insert(["ch": 0, "off": off, "all": all, "at": at], at: 0) }
  func put(_ data: Data) throws {
    let p = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    if let cur = rows.first, (cur["at"] as! NSNumber).int64Value > (p["at"] as! NSNumber).int64Value { throw HTTPFailure(code: 409) }
    rows.insert(p, at: 0)
  }
  var count: Int { rows.count }
  func get(_ path: String) throws -> Data {
    if down { throw URLError(.notConnectedToInternet) }
    if path == "/api/library" {
      var item: [String: Any] = ["id": "1", "kind": "epub", "title": "書", "source": "書庫", "added": 1000]
      if let p = rows.first { item["progress"] = ["ch": p["ch"]!, "all": p["all"]!, "at": p["at"]!] }
      return try JSONSerialization.data(withJSONObject: ["items": [item]])
    }
    if path.hasSuffix("/history") {
      if historyDown { throw URLError(.timedOut) }
      return try JSONSerialization.data(withJSONObject: rows)
    }
    if path.hasPrefix("/api/progress/") { return try JSONSerialization.data(withJSONObject: rows.first ?? [:]) }
    throw URLError(.notConnectedToInternet)
  }
}

@MainActor struct SecondLookTests {
  let f = Fixture()
  let cloud = Cloud()
  func store(writes: Bool = true) async -> LibraryStore {
    let s = f.store(player: FakePlayer())
    s.fetch = { [cloud] in try await cloud.get($0) }
    s.put = { [cloud] _, d in try await cloud.put(d) }
    await s.refresh()
    s.env?.allowsWrites = writes
    return s
  }
  var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
  func say(_ what: String, _ s: LibraryStore) {
    let r = s.records["1"]
    print("LOOK|\(what)|local=\(r?.local?.off ?? -1)|base=\(r?.baseAt ?? -1)|conflict=\(r?.conflict?.off ?? -1)/\(r?.conflict?.all ?? -1)")
  }

  // 一、只有這台在讀。送出成功、確認時斷線，書目更新後又往下讀：不可以問「另一台讀到別處」
  @Test func ownWriteIsNotAnotherDevice() async throws {
    let s = await store()
    s.read("1", Position(ch: 0, off: 10, all: 0.1, at: now))
    await cloud.set(historyDown: true)
    await s.flush()
    try #require(await cloud.count == 1)
    await s.refresh()
    try #require(s.records["1"]?.conflict == nil)
    s.read("1", Position(ch: 0, off: 50, all: 0.5, at: now))
    say("自己送的", s)
    #expect(s.records["1"]?.conflict == nil, "把自己剛送的當成另一台")
  }

  // 二、升級前手機與伺服器在同一個地方，但歷史裡有更早的位置：不可以拿舊歷史來問
  @Test func upgradeAtSamePlaceDoesNotAskAboutOldHistory() async throws {
    await cloud.other(5, 0.05, 500)
    await cloud.other(40, 0.4, 900)
    let old = await store(writes: false)
    old.update("1") {
      $0.baseAt = 900
      $0.local = Position(ch: 0, off: 40, all: 0.4, at: 901)
    }
    let s = f.store(player: FakePlayer())
    s.fetch = { [cloud] in try await cloud.get($0) }
    s.put = { [cloud] _, d in try await cloud.put(d) }
    try await s.open()
    try #require(s.records["1"]?.conflict == nil)
    s.env?.allowsWrites = true
    await s.flush()
    say("升級同位置", s)
    #expect(s.records["1"]?.conflict == nil, "拿很久以前的位置來問")
  }

  // 三、手機空間滿了（讀得到、寫不進去），有待送的舊紀錄：書櫃還是要打得開
  @Test func fullPhoneStillOpens() async throws {
    let old = await store(writes: false)
    old.update("1") {
      $0.baseAt = 830
      $0.local = Position(ch: 0, off: 10, all: 0.1, at: 831)
    }
    try await old.disk!.queue.write { db in
      try db.execute(sql: "CREATE TRIGGER full BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT, 'full'); END")
    }
    let s = f.store(player: FakePlayer())
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    try? await s.open()
    print("LOOK|滿了|開了=\(s.disk != nil)|\(s.items.count) 項")
    #expect(s.disk != nil && s.items.count == 1, "整個書櫃打不開")
  }

  // 偶發沒問：書目與假伺服器只給百分比時，差不到 0.1 個百分點就算同一處
  @Test(arguments: [(0.2002, false), (0.1992, false), (0.203, true), (0.197, true)])
  func nearlySamePercentIsSamePlace(_ all: Double, _ asks: Bool) async throws {
    let s = await store()
    s.update("1") { $0.baseAt = 0; $0.local = Position(ch: 0, off: 240, frac: 0.5, all: all, at: 10) }
    s.fetch = { _ in Data(#"{"ch":0,"frac":0.6,"all":0.2,"at":99}"#.utf8) }
    await s.checkRemote("1")
    #expect((s.records["1"]?.conflict != nil) == asks)
  }

  // 五、畫線已經對好新位置，重開後不可以又變成「待確認」
  @Test func alignedMarkStaysAligned() async throws {
    let s = f.store(player: FakePlayer())
    await s.refresh()
    let m = try s.addMark("1", selection: .init(ch: 0, start: 1, end: 3, quote: "內文"), note: "留下")
    var there = m
    there.item = "2"
    let server = ReaderMark(id: m.id, item: "2", ch: 0, start: 9, end: 11, quote: "內文", note: "留下", color: "line", updated: 1)
    let bytes = try JSONEncoder().encode([server])
    s.fetch = { _ in bytes }
    await s.refreshMarks("2", false)  // 新版先抓到，伺服器已對好
    s.update("1") { $0.successor = "2" }
    try s.moveMarks()
    let before = try #require(s.marks(for: "2").first)
    let again = f.store(player: FakePlayer())
    try await again.open()
    let after = try #require(again.marks(for: "2").first)
    print("LOOK|重開|前 start=\(before.start) 待確認=\(before.unresolved)|後 start=\(after.start) 待確認=\(after.unresolved)")
    #expect(!before.unresolved && !after.unresolved, "重開後又變成待確認")
  }
}

extension PlaybackTests {
  // 四、這台第一次讀這本。已經在捲了，才問到另一台更新的位置，接著存這台的：不可以不問就蓋掉。沒有任何存檔失敗
  @Test func firstReadSeesNewerRemote() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    bridge.received?(["scroll": "down"])
    let at = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
    bridge.received?(["user": true, "position": ["ch": 0, "off": 70, "all": 0.1, "sec": 6, "at": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]])
    await session.close()
    let r = try #require(s.records["a"])
    print("LOOK|第一次讀|local=\(r.local?.all ?? -1)|base=\(r.baseAt ?? -1)|另一台=\(at)|問=\(r.conflict != nil)")
    #expect(r.local == nil || r.conflict != nil, "別台比較新，不問就會蓋掉")
  }
}

import Foundation
import GRDB
import Testing
import WebKit

@testable import TandemKit

extension PlaybackTests {
  private func block(_ s: LibraryStore, _ on: Bool) async throws {
    let disk = try #require(s.disk)
    try await disk.queue.write { db in
      try db.execute(sql: on ? """
        CREATE TEMP TRIGGER rejectProgress BEFORE INSERT ON library
        WHEN NEW.id = 'a' BEGIN SELECT RAISE(ABORT, 'progress unavailable'); END
        """ : "DROP TRIGGER rejectProgress")
    }
  }
  // 另一台剛剛讀到很後面，伺服器的時間比這台晚。
  private func otherDevice(_ s: LibraryStore) async {
    let at = Int64(Date().timeIntervalSince1970 * 1000) + 60_000
    await server.set(progress: ["/api/progress/a": #"{"ch":2,"sec":50,"all":0.83,"at":\#(at)}"#])
    await s.checkRemote("a")
  }
  private func report(_ what: String, _ s: LibraryStore) {
    let r = s.records["a"]!
    print("SEAT|\(what)|local=\(r.local?.all ?? -1)|localAt-remoteAt=\((r.local?.at ?? 0) - (r.entry.progress?.at ?? 0))|base=\(r.baseAt ?? -1)|asks=\(r.conflict != nil)")
  }

  @Test(arguments: [false, true]) func seatReaderLateSave(_ fails: Bool) async throws {
    let s = await store()
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    if fails { try await block(s, true) }
    bridge.received?(["user": true, "position": ["ch": 0, "off": 70, "all": 0.1, "sec": 6, "at": Int(Date().timeIntervalSince1970 * 1000)] as [String: Any]])
    try #require((at(s) == nil) == fails)
    if fails { try await block(s, false) }
    await otherDevice(s)
    await session.close()
    report("reader fails=\(fails)", s)
    let r = try #require(s.records["a"])
    #expect(r.local == nil || r.conflict != nil, "別台比較新，不可以不問就蓋掉")
  }

  @Test(arguments: [false, true]) func seatPlayerLateSave(_ fails: Bool) async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait("開始播") { p.phase == .playing }
    if fails { try await block(s, true) }
    fake.run(4)
    p.toggle()
    try #require((at(s) == nil) == fails)
    if fails { try await block(s, false) }
    await otherDevice(s)
    p.stop()
    report("player fails=\(fails)", s)
    let r = try #require(s.records["a"])
    #expect(r.local == nil || r.conflict != nil, "別台比較新，不可以不問就蓋掉")
  }
}

@MainActor struct SeatMarkTests {
  let f = Fixture()
  @MainActor final class Remote { var mark: ReaderMark?; var log = [String]() }

  // 舊版清單一時讀不到，換版後又改了同一條。讀得到之後，舊操作不可以蓋掉新的。
  @Test(arguments: ["edit", "delete", "control", "edit-readonly", "delete-readonly"]) func seatOldWriteAfterNew(_ kind: String) async throws {
    let mark = ReaderMark(id: "same", item: "1", ch: 0, start: 0, end: 2, quote: "內文", note: "原本", color: "line", updated: 1000)
    let first = f.store(player: FakePlayer())
    await first.refresh()
    let bytes = try JSONEncoder().encode([mark])
    first.fetch = { _ in bytes }
    await first.refreshMarks("1", false)
    try first.editMark(mark, note: "第一次改")

    let s = f.store(player: FakePlayer())
    try await s.open()
    let disk = try #require(s.disk)
    try #require(s.update("1") { $0.successor = "2" })
    if kind != "control" {
      try await disk.queue.write { db in
        try db.execute(sql: "UPDATE meta SET data=? WHERE key='marks/1'", arguments: [Data("{}".utf8)])
      }
    }
    try s.moveMarks(skipUnreadable: true)
    let remote = Remote()
    remote.mark = mark
    remote.mark?.item = "2"
    s.fetch = { _ in try await MainActor.run { try JSONEncoder().encode(remote.mark.map { [$0] } ?? []) } }
    s.sendMark = { op in
      await MainActor.run {
        remote.log.append(op.delete ? "刪除" : op.mark.note ?? "無")
        remote.mark = op.delete ? nil : op.mark
        remote.mark?.item = "2"
      }
    }
    if kind != "control" { await s.refreshMarks("2", false) }
    let now = try #require(s.marks(for: "2").first)
    if kind.hasPrefix("delete") { try s.deleteMark(now) } else { try s.editMark(now, note: "第二次改") }
    let local = s.marks(for: "2").first?.note
    let readonly = kind.hasSuffix("readonly")
    if !readonly { s.env?.allowsWrites = true }
    await s.flush()
    if kind != "control" {
      let good = try JSONEncoder().encode([mark])
      try await disk.queue.write { db in try db.execute(sql: "UPDATE meta SET data=? WHERE key='marks/1'", arguments: [good]) }
    }
    try s.moveMarks(skipUnreadable: true)
    let afterMove = s.marks(for: "2").first?.note
    await s.flush()
    print("SEAT|marks \(kind)|改完=\(local ?? "沒有")|補搬後=\(afterMove ?? "沒有")|送出=\(remote.log)|伺服器=\(remote.mark?.note ?? "沒有")|手機=\(s.marks(for: "2").first?.note ?? "沒有")")
    if kind.hasPrefix("delete") {
      #expect((readonly || remote.mark == nil) && s.marks(for: "2").isEmpty, "刪掉的不可以復活")
    } else {
      #expect((readonly || remote.mark?.note == "第二次改") && s.marks(for: "2").first?.note == "第二次改")
    }
  }
}

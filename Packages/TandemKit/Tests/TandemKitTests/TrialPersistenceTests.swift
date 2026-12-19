import Foundation
import GRDB
import Testing
import WebKit

@testable import TandemKit

extension PlaybackTests {
  // 只擋這個測試書庫的進度寫入，讀取和其他資料表仍正常。
  private func blockProgress(_ s: LibraryStore, _ block: Bool) async throws {
    let disk = try #require(s.disk)
    try await disk.queue.write { db in
      try db.execute(sql: block ? """
        CREATE TEMP TRIGGER rejectProgress BEFORE INSERT ON library
        WHEN NEW.id = 'a' BEGIN SELECT RAISE(ABORT, 'progress unavailable'); END
        """ : "DROP TRIGGER rejectProgress")
    }
  }

  @Test func readerRetriesFailedProgressAtClose() async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait("假播放器就緒") { p.phase == .playing }
    fake.run(2)
    p.toggle()
    try #require(at(s)?.sec == 2)
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    let receive = try #require(bridge.received)
    try await blockProgress(s, true)
    // 直接送入停捲訊息，不開視窗、不依賴排版或計時器。
    receive(["user": true, "position": ["ch": 0, "off": 70, "all": 0.7, "sec": 14, "at": 1234] as [String: Any]])
    try #require(session.overall == 0.7)
    try #require(at(s)?.sec == 2)
    #expect(p.elapsed == 2, "進度還沒存成，暫停中的聲音應留在原位")
    try await blockProgress(s, false)
    await session.close()
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(at(reopened)?.off == 70, "不再捲動，離開時仍應補存最後位置")
  }

  @Test func playbackRetriesFailedSampleOnStop() async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait("假播放器就緒") { p.phase == .playing }
    try await blockProgress(s, true)
    fake.run(4)
    p.toggle()
    try #require(p.elapsed == 4 && p.phase == .paused)
    try #require(at(s)?.sec != 4)
    try await blockProgress(s, false)
    p.stop()
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(at(reopened)?.sec == 4, "暫停時存失敗，停止時應重試同一秒")
  }
}

// 暫時讓讀取失敗，原本的畫線資料保持完好。
@MainActor struct TrialMarkPersistenceTests {
  let f = Fixture()
  let selection = ReaderSelection(ch: 0, start: 0, end: 2, quote: "內文")

  @Test func failedPreparationCannotHidePendingNote() async throws {
    let server = Server()
    await server.set(ids: ["a"], pictures: [])
    let first = f.store(player: FakePlayer())
    first.fetch = { try await server.get($0) }
    await first.refresh()
    await first.settle()
    let original = try first.addMark("a", selection: selection, note: "離線備註")

    let s = f.store(player: FakePlayer())
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    try await s.open()
    let disk = try #require(s.disk)
    let book = try #require(await s.load("a", root: f.root))
    try #require(book.marksData == Data("[]".utf8))
    try #require(s.annotations.lists["a"] == nil)
    // 同一條 SQLite 連線用暫時檢視遮住 meta，只有取該篇畫線會發生整數溢位。
    try await disk.queue.write { db in
      try db.execute(sql: """
        CREATE TEMP VIEW meta AS SELECT key,
          CASE WHEN key = 'marks/a' THEN abs(-9223372036854775808) ELSE data END AS data
          FROM main.meta
        """)
    }
    #expect(throws: DatabaseError.self) { _ = try disk.read("marks/a") as [ReaderMark]? }
    s.prepareMarks("a", book)
    #expect(s.annotations.lists["a"] == nil, "讀取失敗不能把內容包的空清單當作本機畫線")
    try await disk.queue.write { try $0.execute(sql: "DROP VIEW temp.meta") }
    let before: [ReaderMark]? = try disk.read("marks/a")
    try #require(before == [original])
    let second = try s.addMark("a", selection: ReaderSelection(ch: 0, start: 3, end: 5, quote: "第二"))
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(reopened.marks(for: "a") == [original, second], "讀取恢復後新增畫線，第一條備註也要留在磁碟上")
  }
}

extension TrialMarkPersistenceTests {
  // 仍是有效 JSON，但新版多包一層。舊版無法解碼時，不得改寫原始位元組或待送清單。
  private func checkUnreadableList(
    _ action: (LibraryStore, ReaderMark) async throws -> Void
  ) async throws {
    let first = f.store(player: FakePlayer())
    await first.refresh()
    let mark = try first.addMark("1", selection: selection, note: "離線備註")
    let original = try JSONEncoder().encode(["marks": [mark]])
    let disk = try #require(first.disk)
    try await disk.queue.write { db in
      try db.execute(sql: "UPDATE meta SET data=? WHERE key='marks/1'", arguments: [original])
    }
    let s = f.store(player: FakePlayer())
    try await s.open()
    try #require(s.annotations.lists["1"] == nil)
    #expect(throws: DecodingError.self) { _ = try disk.read("marks/1") as [ReaderMark]? }
    let queueBefore: MarkQueue = try #require(try disk.read("markQueue"))
    try await action(s, mark)
    let after = try await disk.queue.read { db in
      try Data.fetchOne(db, sql: "SELECT data FROM meta WHERE key='marks/1'")
    }
    #expect(after == original, "不可覆蓋無法解碼的原始畫線")
    let queueAfter: MarkQueue = try #require(try disk.read("markQueue"))
    #expect(queueAfter.pending.map(\.mark) == queueBefore.pending.map(\.mark))
    #expect(s.annotations.lists["1"] == nil)
  }

  @Test func unreadableListBlocksAdd() async throws {
    try await checkUnreadableList { s, _ in
      #expect(throws: (any Error).self) { try s.addMark("1", selection: selection) }
    }
  }

  @Test func unreadableListBlocksDelete() async throws {
    try await checkUnreadableList { s, mark in
      #expect(throws: (any Error).self) { try s.deleteMark(mark) }
    }
  }

  @Test func unreadableListBlocksRefresh() async throws {
    try await checkUnreadableList { s, _ in
      s.fetch = { _ in Data("[]".utf8) }
      await s.refreshMarks("1", false)
    }
  }

  @Test func unreadableListBlocksMove() async throws {
    try await checkUnreadableList { s, _ in
      try #require(s.update("1") { $0.successor = "2" })
      // 允許丟錯或跳過，以交易後的磁碟內容判定。
      try? s.moveMarks()
      let destination: [ReaderMark]? = try s.disk?.read("marks/2")
      #expect(destination == nil)
    }
  }
}

import Synchronization

extension PlaybackTests {
  @Test func probeStaleClose() async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(2)
    p.toggle()
    try #require(at(s)?.sec == 2)
    let session = try await s.openReader("a")
    let bridge = try #require(session.webView.navigationDelegate as? LocalReader)
    try await blockProgress(s, true)
    bridge.received?(["user": true, "position": ["ch": 0, "off": 70, "all": 0.7, "sec": 14, "at": 1234] as [String: Any]])
    try #require(at(s)?.sec == 2 && session.overall == 0.7)
    try await blockProgress(s, false)
    p.toggle()
    await wait { p.phase == .playing }
    fake.run(4)
    p.toggle()
    try #require(at(s)?.sec == 6)
    await session.close()
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(at(reopened)?.sec == 6)
    #expect(p.elapsed == 6)
  }

  @Test func probeRetryRate() async throws {
    let s = await store()
    let p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    let n = Mutex(0)
    let disk = try #require(s.disk)
    try await disk.queue.write { db in
      db.add(function: DatabaseFunction("attempted", argumentCount: 0) { _ in
        n.withLock { $0 += 1 }
        return 1
      })
      try db.execute(sql: "CREATE TEMP TRIGGER countRetries BEFORE INSERT ON library WHEN NEW.id='a' BEGIN SELECT attempted(); SELECT RAISE(ABORT,'full'); END")
    }
    try await Task.sleep(for: .milliseconds(10200))
    fake.run(2)
    let count = n.withLock { $0 }
    #expect(count == 1)
  }
}

extension TrialMarkPersistenceTests {

  @Test func probeLostEdit() async throws {
    let first = f.store(player: FakePlayer())
    await first.refresh()
    let mark = ReaderMark(id: "same", item: "1", ch: 0, start: 0, end: 2, quote: "內文", note: "舊版備註", color: "line", updated: 1000)
    let initial = try JSONEncoder().encode([mark])
    first.fetch = { _ in initial }
    await first.refreshMarks("1", false)
    try first.editMark(mark, note: "新版備註")
    let s = f.store(player: FakePlayer())
    try await s.open()
    let disk = try #require(s.disk)
    try #require(s.update("1") { $0.successor = "2" })
    try await disk.queue.write { db in
      try db.execute(sql: "CREATE TEMP VIEW meta AS SELECT key, CASE WHEN key='marks/1' THEN abs(-9223372036854775808) ELSE data END AS data FROM main.meta")
    }
    #expect(throws: DatabaseError.self) { try s.moveMarks() }
    try await disk.queue.write { try $0.execute(sql: "DROP VIEW temp.meta") }
    var remote = mark
    remote.item = "2"
    remote.note = "舊版備註"

    let bytes = try JSONEncoder().encode([remote])
    s.fetch = { _ in bytes }
    await s.refreshMarks("2", false)
    try s.moveMarks()
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(reopened.marks(for: "2").first?.note == "新版備註")
    #expect(reopened.marks(for: "1").isEmpty)
    #expect(reopened.annotations.queue.pending.first?.mark.note == "新版備註")
  }
}

extension TrialMarkPersistenceTests {
  @Test func offlineDeletionStaysDeleted() async throws {
    let s = f.store(player: FakePlayer())
    await s.refresh()
    let mark = try s.addMark("1", selection: selection)
    try s.deleteMark(mark)
    var remote = mark
    remote.item = "2"
    let bytes = try JSONEncoder().encode([remote])
    s.fetch = { _ in bytes }
    await s.refreshMarks("2", false)
    try #require(s.marks(for: "2") == [remote])
    try #require(s.update("1") { $0.successor = "2" })
    try s.moveMarks()
    let reopened = f.store(player: FakePlayer())
    try await reopened.open()
    #expect(reopened.marks(for: "2").isEmpty)
    #expect(reopened.annotations.queue.pending.last?.delete == true)
  }
}

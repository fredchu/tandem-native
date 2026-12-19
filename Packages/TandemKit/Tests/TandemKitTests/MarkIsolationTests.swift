import Foundation
import GRDB
import Testing

@testable import TandemKit

@MainActor struct MarkIsolationTests {
  let f = Fixture()
  let selection = ReaderSelection(ch: 0, start: 0, end: 2, quote: "內文")

  private func reopen() async throws -> LibraryStore {
    let first = f.store()
    await first.refresh()
    for id in ["1", "2", "1", "3"] {
      try first.addMark(id, selection: selection)
    }
    let disk = try #require(first.disk)
    try await disk.queue.write { db in
      try db.execute(sql: "UPDATE meta SET data=? WHERE key='marks/1'", arguments: [Data("{}".utf8)])
    }
    let s = f.store()
    try await s.open()
    return s
  }

  @Test func oneBadListDoesNotBlockCatalog() async throws {
    let s = try await reopen()
    let before = s.status.lastSuccess
    await f.demo.set(Array(3...31), moved: ["1", "2"])
    await s.refresh()
    #expect(s.status.lastSuccess != before)
    #expect(s.records["1"]?.successor == "31")
    #expect(s.marks(for: "31").count == 1)
    #expect(s.annotations.queue.pending.map(\.mark.item) == ["1", "31", "1", "3"])
  }

  @Test(arguments: [true, false])
  func settingsSurviveBadMarks(_ local: Bool) async throws {
    let s = try await reopen()
    let server = Server()
    await server.set(ids: ["1", "4"], pictures: [])
    s.fetch = { try await server.get($0) }
    await s.refresh()
    await s.settle()
    let id = local ? "1" : "4"
    var book = try #require(await s.load(id, root: f.root))
    book.marksData = Data("{".utf8)
    s.fetch = { path in
      Data((path.hasPrefix("/api/settings/") ? #"{"s2t":false}"# : "[]").utf8)
    }
    s.prepareMarks(id, book)
    #expect(s.annotations.lists[id] == (local ? nil : []))
    for _ in 0..<300 {
      if s.annotations.settings.values[id] != nil && (local || s.annotations.revisions[id] != nil) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(s.annotations.settings.values[id] == false)
    #expect((s.annotations.revisions[id] == nil) == local)
    #expect(s.annotations.lists[id] == (local ? nil : []))
  }

  @Test func skipOnlyUnreadableWrites() async throws {
    let s = try await reopen()
    let original = s.annotations.queue.pending.map(\.mark)
    var sent = [ReaderMark]()
    s.sendMark = { sent.append($0.mark) }
    s.env?.allowsWrites = true
    await s.flush()
    #expect(sent == [original[1], original[3]])
    let next = f.store()
    try await next.open()
    #expect(next.annotations.queue.pending.map(\.mark) == [original[0], original[2]])
  }
}

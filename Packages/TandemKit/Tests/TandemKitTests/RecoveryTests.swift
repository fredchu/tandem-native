import Foundation
import GRDB
import Observation
import Synchronization
import Testing

@testable import TandemKit

@MainActor struct RecoveryTests {
  let f = Fixture()
  @Test func corruptRowAndOldSchemaDoNotLosePending() async throws {
    let s = f.store()
    await s.refresh()
    s.setPinned("2", true)
    s.markFinished("2")
    try await s.disk?.queue.write { db in
      try db.execute(sql: "UPDATE library SET data=x'FF' WHERE id='1'")
      let data = try Data.fetchOne(db, sql: "SELECT data FROM library WHERE id='2'")!
      var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
      for k in ["visible", "dead", "images", "text"] { json[k] = nil }
      try db.execute(
        sql: "UPDATE library SET data=? WHERE id='2'",
        arguments: [try JSONSerialization.data(withJSONObject: json)])
    }
    let next = f.store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.isLoaded && next.items.count == 29)
    #expect(next.items.first(where: { $0.id == "2" })?.pinned == true)
    #expect(next.status.pendingWrites == 1)
    next.fetch = { [demo = f.demo] in try await demo.get($0) }
    await next.refresh()
    #expect(next.items.count == 30)
  }
  @Test func inaccessibleDatabaseStopsLoading() async throws {
    try Data([1]).write(to: f.root)
    let s = f.store()
    await s.refresh()
    #expect(s.isLoaded)
    #expect(s.status.link == .serverError)
    #expect(try Data(contentsOf: f.root) == Data([1]))
  }
  @Test func serverFailureIsNotOffline() async {
    let s = f.store()
    s.fetch = { _ in throw HTTPFailure(code: 503) }
    await s.refresh()
    #expect(s.status.link == .serverError)
    s.fetch = { _ in Data("bad".utf8) }
    await s.refresh()
    #expect(s.status.link == .serverError)
  }
  @Test func malformedRemoteRowsKeepKnownIDs() async {
    let s = f.store()
    await s.refresh()
    s.fetch = { _ in
      Data(
        #"{"items":[{"id":"1","kind":"new"},{"id":"2","added":null},{"id":"3","kind":"md","title":"新版","added":2000,"source":"來源"}]}"#
          .utf8)
    }
    await s.refresh()
    #expect(Set(s.items.map(\.id)) == ["1", "2", "3"])
    #expect(s.items.first(where: { $0.id == "3" })?.title == "新版")
  }
}

extension RecoveryTests {
  @Test func currentIDFollowsChainAcrossRelaunch() async {
    let s = f.store()
    await f.demo.set([1])
    await s.refresh()
    await f.demo.set([2], moved: ["1"])
    await s.refresh()
    await f.demo.set([3], moved: ["2"])
    await s.refresh()
    let next = f.store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.currentID(for: "1") == "3")
    #expect(next.currentID(for: "2") == "3")
  }
  @Test func currentIDReturnsInputWhenUnknown() {
    #expect(f.store().currentID(for: "unknown") == "unknown")
  }
}

extension RecoveryTests {
  @Test func realDemoLibraryDecodes() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
    else { return }
    let url = URL(string: "http://127.0.0.1:\(port)/api/library")!
    let (data, _) = try await URLSession.shared.data(from: url)
    let catalog = try JSONDecoder().decode(Catalog.self, from: data)
    #expect(catalog.items.count >= 30)
    #expect(catalog.rejected.isEmpty)
    #expect(catalog.items.contains { $0.kind == .epub && $0.audio != nil })
    #expect(catalog.items.contains { $0.kind == .audio })
  }
  @Test func newerServerWinsAfterDelivery() async throws {
    let s = f.store()
    await s.refresh()
    s.update("1") {
      $0.local = Position(ch: 0, all: 0.2, at: 100)
      $0.entry.progress = Position(ch: 0, all: 0.8, at: 200)
    }
    #expect(s.items.first?.progress == 0.8)
  }
  @Test func oneMissingDetailDoesNotBlockOthers() async {
    let s = f.store()
    await s.refresh()
    await f.demo.set(Array(2...32))
    s.fetch = { [demo = f.demo] path in
      if path == "/api/item/31" { throw HTTPFailure(code: 404) }
      return try await demo.get(path)
    }
    await s.refresh()
    #expect(s.items.contains { $0.id == "32" })
  }
  @Test func unchangedLibrarySkipsWrites() async throws {
    let s = f.store()
    await f.demo.set(Array(1...1539))
    await s.refresh()
    try await s.disk?.queue.write { db in
      try db.execute(
        sql:
          "CREATE TEMP TRIGGER noRewrite BEFORE INSERT ON library BEGIN SELECT RAISE(ABORT,'書目不應重寫'); END"
      )
    }
    let changed = Mutex(false)
    _ = withObservationTracking {
      s.items
    } onChange: {
      changed.withLock { $0 = true }
    }
    await s.refresh()
    #expect(s.status.link == .online)
    #expect(!changed.withLock { $0 })
    // 開一個獨立的程式來量。全套一起跑時，別的測試也在排主執行緒，量到的是在等它們。
    #if os(macOS)
      await #expect(processExitsWith: .success) { [root = f.root.path as String] in
        let cold = await LibraryStore(environment: .init(
          baseURL: URL(string: "http://127.0.0.1")!, root: URL(fileURLWithPath: root), allowsWrites: false))
        await MainActor.run { cold.fetch = { _ in throw URLError(.notConnectedToInternet) } }
        let start = Date()
        await cold.refresh()
        let count = await cold.items.count
        #expect(count == 1539 && Date().timeIntervalSince(start) < 1)
      }
    #endif
  }
}

@Test func stableShrinkNeedsSevenDays() throws {
  let disk = try Disk(
    root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
  let now = Date()
  #expect(try disk.pausesRemoval(["1"], previous: 3, now: now))
  #expect(try disk.pausesRemoval(["1"], previous: 3, now: now.addingTimeInterval(604799)))
  #expect(try !disk.pausesRemoval(["1"], previous: 3, now: now.addingTimeInterval(604800)))
}

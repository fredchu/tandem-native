import Foundation
import GRDB
import Testing

@testable import TandemKit

// 開資料庫失敗時，釘選與待送的改動不可以看起來不見。
@MainActor struct OpeningTests {
  let f = Fixture()
  func prepared() async throws {
    let s = f.store()
    await s.refresh()
    await s.settle()
    s.setPinned("2", true)
    s.markFinished("2")
    await s.settle()
  }
  func check(_ s: LibraryStore) {
    #expect(s.items.count == 30 && s.status.pendingWrites == 1)
    #expect(s.items.first { $0.id == "2" }?.pinned == true)
  }
  // 別的連線正在寫：排隊等它寫完，不是馬上放棄。
  @Test func waitsForAnotherWriter() async throws {
    try await prepared()
    let other = try DatabaseQueue(path: f.root.appendingPathComponent("library.sqlite").path)
    let (holding, ready) = AsyncStream<Void>.makeStream()
    let writer = Task.detached {
      try other.inTransaction(.exclusive) { _ in
        ready.finish()
        Thread.sleep(forTimeInterval: 0.3)
        return .commit
      }
    }
    for await _ in holding {}
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await s.refresh()
    check(s)
    try await writer.value
  }
  // 一個設定壞掉，用預設值；書櫃與待送的照常。
  @Test func brokenSettingDoesNotHideLibrary() async throws {
    try await prepared()
    let db = try DatabaseQueue(path: f.root.appendingPathComponent("library.sqlite").path)
    try await db.write {
      try $0.execute(sql: "INSERT OR REPLACE INTO meta VALUES ('policy', x'FF'), ('sync', x'FF')")
    }
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await s.refresh()
    check(s)
    #expect(s.policy == StoragePolicy())
  }
  // 這次開不了，好了以後自己接上，不必等使用者做什麼。
  @Test func reopensByItself() async throws {
    try await prepared()
    let away = f.root.appendingPathExtension("away")
    try FileManager.default.moveItem(at: f.root, to: away)
    try Data([1]).write(to: f.root)
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await s.refresh()
    #expect(s.items.isEmpty && s.status.link == .serverError)
    try FileManager.default.removeItem(at: f.root)
    try FileManager.default.moveItem(at: away, to: f.root)
    for _ in 0..<500 where s.items.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    check(s)
  }
  // 第一個畫面搭好之前，書櫃就要在。中間沒有任何 await。
  @Test func shelfIsThereBeforeFirstFrame() async throws {
    try await prepared()
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    s.openEarly()
    s.finishEarly(within: 5)
    #expect(s.isLoaded)
    check(s)
    await s.refresh()
    check(s)
  }
  // 資料庫被佔住：只等一下下就放手，之後照平常的路自己接上。
  @Test func earlyOpeningNeverHangs() async throws {
    try await prepared()
    let other = try DatabaseQueue(path: f.root.appendingPathComponent("library.sqlite").path)
    let (holding, ready) = AsyncStream<Void>.makeStream()
    let (done, finish) = AsyncStream<Void>.makeStream()
    let writer = Task.detached {
      try other.inTransaction(.exclusive) { _ in
        ready.finish()
        let wait = DispatchSemaphore(value: 0)
        Task { for await _ in done {}; wait.signal() }
        wait.wait()
        return .commit
      }
    }
    for await _ in holding {}
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    s.openEarly()
    s.finishEarly(within: 0.05)
    #expect(!s.isLoaded && s.items.isEmpty)
    async let opened: Void = s.refresh()
    finish.finish()
    await opened
    check(s)
    try await writer.value
  }
}

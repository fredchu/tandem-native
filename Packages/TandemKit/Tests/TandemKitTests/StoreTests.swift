import Foundation
import Testing

@testable import TandemKit

actor Demo {
  var ids = Array(1...30)
  var moved = [String]()
  func set(_ ids: [Int], moved: [String] = []) {
    self.ids = ids
    self.moved = moved
  }
  func get(_ path: String) throws -> Data {
    if path.hasPrefix("/api/item/") {
      return try JSONEncoder().encode(["movedFrom": moved])
    }
    guard path == "/api/library" else { throw URLError(.notConnectedToInternet) }
    let rows: [[String: Any]] = ids.map {
      ["id": String($0), "kind": "epub", "title": "書", "source": "書庫", "added": 1000]
    }
    return try JSONSerialization.data(withJSONObject: ["items": rows])
  }
}

// 限時的項目要在獨立的程式裡量。全套一起跑時，別的測試也在排主執行緒，量到的是在等它們。
@MainActor func opensOffline(_ root: String, count: Int, within seconds: Double) async {
  let s = LibraryStore(environment: .init(
    baseURL: URL(string: "http://127.0.0.1:1")!, root: URL(fileURLWithPath: root), allowsWrites: false))
  s.fetch = { _ in throw URLError(.notConnectedToInternet) }
  let start = Date()
  s.start()
  while !s.isLoaded, Date().timeIntervalSince(start) < 20 { try? await Task.sleep(for: .milliseconds(2)) }
  let took = Date().timeIntervalSince(start)
  print("開書櫃 \(s.items.count) 項：\(took) 秒")
  #expect(s.isLoaded && s.items.count == count)
  #expect(took < seconds)
}

@MainActor
struct Fixture {
  let demo = Demo()
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var env: TandemEnvironment {
    .init(baseURL: URL(string: "http://127.0.0.1:1")!, root: root, allowsWrites: false)
  }
  func store(player: (any SoundPlayer)? = nil) -> LibraryStore {
    let store = LibraryStore(environment: env, player: player)
    store.fetch = { [demo] in try await demo.get($0) }
    store.fetchOutside = { _ in throw URLError(.cannotFindHost) }  // 測試不可以連到真的外站
    return store
  }
}
@MainActor struct StoreTests {
  let f = Fixture()
  @Test func emptyLibraryKeepsOldItems() async {
    let s = f.store()
    await s.refresh()
    await f.demo.set([])
    await s.refresh()
    #expect(s.items.count == 30)
  }
  @Test func shrinkOver20PercentPausesDeletion() async throws {
    let s = f.store()
    await s.refresh()
    let dir = f.root.appendingPathComponent("content/30")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Data([1]).write(to: dir.appendingPathComponent("test"))
    await f.demo.set(Array(1...20))
    await s.refresh()
    #expect(s.items.count == 20)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("test").path))
  }
  @Test func firstSyncUsesAddedAsFirstSeen() async {
    let s = f.store()
    await s.refresh()
    #expect(s.items.first?.firstSeen == Date(timeIntervalSince1970: 1))
  }
  @Test func laterItemsUseArrivalTime() async {
    let s = f.store()
    await s.refresh()
    await f.demo.set(Array(1...31))
    let now = Date()
    await s.refresh()
    #expect((s.items.last?.firstSeen ?? .distantPast) >= now)
  }
  @Test func replacedIdMovesPinAndPending() async {
    let s = f.store()
    await s.refresh()
    s.setPinned("1", true)
    s.markFinished("1")
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    #expect(s.items.last?.pinned == true)
    #expect(s.items.last?.progress == 1)
    #expect(s.status.pendingWrites == 1)
  }
  @Test func loadsFromDiskWithoutNetwork() async throws {
    await f.store().refresh()
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    s.start()
    for _ in 0..<2000 where !s.isLoaded { try await Task.sleep(for: .milliseconds(5)) }
    #expect(s.isLoaded && s.items.count == 30)
    #if os(macOS)
      await #expect(processExitsWith: .success) { [root = f.root.path as String] in
        await opensOffline(root, count: 30, within: 1)
      }
    #endif
  }
}

import Foundation
import GRDB
import Testing

@testable import TandemKit

// 兩件事撞在一起：一件還在等，另一件先做完了。
@MainActor struct RaceTests {
  let server = Server()
  let f = Fixture()
  func store() -> LibraryStore {
    let s = f.store()
    s.fetch = { [server] in try await server.get($0) }
    return s
  }
  // 存好一遍再重開，像真的冷啟動。
  func reopened() async -> LibraryStore {
    let first = store()
    first.wifi = true
    first.setPolicy(.init(images: .all))
    _ = await first.backgroundUpdate()
    return store()
  }
  func openable(_ s: LibraryStore, _ id: String) async {
    #expect(s.records[id]?.bundle?.valid(root: f.root) == true && s.items.first { $0.id == id }?.text == .complete)
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await #expect(throws: Never.self) { try await s.openReader(id).close() }
  }
  func onDisk(_ id: String) throws -> TandemKit.Record? {
    try Disk(root: f.root).queue.read {
      try Data.fetchOne($0, sql: "SELECT data FROM library WHERE id=?", arguments: [id])
    }.map { try JSONDecoder().decode(TandemKit.Record.self, from: $0) }
  }
  func files(_ folder: String) -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: f.root.appendingPathComponent(folder).path).count) ?? 0
  }

  // 1. 開機檢查還拿著舊的檔名，這篇剛好重新核對、換了檔名：不可以當成壞掉。
  @Test func recheckedArticleIsNotMistakenForBroken() async throws {
    let s = await reopened()
    s.pause = {
      guard $0 == "check" else { return }
      s.pause = nil
      await s.cache("a")
    }
    try await s.open()
    await s.settle()
    await openable(s, "a")
  }
  // 真的壞掉的照樣要抓出來，就算檢查途中別的欄位變了。
  @Test func brokenArticleIsStillFound() async throws {
    let first = await reopened()
    try await first.open()
    let bundle = try #require(first.records["a"]?.bundle)
    try FileManager.default.removeItem(at: try #require(bundle.url("/api/md/a", root: f.root)))
    let s = store()
    s.pause = { if $0 == "check" { s.update("a") { $0.bundle?.checked = .distantPast } } }
    try await s.open()
    await s.settle()
    #expect(s.records["a"]?.bundle == nil && s.records["a"]?.text == .queued)
    #expect(s.items.first { $0.id == "b" }?.text == .complete)
  }
  // 圖剛被清掉讓出空間：檢查的舊結果不可以把「沒有圖」改成「有一部分」。
  @Test func evictedPicturesStayEvicted() async throws {
    let s = await reopened()
    s.pause = {
      guard $0 == "check" else { return }
      s.setPolicy(.init(images: .all, limitBytes: 0))
      await s.evict()
    }
    try await s.open()
    await s.settle()
    #expect(s.records["a"]?.images == LocalState.none && s.records["a"]?.text == .complete)
  }
  // 2. 打開時正在讀舊版，背景剛好換成新版：要開新版，不可以把新版當壞檔丟掉。
  @Test func openingWhileNewVersionArrives() async throws {
    let s = await reopened()
    try await s.open()
    await s.settle()
    let old = s.records["a"]?.bundle?.folder
    await server.set(text: "<p>新版的內文</p>", image: Data(count: 1000))
    s.pause = {
      guard $0 == "load" else { return }
      s.pause = nil
      await s.cache("a")
      s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    }
    let session = try await s.openReader("a")
    await session.close()
    #expect(s.records["a"]?.bundle?.folder != old)
    await openable(s, "a")
  }
  // 3. 更新書目正要寫進資料庫，人剛好釘選、留下進度：資料庫裡任何時候都不可以變回舊的。
  @Test func savingLibraryNeverRollsBackTheReader() async throws {
    let s = await reopened()
    try await s.open()
    await s.settle()
    await server.set(ids: ["b", "a", "c"])
    s.pause = {
      guard $0 == "save" else { return }
      s.pause = nil
      s.setPinned("a", true)
      s.read("a", Position(ch: 0, off: 5, all: 0.5, at: 900))
    }
    var seen: TandemKit.Record?
    s.beforePublish = { seen = try? onDisk("a") }  // App 如果在這一刻被收掉，重開看到的就是這個
    s.update("a") { $0.visible = false }  // 讓這次更新一定要寫 a
    await s.refresh()
    #expect(seen?.pinned == true && seen?.local?.off == 5)
    await s.settle()
    let last = try onDisk("a")
    #expect(last?.pinned == true && last?.local?.off == 5 && last?.visible == true)
    #expect(s.items.map(\.id) == ["b", "a", "c"])
  }
  // 換了識別碼的那一篇也一樣：舊的剛有新進度，就不可以先把「已經搬走」寫進去。
  @Test func movedItemIsSavedTogether() async throws {
    let s = await reopened()
    try await s.open()
    await s.settle()
    await server.set(ids: ["b", "c"], moved: ["c": ["a"]])
    s.pause = {
      guard $0 == "save" else { return }
      s.pause = nil
      s.read("a", Position(ch: 0, off: 5, all: 0.5, at: 900))
    }
    var old: TandemKit.Record?, new: TandemKit.Record?
    s.beforePublish = { old = try? onDisk("a"); new = try? onDisk("c") }
    await s.refresh()
    #expect(new?.local?.off == 5 || old?.local?.off == 5 && new == nil)
    await s.settle()
    #expect(try onDisk("c")?.local?.off == 5)
  }
  // 5. 送出後還在核對，人剛好選了「用這台的」：晚到的核對不可以讓同一個衝突再跳出來。
  @Test(arguments: ["put", "history"]) func settledConflictStaysSettled(_ moment: String) async throws {
    let s = await reopened()
    try await s.open()
    await s.settle()
    s.env?.allowsWrites = true
    let remote = Position(ch: 0, off: 90, all: 0.9, at: 1500)
    let mine = Position(ch: 0, off: 10, all: 0.1, at: 1000)
    s.update("a") { $0.baseAt = 500; $0.local = mine }
    let world = World()
    let choose: @MainActor () -> Void = {
      guard world.now?.at == 1000 else { return }
      world.now = remote
      s.update("a") { $0.conflict = remote }
      s.choose("a", .here)
    }
    s.put = { _, body in
      let p = try JSONDecoder().decode(Position.self, from: body)
      if let now = world.now, now.at > p.at { throw HTTPFailure(code: 409) }
      world.now = p
      world.all.insert(p, at: 0)
      if moment == "put" { choose() }
    }
    s.fetch = { path in
      try await MainActor.run {
        if path.hasSuffix("/history") {
          let old = world.all
          if moment == "history" { choose() }
          return try JSONEncoder().encode(old)
        }
        if path.contains("/progress/") { return try world.now.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8) }
        return Data("[]".utf8)
      }
    }
    await s.flush()
    #expect(s.records["a"]?.conflict == nil)
    #expect(s.records["a"]?.baseAt == nil && (world.now?.at ?? 0) > 1500 && world.now?.off == 10)
  }
  @MainActor final class World { var now: Position?, all = [Position]() }

  // 9. 登記不進資料庫：不可以說成功，也不可以留下沒人認得的檔案。
  @Test func unsavedContentIsNotSuccess() async throws {
    await server.set(ids: ["a", "book"], pictures: [])
    await server.set(books: ["book": 4])
    let s = store()
    await s.refresh()
    await s.settle()
    await s.cache("book", first: 0)
    let folder = try #require(s.records["book"]?.bundle?.folder)
    let before = files(folder)
    try await s.disk?.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=1") }
    #expect(await s.chapter("book", 2) == .storage)
    #expect(files(folder) == before && s.records["book"]?.bundle?.rest?.contains(2) == true)
    // 重新核對、內文沒變
    let article = try #require(s.records["a"]?.bundle?.folder)
    let had = files(article)
    #expect(await s.cache("a") == .storage)
    #expect(files(article) == had)
    // 整篇換新版
    await server.set(text: "<p>新版</p>", image: Data())
    #expect(await s.cache("a") == .storage)
    #expect(files("content/a") == 1 && s.records["a"]?.bundle?.valid(root: f.root) == true)
  }
  // 登記不進去時送進度，不可以一直重送停不下來。
  @Test func sendingStopsWhenNothingCanBeSaved() async throws {
    let s = await reopened()
    try await s.open()
    await s.settle()
    s.env?.allowsWrites = true
    s.update("a") { $0.baseAt = 500; $0.local = Position(ch: 0, off: 10, at: 1000) }
    try await s.disk?.queue.writeWithoutTransaction { try $0.execute(sql: "PRAGMA query_only=1") }
    var puts = 0
    s.put = { _, _ in
      puts += 1
      if puts > 20 { throw URLError(.notConnectedToInternet) }  // 測試自己要停得下來
    }
    s.fetch = { Data(($0.hasSuffix("history") ? "[]" : "{}").utf8) }
    await s.flush()
    #expect(puts <= 1 && s.status.pendingWrites == 1)
  }
}

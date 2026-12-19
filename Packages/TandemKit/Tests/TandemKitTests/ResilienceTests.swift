import Foundation
import Testing

@testable import TandemKit

// D6：一篇壞掉不擋別人、同時下載。
@MainActor struct ResilienceTests {
  let r = ReviewTests()
  var server: Server { r.server }
  func ids(_ n: Int) -> [String] { (0..<n).map { String(format: "n%02d", $0) } }
  func sync(_ s: LibraryStore) async {
    await s.refresh()
    await s.settle()
  }
  func done(_ s: LibraryStore) -> Set<String> {
    Set(s.items.filter { $0.text == .complete }.map(\.id))
  }

  @Test(arguments: [true, false]) func oneBadArticleDoesNotBlockTheRest(_ timeout: Bool) async {
    let s = r.store()
    await server.set(
      ids: ids(12), status: timeout ? [:] : ["/api/md/n09": 500], down: timeout ? ["/api/md/n09"] : [])
    await sync(s)
    #expect(done(s) == Set(ids(12)).subtracting(["n09"]))
    #expect(s.items[9].text != .failed)
    #expect(s.status.link == .online)
    await server.set(status: [:], down: [])
    await sync(s)
    #expect(done(s).count == 12)
  }
  @Test func everythingFailingStopsAfterThree() async {
    let s = r.store()
    await server.set(ids: ids(20), status: ["/api/item/": 500])
    await sync(s)
    #expect((3...4).contains(await server.take().filter { $0.contains("/item/") }.count))
    #expect(s.status.link == .serverError)
  }
  @Test func threeBadInARowDoNotBlockForever() async {
    let s = r.store()
    await server.set(ids: ids(12), status: ["n11": 500, "n10": 500, "n09": 500])
    await sync(s)
    await sync(s)
    #expect(done(s) == Set(ids(9)))
  }
  @Test func retriesGetFurtherApart() async {
    let s = r.store()
    await server.set(ids: ids(3), status: ["/api/md/n01": 500])
    func tries() async -> Int { await server.take().filter { $0 == "/api/md/n01" }.count }
    await sync(s)
    #expect(await tries() == 1)
    await sync(s)
    #expect(await tries() == 1)
    // 第二次失敗後要等，存在手機裡，重開也算數。
    let next = r.store()
    await sync(next)
    #expect(await tries() == 0)
    var waits = [TimeInterval]()
    for _ in 0..<9 {
      waits.append(next.records["n01"]?.textRetry?.after.timeIntervalSinceNow ?? 0)
      next.update("n01") { $0.textRetry?.after = .distantPast }
      await sync(next)
      #expect(await tries() == 1)
    }
    #expect(zip(waits, waits.dropFirst()).allSatisfy { $0 <= $1 + 1 })
    #expect((50...60).contains(waits[0]) && waits[8] > 80000 && waits[8] <= 86400)
    // 使用者自己點的不用等。
    await server.set(status: [:])
    await next.cache("n01")
    #expect(next.items[1].text == .complete && next.records["n01"]?.textRetry == nil)
  }
  @Test(arguments: [401, 403]) func identityProblemStopsAtOnce(_ code: Int) async {
    let s = r.store()
    await server.set(ids: ids(20), status: ["/api/item/": code])
    await sync(s)
    #expect(await server.take().filter { $0.contains("/item/") }.count <= 4)
    #expect(s.status.link == .unauthorized)
  }
  @Test func oneBadPictureDoesNotBlockTheRest() async {
    let s = r.store()
    await server.set(
      ids: ids(6), pictures: (0..<5).map { "/api/img/ID-\($0).png" }, status: ["n03-1.png": 500])
    await sync(s)
    #expect(s.items.filter { $0.images == .complete }.count == 5)
    #expect(s.records["n03"]?.bundle?.missing == 1)
    #expect(s.status.link == .online)
    await server.set(status: [:])
    await sync(s)
    #expect(s.items.allSatisfy { $0.images == .complete })
  }
  @Test func articleWithManyBadPicturesStillGetsTheGoodOnes() async {
    let s = r.store()
    await server.set(
      ids: ids(1), pictures: (0..<6).map { "/api/img/ID-\($0).png" },
      status: ["-0.png": 500, "-1.png": 500, "-2.png": 500, "-3.png": 500])
    await sync(s)
    await sync(s)
    #expect(s.records["n00"]?.bundle?.missing == 4)
  }

  // 送進度
  func pending(_ n: Int) async -> LibraryStore {
    let s = r.store()
    await server.set(ids: ids(n))
    await sync(s)
    s.env?.allowsWrites = true
    for id in ids(n) { s.markFinished(id) }
    _ = await server.take()
    return s
  }
  @Test func oneBadProgressDoesNotHoldTheQueue() async {
    let s = await pending(6)
    var sent = Set<String>()
    s.put = { path, _ in
      if path.hasSuffix("n02") { throw HTTPFailure(code: 500) }
      sent.insert(path)
    }
    await s.refresh()
    #expect(sent.count == 5 && s.status.pendingWrites == 1)
    #expect(s.status.link == .online && s.status.deadWrites == 0)
    s.put = { path, _ in sent.insert(path) }
    await s.refresh()
    #expect(sent.count == 6 && s.status.pendingWrites == 0)
  }
  @Test func allProgressFailingStopsAfterThree() async {
    let s = await pending(9)
    var puts = 0
    s.put = { _, _ in
      puts += 1
      throw HTTPFailure(code: 500)
    }
    await s.flush()
    #expect(puts == 3 && s.status.link == .serverError && s.status.pendingWrites == 9)
  }
  // 沒網路時讀一整路，每停一次就試送一次，不可以越等越久。
  @Test func readingOfflineDoesNotDelaySendingLater() async {
    let s = await pending(1)
    await server.set(down: ["/api/"])
    for _ in 0..<10 { await s.flush() }
    #expect(s.status.link == .offline)
    await server.set(down: [])
    var puts = 0
    s.put = { _, _ in puts += 1 }
    await s.refresh()
    #expect(puts == 1 && s.status.pendingWrites == 0)
  }

  // 同時下載
  @Test func fourAtATime() async {
    let s = r.store()
    await server.set(ids: ids(12), pictures: (0..<8).map { "/api/img/ID-\($0).png" })
    await server.set(delay: .milliseconds(10))
    await sync(s)
    #expect(await server.peak["text"] == 4)
    #expect(await server.peak["img"] == 4)
    #expect(s.items.allSatisfy { $0.text == .complete && $0.images == .complete })
  }
  // 同時抓時，空間仍照順序分：放得下幾張就是排在前面的那幾張。
  @Test func parallelPicturesKeepOrderAndLimit() async {
    let s = r.store(limit: 1)
    let pictures = (0..<8).map { "/api/img/ID-\($0).png" }
    await server.set(ids: ids(1), pictures: pictures)
    await sync(s)
    let text = await s.storageUsage().text
    s.setPolicy(.init(images: .all, limitBytes: text + 3500))
    await server.set(delay: .milliseconds(5))
    s.update("n00") { $0.need = nil }
    await s.pictures("n00", room: 3500)
    let kept = s.records["n00"]?.bundle?.files.filter(\.value.image).keys.sorted()
    #expect(kept == (0..<3).map { "/api/img/n00-\($0).png" })
    #expect(s.records["n00"]?.need == 4000)
  }
}

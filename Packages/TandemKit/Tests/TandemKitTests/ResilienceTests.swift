import Foundation
import Network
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

  // 沒存過的整本書：先抓目前這一章
  func book(_ chapters: Int = 6, at ch: Int = 3) async -> LibraryStore {
    let s = r.store()
    await server.set(books: ["a": chapters])
    await server.set(ids: ["a"])
    await sync(s)
    #expect(s.items[0].text == .none)
    s.update("a") { $0.local = Position(ch: ch, off: 5, frac: 0.1, all: 0.5, at: 100) }
    _ = await server.take()
    return s
  }
  func holdOthers(_ chapters: [Int]) async {
    for n in chapters { await server.hold("/api/doc/a/\(n)") }
  }
  @Test func openingShowsCurrentChapterBeforeTheRest() async throws {
    let s = await book()
    await holdOthers([0, 1, 2, 4, 5])
    let session = try await s.openReader("a")
    #expect(session.chapters.count == 6 && session.chapter == 3)
    #expect(s.items[0].text == .partial)
    #expect(await server.take().filter { $0.contains("/doc/") }.first == "/api/doc/a/3")
    await r.wait { await server.isHolding }
    // 背景還卡著，使用者要的那一章照樣先到。
    await server.release()
    await holdOthers([0, 1, 2])
    #expect(await s.chapter("a", 5, urgent: true) == nil)
    #expect(s.records["a"]?.bundle?.rest?.contains(5) != true)
    await server.release()
    await r.wait { s.items[0].text == .complete }
    #expect(s.items[0].text == .complete && s.records["a"]?.bundle?.rest == nil)
    #expect(s.records["a"]?.bundle?.valid(root: r.f.root) == true)
    #expect(await server.peak["text"]! <= 5)
    await session.close()
  }
  @Test func halfSavedBookSurvivesRelaunch() async throws {
    let s = await book()
    await server.set(status: ["/doc/a/5": 500])
    let session = try await s.openReader("a")
    await r.wait { s.records["a"]?.bundle?.rest == [5] }
    await session.close()
    #expect(s.items[0].text == .partial)

    let cold = r.store()
    cold.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await sync(cold)
    #expect(cold.items[0].text == .partial)
    let again = try await cold.openReader("a")
    #expect(again.chapter == 3)
    try await Task.sleep(for: .milliseconds(50))
    #expect(cold.records["a"]?.textRetry == nil)  // 沒網路時打開，不算書的錯
    await again.close()
    cold.update("a") { $0.local = Position(ch: 5, all: 0.9, at: 200) }
    await #expect(throws: ReaderError.notOnDevice) { _ = try await cold.openReader("a") }

    await server.set(status: [:])
    let next = r.store()
    _ = await server.take()
    await sync(next)
    #expect(next.items[0].text == .complete)
    // 只補缺的那一章，不整本重抓。
    #expect(await server.take().filter { $0.contains("/doc/") } == ["/api/doc/a/5"])
  }
  @Test func pinningHalfSavedBookFinishesIt() async throws {
    let s = await book()
    await server.set(status: ["/doc/a/0": 500, "/doc/a/1": 500])
    let session = try await s.openReader("a")
    await r.wait { s.records["a"]?.bundle?.rest == [0, 1] }
    try await Task.sleep(for: .milliseconds(50))
    await server.set(status: [:])
    s.setPinned("a", true)
    await r.wait { s.items[0].text == .complete && s.items[0].images == .complete }
    #expect(s.items[0].text == .complete && s.items[0].images == .complete)
    await session.close()
  }

  // 重新核對後內容沒變，就沿用原來那份，開著的頁面才等得到後來補的圖。
  @Test func unchangedRecheckKeepsTheSameFiles() async throws {
    let s = r.store()
    await server.set(status: ["/img/": 503])
    await sync(s)
    let old = try #require(s.records["a"]?.bundle)
    s.update("a") { $0.bundle?.checked = .distantPast }
    #expect(await s.cache("a") == nil)
    let now = try #require(s.records["a"]?.bundle)
    #expect(now.folder == old.folder && now.checked.timeIntervalSinceNow > -10)
    #expect(now.valid(root: r.f.root))
    let names = try FileManager.default.contentsOfDirectory(
      atPath: r.f.root.appendingPathComponent(now.folder).path)
    #expect(Set(names) == Set(now.files.values.map(\.name)))
    #expect(try FileManager.default.contentsOfDirectory(
      atPath: r.f.root.appendingPathComponent("content/a").path).count == 1)
    await server.set(status: [:])
    await sync(s)
    #expect(s.items[0].images == .complete && s.records["a"]?.bundle?.folder == old.folder)
  }

  // 系統喚醒
  @Test func backgroundSendsProgressFirstAndFinishes() async {
    let s = await pending(3)
    await server.set(ids: ids(8))
    var order = [String]()
    s.put = { [server] path, _ in
      order.append(path)
      #expect(await server.log.contains("/api/library") == false)
    }
    #expect(await s.backgroundUpdate())
    #expect(order.count == 3 && s.status.pendingWrites == 0)
    // 回來時就做完了，不用再等。
    #expect(s.items.count == 8 && s.items.allSatisfy { $0.text == .complete })
    #expect(s.status.phase == .idle)
  }
  @Test func backgroundFromColdStart() async {
    let s = await pending(2)
    _ = s
    let cold = r.store()
    cold.env?.allowsWrites = true
    var puts = 0
    cold.put = { _, _ in puts += 1 }
    #expect(await cold.backgroundUpdate())
    #expect(puts == 2 && cold.items.count == 2)
  }
  @Test func cancelledBackgroundStopsQuicklyAndResumes() async {
    #if os(macOS)
      await #expect(processExitsWith: .success) { await ResilienceTests().stopsWhenCancelled() }
    #else
      await stopsWhenCancelled()
    #endif
  }
  func stopsWhenCancelled() async {
    let s = r.store()
    await server.set(ids: ids(30))
    await server.set(delay: .milliseconds(100))
    let work = Task { await s.backgroundUpdate() }
    await r.wait { s.items.contains { $0.text == .complete } }
    let start = Date()
    work.cancel()
    #expect(await work.value == false)
    let took = Date().timeIntervalSince(start)
    print("叫停到真的停：\(took) 秒")
    #expect(took < 1)
    #expect(s.status.link == .online)  // 時間到不是斷線
    #expect(s.items.allSatisfy { $0.text != .failed } && s.records.values.allSatisfy { $0.textRetry == nil })
    _ = await server.take()
    try? await Task.sleep(for: .milliseconds(300))
    #expect(await server.take().isEmpty)
    #expect(done(s).count < 30)
    await server.set(delay: .zero)
    await sync(s)
    #expect(done(s).count == 30)
  }
  @Test func backgroundWaitsForRunningRefresh() async {
    let s = r.store()
    await server.set(ids: ids(5))
    await server.set(delay: .milliseconds(20))
    let first = Task { await s.refresh() }
    await Task.yield()
    #expect(await s.backgroundUpdate())
    #expect(done(s).count == 5)
    await first.value
  }
  @Test func backgroundReportsFailure() async {
    let s = r.store()
    await server.set(down: ["/api/"])
    #expect(await s.backgroundUpdate() == false)
  }

  // 打開書時一律問另一台的進度。先讀過、存好，再讓連線狀況變成離線。
  func savedThenCut() async -> LibraryStore {
    let s = r.store()
    s.env?.allowsWrites = true
    await sync(s)
    s.update("a") { $0.local = Position(ch: 0, off: 5, frac: 0.1, all: 0.1, at: 100) }
    await server.set(down: ["/api/"])
    await s.refresh()
    #expect(s.status.link == .offline)
    _ = await server.take()
    return s
  }
  @Test func openingAsksEvenAfterOneCut() async throws {
    let s = await savedThenCut()
    await server.set(
      down: [], progress: ["/api/progress/a": #"{"ch":0,"frac":0.8,"all":0.8,"at":200}"#])
    let session = try await s.openReader("a")
    await r.wait { session.conflict != nil }
    #expect(session.conflict?.overall == 0.8)
    #expect(s.records["a"]?.local?.all == 0.1)
    await session.close()
  }
  @Test func openingDoesNotWaitForTheAnswer() async throws {
    let s = await savedThenCut()
    await server.set(
      down: [], progress: ["/api/progress/a": #"{"ch":0,"frac":0.8,"all":0.8,"at":200}"#])
    await server.hold("/api/progress/a")
    let session = try await s.openReader("a")  // 伺服器還沒回話就要拿得到
    await r.wait { await server.isHolding }
    #expect(await server.isHolding)
    #expect(session.conflict == nil && session.failure == nil && session.overall == 0.1)
    await server.release()
    await r.wait { session.conflict != nil }
    #expect(session.conflict?.overall == 0.8)
    await session.close()
  }
  @Test func openingOfflineStaysQuiet() async throws {
    let s = await savedThenCut()
    let before = s.records["a"]
    let session = try await s.openReader("a")
    try await Task.sleep(for: .milliseconds(300))
    #expect(await server.take().filter { $0.contains("/progress/") } == ["/api/progress/a"])
    #expect(session.failure == nil && session.conflict == nil && s.status.link == .offline)
    #expect(s.records["a"]?.local == before?.local && s.records["a"]?.sendRetry == nil)
    await session.close()
  }
  // 使用者自己點的一定要真的試。書沒存過，先前斷過線。
  func unsavedThenCut() async -> LibraryStore {
    let s = await book(2, at: 0)
    await server.set(down: ["/api/"])
    await s.refresh()
    #expect(s.status.link == .offline)
    _ = await server.take()
    return s
  }
  @Test func openingUnsavedReallyTriesAfterOneCut() async throws {
    let s = await unsavedThenCut()
    await #expect(throws: ReaderError.notOnDevice) { _ = try await s.openReader("a") }
    #expect(await server.take().contains { $0.contains("/item/a") })
    await server.set(down: [])  // 網路好了，按「再試一次」
    let session = try await s.openReader("a")
    #expect(session.chapters.count == 2)
    await session.close()
  }
  @Test func pinningReallyTriesAfterOneCut() async {
    let s = await unsavedThenCut()
    await server.set(down: [])
    s.setPinned("a", true)
    await r.wait { s.items[0].text == .complete && s.items[0].images == .complete }
    #expect(s.items[0].text == .complete && s.items[0].images == .complete)
  }
  // 系統說沒網路，其實連得上：照樣要成功。
  @Test func userActionsIgnoreWhatTheSystemSays() async throws {
    let s = await unsavedThenCut()
    await server.set(down: [])
    await s.networkChanged(satisfied: false, pictures: false)
    let session = try await s.openReader("a")
    #expect(session.chapters.count == 2)
    await session.close()
  }
  @Test func pinningIgnoresWhatTheSystemSays() async {
    let s = await unsavedThenCut()
    await server.set(down: [])
    await s.networkChanged(satisfied: false, pictures: false)
    s.setPinned("a", true)
    await r.wait { s.items[0].text == .complete }
    #expect(s.items[0].text == .complete)
  }
  // 真的沒網路：請求馬上失敗，說明跟著出來，不等滿十秒。平常不到半秒，門檻放寬是因為電腦忙時會慢。
  @Test func failingAtOnceExplainsAtOnce() async {
    let s = await unsavedThenCut()
    await s.networkChanged(satisfied: false, pictures: false)
    let start = ContinuousClock.now
    await #expect(throws: ReaderError.notOnDevice) { _ = try await s.openReader("a") }
    let took = ContinuousClock.now - start
    print("耗時 請求馬上失敗，說明出現：\(took)")
    #expect(took < .seconds(5))
    #expect(await server.take().contains { $0.contains("/item/a") })
    #expect(!Transport.session.configuration.waitsForConnectivity)  // 不可以等有網路才送
  }
  // 伺服器一直不回話：時間到就說明，晚到的內容照樣收下。
  @Test func slowServerGivesUpWaiting() async throws {
    let s = await unsavedThenCut()
    await server.set(down: [])
    await server.hold("/api/doc/a/0")
    s.patience = .milliseconds(200)
    let opening = Task { try await s.openReader("a") }
    let released = Task {
      try? await Task.sleep(for: .seconds(20))
      if !Task.isCancelled { await server.release() }
    }
    let start = ContinuousClock.now
    await #expect(throws: ReaderError.notOnDevice) { _ = try await opening.value }
    #expect(ContinuousClock.now - start < .seconds(10))
    released.cancel()
    await server.release()
    await r.wait { s.records["a"]?.bundle != nil }
    let session = try await s.openReader("a")
    #expect(session.chapters.count == 2)
    await session.close()
  }
  // 存過一部分的書，要看的那一章還沒到，也一樣有上限。
  @Test func slowMissingChapterGivesUpWaiting() async throws {
    let s = await book(3, at: 0)
    await server.set(status: ["/doc/a/2": 500])
    let first = try await s.openReader("a")
    await r.wait { s.records["a"]?.bundle?.rest == [2] }
    await first.close()
    s.update("a") { $0.local = Position(ch: 2, off: 0, frac: 0, all: 0.7, at: 300) }
    await server.set(status: [:])
    await server.hold("/api/doc/a/2")
    s.patience = .milliseconds(200)
    let released = Task {
      try? await Task.sleep(for: .seconds(2))
      if !Task.isCancelled { await server.release() }
    }
    await #expect(throws: ReaderError.notOnDevice) { _ = try await s.openReader("a") }
    released.cancel()
    await server.release()
  }
  @Test func picturesUseWifiOrWiredOnly() {
    func allowed(_ types: NWInterface.InterfaceType...) -> Bool {
      LibraryStore.allowsPictures { types.contains($0) }
    }
    #expect(allowed(.wifi) && allowed(.wiredEthernet))
    #expect(!allowed(.cellular) && !allowed(.other) && !allowed())
  }
}

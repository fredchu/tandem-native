import Foundation
import GRDB
import Testing

@testable import TandemKit

// 獨立審 M5：斷線、換版、空間不足、取消重下、播放中移除、App 被收掉後重開。
@MainActor @Suite(.serialized) struct AudioReviewTests {
  let f = Fixture()
  let server = Server()
  let fake = FakePlayer()
  let path = "/api/audio/a.m4a?v=4-1"

  func wait(_ what: String, _ test: () -> Bool) async {
    for _ in 0..<600 {
      if test() { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("等了六秒還沒發生：\(what)")
  }
  func store(version: String = "4-1") async -> LibraryStore {
    await server.set(voiced: ["a"])
    let s = f.store(player: fake)
    serve(s, version)
    await s.refresh()
    await s.settle()
    return s
  }
  // 換一個音檔版本，其他都照舊。
  func serve(_ s: LibraryStore, _ version: String) {
    s.fetch = { [server] in
      let text = String(decoding: try await server.get($0), as: UTF8.self)
      return Data(text.replacingOccurrences(of: "?v=1\"", with: "?v=\(version)\"").utf8)
    }
  }
  func reply(_ s: LibraryStore, code: Int = 200, type: String = "audio/mp4", _ more: [String: String], url: URL? = nil) throws
    -> HTTPURLResponse
  {
    let own = try #require(s.streamURL(path))
    return try #require(HTTPURLResponse(
      url: url ?? own, statusCode: code, httpVersion: nil,
      headerFields: more.merging(["Content-Type": type]) { $1 }))
  }
  func file(_ bytes: Int) throws -> URL {
    let url = f.root.appendingPathComponent(UUID().uuidString + ".tmp")
    try Data(repeating: 7, count: bytes).write(to: url)
    return url
  }
  // 沒有真的開始的下載，只拿來當系統回報時的對象。
  func task(_ token: String) -> URLSessionDownloadTask {
    let t = URLSession.shared.downloadTask(with: URL(string: "http://127.0.0.1:1/")!)
    t.taskDescription = token
    return t
  }
  func waiting(_ s: LibraryStore) -> AudioTransfer {
    let t = AudioTransfer(path: path)
    s.update("a") { $0.audioTransfer = t }
    return t
  }
  func saved(_ s: LibraryStore) throws -> URL {
    let t = waiting(s)
    s.finishDownload(t.token, try file(4), response: try reply(s, ["Content-Length": "4"]))
    return try #require(s.audioFile("a", path))
  }
  func report(_ s: LibraryStore, _ t: URLSessionTask, _ error: Error) {
    let d = AudioDelegate()
    d.store = s
    d.urlSession(.shared, task: t, didCompleteWithError: error)
  }

  // ---------- 斷線 ----------
  @Test func offlineRequestRetriesWhenBackOnline() async {
    let s = await store()
    s.startDownload("a")  // 音檔的網址連不上
    await wait("說沒存好") { s.downloadFailures["a"] != nil }
    let old = s.records["a"]?.audioTransfer?.token
    await s.refresh()
    #expect(s.records["a"]?.audioTransfer != nil && s.records["a"]?.audioTransfer?.token != old)
  }
  @Test func brokenAudioDoesNotRetryForever() async throws {
    let s = await store()
    let t = waiting(s)
    s.finishDownload(t.token, try file(4), response: try reply(s, code: 500, ["Content-Length": "4"]))
    #expect(s.downloadFailures["a"] != nil)
    await s.refresh()
    #expect(s.records["a"]?.audioTransfer?.token == t.token)
  }
  // 斷線後接著抓：伺服器最後一次只回後半段。
  @Test func resumedDownloadIsAccepted() async throws {
    let s = await store()
    var t = waiting(s)
    s.finishDownload(t.token, try file(4), response: try reply(
      s, code: 206, ["Content-Length": "2", "Content-Range": "bytes 2-3/4"]))
    #expect(s.records["a"]?.audio?.bytes == 4)
    s.removeAudio("a")
    t = waiting(s)
    s.finishDownload(t.token, try file(2), response: try reply(
      s, code: 206, ["Content-Length": "2", "Content-Range": "bytes 0-1/4"]))
    #expect(s.records["a"]?.audio == nil && s.downloadFailures["a"] != nil)
  }
  @Test func loginPageIsPermissionProblem() async throws {
    let s = await store()
    let t = waiting(s)
    s.finishDownload(t.token, try file(9), response: try reply(
      s, type: "text/html", ["Content-Length": "9"], url: URL(string: "https://login.example.invalid/")))
    #expect(s.downloadFailures["a"]?.contains("權限") == true)
  }

  // ---------- 換版本 ----------
  @Test func staleAddressFetchesNewVersion() async throws {
    let s = await store()
    let t = waiting(s)
    serve(s, "5-2")  // 下載途中伺服器換了檔，手機裡的書目細節還是舊的
    s.finishDownload(t.token, try file(5), response: try reply(s, ["Content-Length": "5"]))
    await wait("改抓新版") { s.records["a"]?.audioTransfer?.path == "/api/audio/a.m4a?v=5-2" }
  }
  @Test func cancelledUpgradeIsNotShownAsSaved() async throws {
    let s = await store()
    let old = try saved(s)
    serve(s, "5-2")
    await s.cache("a")
    #expect(s.items.first { $0.id == "a" }?.audio != .complete)
    s.cancelDownload("a")
    // 舊檔跟內文已經對不上，播放器不會用它，所以不能說在手機裡。
    #expect(s.items.first { $0.id == "a" }?.audio == LocalState.none)
    #expect(!FileManager.default.fileExists(atPath: old.path))
  }

  // ---------- 空間不足 ----------
  @Test(arguments: [
    CocoaError(.fileWriteOutOfSpace) as NSError,
    NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC)),
    NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotWriteToFile, userInfo: [
      NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
    ]),
  ]) func fullPhoneSaysSo(_ error: NSError) async {
    let s = await store()
    let t = waiting(s)
    report(s, task(t.token), error)
    #expect(s.downloadFailures["a"]?.contains("空間") == true)
  }
  // 空間滿到連資料庫都寫不進去，騰出空間後要能再試。
  @Test func retryWorksAfterDatabaseWasFull() async throws {
    let s = await store()
    let t = waiting(s)
    let db = try #require(s.disk?.queue)
    try await db.write {
      for when in ["INSERT", "UPDATE"] {
        try $0.execute(sql: "CREATE TRIGGER full\(when) BEFORE \(when) ON library BEGIN SELECT RAISE(ABORT,'full'); END")
      }
    }
    report(s, task(t.token), CocoaError(.fileWriteOutOfSpace))
    #expect(s.downloadFailures["a"] != nil)
    try await db.write { try $0.execute(sql: "DROP TRIGGER fullINSERT; DROP TRIGGER fullUPDATE") }
    s.startDownload("a")
    #expect(s.downloadFailures["a"] == nil && s.downloads["a"] == 0)
  }

  // ---------- App 被收掉 ----------
  // 使用者從多工畫面滑掉 App，系統會把下載全部取消，重開時才回報。
  @Test func systemCancelledDownloadStartsAgain() async {
    let s = await store()
    let t = waiting(s)
    report(s, task(t.token), URLError(.cancelled))
    #expect(s.downloadFailures["a"] == nil)
    #expect(s.downloads["a"] != nil && s.records["a"]?.audioTransfer?.state == .queued)
  }
  // 重開後已經重新開始，舊的那次才回報失敗或完成。
  @Test func lateReportFromOldTaskIsIgnored() async {
    let s = await store()
    let t = waiting(s)
    let new = task(t.token)
    s.audioJobs.tasks[t.token] = new
    report(s, task(t.token), URLError(.networkConnectionLost))
    #expect(s.downloadFailures["a"] == nil)
    #expect(s.audioJobs.tasks[t.token] === new)
  }
  // 系統喚醒與畫面出現同時開資料庫，後到的不可以蓋掉先到的改動。
  @Test func openingTwiceKeepsChanges() async throws {
    _ = await store()
    for _ in 0..<10 {
      let s = f.store()
      let a = Task { try await s.open() }, b = Task { try await s.open() }
      while !s.isLoaded { await Task.yield() }
      let want = s.records["a"]?.pinned != true
      s.update("a") { $0.pinned = want }
      _ = try await (a.value, b.value)
      #expect(s.records["a"]?.pinned == want)
    }
  }
  // 檔案搬好、還沒登記就被收掉：沒人認得的檔案要清掉，登記過的留著。
  @Test func unregisteredAudioIsSwept() async throws {
    let first = await store()
    let keep = try saved(first)
    let orphan = keep.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".m4a")
    try Data([1]).write(to: orphan)
    let next = f.store()
    try await next.open()
    await next.settle()
    #expect(!FileManager.default.fileExists(atPath: orphan.path))
    #expect(FileManager.default.fileExists(atPath: keep.path))
  }

  // ---------- 正在播本機檔時移除 ----------
  // 照樣播；真的播不下去時，再按一次播放就從同一秒改成串流。
  @Test func removedWhilePlayingThenPlayStreams() async throws {
    let s = await store(), p = s.playback
    _ = try saved(s)
    p.play("a")
    await wait("播本機") { p.phase == .playing }
    #expect(p.isLocal)
    fake.run(5)
    s.removeAudio("a")
    #expect(p.phase == .playing)
    fake.heard(.failed(.unreadable))
    p.toggle()
    await wait("改成串流") { p.phase == .playing && fake.opens.last?.isFileURL == false }
    #expect(!p.isLocal && p.elapsed == 5)
  }

  // ---------- 連本機示範站 ----------
  func demo(_ port: String) async throws -> (LibraryStore, String) {
    let s = LibraryStore(environment: .init(
      baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false))
    s.playback.player.volume = 0
    await s.refresh()
    await s.settle()
    return (s, try #require(s.items.first { $0.kind == .epub && $0.audioDuration != nil }?.id))
  }
  @Test func cancelAndStartAgainRepeatedly() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] else { return }
    let (s, id) = try await demo(port)
    for i in 0..<8 {
      s.startDownload(id)
      try await Task.sleep(for: .milliseconds(i * 4))
      s.cancelDownload(id)
    }
    s.startDownload(id)
    await wait("最後一次存好") { s.records[id]?.audio != nil }
    let names = try FileManager.default.contentsOfDirectory(atPath: f.root.appendingPathComponent("audio").path)
    #expect(names.count == 1 && s.downloads[id] == nil && s.downloadFailures[id] == nil)
  }
  // 真的播放器：檔案刪掉後繼續播、暫停再播、跳到後面都要有聲音。
  @Test func realPlayerSurvivesRemoval() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] else { return }
    let (s, id) = try await demo(port)
    let p = s.playback
    (p.player as? SystemPlayer)?.player.isMuted = true
    s.startDownload(id)
    await wait("存好") { s.records[id]?.audio != nil }
    p.play(id, at: 5)
    await wait("播本機") { p.phase == .playing && p.elapsed > 5.3 }
    #expect(p.isLocal)
    s.removeAudio(id)
    p.seek(150)
    await wait("跳到後面還在播") { p.phase == .playing && p.elapsed > 150.5 }
    p.toggle()
    p.toggle()
    await wait("暫停再播") { p.phase == .playing && p.elapsed > 151 }
    print("刪檔後：本機 \(p.isLocal)，位置 \(p.elapsed)")
    p.stop()
  }
}

import Foundation
import Testing

@testable import TandemKit

// 書裡指到不存在的檔：缺的略過，其餘照存。斷線和伺服器出錯不算「不存在」。
@MainActor struct GapTests {
  let r = ReviewTests()
  var server: Server { r.server }
  nonisolated static let small = ["/api/css/", "/api/file/a/x.ttf", "/api/img/"]

  func book(_ chapters: Int = 3, _ status: [String: Int] = [:], down: Set<String> = []) async -> LibraryStore {
    let s = r.store()
    await server.set(books: ["a": chapters])
    await server.set(ids: ["a"], status: status, down: down)
    await server.set(text: "<style>@font-face{src:url(/api/file/a/x.ttf)}</style><p>內文</p>", image: Data(count: 1000))
    await sync(s)
    s.setPinned("a", true)
    await r.wait { s.items[0].text == .complete || s.records["a"]?.textRetry != nil }
    await r.wait { s.records["a"]?.bundle?.wanted.isEmpty ?? true }  // 文字好了，圖還在抓
    await s.settle()
    return s
  }
  func sync(_ s: LibraryStore) async {
    await s.refresh()
    await s.settle()
  }
  func docs(_ s: LibraryStore) -> Int { s.records["a"]?.bundle?.files.keys.filter { $0.hasPrefix("/api/doc/") }.count ?? 0 }

  @Test(arguments: small, [404, 410, 400]) func missingSmallFileIsSkipped(_ path: String, _ code: Int) async throws {
    let s = await book(3, [path: code])
    #expect(s.items[0].text == .complete && docs(s) == 3)
    #expect(s.records["a"]?.textRetry == nil && s.status.link == .online)
    let opened = Date()
    let session = try await s.openReader("a")
    #expect(session.missingImages == (path.contains("img") ? 1 : 0))
    await session.close()
    // 打開時本來就會重新核對一次，等它做完
    _ = await server.take()
    await r.wait { s.records["a"]?.bundle.map { $0.checked > opened } ?? false }
    await sync(s)  // 核對後的第一次更新會把缺的圖再問一次
    _ = await server.take()
    for _ in 0..<3 { await sync(s) }
    #expect(await server.take().filter { $0.contains(path) }.isEmpty)  // 不可以每次更新都問
    // 重新核對時再問，這次有了就補上。
    await server.set(status: [:])
    await s.cache("a")
    await s.pictures("a", room: .max)
    #expect(await server.take().contains { $0.contains(path) })
    #expect(s.records["a"]?.bundle?.files.keys.contains { $0.contains(path) } == true)
    #expect(s.items[0].text == .complete && s.records["a"]?.bundle?.valid(root: r.f.root) == true)
  }
  @Test(arguments: ["/api/css/", "/api/file/a/x.ttf"], [true, false]) func troubleIsNotMissing(_ path: String, _ cut: Bool) async {
    let s = await book(3, cut ? [:] : [path: 503], down: cut ? [path] : [])
    #expect(s.items[0].text != .complete && s.items[0].text != .failed)
    await server.set(status: [:], down: [])
    s.update("a") { $0.textRetry = nil }
    await sync(s)
    #expect(s.items[0].text == .complete && docs(s) == 3)
    #expect(s.records["a"]?.bundle?.files.keys.contains { $0.contains(path) } == true)
  }

  // 書裡缺那一章的檔時，伺服器回的是空的內文，不是 404。
  func blank(_ chapters: [Int]) async {
    await server.set(spoken: [], pages: Dictionary(uniqueKeysWithValues: chapters.map { ("/api/doc/a/\($0)", "") }))
  }
  @Test func missingChapterOnlyLosesThatOne() async throws {
    await blank([1])
    let s = await book()
    #expect(s.items[0].text == .complete && docs(s) == 2)
    #expect(s.records["a"]?.textRetry == nil)
    _ = await server.take()
    for _ in 0..<3 { await sync(s) }
    #expect(await server.take().filter { $0.contains("/doc/") }.isEmpty)
    #expect(await s.chapter("a", 1, urgent: true) == .content)
    // 停在那一章也打得開書
    s.update("a") { $0.local = Position(ch: 1, all: 0.4, at: 200) }
    let session = try await s.openReader("a")
    #expect(session.chapters.count == 3 && session.missingChapters == 1)
    await session.close()
    await s.settle()
    await blank([])
    await s.cache("a")
    #expect(docs(s) == 3 && s.items[0].text == .complete)
  }
  // 從缺的那一章開始打開，其他章在背景補齊。
  @Test func openingAtTheMissingChapter() async throws {
    let s = r.store()
    await server.set(books: ["a": 4])
    await server.set(ids: ["a"])
    await blank([2])
    await sync(s)
    s.update("a") { $0.local = Position(ch: 2, all: 0.6, at: 200) }
    let session = try await s.openReader("a")
    await r.wait { s.items[0].text == .complete }
    #expect(docs(s) == 3 && s.items[0].text == .complete)
    await r.wait { session.missingChapters == 1 }
    #expect(session.missingChapters == 1)
    await session.close()
  }
  @Test func everyChapterMissingIsStillAFailure() async {
    await blank([0, 1, 2])
    let s = await book()
    #expect(s.items[0].text == .failed)
    // 打開時只先抓一章，先看到那一章的說明；別章也都問過才知道整本都沒有。
    let session = try? await s.openReader("a")
    await r.wait { s.records["a"]?.bundle?.rest == nil && s.items[0].text == .failed }
    #expect(s.items[0].text == .failed)
    await session?.close()
  }
  // 手機裡本來就有的，重新核對時伺服器說找不到：留著舊的。
  @Test(arguments: ["/api/doc/a/1", "/api/css/", "/api/file/a/x.ttf"]) func savedCopyOutlivesTheServer(_ path: String) async {
    let s = await book()
    await server.set(status: [path: 404])
    await s.cache("a")
    #expect(s.items[0].text == .complete && docs(s) == 3)
    #expect(s.records["a"]?.bundle?.files.keys.contains { $0.contains(path) } == true)
  }

  // 換了版本號的樣式也是同一個檔。
  @Test func savedStyleOutlivesANewRevision() async {
    await server.set(revision: "?r=4")
    let s = await book()
    await server.set(revision: "?r=5")
    await server.set(status: ["/api/css/": 404])
    await s.cache("a")
    #expect(s.items[0].text == .complete && docs(s) == 3)
    #expect(s.records["a"]?.bundle?.files.keys.contains { $0.contains("/api/css/") } == true)
  }

  // 章節回 404 是整本書不在了，回看不懂的東西是中間有人擋：都不是「這一章本來就沒有」。
  func others(_ vanish: Bool, _ on: Bool) async {
    if vanish {
      await server.set(status: on ? ["/api/doc/a/1": 404, "/api/doc/a/2": 404, "/api/doc/a/3": 404] : [:])
    } else {
      await server.set(raw: on ? ["/api/doc/a/1": "<html>維護中</html>", "/api/doc/a/2": "<html>維護中</html>", "/api/doc/a/3": "<html>維護中</html>"] : [:])
    }
  }
  @Test(arguments: [true, false], [true, false]) func restOfTheBookWaitsWhenItVanishes(_ vanish: Bool, _ reading: Bool) async throws {
    let s = r.store()
    await server.set(books: ["a": 4])
    await server.set(ids: ["a"])
    await others(vanish, true)
    await sync(s)
    if reading {
      let session = try await s.openReader("a")  // 第 0 章拿得到，其餘在背景補
      for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
      #expect(session.missingChapters == 0)
      await session.close()
    } else {
      s.setPinned("a", true)
      for _ in 0..<40 { try await Task.sleep(for: .milliseconds(5)) }
    }
    await s.settle()
    #expect(s.items[0].text != .complete)
    #expect(s.records["a"]?.bundle?.lost == nil)
    // 書回來了，下次更新自己補齊，不必等人打開。
    await others(vanish, false)
    s.update("a") { $0.textRetry = nil }
    await sync(s)
    #expect(s.items[0].text == .complete && docs(s) == 4)
  }
  // 手機裡整本都有，重新核對時有一章回 404 或看不懂：留著原來整本。
  @Test(arguments: [true, false]) func completeBookIsNotDowngraded(_ vanish: Bool) async {
    let s = await book(4)
    await others(vanish, true)
    await s.cache("a")
    #expect(s.items[0].text == .complete && docs(s) == 4)
  }
  // 字幕檔壞了直接按播放：只先重抓一章，別章還沒問，不可以當成伺服器說沒有。
  // 真的問過而沒拿到的那章，照樣留著原來那份。
  @Test(arguments: [false, true]) func brokenCaptionsAreFetchedAgain(_ vanish: Bool) async throws {
    await server.set(voiced: ["a"])
    let s = await book(3)
    let content = try #require(s.records["a"]?.bundle)
    #expect(docs(s) == 3 && content.rest == nil)
    let root = try #require(s.env?.root)
    let vtt = try #require(content.url("/api/vtt/a", root: root))
    try FileManager.default.removeItem(at: vtt)
    if vanish {
      s.update("a") { $0.local = Position(ch: 1, all: 0.4, at: 200) }
      await others(true, true)
      await #expect(throws: ReaderError.unreadable) { _ = try await s.sound("a") }
      #expect(docs(s) == 3 && s.records["a"]?.bundle?.folder == content.folder)
    } else {
      _ = try await s.sound("a")
      await sync(s)  // 其他章在背景補齊
      #expect(s.items[0].text == .complete && docs(s) == 3)
    }
  }
  // 抓樣式或字型的時候書不見了：不可以記成「沒有這個檔」。
  @Test(arguments: ["/api/css/", "/api/file/a/x.ttf"]) func bookVanishingBeforeSmallFiles(_ path: String) async {
    let s = r.store()
    await server.set(books: ["a": 1])
    await server.set(ids: ["a"])
    await server.set(text: "<style>@font-face{src:url(/api/file/a/x.ttf)}</style><p>內文</p>", image: Data(count: 1000))
    await sync(s)
    await server.hold(path)
    s.setPinned("a", true)
    await r.wait { await server.isHolding }
    await server.set(status: [path: 404, "/api/item/": 404])
    await server.release()
    for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(5)) }
    await s.settle()
    #expect(s.items[0].text != .complete)
    #expect(s.records["a"]?.bundle?.absent == nil)
  }

  // 真的示範站：GAPS=1 PORT=18798 sh Tools/demo/run.sh，再帶 TANDEM_GAPS_PORT=18798 跑。
  @Test func demoBooksWithGaps() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_GAPS_PORT"].flatMap(Int.init) else { return }
    let s = LibraryStore(
      environment: .init(baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: r.f.root, allowsWrites: false))
    s.wifi = true
    await sync(s)
    let books = s.items.filter { $0.source == "缺檔" }
    #expect(books.count == 5)
    for book in books {
      s.setPinned(book.id, true)
      await r.wait { s.items.first { $0.id == book.id }?.text == .complete }
      await s.settle()
      let now = s.items.first { $0.id == book.id }!
      #expect(now.text == .complete, "\(book.title)")
      _ = try await s.openReader(book.id)
    }
  }
}

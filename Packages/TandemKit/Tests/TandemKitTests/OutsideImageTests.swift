import Foundation
import ImageIO
import Testing

@testable import TandemKit

// 假的外站。記下被要了哪些圖、同一個網站最多同時幾個。
actor Sites {
  static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
  var log = [String]()
  var trouble = [String: Trouble]()  // 網址含這段字就這樣失敗
  var delay = Duration.zero
  private var active = 0
  private(set) var peak = 0
  func set(trouble: [String: Trouble] = [:], delay: Duration = .zero) {
    self.trouble = trouble
    self.delay = delay
  }
  func take() -> [String] {
    defer { log = [] }
    return log
  }
  func get(_ url: String) async throws -> Data {
    log.append(url)
    active += 1
    peak = max(peak, active)
    defer { active -= 1 }
    if delay > .zero { try await Task.sleep(for: delay) }
    if let bad = trouble.first(where: { url.contains($0.key) })?.value { throw bad }
    return Self.png
  }
}

@MainActor struct OutsideImageTests {
  let server = Server()
  let sites = Sites()
  let f = Fixture()
  let photo = "https://photos.example/a.png?w=1&h=2"
  let html = "<p>內文</p><img src='https://photos.example/a.png?w=1&amp;h=2'>"
  func store(online: Bool = true) -> LibraryStore {
    let s = f.store()
    s.fetch = { [server] in
      guard online else { throw URLError(.notConnectedToInternet) }
      return try await server.get($0)
    }
    s.fetchOutside = { [sites] in
      guard online else { throw URLError(.notConnectedToInternet) }
      return try await sites.get($0)
    }
    s.wifi = true
    s.setPolicy(.init(images: .all))
    return s
  }
  func sync(_ s: LibraryStore) async {
    await s.refresh()
    await s.settle()
  }

  @Test func savedAndStillThereOffline() async throws {
    await server.set(ids: ["a"])
    await server.set(text: html, image: Sites.png)
    let s = store()
    await sync(s)
    #expect(await sites.take() == [photo])
    #expect(s.items[0].images == .complete)
    #expect(await s.storageUsage().images == Int64(Sites.png.count * 2))  // 站內一張、外站一張，都算容量
    let cold = store(online: false)
    await sync(cold)
    let session = try await cold.openReader("a")
    #expect(session.missingImages == 0)
    let file = try #require(cold.records["a"]?.bundle?.url(photo, root: f.root))
    #expect(try Data(contentsOf: file) == Sites.png)
    await session.close()
  }

  @Test func capacityAndEvictionCoverOutsidePictures() async {
    await server.set(ids: ["a"], pictures: [])
    await server.set(text: html, image: Sites.png)
    let s = store()
    await sync(s)
    #expect(await s.storageUsage().images == Int64(Sites.png.count))
    s.setPolicy(.init(images: .none, limitBytes: 1))
    await s.evict()
    #expect(await s.storageUsage().images == 0)
  }

  // 外站壞掉：別的圖照存、文字照看，也不可以說成我們的伺服器連不上。
  @Test(arguments: [Trouble.timeout, .server, .offline, .content])
  func outsideFailureTouchesNothingElse(_ trouble: Trouble) async {
    let bad = (0..<8).map { "<img src='https://bad.example/\($0).png'>" }.joined()
    await server.set(text: bad + html, image: Sites.png)
    await sites.set(trouble: ["bad.example": trouble])
    let s = store()
    await sync(s)
    #expect(s.status.link == .online)
    for id in ["a", "b"] {
      #expect(s.records[id]?.text == .complete && s.records[id]?.images == .complete)
      #expect(s.records[id]?.bundle?.files["/api/img/\(id)-1.png"] != nil)
      #expect(s.records[id]?.bundle?.files[photo] != nil)
      #expect(s.records[id]?.bundle?.missingInText == 8)
    }
  }

  @Test func refusedPictureIsNotAskedAgain() async throws {
    await server.set(ids: ["a"])
    await server.set(text: html, image: Sites.png)
    await sites.set(trouble: ["photos": .content])
    let s = store()
    await sync(s)
    #expect(await sites.take().count == 1)
    await sync(s)
    await s.cache("a")  // 打開文章時會重新核對，也不可以因此重問
    await sync(s)
    #expect(await sites.take() == [])
    #expect(s.records["a"]?.bundle?.missingInText == 1)
  }

  // 連不上的網站試兩次就先放著，不要一篇一篇等它。
  @Test func deadSiteRestsAndSitesAreNotCrowded() async {
    await server.set(ids: (0..<6).map { "n\($0)" }, pictures: [])
    await server.set(text: (0..<6).map { "<img src='https://bad.example/\($0).png'>" }.joined(), image: Sites.png)
    await sites.set(trouble: ["bad": .timeout])
    await sync(store())
    #expect((2...3).contains(await sites.take().count))
  }
  @Test func atMostTwoAtOncePerSite() async {
    await server.set(ids: ["a"], pictures: [])
    await server.set(text: (0..<10).map { "<img src='https://photos.example/\($0).png'>" }.joined(), image: Sites.png)
    await sites.set(delay: .milliseconds(20))
    let s = store()
    await sync(s)
    #expect(await sites.take().count == 10)
    #expect(await sites.peak == 2)
    #expect(s.items[0].images == .complete)
  }

  // 抓回來的每一張都要有下落，而且對得上自己的網址。編譯器的毛病只有 Release 才有（見 Pictures.run），要這樣跑：
  // swift test -c release -Xswiftc -enable-testing --package-path Packages/TandemKit --filter OutsideImageTests
  @Test func everyPictureIsAccountedFor() async throws {
    let paths = (0..<30).map { $0 % 2 == 0 ? "/api/img/\(10 + $0).png" : "https://photos.example/\(10 + $0).png" }
    var content = Content(folder: "content/a/x")
    content.pictures = Set(paths)
    let folder = f.root.appendingPathComponent(content.folder)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let job = Pictures(root: f.root, room: .max) { path in
      if path.contains("/15") { throw Trouble.content }
      if path.contains("/17") { throw Trouble.timeout }
      return Sites.png + Data(path.utf8)
    }
    let result = await job.run(content) { _ in true }
    #expect(result.broken == ["https://photos.example/15.png"] && result.shaky == ["https://photos.example/17.png"])
    #expect(Set(result.files.keys) == Set(paths).subtracting(result.broken).subtracting(result.shaky))
    for (path, file) in result.files {
      #expect(try Data(contentsOf: folder.appendingPathComponent(file.name)) == Sites.png + Data(path.utf8))
    }
  }

  // 舊紀錄只有張數。文章在 /api/md/，書在 /api/doc/，兩種都要從手機裡的內文找回來。
  @Test func oldRecordsAreFilledFromSavedText() async throws {
    await server.set(ids: ["a", "book"], pictures: [])
    await server.set(books: ["book": 2])
    await server.set(text: html + "<iframe src='https://v.example/1'></iframe><video src='https://v.example/2.mp4'></video>", image: Sites.png)
    let before = store()
    before.wifi = false
    await sync(before)
    await before.cache("book")
    // 改成舊版存下來的樣子
    before.update(["a", "book"]) {
      $0.bundle?.pictures = []
      $0.bundle?.external = 3
      $0.images = .complete
    }
    _ = await server.take()
    let s = store()
    try await s.open()
    s.update("book") { $0.opened = .now }  // 書要打開過才自動存圖
    #expect(await sites.take() == [])
    await sync(s)
    #expect(await server.take() == ["/api/library"])  // 沒有重抓內文
    #expect(await sites.take() == [photo, photo])  // 影片和內嵌頁不是圖
    for id in ["a", "book"] {
      let content = try #require(s.records[id]?.bundle)
      #expect(content.external == 0 && content.pictures == [photo] && content.files[photo] != nil)
    }
  }
  @Test func oldRecordRecheckedKeepsItsFolder() async throws {
    await server.set(ids: ["a"])
    await server.set(text: html, image: Sites.png)
    let s = store()
    s.wifi = false
    await sync(s)
    s.update("a") {
      $0.bundle?.pictures = ["/api/img/a-1.png"]
      $0.bundle?.external = 1
    }
    let folder = s.records["a"]?.bundle?.folder
    await s.cache("a")
    #expect(s.records["a"]?.bundle?.folder == folder)
    #expect(s.records["a"]?.bundle?.pictures.contains(photo) == true && s.records["a"]?.bundle?.external == 0)
  }

  // 打開的文章插隊，而且抓到就看得到，不等整篇抓完。
  @Test func openedArticleGoesFirstAndShowsAsItArrives() async throws {
    await server.set(ids: ["big", "z"], pictures: (0..<146).map { "/api/img/ID-\(1000 + $0).png" })
    let s = store()
    s.wifi = false
    await sync(s)
    await server.set(delay: .milliseconds(40))
    s.wifi = true
    s.update("z") { $0.opened = .now }  // 背景先補這篇
    _ = await server.take()
    await s.refresh()
    while await !server.log.contains(where: { $0.contains("/z-") }) { await Task.yield() }
    let session = try await s.openReader("big")
    let start = ContinuousClock.now
    var first: Duration?
    while session.missingImages > 0 {
      if first == nil, session.missingImages < 146 { first = ContinuousClock.now - start }
      try await Task.sleep(for: .milliseconds(5))
    }
    let took = ContinuousClock.now - start
    let order = await server.take().filter { $0.contains("/api/img/") }
    let last = order.lastIndex { $0.contains("/big-") } ?? 0
    let begin = order.firstIndex { $0.contains("/big-") } ?? 0
    let cut = order[begin...last].filter { $0.contains("/z-") }.count
    print("量測｜第一批出現 \(first.map { "\($0)" } ?? "沒有，全部抓完才一次出現")，全部 \(took)，期間背景插進 \(cut) 張")
    #expect(first != nil && cut <= 12)
    await session.close()
    await s.settle()
    #expect(s.items.allSatisfy { $0.images == .complete })
  }
}

struct OutsideAddressTests {
  @Test func findsOnlyPictures() {
    let html = """
      <p title="<img src='https://no.example/title.png'>">字</p><!-- <img src="https://no.example/c.png"> -->
      <IMG alt="a > b" SRC="https://a.example/1.png?x=1&amp;y=2#top" data-src="https://no.example/d.png">
      <img src=//a.example/2.png><img src='http://a.example/3.png'/>
      <img src="/api/img/a.png" srcset="https://no.example/4.png 2x" alt='留著'>
      <img srcset="https://c.example/w_400,c_limit/s.png 400w, https://c.example/w_1456,c_limit/s.png 1456w, https://c.example/w_3000/s.png 3000w">
      <picture><source srcset="https://no.example/5.webp"><img src="https://a.example/5.png"></picture>
      <iframe src="https://no.example/f"></iframe><video src="https://no.example/v.mp4" poster="https://no.example/p.png"><source src="https://no.example/v2.mp4"></video>
      <a href="https://no.example/big.png">連結</a><img src="data:image/png;base64,AA"><img src="ftp://no.example/x">
      """
    #expect(Outside.images(in: html) == [
      "https://a.example/1.png?x=1&y=2", "https://a.example/2.png", "http://a.example/3.png",
      "https://c.example/w_1456,c_limit/s.png", "https://a.example/5.png",
    ])
  }
  @Test func rewritesToLocalAndLeavesTheRest() async throws {
    func body(_ html: String) async throws -> String {
      let data = try JSONSerialization.data(withJSONObject: ["html": html, "styles": ["/api/css/a.css"]])
      let doc = try #require(try JSONSerialization.jsonObject(with: await Outside.localized(data)) as? [String: Any])
      #expect(doc["styles"] as? [String] == ["/api/css/a.css"])
      return try #require(doc["html"] as? String)
    }
    let url = Outside.local("https://a.example/1.png?x=1&y=2")
    #expect(try await body("前<img alt=\"a > b\" src=\"https://a.example/1.png?x=1&amp;y=2\" srcset=\"https://a.example/2.png 2x\" sizes=\"9px\" width=\"8\">後")
      == "前<img alt=\"a > b\" width=\"8\" src=\"\(url)\">後")
    #expect(try await body("<img src='/api/img/a.png' srcset='https://a.example/2.png 2x'>") == "<img src=\"/api/img/a.png\">")
    let plain = "<p>字 &amp; <img src='/api/img/a.png'><video><source src='https://a.example/v.mp4'></video></p>"
    #expect(try await body(plain) == plain)
  }
  // 寬高照顯示時的方向；讀不出來的不給，網頁照舊等它。
  @Test func sizesFollowTheWayPicturesAreShown() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    func photo(_ name: String, turned: Int) throws -> URL {
      let file = folder.appending(path: name)
      let context = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
      let out = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
      CGImageDestinationAddImage(out, try #require(context.makeImage()), [kCGImagePropertyOrientation: turned] as CFDictionary)
      #expect(CGImageDestinationFinalize(out))
      return file
    }
    let flat = try photo("flat.jpg", turned: 1), turned = try photo("turned.jpg", turned: 6)
    let svg = folder.appending(path: "c.svg")
    try Data("<svg xmlns='http://www.w3.org/2000/svg' width='5' height='6'/>".utf8).write(to: svg)
    #expect(Outside.size(of: flat) == [40, 30] && Outside.size(of: turned) == [30, 40])
    #expect(Outside.size(of: svg) == nil && Outside.size(of: folder.appending(path: "none.png")) == nil)
    let html = "<!-- <img src='/c'> --><img src='/api/img/a.png?x=1&amp;y=2'><img src='/api/img/a.png?x=1&amp;y=2'><IMG SRC=/none>"
    let data = try JSONSerialization.data(withJSONObject: ["html": html])
    let made = await Outside.localized(data) { $0 == "/api/img/a.png?x=1&y=2" ? [40, 30] : nil }
    let doc = try #require(try JSONSerialization.jsonObject(with: made) as? [String: Any])
    #expect(doc["html"] as? String == html)
    #expect(doc["sizes"] as? [String: [Int]] == ["/api/img/a.png?x=1&y=2": [40, 30]])
  }
  @Test(arguments: [
    "https://127.0.0.1/a", "https://localhost/a", "https://localhost./a", "https://10.0.0.1/a", "https://192.168.0.18/a",
    "https://172.20.1.1/a", "https://100.100.1.1/a", "https://169.254.169.254/a", "https://2130706433/a", "https://0x7f.1/a",
    "https://[::1]/a", "https://[fd7a:115c::1]/a", "https://[fe80::1]/a", "https://[::ffff:127.0.0.1]/a", "https://[64:ff9b::7f00:1]/a",
    "https://nas/a", "https://mac.local/a", "https://msi.tail1234.ts.net/a", "https://user:pw@photos.example/a", "ftp://photos.example/a",
    "file:///etc/passwd", "tandem://local/a",
  ]) func refusesInside(_ text: String) async throws {
    let url = try #require(URL(string: text))
    await #expect(throws: Trouble.content) { try await OutsideFetch(lookup: { _ in [[93, 184, 216, 34]] }).allowed(url) }
  }
  @Test func refusesNamesPointingInside() async throws {
    let url = URL(string: "https://photos.example/a")!
    await #expect(throws: Trouble.server) {
      try await OutsideFetch(lookup: { _ in [[93, 184, 216, 34], [192, 168, 1, 1]] }).allowed(url)
    }
    let plain = try await OutsideFetch(lookup: { _ in [[93, 184, 216, 34]] }).allowed(URL(string: "http://photos.example:80/a")!)
    #expect(plain.absoluteString == "https://photos.example/a")
  }
  @Test func judgesContentNotNames() {
    #expect(Outside.kind(Sites.png) == "png")
    #expect(Outside.kind(Data("<?xml version=\"1.0\"?>\n<!-- x --><svg xmlns='http://www.w3.org/2000/svg'/>".utf8)) == "svg")
    #expect(Outside.kind(Data("<!doctype html><html><svg></svg></html>".utf8)) == nil)
    #expect(Outside.kind(Data("%PDF-1.4".utf8)) == nil && Outside.kind(Data()) == nil)
  }
}

// 攔下請求、照網址回答的假網路。
final class FakeWeb: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let url = request.url!
    func answer(_ code: Int, _ headers: [String: String], _ body: Data = Data()) {
      let r = HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!
      client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: body)
      client?.urlProtocolDidFinishLoading(self)
    }
    let png = ["Content-Type": "image/png"]
    switch url.path {
    case "/ok.png": answer(url.scheme == "https" ? 200 : 500, png, Sites.png)
    case "/html": answer(200, ["Content-Type": "text/html"], Sites.png)
    case "/fake.png": answer(200, png, Data("<html>請登入</html>".utf8))
    case "/octet": answer(200, ["Content-Type": "binary/octet-stream"], Sites.png)
    case "/big": answer(200, ["Content-Type": "image/png", "Content-Length": "20000001"], Sites.png)
    case "/long": answer(200, png, Sites.png + Data(count: 20_000_001))
    case "/404": answer(404, png, Sites.png)
    case "/403": answer(403, png, Sites.png)
    case "/503": answer(503, png, Sites.png)
    case "/stuck": break
    case "/move": answer(302, ["Location": "http://q.example/ok.png"])
    case "/inside": answer(302, ["Location": "https://192.168.0.18/ok.png"])
    case "/loop": answer(302, ["Location": "/loop"])
    default: answer(404, [:])
    }
  }
}

struct OutsideFetchTests {
  let web = OutsideFetch(
    session: OutsideFetch.session {
      $0.protocolClasses = [FakeWeb.self]
      $0.timeoutIntervalForResource = 1
    }, lookup: { _ in [[93, 184, 216, 34]] })
  @Test(arguments: ["https://p.example/ok.png", "http://p.example/ok.png", "https://p.example/octet", "https://p.example/move"])
  func takesPictures(_ url: String) async throws { #expect(try await web.get(url) == Sites.png) }
  @Test(arguments: ["html", "fake.png", "big", "long", "404", "403", "inside", "loop"])
  func refusesForGood(_ path: String) async {
    await #expect(throws: Trouble.content) { try await web.get("https://p.example/" + path) }
  }
  @Test func troubleIsTemporary() async {
    await #expect(throws: Trouble.server) { try await web.get("https://p.example/503") }
    let start = ContinuousClock.now
    await #expect(throws: URLError.self) { try await web.get("https://p.example/stuck") }
    #expect(ContinuousClock.now - start < .seconds(6))
  }
}

#if canImport(Network)
  import Network
  import Synchronization

  // 真的開一台本機伺服器，看線路上實際送出什麼。
  @Suite(.serialized) struct OutsideWireTests {
    @Test func requestCarriesNothingOfOursEvenAfterRedirect() async throws {
      let seen = Mutex([String]())
      let listener = try NWListener(using: .tcp, on: .any)
      listener.newConnectionHandler = { c in
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
          let text = String(decoding: data ?? Data(), as: UTF8.self)
          seen.withLock { $0.append(text) }
          let reply = text.hasPrefix("GET /login") ? "401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"x\""
            : "302 Found\r\nSet-Cookie: theirs=1; Path=/\r\nLocation: /next"
          c.send(content: Data("HTTP/1.1 \(reply)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in c.cancel() })
        }
      }
      listener.start(queue: .global())
      while (listener.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(5)) }
      let port = Int(listener.port!.rawValue)
      let base = URL(string: "http://127.0.0.1:\(port)")!
      // 把我們的 cookie 和帳號放在系統共用的地方：一般連線會帶上。
      let cookie = HTTPCookie(properties: [.name: "CF_Authorization", .value: "secret", .domain: "127.0.0.1", .path: "/"])!
      HTTPCookieStorage.shared.setCookie(cookie)
      let space = URLProtectionSpace(host: "127.0.0.1", port: port, protocol: "http", realm: "x", authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
      let account = URLCredential(user: "fred", password: "secret", persistence: .forSession)
      URLCredentialStorage.shared.setDefaultCredential(account, for: space)
      defer {
        HTTPCookieStorage.shared.deleteCookie(cookie)
        URLCredentialStorage.shared.remove(account, for: space)
        listener.cancel()
      }
      // 對照：一般連線真的會帶，證明下面的「沒有」不是量錯。
      _ = try? await URLSession.shared.data(from: base.appending(path: "login"))
      #expect(seen.withLock { $0.joined() }.contains("secret"))
      seen.withLock { $0 = [] }

      for path in ["a.png", "a.png", "login"] {
        _ = try? await OutsideFetch.session.data(for: OutsideFetch.request(base.appending(path: path)))
      }
      let requests = seen.withLock { $0 }
      #expect(requests.count >= 4)
      for text in requests {
        let names = Set(text.components(separatedBy: "\r\n").dropFirst().compactMap { $0.split(separator: ":").first?.lowercased() })
        #expect(names.isSubset(of: ["host", "accept", "user-agent", "accept-language", "accept-encoding", "connection", "priority", "cache-control", "pragma"]), "\(names)")
        #expect(!text.contains("secret") && !text.contains("theirs"))
      }
      // 真正抓圖的那條路，本機位址連都不連。
      let before = seen.withLock { $0.count }
      await #expect(throws: Trouble.content) { try await OutsideFetch().get(base.absoluteString + "/a.png") }
      #expect(seen.withLock { $0.count } == before)
    }
  }
#endif

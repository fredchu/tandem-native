import Foundation
import Testing

@testable import TandemKit

// 可以數請求、卡住、斷線、改圖片清單的假伺服器。
actor Server {
  var ids = ["a", "b"]
  var pictures = ["/api/img/ID-1.png"]
  var status = [String: Int]()  // 路徑含這段字就回這個代碼
  var down = Set<String>()  // 路徑含這段字就斷線
  var log = [String]()
  var text = "<p>內文</p>"
  var image = Data(count: 1000)
  func set(text: String, image: Data) {
    self.text = text
    self.image = image
  }
  var moved = [String: [String]]()
  var progress = [String: String]()
  var books = [String: Int]()  // 這些是書，值是章數
  // 這些有聲音，長 60 秒、六句各 10 秒。書的第 1 章沒有聲音。
  var voiced = Set<String>()
  func set(voiced: Set<String>) { self.voiced = voiced }
  var spoken = (0..<6).map { "第\($0)句" }
  var pages = [String: String]()  // 這個路徑的內文換成這個
  func set(spoken: [String], pages: [String: String]) {
    self.spoken = spoken
    self.pages = pages
  }
  var raw = [String: String]()  // 這個路徑整個回應換成這段字，不包成 JSON
  func set(raw: [String: String]) { self.raw = raw }
  var revision = ""  // 樣式網址後面帶的版本號
  func set(revision: String) { self.revision = revision }
  var delay = Duration.zero
  private var active = [String: Int]()
  private(set) var peak = [String: Int]()  // 每種請求最多同時幾個；item、md、doc、marks 合算成 text
  func set(books: [String: Int]) { self.books = books }
  func set(delay: Duration) {
    self.delay = delay
    peak = [:]
  }
  private var gates = Set<String>()
  private var waiting = [CheckedContinuation<Void, Never>]()

  func set(
    ids: [String]? = nil, pictures: [String]? = nil, status: [String: Int]? = nil,
    down: Set<String>? = nil, moved: [String: [String]]? = nil, progress: [String: String]? = nil
  ) {
    self.ids = ids ?? self.ids
    self.pictures = pictures ?? self.pictures
    self.status = status ?? self.status
    self.down = down ?? self.down
    self.moved = moved ?? self.moved
    self.progress = progress ?? self.progress
  }
  func hold(_ part: String) { gates.insert(part) }
  func release() {
    gates = []
    waiting.forEach { $0.resume() }
    waiting = []
  }
  var isHolding: Bool { !waiting.isEmpty }
  func take() -> [String] {
    defer { log = [] }
    return log.filter { $0 != "/api/me" }  // 每次更新書目都會問有沒有開放分享，跟抓內容無關
  }
  func get(_ path: String) async throws -> Data {
    log.append(path)
    let group = path.hasPrefix("/api/img/") ? "img" : path.hasPrefix("/api/library") ? "library" : "text"
    active[group, default: 0] += 1
    peak[group] = max(peak[group] ?? 0, active[group]!)
    defer { active[group]! -= 1 }
    if delay > .zero {
      // 真的連線被取消時丟的是這種錯
      do { try await Task.sleep(for: delay) } catch { throw URLError(.cancelled) }
    }
    if gates.contains(where: path.contains) {
      await withCheckedContinuation { waiting.append($0) }
    }
    if down.contains(where: path.contains) { throw URLError(.timedOut) }
    if let code = status.first(where: { path.contains($0.key) })?.value {
      throw HTTPFailure(code: code)
    }
    if let words = raw[path] { return Data(words.utf8) }
    let parts = path.split(separator: "?")[0].split(separator: "/").map(String.init)
    let id = parts.count > 2 ? parts[2] : ""
    switch parts[1] {
    case "library":
      return try JSONSerialization.data(withJSONObject: [
        "items": ids.map {
          [
            "id": $0, "kind": books[$0] == nil ? "md" : "epub", "title": $0, "added": 1000,
            "source": books[$0] == nil ? "日記" : "書庫", "chapters": books[$0] ?? 1,
          ].merging(voiced.contains($0) ? ["audio": ["id": $0, "duration": 60]] : [:]) { $1 } as [String: Any]
        }
      ])
    case "item":
      return try JSONSerialization.data(withJSONObject: [
        "id": id, "kind": books[id] == nil ? "md" : "epub", "title": id, "lang": "zh",
        "movedFrom": moved[id] ?? [],
        "chapters": (0..<(books[id] ?? 1)).map {
          ["title": books[id] == nil ? "章" : "第\($0)章", "chars": 100] as [String: Any]
        },
      ].merging(voiced.contains(id) ? ["audio": [
        "id": id, "vtt": "/api/vtt/\(id)", "url": "/api/audio/\(id).m4a?v=1",
        "cueMap": books[id] == nil ? NSNull() : [[0, 3], [3, 3], [3, 6]],
      ] as [String: Any]] : [:]) { $1 })
    case "vtt":
      return Data(("WEBVTT\n\n" + spoken.enumerated().map { "00:\($0)0.000 --> 00:\($0)9.900\n\($1)" }.joined(separator: "\n\n")).utf8)
    case "md":
      let images = pictures.map { "<img src='\($0.replacingOccurrences(of: "ID", with: id))'>" }
      return try JSONEncoder().encode(["html": pages[path] ?? text + images.joined()])
    case "doc":
      let images = pictures.map { "<img src='\($0.replacingOccurrences(of: "ID", with: id))'>" }
      return try JSONSerialization.data(withJSONObject: [
        "html": pages[path] ?? "<h1>這是第\(parts[3])章</h1>" + text + images.joined(), "inline": "", "bodyClass": "",
        "styles": ["/api/css/\(id)/same.css" + revision],
      ])
    case "css": return Data("p{color:inherit}".utf8)
    case "file": return Data("字型".utf8)
    case "marks": return Data("[]".utf8)
    case "img": return image
    case "progress":
      return Data((progress[path] ?? (path.hasSuffix("history") ? "[]" : "{}")).utf8)
    default: throw HTTPFailure(code: 404)
    }
  }
}

@MainActor struct ReviewTests {
  let server = Server()
  let f = Fixture()
  func store(limit: Int64 = 1_000_000) -> LibraryStore {
    let s = f.store()
    s.fetch = { [server] in try await server.get($0) }
    s.wifi = true
    s.setPolicy(.init(images: .all, limitBytes: limit))
    return s
  }
  func wait(_ test: () async -> Bool) async {
    for _ in 0..<400 where await !test() { try? await Task.sleep(for: .milliseconds(5)) }
  }

  // 1. 額度滿了不可以每次同步重抓。文字約 400 位元組，圖一張 1000。
  @Test(arguments: [Int64(1), 1900, 2100]) func fullStorageStopsDownloadingImages(_ limit: Int64)
    async
  {
    let s = store(limit: limit)
    await s.refresh()
    await s.settle()
    let kept = s.items.filter { $0.images == .complete }.map(\.id)
    #expect(kept.count == (limit == 1 ? 0 : 1))
    _ = await server.take()
    await s.refresh()
    await s.settle()
    #expect(await server.take().filter { $0.contains("/img/") }.isEmpty)
    #expect(s.items.filter { $0.images == .complete }.map(\.id) == kept)
  }
  @Test func newestArticleReplacesOldestImages() async {
    let s = store(limit: 2100)
    await s.refresh()
    await s.settle()
    await server.set(ids: ["a", "b", "c"])
    await s.refresh()
    await s.settle()
    #expect(s.items.first { $0.id == "c" }?.images == .complete)
    #expect(s.items.filter { $0.images == .complete }.count == 1)
  }

  // 2. 背景補內容卡住時，書目與進度照常更新。
  @Test func refreshWorksWhileFillIsStuck() async {
    let s = store()
    s.env?.allowsWrites = true
    var puts = [String]()
    s.put = { path, _ in puts.append(path) }
    await server.hold("/api/md/")
    let first = Task { await s.refresh() }
    await wait { await server.isHolding }
    await server.set(ids: ["a", "b", "c"])
    s.markFinished("b")
    await s.refresh()
    #expect(s.items.map(\.id) == ["a", "b", "c"])
    #expect(puts == ["/api/progress/b"])
    await server.release()
    await first.value
    await s.settle()
    #expect(s.items.allSatisfy { $0.text == .complete })
  }

  // 3. 斷線就停，不逐篇逾時，也不標成失敗。
  @Test func disconnectStopsFillAndResumes() async {
    let s = store()
    await server.set(ids: (0..<9).map { "n\($0)" }, down: ["/api/item/"])
    await s.refresh()
    await s.settle()
    #expect((3...4).contains(await server.take().filter { $0.contains("/item/") }.count))
    #expect(s.status.link == .offline)
    #expect(s.items.allSatisfy { $0.text == .none || $0.text == .queued })
    await server.set(down: [])
    await s.refresh()
    await s.settle()
    #expect(s.items.allSatisfy { $0.text == .complete && $0.images == .complete })
  }
  @Test func disconnectDuringImagesStops() async {
    let s = store()
    await server.set(
      ids: (0..<9).map { "n\($0)" }, pictures: (0..<9).map { "/api/img/ID-\($0).png" },
      down: ["/api/img/"])
    await s.refresh()
    await s.settle()
    // 一篇試三張就放棄，連續三篇就停。
    #expect((9...12).contains(await server.take().filter { $0.contains("/img/") }.count))
    #expect(s.status.link == .offline)
  }
  @Test func onlyBrokenContentIsFailed() async {
    let s = store()
    await server.set(status: ["/api/md/a": 404])
    await s.refresh()
    await s.settle()
    #expect(s.items.map(\.text) == [.failed, .complete])
    #expect(s.status.link == .online)
  }

  // 4. 先上架再檢查檔案。
  @Test func coldStartShowsShelfBeforeCheckingFiles() async throws {
    let fm = FileManager.default
    let disk = try Disk(root: f.root)
    var rows = [Record]()
    for i in 0..<1539 {
      let id = "n\(i)"
      var content = Content(folder: "content/\(id)/v")
      let dir = f.root.appendingPathComponent(content.folder)
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      for j in 0..<25 {
        let path = j == 0 ? "/api/md/\(id)" : "/api/img/\(id)-\(j).png"
        content.files[path] = .init(name: "\(j)", bytes: 1, image: j > 0)
        try Data([1]).write(to: dir.appendingPathComponent("\(j)"))
      }
      content.pictures = Set(content.files.filter(\.value.image).keys)
      let entry = try JSONDecoder().decode(
        Entry.self,
        from: Data(
          "{\"id\":\"\(id)\",\"kind\":\"md\",\"title\":\"題\",\"source\":\"日記\",\"added\":1000}".utf8))
      var row = Record(entry: entry, firstSeen: .now)
      row.bundle = content
      row.text = .complete
      row.images = .complete
      rows.append(row)
    }
    try disk.save(rows)
    try fm.removeItem(at: f.root.appendingPathComponent("content/n7/v/0"))
    try fm.removeItem(at: f.root.appendingPathComponent("content/n8/v/3"))
    #if os(macOS)
      await #expect(processExitsWith: .success) { [root = f.root.path as String] in
        await opensOffline(root, count: 1539, within: 0.6)
      }
    #endif
    let s = f.store()
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    s.start()
    while !s.isLoaded { try await Task.sleep(for: .milliseconds(2)) }
    #expect(s.items.count == 1539)
    await s.settle()
    #expect(s.items[7].text != .complete)
    #expect(s.items[8].text == .complete && s.items[8].images == .partial)
    #expect(s.items.filter { $0.text == .complete }.count == 1538)
  }

  // 5. 抓不到的圖不要拖著整篇重抓。
  @Test func brokenImageWaitsForRevalidation() async {
    let s = store()
    await server.set(
      ids: ["a"], pictures: ["/api/img/ID-1.png", "/api/img/bad.png"],
      status: ["bad.png": 404])
    await s.refresh()
    await s.settle()
    #expect(s.items[0].images == .partial)
    _ = await server.take()
    await s.refresh()
    await s.settle()
    #expect(await server.take() == ["/api/library"])
    s.update("a") { $0.bundle?.checked = .distantPast }
    await server.set(status: [:])
    await s.refresh()
    await s.settle()
    #expect(s.items[0].images == .complete)
  }
  @Test func missingImagesDoNotRefetchText() async {
    let s = store()
    s.wifi = false
    await s.refresh()
    await s.settle()
    _ = await server.take()
    s.wifi = true
    await s.refresh()
    await s.settle()
    #expect(
      Set(await server.take()) == ["/api/library", "/api/img/a-1.png", "/api/img/b-1.png"])
    #expect(s.items.allSatisfy { $0.images == .complete })
  }

  // 每篇存好都讓書櫃重分一次組，首次同步會卡住畫面。
  @Test func fillUpdatesShelfInBatches() async {
    let s = store()
    await server.set(ids: (0..<60).map { "n\($0)" })
    let began = ContinuousClock.now
    await s.refresh()
    var changes = 0
    var last = s.items
    while s.items.contains(where: { $0.images != .complete }) {
      await Task.yield()
      if s.items != last {
        last = s.items
        changes += 1
      }
    }
    // 規則是最多半秒更新一次。電腦忙時存得久，次數跟著多，所以照花掉的時間算，頭尾各多給一次。
    let most = Int((ContinuousClock.now - began) / .milliseconds(500)) + 2
    #expect((1...most).contains(changes), "變了 \(changes) 次，最多 \(most) 次")
    await s.settle()
    #expect(s.items.allSatisfy { $0.text == .complete && $0.images == .complete })
  }
  @Test func shelfOrderSurvivesRelaunch() async {
    let s = store()
    await server.set(ids: ["c", "a", "b"])
    await s.refresh()
    await s.settle()
    s.setPinned("c", true)
    let next = store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.items.map(\.id) == ["c", "a", "b"])
  }

  // 進度：409、歷史中斷、回應遺失、同步與本機同時更新。
  func pending() async -> LibraryStore {
    let s = store()
    await s.refresh()
    await s.settle()
    s.env?.allowsWrites = true
    s.update("a") {
      $0.baseAt = 100
      $0.local = Position(ch: 0, off: 20, all: 0.2, at: 200)
    }
    return s
  }
  @Test func rejectedAsOlderBecomesConflict() async {
    let s = await pending()
    s.put = { [server] _, _ in
      await server.set(progress: ["/api/progress/a": #"{"ch":0,"off":90,"all":0.9,"at":300}"#])
      throw HTTPFailure(code: 409)
    }
    await s.flush()
    #expect(s.records["a"]?.conflict?.at == 300)
    #expect(s.records["a"]?.local?.off == 20)
    #expect(s.status.deadWrites == 0)
  }
  @Test func rejectedAtSamePlaceIsDelivered() async {
    let s = await pending()
    s.put = { [server] _, _ in
      await server.set(progress: ["/api/progress/a": #"{"ch":0,"off":20,"all":0.2,"at":300}"#])
      throw HTTPFailure(code: 409)
    }
    await s.flush()
    #expect(s.items[0].hasConflict == false && s.status.pendingWrites == 0)
  }
  @Test func interruptedHistoryIsCheckedLater() async {
    let s = await pending()
    var puts = 0
    s.put = { _, _ in puts += 1 }
    await server.set(down: ["history"])
    await s.flush()
    #expect(s.status.pendingWrites == 1)
    await server.set(
      down: [], progress: ["/api/progress/a/history": #"[{"ch":0,"off":15,"at":150}]"#])
    let next = store()
    next.env?.allowsWrites = true
    next.put = { _, _ in puts += 1 }
    await next.refresh()
    await next.settle()
    #expect(puts == 1)
    #expect(next.records["a"]?.conflict?.at == 150)
  }
  @Test func lostReplyIsNotMistakenForAnotherDevice() async {
    let s = await pending()
    s.put = { [server] _, body in
      let sent = String(decoding: body, as: UTF8.self)
      await server.set(progress: [
        "/api/progress/a": sent, "/api/progress/a/history": "[\(sent)]",
      ])
      throw URLError(.networkConnectionLost)
    }
    await s.flush()
    s.update("a") { $0.local = Position(ch: 0, off: 50, all: 0.5, at: 400) }
    var puts = 0
    s.put = { _, _ in puts += 1 }
    await s.flush()
    #expect(puts == 1)
    #expect(s.items[0].hasConflict == false && s.status.pendingWrites == 0)
  }
  @Test func localChangesDuringSyncFollowReplacement() async throws {
    let s = store()
    await s.refresh()
    await s.settle()
    s.setPinned("a", true)
    await server.set(ids: ["b", "c"], moved: ["c": ["a"]])
    s.beforePublish = {
      s.beforePublish = nil
      s.markFinished("a")
      s.markFinished("b")
    }
    await s.refresh()
    await s.settle()
    #expect(s.currentID(for: "a") == "c")
    #expect(s.items.first { $0.id == "c" }?.pinned == true)
    #expect(s.items.first { $0.id == "c" }?.progress == 1)
    #expect(s.items.first { $0.id == "b" }?.progress == 1)
    let next = store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.items.first { $0.id == "c" }?.progress == 1)
    #expect(next.status.pendingWrites == 2)
  }
}

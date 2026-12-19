import Foundation
import Testing

@testable import TandemKit

// 伺服器照收照存，回來的欄位可能帶小數、太大、空的、缺的、型別不同。都不可以當掉，也不可以拖累別項。
@MainActor struct OddDataTests {
  let r = ReviewTests()
  var server: Server { r.server }

  // 某個網址改回這段原文，其餘照假伺服器。
  actor Odd {
    var replies = [String: String]()
    func set(_ path: String, _ text: String?) { replies[path] = text }
  }
  let odd = Odd()
  func store() -> LibraryStore {
    let s = r.store()
    s.fetch = { [server, odd] path in
      if let text = await odd.replies[path] { return Data(text.utf8) }
      return try await server.get(path)
    }
    return s
  }
  func sync(_ s: LibraryStore) async {
    await s.refresh()
    await s.settle()
  }
  func row(_ id: String, _ more: String = "") -> String {
    #"{"id":"\#(id)","kind":"md","title":"\#(id)","source":"日記","added":1000,"chapters":1\#(more.isEmpty ? "" : "," + more)}"#
  }
  func library(_ rows: [String]) async {
    await odd.set("/api/library", #"{"items":["# + rows.joined(separator: ",") + "]}")
  }
  func saved(_ s: LibraryStore) -> Set<String> { Set(s.items.filter { $0.text == .complete }.map(\.id)) }

  // 怪的時間。整數的也放一個當對照。
  nonisolated static let times = [
    "1797000000000", "1797000000000.5", "-3.7", "9223372036854775807", "9223372036854775808", "1e300", "-1e300", "1e400",
    "null", #""昨天""#, "[]",
  ]
  @Test(arguments: times) func anyTimeStillSyncsEverything(_ at: String) async {
    await server.set(ids: ["a", "b", "c"])
    let s = store()
    let place = #"{"ch":0,"all":0.5,"at":\#(at)}"#
    await library([row("a"), row("b", #""progress":\#(place)"#), row("c")])
    await odd.set("/api/item/b", #"{"id":"b","kind":"md","lang":"zh","chapters":[{"title":"章","chars":1}],"progress":\#(place)}"#)
    await odd.set("/api/progress/b", place)
    await sync(s)
    #expect(s.items.map(\.id) == ["a", "b", "c"])
    #expect(saved(s) == ["a", "b", "c"])
    #expect(s.status.link == .online && s.status.unreadableItems == 0)
    if at.hasPrefix("1797") {
      #expect(s.items.dropFirst().first?.progress == 0.5)
      #expect(s.records["b"]?.entry.progress?.at == 1_797_000_000_000)
    }
    // 打開、讀、送，哪個時間都不可以當掉。
    await s.checkRemote("b")
    s.env?.allowsWrites = true
    s.put = { _, _ in }
    s.read("b", Position(ch: 0, all: 0.6, at: 1))
    await s.flush()
    #expect(s.items.dropFirst().first?.progress == 0.6)
  }
  @Test func everyFieldMayBeOdd() async {
    await server.set(ids: ["a"])
    let s = store()
    for bad in ["null", "1e300", "-1", "2.5", #""字""#, "[]", "{}", "true"] {
      for key in ["author", "added", "no", "category", "published", "pubSort", "audio", "bilingual", "imageBook", "simplified", "chapters", "progress"] {
        let text = #"{"id":"a","kind":"md","title":"a","source":"日記","\#(key)":\#(bad)}"#
        #expect((try? JSONDecoder().decode(Entry.self, from: Data(text.utf8)))?.id == "a", "\(key)=\(bad)")
      }
      for key in ["ch", "off", "cue", "sec", "frac", "all", "ctx"] {
        await library([row("a", #""progress":{"at":5,"\#(key)":\#(bad)}"#), row("b")])
        await s.refresh()
        #expect(s.items.map(\.id) == ["a", "b"], "\(key)=\(bad)")
        let shown = s.items.first?.progress ?? 0
        #expect((0...1).contains(shown))
      }
    }
    // 有聲音但長度看不懂：仍然有聲音。
    let sound = try? JSONDecoder().decode(
      Entry.self, from: Data(#"{"id":"a","kind":"md","title":"a","source":"日記","audio":{"id":"x","duration":1e300}}"#.utf8))
    #expect(sound?.audio?.duration == 0)
  }

  // 一項全壞，夾在好的中間。
  nonisolated static let broken = [
    #"{"id":"x"}"#, #"{"id":"x","kind":"video","title":"新種類","source":"日記","added":1}"#, "null", "7", "[]", #""字""#,
    #"{"kind":"md","title":"沒有代號","source":"日記"}"#, #"{"id":"../x","kind":"md","title":"怪代號","source":"日記"}"#,
    #"{"id":12,"kind":"md","title":"數字代號","source":"日記"}"#,
  ]
  @Test(arguments: broken) func oneBrokenItemIsSkipped(_ bad: String) async {
    await server.set(ids: ["a", "b"], pictures: ["/api/img/ID.png"])
    let s = store()
    await library([row("a"), bad, row("b")])
    await sync(s)
    #expect(s.items.map(\.id) == ["a", "b"])
    #expect(saved(s) == ["a", "b"])
    #expect(s.items.allSatisfy { $0.images == .complete })
    #expect(s.status.link == .online && s.status.unreadableItems == 1)
    // 沒網路時留著上次的數字；解得開就歸零。
    await server.set(down: ["/api/"])
    await odd.set("/api/library", nil)
    await s.refresh()
    #expect(s.status.unreadableItems == 1)
    await server.set(down: [])
    await sync(s)
    #expect(s.status.unreadableItems == 0)
  }
  // 手機裡已經有的那一項，解不開不等於被刪掉。文字、待送的進度、畫線都留著。
  @Test(arguments: [#"{"id":"b"}"#, #"{"title":"連代號都沒有"}"#]) func knownItemSurvivesWhenUnreadable(_ bad: String) async throws {
    await server.set(ids: ["a", "b", "c", "d", "e", "f"])
    let s = store()
    await sync(s)
    s.markFinished("b")
    _ = try s.addMark("b", selection: .init(ch: 0, start: 0, end: 1, quote: "內"))
    await library(["a", "c", "d", "e", "f"].map { row($0) } + [bad])
    await sync(s)
    #expect(s.items.contains { $0.id == "b" && $0.text == .complete && $0.progress == 1 })
    #expect(s.marks(for: "b").count == 1)
    #expect(s.status.pendingWrites == 2)
    #expect(s.status.link == .online && s.status.unreadableItems == 1)
    #expect(await s.load("b", root: r.f.root) != nil)
  }
  // 新版那一項解不開：舊版還在手機裡，不可以跟著消失。
  @Test func unreadableNewVersionKeepsTheOldOne() async {
    await server.set(ids: ["a", "b", "c", "d", "e", "f"])
    let s = store()
    await sync(s)
    await server.set(moved: ["b2": ["b"]])
    await library(["a", "c", "d", "e"].map { row($0) } + [#"{"id":"b2","kind":"未來"}"#])
    await sync(s)
    #expect(s.items.contains { $0.id == "b" && $0.text == .complete })
    #expect(!s.items.contains { $0.id == "f" })  // 真的刪掉的照樣拿掉
    // 看得懂之後照常換版
    await library(["a", "c", "d", "e", "b2"].map { row($0) })
    await sync(s)
    #expect(s.currentID(for: "b") == "b2" && !s.items.contains { $0.id == "b" })
  }
  @Test(arguments: [#"{"items":[{"id":"a"},{"id":"b"},7]}"#, #"{"items":{}}"#, "{}", "[]", "<html>"])
  func nothingReadableDeletesNothing(_ reply: String) async {
    await server.set(ids: ["a", "b"])
    let s = store()
    await sync(s)
    await odd.set("/api/library", reply)
    await sync(s)
    #expect(s.items.map(\.id) == ["a", "b"] && saved(s) == ["a", "b"])
    #expect(s.status.link == .serverError && s.status.unreadableItems == 0)
  }

  // 伺服器存的是 …000.5，手機記成 …000：不可以每次都當成新的。
  @Test func fractionIsNotNewerEveryTime() async {
    await server.set(ids: ["a"])
    let s = store()
    let t = 1_797_000_000_000 as Int64
    let place = #"{"ch":0,"off":10,"all":0.5,"at":1797000000000.5}"#
    await library([row("a", #""progress":{"ch":0,"all":0.5,"at":1797000000000.5}"#)])
    await odd.set("/api/progress/a", place)
    await odd.set("/api/progress/a/history", "[\(place)]")
    await sync(s)
    await s.checkRemote("a")
    s.env?.allowsWrites = true
    var sent = [Int64]()
    s.put = { [odd] _, data in
      let p = try JSONDecoder().decode(Position.self, from: data)
      sent.append(p.at)
      let text = String(decoding: data, as: UTF8.self)
      await odd.set("/api/progress/a", text)
      await odd.set("/api/progress/a/history", "[\(text),\(place)]")
    }
    s.read("a", Position(ch: 0, off: 90, all: 0.9, at: 5))  // 手機時鐘慢
    #expect(s.records["a"]?.local?.at == t + 1)
    for _ in 0..<3 { await sync(s); s.askIfNewer("a"); await s.checkRemote("a"); await s.flush() }
    #expect(sent == [t + 1])
    #expect(s.items[0].hasConflict == false && s.status.pendingWrites == 0 && s.items[0].progress == 0.9)
  }
  // 另一台真的比較新，帶小數也要問，而且只問一次。
  @Test func fractionFromAnotherDeviceStillAsksOnce() async {
    await server.set(ids: ["a"])
    let s = store()
    await sync(s)
    s.env?.allowsWrites = true
    s.update("a") {
      $0.baseAt = 100
      $0.local = Position(ch: 0, off: 20, all: 0.2, at: 200)
    }
    await odd.set("/api/progress/a", #"{"ch":0,"off":90,"all":0.9,"at":300.25}"#)
    await odd.set("/api/progress/a/history", #"[{"ch":0,"off":90,"all":0.9,"at":300.25},{"ch":0,"at":null},null]"#)
    await s.flush()
    #expect(s.records["a"]?.conflict?.at == 300)
    s.choose("a", .here)
    var puts = 0
    s.put = { [odd] _, data in
      puts += 1
      await odd.set("/api/progress/a", String(decoding: data, as: UTF8.self))
    }
    for _ in 0..<3 { await s.flush(); await s.checkRemote("a") }
    #expect(puts == 1 && s.items[0].hasConflict == false && s.status.pendingWrites == 0)
  }
  @Test func historyFindsTheOtherDeviceAmongOddRows() async {
    await server.set(ids: ["a"])
    let s = store()
    await sync(s)
    s.env?.allowsWrites = true
    s.put = { _, _ in }
    s.update("a") {
      $0.baseAt = 100
      $0.local = Position(ch: 0, off: 20, all: 0.2, at: 200)
    }
    await odd.set("/api/progress/a/history", #"[{"ch":0,"off":20,"at":200},null,{"at":1e300},{"ch":"一","at":170},{"off":15,"ch":0,"at":150.75},{}]"#)
    await s.flush()
    #expect(s.records["a"]?.conflict?.at == 150)
  }
  // 伺服器上的時間大到看不懂，永遠送不進去：照實算「送不出去的」，不可以一直再試、也不可以擋住別人。
  @Test func unbeatableTimeDoesNotHoldTheQueue() async {
    let ids = ["a", "b", "c", "d", "e"]
    await server.set(ids: ids)
    let s = store()
    await sync(s)
    s.env?.allowsWrites = true
    for id in ids.prefix(4) { await odd.set("/api/progress/" + id, #"{"ch":0,"at":null}"#) }
    var sent = [String]()
    s.put = { path, _ in
      sent.append(path)
      if !path.hasSuffix("e") { throw HTTPFailure(code: 409) }
    }
    for id in ids { s.markFinished(id) }
    await s.flush()
    await s.flush()
    #expect(sent.count == 5 && sent.contains("/api/progress/e"))
    #expect(s.status.deadWrites == 4 && s.status.pendingWrites == 0 && s.status.link == .online)
  }

  // 單項細節的附帶欄位
  @Test(arguments: [
    #""progress":{"ch":0,"at":5.5}"#, #""progress":7"#, #""settings":[]"#, #""settings":{"s2t":"好"}"#, #""settings":null"#,
    #""audio":{"url":3}"#, #""audio":null"#, #""simplified":1"#, #""lang":null"#, #""cover":5"#,
  ]) func oddDetailStillSavesText(_ field: String) async {
    await server.set(ids: ["a"])
    let s = store()
    await odd.set("/api/item/a", #"{"id":"a","kind":"md","chapters":[{"title":"章","chars":1}],\#(field)}"#)
    await sync(s)
    #expect(saved(s) == ["a"])
    #expect(await s.load("a", root: r.f.root) != nil)
  }
  @Test func oddChapterKeepsItsPlace() async throws {
    let text = #"""
      {"id":"a","kind":"epub","chapters":[{"title":"一","chars":5.5},null,{"title":null,"chars":"多"},{"title":"四","subs":[{"id":"x","title":"小"},7]}],
       "audio":{"vtt":"/v","url":"/u","cueMap":[[0,3],null,[3.5,9],["a",1]]}}
      """#
    let d = try JSONDecoder().decode(Detail.self, from: Data(text.utf8))
    #expect(d.chapters.map(\.title) == ["一", "", "", "四"])
    #expect(d.chapters[0].chars == 5 && d.chapters[3].subs?.count == 1)
    #expect(d.audio?.cueMap == [[0, 3], [0, 0], [3, 9], [0, 0]])
  }
  // 文章配的聲音沒有句子：文字照存。
  @Test func emptySubtitlesDoNotBlockText() async {
    await server.set(ids: ["a"])
    await server.set(voiced: ["a"])
    let s = store()
    await odd.set("/api/vtt/a", "WEBVTT\n\n")
    await sync(s)
    #expect(saved(s) == ["a"])
  }

  // 一條畫線解不開：其他照常更新，手機裡原本那條留著。
  @Test func oneOddMarkDoesNotHideTheOthers() async {
    await server.set(ids: ["a"])
    let s = store()
    await sync(s)
    func mark(_ id: String, _ rest: String) -> String { #"{"id":"\#(id)","item":"a",\#(rest)}"# }
    let path = "/api/marks/a?s2t=0"
    await odd.set(path, "[" + mark("m1", #""ch":0,"start":1,"end":2,"quote":"舊","color":"line","updated":1"#) + "]")
    await s.refreshMarks("a", false)
    await odd.set(path, "[" + [
      mark("m1", #""ch":"一""#), "null",
      mark("m2", #""ch":0,"start":3.0,"end":4.5,"quote":"新","note":null,"color":null,"updated":2.5"#),
      mark("m3", #""ch":null,"start":null,"end":null,"quote":null,"color":"line","updated":1e300"#),
    ].joined(separator: ",") + "]")
    await s.refreshMarks("a", false)
    let list = s.marks(for: "a")
    #expect(Set(list.map(\.id)) == ["m1", "m2", "m3"])
    #expect(list.first { $0.id == "m1" }?.quote == "舊")
    #expect(list.first { $0.id == "m3" }?.unresolved == true)
  }

  // 真的示範站：送帶小數的時間進去，整個書庫照樣存得下來。
  @Test func demoServerReturnsFractions() async throws {
    guard ProcessInfo.processInfo.environment["TANDEM_CHANGES_DEMO"] != nil,
      let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
    else { return }
    let base = URL(string: "http://127.0.0.1:\(port)")!
    let get: Fetch = { path in
      try await URLSession.shared.data(from: URL(string: path, relativeTo: base)!).0
    }
    let rows = try JSONSerialization.jsonObject(with: await get("/api/library")) as! [String: Any]
    // 前 20 篇是「強制關掉不掉資料」在用，最後一篇是進度來回在用。同時跑會互相蓋掉，所以挑倒數第四篇。
    let id = (rows["items"] as! [[String: Any]]).filter { $0["kind"] as? String == "md" }.map { $0["id"] as! String }.suffix(4).first!
    let at = Double(Int(Date().timeIntervalSince1970 * 1000)) + 0.5
    var request = URLRequest(url: URL(string: "/api/progress/" + id, relativeTo: base)!)
    request.httpMethod = "PUT"
    request.httpBody = Data(#"{"ch":0,"off":3,"all":0.25,"at":\#(String(format: "%.1f", at))}"#.utf8)
    let (_, reply) = try await URLSession.shared.data(for: request)
    #expect((reply as? HTTPURLResponse)?.statusCode == 200)
    for path in ["/api/library", "/api/item/" + id, "/api/progress/" + id, "/api/progress/" + id + "/history"] {
      #expect(String(decoding: try await get(path), as: UTF8.self).contains(String(format: "%.1f", at)), "示範站的 \(path) 要真的帶小數")
    }
    let s = r.f.store()
    s.fetch = get
    await s.refresh()
    #expect(s.items.contains { $0.id == id && $0.progress == 0.25 })
    #expect(s.status.link == .online && s.status.unreadableItems == 0)
    #expect(await s.cache(id) == nil)
    #expect(try await s.remote("/api/progress/" + id)?.at == Int64(at))
  }

  // 示範站的怪資料模式：FAULT=odd PORT=18797 sh Tools/demo/run.sh --fault，再帶 TANDEM_ODD_PORT=18797 跑。
  @Test func oddDemoServerSavesEveryText() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_ODD_PORT"].flatMap(Int.init) else { return }
    let s = LibraryStore(
      environment: .init(baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: r.f.root, allowsWrites: true))
    s.wifi = true
    await sync(s)
    #expect(s.items.count == 36 && s.status.unreadableItems == 3 && s.status.link == .online)
    let articles = s.items.filter { $0.kind == .md }
    #expect(articles.count == 30 && articles.allSatisfy { $0.text == .complete })
    for item in articles.prefix(6) { _ = try await s.openReader(item.id) }
    for item in articles { s.markFinished(item.id) }
    for _ in 0..<3 { await s.flush() }
    // 兩台的時間比較新的會問，其餘都送到；一項都不可以卡住。
    #expect(s.items.filter(\.hasConflict).isEmpty && s.status.pendingWrites == 0 && s.status.deadWrites == 1)
  }
  // 新版的細節暫時抓不到：舊版先留著。
  @Test func oldVersionStaysUntilTheNewOneIsKnown() async {
    await server.set(ids: ["a", "b", "c", "d", "e", "f"])
    let s = store()
    await sync(s)
    await server.set(ids: ["a", "b2", "c", "d", "e", "f"], status: ["/api/item/b2": 500], moved: ["b2": ["b"]])
    await sync(s)
    #expect(s.items.contains { $0.id == "b" } && !s.items.contains { $0.id == "b2" })
    await server.set(status: [:])
    await sync(s)
    #expect(s.items.contains { $0.id == "b2" } && !s.items.contains { $0.id == "b" })
  }
}

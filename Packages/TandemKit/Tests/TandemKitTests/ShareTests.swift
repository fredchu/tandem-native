import Foundation
import Testing
@testable import TandemKit

// 假的分享伺服器：規則照網頁版 server/share.ts。PUT 沒有就建立、有就改，網址不變；關掉後同一篇會拿到新的碼。
@MainActor final class ShareServer {
  var base: Any = "https://share.example"
  var rows = [[String: Any]]()
  var latest = [String: String]()  // 舊編號 → 新編號
  var gone = Set<String>()  // 不在書庫的
  var settings = [String: Any]()
  var made = 0
  var log = [String]()  // 真的送到伺服器的寫入
  var bodies = [[String: Bool]]()
  var getFails: Error?
  var lost: Error?  // 做了，但回應在路上不見
  var refused: Error?  // 沒做
  var before: (() -> Void)?  // 伺服器動手前，別台先做的事
  var wait: Duration?

  func now(_ id: String) -> String { latest[id] ?? id }
  func view(_ r: [String: Any]) -> [String: Any] {
    var r = r
    let item = now(r["item"] as! String)
    r["item"] = gone.contains(item) ? NSNull() : item
    r["title"] = gone.contains(item) ? NSNull() : "書" as Any
    r["author"] = gone.contains(item) ? NSNull() : "小林" as Any
    return r
  }
  func open(_ id: String, marks: Bool = true, notes: Bool = true, s2t: Bool = false) -> String {
    made += 1
    let code = "code\(made)"
    rows.insert(["code": code, "item": id, "marks": marks, "notes": notes, "s2t": s2t, "url": "https://share.example/s/\(code)", "created": made], at: 0)
    return code
  }
  func find(_ id: String) -> Int? { rows.firstIndex { now($0["item"] as! String) == now(id) } }

  func get(_ path: String) throws -> Data? {
    let part = path.split(separator: "/").map(String.init)
    let out: Any
    switch part[1] {
    case "me": if let getFails { throw getFails }; out = ["user": "a", "publicBase": base]
    case "settings": out = settings
    case "shares", "share":
      if let getFails { throw getFails }
      if base is NSNull { throw HTTPFailure(code: 404) }
      out = part[1] == "shares" ? rows.map(view) : find(part[2]).map { view(rows[$0]) } ?? [:] as Any
    default: return nil
    }
    return try JSONSerialization.data(withJSONObject: out)
  }
  func send(_ path: String, _ body: Data, _ method: String) async throws -> Data {
    log.append(method + " " + path)
    if let wait { try await Task.sleep(for: wait) }
    if let refused { throw refused }
    before?()
    let id = path.split(separator: "/").map(String.init)[2]
    let out: [String: Any]
    if method == "PUT" {
      let b = try JSONDecoder().decode([String: Bool].self, from: body)
      bodies.append(b)
      if gone.contains(now(id)) { throw HTTPFailure(code: 404) }
      if find(id) == nil { _ = open(now(id)) }
      for key in ["marks", "notes", "s2t"] { rows[find(id)!][key] = b[key] }
      out = view(rows[find(id)!])
    } else {
      let had = rows.count
      rows.removeAll { $0["code"] as? String == id }
      out = ["ok": rows.count < had]
    }
    if let lost { throw lost }
    return try JSONSerialization.data(withJSONObject: out)
  }
}

@MainActor struct ShareTests {
  let f = Fixture()
  let server = ShareServer()

  func store(writes: Bool = true) async -> LibraryStore {
    let s = f.store()
    s.fetch = { [server, demo = f.demo] path in
      if let data = try await server.get(path) { return data }
      return try await demo.get(path)
    }
    s.put = { _, _ in }
    s.sharing.send = { [server] in try await server.send($0, $1, $2) }
    s.env?.allowsWrites = writes
    await s.refresh()
    await s.refreshShares()
    return s
  }
  func fails(_ expected: ShareTrouble, _ work: () async throws -> Void) async {
    await #expect(throws: expected) { try await work() }
  }

  // 伺服器沒開放就整個不顯示；沒網路時沿用上次的答案
  @Test func hiddenUntilServerAllows() async throws {
    server.base = NSNull()
    let s = await store()
    let item = try #require(s.items.first)
    #expect(!s.canShare(item))
    server.base = ""
    await s.refreshShares()
    #expect(!s.canShare(item))
    server.base = "https://share.example"
    await s.refreshShares()
    #expect(s.canShare(item))
    server.getFails = URLError(.notConnectedToInternet)
    #expect(await s.refreshShares() == .offline)
    #expect(s.canShare(item))
    var sound = item
    sound.kind = .audio
    #expect(!s.canShare(sound))
  }
  @Test func openingThePageNeverPublishes() async throws {
    let s = await store()
    #expect(try await s.checkShare("1") == nil)
    #expect(server.log.isEmpty && server.rows.isEmpty)
  }
  @Test func createsThenChangesKeepingTheAddress() async throws {
    let s = await store()
    try await s.createShare("1", marks: true, notes: true)
    let first = try #require(s.share(for: "1"))
    #expect(first.marks && first.notes)
    #expect(first.message == "書｜小林\nhttps://share.example/s/code1")
    try await s.changeShare("1", first, marks: true, notes: false)
    let second = try #require(s.share(for: "1"))
    #expect(second.url == first.url && second.marks && !second.notes)
    // 不帶畫線就一定不帶備註
    try await s.changeShare("1", second, marks: false, notes: true)
    #expect(server.bodies.last?["notes"] == false)
    #expect(s.share(for: "1")?.notes == false)
  }
  @Test func messageFollowsTheWebRule() {
    func words(_ title: String?, _ author: String?) -> String {
      ArticleShare(code: "c", item: "1", title: title, author: author, marks: true, notes: true, s2t: false, url: "u").message
    }
    #expect(words("題", "人") == "題｜人\nu")
    #expect(words("題", nil) == "題\nu")
    #expect(words("題", "") == "題\nu")
    #expect(words("人說的題", "人") == "人說的題\nu")
    #expect(words(nil, "人") == "u")
  }
  @Test func doubleTapSendsOnce() async throws {
    let s = await store()
    server.wait = .milliseconds(50)
    async let a: Void = s.createShare("1", marks: true, notes: true)
    async let b: Void = s.createShare("1", marks: true, notes: true)
    _ = try await (a, b)
    #expect(server.log == ["PUT /api/share/1"])
  }
  @Test func readOnlyStillShowsButSendsNothing() async throws {
    _ = server.open("1")
    let s = await store(writes: false)
    let share = try #require(s.share(for: "1"))
    await fails(.readOnly) { try await s.createShare("2", marks: true, notes: true) }
    await fails(.readOnly) { try await s.changeShare("1", share, marks: false, notes: false) }
    await fails(.readOnly) { try await s.stopShare(share) }
    #expect(server.log.isEmpty && server.rows.count == 1 && s.share(for: "1") == share)
  }

  // 沒網路：講明，而且之後連上也不可以自己補送
  @Test func offlineNeverQueues() async throws {
    let s = await store()
    server.getFails = URLError(.notConnectedToInternet)
    await fails(.offline) { try await s.createShare("1", marks: true, notes: true) }
    server.getFails = nil
    await s.refresh()
    await s.refreshShares()
    await s.flush()
    #expect(server.log.isEmpty && server.rows.isEmpty)
  }
  @Test func lostAnswerIsAskedAgain() async throws {
    let s = await store()
    server.lost = URLError(.networkConnectionLost)
    try await s.createShare("1", marks: true, notes: false)
    #expect(s.share(for: "1")?.code == "code1")
    #expect(server.log.count == 1)
    // 停止也一樣：其實停了，就要顯示停了
    try await s.stopShare(try #require(s.share(for: "1")))
    #expect(s.share(for: "1") == nil)
  }
  @Test func lostAndCannotAskSaysUnsure() async throws {
    let s = await store()
    server.lost = URLError(.timedOut)
    server.before = { [server] in server.getFails = URLError(.timedOut) }
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.before = nil
    server.lost = nil
    server.getFails = nil
    #expect(try await s.checkShare("1")?.code == "code1")
  }
  @Test func serverErrorMeansNotShared() async throws {
    let s = await store()
    server.refused = HTTPFailure(code: 503)
    await fails(.server) { try await s.createShare("1", marks: true, notes: true) }
    #expect(s.share(for: "1") == nil)
    server.refused = HTTPFailure(code: 403)
    await fails(.refused) { try await s.createShare("1", marks: true, notes: true) }
  }
  @Test func strangeAnswerIsNotTakenAsUnshared() async throws {
    _ = server.open("1")
    let s = await store()
    server.rows[0]["marks"] = "是"
    await fails(.server) { try await s.checkShare("1") }
    #expect(s.share(for: "1")?.code == "code1")
  }

  // 別台先動過
  @Test func closedElsewhereIsNotReopenedByAToggle() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.rows = []
    await fails(.changed) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(server.rows.isEmpty && server.log.isEmpty && s.share(for: "1") == nil)
  }
  @Test func closedInTheLastMomentIsTakenBack() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.before = { [server] in
      server.before = nil
      server.rows = []
    }
    await fails(.changed) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(server.rows.isEmpty && s.share(for: "1") == nil)
  }
  @Test func alreadySharedElsewhereKeepsItsSettings() async throws {
    let s = await store()
    _ = server.open("1", notes: false)
    await fails(.changed) { try await s.createShare("1", marks: true, notes: true) }
    #expect(server.log.isEmpty)
    #expect(s.share(for: "1")?.notes == false)
  }
  @Test func stopFindsTheNewAddress() async throws {
    _ = server.open("1")
    let s = await store()
    let old = try #require(s.share(for: "1"))
    server.rows = []
    _ = server.open("1")
    await fails(.changed) { try await s.stopShare(old) }
    #expect(s.share(for: "1")?.code == "code2")
    server.rows = []
    try await s.stopShare(try #require(s.share(for: "1")))  // 別台已經停了，結果就是停了
    #expect(s.share(for: "1") == nil)
  }

  // 換新版
  @Test func followsTheNewVersion() async throws {
    let s = await store()
    try await s.createShare("1", marks: true, notes: true)
    // 伺服器先換了，這台還不知道
    server.latest["1"] = "31"
    #expect(try await s.checkShare("1")?.item == "31")
    await s.refreshShares()
    #expect(s.share(for: "1")?.code == "code1")
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    #expect(s.currentID(for: "1") == "31")
    #expect(s.share(for: "1")?.code == "code1" && s.share(for: "31")?.code == "code1")
    try await s.changeShare("1", try #require(s.share(for: "31")), marks: true, notes: false)
    #expect(server.log.last == "PUT /api/share/31" && server.rows.count == 1)
  }
  @Test func goneArticleCanStillBeStopped() async throws {
    _ = server.open("99")
    server.gone = ["99"]
    let s = await store()
    let row = try #require(s.sharing.shares.first)
    #expect(row.title == nil && row.item == nil)
    try await s.stopShare(row)
    #expect(server.rows.isEmpty && s.sharing.shares.isEmpty)
    await fails(.missing) { try await s.createShare("99", marks: true, notes: true) }
  }

  // 簡轉繁
  @Test func sendsTheConversionOnScreen() async throws {
    server.settings = ["s2t": true]
    let s = await store()
    try await s.createShare("1", marks: true, notes: true)  // 從清單直接分享，還沒打開過
    #expect(server.bodies.last?["s2t"] == true)
  }
  @Test func conversionChangeFollowsButNeverPublishes() async throws {
    _ = server.open("1", notes: false)
    let s = await store()
    try s.setS2T(true, for: "1")
    try s.setS2T(true, for: "2")
    await s.flush()
    for _ in 0..<200 where s.annotations.settings.follow?.isEmpty == false { try await Task.sleep(for: .milliseconds(5)) }
    #expect(server.rows.count == 1)
    #expect(server.log.allSatisfy { $0 == "PUT /api/share/1" } && !server.log.isEmpty)
    #expect(server.rows[0]["s2t"] as? Bool == true && server.rows[0]["notes"] as? Bool == false)
  }
  @Test func conversionFollowsAfterRestart() async throws {
    _ = server.open("1")
    let s = await store()
    s.env?.allowsWrites = false
    try s.setS2T(true, for: "1")
    let next = await store()
    for _ in 0..<200 where next.annotations.settings.follow?.isEmpty == false { await next.refresh(); try await Task.sleep(for: .milliseconds(5)) }
    #expect(server.rows[0]["s2t"] as? Bool == true && server.rows.count == 1)
  }
  @Test func oldSettingsStillLoad() throws {
    let old = #"{"values":{"1":true},"pending":["1"],"failed":[],"retry":{"count":0,"after":0}}"#
    #expect(try JSONDecoder().decode(ConversionSettings.self, from: Data(old.utf8)).values == ["1": true])
  }

  @Test func countsMarksNotSentYet() async throws {
    let s = await store(writes: false)
    let m = try s.addMark("1", selection: .init(ch: 0, start: 2, end: 4, quote: "並讀"))
    try s.editMark(m, note: "記下來")
    #expect(s.unsentMarks("1") == 1 && s.unsentMarks("2") == 0)
  }
  @Test func remembersForOffline() async throws {
    _ = server.open("1")
    _ = await store()
    server.getFails = URLError(.notConnectedToInternet)
    let s = await store()
    #expect(s.sharing.enabled && s.share(for: "1")?.code == "code1")
    await fails(.offline) { try await s.checkShare("1") }
    #expect(s.share(for: "1") != nil)
  }
  // 問清單的答案比建立還早，晚到了不可以把剛建立的蓋掉
  @Test func lateListDoesNotEraseANewShare() async throws {
    let s = await store()
    let normal = s.fetch
    s.fetch = { path in
      let data = try await normal(path)
      if path == "/api/shares" { try await Task.sleep(for: .milliseconds(100)) }
      return data
    }
    async let late = s.refreshShares()
    try await Task.sleep(for: .milliseconds(30))
    try await s.createShare("1", marks: true, notes: true)
    _ = await late
    #expect(s.share(for: "1")?.code == "code1")
  }
}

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
  var codes = [String?]()  // 每次 PUT 帶的代號
  var knowsCode = false  // 新版伺服器：帶了代號就只改那一個，對不上回 409。舊版忽略代號
  var getFails: Error?
  var lost: Error?  // 做了，但回應在路上不見
  var refused: Error?  // 沒做
  var refusedLater: Error?  // 只有停止這個動作送不到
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
    rows.insert(["code": code, "item": id, "marks": marks, "notes": notes, "s2t": s2t, "url": "https://share.example/s/\(code)", "created": Date.now.timeIntervalSince1970 * 1000], at: 0)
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
    if method == "DELETE", let refusedLater { throw refusedLater }
    before?()
    let id = path.split(separator: "/").map(String.init)[2]
    let out: [String: Any]
    if method == "PUT" {
      let all = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any]), code = all["code"]
      let b = all.compactMapValues { $0 as? Bool }
      bodies.append(b)
      codes.append(code as? String)
      if gone.contains(now(id)) { throw HTTPFailure(code: knowsCode && code != nil ? 409 : 404) }
      if knowsCode, let code {
        guard let code = code as? String, !code.isEmpty else { throw HTTPFailure(code: 400) }
        guard let i = find(id), rows[i]["code"] as? String == code else { throw HTTPFailure(code: 409) }
      }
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
  // 確定被拒絕才可以說沒做。5xx、逾時、斷線之後問到「沒有」，只是現在還沒有
  @Test func refusedIsCertain() async throws {
    let s = await store()
    server.refused = HTTPFailure(code: 403)
    await fails(.refused) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = URLError(.notConnectedToInternet)
    await fails(.offline) { try await s.createShare("1", marks: true, notes: true) }
    #expect(s.sharing.late.isEmpty && s.shareNotice("1") == nil)
  }
  @Test(arguments: [URLError(.timedOut), URLError(.networkConnectionLost), HTTPFailure(code: 503)] as [any Error])
  func lateCreateIsNeverCalledUnsent(_ error: any Error) async throws {
    let s = await store()
    server.refused = error
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: false) }
    #expect(try await s.checkShare("1") == nil)
    #expect(s.shareNotice("1") == .creating)
    server.refused = nil
    _ = server.open("1", notes: false)  // 那個請求現在才做完。是使用者要的，不可以收回
    await s.settleShares()
    #expect(s.share(for: "1")?.code == "code1" && server.rows.count == 1 && s.shareNotice("1") == nil)
  }
  @Test func pressingAgainAfterALateCreateIsFine() async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = nil
    _ = server.open("1")
    try await s.createShare("1", marks: true, notes: true)
    #expect(server.rows.count == 1 && s.share(for: "1")?.code == "code1")
  }
  // 建立逾時、再按成功，接著停止，遲到的那個又開一個：要關掉並告訴使用者。App 重開過也一樣
  @Test(arguments: [false, true]) func lateCreateAfterStopIsClosed(_ restarts: Bool) async throws {
    var s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: false, notes: false) }
    server.refused = nil
    try await s.createShare("1", marks: false, notes: false)
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: true, notes: false) }
    #expect(s.shareNotice("1") == .changing)
    server.refused = nil
    try await s.stopShare(share)
    await s.settleShares()
    #expect(s.shareNotice("1") == .reopening)
    s.sharing.watch?.cancel()
    _ = server.open("1", marks: false, notes: false)
    if restarts { s = await store() } else { await s.settleShares() }
    #expect(server.rows.isEmpty && s.share(for: "1") == nil && s.shareNotice("1") == .tookBack)
    s.sawShareNotice("1")
    #expect(s.shareNotice("1") == .reopening)
    // 時間過了再問一次，沒有就真的沒事
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(s.sharing.late.isEmpty && s.shareNotice("1") == nil)
  }
  // 只有改設定沒回音：它帶了代號，開不出新網址。這台或別台停掉後又刻意重開的，不可以關，也不可以照舊的設定去改
  @Test(arguments: [false, true], [false, true]) func reopenedElsewhereIsLeftAlone(_ stopsHere: Bool, _ restarts: Bool) async throws {
    server.knowsCode = true
    _ = server.open("1")
    var s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(s.shareNotice("1") == .changing)
    server.refused = nil
    if stopsHere { try await s.stopShare(share) } else { server.rows = [] }
    await s.settleShares()
    #expect(s.share(for: "1") == nil && s.shareNotice("1") == nil)
    s.sharing.watch?.cancel()
    _ = server.open("1")
    let sent = server.log.count
    if restarts { s = await store() }
    await s.settleShares()
    try await s.checkShare("1")
    await s.settleShares()
    #expect(s.shareNotice("1") == nil)
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(server.log.count == sent && server.rows.count == 1 && server.rows.first?["notes"] as? Bool == true)
    #expect(s.share(for: "1")?.code == "code2" && s.shareNotice("1") == nil && s.sharing.late.isEmpty)
  }
  // 改設定沒回音，當場再問就看到別台重開的新網址：顯示它，不收
  @Test func reopenedWhileChangingIsLeftAlone() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    s.sharing.send = { [server] _, _, _ in
      server.rows = []
      _ = server.open("1")
      throw URLError(.timedOut)
    }
    await fails(.changed) { try await s.changeShare("1", share, marks: false, notes: false) }
    s.sharing.send = { [server] in try await server.send($0, $1, $2) }
    await s.settleShares()
    #expect(server.log.isEmpty && s.share(for: "1")?.code == "code2" && s.share(for: "1")?.notes == true)
  }
  // 建立有回音了，剩下沒回音的只有改設定：一樣不可以關別台的
  @Test func answeredCreateIsNotWatched() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: false, notes: false) }
    server.refused = nil
    server.rows = []
    try await s.createShare("1", marks: true, notes: false)
    server.rows = []
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.map { $0["code"] as? String } == ["code3"] && s.shareNotice("1") == nil)
  }
  // 建立還沒回音，中間的修改有回音：那不是建立的回音，停掉後才到的建立還是要關
  @Test func answeredChangeDoesNotSettleALateCreate() async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = nil
    _ = server.open("1")
    let share = try #require(try await s.checkShare("1"))
    try await s.changeShare("1", share, marks: true, notes: false)
    try await s.stopShare(share)
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.isEmpty && s.shareNotice("1") == .tookBack)
  }
  // 別台用一樣的設定重開，這台開過分享頁或按過建立：帳不可以改認新網址。別台之後打開備註，不可以改回去
  @Test(arguments: [false, true]) func lookingDoesNotAdoptTheNewAddress(_ presses: Bool) async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: true, notes: false) }
    s.sharing.watch?.cancel()
    server.refused = nil
    server.rows = []
    _ = server.open("1", notes: false)
    if presses { await fails(.changed) { try await s.createShare("1", marks: true, notes: false) } } else { try await s.checkShare("1") }
    server.rows[0]["notes"] = true
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(server.rows.first?["notes"] as? Bool == true)
  }
  // 舊版 App 存下的帳沒寫是不是建立：分不清，照樣收
  @Test func oldLedgerStillCloses() async throws {
    _ = server.open("1")
    let s = await store()
    let old = #"{"count":1,"until":\#(Date.now.timeIntervalSinceReferenceDate + 100),"code":"code1","wanted":false,"marks":true,"notes":true,"s2t":false}"#
    s.sharing.late["1"] = try JSONDecoder().decode(Sharing.Late.self, from: Data(old.utf8))
    server.rows = []
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.isEmpty && s.shareNotice("1") == .tookBack)
  }
  // 別台重開後，這台跟著改簡轉繁又沒回音：先前為舊網址按的設定，不可以套到新的上
  @Test func oldPressDoesNotNarrowTheNewAddress() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: false, notes: false) }
    server.rows = []
    _ = server.open("1")
    try s.setS2T(true, for: "1")
    await s.flush()
    for _ in 0..<200 where s.sharing.late["1"]?.code != "code2" || s.sharing.busy { try await Task.sleep(for: .milliseconds(5)) }
    #expect(s.sharing.late["1"]?.code == "code2")
    s.sharing.watch?.cancel()
    server.refused = nil
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(server.rows.first?["marks"] as? Bool == true && server.rows.first?["notes"] as? Bool == true)
  }
  // 建立按了兩次都沒回音，第一個到了、使用者停掉，第二個才到：已經不是使用者要的
  @Test func secondLateCreateAfterStopIsClosed() async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = nil
    _ = server.open("1")
    await s.refreshShares()
    try await s.stopShare(try #require(s.share(for: "1")))
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.isEmpty && s.share(for: "1") == nil && s.shareNotice("1") == .tookBack)
  }
  // 第一次建立沒回音，第二次成功，確認過之後停掉，第一次那個才到：還是要關掉
  @Test(arguments: [false, true]) func firstLateCreateAfterConfirmedStopIsClosed(_ opensPage: Bool) async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = nil
    try await s.createShare("1", marks: true, notes: true)
    if opensPage { try await s.checkShare("1") } else { await s.settleShares() }
    #expect(s.shareNotice("1") == nil)
    try await s.stopShare(try #require(s.share(for: "1")))
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.isEmpty && s.share(for: "1") == nil && s.shareNotice("1") == .tookBack)
  }
  // 沒回音的建立還在路上，別台剛好用同樣設定開了一個：看起來像做完了，其實還沒
  @Test func lookalikeShareDoesNotSettleALateCreate() async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
    server.refused = nil
    _ = server.open("1")
    await s.settleShares()
    try await s.stopShare(try #require(s.share(for: "1")))
    _ = server.open("1")
    await s.settleShares()
    #expect(server.rows.isEmpty && s.shareNotice("1") == .tookBack)
  }
  // 先按帶備註、沒回音，再按不帶、成功。第一次那個才到，備註又打開：改回使用者最後按的。重開 App 也一樣
  @Test(arguments: [false, true], [false, true]) func lateActionDoesNotBringNotesBack(_ creates: Bool, _ restarts: Bool) async throws {
    server.knowsCode = true
    if !creates { _ = server.open("1", notes: false) }
    var s = await store()
    let old = s.share(for: "1")
    server.refused = URLError(.timedOut)
    await fails(.unsure) {
      if let old { try await s.changeShare("1", old, marks: true, notes: true) } else { try await s.createShare("1", marks: true, notes: true) }
    }
    server.refused = nil
    if let old { try await s.changeShare("1", old, marks: true, notes: false) } else { try await s.createShare("1", marks: true, notes: false) }
    s.sharing.watch?.cancel()
    server.rows[0]["notes"] = true
    if restarts { s = await store() } else { await s.settleShares() }
    #expect(server.rows.count == 1 && server.rows[0]["notes"] as? Bool == false && server.rows[0]["marks"] as? Bool == true)
    #expect(s.share(for: "1")?.notes == false)
    // 別台改得更少：不動它，也不把畫線加回去
    server.rows[0]["marks"] = false
    let sent = server.log.count
    await s.settleShares()
    #expect(server.log.count == sent && s.share(for: "1")?.marks == false)
  }
  // 只收超過的那一項，另一項照伺服器現在的樣子
  @Test func narrowingNeverOpensTheOther() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: true, notes: false) }
    server.refused = nil
    try await s.changeShare("1", share, marks: false, notes: false)
    s.sharing.late["1"]?.limit = .init(marks: false, notes: true)
    server.rows[0]["marks"] = true
    server.rows[0]["notes"] = false
    await s.settleShares()
    #expect(server.rows[0]["marks"] as? Bool == false && server.rows[0]["notes"] as? Bool == false)
  }
  // 最後按的自己也沒回音：先等它。時間到了還是比較公開，才改回來
  @Test func unansweredPressIsWaitedForFirst() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", share, marks: true, notes: false) }
    server.refused = nil
    let sent = server.log.count
    await s.settleShares()
    #expect(server.log.count == sent)
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(server.rows[0]["notes"] as? Bool == false && server.rows.count == 1)
  }
  // 背景跟著改簡轉繁不算使用者按的：別台之後刻意打開備註，不可以改回去
  @Test func followingIsNotAPress() async throws {
    _ = server.open("1", notes: false)
    let s = await store()
    server.refused = URLError(.timedOut)
    try s.setS2T(true, for: "1")
    await s.flush()
    for _ in 0..<200 where s.sharing.late.isEmpty || s.sharing.busy { try await Task.sleep(for: .milliseconds(5)) }
    s.sharing.watch?.cancel()
    server.refused = nil
    server.rows[0]["notes"] = true
    s.sharing.late["1"]?.until = .now
    await s.settleShares()
    #expect(server.rows[0]["notes"] as? Bool == true)
  }
  // 同一篇兩個網址，停一個：另一個不可以跟著關。平常、或改設定沒回音時都一樣，不管停的是哪個、這台先前知不知道另一個
  @Test(arguments: [(false, "code2"), (false, "code1"), (true, "code2"), (true, "code1")], [false, true])
  func stoppingOneLeavesTheOther(_ which: (late: Bool, stops: String), _ known: Bool) async throws {
    server.knowsCode = true
    _ = server.open("1")
    _ = server.open("1")
    let s = await store()
    let stops = try #require(s.sharing.shares.first { $0.code == which.stops })
    if which.late {
      server.refused = URLError(.timedOut)
      await fails(.unsure) { try await s.changeShare("1", try #require(s.share(for: "1")), marks: true, notes: false) }
      server.refused = nil
    }
    if !known { s.sharing.shares.removeAll { $0.code != which.stops } }
    try await s.stopShare(stops)
    await s.settleShares()
    await s.settleShares()
    let other = which.stops == "code1" ? "code2" : "code1"
    #expect(server.rows.map { $0["code"] as? String } == [other])
    #expect(server.log.filter { $0.hasPrefix("DELETE") }.count == 1 && s.shareNotice("1") != .tookBack)
    try await s.checkShare("1")
    #expect(s.share(for: "1")?.code == other)
  }
  // 還有建立沒回音時：這台早就知道的不收；沒見過的分不出來，寧可關掉並提醒（手機時鐘可能不準，不比時間）
  @Test(arguments: [false, true]) func onlyKnownAddressesSurviveALateCreate(_ known: Bool) async throws {
    _ = server.open("1")
    server.rows[0]["created"] = (Date.now.timeIntervalSince1970 - 60) * 1000
    _ = server.open("1")
    let s = await store()
    if !known { s.sharing.shares.removeAll { $0.code == "code1" } }
    let newer = try #require(s.share(for: "1"))
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.changeShare("1", newer, marks: true, notes: false) }
    s.sharing.late["1"]?.creates = 1
    server.refused = nil
    try await s.stopShare(newer)
    await s.settleShares()
    #expect(server.rows.map { $0["code"] as? String } == (known ? ["code1"] : []) && s.share(for: "1")?.code == (known ? "code1" : nil))
    #expect((s.shareNotice("1") == .tookBack) == !known)
  }
  // 隔很久才在別台刻意開的，不可以當成遲到的請求收掉
  @Test func aMuchLaterShareIsLeftAlone() async throws {
    let s = await store()
    server.refused = URLError(.timedOut)
    await fails(.unsure) { try await s.createShare("1", marks: false, notes: false) }
    server.refused = nil
    try await s.createShare("1", marks: false, notes: false)
    try await s.stopShare(try #require(s.share(for: "1")))
    #expect(s.sharing.late["1"] != nil)
    s.sharing.late["1"]?.until = .now - 7200
    _ = server.open("1")
    server.rows[0]["created"] = Date.now.timeIntervalSince1970 * 1000
    await s.settleShares()
    #expect(server.rows.count == 1 && s.share(for: "1")?.code == "code2" && s.sharing.late.isEmpty)
  }
  // 剛好在忙時按停止：排在後面，一定要送
  @Test func stopWaitsForItsTurn() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.wait = .milliseconds(100)
    async let change: Void = s.changeShare("1", share, marks: false, notes: false)
    for _ in 0..<200 where !s.sharing.busy { try await Task.sleep(for: .milliseconds(1)) }
    async let stop: Void = s.stopShare(share)
    _ = try await (change, stop)
    #expect(server.log == ["PUT /api/share/1", "DELETE /api/shares/code1"])
    #expect(server.rows.isEmpty && s.share(for: "1") == nil && s.sharing.stopping.isEmpty)
  }
  // 停止沒有回音：清單裡還在、或清單看不懂，都不可以說已經停了
  @Test func unknownStopIsNotCalledStopped() async throws {
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.refusedLater = URLError(.timedOut)
    await fails(.unsure) { try await s.stopShare(share) }
    server.rows[0]["marks"] = "是"
    await fails(.unsure) { try await s.stopShare(share) }
    #expect(s.share(for: "1") != nil && s.sharing.unreadable == 1)
    await s.refreshShares()
    #expect(s.share(for: "1") != nil && s.sharing.unreadable == 1)
    server.rows = []
    await s.refreshShares()
    #expect(s.share(for: "1") == nil && s.sharing.unreadable == 0)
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
    await fails(.tookBack) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(server.rows.isEmpty && s.share(for: "1") == nil)
  }
  // 建立不帶代號；改設定與跟著改簡轉繁一律帶
  @Test(arguments: [false, true]) func changesCarryTheCode(_ knows: Bool) async throws {
    server.knowsCode = knows
    let s = await store()
    try await s.createShare("1", marks: true, notes: true)
    try await s.changeShare("1", try #require(s.share(for: "1")), marks: true, notes: false)
    try s.setS2T(true, for: "1")
    await s.flush()
    for _ in 0..<200 where server.codes.count < 3 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(server.codes == [nil, "code1", "code1"])
    #expect(server.rows.count == 1 && server.rows[0]["s2t"] as? Bool == true)
  }
  // 新版伺服器回 409：那個網址已經停了。什麼都不會被開出來，也沒有東西要收
  @Test func goneAnswerMeansStopped() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.before = { [server] in
      server.before = nil
      server.rows = []
    }
    await fails(.changed) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(server.log == ["PUT /api/share/1"] && server.rows.isEmpty)
    #expect(s.share(for: "1") == nil && s.shareNotice("1") == nil)
  }
  // 同一篇有兩個網址：伺服器只認較新的，改較舊的回 409，但它其實還開著。不可以說成停了
  @Test(arguments: [false, true]) func olderAddressIsNotCalledStopped(_ late: Bool) async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let old = try #require(s.share(for: "1"))
    if late {
      server.before = { [server] in
        server.before = nil
        _ = server.open("1")
      }
    } else { _ = server.open("1") }
    await fails(.another) { try await s.changeShare("1", old, marks: false, notes: false) }
    #expect(s.sharing.shares.map(\.code) == ["code2", "code1"] && s.share(for: "1")?.code == "code2")
    #expect(server.rows.allSatisfy { $0["marks"] as? Bool == true })
    try await s.stopShare(old)
    try await s.stopShare(try #require(s.share(for: "1")))
    #expect(server.rows.isEmpty && s.sharing.shares.isEmpty)
  }
  // 文章剛從伺服器消失：設定改不了，但網址還開著，要停得掉
  @Test func goneArticleIsNotCalledStopped() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    try await s.checkShare("1")
    server.gone = ["1"]
    await fails(.missing) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(s.share(for: "1")?.code == "code1")
    try await s.stopShare(share)
    #expect(server.rows.isEmpty && s.sharing.shares.isEmpty)
  }
  // 409 之後清單裡有看不懂的：那筆可能就是它
  @Test func goneAnswerWithAStrangeListIsUnsure() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.before = { [server] in
      server.before = nil
      _ = server.open("1")
      server.rows[1]["marks"] = "是"
    }
    await fails(.unsure) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(s.sharing.shares.contains { $0.code == "code1" })
  }
  // 409 之後問不到清單：不知道，就不可以說已經停了
  @Test func goneAnswerIsUnsureWhenWeCannotAsk() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.before = { [server] in
      server.before = nil
      server.rows = []
      server.getFails = URLError(.timedOut)
    }
    await fails(.unsure) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(s.share(for: "1")?.code == "code1")
    server.getFails = nil
    #expect(try await s.checkShare("1") == nil)
  }
  // 別台停掉又重開：新的是別台要的，顯示它，不改也不收
  @Test func goneAnswerShowsTheNewAddress() async throws {
    server.knowsCode = true
    _ = server.open("1")
    let s = await store()
    let share = try #require(s.share(for: "1"))
    server.before = { [server] in
      server.before = nil
      server.rows = []
      _ = server.open("1")
    }
    await fails(.changed) { try await s.changeShare("1", share, marks: false, notes: false) }
    #expect(s.share(for: "1")?.code == "code2" && s.share(for: "1")?.marks == true)
    #expect(server.rows.count == 1 && server.log == ["PUT /api/share/1"])
  }
  // 意外開出新網址又收不回：要講，重開 App 後也要繼續收。不管是舊伺服器當場開的，還是遲到的建立開的
  @Test(arguments: [false, true]) func failedTakeBackIsRetried(_ lateCreate: Bool) async throws {
    let s = await store()
    if lateCreate {
      server.refused = URLError(.timedOut)
      await fails(.unsure) { try await s.createShare("1", marks: true, notes: true) }
      server.refused = nil
      try await s.createShare("1", marks: true, notes: true)
      try await s.stopShare(try #require(s.share(for: "1")))
      _ = server.open("1")
      server.refusedLater = URLError(.networkConnectionLost)
      await s.settleShares()
      #expect(s.shareNotice("1") == .leftOpen)
    } else {
      _ = server.open("1")
      let share = try #require(try await s.checkShare("1"))
      server.before = { [server] in
        server.rows = []
        server.before = nil
        server.refusedLater = URLError(.networkConnectionLost)
      }
      await fails(.leftOpen) { try await s.changeShare("1", share, marks: false, notes: false) }
    }
    #expect(server.rows.count == 1 && s.sharing.revoke == ["code2"])
    s.sharing.watch?.cancel()
    server.refusedLater = nil
    let next = await store()
    await next.refresh()
    #expect(server.rows.isEmpty && next.sharing.revoke.isEmpty && next.share(for: "1") == nil)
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

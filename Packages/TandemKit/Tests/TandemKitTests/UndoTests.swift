import Foundation
import Testing

@testable import TandemKit

// 「標成讀完」「從頭開始」之後幾秒內可以復原：位置要原封不動，伺服器不可以先收到再被蓋回來。
@MainActor struct UndoTests {
  // 規則照伺服器：比較舊的回 409，歷史照實回。
  @MainActor final class Server {
    var now: Position?
    var history = [Position]()
    var down = false
    var slow: (() async -> Void)?  // 收到寫入後、回答之前
    func get(_ path: String) throws -> Data? {
      guard path.hasPrefix("/api/progress/1") else { return nil }
      if down { throw URLError(.notConnectedToInternet) }
      if path.hasSuffix("history") { return try JSONEncoder().encode(history) }
      return try now.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8)
    }
    func put(_ body: Data) async throws {
      if down { throw URLError(.notConnectedToInternet) }
      let p = try JSONDecoder().decode(Position.self, from: body)
      if let now, now.at > p.at { throw HTTPFailure(code: 409) }
      now = p
      history.append(p)
      await slow?()
    }
  }
  let f = Fixture()
  let server = Server()
  let old = Position(ch: 0, off: 20, ctx: "並讀", frac: 0.38, all: 0.38, at: 200)

  func store() async -> LibraryStore {
    let s = f.store()
    s.fetch = { [server, demo = f.demo] path in
      if let data = try await server.get(path) { return data }
      return try await demo.get(path)
    }
    s.put = { [server] _, body in try await server.put(body) }
    s.undoTime = .seconds(60)
    s.env?.allowsWrites = true
    await s.refresh()
    return s
  }
  func item(_ s: LibraryStore) -> LibraryItem? { s.items.first { $0.id == "1" } }
  enum Start: CaseIterable { case never, sent, waiting }
  func begin(_ s: LibraryStore, _ start: Start) async {
    guard start != .never else { return }
    server.down = start == .waiting
    s.read("1", old)
    await s.flush()
  }

  @Test(arguments: Start.allCases, [true, false]) func everythingGoesBack(_ start: Start, _ finishes: Bool) async throws {
    let s = await store()
    await begin(s, start)
    let before = try #require(s.records["1"]), shown = item(s), there = server.history
    if finishes { s.markFinished("1", undoable: true) } else { s.restart("1", undoable: true) }
    #expect(item(s)?.progress == (finishes ? 1 : 0) && s.undoing?.finished == finishes)
    await s.flush()
    #expect(server.history == there)
    s.undoMark()
    #expect(s.undoing == nil && item(s) == shown)
    #expect(s.records["1"]?.local == before.local && s.records["1"]?.baseAt == before.baseAt)
    server.down = false
    s.update("1") { $0.sendRetry = nil }
    await s.flush()
    await s.refresh()
    #expect(server.history.allSatisfy { $0 == old } && server.history.count == (start == .never ? 0 : 1))
    #expect(item(s)?.progress == shown?.progress && s.status.pendingWrites == 0)
    // 重開也一樣
    #expect(item(await store())?.progress == shown?.progress)
  }
  // 時間過了才送，而且一定會送
  @Test func sentOnceTheOfferEnds() async throws {
    let s = await store()
    await begin(s, .sent)
    s.undoTime = .milliseconds(80)
    s.markFinished("1", undoable: true)
    for _ in 0..<400 where server.now?.all != 1 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(server.now?.all == 1 && s.undoing == nil)
    s.undoMark()
    #expect(item(s)?.progress == 1)
  }
  // 旁白開著就一直留著，關掉才照時間走
  @Test func staysForVoiceOver() async throws {
    let s = await store()
    var speaking = true
    s.keepsUndo = { speaking }
    s.undoTime = .milliseconds(20)
    s.markFinished("1", undoable: true)
    try await Task.sleep(for: .milliseconds(200))
    #expect(s.undoing != nil)
    speaking = false
    for _ in 0..<400 where s.undoing != nil { try await Task.sleep(for: .milliseconds(5)) }
    #expect(s.undoing == nil)
  }
  // 還沒過時間 App 就被關掉：照按的算，下次打開送出
  @Test func killedMeanwhileKeepsTheMark() async throws {
    let s = await store()
    await begin(s, .sent)
    s.markFinished("1", undoable: true)
    await s.flush()
    #expect(server.now == old)
    let next = await store()
    await next.flush()
    #expect(item(next)?.progress == 1 && server.now?.all == 1)
  }
  // 按的時候舊位置正在送：伺服器收到的是舊位置，復原後也還是它
  @Test func olderSendInFlight() async throws {
    let s = await store()
    s.read("1", old)
    server.slow = { [server] in
      server.slow = nil
      s.markFinished("1", undoable: true)
    }
    await s.flush()
    #expect(server.history == [old] && item(s)?.progress == 1)
    s.undoMark()
    await s.flush()
    #expect(server.history == [old] && s.status.pendingWrites == 0)
    #expect(item(s)?.progress == 0.38 && item(s)?.hasConflict == false)
  }
  // 之前送過、還沒確認的那幾筆，復原後也要記得是自己送的，不然會把自己當成別台來問
  @Test func remembersItsOwnEarlierSends() async throws {
    let s = await store()
    let first = Position(ch: 0, off: 3, frac: 0.1, all: 0.1, at: 150)
    server.now = first
    server.history = [first]
    s.read("1", old)
    s.update("1") { $0.baseAt = 0; $0.sent = [150] }
    server.slow = { [server] in
      server.slow = nil
      s.markFinished("1", undoable: true)
    }
    await s.flush()
    s.undoMark()
    await s.flush()
    #expect(item(s)?.hasConflict == false && item(s)?.progress == 0.38 && server.history == [first, old])
  }
  // 之後又讀了：復原會蓋掉新的位置，所以收起來
  @Test func readingOnEndsTheOffer() async throws {
    let s = await store()
    await begin(s, .sent)
    s.restart("1", undoable: true)
    s.read("1", Position(ch: 0, off: 5, frac: 0.1, all: 0.1, at: Int64(Date().timeIntervalSince1970 * 1000) + 5))
    #expect(s.undoing == nil)
    s.undoMark()
    await s.flush()
    #expect(item(s)?.progress == 0.1 && server.now?.off == 5)
  }
  // 接著按了另一篇：前一篇照送，只有後一篇能復原
  @Test func onlyTheLastCanBeUndone() async throws {
    let s = await store()
    s.read("2", Position(ch: 0, off: 9, frac: 0.6, all: 0.6, at: 220))
    s.markFinished("1", undoable: true)
    s.markFinished("2", undoable: true)
    #expect(s.undoing?.id == "2")
    await s.flush()
    #expect(server.now?.all == 1)
    s.undoMark()
    #expect(item(s)?.progress == 1 && s.items.first { $0.id == "2" }?.progress == 0.6)
    s.markFinished("1", undoable: true)
    s.movedByHand("2")
    #expect(s.undoing?.id == "1", "翻的是別篇，不收")
  }
  // 這幾秒裡別台讀到別處：復原後照樣問，不可以默默蓋掉別台
  @Test func anotherDeviceMeanwhile() async throws {
    let s = await store()
    await begin(s, .sent)
    s.markFinished("1", undoable: true)
    let other = Position(ch: 0, off: 90, frac: 0.7, all: 0.7, at: 300)
    server.now = other
    server.history.append(other)
    await s.checkRemote("1")
    s.undoMark()
    await s.flush()
    #expect(server.now == other && item(s)?.hasConflict == true && s.records["1"]?.local == old)
    // 這台本來沒讀過：不必問，直接照別台的
    let t = await store()
    t.update("1") { $0.local = nil; $0.baseAt = nil; $0.conflict = nil; $0.entry.progress = nil }
    t.markFinished("1", undoable: true)
    await t.checkRemote("1")
    t.undoMark()
    await t.flush()
    #expect(item(t)?.hasConflict == false && server.now == other)
  }
  // 這幾秒裡原始檔換了新編號
  @Test func renamedMeanwhile() async throws {
    let s = await store()
    await begin(s, .sent)
    s.markFinished("1", undoable: true)
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    #expect(s.undoing != nil && s.items.first { $0.id == "31" }?.progress == 1)
    s.undoMark()
    #expect(s.items.first { $0.id == "31" }?.progress == 0.38)
  }
  @Test func previewGoesBackToo() {
    let s = LibraryStore.preview([LibraryItem(id: "a", no: 1, kind: .md, title: "a", author: "", source: "s", category: nil, added: .now, firstSeen: .now)])
    s.markFinished("a", undoable: true)
    s.restart("a", undoable: true)
    #expect(s.items[0].progress == 0)
    s.undoMark()
    #expect(s.items[0].progress == nil)
  }
}

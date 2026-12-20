import Foundation
import Testing

@testable import TandemKit

// 審查用：復原會不會丟進度或送錯。假伺服器自己寫，不沿用對方的。
@MainActor @Suite struct UndoReviewTests {
  @MainActor final class Fake {
    var now = [String: Position](), history = [String: [Position]](), puts = [(String, Position)]()
    var down = false
    var onGet: ((String) async -> Void)?, onPut: (() async -> Void)?, onHistory: (() async -> Void)?
    func get(_ path: String) async throws -> Data? {
      guard path.hasPrefix("/api/progress/") else { return nil }
      if down { throw URLError(.notConnectedToInternet) }
      let parts = path.split(separator: "/"), id = String(parts[2])
      if parts.count > 3 {
        let found = history[id] ?? []
        let f = onHistory; onHistory = nil; await f?()
        return try JSONEncoder().encode(found)
      }
      let found = now[id]
      let f = onGet; onGet = nil; await f?(id)
      return try found.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8)
    }
    func put(_ path: String, _ body: Data) async throws {
      if down { throw URLError(.notConnectedToInternet) }
      let id = String(path.split(separator: "/")[2]), p = try JSONDecoder().decode(Position.self, from: body)
      if let old = now[id], old.at > p.at { throw HTTPFailure(code: 409) }
      take(id, p)
      puts.append((id, p))
      let f = onPut; onPut = nil; await f?()
    }
    func take(_ id: String, _ p: Position) { now[id] = p; history[id, default: []].append(p) }
  }
  let f = Fixture(), fake = Fake()
  func at(_ all: Double, _ t: Int64, off: Int = 20) -> Position { Position(ch: 0, off: off, ctx: "字", frac: all, all: all, at: t) }
  var old: Position { at(0.38, 200) }
  func store() async -> LibraryStore {
    let s = f.store()
    s.fetch = { [fake, demo = f.demo] path in
      if let d = try await fake.get(path) { return d }
      return try await demo.get(path)
    }
    s.put = { [fake] path, body in try await fake.put(path, body) }
    s.undoTime = .seconds(60)
    s.env?.allowsWrites = true
    await s.refresh()
    return s
  }
  func settle(_ s: LibraryStore) async {
    for _ in 0..<10 { await s.flush(); try? await Task.sleep(for: .milliseconds(5)) }
  }
  func shown(_ s: LibraryStore, _ id: String = "1") -> Double? { s.items.first { $0.id == id }?.progress }

  // ---- 六秒內連按 ----
  @Test func twoArticlesBothEndRight() async {
    let s = await store()
    s.read("1", old); s.read("2", at(0.5, 210)); await settle(s)
    s.markFinished("1", undoable: true)
    s.restart("2", undoable: true)
    s.undoMark()
    await settle(s)
    #expect(fake.now["1"]?.all == 1 && fake.now["2"]?.all == 0.5 && shown(s, "2") == 0.5 && s.status.pendingWrites == 0)
  }
  @Test func sameArticleFinishedTwice() async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    try? await Task.sleep(for: .milliseconds(5))
    s.markFinished("1", undoable: true)
    s.undoMark()
    await settle(s)
    #expect(shown(s) == 0.38, "復原後是 \(shown(s) ?? -1)")
    #expect(fake.now["1"]?.all == 0.38, "伺服器是 \(fake.now["1"]?.all ?? -1)")
  }
  @Test func sameArticleFinishedThenRestarted() async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    try? await Task.sleep(for: .milliseconds(5))
    s.restart("1", undoable: true)
    s.undoMark()
    await settle(s)
    #expect(shown(s) == 0.38 && fake.puts.count == 1 && fake.now["1"] == old)
  }

  // ---- 進背景、被關掉、離線 ----
  @Test func backgroundSendsOnce() async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    for _ in 0..<5 { s.endUndo() }  // 每個分頁都會叫一次
    await settle(s)
    #expect(fake.puts.filter { $0.1.all == 1 }.count == 1 && s.status.pendingWrites == 0)
  }
  @Test func killedAfterUndo() async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    s.undoMark()
    let n = await store(); await settle(n)
    #expect(shown(n) == 0.38 && fake.puts.count == 1 && fake.now["1"] == old)
  }
  @Test func offlineMarkExpiresThenReconnects() async {
    let s = await store()
    s.read("1", old); await settle(s)
    fake.down = true
    s.markFinished("1", undoable: true); s.endUndo(); await settle(s)
    #expect(fake.now["1"] == old && shown(s) == 1)
    fake.down = false
    s.update("1") { $0.sendRetry = nil }
    await settle(s)
    #expect(fake.now["1"]?.all == 1 && s.status.pendingWrites == 0)
  }
  @Test func offlineUndoKeepsUnsentPlace() async {
    let s = await store()
    fake.down = true
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true); await settle(s); s.undoMark(); await settle(s)
    let n = await store()
    fake.down = false
    n.update("1") { $0.sendRetry = nil }
    await settle(n)
    #expect(fake.puts.count == 1 && fake.now["1"] == old && shown(n) == 0.38)
  }

  // ---- 送到一半按下 ----
  enum Step: CaseIterable { case asking, putting, checking }
  @Test(arguments: Step.allCases, [true, false]) func markedWhileOldPlaceIsOnTheWay(_ step: Step, _ undoes: Bool) async {
    let s = await store()
    s.read("1", old)
    let hit = { s.markFinished("1", undoable: true); if undoes { s.undoMark() } }
    switch step {
    case .asking: fake.onGet = { _ in hit() }
    case .putting: fake.onPut = { hit() }
    case .checking: fake.onHistory = { hit() }
    }
    await settle(s)
    #expect(fake.puts.allSatisfy { $0.1 == old })
    if !undoes { s.undoMark() }
    await settle(s)
    #expect(fake.puts.count == 1 && fake.now["1"] == old && shown(s) == 0.38)
    #expect(s.items.first { $0.id == "1" }?.hasConflict == false && s.status.pendingWrites == 0)
  }

  // ---- 別台同時讀 ----
  // 別台的新位置經由書目更新、開啟檢查、送出時發現三條路進來；復原或不復原
  enum Way: CaseIterable { case checked, catalog, none }
  @Test(arguments: Way.allCases, [true, false]) func otherDeviceNeverOverwritten(_ way: Way, _ undoes: Bool) async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    let other = at(0.7, Int64(Date().timeIntervalSince1970 * 1000) + 2000, off: 90)
    fake.take("1", other)
    if way == .checked { await s.checkRemote("1") }
    if way == .catalog { s.update("1") { $0.entry.progress = other } }
    if undoes { s.undoMark() } else { s.endUndo() }
    await settle(s)
    #expect(fake.now["1"] == other, "別台的被蓋掉")
    let asks = s.items.first { $0.id == "1" }?.hasConflict == true
    if undoes { #expect(asks || shown(s) == 0.7 || way == .none && shown(s) == 0.38) } else { #expect(asks) }
  }
  // 還沒送的舊位置＋別台較新：復原後要問，不可以蓋
  @Test func unsentOldPlaceMeetsOtherDevice() async {
    let s = await store()
    fake.down = true
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    let other = at(0.7, 300, off: 90)
    fake.take("1", other); fake.down = false
    s.update("1") { $0.sendRetry = nil }
    s.undoMark()
    s.update("1") { $0.sendRetry = nil }
    await settle(s)
    #expect(fake.now["1"] == other && s.items.first { $0.id == "1" }?.hasConflict == true && s.records["1"]?.local == old)
  }
  // 本來就在等人選哪一邊
  @Test func askedAlready() async {
    let s = await store()
    s.read("1", old); await settle(s)
    let other = at(0.7, 300, off: 90)
    fake.take("1", other); await s.checkRemote("1")
    s.markFinished("1", undoable: true)
    s.undoMark(); await settle(s)
    #expect(s.records["1"]?.conflict == other && s.records["1"]?.local == old && fake.now["1"] == other)
  }

  // ---- 換編號 ----
  @Test(arguments: [true, false]) func renamedThenSent(_ undoes: Bool) async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh(); await settle(s)
    #expect(fake.puts.count == 1)
    if undoes { s.undoMark() } else { s.endUndo() }
    await settle(s)
    #expect(shown(s, "31") == (undoes ? 0.38 : 1))
    if undoes { #expect(fake.puts.allSatisfy { $0.1 == old }) } else { #expect(fake.now["31"]?.all == 1 && fake.now["1"] == old) }
  }
  // 換編號正在寫進手機時按復原
  @Test func undoneWhileRenaming() async {
    let s = await store()
    s.read("1", old); await settle(s)
    s.markFinished("1", undoable: true)
    await f.demo.set(Array(2...31), moved: ["1"])
    s.beforePublish = { s.undoMark() }
    await s.refresh(); await settle(s)
    s.beforePublish = nil
    #expect(shown(s, "31") == 0.38 && fake.puts.allSatisfy { $0.1 == old })
    let n = await store()
    #expect(shown(n, "31") == 0.38)
  }
}

// 正在播的那篇
@MainActor @Suite struct UndoPlayingTests {
  let server = Server(), f = Fixture(), fake = FakePlayer()
  func wait(_ what: String, _ test: () -> Bool) async {
    for _ in 0..<400 { if test() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    Issue.record("等不到：\(what)")
  }
  func playing() async -> LibraryStore {
    await server.set(ids: ["a", "b"]); await server.set(books: ["a": 3]); await server.set(voiced: ["a"])
    let s = f.store(player: fake)
    s.undoTime = .seconds(60)
    s.fetch = { [server] in try await server.get($0) }
    await s.refresh(); await s.settle()
    s.playback.play("a")
    await wait("開播") { s.playback.phase == .playing }
    s.playback.seek(30)
    await wait("跳好") { s.playback.phase == .playing && fake.position == 30 }
    return s
  }
  @Test func finishWhilePlaying() async {
    let s = await playing()
    fake.run(5)
    s.markFinished("a", undoable: true)
    #expect(s.undoing != nil)
    s.undoMark()
    await wait("跳回") { fake.position == 35 }
    #expect(s.playback.elapsed == 35 && s.records["a"]?.local?.sec == 35 && !s.playback.isPlaying)
  }
  @Test func finishWhilePlayingThenUnplug() async {
    let s = await playing()
    s.markFinished("a", undoable: true)
    await wait("跳到頭") { fake.position == 0 }
    s.playback.outputGone()
    #expect(s.undoing != nil && s.records["a"]?.local?.all == 1)
  }
  // 按錯「從頭開始」，聲音從頭唸起來，人第一個反應是按暫停，再按復原
  @Test func restartWhilePlayingThenPause() async {
    let s = await playing()
    s.restart("a", undoable: true)
    await wait("從頭播") { s.playback.phase == .playing && fake.position == 0 }
    fake.run(2)
    s.playback.toggle()
    #expect(s.undoing != nil, "復原不見了")
    s.undoMark()
    #expect(s.records["a"]?.local?.sec == 30, "位置變成 \(s.records["a"]?.local?.sec ?? -1) 秒")
  }
  @Test func restartWhilePlayingUndoAtOnce() async {
    let s = await playing()
    s.restart("a", undoable: true)
    await wait("從頭播") { s.playback.phase == .playing && fake.position == 0 }
    fake.run(2)
    s.undoMark()
    await wait("跳回") { fake.position == 30 }
    #expect(s.records["a"]?.local?.sec == 30 && s.playback.isPlaying)
  }
  // 復原期間送出去的位置
  func sends(_ s: LibraryStore) -> () -> [Double] {
    var sent = [Double]()
    s.env?.allowsWrites = true
    s.put = { _, body in sent.append(try JSONDecoder().decode(Position.self, from: body).sec ?? -1) }
    return { sent }
  }
  func restarted() async -> LibraryStore {
    let s = await playing()
    s.restart("a", undoable: true)
    await wait("從頭播") { s.playback.phase == .playing && fake.position == 0 }
    return s
  }
  // 一直播：每十秒記一次、電話打進來、播完，都不算人又讀到別處，也都先不送
  @Test func soundKeepsPlayingWithoutEndingTheOffer() async {
    let s = await restarted(), sent = sends(s)
    let offer = s.undoing
    s.playback.interruptionBegan()
    fake.run(2)
    s.playback.interruptionEnded(shouldResume: true)
    await wait("接著播") { s.playback.phase == .playing }
    fake.run(12)
    s.playback.interruptionBegan()
    #expect(s.records["a"]?.local?.sec == 12)
    await s.flush()
    #expect(offer != nil && s.undoing == offer && sent().isEmpty)
    fake.heard(.ended)
    await s.flush()
    #expect(s.undoing == offer && sent().isEmpty)
    s.undoMark()
    await s.flush()
    #expect(s.records["a"]?.local?.sec == 30 && sent().allSatisfy { $0 == 30 })
  }
  // 沒按復原：時間到了，送的是聲音現在的位置
  @Test func expiresWithTheSoundsPlace() async {
    let s = await restarted(), sent = sends(s)
    fake.run(2)
    s.playback.toggle()
    #expect(s.undoing != nil && sent().isEmpty)
    s.endUndo()
    await wait("送出") { sent().last == 2 }
    #expect(s.records["a"]?.local?.sec == 2)
  }
  // 換去聽別的、或整個停掉，也不算
  @Test func stoppingTheSoundKeepsTheOffer() async {
    let s = await restarted()
    fake.run(2)
    s.playback.stop()
    #expect(s.undoing != nil && s.records["a"]?.local?.sec == 2)
    s.undoMark()
    #expect(s.records["a"]?.local?.sec == 30)
  }
  // 人自己動的：拖進度、跳章、從這段唸、翻頁（播放中與暫停時），都要收掉
  enum Hand: CaseIterable { case seek, skip, chapter, here, pageWhilePlaying, pageWhilePaused }
  @Test(arguments: Hand.allCases) func movingByHandEndsTheOffer(_ hand: Hand) async throws {
    let s = await playing()
    let session = try await s.openReader("a")
    let receive = try #require((session.webView.navigationDelegate as? LocalReader)?.received)
    s.restart("a", undoable: true)
    await wait("從頭播") { s.playback.phase == .playing && fake.position == 0 }
    fake.run(2)
    if hand == .pageWhilePaused { s.playback.toggle() }
    // 聲音帶著畫面走，不是人翻的
    receive(["user": false, "position": ["ch": 0, "off": 5, "all": 0.1, "at": 5] as [String: Any]])
    #expect(s.undoing != nil)
    switch hand {
    case .seek: s.playback.seek(20)
    case .skip: s.playback.skip(15)
    case .chapter: s.playback.step(chapter: 1)
    case .here: s.playback.play("a", at: 12)
    case .pageWhilePlaying, .pageWhilePaused:
      receive(["user": true, "position": ["ch": 0, "off": 70, "all": 0.7, "sec": 14, "at": 1234] as [String: Any]])
    }
    await wait("收掉") { s.undoing == nil }
    let now = s.records["a"]?.local
    s.undoMark()
    #expect(s.records["a"]?.local == now)
  }
  // 按錯從頭開始、聽了幾秒又按標成讀完：一次復原就回到最早的 30 秒
  @Test func secondPressAfterSomeSound() async {
    let s = await restarted()
    fake.run(2)
    s.markFinished("a", undoable: true)
    #expect(s.undoing?.finished == true)
    s.undoMark()
    #expect(s.records["a"]?.local?.sec == 30)
  }
  // 人自己動過以後再按，就從動過的地方算
  @Test func pressAfterMovingStartsOver() async {
    let s = await restarted()
    s.playback.seek(20)
    await wait("收掉") { s.undoing == nil }
    s.markFinished("a", undoable: true)
    s.undoMark()
    #expect(s.records["a"]?.local?.sec == 20)
  }
}

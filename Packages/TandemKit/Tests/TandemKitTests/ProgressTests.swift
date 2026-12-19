import Foundation
import Testing

@testable import TandemKit

@MainActor struct ProgressTests {
  let f = Fixture()
  func prepare(_ allow: Bool = true) async -> LibraryStore {
    let s = f.store()
    await s.refresh()
    s.env?.allowsWrites = allow
    s.fetch = { _ in Data("{}".utf8) }
    s.update("1") {
      $0.baseAt = 100
      $0.local = Position(ch: 0, off: 20, all: 0.2, at: 200)
    }
    return s
  }
  @Test func offlineProgressSurvivesKillAndSendsOnce() async {
    _ = await prepare()
    let s = f.store()
    await s.refresh()
    s.env?.allowsWrites = true
    s.fetch = { Data(($0.hasSuffix("history") ? "[]" : "{}").utf8) }
    var puts = 0
    s.put = { _, _ in puts += 1 }
    await s.flush()
    await s.flush()
    #expect(puts == 1 && s.status.pendingWrites == 0)
  }
  @Test func newerRemoteBecomesConflictNotOverwrite() async {
    let s = await prepare()
    s.fetch = { _ in Data(#"{"ch":0,"off":15,"at":150}"#.utf8) }
    s.put = { _, _ in Issue.record("不應寫入") }
    await s.flush()
    #expect(s.items.first?.hasConflict == true)
  }
  @Test func raceBetweenGetAndPutIsDetected() async {
    let s = await prepare()
    s.fetch = { Data(($0.hasSuffix("history") ? #"[{"ch":0,"off":15,"at":150}]"# : "{}").utf8) }
    s.put = { _, _ in }
    await s.flush()
    #expect(s.records["1"]?.conflict?.at == 150)
    #expect(s.items.first?.hasConflict == true)
  }
  @Test func choosingHereSendsFreshTimestamp() async {
    let s = await prepare()
    s.update("1") { $0.conflict = Position(ch: 0, off: 1, at: 300) }
    s.choose("1", .here)
    #expect((s.records["1"]?.local?.at ?? 0) > 300)
    #expect(s.records["1"]?.conflict == nil)
  }
  @Test(arguments: [401, 403]) func unauthorizedHoldsQueue(_ code: Int) async {
    let s = await prepare()
    s.put = { _, _ in throw HTTPFailure(code: code) }
    await s.flush()
    #expect(s.status.link == .unauthorized && s.status.pendingWrites == 1)
  }
  @Test(arguments: [400, 404]) func badRequestGoesToDeadList(_ code: Int) async {
    let s = await prepare()
    s.put = { _, _ in throw HTTPFailure(code: code) }
    await s.flush()
    #expect(s.status.deadWrites == 1 && s.status.pendingWrites == 0)
  }
  @Test func allowsWritesFalseNeverSends() async {
    let s = await prepare(false)
    s.put = { _, _ in Issue.record("唯讀禁止寫入") }
    await s.flush()
    #expect(s.status.pendingWrites == 1)
  }
}

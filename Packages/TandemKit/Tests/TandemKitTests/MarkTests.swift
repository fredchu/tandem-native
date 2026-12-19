import Foundation
import Testing
@testable import TandemKit

@MainActor struct MarkTests {
  let f = Fixture()
  let selection = ReaderSelection(ch: 0, start: 2, end: 4, quote: "並讀")
  @Test func offlineEditsSurviveRestart() async throws {
    let s = f.store()
    await s.refresh()
    let m = try s.addMark("1", selection: selection)
    try s.editMark(m, note: "記下來")
    let restored = f.store()
    await restored.refresh()
    #expect(restored.marks(for: "1").first?.note == "記下來")
    try restored.deleteMark(m)
    #expect(restored.marks(for: "1").isEmpty)
    #expect(restored.status.pendingWrites == 3)
  }
}
extension MarkTests {
  @Test(arguments: [400, 401, 403, 404, 503])
  func queueStopsOrIsolates(_ code: Int) async throws {
    let s = f.store()
    await s.refresh()
    let m = try s.addMark("1", selection: selection)
    try s.editMark(m, note: "新")
    s.env?.allowsWrites = true
    var sent = [String]()
    s.sendMark = { op in
      sent.append(op.mark.id)
      if sent.count == 1 { throw HTTPFailure(code: code) }
    }
    await s.flush()
    let dead = [400,404].contains(code)
    #expect(sent == (dead ? [m.id,m.id] : [m.id]))
    #expect(s.status.deadWrites == (dead ? 1 : 0))
    #expect(s.status.pendingWrites == (dead ? 0 : 2))
    #expect((s.status.link == .unauthorized) == [401,403].contains(code))
    let next = f.store()
    await next.refresh()
    #expect(next.status.deadWrites == s.status.deadWrites)
    #expect(next.marks(for: "1").first?.note == "新")
  }

  @Test func demoReplay() async throws {
    guard ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] == "18774" else { return }
    let s = f.store()
    await s.refresh()
    let env = TandemEnvironment(baseURL: URL(string: "http://127.0.0.1:18774")!, root: f.root, allowsWrites: true)
    let catalog = try JSONDecoder().decode(Catalog.self, from: await Transport.send(env, "/api/library"))
    let id = try #require(catalog.items.first { $0.kind == .md }?.id)
    s.env = env
    let m = ReaderMark(id: UUID().uuidString, item: id, ch: 0, start: 2, end: 4, quote: "並讀", note: nil, color: "line", updated: 1)
    let op = MarkWrite(mark: m)
    try await op.send(env)
    try await op.send(env)
    var edit = m
    edit.note = "第二版"
    try await MarkWrite(mark: edit).send(env)
    func remote() async throws -> [ReaderMark] {
      try JSONDecoder().decode([ReaderMark].self, from: await Transport.send(env, "/api/marks/" + id + "?s2t=0")).filter { $0.id == m.id }
    }
    let result = try await remote()
    #expect(result.map(\.note) == ["第二版"])
    try await MarkWrite(mark: m, delete: true).send(env)
    #expect(try await remote().isEmpty)
  }
}
extension MarkTests {
  @Test func successorKeepsPendingMarks() async throws {
    let s = f.store()
    await s.refresh()
    for _ in 0..<20 { try s.addMark("1", selection: selection) }
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    let next = f.store()
    await next.refresh()
    let marks = next.marks(for: "31")
    #expect(marks.count == 20)
    var ids = Set<String>()
    next.sendMark = { op in
      #expect(op.mark.item == "31")
      ids.insert(op.mark.id)
    }
    next.env?.allowsWrites = true
    await next.flush()
    #expect(ids.count == 20 && next.status.pendingWrites == 0)
  }
}

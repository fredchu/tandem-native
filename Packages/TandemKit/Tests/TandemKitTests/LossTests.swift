#if os(macOS)
import Foundation
import Testing

@testable import TandemKit

// 不掉資料：真的開一個程式，離線做事，當場強制關掉，再連線。每一筆都要跟伺服器對得上，不可以重複。
// 帳本由做事的那一方另外記，不從 App 的資料庫拿，才對得出漏掉的。
struct Ledger: Codable {
  struct Line: Codable { var item: String, start: Int, note: String? }
  var marks = [String: Line]()
  var erased = [String]()
  var places = [String: Position]()
}

// 跟 MarkHardTests 用同一批文章，放在同一組裡排隊跑，才不會互相刪掉畫線。
extension MarkHardTests {
  static func store(_ root: String, _ port: String) -> LibraryStore {
    LibraryStore(environment: .init(
      baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: URL(fileURLWithPath: root), allowsWrites: true))
  }
  static func book(_ root: String) -> URL { URL(fileURLWithPath: root + ".ledger") }
  static func cut(_ s: LibraryStore) {
    let gone: @MainActor (String) async throws -> Data = { _ in throw URLError(.notConnectedToInternet) }
    s.fetch = gone
    s.put = { _, _ in throw URLError(.notConnectedToInternet) }
    s.sendMark = { _ in throw URLError(.notConnectedToInternet) }
  }

  @Test func nothingIsLostWhenKilled() async throws {
    guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] else { return }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
    let first = Self.store(root, port)
    await first.refresh()
    await first.settle()

    // 離線：二十次畫線與進度，其中有加備註、有擦掉。做完馬上強制關閉，沒有收尾。
    await #expect(processExitsWith: .signal(SIGKILL)) { [root = root as String, port = port as String] in
      try await MainActor.run { MarkHardTests.store(root, port) }.drawThenDie(MarkHardTests.book(root))
    }
    let ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: Self.book(root)))
    #expect(ledger.marks.count == 16 && ledger.erased.count == 4 && ledger.places.count == 20)

    // 連線：伺服器收到第 n 筆、手機還來不及記下的那一刻就關掉。
    for (n, marks) in [(1, false), (6, false), (1, false), (3, false), (1, true), (4, true), (1, true), (9, true)] {
      // 剛好關在那一刻才算；一路送完沒關到，子程式會正常結束，這裡就會紅。
      await #expect(processExitsWith: .signal(SIGKILL)) {
        [root = root as String, port = port as String, n = n as Int, marks = marks as Bool] in
        await MainActor.run { MarkHardTests.store(root, port) }.sendThenDie(n, marks)
      }
    }

    let s = Self.store(root, port)
    for _ in 0..<40 where s.status.pendingWrites > 0 || !s.isLoaded { await s.refresh() }
    #expect(s.status.pendingWrites == 0 && s.status.deadWrites == 0)
    #expect(!s.items.contains { $0.hasConflict })
    let env = try #require(s.env)
    var found = [String: Int]()
    for (id, place) in ledger.places {
      let there = try JSONDecoder().decode([ReaderMark].self, from: await Transport.send(env, "/api/marks/\(id)?s2t=0"))
      for m in there {
        found[m.id, default: 0] += 1
        guard let mine = ledger.marks[m.id] else { continue }
        #expect(m.item == mine.item && m.start == mine.start && m.note == mine.note)
      }
      let history = try JSONDecoder().decode([Position].self, from: await Transport.send(env, "/api/progress/\(id)/history"))
      #expect(history.first?.at == place.at && history.first?.off == place.off)
      #expect(history.filter { $0.at == place.at }.count == 1, "同一筆進度送了兩次")
    }
    #expect(ledger.marks.keys.allSatisfy { found[$0] == 1 })
    #expect(ledger.erased.allSatisfy { found[$0] == nil })
    for (id, _) in ledger.marks {
      _ = try await Transport.send(env, "/api/marks/" + id, Data(), method: "DELETE")
    }
  }
}

extension LibraryStore {
  fileprivate func drawThenDie(_ book: URL) async throws {
    MarkHardTests.cut(self)
    await refresh()
    let ids = items.filter { $0.kind == .md }.prefix(20).map(\.id)
    var ledger = Ledger()
    for (i, id) in ids.enumerated() {
      let m = try addMark(id, selection: .init(ch: 0, start: i, end: i + 4, quote: "第\(i)條線"), note: i % 5 == 0 ? "備註\(i)" : nil)
      ledger.marks[m.id] = .init(item: id, start: i, note: m.note)
      if i % 5 == 1 {
        try editMark(m, note: "後來寫的\(i)")
        ledger.marks[m.id]?.note = "後來寫的\(i)"
      }
      if i % 5 == 2 {
        try deleteMark(m)
        ledger.marks[m.id] = nil
        ledger.erased.append(m.id)
      }
      // 同一篇讀了三次，只有最後的位置要送到。
      for step in 1...3 {
        let p = Position(ch: 0, off: 100 * step + i, frac: 0.2, all: 0.2, at: Int64(Date().timeIntervalSince1970 * 1000) + Int64(step))
        read(id, p)
        ledger.places[id] = p
      }
    }
    try JSONEncoder().encode(ledger).write(to: book, options: .atomic)
    kill(getpid(), SIGKILL)
  }
  fileprivate func sendThenDie(_ n: Int, _ marks: Bool) async {
    guard let env else { return }
    var count = 0
    func done() {
      count += 1
      if count == n { kill(getpid(), SIGKILL) }
    }
    let real = put
    if marks {
      sendMark = { try await $0.send(env); done() }
    } else {
      put = { try await real($0, $1); done() }
    }
    for _ in 0..<20 { await refresh() }
  }
}
#endif

import Foundation
import Testing

@testable import TandemKit

// 畫線的難處：離線很久才連線、回覆掉了、兩台同時改、換版。
@MainActor @Suite(.serialized) struct MarkHardTests {
  let f = Fixture()
  func pick(_ start: Int = 2, _ quote: String = "並讀") -> ReaderSelection {
    .init(ch: 0, start: start, end: start + quote.count, quote: quote)
  }

  // ---------- 離線 ----------
  // 離線時試再多次都不算伺服器的錯，連上就要馬上送，不可以等上幾小時。
  @Test func longOfflineDoesNotDelaySending() async throws {
    let s = f.store()
    await s.refresh()
    s.env?.allowsWrites = true
    s.fetch = { _ in throw URLError(.notConnectedToInternet) }
    s.sendMark = { _ in throw URLError(.notConnectedToInternet) }
    try s.addMark("1", selection: pick())
    try s.setS2T(true, for: "1")
    for _ in 0..<6 { await s.flush() }
    #expect(s.status.pendingWrites == 2)
    var sent = 0
    s.sendMark = { _ in sent += 1 }
    s.fetch = { [demo = f.demo] in $0.contains("settings") ? Data("{}".utf8) : try await demo.get($0) }
    s.put = { _, _ in }
    await s.refresh()
    #expect(sent == 1 && s.status.pendingWrites == 0)
  }

  // ---------- 換版 ----------
  // 伺服器只在畫線掛著舊編號時才重新對位置。先改成新編號再送，位置就永遠錯了。
  @Test func movedMarkIsSentWithItsOwnVersion() async throws {
    let s = f.store()
    await s.refresh()
    let m = try s.addMark("1", selection: pick())
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    #expect(s.marks(for: "31").map(\.id) == [m.id])
    try s.editMark(try #require(s.marks(for: "31").first), note: "換版後才寫")
    let next = f.store()
    await next.refresh()
    var items = [String]()
    next.sendMark = { items.append($0.sending.item) }
    next.env?.allowsWrites = true
    await next.flush()
    #expect(items == ["1", "1"])
  }

  // ---------- 連本機示範站 ----------
  func env(_ root: URL) -> TandemEnvironment? {
    ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].map {
      .init(baseURL: URL(string: "http://127.0.0.1:\($0)")!, root: root, allowsWrites: true)
    }
  }
  func device() async throws -> LibraryStore? {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    guard let env = env(root) else { return nil }
    let s = LibraryStore(environment: env)
    await s.refresh()
    return s
  }
  func remote(_ s: LibraryStore, _ id: String) async throws -> [ReaderMark] {
    try JSONDecoder().decode([ReaderMark].self, from: await Transport.send(try #require(s.env), "/api/marks/\(id)?s2t=0"))
  }
  func text(_ m: ReaderMark) -> String { "\(m.start)-\(m.end) \(m.note ?? "無")" }

  // 離線畫二十條，有改有擦，重開再連線。每一筆的第一次回覆都掉了，也不可以重複。
  @Test func offlineBatchAfterRestartMatchesServer() async throws {
    guard let first = try await device() else { return }
    let id = try #require(first.items.first { $0.kind == .md }?.id)
    let before = Set(try await remote(first, id).map(\.id))
    first.sendMark = { _ in throw URLError(.notConnectedToInternet) }
    var all = [ReaderMark]()
    for i in 0..<20 { all.append(try first.addMark(id, selection: pick(i * 3))) }
    for m in all[0..<5] { try first.editMark(m, note: "第 \(m.start) 字") }
    for m in all[15...] { try first.deleteMark(m) }
    let local = first.marks(for: id).filter { !before.contains($0.id) }
    #expect(local.count == 15)
    let s = LibraryStore(environment: try #require(first.env))  // 沒有收尾，直接重開
    var seen = Set<String>()
    let real = try #require(s.env)
    s.sendMark = { op in
      try await op.send(real)
      if seen.insert(op.mark.id + "\(op.delete)\(op.mark.note ?? "")").inserted { throw URLError(.networkConnectionLost) }
    }
    for _ in 0..<40 {
      await s.refresh()
      if s.status.pendingWrites == 0 { break }
    }
    #expect(s.status.pendingWrites == 0 && s.status.deadWrites == 0)
    let there = try await remote(s, id).filter { !before.contains($0.id) }
    #expect(there.map(\.id).sorted() == local.map(\.id).sorted())
    #expect(Set(there.map(text)) == Set(local.map(text)))
    for m in there { try s.deleteMark(m) }
    await s.flush()
  }

  // 兩台同時改：不重複、不閃退，最後兩台都跟伺服器一樣。
  @Test func twoDevicesEndUpTheSame() async throws {
    guard let a = try await device(), let b = try await device() else { return }
    let id = try #require(a.items.last { $0.kind == .md }?.id)
    let both = try a.addMark(id, selection: pick(0)), gone = try a.addMark(id, selection: pick(10))
    await settle(a)
    await b.refreshMarks(id, false)
    #expect(Set(b.marks(for: id).map(\.id)).isSuperset(of: [both.id, gone.id]))
    // a 沒網路：改備註、擦掉一條、新畫一條。b 同時也改、也畫。
    let line = try #require(a.env)
    a.sendMark = { _ in throw URLError(.notConnectedToInternet) }
    try a.editMark(both, note: "甲")
    try a.deleteMark(gone)
    let mine = try a.addMark(id, selection: pick(20))
    try b.editMark(both, note: "乙")
    try b.editMark(gone, note: "乙也改了這條")
    let yours = try b.addMark(id, selection: pick(20))
    await settle(b)
    a.sendMark = { try await $0.send(line) }
    await settle(a)
    for s in [a, b] { await s.refreshMarks(id, false) }
    let server = try await remote(a, id)
    for s in [a, b] { #expect(Set(s.marks(for: id).map(text)) == Set(server.map(text))) }
    let ids = server.map(\.id)
    #expect(Set(ids).count == ids.count && ids.contains(mine.id) && ids.contains(yours.id) && !ids.contains(gone.id))
    for m in server where [both.id, mine.id, yours.id].contains(m.id) { try a.deleteMark(m) }
    await settle(a)
  }
  func settle(_ s: LibraryStore) async {
    await s.flush()
    while s.flushing { try? await Task.sleep(for: .milliseconds(5)) }
    #expect(s.status.pendingWrites == 0)
  }

  // 文章改過內容、編號換了。離線時畫的線、正開著的舊版都要對。
  // 會改示範站的書庫，同時跑的離線測試會受影響，所以要單獨跑：TANDEM_CHANGES_DEMO=1。
  @Test func replacedArticleKeepsTheSameWords() async throws {
    guard ProcessInfo.processInfo.environment["TANDEM_CHANGES_DEMO"] == "1", let s = try await device(), let env = s.env, let port = env.baseURL.port else { return }
    let books = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("../../../../build/demo-\(port)/.data/books").standardizedFileURL
    try #require(FileManager.default.fileExists(atPath: books.path),
      "找不到示範書庫 \(books.path)。這個測試要改文章，示範站必須從同一個工作樹用 Tools/demo/run.sh 開。")
    let name = "換版測試\(UUID().uuidString.prefix(6))"
    let file = books.appendingPathComponent(name + ".md")
    let body = "河邊的燈一盞一盞亮起來。\n\n老船夫把繩子繫在第三根木樁上。\n\n夜裡的風帶著青草的味道。\n"
    func rescan() async throws {
      var r = URLRequest(url: env.baseURL.appendingPathComponent("api/rescan"))
      r.httpMethod = "POST"
      _ = try await URLSession.shared.data(for: r)
      for _ in 0..<100 {
        try await Task.sleep(for: .milliseconds(200))
        let status = try await Transport.send(env, "/api/status")
        if String(decoding: status, as: UTF8.self).contains("\"running\":false") { return }
      }
    }
    defer { try? FileManager.default.removeItem(at: file) }
    try "# \(name)\n\n\(body)".write(to: file, atomically: true, encoding: .utf8)
    try await rescan()
    await s.refresh()
    await s.settle()
    let old = try #require(s.items.first { $0.title == name }?.id)
    // 引擎算的是去掉空白標點後的字。找出「老船夫把繩子繫在」的位置。
    let words = (name + body).filter { $0.isLetter || $0.isNumber }
    let quote = "老船夫把繩子繫在"
    let start = words.distance(from: words.startIndex, to: try #require(words.range(of: quote)).lowerBound)
    let session = try await s.openReader(old)
    s.sendMark = { _ in throw URLError(.notConnectedToInternet) }
    let m = try s.addMark(old, selection: pick(start, quote), note: "繩子")
    try "# \(name)\n\n前面多了一整段新的文字，位置全部往後移。\n\n\(body)".write(to: file, atomically: true, encoding: .utf8)
    try await rescan()
    await s.refresh()
    let new = s.currentID(for: old)
    #expect(new != old)
    // 正開著的是舊版內文，線不可以消失，還要能繼續畫、改、擦。
    #expect(s.marks(for: old).map(\.id) == [m.id])
    let second = try s.addMark(old, selection: pick(start, quote))
    #expect(Set(s.marks(for: old).map(\.id)) == [m.id, second.id])
    try s.editMark(try #require(s.marks(for: old).first { $0.id == m.id }), note: "改過")
    try s.deleteMark(second)
    #expect(s.marks(for: old).map(\.note) == ["改過"])
    s.sendMark = nil
    await s.refresh()
    await settle(s)
    await session.close()
    let there = try await remote(s, new)
    print("換版前 \(start)，伺服器換版後 \(there.map(\.start))，手機 \(s.marks(for: new).map(\.start))")
    #expect(there.count == 1 && there.first?.unresolved == false && there.first?.note == "改過")
    #expect((there.first?.start ?? 0) > start)
    #expect(s.marks(for: new).map(text) == there.map(text))
    let again = LibraryStore(environment: env)
    try await again.open()
    #expect(again.marks(for: new).map(text) == there.map(text))
    for m in there { try s.deleteMark(m) }
    await settle(s)
    // 刪掉測試文章並重掃，不然書櫃上會留一篇打不開的。
    try FileManager.default.removeItem(at: file)
    try await rescan()
  }
}

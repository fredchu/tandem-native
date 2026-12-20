import Foundation
import Testing
import WebKit
@testable import TandemKit

@MainActor struct BeforeWriteTests {
  let f = Fixture()

  @Test func trialBaseMustNotAuthorizeOverwrite() async throws {
    let old = f.store()
    await old.refresh()
    old.update("1") {
      $0.baseAt = 830
      $0.local = Position(ch: 0, off: 10, at: 831)
    }
    let s = f.store()
    try await s.open()
    s.env?.allowsWrites = true
    s.fetch = { Data(($0.hasSuffix("history") ? "[]" : #"{"ch":0,"off":83,"at":830}"#).utf8) }
    s.put = { _, _ in Issue.record("試用版的舊基準不可授權覆寫") }
    await s.flush()
    #expect(s.records["1"]?.conflict?.off == 83)
    #expect(s.records["1"]?.local?.off == 10)
    s.choose("1", .here)
    let again = f.store()
    try await again.open()
    #expect(again.records["1"]?.conflict == nil)
    #expect((again.records["1"]?.baseAt ?? 0) >= 830)
  }

  @Test func trustedBaseSurvivesReopening() async throws {
    let s = f.store()
    await s.refresh()
    s.update("1") { $0.entry.progress = Position(ch: 0, off: 12, at: 300) }
    s.read("1", Position(ch: 0, off: 80, at: 500))
    let again = f.store()
    try await again.open()
    #expect(again.records["1"]?.baseAt == 300)
    #expect(again.records["1"]?.conflict == nil)
  }

  @Test func movedQuoteWaitsForMatchingText() async throws {
    let s = f.store()
    await s.refresh()
    let m = try s.addMark("1", selection: .init(ch: 0, start: 1, end: 3, quote: "內文"), note: "留下")
    s.update("1") { $0.successor = "2" }
    try s.moveMarks()
    let again = f.store()
    try await again.open()
    let moved = try #require(again.marks(for: "2").first)
    #expect(moved.unresolved)
    #expect(moved.note == "留下")
    // 只驗本機畫線與定位回報，避免開書時觸發網路更新。
    let item = try #require(again.records["2"]?.item)
    let session = ReaderSession(item: item, chapters: [], webView: WKWebView())
    session.store = again
    again.readers["2"] = WeakReader(session: session)
    session.receiveMark(["alignedChapter": 0, "starts": [m.id: 9]])
    let matched = try #require(again.marks(for: "2").first)
    #expect(!matched.unresolved && matched.start == 9 && matched.end == 11)
    try again.editMark(matched, note: "改過")
    await session.close()
    #expect(again.annotations.queue.pending.last?.sending.item == m.item)
    #expect(again.annotations.queue.pending.last?.sending.start == m.start)
  }
}

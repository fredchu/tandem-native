import Foundation
import Testing
@testable import TandemKit

@MainActor struct ReadingSettingsTests {
  let f = Fixture()

  // 舊版存的排版設定沒有「頁面」那幾項，解不開的話使用者全部設定都會不見
  @Test func oldTypographyStillOpens() throws {
    let old = Data(#"{"font":"kai","align":"start","layout":"pages","vertical":"off","bilingual":"zh"}"#.utf8)
    var now = try JSONDecoder().decode(ReaderTypography.self, from: old)
    #expect(now.font == "kai" && now.align == "start" && now.layout == "pages" && now.vertical == "off" && now.bilingual == "zh")
    #expect(now.pad == 22 && now.measure == "normal" && now.spacing == nil && now.indent == "book" && !now.bookStyle && now.pageAnim)
    now.pad = 40; now.measure = "wide"; now.spacing = 0; now.indent = "on"; now.bookStyle = true; now.pageAnim = false
    #expect(try JSONDecoder().decode(ReaderTypography.self, from: JSONEncoder().encode(now)) == now)
  }

  @Test func survivesRestartAndPreservesOtherKeys() async throws {
    let first = f.store()
    await first.refresh()
    try first.setS2T(true, for: "1")
    let s = f.store()
    await s.refresh()
    #expect(s.s2t(for: "1"))
    #expect(!s.s2t(for: "2"))
    s.env?.allowsWrites = true
    s.fetch = { path in
      #expect(path == "/api/settings/1")
      return Data(#"{"s2t":false,"opaque":[42]}"#.utf8)
    }
    var wrote = false
    s.put = { path, data in
      #expect(path == "/api/settings/1")
      let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
      #expect(obj?["s2t"] as? Bool == true)
      #expect(obj?["opaque"] as? [Int] == [42])
      wrote = true
    }
    await s.flush()
    #expect(wrote)
    #expect(s.status.pendingWrites == 0)
    await s.fetchSetting("1")
    #expect(!s.s2t(for: "1"))
  }

  @Test func authRetainsPendingSetting() async throws {
    let s = f.store()
    await s.refresh()
    try s.setS2T(true, for: "1")
    s.env?.allowsWrites = true
    s.fetch = { _ in throw HTTPFailure(code: 403) }
    await s.flush()
    #expect(s.status.link == .unauthorized)
    #expect(s.status.pendingWrites == 1)
    #expect(s.s2t(for: "1"))
  }
}
extension ReadingSettingsTests {
  @Test func demoSettingRoundTrip() async throws {
    guard ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"] == "18774" else { return }
    let env = TandemEnvironment(baseURL: URL(string: "http://127.0.0.1:18774")!, root: f.root, allowsWrites: true)
    let s = LibraryStore(environment: env)
    let path = "/api/settings/1"
    let original = try await Transport.send(env, path)
    s.fetch = { [demo = f.demo] request in
      if request == path { return try await Transport.send(env, path) }
      return try await demo.get(request)
    }
    await s.refresh()
    try s.setS2T(true, for: "1")
    await s.flush()
    while s.flushing { await Task.yield() }
    let actual = try JSONDecoder().decode(Detail.Settings.self, from: await Transport.send(env, path))
    #expect(actual.s2t == true)
    _ = try await Transport.send(env, path, original)
  }

  @Test func pendingConversionFollowsReplacement() async throws {
    let s = f.store()
    await s.refresh()
    try s.setS2T(true, for: "1")
    await f.demo.set(Array(2...31), moved: ["1"])
    await s.refresh()
    let next = f.store()
    await next.refresh()
    #expect(next.s2t(for: "31"))
    #expect(next.annotations.settings.pending == ["31"])
  }
}
extension ReadingSettingsTests {
  @Test func marksUseSelectedConversionAndKeepOfflineEdits() async throws {
    let s = f.store()
    await s.refresh()
    try s.setS2T(true, for: "1")
    let m = try s.addMark("1", selection: .init(ch: 0, start: 0, end: 2, quote: "這裡"))
    try s.editMark(m, note: "離線備註")
    s.fetch = { path in
      #expect(path == "/api/marks/1?s2t=1")
      return try JSONEncoder().encode([m])
    }
    await s.refreshMarks("1", s.s2t(for: "1"))
    #expect(s.marks(for: "1").map(\.note) == ["離線備註"])
    try s.deleteMark(m)
    await s.refreshMarks("1", true)
    #expect(s.marks(for: "1").isEmpty)
  }
}

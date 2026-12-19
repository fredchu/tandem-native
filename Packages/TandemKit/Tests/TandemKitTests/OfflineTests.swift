import Foundation
import Testing

@testable import TandemKit

private func content(_ path: String, _ body: String = "第一版") throws -> Data {
  let id = path.split(separator: "/").last!
  switch path {
  case "/api/library":
    return Data(
      #"{"items":[{"id":"a","kind":"md","title":"甲","source":"日記","added":1000},{"id":"b","kind":"md","title":"乙","source":"日記","added":1000}]}"#
        .utf8)
  case "/api/item/a", "/api/item/b":
    return Data("{\"id\":\"\(id)\",\"kind\":\"md\",\"chapters\":[{\"title\":\"章\"}]}".utf8)
  case "/api/md/a", "/api/md/b":
    return try JSONEncoder().encode([
      "html": "<p>\(body)</p><img src='/api/img/a.png'><img src='https://example.invalid/x'>"
    ])
  case "/api/img/a.png": return Data([1, 2, 3])
  default:
    if path.hasPrefix("/api/marks/") { return Data("[]".utf8) }
    throw URLError(.badURL)
  }
}

@MainActor struct OfflineTests {
  func make(_ f: Fixture) -> LibraryStore {
    let s = f.store()
    s.fetch = { try content($0) }
    s.wifi = true
    s.setPolicy(.init(images: .all))
    return s
  }
  @Test func killDuringDownloadNeverLeavesFalseComplete() async throws {
    for stop in 1...6 {
      let f = Fixture()
      let s = make(f)
      s.interruptAt = stop
      await s.refresh()
      await s.settle()
      let next = f.store()
      next.fetch = { _ in throw URLError(.notConnectedToInternet) }
      await next.refresh()
      await next.settle()
      #expect(next.items.count == 2)
      for item in next.items {
        #expect((item.text == .complete) == (stop == 6))
        if item.text == .complete {
          #expect(next.records[item.id]?.bundle?.valid(root: f.root) == true)
        }
      }
    }
  }
  @Test func evictionSkipsPinned() async {
    let s = make(Fixture())
    await s.refresh()
    await s.settle()
    s.setPinned("a", true)
    s.setPolicy(.init(images: .all, limitBytes: 1))
    await s.evict()
    #expect(s.items.first?.images == .complete)
    #expect(s.items.last?.images != .complete)
    #expect(await s.storageUsage().images == 3)
  }
  @Test func missingFileDowngradesState() async throws {
    let f = Fixture()
    let s = make(f)
    await s.refresh()
    await s.settle()
    let file = try #require(s.records["a"]?.bundle?.url("/api/md/a", root: f.root))
    try FileManager.default.removeItem(at: file)
    let next = f.store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    await next.settle()
    #expect(next.items.first?.text != .complete)
    #expect(next.items.last?.text == .complete)
  }
  @Test func externalImageFailureDoesNotBlockText() async {
    let s = make(Fixture())
    await s.refresh()
    await s.settle()
    #expect(s.items.first?.text == .complete)
    #expect(s.records["a"]?.bundle?.missingInText == 1)
  }
  @Test func revalidationReplacesChangedHtml() async throws {
    let f = Fixture()
    let s = make(f)
    await s.refresh()
    await s.settle()
    s.fetch = { try content($0, "第二版") }
    await s.cache("a")
    let url = try #require(s.records["a"]?.bundle?.url("/api/md/a", root: f.root))
    #expect(try String(contentsOf: url, encoding: .utf8).contains("第二版"))
  }
}

@Test @MainActor func realDemoOffline() async throws {
  guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
  else { return }
  let f = Fixture()
  let s = LibraryStore(
    environment: .init(
      baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false))
  await s.refresh()
  await s.settle()
  #expect(s.items.count >= 30)
  for item in s.items {
    if item.kind == .epub && item.source != "Podcast" { await s.cache(item.id) }
    #expect(s.records[item.id]?.text == .complete, "\(item.kind) \(item.id)")
  }
}

extension OfflineTests {
  @Test func closeWhileDetachedKeepsLastGoodPosition() async throws {
    let f = Fixture()
    let s = make(f)
    await s.refresh()
    await s.settle()
    s.update("a") {
      $0.local = Position(ch:0,off:12,frac:0.4,all:0.4,at:100)
      $0.baseAt = 0
    }
    let session = try await s.openReader("a")
    session.webView.removeFromSuperview()
    await session.close()
    #expect(s.records["a"]?.local?.off == 12)
    #expect(s.records["a"]?.local?.all == 0.4)
  }
}

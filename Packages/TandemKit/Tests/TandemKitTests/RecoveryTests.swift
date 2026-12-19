import Foundation
import GRDB
import Testing
@testable import TandemKit

@MainActor struct RecoveryTests {
  let f = Fixture()
  @Test func corruptRowAndOldSchemaDoNotLosePending() async throws {
    let s = f.store()
    await s.refresh()
    s.setPinned("2",true)
    s.markFinished("2")
    try await s.disk?.queue.write { db in
      try db.execute(sql:"UPDATE library SET data=x'FF' WHERE id='1'")
      let data = try Data.fetchOne(db,sql:"SELECT data FROM library WHERE id='2'")!
      var json = try JSONSerialization.jsonObject(with:data) as! [String:Any]
      for k in ["visible","dead","images","text"] { json[k] = nil }
      try db.execute(sql:"UPDATE library SET data=? WHERE id='2'",arguments:[try JSONSerialization.data(withJSONObject:json)])
    }
    let next = f.store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.isLoaded && next.items.count == 29)
    #expect(next.items.first(where:{$0.id=="2"})?.pinned == true)
    #expect(next.status.pendingWrites == 1)
    next.fetch = { [demo=f.demo] in try await demo.get($0) }
    await next.refresh()
    #expect(next.items.count == 30)
  }
  @Test func inaccessibleDatabaseStopsLoading() async throws {
    try Data([1]).write(to:f.root)
    let s = f.store()
    await s.refresh()
    #expect(s.isLoaded)
    #expect(s.status.link == .serverError)
    #expect(try Data(contentsOf:f.root) == Data([1]))
  }
  @Test func serverFailureIsNotOffline() async {
    let s = f.store()
    s.fetch = { _ in throw HTTPFailure(code:503) }
    await s.refresh()
    #expect(s.status.link == .serverError)
    s.fetch = { _ in Data("bad".utf8) }
    await s.refresh()
    #expect(s.status.link == .serverError)
  }
  @Test func malformedRemoteRowsKeepKnownIDs() async {
    let s = f.store()
    await s.refresh()
    s.fetch = { _ in Data(#"{"items":[{"id":"1","kind":"new"},{"id":"2","added":null},{"id":"3","kind":"md","title":"新版","added":2000,"source":"來源"}]}"#.utf8) }
    await s.refresh()
    #expect(Set(s.items.map(\.id)) == ["1","2","3"])
    #expect(s.items.first(where:{$0.id=="3"})?.title == "新版")
  }
}

extension RecoveryTests {
  @Test func currentIDFollowsChainAcrossRelaunch() async {
    let s = f.store()
    await f.demo.set([1])
    await s.refresh()
    await f.demo.set([2],moved:["1"])
    await s.refresh()
    await f.demo.set([3],moved:["2"])
    await s.refresh()
    let next = f.store()
    next.fetch = { _ in throw URLError(.notConnectedToInternet) }
    await next.refresh()
    #expect(next.currentID(for:"1") == "3")
    #expect(next.currentID(for:"2") == "3")
  }
  @Test func currentIDReturnsInputWhenUnknown() {
    #expect(f.store().currentID(for:"unknown") == "unknown")
  }
}

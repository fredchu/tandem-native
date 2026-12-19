#if os(iOS)
import Testing
import WebKit
@testable import TandemKit

// 模擬器連開多篇後可能拒絕終止程序（RBS Client not entitled）。
// 集中實際終止程序的案例，方便單獨執行並比對 WebKit 的 Crash 紀錄。
extension WebViewTests {
  @Test func crashedPageComesBackToTheSamePlace() async throws {
    let s = await store()
    var loads = 0
    s.loadPage = { view, local in loads += 1; local.load(view) }
    let session = try await s.openReader("a")
    await show(session)
    await scroll(session, 3000)
    await wait { s.records["a"]?.local != nil }
    let place = await top(session)
    session.webView.perform(NSSelectorFromString("_killWebContentProcess"))
    await wait { !session.isReady }
    await wait { session.isReady }
    #expect(loads == 2)
    #expect(abs(await top(session) - place) <= 1)
    await session.close()
  }

  @Test func eachSuccessfulRecoveryRestoresTheRetry() async throws {
    let s = await store()
    var loads = 0
    s.loadPage = { view, local in loads += 1; local.load(view) }
    let session = try await s.openReader("a")
    await show(session)
    for expected in 2...3 {
      session.webView.perform(NSSelectorFromString("_killWebContentProcess"))
      await wait { !session.isReady }
      await wait { session.isReady }
      #expect(loads == expected)
      #expect(session.failure == nil)
    }
    await session.close()
  }
}
#endif

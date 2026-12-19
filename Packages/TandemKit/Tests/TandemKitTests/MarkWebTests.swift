#if os(iOS)
import Testing
import WebKit
@testable import TandemKit

extension WebViewTests {
  @Test func selectionToNativeAndBack() async throws {
    let s = await store()
    let session = try await s.openReader("a")
    await show(session)
    let view = try #require(session.webView as? MarkWebView)
    var selected: ReaderSelection?
    session.onSelection = { value, _ in selected = value }
    _ = await js(session, """
      const r=new Range(),n=document.querySelector('#p0').firstChild
      r.setStart(n,3); r.setEnd(n,5); getSelection().addRange(r)
      """)
    await wait { view.selection != nil }
    view.choose(.highlight)
    let selection = try #require(selected)
    #expect(selection.quote == "內文")
    let m = try s.addMark("a", selection: selection, note: "記號")
    await wait { await self.js(session, "return CSS.highlights.get('note').size") as? Int == 1 }
    var hit: ReaderMark?
    session.onMarkTap = { hit = $0 }
    _ = await js(session, """
      const b=[...CSS.highlights.get('mark')][0].getBoundingClientRect()
      document.querySelector('#p0').dispatchEvent(new MouseEvent('click',{bubbles:true,clientX:b.left+3,clientY:b.top+5}))
      """)
    await wait { hit?.id == m.id }
    try s.deleteMark(m)
    await wait { await self.js(session, "return CSS.highlights.get('mark').size") as? Int == 0 }
    await session.close()
  }
}
#endif

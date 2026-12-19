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

// 畫線、翻頁、跟讀合在一起。
#if os(iOS)
extension WebViewTests {
  func paged(_ session: ReaderSession, vertical: Bool = false) async {
    var style = ReaderStyle()
    if vertical { style.typography.vertical = "on" } else { style.typography.layout = "pages" }
    session.apply(style)
    let flow = vertical ? "vrl" : "page"
    await wait { await js(session, "return document.body.dataset.flow") as? String == flow }
    try? await Task.sleep(for: .milliseconds(300))
  }
  // 點第 n 句。x 是內文寬度的幾成。
  func tapSentence(_ session: ReaderSession, _ n: Int, x: Double? = nil, reveal: Bool = true) async {
    _ = await js(session, """
      const p=document.querySelectorAll('p.say')[\(n)],h=document.querySelector('main').getBoundingClientRect()
      if(\(reveal))p.scrollIntoView({block:'center'})
      const r=new Range();r.selectNodeContents(p)
      const b=r.getClientRects()[0],x=\(x.map { "h.left+h.width*\($0)" } ?? "b.left+30"),y=b.top+b.height/2
      ;(document.elementFromPoint(x,y)??p).dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:x,clientY:y}))
      """)
  }
  // 橫向直向都算，真的看得到的句子
  func visible(_ session: ReaderSession) async -> String {
    await js(session, """
      const h=document.querySelector('main').getBoundingClientRect()
      return [...document.querySelectorAll('p.say')].filter(p=>{const r=p.getBoundingClientRect()
        return r.bottom>h.top+8&&r.top<h.bottom-8&&r.right>h.left+8&&r.left<h.right-8}).map(p=>p.textContent).join('|')
      """) as? String ?? ""
  }
  func glowing(_ session: ReaderSession) async -> String {
    await js(session, "const h=CSS.highlights.get('now');return h?[...h].map(r=>r.toString()).join('|'):''") as? String ?? ""
  }
  func offset(_ session: ReaderSession) async -> Double {
    await js(session, "const m=document.querySelector('main');return Math.abs(m.scrollTop)+Math.abs(m.scrollLeft)") as? Double ?? -1
  }

  // 點的先後：畫線 → 連結 → 有聲音的句子。選字時都不動作。
  @Test func tapOrderOnASpokenSentence() async throws {
    let (s, session, _) = try await talking()
    var marks = [String](), seconds = [Double](), taps = [ReaderTap]()
    session.onMarkTap = { marks.append($0.id) }
    session.onPassage = { seconds.append($0) }
    session.onTap = { taps.append($0) }
    await tapSentence(session, 1)
    await wait { seconds == [10] }
    let view = try #require(session.webView as? MarkWebView)
    _ = await js(session, "const r=new Range();r.selectNodeContents(document.querySelectorAll('p.say')[1]);getSelection().removeAllRanges();getSelection().addRange(r)")
    await wait { view.selection != nil }
    let selection = try #require(view.selection)
    await tapSentence(session, 1)
    try await Task.sleep(for: .milliseconds(300))
    #expect(seconds == [10] && taps.isEmpty && marks.isEmpty)
    _ = await js(session, "getSelection().removeAllRanges()")
    let mark = try s.addMark("a", selection: selection)
    await wait { await self.js(session, "return CSS.highlights.get('mark').size") as? Int == 1 }
    await tapSentence(session, 1)
    await wait { marks == [mark.id] }
    _ = await js(session, "const p=document.querySelectorAll('p.say')[2],a=document.createElement('a');a.href='https://example.invalid/';a.append(...p.childNodes);p.append(a)")
    await tapSentence(session, 2)
    await wait { !taps.isEmpty }
    #expect(taps == [.link(URL(string: "https://example.invalid/")!)])
    #expect(seconds == [10] && marks == [mark.id])
    await session.close()
  }
  // 翻頁時點左右兩側是翻頁，點中間的句子才是從那裡唸。
  @Test(arguments: [false, true]) func sidesTurnPages(vertical: Bool) async throws {
    let (_, session, _) = try await talking()
    var seconds = [Double](), blanks = 0
    session.onPassage = { seconds.append($0) }
    session.onTap = { if $0 == .blank { blanks += 1 } }
    await paged(session, vertical: vertical)
    let before = await offset(session)
    let forward = vertical ? 0.1 : 0.9
    await tapSentence(session, 0, x: forward, reveal: false)
    await wait { await offset(session) > before + 50 }
    try await Task.sleep(for: .milliseconds(600))
    let middle = await offset(session)
    await tapSentence(session, 0, x: 1 - forward, reveal: false)
    await wait { await offset(session) < middle - 50 }
    #expect(seconds.isEmpty && blanks == 0)
    try await Task.sleep(for: .milliseconds(600))
    if !vertical {
      await tapSentence(session, 0, x: 0.5, reveal: false)
      await wait { seconds == [0] }
      #expect(blanks == 0)
    }
    await session.close()
  }
  // 翻頁與直排：唸到下一頁、下一章都自己翻過去；自己翻走就停，按了才回來。
  @Test(arguments: [false, true]) func voiceTurnsThePage(vertical: Bool) async throws {
    let (s, session, fake) = try await talking(), p = s.playback
    await paged(session, vertical: vertical)
    p.play("a")
    await wait { p.phase == .playing }
    await wait { await glowing(session).contains("漁港的石階") }
    for (i, seconds) in [(1, 11.0), (2, 10), (3, 10), (4, 10)] {
      fake.run(seconds)
      await wait { await visible(session).contains(Self.spoken[i].prefix(6)) }
      await wait { await glowing(session).contains(Self.spoken[i].prefix(6)) }
      #expect(!session.isAway)
    }
    #expect(session.chapter == 2)
    try await Task.sleep(for: .milliseconds(1000))
    _ = await js(session, "const m=document.querySelector('main');document.body.dataset.flow==='vrl'?m.scrollLeft=-99999:m.scrollTop=99999")
    await wait { session.isAway }
    session.backToSpeaking()
    await wait { await visible(session).contains("一隻花貓") }
    await wait { !session.isAway }
    await session.close()
  }
  // 跟讀時改簡轉繁：整章重排後還在正在唸的那句，也還在跟。
  @Test func convertingWhileFollowingKeepsTheSentence() async throws {
    let (s, session, fake) = try await talking(), p = s.playback
    p.play("a")
    await wait { p.phase == .playing }
    fake.run(21)
    await wait { await visible(session).contains("穿著藍雨衣") }
    try await Task.sleep(for: .milliseconds(1000))
    try s.setS2T(true, for: "a")
    try await Task.sleep(for: .milliseconds(1200))
    #expect(await visible(session).contains("兩個空竹籃"))
    #expect(!session.isAway)
    fake.run(10)
    await wait { await visible(session).contains("燈塔旁") }
    await session.close()
  }
}
#endif

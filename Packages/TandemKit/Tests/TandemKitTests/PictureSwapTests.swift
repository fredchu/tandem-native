#if os(iOS)
  import Foundation
  import Testing
  import UIKit
  import WebKit

  @testable import TandemKit

  // 圖一批一批存進手機時，畫面上的問號要換成真圖。用真的 WKWebView，圖慢慢到，一邊往後讀。
  @MainActor @Suite(.serialized) struct PictureSwapTests {
    let server = Server()
    let f = Fixture()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))

    func js(_ session: ReaderSession, _ script: String) async throws -> Any? {
      try await session.webView.callAsyncJavaScript(script, contentWorld: .page)
    }
    func html(_ ch: Int, _ count: Int) -> String {
      (0..<count).map {
        "<p id='p\($0)'>第\($0)段清晨的河岸有鳥兒飛過，\(String(repeating: "水面很亮，船慢慢靠岸。", count: $0 % 4 + 1))</p><p><img loading='lazy' src='/api/img/a-\(ch)-\($0).png'></p>"
      }.joined()
    }
    // 先只存文字，打開之後圖才開始到
    func open(_ chapters: Int, _ count: Int, pages: Bool, at: Position? = nil) async throws -> (LibraryStore, ReaderSession) {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 260)).pngData {
        UIColor.red.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 400, height: 260))
      }
      await server.set(text: "", image: image)
      await server.set(ids: ["a"], pictures: [])
      if chapters > 1 {
        await server.set(books: ["a": chapters])
        await server.set(raw: Dictionary(uniqueKeysWithValues: (0..<chapters).map { n in
          ("/api/doc/a/\(n)", String(decoding: try! JSONSerialization.data(withJSONObject: ["html": html(n, count), "styles": [], "inline": "", "bodyClass": ""]), as: UTF8.self))
        }))
      } else {
        await server.set(spoken: [], pages: ["/api/md/a": html(0, count)])
      }
      let s = f.store()
      s.fetch = { [server] in try await server.get($0) }
      s.wifi = false
      s.setPolicy(.init(images: .all))
      await s.refresh()
      await s.settle()
      if let at { s.update("a") { $0.local = at } }
      await server.set(delay: .milliseconds(300))
      s.wifi = true
      let session = try await s.openReader("a")
      var look = ReaderStyle()
      look.typography.layout = pages ? "pages" : "scroll"
      (look.topInset, look.bottomInset) = (60, 58)
      session.apply(look)
      window.isHidden = false
      session.webView.frame = window.bounds
      window.addSubview(session.webView)
      while !session.isReady, session.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
      #expect(session.failure == nil)
      _ = try await js(session, """
        window.lacks=()=>[...document.querySelectorAll('main img')].filter(i=>!i.naturalWidth||i.classList.contains('broken')).length
        // 畫面上第一行字：哪一段、多高。翻頁模式只看露出來的範圍
        window.first=()=>{
          const main=document.querySelector('main'),bk=main.querySelector('.bk'),y=bk.getBoundingClientRect().top
          const clip=[...bk.style.clipPath.matchAll(/ (-?[\\d.]+)px/g)].map(x=>Number(x[1])+y)
          const top=Math.max(main.getBoundingClientRect().top,clip[0]??0),range=document.createRange()
          for(const p of bk.querySelectorAll('p[id]')){
            range.selectNodeContents(p)
            const i=[...range.getClientRects()].findIndex(r=>r.top>=top-1)
            if(i>=0)return {line:p.id+'-'+i,y:range.getClientRects()[i].top}
          }
        }
        window.still=null;window.moves=[]
        const look=()=>{
          if(still){
            const now=first()
            if(now&&still.line&&(now.line!==still.line||Math.abs(now.y-still.y)>2))moves.push(still.line+' '+still.y.toFixed(0)+' → '+now.line+' '+now.y.toFixed(0)+' 捲到 '+document.querySelector('main').scrollTop.toFixed(0))
            if(now)still=now
          }
          requestAnimationFrame(look)
        }
        look()
        // 最後一行有沒有被切半，跟 pageNeverCutsALine 同一把尺
        window.cut=()=>{
          const main=document.querySelector('main'),bk=main.querySelector('.bk'),r=main.getBoundingClientRect(),cs=getComputedStyle(main)
          const top=r.top+parseFloat(cs.paddingTop),bottom=r.bottom-parseFloat(cs.paddingBottom),half=(bottom-top)/2
          const y=bk.getBoundingClientRect().top,edge=[...bk.style.clipPath.matchAll(/ (-?[\\d.]+)px/g)].map(x=>Number(x[1])+y)
          const boxes=[...bk.querySelectorAll('img')].map(i=>i.getBoundingClientRect()),range=document.createRange()
          for(const p of bk.querySelectorAll('p')){range.selectNodeContents(p);if(p.textContent)boxes.push(...range.getClientRects())}
          const at=y=>boxes.filter(b=>b.height&&b.height<=half&&b.top<y-2&&b.bottom>y+2),over=at(bottom)
          const want=over.length?Math.min(...over.map(b=>b.top)):bottom
          return [...at(edge[0]),...at(edge[2])].length||Math.abs(edge[2]-want)>2?`底下到 ${edge[2].toFixed(0)}，該到 ${want.toFixed(0)}`:''
        }
        """)
      return (s, session)
    }
    func tap(_ session: ReaderSession, _ x: Int) async throws {
      _ = try await js(session, "still=null;document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:\(x),clientY:300,bubbles:true}))")
    }

    // 往後讀的途中圖分很多批到。停著不動時，眼前第一行不可以動；讀過與沒讀到的圖最後都要是真圖。
    @Test(arguments: [true, false]) func everyPictureReplacesItsQuestionMark(_ pages: Bool) async throws {
      let (s, session) = try await open(1, 170, pages: pages)
      _ = try await js(session, "reader.setMarks([{id:'m',ch:0,start:0,end:120,quote:'',color:'yellow'}]);window.marked=[...CSS.highlights.get('mark')].join('')")
      var cuts = [String]()
      for _ in 0..<40 where session.missingImages > 0 {
        if pages { try await tap(session, 370) } else { _ = try await js(session, "still=null;document.querySelector('main').scrollTop+=500") }
        try await Task.sleep(for: .milliseconds(450))
        _ = try await js(session, "still=first()")
        try await Task.sleep(for: .milliseconds(900))
        if pages, let cut = try await js(session, "return cut()") as? String, !cut.isEmpty { cuts.append(cut) }
      }
      try await Task.sleep(for: .seconds(1))
      let lacks = try await js(session, "return lacks()") as? Int ?? -1
      let moves = try await js(session, "return moves.join('\\n')") as? String ?? ""
      print("量測｜\(pages ? "單欄" : "捲動")：缺檔 \(session.missingImages)，問號 \(lacks)，第一行動了 \(moves.split(separator: "\n").count) 次，切行 \(cuts.count) 次\n\(moves)\n\(cuts.joined(separator: "\n"))")
      #expect(session.missingImages == 0)
      #expect(lacks == 0)
      #expect(moves.isEmpty)
      #expect(cuts.isEmpty)
      #expect(try await js(session, "const all=[...CSS.highlights.get('mark')];return all.length===1&&all[0].startContainer.isConnected&&all.join('')===marked") as? Bool == true)
      await session.close()
      await s.settle()
    }

    // 頁面還在打開、圖就全部到齊了：那次通知不可以弄丟。
    @Test func picturesLandingWhileOpeningStillShow() async throws {
      let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 30)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 30)) }
      await server.set(text: "", image: image)
      await server.set(ids: ["a"], pictures: [])
      await server.set(spoken: [], pages: ["/api/md/a": html(0, 3)])
      let s = f.store()
      s.fetch = { [server] in try await server.get($0) }
      s.wifi = false
      s.setPolicy(.init(images: .all))
      await s.refresh()
      await s.settle()
      await server.hold("/api/img/")
      s.wifi = true
      let session = try await s.openReader("a")
      // 讓打開停在最後一步，等圖到齊才放行
      session.webView.configuration.userContentController.addUserScript(WKUserScript(
        source: "const old=reader.start;reader.start=async(...a)=>{await old(...a);window.opened=true;await new Promise(r=>window.go=r)}",
        injectionTime: .atDocumentEnd, forMainFrameOnly: true))
      window.isHidden = false
      session.webView.frame = window.bounds
      window.addSubview(session.webView)
      for _ in 0..<1000 {
        if try await js(session, "return window.opened===true") as? Bool == true { break }
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(!session.isReady && session.missingImages == 3)
      #expect(try await js(session, "return document.querySelectorAll('main img.broken').length") as? Int == 3)
      await server.release()
      for _ in 0..<500 where session.missingImages > 0 { try await Task.sleep(for: .milliseconds(10)) }
      #expect(!session.isReady && session.missingImages == 0)
      _ = try await js(session, "go()")
      for _ in 0..<500 where !session.isReady { try await Task.sleep(for: .milliseconds(10)) }
      try await Task.sleep(for: .milliseconds(500))
      let lacks = try await js(session, "return [...document.querySelectorAll('main img')].filter(i=>!i.naturalWidth).length") as? Int
      print("量測｜打開途中到齊：問號 \(lacks ?? -1)")
      #expect(lacks == 0)
      await session.close()
      await s.settle()
    }

    // 隔壁章在圖到之前就備好了。圖在停著時到、在滑過去的途中到，翻過去都要是真圖，畫線也在。
    @Test(arguments: [true, false]) func preparedChapterGetsItsPicturesToo(_ during: Bool) async throws {
      let (s, session) = try await open(3, 16, pages: true, at: Position(ch: 0, frac: 1, all: 0.3, at: 100))
      _ = try await js(session, "reader.setMarks([{id:'m',ch:1,start:0,end:60,quote:'',color:'yellow'}])")
      if during {
        // 讓滑動停在半路，等圖全到了才滑完
        while session.missingImages > 20 { try await Task.sleep(for: .milliseconds(20)) }
        try await tap(session, 370)
        _ = try await js(session, "window.held=document.getAnimations();for(const a of held)a.pause()")
        #expect(try await js(session, "return held.length") as? Int == 2)
      }
      for _ in 0..<1500 where session.missingImages > 0 { try await Task.sleep(for: .milliseconds(10)) }
      #expect(session.missingImages == 0)
      try await Task.sleep(for: .milliseconds(600))
      if during { _ = try await js(session, "for(const a of held)a.finish()") } else { try await tap(session, 370) }
      for _ in 0..<500 where session.chapter != 1 { try await Task.sleep(for: .milliseconds(10)) }
      #expect(session.chapter == 1)
      try await Task.sleep(for: .milliseconds(1200))
      let lacks = try await js(session, "return lacks()") as? Int ?? -1
      print("量測｜隔壁章\(during ? "滑到一半時到" : "停著時到")：問號 \(lacks)")
      #expect(lacks == 0)
      #expect(try await js(session, "return document.querySelectorAll('main img').length") as? Int == 16)
      #expect(try await js(session, "return cut()") as? String == "")
      #expect(try await js(session, "return [...CSS.highlights.get('mark')].some(r=>document.querySelector('main').contains(r.startContainer)&&r.toString().startsWith('第0段'))") as? Bool == true)
      await session.close()
      await s.settle()
    }
  }
#endif

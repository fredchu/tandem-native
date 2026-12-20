#if os(iOS)
  import Foundation
  import Network
  import Synchronization
  import Testing
  import UIKit
  import WebKit

  @testable import TandemKit

  // 用真的 WKWebView。只在 iOS 模擬器跑。
  @MainActor @Suite(.serialized) struct WebViewTests {
    let server = Server()
    let f = Fixture()
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))

    func text(_ word: String = "內文", _ count: Int = 200) -> String {
      (0..<count).map { "<p id='p\($0)'>第\($0)段\(word)，清晨的河岸有鳥兒飛過。</p>" }.joined()
    }
    var png: Data {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: CGSize(width: 40, height: 300), format: format).pngData {
        UIColor.red.setFill()
        $0.fill(CGRect(x: 0, y: 0, width: 40, height: 300))
      }
    }
    func store(_ html: String? = nil) async -> LibraryStore {
      await server.set(text: html ?? text(), image: png)
      let s = f.store()
      s.fetch = { [server] in try await server.get($0) }
      s.wifi = true
      s.setPolicy(.init(images: .all))
      await s.refresh()
      await s.settle()
      return s
    }
    func show(_ session: ReaderSession) async {
      window.isHidden = false
      session.webView.frame = window.bounds
      window.addSubview(session.webView)
      await wait { session.isReady || session.failure != nil }
      #expect(session.isReady && session.failure == nil)
    }
    func wait(_ place: SourceLocation = #_sourceLocation, _ test: () async -> Bool) async {
      for _ in 0..<1000 {
        if await test() { return }
        try? await Task.sleep(for: .milliseconds(10))
      }
      Issue.record("等了十秒還沒發生", sourceLocation: place)
    }
    func js(_ session: ReaderSession, _ script: String) async -> Any? {
      do { return try await session.webView.callAsyncJavaScript(script, contentWorld: .page) } catch {
        Issue.record(error)
        return nil
      }
    }
    func scroll(_ session: ReaderSession, _ y: Int) async {
      _ = await js(session, "document.querySelector('main').scrollTop=\(y)")
    }
    // 讀到哪一段：跟存進度同一個量法
    func top(_ session: ReaderSession) async -> Int {
      let all = await js(
        session,
        "const h=document.querySelector('main').getBoundingClientRect();for(const p of document.querySelectorAll('p[id]'))if(p.getBoundingClientRect().bottom>h.top+24)return Number(p.id.slice(1));return -9"
      )
      return all as? Int ?? -9
    }

    // 1. 一直起不來：自動重建一次，然後說打不開。
    @Test func pageThatNeverStartsSaysSo() async throws {
      let s = await store()
      s.patience = .milliseconds(300)
      var loads = 0
      s.loadPage = { _, _ in loads += 1 }  // 什麼都不做，跟程序起不來一樣安靜
      let session = try await s.openReader("a")
      await wait { session.failure != nil }
      #expect(session.failure == .stuck && !session.isReady)
      #expect(loads == 2)
      try await Task.sleep(for: .milliseconds(900))
      #expect(loads == 2)  // 說了打不開之後，不再偷偷重試
      await session.close()
    }

    // 2. 第一次起不來，第二次好了：使用者看不到錯誤。
    @Test func secondTryOpensThePage() async throws {
      let s = await store()
      s.patience = .seconds(2)
      var loads = 0
      s.loadPage = { view, local in loads += 1; if loads > 1 { local.load(view) } }
      let session = try await s.openReader("a")
      await show(session)
      #expect(session.isReady && session.failure == nil && loads == 2)
      await session.close()
    }

    // 3. 反覆當掉：不可以無限重載。
    @Test func pageThatKeepsDyingStops() async throws {
      let s = await store()
      s.patience = .milliseconds(300)
      var loads = 0
      s.loadPage = { view, local in
        loads += 1
        if loads < 20 { Task { local.webViewWebContentProcessDidTerminate(view) } }
      }
      let session = try await s.openReader("a")
      await wait { session.failure != nil }
      #expect(session.failure == .stuck && loads == 2)
      await session.close()
    }

    @Test func readyPageDoesNotReload() async throws {
      let s = await store()
      s.patience = .seconds(2)
      var loads = 0
      s.loadPage = { view, local in loads += 1; local.load(view) }
      let session = try await s.openReader("a")
      await show(session)
      try await Task.sleep(for: .seconds(5))
      #expect(loads == 1 && session.failure == nil)
      await session.close()
    }

    @Test func closingStopsPageRetries() async throws {
      let s = await store()
      s.patience = .milliseconds(300)
      var loads = 0
      s.loadPage = { _, _ in loads += 1 }
      let session = try await s.openReader("a")
      await session.close()
      try await Task.sleep(for: .milliseconds(900))
      #expect(loads == 1 && session.failure == nil)
    }

    @Test func watchdogDoesNotKeepReaderAlive() async throws {
      let s = await store()
      s.loadPage = { _, _ in }
      weak var old: ReaderSession?
      do {
        let session = try await s.openReader("a")
        old = session
        await Task.yield()
        #expect(old != nil)
      }
      await wait { old == nil }
    }

    @Test func latePageClearsTimeout() async throws {
      let s = await store()
      s.patience = .milliseconds(300)
      var resume: (() -> Void)?
      s.loadPage = { view, local in resume = { local.load(view) } }
      let session = try await s.openReader("a")
      await wait { session.failure == .stuck }
      window.isHidden = false
      session.webView.frame = window.bounds
      window.addSubview(session.webView)
      resume?()
      await wait { session.isReady }
      #expect(session.failure == nil)
      await session.close()
    }

    @Test func manualRetryOpensAtSavedPosition() async throws {
      let s = await store()
      let first = try await s.openReader("a")
      await show(first)
      await scroll(first, 3000)
      await wait { s.records["a"]?.local != nil }
      let place = await top(first)
      #expect(place > 0)
      await first.close()
      s.patience = .milliseconds(300)
      var loads = 0
      s.loadPage = { _, _ in loads += 1 }
      weak var old: ReaderSession?
      do {
        let stuck = try await s.openReader("a")
        old = stuck
        await wait { stuck.failure == .stuck }
        await stuck.close()
      }
      await wait { old == nil }
      s.patience = .seconds(2)
      s.loadPage = { view, local in
        loads += 1
        if loads == 4 { local.load(view) }
      }
      let retry = try await s.openReader("a")
      await show(retry)
      #expect(loads == 4)
      #expect(abs(await top(retry) - place) <= 1)
      await retry.close()
    }

    @Test func readsLocalFilesAndNeverTouchesNetwork() async throws {
      let hits = Mutex(0)
      let listener = try NWListener(using: .tcp, on: .any)
      listener.newConnectionHandler = { connection in
        hits.withLock { $0 += 1 }
        connection.cancel()
      }
      listener.start(queue: .global())
      await wait { (listener.port?.rawValue ?? 0) != 0 }
      let base = "http://127.0.0.1:\(listener.port!.rawValue)"
      let evil =
        "<style>@import url('\(base)/i.css');p{background:url(\(base)/bg.png)}</style><link rel='stylesheet' href='\(base)/l.css'><img src='\(base)/x.png'><iframe src='\(base)/f'></iframe><video src='\(base)/v.mp4' autoplay></video><script>window.bad=1</script><img src='tandem://local/none' onerror='window.bad=1'>"
      let s = await store(evil + text())
      let session = try await s.openReader("a")
      await show(session)
      #expect(await (js(session, "return document.body.innerText") as? String)?.contains("第199段內文") == true)
      #expect(
        await js(session, "return document.querySelector('img[src^=\"/api/img\"]').naturalHeight") as? Int == 300)
      #expect(await js(session, "return window.bad===undefined") as? Bool == true)
      let blocked = await js(
        session,
        "let n=0;for(const u of ['\(base)/a','https://example.com/'])try{await fetch(u)}catch{n++};try{new WebSocket('ws'+'\(base)'.slice(4))}catch{n++};navigator.sendBeacon?.('\(base)/b');const i=new Image;i.src='\(base)/late.png';document.body.append(i);location.href='\(base)/go';return n"
      )
      #expect((blocked as? Int ?? 0) >= 2)
      try await Task.sleep(for: .seconds(1))
      #expect(hits.withLock { $0 } == 0)
      #expect(await js(session, "return location.href") as? String == "tandem://local/index.html")
      // 對照：同一台假伺服器，沒有防護的網頁真的連得到，證明上面的 0 不是量錯。
      let open = WKWebView(frame: window.bounds)
      window.addSubview(open)
      open.loadHTMLString("<img src='\(base)/x.png'>", baseURL: URL(string: base))
      await wait { hits.withLock { $0 } > 0 }
      listener.cancel()
    }

    // 外站圖存進手機後，離線也看得到；網頁要的都是本機網址；圖裡的程式不會跑。
    @Test func outsidePicturesShowOfflineWithoutNetwork() async throws {
      let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' width='50' height='60' onload='parent.bad=1'><script>parent.bad=1;top.bad=1</script><rect width='50' height='60'/></svg>".utf8)
      let html = "<img id='photo' src='https://photos.example/a.png?w=1&amp;h=2' srcset='https://photos.example/b.png 3x'><img id='svg' src='//photos.example/c.svg'><img id='lost' src='https://photos.example/lost.png'>" + text()
      await server.set(text: html, image: png)
      let s = f.store()
      s.fetch = { [server] in try await server.get($0) }
      s.fetchOutside = { [png] in
        if $0.contains("lost") { throw Trouble.content }
        return $0.hasSuffix(".svg") ? svg : png
      }
      s.wifi = true
      s.setPolicy(.init(images: .all))
      await s.refresh()
      await s.settle()
      let cold = f.store()
      cold.fetch = { _ in throw URLError(.notConnectedToInternet) }
      await cold.refresh()
      let session = try await cold.openReader("a")
      await show(session)
      func height(_ id: String) async -> Int? {
        await js(session, "return document.getElementById('\(id)').naturalHeight") as? Int
      }
      await wait { await height("photo") == 300 }
      await wait { await height("svg") == 60 }
      #expect(await js(session, "return document.getElementById('lost').classList.contains('broken')") as? Bool == true)
      #expect(session.missingImages == 1)
      #expect(await js(session, "return window.bad===undefined") as? Bool == true)
      let asked = await js(session, "return performance.getEntriesByType('resource').map(e=>e.name).concat([...document.images].map(e=>e.currentSrc))") as? [String] ?? []
      #expect(!asked.isEmpty && asked.allSatisfy { $0.hasPrefix("tandem://local/") }, "\(asked)")
      var tapped: ReaderTap?
      session.onTap = { tapped = $0 }
      _ = await js(session, "document.getElementById('photo').click()")
      await wait { tapped != nil }
      guard case .image(let file) = tapped else { Issue.record("點圖沒有放大"); return }
      #expect(file.isFileURL && UIImage(contentsOfFile: file.path) != nil)
      await session.close()
    }

    @Test func scrollThenTearDownKeepsPlaceAndReopensThere() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      var scrolls = [ReaderScroll]()
      session.onScroll = { scrolls.append($0) }
      await show(session)
      #expect(s.records["a"]?.local == nil)
      await scroll(session, 3000)
      await wait { s.records["a"]?.local != nil }
      let place = await top(session)
      let saved = try #require(s.records["a"]?.local)
      #expect(scrolls == [.down])
      #expect((0.05..<0.95).contains(saved.all ?? 0) && abs(session.overall - (saved.all ?? 0)) < 0.001)
      session.webView.frame = .zero
      try await Task.sleep(for: .milliseconds(300))
      session.webView.removeFromSuperview()
      await session.close()
      #expect(s.records["a"]?.local?.off == saved.off)
      #expect(s.records["a"]?.local?.all == saved.all)

      let cold = f.store()
      cold.fetch = { _ in throw URLError(.notConnectedToInternet) }
      await cold.refresh()
      let again = try await cold.openReader("a")
      await show(again)
      #expect(abs(await top(again) - place) <= 1)
      #expect(abs(again.overall - (saved.all ?? 0)) < 0.01)
      let before = cold.records["a"]?.local
      await again.close()
      #expect(cold.records["a"]?.local == before)  // 沒動過就不改時間
    }

    @Test func leavingRightAfterScrollKeepsTheNewPlace() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      await scroll(session, 8000)
      await wait { session.overall > 0 }
      await session.close()
      #expect(abs((s.records["a"]?.local?.all ?? 0) - session.overall) < 0.001)
      #expect(session.overall > 0.1)
    }

    @Test func stalledRecoveryAfterReadingShowsRetry() async throws {
      let s = await store()
      s.patience = .seconds(2)
      var loads = 0
      s.loadPage = { view, local in
        loads += 1
        if loads == 1 { local.load(view) }
      }
      let session = try await s.openReader("a")
      await show(session)
      let local = try #require(session.webView.navigationDelegate as? LocalReader)
      s.patience = .milliseconds(300)
      local.webViewWebContentProcessDidTerminate(session.webView)
      #expect(!session.isReady && session.failure == nil)
      await wait { session.failure == .stuck }
      #expect(loads == 3 && !session.isReady)
      #expect(s.records["a"]?.bundle != nil)
      await session.close()
    }

    @Test func blockedReaderStartStillTimesOut() async throws {
      let s = await store()
      s.patience = .seconds(2)
      var loads = 0
      s.loadPage = { view, local in
        loads += 1
        if loads == 1 {
          view.configuration.userContentController.addUserScript(WKUserScript(
            source: "window.fetch = () => { window.waiting = true; return new Promise(() => {}) }",
            injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        local.load(view)
      }
      let session = try await s.openReader("a")
      window.isHidden = false
      session.webView.frame = window.bounds
      window.addSubview(session.webView)
      await wait { session.failure == .stuck }
      #expect(loads == 2 && !session.isReady)
      #expect(await js(session, "return window.waiting === true") as? Bool == true)
      await session.close()
    }

    @Test func sixClosedReadersReleaseTheirViews() async throws {
      let s = await store()
      for _ in 1...6 {
        weak var old: ReaderSession?
        weak var view: WKWebView?
        weak var handler: LocalReader?
        weak var host: UIWindow?
        s.loadPage = { view, local in handler = local; local.load(view) }
        do {
          let page = UIWindow(frame: window.bounds)
          host = page
          page.isHidden = false
          let session = try await s.openReader("a")
          old = session
          view = session.webView
          session.webView.frame = page.bounds
          page.addSubview(session.webView)
          await wait { session.isReady }
          try #require(handler != nil)
          session.webView.removeFromSuperview()
          page.isHidden = true
          await session.close()
        }
        await wait { old == nil && view == nil && handler == nil && host == nil }
        try #require(old == nil)
        try #require(view == nil)
        try #require(handler == nil)
        try #require(host == nil)
      }
      // 第七次用終止回呼模擬啟動失敗，避開模擬器拒絕終止程序的情況。
      var loads = 0
      s.loadPage = { view, local in
        loads += 1
        if loads == 1 { Task { local.webViewWebContentProcessDidTerminate(view) } }
        else { local.load(view) }
      }
      let reopened = try await s.openReader("a")
      await show(reopened)
      #expect(loads == 2)
      #expect(await top(reopened) >= 0)
      await reopened.close()
    }

    @Test func rotationAndFontSizeKeepThePlace() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      await scroll(session, 3000)
      await wait { s.records["a"]?.local != nil }
      let place = await top(session)
      session.webView.frame = CGRect(x: 0, y: 0, width: 700, height: 390)
      try await Task.sleep(for: .milliseconds(500))
      #expect(abs(await top(session) - place) <= 1)
      var style = ReaderStyle()
      style.fontSize = 28
      style.theme = "night"
      session.apply(style)
      try await Task.sleep(for: .milliseconds(500))
      #expect(abs(await top(session) - place) <= 1)
      await session.close()
    }

    @Test func openVersionSurvivesBackgroundUpdate() async throws {
      let s = await store()
      let old = try #require(s.records["a"]?.bundle?.folder)
      let session = try await s.openReader("a")
      await show(session)
      await server.set(text: text("新版"), image: png)
      await s.cache("a")
      #expect(s.records["a"]?.bundle?.folder != old)
      let dir = f.root.appendingPathComponent(old)
      #expect(FileManager.default.fileExists(atPath: dir.path))
      #expect(await js(session, "return (await fetch('/api/md/a')).status") as? Int == 200)
      await session.close()
      #expect(!FileManager.default.fileExists(atPath: dir.path))
      let next = try await s.openReader("a")
      await show(next)
      #expect(await (js(next, "return document.body.innerText") as? String)?.contains("新版") == true)
      await next.close()
    }

    // 圖還沒載，就先照檔案裡的寬高占好位置。
    @Test func pictureSizesComeWithTheText() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      let size = await js(session, "const src=document.querySelector('img').getAttribute('src');return (await (await fetch('/api/md/a')).json()).sizes[src].join()") as? String
      #expect(size == "40,300")
      await wait { await js(session, "return document.querySelector('img').naturalHeight") as? Int == 300 }
      #expect(await js(session, "return document.querySelector('img').hasAttribute('width')") as? Bool == false)
      await session.close()
    }

    // 預先備好的頁面：接手的是同一頁，外觀、位置、進度都照舊；排好後再備一頁。
    @Test func preparedPageOpensAtTheSavedPlace() async throws {
      let s = await store()
      let first = try await s.openReader("a")
      await show(first)
      await scroll(first, 3000)
      await wait { s.records["a"]?.local != nil }
      let place = await top(first)
      first.webView.removeFromSuperview()
      await first.close()

      let view = try await prepared(s)
      let session = try await s.openReader("a")
      #expect(session.webView === view && s.spareReader == nil)
      session.webView.frame = .zero
      window.addSubview(session.webView)
      try await Task.sleep(for: .milliseconds(60))  // 畫面晚一點才給大小和外觀
      #expect(!session.isReady)
      var style = ReaderStyle()
      style.theme = "night"
      session.apply(style)
      await show(session)
      #expect(abs(await top(session) - place) <= 1)
      #expect(await js(session, "return document.documentElement.dataset.theme") as? String == "night")
      await scroll(session, 5000)
      await wait { await top(session) > place + 5 }
      let moved = await top(session)
      #expect(moved > place)
      await wait { s.spareReader?.local.isLoaded == true }
      await session.close()
      #expect(s.spareReader?.view !== session.webView)
      s.spareReader = nil
    }

    // 備好的頁面是空的時候還不知道工具列開著沒。打開時用當下的上下留白，打開途中又改了也要跟上。
    @Test(arguments: [false, true]) func preparedPageUsesTheBarsOfTheMoment(_ changes: Bool) async throws {
      let s = await store()
      let view = try await prepared(s)
      let session = try await s.openReader("a")
      #expect(session.webView === view)
      var look = style("sans", pages: true)
      (look.topInset, look.bottomInset) = (60, 58)
      session.apply(look)
      session.webView.frame = window.bounds
      window.isHidden = false
      window.addSubview(session.webView)
      if changes {
        try await Task.sleep(for: .milliseconds(30))  // 讓打開的動作先起跑
        (look.topInset, look.bottomInset) = (0, 26)
        session.apply(look)
      }
      await wait { session.isReady }
      let want = changes ? "0px 26px 674" : "60px 58px 582"
      await wait {
        await js(session, "const m=document.querySelector('main'),c=getComputedStyle(m);return c.top+' '+c.bottom+' '+m.clientHeight") as? String == want
      }
      s.preparesReader = false
      s.spareReader = nil
      await session.close()
    }

    // 單欄翻頁的斷頁是在複製品上先算的。翻完後直接量正式那張卡：沒有一行被切半，底下也不平白空一塊。
    // 圖什麼時候到：一開始就在、上下捲的時候才補到、換成翻頁之後才補到。補圖時 App 會一張一張通知內文。
    @Test(arguments: [true, false], ["都在", "捲動時到", "翻頁時到"]) func pageNeverCutsALine(_ bars: Bool, _ when: String) async throws {
      let pictures = (0..<40).map { "/api/img/ID-\($0).png" }
      let html = (0..<80).map { i in
        "<p id='p\(i)'>第\(i)段清晨的河岸有鳥兒飛過，\(String(repeating: "水面很亮，船慢慢靠岸。", count: i % 5 + 1))</p>" + (i % 2 == 0 ? "<p><img src='/api/img/a-\(i / 2).png'></p>" : "")
      }.joined()
      await server.set(ids: ["a"], pictures: pictures, status: when == "都在" ? [:] : ["/api/img/": 503])
      await server.set(spoken: [], pages: ["/api/md/a": html])
      let s = await store()
      s.update("a") { $0.local = Position(ch: 0, frac: 0.6, all: 0.6, at: 100) }
      let session = try await s.openReader("a")
      var look = style("sans", pages: true)
      (look.topInset, look.bottomInset) = (60, 58)
      func change(_ edit: (inout ReaderStyle) -> Void) async throws {
        edit(&look)
        session.apply(look)
        try await Task.sleep(for: .milliseconds(700))
      }
      func swipe() async throws {
        for _ in 0..<20 {
          _ = await js(session, "document.querySelector('main').scrollTop+=20")
          try await Task.sleep(for: .milliseconds(16))
        }
        try await Task.sleep(for: .milliseconds(500))
      }
      session.apply(look)
      await show(session)
      try await Task.sleep(for: .seconds(2))
      func arrive() async {
        await server.set(status: ["/api/img/a-30.png": 503])  // 留一張一直沒有的
        await s.refresh()
        await s.settle()
      }
      try await change { $0.typography.layout = "scroll" }
      try await swipe()
      if when == "捲動時到" { await arrive() }
      if bars {
        try await change { $0.bottomInset = 26 }
        try await change { $0.topInset = 0 }
      }
      try await swipe()
      if bars {
        try await change { $0.topInset = 60 }
        try await change { $0.bottomInset = 58 }
      }
      try await change { $0.typography.layout = "pages" }
      func check(_ name: String) async {
        let found = await js(session, """
          const main=document.querySelector('main'),bk=main.querySelector('.bk'),r=main.getBoundingClientRect(),cs=getComputedStyle(main)
          const top=r.top+parseFloat(cs.paddingTop),bottom=r.bottom-parseFloat(cs.paddingBottom),half=(bottom-top)/2
          const y=bk.getBoundingClientRect().top,edge=[...bk.style.clipPath.matchAll(/ (-?[\\d.]+)px/g)].map(x=>Number(x[1])+y)
          const boxes=[...bk.querySelectorAll('img')].map(i=>i.getBoundingClientRect()),range=document.createRange()
          for(const p of bk.querySelectorAll('p')){range.selectNodeContents(p);if(p.textContent)boxes.push(...range.getClientRects())}
          const at=y=>boxes.filter(b=>b.height&&b.height<=half&&b.top<y-2&&b.bottom>y+2),over=at(bottom)
          const want=over.length?Math.min(...over.map(b=>b.top)):bottom
          const copy=document.querySelector('.card.under .bk')
          const bad=[...at(edge[0]),...at(edge[2])].length||Math.abs(edge[2]-want)>2
          return bad?`底下到 ${edge[2].toFixed(0)}，該到 ${want.toFixed(0)}；正式卡高 ${bk.offsetHeight}，複製品高 ${copy?.offsetHeight}，複製品缺圖 ${[...copy?.querySelectorAll('img')??[]].filter(i=>!i.naturalWidth).length}`:''
          """) as? String
        #expect(found == "", "\(name)")
      }
      await check("剛換成翻頁")
      for (k, x) in [370, 370, 370, 370, 20, 20].enumerated() {
        if when == "翻頁時到" {
          // 每翻一頁前補到幾張，人停在原頁不動
          await server.set(status: Dictionary(uniqueKeysWithValues: (0..<40).filter { $0 % 6 > k || $0 == 30 }.map { ("/api/img/a-\($0).png", 503) }))
          await s.refresh()
          await s.settle()
          await check("第 \(k) 次補圖後，圖剛到")
          try await Task.sleep(for: .milliseconds(500))
          await check("第 \(k) 次補圖後")
        }
        _ = await js(session, "document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:\(x),clientY:300,bubbles:true}))")
        try await Task.sleep(for: .milliseconds(800))
        await check("第 \(k) 次翻頁")
      }
      // 真的有補到圖才算測過。抓失敗過的不會馬上重抓，所以翻頁時只到第一批
      let lacking = await js(session, "return [...document.querySelectorAll('main img')].filter(i=>!i.naturalWidth).length") as? Int ?? 40
      #expect(when == "都在" ? lacking == 0 : when == "捲動時到" ? lacking == 1 : lacking < 40, "缺 \(lacking) 張")
      await session.close()
    }

    // 備好的頁面死了：通知到了就不用它；沒通知也要當場發現，不可以等到逾時。
    @Test func deadPreparedPageStillOpens() async throws {
      let s = await store()
      for told in [true, false] {
        let view = try await prepared(s)
        if told {
          s.spareReader?.local.webViewWebContentProcessDidTerminate(view)
          #expect(s.spareReader == nil)
        } else {
          // 像死掉一樣：頁面裡什麼都沒有
          _ = try await view.callAsyncJavaScript("window.reader=undefined", contentWorld: .page)
        }
        let start = ContinuousClock.now
        let session = try await s.openReader("a")
        await show(session)
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(await top(session) == 0)
        session.webView.removeFromSuperview()
        await session.close()
        s.preparesReader = false
        s.spareReader = nil
      }
    }
    private func prepared(_ s: LibraryStore) async throws -> WKWebView {
      s.preparesReader = true
      s.prepareReader(after: .zero)
      await wait { s.spareReader?.local.isLoaded == true }
      return try #require(s.spareReader?.view)
    }

    @Test func imagesAppearWhenTheyArrive() async throws {
      await server.set(status: ["/img/": 503])
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      #expect(session.missingImages == 1)
      await server.set(status: [:])
      await s.refresh()
      await s.settle()
      #expect(session.missingImages == 0)
      await wait {
        await js(session, "return document.querySelector('img').naturalHeight") as? Int == 300
      }
      await session.close()
    }

    // 上下列收起來，內文卡變高，剩下的一次全露出來：沒有捲動事件，也要算讀到底。
    @Test func growingTallerToTheEndCountsAsTheEnd() async throws {
      let s = await store(text("短文", 22))
      let session = try await s.openReader("a")
      var scrolls = [ReaderScroll]()
      session.onScroll = { scrolls.append($0) }
      await show(session)
      let spare = await js(session, "const m=document.querySelector('main');return m.scrollHeight-m.clientHeight") as? Int ?? 0
      #expect(spare > 60)
      await scroll(session, spare - 50)
      await wait { s.records["a"]?.local != nil }
      #expect(scrolls == [.down] && (s.records["a"]?.local?.all ?? 1) < 0.995)
      session.webView.frame.size.height += 100
      await wait { scrolls.last == .bottom }
      await wait { s.records["a"]?.local?.all == 1 }
      #expect(scrolls == [.down, .bottom] && session.overall == 1)
      // 列又放回來，卡變矮：不重複通知，進度也不倒退。
      session.webView.frame.size.height -= 100
      try await Task.sleep(for: .milliseconds(500))
      #expect(scrolls == [.down, .bottom] && s.records["a"]?.local?.all == 1)
      await session.close()
    }
    // 沒捲過，只是卡變高：看得到「到底」，但不替使用者記進度。
    @Test func growingTallerUntouchedDoesNotSave() async throws {
      let s = await store(text("短文", 12))
      let session = try await s.openReader("a")
      await show(session)
      let spare = await js(session, "const m=document.querySelector('main');return m.scrollHeight-m.clientHeight") as? Int ?? 0
      #expect((1..<400).contains(spare), "\(spare)")
      #expect(session.overall < 0.995)
      session.webView.frame.size.height += 400
      await wait { session.overall == 1 }
      await session.close()
      #expect(s.records["a"]?.local == nil)
    }
    // 一開就整篇裝得下：一開就是到底，「下一篇」看的就是這個數字。
    @Test func fittingArticleOpensAtTheEnd() async throws {
      let s = await store(text("短文", 3))
      let session = try await s.openReader("a")
      await show(session)
      await wait { session.overall == 1 }
      #expect(session.overall == 1)
      await session.close()
      #expect(s.records["a"]?.local == nil)
    }
    @Test func conflictAsksThenJumps() async throws {
      let s = await store()
      s.update("a") {
        $0.local = Position(ch: 0, off: 100, all: 0.02, at: 100)
        $0.entry.progress = Position(ch: 0, all: 0.5, at: 200)
      }
      let session = try await s.openReader("a")
      await show(session)
      #expect(session.conflict?.overall == 0.5 && session.conflict?.chapterTitle == "章")
      #expect(session.overall < 0.1)
      session.resolve(.there)
      await wait { s.records["a"]?.local?.off != nil && session.overall > 0.4 }
      #expect(session.conflict == nil && abs(session.overall - 0.5) < 0.02)
      #expect((s.records["a"]?.local?.at ?? 0) > 200)
      await session.close()
    }

    // 缺字會畫成問號方塊，文字讀得到所以別的測試抓不到；方塊比字級寬。
    @Test func chineseGlyphsAreNotBoxes() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      for tag in ["p", "b", "#note"] {
        let widths = await js(
          session,
          "const t='\(tag)',h=t==='#note'?document.querySelector(t):document.querySelector('.bk').appendChild(document.createElement(t));h.hidden=false;return ['巷','口','讀'].map(c=>{const e=document.createElement('span');e.textContent=c;h.append(e);return e.getBoundingClientRect().width/parseFloat(getComputedStyle(e).fontSize)})"
        )
        let ratios = (widths as? [NSNumber] ?? []).map(\.doubleValue)
        #expect(ratios.count == 3 && ratios.allSatisfy { abs($0 - 1) < 0.05 }, "\(tag) \(ratios)")
      }
      await session.close()
    }

    // 同一個字級，直向與橫向畫出來要一樣大。量畫出來的字寬，不只看設定值。
    @Test func landscapeKeepsTheFontSize() async throws {
      let s = await store()
      let session = try await s.openReader("a")
      await show(session)
      var widths = [Double]()
      for size in [CGSize(width: 390, height: 700), CGSize(width: 874, height: 402)] {
        window.frame = CGRect(origin: .zero, size: size)
        session.webView.frame = window.bounds
        try await Task.sleep(for: .milliseconds(600))
        let width = await js(
          session,
          "const t=document.querySelector('#p0').firstChild,r=document.createRange();r.setStart(t,6);r.setEnd(t,10);return r.getBoundingClientRect().width/4"
        )
        widths.append((width as? NSNumber)?.doubleValue ?? 0)
      }
      print("示範書庫 直向與橫向字寬 \(widths)")
      #expect(widths.allSatisfy { abs($0 - 17) < 0.5 }, "\(widths)")
      await session.close()
    }

    // ---------- 跟讀 ----------
    static let spoken = [
      "天剛亮，漁港的石階還留著昨夜的雨水。", "第一艘小船靠岸，船尾拖著一串銀色的水花。", "穿著藍雨衣的阿姨，提著兩個空竹籃走來。",
      "燈塔旁的早餐店開始煎蛋，香味飄過了馬路。", "一隻花貓蹲在門口，耐心看著來往的人。", "遠處有人朝我揮手，原來是老同學。",
    ]
    // 兩章各三句，句子之間隔著沒有聲音的長段落，一個畫面只放得下一句。
    func talking() async throws -> (LibraryStore, ReaderSession, FakePlayer) {
      func page(_ from: Int) -> String {
        (from..<from + 3).map { i in
          "<p class='say'>\(Self.spoken[i])</p>" + String(repeating: "<p>（圖說）</p>", count: 14)
        }.joined()
      }
      await server.set(spoken: Self.spoken, pages: ["/api/doc/a/0": page(0), "/api/doc/a/2": page(3)])
      await server.set(books: ["a": 3])
      await server.set(voiced: ["a"])
      await server.set(ids: ["a"])
      let fake = FakePlayer()
      let s = f.store(player: fake)
      s.fetch = { [server] in try await server.get($0) }
      await s.refresh()
      let session = try await s.openReader("a")
      await wait { s.items[0].text == .complete }
      await show(session)
      return (s, session, fake)
    }
    // 在「正在聽」答「跳過去」，可是那一章的文字抓不到：聲音先過去，不可以一直重問。
    @Test func soundJumpDoesNotWaitForText() async throws {
      await server.set(spoken: Self.spoken, pages: [:])
      await server.set(books: ["a": 3])
      await server.set(voiced: ["a"])
      await server.set(ids: ["a"], status: ["/doc/a/2": 503])
      let fake = FakePlayer()
      let s = f.store(player: fake)
      s.fetch = { [server] in try await server.get($0) }
      await s.refresh()
      let session = try await s.openReader("a")
      await show(session)
      s.playback.play("a")
      await wait { s.playback.phase == .playing }
      s.update("a") { $0.conflict = Position(ch: 2, cue: 4, sec: 40, all: 0.67, at: 5_000_000_000_000) }
      #expect(s.playback.conflict != nil)
      s.playback.resolve(.there)
      await wait { s.playback.conflict == nil }
      #expect(s.playback.conflict == nil && session.conflict == nil && s.playback.elapsed == 40)
      await wait { await self.notice(session).contains("還沒存進手機") }
      await session.close()
    }
    // 畫面上看得到哪一句
    func seen(_ session: ReaderSession) async -> String {
      await js(session, "const h=document.querySelector('main').getBoundingClientRect();return [...document.querySelectorAll('p.say')].filter(p=>{const r=p.getBoundingClientRect();return r.bottom>h.top+8&&r.top<h.bottom-8}).map(p=>p.textContent).join('|')") as? String ?? ""
    }
    func lit(_ session: ReaderSession) async -> String {
      await js(session, "const h=CSS.highlights.get('now'),t=document.querySelector('#now');return h&&!t.hidden?[...h].map(r=>r.toString()).join('|'):''") as? String ?? ""
    }
    @Test func followsTheVoiceAcrossChapters() async throws {
      let (s, session, fake) = try await talking(), p = s.playback
      #expect(await lit(session) == "")
      p.play("a")
      await wait { p.phase == .playing }
      await wait { await lit(session).contains("漁港的石階") }
      fake.run(11)
      await wait { await seen(session).contains("第一艘小船") }
      #expect(await lit(session).contains("第一艘小船"))
      #expect(!session.isAway)
      fake.run(20)
      await wait { await seen(session).contains("燈塔旁") }
      #expect(session.chapter == 2)
      #expect(!session.isAway)
      // 程式自己捲的不算閱讀，進度只有播放器寫的。
      try await Task.sleep(for: .milliseconds(1200))
      p.toggle()
      #expect(s.records["a"]?.local?.sec == 31 && s.records["a"]?.local?.cue == 3)
      #expect(await lit(session).contains("燈塔旁"))  // 暫停時記號還在
      p.stop()
      await wait { await lit(session) == "" }
      await session.close()
    }
    @Test func scrollingAwayStopsFollowingUntilAsked() async throws {
      let (s, session, fake) = try await talking(), p = s.playback
      p.play("a")
      await wait { p.phase == .playing }
      await wait { await lit(session).contains("漁港的石階") }
      try await Task.sleep(for: .milliseconds(1000))
      await scroll(session, 5000)
      await wait { session.isAway }
      let place = await js(session, "return document.querySelector('main').scrollTop") as? Double
      fake.run(11)
      try await Task.sleep(for: .milliseconds(1800))
      // 唸到下一句，不可以把畫面搶走。
      #expect(await js(session, "return document.querySelector('main').scrollTop") as? Double == place)
      #expect(session.isAway)
      #expect(s.records["a"]?.local?.sec ?? 0 < 12)  // 捲動沒有改到聲音的進度
      session.backToSpeaking()
      await wait { await seen(session).contains("第一艘小船") }
      await wait { !session.isAway }
      fake.run(10)
      await wait { await seen(session).contains("穿著藍雨衣") }
      await session.close()
    }
    // 只撥了一點點，那句還看得到：手停了接著跟。
    @Test func nudgingKeepsFollowing() async throws {
      let (s, session, fake) = try await talking(), p = s.playback
      p.play("a")
      await wait { p.phase == .playing }
      await wait { await lit(session).contains("漁港的石階") }
      try await Task.sleep(for: .milliseconds(1000))
      _ = await js(session, "document.querySelector('p.say').scrollIntoView();const h=document.querySelector('main');h.scrollTop=Math.max(0,h.scrollTop-40)+3")
      try await Task.sleep(for: .milliseconds(200))
      #expect(!session.isAway)
      fake.run(11)
      await wait { await seen(session).contains("第一艘小船") }
      #expect(!session.isAway)
      await session.close()
    }
    // 跟讀到一半轉橫、放大字：還是停在正在唸的句子，也還在跟。
    @Test func turningWhileFollowingKeepsTheSentence() async throws {
      let (s, session, fake) = try await talking(), p = s.playback
      p.play("a")
      await wait { p.phase == .playing }
      fake.run(21)
      await wait { await seen(session).contains("穿著藍雨衣") }
      try await Task.sleep(for: .milliseconds(1000))
      session.webView.frame = CGRect(x: 0, y: 0, width: 700, height: 390)
      try await Task.sleep(for: .milliseconds(600))
      #expect(await seen(session).contains("穿著藍雨衣"))
      #expect(!session.isAway)
      var style = ReaderStyle()
      style.fontSize = 28
      session.apply(style)
      try await Task.sleep(for: .milliseconds(600))
      #expect(await seen(session).contains("穿著藍雨衣"))
      #expect(!session.isAway)
      fake.run(10)
      await wait { await seen(session).contains("燈塔旁") }
      #expect(session.chapter == 2)
      await session.close()
    }
    // 使用者跳到別處：捲走了也要帶過去。
    @Test func seekingBringsTheReaderAlong() async throws {
      let (s, session, _) = try await talking(), p = s.playback
      p.play("a")
      await wait { p.phase == .playing }
      await scroll(session, 5000)
      await wait { session.isAway }
      p.seek(55)
      await wait { await seen(session).contains("遠處有人") }
      #expect(session.chapter == 2)
      await wait { !session.isAway }
      await session.close()
    }
    // 正在播時打開全文：停在正在唸的句子。
    @Test func openingWhilePlayingLandsOnTheSentence() async throws {
      let (s, first, fake) = try await talking(), p = s.playback
      await first.close()
      p.play("a")
      await wait { p.phase == .playing }
      fake.run(45)
      #expect(p.cue(at: p.elapsed)?.id == 4)
      let session = try await s.openReader("a")
      await show(session)
      await wait { await seen(session).contains("一隻花貓") }
      #expect(session.chapter == 2)
      await wait { await lit(session).contains("一隻花貓") }
      await session.close()
    }
    @Test func tappingASentenceTellsTheSecond() async throws {
      let (s, session, _) = try await talking(), p = s.playback
      var got = [Double](), blanks = 0
      session.onPassage = { got.append($0) }
      session.onTap = { if $0 == .blank { blanks += 1 } }
      let tap = { (x: String, y: String) in
        "const p=document.querySelectorAll('p.say')[1];p.scrollIntoView();const r=p.getBoundingClientRect();const x=\(x),y=\(y);document.elementFromPoint(x,y).dispatchEvent(new MouseEvent('click',{bubbles:true,cancelable:true,clientX:x,clientY:y}))"
      }
      _ = await js(session, tap("r.left+30", "r.top+8"))
      await wait { !got.isEmpty }
      #expect(got == [10] && blanks == 0)
      _ = await js(session, tap("2", "r.top+8"))  // 邊緣空白：叫出上下列
      await wait { blanks == 1 }
      #expect(got == [10])
      p.play("a", at: got[0])
      await wait { await lit(session).contains("第一艘小船") }
      await session.close()
    }
    // 暫停時讀到別處：聲音跟過去，按播放從那裡唸。
    @Test func readingWhilePausedMovesTheVoice() async throws {
      let (s, session, fake) = try await talking(), p = s.playback
      p.play("a")
      await wait { p.phase == .playing }
      fake.run(2)
      p.toggle()
      await scroll(session, 5000)
      await wait { p.elapsed == 20 }
      #expect(p.phase == .paused && !session.isAway)
      #expect(s.records["a"]?.local?.cue == 2)
      let y = await js(session, "return document.querySelector('main').scrollTop") as? Double
      try await Task.sleep(for: .milliseconds(500))
      #expect(await js(session, "return document.querySelector('main').scrollTop") as? Double == y)
      await session.close()
    }

    // 書只存了一部分：沒存的章不留白頁，說清楚，有網路再試就到。
    func halfBook() async throws -> (LibraryStore, ReaderSession) {
      await server.set(books: ["a": 6])
      await server.set(ids: ["a"])
      let s = await store()
      s.update("a") { $0.local = Position(ch: 2, frac: 0, all: 0.33, at: 100) }
      await server.set(down: (0..<6).filter { $0 != 2 }.reduce(into: []) { $0.insert("/doc/a/\($1)") })
      let session = try await s.openReader("a")
      await show(session)
      #expect(session.chapter == 2 && s.items[0].text == .partial)
      return (s, session)
    }
    func page(_ session: ReaderSession) async -> String {
      await js(session, "return document.querySelector('.bk').innerText") as? String ?? ""
    }
    func notice(_ session: ReaderSession) async -> String {
      await js(session, "const n=document.querySelector('#note');return n.hidden?'':n.innerText") as? String
        ?? ""
    }
    @Test func missingChapterOfflineExplainsAndRetries() async throws {
      let (s, session) = try await halfBook()
      session.go(chapter: 4)
      await wait { await notice(session).contains("還沒存進手機") }
      #expect(await notice(session).contains("「第4章」"))
      #expect(await page(session).contains("這是第2章"))
      #expect(session.chapter == 2)
      // 留在原來那章仍可以讀、記得住位置。
      await scroll(session, 2000)
      await wait { (s.records["a"]?.local?.at ?? 0) > 100 }
      #expect(s.records["a"]?.local?.ch == 2)
      await server.set(down: [])
      _ = await js(session, "document.querySelector('#note [data-act=again]').click()")
      await wait { session.chapter == 4 }
      #expect(await page(session).contains("這是第4章"))
      #expect(await notice(session) == "")
      await session.close()
      #expect(s.records["a"]?.local?.ch == 4)
    }
    // 讀到章尾附近會先去抓隔壁章。沒網路時不可以提早說離線，真的翻過去才說。
    @Test func fetchingAheadOfflineStaysQuietUntilTurned() async throws {
      let (s, session) = try await halfBook()
      let asked = Mutex(0)
      s.fetch = { [server] path in
        if path.contains("/doc/a/") { asked.withLock { $0 += 1 }; throw URLError(.notConnectedToInternet) }
        return try await server.get(path)
      }
      #expect(s.status.link == .online)
      session.apply(style("sans", pages: true))
      await wait { asked.withLock { $0 } > 0 }
      try await Task.sleep(for: .milliseconds(500))
      #expect(s.status.link == .online)
      #expect(await notice(session) == "")
      _ = await js(session, "document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:20,clientY:300,bubbles:true}))")
      await wait { await notice(session).contains("還沒存進手機") }
      await wait { s.status.link == .offline }
      #expect(session.chapter == 2)
      await session.close()
    }
    @Test func slowChapterSaysSoThenOpens() async throws {
      let (_, session) = try await halfBook()
      await server.set(down: [])
      await server.hold("/doc/a/5")
      session.go(chapter: 5)
      await wait { await notice(session).contains("正在抓這一章") }
      #expect(await page(session).contains("這是第2章"))
      // 等的時候改去別章，之後晚到的不可以把畫面搶走。
      session.go(chapter: 3)
      await wait { session.chapter == 3 }
      await server.release()
      try await Task.sleep(for: .milliseconds(300))
      #expect(await page(session).contains("這是第3章"))
      #expect(await notice(session) == "")
      await session.close()
    }
    // 按「跳過去」，那一章還沒存、伺服器又慢：馬上看得出在抓。
    @Test func slowJumpSaysSoAtOnce() async throws {
      let (s, session) = try await halfBook()
      await server.set(down: [])
      await server.hold("/doc/a/5")
      s.update("a") { $0.conflict = Position(ch: 5, all: 0.9, at: 200) }
      s.patience = .milliseconds(1500)
      let start = ContinuousClock.now
      session.resolve(.there)
      await wait { await notice(session).contains("正在抓這一章") }
      #expect(ContinuousClock.now - start < .seconds(1))
      await wait { await notice(session).contains("還沒存進手機") }  // 等太久就換成說明
      #expect(session.conflict != nil && session.chapter == 2)
      session.resolve(.there)
      await wait { await notice(session).contains("正在抓這一章") }
      await server.release()
      await wait { session.chapter == 5 }
      await wait { await notice(session) == "" && session.conflict == nil }
      await session.close()
    }
    @Test func brokenChapterSaysItCannotOpen() async throws {
      let (_, session) = try await halfBook()
      await server.set(status: ["/doc/a/0": 404], down: [])
      session.go(chapter: 0)
      await wait { await notice(session).contains("打不開") }
      #expect(session.chapter == 2)
      await session.close()
    }
    // 一打開就停在沒有本文的那一章：看得到說明，別章照樣翻得到。樣式檔缺了也不可以卡住。
    @Test func openingAtAMissingChapterStillOpensTheBook() async throws {
      await server.set(books: ["a": 4])
      await server.set(ids: ["a"], status: ["/api/css/": 404])
      await server.set(spoken: [], pages: ["/api/doc/a/2": ""])
      let s = await store()
      s.update("a") { $0.local = Position(ch: 2, off: 30, all: 0.6, at: 200) }
      let session = try await s.openReader("a")
      await show(session)
      let words = await js(session, "return document.querySelector('article').textContent") as? String
      #expect(words == "這一章的內容打不開。")
      await wait { s.items.first { $0.id == "a" }?.text == .complete }
      session.go(chapter: 3)
      await wait { session.chapter == 3 }
      let next = await js(session, "return document.querySelector('article').textContent") as? String
      #expect(next?.contains("這是第3章") == true)
      // 翻回缺的那一章：留在原處並說明
      session.go(chapter: 2)
      await wait { await notice(session).contains("打不開") || session.chapter == 2 }
      await session.close()
    }
    // 單欄換章：滑動停在最後一格時的畫面，跟停下後一模一樣；那一章的樣式檔只管那一章。
    @Test(arguments: [0, 2]) func turningToAnotherChapterDoesNotJump(_ from: Int) async throws {
      let html = (0..<30).map { "<p>樣式章第\($0)段，清晨的河岸有鳥兒飛過。</p>" }.joined()
      await server.set(books: ["a": 3])
      await server.set(ids: ["a"])
      await server.set(raw: [
        "/api/doc/a/1": #"{"html":"\#(html)","styles":["/api/css/a/one.css"],"inline":"","bodyClass":""}"#,
        "/api/css/a/one.css": ".bk p{margin:0 0 31px;text-indent:3em}",
      ])
      let s = await store()
      s.update("a") { $0.local = Position(ch: from, frac: from == 0 ? 1 : 0, all: 0.5, at: 100) }
      let session = try await s.openReader("a")
      session.apply(style("sans", pages: true))
      await show(session)
      try await Task.sleep(for: .milliseconds(600))
      let indent = "const p=document.querySelector('main p');return getComputedStyle(p).textIndent"
      #expect(await js(session, indent) as? String == "0px")
      _ = await js(
        session,
        "document.querySelector('main').dispatchEvent(new MouseEvent('click',{clientX:\(from == 0 ? 370 : 20),clientY:300,bubbles:true}));window.held=document.getAnimations();for(const a of held){a.pause();a.currentTime=a.effect.getTiming().duration}"
      )
      #expect(await js(session, "return held.length") as? Int == 2)
      #expect(await js(session, indent) as? String == "0px")  // 滑動中，原來那章不可以被改到
      try await Task.sleep(for: .milliseconds(300))
      let last = try await session.webView.takeSnapshot(configuration: nil).pngData()
      _ = await js(session, "for(const a of held)a.finish()")
      await wait { session.chapter == 1 }
      try await Task.sleep(for: .milliseconds(500))
      let after = try await session.webView.takeSnapshot(configuration: nil).pngData()
      #expect(last == after)
      #expect(await js(session, indent) as? String == "51px")
      #expect(await js(session, "return document.querySelector('main').innerText") as? String != "")
      await session.close()
    }
    @Test func choosingThereWaitsForTheMissingChapter() async throws {
      let (s, session) = try await halfBook()
      s.update("a") { $0.conflict = Position(ch: 5, all: 0.9, at: 200) }
      session.resolve(.there)
      await wait { await notice(session).contains("還沒存進手機") }
      #expect(session.conflict?.chapter == 5 && session.chapter == 2)
      #expect(s.records["a"]?.local?.ch == 2)
      await server.set(down: [])
      session.resolve(.there)
      await wait { session.chapter == 5 }
      #expect(session.conflict == nil)
      await session.close()
    }

    // 真實規模（Tools/demo/scale.mjs）：全部存好後斷線，從資料夾重開，逐篇打開看有沒有字。
    @Test func everyScaledItemOpensOffline() async throws {
      guard let port = ProcessInfo.processInfo.environment["TANDEM_SCALE_PORT"].flatMap(Int.init) else { return }
      let env = TandemEnvironment(
        baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false)
      let first = LibraryStore(environment: env)
      first.wifi = true
      _ = await first.backgroundUpdate()
      for item in first.items where item.text != .complete { await first.cache(item.id) }
      let s = LibraryStore(environment: env)
      s.fetch = { _ in throw URLError(.notConnectedToInternet) }
      await s.refresh()
      var bad = [String](), slow = [Double](), when = [(Double, String)]()
      for item in s.items {
        let start = Date()
        guard let session = try? await s.openReader(item.id) else {
          bad.append(item.id + " 打不開")
          continue
        }
        window.isHidden = false
        session.webView.frame = window.bounds
        window.addSubview(session.webView)
        // 最多等一分鐘，分清楚是慢還是真的開不了。
        for _ in 0..<6000 where !session.isReady && session.failure == nil { try await Task.sleep(for: .milliseconds(10)) }
        slow.append(Date().timeIntervalSince(start))
        when.append((slow.last!, "\(item.id) \(start.formatted(date: .omitted, time: .standard))"))
        guard session.isReady else {
          bad.append("\(item.id) 一直沒出來 \(String(describing: session.failure))")
          continue
        }
        let length = await js(session, "return document.querySelector('.bk').innerText.length") as? Int ?? 0
        if length <= 50 || session.chapters.count != item.chapters { bad.append("\(item.id) 內文 \(length) 字") }
        session.webView.removeFromSuperview()
        await session.close()
      }
      slow.sort()
      for (seconds, name) in when.sorted(by: { $0.0 > $1.0 }).prefix(8) { print("示範書庫最慢 \(seconds) 秒 \(name)") }
      print("示範書庫超過三秒的有 \(slow.filter { $0 > 3 }.count) 篇")
      print("示範書庫放大版 \(s.items.count) 項離線逐篇開，有問題 \(bad.count)；一般 \(slow[slow.count / 2]) 秒，最慢 \(slow.last!) 秒")
      #expect(s.items.count == first.items.count && s.items.count > 1200 && bad.isEmpty, "\(bad.prefix(5))")
    }

    // 真的示範書庫：同步後斷線，每一項都要打得開、有字。
    @Test func everyDemoItemOpensOffline() async throws {
      guard let port = ProcessInfo.processInfo.environment["TANDEM_DEMO_TEST_PORT"].flatMap(Int.init)
      else { return }
      let s = LibraryStore(
        environment: .init(
          baseURL: URL(string: "http://127.0.0.1:\(port)")!, root: f.root, allowsWrites: false))
      await s.refresh()
      await s.settle()
      for item in s.items where item.text != .complete { await s.cache(item.id) }
      s.fetch = { _ in throw URLError(.notConnectedToInternet) }
      #expect(s.items.count >= 30)
      var slowest = 0.0
      var reopened = 0
      for item in s.items {
        let start = Date()
        let session = try await s.openReader(item.id)
        await show(session)
        slowest = max(slowest, Date().timeIntervalSince(start))
        let length = await js(session, "return document.querySelector('.bk').innerText.length") as? Int
        #expect((length ?? 0) > 50, "\(item.title)")
        #expect(session.chapters.count == item.chapters)
        if item.kind == .epub {
          let last = session.chapters.count - 1
          session.go(chapter: last)
          await wait { session.chapter == last }
          #expect(session.overall > 0.3)
          await wait { s.records[item.id]?.local?.ch == last }
        }
        // 捲到四成，關掉，重開要在同一處。直排是往左捲。
        let long = await js(
          session,
          "const h=document.querySelector('main'),x=h.scrollWidth-h.clientWidth,y=h.scrollHeight-h.clientHeight;if(document.body.dataset.flow==='vrl')h.scrollLeft=-x*.4;else h.scrollTop=y*.4;return Math.max(x,y)>200"
        )
        if long as? Bool == true {
          let before = s.records[item.id]?.local
          await wait { s.records[item.id]?.local != before && s.records[item.id]?.local != nil }
          let saved = s.records[item.id]?.local
          session.webView.removeFromSuperview()
          await session.close()
          let again = try await s.openReader(item.id)
          await show(again)
          #expect(again.chapter == saved?.ch)
          let now = await js(again, "return reader.currentPos().off") as? Int ?? -999
          #expect(abs(now - (saved?.off ?? 0)) <= 30, "\(item.title) \(now) \(saved?.off ?? -1)")
          again.webView.removeFromSuperview()
          await again.close()
          reopened += 1
        } else {
          session.webView.removeFromSuperview()
          await session.close()
        }
      }
      print("示範書庫 \(s.items.count) 項離線全開，最慢 \(slowest) 秒；\(reopened) 項夠長，重開回到原位")
    }
  }

// 放在最後：前面多開幾次文章，crashedPageComesBackToTheSamePlace 就弄不死網頁程序（原版也會）。
// 模擬器借得到 Mac 的明體與楷體，看起來正常不算數，要證明畫字的是我們附的檔。
extension WebViewTests {
  nonisolated static let fonts = [("serif", "Noto Serif TC"), ("kai", "LXGW WenKai TC")]
  func style(_ font: String, pages: Bool = false) -> ReaderStyle {
    var style = ReaderStyle()
    style.typography.font = font
    style.typography.layout = pages ? "pages" : "scroll"
    return style
  }
  // 英文的字寬每套字體不同，換字體一定會重排。
  var mixed: String {
    (0..<120).map { "<p id='p\($0)'>第\($0)段 \(String(repeating: "The quick brown fox jumps over the lazy dog and 清晨的河岸 wakes up with a quiet murmur. ", count: $0 % 4 + 1))</p>" }.joined()
  }
  // 沒有錯就回空字串。把附的檔另外用一個名字載進來，跟內文實際用的字一點一點比。
  func wrong(_ session: ReaderSession, _ family: String) async -> String {
    await js(session, """
      const family='\(family)',clean=s=>s.replace(/['"]/g,'')
      const used=getComputedStyle(document.querySelector('#p0')).fontFamily
      if(clean(used.split(',')[0])!==family)return '排第一的不是附的字體：'+used
      const rules=[...document.styleSheets].flatMap(s=>[...s.cssRules]).filter(r=>r instanceof CSSFontFaceRule&&clean(r.style.getPropertyValue('font-family'))===family)
      if(!rules.length)return '沒有附字體檔'
      if(rules.some(r=>r.cssText.includes('local(')))return '會借用裝置上的字體'
      document.body.offsetHeight  // 先排版，字體檔才會開始載
      await document.fonts.ready
      const faces=[...document.fonts].filter(f=>clean(f.family)===family)
      if(!faces.some(f=>f.status==='loaded'))return '字體檔沒有載入'
      if(faces.some(f=>f.status==='error'))return '有字體檔載入失敗'
      const draw=(font,c)=>{
        const x=Object.assign(document.createElement('canvas'),{width:80,height:80}).getContext('2d')
        x.font='60px '+font
        x.fillText(c,8,62)
        return x.getImageData(0,0,80,80).data.join()
      }
      for(const c of ['第','清','g']){
        const n=c.codePointAt(0)
        const rule=rules.find(r=>r.style.getPropertyValue('unicode-range').split(',').some(p=>{
          const [a,b]=p.trim().slice(2).split('-').map(v=>parseInt(v,16))
          return n>=a&&n<=(b||a)
        }))
        const url=rule?.cssText.match(/url\\("?([^")]+)/)?.[1]
        if(!url)return '沒有「'+c+'」的字體檔'
        const probe=new FontFace('probe'+n,'url('+new URL(url,rule.parentStyleSheet.href)+')')
        document.fonts.add(await probe.load())
        const ours=draw('probe'+n,c)
        document.fonts.delete(probe)
        if(draw(used,c)!==ours)return '「'+c+'」不是用附的檔畫的'
        if(draw('"PingFang TC"',c)===ours)return '「'+c+'」跟黑體一樣，量法沒有用'
      }
      return ''
      """) as? String ?? "沒有結果"
  }

  @Test(arguments: fonts) func bundledFontDrawsTheText(_ font: String, _ family: String) async throws {
    let s = await store(mixed)
    // 打開前就選好
    let first = try await s.openReader("a")
    first.apply(style(font))
    await show(first)
    let early = await wrong(first, family)
    #expect(early == "")
    await first.close()
    // 打開後才換
    let second = try await s.openReader("a")
    second.apply(style("sans"))
    await show(second)
    second.apply(style(font))
    await wait { await js(second, "return document.body.dataset.font") as? String == font }
    let switched = await wrong(second, family)
    #expect(switched == "")
    await second.close()
  }

  // 字體晚到會重排：翻頁的遮罩、位置要跟字體早就在的時候一樣。
  @Test(arguments: fonts) func lateFontKeepsThePage(_ font: String, _ family: String) async throws {
    let s = await store(mixed)
    let session = try await s.openReader("a")
    session.apply(style("sans", pages: true))
    await show(session)
    await scroll(session, 4000)
    await wait { s.records["a"]?.local != nil }
    let place = await top(session)
    let state = "document.body.offsetHeight;await document.fonts.ready;await new Promise(d=>setTimeout(d,400));const m=document.querySelector('main');return [m.scrollHeight,m.scrollTop,document.querySelector('article').style.clipPath].join(' ')"
    let before = (await js(session, state) as? String)?.split(separator: " ").first
    session.apply(style(font, pages: true))
    let late = await js(session, state) as? String
    // 明體的英文比較寬，頁數真的變了，這個測試才有意義。楷體剛好跟黑體差不多寬。
    if font == "serif" { #expect(late?.split(separator: " ").first != before) }
    #expect(abs(await top(session) - place) <= 1)
    // 字體都在了，用同樣的設定再排一次，結果要一模一樣。
    var other = style(font, pages: true)
    other.lineHeight = 2
    session.apply(other)
    session.apply(style(font, pages: true))
    let again = await js(session, state) as? String
    #expect(again == late)
    let problem = await wrong(session, family)
    #expect(problem == "")
    await session.close()
  }
}
#endif

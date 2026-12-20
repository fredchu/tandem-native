import Foundation
import Observation
import WebKit

struct WeakReader { weak var session: ReaderSession? }

@MainActor @Observable
public final class ReaderSession {
  public let item: LibraryItem
  public let chapters: [Chapter]
  public private(set) var chapter = 0
  public private(set) var overall = 0.0
  public private(set) var remaining: TimeInterval = 0
  public private(set) var conflict: RemotePosition?
  public private(set) var missingImages = 0
  /// 伺服器上就沒有內文的章數。放「有 N 章沒有內文」。
  public private(set) var missingChapters = 0
  public private(set) var isReady = false
  public private(set) var failure: ReaderError?
  public let webView: WKWebView
  public var onSelection: (@MainActor (ReaderSelection, SelectionAction) -> Void)?
  var placements = [String: Int]()
  public var onMarkTap: (@MainActor (ReaderMark) -> Void)?
  /// 正在唸的句子不在畫面上，也沒有在跟。這時放「回到正在唸的地方」。
  public private(set) var isAway = false
  /// 輕點了有聲音的段落，帶那一句的開始秒數。放「從這段開始唸」，按了就叫 `playback.play(id, at:)`。
  public var onPassage: (@MainActor (Double) -> Void)?
  public var onTap: (@MainActor (ReaderTap) -> Void)?
  public var onScroll: (@MainActor (ReaderScroll) -> Void)?

  // 開啟時準備好的東西，之後不變。
  struct Book: Sendable {
    var detail: Detail
    var itemData: Data, marksData: Data
    var content: Content
  }
  @ObservationIgnored var store: LibraryStore?
  @ObservationIgnored private var book: Book?
  @ObservationIgnored private var local: LocalReader?
  @ObservationIgnored private var style: ReaderStyle?
  @ObservationIgnored private var troubles: [Int: Trouble] = [:]  // 每章上次為什麼沒抓到
  @ObservationIgnored private var asked: (script: String, arguments: [String: Any])?
  @ObservationIgnored private var position: Position?  // 最後一次量得到的位置；重新載入也回到這裡
  private struct FailedSave { let local: Position? }
  @ObservationIgnored private var failedSave: FailedSave?
  @ObservationIgnored private var moved = false  // 使用者真的讀過，還沒存
  // 畫面停在伺服器那一筆時，它的時間。之後才知道的更新位置，要等畫面真的移過去才算看過。
  @ObservationIgnored private(set) var seen: Int64 = 0
  @ObservationIgnored private var late: Position?  // 內文還沒好就問到的位置，好了再去
  @ObservationIgnored private var trips = 0  // 使用者要求去別處的次數
  @ObservationIgnored private var lastPush = Date.distantPast
  @ObservationIgnored private var watchdog: Task<Void, Never>?
  @ObservationIgnored private var attempts = 0
  @ObservationIgnored private var closed = false
  @ObservationIgnored private var documentLength = 0
  @ObservationIgnored private var rest = Set<Int>()  // 不在手機裡的章

  init(item: LibraryItem, chapters: [Chapter], webView: WKWebView) {
    self.item = item
    self.chapters = chapters
    self.webView = webView
  }

  convenience init(store: LibraryStore, root: URL, row: Record, item: LibraryItem, book: Book) {
    let spare = store.takeSpareReader()
    let local = spare?.local ?? LocalReader(root: root)
    local.use(book.content)
    self.init(
      item: item,
      chapters: book.detail.chapters.enumerated().map { i, c in
        Chapter(index: i, title: c.title, subs: (c.subs ?? []).map { .init(id: $0.id, title: $0.title) })
      },
      webView: spare?.view ?? local.makeView())
    self.store = store
    (webView as? MarkWebView)?.readerSession = self
    self.book = book
    self.local = local
    store.prepareMarks(item.id, book)
    store.hold(book.content.folder)
    store.readers[item.id] = WeakReader(session: self)
    // 書目只給摘要。內容檔裡若是同一筆，用它的完整位置。
    let remote = row.entry.progress
    let full = book.detail.progress?.at == remote?.at ? book.detail.progress : nil
    position = complete(row.local ?? (remote?.off == nil ? full ?? remote : remote))
    // 只有句號時還不知道找不找得到那一句，等 refine 跳過才算。
    if row.local == nil, let position, position.off != nil || position.frac != nil { seen = remote?.at ?? 0 }
    if let here = store.playback.place(in: item.id) { position = here }  // 正在播：直接開在正在唸的句子
    chapter = min(max(0, position?.ch ?? 0), max(0, chapters.count - 1))
    show(overall: position?.all ?? 0)
    refresh(row)
    local.loaded = { [weak self] in self?.begin() }
    local.received = { [weak self] in self?.receive($0) }
    local.terminated = { [weak self] in self?.loadPage() }
    local.fetchChapter = { [weak self] in await self?.bring($0, quiet: true) ?? .cancelled }
    loadPage(prepared: spare != nil)
  }

  // 程序終止與逾時共用兩次機會，直到 reader.start 完成才算成功。
  private func loadPage(prepared: Bool = false) {
    guard !closed, failure == nil, let local, let store else { return }
    isReady = false
    watchdog?.cancel()
    guard attempts < 2 else {
      failure = .stuck
      return
    }
    attempts += 1
    watchdog = Task { [weak self, patience = store.patience] in
      var remaining = patience
      while remaining > .zero {
        let step = min(remaining, .milliseconds(100))
        do { try await Task.sleep(for: step) } catch { return }
        guard !Task.isCancelled, let self else { return }
        #if os(iOS)
          // 背景播放時工作仍可能繼續執行，暫停期間也不能扣掉整段時間。
          if webView.window?.windowScene?.activationState == .background { continue }
        #endif
        remaining -= step
      }
      if !Task.isCancelled { self?.loadPage() }
    }
    if prepared { useSpare(local) }
    else if let loadPage = store.loadPage { loadPage(webView, local) }
    else { local.load(webView) }
  }

  // 預先備好的頁面：先確定網頁程式還活著，再等它放上畫面、拿到外觀才排字。
  // 網頁程式死了不一定會通知，問了沒回就當場重新載入，不要等到逾時。
  private func useSpare(_ local: LocalReader) {
    let attempt = attempts
    var alive = false
    local.loaded = nil
    Task { [webView] in
      alive = (try? await webView.callAsyncJavaScript("return typeof reader", contentWorld: .page)) as? String == "object"
    }
    Task { [weak self] in
      for _ in 0..<50 {
        guard let self, !closed, attempts == attempt else { return }
        if alive, style != nil, webView.window != nil, !webView.bounds.isEmpty { break }
        try? await Task.sleep(for: .milliseconds(10))
      }
      guard let self, !closed, attempts == attempt else { return }
      local.loaded = { [weak self] in self?.begin() }
      if alive { begin(early: true) } else { local.load(webView) }
    }
  }

  isolated deinit {
    watchdog?.cancel()
    if !closed, let book { store?.release(book.content.folder) }
  }

  public func apply(_ style: ReaderStyle) {
    guard style != self.style else { return }
    self.style = style
    if isReady { call("reader.apply(style)", ["style": json(style)]) }
  }

  public func go(chapter: Int, anchor: String? = nil) {
    guard chapters.indices.contains(chapter) else { return }
    ask("await reader.jump(n, null, anchor)", ["n": chapter, "anchor": anchor ?? NSNull()])
  }

  /// 捲回正在唸的句子，接著跟。
  public func backToSpeaking() { ask("await reader.back()", [:]) }
  // 聲音唸到第幾句。force：使用者剛跳到那裡，一定要帶他過去。
  func speak(_ cue: Int?, playing: Bool, force: Bool) {
    guard isReady else { return }
    call("await reader.listen(cue, playing, force)", ["cue": cue ?? -1, "playing": playing, "force": force])
  }

  public func resolve(_ choice: ConflictChoice) {
    guard let store, let remote = store.records[id]?.conflict else { return }
    if choice == .there, lacks(remote.ch) {
      // 那一章還沒存：抓到了才跳。抓不到就留著詢問，不動兩邊的進度。
      call("reader.fetching()", [:])  // 馬上說在抓，不然等的時候像沒反應
      Task {
        let trouble = await bring(remote.ch)
        guard !closed else { return }
        if trouble == nil, !lacks(remote.ch) {
          resolve(.there)
        } else {
          call("reader.absent(n, broken)", ["n": remote.ch, "broken": trouble == .content])
        }
      }
      return
    }
    store.choose(id, choice)
    if choice == .there, let target = complete(remote) {
      position = target
      moved = false
      chapter = min(max(0, target.ch), max(0, chapters.count - 1))
      show(overall: target.all ?? 0)
      // 書目給的位置只到百分比，到了之後要把量到的字記下來。
      ask(
        "await reader.jump(pos.ch, pos, null, mark)",
        ["pos": json(target), "mark": remote.off == nil])
    }
    Task { await store.flush() }
  }

  /// 存最後位置並放開檔案。畫面離開時呼叫一次，之後這個工作階段不再記錄進度。不等網路。
  public func close() async {
    guard !closed, let store else { return }
    watchdog?.cancel()
    local?.terminated = nil
    local?.loaded = nil
    // 剛捲完就離開時，再量一次。畫面已經拆掉就用最後量得到的位置。
    if moved, isReady, webView.window != nil, webView.bounds.width > 0, webView.bounds.height > 0 {
      await measure()
      guard !closed else { return }
    }
    save()
    closed = true
    local?.received = nil
    webView.configuration.userContentController.removeScriptMessageHandler(forName: "reader")
    if let book { store.release(book.content.folder) }
    Task { await store.flush() }
  }

  // ---------- 內部 ----------

  // 讀到一半換版時，進度記到新的那一項。
  private var id: String { store?.currentID(for: item.id) ?? item.id }

  private func lacks(_ n: Int) -> Bool { rest.contains(n) }
  var lacksRemote: Bool { store?.records[id]?.conflict.map { lacks($0.ch) } ?? false }
  // 把還沒存的一章抓進手機。網頁要那一章時也走這裡，網頁自己不連網。
  // 網頁會先去抓隔壁章。抓不到先記著，等網頁說人真的要去那章，才改連線狀況。
  private func bring(_ n: Int, quiet: Bool = false) async -> Trouble? {
    guard let store else { return .cancelled }
    let trouble = await store.attempt { [item] in await store.chapter(item.id, n, urgent: true) }
    troubles[n] = trouble
    if !quiet { store.judgeSingle(trouble) }
    return trouble
  }

  private func begin(early: Bool = false) {
    guard let book else { return }
    var arguments: [String: Any] = [
      "marks": json(store?.marksForPage(item.id) ?? []), "pos": position.map(json) ?? NSNull(),
      "style": style.map(json) ?? NSNull(), "early": early,
    ]
    let conversion = store?.s2t(for: item.id) ?? item.simplified
    arguments["item"] = readerItem(book.itemData, conversion)
    let sent = style
    let attempt = attempts
    Task { [weak self, webView] in
      do {
        _ = try await webView.callAsyncJavaScript(
          "await reader.start(item, marks, pos, style, early)", arguments: arguments,
          contentWorld: .page)
        guard let self, !closed, attempts == attempt else { return }
        watchdog?.cancel()
        attempts = 0
        if failure == .stuck { failure = nil }
        isReady = true
        #if os(iOS)
          // 拿焦點會順便載鍵盤，會卡住畫面一下，所以等字畫出來再拿。讓網頁畫完自己說，這裡不抓著它等
          call("requestAnimationFrame(() => requestAnimationFrame(() => webkit.messageHandlers.reader.postMessage({drawn: true})))", [:])
        #endif
        paintMarks()
        store?.playback.tellReader(again: true)
        if let asked { call(asked.script, asked.arguments) } else if let late { refine(late) }
        asked = nil
        late = nil
        if let current = store?.s2t(for: item.id), current != conversion { convert(current) }
        if style != sent, let style { call("reader.apply(style)", ["style": json(style)]) }
        if local?.add(store?.records[item.id]?.bundle ?? book.content) == true || landedEarly { images() }
        landedEarly = false
        store?.prepareReader(after: .seconds(1.5))  // 這一篇排好了，再備下一篇的
      } catch {
        // 網頁程序被收掉也會走到這裡，那種情況會自己重來。
        guard let self, !closed, attempts == attempt, failure == nil else { return }
        if (error as? WKError)?.code == .javaScriptExceptionOccurred {
          watchdog?.cancel()
          failure = .unreadable
        }
      }
    }
  }

  private func receive(_ message: [String: Any]) {
    receiveMark(message)
    #if os(iOS)
      if message["drawn"] != nil { (webView as? MarkWebView)?.takeFocus() }
    #endif
    if let length = message["length"] as? Int { documentLength = length }
    if let value = message["position"] as? [String: Any],
      let data = try? JSONSerialization.data(withJSONObject: value),
      let p = try? JSONDecoder().decode(Position.self, from: data)
    {
      position = p
      chapter = p.ch
      show(overall: p.all ?? 0)
      if message["user"] as? Bool == true {
        failedSave = nil  // 使用者已經移到新位置
        moved = true
        if store?.playback.owns(id) == true { store?.movedByHand(id) }  // 播放中不記翻到哪，但復原要收掉
        save()
        // 停下來就存本機；送出去最多二十秒一次，離開時再送一次。
        if lastPush.timeIntervalSinceNow < -20 {
          lastPush = .now
          Task { await store?.flush() }
        }
      }
    }
    if let all = message["all"] as? Double { show(overall: all) }
    switch message["scroll"] as? String {
    case "down": moved = true; onScroll?(.down)
    case "up": moved = true; onScroll?(.up)
    case "top": moved = true; onScroll?(.top)
    case "bottom": moved = true; onScroll?(.bottom)
    default: break
    }
    if let n = message["missed"] as? Int { store?.judgeSingle(troubles[n]) }
    if let away = message["away"] as? Bool { isAway = away }
    if let seconds = message["passage"] as? Double { onPassage?(seconds) }
    if message["blank"] != nil { onTap?(.blank) }
    if let link = (message["link"] as? String).flatMap(URL.init(string:)) { onTap?(.link(link)) }
    if let image = (message["image"] as? String).flatMap(URL.init(string:)) {
      // 交給畫面的是本機檔案。沒存的圖點了等於點空白。
      onTap?(local?.file(for: image).map { .image($0) } ?? .blank)
    }
  }

  private func measure() async {
    let view = webView
    let task = Task { () -> Void in
      if let value = try? await view.callAsyncJavaScript(
        "return JSON.stringify(reader.currentPos())", contentWorld: .page) as? String,
        let p = try? JSONDecoder().decode(Position.self, from: Data(value.utf8)), !closed
      { position = p }
    }
    // 網頁程序可能已經暫停，不為它卡住離開的動作。
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      var open = true
      func finish() {
        if open { open = false; done.resume() }
      }
      Task { await task.value; finish() }
      Task { try? await Task.sleep(for: .milliseconds(300)); finish() }
    }
  }

  private func save() {
    guard moved, let position, let store else { return }
    let local = store.records[id]?.local
    if let failedSave, failedSave.local != local {
      self.failedSave = nil
      moved = false  // 補存前已有其他寫入，保留後來的進度
      return
    }
    failedSave = nil
    if store.playback.owns(id) {
      moved = false  // 播放器負責進度，暫停後也不要補寫這次捲動
      return
    }
    guard store.read(id, position, observedAt: seen) else {
      failedSave = FailedSave(local: local)
      return
    }
    moved = false
    store.playback.follow(id, position)
  }

  // 這一項的資料變了：新的衝突、補到的圖。
  func refresh(_ row: Record) {
    conflict = row.conflict.flatMap(complete).map {
      RemotePosition(
        chapter: $0.ch, chapterTitle: chapters.indices.contains($0.ch) ? chapters[$0.ch].title : "",
        overall: $0.all ?? 0, at: Date(timeIntervalSince1970: Double($0.at) / 1000))
    }
    guard let folder = book?.content.folder, let content = row.bundle, content.folder == folder
    else { return }
    rest = (content.rest ?? []).union(content.lost ?? [])
    missingImages = content.missingInText + content.external
    missingChapters = content.lost?.count ?? 0
    if local?.add(content) == true { if isReady { images() } else { landedEarly = true } }
  }
  private var landedEarly = false  // 頁面還在打開時就到的圖，打開後要補通知一次
  private func images() { call("reader.images()", [:]) }

  // 第一次在這台手機打開、又只有摘要位置時，拿到完整位置就對準；已經開始讀就不動。
  func refine(_ p: Position) {
    guard !moved, store?.records[id]?.local == nil, store?.playback.owns(id) != true else { return }
    guard let p = complete(p), canLocate(p) else { return }
    if p == position {
      if isReady { seen = max(seen, p.at) }  // 已經在那裡了
      else if seen < p.at { late = p }
      return
    }
    if lacks(p.ch) {
      Task { if await bring(p.ch) == nil, !closed, !lacks(p.ch) { refine(p) } }
      return
    }
    // 已開好時由網頁回報實際位置，先填目的地會讓重複查詢誤以為已經到達。
    guard isReady else { position = p; late = p; return }
    // 到了才算看過。路上使用者自己要去別處，就不算。
    let (trip, arguments) = (trips, ["pos": json(p)])
    Task { [weak self, webView] in
      let arrived = try? await webView.callAsyncJavaScript(
        "return await reader.jump(pos.ch, pos, null, false) && reader.currentPos()?.ch === pos.ch",
        arguments: arguments, contentWorld: .page)
      guard let self, arrived as? Bool == true, trip == trips else { return }
      seen = max(seen, p.at)
    }
  }

  // 對應網頁 place 的三種定位方式。只有播放秒數時，內文無法定位。
  private func canLocate(_ p: Position) -> Bool {
    p.off != nil || p.cue != nil || p.frac != nil
  }

  // 書目只給章與全書百分比時，換算成章內比例。
  private func complete(_ p: Position?) -> Position? {
    guard var p, p.off == nil, p.frac == nil, let all = p.all, let book else { return p }
    let sizes = book.detail.chapters.map { Double($0.chars ?? 0) }
    let total = sizes.reduce(0, +)
    if book.detail.kind == .epub, total > 0, sizes.indices.contains(p.ch), sizes[p.ch] > 0 {
      p.frac = min(1, max(0, (all * total - sizes[..<p.ch].reduce(0, +)) / sizes[p.ch]))
    } else {
      p.frac = all
    }
    return p
  }

  // 還要多久：有聲音照聲音長度，沒有就照字數估，跟網頁版同一套。
  private func show(overall value: Double) {
    overall = value
    guard let book else { return }
    let left = max(0, 1 - value)
    if let duration = item.audioDuration, duration > 0 {
      remaining = duration * left
    } else {
      let chars = book.detail.chapters.reduce(0) { $0 + ($1.chars ?? 0) }
      let speed = book.detail.lang == "zh" ? 500.0 : book.detail.lang == "bi" ? 700 : 1200
      remaining = Double(chars > 0 ? chars : documentLength) * left / speed * 60
    }
  }

  // 使用者要去某個地方。內文還沒好就先記著最後一次，好了再去。
  func ask(_ script: String, _ arguments: [String: Any]) {
    trips += 1
    if isReady { call(script, arguments) } else { asked = (script, arguments) }
  }
  func call(_ script: String, _ arguments: [String: Any]) {
    let view = webView
    Task { _ = try? await view.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page) }
  }
  func json(_ value: some Encodable) -> Any {
    (try? JSONEncoder().encode(value)).flatMap(object) ?? NSNull()
  }
  private func object(_ data: Data) -> Any? { try? JSONSerialization.jsonObject(with: data) }
}

extension LibraryStore {
  // 叫醒網頁程式最花時間，所以先備好一頁空的，點了文章就直接排字。一次只留一頁。
  func prepareReader(after delay: Duration) {
    guard preparesReader, loadPage == nil, let env else { return }
    Task { [weak self] in
      try? await Task.sleep(for: delay)
      guard let self, spareReader == nil else { return }
      let local = LocalReader(root: env.root)
      let view = local.makeView()
      spareReader = (local, view)
      // 系統把它收走就算了，下次打開走原本的路
      local.terminated = { [weak self, weak local] in if self?.spareReader?.local === local { self?.spareReader = nil } }
      local.load(view)
    }
  }
  func takeSpareReader() -> (local: LocalReader, view: WKWebView)? {
    guard let spare = spareReader, spare.local.isLoaded else { return nil }
    spareReader = nil
    return spare
  }

  public func openReader(_ oldID: String) async throws(ReaderError) -> ReaderSession {
    let id = currentID(for: oldID)
    guard let env, let known = records[id] else { throw .missing }
    let place = (known.local ?? known.entry.progress)?.ch ?? 0
    update(id) { $0.opened = .now }
    var fresh = false
    var trouble: Trouble?
    var book = await load(id, root: env.root)
    if book == nil {
      // 檔案不在或壞了：有網路就立刻抓這一項，不排隊。
      if records[id]?.bundle != nil {
        update(id) {
          $0.bundle = nil
          $0.text = .queued
          $0.images = .none
        }
      }
      guard records[id]?.visible == true else { throw .notOnDevice }
      trouble = await attempt { await self.cache(id, first: place) }
      judgeSingle(trouble)
      book = await load(id, root: env.root)
      fresh = true
    }
    // 書只存了一部分，要看的那一章又還沒到：先抓那一章。
    if let content = records[id]?.bundle, let found = book, content.rest != nil {
      let n = min(max(0, place), found.detail.chapters.count - 1)
      if content.rest?.contains(n) == true {
        let trouble = await attempt { await self.chapter(id, n, urgent: true) }
        judgeSingle(trouble)
        if let trouble, trouble != .content || records[id]?.text == .failed { throw trouble == .content ? .unreadable : notSaved(trouble, env.root) }
        book = await load(id, root: env.root)
      }
    }
    guard records[id] != nil, let book else {
      throw records[id]?.text == .failed ? .unreadable : notSaved(trouble, env.root)
    }
    askIfNewer(id)
    guard let row = records[id] else { throw .missing }
    let session = ReaderSession(store: self, root: env.root, row: row, item: row.item, book: book)
    let recheck = !fresh && (wifi || row.entry.kind == .md)
    Task {
      await checkRemote(id)
      if records[id]?.bundle?.rest != nil {
        if wifi { await pictures(id, room: .max, urgent: true) }
        judgeSingle(await finish(id))
      }
      if wifi {
        await pictures(id, room: .max, urgent: true)
        await evict()
      }
      if recheck, status.link == .online { await cache(id) }
    }
    return session
  }

  // 存不進手機時再看剩多少空間：真的快沒了才說滿了，別的原因騰空間也沒用。
  func notSaved(_ trouble: Trouble?, _ root: URL) -> ReaderError {
    let free = try? root.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
    return trouble == .storage && (free ?? .max) < 50_000_000 ? .noSpace : .notOnDevice
  }
  func load(_ id: String, root: URL) async -> ReaderSession.Book? {
    guard let content = records[id]?.bundle else { return nil }
    await pause?("load")
    let book: ReaderSession.Book? = await Task.detached {
      guard content.valid(root: root), let file = content.url("/api/item/" + id, root: root),
        let data = try? Data(contentsOf: file),
        let detail = try? JSONDecoder().decode(Detail.self, from: data)
      else { return nil }
      let marks = content.files.keys.first { $0.hasPrefix("/api/marks/") }
        .flatMap { content.url($0, root: root) }.flatMap { try? Data(contentsOf: $0) }
      return .init(
        detail: detail, itemData: data, marksData: marks ?? Data("[]".utf8), content: content)
    }.value
    // 讀的時候剛好換版或重新核對：舊檔可能已經刪了，改讀現在這一份。
    return records[id]?.bundle == content ? book : await load(id, root: root)
  }

  // 另一台比較新就先問，不自動跳。
  func askIfNewer(_ id: String) {
    guard let row = records[id], row.conflict == nil, let here = row.local, let there = row.entry.progress,
      there.at > (row.baseAt ?? here.at), !there.samePlace(here)
    else { return }
    update(id) { $0.conflict = there }
  }
  // 閱讀時記位置。只有使用者自己移動過才會走到這裡。
  @discardableResult func read(_ id: String, _ position: Position, observedAt: Int64? = nil) -> Bool {
    guard disk != nil, records[id] != nil else { return false }
    return update(id) { row in
      // 開始讀之後才知道的新進度，不能拿來授權覆寫。衝突和這次的位置一起落盤。自己送過的不算別台。
      let base = row.known(observedAt)
      if let remote = row.entry.progress, remote.at > base, row.conflict == nil,
        row.sent?.contains(remote.at) != true, !remote.samePlace(position) { row.conflict = remote }
      row.baseAt = base
      row.baseVerified = true
      row.local = position
      row.local?.at = max(position.at, base + 1)  // 另一台的時鐘可能比較快
      row.dead = false
    }
  }

  // 打開時問伺服器有沒有更新的位置，背景進行。先前斷過線也照問；問不到就算了，不重試。
  func checkRemote(_ id: String) async {
    guard let p = try? await remote("/api/progress/" + id),
      let row = records[id]
    else { return }
    guard let here = row.local else {
      if p.at >= (row.entry.progress?.at ?? 0) {
        update(id) { $0.entry.progress = p }
        readers[id]?.session?.refine(p)
      }
      return
    }
    if let known = row.conflict {
      if p.at >= known.at, !p.samePlace(here) { update(id) { $0.conflict = p } }
    } else if p.at > (row.baseAt ?? here.at), row.sent?.contains(p.at) != true, !p.samePlace(here) {
      update(id) { $0.conflict = p }
    }
  }
}

import Foundation
import Network
import Observation
import Synchronization
import WebKit

@MainActor @Observable
public final class LibraryStore {
  public private(set) var items: [LibraryItem] = []
  public private(set) var isLoaded = false
  public private(set) var status = SyncStatus()
  public let playback: PlaybackController
  @ObservationIgnored var records: [String: Record] = [:]
  let audioJobs = AudioJobs()
  let annotations = Annotations()
  public let sharing = Sharing()
  public internal(set) var undoing: UndoOffer?  // 剛按的「標成讀完」「從頭開始」，還可以反悔
  @ObservationIgnored var undoTimer: Task<Void, Never>?
  @ObservationIgnored private var undoPlace: Position?  // 按了之後的位置。聲音自己往前唸時跟著走
  @ObservationIgnored var soundMoves = false  // 正在記的位置是聲音自己唸到的，不是人移動的
  @ObservationIgnored var undoTime = Duration.seconds(6)
  @ObservationIgnored public var keepsUndo: @MainActor () -> Bool = { false }  // 旁白開著時不可以自己收起來
  @ObservationIgnored var sendMark: ((MarkWrite) async throws -> Void)?
  @ObservationIgnored var disk: Disk?
  @ObservationIgnored var env: TandemEnvironment?
  @ObservationIgnored var fetch: @Sendable (String) async throws -> Data = { _ in
    throw ReaderError.missing
  }
  @ObservationIgnored var fetchOutside: Fetch = { try await OutsideFetch().get($0) }  // 別的網站的圖，不帶身分
  @ObservationIgnored private var refreshing = false
  @ObservationIgnored private var refreshAgain = false
  @ObservationIgnored private var opening: Task<Void, Error>?
  @ObservationIgnored private var early: EarlyLoad?
  @ObservationIgnored private var reopener: Task<Void, Never>?
  @ObservationIgnored private var reopenTries = 0
  @ObservationIgnored var put: @MainActor (String, Data) async throws -> Void = { _, _ in }
  @ObservationIgnored var flushing = false
  @ObservationIgnored private var flushAgain = false
  @ObservationIgnored private var answered = false  // 這一輪送進度時伺服器回應過
  @ObservationIgnored private var filler: Task<Void, Never>?
  @ObservationIgnored private var fillAgain = false
  @ObservationIgnored private var fillPhase = SyncStatus.Phase.idle
  @ObservationIgnored private var unshown = Set<String>()  // 背景補好、還沒反映到畫面的
  @ObservationIgnored private var shower: Task<Void, Never>?
  @ObservationIgnored private var checker: Task<Void, Never>?
  @ObservationIgnored private var touched: Touched?  // 正在整批寫書目時才有
  @ObservationIgnored private var reading = [String: Int]()  // 正在閱讀的檔案版本，不可刪
  @ObservationIgnored var readers = [String: WeakReader]()
  @ObservationIgnored private var monitor: NWPathMonitor?
  @ObservationIgnored private var finishing = Set<String>()  // 正在補齊的書
  @ObservationIgnored private let textGate = Gate()
  @ObservationIgnored private let imageGate = Gate()
  @ObservationIgnored private let outsideGate = Gate(perSite: 2)
  @ObservationIgnored private let resting = Resting()
  @ObservationIgnored private var picturing = [String: [CheckedContinuation<Void, Never>]]()  // 正在抓圖的，與排隊等它的
  public private(set) var policy = StoragePolicy()
  @ObservationIgnored var wifi = false
  @ObservationIgnored var loadPage: (@MainActor (WKWebView, LocalReader) -> Void)?
  @ObservationIgnored var preparesReader = false
  @ObservationIgnored var spareReader: (local: LocalReader, view: WKWebView)?
  @ObservationIgnored var patience = Duration.seconds(10)  // 使用者點了之後最多等多久
  @ObservationIgnored var interruptAt: Int?
  @ObservationIgnored var pause: ((String) async -> Void)?  // 測試用：背景工作 check、load、save 動手前先停一下
  @ObservationIgnored var beforePublish: (() -> Void)?  // 測試用：資料庫寫完、畫面更新前
  public convenience init(environment: TandemEnvironment) {
    self.init(environment: environment, player: nil)
  }
  init(environment: TandemEnvironment, player: (any SoundPlayer)?) {
    playback = PlaybackController(player: player)
    env = environment
    put = { path, body in _ = try await Transport.send(environment, path, body) }
    fetch = { try await Transport.send(environment, $0) }
    playback.store = self
  }
  private init(
    items: [LibraryItem], status: SyncStatus,
    audio: @escaping (LibraryItem) -> (cues: [PlaybackController.Cue], chapters: [PlaybackController.Chapter])
  ) {
    playback = PlaybackController(preview: (items, audio))
    self.items = items
    self.status = status
    isLoaded = true
  }
  /// audio：示範用的字幕與章節。播放時不出聲，時間照樣往前走。
  public static func preview(
    _ items: [LibraryItem], status: SyncStatus = SyncStatus(),
    audio: @escaping (LibraryItem) -> (cues: [PlaybackController.Cue], chapters: [PlaybackController.Chapter]) = { _ in ([], []) }
  ) -> LibraryStore {
    LibraryStore(items: items, status: status, audio: audio)
  }
  public func start() {
    if monitor == nil, env != nil {
      let path = NWPathMonitor()
      monitor = path
      path.pathUpdateHandler = { [weak self] path in
        Task { @MainActor in
          guard let self else { return }
          await self.networkChanged(
            satisfied: path.status == .satisfied,
            pictures: Self.allowsPictures { path.usesInterfaceType($0) })
        }
      }
      path.start(queue: DispatchQueue(label: "Tandem.Network"))
    }
    preparesReader = true
    prepareReader(after: .seconds(1))  // 讓書櫃先出來
    Task { await refresh() }
  }
  // 系統說的網路狀態只用來決定抓不抓圖、要不要在背景更新，不拿來擋使用者的動作。
  func networkChanged(satisfied: Bool, pictures: Bool) async {
    wifi = pictures
    if satisfied { await refresh() }
  }
  // 圖只在 Wi-Fi 或有線網路抓，行動網路不抓。
  static func allowsPictures(_ uses: (NWInterface.InterfaceType) -> Bool) -> Bool {
    uses(.wifi) || uses(.wiredEthernet)
  }
  public func refresh() async {
    guard env != nil else { return }
    guard !refreshing else {
      refreshAgain = true
      return
    }
    refreshing = true
    refreshAgain = false
    showPhase()
    defer {
      refreshing = false
      showPhase()
      // 等舊的那次逾時的時候，網路可能已經回來了：再試一次。
      if refreshAgain, status.link == .offline { Task { await refresh() } }
    }
    do {
      try await open()
      let data = try await fetch("/api/library")
      let catalog = try await Task.detached { try JSONDecoder().decode(Catalog.self, from: data) }
        .value
      let entries = catalog.items + catalog.rejected.compactMap { records[$0]?.entry }
      // 一項都看不懂才是伺服器有問題；只有幾項看不懂就跳過，其他照常。
      guard !catalog.items.isEmpty || catalog.unreadable == 0 else {
        status.link = .serverError
        return
      }
      status.link = .online
      status.unreadableItems = catalog.unreadable
      guard !entries.isEmpty else { return }
      try await reconcile(
        entries, strangers: catalog.rejected.filter { records[$0] == nil }, nameless: catalog.nameless > 0)
      await flush(alive: true)
      retryDownloads()
      await alignMarks()
      startFill()
      await refreshShares()
      await followShares()
    } catch {
      isLoaded = true
      if disk == nil { reopenLater() }
      let trouble = Trouble(error)
      // 資料庫一開始就打不開：什麼都看不到，總要說有問題。
      if trouble == .content || disk == nil && trouble == .storage { status.link = .serverError } else { judge(trouble) }
    }
  }

  /// 系統在背景喚醒 App 時呼叫：先送進度，再更新書目，最後補內容，全部做完才回來。
  /// 系統時間到就取消這個工作，已存好的都留著，下次接著做。回傳 true 表示做完而且連得上。
  public func backgroundUpdate() async -> Bool {
    guard env != nil else { return false }
    await withTaskCancellationHandler {
      try? await open()
      await idle()
      await flush()
      await refresh()
      await idle()
      if Task.isCancelled { stopFill() }
      while let filler, !Task.isCancelled { await filler.value }
    } onCancel: {
      Task { @MainActor in self.stopFill() }
    }
    return !Task.isCancelled && status.link == .online
  }
  private func stopFill() {
    fillAgain = false
    filler?.cancel()
  }
  // 前景剛好也在更新時，等它做完。
  private func idle() async {
    while refreshing || flushing, !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  // 一個設定的內容壞掉就用預設值；資料庫讀不到則照樣算失敗。
  private static func readable<T>(_ read: () throws -> T?) throws -> T? {
    do { return try read() } catch is DecodingError { return nil }
  }
  // 開不了資料庫，例如手機剛開機還沒解鎖：過一下自己再試，間隔逐漸拉長到一分鐘。
  private func reopenLater() {
    guard reopener == nil else { return }
    let wait = min(60, pow(2, Double(reopenTries)))
    reopenTries += 1
    reopener = Task { [weak self] in
      try? await Task.sleep(for: .seconds(wait))
      self?.reopener = nil
      await self?.refresh()
    }
  }

  // 先把書櫃放上畫面，檔案在不在等一下背景再查。
  // 系統喚醒與畫面出現可能同時來，只開一次，後到的等同一次。
  func open() async throws {
    if let opening { return try await opening.value }
    let task = Task { try await load() }
    opening = task
    defer { opening = nil }
    try await task.value
  }
  private func load() async throws {
    guard disk == nil, let root = env?.root else { return }
    let reading = early ?? EarlyLoad(root)
    early = nil
    let (db, rows) = try await reading.task.value
    guard disk == nil else { return }  // 等的時候 finishEarly 已經放上去了
    try install(db, rows, root)
  }
  /// 程式一開始就叫：在背景先讀書櫃，跟系統搭第一個畫面同時進行。
  public func openEarly() {
    guard disk == nil, early == nil, let root = env?.root else { return }
    early = EarlyLoad(root)
  }
  /// 第一個畫面要搭之前叫：讀好了就直接放上去，畫面一出來就有書櫃。等不到就算了，start() 會照平常的路接著做。
  public func finishEarly(within seconds: Double = 0.3) {
    guard disk == nil, let root = env?.root, let (db, rows) = early?.wait(seconds) else { return }
    try? install(db, rows, root)
    if disk != nil { early = nil }
  }
  private func install(_ db: Disk, _ original: [Record], _ root: URL) throws {
    // 全部讀到了才算開好。只開一半就當成開好，之後不會再讀，釘選和待送的看起來就不見了。
    let saved: StoragePolicy? = try Self.readable { try db.read("policy") }
    let last: Date? = try Self.readable { try db.read("sync") }
    try annotations.load(db)
    // 舊待送位置的基準無法還原。跟上次看到的遠端同一處，就從那筆算起；不然從零重新核對，位置不同就先問。
    var upgraded = original
    var migrated = [Record]()
    for i in upgraded.indices where upgraded[i].baseAt != nil && upgraded[i].baseVerified != true {
      var row = upgraded[i]
      row.baseAt = 0
      row.baseVerified = true
      if let here = row.local, let there = row.entry.progress {
        if there.samePlace(here) { row.baseAt = there.at } else { row.conflict = row.conflict ?? there }
      }
      upgraded[i] = row
      migrated.append(row)
    }
    // 空間滿了存不進去也要打得開。手機裡還是舊的，下次打開會再改一次。
    if !migrated.isEmpty { try? db.save(migrated) }
    let rows = upgraded
    loadShares(db)
    disk = db
    reopenTries = 0
    policy = saved ?? policy
    status.lastSuccess = last
    publish(rows)
    try? moveMarks(skipUnreadable: true)  // 沒搬成，下次更新書目會再搬
    isLoaded = true
    restoreDownloads()
    playback.restore()
    checker = Task {
      var left = rows.compactMap { row in row.bundle.map { (row.entry.id, $0) } }
      while !left.isEmpty {
        await pause?("check")
        let (texts, pictures) = await Task.detached(priority: .utility) { [left] in
          let broken = left.filter { !$0.1.valid(root: root) }
          let gone = Set(broken.map(\.0))
          return (broken, left.filter { !gone.contains($0.0) && !$0.1.valid(root: root, images: true) })
        }.value
        // 查的時候可能剛好重新核對、換版或清圖，檔名已經不同。只有還是同一份才算數，變了的用現在的再查一次。
        @MainActor func same(_ found: (String, Content)) -> Bool { records[found.0]?.bundle == found.1 }
        left = (texts + pictures).filter { !same($0) }.compactMap { id, _ in records[id]?.bundle.map { (id, $0) } }
        update(texts.filter(same).map(\.0)) { row in
          row.bundle = nil
          row.text = .queued
          row.images = .none
        }
        update(pictures.filter(same).map(\.0)) { row in
          // 只留下真的還在的圖，缺的之後會補。
          guard let content = row.bundle else { return }
          row.bundle?.files = content.files.filter { !$0.value.image || content.has($0.key, root: root) }
          row.images = .partial
        }
      }
      Task.detached(priority: .utility) { sweep(root: root, rows: rows) }
    }
  }

  // 照這個原因改連線狀況。單獨一篇的逾時或伺服器錯誤不要拿來判斷。
  private func judge(_ trouble: Trouble?) {
    switch trouble {
    case .identity: status.link = .unauthorized
    case .offline, .timeout: status.link = .offline
    case .server: status.link = .serverError
    case nil, .cancelled, .content, .storage: break
    }
  }
  // 使用者自己點的：不管先前斷過線、系統說有沒有網路，都真的試，最多等 patience。
  // 系統的判斷可能錯；真的沒網路時請求會馬上失敗，不必先擋。
  // 時間到只是不再等，抓的動作繼續，晚到的內容照樣存下。
  func attempt(_ work: @escaping @MainActor () async -> Trouble?) async -> Trouble? {
    await withCheckedContinuation { (done: CheckedContinuation<Trouble?, Never>) in
      var waiting = true
      func finish(_ trouble: Trouble?) {
        if waiting { waiting = false; done.resume(returning: trouble) }
      }
      Task { finish(await work()) }
      Task { try? await Task.sleep(for: patience); finish(.timeout) }
    }
  }
  // 使用者點的那一篇沒抓到：只有確定的原因才改連線狀況。
  func judgeSingle(_ trouble: Trouble?) {
    if trouble == .identity || trouble == .offline { judge(trouble) }
  }
  private func showPhase() {
    let phase = refreshing ? .library : fillPhase
    if status.phase != phase { status.phase = phase }
  }

  // strangers：看不懂、手機裡也沒有的代號，可能是某一項的新版。nameless：有幾項連代號都沒有。
  private func reconcile(_ entries: [Entry], strangers: Set<String>, nameless: Bool) async throws {
    struct Detail: Decodable { var movedFrom: [String]? }
    let ids = Set(entries.map(\.id))
    let absent = Set(records.keys).subtracting(ids)
    guard let disk else { return }
    let paused = try disk.pausesRemoval(ids, previous: items.count, now: Date())
    var moves = [String: [String]]()
    var deferred = Set<String>()
    var kept = Set<String>(), unsure = nameless || strangers.count > 20
    if !absent.isEmpty {
      let fresh = entries.map(\.id).filter { records[$0] == nil } + (unsure ? [] : strangers.sorted())
      let request = fetch
      for offset in stride(from: 0, to: fresh.count, by: 4) {
        await withTaskGroup(of: (String, [String]?).self) { group in
          for id in fresh.dropFirst(offset).prefix(4) {
            group.addTask {
              do {
                let detail = try JSONDecoder().decode(
                  Detail.self, from: await request("/api/item/" + id))
                return (id, detail.movedFrom ?? [])
              } catch { return (id, nil) }
            }
          }
          for await (id, old) in group {
            if strangers.contains(id) {
              if let old { kept.formUnion(old) } else { unsure = true }
            } else if let old {
              moves[id] = old.filter(absent.contains)
            } else {
              deferred.insert(id)
            }
          }
        }
      }
    }
    let entries = entries.filter { !deferred.contains($0.id) }
    guard !entries.isEmpty else { return }
    // 分不出是被刪掉還是看不懂的，先留在書櫃。
    let gone = unsure || !deferred.isEmpty ? Set(moves.values.joined()) : absent.subtracting(kept)
    let now = Date()
    let base = records
    var next = merge(entries, absent: gone, moves: moves, now: now)
    let rows = entries.map(\.id) + absent
    let changed = rows.compactMap { next[$0] }.filter { base[$0.entry.id] != $0 }
    let touched = Touched()
    self.touched = touched
    defer { self.touched = nil }
    await pause?("save")
    let groups = moves.map { [$0.key] + $0.value }
    try await Task.detached { try disk.save(changed, at: now, skip: { touched.ids(with: groups) }) }.value
    beforePublish?()
    // 寫入期間可能剛好有人釘選、留下進度或補好內容：用現在的資料重新合併一次。
    let late = touched.ids(with: groups)
    if records != base || !late.isEmpty {
      let first = next
      next = merge(entries, absent: gone, moves: moves, now: now)
      try disk.save(next.filter { first[$0.key] != $0.value || records[$0.key] != base[$0.key] || late.contains($0.key) }.map(\.value))
    }
    if next != records || items.map(\.id) != rows.filter({ next[$0]?.visible == true }) {
      publish(rows.compactMap { next[$0] })
      playback.moveOn()
    }
    try moveMarks(skipUnreadable: true)
    if !moves.isEmpty { resumeDownloads() }
    status.lastSuccess = now
    if !paused && deferred.isEmpty {
      for id in absent {
        guard let row = records[id], !row.visible, row.baseAt == nil, !row.pinned,
          row.bundle.map({ reading[$0.folder] == nil }) ?? true,
          // 換版的要等新的那份抓好，舊的才可以走。
          row.successor == nil || records[currentID(for: id)]?.text == .complete,
          let folder = env?.root.appendingPathComponent("content/" + id),
          FileManager.default.fileExists(atPath: folder.path)
        else { continue }
        try? FileManager.default.removeItem(at: folder)
      }
    }
  }
  private func merge(
    _ entries: [Entry], absent: Set<String>, moves: [String: [String]], now: Date
  ) -> [String: Record] {
    var next = records
    for id in absent { next[id]?.visible = false }
    for e in entries {
      var row =
        records[e.id]
        ?? Record(
          entry: e,
          firstSeen: status.lastSuccess == nil ? Date(timeIntervalSince1970: e.added / 1000) : now)
      row.visible = true
      let oldProgress = row.entry.progress, oldAdded = row.entry.added
      row.entry = e
      if e.added == 0 { row.entry.added = oldAdded }  // 這次看不懂，用原本的
      // 同一筆時，書目只給摘要，手機上的比較完整。
      if let oldProgress, oldProgress.at >= (e.progress?.at ?? 0) {
        row.entry.progress = oldProgress
      }
      for id in moves[e.id] ?? [] {
        guard var old = next[id] else { continue }
        row.pinned = row.pinned || old.pinned
        row.inheritAudio(from: &old)
        row.firstSeen = min(row.firstSeen, old.firstSeen)
        row.opened = max(row.opened ?? .distantPast, old.opened ?? .distantPast)
        if row.opened == .distantPast { row.opened = nil }
        if let p = old.local, p.at > (row.local?.at ?? 0) {
          row.local = p
          row.baseAt = old.baseAt
          row.baseVerified = old.baseVerified
          row.sent = old.sent
          row.conflict = old.conflict
          row.dead = old.dead
          old.local = nil
          old.baseAt = nil
          old.conflict = nil
          old.dead = false
        }
        if row.entry.progress == nil { row.entry.progress = old.entry.progress }
        old.pinned = false
        old.successor = e.id
        next[id] = old
      }
      if let bundle = row.bundle, records[e.id]?.visible == false, let root = env?.root,
        !bundle.valid(root: root)
      {
        row.bundle = nil
        row.text = .queued
        row.images = .none
      }
      next[e.id] = row
    }
    return next
  }
  // 等背景的檢查與補內容做完。
  func settle() async {
    await checker?.value
    while let filler { await filler.value }
  }
  private func publish(_ rows: [Record]) {
    records = Dictionary(uniqueKeysWithValues: rows.map { ($0.entry.id, $0) })
    items = rows.filter(\.visible).map(display)
    checkUndo()
    unshown = []
    counts()
  }
  @ObservationIgnored private lazy var covers: Covers? = env.map { Covers(dir: $0.root.appending(path: "covers", directoryHint: .isDirectory)) }
  // 封面的本機小圖：存好的內文包裡有就用它，不然用伺服器給的封面（抓一次存著）。沒有或抓不到回 nil
  public func cover(for item: LibraryItem) async -> URL? {
    if let f = item.coverFile { return f }
    guard let path = item.coverPath, let covers else { return nil }
    return await covers.file(path, fetch)
  }
  private func display(_ row: Record) -> LibraryItem {
    var item = row.item
    if let root = env?.root, let content = row.bundle, let path = content.cover {
      item.coverFile = content.url(path, root: root)
    }
    return item
  }
  func counts() {
    var next = status
    next.pendingWrites = annotations.pendingCount + records.values.filter { $0.baseAt != nil && !$0.dead }.count
    next.deadWrites = annotations.failedCount + records.values.filter(\.dead).count
    if next != status { status = next }
  }
  @discardableResult func update(_ id: String, _ change: (inout Record) -> Void) -> Bool { update([id], change) }
  // later：背景工作用，畫面最多半秒更新一次。回傳 false 表示沒存進資料庫，一切照舊。
  @discardableResult func update(_ ids: [String], later: Bool = false, _ change: (inout Record) -> Void) -> Bool {
    var rows = [Record]()
    for id in ids {
      guard var row = records[id] else { continue }
      change(&row)
      if row != records[id] { rows.append(row) }
    }
    guard !rows.isEmpty else { return true }
    touched?.add(rows.map(\.entry.id))  // 要在寫入之前說，整批寫書目的才知道要讓開
    do { try disk?.save(rows) } catch {
      if Trouble(error) != .storage { status.link = .serverError }
      return false
    }
    for row in rows {
      records[row.entry.id] = row
      unshown.insert(row.entry.id)
      readers[row.entry.id]?.session?.refresh(row)
      playback.refresh(row)
    }
    checkUndo()
    counts()
    if !later {
      show()
    } else if shower == nil {
      shower = Task {
        try? await Task.sleep(for: .milliseconds(500))
        show()
      }
    }
    return true
  }
  private func show() {
    shower = nil
    guard !unshown.isEmpty else { return }
    var next = items
    for i in next.indices where unshown.contains(next[i].id) {
      if let row = records[next[i].id] { next[i] = display(row) }
    }
    unshown = []
    if next != items { items = next }
  }
  public func setPinned(_ id: String, _ on: Bool) {
    if env == nil, let i = items.firstIndex(where: { $0.id == id }) { items[i].pinned = on }
    update(id) { $0.pinned = on }
    if on { startDownload(id) }
    if on, records[id]?.images != .complete || records[id]?.bundle?.lacksPictures == true || records[id]?.text != .complete {
      Task {
        if records[id]?.text != .complete { judgeSingle(await cache(id)) }
        if wifi { judgeSingle(await pictures(id, room: .max)) }
        await evict()
      }
    }
  }
  public func markFinished(_ id: String, undoable: Bool = false) { mark(id, 1, undoable) }
  public func restart(_ id: String, undoable: Bool = false) { mark(id, 0, undoable) }
  private func mark(_ id: String, _ value: Double, _ undoable: Bool) {
    let first = waitsForUndo(id) ? undoing : nil  // 同一篇又按一次：復原要回到第一次之前
    // 正在播的先停，不然下一秒又把「讀完」改回讀到一半。
    if value == 1, playback.owns(id) { playback.toggle() }
    let before = records[id], shown = items.first { $0.id == id }
    if env == nil, let i = items.firstIndex(where: { $0.id == id }) {
      items[i].progress = value
      items[i].progressAt = .now
    }
    let saved = update(id) { row in
      row.baseAt = row.baseAt ?? row.entry.progress?.at ?? 0
      row.baseVerified = true
      row.local = Position(
        ch: value == 0 ? 0 : max(0, row.item.chapters - 1), frac: value, all: value,
        at: Int64(Date().timeIntervalSince1970 * 1000))
    }
    // 聲音也要跟著，不然再按播放會從舊位置接，又把剛標的蓋掉。
    if let p = records[id]?.local { playback.follow(id, p) }
    if undoable, saved, shown != nil || before != nil {
      undoing = UndoOffer(id: id, finished: value == 1, before: first?.before ?? before, shown: first?.shown ?? shown)
      undoPlace = records[id]?.local
      countDown()
    }
  }
}

/// 可以反悔的那一下。這段時間不送給伺服器，所以復原時沒有東西要追回，原本的位置也一個字都不會少。
public struct UndoOffer: Equatable, Sendable {
  public let id: String
  public let finished: Bool  // 「標成讀完」；否則是「從頭開始」
  let before: Record?, shown: LibraryItem?
}
extension LibraryStore {
  private func countDown() {
    undoTimer?.cancel()
    undoTimer = Task { [weak self] in
      repeat {
        guard let time = self?.undoTime else { return }
        do { try await Task.sleep(for: time) } catch { return }
      } while self?.keepsUndo() == true
      self?.endUndo()
    }
  }
  /// 不反悔了，現在就送。
  public func endUndo() {
    guard undoing != nil else { return }
    undoing = nil
    undoTimer?.cancel()
    Task { await flush() }
  }
  public func undoMark() {
    guard let offer = undoing else { return }
    undoing = nil
    if env == nil {
      if let shown = offer.shown, let i = items.firstIndex(where: { $0.id == offer.id }) { items[i] = shown }
      return
    }
    let id = currentID(for: offer.id)
    guard let old = offer.before else { return }
    let saved = update(id) { row in
      row.local = old.local
      row.baseAt = old.baseAt
      row.baseVerified = old.baseVerified
      row.verifying = old.verifying
      row.sent = old.sent
      row.sendRetry = old.sendRetry
      row.dead = old.dead
      // 這幾秒裡才知道別台讀到別處，照樣要問。這台本來沒有位置就不必問，用別台的。
      if let there = row.conflict, old.local.map(there.samePlace) ?? true { row.conflict = old.conflict }
    }
    guard saved else {
      undoing = offer  // 沒存進去，留著讓人再按
      return countDown()
    }
    undoTimer?.cancel()
    if let p = records[id]?.place { playback.follow(id, p) }
    Task { await flush() }
  }
  private func waitsForUndo(_ id: String) -> Bool { undoing.map { currentID(for: $0.id) == id } ?? false }
  /// 人自己在這一篇移動了，就不再提供復原。
  func movedByHand(_ id: String) { if waitsForUndo(id) { endUndo() } }
  // 人又讀到別處，復原會蓋掉新的，所以收起來。聲音自己往前唸的不算。
  private func checkUndo() {
    guard let offer = undoing, env != nil else { return }
    let place = records[currentID(for: offer.id)]?.local
    if soundMoves { undoPlace = place }
    guard place != undoPlace else { return }
    undoing = nil
    undoTimer?.cancel()
  }
}
extension LibraryStore {
  public func currentID(for oldID: String) -> String {
    var current = oldID
    var seen = Set<String>()
    while seen.insert(current).inserted, let next = records[current]?.successor {
      current = next
    }
    return current
  }
}

extension LibraryStore {
  public func setPolicy(_ p: StoragePolicy) {
    policy = p
    do { try disk?.setPolicy(p) } catch { status.link = .serverError }
    if isLoaded { startFill() }
  }
  public func storageUsage() async -> StorageUsage {
    records.values.reduce(into: StorageUsage()) { total, row in
      total.audio += row.audio?.bytes ?? 0
      guard let u = row.bundle?.usage else { return }
      total.text += u.text
      total.images += u.images
    }
  }
  // 哪些先留、先抓：還在書目裡 → 存到手機 → 最近打開 → 最近日期。
  private func ranked() -> [Record] {
    func key(_ r: Record) -> (Int, Int, Date, Date, String) {
      (
        r.visible ? 1 : 0, r.pinned ? 1 : 0, r.opened ?? .distantPast,
        max(r.firstSeen, r.entry.addedAt), r.entry.id
      )
    }
    return records.values.map { (key($0), $0) }.sorted { $0.0 > $1.0 }.map(\.1)
  }
  private func keepsText(_ row: Record) -> Bool {
    row.entry.kind != .epub || row.entry.source == "Podcast"
  }
  private func evictable(_ row: Record) -> Int64 {
    guard let usage = row.bundle?.usage else { return 0 }
    return usage.images + (keepsText(row) ? 0 : usage.text)
  }
  func evict() async {
    guard let root = env?.root else { return }
    let usage = await storageUsage()
    var size = usage.text + usage.images
    func removing(_ row: Record) -> [String: Content.File] {
      guard !row.pinned, let content = row.bundle, reading[content.folder] == nil else { return [:] }
      let keep = keepsText(row)
      return content.files.filter { !keep || $0.value.image }
    }
    var ids = [String]()
    for row in ranked().reversed() where size > policy.limitBytes {
      let files = removing(row)
      guard !files.isEmpty else { continue }
      ids.append(row.entry.id)
      size -= files.values.reduce(0) { $0 + $1.bytes }
    }
    // 一批一起寫，批與批之間讓畫面先動；刪檔在背景。
    while !ids.isEmpty {
      let batch = ids.prefix(50).filter { records[$0].map { !removing($0).isEmpty } == true }
      ids.removeFirst(min(50, ids.count))
      var files = [URL]()
      func clear(_ row: inout Record) {
        guard let content = row.bundle else { return }
        files += removing(row).keys.compactMap { content.url($0, root: root) }
        row.images = .none
        row.need = max(row.need ?? 0, content.usage.images)
        if keepsText(row) {
          row.bundle?.files = content.files.filter { !$0.value.image }
        } else {
          row.bundle = nil
          row.text = .none
        }
      }
      if !update(batch, clear) {
        // 手機全滿時連「清掉了」都記不進去：先刪圖騰出空間再記。中途被收掉，開機檢查會發現圖不在。
        for content in batch.compactMap({ records[$0]?.bundle }) {
          for (path, file) in content.files where file.image {
            if let url = content.url(path, root: root) { try? FileManager.default.removeItem(at: url) }
          }
        }
        files = []
        guard update(batch, clear) else { return }
      }
      await Task.detached { [files] in files.forEach { try? FileManager.default.removeItem(at: $0) } }.value
    }
  }

  // 閱讀中鎖住那一版檔案；放開時若已換版，才真的刪掉。
  func hold(_ folder: String) { reading[folder, default: 0] += 1 }
  func release(_ folder: String) {
    reading[folder, default: 1] -= 1
    if reading[folder] == 0 {
      reading[folder] = nil
      discard(folder)
    }
  }
  private func discard(_ folder: String) {
    guard let root = env?.root, reading[folder] == nil,
      !records.values.contains(where: { $0.bundle?.folder == folder })
    else { return }
    try? FileManager.default.removeItem(at: root.appendingPathComponent(folder))
  }

  // 抓一項的文字。回傳沒成功的原因。
  // first：使用者正等著看，整本書只先抓這一章，不排隊。
  @discardableResult func cache(_ id: String, first: Int? = nil, later: Bool = false) async
    -> Trouble?
  {
    guard let env, let row = records[id], row.visible else { return nil }
    if row.bundle?.rest != nil { return await finish(id, later: later) }
    let job = Download(
      root: env.root, id: id, interrupt: interruptAt, fetch: texts(urgent: first != nil),
      previous: row.bundle, first: first)
    do {
      let content = try await job.run()
      guard records[id]?.bundle?.folder == row.bundle?.folder, records[id]?.visible == true else {
        discard(content.folder)
        return nil
      }
      if let old = records[id]?.bundle, old.folder == content.folder {
        guard keep(id, old, content, later: later) else { return .storage }
        checkAudioVersion(id)
        return nil
      }
      let saved = update([id], later: later) {
        if $0.bundle?.pictures != content.pictures {
          $0.need = nil
          $0.imageRetry = nil
        }
        $0.bundle = content
        $0.text = content.textState
        $0.images = content.imageState
        $0.textRetry = nil
      }
      guard saved else {
        discard(content.folder)
        return .storage
      }
      checkAudioVersion(id)
      if let old = row.bundle { discard(old.folder) }
      return nil
    } catch {
      let trouble = Trouble(error)
      textFailed(id, trouble, later: later)
      return trouble
    }
  }
  // 重新核對後內文沒變：沿用同一份，new 只帶新的書目細節與畫線。
  private func keep(_ id: String, _ old: Content, _ new: Content, later: Bool) -> Bool {
    let stale = old.files.filter { $0.key == "/api/item/" + id || $0.key.hasPrefix("/api/marks/") }
    let saved = update([id], later: later) {
      for path in stale.keys { $0.bundle?.files[path] = nil }
      $0.bundle?.files.merge(new.files) { _, new in new }
      $0.bundle?.checked = new.checked
      // 站內圖重新試。外站說沒有的就是沒有，每次打開都會走到這裡，一週才再問一次。
      let gone: Set<String> = old.checked.timeIntervalSinceNow < -604800 ? [] : ($0.bundle?.broken ?? []).filter(Outside.isOutside)
      $0.bundle?.broken = gone.isEmpty ? nil : gone
      if old.external > 0 { $0.learn(new.pictures) }
      $0.bundle?.lost = new.lost
      $0.bundle?.absent = new.absent
      $0.textRetry = nil
    }
    // 存進去了就清舊的；沒存進去，舊的還在用，清剛抓的。
    guard let root = env?.root, let now = records[id]?.bundle?.files.values else { return saved }
    for file in Array(stale.values) + Array(new.files.values) where !now.contains(file) {
      try? FileManager.default.removeItem(at: root.appendingPathComponent(old.folder + "/" + file.name))
    }
    return saved
  }
  private func texts(urgent: Bool) -> Fetch {
    let (gate, send) = (textGate, fetch)
    if urgent { return send }
    return { try await gate.run($0, send) }
  }
  private func textFailed(_ id: String, _ trouble: Trouble, later: Bool) {
    guard trouble != .cancelled, trouble != .identity, trouble != .storage else { return }
    update([id], later: later) {
      // 背景整批補的時候才算這一篇的錯。使用者在沒網路時點開，不可以害它之後等更久。
      if later {
        $0.textRetry = $0.textRetry ?? Retry()
        $0.textRetry?.fail()
      }
      if trouble == .content, $0.bundle == nil { $0.text = .failed }
    }
  }
  // 把還沒抓的一章補進已登記的那一版。
  func chapter(_ id: String, _ n: Int, urgent: Bool = false, later: Bool = false) async -> Trouble?
  {
    guard let env, let content = records[id]?.bundle, content.rest?.contains(n) == true else {
      return records[id]?.bundle?.lost?.contains(n) == true ? .content : nil
    }
    let dir = env.root.appendingPathComponent(content.folder)
    hold(content.folder)
    defer { release(content.folder) }
    do {
      let part = try await Writer(id: id, dir: dir, fetch: texts(urgent: urgent)).chapter(
        "/api/doc/\(id)/\(n)", known: content.settled)
      var unused = part.files
      let saved = update([id], later: later) {
        // 等的時候別人可能先補好了，或整份換掉了。
        guard var now = $0.bundle, now.folder == content.folder, now.rest?.contains(n) == true
        else { return }
        unused = part.files.filter { now.files[$0.key] != nil }
        now.files.merge(part.files) { old, _ in old }
        now.pictures.formUnion(part.pictures)
        if !part.absent.isEmpty { now.absent = (now.absent ?? []).union(part.absent) }
        now.rest?.remove(n)
        if now.rest?.isEmpty == true { now.rest = nil }
        $0.bundle = now
        $0.need = nil
        $0.text = now.textState
        $0.images = now.imageState
        if now.rest == nil { $0.textRetry = nil }
      }
      for file in (saved ? unused : part.files).values {
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(file.name))
      }
      return saved ? nil : .storage
    } catch {
      let trouble = Trouble(error)
      guard error is NoText else { return trouble }
      // 伺服器沒有這一章的本文：記下來，不要每次都問，其他章照補。
      let saved = update([id], later: later) {
        guard var now = $0.bundle, now.folder == content.folder, now.rest?.remove(n) != nil else { return }
        now.lost = (now.lost ?? []).union([n])
        if now.rest?.isEmpty == true { now.rest = nil }
        $0.bundle = now
        $0.text = now.textState
        $0.images = now.imageState
        if now.rest == nil { $0.textRetry = nil }
      }
      return saved ? .content : .storage
    }
  }
  // 補齊整本書：從正在看的往後，再回頭補前面。
  @discardableResult func finish(_ id: String, later: Bool = false) async -> Trouble? {
    guard let row = records[id], let rest = row.bundle?.rest, finishing.insert(id).inserted
    else { return nil }
    defer { finishing.remove(id) }
    let now = readers[id]?.session?.chapter ?? row.local?.ch ?? row.entry.progress?.ch ?? 0
    let order = rest.filter { $0 >= now }.sorted() + rest.filter { $0 < now }.sorted()
    let result = await run(order) { n in await self.chapter(id, n, later: later) }
    // 真的缺內文的章已經記下來、不在 rest 裡；還有剩的才算沒補完。
    if let problem = result.problem, records[id]?.bundle?.rest != nil { textFailed(id, problem, later: later) }
    // 一章都沒拿到，也算這本書沒成功。
    return result.stop ?? (result.failed == order.count ? result.problem : nil)
  }
  // 最多四個同時做。連續三個連不上就停，stop 是停下來的原因；problem 是最後一個沒成功的原因。
  private func run<Job: Sendable>(
    _ queue: [Job], step: (Int) -> Void = { _ in },
    _ work: @escaping @MainActor (Job) async -> Trouble?
  ) async -> (stop: Trouble?, problem: Trouble?, failed: Int) {
    var streak = Streak()
    var started = 0
    var done = 0
    var stop: Trouble?
    var problem: Trouble?
    var failed = 0
    await withTaskGroup(of: Trouble?.self) { group in
      while true {
        while stop == nil, started < queue.count, !Task.isCancelled,
          streak.allows(running: started - done)
        {
          let job = queue[started]
          started += 1
          group.addTask { await work(job) }
        }
        step(done)
        guard let trouble = await group.next() else { break }
        done += 1
        if stop == nil, let trouble {
          problem = trouble
          failed += 1
        }
        if stop == nil, streak.add(trouble) {
          stop = trouble
          group.cancelAll()
        }
      }
    }
    return Task.isCancelled ? (.cancelled, .cancelled, failed) : (stop, problem, failed)
  }
  // 只補缺的圖。room 是這一項的圖最多能占多少。
  // urgent：使用者正在看這一篇，插到背景前面。
  @discardableResult func pictures(_ id: String, room: Int64, later: Bool = false, urgent: Bool = false) async -> Trouble?
  {
    let (gate, outside, resting, send, sendOutside) = (imageGate, outsideGate, resting, fetch, fetchOutside)
    if urgent {
      await gate.favor(id)
      await outside.favor(id)
    }
    defer {
      if urgent {
        Task {
          await gate.unfavor(id)
          await outside.unfavor(id)
        }
      }
    }
    // 同一項已經有人在抓：等它存好，再看還缺什麼。不然同一張會存兩份，多的清不掉。
    while picturing[id] != nil { await withCheckedContinuation { picturing[id]?.append($0) } }
    guard let env, records[id]?.bundle?.lacksPictures == true else { return nil }
    picturing[id] = []
    defer { picturing.removeValue(forKey: id)?.forEach { $0.resume() } }
    // 舊紀錄只有張數：輪到它抓圖時才從手機裡的內文找網址，打開 App 不用等。
    if let old = records[id]?.bundle, old.external > 0, let found = await old.outsidePictures(root: env.root) {
      update([id], later: later) {
        guard $0.bundle?.folder == old.folder else { return }
        $0.learn(found)
      }
    }
    guard let content = records[id]?.bundle, !content.wanted.isEmpty else { return nil }
    let job = Pictures(root: env.root, room: room) { path in
      guard Outside.isOutside(path) else { return try await gate.run(path, owner: id, send) }
      return try await outside.run(path, owner: id) { try await resting.run($0, sendOutside) }
    }
    hold(content.folder)
    defer { release(content.folder) }
    let result = await job.run(content) { files in
      self.landed(id, content.folder, files, later: later)
    }
    let saved = update([id], later: later) {
      guard $0.bundle?.folder == content.folder else { return }
      // 等的時候可能有別人也補了東西，只加自己的。
      $0.bundle?.files.merge(result.files) { old, _ in old }
      let broken = ($0.bundle?.broken ?? []).union(result.broken)
      $0.bundle?.broken = broken.isEmpty ? nil : broken
      $0.bundle?.shaky = result.shaky.isEmpty ? nil : result.shaky
      $0.need = result.need
      $0.images = $0.bundle?.imageState ?? .none
      if result.shaky.isEmpty {
        $0.imageRetry = nil
      } else if later {
        $0.imageRetry = $0.imageRetry ?? Retry()
        $0.imageRetry?.fail()
      }
    }
    guard saved else {
      let folder = env.root.appendingPathComponent(content.folder)
      for file in result.files.values { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file.name)) }
      return .storage
    }
    return result.trouble
  }
  private func landed(_ id: String, _ folder: String, _ files: [String: Content.File], later: Bool) -> Bool {
    update([id], later: later) {
      guard $0.bundle?.folder == folder else { return }
      $0.bundle?.files.merge(files) { old, _ in old }
      $0.images = $0.bundle?.imageState ?? .none
    }
  }
  private func wantsImages(_ row: Record) -> Bool {
    guard wifi, row.visible else { return false }
    if row.pinned || row.opened != nil { return true }
    switch policy.images {
    case .none: return false
    case .all: return true
    case .days(let n):
      return max(row.entry.addedAt, row.firstSeen).timeIntervalSinceNow >= -86400 * Double(n)
    }
  }
  // 補內容自己跑，不擋書目更新與送進度。
  private func startFill() {
    guard env != nil else { return }
    fillAgain = true
    guard filler == nil else { return }
    filler = Task {
      await checker?.value
      while fillAgain, !Task.isCancelled {
        fillAgain = false
        await fill()
      }
      show()
      fillPhase = .idle
      showPhase()
      filler = nil
      if fillAgain { startFill() }  // 取消之後又有人要補
    }
  }
  private func fill() async {
    guard await fillTexts() else { return }
    // 照順序往下分空間，分完就停。排在後面、已經在手機裡的，等一下由 evict 讓位。
    let order = ranked()
    let total = order.filter { wantsImages($0) && $0.bundle?.lacksPictures == true }.count
    var room = policy.limitBytes
    for row in order where keepsText(row) { room -= row.bundle?.usage.text ?? 0 }
    var done = 0
    var streak = Streak()
    for id in order.map(\.entry.id) {
      guard let row = records[id], let content = row.bundle else { continue }
      if wantsImages(row), content.lacksPictures, row.imageRetry?.waits != true {
        guard status.link == .online, !Task.isCancelled else { return }
        fillPhase = .images(done: done, total: total)
        showPhase()
        let left = room - (keepsText(row) ? 0 : content.usage.text)
        if !row.pinned, left <= 0 || (row.need ?? 0) > left { break }
        let trouble = await pictures(id, room: row.pinned ? .max : left, later: true)
        if streak.add(trouble) {
          judge(trouble)
          return
        }
        done += 1
      }
      room -= records[id].map(evictable) ?? 0
    }
    await evict()
  }
  // 四篇同時抓。出過錯的排最後，還沒到再試時間的先跳過。回傳 false 表示連線有問題，停住。
  private func fillTexts() async -> Bool {
    guard status.link == .online else { return false }
    let rows = ranked().filter { row in
      guard row.visible, row.textRetry?.waits != true else { return false }
      if row.bundle?.rest != nil { return true }  // 讀到一半的書，補齊
      if let saved = row.bundle { return wifi && saved.checked.timeIntervalSinceNow < -604800 }
      return row.pinned || keepsText(row)
    }
    let queue = (rows.filter { $0.textRetry == nil } + rows.filter { $0.textRetry != nil })
      .map(\.entry.id)
    let (stop, _, _) = await run(queue, step: { done in
      fillPhase = .texts(done: done, total: queue.count)
      showPhase()
    }) { id in await self.cache(id, later: true) }
    guard let stop else { return status.link == .online }
    judge(stop)
    return false
  }
}

// 背景讀書櫃。平常用 task 等；第一個畫面前可以用 wait 短短等一下。
final class EarlyLoad: Sendable {
  let task: Task<(Disk, [Record]), Error>
  private let result: Box
  private final class Box: Sendable {
    let done = DispatchSemaphore(value: 0), value = Mutex<(Disk, [Record])?>(nil)
  }
  init(_ root: URL) {
    let box = Box()
    result = box
    task = Task.detached(priority: .userInitiated) {
      defer { box.done.signal() }
      let db = try Disk(root: root)
      let rows = try await db.load()
      box.value.withLock { $0 = (db, rows) }
      return (db, rows)
    }
  }
  func wait(_ seconds: Double) -> (Disk, [Record])? {
    guard result.done.wait(timeout: .now() + seconds) == .success else { return nil }
    result.done.signal()
    return result.value.withLock { $0 }
  }
}

// 整批寫書目的同時，被別的動作改過的項目。那些已經存了比較新的，整批寫的要跳過。
final class Touched: Sendable {
  private let set = Mutex(Set<String>())
  func add(_ ids: [String]) { set.withLock { $0.formUnion(ids) } }
  // 換了識別碼的新舊兩筆要一起存，有一筆被改過就一起跳過。
  func ids(with groups: [[String]]) -> Set<String> {
    let now = set.withLock { $0 }
    return groups.filter { !now.isDisjoint(with: $0) }.reduce(now) { $0.union($1) }
  }
}

// 清掉中斷留下的暫存與沒登記的舊版本。一小時內的不動，可能正在寫。
private func sweep(root: URL, rows: [Record]) {
  let fm = FileManager.default
  for row in rows {
    let id = "content/" + row.entry.id
    for name in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(id).path)) ?? [] {
      let file = root.appendingPathComponent(id + "/" + name)
      guard UUID(uuidString: name.replacingOccurrences(of: ".partial", with: "")) != nil,
        row.bundle?.folder != id + "/" + name,
        let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
        date.timeIntervalSinceNow < -3600
      else { continue }
      try? fm.removeItem(at: file)
    }
  }
}

extension Position {
  func samePlace(_ other: Position) -> Bool {
    guard ch == other.ch else { return false }
    if off != nil, other.off != nil { return off == other.off && cue == other.cue }
    // 書目只給章與百分比，沒有字的位置時用百分比比。
    if off != other.off, let all, let there = other.all { return abs(all - there) < 0.001 }
    return off == other.off && frac == other.frac && all == other.all && sec == other.sec
  }
}

extension LibraryStore {
  func choose(_ id: String, _ choice: ConflictChoice) {
    update(id) { row in
      guard let remote = row.conflict, var p = choice == .here ? row.local : remote else { return }
      row.baseAt = max(remote.at, row.local?.at ?? 0)
      row.baseVerified = true
      p.at = max(Int64(Date().timeIntervalSince1970 * 1000), (row.baseAt ?? 0) + 1)
      row.local = p
      row.conflict = nil
      row.verifying = nil
      row.dead = false
    }
    if choice == .there, let p = records[id]?.local { playback.follow(id, p) }
  }

  func remote(_ path: String) async throws -> Position? {
    // 還沒有位置時回空的；有東西但看不懂，也只能當作沒有。
    struct Answer: Decodable {
      enum Keys: CodingKey {}
      let position: Position?
      init(from decoder: Decoder) throws {
        _ = try decoder.container(keyedBy: Keys.self)
        position = try? Position(from: decoder)
      }
    }
    return try JSONDecoder().decode(Answer.self, from: await fetch(path)).position
  }

  // alive：剛剛才連上過伺服器，這時單筆失敗就是那一筆的問題。
  func flush(alive: Bool = false) async {
    guard status.link != .unauthorized, env?.allowsWrites == true else { return }
    flushAgain = true
    guard !flushing else { return }
    flushing = true
    defer { flushing = false }
    answered = alive
    while flushAgain {
      flushAgain = false
      var streak = Streak()
      var failed = [String]()
      var last: Trouble?
      var stopped = false
      for id in waitingToSend() {
        let trouble = await send(id)
        stopped = streak.add(trouble)
        if streak.count > 0 {
          failed.append(id)
          last = trouble
        } else if stopped {
          last = trouble
        }
        if stopped { break }
      }
      // 伺服器一次都沒回應過，就是連不上，不算哪一筆的錯，也不拉長等待。
      if stopped || !answered { judge(last) }
      if answered {
        update(failed) {
          $0.sendRetry = $0.sendRetry ?? Retry()
          $0.sendRetry?.fail()
        }
      }
      if stopped { return }
      if let trouble = await flushSettings() { judge(trouble); return }
      if let trouble = await flushMarks() { judge(trouble); return }
      await alignMarks()
      await followShares()
    }
  }
  private func waitingToSend() -> [String] {
    records.values.filter {
      $0.baseAt != nil && $0.local != nil && $0.visible && !$0.dead && $0.conflict == nil
        && $0.sendRetry?.waits != true
    }.sorted { ($0.sendRetry?.count ?? 0, $0.local!.at) < ($1.sendRetry?.count ?? 0, $1.local!.at) }
      .map(\.entry.id)
  }
  private func send(_ id: String) async -> Trouble? {
    guard let row = records[id], row.visible, !row.dead, row.conflict == nil, !waitsForUndo(id),
      let base = row.baseAt, let current = row.local
    else { return nil }
    let p = row.verifying ?? current
    let path = "/api/progress/" + id
    let mine = Set(row.sent ?? [])
    // 等回應時人可能已經選了要用哪一邊，基準就變了。這時晚到的答案不算，重新問一次。
    func stale() -> Bool {
      guard records[id]?.baseAt != base else { return false }
      flushAgain = true
      return true
    }
    func delivered(_ position: Position) {
      let saved = update(id) {
        $0.verifying = nil
        $0.sent = nil
        $0.sendRetry = nil
        $0.entry.progress = position
        $0.baseAt = $0.local == p ? nil : position.at
      }
      if saved, records[id]?.baseAt != nil { flushAgain = true }
    }
    do {
      if row.verifying == nil {
        let latest = try await remote(path)
        answered = true
        guard records[id]?.local == current else {
          flushAgain = true
          return nil
        }
        let same = latest?.samePlace(p) == true
        if let latest, latest.at > base, !same, !mine.contains(latest.at) {
          update(id) { $0.conflict = latest }
          return nil
        }
        if !same || (latest?.at ?? 0) < p.at {
          // 記不下「這筆是我送的」就先不送，不然之後會把自己送的當成另一台。
          guard update(id, { $0.sent = ($0.sent ?? []) + [p.at] }) else { return .storage }
          try await put(path, JSONEncoder().encode(p))
          if stale() { return nil }
        }
        update(id) { $0.verifying = p }
      }
      let history = try JSONDecoder().decode(
        Rows<Position>.self, from: await fetch(path + "/history")).good
      answered = true
      if stale() { return nil }
      let race = history.filter { $0.at > base && !mine.contains($0.at) && !$0.samePlace(p) }
        .max { $0.at < $1.at }
      if let race {
        update(id) {
          $0.verifying = nil
          $0.conflict = race
        }
      } else {
        delivered(p)
      }
    } catch let failure as HTTPFailure where failure.code == 409 {
      do {
        let other = try await remote(path)
        if stale() { return nil }
        guard let other else {
          // 伺服器說它的比較新，給的時間卻看不懂，再送也一樣。
          update(id) { $0.dead = true }
          return nil
        }
        if other.samePlace(p) { delivered(other) } else { update(id) { $0.conflict = other } }
      } catch { return Trouble(error) }
    } catch let failure as HTTPFailure where [400, 404].contains(failure.code) {
      if stale() { return nil }
      update(id) { $0.dead = true }
    } catch {
      let trouble = Trouble(error)
      // 回來的東西看不懂，留著下次再問。
      return trouble == .content ? .server : trouble
    }
    return nil
  }
}

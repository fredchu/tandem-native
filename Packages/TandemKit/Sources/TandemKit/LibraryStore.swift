import Foundation
import Network
import Observation

@MainActor @Observable
public final class LibraryStore {
  public private(set) var items: [LibraryItem] = []
  public private(set) var isLoaded = false
  public private(set) var status = SyncStatus()
  @ObservationIgnored var records: [String: Record] = [:]
  @ObservationIgnored var disk: Disk?
  @ObservationIgnored var env: TandemEnvironment?
  @ObservationIgnored var fetch: @Sendable (String) async throws -> Data = { _ in
    throw ReaderError.missing
  }
  @ObservationIgnored private var refreshing = false
  @ObservationIgnored var put: @MainActor (String, Data) async throws -> Void = { _, _ in }
  @ObservationIgnored var flushing = false
  @ObservationIgnored private var flushAgain = false
  @ObservationIgnored private var filler: Task<Void, Never>?
  @ObservationIgnored private var fillAgain = false
  @ObservationIgnored private var fillPhase = SyncStatus.Phase.idle
  @ObservationIgnored private var unshown = Set<String>()  // 背景補好、還沒反映到畫面的
  @ObservationIgnored private var shower: Task<Void, Never>?
  @ObservationIgnored private var checker: Task<Void, Never>?
  @ObservationIgnored private var reading = [String: Int]()  // 正在閱讀的檔案版本，不可刪
  @ObservationIgnored var readers = [String: WeakReader]()
  @ObservationIgnored private var monitor: NWPathMonitor?
  public private(set) var policy = StoragePolicy()
  @ObservationIgnored var wifi = false
  @ObservationIgnored var interruptAt: Int?
  @ObservationIgnored var beforePublish: (() -> Void)?  // 測試用：資料庫寫完、畫面更新前
  public init(environment: TandemEnvironment) {
    env = environment
    put = { path, body in _ = try await Transport.send(environment, path, body) }
    fetch = { try await Transport.send(environment, $0) }
  }
  private init(items: [LibraryItem], status: SyncStatus) {
    self.items = items
    self.status = status
    isLoaded = true
  }
  public static func preview(_ items: [LibraryItem], status: SyncStatus = SyncStatus())
    -> LibraryStore
  {
    LibraryStore(items: items, status: status)
  }
  public func start() {
    if monitor == nil, env != nil {
      let path = NWPathMonitor()
      monitor = path
      path.pathUpdateHandler = { [weak self] path in
        Task { @MainActor in
          guard let self else { return }
          self.wifi = path.usesInterfaceType(.wifi)
          if path.status == .satisfied { await self.refresh() }
        }
      }
      path.start(queue: DispatchQueue(label: "Tandem.Network"))
    }
    Task { await refresh() }
  }
  public func refresh() async {
    guard !refreshing, env != nil else { return }
    refreshing = true
    showPhase()
    defer {
      refreshing = false
      showPhase()
    }
    do {
      try await open()
      let data = try await fetch("/api/library")
      let catalog = try await Task.detached { try JSONDecoder().decode(Catalog.self, from: data) }
        .value
      let entries = catalog.items + catalog.rejected.compactMap { records[$0]?.entry }
      status.link = catalog.rejected.isEmpty ? .online : .serverError
      guard !entries.isEmpty, Set(entries.map(\.id)).count == entries.count,
        entries.allSatisfy({
          $0.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
        })
      else { return }
      try await reconcile(entries)
      await flush()
      startFill()
    } catch {
      isLoaded = true
      if note(error) { status.link = .serverError }
    }
  }

  // 先把書櫃放上畫面，檔案在不在等一下背景再查。
  private func open() async throws {
    guard disk == nil, let root = env?.root else { return }
    let (db, rows) = try await Task.detached {
      let db = try Disk(root: root)
      return (db, try await db.load())
    }.value
    disk = db
    policy = try db.read("policy") ?? policy
    status.lastSuccess = try db.read("sync")
    publish(rows)
    isLoaded = true
    checker = Task {
      let (texts, pictures) = await Task.detached(priority: .utility) {
        var texts = [String: String]()
        var pictures = [String: String]()
        for row in rows {
          guard let content = row.bundle else { continue }
          if !content.valid(root: root) {
            texts[row.entry.id] = content.folder
          } else if !content.valid(root: root, images: true) {
            pictures[row.entry.id] = content.folder
          }
        }
        return (texts, pictures)
      }.value
      update(Array(texts.keys)) { row in
        guard row.bundle?.folder == texts[row.entry.id] else { return }
        row.bundle = nil
        row.text = .queued
        row.images = .none
      }
      update(Array(pictures.keys)) { row in
        guard let content = row.bundle, content.folder == pictures[row.entry.id] else { return }
        // 只留下真的還在的圖，缺的之後會補。
        row.bundle?.files = content.files.filter { !$0.value.image || content.has($0.key, root: root) }
        row.images = .partial
      }
      Task.detached(priority: .utility) { sweep(root: root, rows: rows) }
    }
  }

  // 記下連線狀況。回傳 true 表示是內容本身壞掉，跟連線無關。
  private func note(_ error: Error) -> Bool {
    if isBrokenContent(error) { return true }
    if let code = (error as? HTTPFailure)?.code {
      // 轉址代表被帶去登入頁，跟 401 一樣是身分沒帶到。
      status.link = [401, 403].contains(code) || (300..<400).contains(code)
        ? .unauthorized : .serverError
    } else if error is URLError {
      status.link = .offline
    } else if !(error is CancellationError) {
      status.link = .serverError
    }
    return false
  }
  private func showPhase() {
    let phase = refreshing ? .library : fillPhase
    if status.phase != phase { status.phase = phase }
  }

  private func reconcile(_ entries: [Entry]) async throws {
    struct Detail: Decodable { var movedFrom: [String]? }
    let ids = Set(entries.map(\.id))
    let absent = Set(records.keys).subtracting(ids)
    guard let disk else { return }
    let paused = try disk.pausesRemoval(ids, previous: items.count, now: Date())
    var moves = [String: [String]]()
    var deferred = Set<String>()
    if !absent.isEmpty {
      let fresh = entries.filter { records[$0.id] == nil }
      let request = fetch
      for offset in stride(from: 0, to: fresh.count, by: 4) {
        await withTaskGroup(of: (String, [String]?).self) { group in
          for e in fresh.dropFirst(offset).prefix(4) {
            group.addTask {
              do {
                let detail = try JSONDecoder().decode(
                  Detail.self, from: await request("/api/item/" + e.id))
                return (e.id, detail.movedFrom ?? [])
              } catch { return (e.id, nil) }
            }
          }
          for await (id, old) in group {
            if let old { moves[id] = old.filter(absent.contains) } else { deferred.insert(id) }
          }
        }
      }
    }
    let entries = entries.filter { !deferred.contains($0.id) }
    guard !entries.isEmpty else { return }
    let now = Date()
    let base = records
    var next = merge(entries, absent: absent, moves: moves, now: now)
    let rows = entries.map(\.id) + absent
    let changed = rows.compactMap { next[$0] }.filter { base[$0.entry.id] != $0 }
    try await Task.detached { try disk.save(changed, at: now) }.value
    beforePublish?()
    // 寫入期間可能剛好有人釘選、留下進度或補好內容：用現在的資料重新合併一次。
    if records != base {
      let first = next
      next = merge(entries, absent: absent, moves: moves, now: now)
      try disk.save(next.filter { first[$0.key] != $0.value || records[$0.key] != base[$0.key] }.map(\.value))
    }
    if next != records || items.map(\.id) != entries.map(\.id) {
      publish(rows.compactMap { next[$0] })
    }
    status.lastSuccess = now
    if !paused && deferred.isEmpty {
      for id in absent {
        guard let row = records[id], row.baseAt == nil, !row.pinned,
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
      let oldProgress = row.entry.progress
      row.entry = e
      // 同一筆時，書目只給摘要，手機上的比較完整。
      if let oldProgress, oldProgress.at >= (e.progress?.at ?? 0) {
        row.entry.progress = oldProgress
      }
      for id in moves[e.id] ?? [] {
        guard var old = next[id] else { continue }
        row.pinned = row.pinned || old.pinned
        row.firstSeen = min(row.firstSeen, old.firstSeen)
        row.opened = max(row.opened ?? .distantPast, old.opened ?? .distantPast)
        if row.opened == .distantPast { row.opened = nil }
        if let p = old.local, p.at > (row.local?.at ?? 0) {
          row.local = p
          row.baseAt = old.baseAt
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
    unshown = []
    counts()
  }
  private func display(_ row: Record) -> LibraryItem {
    var item = row.item
    if let root = env?.root, let content = row.bundle, let path = content.cover {
      item.coverFile = content.url(path, root: root)
    }
    return item
  }
  private func counts() {
    var next = status
    next.pendingWrites = records.values.filter { $0.baseAt != nil && !$0.dead }.count
    next.deadWrites = records.values.filter(\.dead).count
    if next != status { status = next }
  }
  func update(_ id: String, _ change: (inout Record) -> Void) { update([id], change) }
  // later：背景工作用，畫面最多半秒更新一次。
  func update(_ ids: [String], later: Bool = false, _ change: (inout Record) -> Void) {
    var rows = [Record]()
    for id in ids {
      guard var row = records[id] else { continue }
      change(&row)
      if row != records[id] { rows.append(row) }
    }
    guard !rows.isEmpty else { return }
    do { try disk?.save(rows) } catch {
      status.link = .serverError
      return
    }
    for row in rows {
      records[row.entry.id] = row
      unshown.insert(row.entry.id)
      readers[row.entry.id]?.session?.refresh(row)
    }
    counts()
    if !later {
      show()
    } else if shower == nil {
      shower = Task {
        try? await Task.sleep(for: .milliseconds(500))
        show()
      }
    }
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
    if on && status.link == .online && records[id]?.images != .complete {
      Task {
        if records[id]?.bundle == nil { await cache(id) }
        if wifi { await pictures(id, room: .max) }
        await evict()
      }
    }
  }
  public func markFinished(_ id: String) { mark(id, 1) }
  public func restart(_ id: String) { mark(id, 0) }
  private func mark(_ id: String, _ value: Double) {
    if env == nil, let i = items.firstIndex(where: { $0.id == id }) {
      items[i].progress = value
      items[i].progressAt = .now
    }
    update(id) { row in
      row.baseAt = row.baseAt ?? row.entry.progress?.at ?? 0
      row.local = Position(
        ch: value == 0 ? 0 : max(0, row.item.chapters - 1), frac: value, all: value,
        at: Int64(Date().timeIntervalSince1970 * 1000))
    }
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
    for row in ranked().reversed() where size > policy.limitBytes {
      guard !row.pinned, let content = row.bundle, reading[content.folder] == nil else { continue }
      let keep = keepsText(row)
      let removing = content.files.filter { !keep || $0.value.image }
      guard !removing.isEmpty else { continue }
      update(row.entry.id) {
        $0.images = .none
        $0.need = max($0.need ?? 0, content.usage.images)
        if keep {
          $0.bundle?.files = content.files.filter { !$0.value.image }
        } else {
          $0.bundle = nil
          $0.text = .none
        }
      }
      for (path, file) in removing where records[row.entry.id]?.bundle?.files[path] == nil {
        if let url = content.url(path, root: root) { try? FileManager.default.removeItem(at: url) }
        size -= file.bytes
      }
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

  // 抓一項的文字。
  func cache(_ id: String, later: Bool = false) async {
    guard let env, let row = records[id], row.visible else { return }
    let job = Download(
      root: env.root, id: id, interrupt: interruptAt, fetch: fetch, previous: row.bundle)
    do {
      let content = try await Task.detached { try await job.run() }.value
      guard records[id]?.bundle?.folder == row.bundle?.folder, records[id]?.visible == true else {
        discard(content.folder)
        return
      }
      update([id], later: later) {
        if $0.bundle?.pictures != content.pictures { $0.need = nil }
        $0.bundle = content
        $0.text = .complete
        $0.images = content.missing == 0 ? .complete : .partial
      }
      if let old = row.bundle { discard(old.folder) }
    } catch {
      if note(error), records[id]?.bundle == nil {
        update([id], later: later) { $0.text = .failed }
      }
    }
  }
  // 只補缺的圖。room 是這一項的圖最多能占多少。
  func pictures(_ id: String, room: Int64, later: Bool = false) async {
    guard let env, let content = records[id]?.bundle, !content.wanted.isEmpty else { return }
    let job = Pictures(root: env.root, room: room, fetch: fetch)
    hold(content.folder)
    defer { release(content.folder) }
    let result = await Task.detached { await job.run(content) }.value
    update([id], later: later) {
      guard $0.bundle?.folder == content.folder else { return }
      $0.bundle = result.content
      $0.need = result.need
      $0.images = result.content.missing == 0 ? .complete : .partial
    }
    if let error = result.halt { _ = note(error) }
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
      while fillAgain {
        fillAgain = false
        await fill()
      }
      show()
      fillPhase = .idle
      showPhase()
      filler = nil
    }
  }
  private func fill() async {
    let texts = ranked().filter { row in
      guard row.visible else { return false }
      if let saved = row.bundle { return wifi && saved.checked.timeIntervalSinceNow < -604800 }
      return row.pinned || keepsText(row)
    }
    for (i, row) in texts.enumerated() {
      guard status.link == .online else { return }
      fillPhase = .texts(done: i, total: texts.count)
      showPhase()
      await cache(row.entry.id, later: true)
    }
    // 照順序往下分空間，分完就停。排在後面、已經在手機裡的，等一下由 evict 讓位。
    let order = ranked()
    let total = order.filter { wantsImages($0) && $0.bundle?.wanted.isEmpty == false }.count
    var room = policy.limitBytes
    for row in order where keepsText(row) { room -= row.bundle?.usage.text ?? 0 }
    var done = 0
    for id in order.map(\.entry.id) {
      guard let row = records[id], let content = row.bundle else { continue }
      if wantsImages(row), !content.wanted.isEmpty {
        guard status.link == .online else { return }
        fillPhase = .images(done: done, total: total)
        showPhase()
        let left = room - (keepsText(row) ? 0 : content.usage.text)
        if !row.pinned, left <= 0 || (row.need ?? 0) > left { break }
        await pictures(id, room: row.pinned ? .max : left, later: true)
        done += 1
      }
      room -= records[id].map(evictable) ?? 0
    }
    await evict()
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
      p.at = max(Int64(Date().timeIntervalSince1970 * 1000), (row.baseAt ?? 0) + 1)
      row.local = p
      row.conflict = nil
      row.verifying = nil
      row.dead = false
    }
  }

  func remote(_ path: String) async throws -> Position? {
    let bytes = try await fetch(path)
    if let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], json.isEmpty {
      return nil
    }
    return try JSONDecoder().decode(Position.self, from: bytes)
  }

  func flush() async {
    guard env?.allowsWrites == true else { return }
    flushAgain = true
    guard !flushing else { return }
    flushing = true
    defer { flushing = false }
    while flushAgain {
      flushAgain = false
      for id in records.values.filter({ $0.baseAt != nil }).map(\.entry.id) {
        guard await send(id) else { return }
      }
    }
  }
  // 回傳 false 表示連線或身分有問題，整個清單先停住。
  private func send(_ id: String) async -> Bool {
    guard let row = records[id], row.visible, !row.dead, row.conflict == nil,
      let base = row.baseAt, let current = row.local
    else { return true }
    let p = row.verifying ?? current
    let path = "/api/progress/" + id
    let mine = Set(row.sent ?? [])
    func delivered(_ position: Position) {
      update(id) {
        $0.verifying = nil
        $0.sent = nil
        $0.entry.progress = position
        $0.baseAt = $0.local == p ? nil : position.at
      }
      if records[id]?.baseAt != nil { flushAgain = true }
    }
    do {
      if row.verifying == nil {
        let latest = try await remote(path)
        guard records[id]?.local == current else {
          flushAgain = true
          return true
        }
        let same = latest?.samePlace(p) == true
        if let latest, latest.at > base, !same, !mine.contains(latest.at) {
          update(id) { $0.conflict = latest }
          return true
        }
        if !same || (latest?.at ?? 0) < p.at {
          update(id) { $0.sent = ($0.sent ?? []) + [p.at] }
          try await put(path, JSONEncoder().encode(p))
        }
        update(id) { $0.verifying = p }
      }
      let history = try JSONDecoder().decode(
        [Position].self, from: await fetch(path + "/history"))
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
        guard let other = try await remote(path) else { return true }
        if other.samePlace(p) { delivered(other) } else { update(id) { $0.conflict = other } }
      } catch {
        _ = note(error)
        return false
      }
    } catch let failure as HTTPFailure where [400, 404].contains(failure.code) {
      update(id) { $0.dead = true }
    } catch {
      if note(error) { status.link = .serverError }
      return false
    }
    return true
  }
}

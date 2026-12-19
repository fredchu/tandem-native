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
  @ObservationIgnored private var filling = false
  @ObservationIgnored private var monitor: NWPathMonitor?
  public private(set) var policy = StoragePolicy()
  @ObservationIgnored var wifi = false
  @ObservationIgnored var interruptAt: Int?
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
    guard !refreshing, let env else { return }
    refreshing = true
    defer {
      refreshing = false
      status.phase = .idle
    }
    do {
      if disk == nil {
        let (db, rows) = try await Task.detached {
          let db = try Disk(root: env.root)
          var list = try db.load()
          let contentRoot = env.root.appendingPathComponent("content")
          let fm = FileManager.default
          let snapshot = list
          let live = Set(snapshot.compactMap { $0.bundle?.folder })
          Task.detached(priority: .utility) {
            for row in snapshot {
              let dir = contentRoot.appendingPathComponent(row.entry.id)
              for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] {
                guard UUID(uuidString: name.replacingOccurrences(of: ".partial", with: "")) != nil,
                  !live.contains("content/" + row.entry.id + "/" + name)
                else { continue }
                let file = dir.appendingPathComponent(name)
                if let date = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  date.timeIntervalSinceNow < -3600
                {
                  try? fm.removeItem(at: file)
                }
              }
            }
          }
          for i in list.indices {
            guard let content = list[i].bundle else { continue }
            if !content.valid(root: env.root) {
              list[i].text = .queued
              list[i].bundle = nil
              list[i].images = .none
            } else if !content.valid(root: env.root, images: true) {
              list[i].images = .partial
            }
          }
          return (db, list)
        }.value
        disk = db
        policy = try db.read("policy") ?? policy
        status.lastSuccess = try db.read("sync")
        publish(rows)
        isLoaded = true
      }
      status.phase = .library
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
      await fill()
    } catch {
      isLoaded = true
      if [401, 403].contains((error as? HTTPFailure)?.code ?? 0) {
        status.link = .unauthorized
      } else if error is URLError {
        status.link = .offline
      } else {
        status.link = .serverError
      }
    }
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
      if let oldProgress, oldProgress.at > (e.progress?.at ?? 0) {
        row.entry.progress = oldProgress
      }
      for id in moves[e.id] ?? [] {
        guard var old = next[id] else { continue }
        row.pinned = row.pinned || old.pinned
        row.firstSeen = min(row.firstSeen, old.firstSeen)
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
    let rows = (entries.map(\.id) + absent).compactMap { next[$0] }
    let changed = rows.filter { records[$0.entry.id] != $0 }
    let prior = records
    try await Task.detached { try disk.save(changed, at: now) }.value
    // 資料庫寫入期間可能剛好有人釘選或留下進度。
    var concurrent = [Record]()
    for (id, current) in records where prior[id] != current {
      var merged = current
      if let updated = next[id] {
        merged.entry = updated.entry
        merged.visible = updated.visible
      }
      next[id] = merged
      concurrent.append(merged)
    }
    if !concurrent.isEmpty { try disk.save(concurrent) }
    if !changed.isEmpty || items.map(\.id) != entries.map(\.id) {
      publish(rows.compactMap { next[$0.entry.id] })
    }
    status.lastSuccess = now
    if !paused && deferred.isEmpty {
      for id in absent where records[id]?.baseAt == nil && records[id]?.pinned == false {
        if let folder = env?.root.appendingPathComponent("content/" + id),
          FileManager.default.fileExists(atPath: folder.path)
        {
          try? FileManager.default.removeItem(at: folder)
        }
      }
    }
  }
  private func publish(_ rows: [Record]) {
    records = Dictionary(uniqueKeysWithValues: rows.map { ($0.entry.id, $0) })
    items = rows.filter(\.visible).map(display)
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
    status.pendingWrites = records.values.filter { $0.baseAt != nil && !$0.dead }.count
    status.deadWrites = records.values.filter(\.dead).count
  }
  func update(_ id: String, _ change: (inout Record) -> Void) {
    guard var row = records[id] else { return }
    change(&row)
    do { try disk?.save([row]) } catch {
      status.link = .serverError
      return
    }
    records[id] = row
    if let i = items.firstIndex(where: { $0.id == id }) { items[i] = display(row) }
    counts()
  }
  public func setPinned(_ id: String, _ on: Bool) {
    if env == nil, let i = items.firstIndex(where: { $0.id == id }) { items[i].pinned = on }
    update(id) { $0.pinned = on }
    if on && status.link == .online && records[id]?.images != .complete {
      Task {
        await cache(id, images: wifi)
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
  public func openReader(_ id: String) async throws(ReaderError) -> ReaderSession {
    throw .notOnDevice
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
    if isLoaded { Task { await fill() } }
  }
  public func storageUsage() async -> StorageUsage {
    records.values.reduce(into: StorageUsage()) { total, row in
      guard let u = row.bundle?.usage else { return }
      total.text += u.text
      total.images += u.images
    }
  }
  func evict() async {
    guard let root = env?.root else { return }
    let usage = await storageUsage()
    var size = usage.text + usage.images
    let candidates = records.values.filter { !$0.pinned && $0.bundle != nil }.sorted {
      ($0.opened ?? .distantPast) < ($1.opened ?? .distantPast)
    }
    for row in candidates where size > policy.limitBytes {
      guard let content = row.bundle else { continue }
      let id = row.entry.id
      let keep = row.entry.kind == .md || row.entry.source == "Podcast" || row.entry.kind == .audio
      let removing = content.files.filter { !keep || $0.value.image }
      guard !removing.isEmpty else { continue }
      update(id) {
        $0.images = .none
        if keep {
          $0.bundle?.files = content.files.filter { !$0.value.image }
        } else {
          $0.bundle = nil
          $0.text = .none
        }
      }
      for (path, file) in removing where records[id]?.bundle?.files[path] == nil {
        if let url = content.url(path, root: root) { try? FileManager.default.removeItem(at: url) }
        size -= file.bytes
      }
    }
  }

  func cache(_ id: String, images: Bool) async {
    guard let env, let row = records[id], row.visible else { return }
    let job = Download(
      root: env.root, id: id, images: images, interrupt: interruptAt, fetch: fetch,
      previous: row.bundle)
    do {
      let content = try await Task.detached { try await job.run() }.value
      guard records[id]?.bundle?.folder == row.bundle?.folder, records[id]?.visible == true else {
        return
      }
      update(id) {
        $0.bundle = content
        $0.text = .complete
        $0.images = content.missing == 0 ? .complete : .partial
      }
      if let old = row.bundle, records[id]?.bundle?.folder == content.folder {
        try? FileManager.default.removeItem(at: env.root.appendingPathComponent(old.folder))
      }
    } catch {
      if records[id]?.bundle == nil { update(id) { $0.text = .failed } }
      if let e = error as? HTTPFailure, [401, 403].contains(e.code) { status.link = .unauthorized }
    }
  }
  private func wantsImages(_ item: LibraryItem) -> Bool {
    guard wifi else { return false }
    if item.pinned || records[item.id]?.opened != nil { return true }
    switch policy.images {
    case .none: return false
    case .all: return true
    case .days(let n):
      return max(item.added, item.firstSeen).timeIntervalSinceNow >= -86400 * Double(n)
    }
  }
  private func fill() async {
    guard !filling else { return }
    filling = true
    defer {
      filling = false
      status.phase = .idle
    }
    let work = items.filter { item in
      let saved = records[item.id]?.bundle
      if let saved { return wifi && saved.checked.timeIntervalSinceNow < -604800 }
      return item.pinned || item.kind != .epub || item.source == "Podcast"
    }.sorted { $0.pinned && !$1.pinned }
    for (i, item) in work.enumerated() {
      guard status.link == .online else { return }
      status.phase = .texts(done: i, total: work.count)
      await cache(item.id, images: item.pinned && wifi)
    }
    let pending = items.filter { $0.text == .complete && $0.images != .complete && wantsImages($0) }
    for (i, item) in pending.enumerated() {
      guard status.link == .online && wifi else { return }
      status.phase = .images(done: i, total: pending.count)
      await cache(item.id, images: true)
    }
    await evict()
  }
}

extension Position {
  func samePlace(_ other: Position) -> Bool {
    guard ch == other.ch else { return false }
    if off != nil || other.off != nil { return off == other.off && cue == other.cue }
    return frac == other.frac && all == other.all && sec == other.sec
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

  private func remote(_ path: String) async throws -> Position? {
    let bytes = try await fetch(path)
    if let json = try JSONSerialization.jsonObject(with: bytes) as? [String: Any], json.isEmpty {
      return nil
    }
    return try JSONDecoder().decode(Position.self, from: bytes)
  }

  func flush() async {
    guard env?.allowsWrites == true, !flushing else { return }
    flushing = true
    defer { flushing = false }
    for (id, row) in records where row.visible && !row.dead && row.conflict == nil {
      guard let base = row.baseAt, let current = row.local else { continue }
      let p = row.verifying ?? current
      let path = "/api/progress/" + id
      do {
        if row.verifying == nil {
          let latest = try await remote(path)
          guard records[id]?.local == current else { continue }
          if let latest, latest.at > base, !latest.samePlace(p) {
            update(id) { $0.conflict = latest }
            continue
          }
          if latest?.at != p.at || latest?.samePlace(p) != true {
            try await put(path, JSONEncoder().encode(p))
          }
          update(id) { $0.verifying = p }
        }
        let history = try JSONDecoder().decode(
          [Position].self, from: await fetch(path + "/history"))
        let race = history.filter { $0.at > base && !$0.samePlace(p) }.max { $0.at < $1.at }
        update(id) {
          $0.verifying = nil
          if let race {
            $0.conflict = race
          } else {
            $0.entry.progress = p
            $0.baseAt = $0.local == p ? nil : p.at
          }
        }
      } catch let failure as HTTPFailure {
        switch failure.code {
        case 401, 403:
          status.link = .unauthorized
          return
        case 400, 404: update(id) { $0.dead = true }
        case 409:
          if let other = try? await remote(path) { update(id) { $0.conflict = other } }
        default:
          status.link = .serverError
          return
        }
      } catch {
        status.link = error is URLError ? .offline : .serverError
        return
      }
    }
  }
}

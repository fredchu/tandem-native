import Foundation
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
  public init(environment: TandemEnvironment) {
    env = environment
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
  public func start() { Task { await refresh() } }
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
          return (db, try db.load())
        }.value
        disk = db
        status.lastSuccess = try db.read("sync")
        publish(rows)
        isLoaded = true
      }
      status.phase = .library
      let data = try await fetch("/api/library")
      let catalog = try await Task.detached { try JSONDecoder().decode(Catalog.self, from:data) }.value
      let entries = catalog.items + catalog.rejected.compactMap { records[$0]?.entry }
      status.link = catalog.rejected.isEmpty ? .online : .serverError
      guard !entries.isEmpty, Set(entries.map(\.id)).count == entries.count,
        entries.allSatisfy({
          $0.id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil
        })
      else { return }
      try await reconcile(entries)
    } catch {
      isLoaded = true
      if [401,403].contains((error as? HTTPFailure)?.code ?? 0) { status.link = .unauthorized }
      else if error is URLError { status.link = .offline }
      else { status.link = .serverError }
    }
  }

  private func reconcile(_ entries: [Entry]) async throws {
    struct Detail: Decodable { var movedFrom: [String]? }
    let ids = Set(entries.map(\.id))
    let absent = Set(records.keys).subtracting(ids)
    guard let disk else { return }
    let paused = try disk.pausesRemoval(ids,previous:items.count,now:Date())
    var moves = [String: [String]]()
    var deferred = Set<String>()
    if !absent.isEmpty {
      let fresh = entries.filter { records[$0.id] == nil }
      let request = fetch
      for offset in stride(from:0,to:fresh.count,by:4) {
        await withTaskGroup(of:(String,[String]?).self) { group in
          for e in fresh.dropFirst(offset).prefix(4) {
            group.addTask {
              do {
                let detail = try JSONDecoder().decode(Detail.self,from:await request("/api/item/"+e.id))
                return (e.id,detail.movedFrom ?? [])
              } catch { return (e.id,nil) }
            }
          }
          for await (id,old) in group {
            if let old { moves[id] = old.filter(absent.contains) }
            else { deferred.insert(id) }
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
      next[e.id] = row
    }
    let rows = (entries.map(\.id) + absent).compactMap { next[$0] }
    let changed = rows.filter { records[$0.entry.id] != $0 }
    let prior = records
    try await Task.detached { try disk.save(changed,at:now) }.value
    // 資料庫寫入期間可能剛好有人釘選或留下進度。
    var concurrent = [Record]()
    for (id,current) in records where prior[id] != current {
      var merged = current
      if let updated = next[id] {
        merged.entry = updated.entry; merged.visible = updated.visible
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
    items = rows.filter(\.visible).map(\.item)
    counts()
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
    if let i = items.firstIndex(where: { $0.id == id }) { items[i] = row.item }
    counts()
  }
  public func setPinned(_ id: String, _ on: Bool) {
    if env == nil, let i = items.firstIndex(where: { $0.id == id }) { items[i].pinned = on }
    update(id) { $0.pinned = on }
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

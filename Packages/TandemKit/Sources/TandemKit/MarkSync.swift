import Foundation
import Observation

struct MarkWrite: Codable, Sendable {
  var mark: ReaderMark
  var delete = false
  // 畫的當下是哪一版。伺服器看到舊編號才會重新對位置，所以換版後仍照原編號送。
  var origin: String?
  // 清單自己記了座標是不是舊的。試用版存的沒有這個欄位，只能從 origin 回推。
  var tracked: Bool?
  var sending: ReaderMark {
    var mark = mark
    mark.item = origin ?? mark.item
    mark.alignmentSource = nil
    return mark
  }

  func send(_ env: TandemEnvironment) async throws {
    guard mark.id.range(of: "^[a-zA-Z0-9_-]+$", options: .regularExpression) != nil else {
      throw HTTPFailure(code: 400)
    }
    let data = try await Transport.send(env, delete ? "/api/marks/" + mark.id : "/api/marks",
      delete ? Data() : JSONEncoder().encode(sending), method: delete ? "DELETE" : "POST")
    let reply = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    guard delete ? reply?["ok"] as? Bool == true : reply?["id"] as? String == mark.id else {
      throw Trouble.server
    }
  }
}

struct MarkQueue: Codable, Sendable {
  var pending = [MarkWrite]()
  var failed = [MarkWrite]()
  var retry = Retry()
}

@MainActor @Observable final class Annotations {
  var settings = ConversionSettings()
  var queue = MarkQueue()
  var lists = [String: [ReaderMark]]()
  var pendingCount: Int { settings.pending.count + queue.pending.count }
  var failedCount: Int { settings.failed.count + queue.failed.count }
  var revisions = [String: Int]()
  var conversions = [String: Bool]()
  // 已搬到新編號的舊版。畫面可能還開著舊內文，它的清單留在記憶體，不再搬第二次。
  var moved = Set<String>()
  var stale = Set<String>()  // 換過版，位置要等伺服器重新對

  func load(_ db: Disk) throws {
    settings = try db.read("conversionSettings") ?? ConversionSettings()
    queue = try db.read("markQueue") ?? MarkQueue()
  }
}

extension LibraryStore {
  public func marks(for id: String) -> [ReaderMark] {
    // 只供畫面顯示，寫入一律用會傳回錯誤的讀取路徑。
    let placements = readers[id]?.session?.placements ?? [:]
    return marksForPage(id).map { mark in
      guard mark.alignmentSource != nil, let start = placements[mark.id], start >= 0,
        mark.start >= 0, mark.end > mark.start, mark.end - mark.start <= Int.max - start else { return mark }
      return ReaderMark(id: mark.id, item: id, ch: mark.ch, start: start,
        end: start + (mark.end - mark.start), quote: mark.quote, note: mark.note,
        color: mark.color, updated: mark.updated)
    }
  }

  func marksForPage(_ id: String) -> [ReaderMark] {
    (try? savedMarks(id)) ?? []
  }

  // nil 表示本機還沒有這筆資料，只有這時才能採用內文附的畫線。
  private func savedMarks(_ id: String) throws -> [ReaderMark]? {
    if let list = annotations.lists[id] { return list }
    guard let disk else { throw ReaderError.unreadable }
    guard var marks: [ReaderMark] = try disk.read("marks/" + id) else { return nil }
    // 試用版已經搬過的待送畫線，仍可從送出用的原編號辨認。新版存的看清單就好，伺服器可能已經對好了。
    let queue = annotations.queue
    for op in queue.pending + queue.failed where op.mark.item == id && op.origin != nil && op.tracked != true {
      if let i = marks.firstIndex(where: { $0.id == op.mark.id && $0.alignmentSource == nil }) {
        marks[i].alignmentSource = op.origin
      }
    }
    return marks
  }

  private func localMarks(_ id: String) throws -> [ReaderMark] {
    try savedMarks(id) ?? []
  }

  @discardableResult
  public func addMark(_ id: String, selection: ReaderSelection, note: String? = nil) throws -> ReaderMark {
    guard records[id] != nil, selection.ch >= 0, selection.start >= 0,
      selection.end > selection.start else { throw ReaderError.missing }
    let mark = ReaderMark(id: UUID().uuidString, item: id, ch: selection.ch, start: selection.start,
      end: selection.end, quote: selection.quote, note: cleaned(note), color: "line",
      updated: Int64(Date().timeIntervalSince1970 * 1000))
    try enqueue(MarkWrite(mark: mark))
    return mark
  }

  private func cleaned(_ text: String?) -> String? {
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return text
  }

  public func editMark(_ mark: ReaderMark, note: String?) throws {
    guard var current = try localMarks(mark.item).first(where: { $0.id == mark.id }) else {
      throw ReaderError.missing
    }
    current.note = cleaned(note)
    current.updated = Int64(Date().timeIntervalSince1970 * 1000)
    try enqueue(MarkWrite(mark: current))
  }

  public func deleteMark(_ mark: ReaderMark) throws {
    try enqueue(MarkWrite(mark: mark, delete: true))
  }

  private func enqueue(_ op: MarkWrite) throws {
    var op = op
    let shown = op.mark, id = currentID(for: shown.item)
    var queue = annotations.queue
    op.origin = shown.alignmentSource
    op.tracked = true
    if id != shown.item {
      op.origin = op.origin ?? shown.item
      op.mark.alignmentSource = op.origin
      op.mark.item = id
    }
    queue.pending.append(op)
    func change(_ id: String, _ mark: ReaderMark) throws -> [ReaderMark] {
      try localMarks(id).filter { $0.id != mark.id } + (op.delete ? [] : [mark])
    }
    // 開著的是舊版內文：新版的清單存檔，畫面上的也一起改。
    let open = id == shown.item ? nil : try change(shown.item, shown)
    try saveMarks(queue, id, change(id, op.mark))
    if let open { show(shown.item, open) }
    if env?.allowsWrites == true { Task { await flush() } }
  }

  // 畫線與待送清單同一筆交易，成功才更新畫面。
  private func saveMarks(_ queue: MarkQueue, _ id: String, _ list: [ReaderMark]? = nil) throws {
    guard let disk else { throw ReaderError.missing }
    let sorted = list.map(Self.ordered)
    try disk.queue.write { db in
      try Disk.set(db, "markQueue", queue)
      if let sorted { try Disk.set(db, "marks/" + id, sorted) }
    }
    annotations.queue = queue
    annotations.revisions[id, default: 0] += 1
    if let sorted { show(id, sorted) }
    counts()
  }
  private func show(_ id: String, _ list: [ReaderMark]) {
    annotations.lists[id] = Self.ordered(list)
    readers[id]?.session?.paintMarks()
  }
  private static func ordered(_ list: [ReaderMark]) -> [ReaderMark] {
    list.sorted { ($0.ch, $0.start, $0.id) < ($1.ch, $1.start, $1.id) }
  }

  func prepareMarks(_ id: String, _ book: ReaderSession.Book) {
    let convert = annotations.settings.values[id] ?? book.detail.settings?.s2t ?? book.detail.simplified ?? false
    annotations.conversions[id] = convert
    Task { await fetchSetting(id) }
    if annotations.lists[id] == nil {
      do {
        let saved = try savedMarks(id)
        annotations.lists[id] = saved ?? (try? JSONDecoder().decode(Rows<ReaderMark>.self, from: book.marksData))?.good ?? []
      } catch {
        return  // 保留未載入狀態，下次再讀
      }
    }
    Task { await refreshMarks(id, convert) }
  }

  func refreshMarks(_ id: String, _ convert: Bool) async {
    let revision = annotations.revisions[id]
    do {
      let data = try await fetch("/api/marks/" + id + "?s2t=" + (convert ? "1" : "0"))
      guard revision == annotations.revisions[id], annotations.conversions[id] ?? convert == convert else { return }
      let rows = try JSONDecoder().decode(Rows<ReaderMark>.self, from: data)
      var list = rows.good
      for i in list.indices { list[i].alignmentSource = nil }  // 原編號只採信本機紀錄
      guard list.allSatisfy({ $0.item == id }), Set(list.map(\.id)).count == list.count else { return }
      // 送不出去的資料也保留在手機。以目前本機結果為準，避免舊的刪除或編輯復活。
      let queue = annotations.queue
      let protected = Set((queue.pending + queue.failed).filter { $0.mark.item == id }.map { $0.mark.id })
      list.removeAll { protected.contains($0.id) }
      // 看不懂的那幾條，手機裡有的就留著。連代號都沒有時分不出是哪條，這次一條都不拿掉。
      let known = Set(list.map(\.id)), puzzling = Set(rows.bad.compactMap { $0 }), all = rows.bad.contains(nil)
      list += try localMarks(id).filter { protected.contains($0.id) || !known.contains($0.id) && (all || puzzling.contains($0.id)) }
      try saveMarks(queue, id, list)
    } catch { judgeSingle(Trouble(error)) }
  }

  // 由現有的換版鏈找到新編號。即使在書目提交後中斷，重開也會補搬。
  func moveMarks(skipUnreadable: Bool = false) throws {
    guard let disk else { return }
    for old in records.values where old.successor != nil {
      let source = old.entry.id
      let id = currentID(for: source)
      guard source != id else { continue }
      try moveSetting(from: source, to: id)
      guard !annotations.moved.contains(source) else { continue }
      var queue = annotations.queue
      let previous: [ReaderMark]
      do { previous = try localMarks(source) } catch {
        if skipUnreadable { continue }
        throw error
      }
      guard !previous.isEmpty || queue.pending.contains(where: { $0.mark.item == source })
        || queue.failed.contains(where: { $0.mark.item == source }) else { continue }
      for i in queue.pending.indices where queue.pending[i].mark.item == source {
        queue.pending[i].origin = queue.pending[i].origin ?? source
        queue.pending[i].tracked = true
        queue.pending[i].mark.item = id
      }
      for i in queue.failed.indices where queue.failed[i].mark.item == source {
        queue.failed[i].origin = queue.failed[i].origin ?? source
        queue.failed[i].tracked = true
        queue.failed[i].mark.item = id
      }
      var list: [ReaderMark]
      do { list = try localMarks(id) } catch {
        if skipUnreadable { continue }
        throw error
      }
      let known = Set(list.map(\.id))
      for var mark in previous where !known.contains(mark.id) {
        mark.alignmentSource = mark.alignmentSource ?? source
        mark.item = id
        list.append(mark)
      }
      // 新版可能已先抓到舊備註。保留重新定位的座標，套用最後一次本機操作。
      var latest = [String: MarkWrite]()
      for op in queue.failed + queue.pending where op.mark.item == id {
        latest[op.mark.id] = op
      }
      list = list.compactMap { mark in
        guard let op = latest.removeValue(forKey: mark.id) else { return mark }
        guard !op.delete else { return nil }
        var aligned = mark
        aligned.note = op.mark.note
        aligned.updated = op.mark.updated
        return aligned
      }
      for op in latest.values where !op.delete {
        var mark = op.mark
        mark.alignmentSource = op.origin
        list.append(mark)
      }
      let moved = Self.ordered(list)
      try disk.queue.write { db in
        try Disk.set(db, "markQueue", queue)
        try Disk.set(db, "marks/" + id, moved)
        try Disk.set(db, "marks/" + source, [ReaderMark]())
      }
      annotations.queue = queue
      annotations.lists[id] = moved
      if readers[source]?.session == nil { annotations.lists[source] = [] } else { annotations.moved.insert(source) }
      annotations.stale.insert(id)
      annotations.revisions[source, default: 0] += 1
      annotations.revisions[id, default: 0] += 1
    }
  }

  // 換過版的，送完之後跟伺服器要重新對過的位置。沒要到就留著，下次更新書目再要。
  func alignMarks() async {
    for id in annotations.stale where !annotations.queue.pending.contains(where: { $0.mark.item == id }) {
      let before = annotations.revisions[id]
      await refreshMarks(id, s2t(for: id))
      if annotations.revisions[id] != before { annotations.stale.remove(id) }
    }
  }

  func flushMarks() async -> Trouble? {
    guard let env, env.allowsWrites, !annotations.queue.retry.waits else { return nil }
    var skipped = Set<String>()
    var blockedMarks = Set<String>()
    var index = 0
    while index < annotations.queue.pending.count, !Task.isCancelled {
      let first = annotations.queue.pending[index]
      let id = first.mark.item
      // 同一篇的後續操作也要等，避免編輯或刪除搶在新增之前送出。
      // 同一條畫線可能橫跨新舊編號。前面的操作沒送出，後面的不能超車。
      guard !blockedMarks.contains(first.mark.id) else { index += 1; continue }
      guard !skipped.contains(id), (try? localMarks(id)) != nil else {
        blockedMarks.insert(first.mark.id)
        skipped.insert(id)
        index += 1
        continue
      }
      var failed = false
      do {
        if let sendMark { try await sendMark(first) } else { try await first.send(env) }
      } catch let failure as HTTPFailure where [400,404].contains(failure.code) {
        failed = true
      } catch {
        let trouble = Trouble(error)
        // 沒網路不算伺服器的錯，不拉長等待；連上就要馬上送。
        if ![.identity, .cancelled, .offline, .timeout].contains(trouble) {
          var queue = annotations.queue
          queue.retry.fail()
          do { try saveMarks(queue, first.mark.item) } catch { return .server }
        }
        return trouble
      }
      // 等網路時新操作只會加在尾端，換版也不改順序。只移除剛送的那筆。
      var queue = annotations.queue
      let done = queue.pending.remove(at: index)
      if failed { queue.failed.append(done) }
      queue.retry = Retry()
      do { try saveMarks(queue, done.mark.item) } catch { return .server }
    }
    return nil
  }
}

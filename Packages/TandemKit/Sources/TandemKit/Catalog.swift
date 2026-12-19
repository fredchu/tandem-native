import Foundation
import GRDB

struct Position: Codable, Equatable, Sendable {
  var ch: Int
  var off: Int?, ctx: String?, cue: Int?, sec: Double?, frac: Double?, all: Double?
  var at: Int64
}
struct Catalog: Decodable {
  private struct Row: Decodable {
    struct Key: Decodable { let id: String }
    let entry: Entry?, id: String?
    init(from decoder: Decoder) throws {
      entry = try? Entry(from: decoder)
      id = try? Key(from: decoder).id
    }
  }
  private enum Keys: CodingKey { case items }
  let items: [Entry], rejected: Set<String>
  init(from decoder: Decoder) throws {
    let rows = try decoder.container(keyedBy: Keys.self).decode([Row].self, forKey: .items)
    items = rows.compactMap(\.entry)
    rejected = Set(rows.filter { $0.entry == nil }.compactMap(\.id))
    if rows.contains(where: { $0.id == nil }) { throw HTTPFailure(code: 422) }
  }
}
struct Entry: Codable, Sendable, Equatable {
  struct Audio: Codable, Equatable { var duration: Double? }
  var id: String, kind: ItemKind, title: String, author: String?, source: String
  var added: Double, no: Int?, category: String?, published: PubDate?, pubSort: String?
  var audio: Audio?, bilingual: Bool?, imageBook: Bool?, simplified: Bool?, chapters: Int?
  var progress: Position?
}

struct Record: Codable, Sendable, Equatable {
  var entry: Entry
  var firstSeen: Date
  var visible = true, pinned = false
  var local: Position?, conflict: Position?, baseAt: Int64?, verifying: Position?
  var dead = false
  var successor: String?
  var bundle: Content?, opened: Date?
  var text = LocalState.none, images = LocalState.none
  var item: LibraryItem {
    let e = entry
    var v = LibraryItem(
      id: e.id, no: e.no, kind: e.kind, title: e.title, author: e.author ?? "", source: e.source,
      category: e.category, added: Date(timeIntervalSince1970: e.added / 1000), firstSeen: firstSeen
    )
    v.published = e.published
    v.pubSort = e.pubSort
    v.audioDuration = e.audio?.duration
    v.bilingual = e.bilingual ?? false
    v.imageBook = e.imageBook ?? false
    v.simplified = e.simplified ?? false
    v.chapters = e.chapters ?? 1
    let p =
      baseAt == nil && (e.progress?.at ?? 0) > (local?.at ?? 0) ? e.progress : local ?? e.progress
    v.progress = p?.all
    v.progressChapter = p?.ch
    v.progressAt = p.map { Date(timeIntervalSince1970: Double($0.at) / 1000) }
    v.pinned = pinned
    v.hasConflict = conflict != nil
    v.text = text
    v.images = images
    return v
  }
}

struct Disk: Sendable {
  let queue: DatabaseQueue
  init(root: URL) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    queue = try DatabaseQueue(path: root.appendingPathComponent("library.sqlite").path)
    var migrations = DatabaseMigrator()
    migrations.registerMigration("v1") { db in
      try db.execute(
        sql:
          "CREATE TABLE library(id TEXT PRIMARY KEY, data BLOB NOT NULL); CREATE TABLE meta(key TEXT PRIMARY KEY, data BLOB NOT NULL)"
      )
    }
    try migrations.migrate(queue)
  }
  func load() throws -> [Record] {
    try queue.read { db in
      try Row.fetchAll(db, sql: "SELECT id,data FROM library ORDER BY rowid").compactMap { row in
        let data: Data = row["data"]
        let id: String = row["id"]
        let decoder = JSONDecoder()
        if let record = try? decoder.decode(Record.self, from: data), record.entry.id == id {
          return record
        }
        // 舊格式只補缺少的欄位。保留未能復原的原始列，供下次同步重抓。
        guard var json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
          return nil
        }
        let defaults: [String: Any] = [
          "visible": true, "dead": false, "pinned": false, "images": "none", "text": "none",
        ]
        json.merge(defaults) { old, _ in old }
        guard let bytes = try? JSONSerialization.data(withJSONObject: json),
          let record = try? decoder.decode(Record.self, from: bytes), record.entry.id == id
        else { return nil }
        return record
      }
    }
  }
  func save(_ rows: [Record], at: Date? = nil) throws {
    try queue.write { db in
      let put = try db.makeStatement(sql: "INSERT OR REPLACE INTO library VALUES (?,?)")
      for row in rows {
        try put.execute(arguments: [row.entry.id, try JSONEncoder().encode(row)])
      }
      if let at { try Self.set(db, "sync", at) }
    }
  }
  static func set<T: Encodable>(_ db: Database, _ key: String, _ value: T) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO meta VALUES (?,?)",
      arguments: [key, try JSONEncoder().encode(value)])
  }
  func read<T: Decodable>(_ key: String) throws -> T? {
    try queue.read { db in
      try Data.fetchOne(db, sql: "SELECT data FROM meta WHERE key=?", arguments: [key]).map {
        try JSONDecoder().decode(T.self, from: $0)
      }
    }
  }
}

struct HTTPFailure: Error { let code: Int }
final class Transport: NSObject, URLSessionTaskDelegate {
  static let session = URLSession(
    configuration: .ephemeral, delegate: Transport(), delegateQueue: nil)
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
  static func send(_ env: TandemEnvironment, _ path: String, _ body: Data? = nil) async throws
    -> Data
  {
    guard path.hasPrefix("/api/"),
      let url = URL(string: path, relativeTo: env.baseURL)?.absoluteURL,
      url.host == env.baseURL.host, url.path.hasPrefix("/api/")
    else { throw URLError(.badURL) }
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    // 第一階段只允許回送到本機示範環境，Fred 同意實機寫入後才可解除。
    if let body {
      guard env.allowsWrites, ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host) else {
        throw HTTPFailure(code: 405)
      }
      request.httpMethod = "PUT"
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await session.data(for: request)
    let code = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard code == 200 else { throw HTTPFailure(code: code) }
    return data
  }
}

extension Disk {
  struct Shrink: Codable {
    var ids: Set<String>
    var since: Date
  }
  func pausesRemoval(_ ids: Set<String>, previous: Int, now: Date) throws -> Bool {
    let baseline: Int = try read("baseline") ?? previous
    let last: Shrink? = try read("shrink")
    if ids.count * 5 <= baseline * 4 {
      if last?.ids != ids {
        try queue.write { try Self.set($0, "shrink", Shrink(ids: ids, since: now)) }
        return true
      }
      if let last, now.timeIntervalSince(last.since) < 604800 { return true }
    }
    if last != nil || baseline != ids.count {
      try queue.write { db in
        try Self.set(db, "baseline", ids.count)
        if last != nil { try db.execute(sql: "DELETE FROM meta WHERE key='shrink'") }
      }
    }
    return false
  }
  func setPolicy(_ policy: StoragePolicy) throws {
    try queue.write { try Self.set($0, "policy", policy) }
  }
}

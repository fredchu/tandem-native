import Foundation
import GRDB

struct Position: Codable, Equatable, Sendable {
  var ch: Int
  var off: Int?, ctx: String?, cue: Int?, sec: Double?, frac: Double?, all: Double?
  var at: Int64
}
extension Position {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    ch = try c.given(.ch) ?? 0
    guard ch >= 0, let time = c.whole(.at) else { throw ReaderError.unreadable }
    at = time
    off = c.whole(.off).map(Int.init)
    cue = c.whole(.cue).map(Int.init)
    ctx = c.maybe(String.self, .ctx)
    sec = c.seconds(.sec)
    frac = c.share(.frac)
    all = c.share(.all)
  }
}
struct Catalog: Decodable {
  private enum Keys: CodingKey { case items }
  let items: [Entry]
  let rejected: Set<String>  // 知道是哪一項，但內容看不懂
  let nameless: Int  // 連代號都看不懂的項數
  let unreadable: Int
  init(from decoder: Decoder) throws {
    let rows = try decoder.container(keyedBy: Keys.self).decode(Rows<Entry>.self, forKey: .items)
    func usable(_ id: String) -> Bool { id.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }
    var seen = Set<String>()
    items = rows.good.filter { usable($0.id) && seen.insert($0.id).inserted }
    let names = rows.bad.compactMap { $0 }.filter(usable)
    rejected = Set(names).subtracting(seen)
    let strange = rows.good.count { !usable($0.id) }
    nameless = rows.bad.count - names.count + strange
    unreadable = rows.bad.count + strange
  }
}
struct Entry: Codable, Sendable, Equatable {
  struct Audio: Codable, Equatable { var duration: Double? }
  var id: String, kind: ItemKind, title: String, author: String?, source: String
  var added: Double, no: Int?, category: String?, published: PubDate?, pubSort: String?
  var audio: Audio?, bilingual: Bool?, imageBook: Bool?, simplified: Bool?, chapters: Int?
  var progress: Position?
  var coverUrl: String?  // 伺服器上的封面網址；自己的封面、配對有聲書的、或來源標誌
  var addedAt: Date { Date(timeIntervalSince1970: added / 1000) }
}
// 代號、種類、標題、來源缺一不可；其餘看不懂就只丟那一格。
extension Entry {
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    kind = try c.decode(ItemKind.self, forKey: .kind)
    title = try c.decode(String.self, forKey: .title)
    source = try c.decode(String.self, forKey: .source)
    author = c.maybe(String.self, .author)
    added = c.maybe(Double.self, .added).flatMap { $0.magnitude < 8.64e15 ? $0 : nil } ?? 0
    no = c.count(.no)
    category = c.maybe(String.self, .category)
    published = c.maybe(PubDate.self, .published)
    pubSort = c.maybe(String.self, .pubSort)
    audio = c.maybe(Audio.self, .audio)
    bilingual = c.maybe(Bool.self, .bilingual)
    imageBook = c.maybe(Bool.self, .imageBook)
    simplified = c.maybe(Bool.self, .simplified)
    chapters = c.count(.chapters)
    progress = c.maybe(Position.self, .progress)
    coverUrl = c.maybe(String.self, .coverUrl)
  }
}
extension Entry.Audio {
  // 有聲音但長度看不懂：當作零，不可以變成沒有聲音。
  init(from decoder: Decoder) throws {
    duration = try decoder.container(keyedBy: CodingKeys.self).seconds(.duration) ?? 0
  }
}

struct Record: Codable, Sendable, Equatable {
  var entry: Entry
  var firstSeen: Date
  var visible = true, pinned = false
  var local: Position?, conflict: Position?, baseAt: Int64?, verifying: Position?
  var baseVerified: Bool?  // 試用版沒有這個欄位，補存時可能誤用較晚的遠端時間
  var dead = false
  var sent: [Int64]?  // 已試著送出、還沒確認的時間戳；伺服器上看到它們就是自己送的
  var successor: String?
  var bundle: Content?, opened: Date?
  struct SavedAudio: Codable, Sendable, Equatable { var path: String, name: String, bytes: Int64 }
  var audioTransfer: AudioTransfer?
  var audio: SavedAudio?  // 完整存好的音檔；path 是伺服器上的網址，帶版本
  var need: Int64?  // 這篇的圖至少要多少空間；放不下時記著，免得每次同步都重抓
  var textRetry: Retry?, imageRetry: Retry?, sendRetry: Retry?  // 出過錯、還沒成功的
  var text = LocalState.none, images = LocalState.none
  var item: LibraryItem {
    let e = entry
    var v = LibraryItem(
      id: e.id, no: e.no, kind: e.kind, title: e.title, author: e.author ?? "", source: e.source,
      category: e.category, added: e.addedAt, firstSeen: firstSeen
    )
    v.published = e.published
    v.pubSort = e.pubSort
    v.audioDuration = e.audio?.duration
    v.bilingual = e.bilingual ?? false
    v.imageBook = e.imageBook ?? false
    v.simplified = e.simplified ?? false
    v.chapters = e.chapters ?? 1
    v.coverPath = e.coverUrl
    let p = place
    v.progress = p?.all
    v.progressChapter = p?.ch
    v.progressAt = p.map { Date(timeIntervalSince1970: Double($0.at) / 1000) }
    v.pinned = pinned
    v.hasConflict = conflict != nil
    v.text = text
    v.images = images
    v.audio = audioTransfer?.state ?? (audio == nil ? .none : .complete)
    return v
  }
}

extension Record {
  var place: Position? {
    baseAt == nil && (entry.progress?.at ?? 0) > (local?.at ?? 0) ? entry.progress : local ?? entry.progress
  }
  // 這台已經知道伺服器到哪個時間為止。比這晚、位置又不同的，是別台讀的，要先問。
  // seen：畫面開始時（或後來真的移過去時）看到的遠端時間。還沒有本機進度時只能靠它。
  func known(_ seen: Int64?) -> Int64 {
    if let baseAt { return baseAt }
    guard let local else { return seen ?? entry.progress?.at ?? 0 }
    let same = entry.progress.flatMap { $0.samePlace(local) ? $0.at : nil }
    return max(local.at, same ?? 0, seen ?? 0)
  }
  // 舊紀錄的外站圖網址找到了。
  mutating func learn(_ pictures: Set<String>) {
    bundle?.pictures.formUnion(pictures)
    bundle?.external = 0
    images = bundle?.imageState ?? .none
    need = nil
    imageRetry = nil
  }
}

// 單篇出錯時記下何時再試。第一次下回同步就再試，之後一分、四分、十六分……最久一天。
struct Retry: Codable, Sendable, Equatable {
  var count = 0
  var after = Date.distantPast
  var waits: Bool { after > .now }
  mutating func fail() {
    count += 1
    after = count == 1 ? .now : .now + min(86400, 60 * pow(4, Double(count - 2)))
  }
}

struct Disk: Sendable {
  let queue: DatabaseQueue
  init(root: URL) throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    // 預設是別的連線正在寫就馬上報錯；改成排隊等，最多五秒。
    var config = Configuration()
    config.busyMode = .timeout(5)
    queue = try DatabaseQueue(path: root.appendingPathComponent("library.sqlite").path, configuration: config)
    var migrations = DatabaseMigrator()
    migrations.registerMigration("v1") { db in
      try db.execute(
        sql:
          "CREATE TABLE library(id TEXT PRIMARY KEY, data BLOB NOT NULL); CREATE TABLE meta(key TEXT PRIMARY KEY, data BLOB NOT NULL)"
      )
    }
    try migrations.migrate(queue)
  }
  // 一列可能帶幾十個檔名，分給各核心解碼，冷啟動才不會隨圖片數變慢。
  func load() async throws -> [Record] {
    let raw = try await queue.read { db in
      try Row.fetchAll(db, sql: "SELECT id,data FROM library ORDER BY rowid").map {
        ($0["id"] as String, $0["data"] as Data)
      }
    }
    let size = max(1, raw.count / 16)
    return await withTaskGroup(of: (Int, [Record]).self) { group in
      for start in stride(from: 0, to: raw.count, by: size) {
        group.addTask {
          (start, raw[start..<min(start + size, raw.count)].compactMap { Self.decode($0, $1) })
        }
      }
      var parts = [Int: [Record]]()
      for await (start, rows) in group { parts[start] = rows }
      return parts.sorted { $0.key < $1.key }.flatMap(\.value)
    }
  }
  private static func decode(_ id: String, _ data: Data) -> Record? {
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
  // skip：輪到自己寫的那一刻才問，這些已經有更新的，不可以蓋掉。
  func save(_ rows: [Record], at: Date? = nil, skip: () -> Set<String> = { [] }) throws {
    let encoded = try rows.map { ($0.entry.id, try JSONEncoder().encode($0)) }
    try queue.write { db in
      let newer = skip()
      // 原地更新，不換列號，重開後書櫃順序才不會變。
      let put = try db.makeStatement(
        sql:
          "INSERT INTO library VALUES (?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data")
      for (id, data) in encoded where !newer.contains(id) {
        try put.execute(arguments: [id, data])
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
// 一次請求為什麼沒成功。
enum Trouble: Error {
  case cancelled
  case content  // 內容本身壞掉，伺服器有好好回答
  case identity  // 身分沒帶到，再試別篇也一樣
  case offline  // 確定連不上
  case timeout, server  // 可能只是這一篇，連續幾篇才算伺服器的問題
  case storage  // 手機存不進去，多半是沒空間。塞滿時資料庫說的是「打不開檔案」
  init(_ error: Error) {
    switch error {
    case let known as Trouble: self = known
    case is CancellationError: self = .cancelled
    case is DecodingError, is ReaderError, is NoText: self = .content
    case let e as HTTPFailure:
      switch e.code {
      case 401, 403, 300..<400: self = .identity  // 轉址代表被帶去登入頁
      case 408, 429: self = .server
      case 400..<500: self = .content
      default: self = .server
      }
    case let e as URLError:
      switch e.code {
      case .cancelled: self = .cancelled
      case .badURL: self = .content
      case .timedOut: self = .timeout
      default: self = .offline
      }
    case is DatabaseError: self = .storage
    case let e as NSError where e.domain == NSPOSIXErrorDomain || e.domain == NSCocoaErrorDomain && 512..<768 ~= e.code:
      self = .storage
    default: self = .server
    }
  }
}
// 連續三篇都連不上或伺服器出錯，才當成伺服器或網路的問題。
struct Streak {
  static let limit = 3
  private(set) var count = 0
  // 回傳 true 表示該停了。
  mutating func add(_ trouble: Trouble?) -> Bool {
    switch trouble {
    case nil, .content: count = 0
    case .cancelled, .identity: return true
    case .offline, .timeout, .server, .storage: count += 1
    }
    return count >= Self.limit
  }
  // 已經有幾個在路上時，還能不能再開一個。出過錯就收斂，免得伺服器掛了還多敲。
  func allows(running: Int) -> Bool {
    running < (count == 0 ? Gate.width : Self.limit - count)
  }
}
// 同時最多四個請求，先來先走。正在看的那一篇可以插隊；perSite 是同一個外站最多同時幾個。
actor Gate {
  static let width = 4
  private struct Waiter {
    let owner: String, site: String, go: CheckedContinuation<Void, Never>
  }
  private let perSite: Int
  private var running = 0
  private var busy = [String: Int]()
  private var first: String?
  private var waiting = [Waiter]()
  init(perSite: Int = Gate.width) { self.perSite = perSite }
  // 讓這一篇先走。後來打開的蓋掉先前的。
  func favor(_ owner: String) { first = owner }
  func unfavor(_ owner: String) {
    if first == owner { first = nil }
    admit()
  }
  func run(_ path: String, owner: String = "", _ fetch: Fetch) async throws -> Data {
    let site = Outside.isOutside(path) ? Outside.site(path) : ""
    await withCheckedContinuation {
      waiting.append(Waiter(owner: owner, site: site, go: $0))
      admit()
    }
    defer {
      running -= 1
      busy[site]! -= 1
      admit()
    }
    try Task.checkCancellation()
    return try await fetch(path)
  }
  private func admit() {
    func open(_ w: Waiter) -> Bool { busy[w.site, default: 0] < perSite }
    while running < Gate.width {
      var next = waiting.firstIndex { $0.owner == first && open($0) }
      // 插隊的那篇還在抓時，別篇先等；它沒有東西在路上了才輪到別篇。
      if next == nil, first == nil || running == 0 { next = waiting.firstIndex(where: open) }
      guard let next else { return }
      let one = waiting.remove(at: next)
      running += 1
      busy[one.site, default: 0] += 1
      one.go.resume()
    }
  }
}
final class Transport: NSObject, URLSessionTaskDelegate {
  static let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    // 文字四個、圖片四個，再留位子給使用者剛點的與送進度。
    config.httpMaximumConnectionsPerHost = 12
    return URLSession(configuration: config, delegate: Transport(), delegateQueue: nil)
  }()
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
  #if DEBUG
    static let debug = true
  #else
    static let debug = false
  #endif
  // 測試版只准寫到本機，絕不會寫到真的網站。
  static func mayWrite(_ env: TandemEnvironment, to url: URL, debug: Bool = debug) -> Bool {
    guard env.allowsWrites else { return false }
    if ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host) { return true }
    return !debug && url.scheme == "https"
  }
  static func send(_ env: TandemEnvironment, _ path: String, _ body: Data? = nil, method: String = "PUT") async throws
    -> Data
  {
    guard path.hasPrefix("/api/"),
      let url = URL(string: path, relativeTo: env.baseURL)?.absoluteURL,
      url.host == env.baseURL.host, url.path.hasPrefix("/api/")
    else { throw URLError(.badURL) }
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    if let body {
      guard mayWrite(env, to: url) else { throw HTTPFailure(code: 405) }
      request.httpMethod = method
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

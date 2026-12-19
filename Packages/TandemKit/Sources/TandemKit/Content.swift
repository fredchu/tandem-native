import Foundation

struct Detail: Decodable, Sendable {
  struct Section: Decodable {
    struct Sub: Decodable { let id: String, title: String }
    let title: String, subs: [Sub]?, chars: Int?
  }
  struct Audio: Decodable { let vtt: String, url: String?, cueMap: [[Int]]? }
  struct Settings: Decodable { let s2t: Bool? }
  let id: String, kind: ItemKind, lang: String?, chapters: [Section], cover: String?, audio: Audio?,
    settings: Settings?, simplified: Bool?
  let progress: Position?
}
extension Detail {
  private enum Keys: CodingKey { case id, kind, lang, chapters, cover, audio, settings, simplified, progress }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    id = try c.decode(String.self, forKey: .id)
    kind = try c.decode(ItemKind.self, forKey: .kind)
    chapters = try c.decode([Section].self, forKey: .chapters)
    lang = c.maybe(String.self, .lang)
    cover = c.maybe(String.self, .cover)
    audio = c.maybe(Audio.self, .audio)
    settings = c.maybe(Settings.self, .settings)
    simplified = c.maybe(Bool.self, .simplified)
    progress = c.maybe(Position.self, .progress)
  }
}
extension Detail.Section {
  private enum Keys: CodingKey { case title, subs, chars }
  // 章是照順序對的，看不懂也要占住位置。
  init(from decoder: Decoder) throws {
    let c = try? decoder.container(keyedBy: Keys.self)
    title = c?.maybe(String.self, .title) ?? ""
    subs = c?.maybe(Rows<Sub>.self, .subs)?.good
    chars = c?.count(.chars)
  }
}
extension Detail.Audio {
  private enum Keys: CodingKey { case vtt, url, cueMap }
  private struct Span: Decodable {
    let ends: [Int]
    init(from decoder: Decoder) throws {
      let pair = (try? decoder.singleValueContainer().decode([Double].self))?.compactMap { Int64(whole: $0).map(Int.init) }
      ends = pair?.count == 2 ? pair! : [0, 0]
    }
  }
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: Keys.self)
    vtt = try c.decode(String.self, forKey: .vtt)
    url = c.maybe(String.self, .url)
    cueMap = c.maybe([Span].self, .cueMap)?.map(\.ends)
  }
}
extension Detail.Settings {
  private enum Keys: CodingKey { case s2t }
  init(from decoder: Decoder) throws {
    s2t = (try? decoder.container(keyedBy: Keys.self))?.maybe(Bool.self, .s2t)
  }
}

struct Content: Codable, Sendable, Equatable {
  struct File: Codable, Equatable {
    var name: String
    var bytes: Int64
    var image: Bool
  }
  var folder: String
  var checked = Date()
  var files = [String: File]()
  var rest: Set<Int>?  // 還沒抓的章；有的話只能算存了一部分
  var lost: Set<Int>?  // 伺服器說沒有本文的章，整篇重新核對時才再問
  var absent: Set<String>?  // 伺服器說不存在的樣式與字型，同上
  var pictures = Set<String>()
  var broken: Set<String>?  // 伺服器給不出來的圖，整篇重新核對時才再試
  var shaky: Set<String>?  // 上次暫時抓不到的圖，下次排後面
  var external = 0  // 舊版只記了外站圖的張數；大於零表示網址還沒從內文找出來
  var cover: String?
  func url(_ path: String, root: URL) -> URL? {
    files[path].map { root.appendingPathComponent(folder + "/" + $0.name) }
  }
  func has(_ path: String, root: URL) -> Bool {
    guard let url = url(path, root: root), let file = files[path] else { return false }
    return (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == Int(file.bytes)
  }
  func valid(root: URL, images: Bool = false) -> Bool {
    files.allSatisfy { $0.value.image != images || has($0.key, root: root) }
  }
  var textState: LocalState {
    guard rest == nil else { return .partial }
    // 一章都沒有，不能說存好了
    return lost != nil && !files.keys.contains { $0.hasPrefix("/api/doc/") } ? .failed : .complete
  }
  // 樣式與字型已經有了或問過了，不必再抓。
  var settled: Set<String> { Set(files.keys).union(absent ?? []) }
  // 外站圖試過抓不到的不擋。
  var imageState: LocalState {
    let tried = (broken ?? []).union(shaky ?? []).filter(Outside.isOutside)
    return rest == nil && external == 0 && pictures.subtracting(files.keys).subtracting(tried).isEmpty ? .complete : .partial
  }
  var missing: Int { pictures.subtracting(files.keys).count }
  // 封面不在內文裡，缺了不算缺圖。
  var missingInText: Int { pictures.subtracting(files.keys).subtracting([cover].compactMap { $0 }).count }
  var wanted: [String] {
    let left = pictures.subtracting(files.keys).subtracting(broken ?? []).sorted()
    return left.filter { shaky?.contains($0) != true } + left.filter { shaky?.contains($0) == true }
  }
  var lacksPictures: Bool { external > 0 || !wanted.isEmpty }
  // 從手機裡的內文找出外站圖。文章在 /api/md/，書在 /api/doc/。讀不到就回 nil，下次再找。
  @concurrent func outsidePictures(root: URL) async -> Set<String>? {
    struct Document: Decodable { var html: String }
    var found = Set<String>()
    for path in files.keys where path.hasPrefix("/api/md/") || path.hasPrefix("/api/doc/") {
      guard let url = url(path, root: root), let data = try? Data(contentsOf: url),
        let doc = try? JSONDecoder().decode(Document.self, from: data)
      else { return nil }
      found.formUnion(Outside.images(in: doc.html))
    }
    return found
  }
  var usage: StorageUsage {
    var u = StorageUsage()
    for file in files.values {
      if file.image { u.images += file.bytes } else { u.text += file.bytes }
    }
    return u
  }
}

typealias Fetch = @Sendable (String) async throws -> Data

// 一章帶來的東西。
struct Part: Sendable {
  var files = [String: Content.File]()
  var pictures = Set<String>()
  var absent = Set<String>()
}

// 伺服器好好回答，但這一章的內文是空的：書裡本來就缺。
// 章節回 404 是整本書不在了，回看不懂的東西是中間有人擋，都不算，之後再試。
struct NoText: Error {}

// 把文字檔寫進某個資料夾。
struct Writer: Sendable {
  let id: String, dir: URL, fetch: Fetch
  var interrupt: Int?
  func save(_ path: String, _ data: Data) throws -> Content.File {
    guard !data.isEmpty else { throw ReaderError.unreadable }
    let name = UUID().uuidString + "." + URL(fileURLWithPath: path).pathExtension.prefix(8)
    let file = dir.appendingPathComponent(name)
    try data.write(to: file, options: .atomic)
    if interrupt == 2 { throw CancellationError() }
    guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == data.count else {
      throw ReaderError.unreadable
    }
    return .init(name: name, bytes: Int64(data.count), image: false)
  }
  // 伺服器明說沒有，或給了空的，才回 nil；斷線和伺服器出錯照樣丟出去，之後再試。
  private func extra(_ path: String) async throws -> Data? {
    do {
      let data = try await fetch(path)
      return data.isEmpty ? nil : data
    } catch where Trouble(error) == .content { return nil }
  }
  // 內文、它的樣式和字型。known 是已經有的，不重抓。
  @concurrent func chapter(_ path: String, known: Set<String>) async throws -> Part {
    struct Document: Decodable { var html: String, styles: [String]?, inline: String? }
    var part = Part()
    var fonts = Set<String>()
    func scan(_ text: String) {
      for m in text.matches(of: #/(?i)(?:\b(?:src|xlink:href)\s*=\s*|url\(\s*)["']?([^"'\s)<>]+)/#) {
        let path = String(m.1).replacingOccurrences(of: "&amp;", with: "&")
        if path.hasPrefix("/api/") {
          if ["woff", "woff2", "ttf", "otf"].contains(
            URL(fileURLWithPath: path).pathExtension.lowercased())
          {
            fonts.insert(path)
          } else {
            part.pictures.insert(path)
          }
        }
      }
    }
    let bytes = try await fetch(path)
    let doc = try JSONDecoder().decode(Document.self, from: bytes)
    guard !doc.html.isEmpty else { throw NoText() }
    part.files[path] = try save(path, bytes)
    scan(doc.html)
    part.pictures.formUnion(Outside.images(in: doc.html))
    scan(doc.inline ?? "")
    for style in doc.styles ?? [] where !known.contains(style) && part.files[style] == nil {
      guard let css = try await extra(style) else {
        part.absent.insert(style)
        continue
      }
      scan(String(decoding: css, as: UTF8.self))
      part.files[style] = try save(style, css)
    }
    for path in fonts where !known.contains(path) {
      if let font = try await extra(path) { part.files[path] = try save(path, font) } else { part.absent.insert(path) }
    }
    // 整本書剛好不在了也會回 404：書還在，才能說是缺這個檔。
    if !part.absent.isEmpty { _ = try await fetch("/api/item/" + id) }
    return part
  }
}

// 一次只發佈一個版本，所有路徑來自本機產生的檔名。
struct Download: Sendable {
  let root: URL, id: String, interrupt: Int?, fetch: Fetch
  let previous: Content?
  var first: Int?  // 只先抓這一章，其餘記在 rest
  @concurrent func run() async throws -> Content {
    let fm = FileManager.default
    let parent = "content/" + id + "/"
    var result = Content(folder: parent + UUID().uuidString)
    let final = root.appendingPathComponent(result.folder)
    let staging = final.appendingPathExtension("partial")
    try fm.createDirectory(at: staging, withIntermediateDirectories: true)
    var folder = root.appendingPathComponent("content")
    var flags = URLResourceValues()
    flags.isExcludedFromBackup = true
    try folder.setResourceValues(flags)
    if interrupt == 1 { throw CancellationError() }
    let writer = Writer(id: id, dir: staging, fetch: fetch, interrupt: interrupt)
    func save(_ path: String, _ data: Data) throws { result.files[path] = try writer.save(path, data) }
    let itemPath = "/api/item/" + id
    let data = try await fetch(itemPath)
    let detail = try JSONDecoder().decode(Detail.self, from: data)
    guard detail.id == id, !detail.chapters.isEmpty else { throw ReaderError.unreadable }
    try save(itemPath, data)
    if let cover = detail.cover {
      result.pictures.insert(cover)
      result.cover = cover
    }
    if let audio = detail.audio {
      let vtt = try await fetch(audio.vtt)
      let words = String(decoding: vtt, as: UTF8.self)
      // 文章配的聲音可能一句字幕也沒有，文字照存。
      guard words.contains("-->") || detail.kind != .audio && words.contains("WEBVTT") else {
        throw ReaderError.unreadable
      }
      try save(audio.vtt, vtt)
    }
    let marks =
      "/api/marks/" + id + "?s2t="
      + ((detail.settings?.s2t ?? detail.simplified ?? false) ? "1" : "0")
    try save(marks, try await fetch(marks))
    var missed = Set<Int>()  // 這次真的問過、沒拿到的章
    if detail.kind != .audio {
      var chapters = Array(detail.chapters.indices)
      if let first, detail.kind == .epub, chapters.count > 1 {
        let now = min(max(0, first), chapters.count - 1)
        result.rest = Set(chapters).subtracting([now])
        chapters = [now]
      }
      for i in chapters {
        let path = detail.kind == .md ? "/api/md/" + id : "/api/doc/" + id + "/\(i)"
        let part: Part
        do { part = try await writer.chapter(path, known: result.settled) } catch where detail.kind == .epub && detail.chapters.count > 1 && Trouble(error) == .content {
          // 只缺這一章，別章照存。不是真的缺，就留著之後再補。
          missed.insert(i)
          if error is NoText {
            result.lost = (result.lost ?? []).union([i])
          } else {
            result.rest = (result.rest ?? []).union([i])
          }
          continue
        }
        if !part.absent.isEmpty { result.absent = (result.absent ?? []).union(part.absent) }
        result.files.merge(part.files) { old, _ in old }
        result.pictures.formUnion(part.pictures)
      }
    }
    // 一章都沒拿到就是沒成功。例外：先抓的那章真的缺內文，別章還沒問。
    guard detail.kind != .epub || result.lost != nil && result.rest != nil
      || result.files.keys.contains(where: { $0.hasPrefix("/api/doc/") })
    else { throw ReaderError.unreadable }
    // 手機裡本來就有的，伺服器現在卻說沒有：不換，留著原來那份。
    // 還沒問的章不算。樣式的網址帶版本號，比的時候不看。
    func bare(_ path: String) -> Substring { path.prefix { $0 != "?" } }
    let without = missed.map { "/api/doc/" + id + "/\($0)" }
    let had = Set((previous?.files.keys).map { $0.map(bare) } ?? [])
    if (without + (result.absent ?? [])).contains(where: { had.contains(bare($0)) }) { throw ReaderError.unreadable }
    // 內文沒變就沿用原來那份，只換書目細節與畫線。
    if let previous, previous.rest == nil, result.rest == nil,
      previous.pictures == result.pictures
        || previous.external > 0 && previous.pictures == result.pictures.filter({ !Outside.isOutside($0) })
    {
      let meta: Set<String> = [itemPath, marks]
      let body = result.files.filter { !meta.contains($0.key) }
      let old = previous.files.filter { !$0.value.image && !$0.key.hasPrefix("/api/marks/") && $0.key != itemPath }
      let same =
        body.count == old.count
        && body.allSatisfy { path, file in
          guard let url = previous.url(path, root: root) else { return false }
          return fm.contentsEqual(
            atPath: staging.appendingPathComponent(file.name).path, andPath: url.path)
        }
      let home = root.appendingPathComponent(previous.folder)
      if same {
        result.folder = previous.folder
        result.files = result.files.filter { meta.contains($0.key) }
        for file in result.files.values {
          try fm.moveItem(
            at: staging.appendingPathComponent(file.name), to: home.appendingPathComponent(file.name))
        }
        try fm.removeItem(at: staging)
        return result
      }
    }
    // 舊版本已有的圖直接沿用，不重新下載。
    for path in result.pictures {
      guard let old = previous?.files[path], let source = previous?.url(path, root: root),
        (try? fm.copyItem(at: source, to: staging.appendingPathComponent(old.name))) != nil
      else { continue }
      result.files[path] = old
    }
    if interrupt == 3 { throw CancellationError() }
    try fm.moveItem(at: staging, to: final)
    if interrupt == 4 { throw CancellationError() }
    guard result.valid(root: root) else { throw ReaderError.unreadable }
    if interrupt == 5 { throw CancellationError() }
    return result
  }
}

// 只補缺的圖，放進已登記的資料夾；登記之前被中斷，頂多多出沒人用的檔案。
struct Pictures: Sendable {
  let root: URL, room: Int64, fetch: Fetch
  struct Result: Sendable {
    var files = [String: Content.File]()
    var broken = Set<String>()
    var shaky = Set<String>()
    var need: Int64?  // 放不下時，至少需要多少
    var trouble: Trouble?
  }
  // 四張同時抓，但照順序收：空間分給排在前面的，放不下就停。
  // landed：大約每秒把抓好的先登記，畫面才會一批一批出現，中途被收掉也不會白抓。回傳 false 表示存不進去。
  @concurrent func run(_ content: Content, landed: @MainActor ([String: Content.File]) -> Bool) async -> Result {
    let wanted = content.wanted
    let folder = root.appendingPathComponent(content.folder)
    var result = Result()
    var used = content.usage.images
    var streak = Streak()
    var answered = false
    var problem: Trouble?
    var last = ContinuousClock.now
    await withTaskGroup(of: (Int, Swift.Result<Data, Error>).self) { group in
      var ready = [Int: Swift.Result<Data, Error>]()
      var next = 0
      var turn = 0
      func launch() {
        while next < wanted.count, streak.allows(running: next - turn) {
          let (i, path) = (next, wanted[next])
          group.addTask {
            // 一定要先接住再組起來。寫成一行，Release 編出來的 i 會全部變成 0（swiftlang/swift#93209）。
            do {
              let bytes = try await fetch(path)
              return (i, .success(bytes))
            } catch { return (i, .failure(error)) }
          }
          next += 1
        }
      }
      launch()
      while let (i, data) = await group.next() {
        ready[i] = data
        while let data = ready.removeValue(forKey: turn) {
          let path = wanted[turn]
          turn += 1
          var trouble: Trouble?
          do {
            let bytes = try data.get()
            guard !bytes.isEmpty else { throw ReaderError.unreadable }
            let size = Int64(bytes.count)
            guard used + size <= room else {
              result.need = used + size
              group.cancelAll()
              return
            }
            let outside = Outside.isOutside(path)
            let type = outside ? Outside.kind(bytes) : String(URL(fileURLWithPath: path).pathExtension.prefix(8))
            guard let type else { throw ReaderError.unreadable }
            let name = UUID().uuidString + "." + type
            try bytes.write(to: folder.appendingPathComponent(name), options: .atomic)
            result.files[path] = .init(name: name, bytes: size, image: true)
            used += size
            if !outside { answered = true }
          } catch {
            trouble = Trouble(error)
            switch trouble {
            case .content:
              result.broken.insert(path)
              if !Outside.isOutside(path) { answered = true }
            case .cancelled, .identity, .storage: break
            default: result.shaky.insert(path)
            }
          }
          // 外站的好壞跟我們的伺服器無關，不拿來判斷連線。
          if Outside.isOutside(path), trouble != .cancelled, trouble != .storage {
            trouble = nil
          } else {
            problem = trouble
            if streak.add(trouble) {
              result.trouble = trouble
              group.cancelAll()
              return
            }
          }
          // 一張都沒拿到，也算這一篇沒成功。
          if turn == wanted.count, !answered { result.trouble = problem }
          if !result.files.isEmpty, ContinuousClock.now - last > .seconds(1) {
            guard await landed(result.files) else {
              result.trouble = .storage
              group.cancelAll()
              return
            }
            result.files = [:]
            last = .now
          }
        }
        launch()
      }
    }
    return result
  }
}
